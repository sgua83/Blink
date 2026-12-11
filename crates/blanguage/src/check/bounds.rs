//! 范围属于实际参与比较的值；布尔值保存命题，分支只精化仍持有该值的绑定。
mod condition_graph;
pub(crate) use condition_graph::RequiredCache;
pub(super) use crate::compiled_facts::origins as origin_store;
use origin_store::{OriginList, OriginRows};
use crate::compiled_facts::conditions::ConditionSlots;
type EqualityRoots = OutputBindings;
mod output_bindings;
pub(super) use output_bindings::{Entries as OutputBindingEntries, OutputBindings};
use crate::compiled_facts::tree as facts;
pub(crate) use crate::compiled_facts::clear_tree as clear_ordered_tree;
pub(in crate::check) use crate::compiled_facts::domains::Domains;
use crate::compiled_facts::ranges::{ProofRanges, RangeStorage};
pub(super) use crate::compiled_facts::ranges::ScalarRanges;
use crate::compiled_facts::columns::{ProofColumn, ProofColumnElement, ProofDomains, ProofNonzero, ProofView};
unsafe impl ProofColumnElement for view::Borrow {}

impl ProofView for view::Borrow {
    fn has_compiled_sources(&self) -> bool { !self.sources.is_empty() }
}

pub(super) type ProofViews = ProofColumn<view::Borrow>;
pub(in crate::check) type ProofAddresses = ProofColumn<Option<address::Identity>>;
use super::*;
use crate::compiled_facts::{Fact, IndexSelection};
pub(super) use crate::compiled_facts::{IntegerExpression, IntegerOperation, Operand, Selector};
use crate::ir::scalar_ranges::{BitRange, RangeInput};

#[repr(C)]
struct OutputAliasInput<'a> { registers: *const Reg, width: usize, scalar_types: *const Scalar, proof: &'a Proof, bindings: &'a OutputBindings }
#[repr(u32)]
enum CallInputKind { Missing = 0, Proof = 1, Original = 2 }
#[repr(C)]
struct CallInputBinding { proof: *const std::ffi::c_void, kind: CallInputKind }
#[repr(C)]
struct CallLookupState { context: *mut std::ffi::c_void, lookup: unsafe extern "C" fn(*mut std::ffi::c_void, *const std::ffi::c_void) -> CallInputBinding }
#[repr(C)]
struct ProofScalarRows { records: *const Scalar, stride: usize }
impl ProofScalarRows {
    fn borrow(ty: &Ty) -> Self {
        Self { records: ty.components.as_ptr().cast::<u8>().wrapping_add(offset_of!((Scalar, u32), 0)).cast(), stride: size_of::<(Scalar, u32)>() }
    }
}
#[repr(C)]
struct BranchTarget {
    proof: *mut Proof,
    scalars: *const Scalar,
    scalar_stride: usize,
    registers: *const usize,
    width: usize,
    mode: u32,
    eligible: u32,
    position_register: usize,
    position_range: *mut (u32, u32),
}
unsafe extern "C" fn lookup_call_input<P: CallBindings>(context: *mut std::ffi::c_void, id: *const std::ffi::c_void) -> CallInputBinding {
    match unsafe { &*context.cast::<P>() }.input(unsafe { *id.cast::<ValueIdentity>() }) {
        Some(CallInput::Proof(proof)) => CallInputBinding { proof: ptr::from_ref(proof).cast(), kind: CallInputKind::Proof },
        Some(CallInput::Original) => CallInputBinding { proof: ptr::null(), kind: CallInputKind::Original },
        None => CallInputBinding { proof: ptr::null(), kind: CallInputKind::Missing },
    }
}
fn lookup_state<P: CallBindings>(bindings: &P) -> CallLookupState {
    CallLookupState { context: ptr::from_ref(bindings).cast_mut().cast(), lookup: lookup_call_input::<P> }
}
unsafe extern "C" {
    #[link_name = "bootstrap.proof_arithmetic::proof_math"]
    fn b_proof_math(op: u32, left: ValueProofSource, has_right: u32, right: ValueProofSource, output: *mut Proof);
    #[link_name = "bootstrap.proof_arithmetic::proof_unary"]
    fn b_proof_unary(op: u32, value: ValueProofSource, output: *mut Proof);
    #[link_name = "bootstrap.proof_arithmetic::proof_texture_sample"]
    fn b_proof_texture_sample(has_format: u32, format: u32, coordinate: ValueProofSource, lod: ValueProofSource, output: *mut Proof);
    #[link_name = "bootstrap.proof_arithmetic::proof_float_preserve_value"]
    fn b_proof_float_preserve_value(value: ValueProofSource, component: usize) -> bool;
    #[link_name = "bootstrap.proof_arithmetic::proof_float_preserve_result"]
    fn b_proof_float_preserve_result(proof: *const Proof, scalar: u32, component: usize) -> bool;
    #[link_name = "bootstrap.proof_arithmetic::proof_written_integer_bits"]
    fn b_proof_written_integer_bits(proof: *const Proof, component: usize, scalar: u32, mask: u64, kept: u64, ordered: u64, output: *mut Proof);
    #[link_name = "bootstrap.proof_arithmetic::proof_float_arithmetic"]
    fn b_proof_float_arithmetic(
        op_code: u32, scalar: u32, count: usize, left: ValueProofSource, right: ValueProofSource,
        below_ctx: *const std::ffi::c_void,
        below_fn: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void, *const std::ffi::c_void, *const std::ffi::c_void) -> bool,
        output: *mut Proof,
    );
    #[link_name = "bootstrap.proof_integer_ops::proof_same_component"]
    fn b_proof_same_component(left: ValueProofSource, left_index: usize, right: ValueProofSource, right_index: usize) -> bool;
    #[link_name = "bootstrap.proof_integer_ops::proof_integer_arithmetic"]
    fn b_proof_integer_arithmetic(op_code: u32, op_ptr: *const u8, op_len: usize, left: ValueProofSource, right: ValueProofSource, count: usize, origins_out: *mut u8, output: *mut Proof);
    #[link_name = "bootstrap.proof_integer_ops::proof_tile_sum"]
    fn b_proof_tile_sum(input: *const Proof, length_proof: *const Proof, scalar_fields: *const Scalar, scalar_stride: usize, width: usize, nonzero_ctx: *const std::ffi::c_void, nonzero_fn: unsafe extern "C" fn(*const std::ffi::c_void, usize, u32) -> TileNonzeroOption, output: *mut Proof);
    #[link_name = "bootstrap.proof_integer_ops::proof_numeric_intervals"]
    fn b_proof_numeric_intervals(scalar: u32, pairs: *const BitRange, count: usize, output: *mut std::ffi::c_void) -> u32;
    #[link_name = "bootstrap.proof_arithmetic::proof_observe_integer_binary_op"]
    fn b_proof_observe_integer_binary_op(op_ptr: *const u8, op_len: usize, left: ValueProofSource, right: ValueProofSource, result: ValueProofSource, result_proof: *mut Proof, facts_out: *mut Facts);
    #[link_name = "bootstrap.proof_value_ops::proof_is_nonzero"]
    fn b_proof_is_nonzero(value: ValueProofSource, is_numeric_or_cfn: u32) -> bool;
    #[link_name = "bootstrap.proof_value_ops::proof_nonzero_bytes"]
    fn b_proof_nonzero_bytes(value: ValueProofSource, offsets: *const u32, offset: u32, size: u32, path: *const std::ffi::c_void, query: unsafe extern "C" fn(&Clause) -> u32) -> bool;
    #[link_name = "bootstrap.proof_value_ops::proof_retain_payload_nonzero"]
    fn b_proof_retain_payload_nonzero(target: ValueProofSource, target_offsets: *const u32, payload: ValueProofSource, payload_offsets: *const u32, offset: u32);
    #[link_name = "bootstrap.proof_value_ops::proof_unsigned_bounds"]
    fn b_proof_unsigned_bounds(proof: *const Proof, component: usize, out_min: *mut u32, out_max: *mut u32);
    #[link_name = "bootstrap.proof_value_ops::proof_value_u32_bound"]
    fn b_proof_value_u32_bound(value: ValueProofSource, is_u32: u32, upper: u32) -> u32;
    #[link_name = "bootstrap.proof_value_ops::proof_merge_missing_origins"]
    fn b_proof_merge_missing_origins(dest_proof: *mut Proof, src_proof: *const Proof, width: usize);
    #[link_name = "bootstrap.proof_value_ops::proof_bound_value"]
    fn b_proof_bound_value(target: ValueProofSource, env_sources: *const ValueProofSource, env_count: usize, has_global: u32, global_proof: *const Proof, global_reg: usize);
    #[link_name = "bootstrap.proof_value_ops::proof_integer_below_ranges"]
    fn b_proof_integer_below_ranges(roots: *const EqualityRoots, source_id: *const ValueIdentity, scalar: u32, env_sources: *const ValueProofSource, env_count: usize, out_ranges: *mut std::ffi::c_void) -> bool;
    #[link_name = "bootstrap.proof_value_ops::proof_element_operand"]
    fn b_proof_element_operand(is_constant: u32, id: *const ValueIdentity, bits: u64, lower: u32, upper: u32, output: *mut Proof);
    #[link_name = "bootstrap.proof_value_ops::proof_common_tile_published"]
    fn b_proof_common_tile_published(value: ValueProofSource, comp_indices: *const usize, count: usize, host: prefix::ElementProjectionHost, output: *mut Proof);
    #[link_name = "bootstrap.proof_value_ops::proof_unsigned_interval"]
    fn b_proof_unsigned_interval(minimum: u32, maximum: u32, output: *mut Proof);
    #[link_name = "bootstrap.proof_value_ops::proof_unsigned_shifted"]
    fn b_proof_unsigned_shifted(proof: *const Proof, lower: IntegerWide, upper: IntegerWide, output: *mut Proof);
    #[link_name = "bootstrap.proof_value_ops::proof_unsigned_reflected"]
    fn b_proof_unsigned_reflected(proof: *const Proof, amount: u32, output: *mut Proof);
    #[link_name = "bootstrap.proof_value_ops::proof_value_component_ranges"]
    fn b_proof_value_component_ranges(value: ValueProofSource, component: usize, check_zero: bool, output: *mut std::ffi::c_void) -> bool;
    #[link_name = "bootstrap.proof_value_ops::proof_value_component_observation"]
    fn b_proof_value_component_observation(value: ValueProofSource, component: usize, output: *mut std::ffi::c_void, append: unsafe extern "C" fn(*mut std::ffi::c_void, BitRange));
    #[link_name = "bootstrap.proof_value_ops::proof_known_component"]
    fn b_proof_known_component(proof: *const Proof, scalar: u32, component: usize, possible: unsafe extern "C" fn(*const std::ffi::c_void, u32) -> bool) -> KnownProofValue;
    #[link_name = "bootstrap.proof_value_ops::proof_known_boolean"]
    fn b_proof_known_boolean(condition: *const std::ffi::c_void, possible: unsafe extern "C" fn(*const std::ffi::c_void, u32) -> bool) -> KnownProofValue;
    #[link_name = "bootstrap.proof_value_ops::proof_merge_inherited_slot"]
    fn b_proof_merge_inherited_slot(exact: *mut Proof, output: *const Proof, component: usize);
    #[link_name = "bootstrap.proof_value_ops::proof_resource_length_lower"]
    fn b_proof_resource_length_lower(target: &IndexDomain, initial: u32, sources: *const ValueProofSource, source_count: usize) -> u32;
    #[link_name = "bootstrap.proof_value_ops::proof_resource_length_upper"]
    fn b_proof_resource_length_upper(target: &IndexDomain, initial: u32, sources: *const ValueProofSource, source_count: usize, scope_facts: *const Facts, scope_roots: *const EqualityRoots) -> u32;
    #[link_name = "bootstrap.proof_value_ops::proof_known_index_single"]
    fn b_proof_known_index_single(value: ValueProofSource, component: usize, target: &IndexDomain, limit: u32, has_upper: u32, upper: Bits, length_value: ValueProofSource) -> u32;
    #[link_name = "bootstrap.proof_value_ops::proof_index_in_fast"]
    fn b_proof_index_in_fast(value: ValueProofSource, target: &IndexDomain, minimum: u32, selected_length: *const Proof, sources: *const ValueProofSource, source_count: usize, same_ctx: *const std::ffi::c_void, same_length: unsafe extern "C" fn(*const std::ffi::c_void, usize, usize) -> u32, out_limit: *mut u32) -> u32;
    #[link_name = "bootstrap.proof_value_ops::proof_index_in_scoped"]
    fn b_proof_index_in_scoped(path: *mut std::ffi::c_void, environment: *mut Facts, identity: &ValueIdentity, target: &IndexDomain, limit: u32, value_proof: &Proof, selected_length: *const Proof, sources: *const ValueProofSource, source_count: usize) -> u32;
    #[link_name = "bootstrap.aggregate_positions::aggregate_index_clause"]
    fn b_aggregate_index_clause(index: ownership::PositionIndex, element: usize) -> NonNull<std::ffi::c_void>;
    #[link_name = "bootstrap.aggregate_proof::collect_owned_choices"]
    fn b_collect_owned_choices(targets: *const Position, target_count: usize, owner: *const Position, owner_count: usize, positions: ownership::PositionView, equal: unsafe extern "C" fn(*mut std::ffi::c_void, *mut std::ffi::c_void) -> u32) -> *mut std::ffi::c_void;
    #[link_name = "bootstrap.aggregate_proof::drop_owned_choices"]
    fn b_drop_owned_choices(choices: *mut std::ffi::c_void);
    #[link_name = "bootstrap.aggregate_proof::fill_owned_choice_origins"]
    fn b_fill_owned_choice_origins(origins: &mut OriginRows, width: usize, choices: *mut std::ffi::c_void, base_register: usize, out_components: *mut usize) -> usize;
    #[link_name = "bootstrap.aggregate_proof::select_aggregate_facts"]
    fn b_select_aggregate_facts(path: *mut std::ffi::c_void, environment: &Facts, cache: *mut std::ffi::c_void, source: ValueProofSource, element: ValueProofSource, choices: *mut std::ffi::c_void, fixed_count: usize, fixed_index: ownership::PositionIndex, registers: *const Reg, register_count: usize, field_host: ProofFieldHost, join_extra: unsafe extern "C" fn(&mut Proof, &Proof, usize), capture_env: unsafe extern "C" fn(*const std::ffi::c_void) -> *mut std::ffi::c_void, out_proof: *mut Proof) -> NonNull<std::ffi::c_void>;
    #[link_name = "bootstrap.proof_domain_join::proof_join_numeric"]
    fn b_proof_join_numeric(left: &mut Proof, right: &Proof, width: usize);
    #[link_name = "bootstrap.proof_domain_join::proof_retain_loop_bounds"]
    fn b_proof_retain_loop_bounds(proof: &mut Proof, entry: &Proof, component: usize, lower: u32, upper: u32);
    #[link_name = "bootstrap.proof_combination::proof_read_condition"]
    fn b_proof_read_condition(proof: &Proof, component: usize) -> Condition;
    #[link_name = "bootstrap.proof_combination::proof_select_condition"]
    fn b_proof_select_condition(branch: &Condition, yes: &Condition, no: &Condition) -> Condition;
    #[link_name = "bootstrap.proof_combination::proof_common_condition_terms"]
    fn b_proof_common_condition_terms(terms: *const Condition, count: usize, output: *mut Condition) -> u32;
    #[link_name = "bootstrap.proof_combination::proof_bind_path"]
    fn b_proof_bind_path(source: ValueProofSource, path: *const std::ffi::c_void, backing: *const std::ffi::c_void, capture: unsafe extern "C" fn(*const std::ffi::c_void) -> *mut std::ffi::c_void);
    #[link_name = "bootstrap.proof_combination::proof_bind_common_value"]
    fn b_proof_bind_common_value(left: ValueProofSource, right: ValueProofSource, outputs: *const Reg);
    #[link_name = "bootstrap.proof_combination::proof_join_conditions"]
    fn b_proof_join_conditions(output_slots: &mut ConditionSlots, left: &Proof, right: &Proof, width: usize, branch: *const Condition, model_scalars: *const Scalar, model_width: usize, model_stride: usize);
    #[link_name = "bootstrap.proof_sources::proof_project_facts"]
    fn b_proof_project_facts(facts: &mut Facts, source: ValueProofSource, first: usize, count: usize, primary: *const ValueIdentity, mode: u32, numeric_only: u32);
    #[link_name = "bootstrap.output_proof_aliases::output_aliases"]
    fn b_output_aliases(input: OutputAliasInput<'_>) -> NonNull<std::ffi::c_void>;
    #[link_name = "bootstrap.length_proof::equal_length_proof_records"]
    fn b_equal_length_proof_records(left: &Proof, right: &Proof, context: *mut std::ffi::c_void, required: unsafe extern "C" fn(*mut std::ffi::c_void) -> LengthProofPath) -> bool;
    #[link_name = "bootstrap.call_domain::bind_call_operand"]
    fn b_bind_call_operand(operand: &Operand, out: *mut Operand, state: CallLookupState) -> u32;
    #[link_name = "bootstrap.call_domain::bind_call_selector"]
    fn b_bind_call_selector(selector: &Selector, out: *mut Selector, state: CallLookupState) -> u32;
    #[link_name = "bootstrap.sparse_proof_columns::extend_numeric_proof_domains"]
    fn b_extend_numeric_proof_domains(destination: &mut Domains, source: &Domains);
    #[link_name = "bootstrap.sparse_proof_columns::bind_sparse_proof_domain"]
    fn b_bind_sparse_proof_domain(proof: &mut Proof, component: usize, domain: &IndexDomain);
    #[link_name = "bootstrap.sparse_proof_columns::refine_sparse_proof_fact"]
    fn b_refine_sparse_proof_fact(proof: &mut Proof, component: usize, scalar: u32, fact: crate::compiled_facts::fact_projections::Fields);
    #[link_name = "bootstrap.prefix_facts::apply_scope_proof"]
    fn b_apply_scope_proof(scalars: ProofScalarRows, width: usize, facts: &Facts, proof: &mut Proof);
    #[link_name = "bootstrap.branch_refinement::refine_branch_targets"]
    fn b_refine_branch_targets(path: &mut Clause, environment: &Facts, cache: *mut std::ffi::c_void, targets: *const BranchTarget, target_count: usize);
    #[link_name = "bootstrap.call_proof::project_call_clauses"]
    fn b_project_call_clauses(
        scope: *mut std::ffi::c_void, roots: *const &Clause, root_count: usize, shared: u32,
        state: CallLookupState, cache: *mut std::ffi::c_void, numeric_mode: u32, numeric_other: *const Clause,
        precomputed_mode: u32, precomputed_facts: *const Facts, out_clauses: *mut NonNull<StoredClause>,
    );
    #[link_name = "bootstrap.call_proof::project_call_proof"]
    fn b_project_call_proof(source: &Proof, components: *const usize, component_count: usize, output: *mut Proof, state: CallLookupState, cache: *mut std::ffi::c_void);
    #[link_name = "bootstrap.call_proof::project_proof_addresses"]
    fn b_project_proof_addresses(
        source: &Proof, output_addresses: &mut ProofAddresses, priority: u32, state: CallLookupState,
        host: ProofFieldHost, map_ctx: *mut std::ffi::c_void,
        has_addr: unsafe extern "C" fn(*const Option<address::Identity>) -> u32,
        map_addr: unsafe extern "C" fn(*mut std::ffi::c_void, *const Option<address::Identity>, *mut Option<address::Identity>),
    );
    #[link_name = "bootstrap.condition_relation_expression::relation_selector"]
    fn b_relation_selector(facts: &Facts, roots: &EqualityRoots, operand: &Operand, identity: &ValueIdentity, normalize: bool, out: *mut Selector) -> u32;
    #[link_name = "bootstrap.condition_relation_expression::relation_selector_prefix"]
    fn b_relation_selector_prefix(facts: &Facts, roots: &EqualityRoots, selector: &Selector, out: *mut Selector) -> u32;
    #[link_name = "bootstrap.condition_relation_expression::relation_selector_equality"]
    fn b_relation_selector_equality(facts: &Facts, roots: &EqualityRoots, left: &Selector, right: &Selector) -> u32;
    #[link_name = "bootstrap.condition_relation_expression::tile_nonzero_bound"]
    fn b_tile_nonzero_bound(facts: &Facts, roots: &EqualityRoots, index: &ValueIdentity, width: u32, maximum: u32, out: *mut u32) -> u32;
    #[link_name = "bootstrap.condition_relation_source::relation_source_plan"]
    fn b_relation_source_plan(facts: &Facts, roots: &EqualityRoots, scalar: &Scalar, left: &ValueIdentity, right: &ValueIdentity, out_source: *mut ValueIdentity) -> u32;
    #[link_name = "bootstrap.condition_relation_source::relation_source_below"]
    fn b_relation_source_below(facts: &Facts, roots: &EqualityRoots, scalar: &Scalar, left: &ValueIdentity, right: &ValueIdentity, intervals: RangeInput) -> u32;
}
#[repr(C)]
struct LengthProofPath { facts: *const Facts, roots: *const OutputBindings }
pub(in crate::check) type IntegerWide = [u64; 2];
use crate::compiled_facts::conditions as codec;
pub(super) use codec::{Clause, Condition, RelationPath, SharedCondition};
use codec::{ClauseIdentity, ClauseNode, StoredClause};
pub(super) use crate::compiled_facts::contract::Normalizer;
use std::{borrow::Cow, mem::{ManuallyDrop, MaybeUninit, offset_of, size_of}, ptr::{self, NonNull}};

pub(crate) fn required_scope() -> impl Drop {
    condition_graph::required_scope()
}

pub(super) fn for_cursor(begin: &Value, limit: &Value, seeks: bool) -> Proof {
    let minimum = if seeks { 0 } else { begin.minimum() };
    Proof::unsigned(minimum, limit.maximum().saturating_sub(1))
        .with_domains(indices_below(&limit.proof.domains(0), true))
}

impl Selector {
    pub(super) fn identity(self) -> Option<ValueIdentity> {
        match self {
            Self::Direct(Operand::Constant(..)) | Self::Prefix(Operand::Constant(..)) => None,
            Self::Direct(Operand::Value(id)) | Self::Prefix(Operand::Value(id)) | Self::Affine { base: id, .. } => Some(id),
        }
    }

    pub(super) fn operand(self) -> Option<Operand> {
        match self {
            Self::Direct(operand) => Some(operand),
            Self::Affine { .. } | Self::Prefix(_) => None,
        }
    }

    pub(super) fn map(self, name: impl Fn(ValueIdentity) -> Option<ValueIdentity>) -> Option<Self> {
        match self {
            Self::Direct(operand) => operand.map(name).map(Self::Direct),
            Self::Prefix(length) => length.map(name).map(Self::Prefix),
            Self::Affine { base, scale, offset } => Some(Self::Affine { base: name(base)?, scale, offset }),
        }
    }

    pub(super) fn at_call(self, bindings: &impl CallBindings) -> Option<Self> {
        let mut out = MaybeUninit::<Self>::uninit();
        (unsafe { b_bind_call_selector(&self, out.as_mut_ptr(), lookup_state(bindings)) } != 0)
            .then(|| unsafe { out.assume_init() })
    }

    pub(super) fn equality(self, other: Self, path: &Clause) -> Option<bool> {
        if let (Some(a), Some(b)) = (self.operand(), other.operand()) {
            return Condition::index_equal(a, b).truth_in(path);
        }
        self.affine_equality(other, &path.required_in(&Facts::new())?)
    }

    fn affine_equality(self, other: Self, required: &RequiredFacts) -> Option<bool> {
        match unsafe { b_relation_selector_equality(&required.facts, &required.roots, &self, &other) } {
            1 => Some(false),
            2 => Some(true),
            _ => None,
        }
    }

    pub(super) fn overlaps(self, other: Self, path: &Clause) -> bool {
        let Some(required) = path.required_in(&Facts::new()) else { return false; };
        if let (Some(a), Some(b)) = (self.operand(), other.operand()) {
            return Condition::index_equal(a, b).assume(path, true).possible_in(&required.facts);
        }
        self.affine_equality(other, &required) != Some(false)
    }
}

impl Operand {
    pub(super) fn of(value: &Value, component: usize) -> Self {
        match &value.constant {
            Some(bits) => Self::Constant(value.ty.components[component].0, bits[component]),
            None => Self::Value(value.component_identity(component)),
        }
    }
    pub(super) fn map(self, identity: impl Fn(ValueIdentity) -> Option<ValueIdentity>) -> Option<Self> {
        Some(match self {
            Self::Value(value) => Self::Value(identity(value)?),
            constant => constant,
        })
    }
    pub(super) fn at_call(self, bindings: &impl CallBindings) -> Option<Self> {
        let mut out = MaybeUninit::<Self>::uninit();
        (unsafe { b_bind_call_operand(&self, out.as_mut_ptr(), lookup_state(bindings)) } != 0)
            .then(|| unsafe { out.assume_init() })
    }
}
impl IntegerExpression {
    pub(super) fn selection(index: Selector) -> Self {
        Self::Selection(IndexSelection(index))
    }

    fn scalar(self) -> Scalar {
        match self {
            Self::Binary(_, scalar, ..) => scalar,
            Self::Selection(_) => Scalar::U32,
        }
    }
    pub(super) fn selector(self) -> Option<Selector> {
        match self {
            Self::Selection(index) => Some(index.0),
            Self::Binary(..) => None,
        }
    }
}



use facts::Facts;

#[derive(Default)]
pub(super) struct TaskControlFacts(Option<Facts>);

impl TaskControlFacts {
    pub(super) fn required(&mut self, clause: &Clause) -> *const std::ffi::c_void {
        self.0 = clause.required();
        self.0.as_ref().map_or(std::ptr::null(), |facts| std::ptr::from_ref(facts).cast())
    }
}

#[repr(C)]
struct CleanupError {
    present: u32,
    slot: usize,
    reg: Reg,
}

#[repr(C)]
struct CleanupFactsHost {
    ir: ir::dataflow::Host,
    error: unsafe extern "C" fn(*const ir::Call) -> CleanupError,
    zero: unsafe extern "C" fn(*mut Facts, Reg),
}

unsafe extern "C" {
    #[link_name = "bootstrap.ir_failure::cleanup_success_facts"]
    fn cleanup_success_facts(code: ir::dataflow::Span, slot: usize, facts: *mut Facts, host: CleanupFactsHost);
}

unsafe extern "C" fn cleanup_error(call: *const ir::Call) -> CleanupError {
    let call = unsafe { &*call };
    match (&call.failure, call.error) {
        (Some(FailureContinuation::Cleanup(slot)), Some(reg)) => CleanupError { present: 1, slot: *slot, reg },
        _ => CleanupError { present: 0, slot: 0, reg: 0 },
    }
}

unsafe extern "C" fn cleanup_zero(facts: *mut Facts, reg: Reg) {
    unsafe { &mut *facts }.insert(Fact::Zero(ValueIdentity::Register(reg)));
}


#[repr(C)]
struct RequiredFacts {
    facts: Facts,
    roots: EqualityRoots,
}
const FULL_INTERVALS: &[BitRange] = &[BitRange { lower: 0, upper: Bits::MAX }];

#[derive(Clone, Copy)]
pub(super) enum CallInput<'a> {
    Proof(&'a Proof),
    Original,
}

pub(super) trait CallBindings {
    fn input(&self, id: ValueIdentity) -> Option<CallInput<'_>>;
}

impl<P: std::borrow::Borrow<Proof>> CallBindings for BTreeMap<ValueIdentity, P> {
    fn input(&self, id: ValueIdentity) -> Option<CallInput<'_>> {
        self.get(&id).map(|proof| CallInput::Proof(proof.borrow()))
    }
}

struct Substitution<'lookup, 'proof: 'lookup>(&'lookup dyn Fn(ValueIdentity) -> Option<&'proof Proof>);

impl CallBindings for Substitution<'_, '_> {
    fn input(&self, id: ValueIdentity) -> Option<CallInput<'_>> {
        Some((self.0)(id).map_or(CallInput::Original, CallInput::Proof))
    }
}

impl Place {
    fn branch_position(&mut self) -> Option<(Reg, &mut (u32, u32))> {
        match self {
            Self::ApplicationElement { index, index_range, .. } => Some((*index, index_range)),
            Self::Indexed { base, .. } => base.branch_position(),
            _ => None,
        }
    }
}
pub(super) fn range_scalar(ty: &Ty, source: &Source, span: Span) -> Result<Scalar> {
    if !ty.is_numeric() || ty.components.is_empty() || ty.components[0].0 == Scalar::Bool
        || ty.components.iter().any(|(scalar, _)| *scalar != ty.components[0].0)
    {
        return source.fail(span, "B225", "range选择同类型数值标量或向量分量");
    }
    Ok(ty.components[0].0)
}
pub(super) fn numeric_intervals(scalar: Scalar, intervals: impl IntoIterator<Item = (Bits, Bits)>, source: &Source, span: Span) -> Result<Vec<(Bits, Bits)>> {
    let pairs: Vec<BitRange> = intervals.into_iter().map(|(lower, upper)| BitRange { lower, upper }).collect();
    let mut out = RangeStorage::empty();
    match unsafe { b_proof_numeric_intervals(scalar as u32, pairs.as_ptr(), pairs.len(), out.slot()) } {
        1 => source.fail(span, "B225", "range浮点端点不能是NaN"),
        2 => source.fail(span, "B225", "range闭区间下端点不能大于上端点"),
        _ => Ok(out.to_pairs()),
    }
}

#[repr(C)]
struct TileNonzeroOption { present: u32, value: u32 }
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
#[allow(dead_code)]
enum KnownProofSource { Unknown, BooleanCondition, SingletonRange, ZeroCondition }
#[repr(C)]
struct KnownProofValue { bits: Bits, source: KnownProofSource }
impl KnownProofValue {
    fn bits(self) -> Option<Bits> { (self.source != KnownProofSource::Unknown).then_some(self.bits) }
}
unsafe extern "C" fn condition_possible_cb(condition: *const std::ffi::c_void, side: u32) -> bool {
    unsafe { &*condition.cast::<Condition>() }.cases[side as usize].possible()
}
unsafe extern "C" fn observation_pair_cb(output: *mut std::ffi::c_void, range: BitRange) {
    unsafe { &mut *output.cast::<Vec<(Bits, Bits)>>() }.push(range.into());
}
pub(crate) type Proof = crate::compiled_facts::columns::ProofRecord<view::Borrow, Option<address::Identity>>;

pub(super) use crate::compiled_facts::columns::ProofFieldHost;

pub(super) const PROOF_FIELD_HOST: ProofFieldHost =
    ProofFieldHost::of::<view::Borrow, Option<address::Identity>>();

struct ElementTargetInput<F> {
    resolve: F,
    current: Proof,
}

unsafe extern "C" fn resolve_element_target<F: Fn(usize) -> Proof>(context: *mut std::ffi::c_void, binding: usize) -> *const Proof {
    let input = unsafe { &mut *context.cast::<ElementTargetInput<F>>() };
    input.current = (input.resolve)(binding);
    &input.current
}

impl Proof {
    // Stage facts carry shared ranges and domain guarantees into the next consumer.
    pub(super) fn element_facts<F: Fn(usize) -> Self>(&self, target: F) -> Self {
        self.project_element_facts(None, target)
    }

    pub(super) fn selected_element_facts<F: Fn(usize) -> Self>(
        &self, components: &[usize], width: usize, target: F,
    ) -> Self {
        self.project_element_facts(Some((components, width)), target)
    }

    fn project_element_facts<F: Fn(usize) -> Self>(
        &self, selection: Option<(&[usize], usize)>, target: F,
    ) -> Self {
        let mut facts = Self::default();
        let mut input = ElementTargetInput { resolve: target, current: Self::default() };
        let (components, count, width) =
            selection.map_or((std::ptr::null(), 0, 0), |(fields, width)| (fields.as_ptr(), fields.len(), width));
        unsafe {
            prefix::project_element_facts(&mut facts, self, components, count, width,
                prefix::ElementProjectionHost {
                    context: std::ptr::from_mut(&mut input).cast(),
                    target: resolve_element_target::<F>,
                });
        }
        facts
    }

    fn published_tile_proof<F: Fn(usize) -> Self>(value: &Value, indices: &[usize], target: F) -> Self {
        let mut input = ElementTargetInput { resolve: target, current: Self::default() };
        let mut out = MaybeUninit::<Self>::uninit();
        unsafe {
            b_proof_common_tile_published(
                ValueProofSource::borrow(value), indices.as_ptr(), indices.len(),
                prefix::ElementProjectionHost { context: ptr::from_mut(&mut input).cast(), target: resolve_element_target::<F> },
                out.as_mut_ptr(),
            );
            out.assume_init()
        }
    }

    fn interval_source(&self, component: usize) -> &[BitRange] {
        self.ranges.get(component)
            .map_or(FULL_INTERVALS, |ranges| ranges.0.as_slice())
    }

    pub(super) fn element_view(&self, component: usize) -> prefix::ElementProofView {
        unsafe { prefix::proof_record_element(self, component, &FULL_INTERVALS[0]) }
    }

    pub(super) fn element_ranges(&self, binding: usize, ty: &Ty) -> Vec<ElementRange> {
        prefix::element_ranges(self, binding, ty)
    }

    pub(super) fn element_guarantees(&self, binding: usize, ty: &Ty) -> Vec<ElementFact> {
        let mut facts = Vec::new();
        prefix::append_element_contracts(self, binding, ty, true, None, &mut facts);
        facts
    }

    pub(super) fn constrain_range(&mut self, component: usize, intervals: &[(Bits, Bits)]) {
        prefix::constrain_element_range(self, component, intervals);
    }

    pub(super) fn holds_range(&self, component: usize, scalar: Scalar, intervals: &[(Bits, Bits)], required_bits: (Bits, Bits)) -> bool {
        prefix::element_range_covers(self, component, scalar, intervals, required_bits)
    }

    pub(super) fn assign_elements(&mut self, components: &[usize], width: usize, fresh: &Self) {
        unsafe { prefix::assign_proof_fields(self, fresh, components.as_ptr(), components.len(), width) };
    }
    pub(super) fn constrain_common_ranges(&mut self, other: &Self, width: usize) {
        unsafe { prefix::conjoin_proof_fields(self, other, width) };
    }

    pub(super) fn assume_same_length(&mut self, other: &Self) {
        unsafe { prefix::share_proof_length(self, other) };
    }
    pub(super) fn borrow_state(&self)->Self {Self{views:self.views.clone(),..Self::default()}}
    pub(super) fn numeric_facts(&self) -> Self {
        let mut result = Self::default();
        unsafe { prefix::copy_numeric_proof_fields(&mut result, self) };
        result
    }
    pub(super) fn typed_view_borrow(&self,ty:&Ty)->view::Borrow {view_contracts::components(ty).into_iter().filter_map(|component|self.views.get(component)).fold(view::Borrow::default(),|mut all,value|{all.union(value);all})}
    pub(super) fn select_view_borrows(&mut self,values:&[(Condition,Self)]){
        let width=values.iter().map(|(_,proof)|proof.views.len()).max().unwrap_or(0);
        self.views=(0..width).map(|component|{let mut value=view::Borrow::default();for(when,proof)in values{if let Some(borrow)=proof.views.get(component).filter(|borrow|!borrow.empty()){value.union(&borrow.restricted(&when.assume(&Clause::default(),true)));}}value}).collect();
    }
    pub(super) fn retain_view_borrows(&mut self,ty:&Ty) {let selected=view_contracts::components(ty);for(component,borrow)in self.views.iter_mut().enumerate(){if !selected.contains(&component){*borrow=view::Borrow::default();}}}
    pub(super) fn view_borrow_ref(&self, component: usize) -> Option<&view::Borrow> {
        self.views.get(component)
    }
    pub(super) fn take_view_borrow(&mut self, component: usize) -> view::Borrow {
        self.views.get_mut(component).map(std::mem::take).unwrap_or_default()
    }
    pub(super) fn view_borrow(&self,component:usize)->view::Borrow {self.view_borrow_ref(component).cloned().unwrap_or_default()}
    pub(super) fn borrowed_view(&self)->view::Borrow {self.views.iter().fold(view::Borrow::default(),|mut all,value|{all.union(value);all})}
    pub(super) fn borrowed_views(&self)->BTreeSet<view::Source> {self.borrowed_view().sources.entries().filter_map(|(source,when)|when.possible().then_some(source.clone())).collect()}
    pub(super) fn with_external_borrows(self, ty: &Ty) -> Self {
        self.with_address_borrows(ty, |_| view::Source::External)
    }
    pub(super) fn with_constant_address_borrows(self, ty: &Ty, bits: &[Bits]) -> Self {
        self.with_address_borrows(ty, |component| {
            if bits[component] == 0 { view::Source::Inactive } else { view::Source::External }
        })
    }
    fn with_address_borrows(mut self, ty: &Ty, source: impl Fn(usize) -> view::Source) -> Self {
        for (offset, field) in ty.borrow_fields() {
            if field.is_address() {
                let component = ty.components.iter().position(|(_, at)| *at == offset).unwrap();
                self.mark_address_borrow(component, source(component));
            }
        }
        self
    }
    pub(super) fn mark_external_borrow(&mut self, component: usize) {
        self.mark_address_borrow(component, view::Source::External);
    }
    fn mark_address_borrow(&mut self, component: usize, source: view::Source) {
        self.views.resize_empty(self.views.len().max(component + 1));
        self.views[component].sources.union_when(source, &Clause::default());
    }
    pub(super) fn set_view_borrow(&mut self,component:usize,borrow:view::Borrow) {
        self.views.resize_empty(self.views.len().max(component+1));self.views[component]=borrow;
    }
    pub(super) fn view_parameters(mut self, ty: &Ty, indices:&[Option<Operand>], identity: impl Fn(usize) -> ValueIdentity) -> Self {
        for at in view_contracts::components(ty) {
            self.set_view_borrow(at,view::Borrow::source(view::Source::Parameter(identity(at),indices.iter().map(|index| index.map(Selector::Direct)).collect())));
        }
        self
    }
    pub(super) fn width(&self) -> usize {
        self.origins.len()
    }
    pub(super) fn output_bindings(
        &self,
        registers: &[Reg],
        entry: usize,
        bindings: &mut OutputBindings,
    ) {
        bindings.bind_origins(&self.origins, registers, entry);
    }
    pub(super) fn output_aliases(
        &self,
        registers: &[Reg],
        types: &[Scalar],
        bindings: &OutputBindings,
    ) -> Clause {
        unsafe { Clause::from_raw(b_output_aliases(OutputAliasInput { registers: registers.as_ptr(), width: registers.len(), scalar_types: types.as_ptr(), proof: self, bindings })) }
    }
    pub(super) fn output_bound(&self, bindings: &OutputBindings) -> Self {
        condition_graph::bind_output_proof(self, None, bindings)
    }

    pub(super) fn capture_output(value: &Value, bindings: &OutputBindings) -> Self {
        condition_graph::bind_output_proof(&value.proof, Some(value), bindings)
    }

    pub(super) fn bound_return(
        value: &Value,
        registers: Option<&[Reg]>,
        bindings: &OutputBindings,
        aliases: &Clause,
    ) -> Self {
        let mut proof = Self::capture_output(value, bindings);
        if let Some(registers) = registers {
            proof.origins.bind_registers(registers, registers.len(), origin_store::RegisterOriginOrder::Preserve);
        }
        proof.under_path(&value.ty, aliases);
        proof
    }
    // 函数体的寄存器身份只在该编译单元内有效；调用边界只翻译实际参数关系。
    pub(super) fn scalar_identities(&self) -> BTreeSet<ValueIdentity> {
        let identities = std::cell::RefCell::new(BTreeSet::new());
        self.any_scalar_identity(&|identity| {
            identities.borrow_mut().insert(*identity);
            false
        });
        identities.into_inner()
    }

    pub(super) fn any_scalar_identity(&self, test: &impl Fn(&ValueIdentity) -> bool) -> bool {
        self.origins.iter().flatten().any(test)
            || self.domains.iter().flatten().any(|domain| crate::compiled_facts::fact_projections::any_domain_identity(domain, test))
            || Clause::any_scalar_identity(self.conditions.iter().flatten().flat_map(|condition| &condition.cases), test)
            || self.addresses.iter().flatten().any(|address| match address {
                address::Identity::Value(values) => values.iter().any(test),
                _ => false,
            })
    }

    fn project_addresses<P: CallBindings, F: FnMut(&address::Identity) -> address::Identity>(
        &self, bindings: &P, priority: u32, mut transform: F,
    ) -> ProofAddresses {
        unsafe extern "C" fn has_addr(slot: *const Option<address::Identity>) -> u32 {
            u32::from(unsafe { &*slot }.is_some())
        }
        unsafe extern "C" fn map_addr<F: FnMut(&address::Identity) -> address::Identity>(
            ctx: *mut std::ffi::c_void, src: *const Option<address::Identity>, dst: *mut Option<address::Identity>,
        ) {
            unsafe { *dst = Some((&mut *ctx.cast::<F>())((&*src).as_ref().unwrap())); }
        }
        let mut output = ProofAddresses::default();
        unsafe {
            b_project_proof_addresses(
                self, &mut output, priority, lookup_state(bindings), PROOF_FIELD_HOST,
                ptr::from_mut(&mut transform).cast(), has_addr, map_addr::<F>,
            );
        }
        output
    }

    pub(super) fn substitute_values(&self, values: &BTreeMap<ValueIdentity, Proof>) -> Self {
        let lookup = |id| values.get(&id);
        let bindings = Substitution(&lookup);
        let mut proof = self.project_call(&bindings, None);
        proof.views = self.views.iter().map(|borrow| borrow.substitute_values(values)).collect();
        proof.addresses = self.project_addresses(&bindings, 1, |address| address.substitute_values(values));
        proof
    }
    pub(super) fn at_call(&self, bindings: &BTreeMap<ValueIdentity, Proof>) -> Self {
        let mut proof = self.numeric_at_call(bindings);
        proof.views = self.views.iter().map(|borrow| borrow.at_call(bindings)).collect();
        proof.addresses = self.project_addresses(bindings, 0, |address| address.at_call(bindings));
        proof
    }

    pub(super) fn numeric_at_call(&self, bindings: &BTreeMap<ValueIdentity, Proof>) -> Self {
        self.project_call(bindings, None)
    }

    pub(super) fn project_numeric_at_call(
        &self, components: &[usize], width: usize, bindings: &BTreeMap<ValueIdentity, Proof>,
    ) -> Self {
        let selected = (!components.iter().copied().eq(0..width)).then_some(components);
        self.project_call(bindings, selected)
    }

    fn project_call(
        &self,
        bindings: &impl CallBindings,
        components: Option<&[usize]>,
    ) -> Self {
        let (comp_ptr, comp_count) = components.map_or((ptr::null(), 0), |s| (s.as_ptr(), s.len()));
        let mut out = MaybeUninit::<Self>::uninit();
        condition_graph::with_required_cache(|cache| unsafe {
            b_project_call_proof(self, comp_ptr, comp_count, out.as_mut_ptr(), lookup_state(bindings), cache);
            out.assume_init()
        })
    }


    fn known_component(&self, scalar: Scalar, component: usize) -> KnownProofValue {
        unsafe { b_proof_known_component(self, scalar as u32, component, condition_possible_cb) }
    }

    pub(super) fn known_component_bits(&self, scalar: Scalar, component: usize) -> Option<Bits> {
        self.known_component(scalar, component).bits()
    }

    pub(super) fn known_value(&self, ty: &Ty) -> Option<Vec<Bits>> {
        ty.components.iter().enumerate()
            .map(|(component, (scalar, _))| self.known_component_bits(*scalar, component))
            .collect()
    }
    pub(super) fn known_boolean_component(&self, component: usize) -> Option<(Bits, [bool; 2])> {
        Self::known_boolean(self.component_condition(component)?)
    }
    pub(super) fn known_value_boolean_component(value: &Value, component: usize) -> Option<(Bits, [bool; 2])> {
        Self::known_boolean(&Condition::component(value, component))
    }
    fn known_boolean(condition: &Condition) -> Option<(Bits, [bool; 2])> {
        let bits = unsafe { b_proof_known_boolean(ptr::from_ref(condition).cast(), condition_possible_cb) }.bits()?;
        Some((bits, [bits == 0, bits != 0]))
    }
    pub(super) fn known_boolean_value(&self, width: usize) -> Option<Vec<(Bits, [bool; 2])>> {
        (0..width).map(|component| self.known_boolean_component(component)).collect()
    }
    pub(super) fn known_integer_component(&self, scalar: Scalar, component: usize) -> Option<(Bits, IntegerKnownValueBasis)> {
        if !scalar.is_integer() { return None; }
        let known = self.known_component(scalar, component);
        let basis = match known.source {
            KnownProofSource::SingletonRange => IntegerKnownValueBasis::SingletonRange,
            KnownProofSource::ZeroCondition => IntegerKnownValueBasis::ZeroCondition,
            _ => return None,
        };
        Some((known.bits, basis))
    }

    pub(super) fn known_integer_value(&self, ty: &Ty) -> Option<Vec<(Bits, IntegerKnownValueBasis)>> {
        ty.components.iter().enumerate().map(|(component, (scalar, _))| self.known_integer_component(*scalar, component)).collect()
    }
    pub(super) fn known_identity(&self, component: usize) -> Option<ValueIdentity> {
        self.origins
            .get(component)
            .and_then(|origins| origins.first())
            .copied()
    }
    // 数值事实失效不改变仍存在的view所借用的实际存储。
    // initial为实际标量的共有数值界；当前值不继承入口常量、相等身份或变体选择。
    pub(super) fn retain_loop_bounds(&mut self, initial: &Self, component: usize, lower: bool, upper: bool) {
        unsafe { b_proof_retain_loop_bounds(self, initial, component, u32::from(lower), u32::from(upper)); }
    }

    pub(in crate::check) fn binary_requires_float_preserve(
        &self, scalar: Scalar, component: usize, a: &Value, b: &Value, comparison: bool,
    ) -> bool {
        a.requires_float_preserve(component) || b.requires_float_preserve(component)
            || (!comparison && self.result_requires_float_preserve(scalar, component))
    }
    pub(in crate::check) fn result_requires_float_preserve(&self, scalar: Scalar, component: usize) -> bool {
        unsafe { b_proof_float_preserve_result(self, scalar as u32, component) }
    }
    pub(in crate::check) fn texture_sample(
        format: Option<crate::ast::TextureFormat>, coordinate: &Value, lod: &Value,
    ) -> Self {
        let mut out = std::mem::MaybeUninit::<Self>::uninit();
        unsafe {
            b_proof_texture_sample(
                u32::from(format.is_some()), format.map_or(0, |f| f as u32),
                ValueProofSource::borrow(coordinate), ValueProofSource::borrow(lod), out.as_mut_ptr(),
            );
            out.assume_init()
        }
    }
    pub(super) fn written_integer_bits(&self, component: usize, scalar: Scalar, mask: u64, kept: u64, ordered: u64) -> Self {
        let mut out = std::mem::MaybeUninit::<Self>::uninit();
        unsafe {
            b_proof_written_integer_bits(self, component, scalar as u32, mask, kept, ordered, out.as_mut_ptr());
            out.assume_init()
        }
    }
    pub(super) fn forget_value(&mut self, components: &[usize], width: usize) {
        unsafe { prefix::forget_proof_fields(self, components.as_ptr(), components.len(), width, PROOF_FIELD_HOST) };
    }
    pub(super) fn assign_view_borrows(&mut self,positions:&[Position],owner:&[Position],fresh:&Self){
        self.views.resize_empty(owner.len());
        for(component,position)in positions.iter().enumerate(){
            let empty=view::Borrow::default();let sources=fresh.views.get(component).unwrap_or(&empty);
            for(index,leaf)in owner.iter().enumerate(){
                let selected=owned_presence::Presence::selected(position,leaf);
                if selected!=owned_presence::Presence::None{self.views[index]=sources.clone().selected(&selected.condition(),&self.views[index]);}
            }
        }
    }
    pub(super) fn assign(&mut self, components: &[usize], width: usize, mut fresh: Self) {
        unsafe { prefix::move_proof_fields(self, &mut fresh, components.as_ptr(), components.len(), width, 0, PROOF_FIELD_HOST) };
    }

    pub(super) fn assign_selected(&mut self, components: &[usize], width: usize, source: Cow<'_, Self>) {
        unsafe {
            match source {
                Cow::Borrowed(source) => prefix::copy_selected_proof_fields(
                    self, source, components.as_ptr(), components.len(), width, PROOF_FIELD_HOST),
                Cow::Owned(mut source) => prefix::move_proof_fields(
                    self, &mut source, components.as_ptr(), components.len(), width, 1, PROOF_FIELD_HOST),
            }
        }
    }
    pub(super) fn join(&mut self,other:&Self,width:usize,branch:Option<&Value>){let choice=branch.map(Condition::of);self.join_condition(other,width,choice.as_ref());}
    pub(super) fn join_condition(&mut self, other: &Self, width: usize, branch: Option<&Condition>) {
        self.join_proof(other, width, branch, None);
    }

    pub(super) fn join_model(&mut self, other: &Self, width: usize, ty: &Ty, branch: Option<&Condition>) {
        self.join_proof(other, width, branch, Some(ty));
    }

    fn join_proof(&mut self, other: &Self, width: usize, branch: Option<&Condition>, model: Option<&Ty>) {
        let mut conditions = ConditionSlots::new();
        let (scalars, count, stride) = model.map_or((ptr::null(), 0, 0), |ty| {
            let s = ValueProofSource::proof(self, ty);
            (s.scalar_fields, s.registers_count, s.scalar_stride)
        });
        unsafe {
            b_proof_join_conditions(&mut conditions, self, other, width,
                branch.map_or(ptr::null(), ptr::from_ref), scalars, count, stride);
        }
        self.join_fields(other, width, branch);
        self.conditions = conditions;
    }

    pub(super) fn condition_for_join(&self, component: usize) -> Condition {
        unsafe { b_proof_read_condition(self, component) }
    }

    pub(super) fn carried_loop_condition(&self) -> Option<view::LoopInput> {
        if self.component_condition(0).is_some() {
            return None;
        }
        match self.origins.first()?.as_slice() {
            [ValueIdentity::LoopValue(level, index)] => Some(view::LoopInput { level: *level, index: *index }),
            _ => None,
        }
    }

    pub(super) fn set_loop_condition(&mut self, condition: Option<Condition>) {
        self.conditions = [condition.map(Condition::shared)].into();
    }

    pub(super) fn join_fields(&mut self, other: &Self, width: usize, branch: Option<&Condition>) {
        self.addresses = address::join_address_identities(&self.addresses, &other.addresses, width, branch);
        self.views.resize_empty(width);
        view::join_borrow_components(&mut self.views, &other.views, branch);
        unsafe { b_proof_join_numeric(self, other, width); }
    }
    pub(super) fn project(&self, components: &[usize], width: usize) -> Self {
        let mut output = Self::default();
        unsafe {
            prefix::select_proof_fields(&mut output, self, components.as_ptr(), components.len(), width, PROOF_FIELD_HOST);
        }
        output
    }
    pub(super) fn condition(condition: Condition) -> Self {
        Self {
            conditions: [Some(condition.shared())].into(),
            ..Self::default()
        }
    }
    pub fn unsigned(minimum: u32, maximum: u32) -> Self {
        let mut out = std::mem::MaybeUninit::<Self>::uninit();
        unsafe { b_proof_unsigned_interval(minimum, maximum, out.as_mut_ptr()); out.assume_init() }
    }
    pub(super) fn unsigned_shifted(&self, range: (IntegerWide, IntegerWide)) -> Self {
        let mut out = std::mem::MaybeUninit::<Self>::uninit();
        unsafe { b_proof_unsigned_shifted(self, range.0, range.1, out.as_mut_ptr()); out.assume_init() }
    }
    pub(super) fn unsigned_reflected(&self, amount: u32) -> Self {
        let mut out = std::mem::MaybeUninit::<Self>::uninit();
        unsafe { b_proof_unsigned_reflected(self, amount, out.as_mut_ptr()); out.assume_init() }
    }
    pub(super) fn with_domains(mut self, mut domains: Domains) -> Self {
        // 存储版本更换资源域，数值仍是实际同一份长度快照。
        if let Some(previous) = self.domains.first() {
            unsafe { b_extend_numeric_proof_domains(&mut domains, previous) };
        }
        self.domains = [domains].into();
        self
    }
    pub(super) fn below_length(index: (&[ValueIdentity], &Domains), length: (&[ValueIdentity], &Domains), strict: bool) -> bool {
        unsafe { b_length_relation(IdentityRecords::borrow(index.0), index.1, IdentityRecords::borrow(length.0), length.1, u32::from(strict)) != 0 }
    }
    pub(super) fn with_component_identity(mut self,component:usize,identity:ValueIdentity)->Self {
        self.origins.resize(self.origins.len().max(component+1));
        self.origins[component]=[identity].into();self
    }
    pub(super) fn with_identity(mut self, identity: ValueIdentity) -> Self {
        self.origins.resize(1);
        self.origins[0].promote(identity);
        self
    }
    pub(super) fn parameter_content(parameter: usize, width: usize) -> Self {
        Self {
            origins: (0..width)
                .map(|component| OriginList::from([ValueIdentity::ParameterContent(parameter, component)]))
                .collect(),
            ..Self::default()
        }
    }
    pub(super) fn domains(&self, component: usize) -> Cow<'_, Domains> {
        self.domains.get(component).map_or_else(|| Cow::Owned(Domains::new()), Cow::Borrowed)
    }
    pub(super) fn component_condition(&self, component: usize) -> Option<&Condition> {
        self.conditions.get(component)?.as_deref()
    }
    fn value_condition(value: &Value, component: usize) -> Option<SharedCondition> {
        unsafe { capture_condition(ValueProofSource::borrow(value), component) }.map(SharedCondition)
    }
    fn capture_record(value: &Value, kind: CaptureKind, indices: &[usize], width: usize, target: u32) -> Self {
        let mut output = MaybeUninit::uninit();
        let input = ValueProofCapture {
            source: ValueProofSource::borrow(value), output: output.as_mut_ptr(),
            indices: indices.as_ptr(), selected_count: indices.len(), selected_width: width,
        };
        unsafe {
            capture_value_proof(input, kind, target, PROOF_FIELD_HOST);
            output.assume_init()
        }
    }
    pub(super) fn bitcast(value: &Value, target: Scalar) -> Self {
        Self::capture_record(value, CaptureKind::Bitcast, &[], 0, target as u32)
    }
    pub(super) fn cast(value: &Value, target: Scalar) -> Self {
        Self::capture_record(value, CaptureKind::Cast, &[], 0, target as u32)
    }
    pub(super) fn capture_selected(value: &Value, components: &[usize], width: usize) -> Self {
        Self::capture_record(value, CaptureKind::Selected, components, width, 0)
    }

    pub(super) fn capture(value: &Value) -> Self {
        Self::capture_record(value, CaptureKind::Full, &[], 0, 0)
    }
    pub(super) fn common(a: &Value, b: &Value, choice: Option<&Condition>, outputs: Option<&[Reg]>) -> Self {
        let mut proof = Self::capture(a);
        let mut other = Self::capture(b);
        unsafe { b_proof_bind_common_value(ValueProofSource::proof(&proof, &a.ty), ValueProofSource::proof(&other, &b.ty), outputs.map_or(ptr::null(), <[Reg]>::as_ptr)); }
        proof.join_condition(&other, a.regs.len(), choice);
        proof
    }
    pub(super) fn comparison(op: Comparison, a: &Value, b: &Value) -> Self {
        let mut conditions = ConditionSlots::new();
        let ln = u32::from(a.ty.is_numeric() || a.ty.is_c_function());
        let rn = u32::from(b.ty.is_numeric() || b.ty.is_c_function());
        unsafe {
            compare_lane_proof(&mut conditions, op as u32, scalar_comparison_compatible(a, b),
                ValueProofSource::borrow(a), ln, ValueProofSource::borrow(b), rn);
        }
        Self { conditions, ..Self::default() }
    }
    pub(super) fn fact_components(ty: &Ty) -> impl Iterator<Item = usize> + '_ {
        ty.components.iter().enumerate().filter_map(|(component, (scalar, _))| {
            (*scalar == Scalar::Bool || scalar.is_integer()).then_some(component)
        })
    }
    fn facts(&self,ty:&Ty)->Facts {let mut f=Facts::new();unsafe{b_proof_project_facts(&mut f,ValueProofSource::proof(self,ty),0,ty.components.len(),ptr::null(),0,0);}f}
    pub(super) fn returning(
        value: &Value,
        environment: &BTreeMap<String, Binding>,
        path: &Clause,
    ) -> Self {
        let mut proof = Self::capture_record(value, CaptureKind::Returned, &[], 0, 0);
        unsafe { b_proof_bind_path(ValueProofSource::proof(&proof, &value.ty), path.raw(), ptr::from_ref(environment).cast(), capture_path_environment); }
        proof
    }
    pub(super) fn under_path(&mut self, ty: &Ty, path: &Clause) {
        unsafe { b_proof_bind_path(ValueProofSource::proof(self, ty), path.raw(), ptr::null(), capture_path_environment); }
    }
    pub(super) fn append(&mut self, value: &Value) {
        let input = ValueProofCapture {
            source: ValueProofSource::borrow(value), output: self,
            indices: ptr::null(), selected_count: 0, selected_width: 0,
        };
        unsafe { capture_value_proof(input, CaptureKind::Append, 0, PROOF_FIELD_HOST) };
    }
    pub fn splat(&mut self, width: usize) {
        let mut output = MaybeUninit::uninit();
        unsafe {
            splat_value_proof(self, output.as_mut_ptr(), width, PROOF_FIELD_HOST);
            *self = output.assume_init();
        }
    }
    pub(super) fn mark_nonzero(&mut self, component: usize) {
        unsafe { prefix::proof_record_mark_nonzero(self, component) };
    }
    pub(super) fn mark_domain(&mut self, component: usize, domain: IndexDomain) {
        unsafe { b_bind_sparse_proof_domain(self, component, &domain) };
    }
    pub(super) fn unsigned_bounds(&self, component: usize) -> (u32, u32) {
        let (mut lo, mut hi) = (0u32, 0u32);
        unsafe { b_proof_unsigned_bounds(self, component, &mut lo, &mut hi); }
        (lo, hi)
    }
    pub(super) fn unsigned_maximum(&self, component: usize) -> u32 {
        self.unsigned_bounds(component).1
    }
    pub(super) fn unsigned_minimum(&self, component: usize) -> u32 {
        self.unsigned_bounds(component).0
    }
    fn refine(&mut self, ty: &Ty, component: usize, fact: Fact) {
        unsafe { b_refine_sparse_proof_fact(self, component, ty.components[component].0 as u32, crate::compiled_facts::fact_projections::Fields::from(&fact)) };
    }
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
struct ValueConditionBases {
    no: *mut std::ffi::c_void,
    yes: *mut std::ffi::c_void,
}

impl ValueConditionBases {
    fn borrow(cases: &[Clause]) -> Self {
        Self { no: cases[0].raw(), yes: cases[1].raw() }
    }
}

#[repr(u32)]
enum CaptureKind { Full, Selected, Append, Returned, Projected, Cast, Bitcast }

#[repr(C)]
struct ValueProofSource {
    proof: *const Proof,
    registers: *const Reg,
    registers_count: usize,
    constants: *const Bits,
    scalar_fields: *const Scalar,
    scalar_stride: usize,
}

impl ValueProofSource {
    fn borrow(value: &Value) -> Self {
        let mut source = Self::proof(&value.proof, &value.ty);
        source.registers = value.regs.as_ptr();
        source.registers_count = value.regs.len();
        source.constants = value.constant.as_ref().map_or(ptr::null(), |bits| bits.as_ptr());
        source
    }

    fn proof(proof: &Proof, ty: &Ty) -> Self {
        let components = ty.components.as_ptr().cast::<u8>();
        let scalar_fields = components.wrapping_add(offset_of!((Scalar, u32), 0)).cast();
        Self {
            proof,
            registers: ptr::null(),
            registers_count: ty.components.len(),
            constants: ptr::null(),
            scalar_fields,
            scalar_stride: size_of::<(Scalar, u32)>(),
        }
    }

    fn scalar(proof: &Proof, scalar: &Scalar) -> Self {
        Self { proof, registers: ptr::null(), registers_count: 0, constants: ptr::null(), scalar_fields: scalar, scalar_stride: 0 }
    }
    fn length(proof: &Proof) -> Self {
        Self { proof, registers: ptr::null(), registers_count: 1, constants: ptr::null(), scalar_fields: ptr::null(), scalar_stride: 0 }
    }
}

#[repr(C)]
struct ValueProofCapture {
    source: ValueProofSource,
    output: *mut Proof,
    indices: *const usize,
    selected_count: usize,
    selected_width: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::capture_value_proof"]
    fn capture_value_proof(input: ValueProofCapture, kind: CaptureKind, target: u32, host: ProofFieldHost);
    #[link_name = "bootstrap.value_proof_capture::splat_value_proof"]
    fn splat_value_proof(source: &Proof, output: *mut Proof, width: usize, host: ProofFieldHost);
    #[link_name = "bootstrap.value_proof_capture::capture_value_cases"]
    fn capture_cases(source: ValueProofSource, component: usize) -> OwnedValueCases;
    #[link_name = "bootstrap.value_proof_capture::capture_value_condition"]
    fn capture_condition(source: ValueProofSource, component: usize) -> Option<NonNull<StoredClause>>;
    #[link_name = "bootstrap.value_proof_capture::declared_range_path"]
    fn declared_range_path(source: ValueProofSource, scalar: &Scalar, ranges: RangeInput) -> NonNull<std::ffi::c_void>;
    #[link_name = "bootstrap.value_proof_capture::observed_range_path"]
    fn observed_range_path(source: ValueProofSource, scalar: &Scalar) -> NonNull<std::ffi::c_void>;
}

impl OwnedValueCases {
    fn into_condition(self) -> Condition {
        Condition { cases: unsafe { [Clause::from_raw(self.no), Clause::from_raw(self.yes)] } }
    }
}

#[repr(C)]
struct ValueConditionInput {
    identity: *const ValueIdentity,
    scalar: *const Scalar,
    records: *const BitRange,
    count: usize,
    bits: Bits,
    constant: u32,
    domains: *const Domains,
    base: ValueConditionBases,
    nonzero: u32,
}

#[repr(C)]
struct OwnedValueCases {
    no: std::ptr::NonNull<std::ffi::c_void>,
    yes: std::ptr::NonNull<std::ffi::c_void>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_conditions::value_condition"]
    fn b_value_condition(input: ValueConditionInput) -> OwnedValueCases;
}

fn project_value_condition(identity: &ValueIdentity, scalar: &Scalar, constant: Option<Bits>,
    base: ValueConditionBases, domains: Option<&Domains>, intervals: &[BitRange], nonzero: bool,
) -> Condition {
    let input = ValueConditionInput {
        identity, scalar, records: intervals.as_ptr(), count: intervals.len(),
        bits: constant.unwrap_or_default(), constant: u32::from(constant.is_some()),
        domains: domains.map_or(std::ptr::null(), std::ptr::from_ref), base, nonzero: u32::from(nonzero),
    };
    unsafe { b_value_condition(input) }.into_condition()
}

#[derive(Clone)]
pub(in crate::check) struct CapturedConditionInput {
    scalar: Scalar,
    constant: Option<Bits>,
    base: Option<SharedCondition>,
    domains: Domains,
    ranges: Option<ScalarRanges>,
    nonzero: bool,
}

impl CapturedConditionInput {
    pub(in crate::check) fn capture(value: &Value, component: usize) -> Self {
        let scalar = value.ty.components[component].0;
        Self {
            scalar,
            constant: value.constant.as_ref().map(|bits| bits[component]),
            base: value.proof.conditions.get(component).cloned().flatten(),
            domains: value.proof.domains.get(component).cloned().unwrap_or_default(),
            ranges: if scalar.is_integer() { value.proof.ranges.get(component).cloned() } else { None },
            nonzero: value.proof.nonzero.get(component) == Some(&true),
        }
    }

    pub(in crate::check) fn project(&self, identity: ValueIdentity) -> Condition {
        let base = self.base.as_deref().map_or_else(ValueConditionBases::default,
            |condition| ValueConditionBases::borrow(&condition.cases));
        project_value_condition(&identity, &self.scalar, self.constant, base, Some(&self.domains),
            self.ranges.as_ref().map_or(FULL_INTERVALS, |ranges| ranges.0.as_slice()), self.nonzero)
    }
}
unsafe extern "C" fn capture_path_environment(environment: *const std::ffi::c_void) -> *mut std::ffi::c_void {
    Clause::facts(environment_facts(unsafe { &*environment.cast::<BTreeMap<String, Binding>>() })).into_raw()
}
fn environment_facts(environment: &BTreeMap<String, Binding>) -> Facts {
    let mut facts = Facts::new();
    for binding in environment.values() {
        unsafe {
            match binding {
                Binding::ApplicationData(d) => b_proof_project_facts(&mut facts, ValueProofSource::proof(&d.length.proof, &d.length.ty), 0, d.length.ty.components.len(), ptr::null(), 0, 0),
                Binding::Value(v) => b_proof_project_facts(&mut facts, ValueProofSource::borrow(v), 0, v.regs.len(), ptr::null(), 1, 0),
                Binding::Owned(o) | Binding::ViewElement { element: o, .. } => b_proof_project_facts(&mut facts, ValueProofSource::proof(&o.proof, o.place.ty()), 0, o.place.ty().components.len(), ptr::null(), 0, 0),
                Binding::OwnedValue(o) => b_proof_project_facts(&mut facts, ValueProofSource::proof(&o.value.proof, &o.value.ty), 0, o.value.ty.components.len(), ptr::null(), 0, 0),
                Binding::Data(v) => { let id = ValueIdentity::DataLength(v.binding); b_proof_project_facts(&mut facts, ValueProofSource::scalar(&v.length, &Scalar::U32), 0, 1, &id, 2, 0); }
                Binding::Tile(v) => { let id = ValueIdentity::TileLength; b_proof_project_facts(&mut facts, ValueProofSource::scalar(&v.length, &Scalar::U32), 0, 1, &id, 2, 0); }
                _ => {}
            }
        }
    }
    facts
}
impl Proof {
    fn extend_equalities(&mut self, roots: &EqualityRoots) {
        roots.extend_proof_origins(&mut self.origins);
    }
}
pub(super) const INTEGER_DIVISOR_MESSAGE:&str="整数除数的每个分量都必须是非零常量或在当前作用域已证明非零的值";
pub(super) fn integer_divisors(value:&Value,path:&Clause)->Option<Vec<IntegerDivisor>> {
    if let Some(constants)=value.constant.as_ref().and_then(|values|values.iter().copied().map(std::num::NonZeroU64::new).collect::<Option<Vec<_>>>()){
        return Some(constants.into_iter().map(IntegerDivisor::Constant).collect());
    }
    if value.is_nonzero()||value.constant.is_none()&&path.possible()&&value.ty.components.iter().all(|(scalar,offset)|value.nonzero_bytes(*offset,scalar.size(),path)){
        return Some(value.regs.iter().copied().map(IntegerDivisor::Value).collect());
    }
    None
}
impl Value {
    fn component_offsets(&self) -> *const u32 {
        self.ty.components.as_ptr().cast::<u8>().wrapping_add(offset_of!((Scalar, u32), 1)).cast()
    }
    pub(super) fn is_nonzero(&self) -> bool {
        unsafe { b_proof_is_nonzero(ValueProofSource::borrow(self), u32::from(self.ty.is_numeric() || self.ty.is_c_function())) }
    }
    // A complete byte range is nonzero when its contained integer words cannot all be zero.
    pub(super) fn nonzero_bytes(&self, offset: u32, size: u32, path: &Clause) -> bool {
        unsafe { b_proof_nonzero_bytes(ValueProofSource::borrow(self), self.component_offsets(), offset, size, path.raw(), condition_query) }
    }
    pub(super) fn retain_payload_nonzero(&mut self, payload: &Value, offset: u32) {
        unsafe { b_proof_retain_payload_nonzero(ValueProofSource::borrow(self), self.component_offsets(), ValueProofSource::borrow(payload), payload.component_offsets(), offset); }
    }
    pub(super) fn minimum(&self) -> u32 {
        unsafe { b_proof_value_u32_bound(ValueProofSource::borrow(self), u32::from(self.ty == Ty::scalar(Scalar::U32)), 0) }
    }
    pub(super) fn maximum(&self) -> u32 {
        unsafe { b_proof_value_u32_bound(ValueProofSource::borrow(self), u32::from(self.ty == Ty::scalar(Scalar::U32)), 1) }
    }
    pub(super) fn component_range_intervals(&self, component: usize) -> Vec<(Bits, Bits)> {
        let mut output = Vec::new();
        unsafe { b_proof_value_component_observation(ValueProofSource::borrow(self), component, ptr::from_mut(&mut output).cast(), observation_pair_cb); }
        output
    }

    pub(super) fn component_ranges(&self, component: usize) -> ScalarRanges {
        let mut output = RangeStorage::empty();
        unsafe { b_proof_value_component_ranges(ValueProofSource::borrow(self), component, false, output.slot()); }
        ScalarRanges(output)
    }

    fn component_numeric_facts(&self, component: usize) -> (ScalarRanges, bool) {
        let mut output = RangeStorage::empty();
        let nonzero = unsafe { b_proof_value_component_ranges(ValueProofSource::borrow(self), component, true, output.slot()) };
        (ScalarRanges(output), nonzero)
    }
    pub(super) fn component_origins(&self, index: usize) -> OriginList {
        self.proof
            .origins
            .get(index)
            .filter(|origins| !origins.is_empty())
            .cloned()
            .unwrap_or_else(|| [ValueIdentity::Register(self.regs[index])].into())
    }
    pub(super) fn same_component(&self, index: usize, other: &Self, other_index: usize) -> bool {
        unsafe { b_proof_same_component(ValueProofSource::borrow(self), index, ValueProofSource::borrow(other), other_index) }
    }
    pub(super) fn view_identity(&self) -> [ValueIdentity; 3] {
        std::array::from_fn(|i| self.component_identity(i))
    }
    pub(super) fn projected_proof(&self, indices: &[usize]) -> Proof {
        Proof::capture_record(self, CaptureKind::Projected, indices, 0, 0)
    }
}
#[repr(C)]
struct IdentityRecords {
    records: *const ValueIdentity,
    count: usize,
}
impl IdentityRecords {
    fn borrow(values: &[ValueIdentity]) -> Self {
        Self { records: values.as_ptr(), count: values.len() }
    }
}

#[repr(C)]
pub(super) struct IndexConditionInput {
    operand: *const Operand,
    domains: *const Domains,
    records: *const BitRange,
    count: usize,
    nonzero: u32,
}
impl IndexConditionInput {
    pub(super) fn borrow(operand: Option<&Operand>, proof: &Proof) -> Self {
        let ranges = proof.interval_source(0);
        Self {
            operand: operand.map_or(ptr::null(), ptr::from_ref),
            domains: proof.domains.first().map_or(ptr::null(), ptr::from_ref),
            records: ranges.as_ptr(), count: ranges.len(),
            nonzero: u32::from(proof.nonzero.first() == Some(&true)),
        }
    }
}

fn scalar_comparison_compatible(a: &Value, b: &Value) -> bool {
    a.ty == b.ty && a.ty.components.len() == 1
        && (a.ty.components[0].0 != Scalar::Bool || a.ty == Ty::scalar(Scalar::Bool))
}

unsafe extern "C" {
    #[link_name = "bootstrap.predicate_cases::compare_scalar_proof"]
    fn compare_scalar_proof(op: u32, compatible: bool, left: ValueProofSource, left_numeric: u32,
        right: ValueProofSource, right_numeric: u32) -> Condition;
    #[link_name = "bootstrap.predicate_cases::compare_lane_proof"]
    fn compare_lane_proof(output: &mut ConditionSlots, op: u32, scalar_compatible: bool,
        left: ValueProofSource, left_numeric: u32, right: ValueProofSource, right_numeric: u32);
    #[link_name = "bootstrap.predicate_cases::compare_index_equal"]
    fn compare_index_equal(left: &Operand, right: &Operand) -> Condition;
    #[link_name = "bootstrap.predicate_cases::compare_index_below_proof"]
    fn compare_index_below_proof(left_operand: *const Operand, left_proof: *const Proof,
        right_operand: *const Operand, right_proof: *const Proof, strict: u32) -> Condition;
    #[link_name = "bootstrap.predicate_cases::proof_length_relation"]
    fn b_length_relation(index_origins: IdentityRecords, index_domains: &Domains, length_origins: IdentityRecords, length_domains: &Domains, strict: u32) -> u32;
    #[link_name = "bootstrap.predicate_cases::index_domains_below"]
    fn b_domains_below(domains: &Domains, output: &mut Domains, strict: u32);
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_sources::task_return_sources"]
    fn task_source_ranges(root: &Clause, identity: &ValueIdentity, output: &mut ScalarRanges) -> u32;
}

unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::clause_possible"]
    fn native_clause_possible(value: &Clause, query: unsafe extern "C" fn(&Clause) -> u32) -> u32;
    #[link_name = "bootstrap.clause_storage::condition_truth_in"]
    fn native_condition_truth_in(value: &Condition, path: &Clause,
        query: unsafe extern "C" fn(&Clause) -> u32) -> u32;
}

// One stored-output pass has one fixed public binding and owns its guard results.
pub(super) struct PublicGuards<'a> {
    pub(super) bindings: &'a BTreeMap<ValueIdentity, Proof>,
    results: Option<std::cell::RefCell<std::collections::HashMap<usize, PublicGuard>>>,
    relation: Option<std::cell::OnceCell<RelationGuards<'static>>>,
}

impl RelationPath {
    pub(super) fn path(&self) -> &Clause {
        match self {
            Self::Guard(path) => path,
            Self::Cases(value) => &value.cases[1],
        }
    }

    pub(super) fn project(&self, bindings: &BTreeMap<ValueIdentity, Proof>) -> Clause {
        match self {
            Self::Guard(path) => path.project_guard(bindings),
            Self::Cases(value) => value.projected_case(true, bindings),
        }
    }
}


pub(super) struct RelationGuards<'a> {
    pub(super) bindings: Cow<'a, BTreeMap<ValueIdentity, Proof>>,
    scope: condition_graph::CallProjectionScope,
}

fn project_call_clauses<P: CallBindings>(
    scope: Option<&condition_graph::CallProjectionScope>, roots: &[&Clause], bindings: &P, shared: bool,
    numeric_mode: u32, numeric_other: *const Clause, precomputed_mode: u32, precomputed_facts: *const Facts,
) -> Vec<Clause> {
    if roots.is_empty() { return Vec::new(); }
    let mut raw = Vec::<NonNull<StoredClause>>::with_capacity(roots.len());
    condition_graph::with_required_cache(|cache| unsafe {
        b_project_call_clauses(
            scope.map_or(ptr::null_mut(), condition_graph::CallProjectionScope::raw),
            roots.as_ptr(), roots.len(), u32::from(shared), lookup_state(bindings), cache,
            numeric_mode, numeric_other, precomputed_mode, precomputed_facts, raw.as_mut_ptr(),
        );
        raw.set_len(roots.len());
    });
    raw.into_iter().map(Clause).collect()
}

impl<'a> RelationGuards<'a> {
    pub(super) fn borrowed(bindings: &'a BTreeMap<ValueIdentity, Proof>) -> Self {
        Self { bindings: Cow::Borrowed(bindings), scope: condition_graph::CallProjectionScope::new() }
    }

    pub(super) fn edge(&self, source: &RelationPath) -> Clause {
        let bindings = self.bindings.as_ref();
        match source {
            RelationPath::Guard(path) => project_call_clauses(Some(&self.scope), &[path], bindings, true, 1, path, 0, ptr::null()).pop().unwrap(),
            RelationPath::Cases(value) => project_call_clauses(Some(&self.scope), &[&value.cases[1]], bindings, true, 2, &value.cases[0], 0, ptr::null()).pop().unwrap(),
        }
    }

    pub(super) fn condition(&self, source: &Condition) -> Condition {
        let mut cases = project_call_clauses(Some(&self.scope), &source.cases.each_ref(), self.bindings.as_ref(), true, 0, ptr::null(), 0, ptr::null()).into_iter();
        Condition { cases: [cases.next().unwrap(), cases.next().unwrap()] }
    }

    pub(super) fn substitute_condition(&self, source: &Condition) -> Condition {
        let lookup = |id| self.bindings.get(&id);
        let bindings = Substitution(&lookup);
        let mut cases = project_call_clauses(Some(&self.scope), &source.cases.each_ref(), &bindings, true, 0, ptr::null(), 0, ptr::null()).into_iter();
        Condition { cases: [cases.next().unwrap(), cases.next().unwrap()] }
    }
}

struct PublicGuard {
    // Keep the source address unique for this pass without retaining its condition graph.
    _source: ClauseIdentity,
    possible: Option<bool>,
    facts: Option<Facts>,
    projected: Option<Clause>,
}

impl PublicGuard {
    fn new(source: &Clause) -> Self {
        Self { _source: source.retain_identity(), possible: None, facts: None, projected: None }
    }
}

impl<'a> PublicGuards<'a> {
    pub(super) fn new(bindings: &'a BTreeMap<ValueIdentity, Proof>) -> Self {
        Self { bindings, results: None, relation: None }
    }

    pub(super) fn stored(bindings: &'a BTreeMap<ValueIdentity, Proof>) -> Self {
        Self {
            bindings,
            results: Some(std::cell::RefCell::new(std::collections::HashMap::new())),
            relation: Some(std::cell::OnceCell::new()),
        }
    }

    pub(super) fn relation(&self, bindings: impl FnOnce() -> BTreeMap<ValueIdentity, Proof>) -> Option<&RelationGuards<'static>> {
        self.relation.as_ref().map(|scope| scope.get_or_init(|| RelationGuards {
            bindings: Cow::Owned(bindings()), scope: condition_graph::CallProjectionScope::new(),
        }))
    }

    pub(super) fn possible(&self, source: &Clause) -> bool {
        let Some(results) = &self.results else { return source.possible(); };
        if !matches!(source.view(), ClauseNode::Both(..) | ClauseNode::Either(..) | ClauseNode::Branch(..)) {
            return source.possible();
        }
        let mut results = results.borrow_mut();
        let result = results.entry(source.key()).or_insert_with(|| PublicGuard::new(source));
        if let Some(possible) = result.possible {
            return possible;
        }
        result.facts = source.required();
        let possible = result.facts.is_some();
        result.possible = Some(possible);
        possible
    }

    pub(super) fn project(&self, source: &Clause) -> Clause {
        let Some(results) = &self.results else { return source.project_guard(self.bindings); };
        let mut results = results.borrow_mut();
        let result = results.entry(source.key()).or_insert_with(|| PublicGuard::new(source));
        if let Some(projected) = &result.projected {
            return projected.clone();
        }
        let (mode, facts_ptr) = match (result.possible, result.facts.as_ref()) {
            (Some(false), _) => (2u32, ptr::null()),
            (_, Some(f)) => (1u32, ptr::from_ref(f)),
            _ => (0u32, ptr::null()),
        };
        let projected = project_call_clauses(None, &[source], self.bindings, true, 1, source, mode, facts_ptr).pop().unwrap();
        result.facts = None;
        result.projected = Some(projected.clone());
        projected
    }
}

pub(super) struct GuardProjection<'a> {
    source: &'a Clause,
    bindings: &'a BTreeMap<ValueIdentity, Proof>,
    projected: std::cell::OnceCell<Clause>,
}
impl<'a> GuardProjection<'a> {
    pub(super) fn new(source: &'a Clause, bindings: &'a BTreeMap<ValueIdentity, Proof>) -> Self {
        Self { source, bindings, projected: std::cell::OnceCell::new() }
    }
    pub(super) fn project(&self, source: &Clause, bindings: &BTreeMap<ValueIdentity, Proof>) -> Clause {
        if source.same_node(self.source) && std::ptr::eq(bindings, self.bindings) {
            self.projected.get_or_init(|| self.source.project_guard(self.bindings)).clone()
        } else {
            source.project_guard(bindings)
        }
    }
}
impl Clause {
    pub(super) fn project_guard(&self, bindings: &BTreeMap<ValueIdentity, Proof>) -> Self {
        project_call_clauses(None, &[self], bindings, true, 1, self, 0, ptr::null()).pop().unwrap()
    }

    pub(super) fn project_guard_paths<'a>(
        roots: impl IntoIterator<Item = &'a Self>,
        bindings: &BTreeMap<ValueIdentity, Proof>,
    ) -> Vec<Self> {
        let roots = roots.into_iter().collect::<Vec<_>>();
        project_call_clauses(None, &roots, bindings, false, 1, ptr::null(), 0, ptr::null())
    }
    pub(super) fn values<'a>(values:impl IntoIterator<Item=(Scalar,ValueIdentity,&'a Proof)>)->Self {
        let mut facts=Facts::new();
        for (scalar,id,proof) in values{unsafe{b_proof_project_facts(&mut facts,ValueProofSource::scalar(proof,&scalar),0,1,&id,2,0);}}
        Self::facts(facts)
    }
    pub(super) fn substitute_values(&self, values: &BTreeMap<ValueIdentity, Proof>) -> Self {
        let lookup = |id| values.get(&id);
        project_call_clauses(None, &[self], &Substitution(&lookup), true, 1, self, 0, ptr::null()).pop().unwrap()
    }

    pub(super) fn output_bound(&self, bindings: &OutputBindings) -> Self {
        Self::output_bounds(std::slice::from_ref(self), bindings).pop().unwrap()
    }
    // One renaming owns all source roots and preserves shared condition identity.
    fn output_bounds(roots: &[Self], bindings: &OutputBindings) -> Vec<Self> {
        if bindings.is_empty() {
            return roots.to_vec();
        }
        condition_graph::rename_outputs(roots, bindings)
    }
    pub(super) fn selection(index: ownership::ApplicationIndex, element: usize) -> Self {
        unsafe { Self::from_raw(b_aggregate_index_clause(ownership::position_index(Some(&index)), element)) }
    }

    fn observed(parent:&Self,facts:Facts)->Self {
        let known=Condition{cases:[Self::impossible(),Self::facts(facts)]}.shared();
        Self::branch(parent,&known,true)
    }
    pub(super) fn scalar_identities<'a>(roots:impl IntoIterator<Item=&'a Self>)->BTreeSet<ValueIdentity> {
        let identities=std::cell::RefCell::new(BTreeSet::new());
        Self::any_scalar_identity(roots,&|id|{identities.borrow_mut().insert(*id);false});
        identities.into_inner()
    }
    pub(super) fn any_scalar_identity<'a>(
        roots:impl IntoIterator<Item=&'a Self>, test:&impl Fn(&ValueIdentity)->bool,
    )->bool {
        condition_graph::any_scalar_identity(roots, test)
    }

    // 按子节点在先的顺序只访问每个共享节点一次，不展开路径的笛卡尔积。
    // 同一资源来源的路径按事实合取去重，保留每个来源实际成立的完整条件。
    pub(super) fn task_return_source(component:usize,source:u32) -> Self {
        let id=ValueIdentity::TaskReturnSource(component);
        let source=Bits::from(source);
        Self::facts([Fact::Minimum(id,Scalar::U32,source),Fact::Maximum(id,Scalar::U32,source)].into())
    }
    pub(super) fn task_return_sources(&self,component:usize) -> Option<ScalarRanges> {
        let identity = ValueIdentity::TaskReturnSource(component);
        let mut ranges = ScalarRanges::empty();
        (unsafe { task_source_ranges(self, &identity, &mut ranges) } != 0).then_some(ranges)
    }
    pub(super) fn cleanup_success(code: &[Inst], slot: usize) -> Self {
        let mut facts = Facts::new();
        let host = CleanupFactsHost { ir: ir::dataflow::HOST, error: cleanup_error, zero: cleanup_zero };
        unsafe { cleanup_success_facts(ir::dataflow::Span::slice(code), slot, &mut facts, host); }
        Self::facts(facts)
    }
    pub(super) fn zero_results(registers:impl IntoIterator<Item=Reg>)->Self {
        Self::facts(registers.into_iter().map(|reg|Fact::Zero(ValueIdentity::Register(reg))).collect())
    }
    pub(super) fn task_control(reg:Reg,truth:bool) -> Self {
        Self::facts([Fact::Boolean(ValueIdentity::TaskControl(reg),truth)].into())
    }
    fn required(&self) -> Option<Facts> {
        self.required_in(&Facts::new()).map(|required| required.facts)
    }
    fn required_in(&self, environment: &Facts) -> Option<RequiredFacts> {
        condition_graph::required(self, environment)
    }

    fn possible_in(&self, environment: &Facts) -> bool {
        condition_graph::possible(self, environment, true)
    }

    pub(super) fn possible(&self) -> bool {
        unsafe { native_clause_possible(self, condition_query) != 0 }
    }
    pub(super) fn overlaps(&self, other: &Self) -> bool {
        self.overlap_query(other, true)
    }

    pub(super) fn equivalent(&self, other: &Self) -> bool {
        condition_graph::equivalent(self, other)
    }

    fn overlap_query(&self, other: &Self, other_truth: bool) -> bool {
        condition_graph::overlap(self, other, other_truth)
    }

}
pub(super) unsafe extern "C" fn condition_query(value: &Clause) -> u32 {
    u32::from(value.possible_in(&Facts::new()))
}

impl Proof{
    pub(super) fn index_expression(&self) -> Option<IntegerExpression> {
        self.domains(0).iter().find_map(|domain| match domain {
            IndexDomain::Computed(expression) if expression.scalar() == Scalar::U32 => Some(*expression),
            _ => None,
        })
    }
    pub(super) fn element_operand(index:Operand,range:(u32,u32))->Self{
        let mut out = MaybeUninit::<Self>::uninit();
        match index {
            Operand::Value(id) => unsafe { b_proof_element_operand(0, &id, 0, range.0, range.1, out.as_mut_ptr()); },
            Operand::Constant(_, bits) => unsafe { b_proof_element_operand(1, ptr::null(), bits, range.0, range.1, out.as_mut_ptr()); },
        }
        unsafe { out.assume_init() }
    }
    pub(super) fn scope_element_indices(&self,depth:usize)->Self{
        let shifts=self.scalar_identities().iter().filter_map(|id|if let ValueIdentity::ElementIndex(index)=id{Some((*id,ValueIdentity::ElementIndex(index+depth)))}else{None}).collect();
        self.output_bound(&shifts)
    }
}
impl Condition {
    pub(super) fn common_terms(terms: Vec<Self>) -> Option<Self> {
        let mut out = MaybeUninit::<Self>::uninit();
        (unsafe { b_proof_common_condition_terms(terms.as_ptr(), terms.len(), out.as_mut_ptr()) } != 0).then(|| unsafe { out.assume_init() })
    }
    pub(super) fn scope_element_indices(&self,depth:usize)->Self {
        let names=self.scalar_identities().into_iter().filter_map(|id|match id{
            ValueIdentity::ElementIndex(index)=>Some((id,ValueIdentity::ElementIndex(index+depth))),_=>None,
        }).collect();
        self.output_bound(&names)
    }
    pub(super) fn nonzero_value(value:&Value)->Self {
        if value.is_nonzero(){return Self::constant(true);}
        if (0..value.regs.len()).any(|i| {
            let zero = value.ty.components[i].0.order_bias();
            value.component_ranges(i).0.as_slice() == [BitRange { lower: zero, upper: zero }]
        }) { return Self::constant(false); }
        (0..value.regs.len()).fold(Self::constant(true),|condition,i|condition.logical(Self::component(value,i),false))
    }
    pub(super) fn nonzero_proof(proof:&Proof,component:usize)->Self {
        match proof.known_identity(component){Some(id)=>Self::guard(Clause::facts([Fact::NonZero(id)].into())),None=>Self::default()}
    }
    pub(super) fn index_value(value:&Value,domain:IndexDomain)->Self {
        Self::guard(Clause::facts((0..value.regs.len()).map(|i|Fact::Index(value.component_identity(i),domain)).collect()))
    }
    pub(super) fn same_length_proofs(a:&Proof,b:&Proof)->Self {
        match(a.known_identity(0),b.known_identity(0)){(Some(a),Some(b))=>Self::guard(Clause::facts([Fact::Equal(a,b)].into())),_=>Self::default()}
    }

    pub(super) fn scalar_identities(&self)->BTreeSet<ValueIdentity> {
        Clause::scalar_identities(&self.cases)
    }
    pub(super) fn substitute_values_with<'a>(&self, lookup: impl Fn(ValueIdentity) -> Option<&'a Proof>) -> Self {
        self.at_call(&Substitution(&lookup))
    }

    pub(super) fn substitute_values(&self, values: &BTreeMap<ValueIdentity, Proof>) -> Self {
        self.substitute_values_with(|id| values.get(&id))
    }

    pub(super) fn return_selector(&self, id: ValueIdentity, source: &Clause) -> Option<Selector> {
        let path = Clause::both(&self.cases[1], source);
        let required = path.required_in(&Facts::new())?;
        let mut out = MaybeUninit::<Selector>::uninit();
        (unsafe { b_relation_selector(&required.facts, &required.roots, &Operand::Value(id), &id, false, out.as_mut_ptr()) } != 0)
            .then(|| unsafe { out.assume_init() })
    }

    // Closing a projected prefix keeps its public upper bound. Repeated
    // forwarding through a smaller prefix does not grow nested expressions.
    pub(super) fn return_prefix(&self, index: Selector, source: &Clause) -> Option<Selector> {
        let path = Clause::both(&self.cases[1], source);
        let required = path.required_in(&Facts::new())?;
        let mut out = MaybeUninit::<Selector>::uninit();
        (unsafe { b_relation_selector_prefix(&required.facts, &required.roots, &index, out.as_mut_ptr()) } != 0)
            .then(|| unsafe { out.assume_init() })
    }

    pub(super) fn with_index_computations(self, computations: impl IntoIterator<Item=(ValueIdentity,IntegerExpression)>) -> Self {
        let facts: Facts = computations.into_iter().map(|(id, value)| Fact::Index(id, IndexDomain::Computed(value))).collect();
        if facts.is_empty() {
            return self;
        }
        let facts = Clause::facts(facts);
        Self { cases: self.cases.each_ref().map(|case| Clause::both(case, &facts)) }
    }

    pub(super) fn substitute_index_values(&self, indices: &BTreeMap<ValueIdentity, Proof>) -> Self {
        let computed = self.scalar_identities().into_iter().filter_map(|id| {
            let proof = indices.get(&id)?;
            proof.known_identity(0).zip(proof.index_expression())
        });
        self.substitute_values(indices).with_index_computations(computed)
    }

    pub(super) fn element_index(depth:usize,index:Operand)->Self {
        Self::index_equal(Operand::Value(ValueIdentity::ElementIndex(depth)),index)
    }
    pub(super) fn index_equal(a: Operand, b: Operand) -> Self {
        unsafe { compare_index_equal(&a, &b) }
    }
    pub(super) fn index_below((a,a_proof):(impl Into<Option<Operand>>,&Proof),(b,b_proof):(impl Into<Option<Operand>>,&Proof),strict:bool)->Self {
        let operands = [a.into(), b.into()];
        let lo = operands[0].as_ref().map_or(ptr::null(), ptr::from_ref);
        let ro = operands[1].as_ref().map_or(ptr::null(), ptr::from_ref);
        unsafe { compare_index_below_proof(lo, a_proof, ro, b_proof, u32::from(strict)) }
    }
    pub(super) fn projected_case(&self, truth: bool, bindings: &BTreeMap<ValueIdentity, Proof>) -> Clause {
        let index = usize::from(truth);
        project_call_clauses(None, &[&self.cases[index]], bindings, true, 2, &self.cases[1 - index], 0, ptr::null()).pop().unwrap()
    }

    pub(super) fn guaranteed_at_call(&self, bindings: &BTreeMap<ValueIdentity, Proof>) -> Self {
        Self::guard(self.projected_case(false, bindings)).negate()
    }

    pub(super) fn guard_at_call(&self, bindings: &BTreeMap<ValueIdentity, Proof>) -> Self {
        // Project actual input relations before forming their complement.
        Self::guard(self.projected_case(true, bindings))
    }
    pub(super) fn active(&self)->bool{self.cases[1].possible()}
    pub(super) fn with_aliases(&self,aliases:&Clause)->Self{
        let common=aliases.required();
        Self{cases:self.cases.each_ref().map(|case|match Clause::both(case,aliases).required(){
            Some(facts)=>Clause::both(case,&Clause::facts(facts.difference(common.as_ref().unwrap()).into_facts())),
            None=>Clause::impossible(),
        })}
    }
    pub(super) fn unconstrained(&self)->bool{self.cases.iter().all(|case|matches!(case.view(),ClauseNode::Facts(facts)if facts.is_empty()))}
    pub(super) fn at_call(&self,bindings:&impl CallBindings)->Self{
        let mut cases=project_call_clauses(None, &self.cases.each_ref(), bindings, true, 0, ptr::null(), 0, ptr::null()).into_iter();
        Self{cases:[cases.next().unwrap(),cases.next().unwrap()]}
    }
    pub(super) fn output_bound(&self,bindings:&OutputBindings)->Self{
        let cases=Clause::output_bounds(&self.cases,bindings);
        Self{cases:std::array::from_fn(|i|cases[i].clone())}
    }
    pub(super) fn assume(&self,path:&Clause,truth:bool)->Clause{Clause::both(path,self.path(truth))}
    pub(super) fn truth_in(&self, path: &Clause) -> Option<bool> {
        match unsafe { native_condition_truth_in(self, path, condition_query) } {
            1 => Some(false),
            2 => Some(true),
            _ => None,
        }
    }
    pub(super) fn mentions(&self, identity: ValueIdentity) -> bool {
        condition_graph::condition_inputs(&self.cases, |input| *input == identity)
    }

    pub(super) fn input_identities(&self) -> BTreeSet<ValueIdentity> {
        let mut inputs = BTreeSet::new();
        condition_graph::condition_inputs(&self.cases, |input| {
            inputs.insert(*input);
            false
        });
        inputs
    }

    pub(super) fn selected(index:ownership::ApplicationIndex,element:usize)->Self{
        let ownership::ApplicationIndex::Value(id,_)=index else{return Self::constant(matches!(index,ownership::ApplicationIndex::Constant(i)if i as usize==element))};
        let n=element as u32;let mut no=Clause::impossible();
        if n!=0{no=Clause::either(&no,&Clause::facts([Fact::Maximum(id, Scalar::U32, Bits::from(n-1))].into()));}
        if n!=u32::MAX{no=Clause::either(&no,&Clause::facts([Fact::Minimum(id, Scalar::U32, Bits::from(n+1))].into()));}
        Self{cases:[no,Clause::selection(index,element)]}
    }
    pub(super) fn logical(self,other:Self,any:bool)->Self{if any{Self{cases:[Clause::both(&self.cases[0],&other.cases[0]),Clause::either(&self.cases[1],&other.cases[1])]}}else{Self{cases:[Clause::either(&self.cases[0],&other.cases[0]),Clause::both(&self.cases[1],&other.cases[1])]}}}
    pub(super) fn boolean_constant(&self) -> Option<bool> {
        match self
            .cases
            .each_ref()
            .map(|case| matches!(case.view(), ClauseNode::Impossible))
        {
            [true, false] => Some(true),
            [false, true] => Some(false),
            _ => None,
        }
    }
    pub fn of(value: &Value) -> Self {
        Self::component(value, 0)
    }
    pub(super) fn range_value(value: &Value, scalar: Scalar, intervals: &[(Bits, Bits)]) -> Self {
        let range = RangeInput::borrowed(&intervals);
        let node = unsafe { declared_range_path(ValueProofSource::borrow(value), &scalar, range) };
        Self::guard(unsafe { Clause::from_raw(node) })
    }

    pub(super) fn floating_range_covers(value: &Value, scalar: Scalar, intervals: &[(Bits, Bits)], path: &Clause) -> bool {
        let source = ValueProofSource::borrow(value);
        let range = RangeInput::borrowed(&intervals);
        let rejected = unsafe { Clause::from_raw(declared_range_path(source, &scalar, range)) }.negate();
        let source = ValueProofSource::borrow(value);
        let observed = unsafe { Clause::from_raw(observed_range_path(source, &scalar)) };
        !rejected.overlaps(&Clause::both(&observed, path))
    }
    fn component(value: &Value, component: usize) -> Self {
        unsafe { capture_cases(ValueProofSource::borrow(value), component) }.into_condition()
    }
    pub(super) fn branch(c: Self, a: Self, b: Self) -> Self {
        unsafe { b_proof_select_condition(&c, &a, &b) }
    }
    pub fn comparison(op: Comparison, a: &Value, b: &Value) -> Self {
        let ln = u32::from(a.ty.is_numeric() || a.ty.is_c_function());
        let rn = u32::from(b.ty.is_numeric() || b.ty.is_c_function());
        unsafe { compare_scalar_proof(op as u32, scalar_comparison_compatible(a, b),
            ValueProofSource::borrow(a), ln, ValueProofSource::borrow(b), rn) }
    }
}

/// 数值区间逐分量计算；资源索引域只沿已证明的无符号关系传递。
impl Value {
    pub(in crate::check) fn requires_float_preserve(&self, component: usize) -> bool {
        unsafe { b_proof_float_preserve_value(ValueProofSource::borrow(self), component) }
    }
}

unsafe extern "C" fn float_arithmetic_origin_below(
    context: *const std::ffi::c_void, left: *const std::ffi::c_void, right: *const std::ffi::c_void, scalar: *const std::ffi::c_void,
) -> bool {
    let builder = unsafe { &*context.cast::<Builder<'_>>() };
    unsafe { builder.integer_below(*left.cast::<ValueIdentity>(), *right.cast::<ValueIdentity>(), *scalar.cast::<Scalar>()) }
}

pub(super) fn math(op: MathOp, args: &[Value]) -> Proof {
    let left = ValueProofSource::borrow(&args[0]);
    let right = ValueProofSource::borrow(args.get(1).unwrap_or(&args[0]));
    let mut out = std::mem::MaybeUninit::<Proof>::uninit();
    unsafe {
        b_proof_math(op as u32, left, u32::from(args.len() > 1), right, out.as_mut_ptr());
        out.assume_init()
    }
}
pub(super) fn arithmetic(builder: &Builder<'_>, op: &str, a: &Value, b: &Value) -> Proof {
    let count = a.regs.len().max(b.regs.len());
    let scalar = a.ty.components[0].0;
    if scalar.is_float() {
        let op_code = match op { "+" => 0, "-" => 1, "*" => 2, "/" => 3, _ => 4 };
        let mut out = std::mem::MaybeUninit::<Proof>::uninit();
        unsafe {
            b_proof_float_arithmetic(
                op_code, scalar as u32, count,
                ValueProofSource::borrow(a), ValueProofSource::borrow(b),
                std::ptr::from_ref(builder).cast(), float_arithmetic_origin_below, out.as_mut_ptr(),
            );
            return out.assume_init();
        }
    }
    let op_code = match op {
        "+" => 0, "-" => 1, "*" => 2, "/" => 3, "%" => 4, "&" => 5, "|" => 6,
        "^" => 7, "<<" => 8, ">>" => 9, "min" => 10, "max" => 11, _ => 12,
    };
    let mut origins = vec![0u8; count];
    let mut out = std::mem::MaybeUninit::<Proof>::uninit();
    let mut proof = unsafe {
        b_proof_integer_arithmetic(
            op_code, op.as_ptr(), op.len(),
            ValueProofSource::borrow(a), ValueProofSource::borrow(b),
            count, origins.as_mut_ptr(), out.as_mut_ptr(),
        );
        out.assume_init()
    };
    for (component, origin) in origins.into_iter().enumerate() {
        let inherited = match origin {
            1 => Some((a, component % a.regs.len())),
            2 => Some((b, component % b.regs.len())),
            _ => None,
        };
        if let Some((value, source)) = inherited {
            let mut exact = value.projected_proof(&[source]);
            unsafe { b_proof_merge_inherited_slot(&mut exact, &proof, component); }
            proof.assign(&[component], count, exact);
        }
    }
    proof
}
pub(super) fn unary(op: UnaryOp, value: &Value) -> Proof {
    let mut out = std::mem::MaybeUninit::<Proof>::uninit();
    unsafe {
        b_proof_unary(op as u32, ValueProofSource::borrow(value), out.as_mut_ptr());
        out.assume_init()
    }
}
pub(super) fn indices_below(domains: &Domains, strict: bool) -> Domains {
    let mut output = Domains::new();
    unsafe { b_domains_below(domains, &mut output, u32::from(strict)); }
    output
}
unsafe extern "C" fn join_proof_extra(left: &mut Proof, right: &Proof, width: usize) {
    left.addresses = address::join_address_identities(&left.addresses, &right.addresses, width, None);
    left.views.resize_empty(width);
    view::join_borrow_components(&mut left.views, &right.views, None);
}
unsafe extern "C" fn program_same_length(ctx: *const std::ffi::c_void, target: usize, other: usize) -> u32 {
    u32::from(unsafe { &*ctx.cast::<ir::Program>() }.same_length(target, other))
}
pub(super) fn known_index_single(
    value: &Value, component: usize, domain: &IndexDomain, limit: u32, upper: Option<Bits>, length: &Value,
) -> bool {
    unsafe { b_proof_known_index_single(
        ValueProofSource::borrow(value), component, domain, limit,
        u32::from(upper.is_some()), upper.unwrap_or(0), ValueProofSource::borrow(length),
    ) != 0 }
}
fn select_aggregate(
    path: &mut Clause, env: &Facts, proof: &Proof, source: &Ty, element: &Ty,
    choices: *mut std::ffi::c_void, fixed: Option<(u32, ownership::ApplicationIndex)>, registers: Option<&[Reg]>,
) -> Proof {
    let (fixed_count, fixed_index) = fixed.map_or((0, ownership::position_index(None)), |(c, i)| (c as usize, ownership::position_index(Some(&i))));
    let (regs, reg_count) = registers.map_or((ptr::null(), 0), |r| (r.as_ptr(), r.len()));
    let mut out = MaybeUninit::<Proof>::uninit();
    *path = condition_graph::with_required_cache(|cache| unsafe {
        Clause::from_raw(b_select_aggregate_facts(
            path.raw(), env, cache, ValueProofSource::proof(proof, source), ValueProofSource::proof(proof, element),
            choices, fixed_count, fixed_index, regs, reg_count, PROOF_FIELD_HOST,
            join_proof_extra, capture_path_environment, out.as_mut_ptr(),
        ))
    });
    unsafe { out.assume_init() }
}
impl Builder<'_> {
    pub(super) fn length_proofs_equal(&self, a: &Proof, b: &Proof) -> bool {
        struct Ctx<'a, 'w> { builder: &'a Builder<'w>, a: &'a Proof, b: &'a Proof, path: Option<RequiredFacts> }
        unsafe extern "C" fn req(ctx: *mut std::ffi::c_void) -> LengthProofPath {
            let s = unsafe { &mut *ctx.cast::<Ctx<'_, '_>>() };
            let ty = Ty::scalar(Scalar::U32);
            let mut env = environment_facts(&s.builder.env);
            env.extend(s.a.facts(&ty));
            env.extend(s.b.facts(&ty));
            s.path = s.builder.path.required_in(&env);
            s.path.as_ref().map_or(LengthProofPath { facts: ptr::null(), roots: ptr::null() },
                |p| LengthProofPath { facts: &p.facts, roots: &p.roots })
        }
        let mut ctx = Ctx { builder: self, a, b, path: None };
        unsafe { b_equal_length_proof_records(a, b, ptr::from_mut(&mut ctx).cast(), req) }
    }

    pub(super) fn lengths_equal(&self, a: &Value, b: &Value) -> bool {
        self.length_proofs_equal(&Proof::capture(a), &Proof::capture(b))
    }
    pub(super) fn observe_integer_binary(&mut self, op: &str, a: &Value, b: &Value, result: &mut Value) {
        let mut facts = Facts::new();
        let result_src = ValueProofSource::borrow(result);
        let result_proof: *mut Proof = &mut result.proof;
        unsafe {
            b_proof_observe_integer_binary_op(
                op.as_ptr(), op.len(), ValueProofSource::borrow(a), ValueProofSource::borrow(b),
                result_src, result_proof, &mut facts,
            );
        }
        if !facts.is_empty() {
            self.path = Clause::observed(&self.path, facts);
        }
    }
    fn integer_below(&self, left: ValueIdentity, right: ValueIdentity, scalar: Scalar) -> bool {
        let environment = environment_facts(&self.env);
        let Some(RequiredFacts { facts, roots }) = self.path.required_in(&environment) else { return false; };
        let mut source = MaybeUninit::<ValueIdentity>::uninit();
        match unsafe { b_relation_source_plan(&facts, &roots, &scalar, &left, &right, source.as_mut_ptr()) } {
            2 => return true,
            1 => {}
            _ => return false,
        }
        let source = unsafe { source.assume_init() };
        let env_sources: Vec<ValueProofSource> = self.env.values().filter_map(|binding| match binding {
            Binding::Value(value) => Some(ValueProofSource::borrow(value)),
            Binding::OwnedValue(owner) => Some(ValueProofSource::borrow(&owner.value)),
            Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => Some(ValueProofSource::proof(&owner.proof, owner.place.ty())),
            _ => None,
        }).collect();
        let mut ranges = RangeStorage::empty();
        if !unsafe { b_proof_integer_below_ranges(&roots, &source, scalar as u32, env_sources.as_ptr(), env_sources.len(), ranges.slot()) } {
            return false;
        }
        let intervals = RangeInput::records(ranges.as_slice(), crate::compiled_facts::ranges::read_record);
        unsafe { b_relation_source_below(&facts, &roots, &scalar, &left, &right, intervals) != 0 }
    }
    pub(super) fn observe_bounds(&mut self, value: &Value) {
        let mut f=Facts::new();unsafe{b_proof_project_facts(&mut f,ValueProofSource::borrow(value),0,value.regs.len(),ptr::null(),1,0);}self.path=Clause::observed(&self.path,f);
    }
    pub(super) fn array_value_proof(
        &mut self, proof: &Proof, array: &Ty, element: &Ty, count: u32,
        index: ownership::ApplicationIndex, registers: &[Reg],
    ) -> Proof {
        if element.components.is_empty() { return Proof::default(); }
        let env = environment_facts(&self.env);
        select_aggregate(&mut self.path, &env, proof, array, element, ptr::null_mut(), Some((count, index)), Some(registers))
    }
    pub(super) fn projected_owned_proof(&mut self, place: &Place, registers: Option<&[Reg]>) -> Option<Proof> {
        let positions = place.owned_positions()?;
        if positions.is_empty() { return None; }
        let (name, source, choices) = self.env.iter().find_map(|(name, binding)| {
            let owner = binding.stored_place()?;
            if matches!(place.storage(), Place::Element { .. }) && !place.overlaps(&owner) { return None; }
            let owner_positions = self.positions(&owner);
            let choices = unsafe { b_collect_owned_choices(
                positions.as_ptr(), positions.len(), owner_positions.as_ptr(), owner_positions.len(),
                ownership::POSITION_VIEW, ownership::position_equal,
            ) };
            (!choices.is_null()).then(|| (name.clone(), owner.ty().clone(), choices))
        })?;
        let env = environment_facts(&self.env);
        let Some((proof, _, _)) = self.env.get_mut(&name).and_then(Binding::proof_storage) else {
            unsafe { b_drop_owned_choices(choices); }
            return None;
        };
        if registers.is_some() {
            let mut needed = vec![0usize; source.components.len()];
            let n = unsafe { b_fill_owned_choice_origins(&mut proof.origins, source.components.len(), choices, self.registers.len(), needed.as_mut_ptr()) };
            self.registers.extend(needed[..n].iter().map(|&c| source.components[c].0));
        }
        Some(select_aggregate(&mut self.path, &env, proof, &source, place.ty(), choices, None, registers))
    }
    pub(super) fn refine_parallel_domain(&mut self) {
        for binding in self.env.values_mut() {
            if let Binding::Data(view) = binding
                && self.program.same_length(view.binding, self.domain)
            {
                view.length.refine(
                    &Ty::scalar(Scalar::U32),
                    0,
                    Fact::Minimum(ValueIdentity::DataLength(self.domain), Scalar::U32, 1),
                );
            }
        }
    }
    pub(super) fn dataset_view(&self, binding: usize, access: Access, whole: bool) -> DatasetView {
        DatasetView {
            binding,
            access,
            whole,
            projection: Vec::new(),
            length: {
                let mut proof = Proof::default().with_identity(ValueIdentity::DataLength(binding));
                for (other, buffer) in self.program.buffers.iter().enumerate() {
                    if self.program.same_length(binding, other) {
                        let related = buffer.count.map_or_else(Proof::default, |n| Proof::unsigned(n,n))
                            .with_domains(Domains::from([IndexDomain::DataLength(other)]))
                            .with_identity(ValueIdentity::DataLength(other));
                        proof.assume_same_length(&related);
                    }
                }
                proof
            },
        }
    }
    pub(super) fn data_length(&mut self, view: &DatasetView) -> Value {
        self.data_length_value(view.binding,view.length.clone())
    }
    pub(super) fn data_length_value(&mut self,binding:usize,proof:Proof)->Value {
        let r=self.reg(Scalar::U32);
        self.code.push(Inst::new(InstKind::Uniform(r,4*(2+binding as u32))));
        Value {
            proof,
            literal: false,
            ty: Ty::scalar(Scalar::U32),
            regs: vec![r],
            uniform: true,
            constant: None,
        }
    }
    pub(super) fn bound_value(&self, value: &mut Value) {
        let env_sources: Vec<ValueProofSource> = self.env.values().filter_map(|binding| match binding {
            Binding::Value(source) => Some(ValueProofSource::borrow(source)),
            _ => None,
        }).collect();
        let global = (!self.in_function && self.global_index != usize::MAX).then(|| {
            self.path_proof(&Ty::scalar(Scalar::U32), self.data_index_proof(self.domain)
                .with_domains(Domains::from([IndexDomain::Data(self.domain)]))
                .with_identity(ValueIdentity::Register(self.global_index)))
        });
        unsafe {
            b_proof_bound_value(
                ValueProofSource::borrow(value), env_sources.as_ptr(), env_sources.len(),
                u32::from(global.is_some()), global.as_ref().map_or(ptr::null(), ptr::from_ref), self.global_index,
            );
        }
    }
    pub(super) fn normalized_element_index(&self, value: &Value) -> Option<IntegerExpression> {
        let input = Clause::facts(Proof::capture(value).facts(&value.ty));
        let path = Clause::both(&self.path, &input);
        let required = path.required_in(&Facts::new())?;
        let id = value.identity();
        let mut out = MaybeUninit::<Selector>::uninit();
        let index = (unsafe { b_relation_selector(&required.facts, &required.roots, &Operand::of(value, 0), &id, true, out.as_mut_ptr()) } != 0)
            .then(|| unsafe { out.assume_init() })?;
        Some(IntegerExpression::selection(index))
    }

    pub(super) fn path_proof(&self, ty: &Ty, proof: Proof) -> Proof { scoped_proof(ty, proof, &self.path, &self.env) }
    fn env_length_sources(&self) -> Vec<ValueProofSource> {
        let mut out = Vec::new();
        for binding in self.env.values() {
            match binding {
                Binding::Value(v) => out.push(ValueProofSource::borrow(v)),
                Binding::Owned(o) | Binding::ViewElement { element: o, .. } => out.push(ValueProofSource::proof(&o.proof, o.place.ty())),
                Binding::OwnedValue(o) => {
                    for d in o.resources() { out.push(ValueProofSource::length(&d.length.proof)); }
                    out.push(ValueProofSource::borrow(&o.value));
                }
                Binding::ApplicationData(d) => out.push(ValueProofSource::length(&d.length.proof)),
                Binding::DataReference(d) => out.push(ValueProofSource::length(&d.length.proof)),
                Binding::Data(DatasetView { length, .. }) | Binding::Tile(TileView { length, .. }) => out.push(ValueProofSource::length(length)),
                _ => {}
            }
        }
        out
    }
    pub(super) fn data_index_proof(&self, binding: usize) -> Proof {
        let count = self.program.buffers[binding].count.unwrap_or_else(|| {
            let sources = self.env_length_sources();
            let scope = self.path.required_in(&environment_facts(&self.env));
            let (facts, roots) = scope.as_ref().map_or((ptr::null(), ptr::null()), |s| (ptr::from_ref(&s.facts), ptr::from_ref(&s.roots)));
            unsafe { b_proof_resource_length_upper(&IndexDomain::Data(binding), u32::MAX, sources.as_ptr(), sources.len(), facts, roots) }
        });
        Proof::unsigned(0, count.saturating_sub(1))
    }
    pub(super) fn index_in(&self, value: &Value, domain: IndexDomain, minimum: u32, selected_length: Option<&Proof>) -> bool {
        let sources = self.env_length_sources();
        let mut limit = minimum;
        if unsafe { b_proof_index_in_fast(
            ValueProofSource::borrow(value), &domain, minimum, selected_length.map_or(ptr::null(), ptr::from_ref),
            sources.as_ptr(), sources.len(), ptr::from_ref(self.program).cast(), program_same_length, &mut limit,
        ) } != 0 { return true; }
        let proof = Proof::capture(value);
        let mut env = environment_facts(&self.env);
        env.extend(proof.facts(&value.ty));
        let mut env = ManuallyDrop::new(env);
        let identity = value.identity();
        unsafe { b_proof_index_in_scoped(
            self.path.raw(), &mut *env, &identity, &domain, limit, &proof,
            selected_length.map_or(ptr::null(), ptr::from_ref), sources.as_ptr(), sources.len(),
        ) != 0 }
    }
    pub(super) fn resource_minimum(&self, domain: IndexDomain, minimum: u32) -> u32 {
        let sources = self.env_length_sources();
        unsafe { b_proof_resource_length_lower(&domain, minimum, sources.as_ptr(), sources.len()) }
    }
    pub(super) fn restore_expression_environment(
        &mut self,
        mut environment: BTreeMap<String, Binding>,
        modified: &BTreeSet<String>,
    ) {
        // 撤回分支内精化；只有未被调用改写的位置能保留首次读取取得的身份。
        let written = effects::modified_owners(&environment, modified);
        for (name, binding) in &mut environment {
            if written.contains(name) {
                continue;
            }
            if let Binding::OwnedValue(owner) = binding
                && let Some(Binding::OwnedValue(current)) = self.env.get(name)
            {
                unsafe { b_proof_merge_missing_origins(&mut owner.value.proof, &current.value.proof, owner.value.ty.components.len()); }
            }
            if let Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } = binding
                && let Some(Binding::Owned(current) | Binding::ViewElement { element: current, .. }) = self.env.get(name)
            {
                unsafe { b_proof_merge_missing_origins(&mut owner.proof, &current.proof, owner.place.ty().components.len()); }
            }
        }
        self.env = environment;
    }
    pub(super) fn residency_path(&self)->Clause{residency_scope(&self.path,&self.env)}
    pub(super) fn condition_truth(&self,condition:&Condition,assuming:Option<&Condition>)->Option<bool>{
        let environment=environment_facts(&self.env);let mut path=self.path.clone();if let Some(assuming)=assuming{path=Clause::both(&path,&assuming.cases[1]);}
        if !Clause::both(&path, &condition.cases[0]).possible_in(&environment) {
            Some(true)
        } else if !Clause::both(&path, &condition.cases[1]).possible_in(&environment) {
            Some(false)
        } else {
            None
        }
    }
    pub(super) fn refine_bounds(&mut self, condition: &SharedCondition, truth: bool) {
        static U32_SCALAR: Scalar = Scalar::U32;
        self.path = Clause::branch(&self.path, condition, truth);
        let environment = environment_facts(&self.env);
        let mut targets = Vec::new();
        for binding in self.env.values_mut() {
            match binding {
                Binding::Value(v) => {
                    let s = ProofScalarRows::borrow(&v.ty);
                    targets.push(BranchTarget { proof: &mut v.proof, scalars: s.records, scalar_stride: s.stride, registers: v.regs.as_ptr(), width: v.regs.len(), mode: 1, eligible: 0, position_register: 0, position_range: ptr::null_mut() });
                }
                Binding::Owned(o) | Binding::ViewElement { element: o, .. } => {
                    let s = ProofScalarRows::borrow(o.place.ty());
                    let width = o.place.ty().components.len();
                    let eligible = u32::from(matches!(o.place.storage(), Place::ApplicationElement { .. }));
                    let (position_register, position_range) = o.place.branch_position().map_or((0, ptr::null_mut()), |(r, p)| (r, ptr::from_mut(p)));
                    targets.push(BranchTarget { proof: &mut o.proof, scalars: s.records, scalar_stride: s.stride, registers: ptr::null(), width, mode: 0, eligible, position_register, position_range });
                }
                Binding::OwnedValue(o) => {
                    let s = ProofScalarRows::borrow(&o.value.ty);
                    targets.push(BranchTarget { proof: &mut o.value.proof, scalars: s.records, scalar_stride: s.stride, registers: ptr::null(), width: o.value.ty.components.len(), mode: 0, eligible: 1, position_register: 0, position_range: ptr::null_mut() });
                    o.resources_mut(&mut |d| {
                        let ds = ProofScalarRows::borrow(&d.length.ty);
                        targets.push(BranchTarget { proof: &mut d.length.proof, scalars: ds.records, scalar_stride: ds.stride, registers: ptr::null(), width: d.length.ty.components.len(), mode: 2, eligible: 1, position_register: 0, position_range: ptr::null_mut() });
                    });
                }
                Binding::ApplicationData(d) => {
                    let s = ProofScalarRows::borrow(&d.length.ty);
                    targets.push(BranchTarget { proof: &mut d.length.proof, scalars: s.records, scalar_stride: s.stride, registers: ptr::null(), width: d.length.ty.components.len(), mode: 2, eligible: 1, position_register: 0, position_range: ptr::null_mut() });
                }
                Binding::Data(v) => targets.push(BranchTarget { proof: &mut v.length, scalars: &U32_SCALAR, scalar_stride: 0, registers: ptr::null(), width: 1, mode: 2, eligible: 1, position_register: 0, position_range: ptr::null_mut() }),
                Binding::Tile(v) => targets.push(BranchTarget { proof: &mut v.length, scalars: &U32_SCALAR, scalar_stride: 0, registers: ptr::null(), width: 1, mode: 2, eligible: 1, position_register: 0, position_range: ptr::null_mut() }),
                _ => {}
            }
        }
        condition_graph::with_required_cache(|cache| unsafe {
            b_refine_branch_targets(&mut self.path, &environment, cache, targets.as_ptr(), targets.len());
        });
    }
    pub(super) fn join_environment_selected(
        &mut self,
        mut other: BTreeMap<String, Binding>,
        when:&owned_presence::Presence,
        choice:&Condition,
    ) {
        let bindings=OutputBindings::new();
        let mut names=[OutputBindings::new(),OutputBindings::new()];
        let mut aliases=[bounds::Clause::default(),bounds::Clause::default()];
        for(name,binding)in &mut self.env {
            let Some((a,_,place))=binding.proof_storage()else{continue};
            let Some((b,_,_))=other.get_mut(name).and_then(Binding::proof_storage)else{continue};
            let ty=place.ty();let width=ty.components.len();
            // Only differing existing identities need an output name; unread values are named at their actual read.
            let components=Proof::fact_components(ty).filter(|&i|
                a.known_identity(i).zip(b.known_identity(i)).is_some_and(|(a,b)|a!=b)
            ).collect::<Vec<_>>();
            if components.is_empty(){continue;}
            let regs=components.iter().map(|&i|{let reg=self.registers.len();self.registers.push(ty.components[i].0);reg}).collect::<Vec<_>>();
            for((proof,alias),names)in [a,b].into_iter().zip(&mut aliases).zip(&mut names){
                let selected=proof.project(&components,width);
                selected.output_bindings(&regs,0,names);
                *alias=bounds::Clause::both(alias,&selected.output_aliases(&regs,&self.registers,&bindings));
                proof.origins.resize(width);
                for(&component,&reg)in components.iter().zip(&regs){proof.origins[component].push(ValueIdentity::Register(reg));}
            }
        }
        for((environment,names),alias)in [&mut self.env,&mut other].into_iter().zip(&names).zip(&mut aliases){
            let slots=environment.values_mut().filter_map(|binding|match binding{
                Binding::Value(value)=>Some(&mut value.proof.conditions),
                binding=>binding.proof_storage().map(|(proof,_,_)|&mut proof.conditions),
            }).collect::<Vec<_>>();
            // The original slot owners remain alive for the shared output walk.
            let cases=slots.iter().flat_map(|slots| slots.iter().flatten())
                .flat_map(|condition| condition.cases.iter().cloned());
            let roots=std::iter::once(alias.clone()).chain(cases).collect::<Vec<_>>();
            let mut bound=bounds::Clause::output_bounds(&roots,names).into_iter();
            *alias=bounds::Clause::both(alias,&bound.next().unwrap());
            for slots in slots {
                for component in 0..slots.len() {
                    if slots[component].is_some() {
                        let cases=std::array::from_fn(|_| bound.next().unwrap());
                        slots.set(component, Some(bounds::Condition { cases }.shared()));
                    }
                }
            }
        }
        if !bounds::Condition::paths(aliases[0].clone(),aliases[1].clone()).unconstrained(){
            self.path=bounds::Clause::both(&self.path,&bounds::Clause::either(&choice.assume(&aliases[0],true),&choice.assume(&aliases[1],false)));
        }
        for (name, binding) in &mut self.env {
            match (binding, other.remove(name).unwrap()) {
                (Binding::Value(a), Binding::Value(b)) => {
                    a.proof.join_condition(&b.proof,a.regs.len(),Some(choice));
                    a.uniform &= b.uniform;
                }
                (Binding::Owned(a), Binding::Owned(b))
                | (Binding::ViewElement { element: a, .. }, Binding::ViewElement { element: b, .. }) => {
                    a.place.join_position_range(&b.place);
                    a.proof
                        .join_condition(&b.proof,a.place.ty().components.len(),Some(choice));
                    a.uniform &= b.uniform;
                }
                (Binding::Data(a), Binding::Data(b)) => a.length.join(&b.length, 1, None),
                (Binding::OwnedValue(a), Binding::OwnedValue(b)) => owned_values::select_aggregate(a, b, when, choice),
                (Binding::ApplicationData(a), Binding::ApplicationData(b)) => owned_values::select_dataset(a, b, when, choice),
                (Binding::Tile(a), Binding::Tile(b)) => a.length.join(&b.length, 1, None),
                _ => {}
            }
        }
    }
    pub(super) fn common_element_proof(&self, source: (usize, u32), words: &[u32],
        writes: Option<&BTreeMap<(u32, u32), Option<Box<Proof>>>>,
    ) -> Option<Proof> {
        let (binding, base) = source;
        let common = self.element_facts?.get(&binding)?;
        let ty = &self.program.buffers[binding].ty;
        let components = words.iter().map(|word| ty.components.iter().position(|(_, at)| *at == base + *word).unwrap()).collect::<Vec<_>>();
        let mut common = common.project(&components, ty.components.len());
        let changed = components.iter().enumerate().filter_map(|(component, &source)| {
            let (scalar, offset) = ty.components[source];
            writes.is_some_and(|writes| writes.keys().any(|&(start, end)|
                u64::from(offset) < u64::from(end) && u64::from(start) < u64::from(offset)+u64::from(scalar.size()))).then_some(component)
        }).collect::<Vec<_>>();
        common.forget_value(&changed, words.len());
        Some(common.element_facts(|target| self.data_index_proof(target)
            .with_domains(Domains::from([IndexDomain::Data(target)]))))
    }
    // A reduction sums distinct elements, not repeated copies of one identity.
    pub(super) fn tile_sum(&self, tile: usize, words: &[u32], input: &Proof, ty: &Ty, length: &Proof) -> Proof {
        struct Ctx<'a, 'w> { builder: &'a Builder<'w>, tile: usize, words: &'a [u32] }
        unsafe extern "C" fn nonzero_cb(ctx: *const std::ffi::c_void, component: usize, maximum: u32) -> TileNonzeroOption {
            let s = unsafe { &*ctx.cast::<Ctx<'_, '_>>() };
            match s.builder.tile_nonzero_count(s.tile, s.words[component], maximum) {
                Some(value) => TileNonzeroOption { present: 1, value },
                None => TileNonzeroOption { present: 0, value: 0 },
            }
        }
        let ctx = Ctx { builder: self, tile, words };
        let scalars = ty.components.as_ptr().cast::<u8>().wrapping_add(offset_of!((Scalar, u32), 0)).cast();
        let mut out = std::mem::MaybeUninit::<Proof>::uninit();
        unsafe {
            b_proof_tile_sum(input, length, scalars, size_of::<(Scalar, u32)>(), ty.components.len(),
                ptr::from_ref(&ctx).cast(), nonzero_cb, out.as_mut_ptr());
            out.assume_init()
        }
    }
    fn tile_nonzero_count(&self, tile: usize, word: u32, maximum: u32) -> Option<u32> {
        let TileOrigin::Published(value) = &self.tiles[tile].source else { return None; };
        let TileWidth::Fixed(width) = self.tiles[tile].width else { return None; };
        let component = value.ty.components.iter().position(|(_, at)| *at == word).unwrap();
        let condition = Condition::component(value, component);
        let Some(RequiredFacts { facts, roots }) = condition.cases[1].required_in(&Facts::new()) else {
            return Some(0);
        };
        let mut out = 0u32;
        (unsafe { b_tile_nonzero_bound(&facts, &roots, &ValueIdentity::Register(self.global_index), width, maximum, &mut out) } != 0)
            .then_some(out)
    }
    pub(super) fn common_tile_proof(&self, tile: usize, words: &[u32]) -> Option<Proof> {
        match &self.tiles[tile].source {
            TileOrigin::Input { binding, word, .. } =>
                self.common_element_proof((*binding, *word), words, None),
            TileOrigin::Published(value) if self.tiles[tile].access == Access::Value => {
                let indices: Vec<usize> = words.iter().map(|word| value.ty.components.iter().position(|(_, byte)| byte == word).unwrap()).collect();
                Some(Proof::published_tile_proof(value, &indices, |binding| {
                    self.data_index_proof(binding).with_domains(Domains::from([IndexDomain::Data(binding)]))
                }))
            }
            _ => None,
        }
    }
    pub(super) async fn read_owned_proof(&mut self, place: &Place, regs: &[Reg], reads: &[(usize,usize)]) -> Result<(Proof, bool, bool)> {
        let (snapshots,common)=match place {
            Place::ApplicationElement{..}=>{
                let snapshots = regs.iter().copied().map(self.application_read_snapshots()).collect::<Vec<_>>();
                let common=unsafe { self.world.call(self.application_element_proof(place,&snapshots,reads)).await }?;(snapshots,common)
            },
            _=>(Vec::new(),None),
        };
        let mut stored = None;
        for binding in self.env.values_mut() {
            let Some((proof, uniform, owner)) = binding.proof_storage() else {
                continue;
            };
            let Some(components) = place.components_in(&owner) else {
                continue;
            };
            let width = owner.ty().components.len();
            proof.origins.resize(width);
            for (target,(component,reg)) in components.iter().zip(regs).enumerate() {
                if proof.origins[*component].is_empty() {
                    proof.origins[*component].push(ValueIdentity::Register(*reg));
                    if let Some(common)=&common{proof.set_view_borrow(*component,common.view_borrow(target));}
                }
            }
            stored = Some((proof.project(&components, width), *uniform));
            break;
        }
        let mut known=stored.is_some();
        let mut projected=|this:&mut Self|{
            let proof=this.projected_owned_proof(place,Some(regs));
            known|=proof.is_some();
            proof.unwrap_or_default()
        };
        let (mut proof, uniform) = match place {
            Place::ApplicationElement { .. } => {
                let mut proof = match (stored, common) {
                    (Some((mut proof, _)), Some(common)) => {
                        proof.constrain_common_ranges(&common, regs.len());
                        proof
                    }
                    (Some((proof, _)), None) | (None, Some(proof)) => proof,
                    (None, None) => projected(self),
                };
                proof.origins.bind_registers(&snapshots, regs.len(), origin_store::RegisterOriginOrder::Primary);
                (self.path_proof(place.ty(), proof), false)
            }
            Place::Element { binding, words, .. } => {
                let (mut proof, uniform) = match stored {
                    Some(stored) => stored,
                    None => (projected(self), false),
                };
                if let Some(common) = self.common_element_proof((*binding, 0), words, self.memory_regions.get(binding).map(|(_, writes)| writes)) {
                    proof.constrain_common_ranges(&common, regs.len());
                }
                proof.origins.resize(regs.len());
                let mut snapshot = self.application_read_snapshots();
                for (origins, reg) in proof.origins.iter_mut().zip(regs) {
                    if origins.is_empty() {
                        origins.push(ValueIdentity::Register(snapshot(*reg)));
                    }
                }
                (self.path_proof(place.ty(), proof), uniform)
            }
            _ => match stored {
                Some(stored) => stored,
                None => (projected(self), false),
            },
        };
        if let Place::TileElement { tile, words, .. } = place
            && let Some(common) = self.common_tile_proof(*tile, words)
        {
            proof.constrain_common_ranges(&common, regs.len());
        }
        Ok((proof, uniform, known))
    }
    pub(super) async fn update_application_contents(
        &mut self, data: &application::DataReference, changed: &[u32], update: application::ElementUpdate<'_>,
    ) -> Result<()> {
        use std::ffi::c_void;

        #[derive(Default)]
        #[repr(C)]
        struct WriteSpan { items: *const c_void, count: usize }

        impl WriteSpan {
            fn from_slice<T>(items: &[T]) -> Self {
                Self { items: items.as_ptr().cast(), count: items.len() }
            }
        }

        #[derive(Default)]
        #[repr(C)]
        struct WriteSlot { sources: WriteSpan, words: WriteSpan, width: usize, present: u32 }

        #[repr(C)]
        struct Host {
            context: *mut c_void,
            next: unsafe extern "C" fn(*mut c_void) -> WriteSlot,
            forget: unsafe extern "C" fn(*mut c_void, *const usize, usize, usize),
        }

        struct Scan<'a> {
            slots: std::collections::btree_map::ValuesMut<'a, String, Binding>,
            current: Option<(&'a mut Proof, &'a mut bool)>,
        }

        unsafe extern "C" fn next(context: *mut c_void) -> WriteSlot {
            let scan = unsafe { &mut *context.cast::<Scan<'_>>() };
            for binding in scan.slots.by_ref() {
                let Some((proof, uniform, owner)) = binding.proof_storage_ref() else { continue; };
                let Place::ApplicationElement { sources, words, .. } = owner.storage() else { continue; };
                scan.current = Some((proof, uniform));
                return WriteSlot {
                    sources: WriteSpan::from_slice(sources), words: WriteSpan::from_slice(words),
                    width: owner.ty().components.len(), present: 1,
                };
            }
            WriteSlot::default()
        }

        unsafe extern "C" fn forget(context: *mut c_void, components: *const usize, count: usize, width: usize) {
            let scan = unsafe { &mut *context.cast::<Scan<'_>>() };
            let (proof, uniform) = scan.current.take().unwrap();
            proof.forget_value(unsafe { std::slice::from_raw_parts(components, count) }, width);
            *uniform = false;
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.source_writes::forget_application_writes"]
            fn forget_application_writes(sources: WriteSpan, changed: WriteSpan, host: Host);
        }

        unsafe { self.world.call(self.update_application_elements(
            &data.sources, &view::resource_borrow(&data.data), changed, update,
        )).await }?;
        let mut scan = Scan { slots: self.env.values_mut(), current: None };
        let host = Host { context: std::ptr::from_mut(&mut scan).cast(), next, forget };
        unsafe { forget_application_writes(WriteSpan::from_slice(&data.sources), WriteSpan::from_slice(changed), host) };
        Ok(())
    }
    pub(super) async fn assign_owned_proof(&mut self, place: &Place, fresh: Proof, uniform: bool)->Result<()> {
        if let Place::ApplicationElement{sources,resource,words,index_value,index_range,..}=place {unsafe { self.world.call(self.update_application_elements(sources,resource,words,application::ElementUpdate::Element{proof:&fresh,index:Some((*index_value,*index_range)),when:None})).await }?;}
        if let Place::Indexed{locations,..}=place && let Place::ApplicationElement{sources,resource,..}=place.storage() {
            for(component,position)in locations.iter().enumerate(){
                let mut selected=BTreeSet::new();owned_borrows::positions(position,&mut selected);
                let proof=fresh.project(&[component],place.ty().components.len());
                for position in selected{let Position::Borrowed(_,_,word)=position else{unreachable!()};unsafe { self.world.call(self.update_application_elements(sources,resource,&[word],application::ElementUpdate::Element{proof:&proof,index:None,when:None})).await }?;}
            }
        }
        let positions=if place.ty().contains_borrows(){self.positions(place)}else{Vec::new()};
        let owners:BTreeMap<_,_>=self.env.iter().filter_map(|(name,binding)| {
            let owner=binding.stored_place()?;
            owner.ty().contains_borrows().then(||(name.clone(),self.positions(&owner)))
        }).collect();
        for (name,binding) in &mut self.env {
            let modified = {
                let Some((proof, state, owner)) = binding.proof_storage() else {
                    continue;
                };
                if let Some(components) = place.components_in(&owner) {
                    proof.assign(&components, owner.ty().components.len(), fresh.clone());
                    *state = uniform;
                    true
                } else if let Place::Indexed { base, .. } = place
                    && let Some(components) = base.components_in(&owner)
                {
                    proof.forget_value(&components, owner.ty().components.len());
                    if let Some(owner)=owners.get(name) {proof.assign_view_borrows(&positions,owner,&fresh);}
                    *state = false;
                    true
                } else if place.overlaps(&owner) {
                    let components: Vec<_> = match (place.storage(), &owner) {
                        (
                            Place::ApplicationElement { words, .. },
                            Place::ApplicationElement { words: root, .. },
                        ) => root
                            .iter()
                            .enumerate()
                            .filter_map(|(i, word)| words.contains(word).then_some(i))
                            .collect(),
                        _ => (0..owner.ty().components.len()).collect(),
                    };
                    proof.forget_value(&components, owner.ty().components.len());
                    if let Some(owner)=owners.get(name) {proof.assign_view_borrows(&positions,owner,&fresh);}
                    *state = false;
                    true
                } else {
                    false
                }
            };
            if modified && let Binding::OwnedValue(owner) = binding {
                owner.value.constant = None;
            }
        }
        Ok(())
    }
}

// 所有逻辑分量及其两个结果共享节点表；编码不受 Arc 的物理共享方式影响。



pub(super) fn scoped_proof(ty: &Ty, proof: Proof, path: &Clause, env: &BTreeMap<String, Binding>) -> Proof {
    proof_scope(path, env)(ty, proof)
}

pub(super) fn proof_scope(path: &Clause, env: &BTreeMap<String, Binding>) -> impl Fn(&Ty, Proof) -> Proof + use<> {
    let environment = environment_facts(env);
    apply_proof_scope(path.required_in(&environment))
}

pub(super) async fn memory_proof_scope(
    path: &Clause, device: Option<&crate::compiler::GraphDevice>,
) -> std::io::Result<impl Fn(&Ty, Proof) -> Proof + use<>> {
    let environment = Facts::new();
    let scope = if let Some(device) = device {
        condition_graph::required_on_device(path, &environment, device).await?
    } else {
        condition_graph::required(path, &environment)
    };
    Ok(apply_proof_scope(scope))
}

fn apply_proof_scope(scope: Option<RequiredFacts>) -> impl Fn(&Ty, Proof) -> Proof {
    move |ty, mut proof| {
        if let Some(RequiredFacts { facts, roots }) = &scope {
            proof.extend_equalities(roots);
            unsafe { b_apply_scope_proof(ProofScalarRows::borrow(ty), ty.components.len(), facts, &mut proof) };
        }
        proof
    }
}

pub(super) fn residency_scope(path: &Clause, environment: &BTreeMap<String, Binding>) -> Clause {
    Clause::both(path, &Clause::facts(environment_facts(environment)))
}
