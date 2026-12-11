//! 资源位置属于函数的静态访问合同；逻辑输入路径不成为运行期状态。
use super::*;
pub(super) use crate::codec::contracts::resources::{Input, OutputKind, Part, PartRows};
use crate::codec::contracts::resources::{OrderedTree, Requirements, residency::{self as wire, OutputOps, ProofMapOps, ResidencyName}};

pub(super) type Output = wire::Output<bounds::Proof>;
pub(super) type Residency = wire::Residency<Output>;
pub(super) type Arguments = wire::Arguments<bounds::Proof>;
pub(super) type SharedArguments = wire::SharedArguments<bounds::Proof>;
pub(super) type Call = wire::Call<bounds::Proof>;
pub(super) type Contract = wire::Contract<bounds::Proof>;
type ProofMap = wire::ProofMap<bounds::Proof>;
use returns::Returned;
use std::{ffi::c_void, mem::MaybeUninit, ptr, sync::Arc};

type Borrowed = *const c_void;
type Context = *mut c_void;
type AppendFn = unsafe extern "C" fn(Context, Borrowed, u64);

pub(super) const fn output_ops() -> OutputOps { OutputOps::for_analysis::<Output>() }
const fn proof_ops() -> ProofMapOps { OutputOps::for_proof_analysis::<bounds::Proof>() }

impl bounds::CallBindings for ProofMap {
    fn input(&self, id: ValueIdentity) -> Option<bounds::CallInput<'_>> {
        self.get(&id).map(bounds::CallInput::Proof)
    }
}

fn part_from_binding(index: bounds::Selector, bindings: &ProofMap) -> Part {
    if let bounds::Selector::Direct(bounds::Operand::Value(id)) = index
        && let Some(proof) = bindings.get(&id)
    {
        if let Some((value, _)) = proof.known_integer_component(Scalar::U32, 0) {
            return Part::selected(Some(bounds::Selector::Direct(bounds::Operand::Constant(Scalar::U32, value))));
        }
        if matches!(id, ValueIdentity::ElementIndex(_))
            && let Some(index) = proof.domains(0).iter().find_map(|domain| match *domain {
                IndexDomain::Computed(expression) => expression.selector(),
                _ => None,
            })
        {
            return Part::selected(Some(index));
        }
    }
    Part::selected(index.at_call(bindings))
}

#[repr(C)]
struct ResidencyCoreOps {
    possible: unsafe extern "C" fn(Borrowed) -> u32,
    overlaps: unsafe extern "C" fn(Borrowed) -> u32,
    shared_args_tree: unsafe extern "C" fn(Borrowed) -> Borrowed,
    wrap_shared_args: unsafe extern "C" fn(Context, Context),
    clone_shared_args: unsafe extern "C" fn(Borrowed, Context),
    drop_shared_args: unsafe extern "C" fn(Context),
}

#[repr(C)]
struct ResidencyProofOps {
    identity_of: unsafe extern "C" fn(Borrowed, Context),
    scope_indices: unsafe extern "C" fn(Borrowed, u64, Context),
    at_call: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    substitute: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    output_bound: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    numeric_facts: unsafe extern "C" fn(Borrowed, Context),
    element_from_part: unsafe extern "C" fn(Borrowed, Context),
    part_bind: unsafe extern "C" fn(Borrowed, Borrowed, u32, Context),
    known_id: unsafe extern "C" fn(Borrowed, Context) -> u32,
    unnamed_affine: unsafe extern "C" fn(Borrowed) -> u32,
    with_identity: unsafe extern "C" fn(Context, Borrowed),
    scalar_ids: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Borrowed)),
    write_bytes: unsafe extern "C" fn(Borrowed, Context, AppendFn),
}

#[repr(C)]
struct ResidencyCondOps {
    scalar_ids: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Borrowed)),
    at_call: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    substitute_indices: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    with_aliases: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    projected_true: unsafe extern "C" fn(Borrowed, Borrowed) -> Context,
    guard_at_call: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    record_id: unsafe extern "C" fn(Context, Borrowed),
    buf_append: AppendFn,
}

#[repr(C)]
struct ResidencyHost {
    output: OutputOps,
    proof: ProofMapOps,
    core: ResidencyCoreOps,
    proofs: ResidencyProofOps,
    conds: ResidencyCondOps,
}

#[repr(C)]
struct ContractView { required: Borrowed, calls: Borrowed, call_count: u64 }

#[repr(C)]
struct ResidencyQueryEnv {
    call_size: usize,
    lookup_outputs: unsafe extern "C" fn(Borrowed, crate::names::Bytes, Borrowed) -> Borrowed,
    lookup_contract: unsafe extern "C" fn(Borrowed, crate::names::Bytes) -> ContractView,
    string_bytes: unsafe extern "C" fn(Borrowed) -> crate::names::Bytes,
    string_clone: unsafe extern "C" fn(Borrowed, Context),
    string_from_bytes: unsafe extern "C" fn(crate::names::Bytes, Context),
    string_drop: unsafe extern "C" fn(Context),
    format_part_path: unsafe extern "C" fn(Borrowed, Context, AppendFn),
    emit_diagnostic: unsafe extern "C" fn(Context, u32, crate::names::Bytes),
    output_source: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed) -> Context,
    encode_output_raw: unsafe extern "C" fn(Borrowed, Context, Borrowed),
    encode_query_bindings: unsafe extern "C" fn(Borrowed, Context, Borrowed),
    encode_canonical_output_key: unsafe extern "C" fn(Borrowed, Borrowed, Context, Borrowed, Borrowed),
    resolve_source_active: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, *mut Context, u32, Borrowed, Borrowed) -> u32,
    argument_value: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed, Context) -> Context,
    bind_arguments: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed, Context, Borrowed, Borrowed),
    _unused_run_query: Borrowed,
}

#[repr(C)]
struct ResidencyTfFns {
    scoped_indices: unsafe extern "C" fn(Borrowed, u64, Borrowed, Context),
    path_selection: unsafe extern "C" fn(Borrowed, u64, Borrowed, Context),
    at_call: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed) -> Context,
    loop_input_bindings: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    encode_value_key: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context, Borrowed, Borrowed),
    encode_call_key: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context, Borrowed, Borrowed, Borrowed),
    consume_frame: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed, Context, Context, Context, Borrowed, Borrowed, Borrowed) -> u32,
    build_child: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed, Borrowed, Borrowed) -> Context,
    run_query: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed, Context, Context, Context, Borrowed, Borrowed, Borrowed) -> u32,
    project_loop_reqs: unsafe extern "C" fn(Context, Borrowed, Borrowed, Borrowed, Borrowed),
}

unsafe extern "C" fn proof_identity_of(id: Borrowed, out: Context) {
    unsafe { out.cast::<bounds::Proof>().write(bounds::Proof::default().with_identity(*id.cast::<ValueIdentity>())) };
}
unsafe extern "C" fn proof_scope_indices(proof: Borrowed, depth: u64, out: Context) {
    unsafe { out.cast::<bounds::Proof>().write((&*proof.cast::<bounds::Proof>()).scope_element_indices(depth as usize)) };
}
unsafe extern "C" fn proof_at_call(proof: Borrowed, bindings: Borrowed, out: Context) {
    let map = unsafe { &*bindings.cast::<ProofMap>() }.to_btree();
    unsafe { out.cast::<bounds::Proof>().write((&*proof.cast::<bounds::Proof>()).at_call(&map)) };
}
unsafe extern "C" fn proof_substitute(proof: Borrowed, indices: Borrowed, out: Context) {
    let map = unsafe { &*indices.cast::<ProofMap>() }.to_btree();
    unsafe { out.cast::<bounds::Proof>().write((&*proof.cast::<bounds::Proof>()).substitute_values(&map)) };
}
unsafe extern "C" fn proof_output_bound(proof: Borrowed, bindings: Borrowed, out: Context) {
    unsafe { out.cast::<bounds::Proof>().write((&*proof.cast::<bounds::Proof>()).output_bound(&*bindings.cast::<bounds::OutputBindings>())) };
}
unsafe extern "C" fn proof_numeric_facts(proof: Borrowed, out: Context) {
    unsafe { out.cast::<bounds::Proof>().write((&*proof.cast::<bounds::Proof>()).numeric_facts()) };
}
unsafe extern "C" fn proof_element_from_part(part: Borrowed, out: Context) {
    let proof = match unsafe { &*part.cast::<Part>() }.selector() {
        Some(bounds::Selector::Direct(index)) => bounds::Proof::element_operand(index, (0, u32::MAX)),
        Some(index @ bounds::Selector::Affine { .. }) =>
            bounds::Proof::default().with_domains(Domains::from([IndexDomain::Computed(bounds::IntegerExpression::selection(index))])),
        _ => bounds::Proof::default(),
    };
    unsafe { out.cast::<bounds::Proof>().write(proof) };
}
unsafe extern "C" fn part_bind(bindings: Borrowed, part: Borrowed, mode: u32, out: Context) {
    let part = unsafe { &*part.cast::<Part>() };
    let map = unsafe { &*bindings.cast::<ProofMap>() };
    let mapped = match part.selector() {
        Some(index) if mode == 0 || index.identity().is_some_and(|id| map.get(&id).is_some()) => part_from_binding(index, map),
        _ => part.clone(),
    };
    unsafe { out.cast::<Part>().write(mapped) };
}
unsafe extern "C" fn proof_known_id(proof: Borrowed, out: Context) -> u32 {
    let proof = unsafe { &*proof.cast::<bounds::Proof>() };
    let Some(id) = proof.known_identity(0) else { return 0; };
    unsafe { out.cast::<ValueIdentity>().write(id) };
    if proof.origins.len() == 1 { 2 } else { 1 }
}
unsafe extern "C" fn proof_unnamed_affine(proof: Borrowed) -> u32 {
    let proof = unsafe { &*proof.cast::<bounds::Proof>() };
    u32::from(proof.known_identity(0).is_none()
        && matches!(proof.index_expression().and_then(bounds::IntegerExpression::selector), Some(bounds::Selector::Affine { .. })))
}
unsafe extern "C" fn proof_with_identity(slot: Context, id: Borrowed) {
    let proof = unsafe { &mut *slot.cast::<bounds::Proof>() };
    *proof = std::mem::take(proof).with_identity(unsafe { *id.cast::<ValueIdentity>() });
}
unsafe extern "C" fn proof_scalar_ids(proof: Borrowed, ctx: Context, record: unsafe extern "C" fn(Context, Borrowed)) {
    for id in unsafe { &*proof.cast::<bounds::Proof>() }.scalar_identities() {
        unsafe { record(ctx, ptr::from_ref(&id).cast()) };
    }
}
unsafe extern "C" fn proof_write_bytes(proof: Borrowed, buf: Context, append: AppendFn) {
    let bytes = crate::module::codec::Encode::bytes(unsafe { &*proof.cast::<bounds::Proof>() });
    unsafe { append(buf, bytes.as_ptr().cast(), bytes.len() as u64) };
}
unsafe extern "C" fn cond_scalar_ids(cond: Borrowed, ctx: Context, record: unsafe extern "C" fn(Context, Borrowed)) {
    for id in unsafe { &*cond.cast::<bounds::Condition>() }.scalar_identities() {
        unsafe { record(ctx, ptr::from_ref(&id).cast()) };
    }
}
unsafe extern "C" fn cond_at_call(bindings: Borrowed, cond: Borrowed, out: Context) {
    unsafe { out.cast::<bounds::Condition>().write((&*cond.cast::<bounds::Condition>()).at_call(&*bindings.cast::<ProofMap>())) };
}
unsafe extern "C" fn cond_substitute_indices(indices: Borrowed, cond: Borrowed, out: Context) {
    let map = unsafe { &*indices.cast::<ProofMap>() }.to_btree();
    unsafe { out.cast::<bounds::Condition>().write((&*cond.cast::<bounds::Condition>()).substitute_index_values(&map)) };
}
unsafe extern "C" fn cond_with_aliases(cond: Borrowed, aliases: Borrowed, out: Context) {
    unsafe { out.cast::<bounds::Condition>().write((&*cond.cast::<bounds::Condition>()).with_aliases(&*aliases.cast::<bounds::Clause>())) };
}
unsafe extern "C" fn cond_projected_true(bindings: Borrowed, cond: Borrowed) -> Context {
    let map = unsafe { &*bindings.cast::<ProofMap>() }.to_btree();
    unsafe { &*cond.cast::<bounds::Condition>() }.projected_case(true, &map).into_raw()
}
unsafe extern "C" fn cond_guard_at_call(bindings: Borrowed, cond: Borrowed, out: Context) {
    let map = unsafe { &*bindings.cast::<ProofMap>() }.to_btree();
    unsafe { out.cast::<bounds::Condition>().write((&*cond.cast::<bounds::Condition>()).guard_at_call(&map)) };
}
unsafe extern "C" fn lookup_outputs_cb(outputs: Borrowed, name: crate::names::Bytes, kind: Borrowed) -> Borrowed {
    unsafe { &*outputs.cast::<Outputs>() }
        .get(unsafe { name.text() })
        .and_then(|map| map.get(unsafe { &*kind.cast::<OutputKind>() }))
        .map_or(ptr::null(), |paths| ptr::from_ref(&paths.0).cast())
}
unsafe extern "C" fn lookup_contract_cb(known: Borrowed, name: crate::names::Bytes) -> ContractView {
    let contract = unsafe { &*known.cast::<super::native_function::ResidencyContracts<'_>>() }.get(unsafe { name.text() });
    ContractView { required: ptr::from_ref(&contract.required).cast(), calls: contract.calls.as_ptr().cast(), call_count: contract.calls.len() as u64 }
}
unsafe extern "C" fn string_bytes_cb(text: Borrowed) -> crate::names::Bytes {
    crate::names::Bytes::new(unsafe { &*text.cast::<String>() })
}
unsafe extern "C" fn string_clone_cb(src: Borrowed, dst: Context) {
    unsafe { dst.cast::<String>().write((&*src.cast::<String>()).clone()) };
}
unsafe extern "C" fn string_from_bytes_cb(bytes: crate::names::Bytes, dst: Context) {
    unsafe { dst.cast::<String>().write(bytes.text().to_owned()) };
}
unsafe extern "C" fn string_drop_cb(text: Context) {
    unsafe { ptr::drop_in_place(text.cast::<String>()) };
}
unsafe extern "C" fn format_part_path_cb(input: Borrowed, out_buf: Context, append: AppendFn) {
    let text = format!("{:?}", unsafe { &*input.cast::<Input>() }.fields);
    unsafe { append(out_buf, text.as_ptr().cast(), text.len() as u64) };
}

const HOST: ResidencyHost = ResidencyHost {
    output: output_ops(),
    proof: proof_ops(),
    core: ResidencyCoreOps {
        possible: compare_possible, overlaps: visit_path_overlaps,
        shared_args_tree: wire::shared_args_tree::<bounds::Proof>,
        wrap_shared_args: wire::wrap_shared_args::<bounds::Proof>,
        clone_shared_args: wire::clone_shared_args::<bounds::Proof>,
        drop_shared_args: wire::drop_shared_args::<bounds::Proof>,
    },
    proofs: ResidencyProofOps {
        identity_of: proof_identity_of, scope_indices: proof_scope_indices,
        at_call: proof_at_call, substitute: proof_substitute, output_bound: proof_output_bound,
        numeric_facts: proof_numeric_facts, element_from_part: proof_element_from_part,
        part_bind, known_id: proof_known_id, unnamed_affine: proof_unnamed_affine,
        with_identity: proof_with_identity, scalar_ids: proof_scalar_ids, write_bytes: proof_write_bytes,
    },
    conds: ResidencyCondOps {
        scalar_ids: cond_scalar_ids, at_call: cond_at_call, substitute_indices: cond_substitute_indices,
        with_aliases: cond_with_aliases, projected_true: cond_projected_true,
        guard_at_call: cond_guard_at_call, record_id: residency_record_element_id,
        buf_append: residency_buf_append,
    },
};

const ENV: ResidencyQueryEnv = ResidencyQueryEnv {
    call_size: std::mem::size_of::<Call>(),
    lookup_outputs: lookup_outputs_cb, lookup_contract: lookup_contract_cb,
    string_bytes: string_bytes_cb, string_clone: string_clone_cb,
    string_from_bytes: string_from_bytes_cb, string_drop: string_drop_cb,
    format_part_path: format_part_path_cb, emit_diagnostic: record_body_diagnostic,
    output_source: residency_output_source_v2, encode_output_raw: residency_encode_output_raw,
    encode_query_bindings: residency_encode_query_bindings,
    encode_canonical_output_key: residency_encode_canonical_output_key,
    resolve_source_active: residency_resolve_source_active_v2,
    argument_value: residency_argument_value, bind_arguments: residency_bind_arguments_v2,
    _unused_run_query: ptr::null(),
};

const TFS: ResidencyTfFns = ResidencyTfFns {
    scoped_indices: residency_scoped_indices, path_selection: residency_path_selection,
    at_call: residency_at_call_v2, loop_input_bindings: residency_loop_input_bindings,
    encode_value_key: residency_encode_query_value_key, encode_call_key: residency_encode_query_call_key,
    consume_frame: residency_consume_frame_reqs, build_child: residency_build_child_call,
    run_query: residency_run_query_v2, project_loop_reqs: residency_project_loop_reqs_v2,
};

impl Input {
    pub(super) fn depth(&self) -> usize { PartRows::depth_of(&self.fields) }
    pub(super) fn family(&self) -> Self { Self { parameter: self.parameter, fields: PartRows::project_parts(&self.fields, 0, 0).0 } }
    pub(super) fn model(&self) -> Self { Self { parameter: self.parameter, fields: PartRows::project_parts(&self.fields, 1, 0).0 } }
}

impl Residency {
    pub fn parameter(parameter: usize) -> Self { Self::input(Input::new(parameter)) }
    pub(super) fn selected(when: owned_presence::Presence, yes: Self, no: Self) -> Self {
        Self::conditional(when.condition(), yes, no)
    }
    pub(super) fn conditional(when: bounds::Condition, yes: Self, no: Self) -> Self {
        unsafe { Self::from_raw(build_residency_conditional(ptr::from_ref(&when).cast(), yes.raw(), no.raw(), output_ops(), compare_possible)) }
    }
    pub fn join(&mut self, other: &Self) {
        unsafe { join_residency_into(self.raw_slot_mut(), other.raw(), output_ops(), compare_possible) };
    }
    pub(super) fn under(&self, path: &bounds::Clause) -> Self {
        unsafe { Self::from_raw(residency_under(self.raw(), ptr::from_ref(path).cast(), output_ops(), compare_possible)) }
    }
    pub(super) fn project(&self, fields: &[Part], selection: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        let sel = ProofMap::from_btree(selection);
        unsafe { Self::from_raw(residency_project_v2(self.raw(), fields.as_ptr().cast(), fields.len() as u64, ptr::from_ref(&sel).cast(), ptr::from_ref(&HOST).cast())) }
    }
    pub(super) fn at_call(&self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        let map = ProofMap::from_btree(bindings);
        unsafe { Self::from_raw(residency_at_call_v2(self.raw(), ptr::from_ref(&map).cast(), ptr::from_ref(&HOST).cast())) }
    }
    pub(super) fn with_aliases(&self, aliases: &bounds::Clause) -> Self {
        unsafe { Self::from_raw(residency_with_aliases_v2(self.raw(), ptr::from_ref(aliases).cast(), ptr::from_ref(&HOST).cast())) }
    }
    pub(super) fn output_bound(&self, bindings: &bounds::OutputBindings) -> Self {
        unsafe { Self::from_raw(residency_output_bound_v2(self.raw(), ptr::from_ref(bindings).cast(), ptr::from_ref(&HOST).cast())) }
    }
    pub(super) fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        let map = ProofMap::from_btree(indices);
        unsafe { Self::from_raw(residency_element_indices_v2(self.raw(), ptr::from_ref(&map).cast(), ptr::from_ref(&HOST).cast())) }
    }
    pub(super) fn scope_indices(&self, depth: usize, bound: usize) -> Self {
        unsafe { Self::from_raw(residency_scope_indices_v2(self.raw(), depth as u64, bound as u64, ptr::from_ref(&HOST).cast())) }
    }
    fn bind_into(&self, arguments: &Arguments, result: &mut Self, materialize: bool) -> bool {
        unsafe { residency_bind_v2(ptr::from_ref(arguments).cast(), self.raw(), u32::from(materialize), result.raw_slot_mut(), ptr::from_ref(&HOST).cast()) != 0 }
    }
    pub(super) fn bind(&self, arguments: &Arguments) -> Option<Self> {
        let mut result = Self::absent();
        self.bind_into(arguments, &mut result, true).then_some(result)
    }
}

pub(super) struct SourceCall {
    pub call: Call,
    pub source: Source,
    pub span: Span,
}
#[derive(Default)]
pub(super) struct Inputs {
    pub calls: Vec<SourceCall>,
    pub uses: Vec<Use>,
}

impl Inputs {
    pub(super) fn known_at(&self, value: &Residency, target: Target, path: &bounds::Clause) -> bool {
        let payload = std::mem::align_of::<Use>();
        unsafe {
            residency_known_at(
                value.raw(), target, ptr::from_ref(path).cast(),
                self.uses.as_ptr().cast(), self.uses.len(), std::mem::size_of::<Use>(),
                payload, payload + std::mem::size_of::<Residency>(),
                payload + std::mem::size_of::<Residency>() + std::mem::size_of::<bounds::Clause>(),
                output_ops(), compare_possible,
            ) != 0
        }
    }
    pub fn require(&mut self, value: &Residency, target: Target, source: &Source, span: Span, path: &bounds::Clause) -> bool {
        if target == Target::Compute || unsafe { residency_known(value.raw(), target, ptr::from_ref(path).cast(), compare_possible) == 0 } {
            return false;
        }
        self.uses.push(Use::At { value: value.clone(), target, path: path.clone(), source: source.clone(), span });
        true
    }
    pub fn same(&mut self, a: &Residency, b: &Residency, source: &Source, span: Span, path: &bounds::Clause) {
        if a != b {
            self.uses.push(Use::Same(LoopBackedge { before: a.clone(), after: b.clone(), path: path.clone(), source: source.clone(), span }));
        }
    }
}

pub(super) fn input_parameters(parameters: &bounds::OutputBindings, width: usize) -> BTreeMap<ValueIdentity, bounds::Proof> {
    let mut map = ProofMap::new();
    unsafe { residency_input_parameters(ptr::from_ref(parameters).cast(), width as u64, ptr::from_ref(&HOST).cast(), ptr::from_mut(&mut map).cast()) };
    map.to_btree()
}

unsafe extern "C" fn inference_evaluate(outputs: Borrowed, value: Borrowed, path: Borrowed, slot: Context) -> u32 {
    let evaluated = unsafe { &mut *slot.cast::<Residency>() };
    *evaluated = Residency::absent();
    unsafe {
        residency_resolve_source_active_v2(outputs, (&*value.cast::<Residency>()).raw(), path, evaluated.raw_slot_mut(), 1, ptr::from_ref(&HOST).cast(), ptr::from_ref(&ENV).cast());
    }
    u32::from(!evaluated.is_absent())
}

pub(super) fn infer(inputs: &Inputs, parameters: &BTreeMap<ValueIdentity, bounds::Proof>, outputs: &Outputs, source: &Source, span: Span) -> Result<Contract> {
    let mut raw_required = Requirements::new();
    let payload = std::mem::align_of::<Use>();
    let rejected = unsafe {
        infer_residency_uses(
            ptr::from_ref(outputs).cast(), ptr::from_mut(&mut raw_required).cast(),
            inputs.uses.as_ptr().cast(), inputs.uses.len(), std::mem::size_of::<Use>(),
            payload, payload + std::mem::size_of::<Residency>(),
            payload + std::mem::size_of::<Residency>() + std::mem::size_of::<bounds::Clause>(),
            payload + std::mem::offset_of!(LoopBackedge, before),
            payload + std::mem::offset_of!(LoopBackedge, after),
            payload + std::mem::offset_of!(LoopBackedge, path),
            output_ops(), inference_evaluate, compare_possible, visit_path_overlaps,
        ).as_ref()
    };
    if let Some(rejected) = rejected {
        return match rejected {
            Use::At { source, span, .. } => Err(body_error(source, *span, 16, 1, "", "")),
            Use::Same(edge) => Err(body_error(&edge.source, edge.span, 16, 2, "", "")),
        };
    }
    let params = ProofMap::from_btree(parameters);
    let mut required = Requirements::new();
    if unsafe { residency_canonical_requirements_v2(ptr::from_ref(&raw_required).cast(), ptr::from_ref(&params).cast(), ptr::from_mut(&mut required).cast(), ptr::from_ref(&HOST).cast(), ptr::from_ref(&TFS).cast()) } == 0 {
        return Err(body_error(source, span, 16, 0, "", ""));
    }
    let calls = inputs.calls.iter().map(|source| {
        let mut out = MaybeUninit::<Call>::uninit();
        unsafe {
            residency_project_call_v2(ptr::from_ref(&source.call).cast(), ptr::from_ref(&params).cast(), out.as_mut_ptr().cast(), ptr::from_ref(&HOST).cast(), ptr::from_ref(&ENV).cast(), ptr::from_ref(&TFS).cast());
            out.assume_init()
        }
    }).collect();
    Ok(Contract { required, calls })
}

unsafe extern "C" fn collect_residency_input(out: Context, input: Borrowed) {
    unsafe { &mut *out.cast::<BTreeSet<Input>>() }.insert(unsafe { &*input.cast::<Input>() }.clone());
}

pub(super) fn inputs(value: &Residency, out: &mut BTreeSet<Input>) {
    unsafe { visit_residency_inputs(value.raw(), ptr::from_mut(out).cast(), collect_residency_input); }
}

pub(super) fn check_calls<'a>(calls: impl Iterator<Item = &'a SourceCall>, known: &super::native_function::ResidencyContracts<'_>, outputs: &Outputs) -> Result<bool> {
    let mut deferred = 0u32;
    for call in calls {
        let mut required = Requirements::new();
        let mut diag = (0u32, String::new());
        let ok = unsafe {
            residency_run_query_v2(
                ptr::from_ref(&call.call).cast(), ptr::from_ref(known).cast(), ptr::from_ref(outputs).cast(),
                ptr::null(), ptr::from_mut(&mut required).cast(), ptr::from_mut(&mut deferred).cast(),
                ptr::from_mut(&mut diag).cast(), ptr::from_ref(&HOST).cast(), ptr::from_ref(&ENV).cast(),
                ptr::from_ref(&TFS).cast(),
            )
        };
        if ok == 0 { return Err(Diagnostic { source: call.source.clone(), span: call.span, code: "B266", message: diag.1 }); }
    }
    Ok(deferred != 0)
}

unsafe extern "C" fn visit_path_overlaps(path: Borrowed) -> u32 {
    u32::from(unsafe { &*path.cast::<bounds::Clause>() }.overlaps(&bounds::Clause::default()))
}

pub(super) unsafe extern "C" fn compare_possible(path: Borrowed) -> u32 {
    u32::from(unsafe { &*path.cast::<bounds::Clause>() }.possible())
}

pub(super) fn check_loops(
    name: &str, inputs: &Inputs, contract: &Contract, parameters: &BTreeMap<ValueIdentity, bounds::Proof>,
    outputs: &Outputs, known: &super::native_function::ResidencyContracts<'_>, parameter_count: usize,
) -> Result<()> {
    let params = ProofMap::from_btree(parameters);
    let mut diag = (0u32, String::new());
    let mut failed: Borrowed = ptr::null();
    let status = unsafe {
        residency_check_loops_v2(
            crate::names::Bytes::new(name), inputs.uses.as_ptr().cast(), inputs.uses.len(), std::mem::size_of::<Use>(),
            std::mem::align_of::<Use>(), std::mem::offset_of!(LoopBackedge, before),
            std::mem::offset_of!(LoopBackedge, after), std::mem::offset_of!(LoopBackedge, path),
            ptr::from_ref(&contract.required).cast(), ptr::from_ref(&params).cast(),
            ptr::from_ref(outputs).cast(), ptr::from_ref(known).cast(), parameter_count as u64,
            ptr::from_ref(&HOST).cast(), ptr::from_ref(&ENV).cast(), ptr::from_mut(&mut diag).cast(),
            ptr::from_mut(&mut failed).cast(), ptr::from_ref(&TFS).cast(),
        )
    };
    if status != 0 {
        let edge = unsafe { &*failed.cast::<LoopBackedge>() };
        if status == 1 { return Err(Diagnostic { source: edge.source.clone(), span: edge.span, code: "B266", message: diag.1 }); }
        return Err(body_error(&edge.source, edge.span, 16, 3, "", ""));
    }
    Ok(())
}

pub(super) fn visit(value: &mut Returned, input: &mut Input, apply: &mut impl FnMut(&mut application::Data, &Input)) {
    visit_path(ptr::from_mut(value).cast(), 0, input, apply);
}

struct PathVisit<'a> {
    input: &'a mut Input,
    apply: &'a mut dyn FnMut(&mut application::Data, &Input),
}

fn visit_path(root: Context, is_owned: u32, input: &mut Input, apply: &mut dyn FnMut(&mut application::Data, &Input)) {
    let mut visit = PathVisit { input, apply };
    unsafe {
        walk_resource_paths(
            ptr::from_mut(&mut visit).cast(), root, is_owned,
            std::mem::offset_of!(application::DataPayload, residency),
            std::mem::offset_of!(application::DataPayload, elements),
            EmptyElements::Skip, visit_path_dataset, dataset_maximum, owned_availability, availability_field,
        );
    }
}

unsafe extern "C" fn visit_path_dataset(context: Context, model: Context, parts: Borrowed, count: usize) {
    let visit = unsafe { &mut *context.cast::<PathVisit<'_>>() };
    let base = visit.input.fields.len();
    visit.input.fields.extend_from_slice(unsafe { std::slice::from_raw_parts(parts.cast::<Part>(), count) });
    (visit.apply)(unsafe { &mut *model.cast::<application::Data>() }, visit.input);
    visit.input.fields.truncate(base);
}

pub(super) fn model_location<'a>(model: &'a Returned, path: &[Part]) -> Option<&'a application::Data> {
    unsafe {
        find_model_location(
            ptr::from_ref(model).cast(), path.as_ptr().cast(), path.len(),
            std::mem::offset_of!(application::DataPayload, elements), availability_field,
        ).cast::<application::Data>().as_ref()
    }
}

pub(super) fn select_elements(target: &mut Returned, incoming: &Returned, previous: &Returned, choice: &bounds::Condition, indices: usize) {
    unsafe {
        residency_select_elements(
            ptr::from_mut(target).cast(), ptr::from_ref(incoming).cast(), ptr::from_ref(previous).cast(),
            ptr::from_ref(choice).cast(), indices as u64,
            std::mem::offset_of!(application::DataPayload, residency),
            std::mem::offset_of!(application::DataPayload, elements),
            ptr::from_ref(&HOST).cast(), dataset_maximum, owned_availability, availability_field,
        );
    }
}

pub(super) fn parameter(value: &mut owned_values::OwnedValue, parameter: usize) {
    for (resource, path) in view::resource_paths(&value.value.ty).into_iter().enumerate() {
        if let Some(data) = view::owned_data_at_mut(value, &path) {
            data.root.proof.set_view_borrow(0, view::Borrow::source(view::Source::Data(ValueIdentity::ResourceParameter(parameter, resource))));
            data.residency = Residency::input(Input { parameter, fields: path.into_iter().map(Part::Field).collect() });
        }
    }
}

fn argument_data(arguments: &mut Arguments, input: &Input, data: &application::Data) {
    arguments.insert(input.clone(), data.residency.clone());
    if data.length.maximum() == 0 {
        let mut contents = input.clone();
        contents.fields.push(Part::Elements);
        arguments.insert(contents, Residency::absent());
    }
}

pub(super) fn argument(arguments: &mut Arguments, parameter: usize, value: &mut application::Data, projection: &[usize]) {
    argument_data(arguments, &Input::new(parameter), value);
    if value.length.maximum() == 0 { return; }
    let mut elements = value.elements.known_mut();
    for &field in projection {
        elements = match elements {
            Some(Returned::OwnedValue(value)) => value.payloads[field].as_deref_mut(),
            _ => None,
        };
    }
    if let Some(elements) = elements {
        visit(elements, &mut Input::from_slice(parameter, &[Part::Elements]), &mut |data, input| {
            argument_data(arguments, input, data);
        });
    }
}

pub(super) fn owned_argument(arguments: &mut Arguments, parameter: usize, value: &mut owned_values::OwnedValue) {
    visit_path(ptr::from_mut(value).cast(), 1, &mut Input::new(parameter), &mut |data, input| {
        argument_data(arguments, input, data);
    });
}

unsafe extern "C" fn bound_dataset_available(arguments: Borrowed, model: Context) -> u32 {
    let arguments = unsafe { &*arguments.cast::<Arguments>() };
    let data = unsafe { &mut *model.cast::<application::Data>() };
    let mut scratch = Residency::absent();
    if data.residency.bind_into(arguments, &mut scratch, false) { 1 } else { data.residency = Residency::default(); 0 }
}

pub(super) fn returned(value: &mut Returned, arguments: Option<&Arguments>) {
    let empty = Arguments::new();
    let arguments = arguments.unwrap_or(&empty);
    unsafe {
        resolve_output_availability(
            ptr::from_ref(arguments).cast(), ptr::from_mut(value).cast(),
            std::mem::offset_of!(application::DataPayload, elements),
            owned_availability, bound_dataset_available, dataset_maximum, availability_field, discard_field,
        );
    }
}

#[repr(C, u32)]
pub(super) enum Use {
    At { value: Residency, path: bounds::Clause, target: Target, source: Source, span: Span } = 0,
    Same(LoopBackedge) = 1,
}

#[repr(C)]
pub(super) struct LoopBackedge {
    before: Residency,
    after: Residency,
    path: bounds::Clause,
    source: Source,
    span: Span,
}

#[repr(transparent)]
pub(super) struct OutputPaths(OrderedTree);
unsafe impl Send for OutputPaths {}
unsafe impl Sync for OutputPaths {}
impl Drop for OutputPaths {
    fn drop(&mut self) { unsafe { residency_output_paths_drop(ptr::from_mut(&mut self.0).cast(), output_ops().drop.unwrap()) }; }
}

pub(super) type Outputs = BTreeMap<String, BTreeMap<OutputKind, OutputPaths>>;

#[repr(u32)]
enum DependencyItemKind { End, Model, Residency }

#[repr(C)]
struct DependencyItem { kind: DependencyItemKind, value: Borrowed }

type DependencyCursor<'a> = &'a mut dyn Iterator<Item = DependencyItem>;

unsafe extern "C" fn next_dependency(cursor: Context) -> DependencyItem {
    unsafe { &mut *cursor.cast::<DependencyCursor<'_>>() }.next().unwrap_or(DependencyItem { kind: DependencyItemKind::End, value: ptr::null() })
}

unsafe extern "C" fn insert_call_dependency(names: Context, name: Borrowed) {
    unsafe { &mut *names.cast::<BTreeSet<String>>() }.insert(unsafe { &*name.cast::<String>() }.clone());
}

unsafe extern "C" fn insert_output_dependency(names: Context, name: Borrowed) {
    unsafe { &mut *names.cast::<BTreeSet<String>>() }.insert(unsafe { &*name.cast::<ResidencyName>() }.as_str().to_owned());
}

fn walk_dependencies(names: Context, calls: &[Call], mut items: impl Iterator<Item = DependencyItem>) {
    let mut cursor: DependencyCursor<'_> = &mut items;
    unsafe {
        collect_residency_dependencies(
            names, ptr::from_mut(&mut cursor).cast(),
            calls.as_ptr().cast(), calls.len(), std::mem::size_of::<Call>(),
            std::mem::offset_of!(Call, function), std::mem::offset_of!(Call, arguments),
            std::mem::offset_of!(application::DataPayload, residency),
            std::mem::offset_of!(application::DataPayload, elements),
            std::mem::offset_of!(Output, function), std::mem::offset_of!(Output, arguments),
            next_dependency, insert_call_dependency, insert_output_dependency,
            dataset_maximum, owned_availability, availability_field, wire::shared_args_tree::<bounds::Proof>,
        );
    }
}

pub(super) fn argument_dependencies(arguments: &Arguments) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    let actual = arguments.iter().map(|(_, value)| DependencyItem { kind: DependencyItemKind::Residency, value: value.raw() });
    walk_dependencies(ptr::from_mut(&mut names).cast(), &[], actual);
    names
}

pub(super) fn dependencies<'a>(contract: &Contract, models: impl Iterator<Item = &'a Returned>) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    let models = models.map(|model| DependencyItem { kind: DependencyItemKind::Model, value: ptr::from_ref(model).cast() });
    walk_dependencies(ptr::from_mut(&mut names).cast(), &contract.calls, models);
    names
}

pub(super) fn output(
    value: &mut Returned, function: &str, kind: OutputKind,
    arguments: &mut Option<SharedArguments>, bindings: &BTreeMap<ValueIdentity, bounds::Proof>,
) {
    let numeric: ProofMap = bindings.iter().map(|(&id, proof)| (id, proof.numeric_facts())).collect();
    let args = arguments.get_or_insert_with(Arc::default);
    unsafe {
        residency_assign_output(
            ptr::from_mut(value).cast(), function.as_ptr().cast(), function.len() as u64,
            ptr::from_ref(&kind).cast(), ptr::from_ref(args).cast(), ptr::from_ref(&numeric).cast(),
            std::mem::offset_of!(application::DataPayload, residency),
            std::mem::offset_of!(application::DataPayload, elements),
            ptr::from_ref(&HOST).cast(), dataset_maximum, owned_availability, availability_field,
        );
    }
}

#[repr(u32)]
enum EmptyElements { Skip }

pub(super) fn output_paths(returned: Option<&Returned>, written: &[Option<Returned>]) -> BTreeMap<OutputKind, OutputPaths> {
    let returned = returned.into_iter().map(|value| (OutputKind::Returned, value));
    let written = written.iter().enumerate().filter_map(|(index, value)| value.as_ref().map(|value| (OutputKind::Written(index), value)));
    returned.chain(written).filter_map(|(kind, value)| {
        let mut paths = OutputPaths(OrderedTree::empty());
        unsafe {
            residency_collect_output_paths(
                ptr::from_ref(value).cast(),
                std::mem::offset_of!(application::DataPayload, residency),
                std::mem::offset_of!(application::DataPayload, elements),
                output_ops(), dataset_maximum, owned_availability, availability_field,
                ptr::from_mut(&mut paths.0).cast(),
            );
        }
        (!paths.0.is_empty()).then_some((kind, paths))
    }).collect()
}

#[repr(u32)]
enum AvailabilityKind { Aggregate, Variant }

#[repr(C)]
struct AvailabilityNode { kind: AvailabilityKind, fields: usize }

unsafe extern "C" fn owned_availability(value: Borrowed) -> AvailabilityNode {
    let value = unsafe { &*value.cast::<owned_values::OwnedValue>() };
    AvailabilityNode {
        kind: if value.value.ty.has_variants() { AvailabilityKind::Variant } else { AvailabilityKind::Aggregate },
        fields: value.payloads.len(),
    }
}

unsafe extern "C" fn dataset_available(outputs: Borrowed, model: Context) -> u32 {
    let path = bounds::Clause::default();
    unsafe {
        residency_resolve_source_active_v2(
            outputs, (&*model.cast::<application::Data>()).residency.raw(), ptr::from_ref(&path).cast(),
            ptr::null_mut(), 0, ptr::from_ref(&HOST).cast(), ptr::from_ref(&ENV).cast(),
        )
    }
}

unsafe extern "C" fn dataset_maximum(model: Context) -> u32 {
    unsafe { &*model.cast::<application::Data>() }.length.maximum()
}

unsafe extern "C" fn availability_field(model: Context, index: usize) -> Context {
    unsafe { &mut *model.cast::<owned_values::OwnedValue>() }.payloads[index].as_deref_mut().map_or(ptr::null_mut(), |v| ptr::from_mut(v).cast())
}

unsafe extern "C" fn discard_field(model: Context, index: usize) {
    unsafe { &mut *model.cast::<owned_values::OwnedValue>() }.payloads[index] = None;
}

pub(super) fn resolve_returned(value: &mut Option<Returned>, outputs: &Outputs) {
    let Some(model) = value.as_mut() else { return; };
    let available = unsafe {
        resolve_output_availability(
            ptr::from_ref(outputs).cast(), ptr::from_mut(model).cast(),
            std::mem::offset_of!(application::DataPayload, elements),
            owned_availability, dataset_available, dataset_maximum, availability_field, discard_field,
        )
    };
    if available == 0 { *value = None; }
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_algebra::build_residency_conditional"]
    fn build_residency_conditional(when: Borrowed, yes: Borrowed, no: Borrowed, ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32) -> Context;
    #[link_name = "bootstrap.residency_algebra::join_residency_into"]
    fn join_residency_into(left: *mut Context, right: Borrowed, ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32);
    #[link_name = "bootstrap.residency_analysis::residency_under"]
    fn residency_under(value: Borrowed, path: Borrowed, ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32) -> Context;
    #[link_name = "bootstrap.residency_analysis::residency_known"]
    fn residency_known(value: Borrowed, target: Target, path: Borrowed, possible: unsafe extern "C" fn(Borrowed) -> u32) -> u32;
    #[link_name = "bootstrap.residency_analysis::residency_known_at"]
    fn residency_known_at(value: Borrowed, target: Target, path: Borrowed, uses: Borrowed, count: usize, stride: usize,
        at_value_offset: usize, at_path_offset: usize, at_target_offset: usize,
        ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32) -> u32;
    #[link_name = "bootstrap.residency_analysis::visit_residency_inputs"]
    fn visit_residency_inputs(value: Borrowed, context: Context, emit: unsafe extern "C" fn(Context, Borrowed));
    #[link_name = "bootstrap.residency_analysis::find_model_location"]
    fn find_model_location(model: Borrowed, parts: Borrowed, count: usize, elements_offset: usize,
        field: unsafe extern "C" fn(Context, usize) -> Context) -> Borrowed;
    #[link_name = "bootstrap.residency_analysis::infer_residency_uses"]
    fn infer_residency_uses(outputs: Borrowed, required: Context, uses: Borrowed, count: usize, stride: usize,
        at_value_offset: usize, at_path_offset: usize, at_target_offset: usize,
        same_before_offset: usize, same_after_offset: usize, same_path_offset: usize,
        ops: OutputOps, evaluate: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32, overlaps: unsafe extern "C" fn(Borrowed) -> u32) -> *const Use;
    #[link_name = "bootstrap.residency_analysis::collect_residency_dependencies"]
    fn collect_residency_dependencies(names: Context, cursor: Context,
        calls: Borrowed, call_count: usize, call_stride: usize, call_fn_offset: usize, call_args_offset: usize,
        residency_offset: usize, elements_offset: usize, output_fn_offset: usize, output_args_offset: usize,
        next: unsafe extern "C" fn(Context) -> DependencyItem, insert: unsafe extern "C" fn(Context, Borrowed),
        insert_output: unsafe extern "C" fn(Context, Borrowed),
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context,
        arguments_tree: unsafe extern "C" fn(Borrowed) -> Borrowed);
    #[link_name = "bootstrap.residency_analysis::walk_resource_paths"]
    fn walk_resource_paths(context: Context, value: Context, is_owned: u32,
        residency_offset: usize, elements_offset: usize, empty: EmptyElements,
        dataset: unsafe extern "C" fn(Context, Context, Borrowed, usize),
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context);
    #[link_name = "bootstrap.residency_analysis::resolve_output_availability"]
    fn resolve_output_availability(source: Borrowed, value: Context, elements_offset: usize,
        owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode, present: unsafe extern "C" fn(Borrowed, Context) -> u32,
        maximum: unsafe extern "C" fn(Context) -> u32, field: unsafe extern "C" fn(Context, usize) -> Context,
        discard: unsafe extern "C" fn(Context, usize)) -> u32;
    #[link_name = "bootstrap.residency_transform::residency_record_element_id"]
    fn residency_record_element_id(ctx: Context, id: Borrowed);
    #[link_name = "bootstrap.residency_transform::residency_input_parameters"]
    fn residency_input_parameters(ob_tree: Borrowed, width: u64, host: Borrowed, out_map: Context);
    #[link_name = "bootstrap.residency_transform::residency_loop_input_bindings"]
    fn residency_loop_input_bindings(params_map: Borrowed, host: Borrowed, out_map: Context);
    #[link_name = "bootstrap.residency_transform::residency_path_selection"]
    fn residency_path_selection(parts: Borrowed, count: u64, host: Borrowed, out_map: Context);
    #[link_name = "bootstrap.residency_transform::residency_scoped_indices"]
    fn residency_scoped_indices(proof_map: Borrowed, depth: u64, host: Borrowed, out_map: Context);
    #[link_name = "bootstrap.residency_transform::residency_with_aliases_v2"]
    fn residency_with_aliases_v2(value: Borrowed, aliases: Borrowed, host: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_project_v2"]
    fn residency_project_v2(value: Borrowed, fields: Borrowed, count: u64, selection: Borrowed, host: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_output_bound_v2"]
    fn residency_output_bound_v2(value: Borrowed, ob_tree: Borrowed, host: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_element_indices_v2"]
    fn residency_element_indices_v2(value: Borrowed, indices: Borrowed, host: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_scope_indices_v2"]
    fn residency_scope_indices_v2(value: Borrowed, depth: u64, bound: u64, host: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_at_call_v2"]
    fn residency_at_call_v2(value: Borrowed, bindings: Borrowed, host: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_select_elements"]
    fn residency_select_elements(target: Context, incoming: Borrowed, previous: Borrowed, choice: Borrowed,
        indices: u64, residency_offset: usize, elements_offset: usize, host: Borrowed,
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context);
    #[link_name = "bootstrap.residency_transform::residency_assign_output"]
    fn residency_assign_output(model: Context, fn_data: Borrowed, fn_len: u64, kind: Borrowed,
        shared_args: Borrowed, bindings: Borrowed, residency_offset: usize, elements_offset: usize, host: Borrowed,
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context);
    #[link_name = "bootstrap.residency_bind::residency_buf_append"]
    fn residency_buf_append(buf: Context, data: Borrowed, len: u64);
    #[link_name = "bootstrap.residency_bind::residency_output_paths_drop"]
    fn residency_output_paths_drop(tree: Context, drop_output: unsafe extern "C" fn(Context));
    #[link_name = "bootstrap.residency_bind::residency_collect_output_paths"]
    fn residency_collect_output_paths(model: Borrowed, residency_offset: usize, elements_offset: usize, ops: OutputOps,
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context, out_tree: Context);
    #[link_name = "bootstrap.residency_bind::residency_argument_value"]
    fn residency_argument_value(arguments: Borrowed, input: Borrowed, selection: Borrowed, host: Borrowed, has_out: Context) -> Context;
    #[link_name = "bootstrap.residency_bind::residency_bind_v2"]
    fn residency_bind_v2(arguments: Borrowed, value: Borrowed, materialize: u32, result: *mut Context, host: Borrowed) -> u32;
    #[link_name = "bootstrap.residency_bind::residency_output_source_v2"]
    fn residency_output_source_v2(output: Borrowed, outputs: Borrowed, host: Borrowed, env: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_bind::residency_encode_query_bindings"]
    fn residency_encode_query_bindings(map: Borrowed, out_buf: Context, host: Borrowed);
    #[link_name = "bootstrap.residency_bind::residency_encode_output_raw"]
    fn residency_encode_output_raw(output: Borrowed, out_buf: Context, host: Borrowed);
    #[link_name = "bootstrap.residency_resolve::residency_encode_canonical_output_key"]
    fn residency_encode_canonical_output_key(output: Borrowed, outputs: Borrowed, out_buf: Context, host: Borrowed, env: Borrowed);
    #[link_name = "bootstrap.residency_resolve::residency_resolve_source_active_v2"]
    fn residency_resolve_source_active_v2(outputs: Borrowed, value: Borrowed, path: Borrowed, result_slot: *mut Context,
        check_root: u32, host: Borrowed, env: Borrowed) -> u32;
    #[link_name = "bootstrap.residency_resolve::residency_bind_arguments_v2"]
    fn residency_bind_arguments_v2(declared: Borrowed, actual: Borrowed, bindings: Borrowed, outputs: Borrowed,
        result_tree: Context, host: Borrowed, env: Borrowed);
    #[link_name = "bootstrap.residency_query::residency_encode_query_value_key"]
    fn residency_encode_query_value_key(value: Borrowed, wanted: Borrowed, outputs: Borrowed, out_buf: Context, host: Borrowed, env: Borrowed);
    #[link_name = "bootstrap.residency_query::residency_encode_query_call_key"]
    fn residency_encode_query_call_key(call: Borrowed, wanted: Borrowed, outputs: Borrowed, out_buf: Context, host: Borrowed, env: Borrowed, tfs: Borrowed);
    #[link_name = "bootstrap.residency_query::residency_consume_frame_reqs"]
    fn residency_consume_frame_reqs(call: Borrowed, req_tree: Borrowed, outputs: Borrowed, wanted: Borrowed,
        required_out: Context, deferred_slot: Context, diag_ctx: Context, host: Borrowed, env: Borrowed, tfs: Borrowed) -> u32;
    #[link_name = "bootstrap.residency_query::residency_build_child_call"]
    fn residency_build_child_call(parent: Borrowed, declared: Borrowed, child_path: Borrowed, outputs: Borrowed, host: Borrowed, env: Borrowed) -> Context;
    #[link_name = "bootstrap.residency_query::residency_project_loop_reqs_v2"]
    fn residency_project_loop_reqs_v2(local_req: Context, req_tree: Borrowed, inverse: Borrowed, host: Borrowed, tfs: Borrowed);
    #[link_name = "bootstrap.residency_query::residency_canonical_requirements_v2"]
    fn residency_canonical_requirements_v2(req_tree: Borrowed, params_map: Borrowed, out_req_tree: Context, host: Borrowed, tfs: Borrowed) -> u32;
    #[link_name = "bootstrap.residency_query::residency_project_call_v2"]
    fn residency_project_call_v2(src_call: Borrowed, params_map: Borrowed, dst_call: Context, host: Borrowed, env: Borrowed, tfs: Borrowed);
    #[link_name = "bootstrap.residency_query::residency_run_query_v2"]
    fn residency_run_query_v2(root_call: Borrowed, known: Borrowed, outputs: Borrowed, wanted: Borrowed,
        required_out: Context, deferred_slot: Context, diag_ctx: Context, host: Borrowed, env: Borrowed, tfs: Borrowed) -> u32;
    #[link_name = "bootstrap.residency_query::residency_check_loops_v2"]
    fn residency_check_loops_v2(fn_name: crate::names::Bytes, uses: Borrowed, count: usize, stride: usize,
        payload_offset: usize, before_offset: usize, after_offset: usize, path_offset: usize,
        req_tree: Borrowed, params_map: Borrowed, outputs: Borrowed, known: Borrowed, param_count: u64,
        host: Borrowed, env: Borrowed, diag_ctx: Context, out_failed_edge: Context, tfs: Borrowed) -> u32;
}
