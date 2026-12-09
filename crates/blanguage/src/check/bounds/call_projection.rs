//! Native B call projection boundary; owns no separate proof/fact storage in Rust.
use std::{ffi::c_void, ptr};
use super::{
    address, CallBindings, CallInput, Clause, ClauseNode, Condition, Facts, Proof, StoredClause,
    ValueIdentity,
};

type Slot = *mut c_void;
type Borrowed = *const c_void;

#[repr(u32)]
enum CallInputKind {
    Missing = 0,
    Proof = 1,
    Original = 2,
}

#[repr(C)]
struct CallInputBinding {
    proof: Borrowed,
    kind: CallInputKind,
}

#[repr(C)]
struct CallLookupState {
    context: Slot,
    lookup: unsafe extern "C" fn(Slot, Borrowed) -> CallInputBinding,
}

#[repr(C)]
struct CallProjected {
    clause: ptr::NonNull<StoredClause>,
    private_numeric: u32,
}

unsafe extern "C" fn lookup_call_input<P: CallBindings>(context: Slot, id: Borrowed) -> CallInputBinding {
    match unsafe { &*context.cast::<P>() }.input(unsafe { *id.cast::<ValueIdentity>() }) {
        Some(CallInput::Proof(proof)) => CallInputBinding { proof: ptr::from_ref(proof).cast(), kind: CallInputKind::Proof },
        Some(CallInput::Original(_)) => CallInputBinding { proof: ptr::null(), kind: CallInputKind::Original },
        None => CallInputBinding { proof: ptr::null(), kind: CallInputKind::Missing },
    }
}

fn lookup_state<P: CallBindings>(bindings: &P) -> CallLookupState {
    CallLookupState { context: ptr::from_ref(bindings).cast_mut().cast(), lookup: lookup_call_input::<P> }
}

unsafe extern "C" {
    #[link_name = "bootstrap.call_fact::clause_any_private"]
    fn b_clause_any_private(root_slot: &Clause, state: CallLookupState, outside_computed: u32) -> u32;
    #[link_name = "bootstrap.call_fact::guard_clause_needs_numeric"]
    fn b_guard_clause_needs_numeric(root_slot: &Clause, state: CallLookupState) -> u32;
    #[link_name = "bootstrap.call_fact::project_leaf_facts"]
    fn b_project_leaf_facts(facts: &Facts, state: CallLookupState) -> CallProjected;
    #[link_name = "bootstrap.call_fact::supplement_bounds_clause"]
    fn b_supplement_bounds_clause(mapped: &mut Clause, required_facts: Borrowed, state: CallLookupState);
    #[link_name = "bootstrap.call_proof::project_proof_body"]
    fn b_project_proof_body(
        source: &Proof, components: *const usize, component_count: usize, output: &mut Proof,
        context: Slot, lookup: unsafe extern "C" fn(Slot, Borrowed) -> CallInputBinding,
    );
}

pub(super) fn project_leaf<P: CallBindings>(facts: &Facts, bindings: &P) -> (Clause, bool) {
    let out = unsafe { b_project_leaf_facts(facts, lookup_state(bindings)) };
    (Clause(out.clause), out.private_numeric != 0)
}

pub(super) fn has_private_numeric<P: CallBindings>(clause: &Clause, bindings: &P) -> bool {
    unsafe { b_clause_any_private(clause, lookup_state(bindings), 0) != 0 }
}

pub(super) fn guard_needs_numeric<P: CallBindings>(clause: &Clause, bindings: &P) -> bool {
    unsafe { b_guard_clause_needs_numeric(clause, lookup_state(bindings)) != 0 }
}

pub(super) fn supplement_bounds<P: CallBindings>(mapped: &mut Clause, bindings: &P, required: Option<Facts>) {
    let required_ptr = required.as_ref().map_or(ptr::null(), |facts| ptr::from_ref(facts).cast());
    unsafe { b_supplement_bounds_clause(mapped, required_ptr, lookup_state(bindings)) };
}

pub(super) fn project_proof<P: CallBindings>(
    proof: &Proof, bindings: &P, components: Option<&[usize]>,
) -> Proof {
    let count = |width| components.map_or(width, |selected| selected.len());
    let source = |component| components.map_or(component, |selected| selected[component]);
    let conditions = (0..count(proof.conditions.len())).map(|i| proof.component_condition(source(i)));
    let roots: Vec<_> = conditions.clone().flatten().flat_map(|condition| condition.cases.iter()).collect();
    let mut rewritten = if roots.is_empty() { Vec::new() } else {
        Clause::at_calls(&roots, bindings, || false, Clause::required)
    }.into_iter();
    let conditions = conditions.map(|condition| condition.map(|_| {
        Condition { cases: [rewritten.next().unwrap(), rewritten.next().unwrap()] }.shared()
    })).collect();
    let mut output = Proof {
        conditions,
        ranges: components.map_or_else(|| proof.ranges.clone(), |selected| {
            selected.iter().map(|&i| proof.range_set(i).into_owned()).collect()
        }),
        nonzero: components.map_or_else(|| proof.nonzero.clone(), |selected| {
            selected.iter().map(|&i| proof.nonzero.get(i) == Some(&true)).collect()
        }),
        ..Proof::default()
    };
    let (comp_ptr, comp_count) = components.map_or((ptr::null(), 0), |s| (s.as_ptr(), s.len()));
    unsafe {
        b_project_proof_body(proof, comp_ptr, comp_count, &mut output,
            ptr::from_ref(bindings).cast_mut().cast(), lookup_call_input::<P>);
    }
    complete_nonzero(&mut output);
    output
}

fn complete_nonzero(output: &mut Proof) {
    // Each condition already includes the input facts for its output component.
    let mut proved = Vec::new();
    let mut zero_cases = Vec::new();
    for (component, condition) in output.conditions.iter().enumerate() {
        let Some(condition) = condition else { continue };
        if output.nonzero.get(component) == Some(&true) {
            continue;
        }
        let zero = &condition.cases[0];
        match zero.view() {
            ClauseNode::Impossible => proved.push(component),
            ClauseNode::Facts(_) => {},
            _ => zero_cases.push((component, zero)),
        }
    }
    if !zero_cases.is_empty() {
        let roots = zero_cases.iter().map(|(_, root)| *root);
        let (mut query, indices) = super::condition_graph::RequiredQuery::for_roots(roots);
        for ((component, clause), index) in zero_cases.into_iter().zip(indices) {
            if !clause.possible_numbered(&mut query, index) {
                proved.push(component);
            }
        }
    }
    for component in proved {
        output.mark_nonzero(component);
    }
}

#[repr(u32)]
pub(super) enum AddressPriority { Bound, Original }
#[repr(u32)]
#[allow(dead_code)] // Created by the B selector.
enum AddressSource { Bound, Original }

#[repr(C)]
struct AddressHost {
    original: unsafe extern "C" fn(Slot, usize) -> *const address::Identity,
    bound: unsafe extern "C" fn(Slot, &ValueIdentity) -> *const address::Identity,
    write: unsafe extern "C" fn(Slot, usize, &address::Identity, AddressSource),
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_origins::select_proof_addresses"]
    fn select_proof_addresses(rows: &super::OriginRows, addresses: usize, priority: AddressPriority,
        context: Slot, host: AddressHost);
}

pub(super) fn addresses<P, F>(proof: &Proof, bindings: &P, priority: AddressPriority, transform: F)
    -> super::ProofAddresses
where
    P: CallBindings,
    F: FnMut(&address::Identity) -> address::Identity,
{
    struct Addresses<'a, P, F> {
        proof: &'a Proof,
        bindings: &'a P,
        transform: F,
        output: super::ProofAddresses,
    }
    unsafe extern "C" fn original<P, F>(context: Slot, component: usize) -> *const address::Identity {
        let source = unsafe { &*context.cast::<Addresses<'_, P, F>>() };
        source.proof.addresses[component].as_ref().map_or(ptr::null(), ptr::from_ref)
    }
    unsafe extern "C" fn bound<P: CallBindings, F>(context: Slot, origin: &ValueIdentity) -> *const address::Identity {
        let source = unsafe { &*context.cast::<Addresses<'_, P, F>>() };
        source.bindings.input(*origin).and_then(CallInput::proof)
            .and_then(|proof| proof.addresses.first()).and_then(Option::as_ref)
            .map_or(ptr::null(), ptr::from_ref)
    }
    unsafe extern "C" fn write<P, F>(context: Slot, component: usize, address: &address::Identity, source: AddressSource)
    where
        F: FnMut(&address::Identity) -> address::Identity,
    {
        let target = unsafe { &mut *context.cast::<Addresses<'_, P, F>>() };
        let identity = match source {
            AddressSource::Bound => address.clone(),
            AddressSource::Original => (target.transform)(address),
        };
        target.output.resize_empty(target.output.len().max(component + 1));
        target.output[component] = Some(identity);
    }

    let width = proof.addresses.len();
    let mut output = super::ProofAddresses::default();
    output.resize_empty(width);
    let mut context = Addresses { proof, bindings, transform, output };
    unsafe {
        select_proof_addresses(&proof.origins, width, priority, ptr::from_mut(&mut context).cast(),
            AddressHost { original: original::<P, F>, bound: bound::<P, F>, write: write::<P, F> });
    }
    context.output
}
