//! Physical projections borrow original Fact fields until the synchronous consumer returns.
use super::{Binding, EqualityRoots, Place, RequiredFacts, Clause, Comparison, Condition, Domains, Fact, IndexDomain, Operand, Proof, Scalar, ScalarPredicate, ScalarRanges, Ty, ValueIdentity, Facts, ConditionSlots};
use std::{collections::{BTreeMap, btree_map}, ffi::c_void, mem::MaybeUninit, ptr};
type Borrowed = *const c_void;
type Slot = *mut c_void;

#[derive(Clone, Copy, Default)]
#[repr(C)]
pub(super) struct Fields {
    present: u32,
    kind: u32,
    first: Borrowed,
    second: Borrowed,
    payload: Borrowed,
    scalar: Borrowed,
    value: u64,
    mask: u64,
    flag: u32,
    fixed: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.fact_key::inspect_fact"]
    fn project(fact: Borrowed) -> Fields;
    #[link_name = "bootstrap.fact_key::materialize_fact"]
    fn materialize(view: Fields, output: Slot);
    #[link_name = "bootstrap.fact_key::fact_bound"]
    fn fact_bound(identity: Borrowed, scalar: Borrowed, value: u64, minimum: u32) -> Fields;
    #[link_name = "bootstrap.fact_key::inspect_fact_scalar"]
    pub(super) fn scalar(value: Borrowed) -> ScalarView;
}

impl From<&Fact> for Fields {
    fn from(fact: &Fact) -> Self {
        unsafe { project(ptr::from_ref(fact).cast()) }
    }
}

pub(super) unsafe fn key(view: Fields) -> Fact {
    let mut result = std::mem::MaybeUninit::<Fact>::uninit();
    unsafe {
        materialize(view, result.as_mut_ptr().cast());
        result.assume_init()
    }
}

type Lookup = unsafe extern "C" fn(Slot, &ValueIdentity) -> *const ValueIdentity;

unsafe extern "C" {
    #[link_name = "bootstrap.fact_key::rename_fact_key"]
    fn rename_key(source: &Fact, output: *mut Fact, context: Slot, lookup: Lookup);
    #[link_name = "bootstrap.fact_key::rename_index_domain"]
    fn rename_domain(source: &IndexDomain, output: *mut IndexDomain, context: Slot, lookup: Lookup) -> *const IndexDomain;
    #[link_name = "bootstrap.fact_key::visit_domain_identities"]
    fn visit_domain_identities(source: &IndexDomain, context: Borrowed,
        accept: unsafe extern "C" fn(Borrowed, &ValueIdentity) -> u32) -> u32;
}

struct IdentityMapping<'a, F> {
    map: &'a F,
    mapped: MaybeUninit<ValueIdentity>,
}

unsafe extern "C" fn mapped_identity<F: Fn(ValueIdentity) -> ValueIdentity>(
    context: Slot, source: &ValueIdentity,
) -> *const ValueIdentity {
    let mapping = unsafe { &mut *context.cast::<IdentityMapping<'_, F>>() };
    let result = (mapping.map)(*source);
    if result == *source {
        return ptr::null();
    }
    // B copies this value before it asks for the next identity.
    mapping.mapped.write(result)
}

pub(super) fn map_fact<F: Fn(ValueIdentity) -> ValueIdentity>(source: Fact, map: &F) -> Fact {
    let mut mapping = IdentityMapping { map, mapped: MaybeUninit::uninit() };
    let mut output = MaybeUninit::uninit();
    unsafe {
        rename_key(&source, output.as_mut_ptr(), ptr::from_mut(&mut mapping).cast(), mapped_identity::<F>);
        output.assume_init()
    }
}

pub(super) fn map_domain<F: Fn(ValueIdentity) -> ValueIdentity>(source: IndexDomain, map: &F) -> IndexDomain {
    let mut mapping = IdentityMapping { map, mapped: MaybeUninit::uninit() };
    let mut output = MaybeUninit::uninit();
    // The result borrows either the original record or this call's output.
    unsafe {
        *rename_domain(&source, output.as_mut_ptr(), ptr::from_mut(&mut mapping).cast(), mapped_identity::<F>)
    }
}

pub(super) fn any_domain_identity<F: Fn(&ValueIdentity) -> bool>(domain: &IndexDomain, test: &F) -> bool {
    unsafe extern "C" fn matches<F: Fn(&ValueIdentity) -> bool>(context: Borrowed, identity: &ValueIdentity) -> u32 {
        let test = unsafe { &*context.cast::<F>() };
        u32::from(test(identity))
    }
    unsafe { visit_domain_identities(domain, ptr::from_ref(test).cast(), matches::<F>) != 0 }
}

pub(super) use super::fact_key::order_identity as compare;

#[repr(C)]
pub(super) struct Host {
    pub(super) unsigned32: Borrowed,
    pub(super) compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
}
#[repr(C)]
pub(super) struct ScalarView {
    kind: u32,
    width: u32,
    mask: u64,
    bias: u64,
}
pub(super) unsafe extern "C" fn same_scalar(a: Borrowed, b: Borrowed) -> u32 {
    u32::from(unsafe { *a.cast::<Scalar>() == *b.cast::<Scalar>() })
}

pub(super) fn bound(id: &ValueIdentity, scalar: &Scalar, value: u64, minimum: bool) -> Fields {
    unsafe { fact_bound(ptr::from_ref(id).cast(), ptr::from_ref(scalar).cast(), value, u32::from(minimum)) }
}

#[derive(Default)]
#[repr(C)]
pub(super) struct OperandView {
    identity: Borrowed,
    bits: u64,
    scalar: Borrowed,
    is_constant: u32,
}
pub(super) fn operand(value: &Operand) -> OperandView {
    match value {
        Operand::Value(id) => OperandView {
            identity: ptr::from_ref(id).cast(),
            bits: 0,
            scalar: ptr::null(),
            is_constant: 0,
        },
        Operand::Constant(scalar, bits) => OperandView {
            identity: ptr::null(),
            bits: *bits,
            scalar: ptr::from_ref(scalar).cast(),
            is_constant: 1,
        },
    }
}
// The comparison subset of bootstrap.scalar_fold::BinaryOperation.
#[repr(u32)]
enum PredicateOperation {
    Equal = 10,
    NotEqual = 11,
    Less = 12,
    Greater = 13,
    LessEqual = 14,
    GreaterEqual = 15,
}
#[repr(C)]
pub(super) struct PredicateView {
    scalar: Borrowed,
    operation: PredicateOperation,
    left: OperandView,
    right: OperandView,
}
impl PredicateView {
    pub(super) unsafe fn key(self) -> ScalarPredicate {
        let operation = match self.operation {
            PredicateOperation::Equal => Comparison::Equal,
            PredicateOperation::NotEqual => Comparison::NotEqual,
            PredicateOperation::Less => Comparison::Less,
            PredicateOperation::Greater => Comparison::Greater,
            PredicateOperation::LessEqual => Comparison::LessEqual,
            PredicateOperation::GreaterEqual => Comparison::GreaterEqual,
        };
        let scalar = unsafe { *self.scalar.cast::<Scalar>() };
        ScalarPredicate::new(operation, scalar, unsafe { operand_key(self.left) }, unsafe { operand_key(self.right) })
    }
}
pub(super) unsafe extern "C" fn predicate(value: Borrowed) -> PredicateView {
    let value = unsafe { &*value.cast::<ScalarPredicate>() };
    let operation = match value.op {
        Comparison::Equal => PredicateOperation::Equal,
        Comparison::NotEqual => PredicateOperation::NotEqual,
        Comparison::Less => PredicateOperation::Less,
        Comparison::Greater => PredicateOperation::Greater,
        Comparison::LessEqual => PredicateOperation::LessEqual,
        Comparison::GreaterEqual => PredicateOperation::GreaterEqual,
    };
    PredicateView {
        scalar: ptr::from_ref(&value.scalar).cast(),
        operation,
        left: operand(&value.a),
        right: operand(&value.b),
    }
}

#[repr(C)]
pub(super) struct DomainView {
    kind: u32,
    identity: Borrowed,
    count: u32,
    distance: u32,
}
pub(super) unsafe extern "C" fn domain(value: Borrowed) -> DomainView {
    let mut view = DomainView {
        kind: 0,
        identity: ptr::null(),
        count: 0,
        distance: 0,
    };
    match unsafe { &*value.cast::<IndexDomain>() } {
        IndexDomain::Fixed(count) => {
            view.kind = 1;
            view.count = *count;
        }
        IndexDomain::Upper(id, distance) => {
            view.kind = 2;
            view.identity = ptr::from_ref(id).cast();
            view.distance = *distance;
        }
        IndexDomain::ApplicationData(id) => {
            view.kind = 3;
            view.identity = ptr::from_ref(id).cast();
        }
        IndexDomain::ApplicationLength(id) => {
            view.kind = 4;
            view.identity = ptr::from_ref(id).cast();
        }
        _ => {}
    }
    view
}

pub(super) unsafe fn operand_key(view: OperandView) -> Operand {
    if view.is_constant != 0 {
        Operand::Constant(unsafe { *view.scalar.cast::<Scalar>() }, view.bits)
    } else {
        Operand::Value(unsafe { *view.identity.cast::<ValueIdentity>() })
    }
}
#[derive(Default)]
#[repr(C)]
pub(super) struct ExpressionView {
    present: u32,
    operation: u32,
    scalar: Borrowed,
    left: OperandView,
    right: OperandView,
    definition: Borrowed,
}
pub(super) fn expression(value: &super::IntegerExpression) -> ExpressionView {
    use super::{IntegerExpression, IntegerOperation};
    let IntegerExpression::Binary(op, scalar, left, right) = value else {
        return ExpressionView {
            present: 1,
            operation: 10,
            scalar: ptr::from_ref(&Scalar::U32).cast(),
            definition: ptr::from_ref(value).cast(),
            ..Default::default()
        };
    };
    let operation = match op {
        IntegerOperation::Add => 0,
        IntegerOperation::Subtract => 1,
        IntegerOperation::Multiply => 2,
        IntegerOperation::Divide => 3,
        IntegerOperation::Remainder => 4,
        IntegerOperation::And => 5,
        IntegerOperation::Or => 6,
        IntegerOperation::Xor => 7,
        IntegerOperation::ShiftLeft => 8,
        IntegerOperation::ShiftRight => 9,
    };
    ExpressionView {
        present: 1,
        operation,
        scalar: ptr::from_ref(scalar).cast(),
        left: operand(left),
        right: operand(right),
        definition: ptr::from_ref(value).cast(),
    }
}
// Both value and comparison conditions borrow this same original domain field.
#[derive(Default)]
#[repr(C)]
pub(super) struct ConditionDomain {present:u32,common:u32,original:Borrowed}
impl From<&IndexDomain> for ConditionDomain {
    fn from(domain:&IndexDomain)->Self {
        Self{present:1,common:u32::from(matches!(domain,IndexDomain::CommonRange(..))),original:ptr::from_ref(domain).cast()}
    }
}

#[repr(C)]
struct ProofColumnSpan {
    records: Slot,
    width: usize,
}

impl ProofColumnSpan {
    fn borrow<T>(column: &mut Vec<T>) -> Self {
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
enum SparseProofColumn { Ranges, Nonzero, Domains }

#[repr(C)]
struct SparseProofColumns {
    owner: Slot,
    ranges: ProofColumnSpan,
    nonzero: ProofColumnSpan,
    domains: ProofColumnSpan,
    conditions: *mut ConditionSlots,
}

type GrowProofColumn = unsafe extern "C" fn(Slot, SparseProofColumn, usize) -> ProofColumnSpan;

struct ProofColumns<'a> {
    ranges: &'a mut Vec<ScalarRanges>,
    nonzero: &'a mut Vec<bool>,
    domains: &'a mut Vec<Domains>,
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
            ranges: ProofColumnSpan::borrow(self.ranges),
            nonzero: ProofColumnSpan::borrow(self.nonzero),
            domains: ProofColumnSpan::borrow(self.domains),
            conditions: self.conditions,
        }
    }
}

unsafe extern "C" fn grow_proof_column(context: Slot, column: SparseProofColumn, width: usize) -> ProofColumnSpan {
    let owner = unsafe { &mut *context.cast::<ProofColumns<'_>>() };
    match column {
        SparseProofColumn::Ranges => {
            owner.ranges.resize_with(width, ScalarRanges::default);
            ProofColumnSpan::borrow(owner.ranges)
        }
        SparseProofColumn::Nonzero => {
            owner.nonzero.resize(width, false);
            ProofColumnSpan::borrow(owner.nonzero)
        }
        SparseProofColumn::Domains => {
            owner.domains.resize_with(width, Domains::new);
            ProofColumnSpan::borrow(owner.domains)
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.branch_refinement::extend_numeric_proof_domains"]
    pub(super) fn extend_numeric_domains(output: &mut Domains, source: &Domains);
    #[link_name = "bootstrap.branch_refinement::bind_sparse_proof_domain"]
    fn bind_sparse_domain(columns: &mut SparseProofColumns, component: usize, domain: &IndexDomain, grow: GrowProofColumn);
    #[link_name = "bootstrap.branch_refinement::refine_sparse_proof_fact"]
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
    solution: Slot,
}

#[repr(C)]
struct BranchBindingHost {
    next: unsafe extern "C" fn(Slot) -> BranchBinding,
    scalar: unsafe extern "C" fn(*const Ty, usize) -> u32,
    solve: unsafe extern "C" fn(Slot, &Clause, &Facts) -> BranchSolution,
    publish: unsafe extern "C" fn(&mut Clause, &mut Facts),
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

unsafe extern "C" fn solve_branch(context: Slot, path: &Clause, environment: &Facts) -> BranchSolution {
    let slot = unsafe { &mut *context.cast::<Option<RequiredFacts>>() };
    *slot = path.required_in(environment);
    match slot.as_ref() {
        Some(solution) => BranchSolution { facts: &solution.facts, roots: &solution.roots },
        None => BranchSolution { facts: ptr::null(), roots: ptr::null() },
    }
}

unsafe extern "C" fn publish_branch(path: &mut Clause, facts: &mut Facts) {
    *path = Clause::both(path, &Clause::facts(std::mem::take(facts)));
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
    let mut solution: Option<RequiredFacts> = None;
    let input = BranchInputs { bindings: ptr::from_mut(&mut bindings).cast(), path, environment,
        solution: ptr::from_mut(&mut solution).cast() };
    let host = BranchBindingHost { next: next_branch_binding, scalar: branch_scalar,
        solve: solve_branch, publish: publish_branch, apply: apply_branch_binding };
    unsafe { b_refine_branch_bindings(input, host); }
}
