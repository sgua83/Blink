use crate::{
    Dataset, DatasetWords, DomainBindings, Result,
    vulkan::{Device, GpuDataset, GpuProgram, Instance, Readback},
};
use blanguage::{ExecutableProgram, spirv::ProgramImage};
use blanguage::compiler::{GraphAnswer, GraphReply, GraphResult, GraphWork};
use std::{ffi::c_void, io, num::NonZeroU32, path::Path, ptr::NonNull, slice, sync::Arc, thread, time::Instant};

#[repr(C)]
#[derive(Clone, Copy)]
struct Words {
    data: *const u32,
    words: usize,
}

impl Words {
    fn borrow(words: &[u32]) -> Self {
        Self { data: words.as_ptr(), words: words.len() }
    }
}

#[repr(C)]
struct BatchRequest {
    input: [Words; 5],
    capacity: [u32; 4],
    plans: Words,
    layers: Words,
    jobs: Words,
    outputs: Words,
}

impl From<&GraphWork> for BatchRequest {
    fn from(work: &GraphWork) -> Self {
        Self {
            input: std::array::from_fn(|i| Words::borrow(&work.inputs[i].1)),
            capacity: work.capacity,
            plans: Words::borrow(work.plans.as_flattened()),
            layers: Words::borrow(work.layers.as_flattened()),
            jobs: Words::borrow(&work.jobs),
            outputs: Words::borrow(&work.outputs),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ReplySpan {
    maximum: u32,
    code_base: u32,
    code_count: u32,
    begin: usize,
    count: usize,
}

#[repr(C)]
struct Recipient {
    output: usize,
    request: usize,
    ordinal: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct BatchView {
    allocation: *mut c_void,
    inputs: [Words; 8],
    capacity: [u64; 4],
    widest: u32,
    roots: *const [u32; 2],
    spans: *const ReplySpan,
    recipients: *const Recipient,
    outputs: usize,
    consumers: usize,
}

struct PackedBatch(BatchView);

impl Drop for PackedBatch {
    fn drop(&mut self) {
        unsafe { release_device_batch(self.0) };
    }
}

#[repr(C)]
struct DeviceDispatchSettings {
    lanes: u32,
    steps: u32,
}

#[repr(C)]
struct DeviceDispatchLaunch {
    inputs: [Words; 8],
    buffers: [u32; 11],
    first_jobs: u32,
}

#[repr(C)]
struct DeviceDownloaded {
    words: *const u32,
    failed: u32,
}

#[repr(C)]
struct DeviceDispatchHost {
    prepare: unsafe extern "C" fn(*mut c_void, DeviceDispatchLaunch) -> u32,
    submit: unsafe extern "C" fn(*mut c_void, u32) -> u32,
    download: unsafe extern "C" fn(*mut c_void, u32) -> DeviceDownloaded,
    publish: unsafe extern "C" fn(*mut c_void, u32, *const [u32; 7], u32, u32) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.device_batch::join_device_graphs"]
    fn join_device_graphs(requests: *const BatchRequest, count: usize) -> BatchView;
    #[link_name = "bootstrap.device_batch::release_device_batch"]
    fn release_device_batch(batch: BatchView);
    #[link_name = "bootstrap.device_batch::restore_device_reply"]
    fn restore_device_reply(span: ReplySpan, rows: *mut [u32; 7], count: u32) -> u32;
    #[link_name = "bootstrap.device_dispatch::dispatch_device_graphs"]
    fn dispatch_device_graphs(
        batch: BatchView, settings: DeviceDispatchSettings, context: *mut c_void,
        host: DeviceDispatchHost,
    ) -> u32;
}

pub type Image = ProgramImage<ExecutableProgram>;

const EXPORT_BINDING: usize = 17;

struct Backend {
    device: Device,
    solver: GpuProgram,
    scan_lanes: NonZeroU32,
    step_limit: Option<NonZeroU32>,
    adapter: [u8; 16],
}

impl Backend {
    fn open(
        image: &Image,
        adapter: [u8; 16],
        step_limit: Option<NonZeroU32>,
        scan_lanes: NonZeroU32,
    ) -> Result<Self> {
        let mut selected = None;
        for physical in Instance::new()?.physical_devices()? {
            if physical.device_uuid()? == adapter && selected.replace(physical).is_some() {
                return Err(io::Error::other("requested Vulkan adapter UUID is ambiguous").into());
            }
        }
        let physical =
            selected.ok_or_else(|| io::Error::other("requested Vulkan adapter UUID is absent"))?;
        let device = physical.for_program(image.program())?;
        let solver = device.load(image.clone())?;
        Ok(Self {
            device,
            solver,
            scan_lanes,
            step_limit,
            adapter,
        })
    }

    fn available_bytes(&self) -> Option<u64> {
        let budget = self.device.memory_budget()?;
        budget
            .heaps
            .iter()
            .filter(|heap| heap.device_local)
            .map(|heap| heap.budget.min(heap.size).saturating_sub(heap.usage))
            .max()
    }

    fn solve_outputs(
        &self,
        batch: &PackedBatch,
        mut publish: impl FnMut(usize, Option<Vec<[u32; 7]>>) -> Result<()>,
    ) -> Result<()> {
        let mut device = DeviceDispatch {
            backend: self,
            batch: batch.0,
            readback: Readback::new(&self.device),
            bindings: None,
            words: None,
            error: None,
            publish: &mut publish,
        };
        let settings = DeviceDispatchSettings {
            lanes: self.scan_lanes.get(),
            steps: self.step_limit.map_or(u32::MAX, NonZeroU32::get),
        };
        let host = DeviceDispatchHost {
            prepare: DeviceDispatch::prepare,
            submit: DeviceDispatch::submit,
            download: DeviceDispatch::download,
            publish: DeviceDispatch::publish,
        };
        let status = unsafe { dispatch_device_graphs(batch.0, settings, (&raw mut device).cast(), host) };
        match device.error {
            Some(error) => Err(error),
            None if status == 0 => Ok(()),
            None => Err(io::Error::other("condition side dispatch extent").into()),
        }
    }
}

type PublishDevice<'a> = dyn FnMut(usize, Option<Vec<[u32; 7]>>) -> Result<()> + 'a;

struct DeviceDispatch<'a> {
    backend: &'a Backend,
    batch: BatchView,
    readback: Readback<'a>,
    bindings: Option<DomainBindings<GpuDataset>>,
    words: Option<DatasetWords>,
    error: Option<Box<dyn std::error::Error + Send + Sync>>,
    publish: &'a mut PublishDevice<'a>,
}

impl DeviceDispatch<'_> {
    fn status<T>(&mut self, result: Result<T>) -> Option<T> {
        match result {
            Ok(value) => Some(value),
            Err(error) => {
                self.error = Some(error);
                None
            }
        }
    }

    fn upload(&mut self, launch: DeviceDispatchLaunch) -> Result<()> {
        let program = self.backend.solver.program();
        let device = &self.backend.device;
        let strides = [15, 6, 7, 8, 1, 7, 2, 2];
        let host = launch.inputs.into_iter().zip(strides).enumerate().map(|(slot, (table, stride))| {
            let words = unsafe { slice::from_raw_parts(table.data, table.words) };
            Dataset::from_words(program, slot, (table.words / stride) as u32, words.to_vec())
                .map(crate::cpu::CpuDataset::from)
        }).collect::<Result<Vec<_>>>()?;
        let mut bindings = device.upload_domains(host)?.into_datasets();
        for (offset, count) in launch.buffers.into_iter().enumerate() {
            let slot = offset + 8;
            if slot == 9 {
                let clock = Dataset::from_words(program, slot, count, vec![0, launch.first_jobs])?;
                bindings.push(device.upload(clock)?);
            } else if slot == 10 {
                bindings.push(device.zeroed(program, slot, count)?);
            } else {
                bindings.push(device.allocate(program, slot, count)?);
            }
        }
        self.bindings = Some(bindings.into());
        Ok(())
    }

    unsafe extern "C" fn prepare(context: *mut c_void, launch: DeviceDispatchLaunch) -> u32 {
        let state = unsafe { &mut *context.cast::<DeviceDispatch<'_>>() };
        let result = state.upload(launch);
        u32::from(state.status(result).is_none())
    }

    unsafe extern "C" fn submit(context: *mut c_void, steps: u32) -> u32 {
        let state = unsafe { &mut *context.cast::<DeviceDispatch<'_>>() };
        let result = state.backend.solver.submit_steps(
            state.bindings.take().unwrap(),
            &[crate::Value::U32(state.backend.scan_lanes.get())],
            NonZeroU32::new(steps).unwrap(),
        ).map_err(|cause| {
            let [graphs, _, _, _, _, _, layers, jobs] = state.batch.inputs;
            io::Error::other(format!(
                "proof device {:02x?}, {} graphs, {} nodes, {} layers, widest {}: {cause}",
                state.backend.adapter, graphs.words / 15, jobs.words / 2, layers.words / 2, state.batch.widest,
            )).into()
        });
        if let Some(submission) = state.status(result) {
            state.bindings = Some(submission.into_bindings());
            return 0;
        }
        1
    }

    unsafe extern "C" fn download(context: *mut c_void, rows: u32) -> DeviceDownloaded {
        let state = unsafe { &mut *context.cast::<DeviceDispatch<'_>>() };
        let export = &state.bindings.as_ref().unwrap().datasets()[EXPORT_BINDING];
        let result = state.readback.download_plain_prefix(export, rows);
        if let Some(words) = state.status(result) {
            return DeviceDownloaded { words: state.words.insert(words).as_ptr(), failed: 0 };
        }
        DeviceDownloaded { words: std::ptr::null(), failed: 1 }
    }

    unsafe extern "C" fn publish(
        context: *mut c_void, output: u32, rows: *const [u32; 7], count: u32, kind: u32,
    ) -> u32 {
        let state = unsafe { &mut *context.cast::<DeviceDispatch<'_>>() };
        let result = match kind {
            0 => (state.publish)(output as usize, None),
            1 => {
                let facts = unsafe { slice::from_raw_parts(rows, count as usize) }.to_vec();
                (state.publish)(output as usize, Some(facts))
            }
            2 => Err(io::Error::other("device condition root did not finish").into()),
            _ => Err(io::Error::other("device root exceeds its result reservation").into()),
        };
        u32::from(state.status(result).is_none())
    }
}

fn execute_device(
    backend: &Backend,
    jobs: Vec<GraphWork>,
    replies: &mut [Vec<Option<GraphReply>>],
) -> Result<Option<Workload>> {
    let requests: Vec<_> = jobs.iter().map(BatchRequest::from).collect();
    let batch = PackedBatch(unsafe { join_device_graphs(requests.as_ptr(), requests.len()) });
    let workload = Workload {
        layers: batch.0.inputs[6].words as u64 / 2,
        jobs: batch.0.inputs[7].words as u64 / 2,
    };
    backend.solve_outputs(&batch, |index, mut facts| {
        let span = unsafe { *batch.0.spans.add(index) };
        if let Some(rows) = &mut facts {
            match unsafe { restore_device_reply(span, rows.as_mut_ptr(), rows.len() as u32) } {
                0 => {}
                1 => return Err(io::Error::other("device root exceeds its result reservation").into()),
                _ => return Err(io::Error::other("returned fact code outside its request").into()),
            }
        }
        let recipients = unsafe { slice::from_raw_parts(batch.0.recipients.add(span.begin), span.count) };
        let (first, additional) = recipients.split_first().unwrap();
        for recipient in additional {
            replies[recipient.request][recipient.ordinal].take().unwrap()
                .finish(Ok(GraphAnswer::Evaluated(facts.clone())));
        }
        replies[first.request][first.ordinal].take().unwrap()
            .finish(Ok(GraphAnswer::Evaluated(facts)));
        Ok(())
    })?;
    Ok((workload.layers != 0).then_some(workload))
}

#[derive(Clone, Copy)]
pub struct Grant {
    pub adapter: [u8; 16],
    pub steps: Option<NonZeroU32>,
    pub bytes: Option<u64>,
    pub lanes: NonZeroU32,
}

#[repr(C)]
struct RawGrant {
    uuid: [u8; 16],
    index: u64,
    bytes: u64,
    steps: u32,
    lanes: u32,
    by_index: u32,
    byte_limit: u32,
}

#[repr(C)]
struct RawGrants {
    grants: *mut RawGrant,
    count: usize,
    error: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.device_grants::device_grant_mode"]
    fn device_grant_mode() -> u32;
    #[link_name = "bootstrap.device_grants::resolve_device_grants"]
    fn resolve_device_grants(text: *const u8, length: usize, explicit: u32, uuids: *const [u8; 16], uuid_count: u64) -> RawGrants;
    #[link_name = "bootstrap.device_grants::release_device_grants"]
    fn release_device_grants(grants: *mut RawGrant);
}

impl Drop for RawGrants {
    fn drop(&mut self) {
        if !self.grants.is_null() { unsafe { release_device_grants(self.grants) }; }
    }
}

fn local_uuids() -> io::Result<Vec<[u8; 16]>> {
    Instance::new().map_err(io::Error::other)?.physical_devices().map_err(io::Error::other)?
        .iter().map(crate::vulkan::PhysicalDevice::device_uuid).collect::<Result<Vec<_>>>().map_err(io::Error::other)
}

fn decode_grants(text: Option<&str>, devices: &[[u8; 16]]) -> io::Result<Vec<Grant>> {
    let (ptr, len, explicit) = text.map_or((std::ptr::null(), 0, 0), |s| (s.as_ptr(), s.len(), 1));
    let raw = unsafe { resolve_device_grants(ptr, len, explicit, devices.as_ptr(), devices.len() as u64) };
    let (kind, msg) = match raw.error {
        0 => return Ok(unsafe { slice::from_raw_parts(raw.grants, raw.count) }.iter().map(|g| Grant {
            adapter: g.uuid, steps: NonZeroU32::new(g.steps),
            bytes: (g.byte_limit != 0).then_some(g.bytes), lanes: NonZeroU32::new(g.lanes).unwrap(),
        }).collect()),
        1 => (io::ErrorKind::InvalidInput, "GPU grant requires adapter[:steps[:bytes[:lanes]]]"),
        3 => (io::ErrorKind::InvalidInput, "Vulkan adapter list is not UTF-8"),
        4 => (io::ErrorKind::Other, "requested Vulkan adapter is absent"),
        5 => (io::ErrorKind::InvalidInput, "同一物理设备只能授权一次"),
        _ => (io::ErrorKind::InvalidInput, "Vulkan adapter needs a local index or a 32-digit UUID"),
    };
    Err(io::Error::new(kind, msg))
}

#[doc(hidden)]
pub fn configured_grants(selection: &str) -> io::Result<Vec<Grant>> {
    decode_grants(Some(selection), &local_uuids().unwrap_or_default())
}

#[doc(hidden)]
pub unsafe fn attach_default(compiler: blanguage::Compiler, descriptor: &Path) -> io::Result<blanguage::Compiler> {
    let mode = unsafe { device_grant_mode() };
    if mode == 1 || (mode == 0 && !descriptor.is_file()) { return Ok(compiler); }
    let devices = match local_uuids() { Ok(d) => d, Err(_) if mode == 0 => return Ok(compiler), Err(e) => return Err(e) };
    let grants = decode_grants(None, &devices)?;
    if grants.is_empty() { return Ok(compiler); }
    unsafe { attach(compiler, grants, crate::gpu_plugin::load(descriptor, "raw_required::evaluate")?) }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct Workload {
    layers: u64,
    jobs: u64,
}

#[repr(C)]
struct WorkExtent {
    tables: [u64; 5],
    capacity: [u64; 4],
    plans: u64,
    layers: u64,
    jobs: u64,
    widest: u64,
    outputs: u64,
}

#[repr(C)]
struct DeviceCapacity {
    bytes: u64,
    lanes: u32,
}

struct QueuedWork {
    input: GraphWork,
    replies: Vec<GraphReply>,
}

#[repr(C)]
struct ReadyWork {
    work: *mut QueuedWork,
    extent: WorkExtent,
    codes: *const u32,
    roots: *const u32,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct DeviceClaim {
    jobs: *const ReadyWork,
    count: usize,
}

type FinishWork = unsafe extern "C" fn(*mut QueuedWork, u32, *const String);
type ReleaseError = unsafe extern "C" fn(*mut String);

unsafe extern "C" {
    #[link_name = "bootstrap.device_pool::create_device_pool"]
    fn create_device_pool(ceilings: *const DeviceCapacity, count: usize) -> NonNull<c_void>;
    #[link_name = "bootstrap.device_pool::await_device_open"]
    fn await_device_open(pool: NonNull<c_void>, index: usize) -> bool;
    #[link_name = "bootstrap.device_pool::enqueue_device_work"]
    fn enqueue_device_work(pool: NonNull<c_void>, work: ReadyWork, finish: FinishWork);
    #[link_name = "bootstrap.device_pool::claim_device_work"]
    fn claim_device_work(pool: NonNull<c_void>, index: usize, bytes: u64, finish: FinishWork) -> DeviceClaim;
    #[link_name = "bootstrap.device_pool::complete_device_work"]
    fn complete_device_work(pool: NonNull<c_void>, index: usize, load: Workload, elapsed: f64);
    #[link_name = "bootstrap.device_pool::fail_device_work"]
    fn fail_device_work(pool: NonNull<c_void>, error: *mut String, finish: FinishWork, release: ReleaseError);
    #[link_name = "bootstrap.device_pool::close_device_pool"]
    fn close_device_pool(pool: NonNull<c_void>, finish: FinishWork);
    #[link_name = "bootstrap.device_pool::release_device_claim"]
    fn release_device_claim(claim: DeviceClaim);
    #[link_name = "bootstrap.device_pool::release_device_pool"]
    fn release_device_pool(pool: NonNull<c_void>, release: ReleaseError);
}

unsafe extern "C" fn finish_pool_work(
    work: *mut QueuedWork, outcome: u32, error: *const String,
) {
    let work = unsafe { Box::from_raw(work) };
    let answer = match outcome {
        0 => return,
        1 => Ok(GraphAnswer::NotAdmitted),
        _ => Err(unsafe { &*error }.clone()),
    };
    for reply in work.replies {
        reply.finish(answer.clone());
    }
}

unsafe extern "C" fn release_pool_error(error: *mut String) {
    drop(unsafe { Box::from_raw(error) });
}

struct Pool(NonNull<c_void>);

// The B pool owns the queue and serializes all access under its SRW lock.
unsafe impl Send for Pool {}
unsafe impl Sync for Pool {}

impl Pool {
    fn new(grants: &[Grant]) -> Self {
        let ceilings: Vec<_> = grants.iter().map(|grant| DeviceCapacity {
            bytes: grant.bytes.unwrap_or(u64::MAX), lanes: grant.lanes.get(),
        }).collect();
        Self(unsafe { create_device_pool(
            ceilings.as_ptr(), ceilings.len(),
        ) })
    }

    fn submit(&self, input: GraphWork, replies: Vec<GraphReply>) {
        let extent = WorkExtent {
            tables: std::array::from_fn(|i| u64::from(input.inputs[i].0)),
            capacity: input.capacity.map(u64::from),
            plans: input.plans.len() as u64,
            layers: input.layers.len() as u64,
            jobs: input.jobs.len() as u64,
            widest: u64::from(input.widest),
            outputs: input.outputs.len() as u64,
        };
        let codes = input.inputs[3].1.as_ptr();
        let roots = input.inputs[4].1.as_ptr();
        let work = Box::into_raw(Box::new(QueuedWork { input, replies }));
        unsafe { enqueue_device_work(self.0, ReadyWork { work, extent, codes, roots }, finish_pool_work) };
    }

    fn fail(&self, error: String) {
        unsafe { fail_device_work(self.0, Box::into_raw(Box::new(error)), finish_pool_work, release_pool_error) };
    }

    fn close(&self) {
        unsafe { close_device_pool(self.0, finish_pool_work) };
    }

    fn start(self: &Arc<Self>, index: usize, grant: Grant, solver: Arc<Image>) -> io::Result<thread::JoinHandle<()>> {
        let pool = self.clone();
        thread::Builder::new().spawn(move || {
            if !unsafe { await_device_open(pool.0, index) } {
                return;
            }
            let backend = match Backend::open(&solver, grant.adapter, grant.steps, grant.lanes) {
                Ok(device) => device,
                Err(error) => return pool.fail(error.to_string()),
            };
            loop {
                let available = backend.available_bytes().unwrap_or(u64::MAX);
                let claim = unsafe { claim_device_work(pool.0, index, available, finish_pool_work) };
                if claim.count == 0 {
                    return;
                }
                let work = unsafe { slice::from_raw_parts(claim.jobs, claim.count) };
                let (jobs, mut replies): (_, Vec<Vec<_>>) = work.iter().map(|job| {
                    let job = unsafe { Box::from_raw(job.work) };
                    (job.input, job.replies.into_iter().map(Some).collect())
                }).unzip();
                unsafe { release_device_claim(claim) };
                let started = Instant::now();
                match execute_device(&backend, jobs, &mut replies) {
                    Ok(Some(work)) => unsafe { complete_device_work(
                        pool.0, index, work, started.elapsed().as_nanos() as f64,
                    ) },
                    Ok(None) => {}
                    Err(error) => {
                        let reason = error.to_string();
                        pool.fail(reason.clone());
                        for reply in replies.into_iter().flatten().flatten() {
                            reply.finish(Err(reason.clone()));
                        }
                    }
                }
            }
        })
    }
}

impl Drop for Pool {
    fn drop(&mut self) {
        unsafe { release_device_pool(self.0, release_pool_error) };
    }
}

struct DeviceWorkers {
    pool: Arc<Pool>,
    executors: Vec<thread::JoinHandle<()>>,
}

impl DeviceWorkers {
    fn submit(&self, input: GraphWork, replies: Vec<GraphReply>) {
        self.pool.submit(input, replies);
    }
}

impl Drop for DeviceWorkers {
    fn drop(&mut self) {
        self.pool.close();
        let mut failure = None;
        for worker in self.executors.drain(..) {
            if let Err(error) = worker.join() {
                failure.get_or_insert(error);
            }
        }
        if let Some(error) = failure
            && !thread::panicking()
        {
            std::panic::resume_unwind(error);
        }
    }
}

/// Attach this compilation's device grants to the existing compiler resources.
/// The last compiler or active worker holding the device route releases it.
///
/// # Safety
/// The image must implement this compiler build's exact graph-query contract.
pub unsafe fn attach(
    compiler: blanguage::Compiler,
    mut grants: Vec<Grant>,
    image: Image,
) -> io::Result<blanguage::Compiler> {
    grants.retain(|grant| grant.bytes != Some(0));
    if grants.is_empty() { return Ok(compiler); }

    let solver = Arc::new(image);
    let pool = Arc::new(Pool::new(&grants));
    let mut workers = DeviceWorkers {
        pool,
        executors: Vec::with_capacity(grants.len()),
    };
    for (index, grant) in grants.into_iter().enumerate() {
        workers
            .executors
            .push(workers.pool.start(index, grant, Arc::clone(&solver))?);
    }
    Ok(unsafe { compiler.with_graph_device(move |input, replies| workers.submit(input, replies)) })
}
