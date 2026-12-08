use super::*;
use std::{ffi::c_void, ptr};

#[allow(dead_code)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub(super) enum Parameter { Acceleration, Texture, Dataset, Tile, Ordinary }

#[allow(dead_code)]
#[repr(u32)]
pub(super) enum DomainLayout {
    Accept,
    Reject,
    PlainLayout,
}

#[repr(C)]
pub(super) struct DomainParameter {
    pub form: Parameter,
    pub layout: DomainLayout,
}

#[allow(dead_code)]
#[repr(u32)]
enum DomainAccessError {
    None,
    Acceleration,
    Dataset,
    Uniform,
}

#[repr(C)]
pub(super) struct DomainBinding {
    access_error: DomainAccessError,
    pub view_check: u32,
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Facts { dataset: u32, acceleration: u32, texture: u32, tile: u32 }

#[derive(Clone, Copy)]
#[repr(C)]
struct Mode { application: u32, c_abi: u32, cooperative: u32 }

#[allow(dead_code)]
#[repr(u32)]
enum ProgramNeed { Done, Buffer, Texture }
#[repr(C)]
#[derive(Clone, Copy)]
struct BindingCursor { index: u64, data: u64, texture: u64, acceleration: u64, phase: u32, form: Parameter }
#[repr(C)]
struct BindingFacts { present: u32, shape: Facts }
#[allow(dead_code)]
#[repr(u32)]
enum BindingAction { Frame, Calls, Cooperative, Acceleration, Texture, Bind, Tile, BindElements, Resources, Arrays, Completions }
#[allow(dead_code)]
#[repr(u32)]
enum BindingNeed { Failed, Dataset, Type, Ordinary, Elements, Resolve, Assume, Outputs, Done }
#[repr(C)]
struct BindingHost {
    next: unsafe extern "C" fn(*mut c_void) -> BindingFacts,
    apply: unsafe extern "C" fn(*mut c_void, BindingAction, BindingCursor) -> u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct DatasetFacts { ordinary_cpu: u32, by_value: u32, inout: u32 }
#[allow(dead_code)]
#[repr(u32)]
enum DatasetAction { Access, Components, Initialize, Device, OwnedAbi, Rebound, Owned, Layout, BorrowedAbi, Borrowed }

#[repr(C)]
#[derive(Clone, Copy)]
struct OrdinaryFacts { owned: u32, components: u64, reference: ReferenceFacts }
#[allow(dead_code)]
#[repr(u32)]
enum OrdinaryAction {
    Register, ValueAbi, Value, Borrow, Residency, OwnedValue, PlainValue, AtomicParameter,
    Origin, LocalRead, LocalWrite, ReferenceWhole, ReferenceSplit, ReferenceWord, ReferencePlace,
    Initialize, AtomicReference, ReferenceType, ContentProof, EmptyProof, TemplateValue, OwnedReference, Reference,
}
#[allow(dead_code)]
#[repr(u32)]
enum OrdinaryNeed { Incoming = 1, Template, Done }

#[repr(C)]
#[derive(Default)]
struct CompletionFacts { present: u32, nested: u32, parent: u64, component: u64, input: u64 }
#[allow(dead_code)]
#[repr(u32)]
enum CompletionSource { Input, Returned }
#[repr(C)]
struct CompletionHost {
    next: unsafe extern "C" fn(*mut c_void) -> CompletionFacts,
    publish: unsafe extern "C" fn(*mut c_void, CompletionSource, u64, u64) -> u32,
}
#[allow(dead_code)]
#[repr(u32)]
enum ReturnAction { Inspect, Publish }

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::prepare_program_input"]
    fn prepare_program_input(phase: &mut u32, shape: Facts, context: *mut c_void,
        acceleration: unsafe extern "C" fn(*mut c_void)) -> ProgramNeed;
    #[link_name = "bootstrap.function_inputs::uniform_bytes"]
    fn program_uniform_bytes(buffers: u32) -> u32;
    #[link_name = "bootstrap.function_inputs::prepare_bindings"]
    fn prepare_bindings(cursor: &mut BindingCursor, mode: Mode, context: *mut c_void, host: BindingHost) -> BindingNeed;
    #[link_name = "bootstrap.function_inputs::prepare_dataset"]
    fn prepare_dataset(facts: DatasetFacts, resumed: u32, context: *mut c_void,
        apply: unsafe extern "C" fn(*mut c_void, DatasetAction, u64) -> u64) -> u32;
    #[link_name = "bootstrap.function_inputs::prepare_ordinary"]
    fn prepare_ordinary(previous: u32, mode: Mode, access: Access, facts: OrdinaryFacts, context: *mut c_void,
        apply: unsafe extern "C" fn(*mut c_void, OrdinaryAction, u64, ReferenceForm)) -> OrdinaryNeed;
    #[link_name = "bootstrap.function_inputs::prepare_completions"]
    fn prepare_completions(first: u64, context: *mut c_void, host: CompletionHost) -> u32;
    #[link_name = "bootstrap.function_inputs::prepare_return"]
    fn prepare_return(application: u32, c_abi: u32, result: u32, context: *mut c_void,
        apply: unsafe extern "C" fn(*mut c_void, ReturnAction) -> u32);
}

#[repr(C)]
struct UniformField {
    size: u32,
    alignment: u32,
}

#[repr(C)]
pub(super) struct DomainBytes {
    pub bytes: u32,
    pub exceeded: bool,
}

#[repr(C)]
struct DomainInputFields {
    shape: Facts,
    form: Parameter,
    access: Access,
    bound: u32,
    layout: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum DomainPlace { Texture, Acceleration, Uniform }

#[allow(dead_code)]
#[repr(u32)]
enum DomainQuery { Owns, Views, Size, Alignment }

#[allow(dead_code)]
#[derive(PartialEq, Eq)]
#[repr(u32)]
enum DomainWorkKind {
    Start, Resolve, Texture, Dataset, Done, Owned, Views,
    AccelerationAccess, DatasetAccess, UniformAccess,
}

#[repr(C)]
struct DomainWork {
    index: usize,
    kind: DomainWorkKind,
    binding: DomainBinding,
    form: Parameter,
    stride: u32,
}

#[repr(C)]
struct DomainParameterHost {
    context: *mut std::ffi::c_void,
    inspect: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> DomainInputFields,
    query: unsafe extern "C" fn(*const std::ffi::c_void, DomainQuery) -> u32,
    place: unsafe extern "C" fn(*mut std::ffi::c_void, usize, DomainPlace),
}

struct DomainParameters<'a, 'b> {
    parameters: &'a [Param],
    bindings: DomainBindings<'a>,
    layout: Option<Ty>,
    program: &'b mut Program,
    roots: &'b mut BTreeMap<String, Root>,
    entry: Option<&'b mut native_function::DomainEntry>,
}

struct UniformLayout<'a> {
    uniforms: &'a mut [Uniform],
    roots: &'a mut BTreeMap<String, Root>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::layout_uniforms"]
    fn native_layout_uniforms(
        buffers: u32,
        count: usize,
        texture_row_widths: u32,
        limit: u32,
        context: *mut std::ffi::c_void,
        field: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> UniformField,
        place: unsafe extern "C" fn(*mut std::ffi::c_void, usize, u32),
    ) -> DomainBytes;
    #[link_name = "bootstrap.function_inputs::domain_parameters"]
    fn native_domain_parameters(work: DomainWork, count: usize, gpu: u32, host: DomainParameterHost) -> DomainWork;
    #[link_name = "bootstrap.function_inputs::parameter_form"]
    fn native_parameter_form(facts: Facts) -> Parameter;
    #[link_name = "bootstrap.function_inputs::domain_result"]
    fn native_domain_result(unit: u32, arguments: usize, dataset: u32, tile: u32, view: u32) -> bool;
    #[link_name = "bootstrap.function_inputs::domain_parameter"]
    fn native_domain_parameter(facts: Facts, access: Access) -> DomainParameter;
    #[link_name = "bootstrap.function_inputs::resource_parameters"]
    fn resource_parameters(count:u64,context:*mut std::ffi::c_void,inspect:unsafe extern "C" fn(*mut std::ffi::c_void,u64)->u32,publish:unsafe extern "C" fn(*mut std::ffi::c_void,u64));
}

unsafe extern "C" fn uniform_field(context: *const std::ffi::c_void, index: usize) -> UniformField {
    let layout = unsafe { &*context.cast::<UniformLayout<'_>>() };
    let ty = &layout.uniforms[index].ty;
    UniformField { size: ty.size, alignment: ty.align }
}

unsafe extern "C" fn place_uniform(context: *mut std::ffi::c_void, index: usize, offset: u32) {
    let layout = unsafe { &mut *context.cast::<UniformLayout<'_>>() };
    let uniform = &mut layout.uniforms[index];
    uniform.offset = offset;
    layout.roots.insert(uniform.name.clone(), Root::Uniform(index));
}

pub(super) fn layout_uniforms(
    buffers: u32,
    texture_row_widths: u32,
    uniforms: &mut [Uniform],
    roots: &mut BTreeMap<String, Root>,
    limit: u32,
) -> DomainBytes {
    let count = uniforms.len();
    let mut layout = UniformLayout { uniforms, roots };
    unsafe {
        native_layout_uniforms(buffers, count, texture_row_widths, limit, std::ptr::from_mut(&mut layout).cast(), uniform_field, place_uniform)
    }
}

pub(super) fn domain_result(ty: &TypeName) -> bool {
    unsafe {
        native_domain_result(
            u32::from(ty.name == "void"), ty.arguments.len(), u32::from(ty.dataset),
            u32::from(ty.tile), u32::from(ty.view),
        )
    }
}

pub(super) fn parameter_form(param: &Param) -> Parameter {
    parameter_form_with_texture(param, param.ty.is_texture_resource())
}

pub(super) fn parameter_form_with_texture(param: &Param, texture: bool) -> Parameter {
    unsafe { native_parameter_form(facts_with_texture(param, texture)) }
}

pub(super) fn domain_parameter(param: &Param) -> DomainParameter {
    unsafe { native_domain_parameter(facts(param), param.access) }
}

unsafe extern "C" fn inspect_domain_parameter(context: *mut std::ffi::c_void, index: usize) -> DomainInputFields {
    let inputs = unsafe { &mut *context.cast::<DomainParameters<'_, '_>>() };
    let parameter = &inputs.parameters[index];
    match inputs.bindings.next().flatten() {
        Some(binding) => {
            inputs.layout = binding.layout;
            DomainInputFields {
                shape: Facts::default(), form: binding.form, access: parameter.access,
                bound: 1, layout: u32::from(inputs.layout.is_some()),
            }
        }
        None => DomainInputFields {
            shape: facts(parameter), form: Parameter::Ordinary, access: parameter.access,
            bound: 0, layout: 0,
        },
    }
}

unsafe extern "C" fn query_domain_layout(context: *const std::ffi::c_void, query: DomainQuery) -> u32 {
    let inputs = unsafe { &*context.cast::<DomainParameters<'_, '_>>() };
    let ty = inputs.layout.as_ref().unwrap();
    match query {
        DomainQuery::Owns => u32::from(ty.owns_resources()),
        DomainQuery::Views => u32::from(ty.contains_views()),
        DomainQuery::Size => ty.size,
        DomainQuery::Alignment => ty.align,
    }
}

unsafe extern "C" fn place_domain_parameter(context: *mut std::ffi::c_void, index: usize, place: DomainPlace) {
    let inputs = unsafe { &mut *context.cast::<DomainParameters<'_, '_>>() };
    let parameter = &inputs.parameters[index];
    match place {
        DomainPlace::Texture => {
            inputs.roots.insert(parameter.name.clone(), Root::Texture(inputs.program.textures.len()));
        }
        DomainPlace::Acceleration => {
            inputs.roots.insert(parameter.name.clone(), Root::Acceleration(inputs.program.accelerations.len()));
            inputs.program.accelerations.push(parameter.name.clone());
        }
        DomainPlace::Uniform => {
            let ty = inputs.layout.take().unwrap();
            if let Some(entry) = inputs.entry.as_deref_mut() { entry.uniform(&ty); }
            inputs.program.uniforms.push(Uniform { name: parameter.name.clone(), ty, offset: 0, ranges: Vec::new() });
        }
    }
}

#[inline(never)]
pub(super) async fn domain_parameters(
    world: &World,
    definition: &Definition,
    parameters: &[Param],
    bindings: DomainBindings<'_>,
    program: &mut Program,
    roots: &mut BTreeMap<String, Root>,
    entry: Option<&mut native_function::DomainEntry>,
) -> Result<()> {
    let count = match &bindings {
        DomainBindings::Owned(bindings) => parameters.len().min(bindings.len()),
        DomainBindings::Shared(bindings) => parameters.len().min(bindings.len()),
        DomainBindings::Unqualified => parameters.len(),
    };
    let target = program.target;
    let gpu = u32::from(target == Target::Gpu);
    let mut inputs = DomainParameters { parameters, bindings, layout: None, program, roots, entry };
    let mut work = DomainWork {
        index: 0, kind: DomainWorkKind::Start, form: Parameter::Ordinary, stride: 0,
        binding: DomainBinding { access_error: DomainAccessError::None, view_check: 0 },
    };
    let (source, module, imports) = (&definition.source, &definition.module, &definition.imports);
    loop {
        let host = DomainParameterHost {
            context: std::ptr::from_mut(&mut inputs).cast(),
            inspect: inspect_domain_parameter, query: query_domain_layout, place: place_domain_parameter,
        };
        work = unsafe { native_domain_parameters(work, count, gpu, host) };
        let (code, message) = match work.kind {
            DomainWorkKind::Resolve => {
                let parameter = &parameters[work.index];
                inputs.layout = Some(unsafe {
                    world.call(world.ty(&parameter.ty, source, parameter.span, module, imports)).await
                }?);
                continue;
            }
            DomainWorkKind::Texture => {
                let parameter = &parameters[work.index];
                inputs.program.textures.push(unsafe {
                    world.call(texture::binding(world, parameter, parameter.ty.texture_type().unwrap(), target, (source, module, imports))).await
                }?);
                if let Some(entry) = inputs.entry.as_deref_mut() { entry.texture(); }
                continue;
            }
            DomainWorkKind::Dataset => {
                let parameter = &parameters[work.index];
                let binding = inputs.program.buffers.len();
                let ty = inputs.layout.take().unwrap();
                let count = unsafe { world.call(world.shape(&parameter.ty.count, source, parameter.span, module, imports)).await }?;
                inputs.program.buffers.push(Buffer {
                    name: parameter.name.clone(), access: parameter.access, ty, stride: work.stride, count,
                });
                inputs.roots.insert(parameter.name.clone(), Root::Data(binding, parameter.access));
                if let Some(entry) = inputs.entry.as_deref_mut() { entry.dataset(); }
                continue;
            }
            DomainWorkKind::Owned => ("B224", "拥有结果属于CPU资源组织，不能成为program的普通存储或uniform"),
            DomainWorkKind::Views => ("B185", "含view的整域根需要read／inout dataset；write／atomic或uniform不能构造引用图"),
            DomainWorkKind::AccelerationAccess => ("B182", "acceleration 必须是 GPU program 的 read 资源"),
            DomainWorkKind::DatasetAccess => ("B101", "dataset 必须声明 read、write、inout 或 atomic"),
            DomainWorkKind::UniformAccess => ("B102", "标量参数按值传递；访问权限只用于 dataset"),
            DomainWorkKind::Done => return Ok(()),
            DomainWorkKind::Start => unsafe { std::hint::unreachable_unchecked() },
        };
        return source.fail(parameters[work.index].span, code, message);
    }
}

fn facts(p: &Param) -> Facts {
    facts_with_texture(p, p.ty.is_texture_resource())
}

fn facts_with_texture(p: &Param, texture: bool) -> Facts {
    Facts {
        dataset: u32::from(p.ty.dataset),
        acceleration: u32::from(p.ty.is_acceleration()),
        texture: u32::from(texture),
        tile: u32::from(p.ty.tile),
    }
}

#[inline(never)]
pub(super) async fn function_program<P: std::borrow::Borrow<Param>>(
    world: &World,
    name: &str,
    parameters: impl Iterator<Item = impl std::future::Future<Output = Result<P>>>,
    context: (&Source, &str, &crate::names::Imports, FunctionKind),
    target: Target,
    source_origin: Option<SourceOrigin>,
    mut retain: impl FnMut(P),
) -> Result<Program> {
    let (source, module, imports, _) = context;
    let mut buffers = Vec::new();
    let mut accelerations = Vec::new();
    let mut textures = Vec::new();
    struct AccelerationInput<'a> { name: &'a str, output: &'a mut Vec<String> }
    unsafe extern "C" fn add_acceleration(context: *mut c_void) {
        let input = unsafe { &mut *context.cast::<AccelerationInput<'_>>() };
        input.output.push(input.name.to_owned());
    }

    for next in parameters {
        let value = unsafe { world.call(next).await }?;
        let p = value.borrow();
        let mut texture = p.ty.texture_type();
        let shape = facts_with_texture(p, texture.is_some());
        let mut acceleration = AccelerationInput { name: &p.name, output: &mut accelerations };
        let mut phase = 0;
        loop {
            let need = unsafe { prepare_program_input(&mut phase, shape, ptr::from_mut(&mut acceleration).cast(), add_acceleration) };
            match need {
                ProgramNeed::Buffer => {
                    let ty = unsafe { world.call(cooperative::parameter_type(world, p, context, target)).await }?;
                    let count = unsafe { world.call(world.shape(&p.ty.count, source, p.span, module, imports)).await }?;
                    buffers.push(Buffer { name: p.name.clone(), access: p.access, stride: ir::align_up(ty.size, ty.align), ty, count });
                }
                ProgramNeed::Texture => {
                    textures.push(unsafe { world.call(texture::binding(world, p, texture.take().unwrap(), target, (source, module, imports))).await }?);
                }
                ProgramNeed::Done => break,
            }
        }
        retain(value);
    }
    let uniform_bytes = unsafe { program_uniform_bytes(buffers.len() as u32) };
    Ok(Program {
        name: name.to_owned(),
        source_origin,
        generated_origin: None,
        target,
        uniform_bytes,
        buffers,
        accelerations,
        textures,
        uniforms: Vec::new(),
        native_frame: None,
        resources: None,
        source_stages: 0,
        stages: Vec::new(),
        functions: Arc::from([]),
        prefix_requirements: Vec::new(),
        prefix_guarantees: Vec::new(),
        element_requirements: Vec::new(),
        element_guarantees: Vec::new(),
        length_requirements: Vec::new(),
        imports: BTreeMap::new(),
    })
}

fn origin(
    b: &Builder<'_>,
    definition: &Definition,
    name: &str,
    index: usize,
    p: &Param,
) -> Option<Arc<ParameterOrigin>> {
    match definition.syntax_origin {
        crate::frontend::DefinitionSyntax::Source => Some(Arc::new(ParameterOrigin::Parameter {
            index,
            name: p.name.clone(),
            instance: Arc::from(name),
            generated: false,
            site: b.source_at(p.span, SourceSyntax::Parameter),
        })),
        crate::frontend::DefinitionSyntax::CompiledInterface => None,
    }
}

fn parameter_value(ty: Ty, regs: Vec<Reg>) -> Value {
    let proof = bounds::Proof::default().view_parameters(&ty, &[], |i| ValueIdentity::Register(regs[i]));
    Value { ty, regs, proof, uniform: false, literal: false, constant: None }
}

fn content_proof(ty: &Ty, index: usize) -> bounds::Proof {
    bounds::Proof::parameter_content(index, ty.components.len())
        .view_parameters(ty, &[], |i| ValueIdentity::ParameterContent(index, i))
}

#[allow(dead_code)] // Values are returned by bootstrap.function_inputs.
#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum ReferenceForm { Empty, Whole, Split }

#[repr(C)]
pub(super) struct ReferenceLayout {
    pub(super) form: ReferenceForm,
    pub(super) count: usize,
}

#[derive(Clone,Copy,Default)]
#[repr(C)]
struct ReferenceFacts {
    array: u32,
    record: u32,
    view: u32,
    dataset: u32,
    variant: u32,
    enumeration: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::reference_layout"]
    fn b_reference_layout(facts: ReferenceFacts, components: usize, c_abi: u32) -> ReferenceLayout;
}

fn reference_facts(ty: &Ty) -> ReferenceFacts {
    ReferenceFacts {
        array: u32::from(ty.array.is_some()),
        record: u32::from(!ty.fields.is_empty()),
        view: u32::from(ty.view.is_some()),
        dataset: u32::from(ty.dataset.is_some()),
        variant: u32::from(ty.has_variants()),
        enumeration: u32::from(ty.enumeration),
    }
}

pub(super) fn reference_layout(ty: &Ty, c_abi: bool) -> ReferenceLayout {
    unsafe { b_reference_layout(reference_facts(ty), ty.components.len(), u32::from(c_abi)) }
}

fn ordinary_actions<F: FnMut(OrdinaryAction, usize, ReferenceForm)>(
    previous: u32, mode: Mode, access: Access, facts: OrdinaryFacts, mut apply: F,
) -> OrdinaryNeed {
    unsafe extern "C" fn apply_action<F: FnMut(OrdinaryAction, usize, ReferenceForm)>(
        context: *mut c_void, action: OrdinaryAction, component: u64, form: ReferenceForm,
    ) {
        unsafe { (&mut *context.cast::<F>())(action, component as usize, form) };
    }
    unsafe { prepare_ordinary(previous, mode, access, facts, ptr::from_mut(&mut apply).cast(), apply_action::<F>) }
}

async fn ordinary_parameter(
    b: &mut Builder<'_>, definition: &Definition, name: &str, mode: Mode, index: usize, p: &Param, ty: Ty,
    parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
) -> Result<()> {
    let facts = OrdinaryFacts { owned: u32::from(ty.owns_resources()), components: ty.components.len() as u64, reference: reference_facts(&ty) };
    let access = p.access;
    let mut ty = Some(ty);
    let mut regs = Vec::new();
    let mut value = None;
    let mut owned: Option<owned_values::OwnedValue> = None;
    let mut place: Option<Place> = None;
    let mut proof = None;
    let mut parameter_origin = None;
    let mut address = None;
    let mut component_addresses = BTreeMap::new();
    let mut words = Vec::new();
    let mut error = None;
    let mut previous = 0;
    loop {
        let need = ordinary_actions(previous, mode, access, facts, |action, component, form| match action {
            OrdinaryAction::Register => regs.push(b.reg(ty.as_ref().unwrap().components[component].0)),
            OrdinaryAction::ValueAbi => {
                inputs.extend(&regs);
                parameters.push(CallParameter::value(ty.as_ref().unwrap().clone()).with_origin(origin(b, definition, name, index, p)));
            }
            OrdinaryAction::Value => value = Some(parameter_value(ty.take().unwrap(), std::mem::take(&mut regs))),
            OrdinaryAction::Borrow => owned.as_mut().unwrap().borrow(),
            OrdinaryAction::Residency => residency::parameter(owned.as_mut().unwrap(), index),
            OrdinaryAction::OwnedValue => {
                error = b.bind_owned_value(&p.name, owned.take().unwrap(), p.span).err();
            }
            OrdinaryAction::PlainValue => { b.env.insert(p.name.clone(), Binding::Value(value.take().unwrap())); }
            OrdinaryAction::AtomicParameter => {
                b.env.insert(p.name.clone(), Binding::AtomicBorrow(Place::AtomicParameter(ty.take().unwrap())));
            }
            OrdinaryAction::Origin => parameter_origin = origin(b, definition, name, index, p),
            OrdinaryAction::LocalRead => {
                let ty = ty.take().unwrap();
                let (slots, storage) = b.local_slots(&ty);
                place = Some(Place::ReadOnlyLocal(ty, slots, storage, LocalRead::Borrow));
            }
            OrdinaryAction::LocalWrite => {
                let ty = ty.take().unwrap();
                let (slots, storage) = b.local_slots(&ty);
                place = Some(Place::Local(ty, slots, storage));
            }
            OrdinaryAction::ReferenceWhole => {
                let at = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
                inputs.extend(at);
                parameters.push(CallParameter::reference(ty.as_ref().unwrap().clone(), access).with_origin(parameter_origin.take()));
                address = Some(at);
            }
            OrdinaryAction::ReferenceSplit => {
                let (scalar, word) = ty.as_ref().unwrap().components[component];
                let at = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
                inputs.extend(at);
                parameters.push(CallParameter::reference(Ty::scalar(scalar), access).with_origin(parameter_origin.clone()));
                component_addresses.insert(word, at);
                words.push(word);
            }
            OrdinaryAction::ReferenceWord => words.push(ty.as_ref().unwrap().components[component].1),
            OrdinaryAction::ReferencePlace => {
                let address = match form {
                    ReferenceForm::Whole => ReferenceAddress::Contiguous(address.take().unwrap()),
                    ReferenceForm::Empty | ReferenceForm::Split => ReferenceAddress::Components(std::mem::take(&mut component_addresses)),
                };
                place = Some(Place::Reference {
                    words: std::mem::take(&mut words), ty: ty.take().unwrap(), address, scope: Some(index), access,
                });
            }
            OrdinaryAction::Initialize => b.initialize(place.as_ref().unwrap()),
            OrdinaryAction::AtomicReference => { b.env.insert(p.name.clone(), Binding::AtomicBorrow(place.take().unwrap())); }
            OrdinaryAction::ReferenceType => ty = Some(place.as_ref().unwrap().ty().clone()),
            OrdinaryAction::ContentProof => proof = Some(content_proof(place.as_ref().unwrap().ty(), index)),
            OrdinaryAction::EmptyProof => proof = Some(bounds::Proof::default()),
            OrdinaryAction::TemplateValue => {
                value = Some(Value {
                    ty: ty.take().unwrap(), regs: std::mem::take(&mut regs), proof: proof.take().unwrap(),
                    uniform: false, literal: false, constant: None,
                });
            }
            OrdinaryAction::OwnedReference => {
                let mut value = owned.take().unwrap();
                value.place = Some(place.take().unwrap());
                b.env.insert(p.name.clone(), Binding::OwnedValue(value));
            }
            OrdinaryAction::Reference => {
                b.env.insert(p.name.clone(), Binding::Owned(OwnedBinding {
                    proof: proof.take().unwrap(), place: place.take().unwrap(), uniform: false, initialization: None,
                }));
            }
        });
        previous = match need {
            OrdinaryNeed::Incoming => {
                owned = Some(unsafe { b.world.call(b.incoming_owned_value(value.take().unwrap())).await }?);
                1
            }
            OrdinaryNeed::Template => {
                let returned = unsafe { b.world.call(b.template_returned(value.take().unwrap(), access == Access::InOut)).await }?;
                let returns::Returned::OwnedValue(result) = returned else { unsafe { std::hint::unreachable_unchecked() } };
                owned = Some(result);
                2
            }
            OrdinaryNeed::Done => return error.map_or(Ok(()), Err),
        };
    }
}

#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
enum DatasetParameterWord { Root, Length, Stride, Offset }

#[repr(C)]
pub(super) struct ApplicationParameterInput {
    pub(super) root: Reg,
    pub(super) length: Reg,
    pub(super) scope: usize,
    pub(super) access: Access,
    pub(super) owned: u32,
    pub(super) output: u32,
}

#[repr(C)]
struct ApplicationParameterHost {
    context: *mut std::ffi::c_void,
    frame: unsafe extern "C" fn(*mut std::ffi::c_void) -> u32,
    register: unsafe extern "C" fn(*mut std::ffi::c_void, DatasetParameterWord) -> Reg,
    scope: unsafe extern "C" fn(*mut std::ffi::c_void) -> usize,
}

#[repr(C)]
struct DatasetParameterRegisters {
    registers: [Reg; 4],
    count: u32,
    stride: DatasetParameterWord,
    offset: DatasetParameterWord,
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::prepare_application_dataset"]
    fn prepare_application_dataset(access: Access, host: ApplicationParameterHost) -> ApplicationParameterInput;

    #[link_name = "bootstrap.function_inputs::dataset_parameter_registers"]
    fn dataset_parameter_registers(root: Reg, length: Reg, borrowed: u32, context: *mut std::ffi::c_void,
        register: unsafe extern "C" fn(*mut std::ffi::c_void, DatasetParameterWord) -> Reg) -> DatasetParameterRegisters;
}

struct ApplicationParameterEmission<'a, 'w> {
    builder: &'a mut Builder<'w>,
    root: Scalar,
    status: Result<()>,
}

impl ApplicationParameterEmission<'_, '_> {
    unsafe extern "C" fn frame(context: *mut std::ffi::c_void) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.status = state.builder.application_frame(state.builder.scope.span()).map(drop);
        u32::from(state.status.is_ok())
    }

    unsafe extern "C" fn register(context: *mut std::ffi::c_void, word: DatasetParameterWord) -> Reg {
        let state = unsafe { &mut *context.cast::<Self>() };
        let scalar = if matches!(word, DatasetParameterWord::Root) { state.root } else { Scalar::U32 };
        state.builder.reg(scalar)
    }

    unsafe extern "C" fn scope(context: *mut std::ffi::c_void) -> usize {
        unsafe { &mut *context.cast::<Self>() }.builder.application_output_scope()
    }
}

pub(super) fn application_parameter_input(builder: &mut Builder<'_>, scalar: Scalar, access: Access) -> Result<ApplicationParameterInput> {
    let mut state = ApplicationParameterEmission { builder, root: scalar, status: Ok(()) };
    let host = ApplicationParameterHost {
        context: std::ptr::from_mut(&mut state).cast(),
        frame: ApplicationParameterEmission::frame,
        register: ApplicationParameterEmission::register,
        scope: ApplicationParameterEmission::scope,
    };
    let input = unsafe { prepare_application_dataset(access, host) };
    state.status?;
    Ok(input)
}

struct DatasetRegisterEmission<'a, 'w> {
    builder: &'a mut Builder<'w>,
    descriptor: &'a Ty,
}

impl DatasetRegisterEmission<'_, '_> {
    unsafe extern "C" fn register(context: *mut std::ffi::c_void, word: DatasetParameterWord) -> Reg {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.builder.reg(state.descriptor.components[word as usize].0)
    }
}

fn dataset_registers(builder: &mut Builder<'_>, data: &application::Data, ty: &Ty, borrowed: bool) -> DatasetParameterRegisters {
    let mut state = DatasetRegisterEmission { builder, descriptor: ty };
    unsafe { dataset_parameter_registers(data.root.regs[0], data.length.regs[0], u32::from(borrowed),
        std::ptr::from_mut(&mut state).cast(), DatasetRegisterEmission::register) }
}

pub(in crate::check) fn publish_owned_dataset_parameter(builder: &mut Builder<'_>, data: &application::Data,
    origin: Option<Arc<ParameterOrigin>>, parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>) {
    let ty = Ty::owned_dataset(data.ty.syntax(), data.count);
    let words = dataset_registers(builder, data, &ty, false);
    parameters.push(CallParameter::value(ty).with_origin(origin));
    inputs.extend(&words.registers[..words.count as usize]);
}

impl DatasetParameterRegisters {
    fn input_value(&self, ty: &Ty, word: DatasetParameterWord) -> Value {
        let word = word as usize;
        Value { ty: Ty::scalar(ty.components[word].0), regs: vec![self.registers[word]],
            proof: bounds::Proof::default(), literal: false, uniform: false, constant: None }
    }
}

fn dataset_actions<F: FnMut(DatasetAction, usize) -> u64>(facts: DatasetFacts, resumed: u32, mut apply: F) -> bool {
    unsafe extern "C" fn apply_action<F: FnMut(DatasetAction, usize) -> u64>(
        context: *mut c_void, action: DatasetAction, component: u64,
    ) -> u64 {
        unsafe { (&mut *context.cast::<F>())(action, component as usize) }
    }
    unsafe { prepare_dataset(facts, resumed, ptr::from_mut(&mut apply).cast(), apply_action::<F>) != 0 }
}

async fn dataset_parameter(
    b: &mut Builder<'_>, definition: &Definition, name: &str, index: usize, data_index: usize, p: &Param,
    parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
) -> Result<Binding> {
    let facts = DatasetFacts {
        ordinary_cpu: u32::from(definition.function.kind() == FunctionKind::Value && b.program.target == Target::Cpu),
        by_value: u32::from(p.access == Access::Value),
        inout: u32::from(p.access == Access::InOut),
    };
    let mut data: Option<application::Data> = None;
    let mut ty = None;
    let mut root_scalar = Scalar::U32;
    let mut rebound = false;
    let mut binding = None;
    let mut resumed = 0;
    loop {
        let ready = dataset_actions(facts, resumed, |action, component| {
            match action {
                DatasetAction::Access => { b.view_access.insert(data_index, p.access); }
                DatasetAction::Components => return b.program.buffers[data_index].ty.components.len() as u64,
                DatasetAction::Initialize => {
                    let word = b.program.buffers[data_index].ty.components[component].1;
                    b.initialized.insert(Position::Element(data_index, word));
                }
                DatasetAction::Device => binding = Some(Binding::Data(b.dataset_view(data_index, p.access, true))),
                DatasetAction::OwnedAbi => {
                    let source = origin(b, definition, name, index, p);
                    publish_owned_dataset_parameter(b, data.as_ref().unwrap(), source, parameters, inputs);
                }
                DatasetAction::Rebound => rebound = application::rebound(definition.function.body().as_ref().unwrap(), &p.name),
                DatasetAction::Owned => binding = Some(Binding::ApplicationData(b.application_bind(data.take().unwrap(), rebound))),
                DatasetAction::Layout => {
                    let layout = Builder::borrowed_dataset_parameter_type(p.access, definition.execution);
                    root_scalar = layout.components[0].0;
                    ty = Some(layout);
                }
                DatasetAction::BorrowedAbi => {
                    let data = data.as_mut().unwrap();
                    let ty = ty.take().unwrap();
                    let words = dataset_registers(b, data, &ty, true);
                    data.layout = application::DataLayout::Parameter {
                        parameter: index, stride: words.input_value(&ty, words.stride), offset: words.input_value(&ty, words.offset),
                    };
                    parameters.push(CallParameter::value(ty).with_origin(origin(b, definition, name, index, p)));
                    inputs.extend(&words.registers[..words.count as usize]);
                }
                DatasetAction::Borrowed => binding = Some(Binding::ApplicationData(data.take().unwrap())),
            }
            0
        });
        if ready { return Ok(binding.take().unwrap()); }
        data = Some(unsafe { b.world.call(b.application_parameter(data_index, index, p.access, root_scalar)).await }?);
        resumed = 1;
    }
}

struct CompletionRows<'a, 'w, I> {
    builder: &'a mut Builder<'w>,
    parameters: &'a mut Vec<CallParameter>,
    inputs: &'a mut Vec<Reg>,
    span: Span,
    producer: I,
    result: Option<Ty>,
    error: Option<Diagnostic>,
}
impl<I: Iterator<Item = (CompletionFacts, Ty)>> CompletionRows<'_, '_, I> {
    unsafe extern "C" fn next(context: *mut c_void) -> CompletionFacts {
        let rows = unsafe { &mut *context.cast::<Self>() };
        let Some((facts, result)) = rows.producer.next() else { return CompletionFacts::default(); };
        rows.result = Some(result);
        facts
    }

    unsafe extern "C" fn publish(context: *mut c_void, source: CompletionSource, input: u64, component: u64) -> u32 {
        let rows = unsafe { &mut *context.cast::<Self>() };
        let b = &mut *rows.builder;
        let result = rows.result.take().unwrap();
        let source = match source {
            CompletionSource::Input => TaskCompletionSource::Input(rows.inputs[input as usize]),
            CompletionSource::Returned => TaskCompletionSource::Returned(rows.inputs[input as usize], component as usize),
        };
        let address = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
        match b.task_completion_layout(&result, rows.span) {
            Ok(layout) => {
                b.task_completions.entry(source).or_default().push((result, address));
                rows.parameters.push(CallParameter::reference(layout, Access::InOut));
                rows.inputs.extend(address);
                1
            }
            Err(error) => { rows.error = Some(error); 0 }
        }
    }

    fn prepare(mut self, first: u64) -> Result<()> {
        let host = CompletionHost { next: Self::next, publish: Self::publish };
        unsafe { prepare_completions(first, ptr::from_mut(&mut self).cast(), host); }
        self.error.map_or(Ok(()), Err)
    }
}

fn completion_inputs(
    b: &mut Builder<'_>, span: Span, parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
) -> Result<()> {
    let first = inputs.len() as u64;
    let (_, completions) = application::task_completion_parameters(parameters.iter().map(|parameter| match &parameter.kind {
        CallParameterKind::Value(ty) => (ty.components.len(), Some(ty)),
        CallParameterKind::Reference { .. } => (2, None),
    }), 0);
    let producer = completions.into_iter().map(|value| {
        let facts = match value.parent() {
            Some((parent, component)) => CompletionFacts {
                present: 1, nested: 1, parent: parent as u64, component: component as u64, input: 0,
            },
            None => CompletionFacts { present: 1, input: value.input() as u64, ..CompletionFacts::default() },
        };
        (facts, value.result)
    });
    CompletionRows { builder: b, parameters, inputs, span, producer, result: None, error: None }.prepare(first)
}

pub(super) fn return_inputs(
    b: &mut Builder<'_>, c_abi: bool, result: Option<&Ty>, parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
) {
    fn prepare<F: FnMut(ReturnAction) -> u32>(application: u32, c_abi: u32, result: u32, mut apply: F) {
        unsafe extern "C" fn apply_action<F: FnMut(ReturnAction) -> u32>(context: *mut c_void, action: ReturnAction) -> u32 {
            unsafe { (&mut *context.cast::<F>())(action) }
        }
        unsafe { prepare_return(application, c_abi, result, ptr::from_mut(&mut apply).cast(), apply_action::<F>); }
    }

    let mut task_results = None;
    prepare(u32::from(b.application_entry()), u32::from(c_abi), u32::from(result.is_some()), |action| {
        match action {
            ReturnAction::Inspect => {
                let values = result.unwrap().task_components();
                let present = !values.is_empty();
                task_results = Some(values);
                u32::from(present)
            }
            ReturnAction::Publish => {
                let address = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
                b.task_return_source = Some(address);
                parameters.push(CallParameter::reference(Ty::task_return_layout(&task_results.take().unwrap()), Access::Write));
                inputs.extend(address);
                0
            }
        }
    });
}

struct ResourceInputs<'a> {
    definition:&'a Definition,env:&'a BTreeMap<String,Binding>,pending:Option<&'a application::Data>,
    resources:BTreeMap<ValueIdentity,bounds::Proof>,
}
unsafe extern "C" fn inspect_resource(context:*mut std::ffi::c_void,index:u64)->u32 {
    let context=unsafe{&mut *context.cast::<ResourceInputs<'_>>()};
    let env=context.env;let parameter=context.definition.function.params().at(index as usize);
    context.pending=match env.get(parameter.name()){Some(Binding::ApplicationData(data))=>Some(data),_=>None};
    u32::from(context.pending.is_some())
}
unsafe extern "C" fn publish_resource(context:*mut std::ffi::c_void,index:u64) {
    let context=unsafe{&mut *context.cast::<ResourceInputs<'_>>()};let mut proof=bounds::Proof::default();
    proof.set_view_borrow(0,view::resource_borrow(context.pending.take().unwrap()));
    context.resources.insert(ValueIdentity::ResourceParameter(index as usize,0),proof);
}
struct BindingSetup<'a, 'w, 's> {
    b: &'a mut Builder<'w>,
    instance: &'s crate::generics::Instance,
    name: &'s str,
    producer: std::slice::Iter<'s, Param>,
    parameter: Option<&'s Param>,
    binding: Option<Binding>,
    ty: Option<Ty>,
    paths: BTreeSet<residency::Input>,
    resources: BTreeMap<ValueIdentity, bounds::Proof>,
    requirements: Vec<contracts::Requirement>,
    parameters: Vec<CallParameter>,
    inputs: Vec<Reg>,
    error: Option<Diagnostic>,
}

impl BindingSetup<'_, '_, '_> {
    const HOST: BindingHost = BindingHost { next: Self::next, apply: Self::apply };

    unsafe extern "C" fn next(context: *mut c_void) -> BindingFacts {
        let setup = unsafe { &mut *context.cast::<Self>() };
        setup.parameter = setup.producer.next();
        BindingFacts {
            present: u32::from(setup.parameter.is_some()),
            shape: setup.parameter.map_or_else(Facts::default, facts),
        }
    }

    unsafe extern "C" fn apply(context: *mut c_void, action: BindingAction, cursor: BindingCursor) -> u32 {
        let setup = unsafe { &mut *context.cast::<Self>() };
        let b = &mut *setup.b;
        let d = &setup.instance.definition;
        match action {
            BindingAction::Frame => match b.application_frame(d.function.span()) {
                Ok(frame) => {
                    setup.parameters.push(CallParameter::value(frame.ty).with_origin(Some(Arc::new(ParameterOrigin::Frame))));
                    setup.inputs.extend(frame.regs);
                }
                Err(error) => { setup.error = Some(error); return 0; }
            }
            BindingAction::Calls => b.calls.push(setup.name.into()),
            BindingAction::Cooperative => b.cooperative_root = Some(0),
            BindingAction::Acceleration => setup.binding = Some(Binding::Acceleration(cursor.acceleration as usize)),
            BindingAction::Texture => {
                let p = setup.parameter.as_ref().unwrap();
                let address = b.reg(Scalar::U64);
                let source = origin(b, d, setup.name, cursor.index as usize, p);
                setup.parameters.push(CallParameter::value(Ty::scalar(Scalar::U64)).with_origin(source));
                setup.inputs.push(address);
                let mut resource = texture::TextureReference::binding(cursor.texture as usize);
                resource.source.parameter = Some(address);
                setup.binding = Some(Binding::Texture(resource));
            }
            BindingAction::Bind => {
                b.env.insert(setup.parameter.take().unwrap().name.clone(), setup.binding.take().unwrap());
            }
            BindingAction::Tile => {
                let p = setup.parameter.take().unwrap();
                let tile = b.tiles.len();
                b.tiles.push(CheckedTile { source: TileOrigin::Parameter(setup.ty.take().unwrap()), width: TileWidth::Parameter, access: p.access });
                b.bind_tile(&p.name, tile);
            }
            BindingAction::BindElements => application::bind_parameter_elements(b, setup.instance.into(), &std::mem::take(&mut setup.paths)),
            BindingAction::Resources => {
                let mut context = ResourceInputs { definition: d, env: &b.env, pending: None, resources: BTreeMap::new() };
                unsafe { resource_parameters(d.function.params().len() as u64, ptr::from_mut(&mut context).cast(), inspect_resource, publish_resource) };
                setup.resources = context.resources;
            }
            BindingAction::Arrays => b.materialize_input_bindings(),
            BindingAction::Completions => {
                if let Err(error) = completion_inputs(b, d.function.span(), &mut setup.parameters, &mut setup.inputs) {
                    setup.error = Some(error);
                    return 0;
                }
            }
        }
        1
    }
}

#[inline(never)]
pub(super) async fn function_parameters(
    b: &mut Builder<'_>, instance: &crate::generics::Instance, name: &str, bound_parameters: &[Param],
) -> Result<(Vec<CallParameter>, Vec<Reg>, BTreeSet<(ContractKind, ContractPredicate)>)> {
    let world = b.world;
    let d = &instance.definition;
    let mode = Mode {
        application: u32::from(b.application.is_some()),
        c_abi: u32::from(d.function.c_abi()),
        cooperative: u32::from(d.function.kind() == FunctionKind::Cooperative),
    };
    let context: (&Source, &str, &crate::names::Imports, FunctionKind) = (&d.source, &d.module, &d.imports, d.function.kind());
    let mut cursor = BindingCursor { index: 0, data: 0, texture: 0, acceleration: 0, phase: 0, form: Parameter::Ordinary };
    let mut setup = BindingSetup {
        b, instance, name, producer: bound_parameters.iter(), parameter: None, binding: None, ty: None,
        paths: BTreeSet::new(), resources: BTreeMap::new(), requirements: Vec::new(), parameters: Vec::new(),
        inputs: Vec::new(), error: None,
    };
    let mut output_contracts = BTreeSet::new();
    loop {
        let need = unsafe { prepare_bindings(&mut cursor, mode, ptr::from_mut(&mut setup).cast(), BindingSetup::HOST) };
        let b = &mut *setup.b;
        match need {
            BindingNeed::Failed => return Err(setup.error.take().unwrap()),
            BindingNeed::Dataset => {
                setup.binding = Some(unsafe { world.call(dataset_parameter(b, d, name, cursor.index as usize,
                    cursor.data as usize, setup.parameter.as_ref().unwrap(), &mut setup.parameters, &mut setup.inputs)).await }?);
            }
            BindingNeed::Type => setup.ty = Some(unsafe {
                world.call(cooperative::parameter_type(world, setup.parameter.as_ref().unwrap(), context, b.program.target)).await
            }?),
            BindingNeed::Ordinary => unsafe { world.call(ordinary_parameter(b, d, name, mode, cursor.index as usize,
                setup.parameter.take().unwrap(), setup.ty.take().unwrap(), &mut setup.parameters, &mut setup.inputs)).await }?,
            BindingNeed::Elements => {
                let mut env = std::mem::take(&mut b.env);
                setup.paths = unsafe { world.call(contracts::element_input_paths(b, instance.into(), &mut env, None)).await }?;
                b.env = env;
            }
            BindingNeed::Resolve => {
                let env = std::mem::take(&mut b.env);
                let resolved = unsafe { world.call(contracts::resolve(b, instance.into(),
                    &LexicalScope::Function(instance.clone()), &env, &setup.resources)).await };
                b.env = env;
                setup.requirements = resolved?;
            }
            BindingNeed::Assume => {
                let mut env = std::mem::take(&mut b.env);
                unsafe { world.call(contracts::assume(b, instance.into(), &mut env, &std::mem::take(&mut setup.requirements))).await }?;
                b.env = env;
            }
            BindingNeed::Outputs => output_contracts = unsafe { world.call(outputs::contract_predicates(b, instance)).await }?,
            BindingNeed::Done => return Ok((setup.parameters, setup.inputs, output_contracts)),
        }
    }
}

pub(super) mod texture {
    use super::*;
    use crate::ast::TextureType;
    #[derive(Clone)]
    pub(in crate::check) struct TextureReference {
        pub source: TextureSource,
        pub uniform: bool,
    }
    impl TextureReference {
        pub fn binding(binding: usize) -> Self {
            Self {
                source: TextureSource {
                    binding,
                    element: None,
                    parameter: None,
                },
                uniform: true,
            }
        }
        pub fn shape(&self, program: &Program) -> Option<u32> {
            if self.source.element.is_some() {
                None
            } else {
                program.textures[self.source.binding].count
            }
        }
    }
    #[derive(Default)]
    #[repr(C)]
    struct TextureParameterType { dimensions: u32, format: u32, array: u32 }

    impl From<TextureType<'_>> for TextureParameterType {
        fn from(texture: TextureType<'_>) -> Self {
            Self {
                dimensions: texture.dimension.components() as u32,
                format: wire_format(texture.format),
                array: u32::from(texture.length.is_some()),
            }
        }
    }

    #[repr(C)]
    struct TextureResourceType { dimensions: u32, format: u32, count: u32, access: Access }

    #[allow(dead_code)] // Produced by B.
    #[derive(Clone, Copy, PartialEq, Eq)]
    #[repr(u32)]
    enum TextureBorrow { Access, Mismatch, Match, Length }

    #[allow(dead_code)] // Produced by B.
    #[repr(u32)]
    enum TextureLength { Empty, Match, Mismatch }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::texture_borrow"]
        fn texture_borrow(access: Access, parameter: TextureParameterType, resource: TextureResourceType) -> TextureBorrow;

        #[link_name = "bootstrap.function_inputs::texture_length"]
        fn texture_length(declared: u32, actual: u32, compare: u32) -> TextureLength;
    }

    // Zero means an unspecified format. Actual encoded formats start at zero.
    fn wire_format(format: Option<TextureFormat>) -> u32 {
        format.map_or(0, |format| format as u32 + 1)
    }

    async fn array_length(
        world: &World,
        length: crate::ast::BorrowedShape<'_>,
        context: (&Source, &str, &crate::names::Imports),
        span: Span,
        actual: Option<u32>,
    ) -> Result<Option<u32>> {
        let (source, module, imports) = context;
        let count = unsafe {
            world.call(constant::borrowed_shape(world, Some(length), source, span, module, imports)).await
        }?.unwrap();
        match unsafe { texture_length(count, actual.unwrap_or(0), u32::from(actual.is_some())) } {
            TextureLength::Empty => source.fail(span, "B239", "纹理资源数组长度必须为正"),
            TextureLength::Match => Ok(Some(count)),
            TextureLength::Mismatch => Ok(None),
        }
    }

    pub(in crate::check) async fn shape(
        world: &World,
        texture: TextureType<'_>,
        context: (&Source,&str,&crate::names::Imports),
        span: Span,
    ) -> Result<Option<u32>> {
        let Some(length) = texture.length else { return Ok(None); };
        unsafe { world.call(array_length(world, length, context, span, None)).await }
    }

    pub(in crate::check) async fn binding(
        world: &World,
        param: &Param,
        texture: TextureType<'_>,
        target: Target,
        context: (&Source, &str, &crate::names::Imports),
    ) -> Result<TextureBinding> {
        let kind = match unsafe { texture_binding(param.access, texture.into(), u32::from(target == Target::Gpu)) } {
            TextureBindingChoice::Sampled2D => TextureBindingKind::Sampled2D,
            TextureBindingChoice::Sampled3D => TextureBindingKind::Sampled3D,
            TextureBindingChoice::Storage2D => TextureBindingKind::Storage2D,
            TextureBindingChoice::Invalid => return context.0.fail(param.span, "B239",
                "纹理需要 read 权限，GPU 的 write 纹理需要明确格式的单张 texture2d"),
        };
        Ok(TextureBinding {
            name: param.name.clone(),
            count: unsafe { world.call(shape(world, texture, context, param.span)).await }?,
            kind,
            format: texture.format,
        })
    }

    async fn borrow_match(
        world: &World,
        param: &Param,
        binding: &TextureBinding,
        count: Option<u32>,
        context: (&Source, &str, &crate::names::Imports),
    ) -> Result<TextureBorrow> {
        let texture = param.ty.texture_type();
        let parameter = texture.map(TextureParameterType::from).unwrap_or_default();
        let resource = TextureResourceType {
            dimensions: binding.dimension().components() as u32,
            format: wire_format(binding.format),
            count: count.unwrap_or(0),
            access: match binding.kind {
                TextureBindingKind::Sampled2D | TextureBindingKind::Sampled3D => Access::Read,
                TextureBindingKind::Storage2D => Access::Write,
            },
        };
        match unsafe { texture_borrow(param.access, parameter, resource) } {
            TextureBorrow::Length => {
                let length = texture.unwrap().length.unwrap();
                let matched = unsafe { world.call(array_length(world, length, context, param.span, Some(count.unwrap_or(0)))).await }?;
                Ok(if matched.is_some() { TextureBorrow::Match } else { TextureBorrow::Mismatch })
            }
            result => Ok(result),
        }
    }

    pub(in crate::check) async fn compatible(
        world: &World,
        param: &Param,
        binding: &TextureBinding,
        count: Option<u32>,
        context: (&Source, &str, &crate::names::Imports),
    ) -> Result<bool> {
        Ok(unsafe { world.call(borrow_match(world, param, binding, count, context)).await }? == TextureBorrow::Match)
    }

    impl Builder<'_> {
        pub(in crate::check) async fn texture_parameter(&self, param: &Param, resource: &TextureReference, context:(&Source,&str,&crate::names::Imports), span: Span) -> Result<()> {
            let binding = &self.program.textures[resource.source.binding];
            match unsafe { self.world.call(borrow_match(self.world, param, binding, resource.shape(self.program), context)).await }? {
                TextureBorrow::Match => Ok(()),
                TextureBorrow::Access => self.fail(span, "B239", "纹理借用必须使用实际资源的访问权限"),
                TextureBorrow::Mismatch => self.fail(span, "B239", "纹理维度、格式或资源数组形状与借用参数不一致"),
                TextureBorrow::Length => unreachable!(),
            }
        }
        pub(in crate::check) async fn texture_argument(&mut self, expr: &Expr) -> Result<Option<TextureReference>> {
            let source=expr.source_view();let signature=expr.signature_node();
            let mut cursor=LexicalCursor{phase:0,flags:0,index:0,part:0};let mut facts=TextureArgumentFacts{present:0,array:0,bounded:0};
            let mut resource=None;let mut count=None;let mut value=None;
            loop{let step=unsafe{texture_argument_step(cursor,signature,TextureArgumentFacts{..facts})};cursor=step.cursor;match step.need{
                TextureArgumentNeed::Binding=>{resource=match self.env.get(source.text(step.name)){Some(Binding::Texture(resource))=>Some(resource.clone()),_=>None};facts.present=u32::from(resource.is_some());},
                TextureArgumentNeed::Resource=>return Ok(resource.take()),
                TextureArgumentNeed::Base=>{let base=expr.child(cursor.part);resource=unsafe{self.world.call(self.texture_argument(&base)).await}?;facts.present=u32::from(resource.is_some());},
                TextureArgumentNeed::Shape=>{count=resource.as_ref().unwrap().shape(self.program);facts.array=u32::from(count.is_some());},
                TextureArgumentNeed::BadShape=>return self.fail(expr.child::<crate::syntax::wire::ExprNode>(cursor.part).span(),"B239","纹理下标需要资源数组"),
                TextureArgumentNeed::Index=>{let index=expr.child(cursor.index);value=unsafe{self.world.call(self.expr(&index)).await}?;facts.present=u32::from(value.is_some());},
                TextureArgumentNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&value.as_ref().unwrap().ty,expr.child::<crate::syntax::wire::ExprNode>(cursor.index).span())?,
                TextureArgumentNeed::Bounds=>facts.bounded=u32::from(self.index_in(value.as_ref().unwrap(),IndexDomain::Fixed(count.unwrap()),count.unwrap(),None)),
                TextureArgumentNeed::BadBounds=>return self.fail(expr.child::<crate::syntax::wire::ExprNode>(cursor.index).span(),"B137","纹理下标有效性无法静态证明；使用数组 length 或有界条件"),
                TextureArgumentNeed::Select=>{let mut resource=resource.take().unwrap();let value=value.take().unwrap();resource.source.element=Some(value.regs[0]);resource.uniform=value.uniform;return Ok(Some(resource));},
                TextureArgumentNeed::Empty=>return Ok(None),
                TextureArgumentNeed::BadArguments=>return self.fail(expr.span(),"B239","unsafe_read(纹理数组, u32 下标) 需要两个参数"),
                TextureArgumentNeed::BadSource=>return self.fail(expr.span(),"B239","需要已有的 texture2d／texture3d 资源名称"),
            }}
        }
        pub(in crate::check) async fn texture_store(&mut self, args: &Expressions, span: Span) -> Result<()> {
            match unsafe { texture_source_use(TextureUse::Store, u32::from(self.program.target == Target::Gpu),
                u32::from(self.in_function), args.len()) } {
                TextureAdmission::Ready => {}
                TextureAdmission::Context =>
                    return self.fail(span, "B239", "texture_store 只能在 GPU program 的 parallel 内使用"),
                TextureAdmission::Count =>
                    return self.fail(span, "B239", "texture_store(write texture2d, float4) 需要两个参数"),
            }
            let target = args.at(0);
            let Some(texture) = (unsafe { self.world.call(self.texture_argument(&target)).await })? else {
                return Ok(());
            };
            let binding = texture.source.binding;
            if !self.program.textures[binding].writable() {
                return self.fail(target.span(), "B239", "texture_store 需要 write texture2d");
            }

            let source = args.at(1);
            let ty = Ty::vector(Scalar::F32, 4);
            let Some(value) = (unsafe { self.world.call(self.expr_expected(&source, Some(&ty))).await })? else {
                return Ok(());
            };
            self.require_same(&ty, &value.ty, source.span())?;

            let offset = unsafe {
                texture_store_row(self.program.texture_row_width_start(), binding, self.program, storage_binding)
            };
            let row_width = self.reg(Scalar::U32);
            self.emit(InstKind::Uniform(row_width, offset));
            let x = self.reg(Scalar::U32);
            let y = self.reg(Scalar::U32);
            self.emit(InstKind::IntegerDivide {
                result: IntegerDivisionResult::Both { quotient: y, remainder: x },
                src: self.global_index,
                divisor: IntegerDivisor::Value(row_width),
            });
            self.emit(InstKind::TextureStore {
                texture: texture.source,
                coordinate: [x, y],
                value: std::array::from_fn(|component| value.regs[component]),
            });
            Ok(())
        }

        pub(in crate::check) async fn texture_sample(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
            let admission = unsafe { texture_source_use(TextureUse::Sample, 0, 0, args.len()) };
            if !matches!(admission, TextureAdmission::Ready) {
                return self.fail(span, "B239", "texture_sample(texture, float2／float3 坐标, f32 lod) 需要三个参数");
            }

            let texture_expr = args.at(0);
            let Some(texture) = (unsafe { self.world.call(self.texture_argument(&texture_expr)).await })? else {
                return Ok(None);
            };
            if texture.shape(self.program).is_some() {
                return self.fail(texture_expr.span(), "B239", "采样需要单张纹理；用下标选择资源数组元素");
            }
            let coordinate_expr = args.at(1);
            let Some(coordinate) = (unsafe { self.world.call(self.expr(&coordinate_expr)).await })? else {
                return Ok(None);
            };
            let lod_expr = args.at(2);
            let Some(lod) = (unsafe { self.world.call(self.expr(&lod_expr)).await })? else {
                return Ok(None);
            };

            let actual = &self.program.textures[texture.source.binding];
            let plan = unsafe {
                texture_sample_plan(actual.kind, u32::from(texture.uniform),
                    u32::from(coordinate.uniform), u32::from(lod.uniform))
            };
            if plan.dimensions == 0 {
                return self.fail(texture_expr.span(), "B239", "texture_sample 需要 read 纹理");
            }
            self.require_same(&Ty::vector(Scalar::F32, plan.dimensions as usize), &coordinate.ty, coordinate_expr.span())?;
            self.require_same(&Ty::scalar(Scalar::F32), &lod.ty, lod_expr.span())?;
            let proof = bounds::Proof::texture_sample(actual.format, &coordinate, &lod);
            let result = std::array::from_fn(|_| self.reg(Scalar::F32));
            self.emit(InstKind::TextureSample {
                result, texture: texture.source, coordinate: coordinate.regs, lod: lod.regs[0],
            });
            Ok(Some(Value {
                proof, literal: false, ty: Ty::vector(Scalar::F32, 4), regs: result.to_vec(),
                uniform: plan.uniform != 0, constant: None,
            }))
        }

    }

    #[repr(C)]struct TextureArgumentFacts{present:u32,array:u32,bounded:u32}
    #[repr(u32)]enum TextureArgumentNeed{Binding,Resource,Base,Shape,BadShape,Index,IndexType,Bounds,BadBounds,Select,Empty,BadArguments,BadSource}
    #[repr(C)]struct TextureArgumentStep{cursor:LexicalCursor,need:TextureArgumentNeed,name:crate::syntax::wire::Text}
    unsafe extern "C" {
        #[link_name = "bootstrap.function_body::texture_argument_step"]
        fn texture_argument_step(cursor: LexicalCursor, source: crate::syntax::wire::SignatureNode,
            facts: TextureArgumentFacts) -> TextureArgumentStep;
    }

    #[allow(dead_code)] // Produced by bootstrap.function_inputs.
    #[repr(u32)]
    enum TextureBindingChoice { Invalid = 0, Sampled2D = 2, Sampled3D = 3, Storage2D = 4 }

    #[repr(u32)]
    enum TextureUse { Sample, Store }

    #[allow(dead_code)] // Produced by bootstrap.function_body.
    #[repr(u32)]
    enum TextureAdmission { Ready, Context, Count }

    #[repr(C)]
    struct TextureSamplePlan { dimensions: u32, uniform: u32 }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::texture_binding"]
        fn texture_binding(access: Access, parameter: TextureParameterType, gpu: u32) -> TextureBindingChoice;
        #[link_name = "bootstrap.function_body::texture_source_use"]
        fn texture_source_use(use_kind: TextureUse, gpu: u32, in_function: u32, count: usize) -> TextureAdmission;
        #[link_name = "bootstrap.function_body::texture_sample_plan"]
        fn texture_sample_plan(kind: TextureBindingKind, texture_uniform: u32, coordinate_uniform: u32, lod_uniform: u32) -> TextureSamplePlan;
        #[link_name = "bootstrap.function_body::texture_store_row"]
        fn texture_store_row(first: u32, binding: usize, program: *const Program,
            storage: unsafe extern "C" fn(*const Program, usize) -> u32) -> u32;
    }

    unsafe extern "C" fn storage_binding(program: *const Program, index: usize) -> u32 {
        u32::from(unsafe { &*program }.textures[index].writable())
    }
}
