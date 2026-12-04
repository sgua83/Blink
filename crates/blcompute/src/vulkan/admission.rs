use super::{DeviceRequirements, Program, Result, VkPhysicalDevice, VkPhysicalDeviceProperties, error};
use std::{ffi::c_void, ptr};

#[repr(C)]
#[derive(Default)]
struct ProgramShape {
    stages: u64, buffers: u64, auxiliary: u64, textures: u64, accelerations: u64,
    uniforms: u32, present: u32,
}
#[repr(C)]
struct StageShape { width: u32, shared_bytes: u64 }
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct DeviceDemand {
    textures: u64, storage: u64, resources: u64, pub(super) accelerations: u64,
    shared_bytes: u64, uniforms: u32, workgroup_width: u32,
}
#[repr(C)]
struct Limits {
    api_version: u32, push_constants: u32, stage_samplers: u32, stage_sampled_images: u32,
    set_samplers: u32, set_sampled_images: u32, stage_storage: u32, set_storage: u32,
    stage_resources: u32, invocations: u32, workgroup_width: u32, shared_bytes: u32,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct RequiredFeatures {
    atomic64: u32, shared_atomic64: u32, integer8: u32, integer16: u32,
    subgroup_extended: u32, texture_indexing: u32, reconvergence: u32,
    preserve32: u32, preserve64: u32, subgroup_operations: u32, sorting: u32, ray_query: u32,
    position_fetch: u32, float64: u32,
}
impl RequiredFeatures {
    pub(super) fn new(need: &DeviceRequirements, subgroup_operations: u32) -> Self {
        Self { atomic64: need.atomic64.into(), shared_atomic64: need.shared_atomic64.into(),
            integer8: need.integer8.into(), integer16: need.integer16.into(),
            subgroup_extended: need.subgroup.extended_types.into(), texture_indexing: need.texture_indexing.into(),
            reconvergence: need.maximal_reconvergence.into(), preserve32: need.float32_preserve.into(),
            preserve64: need.float64_preserve.into(), subgroup_operations, sorting: need.sorting.into(),
            ray_query: need.ray_query.into(), position_fetch: need.position_fetch.into(), float64: need.float64.into() }
    }
}
#[repr(C)]
pub(super) struct DriverFeatures {
    pub buffer_atomics: u32, pub shared_atomics: u32, pub shader_int8: u32, pub storage8: u32,
    pub shader_int16: u32, pub storage16: u32, pub subgroup_extended: u32, pub texture_indexing: u32,
    pub reconvergence: u32,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct DriverProperties {
    pub denorm32: u32, pub signed_zero32: u32, pub denorm64: u32, pub signed_zero64: u32,
    pub subgroup_stages: u32, pub subgroup_operations: u32, pub size_control: u32, pub full_subgroups: u32,
    pub subgroup_minimum: u32, pub subgroup_maximum: u32, pub subgroup_groups: u32, pub size_control_stages: u32,
    pub device_address: u32, pub shader_int64: u32, pub acceleration: u32, pub ray_query: u32,
    pub position_fetch: u32, pub shader_float64: u32, pub stage_accelerations: u32, pub set_accelerations: u32,
}
#[repr(u32)]
#[allow(dead_code)] // Blink reports the actual first failed device requirement.
pub(super) enum Rejection {
    Ready, Version, PushConstants, Textures, Storage, Resources, Workgroup, SharedMemory,
    BufferAtomics, SharedAtomics, Integer8, Integer16, SubgroupExtended, TextureIndexing, Reconvergence,
    Preserve32, Preserve64, SubgroupOperations, Sorting, DeviceAddress, RayQuery, PositionFetch, Float64,
    Accelerations,
}
#[repr(C)]
pub(super) struct PropertyAdmission {
    pub subgroup: u32, pub preserve32: u32, pub preserve64: u32, pub rejection: Rejection,
}
#[repr(C)]
pub(super) struct QueueFamily {
    pub index: u32, pub timestamp_bits: u32, found: u32, allocation_failed: u32,
}

pub(super) type QueueFamilies = unsafe extern "system" fn(VkPhysicalDevice, *mut u32, *mut c_void);

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_device_admission::program_demand"]
    fn program_demand(context: *mut c_void, next: unsafe extern "C" fn(*mut c_void) -> ProgramShape,
        stage: unsafe extern "C" fn(*mut c_void, u64) -> StageShape) -> DeviceDemand;
    #[link_name = "blink.windows.vulkan_device_admission::reject_limits"]
    fn reject_limits(demand: DeviceDemand, limits: Limits) -> Rejection;
    #[link_name = "blink.windows.vulkan_device_admission::reject_features"]
    fn reject_features(need: RequiredFeatures, actual: DriverFeatures) -> Rejection;
    #[link_name = "blink.windows.vulkan_device_admission::device_properties"]
    fn device_properties(need: RequiredFeatures, actual: DriverProperties, accelerations: u64) -> PropertyAdmission;
    #[link_name = "blink.windows.vulkan_device_admission::compute_queue"]
    fn compute_queue(physical: VkPhysicalDevice, enumerate: QueueFamilies) -> QueueFamily;
}

pub(super) fn demand<'a, I: Iterator<Item = &'a Program>>(programs: I) -> (DeviceDemand, DeviceRequirements) {
    struct Programs<'a, I> { input: I, current: Option<&'a Program>, requirements: DeviceRequirements }

    unsafe extern "C" fn next<'a, I: Iterator<Item = &'a Program>>(context: *mut c_void) -> ProgramShape {
        let state = unsafe { &mut *context.cast::<Programs<'a, I>>() };
        let Some(program) = state.input.next() else { return ProgramShape::default() };
        state.requirements.include(program.requirements());
        state.current = Some(program);
        let stages = program.stages().len() as u64;
        if stages == 0 {
            return ProgramShape { present: 1, ..ProgramShape::default() };
        }
        ProgramShape { stages, buffers: program.buffers().len() as u64, auxiliary: program.auxiliary_buffers() as u64,
            textures: program.texture_count() as u64, accelerations: program.accelerations().len() as u64,
            uniforms: program.uniform_bytes(), present: 1 }
    }
    unsafe extern "C" fn stage<'a, I: Iterator<Item = &'a Program>>(context: *mut c_void, index: u64) -> StageShape {
        let state = unsafe { &*context.cast::<Programs<'a, I>>() };
        let stage = &state.current.unwrap().stages()[index as usize];
        StageShape { width: stage.workgroup_width(), shared_bytes: stage.shared_bytes() }
    }
    let mut state = Programs { input: programs, current: None, requirements: DeviceRequirements::default() };
    let demand = unsafe { program_demand(ptr::from_mut(&mut state).cast(), next::<I>, stage::<I>) };
    (demand,state.requirements)
}

pub(super) fn limits(demand: DeviceDemand, properties: &VkPhysicalDeviceProperties) -> Option<String> {
    let limits = &properties.limits;
    let actual = Limits { api_version: properties.apiVersion, push_constants: limits.maxPushConstantsSize,
        stage_samplers: limits.maxPerStageDescriptorSamplers, stage_sampled_images: limits.maxPerStageDescriptorSampledImages,
        set_samplers: limits.maxDescriptorSetSamplers, set_sampled_images: limits.maxDescriptorSetSampledImages,
        stage_storage: limits.maxPerStageDescriptorStorageBuffers, set_storage: limits.maxDescriptorSetStorageBuffers,
        stage_resources: limits.maxPerStageResources, invocations: limits.maxComputeWorkGroupInvocations,
        workgroup_width: limits.maxComputeWorkGroupSize[0], shared_bytes: limits.maxComputeSharedMemorySize };
    let message = match unsafe { reject_limits(demand,actual) } {
        Rejection::Ready => return None,
        Rejection::Version => "目标 GPU 需要 Vulkan 1.2".into(),
        Rejection::PushConstants => format!("程序推送常量需要{}字节，maxPushConstantsSize为{}", demand.uniforms, limits.maxPushConstantsSize),
        Rejection::Textures => format!("纹理描述符需要{}项，maxPerStageDescriptorSamplers={}，maxPerStageDescriptorSampledImages={}，maxDescriptorSetSamplers={}，maxDescriptorSetSampledImages={}",
            demand.textures, limits.maxPerStageDescriptorSamplers, limits.maxPerStageDescriptorSampledImages,
            limits.maxDescriptorSetSamplers, limits.maxDescriptorSetSampledImages),
        Rejection::Storage => format!("storage描述符需要{}项，maxPerStageDescriptorStorageBuffers={}，maxDescriptorSetStorageBuffers={}",
            demand.storage, limits.maxPerStageDescriptorStorageBuffers, limits.maxDescriptorSetStorageBuffers),
        Rejection::Resources => format!("程序compute stage资源需要{}项，maxPerStageResources为{}", demand.resources, limits.maxPerStageResources),
        Rejection::Workgroup => format!("程序工作组需要{}个调用，maxComputeWorkGroupInvocations={}，maxComputeWorkGroupSize[0]={}",
            demand.workgroup_width, limits.maxComputeWorkGroupInvocations, limits.maxComputeWorkGroupSize[0]),
        Rejection::SharedMemory => format!("程序共享内存需要{}字节，maxComputeSharedMemorySize为{}", demand.shared_bytes, limits.maxComputeSharedMemorySize),
        _ => unreachable!(),
    };
    Some(message)
}

pub(super) fn features(need: RequiredFeatures, actual: DriverFeatures) -> Option<&'static str> {
    Some(match unsafe { reject_features(need,actual) } {
        Rejection::Ready => return None,
        Rejection::BufferAtomics => "64位dataset原子需要shaderBufferInt64Atomics，目标GPU不支持",
        Rejection::SharedAtomics => "64位tile原子需要shaderSharedInt64Atomics，目标GPU不支持",
        Rejection::Integer8 => "程序需要shaderInt8与storageBuffer8BitAccess，目标GPU不支持",
        Rejection::Integer16 => "程序需要shaderInt16与storageBuffer16BitAccess，目标GPU不支持",
        Rejection::SubgroupExtended => "subgroup扩展类型需要设备支持shaderSubgroupExtendedTypes",
        Rejection::TextureIndexing => "纹理资源数组需要 sampled-image 非一致下标能力",
        Rejection::Reconvergence => "append 需要 shaderMaximalReconvergence，以保证分歧路径的活动集合合并预留",
        _ => unreachable!(),
    })
}

pub(super) fn properties(need: RequiredFeatures, actual: DriverProperties, accelerations: u64) -> std::result::Result<PropertyAdmission,String> {
    let admitted = unsafe { device_properties(need,actual,accelerations) };
    let message = match admitted.rejection {
        Rejection::Ready => return Ok(admitted),
        Rejection::Preserve32 => "f32运算需要DenormPreserve与SignedZeroInfNanPreserve".into(),
        Rejection::Preserve64 => "f64运算需要DenormPreserve与SignedZeroInfNanPreserve".into(),
        Rejection::SubgroupOperations => format!("compute subgroup操作需要{:#x}，实际{:#x}", need.subgroup_operations, admitted.subgroup),
        Rejection::Sorting => "稳定键排序需要 compute ballot、32 lane subgroup 与 full subgroup 能力".into(),
        Rejection::DeviceAddress => "目标 GPU 需要 bufferDeviceAddress 和 shaderInt64".into(),
        Rejection::RayQuery => "程序需要 accelerationStructure 与 rayQuery，目标设备不支持".into(),
        Rejection::PositionFetch => "程序读取命中顶点，需要 rayTracingPositionFetch".into(),
        Rejection::Float64 => "程序需要 shaderFloat64，目标 GPU 不支持".into(),
        Rejection::Accelerations => format!("AS绑定需要{accelerations}项，maxPerStageDescriptorAccelerationStructures={}，maxDescriptorSetAccelerationStructures={}",
            actual.stage_accelerations, actual.set_accelerations),
        _ => unreachable!(),
    };
    Err(message)
}

pub(super) fn queue(physical: VkPhysicalDevice, enumerate: QueueFamilies) -> Result<Option<QueueFamily>> {
    let family = unsafe { compute_queue(physical,enumerate) };
    if family.allocation_failed != 0 { return Err(error("分配 Vulkan 队列族属性失败")); }
    Ok((family.found != 0).then_some(family))
}
