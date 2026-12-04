//! B owns shared-Clause overlap and equivalence, including its numbered graph
//! and search graph. Facts remain borrowed from the original Clause until the query returns.
use super::facts;
use super::{
    CallBindings, Clause, Condition, ConditionSlots, Fact, Facts, IndexDomain, OutputBindings, Proof, Value, ValueIdentity,
    internal_conflicts,
};
use std::{
    ffi::c_void,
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

#[repr(C)]
struct Assignment {
    present: u32,
    node: usize,
    truth: u32,
}
#[derive(Clone, Copy)]
#[repr(C)]
struct Checkpoint {
    nodes: usize,
    facts: usize,
    negative: usize,
    choice: usize,
}
#[repr(C)]
struct AlternativeView {
    kind: u32,
    node: usize,
    truth: u32,
    checkpoint: Checkpoint,
}

enum Alternative<'a> {
    Clause(usize, bool),
    Fact(&'a Fact, facts::Iter<'a>),
}
#[derive(Default)]
struct Context<'a> {
    pending: Vec<(usize, bool)>,
    trail: Vec<usize>,
    alternatives: Vec<(Alternative<'a>, Checkpoint)>,
    facts: Facts,
    additions: Vec<Fact>,
    conflict_input: Option<internal_conflicts::Prepared>,
    required: Option<facts::Iter<'a>>,
    next_fact: Option<(Fact, Option<facts::Iter<'a>>)>,
}
impl<'a> Context<'a> {
    fn add(&mut self, fact: Fact) {
        let affects_aliases = Self::affects_aliases(fact);
        if !affects_aliases
            && self.conflict_input.as_mut().is_some_and(|input| !input.insert(fact))
        {
            // The older support and its alias roots survive every checkpoint that could keep this addition.
            return;
        }
        if self.facts.insert(fact) {
            self.additions.push(fact);
            if affects_aliases {
                self.conflict_input = None;
            }
        }
    }

    fn affects_aliases(fact: Fact) -> bool {
        matches!(fact, Fact::Equal(..) | Fact::Index(_, IndexDomain::Computed(_)))
    }
}
unsafe fn context<'a, 'b>(slot: Slot) -> &'a mut Context<'b> {
    unsafe { &mut *slot.cast::<Context<'b>>() }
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
    #[link_name = "bootstrap.condition_graph::missing_call_bounds"]
    fn b_missing_call_bounds(root: &Clause, candidates: &Facts, missing: &mut Facts);
}

pub(super) fn missing_call_bounds(root: &Clause, candidates: &Facts) -> Facts {
    let mut missing = Facts::new();
    unsafe { b_missing_call_bounds(root, candidates, &mut missing) };
    missing
}

unsafe extern "C" fn pending_push(slot: Slot, id: usize, truth: u32) {
    unsafe { context(slot) }.pending.push((id, truth != 0));
}
unsafe extern "C" fn pending_pop(slot: Slot) -> Assignment {
    match unsafe { context(slot) }.pending.pop() {
        Some((node, truth)) => Assignment {
            present: 1,
            node,
            truth: u32::from(truth),
        },
        None => Assignment {
            present: 0,
            node: 0,
            truth: 0,
        },
    }
}
unsafe extern "C" fn pending_clear(slot: Slot) {
    unsafe { context(slot) }.pending.clear();
}
unsafe extern "C" fn reset_search(slot: Slot) {
    let context = unsafe { context(slot) };
    context.pending.clear();
    context.trail.clear();
    context.alternatives.clear();
    context.facts.clear();
    context.additions.clear();
    context.conflict_input = None;
    context.required = None;
    context.next_fact = None;
}
unsafe extern "C" fn trail_push(slot: Slot, id: usize) {
    unsafe { context(slot) }.trail.push(id);
}
unsafe extern "C" fn trail_pop(slot: Slot) -> usize {
    unsafe { context(slot) }.trail.pop().unwrap()
}
unsafe extern "C" fn trail(slot: Slot) -> Span {
    let trail = &unsafe { context(slot) }.trail;
    Span {
        data: trail.as_ptr(),
        count: trail.len(),
    }
}
unsafe extern "C" fn additions(slot: Slot) -> usize {
    unsafe { context(slot) }.additions.len()
}
unsafe extern "C" fn undo_addition(slot: Slot) {
    let context = unsafe { context(slot) };
    let fact = context.additions.pop().unwrap();
    context.facts.remove(&fact);
    if Context::affects_aliases(fact) {
        context.conflict_input = None;
    } else if let Some(input) = &mut context.conflict_input {
        input.remove(fact);
    }
}
unsafe extern "C" fn add_leaf(slot: Slot, facts: Borrowed) {
    let context = unsafe { context(slot) };
    let facts = unsafe { &*facts.cast::<Facts>() };
    facts.iter().copied().for_each(|fact| context.add(fact));
}

unsafe extern "C" fn conflict(slot: Slot) -> u32 {
    let context = unsafe { context(slot) };
    let input = context.conflict_input
        .get_or_insert_with(|| internal_conflicts::Prepared::new(&context.facts));
    u32::from(input.conflict(&context.facts))
}
unsafe extern "C" fn add_next(slot: Slot) -> u32 {
    let context = unsafe { context(slot) };
    context.required = context.next_fact.take().and_then(|(fact, remaining)| {
        context.add(fact);
        remaining
    });
    u32::from(context.required.is_some())
}
unsafe extern "C" fn begin_facts(slot: Slot, facts: Borrowed) {
    unsafe { context(slot) }.required = Some(unsafe { &*facts.cast::<Facts>() }.iter());
}

unsafe extern "C" fn next_fact(slot: Slot) -> Borrowed {
    unsafe { context(slot) }
        .required
        .as_mut()
        .unwrap()
        .next()
        .map_or(std::ptr::null(), |fact| std::ptr::from_ref(fact).cast())
}
unsafe extern "C" fn set_next_fact(slot: Slot, fields: super::fact_fields::Fields) {
    let fact = unsafe { super::fact_fields::key(fields) };
    unsafe { context(slot) }.next_fact = Some((fact, None));
}
unsafe extern "C" fn remaining(slot: Slot) -> usize {
    usize::from(!unsafe { context(slot) }.required.as_ref().unwrap().is_empty())
}
unsafe extern "C" fn push_clause(slot: Slot, id: usize, truth: u32, checkpoint: Checkpoint) {
    unsafe { context(slot) }
        .alternatives
        .push((Alternative::Clause(id, truth != 0), checkpoint));
}
unsafe extern "C" fn push_fact(slot: Slot, fact: Borrowed, checkpoint: Checkpoint) {
    let context = unsafe { context(slot) };
    let required = context.required.take().unwrap();
    context.alternatives.push((
        Alternative::Fact(unsafe { &*fact.cast::<Fact>() }, required),
        checkpoint,
    ));
}
unsafe extern "C" fn pop_alternative(slot: Slot) -> AlternativeView {
    let context = unsafe { context(slot) };
    match context.alternatives.pop() {
        Some((Alternative::Clause(node, truth), checkpoint)) => {
            context.next_fact = None;
            AlternativeView {
                kind: 1,
                node,
                truth: u32::from(truth),
                checkpoint,
            }
        }
        Some((Alternative::Fact(fact, required), checkpoint)) => {
            context.next_fact = Some((*fact, Some(required)));
            AlternativeView {
                kind: 2,
                node: 0,
                truth: 0,
                checkpoint,
            }
        }
        None => AlternativeView {
            kind: 0,
            node: 0,
            truth: 0,
            checkpoint: Checkpoint {
                nodes: 0,
                facts: 0,
                negative: 0,
                choice: 0,
            },
        },
    }
}

#[repr(C)]
struct Host {
    pending_push: unsafe extern "C" fn(Slot, usize, u32),
    pending_pop: unsafe extern "C" fn(Slot) -> Assignment,
    pending_clear: unsafe extern "C" fn(Slot),
    trail_push: unsafe extern "C" fn(Slot, usize),
    trail_pop: unsafe extern "C" fn(Slot) -> usize,
    trail: unsafe extern "C" fn(Slot) -> Span,
    additions: unsafe extern "C" fn(Slot) -> usize,
    undo_addition: unsafe extern "C" fn(Slot),
    add_leaf: unsafe extern "C" fn(Slot, Borrowed),
    contradictory: unsafe extern "C" fn(Slot) -> u32,
    add_next: unsafe extern "C" fn(Slot) -> u32,
    begin_facts: unsafe extern "C" fn(Slot, Borrowed),
    next_fact: unsafe extern "C" fn(Slot) -> Borrowed,
    set_next_fact: unsafe extern "C" fn(Slot, super::fact_fields::Fields),
    facts: super::fact_fields::Host,
    remaining: unsafe extern "C" fn(Slot) -> usize,
    push_clause: unsafe extern "C" fn(Slot, usize, u32, Checkpoint),
    push_fact: unsafe extern "C" fn(Slot, Borrowed, Checkpoint),
    pop_alternative: unsafe extern "C" fn(Slot) -> AlternativeView,
}
unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::overlap"]
    fn query(first: usize, second: usize, truth: u32, context: Slot, nodes: super::codec::ConditionNodes, host: Host) -> u32;
    #[link_name = "bootstrap.condition_graph::equivalent"]
    fn query_equivalent(
        first: usize,
        second: usize,
        nodes: Slot,
        search: Slot,
        host: Host,
        reset: unsafe extern "C" fn(Slot),
    ) -> u32;
}

fn query_sources<'a>(
    left: &'a Clause,
    right: &'a Clause,
) -> (usize, usize, super::codec::CanonicalGraph<'a>) {
    let graph = super::codec::node_ids([left, right], false);
    (graph.index(left.key()), graph.index(right.key()), graph)
}

pub(super) fn overlap(left: &Clause, right: &Clause, truth: bool) -> bool {
    let unsigned32 = super::Scalar::U32;
    let (first, second, mut sources) = query_sources(left, right);
    let mut context = Context::default();
    unsafe {
        query(first, second, u32::from(truth), ptr::from_mut(&mut context).cast(),
            sources.seal(), host(&unsigned32)) != 0
    }
}

pub(super) fn equivalent(left: &Clause, right: &Clause) -> bool {
    if left.key() == right.key() {
        return true;
    }
    let (first, second, mut nodes) = query_sources(left, right);
    if first == second {
        return true;
    }
    let mut search = Context::default();
    let unsigned32 = super::Scalar::U32;
    unsafe {
        query_equivalent(
            first,
            second,
            ptr::from_mut(&mut nodes).cast(),
            ptr::from_mut(&mut search).cast(),
            host(&unsigned32),
            reset_search,
        ) != 0
    }
}

fn host(unsigned32: &super::Scalar) -> Host {
    Host {
        pending_push,
        pending_pop,
        pending_clear,
        trail_push,
        trail_pop,
        trail,
        additions,
        undo_addition,
        add_leaf,
        contradictory: conflict,
        add_next,
        begin_facts,
        next_fact,
        set_next_fact,
        facts: super::fact_fields::Host {
            unsigned32: std::ptr::from_ref(unsigned32).cast(),
            compare: super::fact_fields::compare,
        },
        remaining,
        push_clause,
        push_fact,
        pop_alternative,
    }
}

pub(super) struct RequiredQuery<'a> {
    _index: super::codec::CanonicalGraph<'a>,
    query: Slot,
}
#[repr(C)]
struct RequiredDeviceRound<'a> {
    nodes: super::codec::ConditionNodes,
    root: usize,
    environment: &'a Facts,
    roots: &'a super::EqualityRoots,
    records: Slot,
}

#[repr(u32)]
enum DeviceOutcome {
    Host,
    Impossible,
    Facts,
    Failed,
}

type DeviceRun = unsafe extern "C" fn(Slot, RequiredDeviceRound<'_>, &mut Facts) -> DeviceOutcome;

#[repr(C)]
struct DeviceHost {
    context: Slot,
    run: Option<DeviceRun>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_required_evaluate::required_fact_closure"]
    fn close_required(query: Slot, input: &Facts, output: &mut Facts, roots: &mut super::EqualityRoots,
        numeric: unsafe extern "C" fn(&super::EqualityRoots, &Facts, *mut Facts) -> u32, device: DeviceHost) -> u32;
}

pub(super) fn required_closure(
    query: &mut RequiredQuery<'_>, environment: &Facts, roots: super::EqualityRoots,
) -> Option<super::RequiredFacts> {
    close(query, environment, roots, DeviceHost { context: ptr::null_mut(), run: None })
}

fn close(
    query: &mut RequiredQuery<'_>, environment: &Facts, mut roots: super::EqualityRoots, device: DeviceHost,
) -> Option<super::RequiredFacts> {
    let mut facts = Facts::new();
    let found = unsafe { close_required(query.query, environment, &mut facts, &mut roots, required_numeric, device) };
    (found != 0).then_some(super::RequiredFacts { facts, roots })
}

pub(super) fn required_closure_with_worker(
    query: &mut RequiredQuery<'_>, environment: &Facts, roots: super::EqualityRoots, worker: &crate::compiler::Worker,
) -> std::io::Result<Option<super::RequiredFacts>> {
    use super::device_graph::{PreparedRequired, prepare_required};
    use crate::compiler::{GraphAnswer, GraphBatch};

    let Some(batch) = worker.graph_batch() else {
        return Ok(required_closure(query, environment, roots));
    };

    struct Execution<'a> {
        worker: &'a crate::compiler::Worker,
        batch: GraphBatch<'a>,
        failure: Option<std::io::Error>,
    }

    unsafe extern "C" fn execute(context: Slot, request: RequiredDeviceRound<'_>, output: &mut Facts) -> DeviceOutcome {
        let state = unsafe { &mut *context.cast::<Execution<'_>>() };
        let result = (|| {
            let PreparedRequired::Device(work, mapping) = prepare_required(
                request.nodes, request.root, request.environment, request.roots, request.records,
            )? else { return Ok(DeviceOutcome::Host); };
            state.batch.submit([request.root], work);
            let (_, reply) = state.batch.next(state.worker)?;
            match reply.map_err(std::io::Error::other)? {
                GraphAnswer::Evaluated(Some(rows)) => {
                    mapping.restore(rows, output).map_err(std::io::Error::other)?;
                    Ok(DeviceOutcome::Facts)
                }
                GraphAnswer::Evaluated(None) => Ok(DeviceOutcome::Impossible),
                GraphAnswer::NotAdmitted => Ok(DeviceOutcome::Host),
            }
        })();
        match result {
            Ok(outcome) => outcome,
            Err(error) => {
                state.failure = Some(error);
                DeviceOutcome::Failed
            }
        }
    }

    let mut execution = Execution { worker, batch, failure: None };
    let result = close(query, environment, roots, DeviceHost {
        context: ptr::from_mut(&mut execution).cast(),
        run: Some(execute),
    });
    execution.failure.map_or(Ok(result), Err)
}

unsafe extern "C" fn required_numeric(roots: &super::EqualityRoots, environment: &Facts, output: *mut Facts) -> u32 {
    let Some(facts) = super::integer_relation_facts(environment, roots) else { return 0 };
    unsafe { output.write(facts); }
    1
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_required::required_create"]
    fn create_required(nodes: super::codec::ConditionNodes) -> Slot;
    #[link_name = "bootstrap.condition_required::required_drop"]
    fn drop_required(query: Slot);
    #[link_name = "bootstrap.condition_required::required_prepare"]
    fn prepare_required(query: Slot, root: usize);
}

impl<'a> RequiredQuery<'a> {
    pub(super) fn new(root: &'a Clause) -> Self {
        let (mut query, root) = Self::indexed([root], |index| index.index(root.key()));
        query.select(root);
        query
    }

    pub(super) fn for_roots(
        roots: impl Iterator<Item = &'a Clause> + Clone,
    ) -> (Self, Vec<usize>) {
        Self::indexed(roots.clone(), |index| {
            roots.map(|root| index.index(root.key())).collect()
        })
    }

    fn indexed<R>(
        roots: impl IntoIterator<Item = &'a Clause>,
        root_indices: impl FnOnce(&super::codec::CanonicalGraph<'a>) -> R,
    ) -> (Self, R) {
        let mut index = super::codec::node_ids(roots, true);
        let roots = root_indices(&index);
        let query = unsafe { create_required(index.seal()) };
        (Self { _index: index, query }, roots)
    }

    pub(super) fn select(&mut self, root: usize) {
        unsafe { prepare_required(self.query, root); }
    }
}

impl Drop for RequiredQuery<'_> {
    fn drop(&mut self) {
        unsafe { drop_required(self.query); }
    }
}
