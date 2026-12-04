use crate::{
    Definition, World,
    ast::*,
    syntax::{Expr, ExprKind, Stmt, StmtKind, MatchArm, ParallelDomain, Block, Expressions, MatchArms},
    ir::{self, *},
};
mod append;
mod address;
mod array;
mod atomic;
mod collective;
mod bounds;
pub(crate) use bounds::{Proof, clear_ordered_tree};
mod callback;
mod constant;
mod source_call;
mod call_aliases;
mod call_arguments;
mod call_execution;
pub(crate) use constant::evaluate as evaluate_constant;
pub(crate) use constant::{ActiveDependencies, variant_discriminant};
mod application;
mod contracts;
mod cooperative;
mod effects;
pub(crate) mod external;
mod native_function;
mod residency;
pub(crate) use native_function::{check_domain, compile_module as compile_native_module, compiled_task_signature};
mod flow;
pub(crate) mod generics;
mod matrix;
mod operators;
mod numeric_literal;
mod owned_records;
mod user_owned;
mod owned_borrows;
mod owned_presence;
mod owned_values;
mod dataset_drop;
mod ownership;
pub(crate) mod outputs;
mod prefix;
pub(crate) use prefix::ElementProofs;
mod records;
mod results;
mod returns;
mod selection;
mod subgroup;
pub(crate) use application::compile_application;
mod texture;
mod tile;
mod view;
mod view_liveness;
mod view_contracts;
use flow::{Flow, LoopContext};
use ownership::Position;
use std::{
    borrow::Cow,
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
};

pub(crate) fn member_type(ty: &Ty, field: &str, source: &Source, span: Span) -> Result<(Ty, Vec<usize>)> {
    let mut indices = Vec::new();
    let selected = select_member(ty, field, source, span, Some(&mut indices))?;
    Ok((selected.into_owned(), indices))
}

pub(crate) fn member_type_only<'a>(
    ty: Cow<'a, Ty>, field: &str, source: &Source, span: Span,
) -> Result<Cow<'a, Ty>> {
    match ty {
        Cow::Borrowed(ty) => select_member(ty, field, source, span, None),
        Cow::Owned(ty) => select_member(&ty, field, source, span, None)
            .map(|selected| Cow::Owned(selected.into_owned())),
    }
}

fn select_member<'a>(
    ty: &'a Ty, field: &str, source: &Source, span: Span, indices: Option<&mut Vec<usize>>,
) -> Result<Cow<'a, Ty>> {
    use crate::ir::SourceMember;
    match crate::ir::source_member(ty, field) {
        SourceMember::Length => {
            if let Some(indices) = indices {
                indices.push(2);
            }
            Ok(Cow::Owned(Ty::scalar(Scalar::U32)))
        }
        SourceMember::Declared { ty: selected, offset } => {
            if let Some(indices) = indices {
                indices.extend(selected.components.iter().map(|(_, component)| {
                    ty.components.iter().position(|(_, position)| *position == offset + component).unwrap()
                }));
            }
            Ok(Cow::Borrowed(selected))
        }
        SourceMember::Swizzle { lanes, count } => {
            if let Some(indices) = indices {
                indices.extend(lanes[..count as usize].iter().map(|&lane| lane as usize));
            }
            Ok(Cow::Owned(Ty::vector(ty.components[0].0, count as usize)))
        }
        SourceMember::Issue(issue) => member_issue(issue, ty, field, source, span),
    }
}

fn member_issue<T>(issue: crate::ir::MemberIssue, ty: &Ty, field: &str, source: &Source, span: Span) -> Result<T> {
    use crate::ir::MemberIssue;
    match issue {
        MemberIssue::Variant => source.fail(span, "B269",
            "结果载荷通过 match 或 try 使用，不公开原始判别字／载荷字段"),
        MemberIssue::HiddenView => source.fail(span, "B185", "view 只公开只读 length，不公开设备地址分量"),
        MemberIssue::UnknownComponent => source.fail(span, "B139", format!("未知字段 {field}")),
        MemberIssue::ComponentBounds => source.fail(span, "B140", "向量分量越界"),
        MemberIssue::Missing => source.fail(span, "B141", format!("{} 没有字段 {field}", ty.name)),
    }
}

#[derive(Clone)]
enum Root {
    Data(usize, Access),
    Acceleration(usize),
    Texture(usize),
    Uniform(usize),
    Literal(Ty, Vec<Bits>, Option<Arc<GeneratedOrigin>>),
}
impl Root {
    fn reference_literal(self, reference: impl FnOnce() -> Option<Arc<SourceSite>>) -> Self {
        match self {
            Self::Literal(ty, bits, retained) => Self::Literal(ty, bits, Some(Arc::new(GeneratedOrigin {
                reason: GenerationReason::StageConstantReference,
                trigger: Some(GenerationAnchor::StageConstantReference { reference: reference(), retained }),
            }))),
            root => root,
        }
    }
}
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum TaskCompletionSource {
    Input(Reg),
    Returned(Reg,usize),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
enum ValueIdentity {
    Register(Reg),
    // 资源的长度身份不随每次装载而变化；只存在于编译期。
    DataLength(usize),
    TileLength,
    // 原生位置参数入口的内容身份，与传递地址的机器寄存器分开。
    ParameterContent(usize, usize),
    // 资源叶输入与重叠载荷中的view值分开命名，不占机器参数。
    ResourceParameter(usize, usize),
    // Semantic storage input, separate from native pointer bits and parameter contents.
    ParameterStorage(usize),
    ElementComponent(usize),
    ElementParent(usize, usize),
    // Bound ordinal in the original Data.elements scope, never a machine register.
    ElementIndex(usize),
    DatasetContent(usize, usize, usize),
    // The numeric storage snapshot produced by this actual call, not a machine argument.
    MemoryValue(usize, usize),
    LoopValue(usize, usize),
    TaskResult(usize),
    TaskCompletion(Reg, usize),
    TaskWorkCompletion(u32,u32),
    // 普通调用的实际任务返回句柄所确定的来源分支。
    TaskControl(Reg),
    // 普通返回实际交接的任务来源，按原结果分量命名。
    TaskReturnSource(usize),
}
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum IndexDomain {
    Data(usize),
    Fixed(u32),
    Tile,
    DataLength(usize),
    TileLength,
    View([ValueIdentity; 3]),
    ViewLength([ValueIdentity; 3]),
    ApplicationData(ValueIdentity),
    ApplicationLength(ValueIdentity),
    // 无符号整数关系；距离按数学整数解释，不进行机器回绕。
    Upper(ValueIdentity, u32), // value + distance <= limit
    Lower(ValueIdentity, u32), // value >= base + distance
    Room(ValueIdentity), // value + base <= u32::MAX
    Sum(ValueIdentity, ValueIdentity), // value == left + right，已证明不回绕
    Offset(ValueIdentity, u32), // value == base + amount，已证明不回绕
    Shifted(ValueIdentity, ValueIdentity, u32), // value + distance <= base + limit
    Computed(bounds::IntegerExpression),
    // Selected numeric snapshots inherit common bounds, never common value identity.
    CommonRange(ValueIdentity,Scalar,Scalar,Scalar,Scalar),
    KnownBits(Scalar,Bits,Bits),
    Floating(bounds::FloatingBound),
}
use bounds::domain_store::Domains;
#[derive(Clone)]
struct Value {
    proof: bounds::Proof,
    // 尚未由绑定、参数、返回值或显式构造固定类型的数值字面量表达式。
    literal: bool,
    ty: Ty,
    regs: Vec<Reg>,
    uniform: bool,
    constant: Option<Vec<Bits>>,
}
#[derive(Clone)]
enum Binding {
    DataReference(application::DataReference),
    ApplicationData(application::Data),
    OwnedValue(owned_values::OwnedValue),
    AtomicBorrow(Place),
    Owned(OwnedBinding),
    Value(Value),
    Data(DatasetView),
    Tile(TileView),
    ViewElement {
        view: Value,
        element: OwnedBinding,
    },
    Acceleration(usize),
    Texture(texture::TextureReference),
}
#[derive(Clone)]
struct OwnedBinding {
    place: Place,
    proof: bounds::Proof,
    uniform: bool,
    initialization: Option<Vec<Position>>,
}
#[derive(Clone)]
struct DatasetView {
    binding: usize,
    access: Access,
    whole: bool,
    projection: Vec<usize>,
    length: bounds::Proof,
}
#[derive(Clone)]
struct TileView {
    tile: usize,
    ty: Ty,
    words: Vec<u32>,
    length: bounds::Proof,
}
#[derive(Clone)]
enum CursorSource {
    ApplicationData(application::DataReference),
    Data(DatasetView),
    Tile(TileView),
    View(Value),
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum TileWidth {
    Fixed(u32),
    Parameter,
}
#[derive(Clone)]
struct ForLoop {
    name: String,
    begin: Value,
    limit: Value,
    data: Option<CursorSource>,
    borrowed: Option<ValueIdentity>,
    slot: usize,
    initialization: Vec<(application::Data, Vec<u32>)>,
}
enum TileOrigin {
    Input { binding: usize, word: u32, ty: Ty },
    Published(Value),
    Parameter(Ty),
}
struct CheckedTile {
    source: TileOrigin,
    width: TileWidth,
    access: Access,
}
impl CheckedTile {
    fn ty(&self) -> &Ty {
        match &self.source {
            TileOrigin::Input { ty, .. } | TileOrigin::Parameter(ty) => ty,
            TileOrigin::Published(value) => &value.ty,
        }
    }
}
#[derive(Clone, Eq)]
enum ReferenceAddress {
    Contiguous([Reg; 2]),
    Components(BTreeMap<u32, [Reg; 2]>),
    External { address: [Reg; 2], identity: address::Identity },
    Borrowed { address: [Reg;2], identity: address::Identity, borrow:view::Borrow, layout:address::Layout },
}
impl ReferenceAddress {
    fn component(&self, word: u32) -> ([Reg; 2], u32) {
        match self {
            Self::Contiguous(address) | Self::External { address, .. } | Self::Borrowed { address, .. } => (*address, word),
            Self::Components(addresses) => (addresses[&word], 0),
        }
    }
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum LocalRead { Value, Borrow }

#[derive(Clone, PartialEq, Eq)]
enum Place {
    Reference {
        ty: Ty,
        address: ReferenceAddress,
        scope: Option<usize>,
        words: Vec<u32>,
        access: Access,
    },
    ApplicationElement {
        ty: Ty,
        handle: Reg,
        identity: ValueIdentity,
        sources: Vec<ValueIdentity>,
        resource: view::Borrow,
        initialization: Option<(Position, ownership::ApplicationIndex)>,
        index: Reg,
        index_value: bounds::Operand,
        index_expression: Option<bounds::IntegerExpression>,
        parent: Option<Box<Place>>,
        element_layout: address::Layout,
        index_range: (u32, u32),
        stride: application::DataStride,
        words: Vec<u32>,
        access: Access,
    },
    // 独立函数检查的符号位置；program 内联直接借用调用方的实际 Place。
    AtomicParameter(Ty),
    ViewElement {
        ty: Ty,
        source: [ValueIdentity; 3],
        resource: view::Borrow,
        element_layout: address::Layout,
        address: [Reg; 2],
        index: Reg,
        stride: ElementStride,
        words: Vec<u32>,
    },
    TileElement {
        ty: Ty,
        tile: usize,
        index: Reg,
        words: Vec<u32>,
    },
    Local(Ty, Vec<usize>, std::ops::Range<usize>),
    ReadOnlyLocal(Ty, Vec<usize>, std::ops::Range<usize>, LocalRead),
    Indexed {
        ty: Ty,
        initialization: Vec<Position>,
        locations: Vec<Position>,
        base: Box<Place>,
        offset: Reg,
        words: Vec<u32>,
    },
    Element {
        ty: Ty,
        binding: usize,
        index: Reg,
        words: Vec<u32>,
        writable: bool,
    },
}

struct DomainCall {
    stage: usize,
    instance: crate::generics::Instance,
    arguments: Vec<Root>,
    write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    prefix_guarantees: Vec<PrefixRelation>,
    prefix_requirements: Vec<PrefixRelation>,
    element_guarantees: Vec<ElementFact>,
    element_requirements: Vec<ElementFact>,
    source: Option<Arc<SourceSite>>,
}
struct RangeContext {
    output_scopes: usize,
    view_model: view_contracts::Function,
    residency: residency::Inputs,
}

struct ExpandedDomain {
    program: Program,
    tail_writes: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    scopes: BTreeMap<usize, RangeContext>,
    calls: Vec<DomainCall>,
    outputs: Vec<crate::module::domain::Output>,
    elements: prefix::ElementProofs,
}
pub(crate) async fn compile_program(
    world: &World,
    instance: &crate::generics::Instance,
    signature: Option<KernelSignature>,
) -> Result<Program> {
    let input = DomainInput::Declaration { instance, signature: None };
    let KernelSignature { parameters, bindings } = match signature {
        Some(signature) => signature,
        None => unsafe { world.call(kernel_signature(world, instance)).await }?
            .ok_or_else(|| invalid_kernel_interface(input))?,
    };
    let mut functions = native_function::Module::default();
    let (expanded, _) = unsafe {
        world.call(expand_domain(world, input, &parameters, DomainBindings::Owned(bindings.into_iter()), &mut functions, None)).await
    }?;
    unsafe { world.call(native_function::finish_program(world, functions, expanded.program, expanded.scopes)).await }
}
#[derive(Clone, Copy)]
enum DomainInput<'a> {
    Declaration {
        instance: &'a crate::generics::Instance,
        signature: Option<&'a KernelSignature>,
    },
    Parallel {
        owner: &'a crate::generics::Instance,
        name: &'a str,
        parameters: &'a Arc<[Param]>,
        length_requirements: &'a [(usize, usize)],
        prefix_requirements: &'a [PrefixRelation],
        element_requirements: &'a [ElementFact],
        uniform_ranges: &'a [(usize, Vec<(usize, Vec<(Bits, Bits)>)>)],
        statement: &'a Stmt,
        element: &'a str,
        domain: &'a ParallelDomain,
        body: &'a Block,
        site: &'a Option<Arc<SourceSite>>,
    },
}
impl<'a> DomainInput<'a> {
    fn owner(self)->&'a crate::generics::Instance {
        match self {Self::Declaration { instance, .. }|Self::Parallel{owner:instance,..}=>instance}
    }
    fn name(self)->&'a str {
        match self {Self::Declaration { instance, .. }=>&instance.name,Self::Parallel{name,..}=>name}
    }
    fn span(self)->Span {
        match self {Self::Declaration { instance, .. }=>instance.definition.function.span(),Self::Parallel{statement,..}=>statement.span()}
    }
    fn target(self)->Target {
        match self {Self::Declaration { instance, .. }=>instance.definition.function.target(),Self::Parallel{..}=>Target::Cpu}
    }
    async fn parameters(self, world: &World) -> Result<Cow<'a, [Param]>> {
        match self {
            Self::Declaration { signature: Some(signature), .. } => Ok(Cow::Borrowed(&signature.parameters)),
            Self::Declaration { instance, signature: None } => {
                let mut parameters = Vec::new();
                for parameter in instance.parameters(world) {
                    parameters.push(unsafe { world.call(parameter).await }?);
                }
                Ok(Cow::Owned(parameters))
            }
            Self::Parallel { parameters, .. } => Ok(Cow::Borrowed(parameters)),
        }
    }
    fn source_origin(self)->Option<SourceOrigin> {
        match self {Self::Declaration { instance, .. }=>instance.definition.source_origin(),Self::Parallel{..}=>None}
    }
    fn syntax_context(self)->(Option<Arc<SourceOrigin>>,Arc<SourceContext>) {
        match self {
            Self::Declaration { instance, .. }=>instance.definition.syntax_context(Some(&instance.name)),
            Self::Parallel{site:Some(site),..}=>(Some(site.origin.clone()),site.context.clone()),
            Self::Parallel{site:None,..}=>(None,Arc::new(SourceContext{instance:None,inlined_at:Box::default(),domain_path:Arc::from([])})),
        }
    }
    fn operation_source(self,span:Span,syntax:SourceSyntax,path:&Arc<[DomainSite]>)->Option<Arc<SourceSite>> {
        let(origin,context)=self.syntax_context();
        origin.map(|origin|Arc::new(SourceSite{origin,context:Arc::new(SourceContext{domain_path:path.clone(),..(*context).clone()}),span,syntax}))
    }
}
fn invalid_kernel_interface(input: DomainInput<'_>) -> Diagnostic {
    Diagnostic {
        source: input.owner().definition.source.clone(),
        span: input.span(),
        code: "B266",
        message: "算法对象接口以借用数据与普通统一值交付结果；普通函数的独立调用／资源 ABI 产物尚未实现".into(),
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum DomainStage { Declaration, Parallel }

#[allow(dead_code)]
#[repr(u32)]
enum DomainFinish { Complete, Error, RequiresModule }

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::domain_contracts"]
    fn native_domain_contracts(
        parallel: u32,
        context: *mut std::ffi::c_void,
        declaration: unsafe extern "C" fn(*mut std::ffi::c_void),
        inherit: unsafe extern "C" fn(*mut std::ffi::c_void),
    ) -> DomainStage;
    #[link_name = "bootstrap.function_inputs::domain_finish"]
    fn native_domain_finish(
        stages: usize,
        calls: usize,
        standalone: u32,
        context: *mut std::ffi::c_void,
        guarantees: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> bool,
        call_stage: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> usize,
        tail: unsafe extern "C" fn(*mut std::ffi::c_void, usize),
    ) -> DomainFinish;
}

struct DomainContracts<'a, 'b> {
    input: DomainInput<'a>,
    program: &'b mut Program,
    roots: &'b BTreeMap<String, Root>,
    bound: Vec<FunctionContract>,
    guarantees: Result<Vec<(PrefixRelation, Span)>>,
}

unsafe extern "C" fn declare_domain_contracts(context: *mut std::ffi::c_void) {
    let c = unsafe { &mut *context.cast::<DomainContracts<'_, '_>>() };
    let instance = c.input.owner();
    let d = &instance.definition;
    c.bound = instance.contracts().collect();
    c.guarantees = (|| {
        c.program.length_requirements = contracts::root_lengths(c.roots, d, &c.bound)?;
        c.program.prefix_requirements = prefix::requirements(c.program, c.roots, d, &c.bound)?;
        prefix::declared_guarantees(c.program, c.roots, d, &c.bound)
    })();
}

unsafe extern "C" fn inherit_domain_contracts(context: *mut std::ffi::c_void) {
    let c = unsafe { &mut *context.cast::<DomainContracts<'_, '_>>() };
    let DomainInput::Parallel { parameters, length_requirements, prefix_requirements, element_requirements, uniform_ranges, .. } = c.input else {
        unsafe { std::hint::unreachable_unchecked() };
    };
    c.program.length_requirements.extend_from_slice(length_requirements);
    c.program.prefix_requirements.extend_from_slice(prefix_requirements);
    c.program.element_requirements.extend_from_slice(element_requirements);
    for (parameter, ranges) in uniform_ranges {
        if let Some(Root::Uniform(index)) = c.roots.get(&parameters[*parameter].name) {
            c.program.uniforms[*index].ranges.clone_from(ranges);
        }
    }
}

struct DomainCompletion<'a> {
    definition: &'a Definition,
    program: &'a mut Program,
    facts: &'a prefix::Facts,
    guarantees: Vec<(PrefixRelation, Span)>,
    calls: &'a [DomainCall],
    tail_writes: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    error: Option<Diagnostic>,
}

unsafe extern "C" fn publish_domain_guarantees(context: *mut std::ffi::c_void, stages: usize) -> bool {
    let c = unsafe { &mut *context.cast::<DomainCompletion<'_>>() };
    c.program.source_stages = stages;
    match prefix::proved_guarantees(
        c.program, c.definition, c.facts, &std::mem::take(&mut c.guarantees),
    ) {
        Ok(guarantees) => {
            c.program.prefix_guarantees = guarantees;
            true
        }
        Err(error) => {
            c.error = Some(error);
            false
        }
    }
}

unsafe extern "C" fn domain_call_stage(context: *const std::ffi::c_void, index: usize) -> usize {
    let c = unsafe { &*context.cast::<DomainCompletion<'_>>() };
    c.calls[index].stage
}

unsafe extern "C" fn complete_domain_tail(context: *mut std::ffi::c_void, start: usize) {
    let c = unsafe { &mut *context.cast::<DomainCompletion<'_>>() };
    c.tail_writes = Program::stage_write_regions(&c.program.stages[start..]);
    c.program.element_guarantees = c.facts.element_facts(c.program, Some(&c.tail_writes));
}

async fn expand_domain(
    world: &World,
    input: DomainInput<'_>,
    parameters: &[Param],
    bindings: DomainBindings<'_>,
    functions: &mut native_function::Module,
    entry: Option<&mut native_function::DomainEntry>,
) -> Result<(ExpandedDomain, Vec<FunctionContract>)> {
    let d = &input.owner().definition;
    let standalone = u32::from(entry.is_none());
    let mut env = BTreeMap::new();
    let mut program = Program {
        name: input.name().to_owned(),
        source_origin: input.source_origin(),
        generated_origin: None,
        target: input.target(),
        buffers: Vec::new(),
        accelerations: Vec::new(),
        textures: Vec::new(),
        uniforms: Vec::new(),
        uniform_bytes: 0,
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
    };
    unsafe {
        world.call(function_inputs::domain_parameters(world, d, parameters, bindings, &mut program, &mut env, entry)).await
    }?;
    let limit = world.worker.compiler().max_parameter_bytes();
    let bytes = function_inputs::layout_uniforms(program.buffers.len() as u32, &mut program.uniforms, &mut env, limit);
    if bytes.exceeded {
        return d.source.fail(input.span(), "B103", format!(
            "程序参数占 {} 字节，超过本次编译配置的 {} 字节参数上限；此处未查询实际设备能力", bytes.bytes, limit,
        ));
    }
    program.uniform_bytes = bytes.bytes;

    let mut contract = DomainContracts { input, program: &mut program, roots: &env, bound: Vec::new(), guarantees: Ok(Vec::new()) };
    let stage = unsafe {
        native_domain_contracts(
            u32::from(matches!(input, DomainInput::Parallel { .. })), std::ptr::from_mut(&mut contract).cast(),
            declare_domain_contracts, inherit_domain_contracts,
        )
    };
    let DomainContracts { bound: bound_contracts, guarantees, .. } = contract;
    let guarantees = guarantees?;
    if let DomainStage::Declaration = stage {
        program.element_requirements = unsafe {
            world.call(prefix::element_requirements(world, &program.buffers, &env, input.owner(), &bound_contracts)).await
        }?;
    }
    let mut facts = prefix::Facts::new(&program.prefix_requirements);
    facts.assume_elements(&program);
    let mut calls = Vec::new();
    let path = input.syntax_context().1.domain_path.clone();
    let mut scopes = BTreeMap::new();
    match stage {
        DomainStage::Declaration => unsafe {
            world.call(expand_program(world, input.owner(), &mut env, &mut program, &mut Vec::new(), &mut false,
                &mut facts, &mut calls, path, functions, &mut scopes)).await?;
        },
        DomainStage::Parallel => {
            let DomainInput::Parallel { statement, .. } = input else { unsafe { std::hint::unreachable_unchecked() } };
            unsafe {
                world.call(expand_stages(world, input, std::iter::once(statement.clone()), &mut env, &mut program,
                    &mut Vec::new(), &mut false, &mut facts, &mut calls, &path, functions, &mut scopes)).await?;
            }
        }
    }
    let stages = program.stages.len();
    let mut completion = DomainCompletion {
        definition: d, program: &mut program, facts: &facts, guarantees, calls: &calls,
        tail_writes: BTreeMap::new(), error: None,
    };
    let finish = unsafe {
        native_domain_finish(stages, calls.len(), standalone, std::ptr::from_mut(&mut completion).cast(),
            publish_domain_guarantees, domain_call_stage, complete_domain_tail)
    };
    match finish {
        DomainFinish::Complete => (),
        DomainFinish::Error => return Err(completion.error.unwrap()),
        DomainFinish::RequiresModule => return d.source.fail(
            input.span(), "B270", "跨对象域使用原生模块或应用入口编译；单个内核映像不包含其他模块的实现",
        ),
    }
    let DomainCompletion { tail_writes, .. } = completion;
    Ok((ExpandedDomain {
        program, tail_writes, scopes, calls, outputs: facts.outputs, elements: facts.elements,
    }, bound_contracts))
}

async fn expand_program(
    world: &World,
    instance: &crate::generics::Instance,
    env: &mut BTreeMap<String, Root>,
    program: &mut Program,
    stack: &mut Vec<String>,
    boundary: &mut bool,
    facts: &mut prefix::Facts,
    calls: &mut Vec<DomainCall>,
    domain_path: Arc<[DomainSite]>,
    functions: &mut native_function::Module,
    scopes: &mut BTreeMap<usize, RangeContext>,
) -> Result<()> {
    let d = &instance.definition;
    let key = format!("{}::{}", d.module, d.function.name());
    if stack.contains(&key) {
        return d
            .source
            .fail(d.function.span(), "B105", "计算程序递归调用没有静态阶段边界");
    }
    stack.push(key);
    unsafe { world.call(expand_stages(
        world,
        DomainInput::Declaration { instance, signature: None },
        d.function.body().as_ref().ok_or_else(|| Diagnostic {
            source: d.source.clone(), span: d.function.span(), code: "B270",
            message: "已编译整域入口没有可展开的实现体；CPU应用或CPU包装函数沿原生入口调用，域内部的已编译域组合尚未实现".into(),
        })?.iter(),
        env,
        program,
        stack,
        boundary,
        facts,
        calls,
        &domain_path,
        functions,
        scopes,
    )).await }?;
    stack.pop();
    Ok(())
}
fn operation_source(instance: &crate::generics::Instance, span: Span, syntax: SourceSyntax, domain_path: &Arc<[DomainSite]>) -> Option<Arc<SourceSite>> {
    let (origin, context) = instance.definition.syntax_context(Some(&instance.name));
    let context = Arc::new(SourceContext { domain_path: domain_path.clone(), ..(*context).clone() });
    origin.map(|origin| Arc::new(SourceSite { origin, context, span, syntax }))
}
fn begin_segment(program: &Program, facts: &prefix::Facts, calls: &mut [DomainCall]) {
    if let Some(call) = calls.last_mut() && call.stage == program.stages.len() {
        call.prefix_requirements = facts.relations();
        call.element_requirements = facts.element_facts(program, None);
    }
}

unsafe extern "C" fn apply_publish_parallel_initialization<F>(context: *mut std::ffi::c_void, need: StageWriteInitNeed, part: u64, facts: &mut StageWriteInitFacts)
where F: FnMut(StageWriteInitNeed, usize, &mut StageWriteInitFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, facts);
}
fn run_publish_parallel_initialization<F>(facts: &mut StageWriteInitFacts, mut apply: F)
where F: FnMut(StageWriteInitNeed, usize, &mut StageWriteInitFacts) {
    unsafe { publish_parallel_initialization(facts, std::ptr::from_mut(&mut apply).cast(), apply_publish_parallel_initialization::<F>) }
}

unsafe extern "C" fn apply_produce_parallel_output<F>(context: *mut std::ffi::c_void, need: ParallelOutputNeed, part: u64, facts: &mut ParallelOutputFacts)
where F: FnMut(ParallelOutputNeed, usize, &mut ParallelOutputFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, facts);
}
fn run_produce_parallel_output<F>(facts: &mut ParallelOutputFacts, mut apply: F)
where F: FnMut(ParallelOutputNeed, usize, &mut ParallelOutputFacts) {
    unsafe { produce_parallel_output(facts, std::ptr::from_mut(&mut apply).cast(), apply_produce_parallel_output::<F>) }
}

unsafe extern "C" fn apply_publish_parallel_effects<F>(context: *mut std::ffi::c_void, need: ParallelEffectsNeed, part: u64, facts: &mut ParallelEffectsFacts)
where F: FnMut(ParallelEffectsNeed, usize, &mut ParallelEffectsFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, facts);
}
fn run_publish_parallel_effects<F>(facts: &mut ParallelEffectsFacts, mut apply: F)
where F: FnMut(ParallelEffectsNeed, usize, &mut ParallelEffectsFacts) {
    unsafe { publish_parallel_effects(facts, std::ptr::from_mut(&mut apply).cast(), apply_publish_parallel_effects::<F>) }
}

unsafe extern "C" fn apply_initialize_parallel_environment<F>(context: *mut std::ffi::c_void, need: ParallelInitializeNeed, part: u64, flags: u32, facts: &mut ParallelInitializeFacts)
where F: FnMut(ParallelInitializeNeed, usize, u32, &mut ParallelInitializeFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, flags, facts);
}
fn run_initialize_parallel_environment<F>(facts: &mut ParallelInitializeFacts, mut apply: F)
where F: FnMut(ParallelInitializeNeed, usize, u32, &mut ParallelInitializeFacts) {
    unsafe { initialize_parallel_environment(facts, std::ptr::from_mut(&mut apply).cast(), apply_initialize_parallel_environment::<F>) }
}

unsafe extern "C" fn apply_parallel_relation<F: FnMut() -> Result<()>>(context: *mut std::ffi::c_void) -> u32 {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply() {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}
fn run_parallel_relations<F: FnMut() -> Result<()>>(count: u64, apply: F) -> Result<()> {
    let mut context = (apply, None);
    let complete = unsafe { produce_parallel_relations(count, std::ptr::from_mut(&mut context).cast(), apply_parallel_relation::<F>) };
    if complete == 0 { Err(context.1.unwrap()) } else { Ok(()) }
}

unsafe extern "C" fn apply_parallel_prepare<F>(context: *mut std::ffi::c_void, step: ParallelPrepareStep, facts: &mut ParallelPrepareFacts) -> u32
where F: FnMut(ParallelPrepareStep, &mut ParallelPrepareFacts) -> Result<()> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(step, facts) {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}
fn run_parallel_prepare<F>(resumed: u32, syntax: &ParallelDomain, facts: &mut ParallelPrepareFacts, apply: F) -> Result<ParallelPrepareStep>
where F: FnMut(ParallelPrepareStep, &mut ParallelPrepareFacts) -> Result<()> {
    let mut context = (apply, None);
    let step = unsafe { advance_parallel_prepare(resumed, syntax.signature_node(), facts,
        std::ptr::from_mut(&mut context).cast(), apply_parallel_prepare::<F>) };
    if matches!(step.need, ParallelPrepareNeed::Failed) { Err(context.1.unwrap()) } else { Ok(step) }
}

unsafe extern "C" fn apply_parallel_build<F>(context: *mut std::ffi::c_void, need: ParallelBuildNeed, offset: u32, facts: &mut ParallelBuildFacts) -> u32
where F: FnMut(ParallelBuildNeed, u32, &mut ParallelBuildFacts) -> Result<()> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(need, offset, facts) {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}
fn run_parallel_build<F>(phase: &mut u32, facts: &mut ParallelBuildFacts, apply: F) -> Result<ParallelBuildNeed>
where F: FnMut(ParallelBuildNeed, u32, &mut ParallelBuildFacts) -> Result<()> {
    let mut context = (apply, None);
    let need = unsafe { advance_parallel_build(phase, facts, std::ptr::from_mut(&mut context).cast(), apply_parallel_build::<F>) };
    if matches!(need, ParallelBuildNeed::Failed) { Err(context.1.unwrap()) } else { Ok(need) }
}
unsafe extern "C" fn commit_parallel_stage<F: FnMut(ParallelBuildNeed)>(context: *mut std::ffi::c_void, action: ParallelBuildNeed) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action);
}
fn finish_parallel_stage<F: FnMut(ParallelBuildNeed)>(facts: &ParallelBuildFacts, mut apply: F) {
    unsafe { publish_parallel_stage(facts, std::ptr::from_mut(&mut apply).cast(), commit_parallel_stage::<F>) }
}

struct StageSequence<'a, I> {
    body: &'a mut I,
    statement: &'a mut Option<Stmt>,
    env: &'a mut BTreeMap<String, Root>,
    program: &'a Program,
    facts: &'a mut prefix::Facts,
    first_stage: &'a mut usize,
}

impl<I: Iterator<Item = Stmt>> StageSequence<'_, I> {
    fn advance(&mut self, started: &mut u32, returned: u32) -> StageDispatch {
        let host = StageSequenceHost { next: Self::next, begin: Self::begin, outputs: Self::outputs };
        unsafe { advance_stage_sequence(started, returned, std::ptr::from_mut(self).cast(), host) }
    }

    unsafe extern "C" fn next(context: *mut std::ffi::c_void) -> StageSequenceSource {
        let sequence = unsafe { &mut *context.cast::<Self>() };
        *sequence.statement = sequence.body.next();
        match sequence.statement.as_ref() {
            Some(statement) => StageSequenceSource { present: 1, source: statement.signature_node() },
            None => StageSequenceSource {
                present: 0,
                source: crate::syntax::wire::SignatureNode {
                    storage: crate::syntax::wire::StorageView {
                        nodes: std::ptr::null_mut(), node_bytes: 0, text: std::ptr::null_mut(), text_bytes: 0,
                        source: std::ptr::null_mut(), source_bytes: 0,
                    },
                    offset: 0,
                },
            },
        }
    }

    unsafe extern "C" fn begin(context: *mut std::ffi::c_void) {
        let sequence = unsafe { &mut *context.cast::<Self>() };
        promote_stage_access(sequence.env, sequence.program, sequence.facts);
        *sequence.first_stage = sequence.program.stages.len();
    }

    unsafe extern "C" fn outputs(context: *mut std::ffi::c_void) {
        let sequence = unsafe { &mut *context.cast::<Self>() };
        let stages = &sequence.program.stages[*sequence.first_stage..];
        collective_initialized_outputs(sequence.program, stages, &mut sequence.facts.outputs);
    }
}

async fn expand_stages(
    world: &World,
    input: DomainInput<'_>,
    body: impl Iterator<Item=Stmt>,
    env: &mut BTreeMap<String, Root>,
    program: &mut Program,
    stack: &mut Vec<String>,
    boundary: &mut bool,
    facts: &mut prefix::Facts,
    calls: &mut Vec<DomainCall>,
    domain_path: &Arc<[DomainSite]>,
    functions: &mut native_function::Module,
    scopes: &mut BTreeMap<usize, RangeContext>,
) -> Result<bool> {
    let instance=input.owner();
    let d = &instance.definition;
    let mut body = body;
    let mut statement = None;
    let mut started = 0;
    let mut stage_returned = 0;
    let mut first_stage = 0;
    loop {
        let step = StageSequence { body: &mut body, statement: &mut statement, env, program, facts, first_stage: &mut first_stage }
            .advance(&mut started, stage_returned);
        if step.present == 0 { return Ok(stage_returned != 0); }
        let statement = statement.as_ref().unwrap();
        let start = step.syntax;
        match start.form {
            StageForm::Parallel => {
                    let source=statement.source_view();let name=source.text(start.name);let syntax:ParallelDomain=statement.child(start.expression);let body:Block=statement.list(start.body);
                begin_segment(program, facts, calls);
                let (mut b, domain, prefix, selection, operation_source, index) = unsafe { world.call(parallel_environment(
                    world, input, &statement, name, &syntax, env, program, facts,
                    &facts.elements, &facts.scopes, domain_path, functions,
                )).await }?;
                let mut phase=0;let mut control=ParallelBuildFacts{prefix:u32::from(prefix.is_some()),selection:u32::from(selection.is_some()),tiles:0,frame:0,used:0,scope:0,has_native:u32::from(program.native_frame.is_some()),native_frame:program.native_frame.unwrap_or(0),uniform_bytes:program.uniform_bytes};
                let mut inputs=0;let mut appended=Vec::new();let mut tiles=Vec::new();let mut range_frame=None;
                loop {
                    let need = run_parallel_build(&mut phase, &mut control, |need, offset, control| {
                        match need {
                    ParallelBuildNeed::Prefix=>{let limit=prefix.unwrap();b.reads.insert(limit.binding);b.cross_access.insert(limit.binding);},
                    ParallelBuildNeed::SetPrefix=>b.prefix=prefix,
                    ParallelBuildNeed::Access=>b.parallel_access(statement.span())?,
                    ParallelBuildNeed::Appends=>appended=parallel_relations(&b.appends,&facts.scopes,program,d,statement.span())?,
                    ParallelBuildNeed::Initialize=>parallel_initialized_outputs(&b,&mut facts.outputs,facts.scopes.outputs_start(),domain,prefix.is_some(),selection.is_some()),
                    ParallelBuildNeed::Tiles=>{tiles=b.lower_tiles(statement.span())?;control.tiles=u32::from(!tiles.is_empty());},
                    ParallelBuildNeed::Selection=>{let selection=selection.unwrap();b.reads.insert(selection.binding);b.cross_access.insert(selection.binding);},
                    ParallelBuildNeed::Frame => {
                        control.frame = u32::from(b.application.as_ref().and_then(|context| context.frame.as_ref()).is_some());
                        control.scope = u32::from(!b.view_model.uses.is_empty() || !b.view_model.calls.is_empty());
                    },
                    ParallelBuildNeed::FrameUse=>control.used=u32::from(ir::dataflow::parallel_frame_used(&b.code,b.application.as_ref().unwrap().frame.as_ref().unwrap())),
                    ParallelBuildNeed::BindFrame=>{let frame=b.application.as_ref().unwrap().frame.as_ref().unwrap();b.code.splice(0..0,[Inst::new(InstKind::Uniform(frame[0],offset)),Inst::new(InstKind::Uniform(frame[1],offset+4))]);range_frame=Some(offset);},
                    ParallelBuildNeed::Scope=>control.scope=u32::from(ir::dataflow::parallel_scope_required(&b.code)),
                            _ => unsafe { std::hint::unreachable_unchecked() },
                        }
                        Ok(())
                    })?;
                    match need {
                    ParallelBuildNeed::TileInputs=>inputs=unsafe{world.call(b.tile_inputs(&body)).await}?,
                    ParallelBuildNeed::Body=>unsafe{world.call(b.block(&body.slice(inputs..))).await}?,
                    ParallelBuildNeed::BadSparseTile=>return d.source.fail(statement.span(),"B250","where 稀疏域尚未定义 tile 邻接与发布语义"),
                    ParallelBuildNeed::Seal=>break,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    }
                }
                let memory_regions=std::mem::take(&mut b.memory_regions);let write_regions=parallel_write_regions(&memory_regions);
                *functions=std::mem::take(&mut b.functions);let(elements,access,appends)=(b.env,b.view_access,b.appends);
                let output_scopes=b.output_scopes;let mut view_model=Some(b.view_model);let mut residency=Some(b.residency);
                let mut stage=Some(Stage{domain,prefix,selection,operation:Operation::Map,operation_source,generated_origin:None,tiles,boundary_before:std::mem::take(boundary),registers:b.registers,locals:b.locals,code:b.code,reads:b.reads.into_iter().collect(),writes:b.writes.into_iter().collect(),write_regions,prefix_guarantees:appended,element_guarantees:Vec::new(),cross_access:b.cross_access.into_iter().collect()});
                finish_parallel_stage(&control, |need| match need {
                    ParallelBuildNeed::BindScope=>{scopes.insert(program.stages.len(),RangeContext{output_scopes,view_model:view_model.take().unwrap(),residency:residency.take().unwrap()});},
                    ParallelBuildNeed::CommitFrame=>{let offset=range_frame.unwrap();program.native_frame=Some(offset);program.uniform_bytes=offset+8;},
                    ParallelBuildNeed::Facts=>parallel_stage_facts(program,facts,stage.as_mut().unwrap(),&access,&appends,&elements,&memory_regions,index),
                    ParallelBuildNeed::Publish=>program.stages.push(stage.take().unwrap()),
                    _=>unsafe{std::hint::unreachable_unchecked()},
                });
                },
                StageForm::Expression=>{let expression:Expr=statement.child(start.expression);unsafe{world.call(expand_stage_expression(world,input,statement,&expression,env,program,stack,boundary,facts,calls,domain_path,functions,scopes,&mut first_stage)).await}?;},
                _=>{let(returned,after)=unsafe{world.call(expand_stage_control(world,input,statement,env,program,stack,boundary,facts,calls,domain_path,functions,scopes,start,first_stage)).await}?;first_stage=after;
                    stage_returned=u32::from(returned);},
            }
    }
}

unsafe extern "C" fn apply_stage_expression<F>(
    context: *mut std::ffi::c_void, action: StageExpressionAction, syntax: StageExpressionSyntax, operation: crate::ir::CollectiveOperator,
) -> u32
where F: FnMut(StageExpressionAction, StageExpressionSyntax, crate::ir::CollectiveOperator) -> Result<u32> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(action, syntax, operation) {
        Ok(value) => value,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}

fn run_stage_expression<F>(
    state: &mut StageExpressionState, expression: &Expr, apply: F,
) -> Result<StageExpressionNeed>
where F: FnMut(StageExpressionAction, StageExpressionSyntax, crate::ir::CollectiveOperator) -> Result<u32> {
    let mut context = (apply, None);
    let need = unsafe {
        advance_stage_expression(state, expression.signature_node(), std::ptr::from_mut(&mut context).cast(), apply_stage_expression::<F>)
    };
    if matches!(need, StageExpressionNeed::Failed) { Err(context.1.unwrap()) } else { Ok(need) }
}

async fn expand_stage_expression(
    world: &World, input: DomainInput<'_>, statement: &Stmt, expression: &Expr, env: &mut BTreeMap<String, Root>, program: &mut Program,
    stack: &mut Vec<String>, boundary: &mut bool, facts: &mut prefix::Facts, calls: &mut Vec<DomainCall>,
    path: &Arc<[DomainSite]>, functions: &mut native_function::Module, scopes: &mut BTreeMap<usize, RangeContext>, first_stage: &mut usize,
) -> Result<()> {
    let instance = input.owner();
    let d = &instance.definition;
    let source = expression.source_view();
    let mut state = StageExpressionState { phase: StageExpressionPhase::Start, custom_map: 0 };
    let mut name = "";
    let mut args = None;
    let mut types = None;
    let mut key = None;
    let mut callee = None;
    let mut child = None;

    loop {
        let need = run_stage_expression(&mut state, expression, |action, syntax, operation| {
            match action {
                StageExpressionAction::Resolve => {
                    name = source.text(syntax.name);
                    args = Some(expression.list::<crate::syntax::wire::ExprNode>(syntax.arguments));
                    types = (syntax.types.present != 0).then(|| expression.list::<crate::syntax::wire::ArgumentNode>(syntax.types.value));
                    let resolved = world.resolve(name, &d.module, &d.imports, true);
                    let missing = u32::from(resolved.is_missing());
                    key = resolved.unique();
                    return Ok(missing | (u32::from(key.is_some()) << 1));
                }
                StageExpressionAction::BeginSegment => begin_segment(program, facts, calls),
                StageExpressionAction::Clear => {
                    let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                    let output = append::clear(program, env, args.as_ref().unwrap(), d, statement.span(), facts, site)?;
                    facts.outputs.push(output);
                }
                StageExpressionAction::Sort | StageExpressionAction::Compact => {
                    let kind = if matches!(action, StageExpressionAction::Sort) { collective::RecordKind::Sort } else { collective::RecordKind::Compact };
                    let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                    collective::compile_record(program, env, kind, args.as_ref().unwrap(), d, statement.span(), facts, site)?;
                }
                StageExpressionAction::Reduce | StageExpressionAction::SegmentedReduce | StageExpressionAction::Scan | StageExpressionAction::SegmentedScan => {
                    let kind = match action {
                        StageExpressionAction::Reduce => collective::ValueKind::Reduce,
                        StageExpressionAction::SegmentedReduce => collective::ValueKind::SegmentedReduce,
                        StageExpressionAction::Scan => collective::ValueKind::Scan,
                        StageExpressionAction::SegmentedScan => collective::ValueKind::SegmentedScan,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    };
                    let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                    collective::compile(program, env, operation, kind, args.as_ref().unwrap(), d, statement.span(), facts, site)?;
                }
                StageExpressionAction::ResetBoundary => *boundary = false,
                StageExpressionAction::ResetFirst => *first_stage = program.stages.len(),
            }
            Ok(1)
        })?;
        match need {
            StageExpressionNeed::CustomReduce | StageExpressionNeed::CustomScan | StageExpressionNeed::CustomSegmentedScan | StageExpressionNeed::CustomSegmentedReduce => {
                let kind = match need {
                    StageExpressionNeed::CustomReduce => collective::ValueKind::Reduce,
                    StageExpressionNeed::CustomScan => collective::ValueKind::Scan,
                    StageExpressionNeed::CustomSegmentedScan => collective::ValueKind::SegmentedScan,
                    StageExpressionNeed::CustomSegmentedReduce => collective::ValueKind::SegmentedReduce,
                    _ => unsafe { std::hint::unreachable_unchecked() },
                };
                let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                unsafe { world.call(collective::compile_custom(world, program, env, args.as_ref().unwrap(), instance,
                    statement.span(), facts, state.custom_map != 0, kind, path.clone(), functions, site)).await }?;
            }
            StageExpressionNeed::CallPrepare => {
                let (bound, environment) = unsafe { world.call(call_execution::domain_call(world, instance, env, program,
                    key.as_ref().unwrap(), args.take().unwrap(), types.as_ref(), statement.span(), path)).await }?;
                callee = Some(bound);
                child = Some(environment);
                key.take();
                types.take();
            }
            StageExpressionNeed::CallExecute => {
                unsafe { world.call(call_execution::execute_domain_call(world, instance, callee.as_ref().unwrap(), child.take().unwrap(),
                    program, stack, boundary, facts, calls, path, functions, scopes, statement.span(), expression.span())).await }?;
                callee.take();
            }
            StageExpressionNeed::Invalid => return d.source.fail(statement.span(), "B119", "program 顶层表达阶段；局部控制流放在 parallel 内"),
            StageExpressionNeed::Unknown => return d.source.fail(statement.span(), "B109", format!("未知计算程序 {name}")),
            StageExpressionNeed::Complete => return Ok(()),
            StageExpressionNeed::Failed => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

unsafe extern "C" fn apply_stage_control<F>(
    context: *mut std::ffi::c_void, action: StageControlAction, index: u32, expression: u64, facts: &mut StageControlFacts,
) -> u32
where F: FnMut(StageControlAction, u32, u64, &mut StageControlFacts) -> u32 {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, index, expression, facts)
}

fn run_stage_control<F>(
    cursor: &mut StageControlCursor, syntax: StageSyntax, facts: &mut StageControlFacts, mut apply: F,
) -> StageControlRequest
where F: FnMut(StageControlAction, u32, u64, &mut StageControlFacts) -> u32 {
    unsafe { advance_stage_control(cursor, syntax, facts, std::ptr::from_mut(&mut apply).cast(), apply_stage_control::<F>) }
}

async fn expand_stage_control(
    world: &World, input: DomainInput<'_>, statement: &Stmt, env: &mut BTreeMap<String, Root>, program: &mut Program,
    stack: &mut Vec<String>, boundary: &mut bool, facts: &mut prefix::Facts, calls: &mut Vec<DomainCall>,
    path: &Arc<[DomainSite]>, functions: &mut native_function::Module, scopes: &mut BTreeMap<usize, RangeContext>,
    syntax: StageSyntax, mut first_stage: usize,
) -> Result<(bool, usize)> {
    let instance = input.owner();
    let d = &instance.definition;
    let source = statement.source_view();
    let mut cursor = StageControlCursor { phase: StageControlPhase::Start, index: 0, last: 0 };
    let mut control = StageControlFacts::default();
    let mut annotation = None;
    let mut value = None;
    let mut literal: Option<(Vec<Bits>, Option<Arc<GeneratedOrigin>>)> = None;
    let mut evaluation = None;
    let mut first = None;
    let mut last = None;
    let mut retained = None;
    let mut iterations = Vec::new();
    let mut first_call = 0;

    loop {
        let request = run_stage_control(&mut cursor, syntax, &mut control, |action, index, expression, control| {
            match action {
                StageControlAction::HasName => return u32::from(env.contains_key(source.text(syntax.name))),
                StageControlAction::Bind => { env.insert(source.text(syntax.name).to_string(), value.take().unwrap()); }
                StageControlAction::ConditionValue => {
                    let (words, origin) = literal.take().unwrap();
                    control.bits = words[0] as u32;
                    evaluation = origin;
                }
                StageControlAction::IfOrigin => {
                    let expression: Expr = statement.child(expression);
                    program.generated_origin = Some(Arc::new(GeneratedOrigin {
                        reason: GenerationReason::StageIfSelection,
                        trigger: Some(GenerationAnchor::StageIfSelection {
                            condition: input.operation_source(expression.span(), SourceSyntax::Expression, path),
                            value: control.bits != 0, evaluation: evaluation.take(), returned: control.returned != 0,
                            stages: program.stages[first_stage..].iter().map(|stage| OperationOrigin { source_site: stage.operation_source.clone(), generated_origin: stage.generated_origin.clone() }).collect(),
                            calls: calls[first_call..].iter().map(|call| OperationOrigin { source_site: call.source.clone(), generated_origin: None }).collect(),
                            retained: program.generated_origin.clone(),
                        }),
                    }));
                    first_stage = program.stages.len();
                }
                StageControlAction::FirstValue | StageControlAction::LastValue => {
                    let expression: Expr = statement.child(expression);
                    let (words, evaluation) = literal.take().unwrap();
                    control.bits = words[0] as u32;
                    let bound = StageForBound {
                        expression: input.operation_source(expression.span(), SourceSyntax::Expression, path),
                        value: control.bits, evaluation,
                    };
                    if matches!(action, StageControlAction::FirstValue) { first = Some(bound); }
                    else { last = Some(bound); }
                }
                StageControlAction::BeginFor => retained = program.generated_origin.take(),
                StageControlAction::IterationOrigin => iterations.push(StageForIteration {
                    index, returned: control.returned != 0,
                    stages: program.stages[first_stage..].iter().map(|stage| OperationOrigin { source_site: stage.operation_source.clone(), generated_origin: stage.generated_origin.clone() }).collect(),
                    calls: calls[first_call..].iter().map(|call| OperationOrigin { source_site: call.source.clone(), generated_origin: None }).collect(),
                    expansion: program.generated_origin.take(),
                }),
                StageControlAction::ForOrigin => {
                    program.generated_origin = Some(Arc::new(GeneratedOrigin {
                        reason: GenerationReason::StageForExpansion,
                        trigger: Some(GenerationAnchor::StageForExpansion {
                            statement: input.operation_source(statement.span(), SourceSyntax::Statement, path),
                            counter: source.text(syntax.name).into(),
                            first: first.take().unwrap(), last: last.take().unwrap(),
                            iterations: std::mem::take(&mut iterations), retained: retained.take(),
                        }),
                    }));
                    first_stage = program.stages.len();
                }
                StageControlAction::Boundary => *boundary = true,
            }
            0
        });

        match request.need {
            StageControlNeed::Invalid => return d.source.fail(statement.span(), "B119", "program 顶层表达阶段；局部控制流放在 parallel 内"),
            StageControlNeed::BadLetName => return d.source.fail(statement.span(), "B125", format!("重复局部变量或覆盖参数 {}", source.text(syntax.name))),
            StageControlNeed::BadCounterName => return d.source.fail(statement.span(), "B125", format!("重复阶段 for 计数器或覆盖参数 {}", source.text(syntax.name))),
            StageControlNeed::Annotation => {
                let ty = statement.child::<crate::syntax::wire::TypeNode>(request.expression);
                annotation = Some(unsafe {
                    world.call(instance.bindings.type_name(world, &ty, (&d.source, &d.module, &d.imports), statement.span())).await
                }?);
            }
            StageControlNeed::LetValue => {
                let expression = statement.child(request.expression);
                value = Some(unsafe {
                    world.call(constant::stage_expression(world, instance, env, program, &expression, annotation.as_ref(), path)).await
                }?);
                annotation.take();
            }
            StageControlNeed::Condition | StageControlNeed::First | StageControlNeed::Last => {
                let expression = statement.child(request.expression);
                let root = unsafe { world.call(stage_root(world, instance, env, program, &expression, path)).await }?;
                let expected = if matches!(request.need, StageControlNeed::Condition) { Scalar::Bool } else { Scalar::U32 };
                match root {
                    Root::Literal(ty, words, origin) => {
                        control.literal = 1;
                        control.same_type = u32::from(ty == Ty::scalar(expected));
                        literal = Some((words, origin));
                    }
                    _ => { control.literal = 0; control.same_type = 0; }
                }
            }
            StageControlNeed::BadCondition => {
                let expression: Expr = statement.child(request.expression);
                return d.source.fail(expression.span(), "B251", "阶段 if 条件必须是编译期 bool；动态条件放在 parallel 或CPU主流程中");
            }
            StageControlNeed::BadBoolean => {
                let expression: Expr = statement.child(request.expression);
                return d.source.fail(expression.span(), "B251", "阶段 if 条件必须是编译期 bool");
            }
            StageControlNeed::BadBound => {
                let expression: Expr = statement.child(request.expression);
                return d.source.fail(expression.span(), "B251", "program 阶段 for 的范围必须是编译期 u32；动态循环放在 parallel 中");
            }
            StageControlNeed::IfBody => {
                let body = statement.list::<crate::syntax::wire::StmtNode>(request.body);
                let mut child = env.clone();
                first_call = calls.len();
                control.returned = u32::from(unsafe {
                    world.call(expand_stages(world, input, body.iter(), &mut child, program, stack, boundary, facts, calls, path, functions, scopes)).await
                }?);
            }
            StageControlNeed::Iteration => {
                let body = statement.list::<crate::syntax::wire::StmtNode>(request.body);
                let mut child = env.clone();
                first_stage = program.stages.len();
                first_call = calls.len();
                child.insert(source.text(syntax.name).to_string(), Root::Literal(Ty::scalar(Scalar::U32), vec![Bits::from(cursor.index)], None));
                control.returned = u32::from(unsafe {
                    world.call(expand_stages(world, input, body.iter(), &mut child, program, stack, boundary, facts, calls, path, functions, scopes)).await
                }?);
            }
            StageControlNeed::Return => return Ok((true, first_stage)),
            StageControlNeed::Complete => return Ok((false, first_stage)),
        }
    }
}


unsafe extern "C" fn apply_materialize_stage_roots<F>(context: *mut std::ffi::c_void, action: RootEnvironmentNeed, part: u64, facts: &mut RootEnvironmentFacts)
where F: FnMut(RootEnvironmentNeed, usize, &mut RootEnvironmentFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, part as usize, facts);
}
fn run_materialize_stage_roots<F>(facts: &mut RootEnvironmentFacts, mut apply: F)
where F: FnMut(RootEnvironmentNeed, usize, &mut RootEnvironmentFacts) {
    unsafe { materialize_stage_roots(facts, std::ptr::from_mut(&mut apply).cast(), apply_materialize_stage_roots::<F>) }
}

unsafe extern "C" fn apply_promote_stage_roots<F>(context: *mut std::ffi::c_void, action: PromoteStageNeed, part: u64, facts: &mut PromoteStageFacts)
where F: FnMut(PromoteStageNeed, usize, &mut PromoteStageFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, part as usize, facts);
}
fn run_promote_stage_roots<F>(facts: &mut PromoteStageFacts, mut apply: F)
where F: FnMut(PromoteStageNeed, usize, &mut PromoteStageFacts) {
    unsafe { promote_stage_roots(facts, std::ptr::from_mut(&mut apply).cast(), apply_promote_stage_roots::<F>) }
}

unsafe extern "C" fn apply_publish_collective_initialization<F>(context: *mut std::ffi::c_void, action: CollectiveInitStep, part: u64, facts: &mut CollectiveInitFacts)
where F: FnMut(CollectiveInitStep, usize, &mut CollectiveInitFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, part as usize, facts);
}
fn run_publish_collective_initialization<F>(facts: &mut CollectiveInitFacts, mut apply: F)
where F: FnMut(CollectiveInitStep, usize, &mut CollectiveInitFacts) {
    unsafe { publish_collective_initialization(facts, std::ptr::from_mut(&mut apply).cast(), apply_publish_collective_initialization::<F>) }
}

fn promote_stage_access(env:&mut BTreeMap<String,Root>,program:&Program,facts:&prefix::Facts) {
    let mut control=PromoteStageFacts{roots:env.len()as u64,components:0,access:0,initialized:0};
    let mut roots=env.values_mut();let mut access=None;let mut binding=0;
    run_promote_stage_roots(&mut control, |need, part, control| match need {
        PromoteStageNeed::Root=>{access=match roots.next().unwrap(){Root::Data(current,permission)=>{binding=*current;control.access=*permission as u32;control.components=program.buffers[binding].ty.components.len()as u64;Some(permission)},_=>{control.access=0;None}};},
        PromoteStageNeed::Component=>control.initialized=u32::from(facts.initialized(program,binding,program.buffers[binding].ty.components[part].1)),
        PromoteStageNeed::Promote=>*access.take().unwrap()=Access::InOut,

    });
}
fn parallel_initialized_outputs(b:&Builder<'_>,outputs:&mut Vec<crate::module::domain::Output>,first:usize,domain:usize,prefix:bool,selection:bool) {
    let mut control=StageWriteInitFacts{writes:b.writes.len()as u64,appends:b.appends.len()as u64,components:0,binding:0,append_output:0,append_count:0,selected:0,access:0,prefix:u32::from(prefix),selection:u32::from(selection),local:0,known:0};
    let mut writes=b.writes.iter();let mut appends=None;let mut words=Vec::new();let mut binding=0;let mut offset=0;
    run_publish_parallel_initialization(&mut control, |need, part, control| match need {
        StageWriteInitNeed::Binding=>{binding=*writes.next().unwrap();control.binding=binding as u64;control.access=b.view_access[&binding]as u32;control.components=b.program.buffers[binding].ty.components.len()as u64;control.selected=words.len()as u64;appends=Some(b.appends.iter());},
        StageWriteInitNeed::Append=>{let(&output,count)=appends.as_mut().unwrap().next().unwrap();control.append_output=output as u64;control.append_count=count.binding as u64;},
        StageWriteInitNeed::Component=>{offset=b.program.buffers[binding].ty.components[part].1;control.local=u32::from(b.initialized.contains(&Position::Element(binding,offset)));},
        StageWriteInitNeed::Known=>control.known=u32::from(prefix::initialized(b.program,&outputs[first..],binding,offset)),
        StageWriteInitNeed::Word=>{words.push(offset);control.selected=words.len()as u64;},
        StageWriteInitNeed::Emit=>outputs.push(crate::module::domain::Output{binding,domain:Some(domain),words:std::mem::take(&mut words)}),
    });
}
fn collective_initialized_outputs(program:&Program,stages:&[Stage],outputs:&mut Vec<crate::module::domain::Output>) {
    let mut control=CollectiveInitFacts{stages:stages.len()as u64,components:0,target:0,source:0,count:0,kind:0,prefix:0,target_word:0,count_word:0,offset:0};
    let mut entries=stages.iter();let mut stage=None;let mut ty=None;let mut words=Vec::new();
    run_publish_collective_initialization(&mut control, |step, part, control| match step.need {
        CollectiveInitNeed::Stage=>{let current=entries.next().unwrap();control.prefix=u32::from(current.prefix.is_some());control.kind=match &current.operation{Operation::Map=>0,Operation::Reduce(_)=>1,Operation::CustomReduce(_)=>2,Operation::ScanExclusive(_)=>3,Operation::CustomScan(_)=>4,Operation::StableSort(_)=>5,Operation::Compact(_)=>6,Operation::SegmentedReduce(_)=>7,Operation::CustomSegmentedReduce(_)=>8};stage=Some(current);},
        CollectiveInitNeed::Descriptor=>{
            ty=match &stage.unwrap().operation{
                Operation::Reduce(v)=>{control.target=v.fields.target as u64;control.target_word=v.fields.target_word;Some(&v.ty)},
                Operation::CustomReduce(v)=>{control.target=v.fields.target as u64;control.target_word=v.fields.target_word;Some(&v.ty)},
                Operation::ScanExclusive(v)=>{control.target=v.values.target as u64;control.source=v.values.source as u64;control.target_word=v.values.target_word;Some(&v.ty)},
                Operation::CustomScan(v)=>{control.target=v.values.fields.target as u64;control.source=v.values.fields.source as u64;control.target_word=v.values.fields.target_word;Some(&v.values.ty)},
                Operation::StableSort(v)=>{control.target=v.target as u64;control.source=v.source as u64;control.target_word=0;Some(&program.buffers[v.target].ty)},
                Operation::Compact(v)=>{control.count=v.count as u64;control.count_word=v.count_word;None},
                Operation::SegmentedReduce(v)=>{control.count=v.count.binding as u64;control.count_word=v.count.word;None},
                Operation::CustomSegmentedReduce(v)=>{control.count=v.count.binding as u64;control.count_word=v.count.word;None},
                Operation::Map=>unsafe{std::hint::unreachable_unchecked()},
            };control.components=ty.map_or(0,|ty|ty.components.len())as u64;
        },
        CollectiveInitNeed::Component=>control.offset=ty.unwrap().components[part].1,
        CollectiveInitNeed::Word=>words.push(step.word),
        CollectiveInitNeed::Emit=>{outputs.push(crate::module::domain::Output{binding:step.binding as usize,domain:match step.flags{1=>Some(step.domain as usize),_=>None},words:std::mem::take(&mut words)});ty.take();stage.take();},

    });
}

type StageReads = BTreeSet<(bool, u32, u32)>;
type StageWrites = BTreeMap<(u32, u32), Option<Box<bounds::Proof>>>;
type StageMemoryRegions = BTreeMap<usize, (StageReads, StageWrites)>;

struct StageAccessCursor<'a> {
    regions: &'a StageMemoryRegions,
    bindings: std::collections::btree_map::Iter<'a, usize, (StageReads, StageWrites)>,
    appends: std::collections::btree_map::Iter<'a, usize, PrefixCount>,
    reads: Option<std::collections::btree_set::Iter<'a, (bool, u32, u32)>>,
    writes: Option<std::collections::btree_map::Keys<'a, (u32, u32), Option<Box<bounds::Proof>>>>,
}

#[allow(dead_code)] // Results produced by bootstrap.function_body.
#[repr(u32)]
enum ParallelAccessIssue { Clear, AppendRead, CrossWrite }

#[repr(C)]
struct ParallelAccessResult { issue: ParallelAccessIssue, binding: usize }

#[repr(C)]
#[derive(Default)]
struct ParallelAccessBinding { binding: usize, present: u32 }

#[repr(C)]
#[derive(Default)]
struct ParallelAccessAppend { output: usize, counter: usize, present: u32 }

#[repr(C)]
#[derive(Default)]
struct ParallelAccessRange { start: u32, end: u32, cross: u32, present: u32 }

#[repr(C)]
struct ParallelAccessHost {
    next_append: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessAppend,
    has_reads: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> u32,
    next_binding: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessBinding,
    next_region_read: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessRange,
    next_region_write: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessRange,
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::parallel_access"]
    fn parallel_access(context: *mut std::ffi::c_void, host: ParallelAccessHost) -> ParallelAccessResult;
}

unsafe extern "C" fn next_access_append(context: *mut std::ffi::c_void) -> ParallelAccessAppend {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    match cursor.appends.next() {
        Some((&output, count)) => ParallelAccessAppend { output, counter: count.binding, present: 1 },
        None => ParallelAccessAppend::default(),
    }
}

unsafe extern "C" fn access_has_reads(context: *const std::ffi::c_void, binding: usize) -> u32 {
    let cursor = unsafe { &*context.cast::<StageAccessCursor<'_>>() };
    u32::from(cursor.regions.get(&binding).is_some_and(|(reads, _)| !reads.is_empty()))
}

unsafe extern "C" fn next_access_binding(context: *mut std::ffi::c_void) -> ParallelAccessBinding {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    let Some((&binding, (reads, writes))) = cursor.bindings.next() else {
        return ParallelAccessBinding::default();
    };
    cursor.reads = Some(reads.iter());
    cursor.writes = Some(writes.keys());
    ParallelAccessBinding { binding, present: 1 }
}

unsafe extern "C" fn next_access_read(context: *mut std::ffi::c_void) -> ParallelAccessRange {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    match cursor.reads.as_mut().and_then(Iterator::next) {
        Some(&(cross, start, end)) => ParallelAccessRange { start, end, cross: u32::from(cross), present: 1 },
        None => ParallelAccessRange::default(),
    }
}

unsafe extern "C" fn next_access_write(context: *mut std::ffi::c_void) -> ParallelAccessRange {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    match cursor.writes.as_mut().and_then(Iterator::next) {
        Some(&(start, end)) => ParallelAccessRange { start, end, cross: 0, present: 1 },
        None => ParallelAccessRange::default(),
    }
}

fn parallel_relations(appends: &BTreeMap<usize, PrefixCount>, scopes: &prefix::Scopes, program: &Program,
    d: &Definition, span: Span) -> Result<Vec<PrefixRelation>> {
    let mut entries = appends.iter();
    let mut relations = Vec::new();
    run_parallel_relations(appends.len() as u64, || {
        let (&domain, &count) = entries.next().unwrap();
        prefix::prove(scopes, program, domain, count, &d.source, span)?;
        relations.push(PrefixRelation { domain_region: None, domain, count });
        Ok(())
    })?;
    Ok(relations)
}
fn parallel_write_regions(memory: &StageMemoryRegions) -> BTreeMap<usize, BTreeSet<(u32, u32)>> {
    memory
        .iter()
        .filter(|(_, (_, writes))| !writes.is_empty())
        .map(|(&binding, (_, writes))| (binding, writes.keys().copied().collect()))
        .collect()
}

fn parallel_output(
    program:&Program,facts:&prefix::Facts,binding:usize,access:Access,index:Reg,prefix:bool,selection:bool,
    appends:&BTreeMap<usize,PrefixCount>,elements:&BTreeMap<String,Binding>,memory_regions:&StageMemoryRegions,
)->Option<bounds::Proof> {
    let ty=&program.buffers[binding].ty;
    let mut control=ParallelOutputFacts{items:0,components:0,regions:0,binding:binding as u64,expected_index:index as u64,source_binding:0,source_index:0,append_output:0,append_count:0,access:access as u32,prefix:u32::from(prefix),selection:u32::from(selection),present:0,same_type:0,offset:0,bytes:0,start:0,end:0,stored:0};
    let mut old=None;let mut output=None;let mut value=None;let mut regions=None;let mut stored=None;let mut appending=None;let mut entries=None;let mut element:Option<&OwnedBinding>=None;
    run_produce_parallel_output(&mut control, |need, part, control| match need  {
        ParallelOutputNeed::Old=>{old=facts.elements.get(&binding);control.present=u32::from(old.is_some());},
        ParallelOutputNeed::Atomic=>{output=Some(old.unwrap().clone());control.components=ty.components.len()as u64;control.regions=memory_regions[&binding].1.len()as u64;},
        ParallelOutputNeed::Component=>{
            let(scalar,offset)=ty.components[part];control.offset=offset;control.bytes=scalar.size();
            value=Some(old.unwrap().project(&[part],ty.components.len()));regions=Some(memory_regions[&binding].1.iter());
        },
        ParallelOutputNeed::Region=>{let(&(start,end),proof)=regions.as_mut().unwrap().next().unwrap();control.start=start;control.end=end;control.stored=u32::from(proof.is_some());stored=proof.as_deref();},
        ParallelOutputNeed::Join=>{value.as_mut().unwrap().join(stored.unwrap(),1,None);},
        ParallelOutputNeed::Forget=>{value.as_mut().unwrap().forget_value(&[0],1);},
        ParallelOutputNeed::Assign=>{output.as_mut().unwrap().assign_elements(&[part],ty.components.len(),value.as_ref().unwrap());value.take();regions.take();stored.take();},
        ParallelOutputNeed::Appends=>{control.items=appends.len()as u64;appending=Some(appends.iter());},
        ParallelOutputNeed::Append=>{let(&target,count)=appending.as_mut().unwrap().next().unwrap();control.append_output=target as u64;control.append_count=count.binding as u64;},
        ParallelOutputNeed::Elements=>{appending.take();control.items=elements.len()as u64;entries=Some(elements.values());},
        ParallelOutputNeed::Element=>{
            let candidate=entries.as_mut().unwrap().next().unwrap();element=match candidate {
                Binding::Owned(owner)=>match &owner.place{Place::Element{binding,index,..}=>{control.source_binding=*binding as u64;control.source_index=*index as u64;Some(owner)},_=>None},
                _=>None,
            };control.present=u32::from(element.is_some());
        },
        ParallelOutputNeed::Type=>control.same_type=u32::from(element.unwrap().place.ty()==ty),
        ParallelOutputNeed::Proof=>output=Some(element.unwrap().proof.element_facts(|target|bounds::Proof::default().with_domains(Domains::from([IndexDomain::Data(target)])))),
    });
    output
}

fn parallel_stage_facts(
    program:&Program,facts:&mut prefix::Facts,stage:&mut Stage,access:&BTreeMap<usize,Access>,appends:&BTreeMap<usize,PrefixCount>,
    elements:&BTreeMap<String,Binding>,memory_regions:&StageMemoryRegions,index:Reg,
) {
    let mut control=ParallelEffectsFacts{writes:stage.write_regions.len()as u64,regions:0,guarantees:stage.prefix_guarantees.len()as u64,output:0};
    let mut bindings=stage.write_regions.iter();let mut binding=0;let mut written=None;let mut regions=None;let mut output=None;
    run_publish_parallel_effects(&mut control, |need, part, control| match need  {
        ParallelEffectsNeed::Binding=>{let(&current,words)=bindings.next().unwrap();binding=current;control.regions=words.len()as u64;written=Some(words);regions=Some(words.iter());},
        ParallelEffectsNeed::Output=>{output=parallel_output(program,facts,binding,access[&binding],index,stage.prefix.is_some(),stage.selection.is_some(),appends,elements,memory_regions);control.output=u32::from(output.is_some());},
        ParallelEffectsNeed::Written=>{let &(start,end)=regions.as_mut().unwrap().next().unwrap();facts.written(program,binding,start,end,output.as_ref());},
        ParallelEffectsNeed::Elements=>{
            prefix::append_element_contracts(output.as_ref().unwrap(), binding, &program.buffers[binding].ty,
                true, Some(written.unwrap()), &mut stage.element_guarantees);
        },
        ParallelEffectsNeed::Grant=>facts.grant(stage.prefix_guarantees[part]),
    });
}

fn initialize_parallel(b:&mut Builder<'_>,name:&str,domain:usize,access:Access,index:Reg,facts:&prefix::Facts) {
    
    let mut control=ParallelInitializeFacts{views:b.view_access.len()as u64,components:0,binding:0,domain:domain as u64,access:0,present:0,domain_access:access as u32};
    let mut entries=b.view_access.iter();let mut element=None;let mut binding=0;let mut word=0;
    run_initialize_parallel_environment(&mut control, |need, part, flags, control| match need  {
        ParallelInitializeNeed::Element=>{
            let ty=&b.program.buffers[domain].ty;
            element=Some(Binding::Owned(OwnedBinding{place:records::element_at(ty,domain,index,0,access,flags&1!=0),proof:if flags&2!=0{facts.elements.get(&domain).cloned().unwrap_or_default()}else{bounds::Proof::default()},uniform:false,initialization:None}));
        },
        ParallelInitializeNeed::View|ParallelInitializeNeed::AliasView=>{
            let(&current,&access)=entries.next().unwrap();binding=current;control.binding=current as u64;control.access=access as u32;control.components=b.program.buffers[current].ty.components.len()as u64;
        },
        ParallelInitializeNeed::Component=>{word=b.program.buffers[binding].ty.components[part].1;},
        ParallelInitializeNeed::Initialized=>control.present=u32::from(facts.initialized(b.program,binding,word)),
        ParallelInitializeNeed::Mark=>{b.initialized.insert(Position::Element(binding,word));},
        ParallelInitializeNeed::BindElement=>{b.env.insert(name.to_string(),element.take().unwrap());},
        ParallelInitializeNeed::Reset=>{entries=b.view_access.iter();},
        ParallelInitializeNeed::SameLength=>control.present=u32::from(b.program.same_length(binding,domain)),
        ParallelInitializeNeed::Alias=>{
            let ty=&b.program.buffers[binding].ty;
            b.env.insert(format!("\0{binding}"),Binding::Owned(OwnedBinding{place:records::element_at(ty,binding,index,0,b.view_access[&binding],flags&1!=0),proof:facts.elements.get(&binding).cloned().unwrap_or_default(),uniform:false,initialization:None}));
        },
    });
}

async fn parallel_environment<'a>(
    world:&'a World,input:DomainInput<'_>,statement:&Stmt,name:&str,syntax:&ParallelDomain,
    env:&BTreeMap<String,Root>,program:&'a Program,facts:&prefix::Facts,
    elements:&'a prefix::ElementProofs,scoped:&'a prefix::Scopes,path:&Arc<[DomainSite]>,functions:&mut native_function::Module,
)->Result<(Builder<'a>,usize,Option<PrefixCount>,Option<Selection>,Option<Arc<SourceSite>>,Reg)> {
    let d=&input.owner().definition;let source=syntax.source_view();let mut resumed=0;
    let mut control=ParallelPrepareFacts{present:0,access:0,initialized:0,cpu:u32::from(program.target==Target::Cpu),known_domain:0,domain_count:0,known_selection:0,selection_count:0};
    let mut domain=0;let mut access=Access::Value;let mut prefix=None;let mut selection:Option<Selection>=None;let mut builder:Option<Builder<'a>>=None;let mut operation_source=None;let mut index=0;
    loop {
        let step = run_parallel_prepare(resumed, syntax, &mut control, |step, control| {
            match step.need {
        ParallelPrepareNeed::Root=>match env.get(source.text(step.spelling)) {
            Some(Root::Data(binding,permission))=>{domain=*binding;access=*permission;control.present=1;},
            _=>{control.present=0;},
        },
        ParallelPrepareNeed::Prefix=>{let expression=syntax.child(step.expression);prefix=Some(prefix::resolve(program,env,domain,&expression,d,facts)?);},
        ParallelPrepareNeed::Selection=>{
            let expression=syntax.child(step.expression);let(binding,word,access)=collective_field(program,env,&expression,d,Scalar::Bool)?;selection=Some(Selection{binding,word});control.access=access as u32;
        },
        ParallelPrepareNeed::Initialized=>{let selected=selection.unwrap();control.initialized=u32::from(facts.initialized(program,selected.binding,selected.word));},
        ParallelPrepareNeed::Counts=>{
            let selected=selection.unwrap();let domain=program.buffers[domain].count;let count=program.buffers[selected.binding].count;control.known_domain=u32::from(domain.is_some());control.known_selection=u32::from(count.is_some());if let Some(domain)=domain{control.domain_count=domain;}if let Some(count)=count{control.selection_count=count;}
        },
        ParallelPrepareNeed::Frame=>{let b=builder.as_mut().unwrap();let frame=vec![b.reg(Scalar::U32),b.reg(Scalar::U32)];b.application=Some(application::Context{frame:Some(frame),range:true});},
        ParallelPrepareNeed::Context=>{
            let b=builder.as_mut().unwrap();b.element_facts=Some(elements);b.prefix_facts=Some(scoped);b.source_context=Arc::new(SourceContext{domain_path:path.clone(),..(*b.source_context).clone()});b.functions=std::mem::take(functions);
        },
        ParallelPrepareNeed::Roots=>{builder.as_mut().unwrap().roots(env);},
        ParallelPrepareNeed::Index=>{
            operation_source=input.operation_source(statement.span(),SourceSyntax::Statement,path);let b=builder.as_mut().unwrap();index=b.reg(Scalar::U32);b.code.push(Inst::generated(InstKind::Index(index),Arc::new(GeneratedOrigin{reason:GenerationReason::ParallelIndex,trigger:operation_source.clone().map(GenerationAnchor::Syntax)})));b.global_index=index;
        },
        ParallelPrepareNeed::Refine=>{builder.as_mut().unwrap().refine_parallel_domain();},
        ParallelPrepareNeed::Name=>control.present=u32::from(builder.as_ref().unwrap().env.contains_key(name)),
        ParallelPrepareNeed::Initialize=>initialize_parallel(builder.as_mut().unwrap(),name,domain,access,index,facts),
                _ => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(())
        })?;
        match step.need {
        ParallelPrepareNeed::BadRoot=>return d.source.fail(statement.span(),"B106",format!("{} 不是数据集参数",source.text(step.spelling))),
        ParallelPrepareNeed::BadSelection=>{
            let expression:Expr=syntax.child(step.expression);return d.source.fail(expression.span(),"B170","where 谓词必须是只读 bool 字段，或当前 inout 独占域的 bool 字段");
        },
        ParallelPrepareNeed::BadCapacity=>{let expression:Expr=syntax.child(step.expression);return d.source.fail(expression.span(),"B187","where 谓词容量不能小于原始域");},
        ParallelPrepareNeed::Builder=>{builder=Some(unsafe{world.call(Builder::domain(world,input,program,domain)).await}?);resumed=1;},
        ParallelPrepareNeed::BadName=>return d.source.fail(statement.span(),"B107","迭代变量不能覆盖参数"),
        ParallelPrepareNeed::Complete=>return Ok((builder.take().unwrap(),domain,prefix,selection,operation_source,index)),
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

unsafe extern "C" fn apply_stage_root<F>(
    context: *mut std::ffi::c_void, query: StageRootQuery, spelling: crate::syntax::wire::Text,
) -> u32
where F: FnMut(StageRootQuery, crate::syntax::wire::Text) -> u32 {
    let query_root = unsafe { &mut *context.cast::<F>() };
    query_root(query, spelling)
}

fn inspect_stage_root<F>(arg: &Expr, mut query: F) -> StageRootRequest
where F: FnMut(StageRootQuery, crate::syntax::wire::Text) -> u32 {
    unsafe { route_stage_root(arg.signature_node(), std::ptr::from_mut(&mut query).cast(), apply_stage_root::<F>) }
}

async fn stage_root(
    world: &World,
    instance: &crate::generics::Instance,
    env: &BTreeMap<String, Root>,
    program: &Program,
    arg: &Expr,
    domain_path: &Arc<[DomainSite]>,
) -> Result<Root> {
    let d = &instance.definition;
    let source = arg.source_view();
    let mut name = "";
    let mut bound = None;
    let mut value = None;
    let mut key = None;
    let root = inspect_stage_root(arg, |query, spelling| {
        match query {
            StageRootQuery::Binding => {
                name = source.text(spelling);
                bound = env.get(name);
                u32::from(bound.is_some())
            }
            StageRootQuery::Scope => {
                value = instance.bindings.value(name);
                u32::from(value.is_some())
            }
            StageRootQuery::Constant => {
                key = world.resolve(name, &d.module, &d.imports, true).unique();
                u32::from(key.as_ref().is_some_and(|key| world.functions[key].function.kind() == FunctionKind::Constant))
            }
        }
    });
    let reference = || operation_source(instance, arg.span(), SourceSyntax::Expression, domain_path);
    match root.need {
        StageRootNeed::Bound => Ok(bound.unwrap().clone().reference_literal(reference)),
        StageRootNeed::ScopeValue => Ok(Root::Literal(Ty::scalar(Scalar::U32), vec![Bits::from(value.unwrap())], None).reference_literal(reference)),
        StageRootNeed::Constant => {
            let key = key.unwrap();
            let constant = unsafe { world.call(constant::evaluate(world, &key, &[])).await }?;
            let (ty, words, origin) = constant.value.clone();
            Ok(Root::Literal(ty, words, origin).reference_literal(reference))
        }
        StageRootNeed::Unknown => d.source.fail(arg.span(), "B113", format!("未知参数或 const {name}")),
        StageRootNeed::StaticU32 => Ok(Root::Literal(Ty::scalar(Scalar::U32), vec![Bits::from(root.bits)], None)),
        StageRootNeed::Number => {
            let (ty, bits) = number(&d.source, arg.span(), source.text(root.spelling))?;
            Ok(Root::Literal(ty, vec![bits], None))
        }
        StageRootNeed::Expression => unsafe {
            world.call(constant::stage_expression(world, instance, env, program, arg, None, domain_path)).await
        },
    }
}


fn collective_field(
    program: &Program,
    env: &BTreeMap<String, Root>,
    expr: &Expr,
    d: &Definition,
    scalar: Scalar,
) -> Result<(usize, u32, Access)> {
    let (binding, word, access, ty) = collective_value_field(program, env, expr, d)?;
    if ty != Ty::scalar(scalar) {
        return d
            .source
            .fail(expr.span(), "B175", format!("集合运算字段需要 {scalar:?}"));
    }
    Ok((binding, word, access))
}
fn collective_root<'a>(
    program: &'a Program, env: &BTreeMap<String, Root>, name: &str, d: &Definition, span: Span,
) -> Result<(usize, Access, &'a Ty)> {
    let Some(Root::Data(binding, access)) = env.get(name) else {
        return d.source.fail(span, "B173", "未知集合运算数据集");
    };
    Ok((*binding, *access, &program.buffers[*binding].ty))
}
#[repr(C)]struct CollectiveFieldSyntax {member:u32,named:u32,name:crate::syntax::wire::Text}
#[repr(C)]struct CollectiveProjectionHost {
 root:unsafe extern "C" fn(*mut std::ffi::c_void,u64)->u32,
 field:unsafe extern "C" fn(*mut std::ffi::c_void,crate::syntax::wire::Text)->u32,
}
#[repr(u32)]enum CollectivePrefixKind {Plain,Arity,Prefix,WrongName}
#[repr(C)]struct CollectivePrefixInput {kind:CollectivePrefixKind,root:u64,count:u64,name:crate::syntax::wire::Text}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::collective_field_syntax"]fn collective_field_syntax(source:crate::syntax::wire::SignatureNode)->CollectiveFieldSyntax;
 #[link_name="bootstrap.function_body::collective_project"]fn collective_project(source:crate::syntax::wire::SignatureNode,context:*mut std::ffi::c_void,host:CollectiveProjectionHost)->u32;
 #[link_name="bootstrap.function_body::collective_prefix_input"]fn collective_prefix_input(source:crate::syntax::wire::SignatureNode)->CollectivePrefixInput;
 #[link_name="bootstrap.function_body::collective_read_access"]fn collective_read_access(access:Access,components:u64,context:*const std::ffi::c_void,initialized:unsafe extern "C" fn(*const std::ffi::c_void,u64)->u32)->Access;
}
struct CollectiveProjection<'a,'s,R,F> {
 source:crate::syntax::SourceView<'s>,definition:&'s Definition,span:Span,
 root:Option<F>,value:Option<Result<(usize,u32,Access,&'a Ty,R)>>,
}
unsafe extern "C" fn collective_projection_root<'a,R,F>(context:*mut std::ffi::c_void,offset:u64)->u32
where F:FnOnce(&Expr)->Result<(usize,u32,Access,&'a Ty,R)> {
 let context=unsafe {&mut *context.cast::<CollectiveProjection<'a,'_,R,F>>()};
 context.value=Some(context.root.take().unwrap()(&context.source.node(offset)));
 u32::from(context.value.as_ref().unwrap().is_ok())
}
unsafe extern "C" fn collective_projection_field<'a,R,F>(context:*mut std::ffi::c_void,field:crate::syntax::wire::Text)->u32 {
 let context=unsafe {&mut *context.cast::<CollectiveProjection<'a,'_,R,F>>()};
 context.value=Some(context.value.take().unwrap().and_then(|(binding,word,access,ty,result)| {
  let Some((offset,ty))=ty.field(context.source.text(field))else{return context.definition.source.fail(context.span,"B174","未知集合运算字段");};
  Ok((binding,word+offset,access,ty,result))
 }));
 u32::from(context.value.as_ref().unwrap().is_ok())
}
fn collective_projection<'a,R,F>(expr:&Expr,d:&Definition,span:Span,root:F)->Result<(usize,u32,Access,&'a Ty,R)>
where F:FnOnce(&Expr)->Result<(usize,u32,Access,&'a Ty,R)> {
 let mut context:CollectiveProjection<'a,'_,R,F>=CollectiveProjection {source:expr.source_view(),definition:d,span,root:Some(root),value:None};
 unsafe {collective_project(expr.signature_node(),(&mut context as *mut CollectiveProjection<'a,'_,R,F>).cast(),CollectiveProjectionHost {root:collective_projection_root::<R,F>,field:collective_projection_field::<R,F>})};
 context.value.take().unwrap()
}
fn collective_value_field(program:&Program,env:&BTreeMap<String,Root>,expr:&Expr,d:&Definition)->Result<(usize,u32,Access,Ty)> {
 if unsafe {collective_field_syntax(expr.signature_node())}.member==0 {
  return d.source.fail(expr.span(),"B172","集合运算参数必须是 dataset.field");
 }
 let (binding,word,access,ty,())=collective_projection(expr,d,expr.span(),|base| {
  let source=unsafe {collective_field_syntax(base.signature_node())};
  if source.named==0 {return d.source.fail(expr.span(),"B172","集合运算参数必须是命名数据集字段");}
  let (binding,access,ty)=collective_root(program,env,base.source_view().text(source.name),d,expr.span())?;
  Ok((binding,0,access,ty,()))
 })?;
 Ok((binding,word,access,ty.clone()))
}

use crate::syntax::wire::DeclaredArgumentForm;

fn declared_argument_form(ty: &crate::syntax::Type) -> DeclaredArgumentForm {
    unsafe { crate::syntax::wire::declared_argument_form(ty.signature_node()) }
}

pub(crate) fn validate_signature(d: &Definition) -> Result<()> {
    use crate::syntax::wire::{SignatureErrorKind as Kind, signature_error};

    let domain = u32::from(d.execution == crate::execution::Requirement::Domain);
    let error = unsafe { signature_error(d.function.signature_node(), domain) };
    let (code, message) = match error.kind {
        Kind::Valid => return Ok(()),
        Kind::CAbi => ("B263", "extern C 需要 on cpu 普通C签名，只接收普通值及 read／write／inout／atomic 位置；from导入是无正文的固定符号，B定义可实例化，输入可声明 requires nonzero，输出可声明 ensures initialized，不透明内存效果可声明 ensures memory"),
        Kind::OwnedResult => ("B224", "拥有的 dataset 返回属于普通 CPU 应用函数，借用与并行实例不转移资源所有权"),
        Kind::MissingTile => ("B207", "cooperative 接口需要至少一个 tile<T> 借用来声明块范围"),
        Kind::OwnedParameter => ("B224", "拥有聚合参数只支持普通CPU函数"),
        Kind::Acceleration => ("B182", "acceleration 必须是 GPU 函数的 read 资源"),
        Kind::DatasetAccess => ("B120", "普通函数dataset参数支持read／write／inout／atomic；仅CPU应用函数可按值取得所有权"),
        Kind::TextureAccess => ("B239", "texture2d／texture3d 必须是 read 借用参数"),
        Kind::TileAccess => ("B207", "tile<T> 只能是 cooperative 的只读或 atomic 借用参数"),
    };
    let span = Span { start: error.span.start as usize, end: error.span.end as usize };
    d.source.fail(span, code, message)
}

pub(crate) async fn check_function(world: &World, instance: &crate::generics::Instance) -> Result<()> {
    let function = &instance.definition.function;
    match unsafe { checked_dispatch(function.signature_node()) } {
        CheckedDispatch::Constant => {
            unsafe { world.call(evaluate_constant(world, &instance.name, &[])).await }.map(|_| ())
        }
        CheckedDispatch::Native => unsafe { world.call(native_function::check(world, instance)).await },
        CheckedDispatch::Body => unsafe {
            world.call(checked_function(world, instance, function.target(), None, native_function::Module::default())).await
        }.map(|_| ()),
    }
}
struct CheckedContext {
    program: Arc<Program>,
    output_scopes: usize,
    task_completions: BTreeMap<TaskCompletionSource, Vec<(Ty, [Reg; 2])>>,
}
struct CheckedFunction {
    context: CheckedContext,
    body: FunctionBody,
    returned: Option<returns::Returned>,
    inputs: Vec<Reg>,
    written: Vec<Option<returns::Returned>>,
    contracts: BTreeSet<(ContractKind, ContractPredicate)>,
    residency: residency::Inputs,
    view_model: view_contracts::Function,
    initialization:Option<Vec<address::Initialization>>,
    functions: native_function::Module,
}
mod function_inputs;
use function_inputs::{function_parameters, function_program};

#[allow(dead_code)]
#[repr(u32)]
enum CheckedDispatch { Constant, Native, Body }
#[allow(dead_code)]
#[repr(u32)]
enum CheckedProgramNeed { Program, Prefixes, Builder }
#[repr(C)]
struct CheckedProgramStep { phase: u32, need: CheckedProgramNeed }
#[allow(dead_code)]
#[repr(u32)]
enum CheckedBodyNeed { Context, Views, Parameters, Result, Layout, ReturnInputs, Body, Finish }
#[repr(C)]
struct CheckedBodyStep { phase: u32, need: CheckedBodyNeed }
#[repr(C)]
struct CheckedBodyFacts { application: u32, never: u32, result_name: *const u8, result_length: u64 }
#[allow(dead_code)]
#[repr(u32)]
enum CheckedFinishNeed { NormalizeReturn, InspectWritten, NormalizeWritten, Outputs, Canonical, Publish }
#[repr(C)]
struct CheckedFinishStep { phase: u32, need: CheckedFinishNeed, index: usize }

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::checked_dispatch"]
    fn checked_dispatch(declaration: crate::syntax::wire::SignatureNode) -> CheckedDispatch;
    #[link_name = "bootstrap.function_body::checked_program_step"]
    fn checked_program_step(phase: u32) -> CheckedProgramStep;
    #[link_name = "bootstrap.function_body::checked_prefixes"]
    fn checked_prefixes(declaration: crate::syntax::wire::SignatureNode, context: *mut std::ffi::c_void,
        bind: unsafe extern "C" fn(*mut std::ffi::c_void, crate::syntax::wire::PrefixPredicate, crate::syntax::wire::Span) -> u32);
    #[link_name = "bootstrap.function_body::checked_body_step"]
    fn checked_body_step(phase: u32, facts: CheckedBodyFacts) -> CheckedBodyStep;
    #[link_name = "bootstrap.function_body::checked_finish_step"]
    fn checked_finish_step(phase: u32, index: usize, returned: u32, written: usize, present: u32) -> CheckedFinishStep;
}

struct CheckedPrefixes<'a> {
    definition: &'a Definition,
    program: &'a Program,
    relations: Vec<PrefixRelation>,
    result: Result<()>,
}

unsafe extern "C" fn bind_checked_prefix(
    context: *mut std::ffi::c_void,
    predicate: crate::syntax::wire::PrefixPredicate,
    span: crate::syntax::wire::Span,
) -> u32 {
    let context = unsafe { &mut *context.cast::<CheckedPrefixes<'_>>() };
    let source = context.definition.function.source_view();
    let span = Span { start: span.start as usize, end: span.end as usize };
    match prefix::required_relation(context.program, context.definition,
        source.text(predicate.data), source.text(predicate.count), source.text(predicate.field), span)
    {
        Ok(relation) => {
            context.relations.push(relation);
            1
        }
        Err(error) => {
            context.result = Err(error);
            0
        }
    }
}

async fn checked_function(
    world: &World,
    instance: &crate::generics::Instance,
    target: Target,
    mut application: Option<application::Context>,
    mut functions: native_function::Module,
) -> Result<Box<CheckedFunction>> {
    let _required_scope = bounds::required_scope();
    let name = &instance.name;
    let d = &instance.definition;
    let span = d.function.span();
    let source: (&Source, &str, &crate::names::Imports) = (&d.source, &d.module, &d.imports);
    let mut bound_parameters = Vec::new();
    let mut program = None;
    let mut phase = 0;
    let program = loop {
        let step = unsafe { checked_program_step(phase) };
        phase = step.phase;
        match step.need {
            CheckedProgramNeed::Program => {
                program = Some(unsafe { world.call(function_program(
                    world, name, instance.parameters(world), (source.0, source.1, source.2, d.function.kind()),
                    target, d.source_origin(), |parameter| bound_parameters.push(parameter),
                )).await }?);
            }
            CheckedProgramNeed::Prefixes => {
                let program = program.as_mut().unwrap();
                let mut context = CheckedPrefixes { definition: d, program, relations: Vec::new(), result: Ok(()) };
                unsafe { checked_prefixes(d.function.signature_node(), std::ptr::from_mut(&mut context).cast(), bind_checked_prefix) };
                context.result?;
                program.prefix_requirements = context.relations;
            }
            CheckedProgramNeed::Builder => break Arc::new(program.unwrap()),
        }
    };

    let signature = std::rc::Rc::new(native_function::InstanceSignature::new(bound_parameters));
    if application.is_some() {
        functions.publish_signature(name, &signature);
    }
    let mut b = Box::new(unsafe { world.call(Builder::new(world, instance, &program, 0, Some(name))).await }?);
    let has_application = u32::from(application.is_some());
    let mut functions = Some(functions);
    let mut abi = None;
    let mut result_name: Option<&TypeName> = None;
    let mut never = 0;
    let mut layout = None;
    let mut result = None;
    let mut body_models = None;
    let mut phase = 0;
    loop {
        let bytes = result_name.as_ref().map_or(&[][..], |name| name.name.as_bytes());
        let control = CheckedBodyFacts {
            application: has_application, never, result_name: bytes.as_ptr(), result_length: bytes.len() as u64,
        };
        let step = unsafe { checked_body_step(phase, control) };
        phase = step.phase;
        match step.need {
            CheckedBodyNeed::Context => {
                b.in_function = true;
                b.application = application.take();
                b.functions = functions.take().unwrap();
            }
            CheckedBodyNeed::Views => b.view_uses = view_liveness::State::new(world, instance),
            CheckedBodyNeed::Parameters => {
                abi = Some(unsafe { world.call(function_parameters(
                    &mut b, instance, name, &signature.parameters,
                )).await }?);
            }
            CheckedBodyNeed::Result => {
                let ty = unsafe { world.call(signature.result(world, instance)).await }?;
                never = u32::from(ty.is_never());
                result_name = Some(ty);
            }
            CheckedBodyNeed::Layout => {
                layout = Some(unsafe { world.call(b.storage_layout(result_name.unwrap(), span)).await }?);
            }
            CheckedBodyNeed::ReturnInputs => {
                result = layout.as_ref().map(|layout| layout.storage().into_owned());
                let (parameters, inputs, _) = abi.as_mut().unwrap();
                function_inputs::return_inputs(&mut b, d.function.c_abi(), result.as_ref(), parameters, inputs);
            }
            CheckedBodyNeed::Body => {
                body_models = Some(unsafe { world.call(b.function_body(
                    instance, result_name.unwrap(), layout.take(), d.function.body().as_ref().unwrap(),
                )).await }?);
            }
            CheckedBodyNeed::Finish => {
                let (parameters, inputs, output_contracts) = abi.unwrap();
                let (returned, written) = body_models.unwrap();
                return unsafe { world.call(finish_checked_function(
                    b, program.clone(), name, span, d.source_origin(), result, parameters, inputs,
                    output_contracts, returned, written,
                )).await };
            }
        }
    }
}

#[inline(never)]
async fn finish_checked_function(
    mut b: Box<Builder<'_>>,
    program: Arc<Program>,
    name: &str,
    span: Span,
    source_origin:Option<SourceOrigin>,
    result:Option<Ty>,
    parameters: Vec<CallParameter>,
    inputs: Vec<Reg>,
    output_contracts: BTreeSet<(ContractKind, ContractPredicate)>,
    mut returned: Option<returns::Returned>,
    mut written: Vec<Option<returns::Returned>>,
) -> Result<Box<CheckedFunction>> {
    let mut outputs = Vec::new();
    let mut canonical = None;
    let mut phase = 0;
    let mut index = 0;
    let mut present = 0;
    let (returned, semantic_inputs, written, initialization) = loop {
        let step = unsafe { checked_finish_step(phase, index, u32::from(returned.is_some()), written.len(), present) };
        phase = step.phase;
        index = step.index;
        match step.need {
            CheckedFinishNeed::NormalizeReturn => {
                unsafe { b.world.call(b.normalize_element_facts(returned.as_mut().unwrap(), span)).await }?;
            }
            CheckedFinishNeed::InspectWritten => present = u32::from(written[index].is_some()),
            CheckedFinishNeed::NormalizeWritten => {
                unsafe { b.world.call(b.normalize_element_facts(written[index].as_mut().unwrap(), span)).await }?;
            }
            CheckedFinishNeed::Outputs => outputs = returned.as_ref().unwrap().registers(),
            CheckedFinishNeed::Canonical => {
                canonical = Some(unsafe { b.world.call(native_function::canonical(
                    &mut b, returned.take(), &inputs, &parameters, std::mem::take(&mut written),
                )).await }?);
            }
            CheckedFinishNeed::Publish => break canonical.unwrap(),
        }
    };
    let body = FunctionBody {
        fallible: false,
        name: name.to_string(),
        source_origin,
        parameters,
        result,
        body: ValueCode {
            entry_origin: None,
            generated_origin: None,
            registers: b.registers,
            locals: b.locals,
            code: b.code,
            inputs,
            outputs,
        },
    };
    Ok(Box::new(CheckedFunction {
        context: CheckedContext { program, output_scopes: b.output_scopes, task_completions: b.task_completions },
        body,
        returned,
        inputs: semantic_inputs,
        written,
        contracts: output_contracts,
        residency: b.residency,
        view_model: b.view_model,
        initialization,
        functions: b.functions,
    }))
}
fn number(source: &Source, span: Span, n: &str) -> Result<(Ty, Bits)> {
    numeric_literal::number(source, span, n, false)
}
// 原检查事实只保持到该Call的真实失败出口，不进入资源ABI或执行映像。
#[derive(Clone)]
pub(crate) enum FailureContinuation {
    Return,
    Scope(Box<FailureScope>),
    Cleanup(usize),
}
#[derive(Clone)]
pub struct FailureScope {
    env: BTreeMap<String, Binding>,
    path: bounds::Clause,
    initialized: BTreeSet<Position>,
    scope: LexicalScope,
    source_definition: Option<Arc<SourceOrigin>>,
    source_context: Arc<SourceContext>,
    source_site: Option<Arc<SourceSite>>,
    binding_uses: BindingUses,
    frame: Option<Vec<Reg>>,
    domain: usize,
    control_uniform: bool,
    calls: Vec<String>,
    consumed: Vec<Place>,
    task_outputs: Vec<native_function::TaskCompletionOutput>,
}
impl std::fmt::Debug for FailureScope {
    fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result{f.write_str("FailureScope")}
}
impl std::fmt::Debug for FailureContinuation {
    fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result {
        match self {
            Self::Return=>f.write_str("Return"),
            Self::Scope(_)=>f.write_str("Scope"),
            Self::Cleanup(slot)=>f.debug_tuple("Cleanup").field(slot).finish(),
        }
    }
}
#[derive(Clone,Copy)]
enum PendingError { Group(usize), Exit(usize) }
impl PendingError {
    fn slot(self)->usize {match self {Self::Group(slot)|Self::Exit(slot)=>slot}}
}
// A generated domain reads its real captured signature and original statement.
// It is not another source declaration or an AST owned by the checker.
#[derive(Clone)]
enum LexicalScope {
    Function(crate::generics::Instance),
    Parallel {
        owner: crate::generics::Instance,
        parameters: Arc<[Param]>,
        statement: Stmt,
        site: Option<Arc<SourceSite>>,
    },
    Values {
        source: Source, module: String, imports: crate::names::Imports,
        bindings: Arc<crate::generics::Bindings>, span: Span,
        parameters:Arc<[Param]>,source_definition:Option<Arc<SourceOrigin>>,source_context:Arc<SourceContext>,
    },
}
enum ScopeParameter<'a> {
    Declaration(&'a crate::generics::Instance, crate::syntax::Param),
    Bound(&'a Param),
}
impl ScopeParameter<'_> {
    fn name(&self)->&str {match self {Self::Declaration(_,p)=>p.name(),Self::Bound(p)=>&p.name}}
    fn access(&self)->Access {match self {Self::Declaration(_,p)=>p.access(),Self::Bound(p)=>p.access}}
    fn span(&self)->Span {match self {Self::Declaration(_,p)=>p.span(),Self::Bound(p)=>p.span}}
    async fn bound(&self,world:&World)->Result<Param> {
        match self {Self::Declaration(instance,p)=>unsafe { world.call(instance.parameter(world,p.clone())).await },Self::Bound(p)=>Ok((*p).clone())}
    }
}
impl LexicalScope {
    fn function(&self) -> Option<&crate::generics::Instance> {
        match self {Self::Function(instance)=>Some(instance),Self::Parallel{..}|Self::Values{..}=>None}
    }
    fn source(&self)->&Source {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.definition.source,Self::Values{source,..}=>source}
    }
    fn module(&self)->&str {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.definition.module,Self::Values{module,..}=>module}
    }
    fn imports(&self)->&crate::names::Imports {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.definition.imports,Self::Values{imports,..}=>imports}
    }
    fn bindings(&self)->&Arc<crate::generics::Bindings> {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.bindings,Self::Values{bindings,..}=>bindings}
    }
    fn span(&self)->Span {
        match self {Self::Function(instance)=>instance.definition.function.span(),Self::Parallel{statement,..}=>statement.span(),Self::Values{span,..}=>*span}
    }
    fn parameters(&self)->impl Iterator<Item=ScopeParameter<'_>> {
        let declaration=self.function().map(|instance|(instance,instance.definition.function.params()));
        let bound=match self {Self::Parallel{parameters,..}|Self::Values{parameters,..}=>Some(parameters.as_ref()),_=>None};
        declaration.into_iter().flat_map(|(instance,parameters)|parameters.into_iter().map(move|p|ScopeParameter::Declaration(instance,p)))
            .chain(bound.into_iter().flat_map(|parameters|parameters.iter().map(ScopeParameter::Bound)))
    }
    fn body(&self)->Option<Block> {
        self.function().and_then(|instance|instance.definition.function.body())
    }
    fn execution(&self)->crate::execution::Requirement {
        match self {Self::Function(instance)=>instance.definition.execution,Self::Parallel{..}=>crate::execution::Requirement::Domain,
            Self::Values{..}=>crate::execution::Requirement::Invocation}
    }
    fn syntax_context(&self,instance:Option<&str>)->(Option<Arc<SourceOrigin>>,Arc<SourceContext>) {
        match self {
            Self::Function(function)=>function.definition.syntax_context(instance),
            Self::Parallel{site:Some(site),..}=>(Some(site.origin.clone()),site.context.clone()),
            Self::Values{source_definition,source_context,..}=>(source_definition.clone(),source_context.clone()),
            Self::Parallel{site:None,..}=>(None,Arc::new(SourceContext{
                instance:None,inlined_at:Box::default(),domain_path:Arc::from([])})),
        }
    }
}

struct Builder<'a> {
    residency: residency::Inputs,
    view_model: view_contracts::Function,
    application: Option<application::Context>,
    pending_error: Option<PendingError>,
    task_completions: BTreeMap<TaskCompletionSource, Vec<(Ty, [Reg; 2])>>,
    task_return_source: Option<[Reg;2]>,
    functions: native_function::Module,
    world: &'a World,
    scope: LexicalScope,
    program: &'a Program,
    element_facts: Option<&'a ElementProofs>,
    prefix_facts: Option<&'a prefix::Scopes>,
    domain: usize,
    element_domains: BTreeSet<usize>,
    env: BTreeMap<String, Binding>,
    path: bounds::Clause,
    registers: Vec<Scalar>,
    locals: BTreeMap<usize, Ty>,
    code: Vec<Inst>,
    source_definition: Option<Arc<SourceOrigin>>,
    source_context: Arc<SourceContext>,
    source_site: Option<Arc<SourceSite>>,
    global_index: Reg,
    reads: BTreeSet<usize>,
    writes: BTreeSet<usize>,
    cross_access: BTreeSet<usize>,
    memory_regions: BTreeMap<usize, (BTreeSet<(bool, u32, u32)>, BTreeMap<(u32, u32), Option<Box<bounds::Proof>>>)>,
    view_access: BTreeMap<usize, Access>,
    initialized: BTreeSet<Position>,
    output_scopes: usize,
    control_uniform: bool,
    loop_depth: usize,
    block_depth: usize,
    in_function: bool,
    flow: Flow,
    loop_contexts: Vec<LoopContext>,
    return_context: Option<returns::ReturnContext>,
    cooperative_root: Option<usize>,
    calls: Vec<String>,
    iterators: Vec<Option<(String, usize, Value)>>,
    binding_uses: BindingUses,
    view_uses: view_liveness::State,
    tiles: Vec<CheckedTile>,
    appends: BTreeMap<usize, PrefixCount>,
    prefix: Option<PrefixCount>,
}
impl<'a> Builder<'a> {
    fn task_completion(&self, source:TaskCompletionSource, result:&Ty) -> Option<[Reg;2]> {
        self.task_completions.get(&source)?.iter().find(|(ty,_)|ty==result).map(|(_,address)|*address)
    }
    fn task_completion_destination(
        &mut self, task:Reg, result:&Ty, sources:&view::Borrow,
    ) -> Option<([Reg;2],Option<Reg>)> {
        if sources.inputs.entries().any(|(_,when)|self.path.overlaps(&when))
            || sources.calls.entries().any(|(_,when)|self.path.overlaps(&when))
            || sources.reads.entries().any(|(_,when)|self.path.overlaps(&when)) {
            return None;
        }
        let mut destinations=BTreeMap::new();
        for (source,_) in sources.sources.entries().filter(|(_,when)|self.path.overlaps(when)) {
            let source=match source {
                view::Source::Parameter(ValueIdentity::Register(input),_)=>TaskCompletionSource::Input(*input),
                view::Source::TaskOutput{projection:view::TaskProjection::Returned(component,
                    Some(ValueIdentity::TaskCompletion(parent,_))),..}=>TaskCompletionSource::Returned(*parent,*component),
                _=>return None,
            };
            destinations.insert(source,self.task_completion(source,result)?);
        }
        let (last,mut destination)=destinations.pop_last()?;
        if destinations.is_empty() {
            return Some((destination,Some(destination[0])));
        }
        if !matches!(last,TaskCompletionSource::Input(_)) {return None;}
        for (source,address) in destinations {
            let TaskCompletionSource::Input(candidate)=source else {return None;};
            let selected=self.reg(Scalar::Bool);
            self.emit(InstKind::Binary {
                dst:selected,op:BinaryOp::Compare(Comparison::Equal),a:task,b:candidate,
            });
            destination=std::array::from_fn(|part| {
                let dst=self.reg(Scalar::U32);
                self.emit(InstKind::Select{dst,condition:selected,a:address[part],b:destination[part]});
                dst
            });
        }
        Some((destination,None))
    }
    fn task_completion_layout(&self,result:&Ty,span:Span)->Result<Ty> {
        result.task_completion().ok_or_else(||Diagnostic{
            source:self.scope.source().clone(),span,code:"B224",message:"任务完成布局过大".into(),
        })
    }
    #[inline(never)]
    async fn new(
        world: &'a World,
        instance: &crate::generics::Instance,
        program: &'a Program,
        domain: usize,
        source_instance: Option<&str>,
    ) -> Result<Self> {
        let scope = LexicalScope::Function(instance.clone());
        let definition = &instance.definition;
        let binding_uses = unsafe { world.call(collect_binding_uses(
            world, &scope, definition.function.body().as_ref().unwrap(),
        )).await }?;
        let (source_definition, source_context) = definition.syntax_context(source_instance);
        Ok(Self::from_checked(world,&scope,program,domain,source_definition,source_context,binding_uses))
    }
    async fn domain(world:&'a World,input:DomainInput<'_>,program:&'a Program,domain_index:usize)->Result<Self> {
        match input {
            DomainInput::Declaration { instance, .. }=>unsafe { world.call(Self::new(world,instance,program,domain_index,Some(&instance.name))).await },
            DomainInput::Parallel{owner,parameters,statement,element,domain,body,site,..}=>{
                let scope=LexicalScope::Parallel{owner:owner.clone(),parameters:(*parameters).clone(),statement:statement.clone(),site:(*site).clone()};
                let binding_uses = unsafe { world.call(effects::collect_parallel_binding_uses(
                    world, &scope, element, domain, body,
                )).await }?;
                let(origin,context)=input.syntax_context();
                Ok(Self::from_checked(world,&scope,program,domain_index,origin,context,binding_uses))
            }
        }
    }
    fn expression(
        world: &'a World, program: &'a Program, source: &Source, module: &str, imports: &crate::names::Imports,
        bindings: Arc<crate::generics::Bindings>, span: Span,
    ) -> Self {
        let scope = LexicalScope::Values {
            source: source.clone(), module: module.into(), imports: imports.clone(), bindings, span,
            parameters:Arc::from([]),source_definition:None,
            source_context:Arc::new(SourceContext{instance:None,inlined_at:Box::default(),domain_path:Arc::from([])}),
        };
        let (source_definition, source_context) = scope.syntax_context(None);
        Self::from_checked(world, &scope, program, 0, source_definition, source_context, BindingUses::default())
    }
    fn from_checked(
        world: &'a World,
        scope: &LexicalScope,
        program: &'a Program,
        domain: usize,
        source_definition: Option<Arc<SourceOrigin>>,
        source_context: Arc<SourceContext>,
        binding_uses: BindingUses,
    )->Self {
        Self {
            residency: residency::Inputs::default(),
            view_model: view_contracts::Function::default(),
            application: None,
            pending_error: None,
            task_completions: BTreeMap::new(),
            task_return_source: None,
            functions: native_function::Module::default(),
            world,
            scope: scope.clone(),
            program,
            element_facts: None,
            prefix_facts: None,
            domain,
            element_domains: BTreeSet::from([domain]),
            env: BTreeMap::new(),
            path: bounds::Clause::default(),
            registers: Vec::new(),
            locals: BTreeMap::new(),
            code: Vec::new(),
            source_definition,
            source_context,
            source_site: None,
            global_index: usize::MAX,
            reads: BTreeSet::new(),
            writes: BTreeSet::new(),
            cross_access: BTreeSet::new(),
            memory_regions: BTreeMap::new(),
            view_access: BTreeMap::new(),
            initialized: BTreeSet::new(),
            // Reference parameters already own 0..params.len(); dataset and
            // inline output origins share this allocator after that range.
            output_scopes: scope.parameters().count(),
            control_uniform: true,
            loop_depth: 0,
            block_depth: 0,
            in_function: false,
            flow: Flow::NEXT,
            loop_contexts: Vec::new(),
            return_context: None,
            cooperative_root: None,
            calls: Vec::new(),
            iterators: Vec::new(),
            binding_uses,
            view_uses: view_liveness::State::default(),
            tiles: Vec::new(),
            appends: BTreeMap::new(),
            prefix: None,
        }
    }
    fn application_entry(&self) -> bool {
        self.application.as_ref().is_some_and(|context| !context.range)
    }
    fn failure_scope(&self,consumed:Vec<Place>)->Option<Box<FailureScope>> {
        let owns=self.env.values().any(|binding|match binding {
            Binding::ApplicationData(data)=>data.ownership.may_own() || data.owns_write_elements()
                || data.returns_loan_on_error(),
            Binding::OwnedValue(value)=>value.ownership.may_own(),
            _=>false,
        });
        if !owns && !consumed.iter().any(|place| self.borrowed_element_storage(place)) {
            return None;
        }
        Some(Box::new(FailureScope {
            env:self.env.clone(),path:self.path.clone(),initialized:self.initialized.clone(),
            scope:self.scope.clone(),source_definition:self.source_definition.clone(),
            source_context:self.source_context.clone(),source_site:self.source_site.clone(),
            binding_uses:self.binding_uses.clone(),frame:self.application.as_ref().unwrap().frame.clone(),
            domain:self.domain,control_uniform:self.control_uniform,calls:self.calls.clone(),consumed,
            task_outputs:Vec::new(),
        }))
    }
    fn failure_continuation(&self,consumed:Vec<Place>)->Option<FailureContinuation> {
        Some(if let Some(error)=self.pending_error {FailureContinuation::Cleanup(error.slot())}
        else {match self.failure_scope(consumed) {
            Some(scope)=>FailureContinuation::Scope(scope),None=>FailureContinuation::Return,
        }})
    }
    async fn cleanup_group(&mut self,consumed:Vec<Place>,work:impl std::ops::AsyncFnOnce(&mut Self)->Result<()>)->Result<()> {
        if self.pending_error.is_some()||self.application.is_none(){return work(self).await;}
        let slot=self.local_slots(&Ty::scalar(Scalar::U64)).0[0];
        let outer=std::mem::take(&mut self.code);
        self.pending_error=Some(PendingError::Group(slot));
        let result=work(self).await;
        let body=std::mem::replace(&mut self.code,outer);
        self.pending_error=None;
        result?;
        let failure=self.failure_scope(consumed);
        // On the normal edge the original group status stayed zero throughout.
        self.path=bounds::Clause::both(&self.path,&bounds::Clause::cleanup_success(&body,slot));
        self.emit(InstKind::Cleanup{slot,body,failure});
        Ok(())
    }
    fn emit(&mut self, kind: InstKind) {
        self.code.push(Inst { source_site: self.source_site.clone(), ..Inst::new(kind) });
    }
    fn source_at(&self, span: Span, syntax: SourceSyntax) -> Option<Arc<SourceSite>> {
        self.source_definition.as_ref().map(|origin| Arc::new(SourceSite {
            origin: origin.clone(), context: self.source_context.clone(), span, syntax,
        }))
    }
    async fn at_source<T>(&mut self, span: Span, syntax: SourceSyntax, work: impl std::ops::AsyncFnOnce(&mut Self) -> Result<T>) -> Result<T> {
        let site = self.source_at(span, syntax);
        let previous = std::mem::replace(&mut self.source_site, site);
        let result = work(self).await;
        self.source_site = previous;
        result
    }
    fn data_access(&mut self, place: &Place, access: Access, output: Option<&bounds::Proof>) {
        let Place::Element { index, .. } = place.storage() else { return; };
        let cross = *index != self.global_index;
        for (component, ((scalar, _), position)) in place.ty().components.iter().zip(place.data_positions()).enumerate() {
            let mut pending = vec![&position];
            while let Some(position) = pending.pop() {
                match position {
                    Position::Element(binding, word) => {
                        let (reads, writes) = self.memory_regions.entry(*binding).or_default();
                        if access.reads() { reads.insert((cross, *word, *word + scalar.size())); }
                        if access.writes() {
                            let stored = output.map(|proof| Box::new(proof.project(&[component], place.ty().components.len())));
                            writes.entry((*word, *word + scalar.size()))
                                .and_modify(|value| match (value.as_deref_mut(), stored.as_deref()) {
                                    (Some(value), Some(stored)) => value.join(stored, 1, None),
                                    _ => *value = None,
                                }).or_insert(stored);
                        }
                    }
                    Position::Indexed(choices, _) => pending.extend(choices.iter()),
                    _ => {}
                }
            }
        }
    }
    fn parallel_access(&self, span: Span) -> Result<()> {
        let mut cursor = StageAccessCursor {
            regions: &self.memory_regions, bindings: self.memory_regions.iter(),
            appends: self.appends.iter(), reads: None, writes: None,
        };
        let host = ParallelAccessHost {
            next_append: next_access_append, has_reads: access_has_reads, next_binding: next_access_binding,
            next_region_read: next_access_read, next_region_write: next_access_write,
        };
        let result = unsafe { parallel_access(std::ptr::from_mut(&mut cursor).cast(), host) };
        match result.issue {
            ParallelAccessIssue::Clear => Ok(()),
            ParallelAccessIssue::AppendRead => self.fail(
                span, "B221", "append 的共享输出／计数不能在同一阶段作为普通共享输入读取",
            ),
            ParallelAccessIssue::CrossWrite => self.fail(span, "B166", format!(
                "同一 parallel 阶段不能共享读取并写入 {} 的其他元素中的重叠位置",
                self.program.buffers[result.binding].name,
            )),
        }
    }
    fn roots(&mut self, env: &BTreeMap<String, Root>) {
        let mut entries=env.iter();let mut current=None;let mut regs=Vec::new();
        let mut facts=RootEnvironmentFacts{roots:env.len()as u64,components:0,kind:0};
        run_materialize_stage_roots(&mut facts, |need, part, facts| match need  {
            RootEnvironmentNeed::Entry=>{
                let entry=entries.next().unwrap();facts.kind=match entry.1{Root::Texture(_)=>0,Root::Acceleration(_)=>1,Root::Data(..)=>2,Root::Uniform(i)=>{facts.components=self.program.uniforms[*i].ty.components.len()as u64;3},Root::Literal(..)=>4};current=Some(entry);
            },
            RootEnvironmentNeed::Texture=>{let(name,Root::Texture(i))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};self.env.insert(name.clone(),Binding::Texture(texture::TextureReference::binding(*i)));},
            RootEnvironmentNeed::Acceleration=>{let(name,Root::Acceleration(i))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};self.env.insert(name.clone(),Binding::Acceleration(*i));},
            RootEnvironmentNeed::Data=>{
                let(name,Root::Data(i,access))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let view=self.dataset_view(*i,*access,false);self.env.insert(name.clone(),Binding::Data(view));self.view_access.insert(*i,*access);
            },
            RootEnvironmentNeed::Literal=>{let(name,Root::Literal(ty,bits,origin))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let value=self.evaluated_constant(ty.clone(),bits.clone(),origin.clone());self.env.insert(name.clone(),Binding::Value(value));},
            RootEnvironmentNeed::BeginUniform=>{regs=Vec::new();},
            RootEnvironmentNeed::UniformComponent=>{
                let(_,Root::Uniform(i))=current.unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let uniform=&self.program.uniforms[*i];let(scalar,offset)=uniform.ty.components[part];let offset=uniform.offset+offset;let reg=self.reg(scalar);self.emit(InstKind::Uniform(reg,offset));regs.push(reg);
            },
            RootEnvironmentNeed::BindUniform=>{
                let (name, Root::Uniform(index)) = current.take().unwrap() else { unsafe { std::hint::unreachable_unchecked() } };
                let uniform = &self.program.uniforms[*index];
                let mut proof = bounds::Proof::default();
                for (component, intervals) in &uniform.ranges {
                    prefix::constrain_element_range(proof.element_range_slot(*component), intervals);
                }
                self.env.insert(name.clone(), Binding::Value(Value {
                    proof, literal: false, ty: uniform.ty.clone(),
                    regs: std::mem::take(&mut regs), uniform: true, constant: None,
                }));
            },

        });
    }
    fn fail<T>(&self, span: Span, code: &'static str, message: impl Into<String>) -> Result<T> {
        self.scope.source().fail(span, code, message)
    }
    fn reg(&mut self, ty: Scalar) -> Reg {
        let r = self.registers.len();
        self.registers.push(ty);
        r
    }
    fn constant(&mut self, s: Scalar, bits: Bits) -> Value {
        self.constant_with_origin(s, bits, None)
    }
    fn constant_with_origin(&mut self, s: Scalar, bits: Bits, generated_origin: Option<Arc<GeneratedOrigin>>) -> Value {
        let bits = s.truncate(bits);
        let r = self.reg(s);
        let kind = InstKind::Constant(r, s, bits);
        if let Some(origin) = generated_origin { self.code.push(Inst::generated(kind, origin)); }
        else { self.emit(kind); }
        Value {
            proof: bounds::Proof::default(),
            literal: false,
            ty: Ty::scalar(s),
            regs: vec![r],
            uniform: true,
            constant: Some(vec![bits]),
        }
    }
    fn require_same(&self, a: &Ty, b: &Ty, span: Span) -> Result<()> {
        operators::same(a, b, self.scope.source(), span)
    }
    fn require_bool(&self, v: &Value, span: Span) -> Result<()> {
        self.require_same(&Ty::scalar(Scalar::Bool), &v.ty, span)
    }
    async fn block(&mut self,body:&Block)->Result<()> {
        let mut cursor=unsafe {lexical_start()};let mut flow=Flow::NEXT;let mut original=None;let mut current=None;
        loop {let step=unsafe {lexical_block_step(cursor,body.len()as u64,u32::from(flow.continues()))};cursor=step.cursor;match step.need {
            LexicalNeed::Enter=>{original=Some(self.env.keys().cloned().collect::<BTreeSet<_>>());self.block_depth+=1;},
            LexicalNeed::Statement=>{let statement=body.at(cursor.index as usize);self.flow=Flow::NEXT;unsafe {self.world.call(self.statement(&statement)).await}?;current=Some(statement);},
            LexicalNeed::After=>{let statement=current.take().unwrap();self.view_uses.after(statement.span());flow=flow.then(self.flow);},
            LexicalNeed::Finish=>{self.flow=flow;self.block_depth-=1;},
            LexicalNeed::Release=>{unsafe {self.world.call(self.release_application_data(original.as_ref(),view::Borrow::default())).await}?;},
            LexicalNeed::Retain=>self.env.retain(|name,_|original.as_ref().unwrap().contains(name)),
            LexicalNeed::Complete=>return Ok(()),
            LexicalNeed::Next=>{},
        }}
    }
    async fn statement(&mut self, s: &Stmt) -> Result<()> {
        let world = self.world;
        unsafe { world.call(self.at_source(s.span(), SourceSyntax::Statement,
            async |b| unsafe { world.call(b.temporary_scope(s.span(), async |b| {
                unsafe { world.call(b.statement_syntax(s)) .await }?;
                Ok(((),view::Borrow::default()))
            })) .await })) .await }
    }
    async fn statement_syntax(&mut self,s:&Stmt)->Result<()> {
        self.view_uses.before(s.span());let source=s.source_view();let mut cursor=SourceValueCursor {phase:0};
        let mut facts=SourceStatementFacts {present:0,entry:0};let mut annotation=None;let mut condition=None;let mut initial=None;
        loop {let step=unsafe {source_statement_step(cursor,s.signature_node(),SourceStatementFacts {..facts})};cursor=step.cursor;match step.need {
            SourceStatementNeed::Bind=>{let ty=s.child::<crate::syntax::wire::TypeNode>(step.first);annotation=Some(unsafe {self.world.call(self.scope.bindings().type_name(self.world,&ty,(self.scope.source(),self.scope.module(),self.scope.imports()),s.span())).await}?);},
            SourceStatementNeed::Declare=>return unsafe {self.world.call(self.declare_statement(annotation.as_ref().unwrap(),source.text(step.name),s.span())).await},
            SourceStatementNeed::Let=>{let value=s.child(step.second);return unsafe {self.world.call(self.let_statement(&annotation,source.text(step.name),&value,s.span())).await};},
            SourceStatementNeed::Assign=>{let left=s.child(step.first);let right=s.child(step.second);return unsafe {self.world.call(self.assign_statement(&left,source.text(step.operation),&right,s.span())).await};},
            SourceStatementNeed::Expression=>{let value=s.child(step.first);return unsafe {self.world.call(self.expression_statement(&value)).await};},
            SourceStatementNeed::Condition=>{let expr:Expr=s.child(step.first);condition=unsafe {self.world.call(self.temporary_scope(expr.span(),async |builder|Ok((unsafe {builder.world.call(builder.expr(&expr)).await}?,view::Borrow::default())))).await}?;facts.present=u32::from(condition.is_some());},
            SourceStatementNeed::RequireBool=>{let expr:Expr=s.child(step.first);self.require_bool(condition.as_ref().unwrap(),expr.span())?;},
            SourceStatementNeed::Conditional=>{let yes=s.list::<crate::syntax::wire::StmtNode>(step.body);let no=s.list::<crate::syntax::wire::StmtNode>(step.other);return unsafe {self.world.call(self.conditional_blocks(condition.take().unwrap(),async |builder|unsafe {builder.world.call(builder.block(&yes)).await},async |builder|unsafe {builder.world.call(builder.block(&no)).await},s.span())).await};},
            SourceStatementNeed::InitialLoop=>{let body=s.list::<crate::syntax::wire::StmtNode>(step.body);initial=Some(unsafe {self.world.call(self.initial_loop_requirement(&body,false)).await}?);},
            SourceStatementNeed::While=>{let expr=s.child(step.first);let body=s.list::<crate::syntax::wire::StmtNode>(step.body);return unsafe {self.world.call(self.while_loop(&expr,&body,initial.take().unwrap(),s.span())).await};},
            SourceStatementNeed::For=>{let start=s.child(step.first);let end=(step.present!=0).then(||s.child::<crate::syntax::wire::ExprNode>(step.second));let body=s.list::<crate::syntax::wire::StmtNode>(step.body);return unsafe {self.world.call(self.for_statement(source.text(step.name),&start,&end,&body,s.span())).await};},
            SourceStatementNeed::LoopControl=>return unsafe {self.world.call(self.loop_control_statement(s)).await},
            SourceStatementNeed::Match=>{let value=s.child(step.first);let arms=s.list::<crate::syntax::wire::ArmNode>(step.body);return unsafe {self.world.call(self.match_returned(&value,&arms,s.span())).await};},
            SourceStatementNeed::Return=>{let value=(step.present!=0).then(||s.child::<crate::syntax::wire::ExprNode>(step.first));return unsafe {self.world.call(self.return_statement(value.as_ref(),s.span())).await};},
            SourceStatementNeed::Parallel=>{let domain=s.child::<crate::syntax::wire::ParallelNode>(step.first);let body=s.list::<crate::syntax::wire::StmtNode>(step.body);return unsafe {self.world.call(self.application_parallel(s,source.text(step.name),&domain,&body)).await};},
            SourceStatementNeed::Entry=>facts.entry=u32::from(self.application_entry()),
            SourceStatementNeed::BadPhase=>return self.fail(s.span(),"B163","phase 需要整域同步位置，不能位于元素实例中"),
            SourceStatementNeed::Seek=>{let position=s.child(step.first);return unsafe {self.world.call(self.seek_statement(source.text(step.name),&position,s.span())).await};},
            SourceStatementNeed::Complete=>return Ok(()),
        }}
    }
    fn value_result(&self, result: Option<Value>, span: Span) -> Result<Value> {
        match result {
            Some(value) => Ok(value),
            None => self.fail(span, "B228", "此处需要普通值，void 调用没有返回值"),
        }
    }
    async fn place(&mut self, e: &Expr) -> Result<Option<Place>> {
        unsafe { self.world.call(self.at_source(e.span(), SourceSyntax::Place, async |b| unsafe { b.world.call(b.place_syntax(e)).await })).await }
    }
    async fn place_syntax(&mut self, e: &Expr) -> Result<Option<Place>> {
        self.require_user_projection(e)?;self.view_uses.before(e.span());
        let mut cursor=SourceValueCursor {phase:0};let mut present=0;let mut explicit=None;let mut place=None;
        loop {let step=unsafe {source_place_step(cursor,e.signature_node(),present)};cursor=step.cursor;match step.need {
            SourcePlaceNeed::Name=>return self.name_place(e.source_view().text(step.spelling),e.span()).map(Some),
            SourcePlaceNeed::Bind=>{let types=e.list(step.types);explicit=Some(unsafe {self.world.call(self.scope.bindings().arguments(self.world,&types,(self.scope.source(),self.scope.module(),self.scope.imports()),e.span())).await}?);},
            SourcePlaceNeed::External=>{let args=e.list(step.arguments);return unsafe {self.world.call(self.external_position(explicit.as_ref().unwrap(),&args,e.span())).await};},
            SourcePlaceNeed::Parent=>{let base=e.child(step.first);place=unsafe {self.world.call(self.place(&base)).await}?;present=u32::from(place.is_some());},
            SourcePlaceNeed::Project=>return self.member_position(place.take().unwrap(),e.source_view().text(step.spelling),e.span()),
            SourcePlaceNeed::Index=>{let base=e.child(step.first);let index=e.child(step.second);return unsafe {self.world.call(self.index_place(&base,&index)).await};},
            SourcePlaceNeed::Bad=>return self.fail(e.span(),"B138","表达式不是可赋值位置"),
            SourcePlaceNeed::Empty=>return Ok(None),
        }}
    }
    async fn read_place(&mut self,p:&Place,span:Span,mut element_read_origin:Option<Arc<GeneratedOrigin>>)->Result<Value> {
        let mut cursor=unsafe {lexical_start()};let mut facts=ReadPlaceFacts {owns:0,kind:0,access:0,reference:0,memory:0,known:0,input:0,current:0,field_address:0,indexed_base:0,components:0,words:0,fields:0};
        let mut memory=None;let mut content_read=None;let mut snapshots=None;let mut shared=None;let mut fields=Vec::new();let mut zero=None;let mut regs=Vec::new();let mut reads=Vec::new();let mut proof=None;let mut uniform=false;let mut value=None;
        loop {let step=unsafe {read_place_step(cursor,ReadPlaceFacts {..facts})};cursor=step.cursor;match step.need {
            ReadPlaceNeed::Access=>{unsafe {self.world.call(self.require_place_access(p,Access::Read,span)).await}?;},
            ReadPlaceNeed::Owns=>facts.owns=u32::from(p.ty().owns_resources()),
            ReadPlaceNeed::Kind=>{
                let base=p.storage();
                let storage=self.storage_access(base);
                facts.kind=if matches!(p,Place::Indexed {..}) {2} else {storage.kind};
                facts.indexed_base=storage.kind;
                facts.access=storage.access as u32;
                facts.components=p.ty().components.len() as u64;
                facts.words=p.storage_components().len() as u64;
                if let Place::Reference {address,..}=p {
                    facts.reference=match address {
                        ReferenceAddress::Borrowed {..}=>1,
                        ReferenceAddress::External {..}=>2,
                        _=>0,
                    };
                }
                match base {
                    Place::Element {index,..}=>facts.current=u32::from(*index==self.global_index),
                    Place::TileElement {tile,..}=>facts.input=u32::from(matches!(self.tiles[*tile].source,TileOrigin::Input {..})),
                    _=>{}
                }
            },
            ReadPlaceNeed::OwnedError=>return self.fail(span,"B224","拥有资源需要移动、字段借用或match交接，不能按普通值复制"),
            ReadPlaceNeed::AtomicError=>return self.fail(span,"B214","原子借用只能通过显式原子操作读取"),
            ReadPlaceNeed::AtomicTileError=>return self.fail(span,"B214","atomic tile 元素只能通过显式原子操作读取"),
            ReadPlaceNeed::AtomicDataError=>return self.fail(span,"B214","atomic 数据集元素只能通过显式原子操作读取"),
            ReadPlaceNeed::IndexedAtomicError=>return self.fail(span,"B214","atomic 数组元素只能通过显式原子操作读取"),
            ReadPlaceNeed::ReferenceMemory=>{memory=unsafe {self.world.call(self.reference_memory(p,span)).await}?;facts.memory=u32::from(memory.is_some());},
            ReadPlaceNeed::Address=>{let(_,borrow)=memory.as_ref().unwrap();self.check_view_requirement(view::Requirement::Address {borrow:borrow.clone(),layout:address::Layout::of(p.ty()),written:None,writable:false,initialized:true,external_atomic:false,span})?;},
            ReadPlaceNeed::RememberRead=>content_read=Some((self.view_model.uses.len(),memory.as_ref().unwrap().1.clone())),
            ReadPlaceNeed::Memory=>{let(target,borrow)=memory.take().unwrap();self.check_view_requirement(view::Requirement::Memory {target,borrow,access:Some(Access::Read),written:None,snapshots:None,span,address_fields:Arc::from([])})?;},
            ReadPlaceNeed::Initialize=>{unsafe {self.world.call(self.require_initialized(p,span)).await}?;},
            ReadPlaceNeed::Zero=>zero=Some(self.constant(Scalar::U32,0).regs[0]),
            ReadPlaceNeed::LoadReference=>{let Place::Reference {ty,address,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let(source,word)=address.source_at(words[i],zero.unwrap());let dst=self.reg(ty.components[i].0);self.emit(InstKind::LoadIndexed {dst,source,offset:zero.unwrap(),word});regs.push(dst);},
            ReadPlaceNeed::LoadView=>{let Place::ViewElement {ty,address,index,stride,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::ViewLoad {dst,address:*address,index:*index,stride:*stride,word:words[i]});regs.push(dst);},
            ReadPlaceNeed::LoadTile=>{let Place::TileElement {ty,tile,index,words}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::TileLoad {dst,tile:*tile,index:*index,word:words[i]});regs.push(dst);},
            ReadPlaceNeed::LoadLocal=>{let(Place::Local(ty,slots,_)|Place::ReadOnlyLocal(ty,slots,..))=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::LoadLocal(dst,slots[i]));regs.push(dst);},
            ReadPlaceNeed::LoadData=>{let Place::Element {ty,binding,index,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::Load {dst,binding:*binding,index:*index,word:words[i]});regs.push(dst);},
            ReadPlaceNeed::LoadIndexedLocal=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let dst=self.reg(p.ty().components[i].0);
                let (storage,word)=self.indexed_local_word(base,words[i]);
                self.emit(InstKind::LoadLocalIndexed {dst,base:storage.start,len:storage.len(),index,word});
                regs.push(dst);
            },
            ReadPlaceNeed::LoadIndexed=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let scalar=p.ty().components[i].0;
                let dst=self.reg(scalar);
                let (source,offset,word)=self.array_memory(base,index,words[i],scalar,false,span)?;
                self.emit(InstKind::LoadIndexed {dst,source,offset,word});
                regs.push(dst);
            },
            ReadPlaceNeed::Proof=>{let(actual,is_uniform,known)=unsafe {self.world.call(self.read_owned_proof(p,&regs,&reads)).await}?;proof=Some(actual);uniform=is_uniform;facts.known=u32::from(known);},
            ReadPlaceNeed::Snapshot=>{let(memory,borrow)=content_read.take().unwrap();let captured:Arc<[view_contracts::ValueSnapshot]>=self.capture_address_values(memory,address::Capture::Read).into();if let view::Requirement::Memory {snapshots,..}=&mut self.view_model.uses[memory].requirement{*snapshots=Some(captured.clone());}snapshots=Some((memory,borrow,captured));},
            ReadPlaceNeed::ShareBorrow=>{let(memory,borrow,captured)=snapshots.take().unwrap();shared=Some((memory,Arc::new(borrow),captured));},
            ReadPlaceNeed::BorrowFields=>{fields=p.ty().borrow_fields();facts.fields=fields.len()as u64;},
            ReadPlaceNeed::BorrowField=>facts.field_address=u32::from(fields[cursor.part as usize].1.is_address()),
            ReadPlaceNeed::SetBorrow=>{let word=fields[cursor.part as usize].0;let component=p.ty().components.iter().position(|(_,at)|*at==word).unwrap();let(memory,borrow,captured)=shared.as_ref().unwrap();proof.as_mut().unwrap().set_view_borrow(component,view::Borrow {reads:view::Edges::from([view_contracts::ContentRead::Value {memory:*memory,word,borrow:borrow.clone(),snapshots:captured.clone()}]),..view::Borrow::default()});},
            ReadPlaceNeed::ExternalProof=>proof=Some(proof.take().unwrap().with_external_borrows(p.ty())),
            ReadPlaceNeed::DatasetEffect=>reads=self.dataset_effect(p,Access::Read,false,span)?,
            ReadPlaceNeed::ApplicationRead=>{let Place::ApplicationElement {ty,handle,identity,index,stride,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};value=Some(self.read_application_place(ty,*handle,*identity,*index,*stride,words,span,element_read_origin.take())?);},
            ReadPlaceNeed::ApplicationProof=>{let(actual,is_uniform,_)=unsafe {self.world.call(self.read_owned_proof(p,&value.as_ref().unwrap().regs,&reads)).await}?;proof=Some(actual);uniform=is_uniform;},
            ReadPlaceNeed::TileInput=>{let Place::TileElement {tile,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};let TileOrigin::Input {binding,..}=&self.tiles[*tile].source else{unsafe {std::hint::unreachable_unchecked()}};self.reads.insert(*binding);self.cross_access.insert(*binding);},
            ReadPlaceNeed::DataAccess=>{let Place::Element {binding,..}=p else{unsafe {std::hint::unreachable_unchecked()}};self.data_access(p,Access::Read,None);self.reads.insert(*binding);},
            ReadPlaceNeed::DataCross=>{let Place::Element {binding,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};self.cross_access.insert(*binding);},
            ReadPlaceNeed::IndexedRead=>{let Place::Element {binding,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};self.reads.insert(*binding);},
            ReadPlaceNeed::IndexedAccess=>self.data_access(p,Access::Read,None),
            ReadPlaceNeed::FinishApplication=>{let mut value=value.take().unwrap();let proof=proof.take().unwrap();value.constant=proof.known_value(p.ty());value.proof=proof;value.uniform=uniform;return Ok(value);},
            ReadPlaceNeed::Finish=>{let proof=proof.take().unwrap();let constant=if step.flags&1!=0{proof.known_value(p.ty())}else{None};return Ok(Value {proof,literal:false,ty:p.ty().clone(),regs,uniform:step.flags&2!=0&&uniform,constant});},
        }}
    }
    async fn write_place(&mut self,p:&Place,value:Value,span:Span,local_origin:Option<Arc<GeneratedOrigin>>)->Result<()> {
        let mut cursor=unsafe {lexical_start()};let mut facts=WritePlaceFacts {views:0,persistent:0,kind:0,access:0,writable:0,memory:0,pending:0,resolved:0,field_address:0,unique:0,iterator:0,loops_empty:0,indexed_base:0,words:0,values:0,fields:0};
        let mut value=Some(value);let mut written=None;let mut memory=None;let mut snapshots=None;let mut fields=Vec::new();let mut address_fields=Vec::new();let mut unique=BTreeSet::new();let mut proof=None;let mut zero=None;
        loop {let step=unsafe {write_place_step(cursor,WritePlaceFacts {..facts})};cursor=step.cursor;match step.need {
            WritePlaceNeed::Access=>{unsafe {self.world.call(self.require_place_access(p,Access::Write,span)).await}?;},
            WritePlaceNeed::ViewType=>{facts.views=u32::from(p.ty().contains_views());facts.persistent=u32::from(matches!(p.storage(),Place::Element {..}|Place::ApplicationElement {..}));},
            WritePlaceNeed::ViewPayloadError=>return self.fail(span,"B185","持久dataset的view载荷不可写或独占借出；数值字段按原权限修改"),
            WritePlaceNeed::Owned=>self.require_owned_writable(p,span)?,
            WritePlaceNeed::ViewAvailable=>self.require_view_available(value.as_ref().unwrap(),&[],span)?,
            WritePlaceNeed::Same=>self.require_same(p.ty(),&value.as_ref().unwrap().ty,span)?,
            WritePlaceNeed::Kind=>{
                let storage=self.storage_access(p.storage());
                let indexed=matches!(p,Place::Indexed {..});
                let value=value.as_ref().unwrap();
                facts.kind=if indexed {2} else {storage.kind};
                facts.indexed_base=storage.kind;
                facts.access=storage.access as u32;
                facts.writable=u32::from(storage.writable);
                facts.words=p.storage_components().len() as u64;
                facts.values=value.regs.len() as u64;
                if indexed {facts.values=facts.values.min(value.ty.components.len() as u64);}
            },
            WritePlaceNeed::NumericProof=>written=Some(self.path_proof(p.ty(),bounds::Proof::capture(value.as_ref().unwrap())).numeric_facts()),
            WritePlaceNeed::ReferenceMemory=>{memory=unsafe {self.world.call(self.reference_memory(p,span)).await}?;facts.memory=u32::from(memory.is_some());},
            WritePlaceNeed::Pending=>facts.pending=u32::from(memory.as_ref().unwrap().1.pending()),
            WritePlaceNeed::Resolved=>facts.resolved=u32::from(self.resolved_address_write(&memory.as_ref().unwrap().1)),
            WritePlaceNeed::Snapshot=>snapshots=Some(self.capture_address_values(self.view_model.uses.len(),address::Capture::Write).into()),
            WritePlaceNeed::AddressWrite => {
                let (_, borrow) = memory.as_ref().unwrap();
                let writes = [(borrow.clone(), Access::Write, written.clone())];
                unsafe { self.world.call(self.write_address_values(borrow, &writes, &BTreeMap::new())).await }?;
            },
            WritePlaceNeed::BorrowFields=>{fields=p.ty().borrow_fields();facts.fields=fields.len()as u64;},
            WritePlaceNeed::BorrowField=>facts.field_address=u32::from(fields[cursor.part as usize].1.is_address()),
            WritePlaceNeed::AddField=>{let word=fields[cursor.part as usize].0;address_fields.push((word,p.ty().components.iter().position(|(_,at)|*at==word).unwrap()));},
            WritePlaceNeed::Memory=>{let(target,borrow)=memory.take().unwrap();self.check_view_requirement(view::Requirement::Memory {target,borrow,access:Some(Access::Write),written:Some(bounds::Proof::capture(value.as_ref().unwrap())),snapshots:snapshots.take(),span,address_fields:std::mem::take(&mut address_fields).into()})?;},
            WritePlaceNeed::AtomicError=>return self.fail(span,"B214","原子借用只能通过显式原子操作修改"),
            WritePlaceNeed::AtomicTileError=>return self.fail(span,"B214","atomic tile 元素只能通过显式原子操作修改"),
            WritePlaceNeed::AtomicDataError=>return self.fail(span,"B214","atomic 数据集元素只能通过显式原子操作修改"),
            WritePlaceNeed::IndexedAtomicError=>return self.fail(span,"B214","atomic 数组元素只能通过显式原子操作修改"),
            WritePlaceNeed::ReadOnlyError=>return self.fail(span,"B144","按值参数或不可变局部值不可写"),
            WritePlaceNeed::ViewError=>return self.fail(span,"B185","view 的元素不可写"),
            WritePlaceNeed::TileError=>return self.fail(span,"B202","tile 值不可写；只修改当前独占的全局元素"),
            WritePlaceNeed::WriteError=>{let Place::Element {binding,..}=p else{unsafe {std::hint::unreachable_unchecked()}};return self.fail(span,"B144",format!("没有 {} 当前元素的独占修改权",self.program.buffers[*binding].name));},
            WritePlaceNeed::Unique=>facts.unique=u32::from(unique.insert(p.storage_components().at(cursor.part as usize))),
            WritePlaceNeed::DuplicateError=>return self.fail(span,"B143","赋值位置包含重复分量"),
            WritePlaceNeed::Writable=>{unsafe {self.world.call(self.writable_storage(p,span,written.take())).await}?;},
            WritePlaceNeed::IndexedWritable=>{unsafe {self.world.call(self.writable_storage(p,span,Some(bounds::Proof::default()))).await}?;},
            WritePlaceNeed::AssignProof=>{unsafe {self.world.call(self.assign_owned_proof(p,bounds::Proof::capture(value.as_ref().unwrap()),false)).await}?;},
            WritePlaceNeed::Initialize=>self.initialize(p),
            WritePlaceNeed::Zero=>zero=Some(self.constant(Scalar::U32,0).regs[0]),
            WritePlaceNeed::DatasetEffect=>{self.dataset_effect(p,Access::Write,false,span)?;},
            WritePlaceNeed::CaptureProof=>{proof=Some(bounds::Proof::capture(value.as_ref().unwrap()));facts.iterator=u32::from(self.iterators.last().is_some_and(Option::is_some));},
            WritePlaceNeed::Alias=>self.path=bounds::Clause::both(&self.path,&proof.as_ref().unwrap().output_aliases(&value.as_ref().unwrap().regs,&self.registers,&bounds::OutputBindings::new())),
            WritePlaceNeed::ApplicationWrite=>{let Place::ApplicationElement {handle,identity,index,stride,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};self.write_application_place(*handle,*identity,*index,*stride,words,value.take().unwrap(),span,None)?;},
            WritePlaceNeed::AssignApplicationProof=>{unsafe {self.world.call(self.assign_owned_proof(p,proof.take().unwrap(),false)).await}?;facts.loops_empty=u32::from(self.loop_contexts.is_empty());},
            WritePlaceNeed::CompleteWrites=>{let Place::ApplicationElement {sources,..}=p else{unsafe {std::hint::unreachable_unchecked()}};unsafe {self.world.call(self.complete_application_writes(|_,data|sources.contains(&data.root.identity()),span)).await}?;},
            WritePlaceNeed::DataAccess=>{let Place::Element {binding,..}=p else{unsafe {std::hint::unreachable_unchecked()}};self.data_access(p,Access::Write,None);self.writes.insert(*binding);},
            WritePlaceNeed::IndexedAccess=>self.data_access(p,Access::Write,None),
            WritePlaceNeed::IndexedWrite=>{let Place::Element {binding,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};self.writes.insert(*binding);},
            WritePlaceNeed::StoreReference=>{let Place::Reference {address,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let(source,word)=address.source_at(words[i],zero.unwrap());self.emit(InstKind::StoreIndexed {source,offset:zero.unwrap(),word,value:value.as_ref().unwrap().regs[i]});},
            WritePlaceNeed::StoreLocal=>{let Place::Local(_,slots,_)=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let kind=InstKind::StoreLocal(slots[i],value.as_ref().unwrap().regs[i]);if let Some(origin)=&local_origin{self.code.push(Inst::generated(kind,origin.clone()));}else{self.emit(kind);}},
            WritePlaceNeed::StoreData=>{let Place::Element {binding,index,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;self.emit(InstKind::Store {binding:*binding,index:*index,word:words[i],value:value.as_ref().unwrap().regs[i]});},
            WritePlaceNeed::StoreIndexedLocal=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let (storage,word)=self.indexed_local_word(base,words[i]);
                self.emit(InstKind::StoreLocalIndexed {base:storage.start,len:storage.len(),index,word,value:value.as_ref().unwrap().regs[i]});
            },
            WritePlaceNeed::StoreIndexed=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let value=value.as_ref().unwrap();
                let (source,offset,word)=self.array_memory(base,index,words[i],value.ty.components[i].0,true,span)?;
                self.emit(InstKind::StoreIndexed {source,offset,word,value:value.regs[i]});
            },
            WritePlaceNeed::Complete=>return Ok(()),
        }}
    }
    async fn expr(&mut self, e: &Expr) -> Result<Option<Value>> {
        let world = self.world;
        let mut value = unsafe { world.call(self.at_source(e.span(), SourceSyntax::Expression,
            async |b| unsafe { world.call(b.expr_syntax(e)) .await })) .await }?;
        if let Some(value) = &mut value { self.bound_value(value); }
        Ok(value)
    }
    async fn expr_syntax(&mut self, e: &Expr) -> Result<Option<Value>> {
        let world=self.world;let source=e.source_view();self.view_uses.before(e.span());
        let mut cursor=SourceValueCursor {phase:0};let mut present=0;
        let mut first:Option<Box<Value>>=None;let mut second=None;let mut ty=None;let mut returned=None;
        loop {let step=unsafe {source_value_step(cursor,e.signature_node(),present)};cursor=step.cursor;match step.need {
            SourceValueNeed::BadFunction=>return self.fail(e.span(),"B236","静态函数引用只能作为集合算法参数或 bind 的首参数，不能作为普通值"),
            SourceValueNeed::BadCooperate=>return self.fail(e.span(),"B208","cooperate 调用只能作为协作根块的局部声明"),
            SourceValueNeed::StaticU32=>return self.constant_expression(Scalar::U32,Bits::from(step.bits)),
            SourceValueNeed::Bool=>return self.constant_expression(Scalar::Bool,Bits::from(step.bits)),
            SourceValueNeed::Number=>return self.number_expression(source.text(step.spelling),e.span()),
            SourceValueNeed::Name=>return unsafe {world.call(self.name_expr(source.text(step.spelling),e.span())).await}.map(Some),
            SourceValueNeed::Specialized=>return unsafe {world.call(source_call::specialized(self,e)).await},
            SourceValueNeed::Member=>{let base=e.child(step.first);returned=unsafe {world.call(self.member_returned(e,&base,source.text(step.spelling),None)).await}?;},
            SourceValueNeed::Index=>{let base=e.child(step.first);let index=e.child(step.second);return unsafe {world.call(self.index_expr(&base,&index,e)).await};},
            SourceValueNeed::Select=>{let condition=e.child(step.first);let yes=e.child(step.second);let no=e.child(step.third);return unsafe {world.call(self.selection(&condition,&yes,&no,e.span())).await};},
            SourceValueNeed::Target=>{let call=e.child(step.first);returned=unsafe {world.call(self.target_call(step.target,&call,e.span())).await}?;},
            SourceValueNeed::ConstructType=>{let name=e.child(step.first);ty=Some(unsafe {world.call(self.scope.bindings().type_name(world,&name,(self.scope.source(),self.scope.module(),self.scope.imports()),e.span())).await}?);},
            SourceValueNeed::Construct=>{let args=e.list(step.arguments);return unsafe {world.call(self.record_expression(ty.as_ref().unwrap(),&args,e.span())).await};},
            SourceValueNeed::Returned=>returned=unsafe {world.call(self.evaluate_returned(e,None)).await}?,
            SourceValueNeed::FinishReturned=>return self.returned_expression(returned.take(),e.span(),false),
            SourceValueNeed::Negative=>return self.negative_number(source.text(step.spelling),e.span()).map(Some),
            SourceValueNeed::Operand|SourceValueNeed::Left=>{let operand=e.child(step.first);first=unsafe {world.call(self.expr(&operand)).await}?.map(Box::new);present=u32::from(first.is_some());},
            SourceValueNeed::Unary=>return self.unary_value(source.text(step.spelling),*first.take().unwrap(),e.span()).map(Some),
            SourceValueNeed::Right=>{let operand=e.child(step.second);second=unsafe {world.call(self.expr(&operand)).await}?;present=u32::from(second.is_some());},
            SourceValueNeed::Binary=>return self.binary(source.text(step.spelling),*first.take().unwrap(),second.take().unwrap(),e.span(),None).map(Some),
            SourceValueNeed::Condition=>{let condition:Expr=e.child(step.first);first=unsafe {world.call(self.temporary_scope(condition.span(),async |builder|Ok((unsafe {builder.world.call(builder.expr(&condition)).await}?,view::Borrow::default())))).await}?.map(Box::new);present=u32::from(first.is_some());},
            SourceValueNeed::RequireCondition=>{let condition=e.child::<crate::syntax::wire::ExprNode>(step.first);self.require_bool(first.as_ref().unwrap(),condition.span())?;},
            SourceValueNeed::ShortCircuit=>{let right:Expr=e.child(step.second);return unsafe {world.call(self.short_circuit_value(source.text(step.spelling),*first.take().unwrap(),right.span(),
                async |builder|unsafe {builder.world.call(builder.evaluate_returned(&right,None)).await},
                async |builder,names|unsafe {builder.world.call(expression_assignments(builder,&right,names)).await},e.span())).await};},
            SourceValueNeed::Empty=>return Ok(None),
        }}
    }
    #[inline(never)]
    fn constant_expression(&mut self, scalar: Scalar, bits: Bits) -> Result<Option<Value>> {
        Ok(Some(self.constant(scalar, bits)))
    }
    #[inline(never)]
    fn returned_expression(&mut self, mut result: Option<returns::Returned>, span: Span, boolean: bool) -> Result<Option<Value>> {
        let mut cursor=SourceValueCursor {phase:0};let mut ordinary=None;let mut value=None;
        loop {let step=unsafe {returned_value_step(cursor,u32::from(self.flow.continues()),u32::from(boolean))};cursor=step.cursor;match step.need {
            ReturnedValueNeed::Empty=>return Ok(None),
            ReturnedValueNeed::Ordinary=>ordinary=Some(self.ordinary_return(result.take(),span)?),
            ReturnedValueNeed::Value=>value=Some(self.value_result(ordinary.take().unwrap(),span)?),
            ReturnedValueNeed::Bool=>self.require_bool(value.as_ref().unwrap(),span)?,
            ReturnedValueNeed::Complete=>return Ok(value.take()),
        }}
    }
    async fn function_from_address(&mut self,explicit:&[GenericArgument],count:usize,span:Span,argument_span:Span,
        argument:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>>{
        let mut cursor=FunctionFromAddressCursor{phase:0};let mut facts=FunctionFromAddressFacts{cpu:u32::from(self.program.target==Target::Cpu),explicit_type:u32::from(matches!(explicit,[GenericArgument::Type(_)])),count:count as u64,function:0,present:0};
        let mut argument=Some(argument);let mut ty=None;let mut value=None;
        loop{let step=unsafe{function_from_address_step(cursor,FunctionFromAddressFacts{..facts})};cursor=step.cursor;match step.need{
            FunctionFromAddressNeed::BadTarget=>return self.fail(span,"B265","unsafe_function只解释本进程CPU函数地址"),
            FunctionFromAddressNeed::BadArguments=>return self.fail(span,"B153","unsafe_function<cfn<...>>需要明确签名和一个address实参"),
            FunctionFromAddressNeed::Type=>{let[GenericArgument::Type(signature)]=explicit else{unsafe{std::hint::unreachable_unchecked()}};let actual=unsafe{self.world.call(self.world.ty(signature,self.scope.source(),span,self.scope.module(),self.scope.imports())).await}?;facts.function=u32::from(actual.is_c_function());ty=Some(actual);},
            FunctionFromAddressNeed::BadSignature=>return self.fail(span,"B263","unsafe_function需要cfn原生C签名"),
            FunctionFromAddressNeed::Argument=>{value=argument.take().unwrap()(self).await?;facts.present=u32::from(value.is_some());},
            FunctionFromAddressNeed::Empty=>return Ok(None),
            FunctionFromAddressNeed::RequireAddress=>self.require_same(&Ty::builtin("address").unwrap(),&value.as_ref().unwrap().ty,argument_span)?,
            FunctionFromAddressNeed::Retype=>{let value=value.as_mut().unwrap();value.ty=ty.take().unwrap();value.proof.retain_view_borrows(&value.ty);value.literal=false;},
            FunctionFromAddressNeed::Complete=>return Ok(value.take()),
        }}
    }
    #[inline(never)]
    fn number_expression(&mut self, n: &str, span: Span) -> Result<Option<Value>> {
        let (t, b) = number(self.scope.source(), span, n)?;
        let scalar = t.components[0].0;
        let mut value = self.literal(scalar, b);
        value.literal = scalar.size() == 4;
        Ok(Some(value))
    }
    fn cast(&mut self,value:Value,target:Scalar)->Value { self.cast_value(value,target) }
    fn numeric_operands(&mut self, a: Value, b: Value, span: Span) -> Result<(Value, Value)> {
        let types = operators::numeric(&a.ty, a.literal, &b.ty, b.literal,
            self.scope.source(), span)?;
        let a = if types.cast_left { self.cast(a, types.scalar) } else { a };
        let b = if types.cast_right { self.cast(b, types.scalar) } else { b };
        Ok((a, b))
    }
    #[inline(never)]
    fn binary(&mut self, op: &str, a: Value, b: Value, span: Span, generated_origin: Option<Arc<GeneratedOrigin>>) -> Result<Value> {
        self.source_binary_value(op,a,b,span,generated_origin)
    }

    fn lower_numeric_binary(
        &mut self, op: &str, ty: Ty, a: &Value, b: &Value, scalar: Scalar,
        comparison: bool, operation: Option<BinaryOp>, literal: bool,
        divisors: Option<Vec<IntegerDivisor>>, generated_origin: Option<Arc<GeneratedOrigin>>,
    ) -> Value {
        self.numeric_binary_value(op,ty,a,b,scalar,comparison,operation,literal,divisors,generated_origin)
    }
    fn math(&mut self,name:&str,signature:operators::MathSignature,args:Vec<Value>,span:Span)->Result<Value> {
        self.math_value(name,signature,args,span)
    }
    fn lower_math(&mut self,operation:MathOp,args:Vec<Value>,scalar:Scalar,width:usize)->Value {
        self.floating_math_value(operation,args,scalar,width)
    }
    async fn builtin_call(&mut self, name: &str, args: &Expressions, span: Span, mut record:Option<Option<Ty>>) -> Result<Option<Value>> {
        let mut cursor=BuiltinCallCursor{phase:0,collective:collective::Form::Unknown,index:0};
        let mut facts=BuiltinCallFacts{present:0,record:match &record{None=>0,Some(None)=>1,Some(Some(_))=>2},in_function:u32::from(self.in_function),count:args.len()};
        let mut subgroup=None;
        loop{let step=unsafe{builtin_call_step(cursor,BuiltinCallFacts{..facts},name.as_ptr(),name.len())};cursor=step.cursor;match step.need{
            BuiltinCallNeed::CFunction=>return unsafe{self.world.call(self.c_function_value(args,span)).await}.map(Some),
            BuiltinCallNeed::ResultContext=>return self.fail(span,"B269","Ok／Err 需要 result<T,E> 上下文或两个显式类型实参"),
            BuiltinCallNeed::Transfer=>return unsafe{self.world.call(self.application_transfer(name,args,span)).await},
            BuiltinCallNeed::Println=>return unsafe{self.world.call(self.println(args,span)).await},
            BuiltinCallNeed::TextureSample=>return unsafe{self.world.call(self.texture_sample(args,span)).await},
            BuiltinCallNeed::Append=>return unsafe{self.world.call(self.append(args,span)).await},
            BuiltinCallNeed::TileCollective=>return self.fail(span,"B205","tile 集合运算只能作为 parallel 根块的局部变量声明"),
            BuiltinCallNeed::TilePublish=>return self.fail(span,"B203","tile_publish 只能作为 parallel 根块的 let 发布声明"),
            BuiltinCallNeed::TileInput=>return self.fail(span,"B198","tile_input 只能作为 parallel 开头的 let 输入声明，不能创建普通值或在控制流中构造"),
            BuiltinCallNeed::Subgroup=>{subgroup=unsafe{self.world.call(self.subgroup(name,args.len(),span,async |builder,index|unsafe{builder.world.call(builder.expr(&args.at(index))).await},|index|args.at(index).span())).await};facts.present=u32::from(subgroup.is_some());},
            BuiltinCallNeed::SubgroupResult=>return subgroup.take().unwrap(),
            BuiltinCallNeed::RayQueryAny|BuiltinCallNeed::RayQueryClosest=>return unsafe{self.world.call(self.ray_query_call(args,span,matches!(step.need,BuiltinCallNeed::RayQueryAny))).await},
            BuiltinCallNeed::UnsafeRead=>return unsafe{self.world.call(self.unsafe_read_call(args,span)).await},
            BuiltinCallNeed::Ordinal=>return self.ordinal_call(args,span),
            BuiltinCallNeed::IndexScope=>return self.fail(span,"B155","index() 只能在当前 program 的 parallel 域中使用"),
            BuiltinCallNeed::Index=>return Ok(Some(Value{
                proof:self.path_proof(&Ty::scalar(Scalar::U32),self.data_index_proof(self.domain)
                    .with_domains(Domains::from([IndexDomain::Data(self.domain)])).with_identity(ValueIdentity::Register(self.global_index))),
                literal:false,ty:Ty::scalar(Scalar::U32),regs:vec![self.global_index],uniform:false,constant:None,
            })),
            BuiltinCallNeed::Unsupported=>return self.fail(span,"B156",format!("{name} 的作用域／能力语义尚未实现，当前编译器明确拒绝")),
            BuiltinCallNeed::AtomicStore=>return self.fail(span,"B218","atomic_store 是语句，没有可绑定的返回值"),
            BuiltinCallNeed::Atomic=>return unsafe{self.world.call(self.atomic_operation(step.atomic,name,args,span)).await},
            BuiltinCallNeed::TileBarrier=>return self.fail(span,"B218","tile_barrier 是语句，没有可绑定的返回值"),
            BuiltinCallNeed::RecordValues=>return unsafe{self.world.call(self.record_values(record.take().unwrap().unwrap(),args.len(),span,
                async |builder,index,expected|unsafe{builder.world.call(builder.expr_expected(&args.at(index),expected)).await})).await},
            BuiltinCallNeed::RecordLookup=>facts.present=u32::from(!self.world.resolve(name,self.scope.module(),self.scope.imports(),false).is_missing()),
            BuiltinCallNeed::RecordExpression=>return unsafe{self.world.call(self.record_expression(&TypeName::named(name),args,span)).await},
            BuiltinCallNeed::AddressOf=>return unsafe{self.world.call(self.position_address(args,span)).await},
            BuiltinCallNeed::Values=>return unsafe{self.world.call(self.builtin_values(name,span,async |builder|{
                let mut cursor=step.cursor;let mut facts=BuiltinCallFacts{present:0,record:0,in_function:0,count:args.len()};
                let mut values=Vec::new();let mut value=None;
                loop{let step=unsafe{builtin_call_step(cursor,BuiltinCallFacts{..facts},name.as_ptr(),name.len())};cursor=step.cursor;match step.need{
                    BuiltinCallNeed::Argument=>{value=unsafe{builder.world.call(builder.expr(&args.at(step.cursor.index))).await}?;facts.present=u32::from(value.is_some());},
                    BuiltinCallNeed::ArgumentValue=>values.push(value.take().unwrap()),
                    BuiltinCallNeed::ArgumentsComplete=>return Ok(Some(values)),
                    BuiltinCallNeed::Empty=>return Ok(None),
                    _=>unsafe{std::hint::unreachable_unchecked()},
                }}
            })).await},
            _=>unsafe{std::hint::unreachable_unchecked()},
        }}
    }
    // The original value/IR owner consumes values from either actual input reader.
    // Argument evaluation stays lazy until this owner has selected a known operation.
    async fn builtin_values(&mut self,name:&str,span:Span,
        values:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Vec<Value>>>)->Result<Option<Value>>{
        let mut cursor=unsafe{builtin_value_start(name.as_ptr(),name.len()as u64)};let mut facts=BuiltinValueFacts{present:0,cpu:u32::from(self.program.target==Target::Cpu),count:0,function:0,low_known:0,high_known:0,low_uniform:0,high_uniform:0};
        let mut values=Some(values);let mut arguments=None;let mut value:Option<Value>=None;let mut ty=None;let mut bitcast=None;let mut math=None;let mut matrix=None;let mut geometry=None;let mut low=None;let mut high=None;let mut last=None;
        loop{let step=unsafe{builtin_value_step(cursor,BuiltinValueFacts{..facts},name.as_ptr(),name.len()as u64)};cursor=step.cursor;match step.need{
            BuiltinValueNeed::Type=>{ty=Ty::builtin(name);facts.present=u32::from(ty.is_some());},
            BuiltinValueNeed::Bitcast=>{let actual=operators::BitcastSignature::recognize(name);facts.present=u32::from(actual.is_present());bitcast=Some(actual);},
            BuiltinValueNeed::Math=>{let actual=operators::MathSignature::recognize(name);facts.present=u32::from(actual.is_present());math=Some(actual);},
            BuiltinValueNeed::Matrix=>{let actual=matrix::MatrixBuiltin::recognize(name);facts.present=u32::from(actual!=matrix::MatrixBuiltin::Unknown);matrix=Some(actual);},
            BuiltinValueNeed::Geometry=>{let actual=operators::GeometryBuiltin::recognize(name);facts.present=u32::from(actual!=operators::GeometryBuiltin::Unknown);geometry=Some(actual);},
            BuiltinValueNeed::Values=>{arguments=values.take().unwrap()(self).await?;facts.present=u32::from(arguments.is_some());facts.count=arguments.as_ref().map_or(0,|v|v.len()as u64);},
            BuiltinValueNeed::Empty=>return Ok(None),
            BuiltinValueNeed::Unknown=>return self.fail(span,"B158",format!("未知或未导出的函数或能力 {name}")),
            BuiltinValueNeed::Constructor=>return self.construct_value(ty.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeBitcast=>return self.bitcast_value(name,bitcast.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeMath=>return self.math(name,math.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeMatrix=>return self.matrix_intrinsic(matrix.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeGeometry=>return self.geometry_value(geometry.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::BadFunctionTarget=>return self.fail(span,"B265","function_address只取得本进程CPU函数地址"),
            BuiltinValueNeed::BadAddressTarget=>return self.fail(span,"B265","CPU本地地址只能在on cpu位置解释或取得位模式"),
            BuiltinValueNeed::BadFunctionCount=>return self.fail(span,"B153","function_address需要一个cfn实参"),
            BuiltinValueNeed::BadHandleCount=>return self.fail(span,"B153","unsafe_handle需要一个usize实参"),
            BuiltinValueNeed::BadAddressCount=>return self.fail(span,"B153",format!("{name}需要一个实参")),
            BuiltinValueNeed::BadClampCount=>return self.fail(span,"B153","clamp 需要三个参数"),
            BuiltinValueNeed::Pop=>value=arguments.as_mut().unwrap().pop(),
            BuiltinValueNeed::FunctionKind=>facts.function=u32::from(value.as_ref().unwrap().ty.is_c_function()),
            BuiltinValueNeed::BadFunctionKind=>return self.fail(span,"B263","function_address需要cfn原生C签名值"),
            BuiltinValueNeed::FunctionToAddress|BuiltinValueNeed::RawToAddress=>{let mut actual=value.take().unwrap();actual.ty=Ty::builtin("address").unwrap();actual.proof=actual.proof.with_external_borrows(&actual.ty);actual.literal=false;value=Some(actual);},
            BuiltinValueNeed::RequireU64=>self.require_same(&Ty::scalar(Scalar::U64),&value.as_ref().unwrap().ty,span)?,
            BuiltinValueNeed::RequireAddress=>self.require_same(&Ty::builtin("address").unwrap(),&value.as_ref().unwrap().ty,span)?,
            BuiltinValueNeed::HandleLow=>{let actual=self.cast(value.as_ref().unwrap().clone(),Scalar::U32);facts.low_known=u32::from(actual.constant.is_some());facts.low_uniform=u32::from(actual.uniform);low=Some(actual);},
            BuiltinValueNeed::HandleHigh=>{let shift=self.constant(Scalar::U64,32);let shifted=self.binary(">>",value.take().unwrap(),shift,span,None)?;let actual=self.cast(shifted,Scalar::U32);facts.high_known=u32::from(actual.constant.is_some());facts.high_uniform=u32::from(actual.uniform);high=Some(actual);},
            BuiltinValueNeed::HandlePackage=>{let low=low.take().unwrap();let high=high.take().unwrap();let constant=(step.flags&1!=0).then(||vec![low.constant.as_ref().unwrap()[0],high.constant.as_ref().unwrap()[0]]);value=Some(Value{ty:Ty::builtin("handle").unwrap(),regs:vec![low.regs[0],high.regs[0]],proof:bounds::Proof::default(),literal:false,uniform:step.flags&2!=0,constant});},
            BuiltinValueNeed::AddressToBits=>{let value=value.as_mut().unwrap();value.ty=Ty::scalar(Scalar::U64);value.proof.retain_view_borrows(&value.ty);value.literal=false;},
            BuiltinValueNeed::ClampMax=>{let mut source=arguments.take().unwrap().into_iter();let a=source.next().unwrap();let b=source.next().unwrap();last=source.next();value=Some(self.math("max",operators::MathSignature::recognize("max"),vec![a,b],span)?);},
            BuiltinValueNeed::ClampMin=>value=Some(self.math("min",operators::MathSignature::recognize("min"),vec![value.take().unwrap(),last.take().unwrap()],span)?),
            BuiltinValueNeed::Complete=>return Ok(value.take()),
        }}
    }
    fn negative_number(&mut self, literal: &str, span: Span) -> Result<Value> {
        let (ty, bits) = numeric_literal::number(self.scope.source(), span, literal, true)?;
        let scalar = ty.components[0].0;
        let mut value = self.constant_value(ty, vec![bits], None);
        value.literal = scalar.size() == 4;
        Ok(value)
    }
    fn unary_value(&mut self,name:&str,value:Value,span:Span)->Result<Value> {
        self.lower_unary_value(name,value,span)
    }
    async fn short_circuit_value(
        &mut self, op: &str, condition: Value, right_span: Span,
        right: impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<returns::Returned>>,
        modified: impl std::ops::AsyncFnOnce(&Self, &mut BTreeSet<String>) -> Result<()>, span: Span,
    ) -> Result<Option<Value>> {
        let plan=unsafe {short_circuit_plan(SourceOperation {data:op.as_ptr(),length:op.len()as u64})};
        let skip=async |builder:&mut Self|Ok(Some(returns::Returned::Value(Box::new(builder.constant(Scalar::Bool,Bits::from(plan.skipped))))));
        let result=match plan.order {
            ShortCircuitOrder::RightYes=>unsafe {self.world.call(self.selection_after_condition(condition,(right_span,right),(span,skip),modified,span)).await}?,
            ShortCircuitOrder::RightNo=>unsafe {self.world.call(self.selection_after_condition(condition,(span,skip),(right_span,right),async |_,_|Ok(()),span)).await}?,
        };
        self.returned_expression(result,span,true)
    }
    fn member_position(&mut self,p:Place,field:&str,span:Span)->Result<Option<Place>> {
        match unsafe {member_position(u32::from(p.ty().view.is_some()))} {
            MemberPositionNeed::BadView=>self.fail(span,"B185","view 元数据不可修改或按分量访问"),
            MemberPositionNeed::Project=>{let(sub,components)=member_type(p.ty(),field,self.scope.source(),span)?;Ok(Some(p.project(sub,&components)))},
        }
    }
    async fn index_place(&mut self,base:&Expr,index:&Expr)->Result<Option<Place>> {
        let mut cursor=SourceValueCursor {phase:0};let mut facts=IndexPositionFacts {present:0,bounded:0,current:0,same_domain:0,same_shape:0,access:0,whole:0,appending:0};
        let mut data=None;let mut tile=None;let mut view=None;let mut value=None;
        loop {let step=unsafe {index_position_step(cursor,base.signature_node(),IndexPositionFacts {..facts})};cursor=step.cursor;match step.need {
            IndexPositionNeed::Application=>{data=unsafe {self.world.call(self.application_reference(base)).await}?;facts.present=u32::from(data.is_some());},
            IndexPositionNeed::ApplicationIndex=>return unsafe {self.world.call(self.application_index(data.take().unwrap(),index)).await},
            IndexPositionNeed::TileBinding=>{tile=match self.env.get(base.source_view().text(step.name)){Some(Binding::Tile(tile))=>Some(tile.clone()),_=>None};facts.present=u32::from(tile.is_some());},
            IndexPositionNeed::TileIndex=>return unsafe {self.world.call(self.tile_place(tile.take().unwrap(),index)).await},
            IndexPositionNeed::Dataset=>{view=self.dataset_reference(base)?;facts.present=u32::from(view.is_some());if let Some(view)=&view{facts.access=view.access as u32;facts.whole=u32::from(view.whole);}},
            IndexPositionNeed::View=>return unsafe {self.world.call(self.view_place(base,index)).await},
            IndexPositionNeed::Index=>{value=unsafe {self.world.call(self.expr(index)).await}?;facts.present=u32::from(value.is_some());},
            IndexPositionNeed::Type=>self.require_same(&Ty::scalar(Scalar::U32),&value.as_ref().unwrap().ty,index.span())?,
            IndexPositionNeed::Bounds=>{let view=view.as_ref().unwrap();let value=value.as_ref().unwrap();facts.current=u32::from(value.regs[0]==self.global_index);facts.same_domain=u32::from(view.binding==self.domain);facts.same_shape=u32::from(self.program.same_length(view.binding,self.domain));facts.bounded=u32::from(self.index_in(value,IndexDomain::Data(view.binding),self.program.buffers[view.binding].count.unwrap_or(0),None));},
            IndexPositionNeed::BadBounds=>return self.fail(index.span(),"B137","索引有效性无法静态证明；使用有界游标、同域 index()、有效长度条件或形状约束"),
            IndexPositionNeed::Append=>{let mut entries=self.appends.iter();facts.appending=unsafe {position_append(view.as_ref().unwrap().binding as u64,&mut entries,next_position_append)};},
            IndexPositionNeed::BadAppend=>return self.fail(index.span(),"B221","append 的共享输出／计数不能在同一阶段借为普通独占元素"),
            IndexPositionNeed::Domain=>{self.element_domains.insert(view.as_ref().unwrap().binding);},
            IndexPositionNeed::Element=>return Ok(Some(self.dataset_element(view.as_ref().unwrap(),value.as_ref().unwrap().regs[0],step.writable!=0))),
            IndexPositionNeed::Empty=>return Ok(None),
        }}
    }
    fn name_place(&mut self,name:&str,span:Span)->Result<Place> {
        let kind=named_binding_kind(self.env.get(name));
        let mut cursor=SourceValueCursor {phase:0};let mut facts=NamePositionFacts {kind,present:0,arrays:0};let mut place=None;
        loop {let step=unsafe {name_position_step(cursor,NamePositionFacts {..facts})};cursor=step.cursor;match step.need {
            NamePositionNeed::Atomic=>{let Some(Binding::AtomicBorrow(place))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(place.clone());},
            NamePositionNeed::Owned=>{let Some(Binding::Owned(owner))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(owner.place.clone());},
            NamePositionNeed::ViewElement=>{let Some(Binding::ViewElement {element,..})=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(element.place.clone());},
            NamePositionNeed::InspectOwned=>{let Some(Binding::OwnedValue(owner))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};place=owner.place();facts.present=u32::from(place.is_some());},
            NamePositionNeed::ExistingOwned=>return Ok(place.take().unwrap()),
            NamePositionNeed::MaterializeOwned=>{let(key,Binding::OwnedValue(owner))=self.env.remove_entry(name).unwrap()else{unsafe {std::hint::unreachable_unchecked()}};let owner=self.owned_value_binding(owner,true);let place=owner.place().unwrap();self.env.insert(key,Binding::OwnedValue(owner));return Ok(place);},
            NamePositionNeed::ArrayType=>{let Some(Binding::Value(value))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};facts.arrays=u32::from(value.ty.contains_arrays());},
            NamePositionNeed::MaterializeArray=>{let(key,Binding::Value(value))=self.env.remove_entry(name).unwrap()else{unsafe {std::hint::unreachable_unchecked()}};let mut owner=self.materialize_array(value,None);owner.place=owner.place.read_only(LocalRead::Value);let place=owner.place.clone();self.env.insert(key,Binding::Owned(owner));return Ok(place);},
            NamePositionNeed::Bad=>return self.fail(span,"B134",format!("{name} 不是可赋值的元素或局部变量")),
        }}
    }
    fn advance_iterator(&mut self, slot: usize) -> Result<Value> {
        let source=self.loop_cursor().unwrap();
        let one=self.constant(Scalar::U32,1);
        let mut value=self.binary("+",source,one,self.scope.span(),None)?;
        let (_, _, limit) = self.iterators.last().unwrap().as_ref().unwrap();
        value.proof.mark_domain(0, IndexDomain::Upper(limit.identity(), 0));
        self.emit(InstKind::StoreLocal(slot,value.regs[0]));
        Ok(value)
    }
    async fn ray_query_call(&mut self,args:&Expressions,span:Span,any:bool)->Result<Option<Value>>{
        let mut cursor=SourceValueCursor{phase:0};let mut facts=RayQueryFacts{count:args.len()as u64,any:u32::from(any),present:0};
        let mut first=None;let mut scene=None;let mut origin=None;let mut minimum=None;let mut direction=None;let mut maximum=None;let mut cull=None;let mut cull_back_faces=None;let mut ty=None;let mut regs:Option<Vec<Reg>>=None;let mut result=None;
        loop{let step=unsafe{ray_query_step(cursor,RayQueryFacts{..facts})};cursor=step.cursor;match step.need{
            RayQueryNeed::BadArguments=>return self.fail(span,"B183","光线查询需要 acceleration、origin、minimum、direction、maximum，以及可选的 bool cull_back_faces"),
            RayQueryNeed::Name=>{let argument=args.at(0);facts.present=u32::from(matches!(argument.kind(),ExprKind::Name(_)));first=Some(argument);},
            RayQueryNeed::MissingName=>return self.fail(span,"B183","光线查询需要命名 acceleration 资源"),
            RayQueryNeed::Binding=>{let argument=first.take().unwrap();let ExprKind::Name(name)=argument.kind()else{unsafe{std::hint::unreachable_unchecked()}};scene=match self.env.get(name){Some(Binding::Acceleration(scene))=>Some(*scene),_=>None};facts.present=u32::from(scene.is_some());},
            RayQueryNeed::BadSource=>return self.fail(span,"B183","光线查询需要 read acceleration 资源"),
            RayQueryNeed::Origin=>{origin=unsafe{self.world.call(self.expr(&args.at(1))).await}?;facts.present=u32::from(origin.is_some());},
            RayQueryNeed::Minimum=>{minimum=unsafe{self.world.call(self.expr(&args.at(2))).await}?;facts.present=u32::from(minimum.is_some());},
            RayQueryNeed::Direction=>{direction=unsafe{self.world.call(self.expr(&args.at(3))).await}?;facts.present=u32::from(direction.is_some());},
            RayQueryNeed::Maximum=>{maximum=unsafe{self.world.call(self.expr(&args.at(4))).await}?;facts.present=u32::from(maximum.is_some());},
            RayQueryNeed::Empty=>return Ok(None),
            RayQueryNeed::OriginType=>self.require_same(&Ty::vector(Scalar::F32,3),&origin.as_ref().unwrap().ty,args.at(1).span())?,
            RayQueryNeed::MinimumType=>self.require_same(&Ty::scalar(Scalar::F32),&minimum.as_ref().unwrap().ty,args.at(2).span())?,
            RayQueryNeed::DirectionType=>self.require_same(&origin.as_ref().unwrap().ty,&direction.as_ref().unwrap().ty,args.at(3).span())?,
            RayQueryNeed::MaximumType=>self.require_same(&minimum.as_ref().unwrap().ty,&maximum.as_ref().unwrap().ty,args.at(4).span())?,
            RayQueryNeed::Cull=>{cull=unsafe{self.world.call(self.expr(&args.at(5))).await}?;facts.present=u32::from(cull.is_some());},
            RayQueryNeed::CullType=>{let value=cull.take().unwrap();self.require_same(&Ty::scalar(Scalar::Bool),&value.ty,args.at(5).span())?;cull_back_faces=Some(value.regs[0]);},
            RayQueryNeed::AnyType=>ty=Some(Ty::scalar(Scalar::Bool)),
            RayQueryNeed::ClosestType=>ty=Some(Ty::builtin("RayHit").unwrap()),
            RayQueryNeed::Registers=>regs=Some(ty.as_ref().unwrap().components.iter().map(|(scalar,_)|self.reg(*scalar)).collect()),
            RayQueryNeed::AnyResult=>result=Some(RayResult::Any(regs.as_ref().unwrap()[0])),
            RayQueryNeed::ClosestResult=>result=Some(RayResult::Closest(regs.as_ref().unwrap().as_slice().try_into().unwrap())),
            RayQueryNeed::Emit=>self.emit(InstKind::RayQuery{scene:scene.unwrap(),origin:origin.as_ref().unwrap().regs.as_slice().try_into().unwrap(),direction:direction.as_ref().unwrap().regs.as_slice().try_into().unwrap(),minimum:minimum.as_ref().unwrap().regs[0],maximum:maximum.as_ref().unwrap().regs[0],cull_back_faces,result:result.take().unwrap()}),
            RayQueryNeed::Value=>return Ok(Some(Value{proof:bounds::Proof::default(),literal:false,ty:ty.take().unwrap(),regs:regs.take().unwrap(),uniform:false,constant:None})),
        }}
    }
    async fn unsafe_read_call(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
        let storage=args.source_view().storage();let arguments=args.source_slice();let mut cursor=SourceValueCursor {phase:0};
        let mut facts=UnsafeReadFacts {present:0,access:0};let mut data=None;let mut dataset=None;let mut value=None;let mut index=None;
        loop {let step=unsafe {unsafe_read_step(cursor,storage,arguments,UnsafeReadFacts {..facts})};cursor=step.cursor;match step.need {
            UnsafeReadNeed::BadArguments=>return self.fail(span,"B181","unsafe_read 需要 read 数据集与 u32 索引；调用者负责外部索引有效性"),
            UnsafeReadNeed::Application=>{data=unsafe {self.world.call(self.application_reference(&args.at(0))).await}?;facts.present=u32::from(data.is_some());},
            UnsafeReadNeed::ApplicationCpu=>self.application_cpu(data.as_ref().unwrap(),span)?,
            UnsafeReadNeed::Dataset=>{dataset=self.dataset_reference(&args.at(0))?;facts.present=u32::from(dataset.is_some());facts.access=dataset.as_ref().map_or(0,|view|view.access as u32);},
            UnsafeReadNeed::BadAccess=>return self.fail(span,"B181","unsafe_read 需要 read 或本阶段共享只读的 inout 数据集"),
            UnsafeReadNeed::Value=>{value=unsafe {self.world.call(self.expr(&args.at(0))).await}?;facts.present=u32::from(value.is_some());},
            UnsafeReadNeed::Index=>{index=unsafe {self.world.call(self.expr(&args.at(1))).await}?;facts.present=u32::from(index.is_some());},
            UnsafeReadNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&index.as_ref().unwrap().ty,args.at(1).span())?,
            UnsafeReadNeed::ApplicationRead=>{let index=index.as_ref().unwrap();return unsafe {self.world.call(self.read_place(&data.as_ref().unwrap().element(index,(index.minimum(),index.maximum())),span,None)).await}.map(Some);},
            UnsafeReadNeed::DatasetRead=>return unsafe {self.world.call(self.read_place(&self.dataset_element(dataset.as_ref().unwrap(),index.as_ref().unwrap().regs[0],false),span,None)).await}.map(Some),
            UnsafeReadNeed::ViewRead=>return unsafe {self.world.call(self.unsafe_read_view(value.take().unwrap(),span,args.at(1).span(),async |builder|unsafe {builder.world.call(builder.expr(&args.at(1))).await})).await},
            UnsafeReadNeed::Empty=>return Ok(None),
        }}
    }
    async fn unsafe_read_view(&mut self,view:Value,span:Span,index_span:Span,
        read_index:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>> {
        let mut cursor=SourceValueCursor {phase:0};let mut facts=UnsafeViewFacts {view:u32::from(view.ty.view.is_some()),present:0};
        let mut read_index=Some(read_index);let mut held=None;let mut evaluated=None;let mut index=None;
        loop {let step=unsafe {unsafe_view_step(cursor,UnsafeViewFacts {..facts})};cursor=step.cursor;match step.need {
            UnsafeViewNeed::BadView=>return self.fail(span,"B181","unsafe_read 需要 read dataset 或不可变 view"),
            UnsafeViewNeed::Hold=>held=Some(self.hold_binding(Binding::Value(view.clone()))),
            UnsafeViewNeed::Index=>evaluated=Some(read_index.take().unwrap()(self).await),
            UnsafeViewNeed::Release=>{self.env.remove(held.as_ref().unwrap());},
            UnsafeViewNeed::Result=>{index=evaluated.take().unwrap()?;facts.present=u32::from(index.is_some());},
            UnsafeViewNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&index.as_ref().unwrap().ty,index_span)?,
            UnsafeViewNeed::Read=>return unsafe {self.world.call(self.read_place(&Self::view_element(&view,index.as_ref().unwrap().regs[0]),span,None)).await}.map(Some),
            UnsafeViewNeed::Empty=>return Ok(None),
        }}
    }
    fn ordinal_call(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
        let source=args.source_view();let mut cursor=SourceValueCursor {phase:0};
        let mut facts=OrdinalFacts {binding:0,place:0,minimum:0,maximum:0};let mut binding:Option<&Binding>=None;
        let (domain,index,proof)=loop {
            let step=unsafe {ordinal_step(cursor,source.storage(),args.source_slice(),OrdinalFacts {..facts})};cursor=step.cursor;
            match (step.need,binding) {
                (OrdinalNeed::BadArguments,_)=>return self.fail(span,"B168","ordinal 需要一个有界游标"),
                (OrdinalNeed::BadName,_)=>return self.fail(span,"B168","ordinal 需要命名游标"),
                (OrdinalNeed::BadCursor,_)=>return self.fail(span,"B168","ordinal 只能用于元素游标"),
                (OrdinalNeed::Binding,_)=>{
                    binding=self.env.get(source.text(step.name));facts.binding=named_binding_kind(binding);
                    let place=match binding {Some(Binding::Owned(value))=>Some(&value.place),Some(Binding::ViewElement {element,..})=>Some(&element.place),_=>None};
                    facts.place=match place {Some(Place::ApplicationElement {index_range,..})=>{facts.minimum=index_range.0;facts.maximum=index_range.1;1},Some(Place::ViewElement {..})=>3,Some(Place::TileElement {..})=>4,Some(Place::Element {..})=>7,_=>0};
                    if let Some(Binding::ViewElement {view,..})=binding {facts.maximum=Self::view_length(view).maximum();}
                },
                (OrdinalNeed::Application,Some(Binding::Owned(OwnedBinding {place:Place::ApplicationElement {identity,index,..},..})))=>break (IndexDomain::ApplicationData(*identity),*index,bounds::Proof::unsigned(step.minimum,step.maximum)),
                (OrdinalNeed::Dataset,Some(Binding::Owned(OwnedBinding {place:Place::Element {binding,index,..},..})))=>break (IndexDomain::Data(*binding),*index,self.data_index_proof(*binding)),
                (OrdinalNeed::Tile,Some(Binding::Owned(OwnedBinding {place:Place::TileElement {index,..},..})))=>break (IndexDomain::Tile,*index,self.tile_index_proof()),
                (OrdinalNeed::View,Some(Binding::ViewElement {view,element:OwnedBinding {place:Place::ViewElement {index,..},..}}))=>break (IndexDomain::View(view.view_identity()),*index,bounds::Proof::unsigned(step.minimum,step.maximum)),
                _=>unsafe {std::hint::unreachable_unchecked()},
            }
        };
        return Ok(Some(Value {
            proof: self.path_proof(&Ty::scalar(Scalar::U32), proof.with_domains(Domains::from([domain])).with_identity(ValueIdentity::Register(index))),
            literal: false,
            ty: Ty::scalar(Scalar::U32),
            regs: vec![index],
            uniform: false,
            constant: None,
        }));
    }
    pub(super) fn member_value(&mut self, v: Value, field: &str, span: Span) -> Result<Value> {
        match unsafe{member_value_need(u32::from(v.ty.array.is_some()),u32::from(v.ty.view.is_some()),field.as_ptr(),field.len())}{
            MemberValueNeed::ArrayLength=>return Ok(self.constant(Scalar::U32,Bits::from(v.ty.values[0]))),
            MemberValueNeed::ViewLength=>return Ok(Self::view_length(&v)),
            MemberValueNeed::Project=>{},
        }
        let (ty, indices) = member_type(&v.ty, field, self.scope.source(), span)?;
        Ok(Value {
            proof: v.projected_proof(&indices),
            literal: false,
            ty,
            regs: indices.iter().map(|i| v.regs[*i]).collect(),
            uniform: v.uniform,
            constant: v.constant.map(|b| indices.iter().map(|i| b[*i]).collect()),
        })
    }
    #[inline(never)]
    async fn index_expr(&mut self, base: &Expr, index: &Expr, e: &Expr) -> Result<Option<Value>> {
        let resource = self.is_dataset_reference(base)? || matches!(base.kind(), ExprKind::Name(name) if matches!(self.env.get(name), Some(Binding::Tile(_) | Binding::ApplicationData(_))));
        if !resource && !self.is_place(base) {
            let returned = unsafe { self.world.call(self.owned_array_index(e, base, index)).await }?;
            return self.ordinary_return(returned, e.span());
        }
        let Some(p) = unsafe { self.world.call(self.place(e)).await }? else {
            return Ok(None);
        };
        unsafe { self.world.call(self.read_place(&p, e.span(), None)).await }.map(Some)
    }
    #[inline(never)]
    async fn name_expr(&mut self,name:&str,span:Span)->Result<Value> {
        let mut cursor=SourceValueCursor {phase:0};let mut facts=NameValueFacts {present:0,kind:0,constant:0};let mut scope_value=None;let mut place=None;let mut key=None;
        loop {let step=unsafe {name_value_step(cursor,NameValueFacts {..facts})};cursor=step.cursor;match step.need {
            NameValueNeed::Scope=>{scope_value=self.scope.bindings().value(name);facts.present=u32::from(scope_value.is_some());},
            NameValueNeed::ScopeValue=>return Ok(self.constant(Scalar::U32,Bits::from(scope_value.unwrap()))),
            NameValueNeed::Binding=>facts.kind=named_binding_kind(self.env.get(name)),
            NameValueNeed::Value=>{let Some(Binding::Value(value))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(value.clone());},
            NameValueNeed::OwnedPlace=>{let Some(Binding::Owned(owner))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};place=Some(owner.place.clone());},
            NameValueNeed::NamedPlace=>place=Some(self.name_place(name,span)?),
            NameValueNeed::Read=>return unsafe {self.world.call(self.read_place(place.as_ref().unwrap(),span,None)).await},
            NameValueNeed::Resolve=>{key=self.world.resolve(name,self.scope.module(),self.scope.imports(),true).unique();facts.present=u32::from(key.is_some());},
            NameValueNeed::FunctionKind=>facts.constant=u32::from(self.world.functions[key.as_ref().unwrap()].function.kind()==FunctionKind::Constant),
            NameValueNeed::ModuleConstant=>return unsafe {self.world.call(self.module_constant(key.take().unwrap())).await},
            NameValueNeed::Unknown=>return self.fail(span,"B145",format!("未知值 {name}")),
        }}
    }
    fn is_place(&self,e:&Expr)->bool {
        let context=SourcePlaceQuery {builder:self,source:e.source_view()};
        unsafe {source_is_place(e.signature_node(),SourcePlaceQueryHost {context:&context,binding:query_named_binding})!=0}
    }

}
use effects::{BindingUses, collect_binding_uses, expression_assignments};

pub(crate) fn stage_intrinsic(name: &str) -> bool {
    matches!(name, "clear_prefix" | "stable_sort_by_key" | "compact")
        || collective::from_source(name).is_stage()
        || collective::ValueKind::from_custom_source(name).is_some()
}

pub(crate) struct KernelSignature {
    parameters: Vec<Param>,
    bindings: Vec<KernelBinding>,
}

#[derive(Clone)]
struct KernelBinding {
    form: function_inputs::Parameter,
    layout: Option<Ty>,
}

enum DomainBindings<'a> {
    Owned(std::vec::IntoIter<KernelBinding>),
    Shared(std::slice::Iter<'a, KernelBinding>),
    Unqualified,
}

impl Iterator for DomainBindings<'_> {
    type Item = Option<KernelBinding>;

    fn next(&mut self) -> Option<Self::Item> {
        match self {
            Self::Owned(bindings) => bindings.next().map(Some),
            Self::Shared(bindings) => bindings.next().cloned().map(Some),
            Self::Unqualified => Some(None),
        }
    }
}

pub(crate) fn kernel_interface<'a>(
    world: &'a World,
    instance: &'a crate::generics::Instance,
) -> impl std::future::Future<Output = Result<bool>> + 'a {
    kernel_parameters(world, instance, declared_kernel_parameters(instance), |_, _| {})
}

pub(crate) async fn kernel_signature(
    world: &World,
    instance: &crate::generics::Instance,
) -> Result<Option<KernelSignature>> {
    let mut signature = KernelSignature { parameters: Vec::new(), bindings: Vec::new() };
    let eligible = unsafe {
        world.call(kernel_parameters(world, instance, declared_kernel_parameters(instance), |param, binding| {
            signature.parameters.push(param.into_owned());
            signature.bindings.push(binding);
        })).await
    }?;
    Ok(eligible.then_some(signature))
}

fn declared_kernel_parameters(instance: &crate::generics::Instance) -> impl Iterator<Item = ScopeParameter<'_>> {
    instance.definition.function.params().into_iter().map(|parameter| ScopeParameter::Declaration(instance, parameter))
}

async fn kernel_parameters<'a>(
    world: &World,
    instance: &crate::generics::Instance,
    parameters: impl Iterator<Item = ScopeParameter<'a>>,
    mut retain: impl FnMut(Cow<'a, Param>, KernelBinding),
) -> Result<bool> {
    let d=&instance.definition;
    let result=unsafe { world.call(instance.bindings.type_name(world,&d.function.result(),
        (&d.source,&d.module,&d.imports),d.function.span())).await }?;
    if !function_inputs::domain_result(&result) {
        return Ok(false);
    }
    for parameter in parameters {
        let param = match parameter {
            ScopeParameter::Declaration(instance, parameter) =>
                Cow::Owned(unsafe { world.call(instance.parameter(world, parameter)).await }?),
            ScopeParameter::Bound(parameter) => Cow::Borrowed(parameter),
        };
        let parameter = function_inputs::domain_parameter(&param);
        let layout = match parameter.layout {
            function_inputs::DomainLayout::Accept => None,
            function_inputs::DomainLayout::Reject => return Ok(false),
            function_inputs::DomainLayout::PlainLayout => {
                let ty = unsafe { world.call(world
                    .ty(&param.ty, &d.source, param.span, &d.module, &d.imports)).await }?;
                if ty.owns_resources() {
                    return Ok(false);
                }
                Some(ty)
            }
        };
        retain(param, KernelBinding { form: parameter.form, layout });
    }
    Ok(true)
}





// 已编译符号的空合同表示没有B函数合同；非空合同由原所有者交接规范身份。
pub(crate) fn read_function_contract(bytes: &[u8], same_producer: bool) -> crate::module::codec::Result<Vec<u8>> {
    use crate::module::codec::{Decode, Encode};
    if bytes.is_empty() {
        return Ok(Vec::new());
    }
    let contract = native_function::Contract::from_bytes(bytes)?;
    if same_producer {
        drop(contract);
        Ok(bytes.to_vec())
    } else {
        Ok(contract.bytes())
    }
}

// Physical construction for the original public contract wire.
crate::codec::contracts::codec!(Value);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        proof: Slot,
        literal: Slot,
        ty: Slot,
        regs: Slot,
        uniform: Slot,
        constant: Slot,
    }
    #[repr(C)]
    struct Writer {
        proof: WriteCallback,
        literal: WriteCallback,
        ty: WriteCallback,
        regs: WriteCallback,
        uniform: WriteCallback,
        constant: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        proof: ReadCallback,
        literal: ReadCallback,
        ty: ReadCallback,
        regs: ReadCallback,
        uniform: ReadCallback,
        constant: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_value"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_value"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for Value {
        fn empty() -> Self {
            Self {
                proof: <bounds::Proof as Native>::empty(),
                literal: <bool as Native>::empty(),
                ty: <Ty as Native>::empty(),
                regs: <Vec<Reg> as Native>::empty(),
                uniform: <bool as Native>::empty(),
                constant: <Option<Vec<Bits>> as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        proof: contracts::address(&self.proof).cast_mut(),
                        literal: contracts::address(&self.literal).cast_mut(),
                        ty: contracts::address(&self.ty).cast_mut(),
                        regs: contracts::address(&self.regs).cast_mut(),
                        uniform: contracts::address(&self.uniform).cast_mut(),
                        constant: contracts::address(&self.constant).cast_mut(),
                    },
                    Writer {
                        proof: contracts::write_value::<bounds::Proof>,
                        literal: contracts::write_value::<bool>,
                        ty: contracts::write_value::<Ty>,
                        regs: contracts::write_value::<Vec<Reg>>,
                        uniform: contracts::write_value::<bool>,
                        constant: contracts::write_value::<Option<Vec<Bits>>>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        proof: contracts::slot(&mut output.proof),
                        literal: contracts::slot(&mut output.literal),
                        ty: contracts::slot(&mut output.ty),
                        regs: contracts::slot(&mut output.regs),
                        uniform: contracts::slot(&mut output.uniform),
                        constant: contracts::slot(&mut output.constant),
                    },
                    Reader {
                        proof: contracts::read_value::<bounds::Proof>,
                        literal: contracts::read_value::<bool>,
                        ty: contracts::read_value::<Ty>,
                        regs: contracts::read_value::<Vec<Reg>>,
                        uniform: contracts::read_value::<bool>,
                        constant: contracts::read_value::<Option<Vec<Bits>>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            ReadStatus::Success
        }
    }
};

#[repr(C)]#[derive(Clone,Copy)]struct BuiltinCallCursor{phase:u32,collective:collective::Form,index:usize}
#[repr(C)]struct BuiltinCallFacts{present:u32,record:u32,in_function:u32,count:usize}
#[repr(u32)]enum BuiltinCallNeed{CFunction,ResultContext,Transfer,Println,TextureSample,Append,TileCollective,TilePublish,TileInput,Subgroup,SubgroupResult,RayQueryAny,UnsafeRead,Ordinal,IndexScope,Index,Unsupported,AtomicStore,Atomic,TileBarrier,RecordValues,RecordLookup,RecordExpression,AddressOf,Values,Argument,ArgumentValue,Empty,ArgumentsComplete,RayQueryClosest}
#[repr(C)]struct BuiltinCallStep{cursor:BuiltinCallCursor,need:BuiltinCallNeed,atomic:atomic::AtomicBuiltin}
unsafe extern "C"{#[link_name="bootstrap.operator_types::builtin_call_step"]fn builtin_call_step(cursor:BuiltinCallCursor,facts:BuiltinCallFacts,bytes:*const u8,length:usize)->BuiltinCallStep;}

#[repr(u32)]#[derive(Clone,Copy)]enum BuiltinValueKind{Other,FunctionAddress,UnsafeHandle,UnsafeAddress,AddressBits,Type,Bitcast,Math,Matrix,Geometry,Clamp}
#[repr(C)]#[derive(Clone,Copy)]struct BuiltinValueCursor{phase:u32,kind:BuiltinValueKind}
#[repr(C)]struct BuiltinValueFacts{present:u32,cpu:u32,count:u64,function:u32,low_known:u32,high_known:u32,low_uniform:u32,high_uniform:u32}
#[repr(u32)]enum BuiltinValueNeed{Type,Bitcast,Math,Matrix,Geometry,Values,Empty,Unknown,Constructor,InvokeBitcast,InvokeMath,InvokeMatrix,InvokeGeometry,BadFunctionTarget,BadAddressTarget,BadFunctionCount,BadHandleCount,BadAddressCount,BadClampCount,Pop,FunctionKind,BadFunctionKind,FunctionToAddress,RequireU64,HandleLow,HandleHigh,HandlePackage,RequireAddress,RawToAddress,AddressToBits,ClampMax,ClampMin,Complete}
#[repr(C)]struct BuiltinValueStep{cursor:BuiltinValueCursor,need:BuiltinValueNeed,flags:u32}
#[repr(C)]#[derive(Clone,Copy)]struct FunctionFromAddressCursor{phase:u32}
#[repr(C)]struct FunctionFromAddressFacts{cpu:u32,explicit_type:u32,count:u64,function:u32,present:u32}
#[repr(u32)]enum FunctionFromAddressNeed{BadTarget,BadArguments,Type,BadSignature,Argument,Empty,RequireAddress,Retype,Complete}
#[repr(C)]struct FunctionFromAddressStep{cursor:FunctionFromAddressCursor,need:FunctionFromAddressNeed}
unsafe extern "C"{
 #[link_name="bootstrap.operator_types::builtin_value_start"]fn builtin_value_start(bytes:*const u8,length:u64)->BuiltinValueCursor;
 #[link_name="bootstrap.operator_types::builtin_value_step"]fn builtin_value_step(cursor:BuiltinValueCursor,facts:BuiltinValueFacts,bytes:*const u8,length:u64)->BuiltinValueStep;
 #[link_name="bootstrap.operator_types::function_from_address_step"]fn function_from_address_step(cursor:FunctionFromAddressCursor,facts:FunctionFromAddressFacts)->FunctionFromAddressStep;
}


#[repr(C)]#[derive(Clone,Copy)]struct SourceValueCursor {phase:u32}
#[repr(C)]#[derive(Clone,Copy)]struct EnvironmentCursor {index:u64,part:u64,phase:u32}
#[repr(C)]struct PromoteStageFacts{roots:u64,components:u64,access:u32,initialized:u32}
#[repr(C)]struct ParallelBuildFacts{prefix:u32,selection:u32,tiles:u32,frame:u32,used:u32,scope:u32,has_native:u32,native_frame:u32,uniform_bytes:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelBuildNeed{Prefix,SetPrefix,TileInputs,Body,Access,Appends,Initialize,Tiles,BadSparseTile,Selection,Frame,FrameUse,BindFrame,Scope,Seal,BindScope,CommitFrame,Facts,Publish,Failed}
unsafe extern "C"{

    #[link_name = "bootstrap.function_body::advance_parallel_build"]
    fn advance_parallel_build(phase: &mut u32, facts: &mut ParallelBuildFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelBuildNeed, u32, &mut ParallelBuildFacts) -> u32) -> ParallelBuildNeed;
    #[link_name = "bootstrap.function_body::publish_parallel_stage"]
    fn publish_parallel_stage(facts: &ParallelBuildFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelBuildNeed));

    #[link_name = "bootstrap.function_body::produce_parallel_relations"]
    fn produce_parallel_relations(count: u64, context: *mut std::ffi::c_void, apply: unsafe extern "C" fn(*mut std::ffi::c_void) -> u32) -> u32;
}
#[allow(dead_code)]
#[repr(u32)]enum PromoteStageNeed{Root,Component,Promote}
#[repr(C)]struct StageWriteInitFacts{writes:u64,appends:u64,components:u64,binding:u64,append_output:u64,append_count:u64,selected:u64,access:u32,prefix:u32,selection:u32,local:u32,known:u32}
#[allow(dead_code)]
#[repr(u32)]enum StageWriteInitNeed{Binding,Append,Component,Known,Word,Emit}
#[repr(C)]struct CollectiveInitFacts{stages:u64,components:u64,target:u64,source:u64,count:u64,kind:u32,prefix:u32,target_word:u32,count_word:u32,offset:u32}
#[allow(dead_code)]
#[repr(u32)]enum CollectiveInitNeed{Stage,Descriptor,Component,Word,Emit}
#[repr(C)]struct CollectiveInitStep{need:CollectiveInitNeed,flags:u32,binding:u64,domain:u64,word:u32}
unsafe extern "C"{

    #[link_name = "bootstrap.function_body::promote_stage_roots"]
    fn promote_stage_roots(facts: &mut PromoteStageFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, PromoteStageNeed, u64, &mut PromoteStageFacts));

    #[link_name = "bootstrap.function_body::publish_parallel_initialization"]
    fn publish_parallel_initialization(facts: &mut StageWriteInitFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, StageWriteInitNeed, u64, &mut StageWriteInitFacts));

    #[link_name = "bootstrap.function_body::publish_collective_initialization"]
    fn publish_collective_initialization(facts: &mut CollectiveInitFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, CollectiveInitStep, u64, &mut CollectiveInitFacts));
}
#[repr(C)]struct ParallelOutputFacts {items:u64,components:u64,regions:u64,binding:u64,expected_index:u64,source_binding:u64,source_index:u64,append_output:u64,append_count:u64,access:u32,prefix:u32,selection:u32,present:u32,same_type:u32,offset:u32,bytes:u32,start:u32,end:u32,stored:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelOutputNeed {Old,Atomic,Component,Region,Join,Forget,Assign,Appends,Append,Elements,Element,Type,Proof}
#[repr(C)]struct ParallelEffectsFacts {writes:u64,regions:u64,guarantees:u64,output:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelEffectsNeed {Binding,Output,Written,Elements,Grant}
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::produce_parallel_output"]
    fn produce_parallel_output(facts: &mut ParallelOutputFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelOutputNeed, u64, &mut ParallelOutputFacts));

    #[link_name = "bootstrap.function_body::publish_parallel_effects"]
    fn publish_parallel_effects(facts: &mut ParallelEffectsFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelEffectsNeed, u64, &mut ParallelEffectsFacts));
}
#[repr(C)]struct RootEnvironmentFacts {roots:u64,components:u64,kind:u32}
#[allow(dead_code)]
#[repr(u32)]enum RootEnvironmentNeed {Entry,Texture,Acceleration,Data,Literal,BeginUniform,UniformComponent,BindUniform}
#[repr(C)]struct ParallelPrepareFacts {present:u32,access:u32,initialized:u32,cpu:u32,known_domain:u32,domain_count:u32,known_selection:u32,selection_count:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelPrepareNeed {Root,BadRoot,Prefix,Selection,Initialized,BadSelection,Counts,BadCapacity,Builder,Frame,Context,Roots,Index,Refine,Name,BadName,Initialize,Complete,Failed}
#[repr(C)]struct ParallelPrepareStep {need:ParallelPrepareNeed,spelling:crate::syntax::wire::Text,expression:u64}
#[repr(C)]struct ParallelInitializeFacts {views:u64,components:u64,binding:u64,domain:u64,access:u32,present:u32,domain_access:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelInitializeNeed {Element,View,Component,Initialized,Mark,BindElement,Reset,AliasView,SameLength,Alias}
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::materialize_stage_roots"]
    fn materialize_stage_roots(facts: &mut RootEnvironmentFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, RootEnvironmentNeed, u64, &mut RootEnvironmentFacts));

    #[link_name = "bootstrap.function_body::advance_parallel_prepare"]
    fn advance_parallel_prepare(resumed: u32, source: crate::syntax::wire::SignatureNode, facts: &mut ParallelPrepareFacts,
        context: *mut std::ffi::c_void, apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelPrepareStep, &mut ParallelPrepareFacts) -> u32) -> ParallelPrepareStep;

    #[link_name = "bootstrap.function_body::initialize_parallel_environment"]
    fn initialize_parallel_environment(facts: &mut ParallelInitializeFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelInitializeNeed, u64, u32, &mut ParallelInitializeFacts));
}
#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
enum StageForm { Invalid, Parallel, Expression, Let, If, For, Return, Boundary }

#[derive(Clone, Copy)]
#[repr(C)]
struct StageSyntax {
    form: StageForm,
    name: crate::syntax::wire::Text,
    expression: u64,
    extra: crate::syntax::wire::Optional<u64>,
    body: crate::syntax::wire::Slice,
    alternate: crate::syntax::wire::Slice,
}

#[repr(C)]
struct StageSequenceSource { present: u32, source: crate::syntax::wire::SignatureNode }

#[repr(C)]
struct StageDispatch { present: u32, syntax: StageSyntax }

#[repr(C)]
struct StageSequenceHost {
    next: unsafe extern "C" fn(*mut std::ffi::c_void) -> StageSequenceSource,
    begin: unsafe extern "C" fn(*mut std::ffi::c_void),
    outputs: unsafe extern "C" fn(*mut std::ffi::c_void),
}

#[allow(dead_code)]
#[repr(u32)]
enum StageControlPhase { Start, Annotation, LetValue, Condition, IfBody, First, Last, Iteration }

#[repr(C)]
struct StageControlCursor { phase: StageControlPhase, index: u32, last: u32 }

#[derive(Default)]
#[repr(C)]
struct StageControlFacts { literal: u32, same_type: u32, bits: u32, returned: u32 }

#[allow(dead_code)]
#[repr(u32)]
enum StageControlNeed {
    Invalid, BadLetName, BadCounterName, Annotation, LetValue, Condition, BadCondition, BadBoolean,
    IfBody, First, Last, BadBound, Iteration, Return, Complete,
}

#[allow(dead_code)]
#[repr(u32)]
enum StageControlAction { HasName, Bind, ConditionValue, IfOrigin, FirstValue, LastValue, BeginFor, IterationOrigin, ForOrigin, Boundary }

#[repr(C)]
struct StageControlRequest { need: StageControlNeed, expression: u64, body: crate::syntax::wire::Slice }

#[allow(dead_code)]
#[repr(u32)]
enum StageExpressionPhase { Start, Custom, Prepared, Executed }

#[repr(C)]
struct StageExpressionState { phase: StageExpressionPhase, custom_map: u32 }

#[allow(dead_code)]
#[repr(u32)]
enum StageExpressionAction { Resolve, BeginSegment, Clear, Sort, Compact, Reduce, SegmentedReduce, Scan, SegmentedScan, ResetBoundary, ResetFirst }

#[allow(dead_code)]
#[repr(u32)]
enum StageExpressionNeed {
    CustomReduce, CustomScan, CustomSegmentedScan, CustomSegmentedReduce,
    CallPrepare, CallExecute, Invalid, Unknown, Failed, Complete,
}

#[repr(C)]
struct StageExpressionSyntax {
    name: crate::syntax::wire::Text,
    arguments: crate::syntax::wire::Slice,
    types: crate::syntax::wire::Optional<crate::syntax::wire::Slice>,
}

#[allow(dead_code)]
#[repr(u32)]
enum StageRootQuery { Binding, Scope, Constant }

#[allow(dead_code)]
#[repr(u32)]
enum StageRootNeed { Bound, ScopeValue, Constant, Unknown, StaticU32, Number, Expression }

#[repr(C)]
struct StageRootRequest { need: StageRootNeed, spelling: crate::syntax::wire::Text, bits: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::advance_stage_sequence"]
    fn advance_stage_sequence(started: &mut u32, returned: u32, context: *mut std::ffi::c_void, host: StageSequenceHost) -> StageDispatch;
    #[link_name = "bootstrap.function_body::advance_stage_control"]
    fn advance_stage_control(
        cursor: &mut StageControlCursor, syntax: StageSyntax, facts: &mut StageControlFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, StageControlAction, u32, u64, &mut StageControlFacts) -> u32,
    ) -> StageControlRequest;
    #[link_name = "bootstrap.function_body::advance_stage_expression"]
    fn advance_stage_expression(
        state: &mut StageExpressionState, source: crate::syntax::wire::SignatureNode, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, StageExpressionAction, StageExpressionSyntax, crate::ir::CollectiveOperator) -> u32,
    ) -> StageExpressionNeed;
    #[link_name = "bootstrap.function_body::route_stage_root"]
    fn route_stage_root(
        source: crate::syntax::wire::SignatureNode, context: *mut std::ffi::c_void,
        query: unsafe extern "C" fn(*mut std::ffi::c_void, StageRootQuery, crate::syntax::wire::Text) -> u32,
    ) -> StageRootRequest;
}

#[repr(u32)]enum SourceValueNeed {BadFunction,BadCooperate,StaticU32,Bool,Number,Name,Specialized,Member,Index,Select,Target,ConstructType,Construct,Returned,FinishReturned,Negative,Operand,Unary,Left,Right,Binary,Condition,RequireCondition,ShortCircuit,Empty}
#[repr(C)]struct SourceValueStep {cursor:SourceValueCursor,need:SourceValueNeed,spelling:crate::syntax::wire::Text,first:u64,second:u64,third:u64,arguments:crate::syntax::wire::Slice,bits:u32,target:Target}
#[repr(u32)]enum ReturnedValueNeed {Empty,Ordinary,Value,Bool,Complete}
#[repr(C)]struct ReturnedValueStep {cursor:SourceValueCursor,need:ReturnedValueNeed}
#[repr(C)]struct SourceOperation {data:*const u8,length:u64}
#[repr(u32)]enum ShortCircuitOrder {RightYes,RightNo}
#[repr(C)]struct ShortCircuitPlan {order:ShortCircuitOrder,skipped:u32}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::source_value_step"]fn source_value_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,present:u32)->SourceValueStep;
 #[link_name="bootstrap.function_body::returned_value_step"]fn returned_value_step(cursor:SourceValueCursor,continuing:u32,boolean:u32)->ReturnedValueStep;
 #[link_name="bootstrap.function_body::short_circuit_plan"]fn short_circuit_plan(operation:SourceOperation)->ShortCircuitPlan;
}


#[repr(u32)]enum SourcePlaceNeed {Name,Bind,External,Parent,Project,Index,Bad,Empty}
#[repr(C)]struct SourcePlaceStep {cursor:SourceValueCursor,need:SourcePlaceNeed,spelling:crate::syntax::wire::Text,first:u64,second:u64,types:crate::syntax::wire::Slice,arguments:crate::syntax::wire::Slice}
#[repr(u32)]enum MemberPositionNeed {Project,BadView}
#[repr(u32)]enum MemberValueNeed {ArrayLength,ViewLength,Project}
#[repr(C)]struct NamePositionFacts {kind:u32,present:u32,arrays:u32}
#[repr(u32)]enum NamePositionNeed {Atomic,Owned,ViewElement,InspectOwned,ExistingOwned,MaterializeOwned,ArrayType,MaterializeArray,Bad}
#[repr(C)]struct NamePositionStep {cursor:SourceValueCursor,need:NamePositionNeed}
#[repr(C)]struct IndexPositionFacts {present:u32,bounded:u32,current:u32,same_domain:u32,same_shape:u32,access:u32,whole:u32,appending:u32}
#[repr(u32)]enum IndexPositionNeed {Application,ApplicationIndex,TileBinding,TileIndex,Dataset,View,Index,Type,Bounds,BadBounds,Append,BadAppend,Domain,Element,Empty}
#[repr(C)]struct IndexPositionStep {cursor:SourceValueCursor,need:IndexPositionNeed,name:crate::syntax::wire::Text,writable:u32}
#[repr(C)]struct PositionAppend {present:u32,output:u64,count:u64,word:u32}
#[repr(C)]struct ViewPositionFacts {placed:u32,present:u32,dataset:u32,indexed:u32,continuing:u32,kind:u32,array:u32}
#[repr(u32)]enum ViewPositionNeed {Parent,DatasetType,IndexedType,Reference,ApplicationIndex,Read,Returned,Kind,OwnedArray,HoldDataset,HoldOwned,Ordinary,ArrayType,Materialize,ArrayPlace,View,Empty}
#[repr(C)]struct ViewPositionStep {cursor:SourceValueCursor,need:ViewPositionNeed}
type PositionAppendIter<'a>=std::collections::btree_map::Iter<'a,usize,PrefixCount>;
unsafe extern "C" fn next_position_append(entries:*mut PositionAppendIter<'_>)->PositionAppend {
 match unsafe {&mut *entries}.next(){Some((output,count))=>PositionAppend {present:1,output:*output as u64,count:count.binding as u64,word:count.word},None=>PositionAppend {present:0,output:0,count:0,word:0}}
}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::source_place_step"]fn source_place_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,present:u32)->SourcePlaceStep;
 #[link_name="bootstrap.function_body::member_position"]fn member_position(view:u32)->MemberPositionNeed;
 #[link_name="bootstrap.function_body::member_value_need"]fn member_value_need(array:u32,view:u32,bytes:*const u8,length:usize)->MemberValueNeed;
 #[link_name="bootstrap.function_body::name_position_step"]fn name_position_step(cursor:SourceValueCursor,facts:NamePositionFacts)->NamePositionStep;
 #[link_name="bootstrap.function_body::index_position_step"]fn index_position_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,facts:IndexPositionFacts)->IndexPositionStep;
 #[link_name="bootstrap.function_body::position_append"]fn position_append(binding:u64,context:*mut PositionAppendIter<'_>,next:unsafe extern "C" fn(*mut PositionAppendIter<'_>)->PositionAppend)->u32;
 #[link_name="bootstrap.function_body::view_position_step"]fn view_position_step(cursor:SourceValueCursor,facts:ViewPositionFacts)->ViewPositionStep;
}


#[repr(C)]struct LexicalCursor {phase:u32,flags:u32,index:u64,part:u64}
#[repr(u32)]enum LexicalNeed {Enter,Statement,After,Finish,Release,Retain,Complete,Next}
#[repr(C)]struct LexicalStep {cursor:LexicalCursor,need:LexicalNeed}
#[repr(C)]struct SourceStatementFacts {present:u32,entry:u32}
#[repr(u32)]enum SourceStatementNeed {Bind,Declare,Let,Assign,Expression,Condition,RequireBool,Conditional,InitialLoop,While,For,LoopControl,Match,Return,Parallel,Entry,BadPhase,Seek,Complete}
#[repr(C)]struct SourceStatementStep {cursor:SourceValueCursor,need:SourceStatementNeed,name:crate::syntax::wire::Text,operation:crate::syntax::wire::Text,first:u64,second:u64,body:crate::syntax::wire::Slice,other:crate::syntax::wire::Slice,present:u32}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::start"]fn lexical_start()->LexicalCursor;
 #[link_name="bootstrap.function_body::lexical_block_step"]fn lexical_block_step(cursor:LexicalCursor,count:u64,continuing:u32)->LexicalStep;
 #[link_name="bootstrap.function_body::source_statement_step"]fn source_statement_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,facts:SourceStatementFacts)->SourceStatementStep;
}


fn named_binding_kind(binding:Option<&Binding>)->u32 {
    match binding {None=>0,Some(Binding::AtomicBorrow(_))=>1,Some(Binding::Owned(_))=>2,Some(Binding::OwnedValue(_))=>3,Some(Binding::Value(_))=>4,Some(Binding::ViewElement {..})=>5,Some(_)=>6}
}
#[repr(C)]struct ReadPlaceFacts {owns:u32,kind:u32,access:u32,reference:u32,memory:u32,known:u32,input:u32,current:u32,field_address:u32,indexed_base:u32,components:u64,words:u64,fields:u64}
#[repr(u32)]enum ReadPlaceNeed {Access,Owns,Kind,OwnedError,AtomicError,AtomicTileError,AtomicDataError,IndexedAtomicError,ReferenceMemory,Address,RememberRead,Memory,Initialize,Zero,LoadReference,LoadView,LoadTile,LoadLocal,LoadData,Proof,Snapshot,BorrowFields,BorrowField,SetBorrow,ExternalProof,DatasetEffect,ApplicationRead,ApplicationProof,TileInput,DataAccess,DataCross,FinishApplication,Finish,ShareBorrow,IndexedRead,IndexedAccess,LoadIndexedLocal,LoadIndexed}
#[repr(C)]struct ReadPlaceStep {cursor:LexicalCursor,need:ReadPlaceNeed,flags:u32}
#[repr(C)]struct NameValueFacts {present:u32,kind:u32,constant:u32}
#[repr(u32)]enum NameValueNeed {Scope,ScopeValue,Binding,Value,OwnedPlace,NamedPlace,Read,Resolve,FunctionKind,ModuleConstant,Unknown}
#[repr(C)]struct NameValueStep {cursor:SourceValueCursor,need:NameValueNeed}
struct SourcePlaceQuery<'a,'b,'c> {builder:&'a Builder<'b>,source:crate::syntax::SourceView<'c>}
#[repr(C)]struct SourcePlaceQueryHost<'a,'b,'c> {context:*const SourcePlaceQuery<'a,'b,'c>,binding:unsafe extern "C" fn(*const SourcePlaceQuery<'a,'b,'c>,crate::syntax::wire::Text)->u32}
unsafe extern "C" fn query_named_binding(context:*const SourcePlaceQuery<'_,'_,'_>,name:crate::syntax::wire::Text)->u32 {
    let context=unsafe {&*context};named_binding_kind(context.builder.env.get(context.source.text(name)))
}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::read_place_step"]fn read_place_step(cursor:LexicalCursor,facts:ReadPlaceFacts)->ReadPlaceStep;
 #[link_name="bootstrap.function_body::name_value_step"]fn name_value_step(cursor:SourceValueCursor,facts:NameValueFacts)->NameValueStep;
 #[link_name="bootstrap.function_body::source_is_place"]fn source_is_place(source:crate::syntax::wire::SignatureNode,host:SourcePlaceQueryHost<'_,'_,'_>)->u32;
}

#[repr(C)]struct WritePlaceFacts {views:u32,persistent:u32,kind:u32,access:u32,writable:u32,memory:u32,pending:u32,resolved:u32,field_address:u32,unique:u32,iterator:u32,loops_empty:u32,indexed_base:u32,words:u64,values:u64,fields:u64}
#[repr(u32)]enum WritePlaceNeed {Access,ViewType,ViewPayloadError,Owned,ViewAvailable,Same,Kind,NumericProof,ReferenceMemory,Pending,Resolved,Snapshot,AddressWrite,BorrowFields,BorrowField,AddField,Memory,AtomicError,AtomicTileError,AtomicDataError,IndexedAtomicError,ReadOnlyError,ViewError,TileError,WriteError,Unique,DuplicateError,Writable,AssignProof,Initialize,Zero,DatasetEffect,CaptureProof,Alias,ApplicationWrite,AssignApplicationProof,CompleteWrites,DataAccess,StoreReference,StoreLocal,StoreData,Complete,IndexedWritable,IndexedAccess,IndexedWrite,StoreIndexedLocal,StoreIndexed}
#[repr(C)]struct WritePlaceStep {cursor:LexicalCursor,need:WritePlaceNeed}
unsafe extern "C" {#[link_name="bootstrap.function_body::write_place_step"]fn write_place_step(cursor:LexicalCursor,facts:WritePlaceFacts)->WritePlaceStep;}

#[repr(C)]struct UnsafeReadFacts {present:u32,access:u32}
#[repr(u32)]enum UnsafeReadNeed {BadArguments,Application,ApplicationCpu,Dataset,BadAccess,Value,Index,IndexType,ApplicationRead,DatasetRead,ViewRead,Empty}
#[repr(C)]struct UnsafeReadStep {cursor:SourceValueCursor,need:UnsafeReadNeed}
#[repr(C)]struct UnsafeViewFacts {view:u32,present:u32}
#[repr(u32)]enum UnsafeViewNeed {BadView,Hold,Index,Release,Result,IndexType,Read,Empty}
#[repr(C)]struct UnsafeViewStep {cursor:SourceValueCursor,need:UnsafeViewNeed}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::unsafe_read_step"]fn unsafe_read_step(cursor:SourceValueCursor,source:crate::syntax::wire::StorageView,arguments:crate::syntax::wire::Slice,facts:UnsafeReadFacts)->UnsafeReadStep;
 #[link_name="bootstrap.function_body::unsafe_view_step"]fn unsafe_view_step(cursor:SourceValueCursor,facts:UnsafeViewFacts)->UnsafeViewStep;
}

#[repr(C)]struct OrdinalFacts {binding:u32,place:u32,minimum:u32,maximum:u32}
#[repr(u32)]enum OrdinalNeed {BadArguments,BadName,Binding,BadCursor,Application,Dataset,Tile,View}
#[repr(C)]struct OrdinalStep {cursor:SourceValueCursor,need:OrdinalNeed,name:crate::syntax::wire::Text,minimum:u32,maximum:u32}
unsafe extern "C" {#[link_name="bootstrap.function_body::ordinal_step"]fn ordinal_step(cursor:SourceValueCursor,source:crate::syntax::wire::StorageView,arguments:crate::syntax::wire::Slice,facts:OrdinalFacts)->OrdinalStep;}

#[repr(C)]struct RayQueryFacts{count:u64,any:u32,present:u32}
#[repr(u32)]enum RayQueryNeed{BadArguments,Name,MissingName,Binding,BadSource,Origin,Minimum,Direction,Maximum,Empty,OriginType,MinimumType,DirectionType,MaximumType,Cull,CullType,AnyType,ClosestType,Registers,AnyResult,ClosestResult,Emit,Value}
#[repr(C)]struct RayQueryStep{cursor:SourceValueCursor,need:RayQueryNeed}
unsafe extern "C"{#[link_name="bootstrap.function_body::ray_query_step"]fn ray_query_step(cursor:SourceValueCursor,facts:RayQueryFacts)->RayQueryStep;}
