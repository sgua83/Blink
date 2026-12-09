//! Vulkan 执行后端。每个逻辑设备拥有队列，执行资源在原生完成后释放。
mod commands;
mod present;
mod ray;
mod texture;
mod transfer;
use crate::application::FrameArguments;
use crate::bindings::{self, StorageSlots};
use crate::views::{ViewEdge, Views};
pub(crate) use transfer::Readback;
use commands::{VkDescriptorBufferInfo, AllocateDescriptorSet, CommandBatch, Commands, DescriptorRequest, DescriptorStep, DescriptorWriter,
    TextureBindings, UpdateDescriptors, compact, prefix, scan, selection, sort};
pub use transfer::GpuReadback;
use crate::{Dataset, DomainBindings, Result, Value, arguments, error};
use blanguage::{
    ExecutableProgram, TemplateProgram,
    ir::{DeviceRequirements, ExecutionPlan as Program, ExecutionStage, Operation, ProgramInterface, SubgroupCapabilities, Ty},
    spirv::{DISPATCH_CONTINUATION_SPEC_ID, DISPATCH_RECORD_BYTES, ShaderCode, StageCode, TerminalScan},
};
use commands::{Completion, CreateFence, CreateQueryPool, DestroyFence, DestroyQueryPool, GetFenceStatus,
    GetQueryPoolResults, QueryPool, ResetFences, ResetQueryPool, TimestampQueries, WaitForFences,
    WriteTimestamp, FenceObservation, inherit_fence_observation};
pub use present::{PresentStatus, Swapchain};
type VkInstance = *mut c_void;
type VkPhysicalDevice = *mut c_void;
type VkDevice = *mut c_void;
type VkQueue = *mut c_void;
type VkCommandBuffer = *mut c_void;
type VkBuffer = u64;
type VkDeviceMemory = u64;
type VkDescriptorSetLayout = u64;
type VkPipelineLayout = u64;
type VkPipeline = u64;
type VkDescriptorPool = u64;
type VkDescriptorSet = u64;
type VkFence = u64;
type VkSemaphore = u64;
pub use ray::{Acceleration, BottomLevel, RayInstance};
use std::{borrow::BorrowMut, num::NonZeroU32, sync::Arc};
use std::{
    cell::{Cell, RefCell},
    collections::{BTreeMap, BTreeSet},
    ffi::{CStr, c_char, c_void},
    mem::{ManuallyDrop, MaybeUninit},
    ptr::{NonNull, null},
    rc::Rc,
};
pub use texture::{Texture, TextureCopyLevel, TextureInput, TextureUsage};
use texture::BufferImageCopy;

type Gipa = unsafe extern "system" fn(VkInstance, *const c_char) -> *const c_void;
type Gdpa = unsafe extern "system" fn(VkDevice, *const c_char) -> *const c_void;
type DestroyInstance = unsafe extern "system" fn(VkInstance, *const c_void);
type DestroyDevice = unsafe extern "system" fn(VkDevice, *const c_void);
fn subgroup_operation_mask(caps: SubgroupCapabilities) -> u32 {
    u32::from(caps.basic)
        | (u32::from(caps.vote) << 1)
        | (u32::from(caps.arithmetic) << 2)
        | (u32::from(caps.ballot) << 3)
        | (u32::from(caps.shuffle) << 4)
        | (u32::from(caps.shuffle_relative) << 5)
}
fn check(code: i32, operation: &str) -> Result<()> {
    if code == 0 {
        Ok(())
    } else {
        Err(error(format!("{operation} 返回 VkResult {code}")))
    }
}
fn zero<T>() -> T {
    unsafe { std::mem::zeroed() }
}
unsafe fn function<F: Copy>(address: *const c_void, name: &CStr) -> Result<F> {
    if address.is_null() {
        return Err(error(format!("Vulkan 缺少入口 {}", name.to_string_lossy())));
    }
    Ok(unsafe { std::mem::transmute_copy(&address) })
}
#[repr(C)]
struct Library {
    _library: *mut c_void,
    gipa: Gipa,
}
impl Library {
    unsafe fn get<F: Copy>(&self, instance: VkInstance, name: &CStr) -> Result<F> {
        unsafe { function((self.gipa)(instance, name.as_ptr()), name) }
    }
}
#[repr(u32)]
#[allow(dead_code)] // The matching Blink instance module produces these values.
enum InstanceStep {
    Ready, CreateEntry, ExtensionsEntry, ExtensionsCount, Extensions, Create,
    DestroyEntry, PhysicalEntry, PropertiesEntry, PhysicalCount, Physical,
}

#[repr(C)]
struct InstanceStatus { step: InstanceStep, code: i32 }

impl InstanceStatus {
    fn result(self) -> Result<()> {
        let missing = match self.step {
            InstanceStep::Ready => return Ok(()),
            InstanceStep::CreateEntry => "vkCreateInstance",
            InstanceStep::ExtensionsEntry => "vkEnumerateInstanceExtensionProperties",
            InstanceStep::DestroyEntry => "vkDestroyInstance",
            InstanceStep::PhysicalEntry => "vkEnumeratePhysicalDevices",
            InstanceStep::PropertiesEntry => "vkGetPhysicalDeviceProperties",
            InstanceStep::ExtensionsCount => return check(self.code, "vkEnumerateInstanceExtensionProperties(count)"),
            InstanceStep::Extensions => return check(self.code, "vkEnumerateInstanceExtensionProperties"),
            InstanceStep::Create => return check(self.code, "vkCreateInstance"),
            InstanceStep::PhysicalCount => return check(self.code, "vkEnumeratePhysicalDevices(count)"),
            InstanceStep::Physical => return check(self.code, "vkEnumeratePhysicalDevices"),
        };
        Err(error(format!("Vulkan 缺少入口 {missing}")))
    }
}

#[repr(C)]
struct InstanceStart {
    instance: VkInstance,
    destroy: *const c_void,
    maintenance: u32,
    status: InstanceStatus,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_instances::create_instance"]
    fn create_instance(presentation: u32, loader: *mut Library, started: *mut InstanceStart, os_code: *mut i32) -> u32;
    #[link_name = "blink.windows.vulkan_instances::destroy_instance"]
    fn destroy_instance(instance: VkInstance, destroy: DestroyInstance, library: *mut c_void);
    #[link_name = "blink.windows.vulkan_instances::physical_devices"]
    fn physical_devices(resolve: Gipa, instance: VkInstance, context: *mut c_void,
        visit: unsafe extern "C" fn(*mut c_void, VkPhysicalDevice, *const PhysicalDeviceInfo)) -> InstanceStatus;
    #[link_name = "blink.windows.vulkan_instances::visit_device_candidates"]
    fn visit_device_candidates(count: usize, context: *mut c_void,
        discrete: unsafe extern "C" fn(*const c_void, usize) -> u32,
        visit: unsafe extern "C" fn(*mut c_void, usize) -> u32);
}

struct InstanceOwner {
    instance: VkInstance,
    destroy: DestroyInstance,
    library: Library,
    presentation: bool,
    present_maintenance: u32,
}
impl Drop for InstanceOwner {
    fn drop(&mut self) {
        unsafe { destroy_instance(self.instance, self.destroy, self.library._library) };
    }
}
/// Vulkan 实例；物理设备与逻辑设备共同持有其实际生命周期。
#[derive(Clone)]
pub struct Instance {
    owner: Rc<InstanceOwner>,
}
impl Instance {
    pub fn new() -> Result<Self> {
        Self::create(false)
    }
    /// 显式启用 Windows surface；无需先创建窗口。
    pub fn with_presentation() -> Result<Self> {
        Self::create(true)
    }
    fn create(presentation: bool) -> Result<Self> {
        let mut library = MaybeUninit::<Library>::uninit();
        let mut started = MaybeUninit::<InstanceStart>::uninit();
        let mut os_code = MaybeUninit::<i32>::uninit();
        let loaded = unsafe {
            create_instance(u32::from(presentation), library.as_mut_ptr(), started.as_mut_ptr(), os_code.as_mut_ptr())
        };
        if loaded == 0 {
            return Err(std::io::Error::from_raw_os_error(unsafe { os_code.assume_init() }).into());
        }
        let started = unsafe { started.assume_init() };
        started.status.result()?;
        let library = unsafe { library.assume_init() };
        let destroy = unsafe { std::mem::transmute::<*const c_void, DestroyInstance>(started.destroy) };
        Ok(Self { owner: Rc::new(InstanceOwner {
            instance: started.instance, destroy, library, presentation, present_maintenance: started.maintenance,
        }) })
    }
    /// 返回本实例的真实物理句柄；保留驱动顺序，不筛去集成 GPU 或其他类型。
    pub fn physical_devices(&self) -> Result<Vec<PhysicalDevice>> {
        struct Collection<'a> { owner: &'a Rc<InstanceOwner>, devices: Vec<PhysicalDevice> }
        unsafe extern "C" fn visit(context: *mut c_void, physical: VkPhysicalDevice, info: *const PhysicalDeviceInfo) {
            let collection = unsafe { &mut *context.cast::<Collection<'_>>() };
            collection.devices.push(PhysicalDevice { owner: collection.owner.clone(), physical, properties: unsafe { *info } });
        }
        let owner = &self.owner;
        let mut collection = Collection { owner, devices: Vec::new() };
        let status = unsafe {
            physical_devices(owner.library.gipa, owner.instance, std::ptr::from_mut(&mut collection).cast(), visit)
        };
        status.result()?;
        Ok(collection.devices)
    }
}
/// 从实际实例枚举取得的选择句柄；名称仅供显示，不用于重建或重选资源。
#[derive(Clone)]
pub struct PhysicalDevice {
    owner: Rc<InstanceOwner>,
    physical: VkPhysicalDevice,
    properties: PhysicalDeviceInfo,
}
impl PhysicalDevice {
    pub fn name(&self) -> String {
        unsafe { CStr::from_ptr(self.properties.name.as_ptr()) }
            .to_string_lossy()
            .into_owned()
    }
    /// 通过实际物理设备的 Vulkan UUID 在不同设备线程上保留同一身份。
    #[doc(hidden)]
    pub fn device_uuid(&self) -> Result<[u8; 16]> {
        let get = unsafe {
            self.owner.library.get(self.owner.instance, c"vkGetPhysicalDeviceProperties2")
        }?;
        let mut uuid = std::mem::MaybeUninit::uninit();
        unsafe {
            query_device_uuid(self.physical, get, uuid.as_mut_ptr());
            Ok(uuid.assume_init())
        }
    }
    /// 本物理句柄已查询的推送常量容量，单位为字节。
    pub fn max_push_constant_bytes(&self) -> u32 {
        self.properties.limits.push_constants
    }
    pub fn is_discrete(&self) -> bool {
        self.properties.device_type == 2
    }
    pub fn device(&self) -> Result<Device> {
        Device::create(std::iter::once(self.clone()), std::iter::empty::<&Program>())
    }
    pub fn for_program(&self, program: &Program) -> Result<Device> {
        self.for_programs(std::iter::once(program))
    }
    /// 在选定物理设备上声明各程序能力；呈现能力由原实例的显式创建方式决定。
    pub fn for_programs<'a>(
        &self,
        programs: impl IntoIterator<Item = &'a Program>,
    ) -> Result<Device> {
        Device::create(std::iter::once(self.clone()), programs)
    }
}
struct DeviceOwner {
    device: VkDevice,
    destroy: DestroyDevice,
    memory: *mut c_void,
    _instance: Rc<InstanceOwner>,
}
impl Drop for DeviceOwner {
    fn drop(&mut self) {
        unsafe {
            destroy_device(self.device, self.destroy);
            release_device_memory(self.memory);
        }
    }
}

macro_rules! functions{($table:ident {$($name:ident : $ty:ty),* $(,)?})=>{
    #[allow(non_snake_case)]struct $table{$($name:$ty),*}
    impl $table{unsafe fn load(device:VkDevice,get:Gdpa)->Result<Self>{Ok(Self{$($name:unsafe{function(get(device,concat!(stringify!($name),"\0").as_ptr().cast()),CStr::from_bytes_with_nul_unchecked(concat!(stringify!($name),"\0").as_bytes()))}? ,)*})}}
}}
functions! { Functions {
    vkGetDeviceQueue:unsafe extern "system" fn(VkDevice,u32,u32,*mut VkQueue),
    vkCreateImage:CreateVulkanObject,
    vkDestroyImage:unsafe extern "system" fn(VkDevice,u64,*const c_void),
    vkGetImageMemoryRequirements:texture::ImageMemoryRequirements,
    vkBindImageMemory:unsafe extern "system" fn(VkDevice,u64,VkDeviceMemory,u64)->i32,
    vkCreateImageView:CreateVulkanObject,
    vkDestroyImageView:unsafe extern "system" fn(VkDevice,u64,*const c_void),
    vkCreateSampler:CreateVulkanObject,
    vkDestroySampler:unsafe extern "system" fn(VkDevice,u64,*const c_void),
    vkCmdCopyBufferToImage:unsafe extern "system" fn(VkCommandBuffer,VkBuffer,u64,u32,u32,*const BufferImageCopy),
    vkCmdCopyImageToBuffer:unsafe extern "system" fn(VkCommandBuffer,u64,u32,VkBuffer,u32,*const BufferImageCopy),
    vkCreateBuffer:CreateVkBuffer,
    vkDestroyBuffer:unsafe extern "system" fn(VkDevice,VkBuffer,*const c_void),
    vkGetBufferMemoryRequirements2:BufferRequirements,
    vkGetBufferDeviceAddress:BufferAddressFor,
    vkAllocateMemory:unsafe extern "system" fn(VkDevice,*const c_void,*const c_void,*mut VkDeviceMemory)->i32,
    vkFreeMemory:unsafe extern "system" fn(VkDevice,VkDeviceMemory,*const c_void),
    vkBindBufferMemory:unsafe extern "system" fn(VkDevice,VkBuffer,VkDeviceMemory,u64)->i32,
    vkMapMemory:unsafe extern "system" fn(VkDevice,VkDeviceMemory,u64,u64,u32,*mut *mut c_void)->i32,
    vkUnmapMemory:unsafe extern "system" fn(VkDevice,VkDeviceMemory),
    vkCreateDescriptorSetLayout:CreateVulkanObject,
    vkDestroyDescriptorSetLayout:DestroyVulkanObject,
    vkCreatePipelineLayout:CreateVulkanObject,
    vkDestroyPipelineLayout:DestroyVulkanObject,
    vkCreateShaderModule:CreateVulkanObject,
    vkDestroyShaderModule:DestroyVulkanObject,
    vkCreateComputePipelines:CreatePipelines,
    vkDestroyPipeline:DestroyVulkanObject,
    vkCreateDescriptorPool:commands::CreatePool,
    vkDestroyDescriptorPool:commands::DestroyPool,
    vkAllocateDescriptorSets:AllocateDescriptorSet,
    vkUpdateDescriptorSets:UpdateDescriptors,
    vkCreateCommandPool:commands::CreatePool,
    vkDestroyCommandPool:commands::DestroyPool,
    vkAllocateCommandBuffers:commands::Allocate,
    vkBeginCommandBuffer:commands::Begin,
    vkEndCommandBuffer:unsafe extern "system" fn(VkCommandBuffer)->i32,
    vkCmdCopyBuffer:unsafe extern "system" fn(VkCommandBuffer,VkBuffer,VkBuffer,u32,*const c_void),
    vkCmdFillBuffer:unsafe extern "system" fn(VkCommandBuffer,VkBuffer,u64,u64,u32),
    vkCmdPipelineBarrier:commands::Barrier,
    vkCmdBindPipeline:unsafe extern "system" fn(VkCommandBuffer,u32,VkPipeline),
    vkCmdBindDescriptorSets:unsafe extern "system" fn(VkCommandBuffer,u32,VkPipelineLayout,u32,u32,*const VkDescriptorSet,u32,*const u32),
    vkCmdPushConstants:unsafe extern "system" fn(VkCommandBuffer,VkPipelineLayout,u32,u32,u32,*const c_void),
    vkCmdDispatch:unsafe extern "system" fn(VkCommandBuffer,u32,u32,u32),
    vkCmdDispatchIndirect:unsafe extern "system" fn(VkCommandBuffer,VkBuffer,u64),
    vkCreateFence:CreateFence,
    vkDestroyFence:DestroyFence,
    vkResetFences:ResetFences,
    vkWaitForFences:WaitForFences,
    vkGetFenceStatus:GetFenceStatus,
    vkQueueSubmit:commands::QueueSubmit,
    vkDeviceWaitIdle:unsafe extern "system" fn(VkDevice)->i32,
    vkCreateQueryPool:CreateQueryPool,
    vkDestroyQueryPool:DestroyQueryPool,
    vkCmdResetQueryPool:ResetQueryPool,
    vkCmdWriteTimestamp:WriteTimestamp,
    vkGetQueryPoolResults:GetQueryPoolResults,
}}
functions! { PresentFunctions {
    vkCreateSwapchainKHR:unsafe extern "system" fn(VkDevice,*const present::SwapchainCreateInfo,*const c_void,*mut u64)->i32,
    vkDestroySwapchainKHR:unsafe extern "system" fn(VkDevice,u64,*const c_void),
    vkGetSwapchainImagesKHR:unsafe extern "system" fn(VkDevice,u64,*mut u32,*mut u64)->i32,
    vkAcquireNextImageKHR:unsafe extern "system" fn(VkDevice,u64,u64,VkSemaphore,VkFence,*mut u32)->i32,
    vkQueuePresentKHR:unsafe extern "system" fn(VkQueue,*const present::PresentInfo)->i32,
    vkCreateSemaphore:unsafe extern "system" fn(VkDevice,*const present::SemaphoreCreateInfo,*const c_void,*mut u64)->i32,
    vkDestroySemaphore:unsafe extern "system" fn(VkDevice,u64,*const c_void),
}}
struct Inner {
    owner: Rc<DeviceOwner>,
    functions: Functions,
    physical: VkPhysicalDevice,
    queue: VkQueue,
    family: u32,
    present_fences: bool,
    memory_budget: Option<QueryMemoryProperties>,
    buffer_memory: std::cell::UnsafeCell<BufferPool>,
    samplers: RefCell<texture::SamplerCache>,
    max_buffer_size: Option<u64>,
    properties: PhysicalDeviceInfo,
    timestamp_bits: u32,
    ray: Option<ray::RayDevice>,
    sorting: bool,
    maximal_reconvergence: bool,
    texture_indexing: bool,
    position_fetch: bool,
    subgroup_operations: u32,
    subgroup_extended_types: bool,
    float32_preserve: bool,
    float64: bool,
    integer8: bool,
    integer16: bool,
    atomic64: bool,
    shared_atomic64: bool,
    float64_preserve: bool,
    // None means the device reported loss and its native use has ended.
    submission_sequence: Cell<Option<u64>>,
}
impl Inner {
    fn queue_lost(&self) -> bool {
        self.submission_sequence.get().is_none()
    }

    fn active_sequence(&self) -> Result<u64> {
        self.submission_sequence.get().ok_or_else(|| error("vkQueueSubmit 返回 VkResult -4"))
    }

    fn next_submission(&self) -> Result<u64> {
        self.active_sequence()?.checked_add(1)
            .ok_or_else(|| error("设备队列提交序号耗尽"))
    }

    fn enqueue(&self, next: u64, fence: VkFence, batch: Option<&CommandBatch<'_>>) -> Result<()> {
        check(self.submit_queue(fence, batch), "vkQueueSubmit")?;
        self.submission_sequence.set(Some(next));
        Ok(())
    }

    fn submit_queue(&self, fence: VkFence, batch: Option<&CommandBatch<'_>>) -> i32 {
        let info = batch.map_or(null(), std::ptr::from_ref);
        let result = unsafe {
            commands::submit_command_batch(self.queue, fence, info, self.functions.vkQueueSubmit)
        };
        self.observe_device_loss(result)
    }

    fn observe_device_loss(&self, result: i32) -> i32 {
        if result == -4 {
            // Other submissions and WSI operations can still own native resources.
            self.wait_idle_for_release();
            self.submission_sequence.set(None);
        }
        result
    }

    fn wait_idle_for_release(&self) {
        if self.queue_lost() {
            return;
        }
        match unsafe { (self.functions.vkDeviceWaitIdle)(self.owner.device) } {
            0 => {}
            -4 => self.submission_sequence.set(None),
            result => {
                eprintln!("设备资源终止：vkDeviceWaitIdle={result}");
                std::process::abort();
            }
        }
    }
}
#[repr(C)]
#[derive(Default)]
struct ProgramShape {
    stages: u64, buffers: u64, auxiliary: u64, program: *const Program, textures: u64, accelerations: u64,
    uniforms: u32,
}
#[repr(C)]
struct StageShape { width: u32, shared_bytes: u64 }
#[repr(C)]
struct TextureShape { elements: u32, kind: u32 }
#[repr(C)]
#[derive(Clone, Copy)]
struct DeviceDemand {
    sampled_images: u64, storage_images: u64, storage: u64, resources: u64, accelerations: u64,
    shared_bytes: u64, uniforms: u32, workgroup_width: u32,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct Limits {
    api_version: u32, push_constants: u32, stage_samplers: u32, stage_sampled_images: u32,
    set_samplers: u32, set_sampled_images: u32, stage_storage_images: u32, set_storage_images: u32,
    stage_storage: u32, set_storage: u32,
    stage_resources: u32, invocations: u32, workgroup_width: u32, shared_bytes: u32,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct RequiredFeatures {
    atomic64: u32, shared_atomic64: u32, integer8: u32, integer16: u32,
    subgroup_extended: u32, texture_indexing: u32, reconvergence: u32,
    preserve32: u32, preserve64: u32, subgroup_operations: u32, sorting: u32, ray_query: u32,
    position_fetch: u32, float64: u32,
}
impl RequiredFeatures {
    fn new(need: &DeviceRequirements, subgroup_operations: u32) -> Self {
        Self { atomic64: need.atomic64.into(), shared_atomic64: need.shared_atomic64.into(),
            integer8: need.integer8.into(), integer16: need.integer16.into(),
            subgroup_extended: need.subgroup.extended_types.into(), texture_indexing: need.texture_indexing.into(),
            reconvergence: need.maximal_reconvergence.into(), preserve32: need.float32_preserve.into(),
            preserve64: need.float64_preserve.into(), subgroup_operations, sorting: need.sorting.into(),
            ray_query: need.ray_query.into(), position_fetch: need.position_fetch.into(), float64: need.float64.into() }
    }
}
#[repr(C)]
struct PropertyAdmission {
    subgroup: u32, preserve32: u32, preserve64: u32, _rejection: u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_device_admission::program_demand"]
    fn program_demand(context: *mut c_void, next: unsafe extern "C" fn(*mut c_void) -> ProgramShape,
        stage: unsafe extern "C" fn(*const Program, u64) -> StageShape,
        texture: unsafe extern "C" fn(*const Program, u64) -> TextureShape) -> DeviceDemand;
    #[link_name = "blink.windows.vulkan_device_admission::reject_limits"]
    fn reject_limits(demand: DeviceDemand, limits: Limits) -> u32;
    #[link_name = "blink.windows.vulkan_device_admission::write_rejection"]
    fn write_rejection(rejection: u32, demand: DeviceDemand, limits: Limits, requested_subgroup: u32,
        actual_subgroup: u32, stage_accelerations: u32, set_accelerations: u32,
        context: *mut c_void, emit: unsafe extern "C" fn(*mut c_void, *const u8, usize));
}

fn device_demand<'a, I: Iterator<Item = (&'a Program, usize)>>(programs: I) -> (DeviceDemand, DeviceRequirements) {
    struct Programs<I> { input: I, requirements: DeviceRequirements }

    unsafe extern "C" fn next<'a, I: Iterator<Item = (&'a Program, usize)>>(context: *mut c_void) -> ProgramShape {
        let state = unsafe { &mut *context.cast::<Programs<I>>() };
        let Some((program, auxiliary)) = state.input.next() else { return ProgramShape::default() };
        state.requirements.include(program.requirements());
        ProgramShape { stages: program.stages().len() as u64, buffers: program.buffers().len() as u64,
            auxiliary: auxiliary as u64, program, textures: program.textures().len() as u64,
            accelerations: program.accelerations().len() as u64, uniforms: program.uniform_bytes() }
    }
    unsafe extern "C" fn stage(program: *const Program, index: u64) -> StageShape {
        let stage = &unsafe { &*program }.stages()[index as usize];
        StageShape { width: stage.workgroup_width(), shared_bytes: stage.shared_bytes() }
    }
    unsafe extern "C" fn texture(program: *const Program, index: u64) -> TextureShape {
        let binding = &unsafe { &*program }.textures()[index as usize];
        TextureShape { elements: binding.elements(), kind: binding.kind as u32 }
    }
    let mut state = Programs { input: programs, requirements: DeviceRequirements::default() };
    let demand = unsafe { program_demand(std::ptr::from_mut(&mut state).cast(), next::<I>, stage, texture) };
    (demand, state.requirements)
}

#[repr(C)]
#[derive(Clone, Copy)]
struct PhysicalDeviceInfo {
    limits: Limits,
    name: [c_char; 256],
    device_type: u32,
    timestamp_period: f32,
    storage_alignment: u64,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
}

#[repr(C)]
struct DeviceCandidate {
    instance: VkInstance,
    physical: VkPhysicalDevice,
    limits: Limits,
    need: RequiredFeatures,
    demand: DeviceDemand,
    presentation: u32,
    maintenance: u32,
}

#[repr(u32)]
#[allow(dead_code)] // Blink produces the actual first decision.
enum DeviceStep {
    Ready, Entry, Limits, Features, Properties, QueueMemory, NoQueue,
    RequiredExtension, ExtensionCount, ExtensionList, Create,
}

#[repr(C)]
struct DeviceStart {
    device: VkDevice,
    destroy: *const c_void,
    get_device: *const c_void,
    query_memory: *const c_void,
    query_budget: *const c_void,
    max_buffer_size: u64,
    limited: u32,
    family: u32,
    timestamp_bits: u32,
    present_fences: u32,
    properties: PropertyAdmission,
    rejection: u32,
    step: DeviceStep,
    status: i32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_logical_devices::query_device_uuid"]
    fn query_device_uuid(physical: VkPhysicalDevice,
        get: unsafe extern "system" fn(VkPhysicalDevice, *mut c_void), output: *mut [u8; 16]);
    #[link_name = "blink.windows.vulkan_device_start::prepare_device"]
    fn prepare_device(candidate: DeviceCandidate, resolve: Gipa, ray: *mut ray::Properties,
        context: *mut c_void, label: unsafe extern "C" fn(*mut c_void, *const u8, usize)) -> DeviceStart;
    #[link_name = "blink.windows.vulkan_logical_devices::device_queue"]
    fn device_queue(device: VkDevice, family: u32,
        get: unsafe extern "system" fn(VkDevice,u32,u32,*mut VkQueue)) -> VkQueue;
    #[link_name = "blink.windows.vulkan_logical_devices::destroy_device"]
    fn destroy_device(device: VkDevice, destroy: DestroyDevice);
}

unsafe extern "C" fn device_label(context: *mut c_void, bytes: *const u8, count: usize) {
    let output = unsafe { &mut *context.cast::<String>() };
    let bytes = unsafe { std::slice::from_raw_parts(bytes, count) };
    // B supplies borrowed UTF-8 names and diagnostics from the device admission.
    output.push_str(unsafe { std::str::from_utf8_unchecked(bytes) });
}

struct DeviceSelection<'a> {
    candidates: &'a [PhysicalDevice],
    demand: DeviceDemand,
    required: RequiredFeatures,
    requirements: DeviceRequirements,
    unavailable: Vec<String>,
    selected: Option<Result<Device>>,
}

unsafe extern "C" fn select_discrete(context: *const c_void, index: usize) -> u32 {
    let selection = unsafe { &*context.cast::<DeviceSelection<'_>>() };
    selection.candidates[index].is_discrete().into()
}

unsafe extern "C" fn try_device(context: *mut c_void, index: usize) -> u32 {
    let selection = unsafe { &mut *context.cast::<DeviceSelection<'_>>() };
    match Device::open_candidate(&selection.candidates[index], selection.demand, selection.required,
        &selection.requirements, &mut selection.unavailable) {
        Ok(None) => 0,
        Ok(Some(device)) => { selection.selected = Some(Ok(device)); 1 }
        Err(error) => { selection.selected = Some(Err(error)); 1 }
    }
}

#[derive(Clone)]
pub struct Device {
    inner: Rc<Inner>,
}
impl Device {
    /// VK_EXT_memory_budget 当前进程分配估计与动态预算；无此驱动能力时显式返回 None。
    /// usage 不保证物理驻留，也不是整张显卡或引擎逻辑资源容量。
    pub fn memory_budget(&self) -> Option<MemoryBudget> {
        let query = self.inner.memory_budget?;
        let mut rows = [std::mem::MaybeUninit::<MemoryHeapBudgetRow>::uninit(); 16];
        let count = unsafe { memory_heap_budget(self.inner.physical, query, rows.as_mut_ptr().cast()) };
        let heaps = rows[..count as usize].iter().map(|row| {
            let value = unsafe { row.assume_init_ref() };
            MemoryHeapBudget { device_local: value.device_local != 0, size: value.size,
                budget: value.budget, usage: value.usage }
        }).collect();
        Some(MemoryBudget { heaps })
    }

    /// 是否为同一个逻辑设备与队列所有者；同一物理GPU上的独立设备仍不同。
    pub fn same_device(&self, other: &Self) -> bool {
        Rc::ptr_eq(&self.inner, &other.inner)
    }
    pub fn new() -> Result<Self> {
        Self::create(Instance::new()?.physical_devices()?, std::iter::empty::<&Program>())
    }
    pub fn for_program(program: &Program) -> Result<Self> {
        Self::for_programs(std::iter::once(program))
    }
    /// 同一逻辑设备消费多个B程序，按实际程序集合声明能力，不在执行中重建设备。
    pub fn for_programs<'a>(
        programs: impl IntoIterator<Item = &'a Program>,
    ) -> Result<Self> {
        Self::create(Instance::new()?.physical_devices()?, programs)
    }
    pub fn with_presentation(program: &Program) -> Result<Self> {
        Self::with_presentation_programs(std::iter::once(program))
    }
    pub fn with_presentation_programs<'a>(
        programs: impl IntoIterator<Item = &'a Program>,
    ) -> Result<Self> {
        Self::create(Instance::with_presentation()?.physical_devices()?, programs)
    }
    fn create<'a>(
        candidates: impl IntoIterator<Item = PhysicalDevice>,
        programs: impl IntoIterator<Item = &'a Program>,
    ) -> Result<Self> {
        let layouts = programs.into_iter().map(|program| (program, program.auxiliary_buffers()));
        let (demand, requirements) = device_demand(layouts);
        let required = RequiredFeatures::new(&requirements, subgroup_operation_mask(requirements.subgroup));
        let candidates: Vec<_> = candidates.into_iter().collect();
        let mut selection = DeviceSelection {
            candidates: &candidates, demand, required, requirements, unavailable: Vec::new(), selected: None,
        };
        unsafe {
            visit_device_candidates(candidates.len(), std::ptr::from_mut(&mut selection).cast(), select_discrete, try_device);
        }
        match selection.selected {
            Some(result) => result,
            None => Err(error(format!("没有满足本次程序需求的Vulkan计算设备：{:?}", selection.unavailable))),
        }
    }

    fn open_candidate(
        candidate: &PhysicalDevice, demand: DeviceDemand, need: RequiredFeatures,
        requirements: &DeviceRequirements, unavailable: &mut Vec<String>,
    ) -> Result<Option<Self>> {
        let owner = &candidate.owner;
        let physical = candidate.physical;
        let properties = candidate.properties;
        let limits = properties.limits;
        let request = DeviceCandidate {
            instance: owner.instance, physical, limits, need, demand,
            presentation: owner.presentation.into(), maintenance: owner.present_maintenance,
        };
        let mut label = String::new();
        let mut ray_properties: ray::Properties = zero();
        let started = unsafe {
            prepare_device(request, owner.library.gipa, &mut ray_properties, std::ptr::from_mut(&mut label).cast(), device_label)
        };
        let reason = match started.step {
            DeviceStep::Ready => {
                let device = started.device;
                let destroy = unsafe { std::mem::transmute::<*const c_void, DestroyDevice>(started.destroy) };
                let query = unsafe { std::mem::transmute::<*const c_void, QueryMemoryProperties>(started.query_memory) };
                let memory = unsafe { capture_device_memory(physical, query) };
                let device_owner = Rc::new(DeviceOwner { device, destroy, memory, _instance: owner.clone() });
                let get = unsafe { std::mem::transmute::<*const c_void, Gdpa>(started.get_device) };
                let functions = unsafe { Functions::load(device, get) }?;
                let ray = if requirements.ray_query {
                    Some(unsafe { ray::RayDevice::load(device, get, ray_properties) }?)
                } else { None };
                let queue = unsafe { device_queue(device, started.family, functions.vkGetDeviceQueue) };
                let memory_budget = unsafe {
                    std::mem::transmute::<*const c_void, Option<QueryMemoryProperties>>(started.query_budget)
                };
                return Ok(Some(Self {
                    inner: Rc::new(Inner {
                        owner: device_owner,
                        functions,
                        physical,
                        queue,
                        family: started.family,
                        present_fences: started.present_fences != 0,
                        memory_budget,
                        buffer_memory: std::cell::UnsafeCell::default(),
                        samplers: RefCell::default(),
                        max_buffer_size: (started.limited != 0).then_some(started.max_buffer_size),
                        properties,
                        timestamp_bits: started.timestamp_bits,
                        ray,
                        sorting: requirements.sorting,
                        maximal_reconvergence: requirements.maximal_reconvergence,
                        texture_indexing: requirements.texture_indexing,
                        position_fetch: requirements.position_fetch,
                        subgroup_extended_types: requirements.subgroup.extended_types,
                        subgroup_operations: started.properties.subgroup,
                        submission_sequence: Cell::new(Some(0)),
                        float64: requirements.float64,
                        integer8: requirements.integer8,
                        integer16: requirements.integer16,
                        atomic64: requirements.atomic64,
                        shared_atomic64: requirements.shared_atomic64,
                        float64_preserve: started.properties.preserve64 != 0,
                        float32_preserve: started.properties.preserve32 != 0,
                    }),
                }));
            }
            DeviceStep::Entry => return Err(error(format!("Vulkan 缺少入口 {label}"))),
            DeviceStep::Limits | DeviceStep::Features | DeviceStep::Properties => {
                unsafe {
                    write_rejection(started.rejection, demand, limits, need.subgroup_operations, started.properties.subgroup,
                        ray_properties.per_stage, ray_properties.per_set, std::ptr::from_mut(&mut label).cast(), device_label);
                }
                label
            }
            DeviceStep::QueueMemory => return Err(error("分配 Vulkan 队列族属性失败")),
            DeviceStep::NoQueue => "缺少计算队列".into(),
            DeviceStep::RequiredExtension => format!("需要设备扩展{label}"),
            DeviceStep::ExtensionCount => return check(started.status, "vkEnumerateDeviceExtensionProperties(count)").map(|_| None),
            DeviceStep::ExtensionList => return check(started.status, "vkEnumerateDeviceExtensionProperties").map(|_| None),
            DeviceStep::Create => return check(started.status, "vkCreateDevice").map(|_| None),
        };
        unavailable.push(format!("{}: {reason}", candidate.name()));
        Ok(None)
    }
    pub fn name(&self) -> String {
        unsafe { CStr::from_ptr(self.inner.properties.name.as_ptr()) }
            .to_string_lossy()
            .into_owned()
    }
    /// 显式复制闭合只读资源图；共享来源在本次传输内只复制一次。
    pub fn upload(&self, data: impl Into<crate::cpu::CpuDataset>) -> Result<GpuDataset> {
        let data = data.into();
        transfer::Upload::accept(&data)?;
        let mut upload = transfer::Upload::new(self);
        let root = upload.record_root(data)?;
        Ok(upload.submit()?.root(root))
    }
    pub fn upload_with_views(
        &self,
        data: Dataset,
        views: Vec<ViewBinding<'_>>,
    ) -> Result<GpuDataset> {
        let views = data.bind_views(views, |source| {
            if !Rc::ptr_eq(&self.inner, &source.0.allocation.inner) {
                return Err(error("view 资源不属于当前 GPU 设备"));
            }
            Ok((&source.0.ty, Rc::as_ptr(&source.0) as usize))
        })?;
        let mut target = GpuDataset::new(self.inner.clone(), data.ty, data.stride, data.count)?;
        target.owned_storage()?.views = views;
        self.upload_payload(&mut target, &data.words)?;
        Ok(target)
    }
    /// 分配原生存储；内容由实际B生产者写入，不额外提交清零工作。
    /// 调用者须在读取前初始化会被消费的字段；有view的非空记录仍需真实绑定。
    pub fn allocate(
        &self,
        program: &dyn ProgramInterface,
        binding: usize,
        count: u32,
    ) -> Result<GpuDataset> {
        let schema = program
            .buffers()
            .get(binding)
            .ok_or_else(|| error("数据绑定编号越界"))?;
        if count != 0 && schema.ty.contains_views() {
            return Err(error(
                "非空 view 数据需要 upload_with_views 绑定资源，不能以零地址初始化",
            ));
        }
        GpuDataset::new(self.inner.clone(), schema.ty.clone(), schema.stride, count)
    }
    pub fn zeroed(
        &self,
        program: &dyn ProgramInterface,
        binding: usize,
        count: u32,
    ) -> Result<GpuDataset> {
        let mut target = self.allocate(program, binding, count)?;
        let bytes = target.stride as u64 * count as u64;
        if bytes > 0 {
            let commands = Commands::new(self.inner.clone())?;
            for page in &target.pages {
                unsafe {
                    (self.inner.functions.vkCmdFillBuffer)(
                        commands.raw(),
                        page.buffer,
                        0,
                        page.size,
                        0,
                    );
                }
            }
            target.last_use = Some(DatasetUse::Binding(self.submit_dataset_transfer(commands, Vec::new(), false)?));
        }
        Ok(target)
    }
    /// 读回闭合资源图并绑定真实主机所有者，不返回可执行的设备地址副本。
    pub fn download(&self, data: &GpuDataset) -> Result<Dataset> {
        if !Rc::ptr_eq(&self.inner, &data.allocation.inner) {
            return Err(error("数据集属于另一设备"));
        }
        self.inner.active_sequence()?;
        Readback::new(self).download_graph(data)
    }
    pub fn load(
        &self,
        image: blanguage::spirv::ProgramImage<ExecutableProgram>,
    ) -> Result<GpuProgram> {
        GpuProgram::load_image(self.inner.clone(), &image)
    }
    /// 装入失败交回原错误和同一未改映像；本调用没有提交数据。
    pub fn load_template(
        &self,
        image: blanguage::spirv::ProgramImage<TemplateProgram>,
    ) -> std::result::Result<GpuTemplate, (Box<dyn std::error::Error + Send + Sync>, blanguage::spirv::ProgramImage<TemplateProgram>)> {
        self.load_template_ref(&image).map_err(|error| (error, image))
    }
    pub(crate) fn load_template_ref(
        &self,
        image: &blanguage::spirv::ProgramImage<TemplateProgram>,
    ) -> Result<GpuTemplate> {
        GpuProgram::load_image(self.inner.clone(), image).map(|code| GpuTemplate { code })
    }
    /// 真实传输同时移动存储及其域关系；任意宿主转换不能签发有效域。
    pub fn upload_domains(
        &self,
        bindings: impl Into<DomainBindings<crate::cpu::CpuDataset>>,
    ) -> Result<DomainBindings<GpuDataset>> {
        let DomainBindings { datasets, domains } = bindings.into();
        datasets.iter().try_for_each(transfer::Upload::accept)?;
        let mut upload = transfer::Upload::new(self);
        let roots = datasets
            .into_iter()
            .map(|data| upload.record_root(data))
            .collect::<Result<Vec<_>>>()?;
        let uploaded = upload.submit()?;
        let datasets = roots.into_iter().map(|root| uploaded.root(root)).collect();
        Ok(DomainBindings { datasets, domains })
    }
    pub fn download_domains(
        &self,
        bindings: DomainBindings<GpuDataset>,
    ) -> Result<DomainBindings<crate::cpu::CpuDataset>> {
        let DomainBindings { datasets, domains } = bindings;
        if datasets.iter().any(|data| !Rc::ptr_eq(&self.inner, &data.allocation.inner)) {
            return Err(error("数据集属于另一设备"));
        }
        self.inner.active_sequence()?;
        let mut readback = Readback::new(self);
        let datasets = datasets
            .into_iter()
            .map(|data| readback.download_cpu(data))
            .collect::<Result<Vec<_>>>()?;
        Ok(DomainBindings { datasets, domains })
    }

    /// 提交闭合数据图的读回，在调用者领取结果前保留原主机数据。
    pub fn download_async(&self, data: GpuDataset) -> Result<GpuReadback> {
        self.download_domains_async(vec![data].into())
    }

    /// 在原设备队列提交传输，保留真实域关系和冻结来源共享。
    pub fn download_domains_async(&self, bindings: DomainBindings<GpuDataset>) -> Result<GpuReadback> {
        if bindings.datasets.iter().any(|data| !Rc::ptr_eq(&self.inner, &data.allocation.inner)) {
            return Err(error("数据集属于另一设备"));
        }
        self.inner.active_sequence()?;
        transfer::PendingReadback::submit(self, bindings)
    }
}
#[derive(Clone, Copy)]
enum Usage {
    Transfer,
    Compute,
}
impl Usage {
    fn stage(self) -> u32 {
        match self {
            Self::Transfer => 0x1000,
            Self::Compute => 0x800,
        }
    }
    fn access(self) -> u32 {
        match self {
            Self::Transfer => 0x1000,
            Self::Compute => 0x40,
        }
    }
}
struct BindingAccess {
    producer: Usage,
    pending_read: bool,
    pending_write: bool,
}
/// 原数据存储中的buffer角色；页的逻辑覆盖不含buffer末尾或分配对齐填充。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GpuBufferRole {
    BindingTable,
    DataPage { index: usize, logical_offset: u64, logical_bytes: u64 },
    InstancePointers,
}
/// 当前buffer与其真实绑定区间、Vulkan内存对象的元数据；不保活资源。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GpuBufferMemory {
    pub role: GpuBufferRole,
    pub buffer: u64,
    pub buffer_bytes: u64,
    pub memory: u64,
    pub memory_offset: u64,
    /// 原Range大小，即本buffer的VkMemoryRequirements.size。
    pub range_bytes: u64,
    /// 同一原VkDeviceMemory的allocationSize；多个buffer可能重复报告同一块。
    pub allocation_bytes: u64,
    pub memory_type: u32,
    pub memory_properties: u32,
    pub heap_index: u32,
}
/// 同一GPU数据存储的同步元数据快照；句柄仅标识当时仍存活的原对象。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GpuDatasetMemory {
    /// VkDevice地址限定buffer／memory句柄的作用域，不是持久设备身份。
    pub device: usize,
    pub logical_bytes: u64,
    pub buffers: Vec<GpuBufferMemory>,
}
/// 原GPU记录的一条真实view绑定；只借用原来源，不复制或保活资源。
#[derive(Clone, Copy)]
pub struct GpuDatasetView<'a> {
    pub record: u32,
    /// 相对本条记录起点的字节偏移；不隐式读回活动载荷或生成字段路径。
    pub offset: u32,
    pub source: &'a GpuDataset,
}
/// 本绑定实际保留完成点的一次观察；不表示同存储所有别名的最后消费者。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GpuDatasetUse {
    /// 原VkDevice的当时作用域；不是持久设备身份。
    pub device: usize,
    /// 原队列提交序号，从0开始，仅在同一存活逻辑设备内比较。
    pub sequence: u64,
    pub complete: bool,
}
pub struct GpuDataset {
    storage: ManuallyDrop<DatasetStorage>,
    last_use: Option<DatasetUse>,
}
enum DatasetUse {
    Binding(Rc<Execution>),
    ImageCopy {
        execution: Rc<Execution>,
        binding: std::rc::Weak<Execution>,
    },
}
impl DatasetUse {
    fn execution(&self) -> &Rc<Execution> {
        match self {
            Self::Binding(execution) | Self::ImageCopy { execution, .. } => execution,
        }
    }
}
enum DatasetStorage {
    Owned(GpuStorage),
    Read(ReadDataset),
}
struct HostDatasetLayout {
    ty: Ty,
    bindings: Vec<ViewEdge>,
}
/// 不透明物理存储；可读借用不允许交换存储与它的执行寿命。
#[doc(hidden)]
pub struct GpuStorage {
    // allocation 持有16字节绑定头及原页数组；数据页随唯一存储转移。
    allocation: Allocation,
    pages: Vec<Rc<Allocation>>,
    ty: Ty,
    stride: u32,
    count: u32,
    producer: Usage,
    views: Views<ReadDataset>,
    instances: Option<ray::InstanceInput>,
}
impl GpuStorage {
    fn page_array_address(&self) -> u64 {
        let mapped = self.allocation.mapping().unwrap();
        // PagedBuffer::table initializes the immutable page-array address in the mapped header.
        let [low, high] = unsafe { mapped.cast::<[u32; 2]>().read() };
        u64::from(low) | (u64::from(high) << 32)
    }
    fn view_header(&self) -> [u32; 6] {
        let address = self.page_array_address();
        [address as u32, (address >> 32) as u32, self.count, self.stride, 0, 0]
    }
}
impl std::ops::Deref for GpuDataset {
    type Target = GpuStorage;
    fn deref(&self) -> &GpuStorage {
        match &*self.storage {
            DatasetStorage::Owned(storage) => storage,
            DatasetStorage::Read(source) => &source.0,
        }
    }
}
impl Drop for GpuDataset {
    fn drop(&mut self) {
        let storage = unsafe { ManuallyDrop::take(&mut self.storage) };
        let (layout, resources) = storage.into_retirement();
        drop(layout);
        resources.retire(self.last_use.as_ref());
    }
}
#[derive(Clone)]
pub struct ReadDataset(Rc<GpuDataset>);
impl std::ops::Deref for ReadDataset {
    type Target = GpuDataset;
    fn deref(&self) -> &GpuDataset {
        &self.0
    }
}
impl crate::DomainStorage for GpuDataset {
    fn element_count(&self) -> u32 { self.count() }
    fn read_identity(&self) -> Option<usize> {
        match &*self.storage {
            DatasetStorage::Owned(_) => None,
            DatasetStorage::Read(source) => Some(Rc::as_ptr(&source.0) as usize),
        }
    }
    fn read_binding(&self) -> Option<Self> {
        match &*self.storage {
            DatasetStorage::Owned(_) => None,
            DatasetStorage::Read(source) => Some(source.binding()),
        }
    }
}
impl DomainBindings<GpuDataset> {
    /// 冻结选中存储并保留原域关系；后续只读别名仍指向同一物理所有者。
    /// 已冻结的选中绑定保留当前最后使用点。
    pub fn freeze(self, bindings: &[usize]) -> Result<Self> {
        self.freeze_with(bindings, |data| {
            Ok(match &*data.storage {
                DatasetStorage::Owned(_) => data.freeze().into_binding(),
                DatasetStorage::Read(_) => data,
            })
        })
    }
}
pub type ViewBinding<'a> = crate::ViewBinding<'a, ReadDataset>;
impl ReadDataset {
    /// 查询同一冻结物理存储，不新增GPU页、传输或资源持有。
    pub fn memory(&self) -> GpuDatasetMemory {
        self.0.memory()
    }
    /// 将同一冻结物理存储直接交给原生read dataset绑定；不创建GPU记录、页表或传输。
    pub fn binding(&self) -> GpuDataset {
        self.clone().into_binding()
    }

    fn into_binding(self) -> GpuDataset {
        GpuDataset {
            storage: ManuallyDrop::new(DatasetStorage::Read(self)),
            last_use: None,
        }
    }

    /// 原存储的物理记录容量；GPU有效前缀仍由其域关系持有。
    pub fn count(&self) -> u32 {
        self.0.count()
    }
    pub fn bytes(&self) -> u64 {
        self.0.bytes()
    }
    pub fn allocated_bytes(&self) -> u64 {
        self.0.allocated_bytes()
    }
    pub fn page_count(&self) -> usize {
        self.0.page_count()
    }
}
impl GpuDataset {
    fn into_readback_layout(self) -> HostDatasetLayout {
        // The consuming readback takes both fields and replaces the normal Drop path.
        let mut owner = ManuallyDrop::new(self);
        let execution = owner.last_use.take();
        let storage = unsafe { ManuallyDrop::take(&mut owner.storage) };
        let (layout, resources) = storage.into_retirement();
        resources.retire(execution.as_ref());
        layout.expect("the readback consumed an owned dataset")
    }
    pub(crate) fn storage_address(&self) -> u64 {
        self.page_array_address() - u64::from(blanguage::spirv::BINDING_BYTES)
    }
    /// 借用同一物理存储的原类型；记录步幅和实际绑定分别查询。
    pub fn layout(&self) -> &Ty {
        &self.ty
    }
    pub fn stride(&self) -> u32 {
        self.stride
    }
    /// 仅比较当前借用中同一个原GpuStorage，不按页／内存块或外层绑定去重。
    pub fn same_storage(&self, other: &Self) -> bool {
        std::ptr::eq(&**self, &**other)
    }
    /// 枚举原Views的真实边；不下载记录、不解析设备地址或克隆Rc。
    pub fn view_bindings(&self) -> impl ExactSizeIterator<Item = GpuDatasetView<'_>> {
        self.views.bindings.iter().map(|edge| {
            let (record, offset) = edge.coordinate(self.stride);
            GpuDatasetView { record, offset, source: &self.views.sources[edge.source].0 }
        })
    }
    /// 观察本绑定保留的原点；无本地使用时沿原冻结来源。
    /// None仅表示无保留点；不证明初始化、设备空闲或其他只读别名已完成。
    /// 原Execution可清理已完成资源，本查询不等待、提交或清除最后使用点。
    pub fn last_use(&self) -> Result<Option<GpuDatasetUse>> {
        let Some(execution) = self.dependency() else { return Ok(None); };
        let complete = execution.is_complete()?;
        Ok(Some(GpuDatasetUse {
            device: execution.point.inner.owner.device as usize,
            sequence: execution.point.sequence,
            complete,
        }))
    }
    /// 读取原buffer／分页／绑定区间；不等待GPU、读回载荷或改变拥有关系。
    pub fn memory(&self) -> GpuDatasetMemory {
        let mut buffers = vec![self.allocation.memory_info(GpuBufferRole::BindingTable)];
        for (index, (page, range)) in self.logical_pages().enumerate() {
            buffers.push(page.memory_info(GpuBufferRole::DataPage {
                index,
                logical_offset: range.start,
                logical_bytes: range.end - range.start,
            }));
        }
        if let Some(pointers) = self.instances.as_ref().and_then(|input| input.pointers.as_ref()) {
            buffers.push(pointers.memory_info(GpuBufferRole::InstancePointers));
        }
        GpuDatasetMemory {
            device: self.allocation.inner.owner.device as usize,
            logical_bytes: self.bytes(),
            buffers,
        }
    }
    pub fn freeze(self) -> ReadDataset {
        if let DatasetStorage::Read(source) = &*self.storage {
            return source.clone();
        }
        ReadDataset(Rc::new(self))
    }
    fn dependency(&self) -> Option<&Rc<Execution>> {
        self.last_use.as_ref().map(DatasetUse::execution).or_else(|| match &*self.storage {
            DatasetStorage::Owned(_) => None,
            DatasetStorage::Read(source) => source.0.dependency(),
        })
    }
    fn used_by_image_copy(&mut self, execution: Rc<Execution>) {
        // The copy retains its actual pages. A pending earlier binding still owns its other resources.
        let binding = match &self.last_use {
            Some(DatasetUse::Binding(previous)) => Rc::downgrade(previous),
            Some(DatasetUse::ImageCopy { binding, .. }) => binding.clone(),
            None => std::rc::Weak::new(),
        };
        self.last_use = Some(DatasetUse::ImageCopy { execution, binding });
    }
    fn owned_storage(&mut self) -> Result<&mut GpuStorage> {
        match &mut *self.storage {
            DatasetStorage::Owned(storage) => Ok(storage),
            DatasetStorage::Read(_) => Err(error("只读物理存储不能由原生接口改写")),
        }
    }
    pub fn page_count(&self) -> usize {
        self.pages.len()
    }
    /// 各实际buffer的Vulkan需求大小之和，不是共享VkDeviceMemory块的去重总额。
    pub fn allocated_bytes(&self) -> u64 {
        self.allocation.range_bytes()
            + self.pages.iter().map(|page| page.range_bytes()).sum::<u64>()
            + self
                .instances
                .as_ref()
                .and_then(|input| input.pointers.as_ref())
                .map_or(0, Allocation::range_bytes)
    }
    fn page_records(&self) -> u32 {
        blanguage::spirv::PAGE_BYTES / self.stride
    }
    fn logical_pages(&self) -> impl Iterator<Item = (&Rc<Allocation>, std::ops::Range<u64>)> {
        let bytes = self.bytes();
        let page_bytes = if self.pages.len() > 1 {
            u64::from(self.page_records()) * u64::from(self.stride)
        } else {
            bytes
        };
        self.pages.iter().enumerate().map(move |(index, page)| {
            let start = index as u64 * page_bytes;
            (page, start..(start + page_bytes).min(bytes))
        })
    }
    fn new(inner: Rc<Inner>, ty: Ty, stride: u32, count: u32) -> Result<Self> {
        let (usage, alignment) = if inner.ray.is_some() {
            (ray::BUILD_INPUT_READ_ONLY, 4)
        } else {
            (0, 1)
        };
        Self::allocate(inner, ty, stride, count, usage, alignment)
    }
    fn allocate(
        inner: Rc<Inner>,
        ty: Ty,
        stride: u32,
        count: u32,
        extra_usage: u32,
        alignment: u64,
    ) -> Result<Self> {
        let (allocation, pages) =
            PagedBuffer::allocate(inner, stride, count, extra_usage, alignment.max(u64::from(ty.align)))?;
        Ok(Self {
            storage: ManuallyDrop::new(DatasetStorage::Owned(GpuStorage {
                allocation,
                pages,
                ty,
                stride,
                count,
                producer: Usage::Transfer,
                views: Views::default(),
                instances: None,
            })),
            last_use: None,
        })
    }
    pub fn count(&self) -> u32 {
        self.count
    }
    pub fn bytes(&self) -> u64 {
        self.stride as u64 * self.count as u64
    }
}
struct PagedBuffer {
    table: Allocation,
    pages: Vec<Allocation>,
}
impl PagedBuffer {
    fn words(inner: Rc<Inner>, count: u32, words: u32) -> Result<Self> {
        let alignment = match words {
            1 => 4,
            2 => 8,
            _ => 16,
        };
        Self::new(inner, 4 * words, count, 0, alignment)
    }
    fn new(
        inner: Rc<Inner>,
        stride: u32,
        count: u32,
        extra_usage: u32,
        alignment: u64,
    ) -> Result<Self> {
        let (table, pages) = Self::allocate(inner, stride, count, extra_usage, alignment)?;
        Ok(Self { table, pages })
    }
    fn allocate<Page: From<Allocation> + std::borrow::Borrow<Allocation>>(
        inner: Rc<Inner>,
        stride: u32,
        count: u32,
        extra_usage: u32,
        alignment: u64,
    ) -> Result<(Allocation, Vec<Page>)> {
        let mut pages = Vec::new();
        let mut remaining = u64::from(count) * u64::from(stride);
        while remaining > 0 {
            let capacity = blanguage::spirv::PAGE_BYTES / stride;
            if capacity == 0 {
                return Err(error("GPU 页寻址要求单条记录能容纳于一个物理页"));
            }
            let bytes = remaining.min(u64::from(capacity) * u64::from(stride));
            pages.push(Allocation::new(
                inner.clone(),
                bytes,
                0x20023 | extra_usage,
                1,
                alignment,
            )?.into());
            remaining -= bytes;
        }
        let table = Self::table(inner, &pages, stride)?;
        Ok((table, pages))
    }
    fn table(inner: Rc<Inner>, pages: &[impl std::borrow::Borrow<Allocation>], stride: u32) -> Result<Allocation> {
        let header = u64::from(blanguage::spirv::BINDING_BYTES);
        let table = Allocation::new(inner, header + pages.len() as u64 * 8, 0x20020, 6, 8)?;
        let address = table.address() + header;
        let mapped = table.mapping()?;
        // The new mapped range holds the header followed by one address per live page.
        unsafe {
            mapped.cast::<[u32; 4]>().write(binding_header(address, stride, 0));
            let entries = mapped.add(header as usize).cast::<[u32; 2]>();
            for (index, page) in pages.iter().enumerate() {
                let address = page.borrow().address();
                entries.add(index).write([address as u32, (address >> 32) as u32]);
            }
        }
        Ok(table)
    }
    fn descriptor(&self) -> VkDescriptorBufferInfo {
        self.table.descriptor()
    }
}
fn binding_header(pages: u64, stride: u32, offset: u32) -> [u32; 4] {
    [pages as u32, (pages >> 32) as u32, stride, offset]
}
type CreateVkBuffer =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut VkBuffer) -> i32;
type BufferRequirements = unsafe extern "system" fn(VkDevice, *const c_void, *mut c_void);
type BufferAddressFor = unsafe extern "system" fn(VkDevice, *const c_void) -> u64;
type AllocateVkMemory = unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut VkDeviceMemory) -> i32;
type MapVkMemory = unsafe extern "system" fn(VkDevice, VkDeviceMemory, u64, u64, u32, *mut *mut c_void) -> i32;
type BindVkBuffer = unsafe extern "system" fn(VkDevice, VkBuffer, VkDeviceMemory, u64) -> i32;
type DestroyVkBufferMemory = unsafe extern "system" fn(VkDevice, u64, *const c_void);
type UnmapVkMemory = unsafe extern "system" fn(VkDevice, VkDeviceMemory);

#[repr(C)]
#[derive(Default)]
struct BufferPool {
    first: *mut c_void,
    last: *mut c_void,
}

#[repr(C)]
struct BufferRange {
    block: *mut c_void,
    offset: u64,
    bytes: u64,
}

#[repr(C)]
struct BufferMemoryInfo {
    memory: VkDeviceMemory,
    allocation_bytes: u64,
    memory_type: u32,
    properties: u32,
    heap: u32,
}

#[repr(C)]
struct BufferRequest {
    bytes: u64,
    alignment: u64,
    limit: u64,
    limited: u32,
    usage: u32,
    properties: u32,
}

#[repr(C)]
struct MemoryHeapInfo {
    properties: u32,
    index: u32,
    size: u64,
}

#[repr(u32)]
enum BufferFailure {
    None,
    Limit,
    Buffer,
    MemoryType,
    Allocate,
    Map,
    Bind,
}

#[repr(C)]
struct BufferStart {
    buffer: VkBuffer,
    size: u64,
    range: BufferRange,
    failure: BufferFailure,
    status: i32,
    memory_type: u32,
    allocation_bytes: u64,
    heap: MemoryHeapInfo,
}

#[repr(C)]
struct BufferRelease {
    destroy_buffer: DestroyVkBufferMemory,
    free_memory: DestroyVkBufferMemory,
    unmap: UnmapVkMemory,
}

impl BufferRelease {
    fn from_device(inner: &Inner) -> Self {
        let driver = &inner.functions;
        Self { destroy_buffer: driver.vkDestroyBuffer, free_memory: driver.vkFreeMemory,
            unmap: driver.vkUnmapMemory }
    }
}

#[repr(C)]
struct BufferDriver {
    create_buffer: CreateVkBuffer,
    requirements: BufferRequirements,
    allocate: AllocateVkMemory,
    map: MapVkMemory,
    bind: BindVkBuffer,
    release: BufferRelease,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_buffers::capture_device_memory"]
    fn capture_device_memory(physical: VkPhysicalDevice, query: QueryMemoryProperties) -> *mut c_void;
    #[link_name = "blink.windows.vulkan_buffers::release_device_memory"]
    fn release_device_memory(memory: *mut c_void);
    #[link_name = "blink.windows.vulkan_buffers::copy_buffer_region"]
    fn copy_buffer_region(
        commands: VkCommandBuffer,
        copy: unsafe extern "system" fn(VkCommandBuffer, VkBuffer, VkBuffer, u32, *const c_void),
        source: VkBuffer, target: VkBuffer, source_offset: u64, target_offset: u64, bytes: u64,
    );
    #[link_name = "blink.windows.vulkan_buffers::create_buffer"]
    fn create_buffer(pool: *mut BufferPool, device: VkDevice, request: BufferRequest,
        memory: *const c_void, driver: BufferDriver) -> BufferStart;
    #[link_name = "blink.windows.vulkan_buffers::buffer_memory_info"]
    fn buffer_memory_info(range: *const BufferRange, memory: *const c_void) -> BufferMemoryInfo;
    #[link_name = "blink.windows.vulkan_buffers::buffer_mapping"]
    fn buffer_mapping(range: *const BufferRange) -> *mut u8;
    #[link_name = "blink.windows.vulkan_buffers::memory_heap_budget"]
    fn memory_heap_budget(physical: VkPhysicalDevice, query: QueryMemoryProperties,
        rows: *mut MemoryHeapBudgetRow) -> u32;
    #[link_name = "blink.windows.vulkan_buffers::buffer_device_address"]
    fn buffer_device_address(device: VkDevice, buffer: VkBuffer, query: BufferAddressFor) -> u64;
    #[link_name = "blink.windows.vulkan_buffers::release_buffer"]
    fn release_buffer(pool: *mut BufferPool, device: VkDevice, buffer: VkBuffer, range: *const BufferRange,
        driver: BufferRelease);
}

#[derive(Clone, Debug)]
pub struct MemoryHeapBudget {
    pub device_local: bool,
    pub size: u64,
    pub budget: u64,
    pub usage: u64,
}
#[derive(Clone, Debug)]
pub struct MemoryBudget {
    pub heaps: Vec<MemoryHeapBudget>,
}

type QueryMemoryProperties = unsafe extern "system" fn(VkPhysicalDevice, *mut c_void);

#[repr(C)]
#[derive(Clone, Copy)]
struct MemoryHeapBudgetRow {
    device_local: u32,
    size: u64,
    budget: u64,
    usage: u64,
}

struct Allocation {
    inner: Rc<Inner>,
    buffer: VkBuffer,
    memory: BufferRange,
    size: u64,
}
impl Allocation {
    fn memory_info(&self, role: GpuBufferRole) -> GpuBufferMemory {
        let memory = unsafe { buffer_memory_info(&self.memory, self.inner.owner.memory) };
        GpuBufferMemory {
            role,
            buffer: self.buffer,
            buffer_bytes: self.size,
            memory: memory.memory,
            memory_offset: self.memory.offset,
            range_bytes: self.memory.bytes,
            allocation_bytes: memory.allocation_bytes,
            memory_type: memory.memory_type,
            memory_properties: memory.properties,
            heap_index: memory.heap,
        }
    }
    fn descriptor(&self) -> VkDescriptorBufferInfo {
        VkDescriptorBufferInfo { buffer: self.buffer, offset: 0, range: self.size }
    }
    fn address(&self) -> u64 {
        unsafe { buffer_device_address(self.inner.owner.device, self.buffer,
            self.inner.functions.vkGetBufferDeviceAddress) }
    }
    fn new(inner: Rc<Inner>, bytes: u64, usage: u32, flags: u32, alignment: u64) -> Result<Self> {
        let limit = inner.max_buffer_size.unwrap_or_default();
        let request = BufferRequest { bytes, alignment, limit,
            limited: u32::from(inner.max_buffer_size.is_some()), usage, properties: flags };
        let f = &inner.functions;
        let driver = BufferDriver { create_buffer: f.vkCreateBuffer, requirements: f.vkGetBufferMemoryRequirements2,
            allocate: f.vkAllocateMemory, map: f.vkMapMemory, bind: f.vkBindBufferMemory,
            release: BufferRelease::from_device(&inner) };
        let value = unsafe { create_buffer(inner.buffer_memory.get(), inner.owner.device, request, inner.owner.memory, driver) };
        match value.failure {
            BufferFailure::None => (),
            BufferFailure::Limit => return Err(error(format!(
                "VkBuffer 请求 {} 字节超过设备 maxBufferSize={limit}，usage={usage:#x}", value.size
            ))),
            BufferFailure::Buffer => check(value.status, "vkCreateBuffer")?,
            BufferFailure::MemoryType => return Err(error(format!("目标设备缺少内存类型 flags={flags:#x}"))),
            BufferFailure::Allocate => return Err(error(format!(
                "vkAllocateMemory 返回 VkResult {}：block_bytes={} memory_type={} properties={:#x} heap={} heap_bytes={}",
                value.status, value.allocation_bytes, value.memory_type, value.heap.properties, value.heap.index,
                value.heap.size
            ))),
            BufferFailure::Map => check(value.status, "vkMapMemory(buffer block)")?,
            BufferFailure::Bind => check(value.status, "vkBindBufferMemory")?,
        }
        Ok(Self { inner, buffer: value.buffer, memory: value.range, size: value.size })
    }
    fn range_bytes(&self) -> u64 {
        self.memory.bytes
    }
    fn mapping(&self) -> Result<*mut u8> {
        let mapped = unsafe { buffer_mapping(&self.memory) };
        std::ptr::NonNull::new(mapped).map(std::ptr::NonNull::as_ptr)
            .ok_or_else(|| error("只能映射 host-visible 数据传输内存"))
    }
    fn write_with<T: Copy>(&self, words: &[T], encode: impl FnOnce(&mut [u32])) -> Result<()> {
        let pointer = self.mapping()?.cast::<u32>();
        let bytes = std::mem::size_of_val(words);
        unsafe {
            std::ptr::copy_nonoverlapping(words.as_ptr().cast::<u8>(), pointer.cast(), bytes);
            std::ptr::write_bytes(pointer.cast::<u8>().add(bytes), 0, bytes.div_ceil(4) * 4 - bytes);
            encode(std::slice::from_raw_parts_mut(pointer, bytes.div_ceil(4)));
        }
        Ok(())
    }
    fn read_with<T>(&self, read: impl FnOnce(*const u8) -> T) -> Result<T> {
        let value = read(self.mapping()?);
        Ok(value)
    }
}
impl Drop for Allocation {
    fn drop(&mut self) {
        unsafe { release_buffer(self.inner.buffer_memory.get(), self.inner.owner.device, self.buffer, &self.memory,
            BufferRelease::from_device(&self.inner)); }
    }
}
#[derive(Clone, Copy)]
enum TerminalPipeline {
    Canonical,
    Alternate(VkPipeline),
}

struct StagePipelines {
    main: VkPipeline,
    tail: Option<VkPipeline>,
    scan_add: Option<VkPipeline>,
    finish: Option<VkPipeline>,
    dispatch: Option<prefix::Preparation>,
    selector: Option<VkPipeline>,
    sort: Vec<VkPipeline>,
    segmented_single_group: Option<VkPipeline>,
    terminal_scans: [Option<TerminalPipeline>; 2],
}
impl StagePipelines {
    fn segmented_single_group(&self, count: u32) -> Option<VkPipeline> {
        (scan::groups(count) == 1).then_some(self.segmented_single_group).flatten()
    }

    fn scan_terminal(&self, count: u32) -> Option<TerminalPipeline> {
        self.terminal_scans[usize::from(scan::groups(count) > 1)]
    }

}

// The compute bind point belongs to this recording of one compiled layout.
struct ComputeCommands<'a> {
    commands: &'a Commands,
    layout: VkPipelineLayout,
    pipeline: Cell<Option<VkPipeline>>,
    set: Cell<Option<VkDescriptorSet>>,
}
impl<'a> ComputeCommands<'a> {
    fn new(commands: &'a Commands, layout: VkPipelineLayout) -> Self {
        Self { commands, layout, pipeline: Cell::new(None), set: Cell::new(None) }
    }

    fn bind_pipeline(&self, pipeline: VkPipeline) {
        if self.pipeline.replace(Some(pipeline)) == Some(pipeline) {
            return;
        }
        unsafe {
            (self.inner.functions.vkCmdBindPipeline)(self.raw(), 1, pipeline);
        }
    }

    fn bind_set(&self, set: VkDescriptorSet) {
        if self.set.replace(Some(set)) == Some(set) {
            return;
        }
        unsafe {
            (self.inner.functions.vkCmdBindDescriptorSets)(
                self.raw(), 1, self.layout, 0, 1, &set, 0, null(),
            );
        }
    }
}
impl std::ops::Deref for ComputeCommands<'_> {
    type Target = Commands;

    fn deref(&self) -> &Commands {
        self.commands
    }
}

type CreateVulkanObject =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut u64) -> i32;
type DestroyVulkanObject = unsafe extern "system" fn(VkDevice, u64, *const c_void);
type CreatePipelines =
    unsafe extern "system" fn(VkDevice, u64, u32, *const c_void, *const c_void, *mut VkPipeline) -> i32;

#[repr(C)]
struct PipelineLayoutInput<'a> {
    textures: TextureBindings<'a>,
    buffers: usize,
    accelerations: usize,
    auxiliary: usize,
    push_bytes: u32,
}

#[repr(C)]
struct ShaderWords {
    words: *const u32,
    count: usize,
}

impl ShaderWords {
    fn from_slice(words: &[u32]) -> Self {
        Self { words: words.as_ptr(), count: words.len() }
    }

    fn optional(words: Option<&[u32]>) -> Self {
        words.map_or(Self { words: null(), count: 0 }, Self::from_slice)
    }
}

#[repr(C)]
struct SortShader { source: ShaderWords, ranks: u32 }

unsafe extern "C" fn sort_shader(source: *const c_void, index: usize) -> SortShader {
    let shader = unsafe { &*source.cast::<ShaderCode>().add(index) };
    SortShader { source: ShaderWords::from_slice(&shader.words), ranks: u32::from(shader.ranks) }
}

#[repr(C)]
struct TerminalShader { source: ShaderWords, canonical: u32 }

#[repr(C)]
struct StageShaders {
    main: ShaderWords,
    tail: ShaderWords,
    scan_add: ShaderWords,
    finish: ShaderWords,
    dispatch: ShaderWords,
    selector: ShaderWords,
    segmented_single_group: ShaderWords,
    terminals: [TerminalShader; 2],
    sort_sources: *const c_void,
    sort_count: usize,
    sort_shader: unsafe extern "C" fn(*const c_void, usize) -> SortShader,
    continuation_bytes: u64,
    continuation_id: u32,
    packed_dispatch: u32,
    selection: u32,
    stable_sort: u32,
}

#[repr(C)]
struct LayoutDriver {
    create_set_layout: CreateVulkanObject,
    create_pipeline_layout: CreateVulkanObject,
    destroy_set_layout: DestroyVulkanObject,
}

#[repr(C)]
struct ShaderDriver {
    create_shader: CreateVulkanObject,
    destroy_shader: DestroyVulkanObject,
    create_pipeline: CreatePipelines,
}

#[repr(C)]
struct PipelineRelease {
    destroy_pipeline: DestroyVulkanObject,
    destroy_pipeline_layout: DestroyVulkanObject,
    destroy_set_layout: DestroyVulkanObject,
}

#[repr(C)]
struct PipelineLayoutResult {
    owner: *mut c_void,
    set_layout: VkDescriptorSetLayout,
    layout: VkPipelineLayout,
    failure: u32,
    status: i32,
}

#[repr(C)]
struct TerminalHandle {
    pipeline: VkPipeline,
    canonical: u32,
}

#[repr(C)]
struct StagePipelineResult {
    fixed: [VkPipeline; 6],
    segmented_single_group: VkPipeline,
    terminal: [TerminalHandle; 2],
    failure: u32,
    status: i32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_pipelines::create_pipeline_layout"]
    fn start_pipeline_layout(
        device: VkDevice,
        input: PipelineLayoutInput<'_>,
        driver: LayoutDriver,
    ) -> PipelineLayoutResult;
    #[link_name = "blink.windows.vulkan_pipelines::create_stage_pipelines"]
    fn create_stage_pipelines(owner: NonNull<c_void>, stage: StageShaders, sort_output: *mut VkPipeline,
        driver: ShaderDriver) -> StagePipelineResult;
    #[link_name = "blink.windows.vulkan_pipelines::release_pipelines"]
    fn release_pipelines(owner: NonNull<c_void>, release: PipelineRelease);
}

fn check_pipeline(failure: u32, status: i32) -> Result<()> {
    let call = match failure {
        0 => return Ok(()),
        1 => return Err(error("无法分配 Vulkan 管线记录")),
        2 => "vkCreateDescriptorSetLayout",
        3 => "vkCreatePipelineLayout",
        4 => "vkCreateShaderModule",
        5 => "vkCreateComputePipelines",
        _ => unreachable!(),
    };
    check(status, call)
}

struct NativePipelines {
    owner: NonNull<c_void>,
    set_layout: VkDescriptorSetLayout,
    layout: VkPipelineLayout,
}

impl NativePipelines {
    fn new(inner: &Inner, program: &Program, auxiliary: usize) -> Result<Self> {
        let input = PipelineLayoutInput {
            textures: TextureBindings::new(program.textures()),
            buffers: program.buffers().len(),
            accelerations: program.accelerations().len(),
            auxiliary,
            push_bytes: program.uniform_bytes(),
        };
        let functions = &inner.functions;
        let driver = LayoutDriver {
            create_set_layout: functions.vkCreateDescriptorSetLayout,
            create_pipeline_layout: functions.vkCreatePipelineLayout,
            destroy_set_layout: functions.vkDestroyDescriptorSetLayout,
        };
        let started = unsafe { start_pipeline_layout(inner.owner.device, input, driver) };
        check_pipeline(started.failure, started.status)?;
        let owner = NonNull::new(started.owner).expect("Vulkan pipeline layout owner");
        Ok(Self { owner, set_layout: started.set_layout, layout: started.layout })
    }

    fn stage(
        &self,
        inner: &Inner,
        program: &Program,
        layout: &ExecutionStage,
        source: &StageCode,
    ) -> Result<StagePipelines> {
        let entries = source.additional_shaders(program, layout);
        let packed = source.dispatch.as_deref().is_some_and(prefix::packed);
        let shaders = StageShaders {
            main: ShaderWords::from_slice(&source.main),
            tail: ShaderWords::optional(source.tail.as_deref()),
            scan_add: ShaderWords::optional(source.scan_add.as_deref()),
            finish: ShaderWords::optional(source.finish.as_ref().map(|(_, words)| words.as_slice())),
            dispatch: ShaderWords::optional(source.dispatch.as_deref()),
            selector: ShaderWords::optional(source.selector.as_deref()),
            segmented_single_group: ShaderWords::optional(entries.segmented_single_group.map(|shader| shader.words.as_slice())),
            terminals: entries.terminal_scans.map(|terminal| match terminal {
                None => TerminalShader { source: ShaderWords::optional(None), canonical: 0 },
                Some(TerminalScan::Canonical) => TerminalShader { source: ShaderWords::optional(None), canonical: 1 },
                Some(TerminalScan::Alternate(shader)) =>
                    TerminalShader { source: ShaderWords::from_slice(&shader.words), canonical: 0 },
            }),
            sort_sources: entries.sort.as_ptr().cast(),
            sort_count: entries.sort.len(),
            sort_shader,
            continuation_bytes: DISPATCH_RECORD_BYTES as u64,
            continuation_id: DISPATCH_CONTINUATION_SPEC_ID,
            packed_dispatch: u32::from(packed),
            selection: u32::from(layout.selection.is_some()),
            stable_sort: u32::from(matches!(layout.operation, Operation::StableSort(_))),
        };
        let functions = &inner.functions;
        let driver = ShaderDriver {
            create_shader: functions.vkCreateShaderModule,
            destroy_shader: functions.vkDestroyShaderModule,
            create_pipeline: functions.vkCreateComputePipelines,
        };
        let mut sort = Vec::with_capacity(entries.sort.len());
        let created = unsafe { create_stage_pipelines(self.owner, shaders, sort.as_mut_ptr(), driver) };
        check_pipeline(created.failure, created.status)?;
        unsafe { sort.set_len(entries.sort.len()); }
        let [main, tail, scan_add, finish, dispatch, selector] = created.fixed;
        let present = |pipeline| (pipeline != 0).then_some(pipeline);
        Ok(StagePipelines {
            main,
            tail: present(tail),
            scan_add: present(scan_add),
            finish: present(finish),
            dispatch: present(dispatch).map(|pipeline| prefix::Preparation { pipeline, packed }),
            selector: present(selector),
            sort,
            segmented_single_group: present(created.segmented_single_group),
            terminal_scans: created.terminal.map(|value| {
                if value.canonical != 0 { Some(TerminalPipeline::Canonical) }
                else { present(value.pipeline).map(TerminalPipeline::Alternate) }
            }),
        })
    }
    fn release(self, inner: &Inner) {
        let functions = &inner.functions;
        let release = PipelineRelease {
            destroy_pipeline: functions.vkDestroyPipeline,
            destroy_pipeline_layout: functions.vkDestroyPipelineLayout,
            destroy_set_layout: functions.vkDestroyDescriptorSetLayout,
        };
        unsafe { release_pipelines(self.owner, release) };
    }
}

struct Compiled {
    inner: Rc<Inner>,
    program: std::sync::Arc<Program>,
    set_layout: VkDescriptorSetLayout,
    layout: VkPipelineLayout,
    stages: Vec<StagePipelines>,
    native: Option<NativePipelines>,
}

impl Drop for Compiled {
    fn drop(&mut self) {
        if let Some(pipelines) = self.native.take() {
            pipelines.release(&self.inner);
        }
    }
}
struct Scratch {
    buffers: Vec<PagedBuffer>,
    arguments: Option<PagedBuffer>,
    sorting: Option<sort::Storage>,
}
struct ComputeResources {
    _compiled: Rc<Compiled>,
    _accelerations: Vec<Acceleration>,
    _texture_views: Vec<Rc<texture::ImageView>>,
    _scratch: Vec<Scratch>,
    _binding_parameters: Option<Allocation>,
}
struct ScratchUse {
    stage: usize,
    slot: usize,
    reused: bool,
    prepare_map: bool,
}
#[derive(Clone)]
pub struct GpuProgram {
    compiled: Rc<Compiled>,
    partition_elements: NonZeroU32,
    capture_timestamps: bool,
}
#[derive(Clone)]
pub struct GpuTemplate {
    code: GpuProgram,
}
pub struct Bindings<D = Vec<GpuDataset>> {
    pub datasets: D,
    pub accelerations: Vec<Acceleration>,
    pub textures: Vec<TextureInput>,
}
impl From<Vec<GpuDataset>> for Bindings {
    fn from(datasets: Vec<GpuDataset>) -> Self {
        Self {
            datasets,
            accelerations: Vec::new(),
            textures: Vec::new(),
        }
    }
}
impl From<Bindings> for Bindings<DomainBindings<GpuDataset>> {
    fn from(raw: Bindings) -> Self {
        Self {
            datasets: raw.datasets.into(),
            accelerations: raw.accelerations,
            textures: raw.textures,
        }
    }
}
impl From<Vec<GpuDataset>> for Bindings<DomainBindings<GpuDataset>> {
    fn from(datasets: Vec<GpuDataset>) -> Self {
        Self {
            datasets: datasets.into(),
            accelerations: Vec::new(),
            textures: Vec::new(),
        }
    }
}
impl From<DomainBindings<GpuDataset>> for Bindings<DomainBindings<GpuDataset>> {
    fn from(datasets: DomainBindings<GpuDataset>) -> Self {
        Self {
            datasets,
            accelerations: Vec::new(),
            textures: Vec::new(),
        }
    }
}
impl GpuProgram {
    pub fn program(&self) -> &Program {
        &self.compiled.program
    }
    fn load_image<P>(inner: Rc<Inner>, image: &blanguage::spirv::ProgramImage<P>) -> Result<Self> {
        let program = image.program();
        let has_pipeline = !program.stages().is_empty();
        if program.requires_sort() && !inner.sorting {
            return Err(error(
                "排序程序必须以 Device::for_program 声明 subgroup 能力",
            ));
        }
        if program.requires_maximal_reconvergence() && !inner.maximal_reconvergence {
            return Err(error(
                "append 程序必须以 Device::for_program 声明 maximal reconvergence 能力",
            ));
        }
        if program.requirements().float64 && !inner.float64 {
            return Err(error("f64 程序必须以 Device::for_program 声明 shaderFloat64 能力"));
        }
        if program.requirements().integer8 && !inner.integer8 {
            return Err(error("8位整数程序须以Device::for_program声明设备能力"));
        }
        if program.requirements().integer16 && !inner.integer16 {
            return Err(error("16位整数程序须以Device::for_program声明设备能力"));
        }
        if program.requirements().atomic64 && !inner.atomic64 {
            return Err(error("64位dataset原子须以Device::for_program声明设备能力"));
        }
        if program.requirements().shared_atomic64 && !inner.shared_atomic64 {
            return Err(error("64位tile原子须以Device::for_program声明shared设备能力"));
        }
        if program.requirements().float64_preserve && !inner.float64_preserve {
            return Err(error("f64 运算需要设备支持64位 DenormPreserve 与 SignedZeroInfNanPreserve"));
        }
        let caps = program.subgroup_capabilities();
        if caps.extended_types && !inner.subgroup_extended_types {
            return Err(error("使用subgroup扩展类型的程序必须以Device::for_program声明所需能力"));
        }
        if program.requirements().float32_preserve && !inner.float32_preserve {
            return Err(error(
                "f32 运算需要设备支持 DenormPreserve 与 SignedZeroInfNanPreserve",
            ));
        }
        let required = subgroup_operation_mask(caps);
        if inner.subgroup_operations & required != required {
            return Err(error(format!(
                "GPU 不支持程序需要的 compute subgroup 操作：需要 {required:#x}，实际 {:#x}",
                inner.subgroup_operations
            )));
        }
        let acceleration_count = program.accelerations().len();
        if acceleration_count != 0 {
            let ray = inner
                .ray
                .as_ref()
                .ok_or_else(|| error("光线查询程序必须以 Device::for_program 声明设备能力"))?;
            if has_pipeline && (acceleration_count > ray.properties.per_stage as usize
                || acceleration_count > ray.properties.per_set as usize)
            {
                return Err(error("加速结构绑定数量超出设备能力"));
            }
        }
        if program.requires_ray_position_fetch() && !inner.position_fetch {
            return Err(error(
                "命中顶点查询必须以 Device::for_program 声明位置读取能力",
            ));
        }
        if program.requires_texture_indexing() && !inner.texture_indexing {
            return Err(error("纹理数组程序必须以 Device::for_program 声明设备能力"));
        }
        let auxiliary = program.auxiliary_buffers();
        if has_pipeline {
            let (demand, _) = device_demand(std::iter::once((program, auxiliary)));
            let limits = inner.properties.limits;
            let rejected = unsafe { reject_limits(demand, limits) };
            if rejected != 0 {
                let mut reason = String::new();
                unsafe {
                    write_rejection(rejected, demand, limits, 0, 0, 0, 0,
                        std::ptr::from_mut(&mut reason).cast(), device_label);
                }
                return Err(error(reason));
            }
        }
        let program = image.shared_program();
        let native = has_pipeline.then(|| NativePipelines::new(&inner, &program, auxiliary)).transpose()?;
        let mut out = Compiled {
            inner,
            program,
            set_layout: native.as_ref().map_or(0, |value| value.set_layout),
            layout: native.as_ref().map_or(0, |value| value.layout),
            stages: Vec::new(),
            native,
        };
        if let Some(native) = &out.native {
            for (stage, shader) in image.stages().iter().enumerate() {
                out.stages.push(native.stage(&out.inner, &out.program, &out.program.stages()[stage], shader)?);
            }
        }
        Ok(Self {
            compiled: Rc::new(out),
            partition_elements: NonZeroU32::MAX,
            capture_timestamps: false,
        })
    }
    /// 静态域分批提交；有效前缀域使用 64 线程对齐的 X 行分区，并在 Y/Z 维扩展。
    pub fn with_partition_elements(mut self, count: NonZeroU32) -> Self {
        self.partition_elements = count;
        self
    }
    /// 显式选择后续提交的GPU时间戳采集；默认关闭。
    pub fn with_timestamps(mut self, enabled: bool) -> Result<Self> {
        if enabled && self.compiled.inner.timestamp_bits == 0 {
            return Err(error("当前计算队列不支持GPU时间戳"));
        }
        self.capture_timestamps = enabled;
        Ok(self)
    }
    pub fn submit(
        &self,
        data: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
    ) -> Result<Submission> {
        self.submit_steps(data, values, NonZeroU32::MIN)
    }
    /// 多个时间步在一次设备提交中执行，步间数据保持驻留。
    pub fn submit_steps(
        &self,
        bindings: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
        steps: NonZeroU32,
    ) -> Result<Submission> {
        let Bindings {
            datasets,
            accelerations,
            textures,
        } = bindings.into();
        self.submit_owned(
            InputOwner {
                dependencies: DependencySources::default(),
                bindings: datasets,
                accelerations,
                textures,
            },
            values,
            steps,
        )
    }
    /// 同队列直接衔接，order 索引前项所有数据以及 additional 中依次追加的数据。
    pub fn submit_after(
        &self,
        previous: Submission,
        order: &[usize],
        additional: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
    ) -> Result<Submission> {
        self.submit_join([previous], order, additional, values)
    }
    /// 同队列多生产者汇合，order 索引各前项数据依次连接后再追加的新数据。
    pub fn submit_join(
        &self,
        previous: impl IntoIterator<Item = Submission>,
        order: &[usize],
        additional: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
    ) -> Result<Submission> {
        let extra = additional.into();
        let mut owner = InputOwner::after(
            previous,
            extra.accelerations,
            extra.textures,
            &self.compiled.inner,
        )?;
        for data in &extra.datasets.datasets {
            if let Some(used) = data.dependency() {
                if !Rc::ptr_eq(&used.point.inner, &self.compiled.inner) {
                    return Err(error("跨提交衔接必须属于同一设备队列"));
                }
                owner.dependencies.insert(used);
            }
        }
        owner.bindings.append(extra.datasets);
        owner.bindings.remap(order, Vec::new())?;
        self.submit_owned(owner, values, NonZeroU32::MIN)
    }
    fn submit_owned(
        &self,
        owner: InputOwner,
        values: &[Value],
        steps: NonZeroU32,
    ) -> Result<Submission> {
        let InputOwner { dependencies, mut bindings, accelerations, textures } = owner;
        let program = &self.compiled.program;
        let uniforms = arguments(program, bindings.datasets.iter()
            .map(|data| (&data.ty, data.count, Some(0))), values)?;
        let slots = StorageSlots::Direct;
        bindings::require(|slot| bindings.datasets.get(slot), &bindings.domains, program, slots)?;
        let completion = self.submit_mapped(&mut bindings.datasets, dependencies, &accelerations,
            textures, uniforms, steps, slots)?;
        bindings.completed(program);
        Ok(Submission { completion, bindings, accelerations })
    }

    fn submit_mapped<D: BorrowMut<GpuDataset>>(
        &self,
        datasets: &mut [D],
        mut dependencies: DependencySources,
        accelerations: &[Acceleration],
        textures: Vec<TextureInput>,
        mut uniforms: Vec<u32>,
        steps: NonZeroU32,
        slots: StorageSlots<'_>,
    ) -> Result<GpuCompletion> {
        let c = &self.compiled;
        let location = |i| slots.location(i);
        let physical = |i| location(i).0;
        if textures.len() != c.program.texture_count() {
            return Err(error("纹理数量与程序不一致"));
        }
        let mut row_word = c.program.texture_row_width_start() as usize / 4;
        let texture_bindings = c.program.textures().iter().flat_map(|binding| {
            std::iter::repeat_n(binding, binding.elements() as usize)
        });
        for (texture, binding) in textures.iter().zip(texture_bindings) {
            if !texture.belongs_to(&c.inner)
                || texture.dimension() != binding.dimension()
                || binding.format.is_some_and(|format| texture.format() != format)
                || (binding.writable() && !texture.can_bind_storage())
            {
                return Err(error("纹理维度、格式、用途或设备归属与程序不一致"));
            }
            if binding.writable() {
                uniforms[row_word] = texture.storage_row_width();
                row_word += 1;
            }
            dependencies.insert(texture.produced());
        }
        let data = DatasetProjection {
            owners: datasets,
            count: c.program.buffers().len(),
            physical,
        };
        for (dataset, binding) in data.iter().zip(c.program.buffers()) {
            if matches!(&*dataset.storage, DatasetStorage::Read(_))
                && binding.access != blanguage::ast::Access::Read
            {
                return Err(error("冻结的物理存储只能绑定read dataset"));
            }
        }

        if accelerations.len() != c.program.accelerations().len()
            || accelerations.iter().any(|a| !a.belongs_to(&c.inner))
        {
            return Err(error("加速资源的数量或设备归属与程序不一致"));
        }
        for acceleration in accelerations {
            dependencies.insert(acceleration.produced());
        }
        let mut resources: Vec<&ReadDataset> = Vec::new();
        let mut seen_sources = BTreeSet::new();
        let mut first_source = |source: &&ReadDataset| seen_sources.insert(Rc::as_ptr(&source.0) as usize);
        for d in data.owners.iter() {
            let d = d.borrow();
            if !Rc::ptr_eq(&c.inner, &d.allocation.inner) {
                return Err(error("数据集不属于程序的设备"));
            }
            let previous = d.dependency();
            if let Some(used) = previous {
                dependencies.insert(used);
            }
            if !d.views.sources.is_empty() && !previous.is_some_and(|used| used.uploads_dataset_graph()) {
                resources.extend(d.views.sources.iter().filter(&mut first_source));
            }
        }
        let mut resource_stage = 0;
        let mut resource_access = 0;
        while let Some(source) = resources.pop() {
            let previous = source.0.dependency();
            if let Some(used) = previous {
                dependencies.insert(used);
            } else if dependencies.is_empty() {
                resource_stage |= source.0.producer.stage();
                resource_access |= source.0.producer.access();
            }
            if !source.0.views.sources.is_empty() && !previous.is_some_and(|used| used.uploads_dataset_graph()) {
                resources.extend(source.0.views.sources.iter().filter(&mut first_source));
            }
        }
        let pending_inputs = dependencies.is_empty();
        let dependencies = if pending_inputs {
            Dependencies::default()
        } else {
            resource_stage = 0;
            resource_access = 0;
            dependencies.prepare()?
        };
        let f = &c.inner.functions;
        let device = c.inner.owner.device;
        let mut scratch = Vec::new();
        let mut binding_parameters = None;
        // 同一串行提交中，完成消费的同容量 where 工作区由后续阶段复用。
        let mut scratch_uses = Vec::new();
        let mut selected_storage = BTreeMap::<(u32, bool, usize), (usize, BTreeSet<usize>)>::new();
        // Each Count word and workgroup width owns one ordinary Map record.
        // The bool describes whether the current step already prepares it.
        let mut map_arguments = BTreeMap::<(usize, u64, u32), (usize, bool)>::new();
        let mut writable_image_slots = Vec::new();
        if c.program.has_writable_textures() {
            for binding in c.program.textures() {
                let writes = binding.kind == blanguage::ir::TextureBindingKind::Storage2D;
                writable_image_slots.extend(std::iter::repeat_n(writes, binding.elements() as usize));
            }
        }
        let stage_count = c.program.stages().len();
        let query_count = if self.capture_timestamps {
            u32::try_from(stage_count as u64 * 2 * steps.get() as u64)?
        } else { 0 };
        // Reductions and compact still publish an identity or a count for empty input.
        let stage_has_work = |stage: &blanguage::ir::ExecutionStage, count| {
            use blanguage::ir::Operation;
            count != 0 || !matches!(
                stage.operation,
                Operation::Map | Operation::StableSort(_)
                    | Operation::ScanExclusive(_) | Operation::CustomScan(_)
            )
        };
        let mut needs_root_set = false;
        let mut extra_sets = 0u64;
        for (i, stage) in c.program.stages().iter().enumerate() {
            let count = data[stage.domain].count;
            if !stage_has_work(stage, count) {
                continue;
            }
            let overlaps = stage.texture_slots.iter().copied().filter(|&slot| writable_image_slots[slot])
                .any(|output| stage.texture_slots.iter().copied().any(|slot| {
                    slot != output && textures[output].overlaps_mips(&textures[slot])
                }));
            if overlaps {
                return Err(error("同一 GPU 阶段中有写入的纹理绑定覆盖同一图像 mip"));
            }
            let map_prefix = stage.prefix.filter(|_| {
                stage.selection.is_none() && matches!(stage.operation, blanguage::ir::Operation::Map)
            });
            if let Some(prefix) = map_prefix {
                use std::collections::btree_map::Entry;
                let (binding, offset) = location(prefix.binding);
                let key = (binding, u64::from(offset) + u64::from(prefix.word), stage.workgroup_width());
                let (slot, reused, prepare_map) = match map_arguments.entry(key) {
                    Entry::Occupied(mut entry) => {
                        let (slot, prepared) = entry.get_mut();
                        (*slot, true, !std::mem::replace(prepared, true))
                    }
                    Entry::Vacant(entry) => {
                        let slot = scratch.len();
                        scratch.push(Scratch {
                            buffers: Vec::new(),
                            arguments: Some(prefix::allocate(c, i, count)?),
                            sorting: None,
                        });
                        entry.insert((slot, true));
                        extra_sets += 1;
                        (slot, false, true)
                    }
                };
                scratch_uses.push(ScratchUse { stage: i, slot, reused, prepare_map });
            }
            // The body writes after its preparation. An overlapping write ends
            // the current Count's use for all widths, including projected fields.
            if !map_arguments.is_empty() {
                for (&binding, regions) in &stage.write_regions {
                    let (binding, offset) = location(binding);
                    for &(start, end) in regions {
                        let start = (u64::from(offset) + u64::from(start)).saturating_sub(3);
                        let end = u64::from(offset) + u64::from(end);
                        for (_, (_, prepared)) in map_arguments.range_mut((binding, start, 0)..(binding, end, 0)) {
                            *prepared = false;
                        }
                    }
                }
            }
            if map_prefix.is_some() {
                continue;
            }
            if let Some(selection) = stage.selection {
                use std::collections::btree_map::Entry;
                let legacy_summary = c.stages[i].scan_terminal(count).is_none();
                let continuation = prefix::continuation_slot(c, i);
                let ((slot, sources), reused) = match selected_storage.entry((count, legacy_summary, continuation)) {
                    Entry::Occupied(entry) => (entry.into_mut(), true),
                    Entry::Vacant(entry) => {
                        let slot = scratch.len();
                        let mut temporary = selection::allocate(c, i, count)?;
                        temporary.arguments = Some(prefix::allocate(c, i, count)?);
                        scratch.push(temporary);
                        extra_sets += 2;
                        (entry.insert((slot, BTreeSet::new())), false)
                    }
                };
                let levels = scan::levels(count);
                if levels > 1 && sources.insert(selection.binding) {
                    extra_sets += ((levels - 1) * 2) as u64;
                }
                scratch_uses.push(ScratchUse { stage: i, slot: *slot, reused, prepare_map: false });
                continue;
            }
            let temporary = match stage.operation {
                blanguage::ir::Operation::Reduce(blanguage::ir::ReductionSpec {
                    ty: ref reduction_ty,
                    ..
                })
                | blanguage::ir::Operation::CustomReduce(blanguage::ir::ReductionLayout {
                    ty: ref reduction_ty,
                    ..
                }) => {
                    let size = scan::groups(count);
                    if size == 1 && stage.prefix.is_none() {
                        needs_root_set = true;
                    } else {
                        extra_sets += scan::levels(count) as u64;
                    }
                    if size > 1 {
                        let words = reduction_ty.size.div_ceil(4);
                        let mut buffers = vec![PagedBuffer::words(c.inner.clone(), size, words)?];
                        let second = scan::groups(size);
                        if second > 1 {
                            buffers.push(PagedBuffer::words(c.inner.clone(), second, words)?);
                        }
                        Some(Scratch {
                            buffers,
                            arguments: None,
                            sorting: None,
                        })
                    } else {
                        None
                    }
                }
                blanguage::ir::Operation::Compact(_) => {
                    extra_sets += scan::levels(count) as u64 * 2;
                    Some(compact::allocate(c, i, count)?)
                }
                blanguage::ir::Operation::ScanExclusive(ref s) => {
                    extra_sets += (scan::levels(count) * 2 - 1) as u64;
                    Some(scan::allocate(c, i, count, s.summary_words())?)
                }
                blanguage::ir::Operation::CustomScan(ref s) => {
                    extra_sets += (scan::levels(count) * 2 - 1) as u64;
                    Some(scan::allocate(c, i, count, s.summary_words())?)
                }
                blanguage::ir::Operation::SegmentedReduce(_)
                | blanguage::ir::Operation::CustomSegmentedReduce(_)
                    if c.stages[i].segmented_single_group(count).is_some() =>
                {
                    if stage.prefix.is_some() {
                        extra_sets += 1;
                    } else {
                        needs_root_set = true;
                    }
                    None
                }
                blanguage::ir::Operation::CustomSegmentedReduce(ref r) => {
                    extra_sets += (scan::levels(count) * 2 - 1) as u64;
                    Some(scan::allocate(c, i, count, r.summary_words())?)
                }
                blanguage::ir::Operation::SegmentedReduce(ref r) => {
                    extra_sets += (scan::levels(count) * 2 - 1) as u64;
                    Some(scan::allocate(c, i, count, r.summary_words())?)
                }
                blanguage::ir::Operation::StableSort(_) => {
                    let sorting = sort::allocate(c, i, count)?;
                    extra_sets += sorting.descriptor_count();
                    Some(Scratch {
                        buffers: Vec::new(),
                        arguments: None,
                        sorting: Some(sorting),
                    })
                }
                blanguage::ir::Operation::Map => {
                    needs_root_set = true;
                    None
                }
            };
            let temporary = if stage.prefix.is_some() {
                let mut temporary = temporary.unwrap_or(Scratch {
                    buffers: Vec::new(),
                    arguments: None,
                    sorting: None,
                });
                temporary.arguments = Some(prefix::allocate(c, i, count)?);
                Some(temporary)
            } else {
                temporary
            };
            if let Some(temporary) = temporary {
                scratch_uses.push(ScratchUse {
                    stage: i,
                    slot: scratch.len(),
                    reused: false,
                    prepare_map: false,
                });
                scratch.push(temporary);
            }
        }
        let sets = u32::try_from(u64::from(needs_root_set) + extra_sets)?;
        if sets == 0 && query_count == 0 {
            let execution = Execution::submit_fence(c.inner.clone(), dependencies)?;
            return Ok(GpuCompletion { execution, queries: None });
        }
        let mut commands = Commands::new(c.inner.clone())?;
        let mut pending_image_reads = BTreeSet::new();
        let mut pending_image_writes = BTreeSet::new();
        let mut accesses: Vec<_> = data.owners.iter().map(|dataset| BindingAccess {
            producer: dataset.borrow().producer,
            pending_read: false,
            pending_write: pending_inputs,
        }).collect();
        let used_bindings = unsafe {
            if sets != 0 && !pending_inputs {
                // 同队列完成交接独立于内存可见性。实际计算消费需要 RAW、WAW 与 WAR 屏障。
                let access = 0x60
                    | if accelerations.is_empty() {
                        0
                    } else {
                        0x200000
                    };
                commands.barrier(0x10000, 0x800, 0x10000, access);
            }
            let infos = if sets != 0 {
                commands.allocate_descriptor_pool(DescriptorRequest {
                    buffers: (data.len() + c.program.auxiliary_buffers()) as u64,
                    accelerations: accelerations.len() as u64,
                    textures: TextureBindings::new(c.program.textures()),
                    sets,
                })?;
                let bytes = u64::from(blanguage::spirv::BINDING_BYTES);
                let mut infos = Vec::<VkDescriptorBufferInfo>::with_capacity(data.len());
                let info_slots = &mut infos.spare_capacity_mut()[..data.len()];
                for (i, slot) in info_slots.iter_mut().enumerate() {
                    let (owner, offset) = location(i);
                    if offset == 0 {
                        let d: &GpuDataset = data.owners[owner].borrow();
                        slot.write(VkDescriptorBufferInfo {
                            buffer: d.allocation.buffer, offset: 0, range: bytes,
                        });
                    }
                }
                if let StorageSlots::Frame(arguments) = slots {
                    let fields = arguments.projected_fields();
                    let field_count = fields.clone().count();
                    if field_count != 0 {
                        let alignment = c.inner.properties.storage_alignment;
                        let step = bytes.div_ceil(alignment) * alignment;
                        let parameters = Allocation::new(c.inner.clone(), step * field_count as u64, 0x20, 6, 8)?;
                        let mapped = parameters.mapping()?;
                        for (index, group) in fields.enumerate() {
                            let (owner, offset) = location(group[0]);
                            let d: &GpuDataset = data.owners[owner].borrow();
                            let at = step * index as u64;
                            mapped.add(at as usize).cast::<[u32; 4]>()
                                .write(binding_header(d.page_array_address(), d.stride, offset));
                            let info = VkDescriptorBufferInfo { buffer: parameters.buffer, offset: at, range: bytes };
                            for &i in group {
                                info_slots[i].write(info);
                            }
                        }
                        binding_parameters = Some(parameters);
                    }
                }
                // Zero offsets and the Frame's nonzero field groups cover disjoint logical slots.
                infos.set_len(data.len());
                infos
            } else {
                Vec::new()
            };
            let mut descriptors = (sets != 0)
                .then(|| DescriptorWriter::new(&commands, c, &infos, accelerations, &textures))
                .transpose()?;
            let root_set = needs_root_set
                .then(|| descriptors.as_mut().unwrap().set(&[], None, None, None, None))
                .transpose()?;
            let selection_sets = selected_storage.into_iter().map(|(key, (slot, sources))| {
                selection::descriptors(descriptors.as_mut().unwrap(), &scratch[slot], key.0, sources)
                    .map(|sets| (slot, sets))
            }).collect::<Result<BTreeMap<_, _>>>()?;
            let map_sets = map_arguments.into_values().map(|(slot, _)| {
                let args = scratch[slot].arguments.as_ref().unwrap();
                descriptors.as_mut().unwrap().set(&[], None, Some(args.descriptor()), None, None)
                    .map(|set| (slot, set))
            }).collect::<Result<BTreeMap<_, _>>>()?;
            let mut sorting_sets = Vec::new();
            for usage in &scratch_uses {
                if let blanguage::ir::Operation::StableSort(sorting) =
                    &c.program.stages()[usage.stage].operation
                {
                    let storage = &scratch[usage.slot];
                    sorting_sets.push(sort::descriptors(
                        descriptors.as_mut().unwrap(),
                        sorting,
                        storage.sorting.as_ref().unwrap(),
                        storage.arguments.as_ref(),
                    )?);
                }
            }
            if self.capture_timestamps {
                let command = commands.raw();
                commands.queries.begin(&commands.inner, command, query_count)?;
            }
            let commands = ComputeCommands::new(&commands, c.layout);
            for step in 0..steps.get() {
                // Stage bindings and the order of set requests depend on fixed storage.
                // The device updates buffer contents and indirect counts between steps.
                if let Some(descriptors) = &mut descriptors {
                    descriptors.step(match step {
                        0 if steps.get() == 1 => DescriptorStep::Single,
                        0 => DescriptorStep::Capture,
                        _ => DescriptorStep::Reuse,
                    });
                }
                let mut uses = scratch_uses.iter().peekable();
                let mut sorting_sets = sorting_sets.iter();
                for (i, stage) in c.program.stages().iter().enumerate() {
                    let count = data[stage.domain].count;
                    let query = self.capture_timestamps
                        .then(|| (step as usize * stage_count + i) as u32 * 2);
                    if !stage_has_work(stage, count) {
                        if let Some(query) = query {
                            commands.queries.record(commands.raw(), query, f.vkCmdWriteTimestamp);
                            commands.queries.record(commands.raw(), query + 1, f.vkCmdWriteTimestamp);
                        }
                        continue;
                    }
                    let write_hazard = stage
                        .reads
                        .iter()
                        .chain(&stage.writes)
                        .any(|&b| accesses[physical(b)].pending_write);
                    let war = stage
                        .writes
                        .iter()
                        .any(|&b| accesses[physical(b)].pending_read);
                    let image_hazard = stage.texture_slots.iter().any(|&slot| {
                        let overlaps = |&other: &usize| textures[slot].overlaps_mips(&textures[other]);
                        pending_image_writes.iter().any(overlaps)
                            || (writable_image_slots[slot] && pending_image_reads.iter().any(overlaps))
                    });
                    if write_hazard || war || image_hazard || resource_stage != 0 {
                        let mut src = resource_stage | if war { 0x800 } else { 0 };
                        let mut access = resource_access | if war { 0x20 } else { 0 };
                        for binding in &mut accesses {
                            if binding.pending_write {
                                src |= binding.producer.stage();
                                access |= binding.producer.access();
                            }
                            binding.pending_read = false;
                            binding.pending_write = false;
                        }
                        if !pending_image_reads.is_empty() {
                            src |= 0x800;
                            access |= 0x20;
                            pending_image_reads.clear();
                        }
                        if !pending_image_writes.is_empty() {
                            src |= 0x800;
                            access |= 0x40;
                            pending_image_writes.clear();
                        }
                        commands.barrier(src, 0x800, access, 0x60);
                        resource_stage = 0;
                        resource_access = 0;
                    }
                    uniforms[0] = count;
                    if let Some(query) = query {
                        commands.queries.record(commands.raw(), query, f.vkCmdWriteTimestamp);
                    }
                    let usage = uses.next_if(|usage| usage.stage == i);
                    let temporary = usage.map(|usage| &scratch[usage.slot]);
                    let arguments = temporary.and_then(|s| s.arguments.as_ref());
                    let pipelines = &c.stages[i];
                    let segmented_single_group = pipelines.segmented_single_group(count);
                    match &stage.operation {
                        blanguage::ir::Operation::StableSort(s) => {
                            let temporary = temporary.unwrap();
                            sort::record(
                                &commands,
                                c,
                                i,
                                s.keys.len(),
                                data[s.source].count,
                                temporary.sorting.as_ref().unwrap(),
                                sorting_sets.next().unwrap(),
                                arguments,
                                &mut uniforms,
                                self.partition_elements,
                                step > 0,
                            );
                        }
                        blanguage::ir::Operation::Map if stage.selection.is_some() => {
                            selection::record(
                                &commands,
                                &selection_sets[&usage.unwrap().slot],
                                c,
                                i,
                                count,
                                arguments.unwrap(),
                                &mut uniforms,
                                self.partition_elements,
                                step > 0 || usage.unwrap().reused,
                            );
                        }
                        blanguage::ir::Operation::Map if stage.prefix.is_some() => {
                            let args = arguments.unwrap();
                            let usage = usage.unwrap();
                            commands.bind_set(map_sets[&usage.slot]);
                            if usage.prepare_map {
                                prefix::prepare(
                                    &commands, c, i, &mut uniforms,
                                    self.partition_elements, step > 0 || usage.reused,
                                );
                            }
                            prefix::dispatch(
                                &commands,
                                c,
                                pipelines.main,
                                args,
                                &mut uniforms,
                                0,
                            );
                        }
                        blanguage::ir::Operation::Map => {
                            commands.bind_pipeline(pipelines.main);
                            commands.bind_set(root_set.unwrap());
                            let width = stage.workgroup_width();
                            let maximum = c.inner.properties.workgroup_count_x
                                as u64
                                * width as u64;
                            let requested = if stage.has_tile_scope() {
                                self.partition_elements.get().div_ceil(width) as u64
                                    * width as u64
                            } else {
                                self.partition_elements.get() as u64
                            };
                            let partition = maximum.min(requested);
                            let mut begin = 0u64;
                            while begin < count as u64 {
                                let size = (count as u64 - begin).min(partition);
                                uniforms[0] = (begin + size) as u32;
                                uniforms[1] = begin as u32;
                                (f.vkCmdPushConstants)(
                                    commands.raw(),
                                    c.layout,
                                    0x20,
                                    0,
                                    c.program.uniform_bytes(),
                                    uniforms.as_ptr().cast(),
                                );
                                (f.vkCmdDispatch)(
                                    commands.raw(),
                                    (size as u32).div_ceil(width),
                                    1,
                                    1,
                                );
                                begin += size;
                            }
                        }
                        blanguage::ir::Operation::SegmentedReduce(_)
                        | blanguage::ir::Operation::CustomSegmentedReduce(_)
                            if segmented_single_group.is_some() =>
                        {
                            let set = if let Some(args) = arguments {
                                descriptors.as_mut().unwrap().set(
                                    &[], None, Some(args.descriptor()), None, None,
                                )?
                            } else {
                                root_set.unwrap()
                            };
                            commands.bind_set(set);
                            if arguments.is_some() {
                                prefix::prepare(
                                    &commands, c, i, &mut uniforms,
                                    self.partition_elements, step > 0,
                                );
                            }
                            scan::dispatch(
                                &commands, c, segmented_single_group.unwrap(), count, &mut uniforms,
                                self.partition_elements, arguments, 0,
                            );
                        }
                        blanguage::ir::Operation::SegmentedReduce(r) => {
                            scan::record_segmented_reduce(
                                &commands,
                                descriptors.as_mut().unwrap(),
                                c,
                                i,
                                &r.values.fields,
                                data[r.values.fields.source].count,
                                &temporary.unwrap().buffers,
                                arguments,
                                &mut uniforms,
                                self.partition_elements,
                                step > 0,
                            )?;
                        }
                        blanguage::ir::Operation::CustomSegmentedReduce(r) => {
                            scan::record_segmented_reduce(
                                &commands,
                                descriptors.as_mut().unwrap(),
                                c,
                                i,
                                &r.values.fields,
                                data[r.values.fields.source].count,
                                &temporary.unwrap().buffers,
                                arguments,
                                &mut uniforms,
                                self.partition_elements,
                                step > 0,
                            )?;
                        }
                        blanguage::ir::Operation::ScanExclusive(blanguage::ir::Scan {
                            values: fields, head_word, ..
                        })
                        | blanguage::ir::Operation::CustomScan(blanguage::ir::CustomScan {
                            values: blanguage::ir::ReductionLayout { fields, .. },
                            head_word,
                        }) => {
                            let descriptors = descriptors.as_mut().unwrap();
                            let add = pipelines.scan_add.unwrap();
                            let source = descriptors.binding(fields.source);
                            let target = descriptors.binding(fields.target);
                            scan::record(
                                &commands,
                                descriptors,
                                c,
                                i,
                                [pipelines.main, pipelines.tail.unwrap(), add, pipelines.finish.unwrap_or(add)],
                                fields,
                                head_word.is_some(),
                                (data[fields.source].count, source),
                                target,
                                &temporary.unwrap().buffers,
                                arguments,
                                &mut uniforms,
                                self.partition_elements,
                                step > 0,
                            )?;
                        }
                        blanguage::ir::Operation::Compact(selection) => {
                            compact::record(
                                &commands,
                                descriptors.as_mut().unwrap(),
                                c,
                                i,
                                selection,
                                &data,
                                temporary.unwrap(),
                                &mut uniforms,
                                self.partition_elements,
                                step > 0,
                            )?;
                        }
                        blanguage::ir::Operation::Reduce(blanguage::ir::ReductionSpec {
                            fields: reduction,
                            ..
                        })
                        | blanguage::ir::Operation::CustomReduce(
                            blanguage::ir::ReductionLayout {
                                fields: reduction, ..
                            },
                        ) => {
                            let mut length = count;
                            let mut pass = 0;
                            loop {
                                let groups = scan::groups(length);
                                if pass > 0 {
                                    commands.barrier(0x800, 0x800, 0x40, 0x60);
                                }
                                let pass_set = if let Some(scratch) = temporary {
                                    let bindings = [
                                        (pass > 0).then(|| (
                                            reduction.source,
                                            scratch.buffers[(pass - 1) % 2].descriptor(),
                                        )),
                                        (groups > 1).then(|| (
                                            reduction.target,
                                            scratch.buffers[pass % 2].descriptor(),
                                        )),
                                    ];
                                    descriptors.as_mut().unwrap().set(
                                        &bindings,
                                        None,
                                        arguments.map(PagedBuffer::descriptor),
                                        None,
                                        None,
                                    )?
                                } else {
                                    root_set.unwrap()
                                };
                                commands.bind_set(pass_set);
                                if pass == 0 && arguments.is_some() {
                                    prefix::prepare(
                                        &commands, c, i, &mut uniforms,
                                        self.partition_elements, step > 0,
                                    );
                                }
                                uniforms[2 + reduction.target] = groups;
                                scan::dispatch(
                                    &commands,
                                    c,
                                    if pass == 0 {
                                        pipelines.main
                                    } else {
                                        pipelines.tail.unwrap()
                                    },
                                    length,
                                    &mut uniforms,
                                    self.partition_elements,
                                    arguments,
                                    pass,
                                );
                                if groups == 1 {
                                    break;
                                }
                                length = groups;
                                pass += 1;
                            }
                            uniforms[2 + reduction.target] = data[reduction.target].count;
                        }
                    }
                    if let Some(query) = query {
                        commands.queries.record(commands.raw(), query + 1, f.vkCmdWriteTimestamp);
                    }
                    for &b in &stage.reads {
                        accesses[physical(b)].pending_read = true;
                    }
                    for &b in &stage.writes {
                        let binding = &mut accesses[physical(b)];
                        binding.pending_write = true;
                        binding.producer = Usage::Compute;
                    }
                    for &slot in &stage.texture_slots {
                        if writable_image_slots[slot] {
                            pending_image_writes.insert(slot);
                        } else {
                            pending_image_reads.insert(slot);
                        }
                    }
                }
            }
            commands.set.get().is_some()
        };
        drop(scratch_uses);
        let queries = (query_count != 0)
            .then(|| QueryPool::take(&mut commands, c.program.clone()));
        let resources = used_bindings.then(|| ComputeResources {
            _compiled: c.clone(),
            _accelerations: accelerations.to_vec(),
            _texture_views: textures.iter().map(TextureInput::sampling_view).collect(),
            _scratch: scratch,
            _binding_parameters: binding_parameters,
        });
        let execution = Execution::submit(
            ExecutionResources::Compute {
                commands,
                _resources: resources,
                _queries: queries.clone(),
            },
            dependencies,
        )?;
        if used_bindings {
            for (dataset, access) in data.owners.iter_mut().zip(accesses) {
                let dataset = dataset.borrow_mut();
                if let DatasetStorage::Owned(storage) = &mut *dataset.storage {
                    storage.producer = access.producer;
                }
                dataset.last_use = Some(DatasetUse::Binding(execution.clone()));
            }
        }
        Ok(GpuCompletion { execution, queries })
    }
}
impl GpuTemplate {
    pub fn program(&self) -> &Program {
        self.code.program()
    }
    pub fn with_partition_elements(mut self, count: NonZeroU32) -> Self {
        self.code.partition_elements = count;
        self
    }
    pub fn with_timestamps(mut self, enabled: bool) -> Result<Self> {
        self.code = self.code.with_timestamps(enabled)?;
        Ok(self)
    }
    pub fn submit(
        &self,
        bindings: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
    ) -> Result<Submission> {
        self.code.submit(bindings, values)
    }
    pub(crate) fn submit_projected(
        &self,
        datasets: &mut [&mut GpuDataset],
        arguments: &FrameArguments<'_>,
        uniforms: Vec<u32>,
    ) -> Result<GpuCompletion> {
        let slots = StorageSlots::Frame(arguments);
        self.code.submit_mapped(datasets, DependencySources::default(), &[], Vec::new(),
            uniforms, NonZeroU32::MIN, slots)
    }
    pub fn submit_after(
        &self,
        previous: Submission,
        order: &[usize],
        additional: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
    ) -> Result<Submission> {
        self.code.submit_after(previous, order, additional, values)
    }
    pub fn submit_join(
        &self,
        previous: impl IntoIterator<Item = Submission>,
        order: &[usize],
        additional: impl Into<Bindings<DomainBindings<GpuDataset>>>,
        values: &[Value],
    ) -> Result<Submission> {
        self.code.submit_join(previous, order, additional, values)
    }
}
// 命令按参数顺序借用同一次实际物理绑定。
struct DatasetProjection<'a, D, F> {
    owners: &'a mut [D],
    count: usize,
    physical: F,
}

impl<D: BorrowMut<GpuDataset>, F: Fn(usize) -> usize> DatasetProjection<'_, D, F> {
    fn len(&self) -> usize {
        self.count
    }

    fn iter(&self) -> impl ExactSizeIterator<Item = &GpuDataset> {
        (0..self.count).map(|i| &self[i])
    }
}

impl<D: BorrowMut<GpuDataset>, F: Fn(usize) -> usize> std::ops::Index<usize> for DatasetProjection<'_, D, F> {
    type Output = GpuDataset;

    fn index(&self, index: usize) -> &GpuDataset {
        self.owners[(self.physical)(index)].borrow()
    }
}
// 数据本身持有最后使用点，输入容器无需维护另一套原生资源所属表。
struct InputOwner {
    dependencies: DependencySources,
    bindings: DomainBindings<GpuDataset>,
    accelerations: Vec<Acceleration>,
    textures: Vec<TextureInput>,
}
impl InputOwner {
    fn after(
        previous: impl IntoIterator<Item = Submission>,
        accelerations: Vec<Acceleration>,
        textures: Vec<TextureInput>,
        inner: &Rc<Inner>,
    ) -> Result<Self> {
        let mut owner = Self {
            dependencies: DependencySources::default(),
            bindings: Vec::new().into(),
            accelerations,
            textures,
        };
        for previous in previous {
            if !Rc::ptr_eq(inner, &previous.completion.execution.point.inner) {
                return Err(error("跨提交衔接必须属于同一设备队列"));
            }
            let Submission {
                completion,
                bindings,
                ..
            } = previous;
            owner.dependencies.insert_owned(completion.execution);
            owner.bindings.append(bindings);
        }
        Ok(owner)
    }
}
pub struct Submission {
    completion: GpuCompletion,
    bindings: DomainBindings<GpuDataset>,
    accelerations: Vec<Acceleration>,
}
pub struct Completed {
    bindings: DomainBindings<GpuDataset>,
    pub accelerations: Vec<Acceleration>,
    pub timings: Option<GpuTimings>,
}
impl Completed {
    pub fn datasets(&self) -> &[GpuDataset] {
        self.bindings.datasets()
    }
    pub fn into_bindings(self) -> DomainBindings<GpuDataset> {
        self.bindings
    }
    pub fn into_datasets(self) -> Vec<GpuDataset> {
        self.bindings.into_datasets()
    }
    pub fn into_parts(self) -> (DomainBindings<GpuDataset>, Vec<Acceleration>, Option<GpuTimings>) {
        (self.bindings, self.accelerations, self.timings)
    }
}
pub struct GpuTimings {
    pub elapsed_ms: f64,
    pub stage_ms: Vec<f64>,
}
impl Submission {
    pub fn is_complete(&self) -> Result<bool> {
        self.completion.is_complete()
    }
    /// 交还尚未等待的数据；物理存储继续持有真实最后使用点。
    pub fn into_bindings(self) -> DomainBindings<GpuDataset> {
        self.bindings
    }
    /// 不等待CPU，交出带真实最后使用点的数据及独立的完成／时间戳观察。
    pub fn detach(self) -> (DomainBindings<GpuDataset>, Vec<Acceleration>, GpuCompletion) {
        (
            self.bindings,
            self.accelerations,
            self.completion,
        )
    }
    pub fn partition(self, groups: &[&[usize]]) -> Result<Vec<DomainBindings<GpuDataset>>> {
        self.into_bindings().partition(groups)
    }
    /// 等待真实完成并读取时间戳；失败交回原提交及其全部输入和最后使用点。
    pub fn wait(mut self) -> std::result::Result<Completed, (Box<dyn std::error::Error + Send + Sync>, Self)> {
        let timings = match self.completion.wait_bound(self.bindings.datasets.iter_mut()) {
            Ok(timings) => timings,
            Err(error) => return Err((error, self)),
        };
        Ok(Completed {
            bindings: self.bindings,
            accelerations: self.accelerations,
            timings,
        })
    }
}

/// 已提交执行的原生完成与时间戳；不拥有另一份数据或帧计数。
/// 数据及AS继续通过原物理最后使用点保持到实际GPU消费结束。
pub struct GpuCompletion {
    pub(super) execution: Rc<Execution>,
    pub(super) queries: Option<Rc<QueryPool>>,
}
impl GpuCompletion {
    pub fn is_complete(&self) -> Result<bool> {
        self.execution.is_complete()
    }
    pub fn wait(self) -> Result<Option<GpuTimings>> {
        self.wait_timings()
    }

    fn wait_timings(&self) -> Result<Option<GpuTimings>> {
        self.execution.wait()?;
        self.queries.as_ref().map(|queries| queries.timings()).transpose()
    }

    pub(crate) fn wait_bound<'a>(&self, datasets: impl Iterator<Item = &'a mut GpuDataset>) -> Result<Option<GpuTimings>> {
        let timings = self.wait_timings()?;
        for dataset in datasets {
            if dataset.last_use.as_ref().is_some_and(|used| Rc::ptr_eq(used.execution(), &self.execution)) {
                dataset.last_use = None;
            }
        }
        Ok(timings)
    }

    /// 等待本次提交结束，交回显式请求的原设备时间戳与实际阶段。
    pub fn wait_timestamps(self) -> Result<Option<GpuTimestamps>> {
        self.execution.wait()?;
        self.queries
            .as_ref()
            .map(|queries| queries.timestamps(&self.execution.point))
            .transpose()
    }
}

/// 同一完成提交的设备时间戳。设备与序号只在原存活逻辑设备内关联。
pub struct GpuTimestamps {
    pub device: usize,
    pub sequence: u64,
    /// 每个设备tick对应的纳秒数。
    pub period_ns: f32,
    /// 原计算队列实际使用的低位位数。
    pub valid_bits: u32,
    program: Arc<Program>,
    stamps: Vec<u64>,
}

/// 原提交的一轮及该轮实际阶段，序号从零开始。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GpuStageTimestamps {
    pub step: usize,
    pub stage: usize,
    pub start_ticks: u64,
    pub end_ticks: u64,
}
impl GpuTimestamps {
    pub fn program(&self) -> &Program {
        &self.program
    }

    pub fn stages(&self) -> impl ExactSizeIterator<Item = GpuStageTimestamps> + '_ {
        let stage_count = self.program.stages().len();
        self.stamps.chunks_exact(2).enumerate().map(move |(index, pair)| {
            GpuStageTimestamps {
                step: index / stage_count,
                stage: index % stage_count,
                start_ticks: pair[0],
                end_ticks: pair[1],
            }
        })
    }
}

pub(super) enum ExecutionResources {
    Compute {
        commands: Commands,
        _resources: Option<ComputeResources>,
        _queries: Option<Rc<QueryPool>>,
    },
    DatasetTransfer {
        commands: Commands,
        _staging: Vec<Allocation>,
        covers_view_sources: bool,
    },
    DatasetReadback {
        commands: Commands,
        _source_pages: Vec<Rc<Allocation>>,
    },
    Present { commands: Commands, _source_pages: Vec<Rc<Allocation>> },
    ImageCopy {
        commands: Commands,
        _staging: Option<Allocation>,
        _source_pages: Vec<Rc<Allocation>>,
        _storage: Rc<texture::Storage>,
    },
    Acceleration {
        commands: Commands,
        _scratch: Allocation,
        _inputs: Vec<Allocation>,
        _source: Option<Rc<ray::Structure>>,
        retired: Option<Box<ray::StructureStorage>>,
    },
}
impl ExecutionResources {
    fn commands(&self) -> &Commands {
        match self {
            Self::Compute { commands, .. }
            | Self::DatasetTransfer { commands, .. }
            | Self::DatasetReadback { commands, .. }
            | Self::Present { commands, .. }
            | Self::ImageCopy { commands, .. }
            | Self::Acceleration { commands, .. } => commands,
        }
    }
}
pub(super) enum DiscardedDataset {
    TransferTargets {
        _pages: Vec<Rc<Allocation>>,
        _instance_pointers: Option<Allocation>,
    },
    Owned {
        _binding_table: Allocation,
        _pages: Vec<Rc<Allocation>>,
        _sources: Vec<ReadDataset>,
        _instances: Option<ray::InstanceInput>,
    },
    Read { _source: ReadDataset },
}
impl DatasetStorage {
    pub(super) fn into_retirement(self) -> (Option<HostDatasetLayout>, DiscardedDataset) {
        match self {
            Self::Owned(GpuStorage {
                allocation, pages, ty, views: Views { sources, bindings }, instances, ..
            }) => (
                Some(HostDatasetLayout { ty, bindings }),
                DiscardedDataset::Owned {
                    _binding_table: allocation,
                    _pages: pages,
                    _sources: sources,
                    _instances: instances,
                },
            ),
            Self::Read(source) => (None, DiscardedDataset::Read { _source: source }),
        }
    }
}
impl DiscardedDataset {
    pub(super) fn retire(self, last_use: Option<&DatasetUse>) {
        let previous;
        let execution = match last_use {
            Some(DatasetUse::Binding(execution)) => execution,
            Some(DatasetUse::ImageCopy { binding, .. }) => {
                let Some(execution) = binding.upgrade() else { return; };
                previous = execution;
                &previous
            }
            None => return,
        };
        if execution.point.terminal_result().is_some() {
            return;
        }
        let storage = match self {
            Self::Owned { _pages, _instances, .. }
                if matches!(execution.resources.borrow().as_ref(), Some(ExecutionResources::DatasetTransfer { .. })) =>
            {
                // Initialization writes pages and instance pointers without following the binding table.
                Self::TransferTargets {
                    _pages,
                    _instance_pointers: _instances.and_then(|input| input.pointers),
                }
            }
            storage => storage,
        };
        execution.discarded.borrow_mut().push(storage);
    }
}

pub(super) struct Execution {
    pub point: Completion,
    resources: RefCell<Option<ExecutionResources>>,
    // B owns the attached graph and its terminal publication.
    native: std::cell::UnsafeCell<NativeSubmissionState>,
    discarded: RefCell<Vec<DiscardedDataset>>,
}

#[repr(C)]
#[derive(Default)]
struct NativeSubmissionEntry {
    sequence: u64,
    source: *const c_void,
    fence: *mut c_void,
    state: *mut NativeSubmissionState,
}

#[repr(C)]
#[derive(Default)]
struct NativeDependencyRows {
    data: *mut NativeSubmissionEntry,
    count: u64,
    capacity: u64,
}

#[repr(C)]
#[derive(Default)]
struct NativeDependencyList {
    first: NativeSubmissionEntry,
    rows: NativeDependencyRows,
}

#[repr(C)]
struct NativeSubmissionState {
    dependencies: NativeDependencyList,
    pending: u32,
}

#[repr(u32)]
pub(super) enum SubmissionObserve { Poll, Wait, Recorded }

#[repr(C)]
struct SubmissionObservation { status: i32, known: u32, waited: u32 }

impl SubmissionObservation {
    fn result(self) -> Result<bool> {
        check(self.status, if self.waited == 0 { "vkGetFenceStatus" } else { "vkWaitForFences" })?;
        Ok(self.known != 0)
    }
}

type DependencyReference = unsafe extern "C" fn(*const c_void);

#[repr(C)]
struct SubmissionHost {
    wait: unsafe extern "C" fn(*const c_void) -> i32,
    poll: unsafe extern "C" fn(*const c_void) -> FenceObservation,
    queue_lost: unsafe extern "C" fn(*const c_void) -> u32,
    release: DependencyReference,
    release_resources: DependencyReference,
}

impl SubmissionHost {
    const NATIVE: Self = Self {
        wait: wait_execution_fence,
        poll: poll_execution_fence,
        queue_lost: execution_queue_lost,
        release: release_execution,
        release_resources: release_execution_resources,
    };
}
unsafe extern "C" {
    #[link_name = "blink.windows.gpu_dependencies::insert_submission_dependency"]
    fn insert_submission_dependency(
        owner: *mut NativeDependencyList, entry: NativeSubmissionEntry, owned: u32,
        retain: DependencyReference, release: DependencyReference,
    );
    #[link_name = "blink.windows.gpu_dependencies::observe_submission"]
    fn observe_submission(entry: NativeSubmissionEntry, mode: SubmissionObserve, host: SubmissionHost) -> SubmissionObservation;
    #[link_name = "blink.windows.gpu_dependencies::observe_submission_dependencies"]
    fn observe_submission_dependencies(
        owner: *const NativeDependencyList, mode: SubmissionObserve, host: SubmissionHost,
    ) -> SubmissionObservation;
    #[link_name = "blink.windows.gpu_dependencies::prepare_submission_dependencies"]
    fn prepare_submission_dependencies(
        owner: *mut NativeDependencyList, host: SubmissionHost,
    ) -> SubmissionObservation;    #[link_name = "blink.windows.gpu_dependencies::drop_submission_dependencies"]
    fn drop_submission_dependencies(owner: *mut NativeDependencyList, release: DependencyReference);
    #[link_name = "blink.windows.gpu_dependencies::attach_submission_dependencies"]
    fn attach_submission_dependencies(state: *mut NativeSubmissionState, owner: *mut NativeDependencyList);
    #[link_name = "blink.windows.gpu_dependencies::finish_submission"]
    fn finish_submission(
        entry: NativeSubmissionEntry, queue_lost: u32,
        release: DependencyReference, release_resources: DependencyReference,
    );
}

unsafe extern "C" fn retain_execution(source: *const c_void) {
    unsafe { Rc::increment_strong_count(source.cast::<Execution>()); }
}

unsafe extern "C" fn release_execution(source: *const c_void) {
    drop(unsafe { Rc::from_raw(source.cast::<Execution>()) });
}

unsafe extern "C" fn release_execution_resources(source: *const c_void) {
    unsafe { &*source.cast::<Execution>() }.release_resources();
}

unsafe extern "C" fn wait_execution_fence(source: *const c_void) -> i32 {
    let point = &unsafe { &*source.cast::<Execution>() }.point;
    point.fence.wait(&point.inner)
}

unsafe extern "C" fn poll_execution_fence(source: *const c_void) -> FenceObservation {
    let point = &unsafe { &*source.cast::<Execution>() }.point;
    point.fence.poll_raw(&point.inner)
}

unsafe extern "C" fn execution_queue_lost(source: *const c_void) -> u32 {
    u32::from(unsafe { &*source.cast::<Execution>() }.point.inner.queue_lost())
}
#[derive(Default)]
pub(super) struct Dependencies(NativeDependencyList);

impl Dependencies {
    pub fn single(source: Rc<Execution>) -> Self {
        let mut sources = DependencySources::default();
        sources.insert_owned(source);
        sources.0
    }

    pub fn observe(&self, mode: SubmissionObserve) -> Result<bool> {
        unsafe { observe_submission_dependencies(&self.0, mode, SubmissionHost::NATIVE) }.result()
    }

}

impl Drop for Dependencies {
    fn drop(&mut self) {
        unsafe { drop_submission_dependencies(&mut self.0, release_execution); }
    }
}

#[derive(Default)]
pub(super) struct DependencySources(Dependencies);

impl DependencySources {
    pub fn is_empty(&self) -> bool {
        self.0.0.rows.count == 0
    }

    pub fn insert(&mut self, source: &Rc<Execution>) {
        let entry = NativeSubmissionEntry { source: Rc::as_ptr(source).cast(), ..source.submission_entry() };
        unsafe { insert_submission_dependency(&mut self.0.0, entry, 0, retain_execution, release_execution); }
    }

    pub fn insert_owned(&mut self, source: Rc<Execution>) {
        let mut entry = source.submission_entry();
        entry.source = Rc::into_raw(source).cast();
        unsafe { insert_submission_dependency(&mut self.0.0, entry, 1, retain_execution, release_execution); }
    }

    pub fn insert_pending(&mut self, source: Option<&Rc<Execution>>) -> Result<()> {
        if let Some(source) = source
            && !source.observe(SubmissionObserve::Recorded)?
        {
            self.insert(source);
        }
        Ok(())
    }

    pub fn prepare(self) -> Result<Dependencies> {
        let mut dependencies = self.0;
        unsafe { prepare_submission_dependencies(&mut dependencies.0, SubmissionHost::NATIVE) }.result()?;
        Ok(dependencies)
    }
}

impl Execution {
    pub fn submit(
        resources: ExecutionResources,
        dependencies: Dependencies,
    ) -> Result<Rc<Self>> {
        Self::submit_with(resources, dependencies, &[], &[], &[])
    }
    pub fn submit_with(
        resources: ExecutionResources,
        dependencies: Dependencies,
        wait: &[u64],
        stages: &[u32],
        signal: &[u64],
    ) -> Result<Rc<Self>> {
        let point = resources.commands().submit_with(wait, stages, signal)?;
        Ok(Self::submitted(point, Some(resources), dependencies))
    }
    pub fn submit_fence(inner: Rc<Inner>, dependencies: Dependencies) -> Result<Rc<Self>> {
        let next = inner.next_submission()?;
        let point = Completion::submit(inner, next, None)?;
        Ok(Self::submitted(point, None, dependencies))
    }
    fn submitted(point: Completion, resources: Option<ExecutionResources>, mut dependencies: Dependencies) -> Rc<Self> {
        let mut native = MaybeUninit::uninit();
        unsafe { attach_submission_dependencies(native.as_mut_ptr(), &mut dependencies.0); }
        Rc::new(Self {
            point,
            resources: RefCell::new(resources),
            native: std::cell::UnsafeCell::new(unsafe { native.assume_init() }),
            discarded: RefCell::new(Vec::new()),
        })
    }

    fn submission_entry(&self) -> NativeSubmissionEntry {
        NativeSubmissionEntry {
            sequence: self.point.sequence,
            source: std::ptr::from_ref(self).cast(),
            fence: self.point.fence.0.as_ptr().cast(),
            state: self.native.get(),
        }
    }
    pub fn prepare_one(source: Option<&Rc<Self>>) -> Result<Option<&Rc<Self>>> {
        if let Some(source) = source
            && !source.is_complete()?
        {
            return Ok(Some(source));
        }
        Ok(None)
    }
    /// The retained initial upload owns the copies for this storage and its CPU view sources.
    pub(super) fn uploads_dataset_graph(&self) -> bool {
        matches!(
            self.resources.borrow().as_ref(),
            Some(ExecutionResources::DatasetTransfer { covers_view_sources: true, .. }),
        )
    }
    pub fn discard_structure(&self, storage: ray::StructureStorage) {
        if self.point.terminal_result().is_none()
            && let Some(ExecutionResources::Acceleration { retired, .. }) = self.resources.borrow_mut().as_mut()
        {
            *retired = Some(Box::new(storage));
        }
    }
    fn release_known(&self) {
        unsafe {
            finish_submission(self.submission_entry(), u32::from(self.point.inner.queue_lost()),
                release_execution, release_execution_resources);
        }
    }
    pub fn borrow_synchronous(source: Option<&Rc<Self>>) -> Result<Option<&Self>> {
        let Some(source) = source else {
            return Ok(None);
        };
        if source.observe(SubmissionObserve::Recorded)? {
            return Ok(None);
        }
        // The readback fence covers earlier work on this queue.
        Ok(Some(source))
    }
    pub fn wait_synchronous(point: &Completion, previous: Option<&Self>) -> Result<()> {
        let result = check(point.wait_for_release(), "vkWaitForFences");
        if let Some(previous) = previous {
            unsafe { inherit_fence_observation(previous.point.fence.0.as_ptr(), point.fence.0.as_ptr()); }
            previous.release_known();
        }
        result
    }
    fn release_resources(&self) {
        drop(self.resources.take());
        let storage = std::mem::take(&mut *self.discarded.borrow_mut());
        drop(storage);
        self.point.release_fence();
    }
    fn observe(&self, mode: SubmissionObserve) -> Result<bool> {
        unsafe { observe_submission(self.submission_entry(), mode, SubmissionHost::NATIVE) }.result()
    }
    pub fn is_complete(&self) -> Result<bool> {
        self.observe(SubmissionObserve::Poll)
    }
    pub fn wait(&self) -> Result<()> {
        self.observe(SubmissionObserve::Wait).map(drop)
    }
}
impl Drop for Execution {
    fn drop(&mut self) {
        self.point.finish_for_drop();
        self.release_known();
    }
}
