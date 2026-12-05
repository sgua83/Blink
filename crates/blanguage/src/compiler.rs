//! 调用方持有的本机编译资源；所有活动工作借用同一份执行许可。
use std::{
    alloc::{Layout, handle_alloc_error},
    cell::UnsafeCell,
    ffi::c_void,
    io,
    num::NonZeroUsize,
    ptr::{self, NonNull},
    sync::{Arc, Mutex},
    thread,
};
use parallel::Error;
#[cfg(all(feature = "compiler", windows))]
pub use tool_arguments::{ToolArgument, ToolArguments};

#[cfg(all(feature = "compiler", windows))]
mod tool_arguments {
    use std::{
        borrow::Cow, ffi::OsString, os::windows::ffi::OsStringExt,
        path::Path, slice, str,
    };

    #[repr(C)]
    pub struct ToolArgument {
        bytes: *const u8,
        length: u64,
        text: u64,
    }

    impl ToolArgument {
        #[doc(hidden)]
        pub fn as_encoded_bytes(&self) -> &[u8] {
            unsafe { slice::from_raw_parts(self.bytes, self.length as usize) }
        }

        #[doc(hidden)]
        pub fn as_text(&self) -> Option<&str> {
            // B marks this encoding as text only when it is valid UTF-8.
            (self.text != 0).then(|| unsafe { str::from_utf8_unchecked(self.as_encoded_bytes()) })
        }
    }

    #[repr(C)]
    struct WideArgument {
        data: *const u16,
        length: u32,
    }

    impl WideArgument {
        fn units(&self) -> &[u16] {
            unsafe { slice::from_raw_parts(self.data, self.length as usize) }
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct NativeArguments {
        rows: *const ToolArgument,
        spans: *const WideArgument,
        count: usize,
    }

    unsafe extern "C" {
        #[link_name = "blink.windows.process_core::read_tool_arguments"]
        fn read_tool_arguments() -> NativeArguments;
        #[link_name = "blink.windows.process_core::release_tool_arguments"]
        fn release_tool_arguments(arguments: NativeArguments);
    }

    pub struct ToolArguments {
        arguments: NativeArguments,
    }

    impl ToolArguments {
        pub fn read() -> Self {
            Self { arguments: unsafe { read_tool_arguments() } }
        }

        #[doc(hidden)]
        pub fn path(&self, index: usize) -> Cow<'_, Path> {
            match self.native()[index].as_text() {
                Some(text) => Cow::Borrowed(Path::new(text)),
                None => Cow::Owned(OsString::from_wide(unsafe { self.wide(index) }).into()),
            }
        }

        #[doc(hidden)]
        /// The index must name an argument in this invocation.
        pub unsafe fn wide(&self, index: usize) -> &[u16] {
            unsafe { &*self.arguments.spans.add(index) }.units()
        }

        pub fn native(&self) -> &[ToolArgument] {
            if self.arguments.count == 0 { return &[]; }
            unsafe { slice::from_raw_parts(self.arguments.rows, self.arguments.count) }
        }

        /// The native UTF-16 spans borrow the same argument owner as the encoded rows.
        #[doc(hidden)]
        pub fn native_paths(&self) -> *const std::ffi::c_void { self.arguments.spans.cast() }
    }

    impl Drop for ToolArguments {
        fn drop(&mut self) { unsafe { release_tool_arguments(self.arguments); } }
    }
}

/// Windows处理器组中的一个逻辑处理器；不是跨机器地址。
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C)]
pub struct Processor {
    pub group: u16,
    pub number: u8,
}
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BorrowSolvePhase<'a> {
    Started,
    Finished { succeeded: bool },
    Storage { function: &'a str, storage: BorrowSolveStorage },
}

/// Initialized element count and reserved element capacity of the original
/// container. Tree containers do not expose a capacity.
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AnalysisStorage {
    pub len: usize,
    pub capacity: Option<usize>,
    pub element_bytes: usize,
}

#[cfg(feature = "compiler")]
impl AnalysisStorage {
    pub(crate) fn vector<T>(values: &Vec<T>) -> Self {
        Self { len: values.len(), capacity: Some(values.capacity()), element_bytes: std::mem::size_of::<T>() }
    }

    pub(crate) fn entries<K, V>(len: usize, capacity: Option<usize>) -> Self {
        Self { len, capacity, element_bytes: std::mem::size_of::<(K, V)>() }
    }
}

/// A read of storage at its existing producer, before that producer releases it.
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BorrowSolveStorage {
    Relation {
        root: usize,
        nodes: AnalysisStorage,
        frames: AnalysisStorage,
        resolved: AnalysisStorage,
        previous_inputs: AnalysisStorage,
        next_inputs: AnalysisStorage,
    },
    ReadFrame { memory: usize, tables: ConditionStorage },
}

#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ConditionStorage {
    pub decisions: AnalysisStorage,
    pub unique: AnalysisStorage,
    pub operations: AnalysisStorage,
    pub negatives: AnalysisStorage,
    pub imported: AnalysisStorage,
    pub emitted: AnalysisStorage,
}

/// A function participating in this invocation of the ordinary borrow solver.
#[cfg(feature = "compiler")]
pub struct BorrowSolveFunction<'a> {
    pub name: &'a str,
    pub source: &'a crate::ast::Source,
    pub span: crate::ast::Span,
}

/// The sources are borrowed from the original compilation for this callback.
#[cfg(feature = "compiler")]
pub struct BorrowSolveEvent<'a> {
    pub phase: BorrowSolvePhase<'a>,
    pub functions: &'a [BorrowSolveFunction<'a>],
}

#[cfg(feature = "compiler")]
pub(crate) type BorrowSolveObserver = dyn for<'a> Fn(BorrowSolveEvent<'a>) + Send + Sync;

#[cfg(feature = "compiler")]
mod graph_replies {
    use super::{Compiler, Worker};
    use std::{
        cell::UnsafeCell,
        ffi::c_void,
        future::Future,
        io,
        mem::{ManuallyDrop, MaybeUninit},
        pin::Pin,
        sync::{Arc, mpsc},
        task::{Context, Poll, Wake, Waker},
    };

    #[doc(hidden)]
    pub struct GraphWork {
        pub inputs: [(u32, Arc<Vec<u32>>); 5],
        pub capacity: [u32; 4],
        pub plans: Vec<[u32; 7]>,
        pub layers: Vec<[u32; 2]>,
        pub jobs: Vec<u32>,
        pub widest: u32,
        // Local node IDs whose values leave this physical request.
        pub outputs: Vec<u32>,
    }

    impl GraphWork {
        #[doc(hidden)]
        pub fn reserved_bytes(&self) -> u64 {
            let input_words = self
                .inputs
                .iter()
                .map(|(_, words)| words.len() as u64)
                .sum::<u64>();
            let layout_words =
                7 * self.plans.len() as u64 + 2 * (self.layers.len() + self.jobs.len()) as u64;
            let [_, work, arena, readback] = self.capacity.map(u64::from);
            // Device results and their transfer storage belong to the current layer.
            let export_rows = readback + self.outputs.len() as u64;
            8 * (input_words + layout_words)
                + 4 * work
                + 32 * arena
                + 56 * export_rows
                + 44 * u64::from(self.widest)
                + 24
        }
    }

    #[doc(hidden)]
    #[derive(Clone)]
    pub enum GraphAnswer {
        Evaluated(Option<Vec<[u32; 7]>>),
        NotAdmitted,
    }

    pub type GraphResult = Result<GraphAnswer, String>;

    #[repr(C)]
    #[derive(Default)]
    struct ReplyState {
        mutex: u64,
        result: u32,
        wake: u32,
    }

    #[repr(C)]
    struct ReplySlots {
        result: *mut c_void,
        wake: *mut c_void,
        result_size: usize,
        wake_size: usize,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.device_reply::finish_device_reply"]
        fn finish_device_reply(
            state: *mut ReplyState, slots: ReplySlots, result: *const c_void, wake: *mut Waker,
        ) -> bool;
        #[link_name = "bootstrap.device_reply::take_device_reply"]
        fn take_device_reply(
            state: *mut ReplyState, slots: ReplySlots, result: *mut GraphResult, wake: *const c_void,
            prior: *mut Waker,
        ) -> u32;
    }

    struct ReplyCell {
        state: UnsafeCell<ReplyState>,
        result: UnsafeCell<MaybeUninit<GraphResult>>,
        wake: UnsafeCell<MaybeUninit<Waker>>,
    }

    impl Default for ReplyCell {
        fn default() -> Self {
            Self {
                state: UnsafeCell::new(ReplyState::default()),
                result: UnsafeCell::new(MaybeUninit::uninit()),
                wake: UnsafeCell::new(MaybeUninit::uninit()),
            }
        }
    }

    // The B mailbox serializes access to the two move-only slots.
    unsafe impl Sync for ReplyCell {}

    impl ReplyCell {
        fn slots(&self) -> ReplySlots {
            ReplySlots {
                result: self.result.get().cast(),
                wake: self.wake.get().cast(),
                result_size: size_of::<GraphResult>(),
                wake_size: size_of::<Waker>(),
            }
        }

        fn finish(&self, result: GraphResult) {
            let result = ManuallyDrop::new(result);
            let mut wake = MaybeUninit::uninit();
            let have_wake = unsafe { finish_device_reply(
                self.state.get(), self.slots(), (&raw const result).cast(), wake.as_mut_ptr(),
            ) };
            if have_wake {
                unsafe { wake.assume_init() }.wake();
            }
        }
    }

    impl Drop for ReplyCell {
        fn drop(&mut self) {
            let state = self.state.get_mut();
            if state.result != 0 {
                unsafe { self.result.get_mut().assume_init_drop() };
            }
            if state.wake != 0 {
                unsafe { self.wake.get_mut().assume_init_drop() };
            }
        }
    }

    #[doc(hidden)]
    pub struct GraphReply {
        pending: Option<Arc<ReplyCell>>,
    }

    impl GraphReply {
        pub fn finish(mut self, result: GraphResult) {
            self.pending.take().unwrap().finish(result);
        }
    }

    impl Drop for GraphReply {
        fn drop(&mut self) {
            if let Some(pending) = self.pending.take() {
                pending.finish(Err("compiler device abandoned an accepted reply".into()));
            }
        }
    }

    type Submit = dyn Fn(GraphWork, Vec<GraphReply>) + Send + Sync;
    pub(crate) struct Device(Box<Submit>);

    struct PendingReply(Arc<ReplyCell>);

    impl Future for PendingReply {
        type Output = GraphResult;

        fn poll(self: Pin<&mut Self>, context: &mut Context<'_>) -> Poll<Self::Output> {
            let incoming = ManuallyDrop::new(context.waker().clone());
            let mut ready = MaybeUninit::uninit();
            let mut prior = MaybeUninit::uninit();
            let outcome = unsafe { take_device_reply(
                self.0.state.get(), self.0.slots(), ready.as_mut_ptr(), (&raw const incoming).cast(),
                prior.as_mut_ptr(),
            ) };
            match outcome {
                1 => {
                    drop(ManuallyDrop::into_inner(incoming));
                    Poll::Ready(unsafe { ready.assume_init() })
                }
                2 => {
                    unsafe { prior.assume_init_drop() };
                    Poll::Pending
                }
                _ => Poll::Pending,
            }
        }
    }

    impl Device {
        pub(crate) async fn evaluate(&self, work: GraphWork) -> GraphResult {
            let pending = Arc::new(ReplyCell::default());
            (self.0)(work, vec![GraphReply { pending: Some(pending.clone()) }]);
            PendingReply(pending).await
        }
    }

    impl Compiler {
        /// Adds the executor selected by this compilation invocation.
        /// The executor owes one reply for each output, including capacity refusal.
        ///
        /// # Safety
        /// Every evaluated reply must satisfy the compiler's condition-query semantics
        /// for its original request. The compiler consumes the reply as proof.
        #[doc(hidden)]
        pub unsafe fn with_graph_device(
            mut self,
            submit: impl Fn(GraphWork, Vec<GraphReply>) + Send + Sync + 'static,
        ) -> Self {
            self.device = Some(Arc::new(Device(Box::new(submit))));
            self
        }

        pub(crate) fn graph_device(&self) -> Option<Arc<Device>> {
            self.device.clone()
        }
    }

    impl Worker {
        pub(crate) fn wait_for_device<T>(&self, operation: impl Future<Output = T>) -> io::Result<T> {
            struct ReplyReady(mpsc::SyncSender<()>);

            impl Wake for ReplyReady {
                fn wake(self: Arc<Self>) {
                    let _ = self.0.try_send(());
                }
            }

            let (sender, receiver) = mpsc::sync_channel(1);
            let wake = Waker::from(Arc::new(ReplyReady(sender)));
            let mut context = Context::from_waker(&wake);
            let mut operation = std::pin::pin!(operation);
            loop {
                match operation.as_mut().poll(&mut context) {
                    Poll::Ready(result) => return Ok(result),
                    Poll::Pending => self.wait_for_work(|| receiver.recv())?.map_err(io::Error::other)?,
                }
            }
        }
    }
}
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use graph_replies::{GraphAnswer, GraphReply, GraphResult, GraphWork};
#[cfg(feature = "compiler")]
pub(crate) use graph_replies::Device as GraphDevice;

#[derive(Clone)]
pub struct Compiler {
    resources: Arc<Resources>,
    max_parameter_bytes: u32,
    #[cfg(feature = "compiler")]
    pub(crate) borrow_solve_observer: Option<Arc<BorrowSolveObserver>>,
    #[cfg(feature = "compiler")]
    device: Option<Arc<GraphDevice>>,
}
struct Resources {
    workers: usize,
    local: LocalPermits,
    #[cfg(feature = "compiler")]
    bootstrap_jobserver: Option<JobserverHandle>,
    #[cfg(all(feature = "installed", feature = "compiler"))]
    sdk_input: Mutex<Option<Arc<crate::object::InstalledSdk>>>,
}


#[cfg(feature = "compiler")]
#[repr(C)]
struct JobserverEvent { event: *mut c_void, status: u32 }

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.build_schedule::open_inherited_jobserver"]
    fn open_inherited_jobserver() -> *mut c_void;
    #[link_name = "bootstrap.build_schedule::close_jobserver_handle"]
    fn close_jobserver_handle(object: *mut c_void);
    #[link_name = "bootstrap.build_schedule::create_jobserver_event"]
    fn create_jobserver_event() -> JobserverEvent;
    #[link_name = "bootstrap.build_schedule::acquire_jobserver_permit"]
    fn acquire_jobserver_permit(semaphore: *mut c_void) -> u32;
    #[link_name = "bootstrap.build_schedule::release_jobserver_permit"]
    fn release_jobserver_permit(semaphore: *mut c_void);
}

#[cfg(feature = "compiler")]
struct JobserverHandle(NonNull<c_void>);

// A Windows wait handle can be shared with threads until its owning scope closes it.
#[cfg(feature = "compiler")]
unsafe impl Send for JobserverHandle {}
#[cfg(feature = "compiler")]
unsafe impl Sync for JobserverHandle {}

#[cfg(feature = "compiler")]
impl Drop for JobserverHandle {
    fn drop(&mut self) {
        unsafe { close_jobserver_handle(self.0.as_ptr()) };
    }
}

#[cfg(feature = "compiler")]
pub(crate) struct SharedBatch<'a> {
    semaphore: &'a JobserverHandle,
    done: JobserverHandle,
}

#[cfg(feature = "compiler")]
impl SharedBatch<'_> {
    pub(crate) fn handles(&self) -> (*mut c_void, *mut c_void) {
        (self.done.0.as_ptr(), self.semaphore.0.as_ptr())
    }

    fn scope(&self) -> parallel::BatchScope {
        let (done, semaphore) = self.handles();
        parallel::BatchScope { local: 0, done, semaphore }
    }
}

#[repr(C)]
struct CompilerSlot { index: usize, status: u32 }

#[derive(Clone, Copy)]
#[repr(C)]
struct AssignedProcessor { mask: usize, group: u16 }

#[allow(dead_code)] // Produced by bootstrap.host_sdk.
#[repr(u32)]
enum ProcessorSelectionError { None, Empty, Duplicate, OutsideMask }

#[repr(C)]
struct CompilerSlotSelection { pool: *mut c_void, error: ProcessorSelectionError }

unsafe extern "C" {
    #[link_name = "bootstrap.host_sdk::create_compiler_slots"]
    fn create_compiler_slots(workers: usize) -> *mut c_void;
    #[link_name = "bootstrap.host_sdk::create_bound_compiler_slots"]
    fn create_bound_compiler_slots(workers: usize, processors: *const Processor) -> CompilerSlotSelection;
    #[link_name = "bootstrap.host_sdk::take_compiler_slot"]
    fn take_compiler_slot(pool: NonNull<c_void>, wait: u32) -> CompilerSlot;
    #[link_name = "bootstrap.host_sdk::drop_compiler_slots"]
    fn drop_compiler_slots(pool: NonNull<c_void>);
    #[cfg(windows)]
    #[link_name = "bootstrap.host_sdk::bind_compiler_thread"]
    fn bind_compiler_thread(group: u16, mask: usize) -> u32;
}

struct LocalPermits(NonNull<c_void>);
// B synchronizes all accesses. Each worker keeps the Resources owner alive
// while it can take, wait for, or return a slot.
unsafe impl Send for LocalPermits {}
unsafe impl Sync for LocalPermits {}

impl LocalPermits {
    fn new(workers: usize) -> Self {
        Self::own(unsafe { create_compiler_slots(workers) }, workers)
    }

    fn own(pool: *mut c_void, workers: usize) -> Self {
        Self(NonNull::new(pool).unwrap_or_else(|| {
            let layout = Layout::array::<usize>(workers).expect("capacity overflow");
            handle_alloc_error(layout)
        }))
    }

    fn on_processors(processors: &[Processor]) -> io::Result<Self> {
        let selected = unsafe { create_bound_compiler_slots(processors.len(), processors.as_ptr()) };
        let message = match selected.error {
            ProcessorSelectionError::None => return Ok(Self::own(selected.pool, processors.len())),
            ProcessorSelectionError::Empty => "编译CPU集合不能为空",
            ProcessorSelectionError::Duplicate => "编译CPU集合包含重复处理器",
            ProcessorSelectionError::OutsideMask => "处理器编号超出Windows组掩码宽度",
        };
        Err(io::Error::new(io::ErrorKind::InvalidInput, message))
    }

    fn try_take(&self) -> Option<usize> {
        let slot = unsafe { take_compiler_slot(self.0, 0) }.index;
        (slot != usize::MAX).then_some(slot)
    }

    fn take(&self) -> io::Result<usize> {
        let slot = unsafe { take_compiler_slot(self.0, 1) };
        if slot.status == 0 { Ok(slot.index) }
        else { Err(io::Error::from_raw_os_error(slot.status as i32)) }
    }
}
impl Drop for LocalPermits {
    fn drop(&mut self) {
        unsafe { drop_compiler_slots(self.0); }
    }
}

#[repr(C)]
struct CompilerLease {
    lock: u64,
    pool: *mut c_void,
    semaphore: *mut c_void,
    slot: usize,
    active: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.host_sdk::start_compiler_lease"]
    fn start_compiler_lease(pool: *mut c_void, semaphore: *mut c_void, slot: usize) -> CompilerLease;
    #[link_name = "bootstrap.host_sdk::compiler_lease_processor"]
    fn compiler_lease_processor(lease: *mut CompilerLease) -> AssignedProcessor;
    #[link_name = "bootstrap.host_sdk::return_compiler_lease"]
    fn return_compiler_lease(lease: *mut CompilerLease, release_shared: unsafe extern "C" fn(*mut c_void)) -> u32;
    #[link_name = "bootstrap.host_sdk::resume_compiler_lease"]
    fn resume_compiler_lease(lease: *mut CompilerLease, acquire_shared: unsafe extern "C" fn(*mut c_void) -> u32) -> u32;
}

struct Permit {
    compiler: Compiler,
    lease: UnsafeCell<CompilerLease>,
}

// Compiler keeps the underlying pool and semaphore alive. B synchronizes
// changes to the lease shared by Worker handles.
unsafe impl Send for Permit {}
unsafe impl Sync for Permit {}

impl Drop for Permit {
    fn drop(&mut self) {
        unsafe { return_compiler_lease(self.lease.get(), release_jobserver_permit); }
    }
}
/// 一份正在执行的工作。共享引用不产生新的执行许可。
#[derive(Clone)]
pub(crate) struct Worker {
    permit: Arc<Permit>,
}
impl Compiler {
    /// 普通本机调用的资源估计。需要组合多个调用时，共享同一Compiler或其clone。
    pub fn available() -> io::Result<Self> {
        Ok(Self::with_workers(thread::available_parallelism()?))
    }
    pub fn with_workers(workers: NonZeroUsize) -> Self {
        Self::resources(workers.get(), LocalPermits::new(workers.get()))
    }
    /// 每个活动工作绑定到所选处理器之一；OS拒绝真实绑定时直接报错。
    pub fn on_processors(processors: Vec<Processor>) -> io::Result<Self> {
        let local = LocalPermits::on_processors(&processors)?;
        Ok(Self::resources(processors.len(), local))
    }
    fn resources(workers: usize, local: LocalPermits) -> Self {
        Self { max_parameter_bytes: 128, resources: Arc::new(Resources {
            workers, local,
            #[cfg(feature = "compiler")]
            bootstrap_jobserver: None,
            #[cfg(all(feature = "installed", feature = "compiler"))]
            sdk_input: Mutex::new(None),
        }),
            #[cfg(feature = "compiler")]
            borrow_solve_observer: None,
            #[cfg(feature = "compiler")]
            device: None,
        }
    }
    pub fn workers(&self) -> usize { self.resources.workers }
    #[cfg(feature = "compiler")]
    #[doc(hidden)]
    pub fn bootstrap_worker() -> io::Result<Self> {
        // The launcher retains the one permit for this process's initial work.
        let semaphore = NonNull::new(unsafe { open_inherited_jobserver() })
            .ok_or_else(|| io::Error::other("B引导编译缺少继承的Cargo工作许可"))?;
        let mut compiler = Self::with_workers(NonZeroUsize::MIN);
        Arc::get_mut(&mut compiler.resources).unwrap().bootstrap_jobserver = Some(JobserverHandle(semaphore));
        Ok(compiler)
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn shared_batch(&self) -> io::Result<Option<SharedBatch<'_>>> {
        let Some(semaphore) = &self.resources.bootstrap_jobserver else { return Ok(None) };
        let event = unsafe { create_jobserver_event() };
        let done = NonNull::new(event.event).ok_or_else(|| io::Error::from_raw_os_error(event.status as i32))?;
        Ok(Some(SharedBatch { semaphore, done: JobserverHandle(done) }))
    }

    /// 本次新生成参数布局的字节上限；不会查询或改变执行设备。
    pub fn with_max_parameter_bytes(mut self, bytes: u32) -> Self {
        self.max_parameter_bytes = bytes;
        self
    }
    pub fn max_parameter_bytes(&self) -> u32 { self.max_parameter_bytes }
    #[cfg(all(feature = "installed", feature = "compiler"))]
    pub(crate) fn installed_sdk(&self) -> io::Result<Arc<crate::object::InstalledSdk>> {
        let mut input = self.resources.sdk_input.lock().unwrap();
        let sdk = match &mut *input {
            Some(sdk) => sdk,
            empty => empty.insert(Arc::new(crate::object::InstalledSdk::open()?)),
        };
        Ok(Arc::clone(sdk))
    }
    fn with_lease(&self, semaphore: *mut c_void, slot: usize) -> Worker {
        Worker { permit: Arc::new(Permit {
            compiler: self.clone(),
            lease: UnsafeCell::new(unsafe { start_compiler_lease(self.resources.local.0.as_ptr(), semaphore, slot) }),
        }) }
    }
    fn worker(&self, slot: usize) -> Worker {
        self.with_lease(ptr::null_mut(), slot)
    }
    #[cfg(feature = "compiler")]
    pub(crate) unsafe fn inherited_worker(&self, semaphore: *mut c_void) -> Worker {
        // The caller transfers one acquired permit from this compiler's inherited semaphore.
        self.with_lease(semaphore, usize::MAX)
    }
    pub(crate) fn try_worker(&self) -> Option<Worker> {
        self.resources.local.try_take().map(|slot| self.worker(slot))
    }
    pub(crate) fn execute<T: Send, E: Send>(
        &self, compile: impl FnOnce(&Worker) -> Result<T, E> + Send,
    ) -> Result<T, Error<E>> {
        let slot = self.resources.local.take().map_err(Error::Resource)?;
        let worker = self.worker(slot);
        let Some(processor) = worker.processor() else {
            return compile(&worker).map_err(Error::Work);
        };
        thread::scope(|scope| {
            let current = &worker;
            let handle = thread::Builder::new().spawn_scoped(scope, move || {
                bind(processor).map_err(Error::Resource)?;
                compile(current).map_err(Error::Work)
            }).map_err(Error::Resource)?;
            handle.join().unwrap_or_else(|error| std::panic::resume_unwind(error))
        })
    }
    pub(crate) fn ast<T: Send>(
        &self, path: &std::path::Path,
        compile: impl FnOnce(&Worker) -> crate::ast::Result<T> + Send,
    ) -> crate::ast::Result<T> {
        self.execute(compile).map_err(|error| match error {
            Error::Work(error) => error,
            Error::Resource(error) => diagnostic(path, error),
        })
    }
}
pub(crate) fn diagnostic(path: &std::path::Path, error: io::Error) -> crate::ast::Diagnostic {
    crate::ast::Diagnostic {
        source: crate::ast::Source { path: path.into(), text: "".into() },
        span: crate::ast::Span::default(), code: "B020",
        message: format!("无法创建本机编译工作：{error}"),
    }
}
impl Worker {
    pub(crate) fn compiler(&self) -> &Compiler { &self.permit.compiler }
    #[cfg(all(feature = "compiler", not(feature = "installed")))]
    pub(crate) fn runtime_cargo(
        &self, request: crate::object::RuntimeCargoRequest<'_>,
    ) -> crate::file_bytes::ProcessOutput {
        unsafe extern "C" {
            #[link_name = "bootstrap.runtime_report::launch_runtime_cargo"]
            fn launch(
                request: crate::object::RuntimeCargoRequest<'_>, jobs: usize, mask: usize, group: u16,
            ) -> crate::file_bytes::ProcessOutput;
        }

        let processor = self.processor();
        let compiler = self.compiler();
        let mut helpers = Vec::new();
        if processor.is_none() && compiler.resources.bootstrap_jobserver.is_none() {
            helpers.extend(std::iter::from_fn(|| compiler.try_worker()));
        }
        let (mask, group) = processor.map_or((0, 0), |p| (p.mask, p.group));
        let output = unsafe { launch(request, 1 + helpers.len(), mask, group) };
        drop(helpers);
        output
    }

    fn processor(&self) -> Option<AssignedProcessor> {
        let processor = unsafe { compiler_lease_processor(self.permit.lease.get()) };
        (processor.mask != 0).then_some(processor)
    }
    pub(crate) fn bind(&self) -> io::Result<()> {
        if let Some(processor) = self.processor() {
            bind(processor)?;
        }
        Ok(())
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn wait_for_work<T>(&self, wait: impl FnOnce() -> T) -> io::Result<T> {
        let lease = self.permit.lease.get();
        assert_ne!(unsafe { return_compiler_lease(lease, release_jobserver_permit) }, 0);
        let result = wait();
        let status = unsafe { resume_compiler_lease(lease, acquire_jobserver_permit) };
        if status != 0 { return Err(io::Error::from_raw_os_error(status as i32)); }
        self.bind()?;
        Ok(result)
    }
}
#[cfg(windows)]
fn bind(processor: AssignedProcessor) -> io::Result<()> {
    let status = unsafe { bind_compiler_thread(processor.group, processor.mask) };
    if status == 0 { Ok(()) }
    else { Err(io::Error::from_raw_os_error(status as i32)) }
}
#[cfg(not(windows))]
fn bind(_: AssignedProcessor) -> io::Result<()> {
    Err(io::Error::new(io::ErrorKind::Unsupported, "显式编译CPU选择仅实现Windows处理器组"))
}

#[cfg(feature = "compiler")]
pub(crate) mod parallel {
    use super::Worker;
    use std::{ffi::c_void, fmt, io, mem::size_of, ptr, sync::Mutex, thread};

    struct StopOnUnwind<F: Fn()>(F);
    impl<F: Fn()> Drop for StopOnUnwind<F> {
        fn drop(&mut self) {
            if thread::panicking() {
                (self.0)();
            }
        }
    }
    pub(crate) enum Error<E> {
        Resource(io::Error),
        Work(E),
    }
    impl<E: fmt::Display> fmt::Display for Error<E> {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self {
                Self::Resource(error) => error.fmt(f),
                Self::Work(error) => error.fmt(f),
            }
        }
    }

    #[repr(C)]
    struct BatchOrder {
        claimed: usize,
        limit: usize,
        failure: usize,
        done: usize,
    }

    #[repr(C)]
    struct BatchClaim { ordinal: usize, last: u32 }

    #[repr(C)]
    struct BatchFailure { stop: u32, retain: u32 }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct BatchValues {
        output: *mut c_void,
        initialized: *mut u8,
        stride: usize,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.build_schedule::claim_batch"]
        fn claim_batch(order: &mut BatchOrder) -> BatchClaim;
        #[link_name = "bootstrap.build_schedule::stop_batch"]
        fn stop_batch(order: &mut BatchOrder) -> u32;
        #[link_name = "bootstrap.build_schedule::fail_batch"]
        fn fail_batch(order: &mut BatchOrder, ordinal: usize) -> BatchFailure;
        #[link_name = "bootstrap.build_schedule::batch_output_slot"]
        fn batch_output_slot(values: BatchValues, ordinal: usize) -> *mut c_void;
        #[link_name = "bootstrap.build_schedule::release_batch_outputs"]
        fn release_batch_outputs(values: BatchValues, count: usize, destroy: unsafe extern "C" fn(*mut c_void));
    }

    struct Batch<I, E> {
        jobs: Option<I>,
        error: Option<E>,
        order: BatchOrder,
    }

    #[repr(C)]
    pub(super) struct BatchScope {
        pub(super) local: usize,
        pub(super) done: *mut c_void,
        pub(super) semaphore: *mut c_void,
    }

    #[repr(C)]
    struct BatchBounds { claimed: usize, limit: usize }

    #[repr(C)]
    struct BatchLaunchHost {
        bounds: unsafe extern "C" fn(*const c_void) -> BatchBounds,
        spawn: unsafe extern "C" fn(*mut c_void, *mut c_void) -> u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.build_schedule::launch_batch"]
        fn launch_batch(scope: BatchScope, context: *mut c_void, host: BatchLaunchHost) -> u32;
    }

    // The callback only receives permits and starts scoped threads. User iterator,
    // context and compile panics stay on the Rust worker and follow the original join.
    struct Launch<'a, I, E, F> {
        queue: &'a Mutex<Batch<I, E>>,
        spawn: F,
        error: Option<io::Error>,
    }

    impl<I, E, F: FnMut(*mut c_void) -> io::Result<bool>> Launch<'_, I, E, F> {
        unsafe extern "C" fn bounds(context: *const c_void) -> BatchBounds {
            let launch = unsafe { &*context.cast::<Self>() };
            match launch.queue.lock() {
                Ok(batch) => BatchBounds { claimed: batch.order.claimed, limit: batch.order.limit },
                Err(_) => BatchBounds { claimed: 0, limit: 0 },
            }
        }

        unsafe extern "C" fn spawn(context: *mut c_void, semaphore: *mut c_void) -> u32 {
            let launch = unsafe { &mut *context.cast::<Self>() };
            match (launch.spawn)(semaphore) {
                Ok(started) => u32::from(started),
                Err(error) => {
                    launch.error = Some(error);
                    0
                }
            }
        }

        fn run(mut self, scope: BatchScope) -> io::Result<()> {
            let host = BatchLaunchHost { bounds: Self::bounds, spawn: Self::spawn };
            let status = unsafe { launch_batch(scope, ptr::from_mut(&mut self).cast(), host) };
            if status != 0 { return Err(io::Error::from_raw_os_error(status as i32)); }
            self.error.map_or(Ok(()), Err)
        }
    }

    struct BatchOutputs<R> {
        values: Vec<R>,
        initialized: Vec<u8>,
        slots: BatchValues,
    }

    // The owning scope joins every worker before reading or destroying the slots.
    // Each ordinal is handed out once under the iterator's original lock.
    unsafe impl<R: Send> Sync for BatchOutputs<R> {}

    unsafe extern "C" fn drop_output<R>(value: *mut c_void) {
        unsafe { ptr::drop_in_place(value.cast::<R>()) };
    }

    impl<R> BatchOutputs<R> {
        fn new(count: usize) -> Self {
            let mut values = Vec::<R>::with_capacity(count);
            let mut initialized = vec![0; count];
            let slots = BatchValues {
                output: values.as_mut_ptr().cast(),
                initialized: initialized.as_mut_ptr(),
                stride: size_of::<R>(),
            };
            Self { values, initialized, slots }
        }

        fn write(&self, ordinal: usize, value: R) {
            unsafe { batch_output_slot(self.slots, ordinal).cast::<R>().write(value) };
        }

        fn finish(mut self, claimed: usize) -> Vec<R> {
            self.initialized.clear();
            unsafe { self.values.set_len(claimed) };
            std::mem::take(&mut self.values)
        }
    }

    impl<R> Drop for BatchOutputs<R> {
        fn drop(&mut self) {
            unsafe { release_batch_outputs(self.slots, self.initialized.len(), drop_output::<R>) };
        }
    }

    pub(crate) fn try_map<T, C, R, E>(
        current: &Worker,
        jobs: impl IntoIterator<Item = T, IntoIter: ExactSizeIterator + Send>,
        context: impl Fn(&Worker) -> C + Sync,
        compile: impl Fn(&mut C, T) -> Result<R, E> + Sync,
    ) -> Result<Vec<R>, Error<E>>
    where
        T: Send,
        R: Send,
        E: Send,
    {
        let jobs = jobs.into_iter();
        let count = jobs.len();
        if count == 0 {
            return Ok(Vec::new());
        }
        let dispatch = if count > 1 {
            current.compiler().shared_batch().map_err(Error::Resource)?
        } else {
            None
        };
        let queue = Mutex::new(Batch {
            jobs: Some(jobs), error: None,
            order: BatchOrder {
                claimed: 0, limit: count, failure: usize::MAX,
                done: dispatch.as_ref().map_or(0, |batch| batch.scope().done as usize),
            },
        });
        let outputs = BatchOutputs::new(count);
        let stop = || {
            let pending = {
                let mut batch = queue.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
                if unsafe { stop_batch(&mut batch.order) } != 0 { batch.jobs.take() } else { None }
            };
            drop(pending);
        };
        let take = || {
            let mut batch = queue.lock().unwrap();
            match batch.jobs.as_mut()?.next() {
                Some(job) => {
                    let claim = unsafe { claim_batch(&mut batch.order) };
                    if claim.last != 0 {
                        batch.jobs.take();
                    }
                    Some((claim.ordinal, job))
                }
                None => {
                    unsafe { stop_batch(&mut batch.order) };
                    batch.jobs.take();
                    None
                }
            }
        };
        let fail = |ordinal, error| {
            let (pending, discarded) = {
                let mut batch = queue.lock().unwrap();
                let decision = unsafe { fail_batch(&mut batch.order, ordinal) };
                let pending = if decision.stop != 0 { batch.jobs.take() } else { None };
                let discarded = if decision.retain != 0 { batch.error.replace(error) } else { Some(error) };
                (pending, discarded)
            };
            drop(pending);
            drop(discarded);
        };
        let worker = |current: &Worker| {
            let _unwind = StopOnUnwind(&stop);
            let mut context = context(current);
            while let Some((ordinal, job)) = take() {
                match compile(&mut context, job) {
                    Ok(value) => outputs.write(ordinal, value),
                    Err(error) => fail(ordinal, error),
                }
            }
        };
        thread::scope(|scope| {
            let mut handles = Vec::new();
            Launch {
                queue: &queue,
                error: None,
                spawn: |_| {
                    let Some(helper) = current.compiler().try_worker() else { return Ok(false); };
                    let worker = &worker;
                    let stop = &stop;
                    handles.push(thread::Builder::new().spawn_scoped(scope, move || {
                        if let Err(error) = helper.bind() {
                            stop();
                            return Err(error);
                        }
                        worker(&helper);
                        Ok(())
                    })?);
                    Ok(true)
                },
            }.run(BatchScope { local: count - 1, done: ptr::null_mut(), semaphore: ptr::null_mut() })
                .map_err(|error| { stop(); Error::Resource(error) })?;
            let dispatcher = dispatch.as_ref()
                .map(|batch| {
                    let worker = &worker;
                    let queue = &queue;
                    let stop = &stop;
                    let compiler = current.compiler();
                    thread::Builder::new().spawn_scoped(scope, move || {
                        let _unwind = StopOnUnwind(stop);
                        let mut helpers = Vec::new();
                        let result = Launch {
                            queue,
                            error: None,
                            spawn: |semaphore| {
                                let executing = unsafe { compiler.inherited_worker(semaphore) };
                                helpers.push(thread::Builder::new().spawn_scoped(scope, move || worker(&executing))?);
                                Ok(true)
                            },
                        }.run(batch.scope());
                        if result.is_err() { stop(); }
                        for handle in helpers {
                            handle.join().unwrap_or_else(|error| std::panic::resume_unwind(error));
                        }
                        result
                    }).map_err(|error| { stop(); Error::Resource(error) })
                })
                .transpose()?;
            worker(current);
            for handle in handles {
                handle.join().unwrap_or_else(|error| std::panic::resume_unwind(error)).map_err(Error::Resource)?;
            }
            if let Some(dispatcher) = dispatcher {
                dispatcher.join().unwrap_or_else(|error| std::panic::resume_unwind(error)).map_err(Error::Resource)?;
            }
            Ok::<_, Error<E>>(())
        })?;
        let batch = queue.into_inner().unwrap();
        match batch.error {
            Some(error) => Err(Error::Work(error)),
            None => Ok(outputs.finish(batch.order.claimed)),
        }
    }
}
