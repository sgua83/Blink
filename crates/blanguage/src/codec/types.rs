//! The original typed contract fields and the owning output byte vector.
//! B selects wire order, source text and structural queries over the actual fields.
use crate::{ast, ir};
use super::Writer;
use std::{ffi::c_void, ptr};
type Address = *const c_void;
fn address<T>(value: &T) -> Address { ptr::from_ref(value).cast() }
fn optional<T>(value: Option<&T>) -> Address { value.map_or(ptr::null(), address) }

macro_rules! pod {
    ($name:ident { $($field:ident:$ty:ty),* $(,)? }) => {
        #[repr(C)]
        #[derive(Clone, Copy, Default)]
        struct $name { $($field:$ty),* }
    };
}
#[repr(C)]
#[derive(Clone,Copy,Default)]
pub(crate) struct Bytes { pub(crate) data:*const u8,pub(crate) count:usize }
impl Bytes {
    pub(crate) fn of(value:&str)->Self { Self { data:value.as_ptr(),count:value.len() } }
    pub(crate) unsafe fn as_str<'a>(self)->&'a str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data,self.count)) }
    }
}
pod!(Span { data:Address,count:usize,stride:usize });
impl Span { fn of<T>(values:&[T])->Self { Self { data:values.as_ptr().cast(),count:values.len(),stride:std::mem::size_of::<T>() } } }
pod!(Component { scalar:u32,word:u32 });
pod!(Field { name:Bytes,word:u32,ty:Address });
pod!(Variant { name:Bytes,discriminant:u32,ty:Address });
pod!(Parameter { access:u32,ty:Address });
pod!(Function { result:Address,parameters:Span,contracts:Span });
pod!(Type {
    name:Bytes,arguments:Span,values:Span,size:u32,alignment:u32,
    components:Span,fields:Span,view:Address,array:Address,
    enumeration:u32,result:u32,variants:Span,dataset:Address,
    cleanup:Bytes,cleanup_present:u32,function:Address,
});
pod!(TypeName {
    name:Bytes,canonical:u32,arguments:Span,dataset:u32,view:u32,tile:u32,
    count:Address,contracts:Span,contracts_present:u32,
});
pod!(Argument { kind:u32,value:Address });
pod!(Shape { kind:u32,literal:u32,name:Bytes,expression:Address });
pod!(Expression {
    kind:u32,literal:u32,name:Bytes,a:Address,b:Address,c:Address,
    arguments:Span,types:Span,types_present:u32,ty:Address,target:u32,
    start:usize,end:usize,
});
pod!(Predicate {
    kind:u32,first:Bytes,second:Bytes,third:Bytes,condition:Address,
    intervals:Span,access:u32,access_present:u32,
});
pod!(Interval { lower:Address,upper:Address });
#[repr(C)]
#[derive(Default)]
pub(crate) struct Condition { pub(crate) kind:u32,pub(crate) literal:u32,pub(crate) name:Bytes,pub(crate) a:Address,pub(crate) b:Address,pub(crate) constant:Address }
pod!(Constant { ty:Address,bits:Span });
#[repr(C)]
pub(crate) struct Host {
    append:unsafe extern "C" fn(*mut c_void,*const u8,usize),
    ty:unsafe extern "C" fn(Address)->Type,
    component:unsafe extern "C" fn(Address)->Component,
    field:unsafe extern "C" fn(Address)->Field,
    variant:unsafe extern "C" fn(Address)->Variant,
    function:unsafe extern "C" fn(Address)->Function,
    parameter:unsafe extern "C" fn(Address)->Parameter,
    type_name:unsafe extern "C" fn(Address)->TypeName,
    argument:unsafe extern "C" fn(Address)->Argument,
    shape:unsafe extern "C" fn(Address)->Shape,
    expression:unsafe extern "C" fn(Address)->Expression,
    predicate:unsafe extern "C" fn(Address)->Predicate,
    interval:unsafe extern "C" fn(Address)->Interval,
    condition:unsafe extern "C" fn(Address)->Condition,
    constant:unsafe extern "C" fn(Address)->Constant,
}
unsafe extern "C" {
    #[link_name="codec.value_format::write_type"]
    fn write_type(value:Address,output:*mut c_void,host:Host);
    #[link_name = "codec.value_format::write_source_type_name"]
    fn write_source_type_name(value: Address, output: *mut c_void, host: Host);
    #[link_name = "codec.value_format::write_expression_name"]
    fn write_expression_name(value: Address, output: *mut c_void, host: Host);
    #[link_name = "codec.value_format::write_contract_names"]
    fn write_contract_names(values: Span, output: *mut c_void, host: Host);
}
pub(super) fn encode(value:&ir::Ty,output:&mut Writer) {
    unsafe { write_type(address(value),ptr::from_mut(output).cast(),HOST); }
}

pub(crate) fn source_type_name(value: &ast::TypeName, output: &mut String) {
    let host = Host { append: append_name, ..HOST };
    unsafe { write_source_type_name(address(value), ptr::from_mut(output).cast(), host); }
}

pub(crate) fn expression_name(value: &ast::Expr, output: &mut String) {
    let host = Host { append: append_name, ..HOST };
    unsafe { write_expression_name(address(value), ptr::from_mut(output).cast(), host); }
}

pub(crate) fn contract_names(values: &[ast::ContractPredicate], output: &mut String) {
    let host = Host { append: append_name, ..HOST };
    unsafe { write_contract_names(Span::of(values), ptr::from_mut(output).cast(), host); }
}

unsafe extern "C" fn append_name(output: *mut c_void, data: *const u8, count: usize) {
    // B only appends borrowed Rust strings or its own ASCII punctuation and digits.
    let bytes = unsafe { std::slice::from_raw_parts(data, count) };
    let text = unsafe { std::str::from_utf8_unchecked(bytes) };
    unsafe { &mut *output.cast::<String>() }.push_str(text);
}

unsafe extern "C" fn append(output:*mut c_void,data:*const u8,count:usize) {
    unsafe { &mut *output.cast::<Writer>() }.0.extend_from_slice(unsafe { std::slice::from_raw_parts(data,count) });
}
unsafe extern "C" fn ty(source:Address)->Type {
    let value=unsafe { &*source.cast::<ir::Ty>() };
    Type {
        name:Bytes::of(&value.name),arguments:Span::of(&value.arguments),values:Span::of(&value.values),
        size:value.size,alignment:value.align,components:Span::of(&value.components),fields:Span::of(&value.fields),
        view:optional(value.view.as_deref()),array:optional(value.array.as_deref()),
        enumeration:u32::from(value.enumeration),result:u32::from(value.result),variants:Span::of(&value.variants),
        dataset:optional(value.dataset.as_deref()),cleanup:value.cleanup.as_deref().map_or_else(Bytes::default,Bytes::of),
        cleanup_present:u32::from(value.cleanup.is_some()),function:optional(value.function.as_deref()),
    }
}
unsafe extern "C" fn component(source:Address)->Component {
    let &(scalar,word)=unsafe { &*source.cast::<(ir::Scalar,u32)>() };Component { scalar:scalar as u32,word }
}
unsafe extern "C" fn field(source:Address)->Field {
    let (name,word,ty)=unsafe { &*source.cast::<(String,u32,Box<ir::Ty>)>() };
    Field { name:Bytes::of(name),word:*word,ty:address(ty.as_ref()) }
}
unsafe extern "C" fn variant(source:Address)->Variant {
    let value=unsafe { &*source.cast::<ir::Variant>() };
    Variant { name:Bytes::of(&value.name),discriminant:value.discriminant,ty:address(value.ty.as_ref()) }
}
unsafe extern "C" fn function(source:Address)->Function {
    let value=unsafe { &*source.cast::<ir::CFunctionType>() };
    Function { result:address(&value.result),parameters:Span::of(&value.parameters),contracts:Span::of(&value.contracts) }
}
unsafe extern "C" fn parameter(source:Address)->Parameter {
    let (access,ty)=unsafe { &*source.cast::<(ast::Access,ast::TypeName)>() };
    Parameter { access:*access as u32,ty:address(ty) }
}
unsafe extern "C" fn type_name(source:Address)->TypeName {
    let value=unsafe { &*source.cast::<ast::TypeName>() };
    TypeName {
        name:Bytes::of(&value.name),canonical:u32::from(value.canonical),arguments:Span::of(&value.arguments),
        dataset:u32::from(value.dataset),view:u32::from(value.view),tile:u32::from(value.tile),count:optional(value.count.as_ref()),
        contracts:Span::of(value.contracts.as_deref().map_or(&[],Vec::as_slice)),contracts_present:u32::from(value.contracts.is_some()),
    }
}
unsafe extern "C" fn argument(source:Address)->Argument {
    match unsafe { &*source.cast::<ast::GenericArgument>() } {
        ast::GenericArgument::Type(value)=>Argument { kind:0,value:address(value) },
        ast::GenericArgument::Value(value)=>Argument { kind:1,value:address(value) },
    }
}
unsafe extern "C" fn shape(source:Address)->Shape {
    match unsafe { &*source.cast::<ast::Shape>() } {
        ast::Shape::Literal(value)=>Shape { kind:0,literal:*value,..Shape::default() },
        ast::Shape::Constant(name)=>Shape { kind:1,name:Bytes::of(name),..Shape::default() },
        ast::Shape::Expression(value)=>Shape { kind:2,expression:address(value.as_ref()),..Shape::default() },
    }
}
unsafe extern "C" fn expression(source:Address)->Expression {
    use ast::ExprKind as K;
    let value=unsafe { &*source.cast::<ast::Expr>() };
    let mut output=Expression { start:value.span.start,end:value.span.end,..Expression::default() };
    match &value.kind {
        K::Number(name)=>{output.kind=0;output.name=Bytes::of(name);}
        K::StaticU32(value)=>{output.kind=1;output.literal=*value;}
        K::Bool(value)=>{output.kind=2;output.literal=u32::from(*value);}
        K::Name(name)=>{output.kind=3;output.name=Bytes::of(name);}
        K::Member(a,name)=>{output.kind=4;output.a=address(a.as_ref());output.name=Bytes::of(name);}
        K::Index(a,b)=>{output.kind=5;output.a=address(a.as_ref());output.b=address(b.as_ref());}
        K::Call(name,args)=>{output.kind=6;output.name=Bytes::of(name);output.arguments=Span::of(args);}
        K::Invoke(a,args)=>{output.kind=7;output.a=address(a.as_ref());output.arguments=Span::of(args);}
        K::Construct(ty,args)=>{output.kind=8;output.ty=address(ty);output.arguments=Span::of(args);}
        K::Specialize(name,types,args)=>{output.kind=9;output.name=Bytes::of(name);output.types=Span::of(types);output.arguments=Span::of(args);}
        K::FunctionRef(name,types)=>{output.kind=10;output.name=Bytes::of(name);output.types=Span::of(types);}
        K::Cooperate(name,types,args)=>{output.kind=11;output.name=Bytes::of(name);output.types=Span::of(types.as_deref().unwrap_or_default());output.types_present=u32::from(types.is_some());output.arguments=Span::of(args);}
        K::Target(target,a)=>{output.kind=12;output.target=*target as u32;output.a=address(a.as_ref());}
        K::Unary(name,a)=>{output.kind=13;output.name=Bytes::of(name);output.a=address(a.as_ref());}
        K::Binary(name,a,b)=>{output.kind=14;output.name=Bytes::of(name);output.a=address(a.as_ref());output.b=address(b.as_ref());}
        K::Select(a,b,c)=>{output.kind=15;output.a=address(a.as_ref());output.b=address(b.as_ref());output.c=address(c.as_ref());}
    }
    output
}
unsafe extern "C" fn predicate(source:Address)->Predicate {
    use ast::ContractPredicate as K;
    match unsafe { &*source.cast::<K>() } {
        K::Prefix { data,count,field }=>Predicate { kind:0,first:Bytes::of(data),second:Bytes::of(count),third:Bytes::of(field),..Predicate::default() },
        K::Nonzero(name)=>Predicate { kind:1,first:Bytes::of(name),..Predicate::default() },
        K::Nonempty(name)=>Predicate { kind:2,first:Bytes::of(name),..Predicate::default() },
        K::Contiguous(name)=>Predicate { kind:3,first:Bytes::of(name),..Predicate::default() },
        K::Memory(access)=>Predicate { kind:4,access:access.map_or(0,|value|value as u32),access_present:u32::from(access.is_some()),..Predicate::default() },
        K::Index { value,resource }=>Predicate { kind:5,first:Bytes::of(value),second:Bytes::of(resource),..Predicate::default() },
        K::Range { value,intervals }=>Predicate { kind:6,first:Bytes::of(value),intervals:Span::of(intervals),..Predicate::default() },
        K::SameLength { left,right }=>Predicate { kind:7,first:Bytes::of(left),second:Bytes::of(right),..Predicate::default() },
        K::Initialized { value,condition }=>Predicate { kind:8,first:Bytes::of(value),condition:address(condition),..Predicate::default() },
        K::Cleanup { value,condition }=>Predicate { kind:9,first:Bytes::of(value),condition:address(condition),..Predicate::default() },
    }
}
unsafe extern "C" fn interval(source:Address)->Interval {
    let (lower,upper)=unsafe { &*source.cast::<(ast::OutputCondition,ast::OutputCondition)>() };
    Interval { lower:address(lower),upper:address(upper) }
}
pub(crate) unsafe extern "C" fn condition(source:Address)->Condition {
    use ast::OutputCondition as K;
    match unsafe { &*source.cast::<K>() } {
        K::Name(name)=>Condition { kind:0,name:Bytes::of(name),..Condition::default() },
        K::Number(name)=>Condition { kind:1,name:Bytes::of(name),..Condition::default() },
        K::Bool(value)=>Condition { kind:2,literal:u32::from(*value),..Condition::default() },
        K::Member(a,name)=>Condition { kind:3,a:address(a.as_ref()),name:Bytes::of(name),..Condition::default() },
        K::Unary(name,a)=>Condition { kind:4,name:Bytes::of(name),a:address(a.as_ref()),..Condition::default() },
        K::Binary(name,a,b)=>Condition { kind:5,name:Bytes::of(name),a:address(a.as_ref()),b:address(b.as_ref()),..Condition::default() },
        K::StaticU32(value)=>Condition { kind:6,literal:*value,..Condition::default() },
        K::Constant(value)=>Condition { kind:7,constant:address(value),..Condition::default() },
    }
}
unsafe extern "C" fn constant(source:Address)->Constant {
    let value=unsafe { &*source.cast::<ast::OutputConstant>() };
    Constant { ty:address(&value.ty),bits:Span::of(&value.bits) }
}
pub(crate) const HOST:Host=Host { append,ty,component,field,variant,function,parameter,type_name,argument,shape,expression,predicate,interval,condition,constant };

#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
enum SourceBasicKind { Other = 0, Never = 1, Acceleration = 2 }

#[repr(u32)]
#[derive(Clone, Copy)]
enum SourceTextureKind { Missing = 0, D2 = 2, D3 = 3 }

impl SourceTextureKind {
    fn dimension(self) -> Option<ast::TextureDimension> {
        match self {
            Self::Missing => None,
            Self::D2 => Some(ast::TextureDimension::D2),
            Self::D3 => Some(ast::TextureDimension::D3),
        }
    }
}

#[repr(C)]
struct SourceFormat { present: u32, value: ast::TextureFormat }

impl SourceFormat {
    fn into_option(self) -> Option<ast::TextureFormat> {
        (self.present != 0).then_some(self.value)
    }
}

#[repr(C)]
struct SourceTexture {
    kind: SourceTextureKind,
    format: SourceFormat,
    length: Address,
}

unsafe extern "C" {
    #[link_name = "codec.value_format::source_basic_kind"]
    fn source_basic_kind(value: Address, host: Host) -> SourceBasicKind;
    #[link_name = "codec.value_format::source_mentions_owned"]
    fn source_mentions_owned(value: Address, host: Host) -> u32;
    #[link_name = "codec.value_format::source_mentions"]
    fn source_mentions(value: Address, name: Bytes, host: Host) -> u32;
    #[link_name = "codec.value_format::source_format_name"]
    fn source_format_name(name: Bytes) -> SourceFormat;
    #[link_name = "codec.value_format::source_argument_shape"]
    fn source_argument_shape(value: Address, host: Host) -> u32;
    #[link_name = "codec.value_format::source_texture"]
    fn source_texture(value: Address, arrays: u32, host: Host) -> SourceTexture;
    #[link_name = "codec.value_format::source_texture_format"]
    fn source_texture_format(value: Address, host: Host) -> SourceFormat;
}

pub(crate) fn is_never(value: &ast::TypeName) -> bool {
    unsafe { source_basic_kind(address(value), HOST) == SourceBasicKind::Never }
}

pub(crate) fn is_acceleration(value: &ast::TypeName) -> bool {
    unsafe { source_basic_kind(address(value), HOST) == SourceBasicKind::Acceleration }
}

pub(crate) fn mentions_owned(value: &ast::TypeName) -> bool {
    unsafe { source_mentions_owned(address(value), HOST) != 0 }
}

pub(crate) fn mentions(value: &ast::TypeName, name: &str) -> bool {
    unsafe { source_mentions(address(value), Bytes::of(name), HOST) != 0 }
}

pub(crate) fn format_name(name: &str) -> Option<ast::TextureFormat> {
    unsafe { source_format_name(Bytes::of(name)) }.into_option()
}

fn projected_shape(value: &ast::GenericArgument) -> ast::BorrowedShape<'_> {
    match value {
        ast::GenericArgument::Type(ty) => ast::BorrowedShape::Constant(&ty.name),
        ast::GenericArgument::Value(shape) => shape.borrowed(),
    }
}

pub(crate) fn argument_shape(value: &ast::GenericArgument) -> Option<ast::BorrowedShape<'_>> {
    (unsafe { source_argument_shape(address(value), HOST) } != 0).then(|| projected_shape(value))
}

pub(crate) fn texture_type(value: &ast::TypeName) -> Option<ast::TextureType<'_>> {
    let result = unsafe { source_texture(address(value), 1, HOST) };
    let dimension = result.kind.dimension()?;
    // length borrows an original GenericArgument owned by value, including its Shape.
    let length = unsafe { result.length.cast::<ast::GenericArgument>().as_ref() }.map(projected_shape);
    Some(ast::TextureType { dimension, format: result.format.into_option(), length })
}

pub(crate) fn texture_dimension(value: &ast::TypeName, arrays: bool) -> Option<ast::TextureDimension> {
    unsafe { source_texture(address(value), u32::from(arrays), HOST) }.kind.dimension()
}

pub(crate) fn texture_format(value: &ast::TypeName) -> Option<ast::TextureFormat> {
    unsafe { source_texture_format(address(value), HOST) }.into_option()
}


#[repr(C)]
#[derive(Clone,Copy)]
pub(crate) struct SourceMath { present:u32, operation:u32, pub(crate) arity:u32, pub(crate) extremum:u32 }
unsafe extern "C" {
    #[link_name="codec.value_format::source_math"]
    fn native_source_math(name:Bytes) -> SourceMath;
}
impl SourceMath {
    pub(crate) fn recognize(name:&str) -> Self { unsafe { native_source_math(Bytes::of(name)) } }
    pub(crate) fn is_present(self) -> bool { self.present!=0 }
    pub(crate) fn operation(self) -> Option<ir::MathOp> {
        const OPERATIONS:[ir::MathOp;13]=[
            ir::MathOp::Abs,ir::MathOp::Floor,ir::MathOp::Sin,ir::MathOp::Cos,ir::MathOp::Pow,
            ir::MathOp::Exp,ir::MathOp::Log,ir::MathOp::Exp2,ir::MathOp::Log2,ir::MathOp::Sqrt,
            ir::MathOp::Min,ir::MathOp::Max,ir::MathOp::Ceil,
        ];
        self.is_present().then(||OPERATIONS[self.operation as usize])
    }
}

// B selects syntax structure; these callbacks only construct the actual AST.
#[repr(C)]
struct SourceSyntaxHost {
    name: unsafe extern "C" fn(*mut c_void, Bytes, u32, usize),
    type_argument: unsafe extern "C" fn(Span, usize, *mut c_void),
    name_argument: unsafe extern "C" fn(Address, *mut c_void, Bytes),
    contracts: unsafe extern "C" fn(Address, *mut c_void),
    dataset: unsafe extern "C" fn(Address, *mut c_void, u32, u32),
    value_argument: unsafe extern "C" fn(Span, usize, *mut c_void),
    release_argument: unsafe extern "C" fn(*mut c_void, Bytes),
    view: unsafe extern "C" fn(*mut c_void),
}
unsafe extern "C" {
    #[link_name="codec.value_format::type_syntax"]
    fn native_type_syntax(source: Address, output: *mut c_void, host: Host, construct: SourceSyntaxHost);
    #[link_name="codec.value_format::function_syntax"]
    fn native_function_syntax(source: Address, output: *mut c_void, host: Host, construct: SourceSyntaxHost);
    #[link_name="codec.value_format::write_function_name"]
    fn native_function_name(source: Address, output: *mut c_void, host: Host);
}
pub(crate) fn syntax(value: &ir::Ty) -> ast::TypeName {
    let mut result=ast::TypeName::named("");
    unsafe { native_type_syntax(address(value),ptr::from_mut(&mut result).cast(),HOST,SYNTAX_HOST); }
    result
}
pub(crate) fn function_syntax(mut value: ir::CFunctionType) -> ast::TypeName {
    let mut result=ast::TypeName::named("");
    // The consumed input owns every name and contract until it is moved below.
    let host=Host { function: syntax_owned_function, parameter: syntax_owned_parameter, ..HOST };
    let construct=SourceSyntaxHost { name_argument: syntax_take_argument, contracts: syntax_take_contracts, ..SYNTAX_HOST };
    unsafe { native_function_syntax(ptr::from_mut(&mut value).cast_const().cast(),ptr::from_mut(&mut result).cast(),host,construct); }
    result
}
pub(crate) fn function_name(value: &ir::CFunctionType) -> String {
    let mut result=String::new();
    let host=Host { append: append_name, ..HOST };
    unsafe { native_function_name(address(value),ptr::from_mut(&mut result).cast(),host); }
    result
}
fn syntax_string(value: Bytes) -> String {
    // Source names are Rust UTF-8; B supplies only its fixed ASCII keywords.
    let bytes=unsafe { std::slice::from_raw_parts(value.data,value.count) };
    unsafe { std::str::from_utf8_unchecked(bytes) }.to_owned()
}
unsafe extern "C" fn syntax_name(output: *mut c_void, name: Bytes, canonical: u32, arguments: usize) {
    let mut value=ast::TypeName::named(syntax_string(name));
    value.canonical=canonical!=0;
    value.arguments=Vec::with_capacity(arguments);
    unsafe { *output.cast::<ast::TypeName>()=value; }
}
unsafe extern "C" fn syntax_type_argument(source: Span, index: usize, output: *mut c_void) {
    // B selects the child; the original typed slice retains its indexing semantics.
    let values=unsafe { std::slice::from_raw_parts(source.data.cast::<ir::Ty>(),source.count) };
    let value=syntax(&values[index]);
    unsafe { &mut *output.cast::<ast::TypeName>() }.arguments.push(ast::GenericArgument::Type(value));
}
fn syntax_append_name(mut value: ast::TypeName, output: *mut c_void, wrapper: Bytes) {
    if wrapper.count!=0 {
        let mut position=ast::TypeName::named(syntax_string(wrapper));
        position.arguments=vec![ast::GenericArgument::Type(value)];
        value=position;
    }
    unsafe { &mut *output.cast::<ast::TypeName>() }.arguments.push(ast::GenericArgument::Type(value));
}
unsafe extern "C" fn syntax_name_argument(source: Address, output: *mut c_void, wrapper: Bytes) {
    let value=unsafe { &*source.cast::<ast::TypeName>() }.clone();
    syntax_append_name(value,output,wrapper);
}
unsafe extern "C" fn syntax_take_argument(source: Address, output: *mut c_void, wrapper: Bytes) {
    // Owned projections below originate in mutable pointers, never shared casts.
    let value=std::mem::replace(unsafe { &mut *source.cast_mut().cast::<ast::TypeName>() },ast::TypeName::named(""));
    syntax_append_name(value,output,wrapper);
}
unsafe extern "C" fn syntax_contracts(source: Address, output: *mut c_void) {
    let value=unsafe { &*source.cast::<ir::CFunctionType>() };
    unsafe { &mut *output.cast::<ast::TypeName>() }.contracts=Some(Box::new(value.contracts.clone()));
}
unsafe extern "C" fn syntax_take_contracts(source: Address, output: *mut c_void) {
    let value=unsafe { &mut *source.cast_mut().cast::<ir::CFunctionType>() };
    unsafe { &mut *output.cast::<ast::TypeName>() }.contracts=Some(Box::new(std::mem::take(&mut value.contracts)));
}
unsafe extern "C" fn syntax_dataset(source: Address, output: *mut c_void, present: u32, count: u32) {
    let value=unsafe { &*source.cast::<ast::TypeName>() };
    // The original count is replaced, so only fields consumed by the result are copied.
    let result=ast::TypeName {
        name:value.name.clone(),canonical:value.canonical,arguments:value.arguments.clone(),
        dataset:true,view:value.view,tile:value.tile,
        count:(present!=0).then_some(ast::Shape::Literal(count)),contracts:value.contracts.clone(),
    };
    unsafe { *output.cast::<ast::TypeName>()=result; }
}
unsafe extern "C" fn syntax_value_argument(source: Span, index: usize, output: *mut c_void) {
    let values=unsafe { std::slice::from_raw_parts(source.data.cast::<u32>(),source.count) };
    let value=values[index];
    unsafe { &mut *output.cast::<ast::TypeName>() }.arguments.push(ast::GenericArgument::Value(ast::Shape::Literal(value)));
}
unsafe extern "C" fn syntax_release_argument(output: *mut c_void, name: Bytes) {
    let mut value=ast::TypeName::named(syntax_string(name));value.canonical=true;
    unsafe { &mut *output.cast::<ast::TypeName>() }.arguments.push(ast::GenericArgument::Type(value));
}
unsafe extern "C" fn syntax_view(output: *mut c_void) {
    unsafe { &mut *output.cast::<ast::TypeName>() }.view=true;
}
unsafe extern "C" fn syntax_owned_function(source: Address) -> Function {
    let value=unsafe { &mut *source.cast_mut().cast::<ir::CFunctionType>() };
    Function {
        result: ptr::from_mut(&mut value.result).cast_const().cast(),
        parameters: Span { data: value.parameters.as_mut_ptr().cast_const().cast(),count:value.parameters.len(),stride:std::mem::size_of::<(ast::Access,ast::TypeName)>() },
        contracts: Span::of(&value.contracts),
    }
}
unsafe extern "C" fn syntax_owned_parameter(source: Address) -> Parameter {
    let value=unsafe { &mut *source.cast_mut().cast::<(ast::Access,ast::TypeName)>() };
    Parameter { access:value.0 as u32,ty:ptr::from_mut(&mut value.1).cast_const().cast() }
}
const SYNTAX_HOST:SourceSyntaxHost=SourceSyntaxHost {
    name:syntax_name,type_argument:syntax_type_argument,name_argument:syntax_name_argument,
    contracts:syntax_contracts,dataset:syntax_dataset,
    value_argument:syntax_value_argument,release_argument:syntax_release_argument,view:syntax_view,
};


// Both queries borrow the original types for the whole synchronous walk.
#[repr(C)]
#[derive(Clone, Copy)]
struct ViewWalkFailure { ty: Address, tag: u32 }
#[repr(C)]
struct ViewWalkHost {
    contains: unsafe extern "C" fn(Address) -> u32,
    tag: unsafe extern "C" fn(Address, *mut c_void, u32) -> u32,
    emit: unsafe extern "C" fn(*mut c_void, u32, Address),
}
unsafe extern "C" {
    #[link_name="codec.value_format::view_fields"]
    fn native_view_fields(source: Address, base: u32, host: Host, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, u32, Address));
    #[link_name="codec.value_format::visit_view_fields"]
    fn native_visit_view_fields(source: Address, base: u32, host: Host,
        context: *mut c_void, visit: ViewWalkHost) -> ViewWalkFailure;
}
pub(crate) fn view_fields(value: &ir::Ty) -> Vec<(u32, &ir::Ty)> {
    let mut result=Vec::new();
    unsafe { native_view_fields(address(value),0,HOST,ptr::from_mut(&mut result).cast(),append_view_field); }
    result
}
unsafe extern "C" fn append_view_field(context: *mut c_void, offset: u32, element: Address) {
    unsafe { &mut *context.cast::<Vec<(u32,&ir::Ty)>>() }.push((offset,unsafe { &*element.cast::<ir::Ty>() }));
}
struct ViewVisitContext<'w,F> { words: &'w [u32], field: F }
pub(crate) fn visit_view_fields<'a>(value: &'a ir::Ty, words: &[u32], field: impl FnMut(u32,&'a ir::Ty)) -> Result<(),String> {
    visit_views(value,ViewVisitContext { words,field })
}
fn visit_views<'a,F:FnMut(u32,&'a ir::Ty)>(value:&'a ir::Ty,mut context:ViewVisitContext<'_,F>) -> Result<(),String> {
    let visit=ViewWalkHost { contains:contains_view_fields,tag:view_field_tag::<F>,emit:visit_view_field::<F> };
    let failure=unsafe { native_visit_view_fields(address(value),0,HOST,ptr::from_mut(&mut context).cast(),visit) };
    if failure.ty.is_null() { Ok(()) }
    else { Err(format!("{}的活动变体编号{}没有声明的载荷",unsafe { &*failure.ty.cast::<ir::Ty>() }.name,failure.tag)) }
}
unsafe extern "C" fn contains_view_fields(value: Address) -> u32 {
    u32::from(unsafe { &*value.cast::<ir::Ty>() }.contains_views())
}
unsafe extern "C" fn view_field_tag<F>(value: Address, context: *mut c_void, base: u32) -> u32 {
    let value=unsafe { &*value.cast::<ir::Ty>() };
    let context=unsafe { &*context.cast::<ViewVisitContext<'_,F>>() };
    value.variant_tag(context.words[base as usize/4])
}
unsafe extern "C" fn visit_view_field<'a,F:FnMut(u32,&'a ir::Ty)>(context: *mut c_void,offset:u32,element:Address) {
    let context=unsafe { &mut *context.cast::<ViewVisitContext<'_,F>>() };
    (context.field)(offset,unsafe { &*element.cast::<ir::Ty>() });
}

// The reader owns only synchronous construction frames and the original Result.

#[repr(C)]
struct ConditionConstruction {
    fields: unsafe extern "C" fn(*mut c_void, reading::ConditionTag) -> reading::ConditionFields,
    text: unsafe extern "C" fn(*mut c_void, Bytes),
    constant: unsafe extern "C" fn(*mut c_void, Address),
}

unsafe extern "C" fn condition_text(output: *mut c_void, value: Bytes) {
    let value = unsafe { std::slice::from_raw_parts(value.data, value.count) };
    unsafe { *output.cast::<String>() = std::str::from_utf8_unchecked(value).to_owned() };
}
unsafe extern "C" fn condition_constant(output: *mut c_void, value: Address) {
    unsafe { *output.cast::<ast::OutputConstant>() = (*value.cast::<ast::OutputConstant>()).clone() };
}
unsafe extern "C" fn condition_constant_order(left: Address, right: Address) -> i32 {
    unsafe { (*left.cast::<ast::OutputConstant>()).cmp(&*right.cast::<ast::OutputConstant>()) as i32 }
}
const CONDITION_CONSTRUCTION: ConditionConstruction = ConditionConstruction {
    fields: reading::condition_fields,
    text: condition_text,
    constant: condition_constant,
};

unsafe extern "C" {
    #[link_name = "codec.condition_tree::copy_ast_condition"]
    fn copy_ast_condition(source: Address, output: *mut c_void,
        inspect: unsafe extern "C" fn(Address) -> Condition, host: ConditionConstruction);
    #[link_name = "codec.condition_tree::condition_from_expression"]
    fn condition_from_expression(source: Address, output: *mut c_void,
        inspect: unsafe extern "C" fn(Address) -> Expression, host: ConditionConstruction) -> bool;
    #[link_name = "codec.condition_tree::compare_ast_conditions"]
    fn compare_ast_conditions(left: Address, right: Address, inspect: unsafe extern "C" fn(Address) -> Condition,
        constant: unsafe extern "C" fn(Address, Address) -> i32) -> i32;
}

pub(crate) fn clone_condition(source: &ast::OutputCondition) -> ast::OutputCondition {
    let mut output = ast::OutputCondition::Bool(false);
    unsafe { copy_ast_condition(address(source), std::ptr::from_mut(&mut output).cast(), condition, CONDITION_CONSTRUCTION) };
    output
}

pub(crate) fn expression_condition(source: &ast::Expr) -> Option<ast::OutputCondition> {
    let mut output = ast::OutputCondition::Bool(false);
    unsafe { condition_from_expression(address(source), std::ptr::from_mut(&mut output).cast(), expression, CONDITION_CONSTRUCTION) }.then_some(output)
}

pub(crate) fn compare_conditions(left: &ast::OutputCondition, right: &ast::OutputCondition) -> std::cmp::Ordering {
    unsafe { compare_ast_conditions(address(left), address(right), condition, condition_constant_order) }.cmp(&0)
}

pub(crate) mod reading {
    //! Actual typed construction frames for the B contract reader.
    use super::super::{Reader, Result};
    use super::Bytes;
    use crate::{ast, ir};
    use std::{ffi::c_void, ptr};
    type Slot = *mut c_void;
    fn slot<T>(value: &mut T) -> Slot {
        ptr::from_mut(value).cast()
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    pub(crate) enum ReadStatus {
        Success = 0,
        Overflow = 1,
        Truncated = 2,
        Boolean = 3,
        Scalar = 4,
        Access = 5,
        Target = 6,
        Shape = 7,
        Argument = 8,
        Expression = 9,
        Predicate = 10,
        Condition = 11,
        RustError = 12,
        Identity = 13,
        Operand = 14,
        IntegerOperation = 15,
        IntegerExpression = 16,
        Comparison = 17,
        FloatingForm = 18,
        IndexDomain = 19,
        Fact = 20,
        ConditionVersion = 21,
        ConditionNode = 22,
        ContractAddressRoot = 23,
        ContractInitializationSource = 24,
        ContractElementFacts = 25,
        ContractDataLayout = 26,
        ContractReturned = 27,
        ContractTaskProjection = 28,
        ContractExclusion = 29,
        ContractViewAccess = 30,
        ContractResidencyPart = 31,
        ContractResidencyOrigin = 32,
        ContractResidency = 33,
        ContractResidencyOutputKind = 34,
        ContractTextureDimension = 35,
        ContractTextureFormat = 36,
        ContractElementFact = 37,
        ContractCallParameterKind = 38,
        ContractContractKind = 39,
        ContractRelationOp = 40,
        ContractOwnership = 41,
        ContractAddressIdentity = 42,
        ContractBorrowSource = 43,
        ResourceSortOrder = 44,
        ResourceCollectiveOperator = 45,
        ResourceOperation = 46,
        ResourceImage = 47,
        ResourceLinkedImage = 48,
        ResourceModuleTarget = 49,
        ResourceNativeSymbol = 50,
        ResourceRangeResult = 51,
        ResourceContinuationCode = 52,
        ResourceCpuStageCode = 53,
    }
    impl ReadStatus {
        pub(crate) fn message(self) -> Option<&'static str> {
            match self {
                ReadStatus::Success | ReadStatus::RustError => None,
                ReadStatus::ResourceImage => Some("模块枚举编码错误：Image"),
                ReadStatus::ResourceLinkedImage => Some("模块枚举编码错误：Image<TemplateProgram, usize>"),
                ReadStatus::ResourceModuleTarget => Some("模块枚举编码错误：native::ModuleTarget"),
                ReadStatus::ResourceNativeSymbol => Some("模块枚举编码错误：native::NativeSymbol"),
                ReadStatus::ResourceRangeResult => Some("模块枚举编码错误：native::RangeResult"),
                ReadStatus::ResourceContinuationCode => Some("模块枚举编码错误：native::ContinuationCode<C>"),
                ReadStatus::ResourceCpuStageCode => Some("模块枚举编码错误：native::StageCode<C>"),
                ReadStatus::ResourceSortOrder => Some("模块枚举编码错误：SortOrder"),
                ReadStatus::ResourceCollectiveOperator => Some("模块枚举编码错误：CollectiveOperator"),
                ReadStatus::ResourceOperation => Some("模块枚举编码错误：Operation<ReductionLayout>"),
                ReadStatus::Overflow => Some("模块接口长度溢出"),
                ReadStatus::Truncated => Some("模块接口被截断"),
                ReadStatus::Boolean => Some("模块布尔值编码错误"),
                ReadStatus::Scalar => Some("模块枚举编码错误：ir::Scalar"),
                ReadStatus::Access => Some("模块枚举编码错误：ast::Access"),
                ReadStatus::Target => Some("模块枚举编码错误：ast::Target"),
                ReadStatus::Shape => Some("模块枚举编码错误：ast::Shape"),
                ReadStatus::Argument => Some("模块枚举编码错误：ast::GenericArgument"),
                ReadStatus::Expression => Some("模块枚举编码错误：ast::ExprKind"),
                ReadStatus::Predicate => Some("模块枚举编码错误：ast::ContractPredicate"),
                ReadStatus::Condition => Some("模块枚举编码错误：ast::OutputCondition"),
                ReadStatus::Identity => Some("模块枚举编码错误：ValueIdentity"),
                ReadStatus::Operand => Some("模块枚举编码错误：Operand"),
                ReadStatus::IntegerOperation => Some("模块枚举编码错误：IntegerOperation"),
                ReadStatus::IntegerExpression => Some("模块枚举编码错误：IntegerExpression"),
                ReadStatus::Comparison => Some("模块枚举编码错误：Comparison"),
                ReadStatus::FloatingForm => Some("模块枚举编码错误：FloatingForm"),
                ReadStatus::IndexDomain => Some("模块枚举编码错误：IndexDomain"),
                ReadStatus::Fact => Some("模块枚举编码错误：Fact"),
                ReadStatus::ConditionVersion => Some("模块分量条件合同格式不兼容，需要用同一编译器重新编译"),
                ReadStatus::ConditionNode => Some("模块枚举编码错误：EncodedClause<F>"),
                ReadStatus::ContractBorrowSource => Some("模块枚举编码错误：Source"),
                ReadStatus::ContractAddressIdentity => Some("模块地址数值关系无效"),
                ReadStatus::ContractOwnership => Some("invalid ownership tag"),
                ReadStatus::ContractRelationOp => Some("模块枚举编码错误：Op"),
                ReadStatus::ContractContractKind => Some("模块枚举编码错误：ast::ContractKind"),
                ReadStatus::ContractCallParameterKind => Some("模块枚举编码错误：ir::CallParameterKind"),
                ReadStatus::ContractElementFact => Some("模块枚举编码错误：ElementFact"),
                ReadStatus::ContractTextureFormat => Some("模块枚举编码错误：crate::ast::TextureFormat"),
                ReadStatus::ContractTextureDimension => Some("模块枚举编码错误：crate::ast::TextureDimension"),
                ReadStatus::ContractResidencyOutputKind => Some("模块枚举编码错误：OutputKind"),
                ReadStatus::ContractResidency => Some("模块枚举编码错误：Residency"),
                ReadStatus::ContractResidencyOrigin => Some("模块枚举编码错误：Origin"),
                ReadStatus::ContractResidencyPart => Some("模块枚举编码错误：Part"),
                ReadStatus::ContractViewAccess => Some("模块枚举编码错误：Access"),
                ReadStatus::ContractExclusion => Some("模块枚举编码错误：Exclusion"),
                ReadStatus::ContractTaskProjection => Some("模块枚举编码错误：TaskProjection"),
                ReadStatus::ContractReturned => Some("模块枚举编码错误：Returned"),
                ReadStatus::ContractDataLayout => Some("模块枚举编码错误：DataLayout"),
                ReadStatus::ContractElementFacts => Some("模块枚举编码错误：ElementFacts"),
                ReadStatus::ContractInitializationSource => Some("模块枚举编码错误：InitializationSource"),
                ReadStatus::ContractAddressRoot => Some("模块枚举编码错误：Root"),
            }
        }
    }

    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum ScalarTag {
        F32 = 0,
        U32 = 1,
        I32 = 2,
        Bool = 3,
        U64 = 4,
        I64 = 5,
        F64 = 6,
        U8 = 7,
        I8 = 8,
        U16 = 9,
        I16 = 10,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum AccessTag {
        Value = 0,
        Read = 1,
        Write = 2,
        InOut = 3,
        Atomic = 4,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum TargetTag {
        Compute = 0,
        Cpu = 1,
        Gpu = 2,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum ArgumentTag {
        Type = 0,
        Value = 1,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum ExpressionTag {
        Number = 0,
        StaticU32 = 1,
        Bool = 2,
        Name = 3,
        Member = 4,
        Index = 5,
        Call = 6,
        Invoke = 7,
        Construct = 8,
        Specialize = 9,
        FunctionRef = 10,
        Cooperate = 11,
        Target = 12,
        Unary = 13,
        Binary = 14,
        Select = 15,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    pub(crate) enum ConditionTag {
        Name = 0,
        Number = 1,
        Bool = 2,
        Member = 3,
        Unary = 4,
        Binary = 5,
        StaticU32 = 6,
        Constant = 7,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    pub(crate) enum PredicateTag {
        Prefix = 0,
        Nonzero = 1,
        Nonempty = 2,
        Contiguous = 3,
        Memory = 4,
        Index = 5,
        Range = 6,
        SameLength = 7,
        Initialized = 8,
        Cleanup = 9,
    }
    pod!(TypeFields {
        name: Slot,
        arguments: Slot,
        values: Slot,
        size: Slot,
        alignment: Slot,
        components: Slot,
        fields: Slot,
        view: Slot,
        array: Slot,
        enumeration: Slot,
        result: Slot,
        variants: Slot,
        dataset: Slot,
        cleanup: Slot,
        function: Slot
    });
    pod!(NameFields {
        name: Slot,
        canonical: Slot,
        arguments: Slot,
        dataset: Slot,
        view: Slot,
        tile: Slot,
        count: Slot,
        contracts: Slot
    });
    pod!(FunctionFields {
        result: Slot,
        parameters: Slot,
        contracts: Slot
    });
    pod!(ConstantFields {
        ty: Slot,
        bits: Slot
    });
    pod!(ExpressionFields {
        text: Slot,
        a: Slot,
        b: Slot,
        c: Slot,
        arguments: Slot,
        types: Slot,
        ty: Slot,
        target: Slot,
        literal: Slot
    });
    #[repr(C)]
    #[derive(Default)]
    pub(crate) struct ConditionFields {
        text: Slot,
        a: Slot,
        b: Slot,
        literal: Slot,
        constant: Slot
    }
    #[repr(C)]
    #[derive(Default)]
    pub(crate) struct PredicateFields {
        first: Slot,
        second: Slot,
        third: Slot,
        condition: Slot,
        intervals: Slot,
        access: Slot
    }
    #[repr(C)]
    struct ReadHost {
        context: Slot,
        type_fields: unsafe extern "C" fn(Slot) -> TypeFields,
        name_fields: unsafe extern "C" fn(Slot) -> NameFields,
        function_fields: unsafe extern "C" fn(Slot) -> FunctionFields,
        constant_fields: unsafe extern "C" fn(Slot) -> ConstantFields,
        text: unsafe extern "C" fn(Slot, Slot, Bytes) -> ReadStatus,
        string_option: unsafe extern "C" fn(Slot, Slot, Bytes) -> ReadStatus,
        push_u32: unsafe extern "C" fn(Slot, u32),
        push_u64: unsafe extern "C" fn(Slot, u64),
        push_component: unsafe extern "C" fn(Slot, ScalarTag, u32),
        row: unsafe extern "C" fn(Slot, RowKind) -> ReadRow,
        argument: unsafe extern "C" fn(Slot, ArgumentTag) -> Slot,
        optional_value: unsafe extern "C" fn(Slot, OptionalKind) -> Slot,
        shape_expression: unsafe extern "C" fn(Slot) -> Slot,
        shape_literal: unsafe extern "C" fn(Slot, u32),
        shape_name: unsafe extern "C" fn(Slot, Slot, Bytes) -> ReadStatus,
        expression: unsafe extern "C" fn(Slot, ExpressionTag) -> ExpressionFields,
        condition: unsafe extern "C" fn(Slot, ConditionTag) -> ConditionFields,
        predicate: unsafe extern "C" fn(Slot, PredicateTag) -> PredicateFields,
        access: unsafe extern "C" fn(Slot, AccessTag),
        target: unsafe extern "C" fn(Slot, TargetTag),
        optional_access: unsafe extern "C" fn(Slot, AccessTag),
        expression_span: unsafe extern "C" fn(Slot, u64, u64),
    }

    unsafe extern "C" {
    #[link_name="codec.value_format::contract_read_ast_condition"]fn read_condition(input:Bytes,position:*mut usize,output:Slot,host:ReadHost)->ReadStatus;
        #[link_name = "codec.value_format::read_type"]
        fn read_type(input: Bytes, position: *mut usize, output: Slot, host: ReadHost) -> ReadStatus;
        #[link_name = "codec.value_format::read_predicate"]
        fn read_predicate(
            input: Bytes,
            position: *mut usize,
            output: Slot,
            host: ReadHost,
        ) -> ReadStatus;
    }

    struct Context {
        input: Bytes,
        position: *mut usize,
        result: Result<()>,
        #[cfg(feature = "linker")]
        relations: *mut crate::codec::contracts::DecodedRelations,
    }
    type Read = unsafe extern "C" fn(Bytes, *mut usize, Slot, ReadHost) -> ReadStatus;
    unsafe fn parse(context: Slot, output: Slot, read: Read) -> ReadStatus {
        // No Rust reference to Context stays live while native callbacks update
        // its original Result; the copied input is only a borrowed byte view.
        let (input, position) = {
            let c = unsafe { &*context.cast::<Context>() };
            (c.input, c.position)
        };
        unsafe { read(input, position, output, host(context)) }
    }
    pub(crate) fn with_context<T>(
        reader: &mut Reader<'_>,
        read: impl FnOnce(Slot) -> (ReadStatus, T),
    ) -> Result<T> {
        let mut context = Context {
            input: Bytes {
                data: reader.bytes.as_ptr(),
                count: reader.bytes.len(),
            },
            position: ptr::from_mut(&mut reader.position),
            result: Ok(()),
            #[cfg(feature = "linker")]
            relations: ptr::from_mut(&mut reader.relations),
        };
        let (status, value) = read(slot(&mut context));
        if let Some(message) = status.message() {
            context.result = Err(message.into());
        }
        context.result.map(|()| value)
    }
    pub(crate) unsafe fn input(context: Slot) -> (Bytes, *mut usize) {
        let c = unsafe { &*context.cast::<Context>() };
        (c.input, c.position)
    }
    #[cfg(feature = "linker")]
    pub(crate) unsafe fn decoded_relations(
        context: Slot, release: crate::codec::contracts::ReleaseRelation,
    ) -> Slot {
        let relations = unsafe { (*context.cast::<Context>()).relations };
        unsafe { &mut *relations }.writable(release)
    }
    pub(crate) unsafe fn fail(context: Slot, error: Box<dyn std::error::Error>) -> ReadStatus {
        unsafe { &mut *context.cast::<Context>() }.result = Err(error);
        ReadStatus::RustError
    }
    pub(in crate::codec) fn decode(reader: &mut Reader<'_>) -> Result<ir::Ty> {
        with_context(reader, |context| {
            let mut value = empty_type();
            let status = unsafe { parse(context, slot(&mut value), read_type) };
            (status, value)
        })
    }
    pub(crate) unsafe fn native_type(context: Slot, output: &mut ir::Ty) -> ReadStatus {
        unsafe { parse(context, slot(output), read_type) }
    }
    pub(crate) unsafe fn native_predicate(
        context: Slot,
        output: &mut ast::ContractPredicate,
    ) -> ReadStatus {
        let mut value = empty_predicate();
        let status = unsafe { parse(context, slot(&mut value), read_predicate) };
        if status == ReadStatus::Success { *output = value; }
        status
    }
    pub(crate) unsafe fn native_condition(
        context: Slot,
        output: &mut ast::OutputCondition,
    ) -> ReadStatus {
        let mut value = empty_condition();
        let status = unsafe { parse(context, slot(&mut value), read_condition) };
        if status == ReadStatus::Success { *output = value; }
        status
    }
    pub(crate) unsafe extern "C" fn native_text(
        context: Slot,
        output: Slot,
        bytes: Bytes,
    ) -> ReadStatus {
        unsafe { text(context, output, bytes) }
    }
    pub(crate) fn empty_type() -> ir::Ty {
        ir::Ty {
            name: String::new(),
            arguments: Vec::new(),
            values: Vec::new(),
            size: 0,
            align: 0,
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
        }
    }
    fn empty_name() -> ast::TypeName {
        ast::TypeName::named("")
    }
    fn empty_expression() -> ast::Expr {
        ast::Expr {
            kind: ast::ExprKind::StaticU32(0),
            span: ast::Span::default(),
        }
    }
    fn empty_condition() -> ast::OutputCondition {
        ast::OutputCondition::Bool(false)
    }
    fn empty_predicate() -> ast::ContractPredicate {
        ast::ContractPredicate::Nonzero(String::new())
    }
    fn access_value(value: AccessTag) -> ast::Access {
        match value {
            AccessTag::Value => ast::Access::Value,
            AccessTag::Read => ast::Access::Read,
            AccessTag::Write => ast::Access::Write,
            AccessTag::InOut => ast::Access::InOut,
            AccessTag::Atomic => ast::Access::Atomic,
        }
    }
    fn target_value(value: TargetTag) -> ast::Target {
        match value {
            TargetTag::Compute => ast::Target::Compute,
            TargetTag::Cpu => ast::Target::Cpu,
            TargetTag::Gpu => ast::Target::Gpu,
        }
    }
    unsafe extern "C" fn type_fields(output: Slot) -> TypeFields {
        let value = unsafe { &mut *output.cast::<ir::Ty>() };
        TypeFields {
            name: slot(&mut value.name),
            arguments: slot(&mut value.arguments),
            values: slot(&mut value.values),
            size: slot(&mut value.size),
            alignment: slot(&mut value.align),
            components: slot(&mut value.components),
            fields: slot(&mut value.fields),
            view: slot(&mut value.view),
            array: slot(&mut value.array),
            enumeration: slot(&mut value.enumeration),
            result: slot(&mut value.result),
            variants: slot(&mut value.variants),
            dataset: slot(&mut value.dataset),
            cleanup: slot(&mut value.cleanup),
            function: slot(&mut value.function),
        }
    }
    unsafe extern "C" fn name_fields(output: Slot) -> NameFields {
        let value = unsafe { &mut *output.cast::<ast::TypeName>() };
        NameFields {
            name: slot(&mut value.name),
            canonical: slot(&mut value.canonical),
            arguments: slot(&mut value.arguments),
            dataset: slot(&mut value.dataset),
            view: slot(&mut value.view),
            tile: slot(&mut value.tile),
            count: slot(&mut value.count),
            contracts: slot(&mut value.contracts),
        }
    }
    unsafe extern "C" fn function_fields(output: Slot) -> FunctionFields {
        let value = unsafe { &mut *output.cast::<ir::CFunctionType>() };
        FunctionFields {
            result: slot(&mut value.result),
            parameters: slot(&mut value.parameters),
            contracts: slot(&mut value.contracts),
        }
    }
    unsafe extern "C" fn constant_fields(output: Slot) -> ConstantFields {
        let value = unsafe { &mut *output.cast::<ast::OutputConstant>() };
        ConstantFields {
            ty: slot(&mut value.ty),
            bits: slot(&mut value.bits),
        }
    }
    unsafe fn make_text(context: Slot, bytes: Bytes) -> std::result::Result<String, ReadStatus> {
        let bytes = unsafe { std::slice::from_raw_parts(bytes.data, bytes.count) };
        match std::str::from_utf8(bytes) {
            Ok(value) => Ok(value.to_owned()),
            Err(error) => {
                unsafe { &mut *context.cast::<Context>() }.result = Err(error.into());
                Err(ReadStatus::RustError)
            }
        }
    }
    unsafe extern "C" fn text(context: Slot, output: Slot, bytes: Bytes) -> ReadStatus {
        match unsafe { make_text(context, bytes) } {
            Ok(value) => {
                unsafe { *output.cast::<String>() = value };
                ReadStatus::Success
            }
            Err(status) => status,
        }
    }
    unsafe extern "C" fn string_option(context: Slot, output: Slot, bytes: Bytes) -> ReadStatus {
        match unsafe { make_text(context, bytes) } {
            Ok(value) => {
                unsafe { *output.cast::<Option<String>>() = Some(value) };
                ReadStatus::Success
            }
            Err(status) => status,
        }
    }
    unsafe extern "C" fn push_u32(output: Slot, value: u32) {
        unsafe { &mut *output.cast::<Vec<u32>>() }.push(value);
    }
    unsafe extern "C" fn push_u64(output: Slot, value: u64) {
        unsafe { &mut *output.cast::<Vec<u64>>() }.push(value);
    }
    unsafe extern "C" fn push_component(output: Slot, value: ScalarTag, word: u32) {
        let scalar = match value {
            ScalarTag::F32 => ir::Scalar::F32,
            ScalarTag::U32 => ir::Scalar::U32,
            ScalarTag::I32 => ir::Scalar::I32,
            ScalarTag::Bool => ir::Scalar::Bool,
            ScalarTag::U64 => ir::Scalar::U64,
            ScalarTag::I64 => ir::Scalar::I64,
            ScalarTag::F64 => ir::Scalar::F64,
            ScalarTag::U8 => ir::Scalar::U8,
            ScalarTag::I8 => ir::Scalar::I8,
            ScalarTag::U16 => ir::Scalar::U16,
            ScalarTag::I16 => ir::Scalar::I16,
        };
        unsafe { &mut *output.cast::<Vec<(ir::Scalar, u32)>>() }.push((scalar, word));
    }
    unsafe extern "C" fn access(output: Slot, value: AccessTag) {
        unsafe { *output.cast::<ast::Access>() = access_value(value) };
    }
    unsafe extern "C" fn target(output: Slot, value: TargetTag) {
        unsafe { *output.cast::<ast::Target>() = target_value(value) };
    }
    unsafe extern "C" fn optional_access(output: Slot, value: AccessTag) {
        unsafe { *output.cast::<Option<ast::Access>>() = Some(access_value(value)) };
    }
    unsafe extern "C" fn expression_span(output: Slot, start: u64, end: u64) {
        unsafe { &mut *output.cast::<ast::Expr>() }.span = ast::Span {
            start: start as usize,
            end: end as usize,
        };
    }


    pub(crate) unsafe extern "C" fn condition_fields(output: Slot, kind: ConditionTag) -> ConditionFields {
        use ast::OutputCondition as Node;
        let value = unsafe { &mut *output.cast::<Node>() };
        *value = match kind {
            ConditionTag::Name => Node::Name(String::new()),
            ConditionTag::Number => Node::Number(String::new()),
            ConditionTag::Bool => Node::Bool(false),
            ConditionTag::Member => Node::Member(Box::new(empty_condition()), String::new()),
            ConditionTag::Unary => Node::Unary(String::new(), Box::new(empty_condition())),
            ConditionTag::Binary => Node::Binary(String::new(), Box::new(empty_condition()), Box::new(empty_condition())),
            ConditionTag::StaticU32 => Node::StaticU32(0),
            ConditionTag::Constant => Node::Constant(ast::OutputConstant::new(empty_type(), Vec::new())),
        };
        match value {
            Node::Name(text) | Node::Number(text) => ConditionFields { text: slot(text), ..ConditionFields::default() },
            Node::Bool(literal) => ConditionFields { literal: slot(literal), ..ConditionFields::default() },
            Node::StaticU32(literal) => ConditionFields { literal: slot(literal), ..ConditionFields::default() },
            Node::Member(child, text) | Node::Unary(text, child) => ConditionFields {
                text: slot(text), a: slot(child.as_mut()), ..ConditionFields::default()
            },
            Node::Binary(text, left, right) => ConditionFields {
                text: slot(text), a: slot(left.as_mut()), b: slot(right.as_mut()), ..ConditionFields::default()
            },
            Node::Constant(constant) => ConditionFields { constant: slot(constant), ..ConditionFields::default() },
        }
    }

    pub(crate) unsafe extern "C" fn predicate_fields(output: Slot, kind: PredicateTag) -> PredicateFields {
        use ast::ContractPredicate as Predicate;
        let value = unsafe { &mut *output.cast::<Predicate>() };
        *value = match kind {
            PredicateTag::Prefix => Predicate::Prefix { data: String::new(), count: String::new(), field: String::new() },
            PredicateTag::Nonzero => Predicate::Nonzero(String::new()),
            PredicateTag::Nonempty => Predicate::Nonempty(String::new()),
            PredicateTag::Contiguous => Predicate::Contiguous(String::new()),
            PredicateTag::Memory => Predicate::Memory(None),
            PredicateTag::Index => Predicate::Index { value: String::new(), resource: String::new() },
            PredicateTag::Range => Predicate::Range { value: String::new(), intervals: Vec::new() },
            PredicateTag::SameLength => Predicate::SameLength { left: String::new(), right: String::new() },
            PredicateTag::Initialized => Predicate::Initialized { value: String::new(), condition: empty_condition() },
            PredicateTag::Cleanup => Predicate::Cleanup { value: String::new(), condition: empty_condition() },
        };
        match value {
            Predicate::Prefix { data, count, field } => PredicateFields {
                first: slot(data), second: slot(count), third: slot(field), ..PredicateFields::default()
            },
            Predicate::Nonzero(first) | Predicate::Nonempty(first) | Predicate::Contiguous(first) => {
                PredicateFields { first: slot(first), ..PredicateFields::default() }
            }
            Predicate::Memory(access) => PredicateFields { access: slot(access), ..PredicateFields::default() },
            Predicate::Index { value: first, resource: second } | Predicate::SameLength { left: first, right: second } => {
                PredicateFields { first: slot(first), second: slot(second), ..PredicateFields::default() }
            }
            Predicate::Range { value, intervals } => PredicateFields {
                first: slot(value), intervals: slot(intervals), ..PredicateFields::default()
            },
            Predicate::Initialized { value, condition } | Predicate::Cleanup { value, condition } => PredicateFields {
                first: slot(value), condition: slot(condition), ..PredicateFields::default()
            },
        }
    }

    fn expression_fields_of(value: &mut ast::ExprKind) -> ExpressionFields {
        use ast::ExprKind::*;
        match value {
            Number(text) | Name(text) => ExpressionFields { text: slot(text), ..ExpressionFields::default() },
            StaticU32(literal) => ExpressionFields { literal: slot(literal), ..ExpressionFields::default() },
            Bool(literal) => ExpressionFields { literal: slot(literal), ..ExpressionFields::default() },
            Member(a, text) | Unary(text, a) => ExpressionFields {
                text: slot(text), a: slot(a.as_mut()), ..ExpressionFields::default()
            },
            Index(a, b) => ExpressionFields { a: slot(a.as_mut()), b: slot(b.as_mut()), ..ExpressionFields::default() },
            Target(target, a) => ExpressionFields {
                target: slot(target), a: slot(a.as_mut()), ..ExpressionFields::default()
            },
            Binary(text, a, b) => ExpressionFields {
                text: slot(text), a: slot(a.as_mut()), b: slot(b.as_mut()), ..ExpressionFields::default()
            },
            Select(a, b, c) => ExpressionFields {
                a: slot(a.as_mut()), b: slot(b.as_mut()), c: slot(c.as_mut()), ..ExpressionFields::default()
            },
            Call(text, arguments) => ExpressionFields {
                text: slot(text), arguments: slot(arguments), ..ExpressionFields::default()
            },
            Invoke(a, arguments) => ExpressionFields {
                a: slot(a.as_mut()), arguments: slot(arguments), ..ExpressionFields::default()
            },
            Construct(ty, arguments) => ExpressionFields {
                ty: slot(ty), arguments: slot(arguments), ..ExpressionFields::default()
            },
            Specialize(text, types, arguments) => ExpressionFields {
                text: slot(text), types: slot(types), arguments: slot(arguments), ..ExpressionFields::default()
            },
            FunctionRef(text, types) => ExpressionFields { text: slot(text), types: slot(types), ..ExpressionFields::default() },
            Cooperate(text, types, arguments) => ExpressionFields {
                text: slot(text), types: slot(types), arguments: slot(arguments), ..ExpressionFields::default()
            },
        }
    }

    unsafe extern "C" fn expression_fields(output: Slot, kind: ExpressionTag) -> ExpressionFields {
        use ast::ExprKind::*;
        let value = unsafe { &mut *output.cast::<ast::Expr>() };
        let child = || Box::new(empty_expression());
        value.kind = match kind {
            ExpressionTag::Number => Number(String::new()),
            ExpressionTag::StaticU32 => StaticU32(0),
            ExpressionTag::Bool => Bool(false),
            ExpressionTag::Name => Name(String::new()),
            ExpressionTag::Member => Member(child(), String::new()),
            ExpressionTag::Index => Index(child(), child()),
            ExpressionTag::Call => Call(String::new(), Vec::new()),
            ExpressionTag::Invoke => Invoke(child(), Vec::new()),
            ExpressionTag::Construct => Construct(empty_name(), Vec::new()),
            ExpressionTag::Specialize => Specialize(String::new(), Vec::new(), Vec::new()),
            ExpressionTag::FunctionRef => FunctionRef(String::new(), Vec::new()),
            ExpressionTag::Cooperate => Cooperate(String::new(), None, Vec::new()),
            ExpressionTag::Target => Target(ast::Target::Cpu, child()),
            ExpressionTag::Unary => Unary(String::new(), child()),
            ExpressionTag::Binary => Binary(String::new(), child(), child()),
            ExpressionTag::Select => Select(child(), child(), child()),
        };
        expression_fields_of(&mut value.kind)
    }

    #[repr(u32)]
    enum RowKind { Type, Field, Variant, Parameter, Interval, Expression, Predicate }
    #[repr(u32)]
    enum OptionalKind { Type, Name, Function, Shape, Predicates, Arguments }

    #[repr(C)]
    #[derive(Default)]
    struct ReadRow { first: Slot, second: Slot, third: Slot }
    #[repr(C)]
    pub(crate) struct IntervalSlots { lower: Slot, upper: Slot }

    unsafe fn append<'a, T>(output: Slot, value: T) -> &'a mut T {
        let values = unsafe { &mut *output.cast::<Vec<T>>() };
        values.push(value);
        values.last_mut().unwrap()
    }

    pub(crate) unsafe extern "C" fn append_interval(output: Slot) -> IntervalSlots {
        let (lower, upper) = unsafe { append(output, (empty_condition(), empty_condition())) };
        IntervalSlots { lower: slot(lower), upper: slot(upper) }
    }

    unsafe extern "C" fn append_row(output: Slot, kind: RowKind) -> ReadRow {
        match kind {
            RowKind::Type => ReadRow { first: slot(unsafe { append(output, empty_type()) }), ..ReadRow::default() },
            RowKind::Field => {
                let (name, word, ty) = unsafe { append(output, (String::new(), 0u32, Box::new(empty_type()))) };
                ReadRow { first: slot(name), second: slot(word), third: slot(ty.as_mut()) }
            }
            RowKind::Variant => {
                let value = unsafe { append(output, ir::Variant { name: String::new(), discriminant: 0, ty: Box::new(empty_type()) }) };
                ReadRow { first: slot(&mut value.name), second: slot(&mut value.discriminant), third: slot(value.ty.as_mut()) }
            }
            RowKind::Parameter => {
                let (access, ty) = unsafe { append(output, (ast::Access::Value, empty_name())) };
                ReadRow { first: slot(access), second: slot(ty), ..ReadRow::default() }
            }
            RowKind::Interval => {
                let pair = unsafe { append_interval(output) };
                ReadRow { first: pair.lower, second: pair.upper, ..ReadRow::default() }
            }
            RowKind::Expression => ReadRow { first: slot(unsafe { append(output, empty_expression()) }), ..ReadRow::default() },
            RowKind::Predicate => ReadRow { first: slot(unsafe { append(output, empty_predicate()) }), ..ReadRow::default() },
        }
    }

    unsafe extern "C" fn append_argument(output: Slot, kind: ArgumentTag) -> Slot {
        use ast::GenericArgument::*;
        let value = unsafe { append(output, match kind {
            ArgumentTag::Type => Type(empty_name()),
            ArgumentTag::Value => Value(ast::Shape::Literal(0)),
        }) };
        match value { Type(ty) => slot(ty), Value(shape) => slot(shape) }
    }

    unsafe extern "C" fn optional_value(output: Slot, kind: OptionalKind) -> Slot {
        match kind {
            OptionalKind::Type => slot(unsafe { &mut *output.cast::<Option<Box<ir::Ty>>>() }.insert(Box::new(empty_type())).as_mut()),
            OptionalKind::Name => slot(unsafe { &mut *output.cast::<Option<Box<ast::TypeName>>>() }.insert(Box::new(empty_name())).as_mut()),
            OptionalKind::Function => {
                let value = ir::CFunctionType { result: empty_name(), parameters: Vec::new(), contracts: Vec::new() };
                slot(unsafe { &mut *output.cast::<Option<Box<ir::CFunctionType>>>() }.insert(Box::new(value)).as_mut())
            }
            OptionalKind::Shape => slot(unsafe { &mut *output.cast::<Option<ast::Shape>>() }.insert(ast::Shape::Literal(0))),
            OptionalKind::Predicates => slot(unsafe { &mut *output.cast::<Option<Box<Vec<ast::ContractPredicate>>>>() }.insert(Box::new(Vec::new())).as_mut()),
            OptionalKind::Arguments => slot(unsafe { &mut *output.cast::<Option<Vec<ast::GenericArgument>>>() }.insert(Vec::new())),
        }
    }

    unsafe extern "C" fn shape_expression(output: Slot) -> Slot {
        let value = unsafe { &mut *output.cast::<ast::Shape>() };
        *value = ast::Shape::Expression(Box::new(empty_expression()));
        match value {
            ast::Shape::Expression(value) => slot(value.as_mut()),
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }

    unsafe extern "C" fn shape_literal(output: Slot, value: u32) {
        unsafe { *output.cast::<ast::Shape>() = ast::Shape::Literal(value) };
    }
    unsafe extern "C" fn shape_name(context: Slot, output: Slot, bytes: Bytes) -> ReadStatus {
        match unsafe { make_text(context, bytes) } {
            Ok(value) => {
                unsafe { *output.cast::<ast::Shape>() = ast::Shape::Constant(value) };
                ReadStatus::Success
            }
            Err(status) => status,
        }
    }

    fn host(context: Slot) -> ReadHost {
        ReadHost {
            context,
            type_fields,
            name_fields,
            function_fields,
            constant_fields,
            text,
            string_option,
            push_u32,
            push_u64,
            push_component,
            row: append_row,
            argument: append_argument,
            optional_value,
            shape_expression,
            shape_literal,
            shape_name,
            expression: expression_fields,
            condition: condition_fields,
            predicate: predicate_fields,
            access,
            target,
            optional_access,
            expression_span,
        }
    }
}

// Physical construction for the original public contract wire.
impl crate::codec::contracts::Native for ir::Ty {
    fn empty() -> Self {
        reading::empty_type()
    }
    unsafe fn write(&self, output: *mut c_void) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_ast_type"]
            fn write(source: Address, output: *mut c_void, host: Host);
        }
        unsafe { write(address(self), output, HOST) }
    }
    unsafe fn read(context: *mut c_void, output: &mut Self) -> crate::codec::ReadStatus {
        unsafe { reading::native_type(context, output) }
    }
}

impl crate::codec::contracts::Native for ast::ContractPredicate {
    fn empty() -> Self {
        ast::ContractPredicate::Nonzero(String::new())
    }
    unsafe fn write(&self, output: *mut c_void) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_ast_predicate"]
            fn write(source: Address, output: *mut c_void, host: Host);
        }
        unsafe { write(address(self), output, HOST) }
    }
    unsafe fn read(context: *mut c_void, output: &mut Self) -> crate::codec::ReadStatus {
        unsafe { reading::native_predicate(context, output) }
    }
}

impl crate::codec::contracts::Native for ast::OutputCondition {
    fn empty() -> Self {
        ast::OutputCondition::Bool(false)
    }
    unsafe fn write(&self, output: *mut c_void) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_ast_condition"]
            fn write(source: Address, output: *mut c_void, host: Host);
        }
        unsafe { write(address(self), output, HOST) }
    }
    unsafe fn read(context: *mut c_void, output: &mut Self) -> crate::codec::ReadStatus {
        unsafe { reading::native_condition(context, output) }
    }
}
