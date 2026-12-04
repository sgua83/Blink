//! 原生完成点、命令资源及物理数据的使用寿命；共享分支只共享执行事实。
use super::*;
use std::{cell::RefCell, sync::Arc};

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
struct FenceState {
    handle: VkFence,
    status: i32,
    known: u32,
}

#[repr(C)]
struct FenceObservation {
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
    fn inherit_fence_observation(state: *mut FenceState, completed: *const FenceState);
    #[link_name = "blink.windows.vulkan_fence::complete_fence_dependency"]
    fn complete_fence_dependency(state: *mut FenceState, result: i32);
    #[link_name = "blink.windows.vulkan_fence::release_fence_state"]
    fn release_fence_state(state: *mut FenceState, device: VkDevice, destroy: DestroyFence);
}

unsafe extern "C" fn report_device_loss(queue: *const c_void) {
    unsafe { &*queue.cast::<Inner>() }.observe_device_loss(-4);
}

pub(super) struct NativeFence(Cell<FenceState>);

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

    fn terminal(&self, queue_lost: bool) -> Option<i32> {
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
        let result = unsafe {
            poll_fence(self.0.as_ptr(), inner.owner.device, u32::from(inner.queue_lost()),
                inner.functions.vkGetFenceStatus, std::ptr::from_ref(inner).cast(), report_device_loss)
        };
        check(result.status, operation)?;
        Ok(result.known != 0)
    }

    pub(super) fn release(&self, inner: &Inner) {
        unsafe { release_fence_state(self.0.as_ptr(), inner.owner.device, inner.functions.vkDestroyFence); }
    }
}

pub(super) struct Completion {
    pub inner: Rc<Inner>,
    pub sequence: u64,
    fence: NativeFence,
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

    fn terminal_result(&self) -> Option<i32> {
        self.fence.terminal(self.inner.queue_lost())
    }

    pub fn wait(&self) -> Result<()> {
        check(self.fence.wait(&self.inner), "vkWaitForFences")
    }

    fn observed_complete(&self) -> Result<bool> {
        let Some(result) = self.terminal_result() else { return Ok(false); };
        check(result, "vkGetFenceStatus")?;
        Ok(true)
    }

    fn is_complete(&self) -> Result<bool> {
        self.fence.poll(&self.inner, "vkGetFenceStatus")
    }
    pub fn finish_for_drop(&self) {
        if self.terminal_result().is_some() {
            return;
        }
        if let Err(e) = self.wait() {
            eprintln!("设备提交生命周期终止：{e}");
            if self.fence.terminal(false) != Some(-4) {
                std::process::abort();
            }
        }
    }

    fn release_fence(&self) {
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

    fn timestamps(&self, point: &Completion) -> Result<GpuTimestamps> {
        Ok(GpuTimestamps {
            device: point.inner.owner.device as usize,
            sequence: point.sequence,
            period_ns: self.inner.properties.limits.timestampPeriod,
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
                self.inner.properties.limits.timestampPeriod, stage_ms.as_mut_ptr())
        };
        Ok(GpuTimings { elapsed_ms, stage_ms })
    }
}
impl Drop for QueryPool {
    fn drop(&mut self) {
        self.queries.release(&self.inner);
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
        discarded: Option<texture::Storage>,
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
    // Some holds the unpublished completion, even for a fence without commands.
    dependencies: RefCell<Option<Dependencies>>,
    discarded: RefCell<Vec<DiscardedDataset>>,
}

#[repr(C)]
#[derive(Default)]
struct NativeSubmissionEntry {
    sequence: u64,
    source: *const c_void,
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

#[repr(u32)]
enum DependencyObservation {
    Waiting = 0,
    Complete = 1,
    Failed = 2,
}

type DependencyReference = unsafe extern "C" fn(*const c_void);
type ObserveDependency =
    unsafe extern "C" fn(*mut c_void, *const c_void, u32) -> DependencyObservation;
type TakeDependencies =
    unsafe extern "C" fn(*const c_void, i32, *mut NativeDependencyList) -> u32;

unsafe extern "C" {
    #[link_name = "blink.windows.gpu_dependencies::insert_submission_dependency"]
    fn insert_submission_dependency(
        owner: *mut NativeDependencyList, entry: NativeSubmissionEntry, owned: u32,
        retain: DependencyReference, release: DependencyReference,
    );
    #[link_name = "blink.windows.gpu_dependencies::observe_submission_dependencies"]
    fn observe_submission_dependencies(
        owner: *const NativeDependencyList, context: *mut c_void, observe: ObserveDependency,
    ) -> DependencyObservation;
    #[link_name = "blink.windows.gpu_dependencies::prepare_submission_dependencies"]
    fn prepare_submission_dependencies(
        owner: *mut NativeDependencyList, context: *mut c_void, observe: ObserveDependency,
        release: DependencyReference,
    ) -> DependencyObservation;
    #[link_name = "blink.windows.gpu_dependencies::drop_submission_dependencies"]
    fn drop_submission_dependencies(owner: *mut NativeDependencyList, release: DependencyReference);
    #[link_name = "blink.windows.gpu_dependencies::retire_submission_dependencies"]
    fn retire_submission_dependencies(
        owner: *mut NativeDependencyList, result: i32, take: TakeDependencies,
        release: DependencyReference, retire: DependencyReference,
    );
}

unsafe extern "C" fn retain_execution(source: *const c_void) {
    unsafe { Rc::increment_strong_count(source.cast::<Execution>()); }
}

unsafe extern "C" fn release_execution(source: *const c_void) {
    drop(unsafe { Rc::from_raw(source.cast::<Execution>()) });
}

unsafe extern "C" fn take_completed_dependencies(
    source: *const c_void, result: i32, output: *mut NativeDependencyList,
) -> u32 {
    let source = unsafe { &*source.cast::<Execution>() };
    let Some(mut dependencies) = source.dependencies.take() else {
        return 0;
    };
    unsafe {
        complete_fence_dependency(source.point.fence.0.as_ptr(), result);
        output.write(std::mem::take(&mut dependencies.0));
    }
    1
}

unsafe extern "C" fn retire_execution(source: *const c_void) {
    let source = unsafe { Rc::from_raw(source.cast::<Execution>()) };
    source.release_resources();
}

struct DependencyObserver<F> {
    observe: F,
    result: Result<()>,
}

impl<F: FnMut(&Execution) -> Result<bool>> DependencyObserver<F> {
    fn new(observe: F) -> Self {
        Self { observe, result: Ok(()) }
    }

    fn context(&mut self) -> *mut c_void {
        std::ptr::from_mut(self).cast()
    }

    unsafe extern "C" fn observe(
        context: *mut c_void, source: *const c_void, recorded_only: u32,
    ) -> DependencyObservation {
        let observer = unsafe { &mut *context.cast::<Self>() };
        let source = unsafe { &*source.cast::<Execution>() };
        let result = if recorded_only == 0 {
            (observer.observe)(source)
        } else {
            source.point.observed_complete()
        };
        match result {
            Ok(true) => DependencyObservation::Complete,
            Ok(false) => DependencyObservation::Waiting,
            Err(error) => {
                observer.result = Err(error);
                DependencyObservation::Failed
            }
        }
    }

    fn result(self, status: DependencyObservation) -> Result<bool> {
        self.result.map(|()| matches!(status, DependencyObservation::Complete))
    }

    fn prepare(&mut self, dependencies: &mut NativeDependencyList) -> DependencyObservation {
        unsafe {
            prepare_submission_dependencies(dependencies, self.context(), Self::observe, release_execution)
        }
    }
}

#[derive(Default)]
pub(super) struct Dependencies(NativeDependencyList);

impl Dependencies {
    pub fn single(source: Rc<Execution>) -> Self {
        let mut sources = DependencySources::default();
        sources.insert_owned(source);
        sources.0
    }

    pub fn observe<F: FnMut(&Execution) -> Result<bool>>(&self, observe: F) -> Result<bool> {
        let mut observer = DependencyObserver::new(observe);
        let result = unsafe {
            observe_submission_dependencies(&self.0, observer.context(), DependencyObserver::<F>::observe)
        };
        observer.result(result)
    }

    fn retire(mut self, result: i32) {
        unsafe {
            retire_submission_dependencies(
                &mut self.0, result, take_completed_dependencies, release_execution, retire_execution,
            );
        }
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
        self.insert_reference(source.point.sequence, Rc::as_ptr(source), 0);
    }

    pub fn insert_owned(&mut self, source: Rc<Execution>) {
        self.insert_reference(source.point.sequence, Rc::into_raw(source), 1);
    }

    fn insert_reference(&mut self, sequence: u64, source: *const Execution, owned: u32) {
        unsafe {
            insert_submission_dependency(
                &mut self.0.0, NativeSubmissionEntry { sequence, source: source.cast() },
                owned, retain_execution,
                release_execution,
            );
        }
    }

    pub fn insert_pending(&mut self, source: Option<&Rc<Execution>>) -> Result<()> {
        if let Some(source) = source
            && !source.point.observed_complete()?
        {
            self.insert(source);
        }
        Ok(())
    }

    pub fn prepare(self) -> Result<Dependencies> {
        let mut dependencies = self.0;
        let mut observer = DependencyObserver::new(Execution::is_complete);
        let result = observer.prepare(&mut dependencies.0);
        observer.result(result)?;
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
    fn submitted(point: Completion, resources: Option<ExecutionResources>, dependencies: Dependencies) -> Rc<Self> {
        Rc::new(Self {
            point,
            resources: RefCell::new(resources),
            dependencies: RefCell::new(Some(dependencies)),
            discarded: RefCell::new(Vec::new()),
        })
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
    pub(super) fn discard_image(&self, storage: texture::Storage) {
        if self.point.terminal_result().is_none()
            && let Some(ExecutionResources::ImageCopy { discarded, .. }) = self.resources.borrow_mut().as_mut()
        {
            *discarded = Some(storage);
        }
    }
    fn release_known(&self) {
        if let Some(result) = self.point.terminal_result()
            && let Some(dependencies) = self.dependencies.take()
        {
            dependencies.retire(result);
            self.release_resources();
        }
    }
    pub fn borrow_synchronous(source: Option<&Rc<Self>>) -> Result<Option<&Self>> {
        let Some(source) = source else {
            return Ok(None);
        };
        if source.point.observed_complete()? {
            return Ok(None);
        }
        // The readback fence covers earlier work on this queue.
        Ok(Some(source))
    }
    pub fn wait_synchronous(point: &Completion, previous: Option<&Self>) -> Result<()> {
        let result = point.wait();
        point.finish_for_drop();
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
    pub fn is_complete(&self) -> Result<bool> {
        let result = self.point.is_complete();
        self.release_known();
        result
    }
    pub fn wait(&self) -> Result<()> {
        let result = self.point.wait();
        self.release_known();
        result
    }
}
impl Drop for Execution {
    fn drop(&mut self) {
        self.point.finish_for_drop();
        self.release_known();
    }
}
