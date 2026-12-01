//! 调用方持有的本机编译资源；所有活动工作借用同一份执行许可。
use std::{
    alloc::{Layout, handle_alloc_error},
    ffi::c_void,
    io,
    num::NonZeroUsize,
    ptr::NonNull,
    sync::{Arc, Mutex},
    thread,
};
use crate::parallel::Error;
#[cfg(feature = "compiler")]
mod process;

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

#[derive(Clone)]
pub struct Compiler {
    resources: Arc<Resources>,
    max_parameter_bytes: u32,
    #[cfg(feature = "compiler")]
    pub(crate) borrow_solve_observer: Option<Arc<BorrowSolveObserver>>,
}
struct Resources {
    workers: usize,
    local: LocalPermits,
    #[cfg(feature = "compiler")]
    bootstrap_jobserver: Option<JobserverHandle>,
    #[cfg(all(feature = "installed", feature = "compiler"))]
    sdk_input: Mutex<Option<crate::object::InstalledSdk>>,
}


#[cfg(feature = "compiler")]
#[repr(C)]
struct JobserverEvent { event: *mut c_void, status: u32 }

#[cfg(feature = "compiler")]
#[repr(C)]
struct JobserverWait { acquired: u32, status: u32 }

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.build_schedule::open_inherited_jobserver"]
    fn open_inherited_jobserver() -> *mut c_void;
    #[link_name = "bootstrap.build_schedule::close_jobserver_handle"]
    fn close_jobserver_handle(object: *mut c_void);
    #[link_name = "bootstrap.build_schedule::create_jobserver_event"]
    fn create_jobserver_event() -> JobserverEvent;
    #[link_name = "bootstrap.build_schedule::finish_jobserver_batch"]
    fn finish_jobserver_batch(event: *mut c_void);
    #[link_name = "bootstrap.build_schedule::wait_jobserver_batch"]
    fn wait_jobserver_batch(event: *mut c_void, semaphore: *mut c_void) -> JobserverWait;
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
    compiler: &'a Compiler,
    semaphore: &'a JobserverHandle,
    done: JobserverHandle,
}

#[cfg(feature = "compiler")]
impl SharedBatch<'_> {
    pub(crate) fn finish(&self) {
        unsafe { finish_jobserver_batch(self.done.0.as_ptr()) };
    }

    pub(crate) fn take(&self) -> io::Result<Option<Worker>> {
        let semaphore = self.semaphore.0.as_ptr();
        let waited = unsafe { wait_jobserver_batch(self.done.0.as_ptr(), semaphore) };
        if waited.status != 0 {
            return Err(io::Error::from_raw_os_error(waited.status as i32));
        }
        Ok((waited.acquired != 0).then(|| self.compiler.with_lease(CpuLease::Shared(semaphore))))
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
    #[link_name = "bootstrap.host_sdk::release_compiler_slot"]
    fn release_compiler_slot(pool: NonNull<c_void>, slot: usize);
    #[link_name = "bootstrap.host_sdk::drop_compiler_slots"]
    fn drop_compiler_slots(pool: NonNull<c_void>);
    #[link_name = "bootstrap.host_sdk::compiler_slot_processor"]
    fn compiler_slot_processor(pool: NonNull<c_void>, slot: usize) -> AssignedProcessor;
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

    fn processor(&self, slot: usize) -> Option<AssignedProcessor> {
        let processor = unsafe { compiler_slot_processor(self.0, slot) };
        (processor.mask != 0).then_some(processor)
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

enum CpuLease {
    Local(usize),
    #[cfg(feature = "compiler")]
    Shared(*mut c_void),
}

// A shared lease borrows the semaphore owned by its enclosing Permit.compiler.
unsafe impl Send for CpuLease {}
struct Permit {
    compiler: Compiler,
    lease: Mutex<Option<CpuLease>>,
}
impl Permit {
    fn release(&self, lease: CpuLease) {
        match lease {
            CpuLease::Local(slot) => {
                unsafe { release_compiler_slot(self.compiler.resources.local.0, slot); }
            }
            #[cfg(feature = "compiler")]
            CpuLease::Shared(semaphore) => unsafe { release_jobserver_permit(semaphore) },
        }
    }
}
impl Drop for Permit {
    fn drop(&mut self) {
        if let Some(lease) = self.lease.get_mut().unwrap().take() {
            self.release(lease);
        }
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
        Ok(Some(SharedBatch { compiler: self, semaphore, done: JobserverHandle(done) }))
    }

    /// 本次新生成参数布局的字节上限；不会查询或改变执行设备。
    pub fn with_max_parameter_bytes(mut self, bytes: u32) -> Self {
        self.max_parameter_bytes = bytes;
        self
    }
    pub fn max_parameter_bytes(&self) -> u32 { self.max_parameter_bytes }
    #[cfg(all(feature = "installed", feature = "compiler"))]
    pub(crate) fn with_sdk_input<T>(&self, use_root: impl FnOnce(&std::path::Path) -> T) -> io::Result<T> {
        let mut input = self.resources.sdk_input.lock().unwrap();
        let sdk = match &mut *input {
            Some(sdk) => sdk,
            empty => empty.insert(crate::object::InstalledSdk::open()?),
        };
        Ok(use_root(&sdk.root))
    }
    fn with_lease(&self, lease: CpuLease) -> Worker {
        Worker { permit: Arc::new(Permit {
            compiler: self.clone(),
            lease: Mutex::new(Some(lease)),
        }) }
    }
    fn worker(&self, slot: usize) -> Worker {
        self.with_lease(CpuLease::Local(slot))
    }
    pub(crate) fn try_worker(&self) -> Option<Worker> {
        self.resources.local.try_take().map(|slot| self.worker(slot))
    }
    pub(crate) fn execute<T: Send, E: Send>(
        &self, compile: impl FnOnce(&Worker) -> Result<T, E> + Send,
    ) -> Result<T, Error<E>> {
        let slot = self.resources.local.take().map_err(Error::Resource)?;
        let worker = self.worker(slot);
        let Some(processor) = self.resources.local.processor(slot) else {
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
    fn processor(&self) -> Option<AssignedProcessor> {
        let lease = self.permit.lease.lock().unwrap();
        let slot = match lease.as_ref()? {
            CpuLease::Local(slot) => *slot,
            #[cfg(feature = "compiler")]
            CpuLease::Shared(_) => return None,
        };
        self.compiler().resources.local.processor(slot)
    }
    pub(crate) fn bind(&self) -> io::Result<()> {
        if let Some(processor) = self.processor() {
            bind(processor)?;
        }
        Ok(())
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn wait_for_work<T>(&self, wait: impl FnOnce() -> T) -> io::Result<T> {
        let lease = self.permit.lease.lock().unwrap().take().unwrap();
        let shared = match &lease {
            CpuLease::Shared(semaphore) => Some(*semaphore),
            CpuLease::Local(_) => None,
        };
        self.permit.release(lease);
        let result = wait();
        let lease = if let Some(semaphore) = shared {
            let status = unsafe { acquire_jobserver_permit(semaphore) };
            if status != 0 { return Err(io::Error::from_raw_os_error(status as i32)); }
            CpuLease::Shared(semaphore)
        } else {
            CpuLease::Local(self.compiler().resources.local.take()?)
        };
        *self.permit.lease.lock().unwrap() = Some(lease);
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
