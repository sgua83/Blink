//! The B Clause owner composes the original immutable nodes.
use super::{Clause, Condition, ConditionSlots, SharedCondition, StoredClause, Domains, Fact, Facts, Proof, Scalar, ScalarRanges, Ty, ValueIdentity, range_sets};
use std::{ffi::c_void, mem::ManuallyDrop, ptr::{self, NonNull}};
type Slot = *mut c_void;
type Borrowed = *const c_void;

fn borrowed<T>(value: &T) -> Borrowed {
    ptr::from_ref(value).cast()
}


unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::checked_clause_facts"]
    fn checked_facts(value: *mut Facts) -> NonNull<StoredClause>;
    #[link_name = "bootstrap.clause_storage::combine_clause_both"]
    fn combine_both(left: Borrowed, right: Borrowed) -> NonNull<StoredClause>;
    #[link_name = "bootstrap.clause_storage::combine_clause_either"]
    fn combine_either(left: Borrowed, right: Borrowed) -> NonNull<StoredClause>;
    #[link_name = "bootstrap.clause_storage::combine_clause_branch"]
    fn combine_branch(parent: Borrowed, condition: Borrowed, truth: u32) -> NonNull<StoredClause>;
}

pub(super) fn facts(value: Facts) -> Clause {
    let mut owner = ManuallyDrop::new(value);
    Clause(unsafe { checked_facts(&mut *owner) })
}

pub(super) fn both(left: &Clause, right: &Clause) -> Clause {
    Clause(unsafe { combine_both(left.raw(), right.raw()) })
}

pub(super) fn either(left: &Clause, right: &Clause) -> Clause {
    Clause(unsafe { combine_either(left.raw(), right.raw()) })
}

pub(super) fn branch(parent: &Clause, condition: &SharedCondition, truth: bool) -> Clause {
    Clause(unsafe { combine_branch(parent.raw(), condition.raw(), u32::from(truth)) })
}

type PathEnvironment = std::collections::BTreeMap<String, super::Binding>;

#[repr(C)]
enum PathConditionKind {
    Other,
    Boolean,
    Integer,
}

#[repr(C)]
struct PathComponent {
    kind: PathConditionKind,
    identity: Borrowed,
}

#[repr(C)]
struct PathSource {
    context: Borrowed,
    environment: Borrowed,
    component: unsafe extern "C" fn(Borrowed, usize) -> PathComponent,
    capture: unsafe extern "C" fn(Borrowed) -> Slot,
}

struct PathBinding<'a> {
    scalars: &'a [(Scalar, u32)],
    origins: &'a [super::OriginList],
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_slots::condition_slots_bind_path"]
    fn b_bind_proof_path(conditions: &mut ConditionSlots, width: usize, path: Borrowed, source: PathSource);
}

unsafe extern "C" fn path_component(context: Borrowed, index: usize) -> PathComponent {
    let binding = unsafe { &*context.cast::<PathBinding<'_>>() };
    let kind = match binding.scalars[index].0 {
        Scalar::Bool => PathConditionKind::Boolean,
        scalar if scalar.is_integer() => PathConditionKind::Integer,
        _ => return PathComponent { kind: PathConditionKind::Other, identity: ptr::null() },
    };
    let identity = binding.origins.get(index).and_then(|row| row.first()).map_or(ptr::null(), borrowed);
    PathComponent { kind, identity }
}

unsafe extern "C" fn capture_path_environment(environment: Borrowed) -> Slot {
    let environment = unsafe { &*environment.cast::<PathEnvironment>() };
    Clause::facts(super::environment_facts(environment)).into_raw()
}

pub(super) fn bind_proof_path(proof: &mut Proof, ty: &Ty, path: &Clause, environment: Option<&PathEnvironment>) {
    bind_path_conditions(&proof.origins, &mut proof.conditions, ty, path, environment);
}

fn bind_path_conditions(
    origins: &[super::OriginList], conditions: &mut ConditionSlots,
    ty: &Ty, path: &Clause, environment: Option<&PathEnvironment>,
) {
    let binding = PathBinding { scalars: &ty.components, origins };
    let source = PathSource {
        context: borrowed(&binding),
        environment: environment.map_or(ptr::null(), borrowed),
        component: path_component,
        capture: capture_path_environment,
    };
    unsafe { b_bind_proof_path(conditions, ty.components.len(), path.raw(), source); }
}

#[repr(C)]
struct ConditionJoinHost {
    present: unsafe extern "C" fn(Borrowed, usize) -> u32,
    empty: unsafe extern "C" fn(Slot),
    common: unsafe extern "C" fn(Slot, usize),
    selected: unsafe extern "C" fn(Slot, usize),
}

struct ConditionOperand<'a> {
    proof: &'a Proof,
    bound: Option<ConditionSlots>,
}

impl<'a> ConditionOperand<'a> {
    fn new(proof: &'a Proof, model: Option<&Ty>) -> Self {
        let bound = model.and_then(|ty| {
            let facts = proof.facts(ty);
            if facts.is_empty() {
                return None;
            }
            let mut conditions = proof.conditions.clone();
            bind_path_conditions(&proof.origins, &mut conditions, ty, &Clause::facts(facts), None);
            Some(conditions)
        });
        Self { proof, bound }
    }

    fn has_condition(&self, component: usize) -> bool {
        self.bound.as_ref().unwrap_or(&self.proof.conditions)
            .get(component).is_some_and(Option::is_some)
    }

    fn take_condition(&mut self, component: usize) -> Condition {
        self.bound.as_mut()
            .and_then(|conditions| conditions.take(component))
            .map_or_else(|| self.proof.condition_for_join(component), |condition| (*condition).clone())
    }
}

struct ConditionJoin<'a> {
    operands: [ConditionOperand<'a>; 2],
    branch: Option<&'a Condition>,
    shared: Option<SharedCondition>,
    result: ConditionSlots,
}


unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::join_proof_conditions"]
    fn b_join_proof_conditions(context: Slot, width: usize, selected: u32, host: ConditionJoinHost);
}

unsafe extern "C" fn condition_at_join(context: Borrowed, component: usize) -> u32 {
    let state = unsafe { &*context.cast::<ConditionJoin<'_>>() };
    u32::from(state.operands.iter().any(|operand| operand.has_condition(component)))
}

unsafe extern "C" fn empty_joined_condition(context: Slot) {
    let state = unsafe { &mut *context.cast::<ConditionJoin<'_>>() };
    state.result.push(None);
}

unsafe extern "C" fn common_joined_condition(context: Slot, component: usize) {
    let state = unsafe { &mut *context.cast::<ConditionJoin<'_>>() };
    let [left, right] = &mut state.operands;
    let left = left.take_condition(component);
    let right = right.take_condition(component);
    state.result.push(Some(Condition::common(left, right).shared()));
}

unsafe extern "C" fn selected_joined_condition(context: Slot, component: usize) {
    let state = unsafe { &mut *context.cast::<ConditionJoin<'_>>() };
    let [left, right] = &mut state.operands;
    let left = left.take_condition(component);
    let right = right.take_condition(component);
    let branch = state.branch.unwrap();
    let shared = state.shared.get_or_insert_with(|| branch.clone().shared());
    state.result.push(Some(Condition::branch_on(shared, left, right).shared()));
}

pub(super) fn join_conditions(
    left: &Proof, right: &Proof, width: usize, branch: Option<&Condition>,
    model: Option<&Ty>,
) -> ConditionSlots {
    let mut state = ConditionJoin {
        operands: [ConditionOperand::new(left, model), ConditionOperand::new(right, model)],
        branch, shared: None, result: ConditionSlots::new(),
    };
    unsafe {
        b_join_proof_conditions(
            ptr::from_mut(&mut state).cast(), width, u32::from(branch.is_some()),
            ConditionJoinHost { present: condition_at_join, empty: empty_joined_condition,
                common: common_joined_condition, selected: selected_joined_condition },
        );
    }
    state.result
}

#[repr(C)]
struct ProofDomainOperand<'a> {
    domains: &'a Domains,
    origins: *const ValueIdentity,
    origin_count: usize,
    ranges: *const super::BitRange,
    range_count: usize,
}

impl<'a> ProofDomainOperand<'a> {
    fn new(proof: &'a Proof, domains: &'a Domains, component: usize) -> Self {
        let origins = proof.origins.get(component).map(super::OriginList::as_slice).unwrap_or_default();
        let ranges = proof.interval_source(component);
        Self {
            domains,
            origins: origins.as_ptr(),
            origin_count: origins.len(),
            ranges: ranges.as_ptr(),
            range_count: ranges.len(),
        }
    }
}

#[repr(C)]
struct LoopProofRetention {
    lower: u32,
    upper: u32,
    nonzero: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_domain_join::retain_loop_proof"]
    fn retain_loop_proof(ranges: &mut range_sets::RangeStorage, domains: &mut Domains,
        entry: ProofDomainOperand<'_>, current: *const super::BitRange, count: usize,
        retention: LoopProofRetention) -> u32;
}

pub(super) fn retain_loop_bounds(proof: &mut Proof, entry: &Proof, component: usize, lower: bool, upper: bool) {
    proof.ranges.resize_with(proof.ranges.len().max(component + 1), ScalarRanges::default);
    if !lower && !upper {
        return;
    }

    let mut range = ScalarRanges::empty();
    let mut new_domains = Domains::new();
    let domains = proof.domains.get_mut(component).unwrap_or(&mut new_domains);
    let entry_domains = entry.domains(0);
    let current = proof.ranges[component].0.as_slice();
    let retention = LoopProofRetention {
        lower: u32::from(lower),
        upper: u32::from(upper),
        nonzero: u32::from(entry.nonzero.first() == Some(&true)),
    };
    let nonzero = unsafe {
        retain_loop_proof(&mut range.0, domains, ProofDomainOperand::new(entry, &entry_domains, 0),
            current.as_ptr(), current.len(), retention)
    };
    proof.ranges[component] = range;
    if !new_domains.is_empty() {
        proof.domains.resize_with(component + 1, Domains::new);
        proof.domains[component] = new_domains;
    }
    if nonzero != 0 {
        proof.mark_nonzero(component);
    }
}

#[repr(C)]
struct NumericProofOutput<'a> {
    origins: &'a mut super::OriginRows,
    domains: *mut Domains,
    ranges: *mut ScalarRanges,
    nonzero: *mut bool,
}

#[repr(C)]
struct NumericProofInput<'a> {
    origins: &'a super::OriginRows,
    domains: *const Domains,
    domain_count: usize,
    ranges: *const ScalarRanges,
    range_count: usize,
    nonzero: *const bool,
    nonzero_count: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_domain_join::join_numeric_proof"]
    fn join_numeric_proof(output: NumericProofOutput<'_>, input: NumericProofInput<'_>, width: usize);
}

pub(super) fn join_numeric(left: &mut Proof, right: &Proof, width: usize) {
    left.origins.resize(width);
    left.domains.resize_with(width, Domains::new);
    left.ranges.resize_with(width, ScalarRanges::default);
    left.nonzero.resize(width, false);

    let output = NumericProofOutput {
        origins: &mut left.origins,
        domains: left.domains.as_mut_ptr(),
        ranges: left.ranges.as_mut_ptr(),
        nonzero: left.nonzero.as_mut_ptr(),
    };
    let input = NumericProofInput {
        origins: &right.origins,
        domains: right.domains.as_ptr(),
        domain_count: right.domains.len(),
        ranges: right.ranges.as_ptr(),
        range_count: right.ranges.len(),
        nonzero: right.nonzero.as_ptr(),
        nonzero_count: right.nonzero.len(),
    };
    unsafe { join_numeric_proof(output, input, width); }
}
