//! B traverses the original conditions; World children finish outside native stepping.
//! Result nodes, types, bits and member indices keep their original native owners.
use super::*;
use std::{ffi::c_void, ptr};
type Address = *mut c_void;

#[repr(C)]
#[derive(Clone, Copy)]
struct Bytes { data: *const u8, count: u64 }
impl Bytes {
    fn of(text: &str) -> Self { Self { data: text.as_ptr(), count: text.len() as u64 } }
    unsafe fn text<'a>(self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data, self.count as usize)) }
    }
}
#[repr(C)]
struct TypeResult { ty: Address, literal: u32, ok: u32 }
#[repr(C)]
struct Node { kind: u32, flag: u32, text: Bytes, left: Address, right: Address }
#[repr(C)]
struct Constant { ty: Address, bits: Address, count: u64 }
#[repr(C)]
struct TypeInfo { scalar: u32, width: u32, is_array: u32, is_variant: u32, components: u64, length: u64 }
#[repr(C)]
struct Lookup { key: Bytes, found: u32, constant: u32, is_public: u32 }
#[repr(C)]
struct Variant { found: u32, discriminant: u32 }
#[repr(C)]
struct Member { ty: Address, indices: Address, owner: Address, count: u64, ok: u32 }
#[repr(C)]
struct BinaryRule { ty: Address, kind: u32, scalar: u32, cast_left: u32, cast_right: u32, comparison: u32, operation: u32, ok: u32 }
#[repr(C)]
struct UnaryRule { operation: u32, ok: u32 }
#[repr(C)]
#[derive(Clone, Copy)]
struct Term { value: Address, original: Address, ty: Address, literal: u32, ok: u32 }
#[repr(C)]
struct Host {
    node: unsafe extern "C" fn(Address) -> Node,
    constant: unsafe extern "C" fn(Address) -> Constant,
    broadcast_bit: unsafe extern "C" fn(Address, u64) -> u64,
    type_info: unsafe extern "C" fn(Address) -> TypeInfo,
    copy_node: unsafe extern "C" fn(Address) -> Address,
    copy_type: unsafe extern "C" fn(Address) -> Address,
    drop_node: unsafe extern "C" fn(Address),
    drop_type: unsafe extern "C" fn(Address),
    scalar_type: unsafe extern "C" fn(u32, u64) -> Address,
    bits: unsafe extern "C" fn(u64) -> Address,
    push_bit: unsafe extern "C" fn(Address, u64),
    drop_bits: unsafe extern "C" fn(Address),
    make_constant: unsafe extern "C" fn(Address, Address, Address) -> Address,
    make_member: unsafe extern "C" fn(Address, Bytes) -> Address,
    make_unary: unsafe extern "C" fn(Bytes, Address) -> Address,
    make_binary: unsafe extern "C" fn(Bytes, Address, Address) -> Address,
    parameter: unsafe extern "C" fn(Address, Bytes) -> u32,
    lookup: unsafe extern "C" fn(Address, Bytes) -> Lookup,
    variant: unsafe extern "C" fn(Address, Bytes) -> Variant,
    member: unsafe extern "C" fn(Address, Address, Bytes) -> Member,
    drop_indices: unsafe extern "C" fn(Address),
    unary_type: unsafe extern "C" fn(Address, Bytes, Address) -> UnaryRule,
    binary_type: unsafe extern "C" fn(Address, Bytes, Address, u32, Address, u32) -> BinaryRule,
    same_type: unsafe extern "C" fn(Address, Address, Address) -> u32,
    fail: unsafe extern "C" fn(Address, u32, Bytes),
    take_bound: unsafe extern "C" fn(Address, u32) -> Address,
    put_bound: unsafe extern "C" fn(Address, u32, Address),
    term: unsafe extern "C" fn(Address, u32) -> Term,
    take_term: unsafe extern "C" fn(Address, u32) -> Term,
    put_term: unsafe extern "C" fn(Address, u32, Term),
    term_type: unsafe extern "C" fn(Address, u32) -> Address,
    typed: unsafe extern "C" fn(Address, u32) -> TypeResult,
    put_type: unsafe extern "C" fn(Address, u32, TypeResult),
    clear_type: unsafe extern "C" fn(Address, u32),
}
struct Context<'a> { source: &'a Source, span: Span, error: Option<Diagnostic> }
#[repr(C)]
struct BindingContext<'a> {
    common: Context<'a>, world: &'a World, definition: ConditionScope<'a>,
    nodes: [Option<Box<OutputCondition>>; 2],
}
// These are the original owned term/type locals. Native descriptors only borrow
// them; take/put move the same allocation at the actual B consumption point.
struct OwnedTerm(Term);
impl OwnedTerm {
    fn raw(self) -> Term {
        let value=self.0;
        std::mem::forget(self);
        value
    }
    fn condition(mut self) -> OutputCondition {
        let value=unsafe { take(self.0.value) };
        self.0.value=ptr::null_mut();
        value
    }
}
impl Drop for OwnedTerm {
    fn drop(&mut self) {
        if !self.0.value.is_null() { unsafe { drop_node(self.0.value) }; }
        if !self.0.ty.is_null() { unsafe { drop_type(self.0.ty) }; }
    }
}
pub(super) enum Layout<'a> {
    Borrowed(&'a Ty),
    Owned(Box<Ty>),
}
impl Layout<'_> {
    pub(super) fn ty(&self) -> &Ty {
        match self {
            Self::Borrowed(ty) => ty,
            Self::Owned(ty) => ty,
        }
    }
}
struct ConditionType<'a> { layout: Layout<'a>, literal: bool }
impl ConditionType<'_> {
    fn describe(&self) -> TypeResult {
        TypeResult { ty: address(self.layout.ty()), literal: u32::from(self.literal), ok: 1 }
    }
}
#[repr(C)]
struct QueryContext<'a> {
    common: Context<'a>,
    terms: [Option<OwnedTerm>; 2],
    types: [Option<ConditionType<'a>>; 2],
}
impl<'a> QueryContext<'a> {
    fn new(source: &'a Source, span: Span) -> Self {
        Self { common: Context { source, span, error: None }, terms: [None,None], types: [None,None] }
    }
}
fn own<T>(value: T) -> Address { Box::into_raw(Box::new(value)).cast() }
unsafe fn borrowed<'a, T>(value: Address) -> &'a T { unsafe { &*value.cast() } }
unsafe fn take<T>(value: Address) -> T { unsafe { *Box::from_raw(value.cast::<T>()) } }
unsafe fn context<'a>(value: Address) -> &'a mut Context<'a> { unsafe { &mut *value.cast() } }
unsafe fn binding_context<'a>(value: Address) -> &'a mut BindingContext<'a> {
    unsafe { &mut *value.cast() }
}
unsafe fn query_context<'a>(value: Address) -> &'a mut QueryContext<'a> {
    unsafe { &mut *value.cast() }
}
unsafe extern "C" fn take_bound(ctx: Address, index: u32) -> Address {
    Box::into_raw(unsafe { binding_context(ctx) }.nodes[index as usize].take().unwrap()).cast()
}
unsafe extern "C" fn put_bound(ctx: Address, index: u32, value: Address) {
    unsafe { binding_context(ctx) }.nodes[index as usize]=Some(unsafe { Box::from_raw(value.cast()) });
}
unsafe extern "C" fn term(ctx: Address, index: u32) -> Term {
    unsafe { query_context(ctx) }.terms[index as usize].as_ref().unwrap().0
}
unsafe extern "C" fn take_term(ctx: Address, index: u32) -> Term {
    unsafe { query_context(ctx) }.terms[index as usize].take().unwrap().raw()
}
unsafe extern "C" fn put_term(ctx: Address, index: u32, value: Term) {
    unsafe { query_context(ctx) }.terms[index as usize]=Some(OwnedTerm(value));
}
unsafe extern "C" fn term_type(ctx: Address, index: u32) -> Address {
    let ctx=unsafe { query_context(ctx) };
    let term=ctx.terms[index as usize].as_ref().unwrap();
    if !term.0.ty.is_null() { term.0.ty }
    else { address(ctx.types[index as usize].as_ref().unwrap().layout.ty()) }
}
unsafe extern "C" fn typed(ctx: Address, index: u32) -> TypeResult {
    unsafe { query_context(ctx) }.types[index as usize].as_ref().unwrap().describe()
}
unsafe extern "C" fn put_type(ctx: Address, index: u32, value: TypeResult) {
    unsafe { query_context(ctx) }.types[index as usize]=Some(ConditionType {
        layout: Layout::Owned(unsafe { Box::from_raw(value.ty.cast()) }), literal: value.literal!=0,
    });
}
unsafe extern "C" fn clear_type(ctx: Address, index: u32) {
    unsafe { query_context(ctx) }.types[index as usize]=None;
}
fn address<T>(value: &T) -> Address { ptr::from_ref(value).cast_mut().cast() }
const SCALARS: [Scalar; 11] = [Scalar::F32, Scalar::U32, Scalar::I32, Scalar::Bool,
    Scalar::U64, Scalar::I64, Scalar::F64, Scalar::U8, Scalar::I8, Scalar::U16, Scalar::I16];

unsafe extern "C" fn node(value: Address) -> Node {
    let mut result = Node { kind: 0, flag: 0, text: Bytes::of(""), left: ptr::null_mut(), right: ptr::null_mut() };
    match unsafe { borrowed::<OutputCondition>(value) } {
        OutputCondition::Name(text) => { result.kind = 0; result.text = Bytes::of(text); }
        OutputCondition::Number(text) => { result.kind = 1; result.text = Bytes::of(text); }
        OutputCondition::Bool(value) => { result.kind = 2; result.flag = u32::from(*value); }
        OutputCondition::StaticU32(value) => { result.kind = 3; result.flag = *value; }
        OutputCondition::Constant(value) => { result.kind = 4; result.left = address(value); }
        OutputCondition::Member(base, field) => { result.kind = 5; result.left = address(base.as_ref()); result.text = Bytes::of(field); }
        OutputCondition::Unary(op, value) => { result.kind = 6; result.left = address(value.as_ref()); result.text = Bytes::of(op); }
        OutputCondition::Binary(op, left, right) => { result.kind = 7; result.left = address(left.as_ref()); result.right = address(right.as_ref()); result.text = Bytes::of(op); }
    }
    result
}
unsafe extern "C" fn constant(value: Address) -> Constant {
    let value = unsafe { borrowed::<OutputConstant>(value) };
    Constant { ty: address(&value.ty), bits: value.bits.as_ptr().cast_mut().cast(), count: value.bits.len() as u64 }
}
unsafe extern "C" fn type_info(value: Address) -> TypeInfo {
    let ty = unsafe { borrowed::<Ty>(value) };
    let scalar = ty.components.first().map(|value| value.0);
    TypeInfo { scalar: scalar.map_or(u32::MAX, |scalar| scalar as u32), width: scalar.map_or(0, Scalar::bit_width),
        is_array: u32::from(ty.array.is_some()), is_variant: u32::from(ty.has_variants()),
        components: ty.components.len() as u64, length: ty.values.first().copied().unwrap_or(0) as u64 }
}
unsafe extern "C" fn broadcast_bit(value: Address, index: u64) -> u64 {
    let value = unsafe { borrowed::<OutputConstant>(value) };
    value.bits[index as usize % value.bits.len()]
}
unsafe extern "C" fn copy_node(value: Address) -> Address { own(unsafe { borrowed::<OutputCondition>(value) }.clone()) }
unsafe extern "C" fn copy_type(value: Address) -> Address { own(unsafe { borrowed::<Ty>(value) }.clone()) }
unsafe extern "C" fn drop_node(value: Address) { drop(unsafe { take::<OutputCondition>(value) }); }
unsafe extern "C" fn drop_type(value: Address) { drop(unsafe { take::<Ty>(value) }); }
unsafe extern "C" fn scalar_type(scalar: u32, count: u64) -> Address { own(Ty::vector(SCALARS[scalar as usize], count as usize)) }
unsafe extern "C" fn bits(count: u64) -> Address { own(Vec::<Bits>::with_capacity(count as usize)) }
unsafe extern "C" fn push_bit(value: Address, bits: u64) { unsafe { &mut *value.cast::<Vec<Bits>>() }.push(bits); }
unsafe extern "C" fn drop_bits(value: Address) { drop(unsafe { take::<Vec<Bits>>(value) }); }
// Consumes the original result containers. Origin only borrows the source
// constant until the newly owned result has its original GeneratedOrigin.
unsafe extern "C" fn make_constant(ty: Address, bits: Address, origin: Address) -> Address {
    let generated_origin = if origin.is_null() { None } else {
        let value = unsafe { borrowed::<OutputConstant>(origin) };
        value.generated_origin.clone()
    };
    own(OutputCondition::Constant(OutputConstant { ty: unsafe { take(ty) }, bits: unsafe { take(bits) }, generated_origin }))
}
unsafe extern "C" fn make_member(base: Address, field: Bytes) -> Address {
    own(OutputCondition::Member(unsafe { Box::from_raw(base.cast()) }, unsafe { field.text() }.into()))
}
unsafe extern "C" fn make_unary(op: Bytes, value: Address) -> Address {
    own(OutputCondition::Unary(unsafe { op.text() }.into(), unsafe { Box::from_raw(value.cast()) }))
}
unsafe extern "C" fn make_binary(op: Bytes, left: Address, right: Address) -> Address {
    own(OutputCondition::Binary(unsafe { op.text() }.into(), unsafe { Box::from_raw(left.cast()) }, unsafe { Box::from_raw(right.cast()) }))
}
unsafe extern "C" fn parameter(ctx: Address, name: Bytes) -> u32 {
    let definition = unsafe { &binding_context(ctx).definition };
    u32::from(definition.has_parameter(unsafe { name.text() }))
}
unsafe extern "C" fn lookup(ctx: Address, name: Bytes) -> Lookup {
    let ctx = unsafe { binding_context(ctx) };
    let (world, definition) = (ctx.world, &ctx.definition);
    let found = world.resolve(unsafe { name.text() }, definition.module, definition.imports, true).unique();
    if let Some((key, definition)) = found.as_ref().and_then(|key| world.functions.get_key_value(key)) {
        Lookup { key: Bytes::of(key), found: 1, constant: u32::from(definition.function.kind() == FunctionKind::Constant), is_public: u32::from(definition.public) }
    } else { Lookup { key: Bytes::of(""), found: 0, constant: 0, is_public: 0 } }
}
unsafe extern "C" fn variant(ty: Address, field: Bytes) -> Variant {
    let ty = unsafe { borrowed::<Ty>(ty) };
    match ty.variants.iter().find(|variant| variant.name == unsafe { field.text() }) {
        Some(variant) => Variant { found: 1, discriminant: variant.discriminant },
        None => Variant { found: 0, discriminant: 0 },
    }
}
unsafe extern "C" fn member(ctx: Address, ty: Address, field: Bytes) -> Member {
    let ctx = unsafe { context(ctx) };
    match member_type(unsafe { borrowed(ty) }, unsafe { field.text() }, ctx.source, ctx.span) {
        Ok((ty, indices)) => {
            let data = indices.as_ptr().cast_mut().cast(); let count = indices.len() as u64;
            Member { ty: own(ty), indices: data, owner: own(indices), count, ok: 1 }
        }
        Err(error) => { ctx.error = Some(error); Member { ty: ptr::null_mut(), indices: ptr::null_mut(), owner: ptr::null_mut(), count: 0, ok: 0 } }
    }
}
unsafe extern "C" fn drop_indices(value: Address) { drop(unsafe { take::<Vec<usize>>(value) }); }
unsafe extern "C" fn unary_type(ctx: Address, op: Bytes, ty: Address) -> UnaryRule {
    let ctx = unsafe { context(ctx) };
    match operators::unary(unsafe { op.text() }, unsafe { borrowed(ty) }, ctx.source, ctx.span) {
        Ok(operation) => UnaryRule { operation: match operation {
            None => 0, Some(UnaryOp::FloatNegate) => 1, Some(UnaryOp::SignedNegate) => 2,
            Some(UnaryOp::UnsignedNegate) => 3, Some(UnaryOp::LogicalNot) => 4,
            Some(UnaryOp::BitNot) => 5, Some(UnaryOp::Bitcast) => 0,
        }, ok: 1 },
        Err(error) => { ctx.error = Some(error); UnaryRule { operation: 0, ok: 0 } }
    }
}
fn operation(op: Option<BinaryOp>) -> u32 {
    use BinaryOp::*; use Comparison as C;
    match op {
        None => 0, Some(FAdd) => 1, Some(FSub) => 2, Some(FMul) => 3, Some(FDiv) => 4,
        Some(IAdd) => 5, Some(ISub) => 6, Some(IMul) => 7,
        Some(Compare(C::Equal)) => 8, Some(Compare(C::NotEqual)) => 9,
        Some(Compare(C::Less)) => 10, Some(Compare(C::Greater)) => 11,
        Some(Compare(C::LessEqual)) => 12, Some(Compare(C::GreaterEqual)) => 13,
        Some(And) => 14, Some(Or) => 15, Some(Xor) => 16, Some(ShiftLeft) => 17,
        Some(ShiftRightLogical) => 18, Some(ShiftRightArithmetic) => 19,
    }
}
unsafe extern "C" fn binary_type(ctx: Address, op: Bytes, a: Address, a_literal: u32, b: Address, b_literal: u32) -> BinaryRule {
    let ctx = unsafe { context(ctx) };
    match operators::binary(unsafe { op.text() }, unsafe { borrowed(a) }, a_literal != 0,
        unsafe { borrowed(b) }, b_literal != 0, ctx.source, ctx.span) {
        Ok((ty, kind)) => {
            let mut result = BinaryRule { ty: own(ty), kind: 0, scalar: 0, cast_left: 0, cast_right: 0, comparison: 0, operation: 0, ok: 1 };
            match kind {
                operators::Binary::Numeric { operands, comparison, operation: op } => {
                    result.scalar = operands.scalar as u32; result.cast_left = u32::from(operands.cast_left);
                    result.cast_right = u32::from(operands.cast_right); result.comparison = u32::from(comparison); result.operation = operation(op);
                }
                operators::Binary::Identity => result.kind = 1,
                operators::Binary::Handle => result.kind = 2,
                operators::Binary::Matrix(plan) => {
                    result.kind = plan.kind as u32;
                    result.cast_left = plan.cast_left;
                    result.cast_right = plan.cast_right;
                }
            }
            result
        }
        Err(error) => { ctx.error = Some(error); BinaryRule { ty: ptr::null_mut(), kind: 0, scalar: 0, cast_left: 0, cast_right: 0, comparison: 0, operation: 0, ok: 0 } }
    }
}
unsafe extern "C" fn same_type(ctx: Address, a: Address, b: Address) -> u32 {
    let ctx = unsafe { context(ctx) };
    match operators::same(unsafe { borrowed(a) }, unsafe { borrowed(b) }, ctx.source, ctx.span) {
        Ok(()) => 1, Err(error) => { ctx.error = Some(error); 0 }
    }
}
unsafe extern "C" fn fail(ctx: Address, kind: u32, text: Bytes) {
    let ctx = unsafe { context(ctx) }; let text = unsafe { text.text() };
    let (code, message) = match kind {
        1 => ("B225", format!("输出条件没有编译期常量 {text}")),
        2 => ("B225", "公开输出条件的模块常量必须在接口中可见".into()),
        3 => ("B225", "输出条件使用声明的变体名称".into()),
        4 => ("B152", "整数除数的每个分量都必须是非零常量或在当前作用域已证明非零的值".into()),
        _ => {
            let scalar = SCALARS[((kind - 100) % 16) as usize];
            match (kind - 100) / 16 {
                1 => ("B123", format!("非法 {} 常量 {text}", scalar.name())),
                2 => ("B121", format!("非法 {} 常量 {text}", scalar.name())),
                3 => ("B122", format!("浮点常量超出有限 {} 范围", scalar.name())),
                _ => ("B180", "负整数字面量超出其有符号类型范围".into()),
            }
        }
    };
    ctx.error = Some(Diagnostic { source: ctx.source.clone(), span: ctx.span, code, message });
}
fn host() -> Host {
    Host { node, constant, broadcast_bit, type_info, copy_node, copy_type, drop_node, drop_type, scalar_type,
        bits, push_bit, drop_bits, make_constant, make_member, make_unary, make_binary,
        parameter, lookup, variant, member, drop_indices, unary_type, binary_type, same_type, fail,
        take_bound, put_bound, term, take_term, put_term, term_type, typed, put_type, clear_type }
}
#[repr(C)]
struct BindingCursor { source: Address, request: Address, constant_name: Bytes, stage: u32, is_public: u32 }
#[repr(C)]
struct QueryCursor { source: Address, request: Address, stage: u32, slot: u32 }
#[repr(u32)]
enum BindingNeed { Done, Child, Constant }
#[repr(u32)]
enum IdentityNeed { Done, Child, Type }
#[repr(u32)]
enum TypeNeed { Done, Child, Path }
unsafe extern "C" {
    #[link_name = "bootstrap.contract_condition::input_names"]
    fn b_input_names(condition: Address, context: Address,
        inspect: unsafe extern "C" fn(Address) -> Node,
        emit: unsafe extern "C" fn(Address, Bytes));
    #[link_name = "bootstrap.source_bind::positional_index"]
    fn b_positional_index(bytes: *const u8, length: u64) -> u64;
    #[link_name="bootstrap.contract_condition::bind_start"]
    fn bind_start(value: Address, is_public: u32) -> BindingCursor;
    #[link_name="bootstrap.contract_condition::bind_step"]
    fn bind_step(state: *mut BindingCursor, ctx: Address, host: Host) -> BindingNeed;
    #[link_name="bootstrap.contract_condition::identity_start"]
    fn identity_start(value: Address) -> QueryCursor;
    #[link_name="bootstrap.contract_condition::identity_step"]
    fn identity_step(state: *mut QueryCursor, ctx: Address, host: Host) -> IdentityNeed;
    #[link_name="bootstrap.contract_condition::type_start"]
    fn type_start(value: Address) -> QueryCursor;
    #[link_name="bootstrap.contract_condition::type_step"]
    fn type_step(state: *mut QueryCursor, ctx: Address, host: Host) -> TypeNeed;
}
pub(super) fn add_input_names(condition: &OutputCondition, names: &mut BTreeSet<String>) {
    unsafe extern "C" fn emit(context: Address, name: Bytes) {
        let names=unsafe { &mut *context.cast::<BTreeSet<String>>() };
        names.insert(unsafe { name.text() }.to_owned());
    }
    unsafe { b_input_names(address(condition),ptr::from_mut(names).cast(),node,emit) };
}

#[repr(C)]
struct PathStart { name: Bytes, base: Address, length: Address, kind: u32 }

#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum PathField { Member, Length, Variant }

#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum PathMode { Declaration, Type, Value }

unsafe extern "C" {
    #[link_name = "bootstrap.contract_condition::path_start"]
    fn path_start(value: Address, inspect: unsafe extern "C" fn(Address) -> Node) -> PathStart;
    #[link_name = "bootstrap.contract_condition::path_fields"]
    fn path_fields(value: Address, stop: Address, mode: PathMode, context: Address,
        inspect: unsafe extern "C" fn(Address) -> Node, layout: unsafe extern "C" fn(Address) -> u32,
        field: unsafe extern "C" fn(Address, PathField, Bytes) -> u32) -> u32;
    #[link_name = "bootstrap.contract_condition::output_root"]
    fn b_output_root(value: Bytes, name: Bytes) -> u32;
}

pub(super) struct ConditionPath<'a> {
    expression: &'a OutputCondition,
    start: PathStart,
}

impl<'a> ConditionPath<'a> {
    pub(super) fn new(expression: &'a OutputCondition) -> Option<Self> {
        let start = unsafe { path_start(address(expression), node) };
        (start.kind != 0).then_some(Self { expression, start })
    }

    pub(super) fn name(&self) -> &'a str { unsafe { self.start.name.text() } }
    pub(super) fn returned(&self) -> bool { self.start.kind == 2 }
    pub(super) fn has_direct_length(&self) -> bool { !self.start.length.is_null() }

    pub(super) fn fields<S, L, F>(&self, mode: PathMode, from_length: bool, state: &mut S, layout: L, field: F) -> Result<()>
    where
        L: Fn(&S) -> Option<&Ty>,
        F: FnMut(&mut S, PathField, &'a str) -> Result<()>,
    {
        struct Visit<'s, S, L, F> { state: &'s mut S, layout: L, field: F, result: Result<()> }
        unsafe extern "C" fn inspect_layout<S, L: Fn(&S) -> Option<&Ty>, F>(context: Address) -> u32 {
            let visit = unsafe { &*context.cast::<Visit<'_, S, L, F>>() };
            (visit.layout)(visit.state).map_or(0, |ty| {
                u32::from(ty.array.is_some()) | (u32::from(ty.dataset.is_some()) << 1)
                    | (u32::from(ty.has_variants()) << 2)
            })
        }
        unsafe extern "C" fn apply<'a, S, L, F: FnMut(&mut S, PathField, &'a str) -> Result<()>>(
            context: Address, action: PathField, name: Bytes,
        ) -> u32 {
            let visit = unsafe { &mut *context.cast::<Visit<'_, S, L, F>>() };
            visit.result = (visit.field)(visit.state, action, unsafe { name.text() });
            u32::from(visit.result.is_ok())
        }
        let stop = if from_length { self.start.length } else { self.start.base };
        let mut visit = Visit { state, layout, field, result: Ok(()) };
        unsafe { path_fields(address(self.expression), stop, mode, ptr::from_mut(&mut visit).cast(),
            node, inspect_layout::<S, L, F>, apply::<S, L, F>) };
        visit.result
    }
}

pub(super) fn output_root(value: &str, name: &str) -> bool {
    unsafe { b_output_root(Bytes::of(value), Bytes::of(name)) != 0 }
}

async fn path(
    builder: &mut Builder<'_>,
    definition: Contract<'_>,
    value: &OutputCondition,
    inputs: &BTreeMap<String, Value>,
    returned: Option<&Value>,
    span: Span,
) -> Result<Value> {
    let Some(path) = ConditionPath::new(value) else {
        return builder.fail(span, "B225", "输出条件的字段选择来自输入或 returned 的声明布局");
    };
    let name = path.name();
    let length = path.has_direct_length().then(|| inputs.get(&format!("{name}.length"))).flatten();
    let value = if let Some(value) = length.or_else(|| if path.returned() { returned } else { inputs.get(name) }) {
        value.clone()
    } else {
        if path.returned() || definition.condition_scope().has_parameter(name) {
            return definition.source.fail(span, "B225", "输出条件只引用按值输入快照、资源长度和实际 returned");
        }
        let key = builder.world.resolve(name, &definition.module, &definition.imports, true).unique()
            .filter(|key| builder.world.functions[key].function.kind() == FunctionKind::Constant)
            .ok_or_else(|| Diagnostic { source: definition.source.clone(), span, code: "B225",
                message: format!("输出条件没有输入或编译期常量 {name}") })?;
        if definition.public && !builder.world.functions[&key].public {
            return definition.source.fail(span, "B225", "公开输出条件的模块常量必须在接口中可见");
        }
        let constant = unsafe { builder.world.call(constant::evaluate(builder.world, &key, &[])).await }?;
        let (ty, bits, origin) = constant.value.clone();
        builder.evaluated_constant(ty, bits, origin)
    };
    let mut current = Some(value);
    path.fields(PathMode::Value, length.is_some(), &mut current,
        |current| current.as_ref().map(|value| &value.ty), |current, action, field| {
            let value = current.take().unwrap();
            *current = Some(match action {
                PathField::Length => builder.value_component(&value, 1),
                PathField::Variant => {
                    let Some(discriminant) = value.ty.declared_variant(field) else {
                        return builder.fail(span, "B225", "输出条件使用声明的返回变体名称");
                    };
                    let tag = builder.value_component(&value, 0);
                    let expected = builder.constant(tag.ty.components[0].0, Bits::from(discriminant));
                    builder.binary("==", tag, expected, span, None)?
                }
                PathField::Member => builder.member_value(value, field, span)?,
            });
            Ok(())
        })?;
    Ok(current.unwrap())
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LowerFrame { value: Address, phase: u32 }

#[repr(u32)]
enum LowerOperation { Number, Boolean, U32, Constant, Negative, SaveLeft, Unary, Binary, Bound }

#[repr(u32)]
enum LowerNeed { End, Path, Logical }

#[repr(C)]
struct LowerRequest { need: LowerNeed, value: Address, operation: Bytes }

#[repr(C)]
struct LowerHost {
    inspect: unsafe extern "C" fn(Address) -> Node,
    frame: unsafe extern "C" fn(Address) -> LowerFrame,
    enter: unsafe extern "C" fn(Address, Address),
    phase: unsafe extern "C" fn(Address, u32),
    leave: unsafe extern "C" fn(Address) -> u32,
    emit: unsafe extern "C" fn(Address, LowerOperation, Node) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.contract_condition::lower_advance"]
    fn lower_advance(state: Address, value: u32, host: LowerHost) -> LowerRequest;
}

struct OperandFrame {
    frame: LowerFrame,
    left: Option<Value>,
}

struct Lowering<'a, 'w> {
    builder: &'a mut Builder<'w>,
    span: Span,
    frames: Vec<OperandFrame>,
    current: Option<Value>,
    error: Option<Diagnostic>,
}

impl Lowering<'_, '_> {
    fn advance(&mut self) -> LowerRequest {
        unsafe extern "C" fn frame(ctx: Address) -> LowerFrame {
            unsafe { &*ctx.cast::<Lowering<'_, '_>>() }.frames.last().unwrap().frame
        }
        unsafe extern "C" fn enter(ctx: Address, value: Address) {
            unsafe { &mut *ctx.cast::<Lowering<'_, '_>>() }.frames.push(OperandFrame {
                frame: LowerFrame { value, phase: 0 }, left: None,
            });
        }
        unsafe extern "C" fn phase(ctx: Address, phase: u32) {
            unsafe { &mut *ctx.cast::<Lowering<'_, '_>>() }.frames.last_mut().unwrap().frame.phase = phase;
        }
        unsafe extern "C" fn leave(ctx: Address) -> u32 {
            let state = unsafe { &mut *ctx.cast::<Lowering<'_, '_>>() };
            state.frames.pop();
            u32::from(!state.frames.is_empty())
        }
        unsafe extern "C" fn emit(ctx: Address, operation: LowerOperation, node: Node) -> u32 {
            let state = unsafe { &mut *ctx.cast::<Lowering<'_, '_>>() };
            match state.emit(operation, node) {
                Ok(()) => if state.current.is_some() { 2 } else { 1 },
                Err(err) => { state.error = Some(err); 0 }
            }
        }
        let value = if self.current.is_some() { 2 } else { 1 };
        unsafe { lower_advance(ptr::from_mut(self).cast(), value,
            LowerHost { inspect: node, frame, enter, phase, leave, emit }) }
    }

    fn emit(&mut self, operation: LowerOperation, node: Node) -> Result<()> {
        let builder = &mut self.builder;
        let span = self.span;
        let current = &mut self.current;
        *current = match operation {
            LowerOperation::Number => builder.number_expression(unsafe { node.text.text() }, span)?,
            LowerOperation::Boolean => Some(builder.constant(Scalar::Bool, Bits::from(node.flag != 0))),
            LowerOperation::U32 => Some(builder.constant(Scalar::U32, Bits::from(node.flag))),
            LowerOperation::Constant => {
                let value = unsafe { borrowed::<OutputConstant>(node.left) };
                Some(builder.evaluated_constant(value.ty.clone(), value.bits.clone(), value.generated_origin.clone()))
            }
            LowerOperation::Negative => Some(builder.negative_number(unsafe { node.text.text() }, span)?),
            LowerOperation::SaveLeft => {
                self.frames.last_mut().unwrap().left = current.take();
                None
            }
            LowerOperation::Unary => Some(builder.unary_value(unsafe { node.text.text() }, current.take().unwrap(), span)?),
            LowerOperation::Binary => {
                let left = self.frames.last_mut().unwrap().left.take().unwrap();
                Some(builder.binary(unsafe { node.text.text() }, left, current.take().unwrap(), span, None)?)
            }
            LowerOperation::Bound => {
                builder.bound_value(current.as_mut().unwrap());
                return Ok(());
            }
        };
        Ok(())
    }
}

pub(super) async fn lower(
    builder: &mut Builder<'_>, definition: Contract<'_>, condition: &OutputCondition,
    inputs: &BTreeMap<String, Value>, returned: Option<&Value>, span: Span,
) -> Result<Option<Value>> {
    let world = builder.world;
    let mut state = Lowering {
        builder, span, frames: vec![OperandFrame {
            frame: LowerFrame { value: address(condition), phase: 0 }, left: None,
        }],
        current: None, error: None,
    };
    loop {
        let request = state.advance();
        if let Some(error) = state.error.take() { return Err(error); }
        match request.need {
            LowerNeed::End => return Ok(state.current),
            LowerNeed::Path => {
                let condition = unsafe { borrowed::<OutputCondition>(request.value) };
                state.current = Some(path(state.builder, definition, condition, inputs, returned, span).await?);
            }
            LowerNeed::Logical => {
                let left = state.current.take().unwrap();
                state.builder.require_bool(&left, span)?;
                let right = unsafe { borrowed::<OutputCondition>(request.value) };
                let op = unsafe { request.operation.text() };
                state.current = unsafe { world.call(state.builder.short_circuit_value(op, left, span, async |builder| {
                    Ok(unsafe { world.call(lower(builder, definition, right, inputs, returned, span)).await }?
                        .map(|value| returns::Returned::Value(Box::new(value))))
                }, async |_, _| Ok(()), span)).await }?;
            }
        }
    }
}

pub(super) fn positional_index(name: &str) -> usize {
    let index = unsafe { b_positional_index(name.as_ptr(), name.len() as u64) };
    usize::try_from(index).unwrap_or(usize::MAX)
}

async fn bind_node(world: &World, definition: ConditionScope<'_>, value: &OutputCondition, span: Span) -> Result<Box<OutputCondition>> {
    let mut ctx=BindingContext {
        common: Context { source: definition.source, span, error: None }, world, definition,
        nodes: [None,None],
    };
    let mut cursor=unsafe { bind_start(address(value),u32::from(definition.public)) };
    loop {
        let need=unsafe { bind_step(&mut cursor,ptr::from_mut(&mut ctx).cast(),host()) };
        if let Some(error)=ctx.common.error.take() { return Err(error); }
        match need {
            BindingNeed::Done => return Ok(ctx.nodes[0].take().unwrap()),
            BindingNeed::Child => {
                let input=unsafe { borrowed(cursor.request) };
                ctx.nodes[0]=Some(unsafe { world.call(bind_node(world,definition,input,span)).await }?);
            }
            BindingNeed::Constant => {
                let key=unsafe { cursor.constant_name.text() };
                let constant=unsafe { world.call(constant::evaluate(world,key,&[])).await }?;
                let (ty,bits,generated_origin)=constant.value.clone();
                ctx.nodes[0]=Some(Box::new(OutputCondition::Constant(OutputConstant { ty,bits,generated_origin })));
            }
        }
    }
}
pub(super) async fn bind_constants(world: &World, definition: ConditionScope<'_>, value: &OutputCondition, span: Span) -> Result<OutputCondition> {
    Ok(*unsafe { world.call(bind_node(world,definition,value,span)).await }?)
}
async fn identity_term<'a>(
    world: &World, value: &OutputCondition,
    path: &impl std::ops::AsyncFn(&OutputCondition) -> Result<Cow<'a, Ty>>,
    source: &'a Source, span: Span,
) -> Result<OwnedTerm> {
    let mut ctx=QueryContext::new(source,span);
    let mut cursor=unsafe { identity_start(address(value)) };
    loop {
        let need=unsafe { identity_step(&mut cursor,ptr::from_mut(&mut ctx).cast(),host()) };
        if let Some(error)=ctx.common.error.take() { return Err(error); }
        match need {
            IdentityNeed::Done => return Ok(ctx.terms[0].take().unwrap()),
            IdentityNeed::Child => {
                let input=unsafe { borrowed(cursor.request) };
                ctx.terms[cursor.slot as usize]=Some(unsafe { world.call(identity_term(world,input,path,source,span)).await }?);
            }
            IdentityNeed::Type => {
                let input=unsafe { borrowed(cursor.request) };
                ctx.types[cursor.slot as usize]=Some(unsafe { world.call(type_value(world,input,path,source,span)).await }?);
            }
        }
    }
}
pub(super) async fn identity<'a>(
    world: &World, value: &OutputCondition,
    path: &impl std::ops::AsyncFn(&OutputCondition) -> Result<Cow<'a, Ty>>,
    source: &'a Source, span: Span,
) -> Result<OutputCondition> {
    Ok(unsafe { world.call(identity_term(world,value,path,source,span)).await }?.condition())
}
async fn type_value<'a>(
    world: &World, value: &OutputCondition,
    path: &impl std::ops::AsyncFn(&OutputCondition) -> Result<Cow<'a, Ty>>,
    source: &'a Source, span: Span,
) -> Result<ConditionType<'a>> {
    let mut ctx=QueryContext::new(source,span);
    let mut cursor=unsafe { type_start(address(value)) };
    loop {
        let need=unsafe { type_step(&mut cursor,ptr::from_mut(&mut ctx).cast(),host()) };
        if let Some(error)=ctx.common.error.take() { return Err(error); }
        match need {
            TypeNeed::Done => return Ok(ctx.types[0].take().unwrap()),
            TypeNeed::Child => {
                let input=unsafe { borrowed(cursor.request) };
                ctx.types[cursor.slot as usize]=Some(unsafe { world.call(type_value(world,input,path,source,span)).await }?);
            }
            TypeNeed::Path => {
                let input=unsafe { borrowed(cursor.request) };
                let ty=unsafe { world.call(path(input)).await }?;
                let layout = match ty {
                    Cow::Borrowed(ty) => Layout::Borrowed(ty),
                    Cow::Owned(ty) => Layout::Owned(Box::new(ty)),
                };
                ctx.types[cursor.slot as usize]=Some(ConditionType { layout, literal:false });
            }
        }
    }
}
pub(super) async fn condition_type<'a>(
    world: &World, value: &OutputCondition,
    path: &impl std::ops::AsyncFn(&OutputCondition) -> Result<Cow<'a, Ty>>,
    source: &'a Source, span: Span,
) -> Result<Layout<'a>> {
    Ok(unsafe { world.call(type_value(world,value,path,source,span)).await }?.layout)
}
