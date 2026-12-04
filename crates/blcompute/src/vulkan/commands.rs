//! Blink owns the driver records and native recording resources.
use super::*;

pub(super) type CreatePool =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut u64) -> i32;
pub(super) type DestroyPool = unsafe extern "system" fn(VkDevice, u64, *const c_void);
pub(super) type Allocate =
    unsafe extern "system" fn(VkDevice, *const c_void, *mut VkCommandBuffer) -> i32;
pub(super) type Begin = unsafe extern "system" fn(VkCommandBuffer, *const c_void) -> i32;
pub(super) type Barrier = unsafe extern "system" fn(
    VkCommandBuffer, u32, u32, u32, u32, *const c_void, u32, *const c_void, u32, *const c_void,
);
pub(super) type QueueSubmit = unsafe extern "system" fn(VkQueue, u32, *const c_void, VkFence) -> i32;

#[repr(C)]
struct Recording {
    pool: u64,
    command: VkCommandBuffer,
    descriptors: VkDescriptorPool,
}

#[repr(u32)]
enum RecordingOperation {
    CreatePool,
    Allocate,
    Begin,
}

#[repr(C)]
struct RecordingStart {
    recording: Recording,
    status: i32,
    operation: RecordingOperation,
}

#[repr(C)]
struct RecordingDriver {
    create_pool: CreatePool,
    allocate: Allocate,
    begin: Begin,
    destroy_pool: DestroyPool,
}

#[repr(C)]
pub(super) struct DescriptorRequest {
    pub buffers: u64,
    pub accelerations: u64,
    pub textures: u64,
    pub sets: u32,
}

#[repr(C)]
struct DescriptorStatus {
    driver: i32,
    overflow: u32,
}

#[repr(C)]
pub(super) struct CommandBatch<'a> {
    command: Option<&'a VkCommandBuffer>,
    waits: *const VkSemaphore,
    stages: *const u32,
    signals: *const VkSemaphore,
    wait_count: u32,
    signal_count: u32,
    semaphores: std::marker::PhantomData<(&'a [VkSemaphore], &'a [u32])>,
}

impl<'a> CommandBatch<'a> {
    fn new(command: Option<&'a VkCommandBuffer>, waits: &'a [VkSemaphore], stages: &'a [u32],
        signals: &'a [VkSemaphore]) -> Self
    {
        Self { command, waits: waits.as_ptr(), stages: stages.as_ptr(), signals: signals.as_ptr(),
            wait_count: waits.len() as u32, signal_count: signals.len() as u32,
            semaphores: std::marker::PhantomData }
    }

    pub fn drain(wait: &'a VkSemaphore, stage: &'a u32) -> Self {
        Self::new(None, std::slice::from_ref(wait), std::slice::from_ref(stage), &[])
    }
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_commands::create_recording"]
    fn create_recording(device: VkDevice, family: u32, flags: u32, driver: RecordingDriver) -> RecordingStart;
    #[link_name = "blink.windows.vulkan_commands::begin_recording"]
    fn begin_recording(command: VkCommandBuffer, begin: Begin) -> i32;
    #[link_name = "blink.windows.vulkan_commands::create_descriptor_pool"]
    fn create_descriptor_pool(owner: *mut Recording, device: VkDevice, request: DescriptorRequest,
        create: CreatePool) -> DescriptorStatus;
    #[link_name = "blink.windows.vulkan_commands::record_memory_barrier"]
    fn record_memory_barrier(command: VkCommandBuffer, src_stage: u32, dst_stage: u32, src_access: u32,
        dst_access: u32, barrier: Barrier);
    #[link_name = "blink.windows.vulkan_commands::submit_command_batch"]
    pub(super) fn submit_command_batch(queue: VkQueue, fence: VkFence, batch: *const CommandBatch<'_>,
        submit: QueueSubmit) -> i32;
    #[link_name = "blink.windows.vulkan_commands::release_recording"]
    fn release_recording(owner: *mut Recording, device: VkDevice, destroy_descriptors: DestroyPool,
        destroy_pool: DestroyPool);
}

pub(super) struct Commands {
    pub(super) inner: Rc<Inner>,
    pub(super) queries: TimestampQueries,
    recording: Recording,
}

impl Commands {
    pub(super) fn new(inner: Rc<Inner>) -> Result<Self> {
        Self::with_pool_flags(inner, 1)
    }

    pub(super) fn with_pool_flags(inner: Rc<Inner>, flags: u32) -> Result<Self> {
        inner.active_sequence()?;
        let f = &inner.functions;
        let driver = RecordingDriver { create_pool: f.vkCreateCommandPool,
            allocate: f.vkAllocateCommandBuffers, begin: f.vkBeginCommandBuffer,
            destroy_pool: f.vkDestroyCommandPool };
        let result = unsafe { create_recording(inner.owner.device, inner.family, flags, driver) };
        check(result.status, match result.operation {
            RecordingOperation::CreatePool => "vkCreateCommandPool",
            RecordingOperation::Allocate => "vkAllocateCommandBuffers",
            RecordingOperation::Begin => "vkBeginCommandBuffer",
        })?;
        Ok(Self { inner, queries: TimestampQueries::default(), recording: result.recording })
    }

    pub(super) fn raw(&self) -> VkCommandBuffer {
        self.recording.command
    }

    pub(super) fn descriptor_pool(&self) -> VkDescriptorPool {
        self.recording.descriptors
    }

    pub(super) fn allocate_descriptor_pool(&mut self, request: DescriptorRequest) -> Result<()> {
        let status = unsafe { create_descriptor_pool(&mut self.recording, self.inner.owner.device,
            request, self.inner.functions.vkCreateDescriptorPool) };
        if status.overflow != 0 {
            return Err(u32::try_from(u64::MAX).unwrap_err().into());
        }
        check(status.driver, "vkCreateDescriptorPool")
    }

    pub(super) fn begin(&self) -> Result<()> {
        check(unsafe { begin_recording(self.raw(), self.inner.functions.vkBeginCommandBuffer) },
            "vkBeginCommandBuffer")
    }

    pub(super) fn barrier(&self, src_stage: u32, dst_stage: u32, src_access: u32, dst_access: u32) {
        unsafe { record_memory_barrier(self.raw(), src_stage, dst_stage, src_access, dst_access,
            self.inner.functions.vkCmdPipelineBarrier); }
    }

    pub(super) fn submit_with(&self, wait: &[u64], stages: &[u32], signal: &[u64]) -> Result<Completion> {
        let next = self.end_recording()?;
        let batch = CommandBatch::new(Some(&self.recording.command), wait, stages, signal);
        Completion::submit(self.inner.clone(), next, Some(&batch))
    }

    pub(super) fn resubmit(&self, point: &mut Completion) -> Result<()> {
        let next = self.end_recording()?;
        point.reset(next - 1)?;
        let batch = CommandBatch::new(Some(&self.recording.command), &[], &[], &[]);
        self.inner.enqueue(next, point.handle(), Some(&batch))
    }

    fn end_recording(&self) -> Result<u64> {
        let next = self.inner.next_submission()?;
        check(unsafe { (self.inner.functions.vkEndCommandBuffer)(self.raw()) }, "vkEndCommandBuffer")?;
        Ok(next)
    }
}

impl Drop for Commands {
    fn drop(&mut self) {
        self.queries.release(&self.inner);
        let f = &self.inner.functions;
        unsafe { release_recording(&mut self.recording, self.inner.owner.device,
            f.vkDestroyDescriptorPool, f.vkDestroyCommandPool); }
    }
}
