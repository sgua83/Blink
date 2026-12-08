//! B owns shared-Clause overlap and equivalence, including its numbered graph
//! and search graph. Facts remain borrowed from the original Clause until the query returns.
use super::{
    CallBindings, Clause, Condition, ConditionSlots, Fact, Facts, OutputBindings, Proof, Value, ValueIdentity,
};
use std::{
    cell::RefCell,
    ffi::c_void,
    mem::MaybeUninit,
    ptr,
};

type Slot = *mut c_void;
type Borrowed = *const c_void;
#[derive(Clone, Copy)]
#[repr(C)]
struct Span {
    data: *const usize,
    count: usize,
}
#[repr(C)]
struct SourceNode {
    kind: u32,
    left: Borrowed,
    right: Borrowed,
    no: Borrowed,
    truth: u32,
    empty: u32,
    condition: Borrowed,
}
#[derive(Default)]
#[repr(C)]
struct ClauseTree {
    records: Slot,
    root: usize,
    count: usize,
    capacity: usize,
}

#[derive(Default)]
#[repr(C)]
struct FactWalk<'a> {
    pending: ClauseTree,
    visited: ClauseTree,
    roots: std::marker::PhantomData<&'a Clause>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::clause_fact_walk_start"]
    fn start_fact_walk(walk: &mut FactWalk<'_>, context: Slot, next: unsafe extern "C" fn(Slot) -> Borrowed);

    #[link_name = "bootstrap.clause_storage::clause_fact_walk_next"]
    fn next_fact_block(walk: &mut FactWalk<'_>) -> *const Facts;

    #[link_name = "bootstrap.clause_storage::clause_input_identities"]
    fn read_input_identities(walk: &mut FactWalk<'_>, context: Slot, nested_domains: u32,
        accept: unsafe extern "C" fn(Slot, &ValueIdentity) -> u32) -> u32;

    #[link_name = "bootstrap.clause_storage::clause_walk_drop"]
    fn drop_fact_walk(walk: &mut FactWalk<'_>);
}

impl<'a> FactWalk<'a> {
    fn new<I: IntoIterator<Item = &'a Clause>>(roots: I) -> Self {
        unsafe extern "C" fn next_root<'a, I: Iterator<Item = &'a Clause>>(context: Slot) -> Borrowed {
            unsafe { &mut *context.cast::<I>() }.next().map_or(ptr::null(), |clause| clause.raw().cast_const())
        }

        let mut walk = Self::default();
        let mut roots = roots.into_iter();
        unsafe { start_fact_walk(&mut walk, ptr::from_mut(&mut roots).cast(), next_root::<I::IntoIter>) };
        walk
    }

    fn next(&mut self) -> Option<&'a Facts> {
        // B only returns an immutable leaf borrowed from the original roots.
        unsafe { next_fact_block(self).as_ref() }
    }
}

impl Drop for FactWalk<'_> {
    fn drop(&mut self) {
        unsafe { drop_fact_walk(self) };
    }
}

pub(super) fn any_fact<'a>(
    roots: impl IntoIterator<Item = &'a Clause>,
    test: &impl Fn(&Fact) -> bool,
) -> bool {
    let mut walk = FactWalk::new(roots);
    while let Some(facts) = walk.next() {
        if facts.iter().any(test) {
            return true;
        }
    }
    false
}

fn input_identities<'a, F: FnMut(&ValueIdentity) -> bool>(
    roots: impl IntoIterator<Item = &'a Clause>, nested_domains: bool, mut accept: F,
) -> bool {
    unsafe extern "C" fn accept_input<F: FnMut(&ValueIdentity) -> bool>(context: Slot, identity: &ValueIdentity) -> u32 {
        u32::from(unsafe { &mut *context.cast::<F>() }(identity))
    }

    let mut walk = FactWalk::new(roots);
    unsafe {
        read_input_identities(&mut walk, ptr::from_mut(&mut accept).cast(), u32::from(nested_domains), accept_input::<F>) != 0
    }
}

pub(super) fn condition_inputs<F: FnMut(&ValueIdentity) -> bool>(roots: &[Clause; 2], accept: F) -> bool {
    input_identities(roots, false, accept)
}

pub(super) fn any_scalar_identity<'a>(
    roots: impl IntoIterator<Item = &'a Clause>, test: &impl Fn(&ValueIdentity) -> bool,
) -> bool {
    input_identities(roots, true, test)
}

#[repr(u32)]
enum OutputClauseLayout {
    Contiguous,
    References,
}

#[repr(C)]
struct OutputClauseSpan {
    data: Borrowed,
    count: usize,
    layout: OutputClauseLayout,
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_slots::rename_output_clauses"]
    fn rename_output_clauses(output: *mut Clause, roots: OutputClauseSpan, bindings: &OutputBindings);
    #[link_name = "bootstrap.condition_slots::rename_condition_slots"]
    fn rename_condition_slots(output: &mut ConditionSlots, original: &ConditionSlots, bindings: &OutputBindings);
    #[link_name = "bootstrap.condition_slots::rename_captured_conditions"]
    fn rename_captured_conditions(output: &mut ConditionSlots, width: usize, context: Borrowed,
        capture: unsafe extern "C" fn(Borrowed, usize) -> Slot, bindings: &OutputBindings);
}

pub(super) fn rename_outputs(roots: &[Clause], bindings: &OutputBindings) -> Vec<Clause> {
    collect_output_roots(OutputClauseSpan {
        data: roots.as_ptr().cast(), count: roots.len(), layout: OutputClauseLayout::Contiguous,
    }, bindings)
}

fn collect_output_roots(roots: OutputClauseSpan, bindings: &OutputBindings) -> Vec<Clause> {
    let count = roots.count;
    let mut outputs = Vec::with_capacity(count);
    unsafe {
        rename_output_clauses(outputs.as_mut_ptr(), roots, bindings);
        outputs.set_len(count);
    }
    outputs
}

impl Clause {
    pub(in crate::check) fn output_edge_conditions(roots: &[&Self], bindings: &OutputBindings) -> Vec<Self> {
        collect_output_roots(OutputClauseSpan {
            data: roots.as_ptr().cast(), count: roots.len(), layout: OutputClauseLayout::References,
        }, bindings)
    }
}

#[repr(C)]
struct ProofOutputFields<'a> {
    origins: *const super::OriginRows,
    mapped_origins: *mut super::OriginRows,
    domains: *const super::Domains,
    mapped_domains: *mut super::Domains,
    domain_count: usize,
    registers: *const super::Reg,
    register_count: usize,
    addresses: usize,
    views: usize,
    bindings: &'a OutputBindings,
}

#[repr(C)]
struct ProofOutputHost {
    address: unsafe extern "C" fn(Slot, usize),
    view: unsafe extern "C" fn(Slot, usize),
    capture_numeric: unsafe extern "C" fn(Slot, usize),
    conditions: unsafe extern "C" fn(Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.output_bindings::bind_output_proof"]
    fn source_bind_output_proof(slot: Slot, fields: ProofOutputFields<'_>, host: ProofOutputHost);
}

struct ProofOutput<'a> {
    source: &'a Proof,
    capture: Option<&'a Value>,
    bindings: &'a OutputBindings,
    addresses: &'a mut super::ProofAddresses,
    views: &'a mut super::ProofViews,
    ranges: &'a mut super::ProofRanges,
    nonzero: &'a mut super::ProofNonzero,
    conditions: &'a mut ConditionSlots,
}

unsafe extern "C" fn bind_output_address(slot: Slot, component: usize) {
    let ctx = unsafe { &mut *slot.cast::<ProofOutput<'_>>() };
    ctx.addresses.push(ctx.source.addresses[component].as_ref().map(|value| value.output_bound(ctx.bindings)));
}

unsafe extern "C" fn bind_output_view(slot: Slot, component: usize) {
    let ctx = unsafe { &mut *slot.cast::<ProofOutput<'_>>() };
    ctx.views.push(ctx.source.views[component].output_bound(ctx.bindings));
}

unsafe extern "C" fn capture_output_numeric(slot: Slot, component: usize) {
    let ctx = unsafe { &mut *slot.cast::<ProofOutput<'_>>() };
    if let Some(value) = ctx.capture {
        let (range, nonzero) = value.component_numeric_facts(component);
        ctx.ranges.push(range);
        ctx.nonzero.push(nonzero);
    }
}

unsafe extern "C" fn capture_output_condition(context: Borrowed, component: usize) -> Slot {
    let value = unsafe { &*context.cast::<Value>() };
    Proof::value_condition(value, component).map_or(ptr::null_mut(), super::SharedCondition::into_raw)
}

unsafe extern "C" fn bind_output_conditions(slot: Slot) {
    let ctx = unsafe { &mut *slot.cast::<ProofOutput<'_>>() };
    unsafe {
        if let Some(value) = ctx.capture {
            rename_captured_conditions(ctx.conditions, value.regs.len(), ptr::from_ref(value).cast(),
                capture_output_condition, ctx.bindings);
        } else {
            rename_condition_slots(ctx.conditions, &ctx.source.conditions, ctx.bindings);
        }
    }
}

pub(super) fn bind_output_proof(source: &Proof, capture: Option<&Value>, bindings: &OutputBindings) -> Proof {
    let domain_count = source.domains.len();
    let (registers, register_count) = capture.map_or((ptr::null(), 0), |value| {
        (value.regs.as_ptr(), value.regs.len())
    });
    let (ranges, nonzero) = match capture {
        Some(_) => (super::ProofRanges::with_capacity(register_count), super::ProofNonzero::with_capacity(register_count)),
        None => (source.ranges.clone(), source.nonzero.clone()),
    };
    let mut result = Proof {
        ranges,
        nonzero,
        addresses: super::ProofAddresses::with_capacity(source.addresses.len()),
        views: super::ProofViews::with_capacity(source.views.len()),
        origins: super::OriginRows::new(),
        domains: super::ProofDomains::default(),
        conditions: ConditionSlots::new(),
    };
    let mut ctx = ProofOutput {
        source, capture, bindings,
        addresses: &mut result.addresses,
        views: &mut result.views,
        ranges: &mut result.ranges,
        nonzero: &mut result.nonzero,
        conditions: &mut result.conditions,
    };
    unsafe {
        result.domains.append_output(domain_count, |mapped_domains| {
            let fields = ProofOutputFields {
                origins: &source.origins,
                mapped_origins: &mut result.origins,
                domains: source.domains.as_ptr(),
                mapped_domains,
                domain_count,
                registers,
                register_count,
                addresses: source.addresses.len(),
                views: source.views.len(),
                bindings,
            };
            source_bind_output_proof(ptr::from_mut(&mut ctx).cast(), fields, ProofOutputHost {
                address: bind_output_address,
                view: bind_output_view,
                capture_numeric: capture_output_numeric,
                conditions: bind_output_conditions,
            });
        });
    }
    result
}

struct CallProjection<'a, P, N, R> {
    bindings: &'a P,
    numeric: N,
    required: R,
    output: Vec<Clause>,
}

#[repr(C)]
struct CallProjected {
    clause: std::ptr::NonNull<super::StoredClause>,
    private_numeric: u32,
}

unsafe extern "C" fn call_leaf<P: CallBindings, N, R>(slot: Slot, facts: Borrowed) -> CallProjected {
    let projection = unsafe { &*slot.cast::<CallProjection<'_, P, N, R>>() };
    let (clause, private) = Clause::project_call_leaf(unsafe { &*facts.cast::<Facts>() }, projection.bindings);
    CallProjected { clause: std::mem::ManuallyDrop::new(clause).0, private_numeric: u32::from(private) }
}

unsafe extern "C" fn call_numeric<P, N: FnMut(Option<&Clause>) -> bool, R>(slot: Slot, root: Borrowed) -> u32 {
    let projection = unsafe { &mut *slot.cast::<CallProjection<'_, P, N, R>>() };
    u32::from((projection.numeric)(unsafe { root.cast::<Clause>().as_ref() }))
}

unsafe extern "C" fn call_supplement<P: CallBindings, N, R: FnMut(&Clause) -> Option<Facts>>(
    slot: Slot, root: Borrowed, output: Slot,
) {
    let projection = unsafe { &mut *slot.cast::<CallProjection<'_, P, N, R>>() };
    let required = (projection.required)(unsafe { &*root.cast::<Clause>() });
    Clause::supplement_call_bounds(unsafe { &mut *output.cast::<Clause>() }, projection.bindings, required);
}

unsafe extern "C" fn call_emit<P, N, R>(slot: Slot, clause: std::ptr::NonNull<super::StoredClause>) {
    let projection = unsafe { &mut *slot.cast::<CallProjection<'_, P, N, R>>() };
    projection.output.push(Clause(clause));
}

#[repr(C)]
struct CallProjectionHost {
    leaf: unsafe extern "C" fn(Slot, Borrowed) -> CallProjected,
    numeric: unsafe extern "C" fn(Slot, Borrowed) -> u32,
    supplement: unsafe extern "C" fn(Slot, Borrowed, Slot),
    emit: unsafe extern "C" fn(Slot, std::ptr::NonNull<super::StoredClause>),
}

unsafe extern "C" {
    #[link_name = "bootstrap.call_projection::project_call_graph"]
    fn project_call_graph(roots: Span, slot: Slot, shared: u32, host: CallProjectionHost);
}

pub(super) fn project_call<P, N, R>(
    roots: &[&Clause], bindings: &P, shared: bool, numeric: N, required: R,
) -> Vec<Clause>
where
    P: CallBindings,
    N: FnMut(Option<&Clause>) -> bool,
    R: FnMut(&Clause) -> Option<Facts>,
{
    let mut projection = CallProjection {
        bindings, numeric, required, output: Vec::with_capacity(roots.len()),
    };
    let roots = Span { data: roots.as_ptr().cast(), count: roots.len() };
    let host = CallProjectionHost {
        leaf: call_leaf::<P, N, R>,
        numeric: call_numeric::<P, N, R>, supplement: call_supplement::<P, N, R>, emit: call_emit::<P, N, R>,
    };
    unsafe { project_call_graph(roots, ptr::from_mut(&mut projection).cast(), u32::from(shared), host) };
    projection.output
}


unsafe extern "C" {
    #[link_name = "bootstrap.condition_topology::missing_call_bounds"]
    fn b_missing_call_bounds(root: &Clause, candidates: &Facts, missing: &mut Facts);
}

pub(super) fn missing_call_bounds(root: &Clause, candidates: &Facts) -> Facts {
    let mut missing = Facts::new();
    unsafe { b_missing_call_bounds(root, candidates, &mut missing) };
    missing
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_topology::overlap"]
    fn native_overlap(left: &Clause, right: &Clause, truth: u32) -> u32;
    #[link_name = "bootstrap.condition_topology::equivalent"]
    pub(in crate::check) fn native_equivalent(left: &Clause, right: &Clause) -> u32;
}

pub(super) fn overlap(left: &Clause, right: &Clause, truth: bool) -> bool {
    unsafe { native_overlap(left, right, u32::from(truth)) != 0 }
}

pub(super) fn equivalent(left: &Clause, right: &Clause) -> bool {
    unsafe { native_equivalent(left, right) != 0 }
}

#[repr(C)]
#[derive(Default)]
pub(crate) struct RequiredCache { records: Slot, root: usize, count: usize, capacity: usize }

impl Drop for RequiredCache {
    fn drop(&mut self) { unsafe { clear_required_cache(self) } }
}

type SyncDevice = (crate::compiler::Worker, std::sync::Arc<crate::compiler::GraphDevice>);
const SYNC_DEVICE_MIN_NODES: usize = 512;

thread_local! {
    static REQUIRED_CACHE: RefCell<Option<RequiredCache>> = const { RefCell::new(None) };
    static SYNC_DEVICE: RefCell<Option<SyncDevice>> = const { RefCell::new(None) };
    static DEVICE_ERROR: RefCell<Option<std::io::Error>> = const { RefCell::new(None) };
}

// Each queued function owns one B cache, installed only while it runs on a CPU worker.
unsafe impl Send for RequiredCache {}

struct RequiredScope(Option<RequiredCache>, Option<SyncDevice>);
impl Drop for RequiredScope {
    fn drop(&mut self) {
        REQUIRED_CACHE.replace(self.0.take());
        SYNC_DEVICE.replace(self.1.take());
    }
}

impl RequiredCache {
    pub(crate) fn new() -> Self { Self::default() }

    pub(crate) fn scope_on(worker: &crate::compiler::Worker) -> impl Drop + use<> {
        let sync = worker.compiler().graph_device().map(|device| (worker.clone(), device));
        RequiredScope(REQUIRED_CACHE.replace(Some(Self::default())), SYNC_DEVICE.replace(sync))
    }

    pub(crate) fn take_device_error() -> Option<std::io::Error> { DEVICE_ERROR.take() }

    pub(crate) fn with<T>(&mut self, execute: impl FnOnce() -> T) -> T {
        struct Scope<'a>(&'a mut RequiredCache, Option<RequiredCache>);
        impl Drop for Scope<'_> { fn drop(&mut self) { *self.0 = REQUIRED_CACHE.replace(self.1.take()).unwrap(); } }
        let prev = REQUIRED_CACHE.replace(Some(std::mem::take(self)));
        let _scope = Scope(self, prev);
        execute()
    }
}

pub(super) fn required_scope() -> impl Drop {
    RequiredScope(REQUIRED_CACHE.replace(Some(RequiredCache::default())), SYNC_DEVICE.replace(None))
}

pub(super) fn with_required_cache<T>(consume: impl FnOnce(Slot) -> T) -> T {
    REQUIRED_CACHE.with_borrow_mut(|active| {
        consume(active.as_mut().map_or(ptr::null_mut(), |cache| ptr::from_mut(cache).cast()))
    })
}

#[repr(C)]
struct RequiredDeviceRound<'a> {
    nodes: super::codec::ConditionNodes, root: usize, environment: &'a Facts,
    roots: &'a super::EqualityRoots, records: Slot,
}

#[repr(u32)]
enum CacheHit { Miss, Impossible, Possible }
#[repr(u32)]
enum DeviceOutcome { Host, Impossible, Facts }
#[repr(u32)]
enum ClosureResult { Impossible, Fixed, Continue }

unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::required_cache_clear"]
    fn clear_required_cache(cache: &mut RequiredCache);
    #[link_name = "bootstrap.clause_storage::required_cache_lookup"]
    fn lookup_required_cache(cache: Slot, source: Slot, environment: &Facts, output: *mut super::RequiredFacts) -> CacheHit;
    #[link_name = "bootstrap.clause_storage::required_cache_store"]
    fn store_required_cache(cache: Slot, source: Slot, environment: &Facts, value: *const super::RequiredFacts, keep: u32);
    #[link_name = "bootstrap.clause_storage::clause_possible_conjunction"]
    fn clause_possible_conjunction(cache: Slot, source: &Clause, environment: &Facts, shared: u32,
        evaluate: unsafe extern "C" fn(Slot, &Clause, &Facts, *mut super::RequiredFacts) -> u32) -> u32;
    #[link_name = "bootstrap.condition_required_evaluate::clause_required_result"]
    fn clause_required_result(cache: Slot, source: &Clause, environment: &Facts,
        output: *mut super::RequiredFacts) -> u32;
    #[link_name = "bootstrap.condition_required_evaluate::numbered_clause_possible"]
    fn numbered_clause_possible(cache: Slot, source: &Clause, query: Slot, root: usize) -> u32;
    #[link_name = "bootstrap.condition_required_evaluate::open_required_device_clause"]
    fn open_device_clause(source: &Clause, environment: &Facts, facts: &mut Facts, roots: &mut super::EqualityRoots) -> Slot;
    #[link_name = "bootstrap.condition_required_evaluate::required_device_clause_round"]
    fn device_round(owner: Slot, output: *mut RequiredDeviceRound<'_>) -> bool;
    #[link_name = "bootstrap.condition_required_evaluate::advance_required_device_clause"]
    fn advance_device_clause(owner: Slot, outcome: DeviceOutcome, facts: *mut Facts) -> ClosureResult;
    #[link_name = "bootstrap.condition_required_evaluate::close_required_device_clause"]
    fn close_device_clause(owner: Slot);
    #[link_name = "bootstrap.condition_required::required_create"]
    fn create_required(nodes: super::codec::ConditionNodes) -> Slot;
    #[link_name = "bootstrap.condition_required::required_drop"]
    fn drop_required(query: Slot);
}

unsafe extern "C" fn eval_clause_sync(
    cache: Slot, source: &Clause, environment: &Facts, output: *mut super::RequiredFacts,
) -> u32 {
    let sync = if matches!(source.view(), super::ClauseNode::Impossible | super::ClauseNode::Facts(..)) {
        None
    } else {
        SYNC_DEVICE.with_borrow(Clone::clone)
    };
    let Some((worker, device)) = sync else {
        return unsafe { clause_required_result(cache, source, environment, output) };
    };
    if !cache.is_null() {
        match unsafe { lookup_required_cache(cache, source.raw(), environment, output) } {
            CacheHit::Possible => return 1,
            CacheHit::Impossible => return 0,
            CacheHit::Miss => {}
        }
    }
    let result = match worker.wait_for_device(solve_on_device(source, environment, &device, SYNC_DEVICE_MIN_NODES)) {
        Ok(Ok(value)) => value,
        Ok(Err(error)) | Err(error) => {
            SYNC_DEVICE.replace(None);
            DEVICE_ERROR.with_borrow_mut(|slot| { if slot.is_none() { *slot = Some(error); } });
            return unsafe { clause_required_result(cache, source, environment, output) };
        }
    };
    match result {
        Some(value) => {
            if !cache.is_null() {
                let keep = u32::from(!output.is_null());
                unsafe { store_required_cache(cache, source.raw(), environment, &value, keep) };
                if keep == 0 { std::mem::forget(value); return 1; }
            }
            if !output.is_null() { unsafe { output.write(value) }; }
            1
        }
        None => {
            if !cache.is_null() { unsafe { store_required_cache(cache, source.raw(), environment, ptr::null(), 0) }; }
            0
        }
    }
}

pub(super) fn required(source: &Clause, environment: &Facts) -> Option<super::RequiredFacts> {
    let mut output = MaybeUninit::uninit();
    let found = with_required_cache(|cache| unsafe { eval_clause_sync(cache, source, environment, output.as_mut_ptr()) == 1 });
    found.then(|| unsafe { output.assume_init() })
}

struct DeviceClause(std::ptr::NonNull<std::ffi::c_void>);
// Its query and closure are owned by one pinned function job. The job's
// borrowed input and boxed output stay alive across each device completion.
unsafe impl Send for DeviceClause {}
impl Drop for DeviceClause { fn drop(&mut self) { unsafe { close_device_clause(self.0.as_ptr()) } } }

#[repr(C)]
struct DeviceWords { data: *mut u32, words: usize }
#[repr(C)]
struct RawDeviceRequest {
    input: [DeviceWords; 5], capacity: [u32; 4],
    plans: DeviceWords, layers: DeviceWords, jobs: DeviceWords, outputs: DeviceWords,
}
#[repr(C)]
struct SourceDeviceRequest { owner: Slot, request: RawDeviceRequest, widest: u32 }
#[repr(C)]
struct SourceDeviceBuffers {
    graph: *mut u32, nodes: *mut u32, atoms: *mut u32, codes: *mut u32, roots: *mut u32,
    plans: *mut u32, layers: *mut u32, jobs: *mut u32, query: *mut u32,
}
#[derive(Default)]
struct DeviceBuffers {
    inputs: [Vec<u32>; 5], plans: Vec<[u32; 7]>, layers: Vec<[u32; 2]>, jobs: Vec<u32>, outputs: Vec<u32>,
}

impl DeviceBuffers {
    unsafe extern "C" fn reserve(context: Slot, nodes: usize, atoms: usize, names: usize) -> SourceDeviceBuffers {
        let buffers = unsafe { &mut *context.cast::<Self>() };
        buffers.inputs = [15, nodes * 6, atoms * 7, (atoms + 1) * 8, names].map(Vec::with_capacity);
        buffers.plans.reserve_exact(nodes);
        buffers.layers.reserve_exact(nodes);
        buffers.jobs.reserve_exact(nodes);
        buffers.outputs.reserve_exact(1);
        let [graph, nodes, atoms, codes, roots] = buffers.inputs.each_mut().map(Vec::as_mut_ptr);
        SourceDeviceBuffers {
            graph, nodes, atoms, codes, roots,
            plans: buffers.plans.as_mut_ptr().cast(), layers: buffers.layers.as_mut_ptr().cast(),
            jobs: buffers.jobs.as_mut_ptr(), query: buffers.outputs.as_mut_ptr(),
        }
    }

    fn publish(mut self, source: SourceDeviceRequest) -> crate::compiler::GraphWork {
        let request = source.request;
        let inputs = std::array::from_fn(|index| {
            let mut words = std::mem::take(&mut self.inputs[index]);
            let count = request.input[index].words;
            unsafe { words.set_len(count) };
            let stride = [15, 6, 7, 8, 1][index];
            ((count / stride) as u32, std::sync::Arc::new(words))
        });
        unsafe {
            self.plans.set_len(request.plans.words / 7);
            self.layers.set_len(request.layers.words / 2);
            self.jobs.set_len(request.jobs.words);
            self.outputs.set_len(request.outputs.words);
        }
        crate::compiler::GraphWork {
            inputs, capacity: request.capacity, plans: self.plans, layers: self.layers,
            jobs: self.jobs, widest: source.widest, outputs: self.outputs,
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.device_graph_source::prepare_device_source"]
    fn prepare_device_source(
        round: RequiredDeviceRound<'_>, context: Slot,
        allocate: unsafe extern "C" fn(Slot, usize, usize, usize) -> SourceDeviceBuffers,
        output: *mut SourceDeviceRequest,
    ) -> bool;
    #[link_name = "bootstrap.device_graph_results::restore_device_source"]
    fn restore_device_source(owner: Slot, rows: *const [u32; 7], count: usize, output: &mut Facts) -> u32;
    #[link_name = "bootstrap.device_graph_members::release_device_source"]
    fn release_device_source(owner: Slot);
}

struct DeviceGraphMap(std::ptr::NonNull<std::ffi::c_void>);
// The cited facts remain with the retained query until this round completes.
unsafe impl Send for DeviceGraphMap {}
impl Drop for DeviceGraphMap { fn drop(&mut self) { unsafe { release_device_source(self.0.as_ptr()) }; } }

impl DeviceGraphMap {
    fn restore(&self, rows: &[[u32; 7]], facts: &mut Facts) -> std::io::Result<()> {
        const ERRORS: [&str; 6] = [
            "device result identity is not owned by the query",
            "device result pair is not owned by the query",
            "device result uses an unknown KnownBits scalar",
            "device result uses an unknown fact code",
            "device returned an incomplete fact",
            "duplicate device fact",
        ];
        let status = unsafe { restore_device_source(self.0.as_ptr(), rows.as_ptr(), rows.len(), facts) };
        if status == 0 { Ok(()) } else { Err(std::io::Error::other(ERRORS[(status as usize - 1).min(5)])) }
    }
}

impl DeviceClause {
    fn prepare(&mut self, min_nodes: usize) -> Option<(crate::compiler::GraphWork, DeviceGraphMap)> {
        let mut round = MaybeUninit::uninit();
        if !unsafe { device_round(self.0.as_ptr(), round.as_mut_ptr()) } { return None; }
        let round = unsafe { round.assume_init() };
        if round.nodes.count < min_nodes { return None; }
        let mut buffers = DeviceBuffers::default();
        let mut source = MaybeUninit::uninit();
        if !unsafe { prepare_device_source(round, (&raw mut buffers).cast(), DeviceBuffers::reserve, source.as_mut_ptr()) } {
            return None;
        }
        let source = unsafe { source.assume_init() };
        let mapping = DeviceGraphMap(unsafe { std::ptr::NonNull::new_unchecked(source.owner) });
        if min_nodes > 0 && (source.widest < 16 || source.request.jobs.words < 128) { return None; }
        Some((buffers.publish(source), mapping))
    }
}

pub(super) async fn required_on_device(
    source: &Clause, environment: &Facts, device: &crate::compiler::GraphDevice,
) -> std::io::Result<Option<super::RequiredFacts>> {
    let mut cached = MaybeUninit::uninit();
    let hit = with_required_cache(|cache| {
        if cache.is_null() { CacheHit::Miss }
        else { unsafe { lookup_required_cache(cache, source.raw(), environment, cached.as_mut_ptr()) } }
    });
    match hit {
        CacheHit::Possible => return Ok(Some(unsafe { cached.assume_init() })),
        CacheHit::Impossible => return Ok(None),
        CacheHit::Miss => {}
    }

    let result = solve_on_device(source, environment, device, 0).await?;
    with_required_cache(|cache| {
        if !cache.is_null() {
            let value = result.as_ref().map_or(ptr::null(), ptr::from_ref);
            unsafe { store_required_cache(cache, source.raw(), environment, value, 1) };
        }
    });
    Ok(result)
}

async fn solve_on_device(
    source: &Clause, environment: &Facts, device: &crate::compiler::GraphDevice, min_nodes: usize,
) -> std::io::Result<Option<super::RequiredFacts>> {
    use crate::compiler::GraphAnswer;

    let mut result = Box::new(super::RequiredFacts { facts: Facts::new(), roots: super::EqualityRoots::new() });
    let Some(owner) = std::ptr::NonNull::new(unsafe {
        open_device_clause(source, environment, &mut result.facts, &mut result.roots)
    }) else { return Ok(None); };
    let mut clause = DeviceClause(owner);
    loop {
        let mut facts = Facts::new();
        let outcome = if let Some((work, mapping)) = clause.prepare(min_nodes) {
            match device.evaluate(work).await.map_err(std::io::Error::other)? {
                GraphAnswer::Evaluated(Some(rows)) => { mapping.restore(&rows, &mut facts)?; DeviceOutcome::Facts }
                GraphAnswer::Evaluated(None) => DeviceOutcome::Impossible,
                GraphAnswer::NotAdmitted => DeviceOutcome::Host,
            }
        } else {
            DeviceOutcome::Host
        };
        let additions = if matches!(outcome, DeviceOutcome::Facts) { &mut facts } else { ptr::null_mut() };
        match unsafe { advance_device_clause(clause.0.as_ptr(), outcome, additions) } {
            ClosureResult::Impossible => break Ok(None),
            ClosureResult::Fixed => { drop(clause); break Ok(Some(*result)); }
            ClosureResult::Continue => {}
        }
    }
}

pub(super) fn possible(source: &Clause, environment: &Facts, shared: bool) -> bool {
    with_required_cache(|cache| unsafe {
        clause_possible_conjunction(cache, source, environment, u32::from(shared), eval_clause_sync) == 1
    })
}

pub(super) struct RequiredQuery<'a> {
    _index: super::codec::CanonicalGraph<'a>,
    query: Slot,
}

impl<'a> RequiredQuery<'a> {
    pub(super) fn for_roots(
        roots: impl Iterator<Item = &'a Clause> + Clone,
    ) -> (Self, Vec<usize>) {
        let mut index = super::codec::node_ids(roots.clone(), true);
        let roots = roots.map(|root| index.index(root.key())).collect();
        let query = unsafe { create_required(index.seal()) };
        (Self { _index: index, query }, roots)
    }

    pub(super) fn possible(&mut self, source: &'a Clause, root: usize) -> bool {
        with_required_cache(|cache| unsafe {
            numbered_clause_possible(cache, source, self.query, root) != 0
        })
    }
}

impl Drop for RequiredQuery<'_> {
    fn drop(&mut self) {
        unsafe { drop_required(self.query); }
    }
}
