use super::SourceRoute;
use crate::{ast::Result, build::InputDeclarations, compiler::{Worker, diagnostic}, names::Bytes};
use std::{cell::UnsafeCell, ffi::c_void, io, marker::PhantomData, mem::{offset_of, size_of}, path::Path, ptr, sync::Arc};

pub(super) type SharedInputs = Arc<InputDeclarations>;
type Outcome = Result<SharedInputs>;

#[derive(Default)]
#[repr(C)]
struct CheckTable {
    lock: usize,
    rows: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[derive(Default)]
pub(crate) struct EntryChecks {
    table: UnsafeCell<CheckTable>,
}

// Blink serializes the table and publishes each typed value through its own lock.
unsafe impl Send for EntryChecks {}
unsafe impl Sync for EntryChecks {}

#[repr(C)]
struct CheckKey {
    name: Bytes,
    route: u32,
    cpu_signature: u32,
}

#[repr(C)]
struct CheckLease {
    job: *mut c_void,
    producer: u32,
}

pub(super) struct EntryCheck<'a> {
    lease: CheckLease,
    table: PhantomData<&'a EntryChecks>,
}

#[repr(C)]
struct EntryResult {
    lock: usize,
    value: Outcome,
}

const VALUE_OFFSET: u32 = offset_of!(EntryResult, value) as u32;

#[repr(C)]
struct CheckHost {
    context: *mut c_void,
    produce: unsafe extern "C" fn(*mut c_void, *mut c_void),
    wait: unsafe extern "C" fn(*mut c_void, *mut c_void),
}

unsafe extern "C" {
    #[link_name = "bootstrap.capture_inputs::select_entry_check"]
    fn select_entry_check(owner: *mut CheckTable, key: CheckKey, job_bytes: u32) -> CheckLease;
    #[link_name = "bootstrap.capture_inputs::finish_entry_check"]
    fn finish_entry_check(lease: CheckLease, value_offset: u32, host: CheckHost) -> *const c_void;
    #[link_name = "bootstrap.capture_inputs::wait_entry_check"]
    fn wait_entry_check(job: *mut c_void);
    #[link_name = "bootstrap.capture_inputs::release_entry_checks"]
    fn release_entry_checks(owner: *mut CheckTable, value_offset: u32, destroy: unsafe extern "C" fn(*mut c_void));
}

struct Work<'a, F> {
    worker: &'a Worker,
    check: Option<F>,
    waited: io::Result<()>,
}

unsafe extern "C" fn produce<F: FnOnce() -> Result<InputDeclarations>>(context: *mut c_void, value: *mut c_void) {
    let work = unsafe { &mut *context.cast::<Work<'_, F>>() };
    // Blink invokes the producer only for the newly selected lease.
    let check = unsafe { work.check.take().unwrap_unchecked() };
    unsafe { value.cast::<Outcome>().write(check().map(Arc::new)) };
}

unsafe extern "C" fn wait<F>(context: *mut c_void, job: *mut c_void) {
    let work = unsafe { &mut *context.cast::<Work<'_, F>>() };
    work.waited = work.worker.wait_for_work(|| unsafe { wait_entry_check(job) });
}

unsafe extern "C" fn destroy(value: *mut c_void) {
    unsafe { ptr::drop_in_place(value.cast::<Outcome>()) };
}

impl EntryChecks {
    pub(super) fn select(&self, name: &str, route: SourceRoute, cpu_signature: bool) -> EntryCheck<'_> {
        let key = CheckKey { name: Bytes::new(name), route: route as u32, cpu_signature: cpu_signature.into() };
        let lease = unsafe { select_entry_check(self.table.get(), key, size_of::<EntryResult>() as u32) };
        EntryCheck { lease, table: PhantomData }
    }
}

impl Drop for EntryChecks {
    fn drop(&mut self) {
        unsafe { release_entry_checks(self.table.get(), VALUE_OFFSET, destroy) };
    }
}

impl EntryCheck<'_> {
    pub(super) fn run<F: FnOnce() -> Result<InputDeclarations>>(self, worker: &Worker, source: &Path, check: F) -> Outcome {
        let mut work = Work { worker, check: Some(check), waited: Ok(()) };
        let value = unsafe {
            finish_entry_check(self.lease, VALUE_OFFSET, CheckHost {
                context: ptr::from_mut(&mut work).cast(), produce: produce::<F>, wait: wait::<F>,
            })
        };
        work.waited.map_err(|error| diagnostic(source, error))?;
        unsafe { (&*value.cast::<Outcome>()).clone() }
    }
}
