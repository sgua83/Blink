//! 资源位置属于函数的静态访问合同；逻辑输入路径不成为运行期状态。
use super::*;
pub(super) use crate::codec::contracts::resources::{Input, OutputKind, Part, PartRows};
use crate::codec::contracts::resources::{OrderedTree, Requirements, residency::{self as wire, OutputOps}};

pub(super) type Output = wire::Output<bounds::Proof>;
pub(super) type Residency = wire::Residency<Output>;
pub(super) type Arguments = wire::Arguments<bounds::Proof>;
pub(super) type SharedArguments = wire::SharedArguments<bounds::Proof>;
pub(super) type Call = wire::Call<bounds::Proof>;
pub(super) type Contract = wire::Contract<bounds::Proof>;
use returns::Returned;
use std::{ffi::c_void, mem::ManuallyDrop, ptr, sync::Arc};

type Borrowed = *const c_void;
type Context = *mut c_void;
type AppendFn = unsafe extern "C" fn(Context, Borrowed, u64);

pub(super) const fn output_ops() -> OutputOps { OutputOps::for_analysis::<Output>() }

impl Part {
    fn from_binding(index: bounds::Selector, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        if let bounds::Selector::Direct(bounds::Operand::Value(id)) = index
            && let Some(proof) = bindings.get(&id)
        {
            if let Some((value, _)) = proof.known_integer_component(Scalar::U32, 0) {
                return Self::selected(Some(bounds::Selector::Direct(bounds::Operand::Constant(Scalar::U32, value))));
            }
            if matches!(id, ValueIdentity::ElementIndex(_))
                && let Some(index) = proof.domains(0).iter().find_map(|domain| match *domain {
                    IndexDomain::Computed(expression) => expression.selector(),
                    _ => None,
                })
            {
                return Self::selected(Some(index));
            }
        }
        Self::selected(index.at_call(bindings))
    }

    fn at_call(&self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        match self.selector() { Some(index) => Self::from_binding(index, bindings), None => self.clone() }
    }

    fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        match self.selector() {
            Some(index) if index.identity().is_some_and(|id| indices.contains_key(&id)) => Self::from_binding(index, indices),
            _ => self.clone(),
        }
    }
}

unsafe extern "C" fn bind_input_part(output: Context, part: Borrowed, ordinal: u64) {
    let output = unsafe { &mut *output.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let proof = match unsafe { &*part.cast::<Part>() }.selector() {
        Some(bounds::Selector::Direct(index)) => bounds::Proof::element_operand(index, (0, u32::MAX)),
        Some(index @ bounds::Selector::Affine { .. }) =>
            bounds::Proof::default().with_domains(Domains::from([IndexDomain::Computed(bounds::IntegerExpression::selection(index))])),
        _ => bounds::Proof::default(),
    };
    output.insert(ValueIdentity::ElementIndex(ordinal as usize), proof);
}

fn path_selection(fields: &[Part]) -> BTreeMap<ValueIdentity, bounds::Proof> {
    let mut output = BTreeMap::new();
    unsafe { select_residency_input(fields.as_ptr().cast(), fields.len() as u64, ptr::from_mut(&mut output).cast(), bind_input_part); }
    output
}

impl Input {
    pub(super) fn depth(&self) -> usize { PartRows::depth_of(&self.fields) }
    pub(super) fn family(&self) -> Self { Self { parameter: self.parameter, fields: PartRows::project_parts(&self.fields, 0, 0).0 } }
    fn selection(&self) -> BTreeMap<ValueIdentity, bounds::Proof> { path_selection(&self.fields) }
    pub(super) fn model(&self) -> Self { Self { parameter: self.parameter, fields: PartRows::project_parts(&self.fields, 1, 0).0 } }
    fn at_call(&self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        Self { parameter: self.parameter, fields: self.fields.iter().map(|part| part.at_call(bindings)).collect() }
    }
}

fn scoped_indices<'a>(
    bindings: impl IntoIterator<Item = (&'a ValueIdentity, &'a bounds::Proof)>,
    depth: usize,
) -> BTreeMap<ValueIdentity, bounds::Proof> {
    let mut out = bindings.into_iter().map(|(id, value)| (
        match id { ValueIdentity::ElementIndex(index) => ValueIdentity::ElementIndex(index + depth), other => *other },
        value.scope_element_indices(depth),
    )).collect::<BTreeMap<_, _>>();
    for index in 0..depth {
        let id = ValueIdentity::ElementIndex(index);
        out.insert(id, bounds::Proof::default().with_identity(id));
    }
    out
}

#[repr(C)]
struct ResidencyBindOps {
    output: OutputOps,
    output_args_offset: usize,
    possible: unsafe extern "C" fn(Borrowed) -> u32,
    shared_args_tree: unsafe extern "C" fn(Borrowed) -> Borrowed,
    map_cond: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    map_part: unsafe extern "C" fn(Borrowed, Borrowed, Context),
    scope_bindings: unsafe extern "C" fn(Borrowed, u64) -> Context,
    drop_bindings: unsafe extern "C" fn(Context),
    map_output_with_args: unsafe extern "C" fn(Borrowed, Borrowed, Context, Context),
}

unsafe extern "C" fn scope_proof_bindings(bindings: Borrowed, depth: u64) -> Context {
    Box::into_raw(Box::new(scoped_indices(unsafe { &*bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() }, depth as usize))).cast()
}
unsafe extern "C" fn drop_proof_bindings(bindings: Context) {
    drop(unsafe { Box::from_raw(bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>()) });
}
unsafe extern "C" fn map_cond_at_call(bindings: Borrowed, cond: Borrowed, out: Context) {
    let mapped = unsafe { &*cond.cast::<bounds::Condition>() }.at_call(unsafe { &*bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() });
    unsafe { out.cast::<bounds::Condition>().write(mapped) };
}
unsafe extern "C" fn map_part_at_call(bindings: Borrowed, part: Borrowed, out: Context) {
    let mapped = unsafe { &*part.cast::<Part>() }.at_call(unsafe { &*bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() });
    unsafe { out.cast::<Part>().write(mapped) };
}
unsafe extern "C" fn map_output_at_call(orig: Borrowed, bindings: Borrowed, new_args: Context, out: Context) {
    let orig = unsafe { &*orig.cast::<Output>() };
    let bindings = unsafe { &*bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let arguments = Arc::new(unsafe { new_args.cast::<Arguments>().read() });
    let mapped = Output {
        function: orig.function.clone(), kind: orig.kind.clone(), fields: orig.fields.clone(), arguments,
        bindings: orig.bindings.iter().map(|(id, value)| (*id, value.at_call(bindings))).collect(),
    };
    unsafe { out.cast::<Output>().write(mapped) };
}
unsafe extern "C" fn map_cond_rebind(indices: Borrowed, cond: Borrowed, out: Context) {
    let mapped = unsafe { &*cond.cast::<bounds::Condition>() }.substitute_index_values(unsafe { &*indices.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() });
    unsafe { out.cast::<bounds::Condition>().write(mapped) };
}
unsafe extern "C" fn map_part_rebind(indices: Borrowed, part: Borrowed, out: Context) {
    let mapped = unsafe { &*part.cast::<Part>() }.element_indices(unsafe { &*indices.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() });
    unsafe { out.cast::<Part>().write(mapped) };
}
unsafe extern "C" fn map_output_rebind(orig: Borrowed, indices: Borrowed, new_args: Context, out: Context) {
    let orig = unsafe { &*orig.cast::<Output>() };
    let indices = unsafe { &*indices.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let arguments = Arc::new(unsafe { new_args.cast::<Arguments>().read() });
    let mapped = Output {
        function: orig.function.clone(), kind: orig.kind.clone(), fields: orig.fields.clone(), arguments,
        bindings: orig.bindings.iter().map(|(id, value)| (*id, value.substitute_values(indices))).collect(),
    };
    unsafe { out.cast::<Output>().write(mapped) };
}
unsafe extern "C" fn map_output_bound(orig: Borrowed, bindings: Borrowed, new_args: Context, out: Context) {
    let orig = unsafe { &*orig.cast::<Output>() };
    let bindings = unsafe { &*bindings.cast::<bounds::OutputBindings>() };
    let arguments = Arc::new(unsafe { new_args.cast::<Arguments>().read() });
    let mapped = Output {
        function: orig.function.clone(), kind: orig.kind.clone(), fields: orig.fields.clone(), arguments,
        bindings: orig.bindings.iter().map(|(id, value)| (*id, value.output_bound(bindings))).collect(),
    };
    unsafe { out.cast::<Output>().write(mapped) };
}
unsafe extern "C" fn map_cond_aliases(cond: Borrowed, aliases: Borrowed, out: Context) {
    let mapped = unsafe { &*cond.cast::<bounds::Condition>() }.with_aliases(unsafe { &*aliases.cast::<bounds::Clause>() });
    unsafe { out.cast::<bounds::Condition>().write(mapped) };
}
unsafe extern "C" fn project_output_cb(orig: Borrowed, fields: Borrowed, count: u64, selection: Borrowed, out: Context) {
    let orig = unsafe { &*orig.cast::<Output>() };
    let fields = unsafe { std::slice::from_raw_parts(fields.cast::<Part>(), count as usize) };
    let selection = unsafe { &*selection.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let mut output = orig.clone();
    let depth = PartRows::depth_of(fields);
    let (projected, _) = PartRows::project_parts(fields, 0, 0);
    output.fields.extend_from_slice(&projected);
    output.bindings = output.bindings.into_iter().map(|(id, proof)| (
        match id { ValueIdentity::ElementIndex(index) => ValueIdentity::ElementIndex(index + depth), other => other },
        proof,
    )).collect();
    output.bindings.extend(selection.iter()
        .filter(|(id, _)| matches!(id, ValueIdentity::ElementIndex(index) if *index < depth))
        .map(|(id, proof)| (*id, proof.clone())));
    unsafe { out.cast::<Output>().write(output) };
}
unsafe extern "C" fn visit_cond_element_ids(cond: Borrowed, ctx: Context, record: unsafe extern "C" fn(Context, Borrowed)) {
    for id in unsafe { &*cond.cast::<bounds::Condition>() }.scalar_identities() {
        unsafe { record(ctx, ptr::from_ref(&id).cast()) };
    }
}
unsafe extern "C" fn visit_output_element_ids(output: Borrowed, ctx: Context, record: unsafe extern "C" fn(Context, Borrowed)) {
    for proof in unsafe { &*output.cast::<Output>() }.bindings.values() {
        for id in proof.scalar_identities() { unsafe { record(ctx, ptr::from_ref(&id).cast()) }; }
    }
}

const fn bind_ops_at_call() -> ResidencyBindOps {
    ResidencyBindOps {
        output: output_ops(), output_args_offset: std::mem::offset_of!(Output, arguments),
        possible: compare_possible, shared_args_tree: shared_arguments_tree,
        map_cond: map_cond_at_call, map_part: map_part_at_call,
        scope_bindings: scope_proof_bindings, drop_bindings: drop_proof_bindings,
        map_output_with_args: map_output_at_call,
    }
}
const fn bind_ops_rebind() -> ResidencyBindOps {
    ResidencyBindOps {
        output: output_ops(), output_args_offset: std::mem::offset_of!(Output, arguments),
        possible: compare_possible, shared_args_tree: shared_arguments_tree,
        map_cond: map_cond_rebind, map_part: map_part_rebind,
        scope_bindings: scope_proof_bindings, drop_bindings: drop_proof_bindings,
        map_output_with_args: map_output_rebind,
    }
}

fn max_element_index(value: &Residency) -> usize {
    unsafe {
        residency_max_element_index(
            value.raw(), std::mem::offset_of!(Output, arguments), shared_arguments_tree,
            visit_cond_element_ids, visit_output_element_ids, residency_record_element_id,
        ) as usize
    }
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
        unsafe {
            Self::from_raw(residency_project(
                self.raw(), fields.as_ptr().cast(), fields.len() as u64,
                ptr::from_ref(selection).cast(), output_ops(), compare_possible, project_output_cb,
            ))
        }
    }
    pub(super) fn at_call(&self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        unsafe { Self::from_raw(residency_transform_bindings(self.raw(), ptr::from_ref(bindings).cast(), bind_ops_at_call())) }
    }
    pub(super) fn with_aliases(&self, aliases: &bounds::Clause) -> Self {
        unsafe {
            Self::from_raw(residency_with_aliases(
                self.raw(), ptr::from_ref(aliases).cast(), output_ops(), compare_possible, map_cond_aliases,
            ))
        }
    }
    pub(super) fn output_bound(&self, bindings: &bounds::OutputBindings) -> Self {
        unsafe {
            Self::from_raw(residency_output_bound(
                self.raw(), ptr::from_ref(bindings).cast(), std::mem::offset_of!(Output, arguments),
                output_ops(), compare_possible, shared_arguments_tree, map_output_bound,
            ))
        }
    }
    pub(super) fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        let unnamed = |proof: &bounds::Proof| {
            proof.known_identity(0).is_none()
                && matches!(proof.index_expression().and_then(bounds::IntegerExpression::selector), Some(bounds::Selector::Affine { .. }))
        };
        if !indices.values().any(unnamed) {
            if indices.is_empty() { return self.clone(); }
            return unsafe { Self::from_raw(residency_transform_bindings(self.raw(), ptr::from_ref(indices).cast(), bind_ops_rebind())) };
        }
        let mut next = max_element_index(self).max(
            indices.keys().copied().chain(indices.values().flat_map(bounds::Proof::scalar_identities))
                .filter_map(|id| match id { ValueIdentity::ElementIndex(index) => Some(index + 1), _ => None })
                .max().unwrap_or(0),
        );
        let mut bindings = indices.clone();
        for proof in bindings.values_mut().filter(|proof| unnamed(proof)) {
            *proof = std::mem::take(proof).with_identity(ValueIdentity::ElementIndex(next));
            next += 1;
        }
        unsafe { Self::from_raw(residency_transform_bindings(self.raw(), ptr::from_ref(&bindings).cast(), bind_ops_rebind())) }
    }
    pub(super) fn scope_indices(&self, depth: usize, bound: usize) -> Self {
        unsafe {
            Self::from_raw(residency_scope_indices(
                self.raw(), depth as u64, bound as u64, std::mem::offset_of!(Output, arguments),
                output_ops(), compare_possible, shared_arguments_tree,
                visit_cond_element_ids, visit_output_element_ids, residency_record_element_id, map_output_bound,
            ))
        }
    }
    fn bind_into(&self, arguments: &Arguments, result: &mut Self, materialize: bool) -> bool {
        unsafe {
            bind_residency(
                ptr::from_ref(arguments).cast(), self.raw(), u32::from(materialize), result.raw_slot_mut(),
                output_ops(), compare_possible, bind_input_origin, bind_output_origin,
            ) != 0
        }
    }
    pub(super) fn bind(&self, arguments: &Arguments) -> Option<Self> {
        let mut result = Self::absent();
        self.bind_into(arguments, &mut result, true).then_some(result)
    }
}

unsafe extern "C" fn bind_input_origin(arguments: Borrowed, input: Borrowed, result: Context) -> u32 {
    let arguments = unsafe { &*arguments.cast::<Arguments>() };
    let input = unsafe { &*input.cast::<Input>() };
    let Some(value) = argument_value(arguments, input, || input.selection()) else { return 0; };
    let present = u32::from(!value.is_absent());
    let target = unsafe { &mut *result.cast::<Residency>() };
    if target.is_absent() { *target = value; } else { target.join(&value); }
    present
}

unsafe extern "C" fn bind_output_origin(arguments: Borrowed, output: Borrowed, result: Context) {
    let arguments = unsafe { &*arguments.cast::<Arguments>() };
    let output = unsafe { &*output.cast::<Output>() };
    let projected = Output {
        function: output.function.clone(), kind: output.kind.clone(), fields: output.fields.clone(),
        arguments: Arc::new(output.arguments.iter().filter_map(|(input, value)| value.bind(arguments).map(|v| (input.clone(), v))).collect()),
        bindings: output.bindings.clone(),
    };
    let value = Residency::output(projected);
    let target = unsafe { &mut *result.cast::<Residency>() };
    if target.is_absent() { *target = value; } else { target.join(&value); }
}

fn argument_value(
    arguments: &Arguments,
    input: &Input,
    selection: impl FnOnce() -> BTreeMap<ValueIdentity, bounds::Proof>,
) -> Option<Residency> {
    let (value, prefix_fields) = arguments.find_prefix(&input.family())?;
    if value.is_absent() { return Some(Residency::absent()); }
    let selection = selection();
    let (mut selected, removed) = PartRows::project_parts(&input.fields[prefix_fields..], 2, 0);
    let value = if removed == 0 {
        value.element_indices(&selection)
    } else {
        let prefix_selection = selection.iter().filter_map(|(id, proof)| match id {
            ValueIdentity::ElementIndex(index) if *index >= removed => Some((ValueIdentity::ElementIndex(index - removed), proof.clone())),
            _ => None,
        }).collect();
        value.element_indices(&prefix_selection)
    };
    if selected.is_empty() { return Some(value); }
    for part in &mut *selected { *part = part.element_indices(&selection); }
    Some(value.project(&selected, &selection))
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
    parameters.iter()
        .filter(|(_, target)| match target { ValueIdentity::Register(n) => *n < width, ValueIdentity::ParameterContent(..) | ValueIdentity::ResourceParameter(..) => true, _ => false })
        .map(|(source, target)| (*source, bounds::Proof::default().with_identity(*target)))
        .collect()
}

unsafe extern "C" fn project_guard_true_cb(bindings: Borrowed, guard: Borrowed) -> Context {
    unsafe { &*guard.cast::<bounds::Condition>() }.projected_case(true, unsafe { &*bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() }).into_raw()
}
unsafe extern "C" fn project_guard_cond_cb(bindings: Borrowed, guard: Borrowed, out: Context) {
    let projected = unsafe { &*guard.cast::<bounds::Condition>() }.guard_at_call(unsafe { &*bindings.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() });
    unsafe { out.cast::<bounds::Condition>().write(projected) };
}

fn canonical(required: &Requirements, parameters: &BTreeMap<ValueIdentity, bounds::Proof>, source: &Source, span: Span) -> Result<Requirements> {
    let mut result = Requirements::new();
    let ok = unsafe {
        residency_canonical_requirements(
            ptr::from_ref(required).cast(), ptr::from_ref(parameters).cast(), ptr::from_mut(&mut result).cast(),
            scope_proof_bindings, drop_proof_bindings, map_part_at_call, project_guard_true_cb,
            compare_possible, visit_path_overlaps,
        )
    };
    if ok == 0 { return Err(body_error(source, span, 16, 0, "", "")); }
    Ok(result)
}

fn loop_input_bindings(parameters: &BTreeMap<ValueIdentity, bounds::Proof>) -> BTreeMap<ValueIdentity, bounds::Proof> {
    let mut inverse = BTreeMap::new();
    for (source, target) in parameters {
        let target = target.known_identity(0).unwrap();
        let entry = inverse.entry(target).or_insert_with(|| bounds::Proof::default().with_identity(*source));
        if !matches!(target, ValueIdentity::Register(_)) && *source == target {
            *entry = bounds::Proof::default().with_identity(*source);
        }
    }
    inverse
}

fn project_loop_requirements(local: &mut Requirements, required: &Requirements, inverse: &BTreeMap<ValueIdentity, bounds::Proof>) {
    unsafe {
        residency_project_loop_requirements(
            ptr::from_mut(local).cast(), ptr::from_ref(required).cast(), ptr::from_ref(inverse).cast(),
            scope_proof_bindings, drop_proof_bindings, map_part_at_call, project_guard_cond_cb,
        );
    }
}

unsafe extern "C" fn inference_evaluate(outputs: Borrowed, value: Borrowed, path: Borrowed, slot: Context) -> u32 {
    let evaluated = unsafe { &mut *slot.cast::<Residency>() };
    *evaluated = evaluate(unsafe { &*value.cast() }, unsafe { &*outputs.cast() }, unsafe { &*path.cast() });
    u32::from(!evaluated.is_absent())
}

pub(super) fn infer(inputs: &Inputs, parameters: &BTreeMap<ValueIdentity, bounds::Proof>, outputs: &Outputs, source: &Source, span: Span) -> Result<Contract> {
    let mut required = Requirements::new();
    let payload = std::mem::align_of::<Use>();
    let rejected = unsafe {
        infer_residency_uses(
            ptr::from_ref(outputs).cast(), ptr::from_mut(&mut required).cast(),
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
    let required = canonical(&required, parameters, source, span)?;
    let calls = inputs.calls.iter().map(|source| &source.call).map(|call| Call {
        function: call.function.clone(),
        arguments: Arc::new(call.arguments.iter().map(|(input, value)| (input.clone(), value.at_call(&scoped_indices(parameters, input.depth())))).collect()),
        bindings: call.bindings.iter().map(|(id, proof)| (*id, proof.at_call(parameters))).collect(),
        path: bounds::Condition::guard(call.path.clone()).projected_case(true, parameters),
    }).collect();
    Ok(Contract { required, calls })
}

unsafe extern "C" fn writer_append(writer: Context, data: Borrowed, len: u64) {
    if len != 0 {
        unsafe { &mut *writer.cast::<crate::module::codec::Writer>() }.0
            .extend_from_slice(unsafe { std::slice::from_raw_parts(data.cast::<u8>(), len as usize) });
    }
}

unsafe extern "C" fn encode_output_raw_cb(output: Borrowed, out_buf: Context, append: AppendFn) {
    let key = output_source_key(unsafe { &*output.cast::<Output>() });
    unsafe { append(out_buf, key.as_ptr().cast(), key.len() as u64) };
}

unsafe extern "C" fn resolve_output_source_cb(output: Borrowed, outputs: Borrowed) -> Context {
    output_source(unsafe { &*output.cast::<Output>() }, unsafe { &*outputs.cast::<Outputs>() })
        .map_or(ptr::null_mut(), Residency::into_raw)
}

unsafe extern "C" fn encode_output_canonical_cb(output: Borrowed, outputs: Borrowed, out_buf: Context, append: AppendFn) {
    unsafe {
        residency_canonical_output_key(
            output, outputs, out_buf, output_ops(), append, residency_buf_append,
            encode_output_raw_cb, resolve_output_source_cb,
        );
    }
}

fn query_value(value: &Residency, wanted: Option<&Input>, outputs: &Outputs, writer: &mut crate::module::codec::Writer) {
    let wanted = wanted.map_or(ptr::null(), |input| ptr::from_ref(input).cast());
    unsafe {
        residency_query_value_key(
            value.raw(), wanted, ptr::from_ref(outputs).cast(), ptr::from_mut(writer).cast(),
            writer_append, residency_buf_append, encode_output_canonical_cb,
        );
    }
}

fn query_bindings(bindings: &BTreeMap<ValueIdentity, bounds::Proof>, w: &mut crate::module::codec::Writer) {
    use crate::module::codec::Encode;
    bindings.len().encode(w);
    for (id, proof) in bindings {
        id.encode(w);
        let identity = proof.known_identity(0).filter(|_| proof.origins.len() == 1);
        identity.encode(w);
        if identity.is_none() { proof.encode(w); }
    }
}

fn query_key(call: &Call, wanted: Option<&Input>, outputs: &Outputs) -> Vec<u8> {
    use crate::module::codec::Encode;
    let mut w = crate::module::codec::Writer::default();
    call.function.encode(&mut w);
    query_bindings(&call.bindings, &mut w);
    call.arguments.len().encode(&mut w);
    for (input, value) in call.arguments.iter() { input.encode(&mut w); query_value(value, wanted, outputs, &mut w); }
    w.0
}

unsafe extern "C" fn collect_residency_input(out: Context, input: Borrowed) {
    unsafe { &mut *out.cast::<BTreeSet<Input>>() }.insert(unsafe { &*input.cast::<Input>() }.clone());
}

pub(super) fn inputs(value: &Residency, out: &mut BTreeSet<Input>) {
    unsafe { visit_residency_inputs(value.raw(), ptr::from_mut(out).cast(), collect_residency_input); }
}

unsafe extern "C" fn resolve_bound_arg(value: Borrowed, actual: Borrowed, outputs: Borrowed, _: Borrowed) -> Context {
    let value = ManuallyDrop::new(unsafe { Residency::from_raw(value.cast_mut()) });
    let Some(bound) = value.bind(unsafe { &*actual.cast::<Arguments>() }) else { return ptr::null_mut(); };
    if present(&bound, unsafe { &*outputs.cast::<Outputs>() }) { bound.into_raw() } else { ptr::null_mut() }
}

unsafe extern "C" fn project_child_arg(
    value: Borrowed, model: Borrowed, _child: Borrowed, prefix_depth: u64, depth: u64, prefix_len: u64,
) -> Context {
    let value = ManuallyDrop::new(unsafe { Residency::from_raw(value.cast_mut()) });
    let model = unsafe { &*model.cast::<PartRows>() };
    let shift = (0..prefix_depth as usize).map(|index| (
        ValueIdentity::ElementIndex(index),
        bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(index + depth as usize)),
    )).collect();
    let shifted = value.element_indices(&shift);
    let modeled = unsafe { Residency::from_raw(residency_model_families(shifted.raw(), depth, output_ops(), compare_possible)) };
    modeled.project(&model[prefix_len as usize..], &path_selection(model)).into_raw()
}

fn bind_arguments(declared: &Arguments, actual: &Arguments, bindings: &BTreeMap<ValueIdentity, bounds::Proof>, outputs: &Outputs) -> Arguments {
    let mut result = Arguments::new();
    unsafe {
        residency_bind_arguments(
            ptr::from_ref(declared).cast(), ptr::from_ref(actual).cast(),
            ptr::from_ref(bindings).cast(), ptr::from_ref(outputs).cast(), ptr::from_mut(&mut result).cast(),
            bind_ops_at_call(), resolve_bound_arg, project_child_arg,
        );
    }
    result
}

#[repr(C)]
struct ContractView { required: Borrowed, calls: Borrowed, call_count: u64 }

#[repr(C)]
struct ResidencyQueryHost {
    output: OutputOps,
    call_stride: usize,
    possible: unsafe extern "C" fn(Borrowed) -> u32,
    overlaps: unsafe extern "C" fn(Borrowed) -> u32,
    lookup_contract: unsafe extern "C" fn(Borrowed, Borrowed) -> ContractView,
    call_function_name: unsafe extern "C" fn(Borrowed) -> crate::names::Bytes,
    argument_for_input: unsafe extern "C" fn(Borrowed, Borrowed, *mut u32) -> Context,
    project_guard: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed) -> Context,
    encode_output_raw: unsafe extern "C" fn(Borrowed, Context, AppendFn),
    resolve_output_source: unsafe extern "C" fn(Borrowed, Borrowed) -> Context,
    format_part_path: unsafe extern "C" fn(Borrowed, Context, AppendFn),
    emit_diagnostic: unsafe extern "C" fn(Context, u32, crate::names::Bytes),
    project_child_call_path: unsafe extern "C" fn(Borrowed, Borrowed) -> Context,
    build_child_call: unsafe extern "C" fn(Borrowed, Borrowed, Context, Borrowed, Borrowed, Context, AppendFn) -> Context,
    drop_owned_call: unsafe extern "C" fn(Context),
    encode_root_key: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context, AppendFn),
    buf_append: AppendFn,
}

unsafe extern "C" fn lookup_query_contract(known: Borrowed, call: Borrowed) -> ContractView {
    let contract = unsafe { &*known.cast::<super::native_function::ResidencyContracts<'_>>() }
        .get(&unsafe { &*call.cast::<Call>() }.function);
    ContractView {
        required: ptr::from_ref(&contract.required).cast(),
        calls: contract.calls.as_ptr().cast(),
        call_count: contract.calls.len() as u64,
    }
}
unsafe extern "C" fn query_call_name(call: Borrowed) -> crate::names::Bytes {
    crate::names::Bytes::new(&unsafe { &*call.cast::<Call>() }.function)
}
unsafe extern "C" fn query_argument_for_input(call: Borrowed, input: Borrowed, has_arg: *mut u32) -> Context {
    let call = unsafe { &*call.cast::<Call>() };
    let input = unsafe { &*input.cast::<Input>() };
    let bindings = scoped_indices(&call.bindings, input.depth());
    match argument_value(&call.arguments, input, || {
        input.selection().into_iter().map(|(index, proof)| (index, proof.at_call(&bindings))).collect()
    }) {
        Some(value) => { unsafe { *has_arg = 1; } value.into_raw() }
        None => { unsafe { *has_arg = 0; } ptr::null_mut() }
    }
}
unsafe extern "C" fn query_project_guard(call: Borrowed, input: Borrowed, guard: Borrowed) -> Context {
    let call = unsafe { &*call.cast::<Call>() };
    let bindings = scoped_indices(&call.bindings, unsafe { &*input.cast::<Input>() }.depth());
    bounds::Clause::both(&call.path, &unsafe { &*guard.cast::<bounds::Condition>() }.projected_case(true, &bindings)).into_raw()
}
unsafe extern "C" fn query_format_part_path(input: Borrowed, out_buf: Context, append: AppendFn) {
    let text = format!("{:?}", unsafe { &*input.cast::<Input>() }.fields);
    unsafe { append(out_buf, text.as_ptr().cast(), text.len() as u64) };
}
unsafe extern "C" fn query_project_child_path(call: Borrowed, child: Borrowed) -> Context {
    let call = unsafe { &*call.cast::<Call>() };
    let child = unsafe { &*child.cast::<Call>() };
    bounds::Clause::both(&call.path, &bounds::Condition::guard(child.path.clone()).projected_case(true, &call.bindings)).into_raw()
}
unsafe extern "C" fn query_build_child_call(
    parent: Borrowed, declared: Borrowed, child_path: Context, wanted: Borrowed, outputs: Borrowed, out_key: Context, append: AppendFn,
) -> Context {
    let parent = unsafe { &*parent.cast::<Call>() };
    let declared = unsafe { &*declared.cast::<Call>() };
    let outputs = unsafe { &*outputs.cast::<Outputs>() };
    let arguments = bind_arguments(&declared.arguments, &parent.arguments, &parent.bindings, outputs);
    let bindings = declared.bindings.iter().map(|(id, proof)| (*id, proof.at_call(&parent.bindings))).collect();
    let path = unsafe { child_path.cast::<bounds::Clause>().read() };
    let child = Call { function: declared.function.clone(), arguments: Arc::new(arguments), bindings, path };
    let key = query_key(&child, unsafe { wanted.cast::<Input>().as_ref() }, outputs);
    unsafe { append(out_key, key.as_ptr().cast(), key.len() as u64) };
    Box::into_raw(Box::new(child)).cast()
}
unsafe extern "C" fn query_drop_owned_call(call: Context) { drop(unsafe { Box::from_raw(call.cast::<Call>()) }); }
unsafe extern "C" fn query_encode_root_key(call: Borrowed, wanted: Borrowed, outputs: Borrowed, out_key: Context, append: AppendFn) {
    let key = query_key(unsafe { &*call.cast::<Call>() }, unsafe { wanted.cast::<Input>().as_ref() }, unsafe { &*outputs.cast::<Outputs>() });
    unsafe { append(out_key, key.as_ptr().cast(), key.len() as u64) };
}

fn query(call: &Call, known: &super::native_function::ResidencyContracts<'_>, outputs: &Outputs, wanted: Option<&Input>,
    source: &Source, span: Span, deferred: bool) -> Result<(Requirements, bool)> {
    let mut required = Requirements::new();
    if !call.path.possible() { return Ok((required, deferred)); }
    let mut deferred_flag = u32::from(deferred);
    let mut diag = (0u32, String::new());
    let host = ResidencyQueryHost {
        output: output_ops(), call_stride: std::mem::size_of::<Call>(),
        possible: compare_possible, overlaps: visit_path_overlaps,
        lookup_contract: lookup_query_contract, call_function_name: query_call_name,
        argument_for_input: query_argument_for_input, project_guard: query_project_guard,
        encode_output_raw: encode_output_raw_cb, resolve_output_source: resolve_output_source_cb,
        format_part_path: query_format_part_path, emit_diagnostic: record_body_diagnostic,
        project_child_call_path: query_project_child_path, build_child_call: query_build_child_call,
        drop_owned_call: query_drop_owned_call, encode_root_key: query_encode_root_key,
        buf_append: residency_buf_append,
    };
    let ok = unsafe {
        residency_run_query(
            ptr::from_ref(call).cast(), ptr::from_ref(known).cast(), ptr::from_ref(outputs).cast(),
            wanted.map_or(ptr::null(), |i| ptr::from_ref(i).cast()),
            ptr::from_mut(&mut required).cast(), ptr::from_mut(&mut deferred_flag).cast(),
            ptr::from_mut(&mut diag).cast(), host,
        )
    };
    if ok == 0 { return Err(Diagnostic { source: source.clone(), span, code: "B266", message: diag.1 }); }
    Ok((required, deferred_flag != 0))
}

pub(super) fn check_calls<'a>(calls: impl Iterator<Item = &'a SourceCall>, known: &super::native_function::ResidencyContracts<'_>, outputs: &Outputs) -> Result<bool> {
    let mut deferred = false;
    for call in calls { deferred = query(&call.call, known, outputs, None, &call.source, call.span, deferred)?.1; }
    Ok(deferred)
}

unsafe extern "C" fn visit_path_overlaps(path: Borrowed) -> u32 {
    u32::from(unsafe { &*path.cast::<bounds::Clause>() }.overlaps(&bounds::Clause::default()))
}

pub(super) unsafe extern "C" fn compare_possible(path: Borrowed) -> u32 {
    u32::from(unsafe { &*path.cast::<bounds::Clause>() }.possible())
}

struct LoopCheck<'a> {
    name: &'a str,
    required: &'a Requirements,
    parameters: &'a BTreeMap<ValueIdentity, bounds::Proof>,
    outputs: &'a Outputs,
    known: &'a super::native_function::ResidencyContracts<'a>,
    parameter_count: usize,
    local: Requirements,
    inverse: BTreeMap<ValueIdentity, bounds::Proof>,
    root: Option<Call>,
    result: Result<()>,
}

impl LoopCheck<'_> {
    fn collect(&mut self, edge: &LoopBackedge) -> Result<()> {
        let mut wanted = BTreeSet::new();
        let empty = bounds::Clause::default();
        inputs(&evaluate(&edge.before, self.outputs, &empty), &mut wanted);
        inputs(&evaluate(&edge.after, self.outputs, &empty), &mut wanted);
        for input in wanted {
            let input = input.at_call(self.parameters);
            let call = self.root.get_or_insert_with(|| Call {
                function: self.name.into(),
                arguments: Arc::new((0..self.parameter_count).map(|parameter| (Input::new(parameter), Residency::parameter(parameter))).collect()),
                bindings: self.parameters.values().filter_map(|proof| proof.known_identity(0))
                    .map(|id| (id, bounds::Proof::default().with_identity(id))).collect(),
                path: bounds::Clause::default(),
            });
            let (queried, _) = query(call, self.known, self.outputs, Some(&input), &edge.source, edge.span, false)?;
            project_loop_requirements(&mut self.local, &queried, &self.inverse);
        }
        Ok(())
    }
}

unsafe extern "C" fn begin_loop_check(context: Context) {
    let check = unsafe { &mut *context.cast::<LoopCheck<'_>>() };
    check.inverse = loop_input_bindings(check.parameters);
    project_loop_requirements(&mut check.local, check.required, &check.inverse);
}

unsafe extern "C" fn collect_loop_backedge(context: Context, edge: Borrowed) -> u32 {
    let check = unsafe { &mut *context.cast::<LoopCheck<'_>>() };
    check.result = check.collect(unsafe { &*edge.cast::<LoopBackedge>() });
    u32::from(check.result.is_ok())
}

pub(super) fn check_loops(
    name: &str, inputs: &Inputs, contract: &Contract, parameters: &BTreeMap<ValueIdentity, bounds::Proof>,
    outputs: &Outputs, known: &super::native_function::ResidencyContracts<'_>, parameter_count: usize,
) -> Result<()> {
    let mut check = LoopCheck {
        name, required: &contract.required, parameters, outputs, known, parameter_count,
        local: Requirements::new(), inverse: BTreeMap::new(), root: None, result: Ok(()),
    };
    let local_req: *mut Requirements = ptr::from_mut(&mut check.local);
    let failed = unsafe {
        check_loop_residency(
            ptr::from_mut(&mut check).cast(), ptr::from_ref(outputs).cast(), local_req.cast(),
            inputs.uses.as_ptr().cast(), inputs.uses.len(), std::mem::size_of::<Use>(), std::mem::align_of::<Use>(),
            std::mem::offset_of!(LoopBackedge, before), std::mem::offset_of!(LoopBackedge, after),
            std::mem::offset_of!(LoopBackedge, path), output_ops(),
            begin_loop_check, collect_loop_backedge, compare_possible, inference_evaluate, visit_path_overlaps,
        )
    };
    check.result?;
    if let Some(edge) = unsafe { failed.cast::<LoopBackedge>().as_ref() } {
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
            output_ops(), compare_possible, dataset_maximum, owned_availability, availability_field,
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
impl OutputPaths {
    fn is_empty(&self) -> bool { self.0.is_empty() }
    fn find_prefix(&self, fields: &[Part]) -> Option<(&Residency, usize)> {
        let found = unsafe { residency_output_paths_find_prefix(ptr::from_ref(&self.0).cast(), fields.as_ptr().cast(), fields.len() as u64) };
        (!found.residency.is_null()).then(|| (unsafe { &*found.residency.cast::<Residency>() }, found.fields))
    }
}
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

unsafe extern "C" fn insert_dependency(names: Context, name: Borrowed) {
    unsafe { &mut *names.cast::<BTreeSet<String>>() }.insert(unsafe { &*name.cast::<String>() }.clone());
}

unsafe extern "C" fn shared_arguments_tree(slot: Borrowed) -> Borrowed {
    ptr::from_ref(&**unsafe { &*slot.cast::<SharedArguments>() }).cast()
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
            next_dependency, insert_dependency, dataset_maximum, owned_availability, availability_field,
            shared_arguments_tree,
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

#[repr(C)]
struct ResidencyPrefix { residency: Borrowed, fields: usize }

fn output_source(output: &Output, outputs: &Outputs) -> Option<Residency> {
    let (value, prefix_fields) = outputs[&output.function].get(&output.kind)?.find_prefix(&output.fields)?;
    if value.is_absent() { return None; }
    let (fields, depth) = PartRows::project_parts(&output.fields, 1, 0);
    let selection = path_selection(&fields);
    let bindings = scoped_indices(output.bindings.iter().filter(|(id, _)| !matches!(id, ValueIdentity::ElementIndex(_))), depth);
    let arguments = output.arguments.iter().map(|(input, value)| (input.clone(), value.scope_indices(depth, input.depth()))).collect();
    let fields = &fields[prefix_fields..];
    let removed = PartRows::depth_of(fields);
    let value = value.scope_indices(removed, 0).project(fields, &selection).at_call(&bindings);
    let selected = output.bindings.iter()
        .filter(|(id, _)| matches!(id, ValueIdentity::ElementIndex(index) if *index < depth))
        .map(|(id, proof)| (*id, proof.clone())).collect();
    value.element_indices(&selected).bind(&arguments).map(|value| {
        let max_next = max_element_index(&value);
        if depth == 0 || max_next <= depth { return value; }
        let outer = (depth..max_next).map(|index| (
            ValueIdentity::ElementIndex(index),
            bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(index - depth)),
        )).collect();
        value.element_indices(&outer)
    })
}

fn output_source_key(output: &Output) -> Vec<u8> {
    use crate::module::codec::{Encode, Writer};
    let mut w = Writer::new(vec![3]);
    output.function.encode(&mut w);
    output.kind.encode(&mut w);
    output.fields.encode(&mut w);
    output.arguments.as_ref().encode(&mut w);
    query_bindings(&output.bindings, &mut w);
    w.0
}

fn present(value: &Residency, outputs: &Outputs) -> bool {
    let path = bounds::Clause::default();
    unsafe {
        residency_resolve_source_active(
            ptr::from_ref(outputs).cast(), value.raw(), ptr::from_ref(&path).cast(), ptr::null_mut(), 0,
            output_ops(), compare_possible, residency_buf_append, encode_output_raw_cb, resolve_output_source_cb,
        ) != 0
    }
}

fn evaluate(value: &Residency, outputs: &Outputs, path: &bounds::Clause) -> Residency {
    let mut result = Residency::absent();
    unsafe {
        residency_resolve_source_active(
            ptr::from_ref(outputs).cast(), value.raw(), ptr::from_ref(path).cast(),
            result.raw_slot_mut(), 1, output_ops(), compare_possible, residency_buf_append,
            encode_output_raw_cb, resolve_output_source_cb,
        );
    }
    result
}

pub(super) fn output(
    value: &mut Returned, function: &str, kind: OutputKind,
    arguments: &mut Option<SharedArguments>, bindings: &BTreeMap<ValueIdentity, bounds::Proof>,
) {
    visit(value, &mut Input::new(0), &mut |data, path| {
        let mut bindings = bindings.iter().map(|(id, proof)| (*id, proof.numeric_facts())).collect::<BTreeMap<_, _>>();
        for index in 0..path.depth() {
            let id = ValueIdentity::ElementIndex(index);
            bindings.insert(id, bounds::Proof::default().with_identity(id));
        }
        data.residency = Residency::output(Output {
            function: function.into(), kind: kind.clone(), fields: path.fields.to_vec(),
            arguments: Arc::clone(arguments.get_or_insert_with(Arc::default)), bindings,
        });
    });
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
        (!paths.is_empty()).then_some((kind, paths))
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
    u32::from(present(&unsafe { &*model.cast::<application::Data>() }.residency, unsafe { &*outputs.cast::<Outputs>() }))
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
    #[link_name = "bootstrap.residency_analysis::select_residency_input"]
    fn select_residency_input(parts: Borrowed, count: u64, output: Context, emit: unsafe extern "C" fn(Context, Borrowed, u64));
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
    #[link_name = "bootstrap.residency_analysis::bind_residency"]
    fn bind_residency(arguments: Borrowed, value: Borrowed, materialize: u32, result: *mut Context, ops: OutputOps,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        bind_input: unsafe extern "C" fn(Borrowed, Borrowed, Context) -> u32,
        bind_output: unsafe extern "C" fn(Borrowed, Borrowed, Context)) -> u32;
    #[link_name = "bootstrap.residency_analysis::infer_residency_uses"]
    fn infer_residency_uses(outputs: Borrowed, required: Context, uses: Borrowed, count: usize, stride: usize,
        at_value_offset: usize, at_path_offset: usize, at_target_offset: usize,
        same_before_offset: usize, same_after_offset: usize, same_path_offset: usize,
        ops: OutputOps, evaluate: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32, overlaps: unsafe extern "C" fn(Borrowed) -> u32) -> *const Use;
    #[link_name = "bootstrap.residency_analysis::check_loop_residency"]
    fn check_loop_residency(context: Context, outputs: Borrowed, local_req: Context,
        uses: Borrowed, count: usize, stride: usize, payload_offset: usize,
        before_offset: usize, after_offset: usize, path_offset: usize, ops: OutputOps,
        begin: unsafe extern "C" fn(Context), collect: unsafe extern "C" fn(Context, Borrowed) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        evaluate: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context) -> u32,
        overlaps: unsafe extern "C" fn(Borrowed) -> u32) -> Borrowed;
    #[link_name = "bootstrap.residency_analysis::collect_residency_dependencies"]
    fn collect_residency_dependencies(names: Context, cursor: Context,
        calls: Borrowed, call_count: usize, call_stride: usize, call_fn_offset: usize, call_args_offset: usize,
        residency_offset: usize, elements_offset: usize, output_fn_offset: usize, output_args_offset: usize,
        next: unsafe extern "C" fn(Context) -> DependencyItem, insert: unsafe extern "C" fn(Context, Borrowed),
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
    #[link_name = "bootstrap.residency_transform::residency_model_families"]
    fn residency_model_families(value: Borrowed, depth: u64, ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_with_aliases"]
    fn residency_with_aliases(value: Borrowed, aliases: Borrowed, ops: OutputOps,
        possible: unsafe extern "C" fn(Borrowed) -> u32, map_aliases: unsafe extern "C" fn(Borrowed, Borrowed, Context)) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_project"]
    fn residency_project(value: Borrowed, fields: Borrowed, count: u64, selection: Borrowed, ops: OutputOps,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        project_output: unsafe extern "C" fn(Borrowed, Borrowed, u64, Borrowed, Context)) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_output_bound"]
    fn residency_output_bound(value: Borrowed, bindings: Borrowed, output_args_offset: usize, ops: OutputOps,
        possible: unsafe extern "C" fn(Borrowed) -> u32, shared_args_tree: unsafe extern "C" fn(Borrowed) -> Borrowed,
        map_output_with_args: unsafe extern "C" fn(Borrowed, Borrowed, Context, Context)) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_max_element_index"]
    fn residency_max_element_index(value: Borrowed, output_args_offset: usize,
        shared_args_tree: unsafe extern "C" fn(Borrowed) -> Borrowed,
        visit_cond_ids: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Borrowed)),
        visit_output_ids: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Borrowed)),
        record_id: unsafe extern "C" fn(Context, Borrowed)) -> u64;
    #[link_name = "bootstrap.residency_transform::residency_scope_indices"]
    fn residency_scope_indices(value: Borrowed, depth: u64, bound: u64, output_args_offset: usize, ops: OutputOps,
        possible: unsafe extern "C" fn(Borrowed) -> u32, shared_args_tree: unsafe extern "C" fn(Borrowed) -> Borrowed,
        visit_cond_ids: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Borrowed)),
        visit_output_ids: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Borrowed)),
        record_id: unsafe extern "C" fn(Context, Borrowed),
        map_output_with_args: unsafe extern "C" fn(Borrowed, Borrowed, Context, Context)) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_transform_bindings"]
    fn residency_transform_bindings(value: Borrowed, bindings: Borrowed, ops: ResidencyBindOps) -> Context;
    #[link_name = "bootstrap.residency_transform::residency_select_elements"]
    fn residency_select_elements(target: Context, incoming: Borrowed, previous: Borrowed, choice: Borrowed,
        indices: u64, residency_offset: usize, elements_offset: usize, ops: OutputOps,
        possible: unsafe extern "C" fn(Borrowed) -> u32, maximum: unsafe extern "C" fn(Context) -> u32,
        owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode, field: unsafe extern "C" fn(Context, usize) -> Context);
    #[link_name = "bootstrap.residency_transform::residency_bind_arguments"]
    fn residency_bind_arguments(declared: Borrowed, actual: Borrowed, bindings: Borrowed, outputs: Borrowed,
        result_tree: Context, ops: ResidencyBindOps,
        resolve_bound: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Borrowed) -> Context,
        project_child: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, u64, u64, u64) -> Context);
    #[link_name = "bootstrap.residency_query::residency_buf_append"]
    fn residency_buf_append(buf: Context, data: Borrowed, len: u64);
    #[link_name = "bootstrap.residency_query::residency_output_paths_drop"]
    fn residency_output_paths_drop(tree: Context, drop_output: unsafe extern "C" fn(Context));
    #[link_name = "bootstrap.residency_query::residency_output_paths_find_prefix"]
    fn residency_output_paths_find_prefix(tree: Borrowed, parts: Borrowed, count: u64) -> ResidencyPrefix;
    #[link_name = "bootstrap.residency_query::residency_collect_output_paths"]
    fn residency_collect_output_paths(model: Borrowed, residency_offset: usize, elements_offset: usize, ops: OutputOps,
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context, out_tree: Context);
    #[link_name = "bootstrap.residency_query::residency_query_value_key"]
    fn residency_query_value_key(value: Borrowed, wanted: Borrowed, outputs: Borrowed, out_writer: Context,
        append: AppendFn, buf_append: AppendFn,
        encode_output_canonical: unsafe extern "C" fn(Borrowed, Borrowed, Context, AppendFn));
    #[link_name = "bootstrap.residency_query::residency_canonical_output_key"]
    fn residency_canonical_output_key(output: Borrowed, outputs: Borrowed, out_writer: Context, ops: OutputOps,
        append: AppendFn, buf_append: AppendFn,
        encode_output_raw: unsafe extern "C" fn(Borrowed, Context, AppendFn),
        resolve_output_source: unsafe extern "C" fn(Borrowed, Borrowed) -> Context);
    #[link_name = "bootstrap.residency_query::residency_resolve_source_active"]
    fn residency_resolve_source_active(outputs: Borrowed, value: Borrowed, path: Borrowed, result_slot: *mut Context,
        check_root: u32, ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32, buf_append: AppendFn,
        encode_output_raw: unsafe extern "C" fn(Borrowed, Context, AppendFn),
        resolve_output_source: unsafe extern "C" fn(Borrowed, Borrowed) -> Context) -> u32;
    #[link_name = "bootstrap.residency_query::residency_canonical_requirements"]
    fn residency_canonical_requirements(req_tree: Borrowed, params: Borrowed, out_req_tree: Context,
        scope_bindings: unsafe extern "C" fn(Borrowed, u64) -> Context, drop_bindings: unsafe extern "C" fn(Context),
        map_part: unsafe extern "C" fn(Borrowed, Borrowed, Context),
        project_guard_true: unsafe extern "C" fn(Borrowed, Borrowed) -> Context,
        possible: unsafe extern "C" fn(Borrowed) -> u32, overlaps: unsafe extern "C" fn(Borrowed) -> u32) -> u32;
    #[link_name = "bootstrap.residency_query::residency_project_loop_requirements"]
    fn residency_project_loop_requirements(local_req_tree: Context, req_tree: Borrowed, inverse: Borrowed,
        scope_bindings: unsafe extern "C" fn(Borrowed, u64) -> Context, drop_bindings: unsafe extern "C" fn(Context),
        map_part: unsafe extern "C" fn(Borrowed, Borrowed, Context),
        project_guard_cond: unsafe extern "C" fn(Borrowed, Borrowed, Context));
    #[link_name = "bootstrap.residency_query::residency_run_query"]
    fn residency_run_query(root_call: Borrowed, known: Borrowed, outputs: Borrowed, wanted: Borrowed,
        required_out: Context, deferred_slot: Context, diag_ctx: Context, host: ResidencyQueryHost) -> u32;
}
