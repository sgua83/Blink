use std::path::PathBuf;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct Span {
    pub start: usize,
    pub end: usize,
}

#[derive(Clone, Debug)]
pub struct Source {
    pub path: PathBuf,
    pub text: std::sync::Arc<str>,
}

#[derive(Clone, Debug)]
pub struct Diagnostic {
    pub source: Source,
    pub span: Span,
    pub code: &'static str,
    pub message: String,
}
impl std::fmt::Display for Diagnostic {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let SourceLine { point, line_end } = source_line(&self.source.text, self.span.start);
        let (line, column) = (point.line, point.column);
        let content = &self.source.text[point.line_start..line_end];
        write!(
            f,
            "{}:{line}:{column}: {}: {}\n  {content}\n  {}^",
            self.source.path.display(),
            self.code,
            self.message,
            " ".repeat(column - 1)
        )
    }
}
impl std::error::Error for Diagnostic {}
pub type Result<T> = std::result::Result<T, Diagnostic>;
impl Source {
    pub fn fail<T>(&self, span: Span, code: &'static str, message: impl Into<String>) -> Result<T> {
        Err(Diagnostic {
            source: self.clone(),
            span,
            code,
            message: message.into(),
        })
    }
}

#[repr(C)]
pub(crate) struct SourcePoint {
    pub(crate) line: usize,
    pub(crate) column: usize,
    line_start: usize,
}

#[repr(C)]
struct SourceLine {
    point: SourcePoint,
    line_end: usize,
}

unsafe extern "C" {
    #[link_name = "blink.text_core::source_line"]
    fn resolve_line(input: *const u8, count: usize, offset: usize) -> SourceLine;
}

fn source_line(text: &str, offset: usize) -> SourceLine {
    let offset = text[..offset.min(text.len())].len();
    unsafe { resolve_line(text.as_ptr(), text.len(), offset) }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum Access {
    Value,
    Read,
    Write,
    InOut,
    Atomic,
}
impl Access {
    pub fn reads(self) -> bool {
        matches!(self, Self::Read | Self::InOut | Self::Atomic)
    }
    pub fn writes(self) -> bool {
        matches!(self, Self::Write | Self::InOut | Self::Atomic)
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum Target {
    Compute,
    Cpu,
    Gpu,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum TextureDimension {
    D2 = 2,
    D3 = 3,
}
impl TextureDimension {
    pub fn components(self) -> usize {
        match self { Self::D2 => 2, Self::D3 => 3 }
    }
    pub fn name(self) -> &'static str {
        match self { Self::D2 => "texture2d", Self::D3 => "texture3d" }
    }
}
/// 原texel编码；B资源声明、原生描述和BLTEX共用同一格式身份。
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum TextureFormat {
    Rgba32Float = 0,
    Rgba8Unorm = 1,
    Rgba8Srgb = 2,
    R8Unorm = 3,
    Rg16Unorm = 4,
    Rgb10A2Unorm = 5,
    R11G11B10Float = 6,
    R16Float = 7,
}
impl TextureFormat {
    pub fn name(self) -> &'static str {
        match self {
            Self::Rgba32Float => "rgba32_float", Self::Rgba8Unorm => "rgba8_unorm",
            Self::Rgba8Srgb => "rgba8_srgb", Self::R8Unorm => "r8_unorm",
            Self::Rg16Unorm => "rg16_unorm", Self::Rgb10A2Unorm => "rgb10a2_unorm",
            Self::R11G11B10Float => "r11g11b10_float",
            Self::R16Float => "r16_float",
        }
    }
    pub fn from_name(name: &str) -> Option<Self> { crate::codec::types::format_name(name) }
    pub fn from_code(code: u32) -> Option<Self> {
        match code {
            0 => Some(Self::Rgba32Float), 1 => Some(Self::Rgba8Unorm), 2 => Some(Self::Rgba8Srgb),
            3 => Some(Self::R8Unorm), 4 => Some(Self::Rg16Unorm), 5 => Some(Self::Rgb10A2Unorm),
            6 => Some(Self::R11G11B10Float),
            7 => Some(Self::R16Float),
            _ => None,
        }
    }
    pub fn texel_bytes(self) -> usize {
        match self {
            Self::Rgba32Float => 16, Self::R8Unorm => 1, Self::R16Float => 2,
            Self::Rgba8Unorm | Self::Rgba8Srgb | Self::Rg16Unorm | Self::Rgb10A2Unorm | Self::R11G11B10Float => 4,
        }
    }
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct TypeName {
    pub name: String,
    /// 已由实际 Ty 绑定的完整名义键；源码名称始终按词法作用域解析。
    pub(crate) canonical: bool,
    pub arguments: Vec<GenericArgument>,
    pub dataset: bool,
    pub view: bool,
    pub tile: bool,
    pub count: Option<Shape>,
    pub contracts: Option<Box<Vec<ContractPredicate>>>,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C, u32)]
pub enum Shape {
    Literal(u32),
    Constant(String),
    Expression(Box<Expr>),
}

#[derive(Clone, Copy)]
pub(crate) enum BorrowedShape<'a> {
    Literal(u32),
    Constant(&'a str),
    Expression(&'a Expr),
}

impl BorrowedShape<'_> {
    fn into_owned(self) -> Shape {
        match self {
            Self::Literal(value) => Shape::Literal(value),
            Self::Constant(name) => Shape::Constant(name.into()),
            Self::Expression(expression) => Shape::Expression(Box::new(expression.clone())),
        }
    }
}

impl Shape {
    pub(crate) fn borrowed(&self) -> BorrowedShape<'_> {
        match self {
            Self::Literal(value) => BorrowedShape::Literal(*value),
            Self::Constant(name) => BorrowedShape::Constant(name),
            Self::Expression(expression) => BorrowedShape::Expression(expression),
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) struct TextureType<'a> {
    pub dimension: TextureDimension,
    pub format: Option<TextureFormat>,
    pub length: Option<BorrowedShape<'a>>,
}

impl TypeName {
    pub fn is_never(&self) -> bool { crate::codec::types::is_never(self) }
    pub fn mentions_owned(&self) -> bool { crate::codec::types::mentions_owned(self) }
    pub fn is_acceleration(&self) -> bool { crate::codec::types::is_acceleration(self) }

    pub(crate) fn texture_type(&self) -> Option<TextureType<'_>> { crate::codec::types::texture_type(self) }

    pub fn texture_array_shape(&self) -> Option<Shape> {
        self.texture_type()?.length.map(BorrowedShape::into_owned)
    }

    pub fn is_texture_resource(&self) -> bool { crate::codec::types::texture_dimension(self, true).is_some() }

    pub fn texture_dimension(&self) -> Option<TextureDimension> { crate::codec::types::texture_dimension(self, true) }

    pub fn texture_format(&self) -> Option<TextureFormat> { crate::codec::types::texture_format(self) }


    pub fn is_texture(&self) -> bool { crate::codec::types::texture_dimension(self, false).is_some() }

    pub fn named(name: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            canonical: false,
            arguments: Vec::new(),
            dataset: false,
            view: false,
            tile: false,
            count: None,
            contracts: None,
        }
    }
    pub fn mentions(&self, name: &str) -> bool { crate::codec::types::mentions(self, name) }
}
#[derive(Clone, Debug)]
pub struct Field {
    pub name: String,
    pub ty: TypeName,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub struct VariantDeclaration {
    pub name: String,
    pub payload: TypeName,
    pub discriminant: Expr,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub struct Record {
    pub name: String,
    pub types: Vec<TypeParameter>,
    pub values: Vec<ValueParameter>,
    pub stride: Option<Shape>,
    pub enumeration: Option<TypeName>,
    pub variants: Vec<VariantDeclaration>,
    pub fields: Vec<Field>,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub struct Param {
    pub name: String,
    pub ty: TypeName,
    pub access: Access,
    pub span: Span,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum ContractKind {
    Requires,
    Ensures,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ContractPredicate {
    Prefix {
        data: String,
        count: String,
        field: String,
    },
    Nonzero(String),
    Nonempty(String),
    Contiguous(String),
    Memory(Option<Access>),
    Index {
        value: String,
        resource: String,
    },
    Range { value: String, intervals: Vec<(OutputCondition, OutputCondition)> },
    SameLength { left: String, right: String },
    Initialized {
        value: String,
        condition: OutputCondition,
    },
    Cleanup { value: String, condition: OutputCondition },
}
// A source interface expression has no calls, storage access or effects. Names
// denote immutable input values; `returned` denotes this call's actual result.
#[repr(transparent)]
#[derive(Debug)]
pub struct OutputCondition(std::ptr::NonNull<std::ffi::c_void>);
unsafe impl Send for OutputCondition {}
unsafe impl Sync for OutputCondition {}
impl Drop for OutputCondition {
    fn drop(&mut self) {
        unsafe { crate::codec::types::drop_condition_raw(self.0.as_ptr()); }
    }
}
#[derive(Clone, Debug)]
pub struct OutputConstant {
    pub ty: crate::ir::Ty,
    pub bits: Vec<crate::ir::Bits>,
    #[cfg(feature = "compiler")]
    pub generated_origin: Option<std::sync::Arc<crate::ir::GeneratedOrigin>>,
}
impl OutputConstant {
    pub fn new(ty: crate::ir::Ty, bits: Vec<crate::ir::Bits>) -> Self {
        Self { ty, bits, #[cfg(feature = "compiler")] generated_origin: None }
    }
}
impl PartialEq for OutputConstant {
    fn eq(&self, other: &Self) -> bool { self.ty == other.ty && self.bits == other.bits }
}
impl Eq for OutputConstant {}
impl PartialOrd for OutputConstant {
    fn partial_cmp(&self, other:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(other))}
}
impl Ord for OutputConstant {
    fn cmp(&self,other:&Self)->std::cmp::Ordering{
        self.ty.cmp(&other.ty).then_with(||self.bits.cmp(&other.bits))
    }
}

impl Clone for OutputCondition {
    fn clone(&self) -> Self { crate::codec::types::clone_condition(self) }
}
impl PartialEq for OutputCondition {
    fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() }
}
impl Eq for OutputCondition {}
impl Ord for OutputCondition {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering { crate::codec::types::compare_conditions(self, other) }
}
impl PartialOrd for OutputCondition {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
}
impl OutputCondition {
    pub fn from_expr(value: &Expr) -> Option<Self> { crate::codec::types::expression_condition(value) }
    pub(crate) fn bool(value: bool) -> Self { crate::codec::types::bool_condition(value) }
    #[cfg(feature = "compiler")]
    pub(crate) fn constant(value: OutputConstant) -> Self { crate::codec::types::constant_condition(value) }
    pub(crate) fn as_ptr(&self) -> *mut std::ffi::c_void { self.0.as_ptr() }
    #[cfg(feature = "compiler")]
    pub(crate) fn into_raw(self) -> *mut std::ffi::c_void { std::mem::ManuallyDrop::new(self).0.as_ptr() }
    pub(crate) unsafe fn from_raw(ptr: *mut std::ffi::c_void) -> Self { Self(unsafe { std::ptr::NonNull::new_unchecked(ptr) }) }
    #[cfg(feature = "compiler")]
    pub(crate) unsafe fn borrow_raw(slot: &*mut std::ffi::c_void) -> &Self { unsafe { &*std::ptr::from_ref(slot).cast::<Self>() } }
}

#[derive(Clone, Debug)]
pub struct FunctionContract {
    pub kind: ContractKind,
    pub predicate: ContractPredicate,
    pub span: Span,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TypeFamily {
    Numeric,
    Floating,
    Integer,
    ScalarNumeric,
    ScalarInteger,
    Named(String),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TypeParameter {
    pub name: String,
    pub family: Option<TypeFamily>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValueParameter {
    pub name: String,
    pub choices: Option<Vec<u32>>,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C, u32)]
pub enum GenericArgument {
    Type(TypeName),
    Value(Shape),
}
impl GenericArgument {
    pub(crate) fn borrowed_shape(&self) -> Option<BorrowedShape<'_>> { crate::codec::types::argument_shape(self) }
}
#[derive(Clone, Debug)]
pub struct Function {
    pub name: String,
    pub types: Vec<TypeParameter>,
    pub values: Vec<ValueParameter>,
    pub params: Vec<Param>,
    pub result: TypeName,
    pub kind: FunctionKind,
    pub target: Target,
    pub contracts: Vec<FunctionContract>,
    pub body: Option<Vec<Stmt>>,
    pub c_abi: bool,
    pub external: Option<ExternalName>,
    pub span: Span,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct ExternalName {
    pub library: String,
    pub symbol: String,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum FunctionKind {
    Value,
    Cooperative,
    Constant,
}
#[derive(Clone, Debug)]
pub struct TypeSet {
    pub name: String,
    pub members: Vec<TypeName>,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub struct Module {
    pub name: String,
    pub imports: Vec<String>,
    pub records: Vec<Record>,
    pub type_sets: Vec<TypeSet>,
    pub functions: Vec<Function>,
    pub source: Source,
}
#[derive(Clone, Debug)]
pub struct Expr {
    pub kind: ExprKind,
    pub span: Span,
}
// Source positions locate syntax; expression identity is its actual syntax.
impl PartialEq for Expr { fn eq(&self,other:&Self)->bool { self.kind==other.kind } }
impl Eq for Expr {}
impl PartialOrd for Expr {fn partial_cmp(&self,other:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(other))}}
impl Ord for Expr {fn cmp(&self,other:&Self)->std::cmp::Ordering{self.kind.cmp(&other.kind)}}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ExprKind {
    Number(String),
    StaticU32(u32),
    Bool(bool),
    Name(String),
    Member(Box<Expr>, String),
    Index(Box<Expr>, Box<Expr>),
    Call(String, Vec<Expr>),
    Invoke(Box<Expr>, Vec<Expr>),
    Construct(TypeName, Vec<Expr>),
    Specialize(String, Vec<GenericArgument>, Vec<Expr>),
    FunctionRef(String, Vec<GenericArgument>),
    Cooperate(String, Option<Vec<GenericArgument>>, Vec<Expr>),
    Target(Target, Box<Expr>),
    Unary(String, Box<Expr>),
    Binary(String, Box<Expr>, Box<Expr>),
    Select(Box<Expr>, Box<Expr>, Box<Expr>),
}
#[derive(Clone, Debug)]
pub struct Stmt {
    pub kind: StmtKind,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub struct ParallelDomain {
    pub dataset: String,
    pub count: Option<Expr>,
    pub selection: Option<Expr>,
}
#[derive(Clone, Debug)]
pub struct MatchArm {
    pub variant: String,
    pub binding: Option<String>,
    pub body: Vec<Stmt>,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub enum StmtKind {
    Declare(TypeName, String),
    Let(Option<TypeName>, String, Expr),
    Assign(Expr, String, Expr),
    Expr(Expr),
    If(Expr, Vec<Stmt>, Vec<Stmt>),
    Match(Expr, Vec<MatchArm>),
    While(Expr, Vec<Stmt>),
    For(String, Expr, Option<Expr>, Vec<Stmt>),
    Parallel(String, ParallelDomain, Vec<Stmt>),
    Return(Option<Expr>),
    Break,
    Continue,
    Phase,
    Seek(String, Expr),
}

pub(crate) fn type_name(ty: &TypeName) -> String {
    let mut name = String::new();
    write_type_name(&mut name, ty);
    name
}

pub(crate) fn write_type_name(name: &mut String, ty: &TypeName) {
    crate::codec::types::source_type_name(ty, name);
}

pub(crate) fn write_type_contracts(name: &mut String, outputs: &[ContractPredicate]) {
    crate::codec::types::contract_names(outputs, name);
}

pub(crate) fn expression_name(expression: &Expr) -> String {
    let mut name = String::new();
    crate::codec::types::expression_name(expression, &mut name);
    name
}
