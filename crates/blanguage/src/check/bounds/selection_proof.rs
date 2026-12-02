//! Physical ownership of aggregate proof inputs and outputs.
use super::*;
use std::{ffi::c_void, ptr};

type Slot = *mut c_void;
type Choice = (Vec<usize>, Clause);

pub(super) enum Choices<'a> {
    Fixed { count: u32, index: ownership::ApplicationIndex },
    Owned(&'a [Choice]),
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Components {
    data: *const usize,
    count: usize,
}

impl From<&[usize]> for Components {
    fn from(values: &[usize]) -> Self {
        Self { data: values.as_ptr(), count: values.len() }
    }
}

#[repr(C)]
struct Candidate {
    components: Components,
    clause: Slot,
}

#[repr(C)]
struct PositionSpan {
    data: *const Position,
    count: usize,
}

impl From<&[Position]> for PositionSpan {
    fn from(items: &[Position]) -> Self {
        Self { data: items.as_ptr(), count: items.len() }
    }
}

#[repr(C)]
struct OwnedInput {
    targets: PositionSpan,
    owner: PositionSpan,
    scratch: *mut usize,
    positions: ownership::PositionView,
}

#[repr(C)]
struct OwnedHost {
    context: Slot,
    equal: unsafe extern "C" fn(Slot, Slot) -> u32,
    emit: unsafe extern "C" fn(Slot, Candidate),
}

#[repr(C)]
struct OriginInput {
    origins: *mut OriginRows,
    width: usize,
    choices: *const Choice,
    count: usize,
}

#[repr(C)]
struct ProofInput {
    path: Slot,
    choices: *const Choice,
    count: usize,
    width: usize,
    fixed: ownership::PositionIndex,
    scratch: *mut usize,
    registers: Components,
}

#[repr(C)]
struct ProofHost {
    choice: unsafe extern "C" fn(*const Choice, usize) -> Candidate,
    project: unsafe extern "C" fn(Slot, Components) -> Slot,
    facts: unsafe extern "C" fn(Slot) -> Slot,
    refine: unsafe extern "C" fn(Slot, Slot) -> u32,
    join: unsafe extern "C" fn(Slot, Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.aggregate_positions::aggregate_index_clause"]
    fn index_clause(index: ownership::PositionIndex, element: usize) -> ptr::NonNull<c_void>;
    #[link_name = "bootstrap.aggregate_positions::collect_owned_proof_choices"]
    fn collect_owned_choices(input: OwnedInput, host: OwnedHost) -> u32;
    #[link_name = "bootstrap.aggregate_proof::fill_choice_origins"]
    fn fill_origins(input: OriginInput, context: Slot,
        choice: unsafe extern "C" fn(*const Choice, usize) -> Candidate,
        allocate: unsafe extern "C" fn(Slot, usize) -> usize);
    #[link_name = "bootstrap.aggregate_proof::select_aggregate_facts"]
    fn select_aggregate(context: Slot, input: ProofInput, host: ProofHost) -> ptr::NonNull<c_void>;
}

pub(super) fn selector_clause(index: &ownership::ApplicationIndex, element: usize) -> Clause {
    unsafe { Clause::from_raw(index_clause(ownership::position_index(Some(index)), element)) }
}

unsafe extern "C" fn push_choice(context: Slot, candidate: Candidate) {
    let choices = unsafe { &mut *context.cast::<Vec<Choice>>() };
    let components = unsafe { std::slice::from_raw_parts(candidate.components.data, candidate.components.count) };
    let clause = unsafe { Clause::from_raw(ptr::NonNull::new_unchecked(candidate.clause)) };
    choices.push((components.to_vec(), clause));
}

pub(super) fn collect_owned(targets: &[Position], owner: &[Position]) -> Option<Vec<Choice>> {
    let mut scratch = vec![0usize; targets.len()];
    let mut choices = Vec::<Choice>::new();
    let input = OwnedInput { targets: targets.into(), owner: owner.into(),
        scratch: scratch.as_mut_ptr(), positions: ownership::POSITION_VIEW };
    let host = OwnedHost { context: ptr::from_mut(&mut choices).cast(),
        equal: ownership::position_equal, emit: push_choice };
    (unsafe { collect_owned_choices(input,host) } != 0).then_some(choices)
}

unsafe extern "C" fn choice_at(choices: *const Choice, index: usize) -> Candidate {
    let (components, clause) = unsafe { &*choices.add(index) };
    Candidate { components: components.as_slice().into(), clause: clause.raw() }
}

struct RegisterFill<'a> {
    source: &'a Ty,
    registers: &'a mut Vec<Scalar>,
}

unsafe extern "C" fn allocate_register(context: Slot, component: usize) -> usize {
    let state = unsafe { &mut *context.cast::<RegisterFill<'_>>() };
    let start = state.registers.len();
    state.registers.push(state.source.components[component].0);
    start
}

pub(super) fn fill_owned_origins(proof: &mut Proof, source: &Ty, choices: &[Choice], registers: &mut Vec<Scalar>) {
    let mut state = RegisterFill { source, registers };
    let input = OriginInput { origins: &mut proof.origins, width: source.components.len(),
        choices: choices.as_ptr(), count: choices.len() };
    unsafe { fill_origins(input, ptr::from_mut(&mut state).cast(), choice_at, allocate_register); }
}

struct Selection<'a> {
    environment: Facts,
    proof: &'a Proof,
    source_width: usize,
    element: &'a Ty,
    current: Option<Proof>,
    selected: Option<Proof>,
}

unsafe extern "C" fn project(context: Slot, components: Components) -> Slot {
    let state = unsafe { &mut *context.cast::<Selection<'_>>() };
    let components = unsafe { std::slice::from_raw_parts(components.data, components.count) };
    let current = state.current.insert(state.proof.project(components, state.source_width));
    ptr::from_mut(&mut current.origins).cast()
}

unsafe extern "C" fn candidate_facts(context: Slot) -> Slot {
    let state = unsafe { &*context.cast::<Selection<'_>>() };
    Clause::facts(state.current.as_ref().unwrap().facts(state.element)).into_raw()
}

unsafe extern "C" fn refine(context: Slot, condition: Slot) -> u32 {
    let state = unsafe { &mut *context.cast::<Selection<'_>>() };
    let condition = ManuallyDrop::new(unsafe { Clause::from_raw(ptr::NonNull::new_unchecked(condition)) });
    let Some(required) = condition.required_in(&state.environment) else {
        state.current = None;
        return 0;
    };
    fact_fields::refine_selected(state.current.as_mut().unwrap(), state.element, &required);
    1
}

unsafe extern "C" fn join(context: Slot, condition: Slot) {
    let state = unsafe { &mut *context.cast::<Selection<'_>>() };
    let condition = ManuallyDrop::new(unsafe { Clause::from_raw(ptr::NonNull::new_unchecked(condition)) });
    let mut proof = state.current.take().unwrap();
    proof.under_path(state.element, &condition);
    match &mut state.selected {
        Some(selected) => selected.join(&proof, state.element.components.len(), None),
        None => state.selected = Some(proof),
    }
}

pub(super) fn run(
    path: &Clause, mut environment: Facts, proof: &Proof, source: &Ty, element: &Ty,
    choices: Choices<'_>, registers: Option<&[Reg]>,
) -> (Proof, Clause) {
    environment.extend(proof.facts(source));
    let (choice, count, fixed) = match &choices {
        Choices::Fixed { count, index } => (ptr::null(), *count as usize, Some(index)),
        Choices::Owned(choices) => (choices.as_ptr(), choices.len(), None),
    };
    let width = element.components.len();
    let mut scratch = vec![0usize; if fixed.is_some() { width } else { 0 }];
    let input = ProofInput { path: path.raw(), choices: choice, count, width,
        fixed: ownership::position_index(fixed), scratch: scratch.as_mut_ptr(),
        registers: registers.map_or(Components { data: ptr::null(), count: 0 }, Components::from) };
    let mut state = Selection { environment, proof, source_width: source.components.len(),
        element, current: None, selected: None };
    let host = ProofHost { choice: choice_at, project, facts: candidate_facts, refine, join };
    let path = unsafe { Clause::from_raw(select_aggregate(ptr::from_mut(&mut state).cast(), input, host)) };
    (state.selected.unwrap_or_default(), path)
}

struct CaptureSelection<'a> {
    value: &'a Value,
    result: Proof,
}

#[repr(C)]
struct CaptureHost {
    all: unsafe extern "C" fn(*mut c_void),
    component: unsafe extern "C" fn(*mut c_void, usize, u32),
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::capture_selected_proof"]
    fn capture_selected_proof(
        context: *mut c_void, indices: *const usize, count: usize,
        width: usize, registers: usize, host: CaptureHost,
    );
}

unsafe extern "C" fn capture_all(context: *mut c_void) {
    let state = unsafe { &mut *context.cast::<CaptureSelection<'_>>() };
    state.result = Proof::capture(state.value);
}

unsafe extern "C" fn capture_component(context: *mut c_void, component: usize, registered: u32) {
    let state = unsafe { &mut *context.cast::<CaptureSelection<'_>>() };
    let value = state.value;
    let (range, nonzero, origins, condition) = if registered != 0 {
        let (range, nonzero) = value.component_numeric_facts(component);
        (range, nonzero, value.component_origins(component), Proof::value_condition(value, component))
    } else {
        (ScalarRanges::default(), false, super::OriginList::new(), None)
    };

    let proof = &value.proof;
    let result = &mut state.result;
    result.ranges.push(range);
    result.nonzero.push(nonzero);
    result.origins.push(origins);
    result.conditions.push(condition);
    result.domains.push(proof.domains(component).into_owned());
    result.views.push(proof.view_borrow(component));
    if !proof.addresses.is_empty() {
        result.addresses.push(proof.addresses.get(component).cloned().flatten());
    }
}

pub(super) fn capture(value: &Value, components: &[usize], width: usize) -> Proof {
    let mut state = CaptureSelection { value, result: Proof::default() };
    unsafe {
        capture_selected_proof(
            ptr::from_mut(&mut state).cast(), components.as_ptr(), components.len(),
            width, value.regs.len(), CaptureHost { all: capture_all, component: capture_component },
        );
    }
    state.result
}
