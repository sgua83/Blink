//! Blink owns the driver records and native recording resources.
use super::*;
use super::texture::DescriptorImageInfo;
use blanguage::ir::{TextureBinding, TextureBindingKind};
use std::{marker::PhantomData, ptr::{NonNull, from_ref, null}};

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct VkDescriptorBufferInfo {
    pub buffer: VkBuffer,
    pub offset: u64,
    pub range: u64,
}

pub(super) type AllocateDescriptorSet =
    unsafe extern "system" fn(VkDevice, *const c_void, *mut VkDescriptorSet) -> i32;
pub(super) type UpdateDescriptors =
    unsafe extern "system" fn(VkDevice, u32, *const c_void, u32, *const c_void);

#[repr(C)]
pub(super) struct TextureBindings<'a> {
    entries: *const c_void,
    count: usize,
    binding: unsafe extern "C" fn(*const c_void, usize) -> TextureDescriptor,
    borrowed: PhantomData<&'a [TextureBinding]>,
}

impl<'a> TextureBindings<'a> {
    pub(super) fn new(bindings: &'a [TextureBinding]) -> Self {
        Self {
            entries: bindings.as_ptr().cast(),
            count: bindings.len(),
            binding: texture_descriptor,
            borrowed: PhantomData,
        }
    }
}

#[repr(C)]
struct TextureDescriptor {
    count: u32,
    descriptor: u32,
}

unsafe extern "C" fn texture_descriptor(entries: *const c_void, index: usize) -> TextureDescriptor {
    let binding = unsafe { &*entries.cast::<TextureBinding>().add(index) };
    let descriptor = match binding.kind {
        TextureBindingKind::Sampled2D | TextureBindingKind::Sampled3D => 1,
        TextureBindingKind::Storage2D => 3,
    };
    TextureDescriptor { count: binding.elements(), descriptor }
}

#[repr(C)]
struct DescriptorInputs<'a> {
    buffers: *const VkDescriptorBufferInfo,
    buffer_count: usize,
    accelerations: *const c_void,
    acceleration_count: usize,
    acceleration: unsafe extern "C" fn(*const c_void, usize) -> u64,
    images: *const c_void,
    image_count: usize,
    image: unsafe extern "C" fn(*const c_void, usize) -> DescriptorImageInfo,
    textures: TextureBindings<'a>,
}

unsafe extern "C" fn acceleration_handle(inputs: *const c_void, index: usize) -> u64 {
    *unsafe { &*inputs.cast::<Acceleration>().add(index) }.handle()
}

unsafe extern "C" fn texture_image(inputs: *const c_void, index: usize) -> DescriptorImageInfo {
    unsafe { &*inputs.cast::<TextureInput>().add(index) }.descriptor()
}

#[repr(C)]
struct DescriptorSlots {
    indirect: usize,
    selection: usize,
    scan_source: usize,
}

#[repr(C)]
struct DescriptorScratch {
    auxiliary: *const VkDescriptorBufferInfo,
    indirect: *const VkDescriptorBufferInfo,
    selection: *const VkDescriptorBufferInfo,
    scan_source: *const VkDescriptorBufferInfo,
}

#[repr(C)]
struct DescriptorReplacement {
    binding: usize,
    buffer: VkDescriptorBufferInfo,
}

#[repr(C)]
struct DescriptorDriver {
    allocate: AllocateDescriptorSet,
    update: UpdateDescriptors,
}

#[repr(u32)]
pub(super) enum DescriptorStep {
    Single,
    Capture,
    Reuse,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_descriptors::create_descriptor_writer"]
    fn create_writer(
        device: VkDevice,
        pool: u64,
        layout: VkDescriptorSetLayout,
        inputs: DescriptorInputs<'_>,
        slots: DescriptorSlots,
    ) -> *mut c_void;
    #[link_name = "blink.windows.vulkan_descriptors::descriptor_step"]
    fn descriptor_step(owner: NonNull<c_void>, step: DescriptorStep);
    #[link_name = "blink.windows.vulkan_descriptors::write_descriptor_set"]
    fn write_set(
        owner: NonNull<c_void>,
        replacements: *const DescriptorReplacement,
        replacement_count: usize,
        scratch: DescriptorScratch,
        driver: DescriptorDriver,
        output: *mut VkDescriptorSet,
    ) -> i32;
    #[link_name = "blink.windows.vulkan_descriptors::release_descriptor_writer"]
    fn release_writer(owner: NonNull<c_void>);
}

pub(super) struct DescriptorWriter<'a> {
    owner: NonNull<c_void>,
    pub(super) compiled: &'a Compiled,
    infos: &'a [VkDescriptorBufferInfo],
}

impl<'a> DescriptorWriter<'a> {
    pub(super) fn new(
        commands: &Commands,
        compiled: &'a Compiled,
        infos: &'a [VkDescriptorBufferInfo],
        accelerations: &[Acceleration],
        textures: &[TextureInput],
    ) -> Result<Self> {
        let inputs = DescriptorInputs {
            buffers: infos.as_ptr(),
            buffer_count: infos.len(),
            accelerations: accelerations.as_ptr().cast(),
            acceleration_count: accelerations.len(),
            acceleration: acceleration_handle,
            images: textures.as_ptr().cast(),
            image_count: textures.len(),
            image: texture_image,
            textures: TextureBindings::new(compiled.program.textures()),
        };
        let slots = DescriptorSlots {
            indirect: compiled.program.indirect_buffer(),
            selection: compiled.program.selection_buffer(),
            scan_source: compiled.program.scan_source_buffer(),
        };
        let owner = unsafe {
            create_writer(compiled.inner.owner.device, commands.descriptor_pool(), compiled.set_layout, inputs, slots)
        };
        let owner = NonNull::new(owner).ok_or_else(|| error("无法分配 Vulkan 描述符记录"))?;
        Ok(Self { owner, compiled, infos })
    }

    pub(super) fn binding(&self, binding: usize) -> VkDescriptorBufferInfo {
        self.infos[binding]
    }

    pub(super) fn step(&mut self, step: DescriptorStep) {
        unsafe { descriptor_step(self.owner, step) };
    }

    pub(super) fn set<const N: usize>(
        &mut self,
        replacements: &[Option<(usize, VkDescriptorBufferInfo)>; N],
        auxiliary: Option<VkDescriptorBufferInfo>,
        indirect: Option<VkDescriptorBufferInfo>,
        selection: Option<VkDescriptorBufferInfo>,
        scan_source: Option<VkDescriptorBufferInfo>,
    ) -> Result<VkDescriptorSet> {
        let replacements: [DescriptorReplacement; N] = std::array::from_fn(|index| {
            let (binding, buffer) = replacements[index].unwrap_or((
                usize::MAX, VkDescriptorBufferInfo { buffer: 0, offset: 0, range: 0 },
            ));
            DescriptorReplacement { binding, buffer }
        });
        let scratch = DescriptorScratch {
            auxiliary: auxiliary.as_ref().map_or(null(), from_ref),
            indirect: indirect.as_ref().map_or(null(), from_ref),
            selection: selection.as_ref().map_or(null(), from_ref),
            scan_source: scan_source.as_ref().map_or(null(), from_ref),
        };
        let functions = &self.compiled.inner.functions;
        let driver = DescriptorDriver {
            allocate: functions.vkAllocateDescriptorSets,
            update: functions.vkUpdateDescriptorSets,
        };
        let mut set = 0;
        check(
            unsafe { write_set(self.owner, replacements.as_ptr(), N, scratch, driver, &mut set) },
            "vkAllocateDescriptorSets",
        )?;
        Ok(set)
    }
}

impl Drop for DescriptorWriter<'_> {
    fn drop(&mut self) {
        unsafe { release_writer(self.owner) };
    }
}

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
pub(super) struct DescriptorRequest<'a> {
    pub buffers: u64,
    pub accelerations: u64,
    pub textures: TextureBindings<'a>,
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
    fn create_descriptor_pool(owner: *mut Recording, device: VkDevice, request: DescriptorRequest<'_>,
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

    pub(super) fn allocate_descriptor_pool(&mut self, request: DescriptorRequest<'_>) -> Result<()> {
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

use blanguage::{ir::Operation, spirv::{DISPATCH_RECORD_BYTES, PREFIX_LEVELS, SCAN_WIDTH, sort_histogram_count}};

#[repr(C)]
#[derive(Clone, Copy)]
struct ScanGeometry { width: u32, prefix_levels: u32, record_bytes: u32 }

const SCAN_GEOMETRY: ScanGeometry = ScanGeometry {
    width: SCAN_WIDTH, prefix_levels: PREFIX_LEVELS as u32, record_bytes: DISPATCH_RECORD_BYTES as u32,
};

#[repr(u32)]
enum ScanDispatchKind { Map, Sort, Selection, Other }

#[repr(C)]
#[derive(Clone, Copy)]
struct ScanOptionalBuffer { value: VkDescriptorBufferInfo, present: u32 }

impl ScanOptionalBuffer {
    fn new(value: Option<VkDescriptorBufferInfo>) -> Self {
        Self {
            present: u32::from(value.is_some()),
            value: value.unwrap_or(VkDescriptorBufferInfo { buffer: 0, offset: 0, range: 0 }),
        }
    }

    fn get(self) -> Option<VkDescriptorBufferInfo> {
        (self.present != 0).then_some(self.value)
    }
}

#[repr(C)]
struct ScanBinding { buffer: ScanOptionalBuffer, index: usize }

#[repr(C)]
struct ScanSet {
    bindings: [ScanBinding; 2],
    auxiliary: ScanOptionalBuffer,
    arguments: ScanOptionalBuffer,
    selection: ScanOptionalBuffer,
    source: ScanOptionalBuffer,
}

struct DescriptorLoan<'a, 'b> {
    writer: &'a mut DescriptorWriter<'b>,
    temporary: &'a [PagedBuffer],
    result: Result<()>,
}

#[repr(C)]
struct ScanDescriptors {
    context: *mut c_void,
    temporary: usize,
    buffer: unsafe extern "C" fn(*mut c_void, usize) -> VkDescriptorBufferInfo,
    set: unsafe extern "C" fn(*mut c_void, ScanSet, *mut VkDescriptorSet) -> u32,
}

impl DescriptorLoan<'_, '_> {
    fn host(&mut self) -> ScanDescriptors {
        ScanDescriptors {
            temporary: self.temporary.len(),
            context: std::ptr::from_mut(self).cast(),
            buffer: scan_buffer,
            set: scan_set,
        }
    }
}

unsafe extern "C" fn scan_buffer(context: *mut c_void, index: usize) -> VkDescriptorBufferInfo {
    let loan = unsafe { &*context.cast::<DescriptorLoan<'_, '_>>() };
    loan.temporary[index].descriptor()
}

unsafe extern "C" fn scan_set(context: *mut c_void, set: ScanSet, output: *mut VkDescriptorSet) -> u32 {
    let loan = unsafe { &mut *context.cast::<DescriptorLoan<'_, '_>>() };
    let bindings = set.bindings.map(|binding| binding.buffer.get().map(|buffer| (binding.index, buffer)));
    match loan.writer.set(&bindings, set.auxiliary.get(), set.arguments.get(), set.selection.get(), set.source.get()) {
        Ok(handle) => {
            unsafe { output.write(handle); }
            1
        }
        Err(error) => {
            loan.result = Err(error);
            0
        }
    }
}

#[repr(u32)]
#[expect(dead_code, reason = "Blink chooses the driver command.")]
enum ScanCommandKind { Barrier, BindPipeline, BindSet, Direct, Indirect }

#[repr(C)]
struct ScanCommand {
    kind: ScanCommandKind,
    source_stage: u32,
    target_stage: u32,
    source_access: u32,
    target_access: u32,
    groups: u32,
    handle: u64,
    offset: u64,
}

struct CommandLoan<'a, 'b> {
    commands: &'a ComputeCommands<'b>,
    compiled: &'a Compiled,
    uniforms: *mut u32,
}

#[repr(C)]
struct ScanRecording {
    context: *const c_void,
    uniforms: *mut u32,
    emit: unsafe extern "C" fn(*const c_void, ScanCommand),
    preparation: VkPipeline,
    arguments: ScanOptionalBuffer,
    geometry: ScanGeometry,
    stage_width: u32,
    partition: u32,
    limit_x: u32,
    limit_y: u32,
}

impl CommandLoan<'_, '_> {
    fn host(&self, stage: Option<usize>, arguments: Option<&PagedBuffer>, partition: u32) -> ScanRecording {
        let c = self.compiled;
        let limit_x = c.inner.properties.workgroup_count_x;
        let limit_y = c.inner.properties.workgroup_count_y;
        let (preparation, stage_width) = stage.map_or((0, 0), |index| {
            let pipeline = c.stages[index].dispatch.as_ref().map_or(0, |prepare| prepare.pipeline);
            (pipeline, c.program.stages()[index].workgroup_width())
        });
        let arguments = arguments.map(|args| VkDescriptorBufferInfo { buffer: args.pages[0].buffer, offset: 0, range: 0 });
        ScanRecording {
            context: std::ptr::from_ref(self).cast(), uniforms: self.uniforms, emit: scan_command,
            arguments: ScanOptionalBuffer::new(arguments), geometry: SCAN_GEOMETRY,
            preparation, stage_width, partition, limit_x, limit_y,
        }
    }
}

unsafe extern "C" fn scan_command(context: *const c_void, command: ScanCommand) {
    let loan = unsafe { &*context.cast::<CommandLoan<'_, '_>>() };
    let commands = loan.commands;
    let c = loan.compiled;
    match command.kind {
        ScanCommandKind::Barrier => commands.barrier(
            command.source_stage, command.target_stage, command.source_access, command.target_access),
        ScanCommandKind::BindPipeline => commands.bind_pipeline(command.handle),
        ScanCommandKind::BindSet => commands.bind_set(command.handle),
        ScanCommandKind::Direct | ScanCommandKind::Indirect => unsafe {
            let driver = &c.inner.functions;
            (driver.vkCmdPushConstants)(commands.raw(), c.layout, 0x20, 0,
                c.program.uniform_bytes(), loan.uniforms.cast());
            match command.kind {
                ScanCommandKind::Direct => (driver.vkCmdDispatch)(commands.raw(), command.groups, 1, 1),
                _ => (driver.vkCmdDispatchIndirect)(commands.raw(), command.handle, command.offset),
            }
        }
    }
}

#[repr(C)]
struct ScanPlan { kernels: [VkPipeline; 4], alternate: VkPipeline, count: u32, argument_base: usize }

impl ScanPlan {
    fn new(c: &Compiled, stage: usize, kernels: [VkPipeline; 4], count: u32, argument_base: usize) -> Self {
        Self { kernels, alternate: scan_alternate(c, stage, count), count, argument_base }
    }
}

fn scan_alternate(c: &Compiled, stage: usize, count: u32) -> VkPipeline {
    match c.stages[stage].scan_terminal(count) {
        Some(TerminalPipeline::Alternate(pipeline)) => pipeline,
        _ => 0,
    }
}

#[repr(C)]
struct ScanInputs {
    source: usize,
    target: usize,
    selection: usize,
    input: VkDescriptorBufferInfo,
    output: VkDescriptorBufferInfo,
    arguments: ScanOptionalBuffer,
    first_set: VkDescriptorSet,
    count: u32,
    segmented: u32,
}

struct ScanAllocation<'a> {
    device: &'a Rc<Inner>,
    buffers: Result<Vec<PagedBuffer>>,
}

unsafe extern "C" fn allocate_scan_row(context: *mut c_void, count: u32, words: u32) -> u32 {
    let owner = unsafe { &mut *context.cast::<ScanAllocation<'_>>() };
    match PagedBuffer::words(owner.device.clone(), count, words) {
        Ok(buffer) => {
            if let Ok(buffers) = &mut owner.buffers { buffers.push(buffer); }
            1
        }
        Err(error) => {
            owner.buffers = Err(error);
            0
        }
    }
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_commands::uses_packed_dispatch"]
    fn uses_packed_dispatch(words: *const u32, count: usize) -> bool;
    #[link_name = "blink.windows.vulkan_commands::scan_group_count"]
    fn scan_group_count(count: u32, width: u32) -> u32;
    #[link_name = "blink.windows.vulkan_commands::scan_level_count"]
    fn scan_level_count(count: u32, width: u32) -> usize;
    #[link_name = "blink.windows.vulkan_commands::prefix_continuation"]
    fn prefix_continuation(geometry: ScanGeometry, packed: bool) -> usize;
    #[link_name = "blink.windows.vulkan_commands::prefix_argument_records"]
    fn prefix_argument_records(geometry: ScanGeometry, kind: ScanDispatchKind, count: u32, histogram: u32, packed: bool) -> usize;
    #[link_name = "blink.windows.vulkan_commands::allocate_scan_rows"]
    fn allocate_scan_rows(count: u32, width: u32, words: u32, legacy: bool, context: *mut c_void,
        allocate: unsafe extern "C" fn(*mut c_void, u32, u32) -> u32) -> u32;
    #[link_name = "blink.windows.vulkan_commands::record_prefix_prepare"]
    fn record_prefix_prepare(recording: ScanRecording, reused: bool);
    #[link_name = "blink.windows.vulkan_commands::record_prefix_dispatch"]
    fn record_prefix_dispatch(recording: ScanRecording, pipeline: VkPipeline, level: usize);
    #[link_name = "blink.windows.vulkan_commands::record_scan_dispatch"]
    fn record_scan_dispatch(recording: ScanRecording, pipeline: VkPipeline, count: u32, level: usize);
    #[link_name = "blink.windows.vulkan_commands::record_scan"]
    fn record_scan(recording: ScanRecording, plan: ScanPlan, owner: ScanDescriptors, input: ScanInputs,
        sets: *mut VkDescriptorSet, reused: bool) -> u32;
    #[link_name = "blink.windows.vulkan_commands::record_segmented_reduce"]
    fn record_segmented_reduce(recording: ScanRecording, plan: ScanPlan, owner: ScanDescriptors, source: usize, target: usize,
        arguments: ScanOptionalBuffer, reused: bool) -> u32;
}

pub(super) mod prefix {
    use super::*;

    pub(in crate::vulkan) struct Preparation {
        pub(in crate::vulkan) pipeline: VkPipeline,
        pub(in crate::vulkan) packed: bool,
    }

    pub(in crate::vulkan) fn packed(words: &[u32]) -> bool {
        unsafe { uses_packed_dispatch(words.as_ptr(), words.len()) }
    }

    pub(in crate::vulkan) fn continuation_slot(c: &Compiled, stage: usize) -> usize {
        unsafe { prefix_continuation(SCAN_GEOMETRY, c.stages[stage].dispatch.as_ref().unwrap().packed) }
    }

    pub(in crate::vulkan) fn allocate(c: &Compiled, stage: usize, count: u32) -> Result<PagedBuffer> {
        let packed = c.stages[stage].dispatch.as_ref().unwrap().packed;
        let stage = &c.program.stages()[stage];
        let (kind, histogram) = match (&stage.operation, stage.selection.is_some()) {
            (_, true) => (ScanDispatchKind::Selection, 0),
            (Operation::Map, false) => (ScanDispatchKind::Map, 0),
            (Operation::StableSort(_), false) => (ScanDispatchKind::Sort, if packed { sort_histogram_count(count) } else { 0 }),
            _ => (ScanDispatchKind::Other, 0),
        };
        let records = unsafe { prefix_argument_records(SCAN_GEOMETRY, kind, count, histogram, packed) };
        PagedBuffer::new(c.inner.clone(), 4, (records * (DISPATCH_RECORD_BYTES / 4)) as u32, 0x100, 4)
    }

    pub(in crate::vulkan) fn prepare(commands: &ComputeCommands<'_>, c: &Compiled, stage: usize, uniforms: &mut [u32],
        partition: NonZeroU32, reused: bool) {
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        unsafe { record_prefix_prepare(loan.host(Some(stage), None, partition.get()), reused); }
    }

    pub(in crate::vulkan) fn dispatch(commands: &ComputeCommands<'_>, c: &Compiled, pipeline: VkPipeline,
        args: &PagedBuffer, uniforms: &mut [u32], level: usize) {
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        unsafe { record_prefix_dispatch(loan.host(None, Some(args), 0), pipeline, level); }
    }
}

pub(super) mod scan {
    use super::*;

    pub(in crate::vulkan) fn groups(count: u32) -> u32 {
        unsafe { scan_group_count(count, SCAN_WIDTH) }
    }

    pub(in crate::vulkan) fn levels(count: u32) -> usize {
        unsafe { scan_level_count(count, SCAN_WIDTH) }
    }

    pub(in crate::vulkan) fn allocate(c: &Compiled, stage: usize, count: u32, words: usize) -> Result<Scratch> {
        let mut owner = ScanAllocation { device: &c.inner, buffers: Ok(Vec::new()) };
        let legacy = c.stages[stage].scan_terminal(count).is_none();
        unsafe {
            allocate_scan_rows(count, SCAN_WIDTH, words as u32, legacy, std::ptr::from_mut(&mut owner).cast(), allocate_scan_row);
        }
        owner.buffers.map(|buffers| Scratch { buffers, arguments: None, sorting: None })
    }

    pub(in crate::vulkan) fn record(commands: &ComputeCommands<'_>, writer: &mut DescriptorWriter<'_>, c: &Compiled,
        stage: usize, kernels: [VkPipeline; 4], r: &blanguage::ir::Reduction, segmented: bool,
        source: (u32, VkDescriptorBufferInfo), root_target: VkDescriptorBufferInfo, temporary: &[PagedBuffer],
        arguments: Option<&PagedBuffer>, uniforms: &mut [u32], partition: NonZeroU32, reused: bool) -> Result<()> {
        let input = ScanInputs { source: r.source, target: r.target, selection: c.program.selection_buffer(),
            input: source.1, output: root_target, arguments: ScanOptionalBuffer::new(arguments.map(PagedBuffer::descriptor)),
            first_set: 0, count: source.0, segmented: u32::from(segmented) };
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        let mut owner = DescriptorLoan { writer, temporary, result: Ok(()) };
        let mut sets = [0; 2 * PREFIX_LEVELS - 1];
        let plan = ScanPlan::new(c, stage, kernels, source.0, 0);
        unsafe { record_scan(loan.host(Some(stage), arguments, partition.get()), plan, owner.host(), input, sets.as_mut_ptr(), reused); }
        owner.result
    }

    pub(in crate::vulkan) fn record_segmented_reduce(commands: &ComputeCommands<'_>, writer: &mut DescriptorWriter<'_>, c: &Compiled,
        stage: usize, r: &blanguage::ir::Reduction, count: u32, temporary: &[PagedBuffer], arguments: Option<&PagedBuffer>,
        uniforms: &mut [u32], partition: NonZeroU32, reused: bool) -> Result<()> {
        let stage_code = &c.stages[stage];
        let kernels = [stage_code.main, stage_code.tail.unwrap(), stage_code.scan_add.unwrap(), stage_code.finish.unwrap()];
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        let plan = ScanPlan::new(c, stage, kernels, count, 0);
        let mut owner = DescriptorLoan { writer, temporary, result: Ok(()) };
        let indirect = ScanOptionalBuffer::new(arguments.map(PagedBuffer::descriptor));
        unsafe {
            super::record_segmented_reduce(loan.host(Some(stage), arguments, partition.get()), plan, owner.host(), r.source, r.target,
                indirect, reused);
        }
        owner.result
    }

    pub(in crate::vulkan) fn dispatch(commands: &ComputeCommands<'_>, c: &Compiled, pipeline: VkPipeline, count: u32,
        uniforms: &mut [u32], partition: NonZeroU32, arguments: Option<&PagedBuffer>, level: usize) {
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        unsafe { record_scan_dispatch(loan.host(None, arguments, partition.get()), pipeline, count, level); }
    }
}

#[repr(C)]
struct WhereLayers {
    context: *mut c_void,
    count: usize,
    next: unsafe extern "C" fn(*mut c_void, *mut usize) -> *mut VkDescriptorSet,
}

#[repr(C)]
struct SortInputs {
    source: usize,
    target: usize,
    selection: usize,
    histogram: u32,
    arguments: ScanOptionalBuffer,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct SortSets {
    initialize: VkDescriptorSet,
    histogram: [VkDescriptorSet; 2],
    scatter: [VkDescriptorSet; 2],
    finish: VkDescriptorSet,
}

#[repr(C)]
struct SortDispatch {
    kernels: *const VkPipeline,
    keys: usize,
    count: u32,
    histogram: u32,
    alternate: VkPipeline,
    main: VkPipeline,
    packed: bool,
}

type CollectionAllocation = unsafe extern "C" fn(*mut c_void, u32, u32) -> u32;

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_commands::allocate_collection_rows"]
    fn allocate_collection_rows(count: u32, width: u32, rows: u32, legacy: bool,
        context: *mut c_void, allocate: CollectionAllocation) -> u32;
    #[link_name = "blink.windows.vulkan_commands::allocate_sort_rows"]
    fn allocate_sort_rows(count: u32, histogram: u32, width: u32, legacy: bool,
        context: *mut c_void, allocate: CollectionAllocation) -> u32;
    #[link_name = "blink.windows.vulkan_commands::sort_descriptor_count"]
    fn sort_descriptor_count(histogram: u32, width: u32) -> u64;
    #[link_name = "blink.windows.vulkan_commands::select_where_sets"]
    fn select_where_sets(owner: ScanDescriptors, geometry: ScanGeometry, count: u32, selection: usize,
        arguments: ScanOptionalBuffer, layers: WhereLayers, root: *mut VkDescriptorSet, finish: *mut VkDescriptorSet) -> u32;
    #[link_name = "blink.windows.vulkan_commands::record_where"]
    fn record_where(recording: ScanRecording, plan: ScanPlan, sets: *const VkDescriptorSet,
        finish: VkDescriptorSet, scatter: VkPipeline, main: VkPipeline, packed: bool, reused: bool);
    #[link_name = "blink.windows.vulkan_commands::record_compact"]
    fn record_compact(recording: ScanRecording, plan: ScanPlan, owner: ScanDescriptors, input: ScanInputs,
        sets: *mut VkDescriptorSet, finish: VkPipeline, count: u32, reused: bool) -> u32;
    #[link_name = "blink.windows.vulkan_commands::select_sort_sets"]
    fn select_sort_sets(owner: ScanDescriptors, geometry: ScanGeometry, input: SortInputs,
        scan_sets: *mut VkDescriptorSet, result: *mut SortSets) -> u32;
    #[link_name = "blink.windows.vulkan_commands::record_sort"]
    fn record_sort(recording: ScanRecording, dispatch: SortDispatch, sets: SortSets,
        scan_sets: *const VkDescriptorSet, reused: bool);
}

fn collection_scratch(c: &Compiled, stage: usize, count: u32, rows: u32) -> Result<Scratch> {
    let mut owner = ScanAllocation { device: &c.inner, buffers: Ok(Vec::new()) };
    let legacy = c.stages[stage].scan_terminal(count).is_none();
    unsafe {
        allocate_collection_rows(count, SCAN_WIDTH, rows, legacy, std::ptr::from_mut(&mut owner).cast(), allocate_scan_row);
    }
    owner.buffers.map(|buffers| Scratch { buffers, arguments: None, sorting: None })
}

pub(super) mod compact {
    use super::*;
    use blanguage::ir::Compaction;

    pub(in crate::vulkan) fn allocate(c: &Compiled, stage: usize, count: u32) -> Result<Scratch> {
        collection_scratch(c, stage, count, 1)
    }

    pub(in crate::vulkan) fn record(commands: &ComputeCommands<'_>, writer: &mut DescriptorWriter<'_>, c: &Compiled,
        stage: usize, selection: &Compaction, data: &impl std::ops::Index<usize, Output = GpuDataset>, scratch: &Scratch,
        uniforms: &mut [u32], partition: NonZeroU32, reused: bool) -> Result<()> {
        let stage_code = &c.stages[stage];
        let add = stage_code.scan_add.unwrap();
        let count = data[selection.flags].count;
        let arguments = scratch.arguments.as_ref();
        let input = ScanInputs {
            source: selection.flags, target: selection.target, selection: c.program.selection_buffer(),
            input: writer.binding(selection.flags), output: ScanOptionalBuffer::new(None).value,
            arguments: ScanOptionalBuffer::new(arguments.map(PagedBuffer::descriptor)),
            first_set: 0, count, segmented: 0,
        };
        let plan = ScanPlan::new(c, stage, [stage_code.main, stage_code.tail.unwrap(), add, add], count, 0);
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        let mut owner = DescriptorLoan { writer, temporary: &scratch.buffers, result: Ok(()) };
        let mut sets = [0; 2 * PREFIX_LEVELS - 1];
        unsafe {
            record_compact(loan.host(Some(stage), arguments, partition.get()), plan, owner.host(), input,
                sets.as_mut_ptr(), stage_code.finish.unwrap(), data[selection.source].count, reused);
        }
        owner.result
    }
}

pub(super) mod selection {
    use super::*;

    type Levels = [VkDescriptorSet; 2 * PREFIX_LEVELS - 1];

    pub(in crate::vulkan) struct Descriptors {
        root: Levels,
        finish: VkDescriptorSet,
        layers: BTreeMap<usize, Levels>,
    }

    struct LayerOwner<'a> {
        sources: std::collections::btree_set::IntoIter<usize>,
        layers: &'a mut BTreeMap<usize, Levels>,
    }

    unsafe extern "C" fn next_layer(context: *mut c_void, output: *mut usize) -> *mut VkDescriptorSet {
        let owner = unsafe { &mut *context.cast::<LayerOwner<'_>>() };
        let source = owner.sources.next().unwrap();
        unsafe { output.write(source); }
        owner.layers.entry(source).or_insert([0; 2 * PREFIX_LEVELS - 1]).as_mut_ptr()
    }

    pub(in crate::vulkan) fn allocate(c: &Compiled, stage: usize, count: u32) -> Result<Scratch> {
        collection_scratch(c, stage, count, 2)
    }

    pub(in crate::vulkan) fn descriptors(writer: &mut DescriptorWriter<'_>, scratch: &Scratch, count: u32,
        sources: BTreeSet<usize>) -> Result<Descriptors> {
        let selection = writer.compiled.program.selection_buffer();
        let arguments = ScanOptionalBuffer::new(scratch.arguments.as_ref().map(PagedBuffer::descriptor));
        let mut sets = Descriptors { root: [0; 2 * PREFIX_LEVELS - 1], finish: 0, layers: BTreeMap::new() };
        let mut owner = DescriptorLoan { writer, temporary: &scratch.buffers, result: Ok(()) };
        let mut layer_owner = LayerOwner { sources: sources.into_iter(), layers: &mut sets.layers };
        let layers = WhereLayers { count: layer_owner.sources.len(), context: std::ptr::from_mut(&mut layer_owner).cast(),
            next: next_layer };
        unsafe {
            select_where_sets(owner.host(), SCAN_GEOMETRY, count, selection, arguments, layers,
                sets.root.as_mut_ptr(), &mut sets.finish);
        }
        owner.result.map(|()| sets)
    }

    pub(in crate::vulkan) fn record(commands: &ComputeCommands<'_>, sets: &Descriptors, c: &Compiled, stage: usize,
        count: u32, args: &PagedBuffer, uniforms: &mut [u32], partition: NonZeroU32, reused: bool) {
        let scan = if sets.layers.is_empty() {
            &sets.root
        } else {
            let source = c.program.stages()[stage].selection.unwrap().binding;
            &sets.layers[&source]
        };
        let stage_code = &c.stages[stage];
        let add = stage_code.scan_add.unwrap();
        let plan = ScanPlan::new(c, stage, [stage_code.selector.unwrap(), stage_code.tail.unwrap(), add, add], count, 0);
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        unsafe {
            record_where(loan.host(Some(stage), Some(args), partition.get()), plan, scan.as_ptr(), sets.finish,
                stage_code.finish.unwrap(), stage_code.main, stage_code.dispatch.as_ref().unwrap().packed, reused);
        }
    }
}

pub(super) mod sort {
    use super::*;
    use blanguage::ir::Sorting;

    pub(in crate::vulkan) struct Storage {
        buffers: Vec<PagedBuffer>,
        histogram: u32,
    }

    impl Storage {
        pub(in crate::vulkan) fn descriptor_count(&self) -> u64 {
            unsafe { sort_descriptor_count(self.histogram, SCAN_WIDTH) }
        }
    }

    pub(in crate::vulkan) struct Descriptors {
        stages: SortSets,
        scan: [VkDescriptorSet; 2 * PREFIX_LEVELS - 1],
    }

    pub(in crate::vulkan) fn allocate(c: &Compiled, stage: usize, count: u32) -> Result<Storage> {
        let histogram = sort_histogram_count(count);
        let mut owner = ScanAllocation { device: &c.inner, buffers: Ok(Vec::new()) };
        let legacy = c.stages[stage].scan_terminal(histogram).is_none();
        unsafe {
            allocate_sort_rows(count, histogram, SCAN_WIDTH, legacy, std::ptr::from_mut(&mut owner).cast(), allocate_scan_row);
        }
        owner.buffers.map(|buffers| Storage { buffers, histogram })
    }

    pub(in crate::vulkan) fn descriptors(writer: &mut DescriptorWriter<'_>, sorting: &Sorting,
        storage: &Storage, arguments: Option<&PagedBuffer>) -> Result<Descriptors> {
        let input = SortInputs { source: sorting.source, target: sorting.target,
            selection: writer.compiled.program.selection_buffer(), histogram: storage.histogram,
            arguments: ScanOptionalBuffer::new(arguments.map(PagedBuffer::descriptor)) };
        let mut sets = Descriptors { stages: SortSets::default(), scan: [0; 2 * PREFIX_LEVELS - 1] };
        let mut owner = DescriptorLoan { writer, temporary: &storage.buffers, result: Ok(()) };
        unsafe { select_sort_sets(owner.host(), SCAN_GEOMETRY, input, sets.scan.as_mut_ptr(), &mut sets.stages); }
        owner.result.map(|()| sets)
    }

    pub(in crate::vulkan) fn record(commands: &ComputeCommands<'_>, c: &Compiled, stage: usize, key_count: usize,
        count: u32, storage: &Storage, sets: &Descriptors, arguments: Option<&PagedBuffer>, uniforms: &mut [u32],
        partition: NonZeroU32, reused: bool) {
        let stage_code = &c.stages[stage];
        let dispatch = SortDispatch {
            kernels: stage_code.sort.as_ptr(), keys: key_count, count, histogram: storage.histogram,
            alternate: scan_alternate(c, stage, storage.histogram), main: stage_code.main,
            packed: stage_code.dispatch.as_ref().is_some_and(|prepare| prepare.packed),
        };
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        unsafe { record_sort(loan.host(Some(stage), arguments, partition.get()), dispatch, sets.stages, sets.scan.as_ptr(), reused); }
    }
}

pub(super) type CreateFence =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut VkFence) -> i32;
pub(super) type ResetFences = unsafe extern "system" fn(VkDevice, u32, *const VkFence) -> i32;
pub(super) type WaitForFences =
    unsafe extern "system" fn(VkDevice, u32, *const VkFence, u32, u64) -> i32;
pub(super) type GetFenceStatus = unsafe extern "system" fn(VkDevice, VkFence) -> i32;
pub(super) type DestroyFence = unsafe extern "system" fn(VkDevice, VkFence, *const c_void);
type ReportDeviceLoss = unsafe extern "C" fn(*const c_void);

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct FenceState {
    handle: VkFence,
    status: i32,
    known: u32,
}

#[repr(C)]
pub(super) struct FenceObservation {
    status: i32,
    known: u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_fence::create_fence_state"]
    fn create_fence_state(state: *mut FenceState, device: VkDevice, create: CreateFence) -> i32;
    #[link_name = "blink.windows.vulkan_fence::reset_fence_state"]
    fn reset_fence_state(state: *mut FenceState, device: VkDevice, reset: ResetFences) -> i32;
    #[link_name = "blink.windows.vulkan_fence::terminal_fence"]
    fn terminal_fence(state: *const FenceState, queue_lost: u32) -> FenceObservation;
    #[link_name = "blink.windows.vulkan_fence::wait_fence"]
    fn wait_fence(state: *mut FenceState, device: VkDevice, queue_lost: u32,
        wait: WaitForFences, queue: *const c_void, report_loss: ReportDeviceLoss) -> i32;
    #[link_name = "blink.windows.vulkan_fence::poll_fence"]
    fn poll_fence(state: *mut FenceState, device: VkDevice, queue_lost: u32,
        poll: GetFenceStatus, queue: *const c_void, report_loss: ReportDeviceLoss) -> FenceObservation;
    #[link_name = "blink.windows.vulkan_fence::inherit_fence_observation"]
    pub(super) fn inherit_fence_observation(state: *mut FenceState, completed: *const FenceState);
    #[link_name = "blink.windows.vulkan_fence::wait_fence_for_release"]
    fn wait_fence_for_release(state: *mut FenceState, device: VkDevice, queue_lost: u32,
        wait: WaitForFences, queue: *const c_void, report_loss: ReportDeviceLoss,
        report_wait_error: unsafe extern "C" fn(i32)) -> i32;
    #[link_name = "blink.windows.vulkan_fence::release_fence_state"]
    fn release_fence_state(state: *mut FenceState, device: VkDevice, destroy: DestroyFence);
}

unsafe extern "C" fn report_device_loss(queue: *const c_void) {
    unsafe { &*queue.cast::<Inner>() }.observe_device_loss(-4);
}

unsafe extern "C" fn report_wait_error(status: i32) {
    eprintln!("设备提交生命周期终止：vkWaitForFences 返回 VkResult {status}");
}

pub(super) struct NativeFence(pub(super) Cell<FenceState>);

impl NativeFence {
    pub(super) fn new(inner: &Inner) -> Result<Self> {
        let mut fence = std::mem::MaybeUninit::uninit();
        let status = unsafe {
            create_fence_state(fence.as_mut_ptr(), inner.owner.device, inner.functions.vkCreateFence)
        };
        check(status, "vkCreateFence")?;
        Ok(Self(Cell::new(unsafe { fence.assume_init() })))
    }

    pub(super) fn handle(&self) -> VkFence {
        self.0.get().handle
    }

    pub(super) fn reset(&self, inner: &Inner) -> i32 {
        unsafe { reset_fence_state(self.0.as_ptr(), inner.owner.device, inner.functions.vkResetFences) }
    }

    pub(super) fn terminal(&self, queue_lost: bool) -> Option<i32> {
        let result = unsafe { terminal_fence(self.0.as_ptr(), u32::from(queue_lost)) };
        (result.known != 0).then_some(result.status)
    }

    pub(super) fn wait(&self, inner: &Inner) -> i32 {
        unsafe {
            wait_fence(self.0.as_ptr(), inner.owner.device, u32::from(inner.queue_lost()),
                inner.functions.vkWaitForFences, std::ptr::from_ref(inner).cast(), report_device_loss)
        }
    }

    pub(super) fn poll(&self, inner: &Inner, operation: &str) -> Result<bool> {
        let result = self.poll_raw(inner);
        check(result.status, operation)?;
        Ok(result.known != 0)
    }

    pub(super) fn poll_raw(&self, inner: &Inner) -> FenceObservation {
        unsafe {
            poll_fence(self.0.as_ptr(), inner.owner.device, u32::from(inner.queue_lost()),
                inner.functions.vkGetFenceStatus, std::ptr::from_ref(inner).cast(), report_device_loss)
        }
    }

    pub(super) fn release(&self, inner: &Inner) {
        unsafe { release_fence_state(self.0.as_ptr(), inner.owner.device, inner.functions.vkDestroyFence); }
    }
}

pub(super) struct Completion {
    pub inner: Rc<Inner>,
    pub sequence: u64,
    pub(super) fence: NativeFence,
}

impl Completion {
    pub fn submit(inner: Rc<Inner>, next: u64, batch: Option<&CommandBatch<'_>>) -> Result<Self> {
        let fence = NativeFence::new(&inner)?;
        let point = Self { inner, sequence: next - 1, fence };
        point.inner.enqueue(next, point.handle(), batch)?;
        Ok(point)
    }

    pub(super) fn handle(&self) -> VkFence {
        self.fence.handle()
    }

    pub fn reset(&mut self, sequence: u64) -> Result<()> {
        check(self.fence.reset(&self.inner), "vkResetFences")?;
        self.sequence = sequence;
        Ok(())
    }

    pub(super) fn terminal_result(&self) -> Option<i32> {
        self.fence.terminal(self.inner.queue_lost())
    }

    pub fn finish_for_drop(&self) {
        self.wait_for_release();
    }

    pub(super) fn wait_for_release(&self) -> i32 {
        let inner = &*self.inner;
        unsafe {
            wait_fence_for_release(self.fence.0.as_ptr(), inner.owner.device, u32::from(inner.queue_lost()),
                inner.functions.vkWaitForFences, std::ptr::from_ref(inner).cast(), report_device_loss, report_wait_error)
        }
    }

    pub(super) fn release_fence(&self) {
        self.fence.release(&self.inner);
    }
}
impl Drop for Completion {
    fn drop(&mut self) {
        self.release_fence();
    }
}

pub(super) type CreateQueryPool =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut u64) -> i32;
pub(super) type DestroyQueryPool = unsafe extern "system" fn(VkDevice, u64, *const c_void);
pub(super) type ResetQueryPool = unsafe extern "system" fn(VkCommandBuffer, u64, u32, u32);
pub(super) type WriteTimestamp = unsafe extern "system" fn(VkCommandBuffer, u32, u64, u32);
pub(super) type GetQueryPoolResults =
    unsafe extern "system" fn(VkDevice, u64, u32, u32, usize, *mut c_void, u64, u32) -> i32;

#[repr(C)]
#[derive(Default)]
pub(super) struct TimestampQueries {
    pool: u64,
    count: u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_query::begin_timestamp_queries"]
    fn begin_queries(queries: &mut TimestampQueries, device: VkDevice, commands: VkCommandBuffer,
        count: u32, create: CreateQueryPool, reset: ResetQueryPool) -> i32;
    #[link_name = "blink.windows.vulkan_query::write_timestamp"]
    fn record_query(queries: &TimestampQueries, commands: VkCommandBuffer, index: u32, write: WriteTimestamp);
    #[link_name = "blink.windows.vulkan_query::read_timestamps"]
    fn read_queries(queries: &TimestampQueries, device: VkDevice, stamps: *mut u64,
        results: GetQueryPoolResults) -> i32;
    #[link_name = "blink.windows.vulkan_query::release_timestamp_queries"]
    fn release_queries(queries: &mut TimestampQueries, device: VkDevice, destroy: DestroyQueryPool);
    #[link_name = "blink.windows.vulkan_query::timestamp_milliseconds"]
    fn timestamp_milliseconds(stamps: *const u64, count: u32, bits: u32, period_ns: f32, stages: *mut f64) -> f64;
}

impl TimestampQueries {
    pub(super) fn begin(&mut self, inner: &Inner, commands: VkCommandBuffer, count: u32) -> Result<()> {
        let f = &inner.functions;
        let status = unsafe { begin_queries(self, inner.owner.device, commands, count, f.vkCreateQueryPool, f.vkCmdResetQueryPool) };
        check(status, "vkCreateQueryPool")
    }

    pub(super) fn record(&self, commands: VkCommandBuffer, index: u32, write: WriteTimestamp) {
        unsafe { record_query(self, commands, index, write); }
    }

    pub(super) fn release(&mut self, inner: &Inner) {
        unsafe { release_queries(self, inner.owner.device, inner.functions.vkDestroyQueryPool); }
    }

    fn read(&self, inner: &Inner) -> Result<Vec<u64>> {
        inner.active_sequence()?;
        let mut stamps = vec![0; self.count as usize];
        let result = unsafe { read_queries(self, inner.owner.device, stamps.as_mut_ptr(), inner.functions.vkGetQueryPoolResults) };
        check(inner.observe_device_loss(result), "vkGetQueryPoolResults")?;
        Ok(stamps)
    }
}

pub(super) struct QueryPool {
    inner: Rc<Inner>,
    queries: TimestampQueries,
    program: Arc<Program>,
}
impl QueryPool {
    pub fn take(commands: &mut Commands, program: Arc<Program>) -> Rc<Self> {
        Rc::new(Self {
            inner: commands.inner.clone(),
            queries: std::mem::take(&mut commands.queries),
            program,
        })
    }

    pub(super) fn timestamps(&self, point: &Completion) -> Result<GpuTimestamps> {
        Ok(GpuTimestamps {
            device: point.inner.owner.device as usize,
            sequence: point.sequence,
            period_ns: self.inner.properties.timestamp_period,
            valid_bits: self.inner.timestamp_bits,
            program: self.program.clone(),
            stamps: self.queries.read(&self.inner)?,
        })
    }

    pub(super) fn timings(&self) -> Result<GpuTimings> {
        let stamps = self.queries.read(&self.inner)?;
        let mut stage_ms = vec![0.0; stamps.len() / 2];
        let elapsed_ms = unsafe {
            timestamp_milliseconds(stamps.as_ptr(), self.queries.count, self.inner.timestamp_bits,
                self.inner.properties.timestamp_period, stage_ms.as_mut_ptr())
        };
        Ok(GpuTimings { elapsed_ms, stage_ms })
    }
}
impl Drop for QueryPool {
    fn drop(&mut self) {
        self.queries.release(&self.inner);
    }
}
