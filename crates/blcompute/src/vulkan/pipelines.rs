use super::{Inner, Program, Result, VkDescriptorSetLayout, VkDevice, VkPipeline, VkPipelineLayout, check, error};
use std::{ffi::{CStr, c_char, c_void}, ptr::NonNull, rc::Rc};

pub(super) type CreateVulkanObject =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut u64) -> i32;
pub(super) type DestroyVulkanObject = unsafe extern "system" fn(VkDevice, u64, *const c_void);
pub(super) type CreatePipelines =
    unsafe extern "system" fn(VkDevice, u64, u32, *const c_void, *const c_void, *mut VkPipeline) -> i32;

#[repr(C)]
struct PipelineLayoutInput {
    texture_counts: *const u32,
    texture_bindings: usize,
    buffers: usize,
    accelerations: usize,
    auxiliary: usize,
    push_bytes: u32,
}

#[repr(C)]
struct PipelineShader {
    words: *const u32,
    word_count: usize,
    entry: *const c_char,
    continuation: u64,
    has_continuation: u32,
    continuation_id: u32,
    subgroup_size: u32,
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
struct PipelineResult {
    pipeline: VkPipeline,
    failure: u32,
    status: i32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_pipelines::create_pipeline_layout"]
    fn start_pipeline_layout(
        device: VkDevice,
        input: PipelineLayoutInput,
        driver: LayoutDriver,
    ) -> PipelineLayoutResult;
    #[link_name = "blink.windows.vulkan_pipelines::create_pipeline"]
    fn create_pipeline(owner: NonNull<c_void>, shader: PipelineShader, driver: ShaderDriver) -> PipelineResult;
    #[link_name = "blink.windows.vulkan_pipelines::release_pipelines"]
    fn release_pipelines(owner: NonNull<c_void>, release: PipelineRelease);
}

fn result(failure: u32, status: i32) -> Result<()> {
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

pub(super) struct NativePipelines {
    owner: NonNull<c_void>,
    inner: Rc<Inner>,
    pub(super) set_layout: VkDescriptorSetLayout,
    pub(super) layout: VkPipelineLayout,
}

impl NativePipelines {
    pub(super) fn new(inner: Rc<Inner>, program: &Program, auxiliary: usize) -> Result<Self> {
        let counts: Vec<_> = program.textures().iter().map(|texture| texture.elements()).collect();
        let input = PipelineLayoutInput {
            texture_counts: counts.as_ptr(),
            texture_bindings: counts.len(),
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
        result(started.failure, started.status)?;
        let owner = NonNull::new(started.owner).expect("Vulkan pipeline layout owner");
        Ok(Self { owner, inner, set_layout: started.set_layout, layout: started.layout })
    }

    pub(super) fn shader(
        &self,
        words: &[u32],
        subgroup: bool,
        entry: &CStr,
        continuation: Option<u64>,
    ) -> Result<VkPipeline> {
        let shader = PipelineShader {
            words: words.as_ptr(),
            word_count: words.len(),
            entry: entry.as_ptr(),
            continuation: continuation.unwrap_or(0),
            has_continuation: u32::from(continuation.is_some()),
            continuation_id: blanguage::spirv::DISPATCH_CONTINUATION_SPEC_ID,
            subgroup_size: if subgroup { 32 } else { 0 },
        };
        let functions = &self.inner.functions;
        let driver = ShaderDriver {
            create_shader: functions.vkCreateShaderModule,
            destroy_shader: functions.vkDestroyShaderModule,
            create_pipeline: functions.vkCreateComputePipelines,
        };
        let created = unsafe { create_pipeline(self.owner, shader, driver) };
        result(created.failure, created.status)?;
        Ok(created.pipeline)
    }
}

impl Drop for NativePipelines {
    fn drop(&mut self) {
        let functions = &self.inner.functions;
        let release = PipelineRelease {
            destroy_pipeline: functions.vkDestroyPipeline,
            destroy_pipeline_layout: functions.vkDestroyPipelineLayout,
            destroy_set_layout: functions.vkDestroyDescriptorSetLayout,
        };
        unsafe { release_pipelines(self.owner, release) };
    }
}

