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


#[derive(Clone, Copy)]
#[repr(C)]
struct ConditionCases {
    no: Borrowed,
    yes: Borrowed,
}

impl ConditionCases {
    fn borrowed(condition: &Condition) -> Self {
        Self { no: condition.cases[0].raw(), yes: condition.cases[1].raw() }
    }
}

#[repr(C)]
struct OwnedConditionCases {
    no: NonNull<c_void>,
    yes: NonNull<c_void>,
}

impl OwnedConditionCases {
    fn into_condition(self) -> Condition {
        Condition { cases: unsafe { [Clause::from_raw(self.no), Clause::from_raw(self.yes)] } }
    }
}

#[repr(C)]
struct ConditionOperand {
    slots: *const ConditionSlots,
    nonzero: *const bool,
    nonzero_count: usize,
}

impl ConditionOperand {
    fn from_proof(proof: &Proof, bound: Option<&ConditionSlots>) -> Self {
        Self {
            slots: bound.unwrap_or(&proof.conditions),
            nonzero: proof.nonzero.as_ptr(),
            nonzero_count: proof.nonzero.len(),
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_slots::join_condition_slots"]
    fn join_condition_slots(output: &mut ConditionSlots, width: usize, left: ConditionOperand, right: ConditionOperand,
        branch: ConditionCases);
    #[link_name = "bootstrap.condition_slots::common_condition_terms"]
    fn common_condition_terms(first: ConditionCases, terms: *const Condition, count: usize) -> OwnedConditionCases;
    #[link_name = "bootstrap.condition_slots::read_condition_cases"]
    fn read_condition_cases(operand: ConditionOperand, component: usize) -> OwnedConditionCases;
    #[link_name = "bootstrap.condition_slots::select_condition_cases"]
    fn select_condition_cases(branch: ConditionCases, yes: ConditionCases, no: ConditionCases) -> OwnedConditionCases;
}

fn bound_conditions(proof: &Proof, ty: &Ty) -> Option<ConditionSlots> {
    let facts = proof.facts(ty);
    if facts.is_empty() {
        return None;
    }
    let mut slots = proof.conditions.clone();
    bind_path_conditions(&proof.origins, &mut slots, ty, &Clause::facts(facts), None);
    Some(slots)
}

pub(super) fn join_conditions(
    left: &Proof, right: &Proof, width: usize, branch: Option<&Condition>, model: Option<&Ty>,
) -> ConditionSlots {
    let (bound_left, bound_right) = model.map_or((None, None),
        |ty| (bound_conditions(left, ty), bound_conditions(right, ty)));
    let left = ConditionOperand::from_proof(left, bound_left.as_ref());
    let right = ConditionOperand::from_proof(right, bound_right.as_ref());
    let branch = branch.map_or(ConditionCases { no: ptr::null(), yes: ptr::null() }, ConditionCases::borrowed);
    let mut result = ConditionSlots::new();
    unsafe { join_condition_slots(&mut result, width, left, right, branch) };
    result
}

pub(super) fn common_terms(terms: &[Condition]) -> Option<Condition> {
    let (first, rest) = terms.split_first()?;
    Some(unsafe { common_condition_terms(ConditionCases::borrowed(first), rest.as_ptr(), rest.len()) }.into_condition())
}

pub(super) fn read_condition(proof: &Proof, component: usize) -> Condition {
    unsafe { read_condition_cases(ConditionOperand::from_proof(proof, None), component) }.into_condition()
}

pub(super) fn select_condition(branch: &Condition, yes: &Condition, no: &Condition) -> Condition {
    unsafe { select_condition_cases(ConditionCases::borrowed(branch),
        ConditionCases::borrowed(yes), ConditionCases::borrowed(no)) }.into_condition()
}

#[repr(C)]
struct LoopProofRetention {
    lower: u32,
    upper: u32,
    nonzero: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_domain_join::retain_loop_proof"]
    fn retain_loop_proof(
        ranges: &mut range_sets::RangeStorage,
        domains: &mut Domains,
        origins: &super::OriginRows,
        entry_domains: Option<&Domains>,
        entry_ranges: Option<&range_sets::RangeStorage>,
        retention: LoopProofRetention,
    ) -> u32;
}

pub(super) fn retain_loop_bounds(proof: &mut Proof, entry: &Proof, component: usize, lower: bool, upper: bool) {
    proof.ranges.resize_with(proof.ranges.len().max(component + 1), ScalarRanges::default);
    let mut new_domains = Domains::new();
    let domains = proof.domains.get_mut(component).unwrap_or(&mut new_domains);
    let retention = LoopProofRetention {
        lower: u32::from(lower),
        upper: u32::from(upper),
        nonzero: u32::from(entry.nonzero.first() == Some(&true)),
    };
    let nonzero = unsafe {
        retain_loop_proof(&mut proof.ranges[component].0, domains, &entry.origins,
            entry.domains.first(), entry.ranges.first().map(|ranges| &ranges.0), retention)
    };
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
