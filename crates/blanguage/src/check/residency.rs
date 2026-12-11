//! 资源位置属于函数的静态访问合同；逻辑输入路径不成为运行期状态。
use super::*;
pub(super) use crate::codec::contracts::resources::{Input, OutputKind, Part, PartRows};
use crate::codec::contracts::resources::{Requirements, residency::{self as wire, OriginView, OutputOps, ResidencyView}};

pub(super) type Output = wire::Output<bounds::Proof>;
pub(super) type Residency = wire::Residency<Output>;
pub(super) type Arguments = wire::Arguments<bounds::Proof>;
pub(super) type SharedArguments = wire::SharedArguments<bounds::Proof>;
pub(super) type Call = wire::Call<bounds::Proof>;
pub(super) type Contract = wire::Contract<bounds::Proof>;
use returns::Returned;
use std::{borrow::Cow, ffi::c_void, ptr, rc::Rc, sync::Arc};

type Borrowed = *const c_void;
type Context = *mut c_void;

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
        match self.selector() {
            Some(index) => Self::from_binding(index, bindings),
            None => self.clone(),
        }
    }

    fn output_bound(&self, bindings: &bounds::OutputBindings) -> Self {
        match self {
            Self::Selected(sel) => Self::selected(sel.get().and_then(|index| {
                index.map(|id| Some(bindings.get(&id).copied().unwrap_or(id)))
            })),
            other => other.clone(),
        }
    }

    fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        match self.selector() {
            Some(index) if index.identity().is_some_and(|id| indices.contains_key(&id)) =>
                Self::from_binding(index, indices),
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
    fn output_bound(&self, bindings: &bounds::OutputBindings) -> Self {
        Self { parameter: self.parameter, fields: self.fields.iter().map(|part| part.output_bound(bindings)).collect() }
    }
    fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        Self { parameter: self.parameter, fields: self.fields.iter().map(|part| part.element_indices(indices)).collect() }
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

fn scoped_names(bindings: &bounds::OutputBindings, depth: usize) -> bounds::OutputBindings {
    let shift = |id| match id { ValueIdentity::ElementIndex(index) => ValueIdentity::ElementIndex(index + depth), other => other };
    bindings.iter().map(|(a, b)| (shift(*a), shift(*b))).collect()
}

fn rebuild_origins(origins: wire::OriginsIter<'_, Output>, mut map_origin: impl FnMut(OriginView<'_, Output>, &mut Residency)) -> Residency {
    let mut out = Residency::default();
    for origin in origins { map_origin(origin, &mut out); }
    out
}

fn push_origin_into(target: &mut Residency, origin: OriginView<'_, Output>) {
    match origin {
        OriginView::Cpu => target.insert_concrete(0),
        OriginView::Gpu => target.insert_concrete(1),
        OriginView::TaskTransfer => target.insert_concrete(4),
        OriginView::Input(input) => target.insert_input(input),
        OriginView::Output(output) => target.extend_from(&Residency::output(output.clone())),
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
        if fields.is_empty() { return self.clone(); }
        match self.view() {
            ResidencyView::Absent => Self::absent(),
            ResidencyView::Selected(when, a, b) => Self::conditional(when.clone(), a.project(fields, selection), b.project(fields, selection)),
            ResidencyView::Origins(origins) => {
                if origins.is_empty() { return Self::default(); }
                let mut result = Self::absent();
                for origin in origins {
                    let value = match origin {
                        OriginView::Input(input) => {
                            let mut input = input.clone();
                            input.fields.extend_from_slice(fields);
                            Self::input(input)
                        }
                        OriginView::Output(output) => {
                            let mut output = output.clone();
                            let depth = fields.iter().filter(|part| !matches!(part, Part::Field(_))).count();
                            let (projected, _) = PartRows::project_parts(fields, 0, 0);
                            output.fields.extend_from_slice(&projected);
                            output.bindings = output.bindings.into_iter().map(|(id, proof)| (
                                match id { ValueIdentity::ElementIndex(index) => ValueIdentity::ElementIndex(index + depth), other => other },
                                proof,
                            )).collect();
                            output.bindings.extend(selection.iter()
                                .filter(|(id, _)| matches!(id, ValueIdentity::ElementIndex(index) if *index < depth))
                                .map(|(id, proof)| (*id, proof.clone())));
                            Self::output(output)
                        }
                        OriginView::Cpu | OriginView::Gpu => Self::default(),
                        OriginView::TaskTransfer => Self::task_transfer(),
                    };
                    result.join(&value);
                }
                result
            }
        }
    }

    pub(super) fn at_call(&self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        match self.view() {
            ResidencyView::Selected(when, a, b) => Self::conditional(when.at_call(bindings), a.at_call(bindings), b.at_call(bindings)),
            ResidencyView::Origins(origins) => rebuild_origins(origins, |origin, out| match origin {
                OriginView::Input(input) => out.insert_input(&input.at_call(bindings)),
                OriginView::Output(output) => out.extend_from(&Self::output(Output {
                    function: output.function.clone(), kind: output.kind.clone(), fields: output.fields.clone(),
                    arguments: Arc::new(output.arguments.iter().map(|(input, value)| (input.clone(), value.at_call(&scoped_indices(bindings, input.depth())))).collect()),
                    bindings: output.bindings.iter().map(|(input, value)| (*input, value.at_call(bindings))).collect(),
                })),
                other => push_origin_into(out, other),
            }),
            ResidencyView::Absent => Self::absent(),
        }
    }

    pub(super) fn with_aliases(&self, aliases: &bounds::Clause) -> Self {
        match self.view() {
            ResidencyView::Selected(when, a, b) => {
                let yes = when.assume(aliases, true);
                let no = when.assume(aliases, false);
                Self::conditional(when.with_aliases(aliases), a.with_aliases(&yes), b.with_aliases(&no))
            }
            _ => self.clone(),
        }
    }

    pub(super) fn output_bound(&self, bindings: &bounds::OutputBindings) -> Self {
        match self.view() {
            ResidencyView::Selected(when, a, b) => Self::conditional(when.output_bound(bindings), a.output_bound(bindings), b.output_bound(bindings)),
            ResidencyView::Origins(origins) => rebuild_origins(origins, |origin, out| match origin {
                OriginView::Input(input) => out.insert_input(&input.output_bound(bindings)),
                OriginView::Output(output) => out.extend_from(&Self::output(Output {
                    function: output.function.clone(), kind: output.kind.clone(), fields: output.fields.clone(),
                    arguments: Arc::new(output.arguments.iter().map(|(input, value)| (input.clone(), value.output_bound(&scoped_names(bindings, input.depth())))).collect()),
                    bindings: output.bindings.iter().map(|(input, value)| (*input, value.output_bound(bindings))).collect(),
                })),
                other => push_origin_into(out, other),
            }),
            ResidencyView::Absent => Self::absent(),
        }
    }

    pub(super) fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        let unnamed = |proof: &bounds::Proof| {
            proof.known_identity(0).is_none()
                && matches!(proof.index_expression().and_then(bounds::IntegerExpression::selector), Some(bounds::Selector::Affine { .. }))
        };
        if !indices.values().any(unnamed) { return self.rebind_elements(indices); }
        let mut next = self.index_names().into_iter()
            .chain(indices.keys().copied())
            .chain(indices.values().flat_map(bounds::Proof::scalar_identities))
            .filter_map(|id| match id { ValueIdentity::ElementIndex(index) => Some(index + 1), _ => None })
            .max().unwrap_or(0);
        let mut bindings = indices.clone();
        for proof in bindings.values_mut().filter(|proof| unnamed(proof)) {
            *proof = std::mem::take(proof).with_identity(ValueIdentity::ElementIndex(next));
            next += 1;
        }
        self.rebind_elements(&bindings)
    }

    fn rebind_elements(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        if indices.is_empty() { return self.clone(); }
        match self.view() {
            ResidencyView::Absent => Self::absent(),
            ResidencyView::Selected(when, a, b) => Self::conditional(when.substitute_index_values(indices), a.rebind_elements(indices), b.rebind_elements(indices)),
            ResidencyView::Origins(origins) => rebuild_origins(origins, |origin, out| match origin {
                OriginView::Input(input) => out.insert_input(&input.element_indices(indices)),
                OriginView::Output(output) => out.extend_from(&Self::output(Output {
                    function: output.function.clone(), kind: output.kind.clone(), fields: output.fields.clone(),
                    arguments: Arc::new(output.arguments.iter().map(|(input, value)| (input.clone(), value.rebind_elements(&scoped_indices(indices, input.depth())))).collect()),
                    bindings: output.bindings.iter().map(|(id, proof)| (*id, proof.substitute_values(indices))).collect(),
                })),
                other => push_origin_into(out, other),
            }),
        }
    }

    fn index_names(&self) -> BTreeSet<ValueIdentity> {
        let mut names = BTreeSet::new();
        match self.view() {
            ResidencyView::Selected(when, a, b) => { names.extend(when.scalar_identities()); names.extend(a.index_names()); names.extend(b.index_names()); }
            ResidencyView::Origins(origins) => for origin in origins {
                match origin {
                    OriginView::Input(input) => names.extend(input.fields.iter().filter_map(|part| part.selector().and_then(bounds::Selector::identity))),
                    OriginView::Output(output) => {
                        for proof in output.bindings.values() { names.extend(proof.scalar_identities()); }
                        for (input, value) in output.arguments.iter() {
                            let depth = input.depth();
                            names.extend(value.index_names().into_iter().filter_map(|id| match id {
                                ValueIdentity::ElementIndex(index) if index >= depth => Some(ValueIdentity::ElementIndex(index - depth)),
                                _ => None,
                            }));
                        }
                    }
                    _ => {}
                }
            }
            ResidencyView::Absent => {}
        }
        names.retain(|id| matches!(id, ValueIdentity::ElementIndex(_)));
        names
    }

    pub(super) fn scope_indices(&self, depth: usize, bound: usize) -> Self {
        let names = self.index_names().into_iter().filter_map(|id| match id {
            ValueIdentity::ElementIndex(index) if index >= bound => Some((id, ValueIdentity::ElementIndex(index + depth))),
            _ => None,
        }).collect();
        self.output_bound(&names)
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

fn canonical(required: &Requirements, parameters: &BTreeMap<ValueIdentity, bounds::Proof>, source: &Source, span: Span) -> Result<Requirements> {
    let mut result = Requirements::new();
    for (input, target, guards) in required.iter() {
        let bindings = scoped_indices(parameters, input.depth());
        let input = input.at_call(&bindings);
        for guard in guards.iter() {
            let projected = guard.projected_case(true, &bindings);
            if !result.admit(&input, target, ptr::from_ref(&projected).cast(), compare_possible, visit_path_overlaps) {
                return Err(body_error(source, span, 16, 0, "", ""));
            }
        }
    }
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
    for (input, target, guards) in required.iter() {
        let bindings = scoped_indices(inverse, input.depth());
        let projected_input = input.at_call(&bindings);
        for guard in guards.iter() {
            let projected = guard.guard_at_call(&bindings);
            local.insert_guard(&projected_input, target, &projected);
        }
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

struct QueryValueKey<'a> {
    outputs: &'a Outputs,
    encoded: BTreeSet<Vec<u8>>,
    terms: BTreeMap<BTreeSet<Vec<u8>>, bounds::Clause>,
}

#[repr(u32)]
enum KeyOriginProjection { Concrete, Output, Input }

unsafe extern "C" fn finish_query_group(context: Context, path: Borrowed) {
    use std::collections::btree_map::Entry;
    let context = unsafe { &mut *context.cast::<QueryValueKey<'_>>() };
    let path = unsafe { &*path.cast::<bounds::Clause>() };
    let encoded = std::mem::take(&mut context.encoded);
    match context.terms.entry(encoded) {
        Entry::Occupied(mut group) => *group.get_mut() = bounds::Clause::either(group.get(), path),
        Entry::Vacant(group) => { group.insert(path.clone()); }
    }
}

unsafe extern "C" fn append_query_origin_key(context: Context, projection: KeyOriginProjection, value: Borrowed) {
    use crate::module::codec::{Encode, Writer};
    let context = unsafe { &mut *context.cast::<QueryValueKey<'_>>() };
    let mut writer = Writer::default();
    match projection {
        KeyOriginProjection::Concrete => unsafe { *value.cast::<u32>() }.encode(&mut writer),
        KeyOriginProjection::Output => {
            context.encoded.insert(canonical_output_key(unsafe { &*value.cast::<Output>() }, context.outputs));
            return;
        }
        KeyOriginProjection::Input => {
            2u8.encode(&mut writer);
            unsafe { value.cast::<Input>().as_ref() }.encode(&mut writer);
        }
    }
    context.encoded.insert(writer.0);
}

fn query_value(value: &Residency, wanted: Option<&Input>, outputs: &Outputs, writer: &mut crate::module::codec::Writer) {
    use crate::module::codec::Encode;
    let mut key = QueryValueKey { outputs, encoded: BTreeSet::new(), terms: BTreeMap::new() };
    let path = bounds::Clause::default();
    let wanted = wanted.map_or(ptr::null(), |input| ptr::from_ref(input).cast());
    unsafe {
        collect_query_value_key(
            ptr::from_mut(&mut key).cast(), value.raw(), ptr::from_ref(&path).cast(), wanted,
            append_query_origin_key, finish_query_group,
        );
    }
    key.terms.len().encode(writer);
    for (origins, path) in key.terms {
        origins.encode(writer);
        bounds::Condition::guard(path).encode(writer);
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

unsafe extern "C" fn collect_residency_family(out: Context, input: Borrowed) {
    unsafe { &mut *out.cast::<BTreeSet<Input>>() }.insert(unsafe { &*input.cast::<Input>() }.family());
}

pub(super) fn inputs(value: &Residency, out: &mut BTreeSet<Input>) {
    unsafe { visit_residency_inputs(value.raw(), ptr::from_mut(out).cast(), collect_residency_input); }
}

fn model_families(value: &Residency, depth: usize) -> Residency {
    match value.view() {
        ResidencyView::Selected(when, yes, no) => Residency::conditional(when.clone(), model_families(yes, depth), model_families(no, depth)),
        ResidencyView::Origins(origins) => rebuild_origins(origins, |origin, out| match origin {
            OriginView::Input(input) => {
                let (fields, _) = PartRows::project_parts(&input.fields, 3, depth);
                out.insert_input(&Input { parameter: input.parameter, fields });
            }
            other => push_origin_into(out, other),
        }),
        ResidencyView::Absent => Residency::absent(),
    }
}

struct ArgumentBinding<'a, 'iter> {
    prefix: &'a Input,
    value: &'a Residency,
    declared: &'a Arguments,
    actual: &'a Arguments,
    outputs: &'a Outputs,
    result: &'a mut Arguments,
    descendants: &'iter mut dyn Iterator<Item = &'a [Part]>,
    child: Input,
    suffix: &'a [Part],
}

impl ArgumentBinding<'_, '_> {
    fn resolve(&self, value: &Residency) -> Residency {
        let Some(bound) = value.bind(self.actual) else { return Residency::absent(); };
        if present(&bound, self.outputs) { bound } else { Residency::absent() }
    }
    fn child_from_suffix(&mut self) {
        self.child.fields.truncate(self.prefix.fields.len());
        self.child.fields.extend_from_slice(self.suffix);
    }
}

#[repr(C)]
struct ArgumentDescendant { fields: u64, bound: u32 }

unsafe extern "C" fn bind_root(context: Context) {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    let value = binding.resolve(binding.value);
    binding.result.insert(binding.prefix.clone(), value);
}

unsafe extern "C" fn next_descendant(context: Context) -> ArgumentDescendant {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    let Some(suffix) = binding.descendants.next() else { return ArgumentDescendant { fields: 0, bound: 0 }; };
    binding.suffix = suffix;
    binding.child_from_suffix();
    ArgumentDescendant { fields: binding.child.fields.len() as u64, bound: u32::from(binding.result.contains_key(&binding.child)) }
}

unsafe extern "C" fn declared_at(context: Context, fields: u64) -> u32 {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    binding.child.fields.truncate(fields as usize);
    u32::from(binding.declared.contains_key(&binding.child))
}

unsafe extern "C" fn bind_child(context: Context) {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    binding.child_from_suffix();
    let prefix_depth = binding.prefix.depth();
    let (model, model_depth) = PartRows::project_parts(&binding.child.fields, 1, 0);
    let depth = model_depth - prefix_depth;
    let shift = (0..prefix_depth).map(|index| (
        ValueIdentity::ElementIndex(index),
        bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(index + depth)),
    )).collect();
    let value = model_families(&binding.value.element_indices(&shift), depth)
        .project(&model[binding.prefix.fields.len()..], &path_selection(&model));
    let value = binding.resolve(&value);
    binding.result.insert(binding.child.clone(), value);
}

fn bind_arguments(declared: &Arguments, actual: &Arguments, bindings: &BTreeMap<ValueIdentity, bounds::Proof>, outputs: &Outputs) -> Arguments {
    let mut result = Arguments::new();
    for (prefix, source) in declared.iter() {
        let value = source.at_call(&scoped_indices(bindings, prefix.depth()));
        let mut families = BTreeSet::new();
        unsafe { visit_residency_inputs(value.raw(), ptr::from_mut(&mut families).cast(), collect_residency_family); }
        let mut descendants = families.iter().flat_map(|family| {
            actual.iter().skip_while(move |(input, _)| *input <= family).map_while(move |(input, _)| {
                if input.parameter != family.parameter { return None; }
                input.fields.strip_prefix(&*family.fields)
            })
        });
        let mut binding = ArgumentBinding {
            prefix, value: &value, declared, actual, outputs, result: &mut result,
            descendants: &mut descendants, child: prefix.clone(), suffix: &[],
        };
        unsafe {
            bind_argument(ptr::from_mut(&mut binding).cast(), prefix.fields.len() as u64,
                bind_root, next_descendant, declared_at, bind_child);
        }
    }
    result
}

struct QueryFrame<'a> {
    call: Cow<'a, Call>,
    key: Rc<Vec<u8>>,
    required: &'a Requirements,
    children: std::slice::Iter<'a, Call>,
}
impl<'a> QueryFrame<'a> {
    fn new(call: Cow<'a, Call>, key: Rc<Vec<u8>>, known: &'a super::native_function::ResidencyContracts<'a>) -> Self {
        let contract = known.get(&call.function);
        Self { call, key, required: &contract.required, children: contract.calls.iter() }
    }
}

struct ResidencyQuery<'a> {
    known: &'a super::native_function::ResidencyContracts<'a>,
    outputs: &'a Outputs,
    wanted: Option<&'a Input>,
    source: &'a Source,
    span: Span,
    current: QueryFrame<'a>,
    parents: Vec<QueryFrame<'a>>,
    active: BTreeSet<Rc<Vec<u8>>>,
    required: Requirements,
    deferred: bool,
    error: Option<Diagnostic>,
}

impl ResidencyQuery<'_> {
    fn consume(&mut self) -> bool {
        let mut resolution = SourceResolution { outputs: self.outputs, active: BTreeSet::new() };
        let wanted = self.wanted.map_or(ptr::null(), |input| ptr::from_ref(input).cast());
        for (input, target, guards) in self.current.required.iter() {
            if guards.is_empty() { continue; }
            let call = &self.current.call;
            let bindings = scoped_indices(&call.bindings, input.depth());
            let Some(value) = argument_value(&call.arguments, input, || {
                input.selection().into_iter().map(|(index, proof)| (index, proof.at_call(&bindings))).collect()
            }) else { continue; };
            let guard_ctx = (&call.path, &bindings);
            let mut deferred = u32::from(self.deferred);
            let ok = unsafe {
                check_residency_query_guards(
                    ptr::from_ref(&guard_ctx).cast_mut().cast(), ptr::from_mut(&mut resolution).cast(),
                    ptr::from_mut(&mut self.required).cast(), value.raw(), wanted,
                    ptr::from_mut(&mut deferred).cast(), guards.as_ptr(), target, output_ops(),
                    project_query_guard, compare_possible, resolve_output_origin, visit_path_overlaps,
                )
            };
            self.deferred = deferred != 0;
            if ok == 0 {
                unsafe extern "C" {
                    #[link_name = "bootstrap.ownership_diagnostics::format_residency_parameter_diagnostic"]
                    fn format_residency_parameter_diagnostic(
                        function_name: crate::names::Bytes, parameter_index: u64, path_text: crate::names::Bytes,
                        gpu: u32, context: *mut std::ffi::c_void,
                        emit: unsafe extern "C" fn(*mut std::ffi::c_void, u32, crate::names::Bytes),
                    );
                }
                let path_text = format!("{:?}", input.fields);
                let mut out = (0u32, String::new());
                unsafe {
                    format_residency_parameter_diagnostic(
                        crate::names::Bytes::new(&call.function), (input.parameter + 1) as u64,
                        crate::names::Bytes::new(&path_text), u32::from(target != Target::Cpu),
                        ptr::from_mut(&mut out).cast(), record_body_diagnostic,
                    );
                }
                self.error = Some(Diagnostic { source: self.source.clone(), span: self.span, code: "B266", message: out.1 });
                return false;
            }
        }
        true
    }
}

unsafe extern "C" fn project_query_guard(context: Context, condition: Borrowed) -> Context {
    let (call_path, bindings) = unsafe { &*context.cast::<(&bounds::Clause, &BTreeMap<ValueIdentity, bounds::Proof>)>() };
    let condition = unsafe { &*condition.cast::<bounds::Condition>() };
    bounds::Clause::both(call_path, &condition.projected_case(true, bindings)).into_raw()
}

unsafe extern "C" fn consume_query_frame(context: Context) -> u32 {
    u32::from(unsafe { &mut *context.cast::<ResidencyQuery<'_>>() }.consume())
}

unsafe extern "C" fn next_query_child(context: Context) -> Borrowed {
    unsafe { &mut *context.cast::<ResidencyQuery<'_>>() }.current.children.next().map_or(ptr::null(), |child| ptr::from_ref(child).cast())
}

unsafe extern "C" fn leave_query_frame(context: Context) -> u32 {
    let query = unsafe { &mut *context.cast::<ResidencyQuery<'_>>() };
    query.active.remove(&query.current.key);
    let Some(parent) = query.parents.pop() else { return 0; };
    query.current = parent;
    1
}

unsafe extern "C" fn project_query_child(context: Context, child: Borrowed) -> Context {
    let query = unsafe { &*context.cast::<ResidencyQuery<'_>>() };
    let child = unsafe { &*child.cast::<Call>() };
    let call = &query.current.call;
    bounds::Clause::both(&call.path, &bounds::Condition::guard(child.path.clone()).projected_case(true, &call.bindings)).into_raw()
}

unsafe extern "C" fn store_query_child(context: Context, child: Borrowed, path: Context) -> u32 {
    let query = unsafe { &mut *context.cast::<ResidencyQuery<'_>>() };
    let declared = unsafe { &*child.cast::<Call>() };
    let parent = &query.current.call;
    let arguments = bind_arguments(&declared.arguments, &parent.arguments, &parent.bindings, query.outputs);
    let bindings = declared.bindings.iter().map(|(id, proof)| (*id, proof.at_call(&parent.bindings))).collect();
    let path = unsafe { path.cast::<bounds::Clause>().read() };
    let child = Call { function: declared.function.clone(), arguments: Arc::new(arguments), bindings, path };
    let key = Rc::new(query_key(&child, query.wanted, query.outputs));
    if !query.active.insert(Rc::clone(&key)) { return 0; }
    let frame = QueryFrame::new(Cow::Owned(child), key, query.known);
    query.parents.push(std::mem::replace(&mut query.current, frame));
    1
}

fn query(call: &Call, known: &super::native_function::ResidencyContracts<'_>, outputs: &Outputs, wanted: Option<&Input>,
    source: &Source, span: Span, deferred: bool) -> Result<(Requirements, bool)> {
    let required = Requirements::new();
    if !call.path.possible() { return Ok((required, deferred)); }
    let key = Rc::new(query_key(call, wanted, outputs));
    let current = QueryFrame::new(Cow::Borrowed(call), Rc::clone(&key), known);
    let mut query = ResidencyQuery {
        known, outputs, wanted, source, span, current, parents: Vec::new(),
        active: BTreeSet::from([key]), required, deferred, error: None,
    };
    unsafe {
        traverse_residency_query(
            ptr::from_mut(&mut query).cast(),
            consume_query_frame, next_query_child, leave_query_frame,
            project_query_child, compare_possible, store_query_child,
        );
    }
    match query.error {
        Some(error) => Err(error),
        None => Ok((query.required, query.deferred)),
    }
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
    let mut resolution = SourceResolution { outputs, active: BTreeSet::new() };
    let local_req: *mut Requirements = ptr::from_mut(&mut check.local);
    let failed = unsafe {
        check_loop_residency(
            ptr::from_mut(&mut check).cast(), ptr::from_mut(&mut resolution).cast(), local_req.cast(),
            inputs.uses.as_ptr().cast(), inputs.uses.len(), std::mem::size_of::<Use>(), std::mem::align_of::<Use>(),
            std::mem::offset_of!(LoopBackedge, before), std::mem::offset_of!(LoopBackedge, after),
            std::mem::offset_of!(LoopBackedge, path), output_ops(),
            begin_loop_check, collect_loop_backedge, compare_possible, resolve_output_origin, visit_path_overlaps,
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
    visit(target, &mut Input::new(0), &mut |data, input| {
        let depth = input.fields.iter().filter(|part| matches!(part, Part::Elements)).count();
        let shifts = (0..indices).map(|i| (ValueIdentity::ElementIndex(i), ValueIdentity::ElementIndex(i + depth))).collect();
        let choice = choice.output_bound(&shifts);
        data.residency = match (model_location(incoming, &input.fields), model_location(previous, &input.fields)) {
            (Some(a), Some(b)) => Residency::conditional(choice, a.residency.clone(), b.residency.clone()),
            (Some(a), None) => Residency::conditional(choice, a.residency.clone(), Residency::absent()),
            (None, Some(b)) => Residency::conditional(choice, Residency::absent(), b.residency.clone()),
            (None, None) => Residency::absent(),
        };
    });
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
    if data.residency.bind_into(arguments, &mut scratch, false) {
        1
    } else {
        data.residency = Residency::default();
        0
    }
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

type OutputPaths = BTreeMap<Vec<Part>, Residency>;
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
    let actual = arguments.values().map(|value| DependencyItem { kind: DependencyItemKind::Residency, value: value.raw() });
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

struct OutputLookup<'a> { paths: &'a OutputPaths, fields: &'a [Part] }

unsafe extern "C" fn lookup_output_path(context: Context, fields: u64) -> Borrowed {
    let lookup = unsafe { &*context.cast::<OutputLookup<'_>>() };
    lookup.paths.get(&lookup.fields[..fields as usize]).map_or(ptr::null(), |value| ptr::from_ref(value).cast())
}

fn output_source(output: &Output, outputs: &Outputs) -> Option<Residency> {
    let paths = outputs[&output.function].get(&output.kind)?;
    let mut lookup = OutputLookup { paths, fields: &output.fields };
    let fields = lookup.fields.len();
    let prefix = unsafe { find_residency_prefix(ptr::from_mut(&mut lookup).cast(), fields as u64, lookup_output_path) };
    let value = unsafe { prefix.residency.cast::<Residency>().as_ref() }?;
    if value.is_absent() { return None; }
    let (fields, depth) = PartRows::project_parts(&output.fields, 1, 0);
    let selection = path_selection(&fields);
    let bindings = scoped_indices(output.bindings.iter().filter(|(id, _)| !matches!(id, ValueIdentity::ElementIndex(_))), depth);
    let arguments = output.arguments.iter().map(|(input, value)| (input.clone(), value.scope_indices(depth, input.depth()))).collect();
    let fields = &fields[prefix.fields..];
    let removed = PartRows::depth_of(fields);
    let value = value.scope_indices(removed, 0).project(fields, &selection).at_call(&bindings);
    let selected = output.bindings.iter()
        .filter(|(id, _)| matches!(id, ValueIdentity::ElementIndex(index) if *index < depth))
        .map(|(id, proof)| (*id, proof.clone())).collect();
    value.element_indices(&selected).bind(&arguments).map(|value| {
        let outer = value.index_names().into_iter().filter_map(|id| match id {
            ValueIdentity::ElementIndex(index) if index >= depth => Some((id, bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(index - depth)))),
            _ => None,
        }).collect();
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

fn canonical_output_key(output: &Output, outputs: &Outputs) -> Vec<u8> {
    use std::collections::btree_map::Entry;
    let mut output = Cow::Borrowed(output);
    let mut visited = BTreeMap::new();
    loop {
        let entry = match visited.entry(output_source_key(&output)) {
            Entry::Occupied(entry) => return entry.remove_entry().0,
            Entry::Vacant(entry) => entry,
        };
        let Some(source) = output_source(&output, outputs) else { return entry.into_key(); };
        let ResidencyView::Origins(mut origins) = source.view() else { return entry.into_key(); };
        if origins.len() != 1 { return entry.into_key(); }
        let Some(OriginView::Output(next)) = origins.next() else { return entry.into_key(); };
        let next = next.clone();
        entry.insert(());
        output = Cow::Owned(next);
    }
}

struct SourceResolution<'a> {
    outputs: &'a Outputs,
    active: BTreeSet<Vec<u8>>,
}

unsafe fn run_resolve_source(context: Context, value: Borrowed, path: Borrowed, result: *mut Residency, check_root: u32) -> u32 {
    unsafe { resolve_residency_source(context, value, path, result, check_root, output_ops(), compare_possible, resolve_output_origin) }
}

unsafe extern "C" fn resolve_output_origin(context: Context, path: Borrowed, target: *mut Residency, output: Borrowed) -> u32 {
    let output = unsafe { &*output.cast::<Output>() };
    let resolution = unsafe { &mut *context.cast::<SourceResolution<'_>>() };
    let key = output_source_key(output);
    if !resolution.active.insert(key.clone()) { return 0; }
    let value = output_source(output, resolution.outputs);
    let mut found = 0;
    if let Some(value) = value {
        let mut projected = Residency::absent();
        let result = if target.is_null() { ptr::null_mut() } else { ptr::from_mut(&mut projected) };
        found = unsafe { run_resolve_source(context, value.raw(), path, result, 0) };
        if let Some(result) = unsafe { target.as_mut() } { result.join(&projected); }
    }
    unsafe { &mut *context.cast::<SourceResolution<'_>>() }.active.remove(&key);
    found
}

fn present(value: &Residency, outputs: &Outputs) -> bool {
    let mut resolution = SourceResolution { outputs, active: BTreeSet::new() };
    let path = bounds::Clause::default();
    unsafe { run_resolve_source(ptr::from_mut(&mut resolution).cast(), value.raw(), ptr::from_ref(&path).cast(), ptr::null_mut(), 0) != 0 }
}

fn evaluate(value: &Residency, outputs: &Outputs, path: &bounds::Clause) -> Residency {
    let mut resolution = SourceResolution { outputs, active: BTreeSet::new() };
    let mut result = Residency::absent();
    unsafe { run_resolve_source(ptr::from_mut(&mut resolution).cast(), value.raw(), ptr::from_ref(path).cast(), &mut result, 1); }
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
enum EmptyElements { Skip, Record }

unsafe extern "C" fn snapshot_dataset(context: Context, residency: Context, parts: Borrowed, count: usize) {
    let paths = unsafe { &mut *context.cast::<OutputPaths>() };
    let fields = unsafe { std::slice::from_raw_parts(parts.cast::<Part>(), count) }.to_vec();
    paths.insert(fields, unsafe { &*residency.cast::<Residency>() }.clone());
}

pub(super) fn output_paths(returned: Option<&Returned>, written: &[Option<Returned>]) -> BTreeMap<OutputKind, OutputPaths> {
    let returned = returned.into_iter().map(|value| (OutputKind::Returned, value));
    let written = written.iter().enumerate().filter_map(|(index, value)| value.as_ref().map(|value| (OutputKind::Written(index), value)));
    returned.chain(written).filter_map(|(kind, value)| {
        let mut paths = OutputPaths::new();
        unsafe {
            walk_resource_paths(
                ptr::from_mut(&mut paths).cast(), ptr::from_ref(value).cast_mut().cast(), 0,
                std::mem::offset_of!(application::DataPayload, residency),
                std::mem::offset_of!(application::DataPayload, elements),
                EmptyElements::Record, snapshot_dataset, dataset_maximum, owned_availability, availability_field,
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
    #[link_name = "bootstrap.residency_analysis::collect_query_value_key"]
    fn collect_query_value_key(context: Context, value: Borrowed, path: Borrowed, wanted: Borrowed,
        append: unsafe extern "C" fn(Context, KeyOriginProjection, Borrowed),
        finish_group: unsafe extern "C" fn(Context, Borrowed));
    #[link_name = "bootstrap.residency_analysis::bind_argument"]
    fn bind_argument(context: Context, prefix: u64, bind_root: unsafe extern "C" fn(Context),
        next_descendant: unsafe extern "C" fn(Context) -> ArgumentDescendant,
        declared_at: unsafe extern "C" fn(Context, u64) -> u32, bind_child: unsafe extern "C" fn(Context));
    #[link_name = "bootstrap.residency_analysis::check_residency_query_guards"]
    fn check_residency_query_guards(query_ctx: Context, source_ctx: Context, required: Context,
        value: Borrowed, wanted: Borrowed, deferred_slot: Context, guards_tree: Borrowed, target: Target, ops: OutputOps,
        project_guard: unsafe extern "C" fn(Context, Borrowed) -> Context,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        output: unsafe extern "C" fn(Context, Borrowed, *mut Residency, Borrowed) -> u32,
        overlaps: unsafe extern "C" fn(Borrowed) -> u32) -> u32;
    #[link_name = "bootstrap.residency_analysis::traverse_residency_query"]
    fn traverse_residency_query(context: Context, consume: unsafe extern "C" fn(Context) -> u32,
        next_child: unsafe extern "C" fn(Context) -> Borrowed, leave: unsafe extern "C" fn(Context) -> u32,
        project: unsafe extern "C" fn(Context, Borrowed) -> Context, possible: unsafe extern "C" fn(Borrowed) -> u32,
        enter: unsafe extern "C" fn(Context, Borrowed, Context) -> u32);
    #[link_name = "bootstrap.residency_analysis::check_loop_residency"]
    fn check_loop_residency(context: Context, source_ctx: Context, local_req: Context,
        uses: Borrowed, count: usize, stride: usize, payload_offset: usize,
        before_offset: usize, after_offset: usize, path_offset: usize, ops: OutputOps,
        begin: unsafe extern "C" fn(Context), collect: unsafe extern "C" fn(Context, Borrowed) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        output: unsafe extern "C" fn(Context, Borrowed, *mut Residency, Borrowed) -> u32,
        overlaps: unsafe extern "C" fn(Borrowed) -> u32) -> Borrowed;
    #[link_name = "bootstrap.residency_analysis::collect_residency_dependencies"]
    fn collect_residency_dependencies(names: Context, cursor: Context,
        calls: Borrowed, call_count: usize, call_stride: usize, call_fn_offset: usize, call_args_offset: usize,
        residency_offset: usize, elements_offset: usize, output_fn_offset: usize, output_args_offset: usize,
        next: unsafe extern "C" fn(Context) -> DependencyItem, insert: unsafe extern "C" fn(Context, Borrowed),
        maximum: unsafe extern "C" fn(Context) -> u32, owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context,
        arguments_tree: unsafe extern "C" fn(Borrowed) -> Borrowed);
    #[link_name = "bootstrap.residency_analysis::find_residency_prefix"]
    fn find_residency_prefix(context: Context, fields: u64, lookup: unsafe extern "C" fn(Context, u64) -> Borrowed) -> ResidencyPrefix;
    #[link_name = "bootstrap.residency_analysis::resolve_residency_source"]
    fn resolve_residency_source(context: Context, value: Borrowed, path: Borrowed, result: *mut Residency,
        check_root: u32, ops: OutputOps, possible: unsafe extern "C" fn(Borrowed) -> u32,
        output: unsafe extern "C" fn(Context, Borrowed, *mut Residency, Borrowed) -> u32) -> u32;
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
}
