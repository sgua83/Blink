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
        let [limit_x, limit_y, _] = c.inner.properties.limits.maxComputeWorkGroupCount;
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
        let alternate = match c.stages[stage].scan_terminal(count) {
            Some(TerminalPipeline::Alternate(pipeline)) => pipeline,
            _ => 0,
        };
        Self { kernels, alternate, count, argument_base }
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
    #[link_name = "blink.windows.vulkan_commands::select_scan_sets"]
    fn select_scan_sets(owner: ScanDescriptors, geometry: ScanGeometry, input: ScanInputs, output: *mut VkDescriptorSet) -> u32;
    #[link_name = "blink.windows.vulkan_commands::record_scan_levels"]
    fn record_scan_levels(recording: ScanRecording, plan: ScanPlan, sets: *const VkDescriptorSet);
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

    pub(in crate::vulkan) const PREPARE_ENTRY: &CStr = c"prepare";

    pub(in crate::vulkan) fn entry(words: &[u32]) -> &'static CStr {
        if unsafe { uses_packed_dispatch(words.as_ptr(), words.len()) } { PREPARE_ENTRY } else { c"main" }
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

    pub(in crate::vulkan) struct Descriptors([VkDescriptorSet; 2 * PREFIX_LEVELS - 1]);

    impl Descriptors {
        pub(in crate::vulkan) fn with_root(root: VkDescriptorSet) -> Self {
            let mut sets = Self([0; 2 * PREFIX_LEVELS - 1]);
            sets.0[0] = root;
            sets
        }

        pub(in crate::vulkan) fn root(&self) -> VkDescriptorSet { self.0[0] }
    }

    pub(in crate::vulkan) enum ScanRoot { Source(VkDescriptorBufferInfo), Set(VkDescriptorSet) }

    fn inputs(writer: &DescriptorWriter<'_>, binding: (usize, usize), segmented: bool, count: u32,
        first: ScanRoot, output: VkDescriptorBufferInfo, arguments: Option<VkDescriptorBufferInfo>) -> ScanInputs {
        let (input, first_set) = match first {
            ScanRoot::Source(buffer) => (buffer, 0),
            ScanRoot::Set(set) => (VkDescriptorBufferInfo { buffer: 0, offset: 0, range: 0 }, set),
        };
        ScanInputs { source: binding.0, target: binding.1, selection: writer.compiled.program.selection_buffer(), input, output,
            arguments: ScanOptionalBuffer::new(arguments), first_set, count, segmented: u32::from(segmented) }
    }

    pub(in crate::vulkan) fn descriptors(writer: &mut DescriptorWriter<'_>, binding: (usize, usize), segmented: bool,
        count: u32, first: ScanRoot, root_target: VkDescriptorBufferInfo, temporary: &[PagedBuffer],
        arguments: Option<VkDescriptorBufferInfo>) -> Result<Descriptors> {
        let input = inputs(writer, binding, segmented, count, first, root_target, arguments);
        let mut owner = DescriptorLoan { writer, temporary, result: Ok(()) };
        let mut sets = Descriptors::with_root(0);
        unsafe { select_scan_sets(owner.host(), SCAN_GEOMETRY, input, sets.0.as_mut_ptr()); }
        owner.result.map(|()| sets)
    }

    pub(in crate::vulkan) fn record(commands: &ComputeCommands<'_>, writer: &mut DescriptorWriter<'_>, c: &Compiled,
        stage: usize, kernels: [VkPipeline; 4], r: &blanguage::ir::Reduction, segmented: bool,
        source: (u32, VkDescriptorBufferInfo), root_target: VkDescriptorBufferInfo, temporary: &[PagedBuffer],
        arguments: Option<&PagedBuffer>, uniforms: &mut [u32], partition: NonZeroU32, reused: bool) -> Result<()> {
        let input = inputs(writer, (r.source, r.target), segmented, source.0, ScanRoot::Source(source.1), root_target,
            arguments.map(PagedBuffer::descriptor));
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        let mut owner = DescriptorLoan { writer, temporary, result: Ok(()) };
        let mut sets = Descriptors::with_root(0);
        let plan = ScanPlan::new(c, stage, kernels, source.0, 0);
        unsafe { record_scan(loan.host(Some(stage), arguments, partition.get()), plan, owner.host(), input, sets.0.as_mut_ptr(), reused); }
        owner.result
    }

    pub(in crate::vulkan) fn record_dispatches(commands: &ComputeCommands<'_>, c: &Compiled, stage: usize, kernels: [VkPipeline; 4],
        count: u32, sets: &Descriptors, arguments: Option<&PagedBuffer>, uniforms: &mut [u32], partition: NonZeroU32,
        argument_base: usize) {
        let loan = CommandLoan { commands, compiled: c, uniforms: uniforms.as_mut_ptr() };
        let plan = ScanPlan::new(c, stage, kernels, count, argument_base);
        unsafe { record_scan_levels(loan.host(Some(stage), arguments, partition.get()), plan, sets.0.as_ptr()); }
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
