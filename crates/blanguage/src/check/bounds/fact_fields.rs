//! Project the compiler's sparse proof columns and source bindings.
use super::{Binding, EqualityRoots, Place, RequiredFacts, Clause, Domains, Fact, IndexDomain,
    Proof, Scalar, ProofRanges, Ty, ValueIdentity, Facts, ConditionSlots};
pub(super) use crate::compiled_facts::fact_projections::*;
use std::{collections::{BTreeMap, btree_map}, ffi::c_void, ptr};

type Borrowed = *const c_void;
type Slot = *mut c_void;

#[repr(C)]
struct ProofColumnSpan {
    records: Slot,
    width: usize,
}

impl ProofColumnSpan {
    fn borrow<T>(column: &mut [T]) -> Self {
        Self { records: column.as_mut_ptr().cast(), width: column.len() }
    }
}

#[repr(C)]
struct ProofScalarRows {
    records: *const Scalar,
    stride: usize,
}

impl ProofScalarRows {
    fn borrow(ty: &Ty) -> Self {
        use std::mem::{offset_of, size_of};
        let records = ty.components.as_ptr().cast::<u8>().wrapping_add(offset_of!((Scalar, u32), 0));
        Self { records: records.cast(), stride: size_of::<(Scalar, u32)>() }
    }
}

#[allow(dead_code)] // Column codes originate in Blink.
#[repr(u32)]
enum SparseProofColumn { Nonzero, Domains }

#[repr(C)]
struct SparseProofColumns {
    owner: Slot,
    ranges: *mut ProofRanges,
    nonzero: ProofColumnSpan,
    domains: ProofColumnSpan,
    conditions: *mut ConditionSlots,
}

type GrowProofColumn = unsafe extern "C" fn(Slot, SparseProofColumn, usize) -> ProofColumnSpan;

struct ProofColumns<'a> {
    ranges: &'a mut ProofRanges,
    nonzero: &'a mut super::ProofNonzero,
    domains: &'a mut super::ProofDomains,
    conditions: &'a mut ConditionSlots,
}

impl ProofColumns<'_> {
    fn borrow(proof: &mut Proof) -> (&mut super::OriginRows, ProofColumns<'_>) {
        (&mut proof.origins, ProofColumns {
            ranges: &mut proof.ranges,
            nonzero: &mut proof.nonzero,
            domains: &mut proof.domains,
            conditions: &mut proof.conditions,
        })
    }

    fn columns(&mut self) -> SparseProofColumns {
        SparseProofColumns {
            owner: ptr::from_mut(self).cast(),
            ranges: self.ranges,
            nonzero: ProofColumnSpan::borrow(self.nonzero),
            domains: ProofColumnSpan::borrow(self.domains),
            conditions: self.conditions,
        }
    }
}

unsafe extern "C" fn grow_proof_column(context: Slot, column: SparseProofColumn, width: usize) -> ProofColumnSpan {
    let owner = unsafe { &mut *context.cast::<ProofColumns<'_>>() };
    match column {
        SparseProofColumn::Nonzero => {
            owner.nonzero.resize_empty(width);
            ProofColumnSpan::borrow(owner.nonzero)
        }
        SparseProofColumn::Domains => {
            owner.domains.resize_empty(width);
            ProofColumnSpan::borrow(owner.domains)
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.sparse_proof_columns::extend_numeric_proof_domains"]
    pub(super) fn extend_numeric_domains(output: &mut Domains, source: &Domains);
    #[link_name = "bootstrap.sparse_proof_columns::bind_sparse_proof_domain"]
    fn bind_sparse_domain(columns: &mut SparseProofColumns, component: usize, domain: &IndexDomain, grow: GrowProofColumn);
    #[link_name = "bootstrap.sparse_proof_columns::refine_sparse_proof_fact"]
    fn refine_sparse_fact(columns: &mut SparseProofColumns, component: usize, scalar: u32, fact: Fields, grow: GrowProofColumn);
    #[link_name = "bootstrap.prefix_facts::apply_scope_proof"]
    fn apply_scope_proof(scalars: ProofScalarRows, width: usize, origins: Borrowed, origin_count: usize,
        facts: &Facts, columns: &mut SparseProofColumns, grow: GrowProofColumn);
}

pub(super) fn bind_domain(proof: &mut Proof, component: usize, domain: &IndexDomain) {
    let (_, mut owner) = ProofColumns::borrow(proof);
    unsafe { bind_sparse_domain(&mut owner.columns(), component, domain, grow_proof_column) };
}

pub(super) fn refine(proof: &mut Proof, component: usize, scalar: Scalar, fact: &Fact) {
    let (_, mut owner) = ProofColumns::borrow(proof);
    unsafe { refine_sparse_fact(&mut owner.columns(), component, scalar as u32, Fields::from(fact), grow_proof_column) };
}

pub(super) fn apply_scope(proof: &mut Proof, ty: &Ty, facts: &Facts) {
    let (origins, mut owner) = ProofColumns::borrow(proof);
    unsafe {
        apply_scope_proof(ProofScalarRows::borrow(ty), ty.components.len(), ptr::from_ref(origins).cast(),
            origins.len(), facts, &mut owner.columns(), grow_proof_column);
    }
}

#[repr(u32)]
enum BranchBindingKind { End, Skip, Typed, Eligible }

#[repr(C)]
struct BranchBinding {
    kind: BranchBindingKind,
    ty: *const Ty,
    count: usize,
}

impl BranchBinding {
    fn role(kind: BranchBindingKind) -> Self {
        Self { kind, ty: ptr::null(), count: 0 }
    }

    fn typed(ty: &Ty) -> Self {
        Self { kind: BranchBindingKind::Typed, ty, count: ty.components.len() }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct BranchSolution {
    facts: *const Facts,
    roots: *const EqualityRoots,
}

#[repr(C)]
struct BranchInputs {
    bindings: Slot,
    path: *mut Clause,
    environment: *const Facts,
    cache: Slot,
}

#[repr(C)]
struct BranchBindingHost {
    next: unsafe extern "C" fn(Slot) -> BranchBinding,
    scalar: unsafe extern "C" fn(*const Ty, usize) -> u32,
    apply: unsafe extern "C" fn(Slot, BranchSolution),
}

#[repr(u32)]
enum BranchProofMode { Existing, Registers, Length }

#[repr(C)]
struct BranchProofInput {
    origins: *mut super::OriginRows,
    registers: *const usize,
    width: usize,
    mode: BranchProofMode,
    scalars: ProofScalarRows,
}

#[repr(C)]
struct BranchIndexRange { lower: u32, upper: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.branch_refinement::refine_branch_bindings"]
    fn b_refine_branch_bindings(input: BranchInputs, host: BranchBindingHost);
    #[link_name = "bootstrap.branch_refinement::refine_branch_proof"]
    fn b_refine_branch_proof(input: BranchProofInput, solution: BranchSolution,
        columns: &mut SparseProofColumns, grow: GrowProofColumn);
    #[link_name = "bootstrap.branch_refinement::refine_branch_position"]
    fn b_refine_branch_position(solution: BranchSolution, register: usize,
        prior: BranchIndexRange) -> BranchIndexRange;
}

struct BranchBindings<'a> {
    iter: btree_map::ValuesMut<'a, String, Binding>,
    current: Option<&'a mut Binding>,
}

unsafe extern "C" fn next_branch_binding(context: Slot) -> BranchBinding {
    let state = unsafe { &mut *context.cast::<BranchBindings<'_>>() };
    state.current = state.iter.next();
    match state.current.as_deref() {
        Some(Binding::Value(value)) => BranchBinding::typed(&value.ty),
        Some(Binding::Owned(owner) | Binding::ViewElement { element: owner, .. }) => {
            if matches!(owner.place.storage(), Place::ApplicationElement { .. }) {
                BranchBinding::role(BranchBindingKind::Eligible)
            } else {
                BranchBinding::typed(owner.place.ty())
            }
        }
        Some(Binding::OwnedValue(_) | Binding::Data(_) | Binding::ApplicationData(_) | Binding::Tile(_)) =>
            BranchBinding::role(BranchBindingKind::Eligible),
        Some(_) => BranchBinding::role(BranchBindingKind::Skip),
        None => BranchBinding::role(BranchBindingKind::End),
    }
}

unsafe extern "C" fn branch_scalar(ty: *const Ty, component: usize) -> u32 {
    unsafe { &*ty }.components[component].0 as u32
}

fn refine_branch_proof(proof: &mut Proof, ty: &Ty, registers: &[usize], mode: BranchProofMode,
    solution: BranchSolution) {
    let width = match mode {
        BranchProofMode::Registers => registers.len(),
        BranchProofMode::Existing | BranchProofMode::Length => proof.origins.len(),
    };
    apply_branch_proof(proof, ty, registers, width, mode, solution);
}

pub(super) fn refine_selected(proof: &mut Proof, ty: &Ty, required: &RequiredFacts) {
    let width = proof.origins.len().min(ty.components.len());
    let solution = BranchSolution { facts: &required.facts, roots: &required.roots };
    apply_branch_proof(proof, ty, &[], width, BranchProofMode::Existing, solution);
}

fn apply_branch_proof(proof: &mut Proof, ty: &Ty, registers: &[usize], width: usize, mode: BranchProofMode,
    solution: BranchSolution) {
    let (origins, mut owner) = ProofColumns::borrow(proof);
    let input = BranchProofInput { origins, registers: registers.as_ptr(), width, mode, scalars: ProofScalarRows::borrow(ty) };
    unsafe { b_refine_branch_proof(input, solution, &mut owner.columns(), grow_proof_column); }
}

unsafe extern "C" fn apply_branch_binding(context: Slot, solution: BranchSolution) {
    let state = unsafe { &mut *context.cast::<BranchBindings<'_>>() };
    match state.current.as_deref_mut().unwrap() {
        Binding::Value(value) =>
            refine_branch_proof(&mut value.proof, &value.ty, &value.regs, BranchProofMode::Registers, solution),
        Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => {
            if let Some((register, (lower, upper))) = owner.place.branch_position() {
                let prior = BranchIndexRange { lower: *lower, upper: *upper };
                let range = unsafe { b_refine_branch_position(solution, register, prior) };
                *lower = range.lower;
                *upper = range.upper;
            }
            refine_branch_proof(&mut owner.proof, owner.place.ty(), &[], BranchProofMode::Existing, solution);
        }
        Binding::OwnedValue(owner) => {
            refine_branch_proof(&mut owner.value.proof, &owner.value.ty, &[], BranchProofMode::Existing, solution);
            owner.resources_mut(&mut |data| refine_branch_proof(&mut data.length.proof, &data.length.ty,
                &[], BranchProofMode::Length, solution));
        }
        Binding::ApplicationData(data) =>
            refine_branch_proof(&mut data.length.proof, &data.length.ty, &[], BranchProofMode::Length, solution),
        Binding::Data(view) =>
            refine_branch_proof(&mut view.length, &Ty::scalar(Scalar::U32), &[], BranchProofMode::Length, solution),
        Binding::Tile(view) =>
            refine_branch_proof(&mut view.length, &Ty::scalar(Scalar::U32), &[], BranchProofMode::Length, solution),
        _ => unreachable!(),
    }
}

pub(super) fn refine_bindings(path: &mut Clause, bindings: &mut BTreeMap<String, Binding>, environment: &Facts) {
    let mut bindings = BranchBindings { iter: bindings.values_mut(), current: None };
    super::condition_graph::with_required_cache(|cache| {
        let input = BranchInputs { bindings: ptr::from_mut(&mut bindings).cast(), path, environment, cache };
        let host = BranchBindingHost { next: next_branch_binding, scalar: branch_scalar, apply: apply_branch_binding };
        unsafe { b_refine_branch_bindings(input, host); }
    });
}
