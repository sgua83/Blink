//! B selects nominal C signatures and classifies actual physical layouts.
//! World children execute outside native stepping; actual containers stay here.
use crate::{ast::*,ir::{CFunctionType,CallParameter,Ty},Source,World,Diagnostic,Result};
use crate::syntax::wire;
use std::{borrow::Cow, ffi::c_void, ptr};

#[repr(C)]
#[derive(Clone,Copy)]
struct Text {bytes:*const u8,length:u64}
#[repr(C)]
#[derive(Clone,Copy)]
struct Type {reference:*const c_void,name:Text,arguments:u64,wrappers:u32,decorations:u32}
impl Type {
    fn of(value:&TypeName)->Self {
        Self{reference:(value as *const TypeName).cast(),name:Text{bytes:value.name.as_ptr(),length:value.name.len() as u64},
            arguments:value.arguments.len() as u64,wrappers:u32::from(value.dataset)|(u32::from(value.view)<<1)|(u32::from(value.tile)<<2),
            decorations:u32::from(value.count.is_some())|(u32::from(value.contracts.is_some())<<1)|(u32::from(value.canonical)<<2)}
    }
    fn absent()->Self {Self{reference:ptr::null(),name:Text{bytes:ptr::null(),length:0},arguments:0,wrappers:0,decorations:0}}
}
#[repr(C)]
struct Layout {dataset:u32,owned:u32,views:u32,empty:u32}
impl Layout {
    fn of(ty:&Ty,syntax:&TypeName)->Self {
        Self{dataset:u32::from(syntax.dataset),owned:u32::from(ty.owns_resources()),
            views:u32::from(ty.contains_views()),empty:u32::from(ty.components.is_empty())}
    }
}
#[repr(u32)]
enum Problem {MissingResult,TypeArgument,Position,Resource,EmptyOrView}
#[repr(C,u32)]
enum BindingNeed {Done,Result,Parameter,Failed(Problem)}
#[repr(C)]
#[derive(Clone, Copy)]
struct SelectedType { node: wire::TypeRef, span: Span }
#[repr(C)]
struct FunctionSource { nodes: *const c_void, declaration: *const c_void }
#[repr(C)]
struct BindingCursor {
    source:*const c_void,current:*const c_void,count:u64,index:u64,access:Access,mode:u32,stage:u32,
    declaration:FunctionSource,selected:SelectedType,
}
#[repr(C,u32)]
enum SignatureNeed {Done,Parameter,Result,ResultName,Failed(Problem)}
#[repr(C)]
#[derive(Clone, Copy)]
struct ResultShape {
    name: Text,
    arguments: u64,
    wrappers: u32,
    decorations: u32,
    declaration: u32,
}
impl ResultShape {
    fn of(name: &TypeName, declaration: bool) -> Self {
        let source = Type::of(name);
        Self {
            name: source.name, arguments: source.arguments, wrappers: source.wrappers,
            decorations: source.decorations, declaration: u32::from(declaration),
        }
    }
}
#[repr(C)]
struct SignatureCursor {
    count:u64,index:u64,layout:Layout,access:Access,stage:u32,never:u32,
    declaration:FunctionSource,selected:SelectedType,
}
#[repr(C)]
struct SignatureHost {
    append_value:unsafe extern "C" fn(*mut c_void),
    append_reference:unsafe extern "C" fn(*mut c_void,Access),
    use_result:unsafe extern "C" fn(*mut c_void),
}
unsafe extern "C" {
    #[link_name="bootstrap.c_function::reference_start"]
    fn reference_start(source:*const c_void,count:u64)->BindingCursor;
    #[link_name="bootstrap.c_function::declaration_start"]
    fn declaration_start(source:wire::SignatureNode)->BindingCursor;
    #[link_name="bootstrap.c_function::binding_step"]
    fn binding_step(state:*mut BindingCursor,argument:unsafe extern "C" fn(*const c_void,u64)->Type)->BindingNeed;
    #[link_name="bootstrap.c_function::ordinary_declaration_source"]
    fn ordinary_declaration_source(source:Type,types:crate::codec::types::Host)->bool;
    #[link_name="bootstrap.c_function::signature_start"]
    fn signature_start(count:u64,source:*const wire::SignatureNode)->SignatureCursor;
    #[link_name="bootstrap.c_function::signature_step"]
    fn signature_step(state:*mut SignatureCursor,result:ResultShape,context:*mut c_void,host:SignatureHost)->SignatureNeed;
}
#[derive(Clone,Copy)]
struct Context<'a> {world:&'a World,source:&'a Source,span:Span,module:&'a str,imports:&'a crate::names::Imports}
impl Context<'_> {
    async fn reference(&self,input:&TypeName)->Result<TypeName> {
        unsafe { self.world.call(self.world.type_reference(input,self.source,self.span,self.module,self.imports)).await }
    }
    async fn layout(&self,input:&TypeName)->Result<Ty> {
        unsafe { self.world.call(self.world.ty_inner(input,self.source,self.span,self.module,self.imports,&mut crate::frontend::ActiveTypes::default())).await }
    }
    async fn declared_layout(&self, input: &TypeName) -> Result<Ty> {
        if !unsafe { ordinary_declaration_source(Type::of(input), crate::codec::types::HOST) } {
            return self.source.fail(self.span, "B263", "extern C 参数与结果需要普通C签名，不能传递dataset、tile或设备资源");
        }
        unsafe { self.world.call(self.world.ty(input, self.source, self.span, self.module, self.imports)).await }
    }
    fn error(&self,problem:Problem)->Diagnostic {
        let(code,message)=match problem {
            Problem::MissingResult=>("B263","cfn<R,P...>至少需要一个返回类型"),
            Problem::TypeArgument=>("B263","cfn签名只接受类型，不接受const数值"),
            Problem::Position=>("B263","cfn位置参数使用read<T>／write<T>／inout<T>／atomic<T>"),
            Problem::Resource=>("B224","cfn普通C签名不能交接Blink拥有资源"),
            Problem::EmptyOrView=>("B263","cfn需要普通非空C布局，不能交接Blink资源引用"),
        };
        Diagnostic{source:self.source.clone(),span:self.span,code,message:message.into()}
    }
}
unsafe extern "C" fn argument(parent:*const c_void,index:u64)->Type {
    match &unsafe{&*parent.cast::<TypeName>()}.arguments[index as usize] {
        GenericArgument::Type(value)=>Type::of(value),GenericArgument::Value(_)=>Type::absent(),
    }
}
async fn drive_binding<'a>(mut context:Context<'a>,outputs:&[ContractPredicate],mut cursor:BindingCursor,
    declaration:Option<SignatureInput<'a>>)->Result<CFunctionType> {
    let c=context;
    let mut result=None;
    let mut parameters=Vec::with_capacity(cursor.count as usize);
    loop {
        match unsafe { binding_step(&mut cursor, argument) } {
            BindingNeed::Done=>break,
            BindingNeed::Failed(problem)=>return Err(c.error(problem)),
            BindingNeed::Result=>{
                let input = match declaration {
                    Some(input) => unsafe { c.world.call(input.result_name(&mut context, cursor.selected)).await }?,
                    None => Cow::Borrowed(unsafe { &*cursor.current.cast::<TypeName>() }),
                };
                result=Some(unsafe{c.world.call(c.reference(&input)).await}?);
            }
            BindingNeed::Parameter=>{
                let (access, input) = match declaration {
                    Some(input) => unsafe { c.world.call(input.parameter(&mut context, cursor.index as usize, cursor.access, cursor.selected)).await }?,
                    None => (cursor.access, Cow::Borrowed(unsafe { &*cursor.current.cast::<TypeName>() })),
                };
                let value=unsafe{c.world.call(c.reference(&input)).await}?;
                parameters.push((access,value));
            }
        }
    }
    let result=result.unwrap();
    let contracts=unsafe{c.world.call(crate::check::outputs::bind_function_contracts(c.world,&result,&parameters,outputs,c.source,c.span,c.module,c.imports)).await}?;
    Ok(CFunctionType{result,parameters,contracts})
}
pub(super) async fn reference(world:&World,input:&TypeName,source:&Source,span:Span,module:&str,imports:&crate::names::Imports)->Result<CFunctionType> {
    let context=Context{world,source,span,module,imports};
    let outputs:&[ContractPredicate]=input.contracts.as_deref().map_or(&[], Vec::as_slice);
    let cursor=unsafe{reference_start((input as *const TypeName).cast(),input.arguments.len() as u64)};
    unsafe{world.call(drive_binding(context,outputs,cursor,None)).await}
}
pub(super) async fn declaration(world:&World, instance:&crate::generics::Instance,
    outputs:&[ContractPredicate])->Result<CFunctionType> {
    let d = &instance.definition;
    let context = Context {world, source:&d.source, span:d.function.span(), module:&d.module, imports:&d.imports};
    let input = SignatureInput::Declaration(instance);
    unsafe { world.call(drive_binding(context, outputs, declaration_start(d.function.signature_node()), Some(input))).await }
}
struct Signature {current:Option<Ty>,parameters:Vec<CallParameter>,result:Option<Ty>}
unsafe fn signature_frame<'a>(raw:*mut c_void)->&'a mut Signature {unsafe{&mut *raw.cast()}}
unsafe extern "C" fn append_value(raw:*mut c_void) {let f=unsafe{signature_frame(raw)};f.parameters.push(CallParameter::value(f.current.take().unwrap()));}
unsafe extern "C" fn append_reference(raw:*mut c_void,access:Access) {let f=unsafe{signature_frame(raw)};f.parameters.push(CallParameter::reference(f.current.take().unwrap(),access));}
unsafe extern "C" fn use_result(raw:*mut c_void) {let f=unsafe{signature_frame(raw)};f.result=f.current.take();}
fn signature_error(context: Context<'_>, declaration: bool, problem: Problem) -> Diagnostic {
    let message = if declaration {
        match problem {
            Problem::Resource => Some(("B224", "拥有结果需要Frame所有权协议，不能跨当前普通C ABI")),
            Problem::EmptyOrView => Some(("B263", "C ABI 需要非空普通值布局，不能传递 Blink 资源引用")),
            _ => None,
        }
    } else {
        None
    };
    match message {
        Some((code, message)) => Diagnostic {
            source: context.source.clone(), span: context.span, code, message: message.into(),
        },
        None => context.error(problem),
    }
}

#[derive(Clone, Copy)]
enum SignatureInput<'a> {
    Declaration(&'a crate::generics::Instance),
    Indirect(&'a CFunctionType),
}
impl<'a> SignatureInput<'a> {
    fn start(self) -> SignatureCursor {
        match self {
            Self::Declaration(instance) => unsafe { signature_start(0, &instance.definition.function.signature_node()) },
            Self::Indirect(function) => unsafe { signature_start(function.parameters.len() as u64, ptr::null()) },
        }
    }

    async fn parameter(self, context: &mut Context<'a>, index: usize, access: Access,
        selected: SelectedType) -> Result<(Access, Cow<'a, TypeName>)> {
        match self {
            Self::Declaration(instance) => {
                let ty = unsafe { context.world.call(declared_type(instance, context, selected)).await }?;
                Ok((access, Cow::Owned(ty)))
            }
            Self::Indirect(function) => {
                let (access, name) = &function.parameters[index];
                Ok((*access, Cow::Borrowed(name)))
            }
        }
    }

    async fn result_name(self, context: &mut Context<'a>, selected: SelectedType) -> Result<Cow<'a, TypeName>> {
        match self {
            Self::Declaration(instance) => {
                unsafe { context.world.call(declared_type(instance, context, selected)).await }.map(Cow::Owned)
            }
            Self::Indirect(function) => Ok(Cow::Borrowed(&function.result)),
        }
    }
}

async fn declared_type(instance: &crate::generics::Instance, context: &mut Context<'_>,
    selected: SelectedType) -> Result<TypeName> {
    context.span = selected.span;
    let node = instance.definition.function.child(selected.node.offset);
    let scope = (context.source, context.module, context.imports);
    unsafe { context.world.call(instance.bindings.type_name(context.world, &node, scope, context.span)).await }
}

pub(crate) struct CheckedSignature<'a> {
    pub(crate) parameters: Vec<CallParameter>,
    pub(crate) result: Option<Ty>,
    pub(crate) never: bool,
    pub(crate) result_name: Cow<'a, TypeName>,
}
impl CheckedSignature<'_> {
    pub(crate) fn parameter_type(&self, index: usize) -> &Ty {
        use crate::ir::CallParameterKind;
        match &self.parameters[index].kind {
            CallParameterKind::Value(ty) | CallParameterKind::Reference {ty, ..} => ty,
        }
    }
}
async fn drive_signature<'a>(input: SignatureInput<'a>, mut context: Context<'a>) -> Result<CheckedSignature<'a>> {
    let declaration = matches!(input, SignatureInput::Declaration(_));
    let mut f = Signature {current:None, parameters:Vec::new(), result:None};
    let mut cursor = input.start();
    let mut result_name = None;
    let mut result_shape = ResultShape {
        name: Text {bytes: ptr::null(), length: 0}, arguments: 0, wrappers: 0, decorations: 0,
        declaration: u32::from(declaration),
    };
    loop {
        let need = unsafe { signature_step(
            &mut cursor, result_shape, (&mut f as *mut Signature).cast(),
            SignatureHost {append_value, append_reference, use_result},
        ) };
        match need {
            SignatureNeed::Failed(problem) => return Err(signature_error(context, declaration, problem)),
            SignatureNeed::Done => return Ok(CheckedSignature {
                parameters: f.parameters, result: f.result, never: cursor.never != 0,
                result_name: result_name.unwrap(),
            }),
            SignatureNeed::ResultName => {
                let name = unsafe { context.world.call(input.result_name(&mut context, cursor.selected)).await }?;
                result_shape = ResultShape::of(&name, declaration);
                result_name = Some(name);
            }
            SignatureNeed::Parameter | SignatureNeed::Result => {
                let syntax = match need {
                    SignatureNeed::Parameter => {
                        let (access, syntax) = unsafe { context.world.call(
                            input.parameter(&mut context, cursor.index as usize, cursor.access, cursor.selected),
                        ).await }?;
                        cursor.access = access;
                        syntax
                    }
                    _ => Cow::Borrowed(result_name.as_deref().unwrap()),
                };
                let ty = if declaration {
                    unsafe { context.world.call(context.declared_layout(&syntax)).await }?
                } else {
                    unsafe { context.world.call(context.layout(&syntax)).await }?
                };
                cursor.layout = Layout::of(&ty, &syntax);
                f.current = Some(ty);
            }
        }
    }
}

pub(crate) async fn named_signature<'a>(world: &'a World, instance: &'a crate::generics::Instance)
    -> Result<CheckedSignature<'a>> {
    let d = &instance.definition;
    let context = Context {
        world, source: &d.source, span: d.function.span(), module: &d.module, imports: &d.imports,
    };
    unsafe { world.call(drive_signature(SignatureInput::Declaration(instance), context)).await }
}

pub(super) async fn signature(world: &World, function: &CFunctionType, source: &Source,
    span: Span, module: &str, imports: &crate::names::Imports) -> Result<(Vec<CallParameter>, Option<Ty>, bool)> {
    let context = Context {world, source, span, module, imports};
    let signature = unsafe { world.call(drive_signature(SignatureInput::Indirect(function), context)).await }?;
    Ok((signature.parameters, signature.result, signature.never))
}
