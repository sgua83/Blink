//! B controls ordinary type expansion. This file lends the original World,
//! declared source and single semantic containers to that query. B returns real
//! semantic child requests; those World queries run after native stepping returns.
use super::{ActiveTypes, OrderedStorage};
use crate::names::Bytes;
use crate::{
    Diagnostic, Result, Source, World,
    ast::*,
    ir::layout::{Builtin, Kind},
    generics,
    ir::{self, Ty},
    syntax,
};
use std::{
    ffi::c_void,
    mem, ptr,
    sync::Arc,
};

#[repr(C)]
#[derive(Clone, Copy)]
struct Text {
    bytes: *const u8,
    length: u64,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct TypeInfo {
    value: *mut c_void,
    name: Text,
    arguments: u64,
    flags: u32,
    canonical: u32,
}
impl TypeInfo {
    fn of(value: &TypeName) -> Self {
        Self {
            value: (value as *const TypeName).cast_mut().cast(),
            name: Text {
                bytes: value.name.as_ptr(),
                length: value.name.len() as u64,
            },
            arguments: value.arguments.len() as u64,
            flags: u32::from(value.dataset)
                | (u32::from(value.view) << 1)
                | (u32::from(value.tile) << 2)
                | (u32::from(value.count.is_some()) << 3)
                | (u32::from(value.contracts.is_some()) << 4),
            canonical: u32::from(value.canonical),
        }
    }
    fn absent() -> Self {
        Self {
            value: ptr::null_mut(),
            name: Text {
                bytes: ptr::null(),
                length: 0,
            },
            arguments: 0,
            flags: 0,
            canonical: 0,
        }
    }
}
#[repr(C)]
struct Facts {
    numeric: u32,
    integer: u32,
    components: u64,
    name: Text,
}
impl Facts {
    fn of(value: &Ty) -> Self {
        Self {
            numeric: u32::from(value.is_numeric()),
            integer: u32::from(
                value
                    .components
                    .first()
                    .is_some_and(|(s, _)| s.is_integer()),
            ),
            components: value.components.len() as u64,
            name: Text {
                bytes: value.name.as_ptr(),
                length: value.name.len() as u64,
            },
        }
    }
}
#[repr(C)]
struct Count {
    present: u32,
    value: u32,
}
#[repr(C)]
struct RecordInfo {
    ready: u32,
    types: u64,
    values: u64,
    fields: u64,
    variants: u64,
    enumeration: u32,
    stride: u32,
}
#[repr(C)]
struct CleanupInfo {
    ready: u32,
    ordinary: u32,
    cpu: u32,
    parameters: u64,
    value_parameter: u32,
}
#[repr(u32)]
#[derive(Clone, Copy)]
enum Site {
    Root,
    Record,
    Field,
    Variant,
    CleanupParameter,
}
#[repr(u32)]
#[derive(Clone, Copy)]
enum Binding {
    Representation,
    Field,
    Variant,
    CleanupResult,
    CleanupParameter,
}
#[repr(u32)]
enum Problem {
    Contracts,
    Texture,
    Void,
    Never,
    Tile,
    TaskArguments,
    TaskOverflow,
    OwnedArguments,
    ReleaseForm,
    ReleaseShape,
    DatasetView,
    OwnedCycle,
    ReleaseResult,
    ReleasePayload,
    ResultArguments,
    ResultType,
    ResultTile,
    ResultOverflow,
    ArrayArguments,
    ArrayType,
    ArrayTile,
    ArrayLength,
    ArrayOverflow,
    BuiltinArguments,
    RecordArguments,
    RecordType,
    RecordTile,
    Family,
    RecordValue,
    RecordDomain,
    RecordCycle,
    EnumScalar,
    VariantScalar,
    DuplicateVariantName,
    DuplicateTag,
    VariantTile,
    VariantOverflow,
    DuplicateField,
    FieldOverflow,
    AlignedOverflow,
    Stride,
    DatasetViewSpaced,
}

#[derive(Clone, Copy)]
struct Context<'a> {
    world: &'a World,
    source: &'a Source,
    span: Span,
    module: &'a str,
    imports: &'a crate::names::Imports,
}
struct RecordState<'a> {
    source: &'a syntax::Record,
    context: Context<'a>,
    key: String,
    arguments: Vec<Ty>,
    values: Vec<u32>,
    bindings: Arc<generics::Bindings>,
    ty: Option<Ty>,
    representation: Option<Ty>,
    variants: Vec<ir::Variant>,
}
struct ReleaseState {
    name: String,
    owner: Option<Ty>,
    instance: Option<generics::Instance>,
}
enum InputOwner<'a> {Borrowed(&'a TypeName),Shared(Arc<TypeName>)}
// A direct view into the one actual input tree. Root calls borrow their input;
// bound inputs share their existing allocation with real child consumers.
struct TypeInput<'a> {owner:InputOwner<'a>,value:*const TypeName}
impl<'a> TypeInput<'a> {
    fn borrowed(value:&'a TypeName)->Self {Self{owner:InputOwner::Borrowed(value),value}}
    fn shared(value:&Arc<TypeName>)->Self {Self{owner:InputOwner::Shared(value.clone()),value:Arc::as_ptr(value)}}
    fn child(&self,value:TypeInfo)->Self {
        let owner=match &self.owner {
            InputOwner::Borrowed(root)=>InputOwner::Borrowed(root),
            InputOwner::Shared(root)=>InputOwner::Shared(root.clone()),
        };
        Self{owner,value:value.value.cast()}
    }
}
impl std::ops::Deref for TypeInput<'_> {
    type Target=TypeName;
    fn deref(&self)->&TypeName {unsafe{&*self.value}}
}

struct Frame<'a> {
    context: Context<'a>,
    input: TypeInput<'a>,
    builtin: Builtin,
    referenced: bool,
    stack: *mut ActiveTypes,
    current: Option<Ty>,
    record: Option<RecordState<'a>>,
    release: Option<ReleaseState>,
    payloads: Vec<Ty>,
    // One actual bound temporary, kept at a stable address for B's borrow.
    // It is moved here, not cloned into a source/type mirror.
    bound: Option<Arc<TypeName>>,
    field_count: Option<Shape>,
    reference: Option<TypeName>,
    error: Option<Diagnostic>,
}
impl Frame<'_> {
    fn referenced_layout(&self) -> bool {
        self.referenced || self.input.view
    }
}
// Only this active native call borrows data mutably. Moving the active-frame Vec
// cannot move the source tree or a shared bound input referenced by a cursor.
struct ActiveFrame<'a> {state:TypeState,data:Frame<'a>}
impl<'a> ActiveFrame<'a> {
    fn new(context:Context<'a>,input:TypeInput<'a>,stack:*mut ActiveTypes,referenced:bool)->Self {
        let descriptor=TypeInfo::of(&input);
        let builtin=Builtin::recognize(&input.name);
        let state=unsafe{type_start(descriptor,builtin.kind)};
        Self{state,data:Frame{context,input,builtin,referenced,stack,current:None,record:None,release:None,
            payloads:Vec::new(),bound:None,field_count:None,reference:None,error:None}}
    }
}

unsafe fn frame<'a>(raw: *mut c_void) -> &'a mut Frame<'a> {
    unsafe { &mut *raw.cast() }
}
unsafe fn input<'a>(value: TypeInfo) -> &'a TypeName {
    unsafe { &*value.value.cast::<TypeName>() }
}
fn scope<'a>(
    context: Context<'a>,
    record: &Option<RecordState<'a>>,
    release: &Option<ReleaseState>,
    site: Site,
    index: u64,
) -> Context<'a> {
    match site {
        Site::Root => context,
        Site::Record => record.as_ref().unwrap().context,
        Site::Field => {
            let r = record.as_ref().unwrap();
            Context {
                span: r.source.fields().at(index as usize).span(),
                ..r.context
            }
        }
        Site::Variant => {
            let r = record.as_ref().unwrap();
            Context {
                span: r.source.variants().at(index as usize).span(),
                ..r.context
            }
        }
        Site::CleanupParameter => {
            // Instance formation shares this World declaration's Definition Arc.
            let d=&context.world.functions[&release.as_ref().unwrap().name];
            Context {
                world: context.world,
                source: &d.source,
                span: d.function.params().at(0).span(),
                module: &d.module,
                imports: &d.imports,
            }
        }
    }
}
unsafe extern "C" fn failure(
    raw: *mut c_void,
    site: Site,
    index: u64,
    problem: Problem,
    detail: u64,
) {
    let f = unsafe { frame(raw) };
    let c = scope(f.context, &f.record, &f.release, site, index);
    let (code, message): (&'static str, String) = match problem {
        Problem::Contracts => ("B225", "输入／输出合同属于cfn函数签名".into()),
        Problem::Texture => (
            "B239",
            "texture2d／texture3d 只能作为 read 资源参数，不能作为普通值存储或返回".into(),
        ),
        Problem::Void => ("B228", "void 只能表示函数无返回值，不能作为数据类型".into()),
        Problem::Never => (
            "B228",
            "never 表示函数没有正常返回路径，不提供可存储的数据值".into(),
        ),
        Problem::Tile => (
            "B207",
            "tile<T> 只能作为 cooperative 函数的只读借用参数，不能存储或返回".into(),
        ),
        Problem::TaskArguments => ("B224", "任务类型需要一个类型实参".into()),
        Problem::TaskOverflow => ("B224", "任务错误载荷布局过大".into()),
        Problem::OwnedArguments => ("B224", "owned<T,F>需要载荷类型与静态释放函数".into()),
        Problem::ReleaseForm => ("B224", "释放函数由载荷推导泛型，声明处使用函数名称".into()),
        Problem::ReleaseShape => (
            "B224",
            "释放函数必须是接收一个按值载荷并返回void的普通on cpu函数".into(),
        ),
        Problem::DatasetView => ("B033", "dataset元素不能保存view借用".into()),
        Problem::DatasetViewSpaced => ("B033", "dataset 元素不能保存view借用".into()),
        Problem::OwnedCycle => ("B224", "释放函数的载荷合同不能递归要求同一拥有包装".into()),
        Problem::ReleaseResult => ("B224", "释放函数必须返回void".into()),
        Problem::ReleasePayload => {
            let r = f.release.as_ref().unwrap();
            let owner = r.owner.as_ref().unwrap();
            (
                "B124",
                format!(
                    "释放函数 {} 需要 {}，实际拥有载荷为 {}",
                    r.name,
                    f.current.as_ref().unwrap().name,
                    owner.arguments[0].name
                ),
            )
        }
        Problem::ResultArguments => ("B269", "result<T,E> 需要成功及错误两个类型".into()),
        Problem::ResultType => ("B269", "结果实参需要类型".into()),
        Problem::ResultTile => ("B269", "tile 是执行域借用，不能作为拥有结果载荷".into()),
        Problem::ResultOverflow => ("B269", "结果布局超过 u32 字节地址范围".into()),
        Problem::ArrayArguments => ("B238", "array<T,N> 需要元素类型和固定长度".into()),
        Problem::ArrayType => ("B238", "array 首参数需要值类型".into()),
        Problem::ArrayTile => ("B238", "tile 是执行域借用，不能作为拥有数组元素".into()),
        Problem::ArrayLength => ("B238", "array 长度需要 u32 编译期表达式".into()),
        Problem::ArrayOverflow => ("B238", "array 布局超过 u32 字节地址范围".into()),
        Problem::BuiltinArguments => ("B232", "内置数值类型不接受记录类型实参".into()),
        Problem::RecordArguments => {
            let r = f.record.as_ref().unwrap();
            (
                "B232",
                format!(
                    "类型 {} 需要 {} 个类型及 const 实参，实际为 {}",
                    r.key,
                    r.source.types().len() + r.source.values().len(),
                    f.input.arguments.len()
                ),
            )
        }
        Problem::RecordType => ("B232", "此记录位置需要普通值类型".into()),
        Problem::RecordTile => ("B232", "tile借用不能作为拥有类型实参".into()),
        Problem::Family => {
            let r = f.record.as_ref().unwrap();
            (
                "B232",
                format!(
                    "类型 {} 不属于 {} 的允许集合",
                    f.current.as_ref().unwrap().name,
                    r.source.types().at(index as usize).name()
                ),
            )
        }
        Problem::RecordValue => ("B235", "记录 const 实参需要 u32 编译期表达式".into()),
        Problem::RecordDomain => {
            let r = f.record.as_ref().unwrap();
            (
                "B235",
                format!(
                    "记录 const 实参 {detail} 不属于 {} 的允许值域",
                    r.source.values().at(index as usize).name()
                ),
            )
        }
        Problem::RecordCycle => ("B032", "结构体不能递归包含自身".into()),
        Problem::EnumScalar => ("B268", "编号枚举的表示类型需要整数标量".into()),
        Problem::VariantScalar => ("B268", "带载荷变体的表示类型需要 u32 或 i32".into()),
        Problem::DuplicateVariantName => ("B268", "同一变体名称不能重复".into()),
        Problem::DuplicateTag => ("B268", "带载荷变体的编号必须唯一，才能确定活动载荷".into()),
        Problem::VariantTile => ("B269", "tile是执行域借用，不能作为变体载荷".into()),
        Problem::VariantOverflow => ("B238", "变体布局超过u32字节地址范围".into()),
        Problem::DuplicateField => {
            let r = f.record.as_ref().unwrap();
            (
                "B034",
                format!("重复字段 {}", r.source.fields().at(index as usize).name()),
            )
        }
        Problem::FieldOverflow => ("B238", "记录布局超过 u32 字节地址范围".into()),
        Problem::AlignedOverflow => ("B238", "记录对齐后超过 u32 字节地址范围".into()),
        Problem::Stride => {
            let ty = f.record.as_ref().unwrap().ty.as_ref().unwrap();
            (
                "B241",
                format!(
                    "记录 stride {detail} 必须容纳自然布局 {} 且是对齐 {} 的倍数",
                    ty.size, ty.align
                ),
            )
        }
    };
    f.error = Some(Diagnostic {
        source: c.source.clone(),
        span: c.span,
        code,
        message,
    });
}
async fn function(f:&mut Frame<'_>)->Result<()> {
    let c=f.context;
    let value=unsafe { c.world.call(crate::c_function::reference(c.world,&f.input,c.source,c.span,c.module,c.imports)).await }?;
    f.current=Some(value.into_ty());Ok(())
}

unsafe extern "C" fn builtin(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.current = Ty::from_builtin(f.builtin);
}
unsafe extern "C" fn unit(raw: *mut c_void) {
    unsafe { frame(raw) }.current = Some(Ty::unit());
}
unsafe extern "C" fn view(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    let element = f.current.take().unwrap();
    f.current = Some(Ty {
        name: format!("view<{}>", element.name),
        arguments: Vec::new(),
        values: Vec::new(),
        size: 24,
        align: 8,
        components: vec![
            (ir::Scalar::U32, 0),
            (ir::Scalar::U32, 4),
            (ir::Scalar::U32, 8),
            (ir::Scalar::U32, 12),
            (ir::Scalar::U32, 16),
        ],
        fields: Vec::new(),
        view: Some(Box::new(element)),
        array: None,
        enumeration: false,
        result: false,
        variants: Vec::new(),
        dataset: None,
        cleanup: None,
        function: None,
    });
}
unsafe extern "C" fn argument(parent: *mut c_void, index: u64) -> TypeInfo {
    match &unsafe { &*parent.cast::<TypeName>() }.arguments[index as usize] {
        GenericArgument::Type(value) => TypeInfo::of(value),
        GenericArgument::Value(_) => TypeInfo::absent(),
    }
}
async fn dataset(f:&mut Frame<'_>,value:TypeInfo,site:Site,index:u64)->Result<()> {
    let c=scope(f.context,&f.record,&f.release,site,index);
    let syntax=f.current.as_ref().unwrap().syntax();
    let count=unsafe { c.world.call(c.world.shape(&input(value).count,c.source,c.span,c.module,c.imports)).await }?;
    f.current=Some(Ty::owned_dataset(syntax,count));Ok(())
}

unsafe extern "C" fn cleanup(raw: *mut c_void, value: TypeInfo) -> CleanupInfo {
    let f = unsafe { frame(raw) };
    let name = unsafe { input(value) };
    let c = f.context;
    let key = if name.canonical && c.world.functions.contains_key(&name.name) {
        Some(name.name.clone())
    } else {
        c.world
            .resolve(&name.name, c.module, c.imports, true)
            .unique()
    };
    let Some(key) = key else {
        f.error = Some(Diagnostic {
            source: c.source.clone(),
            span: c.span,
            code: "B158",
            message: format!("未知或未导出的释放函数 {}", name.name),
        });
        return CleanupInfo {
            ready: 0,
            ordinary: 0,
            cpu: 0,
            parameters: 0,
            value_parameter: 0,
        };
    };
    let function = &c.world.functions[&key].function;
    let parameters = function.params();
    let info = CleanupInfo {
        ready: 1,
        ordinary: u32::from(function.kind() == FunctionKind::Value),
        cpu: u32::from(function.target() == Target::Cpu),
        parameters: parameters.len() as u64,
        value_parameter: u32::from(
            parameters.len() != 0 && parameters.at(0).access() == Access::Value,
        ),
    };
    f.release = Some(ReleaseState {
        name: key,
        owner: None,
        instance: None,
    });
    info
}
unsafe extern "C" fn owner(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    let referenced = f.referenced_layout();
    let r = f.release.as_mut().unwrap();
    let mut ty = Ty::owned(f.current.take().unwrap(), r.name.clone());
    if referenced {
        ty.components.clear();
    }
    r.owner = Some(ty);
}
unsafe extern "C" fn cleanup_identity(raw: *mut c_void) -> Bytes {
    let f = unsafe { frame(raw) };
    Bytes::new(&f.release.as_ref().unwrap().owner.as_ref().unwrap().name)
}
async fn specialize_cleanup(f:&mut Frame<'_>)->Result<()> {
    let r=f.release.as_mut().unwrap();
    let definition=&f.context.world.functions[&r.name];
    let instance=unsafe { f.context.world.call(crate::generics::specialize(f.context.world,&r.name,
        &[crate::generics::Actual::value(&r.owner.as_ref().unwrap().arguments[0])],None,
        (&definition.source,&definition.module,&definition.imports),definition.function.span())).await }
        .map_err(|error|Diagnostic{source:f.context.source.clone(),span:f.context.span,code:error.code,
            message:format!("释放函数 {}：{}",r.name,error.message)})?;
    r.instance=Some(instance);Ok(())
}

async fn bind(f:&mut Frame<'_>,which:Binding,index:u64)->Result<TypeInfo> {
    let value=match which {
        Binding::Representation|Binding::Field|Binding::Variant=>{
            let r=f.record.as_ref().unwrap();
            let(node,span)=match which {
                Binding::Representation=>(r.source.enumeration().unwrap(),r.source.span()),
                Binding::Field=>{let field=r.source.fields().at(index as usize);(field.ty(),field.span())},
                _=>{let variant=r.source.variants().at(index as usize);(variant.payload(),variant.span())},
            };
            unsafe { f.context.world.call(r.bindings.type_name(f.context.world,&node,
                (r.context.source,r.context.module,r.context.imports),span)).await }?
        }
        Binding::CleanupResult=>{
            let i=f.release.as_ref().unwrap().instance.as_ref().unwrap();let d=&i.definition;
            unsafe { f.context.world.call(i.bindings.type_name(f.context.world,&d.function.result(),
                (&d.source,&d.module,&d.imports),d.function.span())).await }?
        }
        Binding::CleanupParameter=>{
            let i=f.release.as_ref().unwrap().instance.as_ref().unwrap();let d=&i.definition;
            let parameter=d.function.params().at(0);
            unsafe { f.context.world.call(i.bindings.type_name(f.context.world,&parameter.ty(),
                (&d.source,&d.module,&d.imports),parameter.span())).await }?
        }
    };
    f.bound=Some(Arc::new(value));Ok(TypeInfo::of(f.bound.as_ref().unwrap()))
}

unsafe extern "C" fn owner_matches(raw: *mut c_void) -> u32 {
    let f = unsafe { frame(raw) };
    let expected = f.current.as_ref().unwrap();
    let payload = &f
        .release
        .as_ref()
        .unwrap()
        .owner
        .as_ref()
        .unwrap()
        .arguments[0];
    u32::from(if let (Some(expected), Some(actual)) = (&expected.dataset, &payload.dataset) {
        expected == actual
    } else {
        expected.same_layout(payload)
    })
}
unsafe extern "C" fn use_owner(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.current = f.release.as_mut().unwrap().owner.take();
}
unsafe extern "C" fn save_payload(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.payloads.push(f.current.take().unwrap());
}
unsafe extern "C" fn result(raw: *mut c_void) -> u32 {
    let f = unsafe { frame(raw) };
    let error = f.payloads.pop().unwrap();
    let ok = f.payloads.pop().unwrap();
    f.current = if f.referenced_layout() { Ty::result_layout(ok, error) } else { Ty::result(ok, error) };
    u32::from(f.current.is_some())
}
async fn shape_argument(f:&mut Frame<'_>,index:u64)->Result<u32> {
    let c=f.context;let shape=f.input.arguments[index as usize].borrowed_shape().unwrap();
    Ok(unsafe { c.world.call(crate::check::borrowed_shape(c.world,Some(shape),c.source,c.span,c.module,c.imports)).await }?.unwrap())
}

unsafe extern "C" fn array_size(raw: *mut c_void, count: u32) -> u64 {
    let f = unsafe { frame(raw) };
    let element = f.current.as_ref().unwrap();
    unsafe { ir::fixed_array_layout(element.size, element.align, count) }.size
}
unsafe extern "C" fn array(raw: *mut c_void, count: u32, size: u32) {
    let f = unsafe { frame(raw) };
    let element = f.current.take().unwrap();
    let mut ty = Ty {
        name: format!("array<{},{}>", element.name, count),
        arguments: Vec::new(),
        values: vec![count],
        size,
        align: element.align,
        components: Vec::new(),
        fields: Vec::new(),
        view: None,
        array: Some(Box::new(element)),
        enumeration: false,
        result: false,
        variants: Vec::new(),
        dataset: None,
        cleanup: None,
        function: None,
    };
    if !f.referenced_layout() {
        ty.fill_components();
    }
    f.current = Some(ty);
}
#[repr(C)]
struct Cursor {
    value:TypeInfo,kind:Kind,stage:u32,wrap:u32,index:u64,
    temporary:TypeInfo,record:RecordInfo,scalar:u32,count:Count,
}
#[repr(C)]
struct TypeState {
    cursor: Cursor,
    members: OrderedStorage,
}
impl Drop for TypeState {
    fn drop(&mut self) {
        unsafe { type_release(self); }
    }
}

#[repr(u32)]
enum Query {Function=1,Dataset=3,SpecializeCleanup,Bind,ShapeArgument,Family,VariantTag,Reference,FieldCount,RecordStride}
#[repr(C)]
struct Request {kind:Query,site:Site,binding:Binding,index:u64,temporary:TypeInfo}

#[repr(C,u32)]
enum TypeReply { Unit, Bound(TypeInfo), Scalar(u32), Extent(Count) }

#[repr(C)]
struct Host {
    failure: unsafe extern "C" fn(*mut c_void, Site, u64, Problem, u64) -> (),
    builtin: unsafe extern "C" fn(*mut c_void) -> (),
    unit: unsafe extern "C" fn(*mut c_void) -> (),
    view: unsafe extern "C" fn(*mut c_void) -> (),
    argument: unsafe extern "C" fn(*mut c_void, u64) -> TypeInfo,
    cleanup: unsafe extern "C" fn(*mut c_void, TypeInfo) -> CleanupInfo,
    owner: unsafe extern "C" fn(*mut c_void) -> (),
    cleanup_identity: unsafe extern "C" fn(*mut c_void) -> Bytes,
    owner_matches: unsafe extern "C" fn(*mut c_void) -> u32,
    use_owner: unsafe extern "C" fn(*mut c_void) -> (),
    save_payload: unsafe extern "C" fn(*mut c_void) -> (),
    result: unsafe extern "C" fn(*mut c_void) -> u32,
    array_size: unsafe extern "C" fn(*mut c_void, u32) -> u64,
    array: unsafe extern "C" fn(*mut c_void, u32, u32) -> (),
    record: unsafe extern "C" fn(*mut c_void) -> RecordInfo,
    type_argument: unsafe extern "C" fn(*mut c_void, u64) -> (),
    const_domain: unsafe extern "C" fn(*mut c_void, u64, u32) -> u32,
    const_argument: unsafe extern "C" fn(*mut c_void, u64, u32) -> (),
    arguments_done: unsafe extern "C" fn(*mut c_void) -> (),
    record_identity: unsafe extern "C" fn(*mut c_void) -> Bytes,
    simple_enum: unsafe extern "C" fn(*mut c_void) -> (),
    begin_variants: unsafe extern "C" fn(*mut c_void) -> (),
    member_name: unsafe extern "C" fn(*mut c_void, u32, u64) -> Bytes,
    variant: unsafe extern "C" fn(*mut c_void, u64, u32) -> (),
    variants_done: unsafe extern "C" fn(*mut c_void) -> u32,
    begin_record: unsafe extern "C" fn(*mut c_void) -> (),
    dataset_field: unsafe extern "C" fn(*mut c_void) -> TypeInfo,
    reference_dataset: unsafe extern "C" fn(*mut c_void, Count) -> (),
    field: unsafe extern "C" fn(*mut c_void, u64) -> u32,
    record_done: unsafe extern "C" fn(*mut c_void) -> u32,
    stride_accepts: unsafe extern "C" fn(*mut c_void, u32) -> u32,
    set_stride: unsafe extern "C" fn(*mut c_void, u32) -> (),
    use_record: unsafe extern "C" fn(*mut c_void) -> (),
    facts: unsafe extern "C" fn(*mut c_void) -> Facts,
    views: unsafe extern "C" fn(*mut c_void) -> u32,
    task: unsafe extern "C" fn(*mut c_void, u32) -> u32,
}
unsafe extern "C" {
    #[link_name="bootstrap.type_value::type_start"]
    fn type_start(value:TypeInfo,kind:Kind)->TypeState;
    #[link_name="bootstrap.type_value::type_release"]
    fn type_release(state:*mut TypeState);
    #[link_name="bootstrap.type_value::type_advance"]
    fn type_advance(frames:FramesHost,host:Host,reply:TypeReply,pending:*mut Request)->bool;
}
fn host() -> Host {
    Host {
        failure,
        builtin,
        unit,
        view,
        argument,
        cleanup,
        owner,
        cleanup_identity,
        owner_matches,
        use_owner,
        save_payload,
        result,
        array_size,
        array,
        record,
        type_argument,
        const_domain,
        const_argument,
        arguments_done,
        record_identity,
        simple_enum,
        begin_variants,
        member_name,
        variant,
        variants_done,
        begin_record,
        dataset_field,
        reference_dataset,
        field,
        record_done,
        stride_accepts,
        set_stride,
        use_record,
        facts,
        views,
        task,
    }
}


unsafe extern "C" fn record(raw: *mut c_void) -> RecordInfo {
    let f = unsafe { frame(raw) };
    let c = f.context;
    let key = if f.input.canonical {
        c.world
            .records
            .get_key_value(&f.input.name)
            .map(|(key, _)| key.to_owned())
    } else {
        c.world
            .resolve(&f.input.name, c.module, c.imports, false)
            .unique()
    };
    let Some(key) = key else {
        f.error = Some(Diagnostic {
            source: c.source.clone(),
            span: c.span,
            code: "B031",
            message: format!("未知或不明确的类型 {}", f.input.name),
        });
        return RecordInfo {
            ready: 0,
            types: 0,
            values: 0,
            fields: 0,
            variants: 0,
            enumeration: 0,
            stride: 0,
        };
    };
    let (source, s, m, i) = c.world.record(&key);
    let info = RecordInfo {
        ready: 1,
        types: source.types().len() as u64,
        values: source.values().len() as u64,
        fields: source.fields().len() as u64,
        variants: source.variants().len() as u64,
        enumeration: u32::from(source.enumeration().is_some()),
        stride: u32::from(source.stride().is_some()),
    };
    f.record = Some(RecordState {
        source,
        context: Context {
            world: c.world,
            source: s,
            span: source.span(),
            module: m,
            imports: i,
        },
        key,
        arguments: Vec::new(),
        values: Vec::new(),
        bindings: Arc::new(generics::Bindings::default()),
        ty: None,
        representation: None,
        variants: Vec::new(),
    });
    info
}
async fn family(f:&mut Frame<'_>,index:u64)->Result<bool> {
    let r=f.record.as_ref().unwrap();let parameter=r.source.types().at(index as usize);let c=r.context;
    unsafe { c.world.call(c.world.family_accepts(&parameter.family(),f.current.as_ref().unwrap(),
        c.source,c.span,c.module,c.imports,&mut *f.stack)).await }
}

unsafe extern "C" fn type_argument(raw: *mut c_void, index: u64) {
    let f = unsafe { frame(raw) };
    let r = f.record.as_mut().unwrap();
    let actual = f.current.take().unwrap();
    Arc::get_mut(&mut r.bindings).unwrap().add_type(
        r.source.types().at(index as usize).name(),
        actual.syntax(),
    );
    r.arguments.push(actual);
}
unsafe extern "C" fn const_domain(raw: *mut c_void, index: u64, value: u32) -> u32 {
    u32::from(unsafe { frame(raw) }
        .record
        .as_ref()
        .unwrap()
        .source
        .values()
        .at(index as usize)
        .accepts_const(value))
}
unsafe extern "C" fn const_argument(raw: *mut c_void, index: u64, value: u32) {
    let r = unsafe { frame(raw) }.record.as_mut().unwrap();
    r.values.push(value);
    Arc::get_mut(&mut r.bindings).unwrap().add_value(
        r.source.values().at(index as usize).name(),
        value,
    );
}
unsafe extern "C" fn arguments_done(raw: *mut c_void) {
    let r = unsafe { frame(raw) }.record.as_mut().unwrap();
    if !r.arguments.is_empty() || !r.values.is_empty() {
        r.key = generics::key(
            &r.key,
            r.arguments.iter().map(|ty| ty.name.as_str()),
            &r.values,
        );
    }
}
unsafe extern "C" fn record_identity(raw: *mut c_void) -> Bytes {
    Bytes::new(&unsafe { frame(raw) }.record.as_ref().unwrap().key)
}
unsafe extern "C" fn simple_enum(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    let ty = f.current.as_mut().unwrap();
    ty.name = f.record.as_ref().unwrap().key.clone();
    ty.enumeration = true;
}
unsafe extern "C" fn begin_variants(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.record.as_mut().unwrap().representation = f.current.take();
}
unsafe extern "C" fn member_name(raw: *mut c_void, variant: u32, index: u64) -> Bytes {
    let source = unsafe { frame(raw) }.record.as_ref().unwrap().source;
    if variant != 0 {
        Bytes::new(source.variants().at(index as usize).name())
    } else {
        Bytes::new(source.fields().at(index as usize).name())
    }
}
async fn variant_tag(f:&mut Frame<'_>,index:u64)->Result<u32> {
    let r=f.record.as_ref().unwrap();let variant=r.source.variants().at(index as usize);
    let expression=variant.discriminant();let c=r.context;
    unsafe { c.world.call(crate::check::variant_discriminant(c.world,&format!("{}::{}",r.key,variant.name()),
        c.source,c.module,c.imports,r.representation.as_ref().unwrap(),&expression,&r.bindings)).await }
}

unsafe extern "C" fn variant(raw: *mut c_void, index: u64, tag: u32) {
    let f = unsafe { frame(raw) };
    let r = f.record.as_mut().unwrap();
    r.variants.push(ir::Variant {
        name: r.source.variants().at(index as usize).name().to_owned(),
        discriminant: tag,
        ty: Box::new(f.current.take().unwrap()),
    });
}
unsafe extern "C" fn variants_done(raw: *mut c_void) -> u32 {
    let f = unsafe { frame(raw) };
    let make = if f.referenced_layout() { Ty::variant_layout } else { Ty::variant };
    let r = f.record.as_mut().unwrap();
    let tag = r.representation.as_ref().unwrap().components[0].0;
    r.ty = make(
        r.key.clone(),
        mem::take(&mut r.arguments),
        mem::take(&mut r.values),
        tag,
        mem::take(&mut r.variants),
    );
    u32::from(r.ty.is_some())
}
unsafe extern "C" fn begin_record(raw: *mut c_void) {
    let r = unsafe { frame(raw) }.record.as_mut().unwrap();
    r.ty = Some(Ty {
        name: r.key.clone(),
        arguments: mem::take(&mut r.arguments),
        values: mem::take(&mut r.values),
        size: 0,
        align: 1,
        components: Vec::new(),
        fields: Vec::new(),
        view: None,
        array: None,
        enumeration: false,
        result: false,
        variants: Vec::new(),
        dataset: None,
        cleanup: None,
        function: None,
    });
}
unsafe extern "C" fn dataset_field(raw: *mut c_void) -> TypeInfo {
    let f = unsafe { frame(raw) };
    let value = Arc::get_mut(f.bound.as_mut().unwrap()).unwrap();
    value.dataset = false;
    f.field_count = value.count.take();
    TypeInfo::of(value)
}
async fn reference(f:&mut Frame<'_>,value:TypeInfo,site:Site,index:u64)->Result<()> {
    let c=scope(f.context,&f.record,&f.release,site,index);
    let value=unsafe { c.world.call(c.world.type_reference(input(value),c.source,c.span,c.module,c.imports)).await }?;
    f.reference=Some(value);Ok(())
}

async fn field_count(f:&mut Frame<'_>,index:u64)->Result<Count> {
    let c=scope(f.context,&f.record,&f.release,Site::Field,index);
    let value=unsafe { c.world.call(c.world.shape(&f.field_count,c.source,c.span,c.module,c.imports)).await }?;
    Ok(Count{present:u32::from(value.is_some()),value:value.unwrap_or(0)})
}

unsafe extern "C" fn reference_dataset(raw: *mut c_void, count: Count) {
    let f = unsafe { frame(raw) };
    f.current = Some(Ty::owned_dataset(
        f.reference.take().unwrap(),
        (count.present != 0).then_some(count.value),
    ));
}
unsafe extern "C" fn field(raw: *mut c_void, index: u64) -> u32 {
    let f = unsafe { frame(raw) };
    let field = f.current.take().unwrap();
    let referenced = f.referenced_layout();
    let r = f.record.as_mut().unwrap();
    let ty = r.ty.as_mut().unwrap();
    let offset = if referenced { ty.place_field_layout(&field) } else { ty.append_field_layout(&field) };
    match offset {
        Some(offset) => {
            ty.fields.push((
                r.source.fields().at(index as usize).name().to_owned(),
                offset,
                Box::new(field),
            ));
            1
        }
        None => 0,
    }
}
unsafe extern "C" fn record_done(raw: *mut c_void) -> u32 {
    u32::from(unsafe { frame(raw) }
        .record
        .as_mut()
        .unwrap()
        .ty
        .as_mut()
        .unwrap()
        .finish_record_layout()
        .is_some())
}
async fn record_stride(f:&mut Frame<'_>)->Result<u32> {
    let r=f.record.as_ref().unwrap();let c=r.context;
    unsafe { c.world.call(c.world.source_shape(&r.source.stride().unwrap(),&r.bindings,
        c.source,c.span,c.module,c.imports)).await }
}

unsafe extern "C" fn stride_accepts(raw: *mut c_void, stride: u32) -> u32 {
    let ty = unsafe { frame(raw) }
        .record
        .as_ref()
        .unwrap()
        .ty
        .as_ref()
        .unwrap();
    u32::from(unsafe { super::accepts_record_stride(ty.size, ty.align, stride) })
}
unsafe extern "C" fn set_stride(raw: *mut c_void, stride: u32) {
    unsafe { frame(raw) }
        .record
        .as_mut()
        .unwrap()
        .ty
        .as_mut()
        .unwrap()
        .size = stride;
}
unsafe extern "C" fn use_record(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.current = f.record.as_mut().unwrap().ty.take();
}
unsafe extern "C" fn facts(raw: *mut c_void) -> Facts {
    Facts::of(unsafe { frame(raw) }.current.as_ref().unwrap())
}
unsafe extern "C" fn views(raw: *mut c_void) -> u32 {
    u32::from(unsafe { frame(raw) }
        .current
        .as_ref()
        .unwrap()
        .contains_views())
}
unsafe extern "C" fn task(raw: *mut c_void, error: u32) -> u32 {
    let f = unsafe { frame(raw) };
    let payload = f.current.take().unwrap();
    f.current = if error != 0 {
        if f.referenced_layout() { Ty::task_start_error_layout(payload) } else { Ty::task_start_error(payload) }
    } else {
        Some(Ty::task(payload))
    };
    u32::from(f.current.is_some())
}

#[repr(C)]
struct FrameView {
    state: *mut TypeState,
    context: *mut c_void,
    active: *mut ActiveTypes,
}
#[repr(C)]
struct FramesHost {
    context: *mut c_void,
    top: unsafe extern "C" fn(*mut c_void) -> FrameView,
    child: unsafe extern "C" fn(*mut c_void, FrameView, TypeInfo, Site, u64),
    finish: unsafe extern "C" fn(*mut c_void) -> bool,
}
struct TypeFrames<'a> {
    frames: Vec<ActiveFrame<'a>>,
    result: mem::MaybeUninit<Result<Ty>>,
}
unsafe extern "C" fn top_frame(context: *mut c_void) -> FrameView {
    let walk = unsafe { &mut *context.cast::<TypeFrames<'_>>() };
    let active = walk.frames.last_mut().unwrap();
    let stack = active.data.stack;
    FrameView { state: &mut active.state, context: ptr::from_mut(&mut active.data).cast(), active: stack }
}
unsafe extern "C" fn push_child(context: *mut c_void, frame: FrameView, value: TypeInfo, site: Site, index: u64) {
    let walk = unsafe { &mut *context.cast::<TypeFrames<'_>>() };
    let parent = unsafe { &*frame.context.cast::<Frame<'_>>() };
    let scope = scope(parent.context, &parent.record, &parent.release, site, index);
    let input = match site {
        Site::Root => parent.input.child(value),
        _ => TypeInput::shared(parent.bound.as_ref().unwrap()),
    };
    let child = ActiveFrame::new(scope, input, frame.active, parent.referenced_layout());
    walk.frames.push(child);
}
unsafe extern "C" fn finish_frame(context: *mut c_void) -> bool {
    let walk = unsafe { &mut *context.cast::<TypeFrames<'_>>() };
    let finished = walk.frames.pop().unwrap();
    let result = match finished.data.error {
        Some(error) => Err(error),
        None => Ok(finished.data.current.unwrap()),
    };
    match (result, walk.frames.last_mut()) {
        (Ok(ty), Some(parent)) => { parent.data.current=Some(ty); true }
        (result, _) => { walk.result.write(result); false }
    }
}

pub(super) async fn resolve(
    world:&World,value:&TypeName,source:&Source,span:Span,module:&str,imports:&crate::names::Imports,
    stack:&mut ActiveTypes,
)->Result<Ty> {
    let context=Context{world,source,span,module,imports};
    let root=ActiveFrame::new(context,TypeInput::borrowed(value),stack,false);
    let mut walk=TypeFrames{frames:vec![root],result:mem::MaybeUninit::uninit()};
    let mut pending=mem::MaybeUninit::uninit();
    let mut reply=TypeReply::Unit;
    while unsafe { type_advance(FramesHost {
        context:ptr::from_mut(&mut walk).cast(),top:top_frame,child:push_child,finish:finish_frame,
    },host(),reply,pending.as_mut_ptr()) } {
        let request=unsafe { pending.assume_init_read() };
        let active=&mut walk.frames.last_mut().unwrap().data;
        reply=match request.kind {
            Query::Function=>{unsafe { world.call(function(active)).await }?;TypeReply::Unit}
            Query::Dataset=>{unsafe { world.call(dataset(active,request.temporary,request.site,request.index)).await }?;TypeReply::Unit}
            Query::SpecializeCleanup=>{unsafe { world.call(specialize_cleanup(active)).await }?;TypeReply::Unit}
            Query::Bind=>TypeReply::Bound(unsafe { world.call(bind(active,request.binding,request.index)).await }?),
            Query::ShapeArgument=>TypeReply::Scalar(unsafe { world.call(shape_argument(active,request.index)).await }?),
            Query::Family=>TypeReply::Scalar(u32::from(unsafe { world.call(family(active,request.index)).await }?)),
            Query::VariantTag=>TypeReply::Scalar(unsafe { world.call(variant_tag(active,request.index)).await }?),
            Query::Reference=>{unsafe { world.call(reference(active,request.temporary,request.site,request.index)).await }?;TypeReply::Unit}
            Query::FieldCount=>TypeReply::Extent(unsafe { world.call(field_count(active,request.index)).await }?),
            Query::RecordStride=>TypeReply::Scalar(unsafe { world.call(record_stride(active)).await }?),
        };
    }
    unsafe { walk.result.assume_init() }
}

pub(super) mod reference {
    use crate::*;
    use super::super::RecordDeclaration;
    use crate::{ir::layout::{Builtin,Kind},syntax::wire::Optional};
    use std::{borrow::Cow,ffi::c_void,mem::{self,MaybeUninit},ptr,slice,str,sync::Arc};

    #[repr(C)]
    #[derive(Clone,Copy)]
    struct Name { bytes:*const u8,length:u64 }
    impl Name {
        fn new(value:&str)->Self {Self{bytes:value.as_ptr(),length:value.len() as u64}}
        unsafe fn text<'a>(self)->&'a str {unsafe{str::from_utf8_unchecked(slice::from_raw_parts(self.bytes,self.length as usize))}}
    }
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct Reference {kind:Kind,wrappers:u32,resource:u32,pending_count:u32,arguments:u64,name:Name}
    #[repr(C)]
    struct Argument {reference:*const c_void,wrappers:u32,arguments:u64,literal:Optional<u32>}
    #[repr(C)]
    struct Parameters {present:u32,types:u64,count:u64}
    #[repr(u32)]
    #[derive(Clone,Copy)]
    enum Code {Owned=224,Void=228,Ordinary=232,Array=238,Result=269}
    impl Code {
        fn text(self)->&'static str {match self {Self::Owned=>"B224",Self::Void=>"B228",Self::Ordinary=>"B232",Self::Array=>"B238",Self::Result=>"B269"}}
    }
    #[repr(u32)]
    enum Problem {Arity,Type,ReleaseType,ReleaseForm}
    #[repr(u32)]
    enum Need {Done,Function,Type,Value,Count}
    #[repr(C)]
    struct Cursor {source:Reference,types:u64,count:u64,index:u64,code:Code,canonical:u32,stage:u32,reference:*const c_void}
    #[repr(C)]
    struct Host {
        resource:unsafe extern "C" fn(*mut c_void),
        record:unsafe extern "C" fn(*mut c_void)->Parameters,
        reserve:unsafe extern "C" fn(*mut c_void,u64),
        argument:unsafe extern "C" fn(*mut c_void,u64)->Argument,
        append_value:unsafe extern "C" fn(*mut c_void,u32),
        append_release:unsafe extern "C" fn(*mut c_void,*const c_void)->u32,
        fail:unsafe extern "C" fn(*mut c_void,Code,Problem,u64),
        finish:unsafe extern "C" fn(*mut c_void,u32,Name),
    }
    unsafe extern "C" {
        #[link_name="bootstrap.type_reference::start"]
        fn start(source:Reference)->Cursor;
        #[link_name="bootstrap.type_reference::step"]
        fn step(state:*mut Cursor,context:*mut c_void,host:Host)->Need;
    }
    struct Frame<'world, 'a> {
        world:&'world World,input:&'a TypeName,source:&'a Source,span:Span,module:&'a str,imports:&'a crate::names::Imports,
        name:&'a str,resolved:Option<String>,record:Option<&'world RecordDeclaration>,
        arguments:Vec<GenericArgument>,count:Option<u32>,
        result:MaybeUninit<TypeName>,error:Option<Diagnostic>,
    }
    unsafe fn frame<'world, 'a>(raw:*mut c_void)->&'a mut Frame<'world, 'a> {unsafe{&mut *raw.cast()}}
    fn wrappers(value:&TypeName)->u32 {u32::from(value.dataset)|(u32::from(value.view)<<1)|(u32::from(value.tile)<<2)}
    unsafe extern "C" fn resource(raw:*mut c_void) {
        let f=unsafe{frame(raw)};let mut value=f.input.clone();value.canonical=false;f.result.write(value);
    }
    unsafe extern "C" fn record(raw:*mut c_void)->Parameters {
        let f=unsafe{frame(raw)};
        let key=if f.input.canonical {f.world.records.get_key_value(&f.input.name).map(|(key,_)|key.to_owned())}
            else {f.world.resolve(&f.input.name,f.module,f.imports,false).unique()};
        let Some(key)=key else {
            f.error=Some(Diagnostic{source:f.source.clone(),span:f.span,code:"B031",message:format!("未知或不明确的类型 {}",f.input.name)});
            return Parameters{present:0,types:0,count:0};
        };
        let declaration=f.world.record(&key);
        let record=&declaration.0;
        let types=record.types().len() as u64;let count=types+record.values().len() as u64;
        f.record=Some(declaration);f.resolved=Some(key);
        Parameters{present:1,types,count}
    }
    unsafe extern "C" fn reserve(raw:*mut c_void,count:u64) {unsafe{frame(raw)}.arguments.reserve(count as usize);}
    unsafe extern "C" fn argument(raw:*mut c_void,index:u64)->Argument {
        let f=unsafe{frame(raw)};
        match &f.input.arguments[index as usize] {
            GenericArgument::Type(value) => Argument { reference: (value as *const TypeName).cast(),
                wrappers: wrappers(value), arguments: value.arguments.len() as u64, literal: Optional::none() },
            GenericArgument::Value(value) => {
                let literal=match value {
                    Shape::Literal(value) => Optional::some(*value),
                    _ => Optional::none(),
                };
                Argument { reference: ptr::null(), wrappers: 0, arguments: 0, literal }
            }
        }
    }
    unsafe extern "C" fn append_value(raw:*mut c_void, value:u32) {
        unsafe { frame(raw) }.arguments.push(GenericArgument::Value(Shape::Literal(value)));
    }
    unsafe extern "C" fn append_release(raw:*mut c_void,value:*const c_void)->u32 {
        let f=unsafe{frame(raw)};let value=unsafe{&*value.cast::<TypeName>()};
        let key=if value.canonical && f.world.functions.contains_key(&value.name) {Some(value.name.clone())}
            else {f.world.resolve(&value.name,f.module,f.imports,true).unique()};
        match key {
            Some(key)=>{let mut value=TypeName::named(key);value.canonical=true;f.arguments.push(GenericArgument::Type(value));1},
            None=>{f.error=Some(Diagnostic{source:f.source.clone(),span:f.span,code:"B158",message:format!("未知或未导出的释放函数 {}",value.name)});0},
        }
    }
    unsafe extern "C" fn fail(raw:*mut c_void,code:Code,problem:Problem,expected:u64) {
        let f=unsafe{frame(raw)};
        let message=match problem {
            Problem::Arity=>format!("类型 {} 需要 {expected} 个类型及const实参，实际为 {}",f.resolved.as_deref().unwrap_or(f.name),f.input.arguments.len()),
            Problem::Type=>"此位置需要类型实参".into(),
            Problem::ReleaseType=>"owned<T,F>需要载荷类型与静态释放函数".into(),
            Problem::ReleaseForm=>"释放函数由载荷推导泛型，声明处使用函数名称".into(),
        };
        f.error=Some(Diagnostic{source:f.source.clone(),span:f.span,code:code.text(),message});
    }
    unsafe extern "C" fn finish(raw:*mut c_void,canonical:u32,name:Name) {
        let f=unsafe{frame(raw)};
        f.result.write(TypeName{name:f.resolved.take().unwrap_or_else(||unsafe{name.text()}.into()),canonical:canonical!=0,
            arguments:mem::take(&mut f.arguments),dataset:f.input.dataset,view:f.input.view,tile:f.input.tile,
            count:f.count.map(Shape::Literal),contracts:f.input.contracts.clone()});
    }
    pub(in crate::frontend) struct BoundReference<'a> {
        pub(in crate::frontend) name: TypeName,
        record: Option<&'a RecordDeclaration>,
    }

    pub(in crate::frontend) async fn bind<'world>(world:&'world World,input:&TypeName,source:&Source,span:Span,
        module:&str,imports:&crate::names::Imports,builtin:Builtin)->Result<BoundReference<'world>> {
        let name=builtin.canonical(&input.name).unwrap_or(&input.name);
        let (count,pending_count)=match input.count.as_ref() {
            None => (None,0),
            Some(Shape::Literal(value)) => (Some(*value),0),
            Some(_) => (None,1),
        };
        let descriptor=Reference{kind:builtin.kind,wrappers:wrappers(input),resource:u32::from(input.is_texture()||input.is_acceleration()),
            pending_count,arguments:input.arguments.len() as u64,name:Name::new(name)};
        let mut f=Frame{world,input,source,span,module,imports,name,resolved:None,record:None,arguments:Vec::new(),count,result:MaybeUninit::uninit(),error:None};
        let mut cursor=unsafe{start(descriptor)};
        loop {
            let need=unsafe{step(&mut cursor,(&mut f as *mut Frame<'_, '_>).cast(),Host{resource,record,reserve,argument,append_value,append_release,fail,finish})};
            if let Some(error)=f.error.take(){return Err(error);}
            match need {
                Need::Done=>return Ok(BoundReference{name:unsafe{f.result.assume_init()},record:f.record}),
                Need::Function=>return unsafe{world.call(crate::c_function::reference(world,input,source,span,module,imports)).await}.map(|value|BoundReference{name:value.into_syntax(),record:None}),
                Need::Type=>{
                    let value=unsafe{&*cursor.reference.cast::<TypeName>()};
                    let builtin=Builtin::recognize(&value.name);
                    let bound=unsafe{world.call(bind(world,value,source,span,module,imports,builtin)).await}?;
                    f.arguments.push(GenericArgument::Type(bound.name));
                }
                Need::Value=>{
                    let Some(value)=input.arguments[cursor.index as usize].borrowed_shape()else{
                        return source.fail(span,"B235","const实参需要u32编译期表达式");
                    };
                    let value=unsafe{world.call(crate::check::borrowed_shape(world,Some(value),source,span,module,imports)).await}?;
                    f.arguments.push(GenericArgument::Value(Shape::Literal(value.unwrap())));
                }
                Need::Count=>f.count=unsafe{world.call(world.shape(&input.count,source,span,module,imports)).await}?,
            }
        }
    }

    #[repr(u32)]
    enum PathStart { Bind, FunctionNumeric, FunctionField }

    #[repr(C)]
    struct ContractPath {
        index: u64,
        count: u64,
    }

    #[repr(u32)]
    enum PathMember { Field, Variant, MissingType, MissingField }

    #[repr(u32)]
    enum PathAction {
        Layout, Specialize, Builtin, Length, Variant, LengthTail, VariantTail,
        MissingType, MissingField, RecordNumeric,
    }

    #[repr(C)]
    struct PathInput { kind: Kind, wrappers: u32, builtin: u32, field: Name }

    #[repr(C)]
    struct PathHost {
        context: *mut c_void,
        member: unsafe extern "C" fn(*mut c_void, Name) -> PathMember,
        ordinary_record: unsafe extern "C" fn(*mut c_void) -> u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.type_reference::contract_path_start"]
        fn contract_path_start(kind: Kind, wrappers: u32, remaining: u64) -> PathStart;
        #[link_name = "bootstrap.type_reference::contract_path_next"]
        fn contract_path_next(path: &mut ContractPath, input: PathInput, host: PathHost) -> PathAction;
        #[link_name = "bootstrap.type_reference::contract_path_bindings"]
        fn contract_path_bindings(types: usize, values: usize, host: BindingHost) -> BindingResult;
    }

    struct PathLookup<'world, 'a> {
        world: &'world World,
        name: &'a TypeName,
        module: &'a str,
        imports: &'a crate::names::Imports,
        record: Option<&'world RecordDeclaration>,
        selected: Option<(&'world RecordDeclaration, crate::syntax::Type)>,
    }

    impl<'world> PathLookup<'world, '_> {
        fn declaration(&self) -> Option<&'world RecordDeclaration> {
            self.record.or_else(|| {
                self.world.resolve(&self.name.name, self.module, self.imports, false)
                    .unique().map(|key| self.world.record(&key))
            })
        }
    }

    unsafe extern "C" fn path_member(raw: *mut c_void, field: Name) -> PathMember {
        let lookup = unsafe { &mut *raw.cast::<PathLookup<'_, '_>>() };
        let Some(declaration) = lookup.declaration() else { return PathMember::MissingType; };
        match declaration.0.contract_member(unsafe { field.text() }) {
            crate::syntax::ContractMember::Field(ty) => {
                lookup.selected = Some((declaration, ty));
                PathMember::Field
            }
            crate::syntax::ContractMember::Variant => PathMember::Variant,
            crate::syntax::ContractMember::Missing => PathMember::MissingField,
        }
    }

    unsafe extern "C" fn path_ordinary_record(raw: *mut c_void) -> u32 {
        let lookup = unsafe { &*raw.cast::<PathLookup<'_, '_>>() };
        u32::from(lookup.declaration().is_some_and(|(record, ..)| record.enumeration().is_none()))
    }

    #[repr(u32)]
    enum BindingResult { Complete, Type, Value }

    #[repr(C)]
    struct BindingHost {
        context: *mut c_void,
        add_type: unsafe extern "C" fn(*mut c_void, usize) -> bool,
        add_value: unsafe extern "C" fn(*mut c_void, usize) -> bool,
    }
    struct PathBindings<'a> {
        record: &'a crate::syntax::Record,
        arguments: std::vec::IntoIter<GenericArgument>,
        value: crate::generics::Bindings,
    }
    unsafe extern "C" fn bind_path_type(raw: *mut c_void, index: usize) -> bool {
        let output = unsafe { &mut *raw.cast::<PathBindings<'_>>() };
        let Some(GenericArgument::Type(ty)) = output.arguments.next() else { return false; };
        output.value.add_type(output.record.types().at(index).name(), ty);
        true
    }
    unsafe extern "C" fn bind_path_value(raw: *mut c_void, index: usize) -> bool {
        let output = unsafe { &mut *raw.cast::<PathBindings<'_>>() };
        let Some(GenericArgument::Value(Shape::Literal(value))) = output.arguments.next() else { return false; };
        output.value.add_value(output.record.values().at(index).name(), value);
        true
    }

    impl World {
        /// Resolve each selected member in the scope of its declaration before laying out the leaf.
        pub(crate) async fn output_path_type(&self, input: &TypeName, fields: &[&str], source: &Source,
            span: Span, module: &str, imports: &crate::names::Imports,
        ) -> Result<ir::Ty> {
            let mut path = ContractPath { index: 0, count: fields.len() as u64 };
            let mut input = Cow::Borrowed(input);
            let mut scope = (source, module, imports);
            loop {
                let (source, module, imports) = scope;
                let builtin = Builtin::recognize(&input.name);
                let wrappers = wrappers(&input);
                match unsafe { contract_path_start(builtin.kind, wrappers, path.count - path.index) } {
                    PathStart::Bind => {}
                    use_kind => return source.fail(span,
                        match use_kind { PathStart::FunctionNumeric => "B148", _ => "B225" },
                        "函数签名没有数值运算或字段；原生地址通过function_address显式取得"),
                }

                let BoundReference { name, record } =
                    unsafe { self.call(bind(self, &input, source, span, module, imports, builtin)).await }?;
                let field_index = path.index as usize;
                let field = fields.get(field_index).copied().unwrap_or_default();
                let mut lookup = PathLookup { world: self, name: &name, module, imports, record, selected: None };
                let descriptor = PathInput { kind: builtin.kind, wrappers, builtin: u32::from(builtin.is_present()),
                    field: Name::new(field) };
                let host = PathHost { context: (&mut lookup as *mut PathLookup<'_, '_>).cast(),
                    member: path_member, ordinary_record: path_ordinary_record };
                let action = unsafe { contract_path_next(&mut path, descriptor, host) };
                let (declaration, field_type) = match action {
                    PathAction::Specialize => lookup.selected.unwrap(),
                    PathAction::Layout => return unsafe { self.call(self.ty(&name, source, span, module, imports)).await },
                    PathAction::Builtin => {
                        let ty = ir::Ty::from_builtin(builtin).unwrap();
                        let selected = fields[field_index..].iter().try_fold(Cow::Borrowed(&ty), |ty, field| {
                            crate::check::member_type_only(ty, field, source, span)
                        })?;
                        return Ok(selected.into_owned());
                    }
                    PathAction::Length => return Ok(ir::Ty::scalar(ir::Scalar::U32)),
                    PathAction::Variant => return Ok(ir::Ty::scalar(ir::Scalar::Bool)),
                    PathAction::LengthTail => return source.fail(span, "B225", "长度值没有后续字段"),
                    PathAction::VariantTail => return source.fail(span, "B225", "变体条件没有后续字段"),
                    PathAction::MissingType => return source.fail(span, "B031", format!("未知类型 {}", name.name)),
                    PathAction::MissingField => return source.fail(span, "B225", format!("类型 {} 没有字段 {field}", name.name)),
                    PathAction::RecordNumeric => return source.fail(span, "B147", "结构体和资源视图不能作为数值进行运算"),
                };
                let (record, record_source, record_module, record_imports) = declaration;
                let mut output = PathBindings {
                    record, arguments: name.arguments.into_iter(), value: crate::generics::Bindings::default(),
                };
                let result=unsafe { contract_path_bindings(record.types().len(), record.values().len(), BindingHost {
                    context: ptr::from_mut(&mut output).cast(), add_type: bind_path_type, add_value: bind_path_value,
                }) };
                match result {
                    BindingResult::Complete => {}
                    BindingResult::Type => return source.fail(span, "B232", "此记录参数需要类型实参"),
                    BindingResult::Value => return source.fail(span, "B235", "const实参需要u32编译期表达式"),
                }
                let bindings = Arc::new(output.value);
                scope = (record_source, record_module, record_imports);
                input = Cow::Owned(unsafe { self.call(bindings.type_name(self, &field_type, scope, span)).await }?);
            }
        }
    }
}
