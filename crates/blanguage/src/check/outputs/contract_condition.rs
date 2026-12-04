//! B traverses the original conditions; World children finish outside native stepping.
//! B writes the constant bits and transfers completed sequences to the original nodes.
use super::*;
use crate::codec::types::{Condition, condition as node};
use std::{ffi::c_void, marker::PhantomData, mem::MaybeUninit, ptr};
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
#[derive(Default)]
struct TypeResult { ty: Address, literal: u32, ok: u32 }
#[repr(C)]
struct Constant { ty: Address, bits: Address, count: u64 }
#[repr(C)]
struct ConstantBits { data: Address, count: u64 }
impl ConstantBits {
    unsafe fn take(self) -> Box<[MaybeUninit<Bits>]> {
        unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(self.data.cast(), self.count as usize)) }
    }
}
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
#[derive(Clone, Copy, Default)]
struct Term { value: Address, original: Address, ty: Address, literal: u32, ok: u32 }
#[repr(C)]
struct Host {
    node: unsafe extern "C" fn(*const c_void) -> Condition,
    constant: unsafe extern "C" fn(Address) -> Constant,
    broadcast_bit: unsafe extern "C" fn(Address, u64) -> u64,
    type_info: unsafe extern "C" fn(Address) -> TypeInfo,
    copy_node: unsafe extern "C" fn(Address) -> Address,
    copy_type: unsafe extern "C" fn(Address) -> Address,
    drop_node: unsafe extern "C" fn(Address),
    drop_type: unsafe extern "C" fn(Address),
    scalar_type: unsafe extern "C" fn(u32, u64) -> Address,
    allocate_bits: unsafe extern "C" fn(u64) -> Address,
    drop_bits: unsafe extern "C" fn(ConstantBits),
    make_constant: unsafe extern "C" fn(Address, ConstantBits, Address) -> Address,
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
}
struct Context<'a> { source: &'a Source, span: Span, error: Option<Diagnostic> }
#[repr(C)]
struct BindingContext<'a> {
    common: Context<'a>, world: &'a World, definition: ConditionScope<'a>,
}
// These are the original owned term/type locals. Native descriptors only borrow
// them; take/put move the same allocation at the actual B consumption point.
struct OwnedTerm(Term);
impl OwnedTerm {
    fn into_raw(self) -> Term {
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
#[repr(C)]
#[derive(Default)]
struct BindingSlots {
    nodes: [Address; 2],
}

impl BindingSlots {
    fn receive(&mut self, node: Box<OutputCondition>) {
        unsafe { b_put_bound(self, 0, Box::into_raw(node).cast(), drop_node) };
    }

    fn finish(&mut self) -> Box<OutputCondition> {
        let value = unsafe { b_take_bound(self, 0) };
        unsafe { Box::from_raw(ptr::NonNull::new(value.cast()).unwrap().as_ptr()) }
    }
}

impl Drop for BindingSlots {
    fn drop(&mut self) {
        unsafe { b_drop_bound_slots(self, drop_node) };
    }
}

#[repr(C)]
struct SlotDrops {
    node: unsafe extern "C" fn(Address),
    ty: unsafe extern "C" fn(Address),
}

const SLOT_DROPS: SlotDrops = SlotDrops { node: drop_node, ty: drop_type };

#[repr(C)]
#[derive(Default)]
struct TypeSlot {
    value: TypeResult,
    owned: u32,
}

#[repr(C)]
#[derive(Default)]
struct QuerySlots<'a> {
    terms: [Term; 2],
    types: [TypeSlot; 2],
    borrowed: PhantomData<&'a Ty>,
}

impl<'a> QuerySlots<'a> {
    fn receive_term(&mut self, index: u32, term: OwnedTerm) {
        unsafe { b_put_term(self, index, term.into_raw(), SLOT_DROPS) };
    }

    fn finish_term(&mut self) -> OwnedTerm {
        let term = unsafe { b_take_term(self, 0) };
        assert!(!term.value.is_null(), "missing condition term");
        OwnedTerm(term)
    }

    fn receive_type(&mut self, index: u32, condition: ConditionType<'a>) {
        let (ty, owned) = match condition.layout {
            Layout::Borrowed(ty) => (address(ty), 0),
            Layout::Owned(ty) => (Box::into_raw(ty).cast(), 1),
        };
        let value = TypeResult { ty, literal: u32::from(condition.literal), ok: 1 };
        unsafe { b_put_type(self, index, TypeSlot { value, owned }, drop_type) };
    }

    fn finish_type(&mut self) -> ConditionType<'a> {
        let slot = unsafe { b_take_type(self, 0) };
        let ty = ptr::NonNull::new(slot.value.ty.cast::<Ty>()).unwrap();
        let layout = if slot.owned == 0 {
            Layout::Borrowed(unsafe { ty.as_ref() })
        } else {
            Layout::Owned(unsafe { Box::from_raw(ty.as_ptr()) })
        };
        ConditionType { layout, literal: slot.value.literal != 0 }
    }
}

impl Drop for QuerySlots<'_> {
    fn drop(&mut self) {
        unsafe { b_drop_query_slots(self, SLOT_DROPS) };
    }
}

fn own<T>(value: T) -> Address { Box::into_raw(Box::new(value)).cast() }
unsafe fn borrowed<'a, T>(value: Address) -> &'a T { unsafe { &*value.cast() } }
unsafe fn take<T>(value: Address) -> T { unsafe { *Box::from_raw(value.cast::<T>()) } }
unsafe fn context<'a>(value: Address) -> &'a mut Context<'a> { unsafe { &mut *value.cast() } }
unsafe fn binding_context<'a>(value: Address) -> &'a mut BindingContext<'a> {
    unsafe { &mut *value.cast() }
}
fn address<T>(value: &T) -> Address { ptr::from_ref(value).cast_mut().cast() }
const SCALARS: [Scalar; 11] = [Scalar::F32, Scalar::U32, Scalar::I32, Scalar::Bool,
    Scalar::U64, Scalar::I64, Scalar::F64, Scalar::U8, Scalar::I8, Scalar::U16, Scalar::I16];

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
unsafe extern "C" fn allocate_bits(count: u64) -> Address {
    Box::into_raw(Box::<[Bits]>::new_uninit_slice(count as usize)).cast()
}
unsafe extern "C" fn drop_bits(bits: ConstantBits) { drop(unsafe { bits.take() }); }
// Consumes the original result containers. Origin only borrows the source
// constant until the newly owned result has its original GeneratedOrigin.
unsafe extern "C" fn make_constant(ty: Address, bits: ConstantBits, origin: Address) -> Address {
    let generated_origin = if origin.is_null() { None } else {
        let value = unsafe { borrowed::<OutputConstant>(origin) };
        value.generated_origin.clone()
    };
    // B supplies a fully written sequence, or releases the uninitialized buffer.
    let bits = unsafe { bits.take().assume_init() }.into_vec();
    own(OutputCondition::Constant(OutputConstant { ty: unsafe { take(ty) }, bits, generated_origin }))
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
    find_condition_constant(ctx.world, ctx.definition, unsafe { name.text() })
}
fn find_condition_constant(world: &World, definition: ConditionScope<'_>, name: &str) -> Lookup {
    let found = world.resolve(name, definition.module, definition.imports, true).unique();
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
        allocate_bits, drop_bits, make_constant, make_member, make_unary, make_binary,
        parameter, lookup, variant, member, drop_indices, unary_type, binary_type, same_type, fail }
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
    #[link_name = "bootstrap.contract_condition::put_bound"]
    fn b_put_bound(slots: &mut BindingSlots, index: u32, value: Address, drop_node: unsafe extern "C" fn(Address));
    #[link_name = "bootstrap.contract_condition::take_bound"]
    fn b_take_bound(slots: &mut BindingSlots, index: u32) -> Address;
    #[link_name = "bootstrap.contract_condition::drop_bound_slots"]
    fn b_drop_bound_slots(slots: &mut BindingSlots, drop_node: unsafe extern "C" fn(Address));
    #[link_name = "bootstrap.contract_condition::put_term"]
    fn b_put_term(slots: &mut QuerySlots<'_>, index: u32, value: Term, drops: SlotDrops);
    #[link_name = "bootstrap.contract_condition::take_term"]
    fn b_take_term(slots: &mut QuerySlots<'_>, index: u32) -> Term;
    #[link_name = "bootstrap.contract_condition::put_type"]
    fn b_put_type(slots: &mut QuerySlots<'_>, index: u32, value: TypeSlot, drop_type: unsafe extern "C" fn(Address));
    #[link_name = "bootstrap.contract_condition::take_type"]
    fn b_take_type(slots: &mut QuerySlots<'_>, index: u32) -> TypeSlot;
    #[link_name = "bootstrap.contract_condition::drop_query_slots"]
    fn b_drop_query_slots(slots: &mut QuerySlots<'_>, drops: SlotDrops);
    #[link_name = "bootstrap.contract_condition::input_names"]
    fn b_input_names(condition: Address, context: Address,
        inspect: unsafe extern "C" fn(*const c_void) -> Condition,
        emit: unsafe extern "C" fn(Address, Bytes));
    #[link_name = "bootstrap.source_bind::positional_index"]
    fn b_positional_index(bytes: *const u8, length: u64) -> u64;
    #[link_name="bootstrap.contract_condition::bind_start"]
    fn bind_start(value: Address, is_public: u32) -> BindingCursor;
    #[link_name="bootstrap.contract_condition::bind_step"]
    fn bind_step(state: *mut BindingCursor, slots: &mut BindingSlots, ctx: Address, host: Host) -> BindingNeed;
    #[link_name="bootstrap.contract_condition::identity_start"]
    fn identity_start(value: Address) -> QueryCursor;
    #[link_name="bootstrap.contract_condition::identity_step"]
    fn identity_step(state: *mut QueryCursor, slots: &mut QuerySlots<'_>, ctx: Address, host: Host) -> IdentityNeed;
    #[link_name="bootstrap.contract_condition::type_start"]
    fn type_start(value: Address) -> QueryCursor;
    #[link_name="bootstrap.contract_condition::type_step"]
    fn type_step(state: *mut QueryCursor, slots: &mut QuerySlots<'_>, ctx: Address, host: Host) -> TypeNeed;
}
pub(super) fn add_input_names(condition: &OutputCondition, names: &mut BTreeSet<String>) {
    unsafe extern "C" fn emit(context: Address, name: Bytes) {
        let names=unsafe { &mut *context.cast::<BTreeSet<String>>() };
        names.insert(unsafe { name.text() }.to_owned());
    }
    unsafe { b_input_names(address(condition),ptr::from_mut(names).cast(),node,emit) };
}

#[repr(C)]
#[derive(Clone, Copy)]
struct PathStart { name: Bytes, base: Address, length: Address, kind: u32 }

#[repr(u32)]
#[derive(Clone, Copy)]
enum PathValueKind { Snapshot, CapturedLength, Constant, MissingInput, UnknownName, PrivateConstant }

#[repr(C)]
struct PathValueRoot { value: Address, key: Bytes, kind: PathValueKind }

#[repr(C)]
struct PathValueHost {
    input: unsafe extern "C" fn(Address, Bytes, u32) -> Address,
    parameter: unsafe extern "C" fn(Address, Bytes) -> u32,
    lookup: unsafe extern "C" fn(Address, Bytes) -> Lookup,
}

#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum PathField { Member, Length, Variant }

#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum PathMode { Declaration, Type, Value }

unsafe extern "C" {
    #[link_name = "bootstrap.contract_condition::path_start"]
    fn path_start(value: Address, inspect: unsafe extern "C" fn(*const c_void) -> Condition) -> PathStart;
    #[link_name = "bootstrap.contract_condition::path_value_root"]
    fn path_value_root(path: PathStart, returned: Address, public: u32, context: Address, host: PathValueHost) -> PathValueRoot;
    #[link_name = "bootstrap.contract_condition::path_fields"]
    fn path_fields(value: Address, stop: Address, mode: PathMode, context: Address,
        inspect: unsafe extern "C" fn(*const c_void) -> Condition, layout: unsafe extern "C" fn(Address) -> u32,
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

#[repr(C)]
struct GuardDeclaration { target: Bytes, present: u32 }

#[repr(C)]
struct GuardProjection {
    previous: *const usize,
    selected: *mut usize,
    count: usize,
    ok: u32,
}

#[repr(C)]
struct GuardSelection {
    next: unsafe extern "C" fn(Address) -> GuardDeclaration,
    whole: unsafe extern "C" fn(Address) -> *mut usize,
    member: unsafe extern "C" fn(Address, Bytes) -> GuardProjection,
    finish: unsafe extern "C" fn(Address),
}

unsafe extern "C" {
    #[link_name = "bootstrap.contract_condition::select_guard_clauses"]
    fn b_select_guard_clauses(root: Bytes, width: usize, context: Address, host: GuardSelection) -> u32;
}

pub(super) fn select_guard_clauses<I>(source: &Source, name: &str, root: &Ty, clauses: I) -> Result<Vec<GuardClause>>
where I: Iterator<Item = FunctionContract> {
    struct Selection<'a, I> {
        source: &'a Source,
        root: &'a Ty,
        clauses: I,
        current: Option<(String, OutputCondition, Span)>,
        layout: Option<Ty>,
        previous: Vec<usize>,
        selected: Vec<usize>,
        error: Option<Diagnostic>,
        output: Vec<GuardClause>,
    }

    unsafe extern "C" fn next<I: Iterator<Item = FunctionContract>>(context: Address) -> GuardDeclaration {
        let state = unsafe { &mut *context.cast::<Selection<'_, I>>() };
        state.layout = None;
        state.current = state.clauses.find_map(|clause| {
            match clause.predicate {
                ContractPredicate::Initialized { value, condition } => Some((value, condition, clause.span)),
                _ => None,
            }
        });
        match &state.current {
            Some((name, _, _)) => GuardDeclaration { target: Bytes::of(name), present: 1 },
            None => GuardDeclaration { target: Bytes::of(""), present: 0 },
        }
    }

    unsafe extern "C" fn whole<I>(context: Address) -> *mut usize {
        let state = unsafe { &mut *context.cast::<Selection<'_, I>>() };
        state.selected.resize(state.root.components.len(), 0);
        state.selected.as_mut_ptr()
    }

    unsafe extern "C" fn member<I>(context: Address, field: Bytes) -> GuardProjection {
        let state = unsafe { &mut *context.cast::<Selection<'_, I>>() };
        let layout = state.layout.as_ref().unwrap_or(state.root);
        let (_, _, span) = state.current.as_ref().unwrap();
        match member_type(layout, unsafe { field.text() }, state.source, *span) {
            Ok((layout, selected)) => {
                state.previous = std::mem::replace(&mut state.selected, selected);
                let previous = state.layout.replace(layout).map_or(ptr::null(), |_| state.previous.as_ptr());
                GuardProjection { previous, selected: state.selected.as_mut_ptr(), count: state.selected.len(), ok: 1 }
            }
            Err(error) => {
                state.error = Some(error);
                GuardProjection { previous: ptr::null(), selected: ptr::null_mut(), count: 0, ok: 0 }
            }
        }
    }

    unsafe extern "C" fn finish<I>(context: Address) {
        let state = unsafe { &mut *context.cast::<Selection<'_, I>>() };
        let (_, condition, span) = state.current.take().unwrap();
        state.output.push((std::mem::take(&mut state.selected), condition, span));
    }

    let host = GuardSelection { next: next::<I>, whole: whole::<I>, member: member::<I>, finish: finish::<I> };
    let mut state = Selection { source, root, clauses, current: None, layout: None, previous: Vec::new(),
        selected: Vec::new(), error: None, output: Vec::new() };
    unsafe { b_select_guard_clauses(Bytes::of(name), root.components.len(), ptr::from_mut(&mut state).cast(), host) };
    if let Some(error) = state.error { return Err(error); }
    Ok(state.output)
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
    struct Roots<'a> {
        world: &'a World,
        definition: ConditionScope<'a>,
        inputs: &'a BTreeMap<String, Value>,
    }
    unsafe extern "C" fn input(ctx: Address, name: Bytes, captured_length: u32) -> Address {
        let roots = unsafe { borrowed::<Roots<'_>>(ctx) };
        let name = unsafe { name.text() };
        let value = if captured_length != 0 {
            roots.inputs.get(&format!("{name}.length"))
        } else {
            roots.inputs.get(name)
        };
        value.map_or(ptr::null_mut(), address)
    }
    unsafe extern "C" fn parameter(ctx: Address, name: Bytes) -> u32 {
        let roots = unsafe { borrowed::<Roots<'_>>(ctx) };
        u32::from(roots.definition.has_parameter(unsafe { name.text() }))
    }
    unsafe extern "C" fn lookup(ctx: Address, name: Bytes) -> Lookup {
        let roots = unsafe { borrowed::<Roots<'_>>(ctx) };
        find_condition_constant(roots.world, roots.definition, unsafe { name.text() })
    }

    let roots = Roots { world: builder.world, definition: definition.condition_scope(), inputs };
    let root = unsafe { path_value_root(path.start, returned.map_or(ptr::null_mut(), address),
        u32::from(definition.public), address(&roots), PathValueHost { input, parameter, lookup }) };
    let value = match root.kind {
        PathValueKind::Snapshot | PathValueKind::CapturedLength => unsafe { borrowed::<Value>(root.value) }.clone(),
        PathValueKind::Constant => {
            let key = unsafe { root.key.text() };
            let constant = unsafe { builder.world.call(constant::evaluate(builder.world, key, &[])).await }?;
            let (ty, bits, origin) = constant.value.clone();
            builder.evaluated_constant(ty, bits, origin)
        }
        PathValueKind::MissingInput => {
            return definition.source.fail(span, "B225", "输出条件只引用按值输入快照、资源长度和实际 returned");
        }
        PathValueKind::UnknownName => {
            return definition.source.fail(span, "B225", format!("输出条件没有输入或编译期常量 {}", path.name()));
        }
        PathValueKind::PrivateConstant => {
            return definition.source.fail(span, "B225", "公开输出条件的模块常量必须在接口中可见");
        }
    };
    let mut current = Some(value);
    path.fields(PathMode::Value, matches!(root.kind, PathValueKind::CapturedLength), &mut current,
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

#[repr(C)]
#[derive(Default)]
struct LowerStack { frames: Address, count: u64, capacity: u64 }

#[repr(u32)]
enum LowerOperation { Number, Boolean, U32, Constant, Negative, SaveLeft, Unary, Binary, Bound }

#[repr(u32)]
enum LowerNeed { End, Path, Logical }

#[repr(C)]
struct LowerRequest { need: LowerNeed, value: Address, operation: Bytes }

#[repr(C)]
struct LowerHost {
    inspect: unsafe extern "C" fn(*const c_void) -> Condition,
    reserve: unsafe extern "C" fn(Address, u64) -> Address,
    drop_left: unsafe extern "C" fn(Address),
    emit: unsafe extern "C" fn(Address, Address, LowerOperation, Condition) -> u32,
    storage: Address,
    stride: u64,
}

unsafe extern "C" {
    #[link_name = "bootstrap.contract_condition::lower_advance"]
    fn lower_advance(stack: &mut LowerStack, context: Address, root: Address, value: u32, host: LowerHost) -> LowerRequest;
    #[link_name = "bootstrap.contract_condition::lower_drop"]
    fn lower_drop(stack: &mut LowerStack, stride: u64, drop_left: unsafe extern "C" fn(Address));
}

#[repr(C)]
struct OperandFrame {
    frame: LowerFrame,
    left: MaybeUninit<Value>,
}

// B owns the frame count and knows which saved operands are live. Rust
// allocates the backing slots with Value's alignment and drops live Values
// when B releases them.
#[derive(Default)]
struct LowerFrames {
    stack: LowerStack,
    storage: Vec<MaybeUninit<OperandFrame>>,
}

impl LowerFrames {
    const STRIDE: u64 = size_of::<OperandFrame>() as u64;

    unsafe extern "C" fn reserve(storage: Address, count: u64) -> Address {
        let slots = unsafe { &mut *storage.cast::<Vec<MaybeUninit<OperandFrame>>>() };
        slots.resize_with(count as usize, MaybeUninit::uninit);
        slots.as_mut_ptr().cast()
    }

    unsafe extern "C" fn drop_left(frame: Address) {
        unsafe { (*frame.cast::<OperandFrame>()).left.assume_init_drop() };
    }
}

impl Drop for LowerFrames {
    fn drop(&mut self) {
        unsafe { lower_drop(&mut self.stack, Self::STRIDE, Self::drop_left) };
    }
}

struct Lowering<'a, 'w> {
    builder: &'a mut Builder<'w>,
    span: Span,
    current: Option<Value>,
    error: Option<Diagnostic>,
}

impl Lowering<'_, '_> {
    fn advance(&mut self, frames: &mut LowerFrames, condition: &OutputCondition) -> LowerRequest {
        unsafe extern "C" fn emit(ctx: Address, frame: Address, operation: LowerOperation, node: Condition) -> u32 {
            let state = unsafe { &mut *ctx.cast::<Lowering<'_, '_>>() };
            let left = unsafe { &mut (*frame.cast::<OperandFrame>()).left };
            match state.emit(left, operation, node) {
                Ok(()) => if state.current.is_some() { 2 } else { 1 },
                Err(err) => { state.error = Some(err); 0 }
            }
        }
        let value = if self.current.is_some() { 2 } else { 1 };
        unsafe { lower_advance(&mut frames.stack, ptr::from_mut(self).cast(), address(condition), value,
            LowerHost { inspect: node, reserve: LowerFrames::reserve, drop_left: LowerFrames::drop_left,
                emit, storage: ptr::from_mut(&mut frames.storage).cast(), stride: LowerFrames::STRIDE }) }
    }

    fn emit(&mut self, left: &mut MaybeUninit<Value>, operation: LowerOperation, node: Condition) -> Result<()> {
        let builder = &mut self.builder;
        let span = self.span;
        let current = &mut self.current;
        *current = match operation {
            LowerOperation::Number => builder.number_expression(unsafe { node.name.as_str() }, span)?,
            LowerOperation::Boolean => Some(builder.constant(Scalar::Bool, Bits::from(node.literal != 0))),
            LowerOperation::U32 => Some(builder.constant(Scalar::U32, Bits::from(node.literal))),
            LowerOperation::Constant => {
                let value = unsafe { borrowed::<OutputConstant>(node.constant.cast_mut()) };
                Some(builder.evaluated_constant(value.ty.clone(), value.bits.clone(), value.generated_origin.clone()))
            }
            LowerOperation::Negative => Some(builder.negative_number(unsafe { node.name.as_str() }, span)?),
            LowerOperation::SaveLeft => {
                left.write(current.take().unwrap());
                None
            }
            LowerOperation::Unary => Some(builder.unary_value(unsafe { node.name.as_str() }, current.take().unwrap(), span)?),
            LowerOperation::Binary => {
                let left = unsafe { left.assume_init_read() };
                Some(builder.binary(unsafe { node.name.as_str() }, left, current.take().unwrap(), span, None)?)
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
    let mut state = Lowering { builder, span, current: None, error: None };
    let mut frames = LowerFrames::default();
    loop {
        let request = state.advance(&mut frames, condition);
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
    };
    let mut slots = BindingSlots::default();
    let mut cursor=unsafe { bind_start(address(value),u32::from(definition.public)) };
    loop {
        let need=unsafe { bind_step(&mut cursor,&mut slots,ptr::from_mut(&mut ctx).cast(),host()) };
        if let Some(error)=ctx.common.error.take() { return Err(error); }
        match need {
            BindingNeed::Done => return Ok(slots.finish()),
            BindingNeed::Child => {
                let input=unsafe { borrowed(cursor.request) };
                slots.receive(unsafe { world.call(bind_node(world,definition,input,span)).await }?);
            }
            BindingNeed::Constant => {
                let key=unsafe { cursor.constant_name.text() };
                let constant=unsafe { world.call(constant::evaluate(world,key,&[])).await }?;
                let (ty,bits,generated_origin)=constant.value.clone();
                slots.receive(Box::new(OutputCondition::Constant(OutputConstant { ty,bits,generated_origin })));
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
    let mut ctx = Context { source, span, error: None };
    let mut slots = QuerySlots::default();
    let mut cursor=unsafe { identity_start(address(value)) };
    loop {
        let need=unsafe { identity_step(&mut cursor,&mut slots,ptr::from_mut(&mut ctx).cast(),host()) };
        if let Some(error)=ctx.error.take() { return Err(error); }
        match need {
            IdentityNeed::Done => return Ok(slots.finish_term()),
            IdentityNeed::Child => {
                let input=unsafe { borrowed(cursor.request) };
                slots.receive_term(cursor.slot, unsafe { world.call(identity_term(world,input,path,source,span)).await }?);
            }
            IdentityNeed::Type => {
                let input=unsafe { borrowed(cursor.request) };
                slots.receive_type(cursor.slot, unsafe { world.call(type_value(world,input,path,source,span)).await }?);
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
    let mut ctx = Context { source, span, error: None };
    let mut slots = QuerySlots::default();
    let mut cursor=unsafe { type_start(address(value)) };
    loop {
        let need=unsafe { type_step(&mut cursor,&mut slots,ptr::from_mut(&mut ctx).cast(),host()) };
        if let Some(error)=ctx.error.take() { return Err(error); }
        match need {
            TypeNeed::Done => return Ok(slots.finish_type()),
            TypeNeed::Child => {
                let input=unsafe { borrowed(cursor.request) };
                slots.receive_type(cursor.slot, unsafe { world.call(type_value(world,input,path,source,span)).await }?);
            }
            TypeNeed::Path => {
                let input=unsafe { borrowed(cursor.request) };
                let ty=unsafe { world.call(path(input)).await }?;
                let layout = match ty {
                    Cow::Borrowed(ty) => Layout::Borrowed(ty),
                    Cow::Owned(ty) => Layout::Owned(Box::new(ty)),
                };
                slots.receive_type(cursor.slot, ConditionType { layout, literal:false });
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

#[repr(C)]
struct TaskSnapshotInput {
    key: Bytes,
    components: usize,
    literal: u32,
}

type SnapshotRoot = unsafe extern "C" fn(Address, Bytes);

#[repr(C)]
struct TaskSnapshotHost {
    roots: unsafe extern "C" fn(Address, usize, Address, SnapshotRoot),
    next: unsafe extern "C" fn(Address) -> TaskSnapshotInput,
    component: unsafe extern "C" fn(Address, usize, u32),
    finish: unsafe extern "C" fn(Address),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::capture_task_snapshots"]
    fn b_capture_task_snapshots(clauses: usize, context: Address, host: TaskSnapshotHost);
}

type TaskSnapshots = BTreeMap<String, (Ty, Vec<Option<bounds::Operand>>)>;

pub(super) fn capture_task_snapshots(clauses: &[(Vec<usize>, OutputCondition)],
    inputs: &BTreeMap<String, Value>) -> TaskSnapshots {
    struct Capture<'a> {
        clauses: &'a [(Vec<usize>, OutputCondition)],
        input: std::collections::btree_map::Iter<'a, String, Value>,
        current: Option<(&'a String, &'a Value)>,
        words: Vec<Option<bounds::Operand>>,
        values: TaskSnapshots,
    }

    unsafe extern "C" fn roots(context: Address, index: usize, output: Address, emit: SnapshotRoot) {
        let state = unsafe { &*context.cast::<Capture<'_>>() };
        let condition = &state.clauses[index].1;
        unsafe { b_input_names(address(condition), output, node, emit) };
    }

    unsafe extern "C" fn next(context: Address) -> TaskSnapshotInput {
        let state = unsafe { &mut *context.cast::<Capture<'_>>() };
        state.current = state.input.next();
        match state.current {
            Some((key, value)) => TaskSnapshotInput { key: Bytes::of(key),
                components: value.regs.len(), literal: u32::from(value.constant.is_some()) },
            None => TaskSnapshotInput { key: Bytes { data: ptr::null(), count: 0 }, components: 0, literal: 0 },
        }
    }

    unsafe extern "C" fn component(context: Address, index: usize, literal: u32) {
        let state = unsafe { &mut *context.cast::<Capture<'_>>() };
        let (_, value) = state.current.unwrap();
        let operand = if literal != 0 {
            bounds::Operand::Constant(value.ty.components[index].0, value.constant.as_ref().unwrap()[index])
        } else {
            bounds::Operand::Value(ValueIdentity::Register(value.regs[index]))
        };
        state.words.push(Some(operand));
    }

    unsafe extern "C" fn finish(context: Address) {
        let state = unsafe { &mut *context.cast::<Capture<'_>>() };
        let (key, value) = state.current.take().unwrap();
        state.values.insert(key.clone(), (value.ty.clone(), std::mem::take(&mut state.words)));
    }

    let mut state = Capture { clauses, input: inputs.iter(), current: None, words: Vec::new(), values: BTreeMap::new() };
    let host = TaskSnapshotHost { roots, next, component, finish };
    unsafe { b_capture_task_snapshots(clauses.len(), ptr::from_mut(&mut state).cast(), host) };
    state.values
}

#[repr(u32)]
enum TaskWordKind { Missing, Register, Constant }

#[repr(C)]
struct TaskWord {
    value: u64,
    kind: TaskWordKind,
    scalar: Scalar,
}

impl From<Option<bounds::Operand>> for TaskWord {
    fn from(operand: Option<bounds::Operand>) -> Self {
        match operand {
            Some(bounds::Operand::Constant(scalar, value)) => Self { value, scalar, kind: TaskWordKind::Constant },
            Some(bounds::Operand::Value(ValueIdentity::Register(reg))) =>
                Self { value: reg as u64, scalar: Scalar::U32, kind: TaskWordKind::Register },
            _ => Self { value: 0, scalar: Scalar::U32, kind: TaskWordKind::Missing },
        }
    }
}

#[repr(C)]
struct TaskWordSet { count: usize, present: u32 }

#[repr(C)]
struct TaskWordHost {
    word: unsafe extern "C" fn(Address, usize) -> TaskWord,
    constant: unsafe extern "C" fn(Address, Scalar, u64) -> Reg,
    append: unsafe extern "C" fn(Address, Reg),
}

#[repr(C)]
struct TaskConditionWords {
    words: TaskWordHost,
    next: unsafe extern "C" fn(Address) -> TaskWordSet,
    finish: unsafe extern "C" fn(Address),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::materialize_task_conditions"]
    fn b_materialize_task_conditions(context: Address, host: TaskConditionWords) -> u32;
    #[link_name = "bootstrap.task_parameters::materialize_task_result"]
    fn b_materialize_task_result(count: usize, available: usize, context: Address, host: TaskWordHost) -> u32;
}

struct TaskWordOutput<'a, 'b, T> {
    builder: &'a mut Builder<'b>,
    registers: Vec<Reg>,
    input: T,
}

impl<T> TaskWordOutput<'_, '_, T> {
    unsafe extern "C" fn constant(context: Address, scalar: Scalar, bits: u64) -> Reg {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.builder.constant(scalar, bits).regs[0]
    }

    unsafe extern "C" fn append(context: Address, register: Reg) {
        unsafe { &mut *context.cast::<Self>() }.registers.push(register);
    }

    fn host(word: unsafe extern "C" fn(Address, usize) -> TaskWord) -> TaskWordHost {
        TaskWordHost { word, constant: Self::constant, append: Self::append }
    }
}

pub(super) fn materialize_task_result(builder: &mut Builder<'_>, result: &Ty,
    sources: &[Option<ValueIdentity>], bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Option<Vec<Reg>> {
    struct ResultInput<'a> {
        ty: &'a Ty,
        sources: &'a [Option<ValueIdentity>],
        bindings: &'a BTreeMap<ValueIdentity, bounds::Proof>,
    }

    unsafe extern "C" fn word(context: Address, index: usize) -> TaskWord {
        let state = unsafe { &*context.cast::<TaskWordOutput<'_, '_, ResultInput<'_>>>() };
        let field = state.input.ty.components[index].0;
        state.input.sources[index].as_ref().and_then(|id| state.input.bindings.get(id)).and_then(|proof| {
            proof.known_identity(0).map(bounds::Operand::Value).or_else(||
                proof.known_value(&Ty::scalar(field)).map(|bits| bounds::Operand::Constant(field, bits[0])))
        }).into()
    }

    let mut output = TaskWordOutput { builder, registers: Vec::with_capacity(result.components.len()),
        input: ResultInput { ty: result, sources, bindings } };
    let host = TaskWordOutput::<ResultInput<'_>>::host(word);
    let complete = unsafe {
        b_materialize_task_result(result.components.len(), sources.len(), ptr::from_mut(&mut output).cast(), host)
    };
    (complete != 0).then_some(output.registers)
}

pub(super) fn materialize_task_conditions<F>(builder: &mut Builder<'_>, snapshots: &TaskSnapshots,
    map: F) -> Option<BTreeMap<String, Value>>
where F: Fn(bounds::Operand) -> Option<bounds::Operand> {
    struct Inputs<'a, F> {
        source: std::collections::btree_map::Iter<'a, String, (Ty, Vec<Option<bounds::Operand>>)>,
        current: Option<(&'a String, &'a (Ty, Vec<Option<bounds::Operand>>))>,
        mapped: BTreeMap<String, Value>,
        map: F,
    }

    unsafe extern "C" fn next<F>(context: Address) -> TaskWordSet {
        let state = unsafe { &mut *context.cast::<TaskWordOutput<'_, '_, Inputs<'_, F>>>() };
        state.input.current = state.input.source.next();
        match state.input.current {
            Some((_, (_, words))) => TaskWordSet { count: words.len(), present: 1 },
            None => TaskWordSet { count: 0, present: 0 },
        }
    }

    unsafe extern "C" fn word<F>(context: Address, index: usize) -> TaskWord
    where F: Fn(bounds::Operand) -> Option<bounds::Operand> {
        let state = unsafe { &*context.cast::<TaskWordOutput<'_, '_, Inputs<'_, F>>>() };
        let (_, (_, words)) = state.input.current.unwrap();
        words[index].and_then(&state.input.map).into()
    }

    unsafe extern "C" fn finish<F>(context: Address) {
        let state = unsafe { &mut *context.cast::<TaskWordOutput<'_, '_, Inputs<'_, F>>>() };
        let (name, (ty, _)) = state.input.current.take().unwrap();
        let regs = std::mem::take(&mut state.registers);
        state.input.mapped.insert(name.clone(), Value { ty: ty.clone(), regs, proof: bounds::Proof::default(),
            uniform: false, literal: false, constant: None });
    }

    let mut state = TaskWordOutput { builder, registers: Vec::new(),
        input: Inputs { source: snapshots.iter(), current: None, mapped: BTreeMap::new(), map } };
    let host = TaskConditionWords { words: TaskWordOutput::<Inputs<'_, F>>::host(word::<F>),
        next: next::<F>, finish: finish::<F> };
    let complete = unsafe { b_materialize_task_conditions(ptr::from_mut(&mut state).cast(), host) };
    (complete != 0).then_some(state.input.mapped)
}

#[repr(C)]
struct TaskBindingExtent {
    result: *const Reg,
    count: usize,
    output_words: usize,
    model_words: usize,
}

#[repr(C)]
struct TaskModelRegisters {
    model: Reg,
    actual: Reg,
    has_symbolic: u32,
}

#[repr(C)]
struct TaskBindingHost {
    result: unsafe extern "C" fn(Address, Reg, usize),
    model: unsafe extern "C" fn(Address, usize) -> TaskModelRegisters,
    physical: unsafe extern "C" fn(Address, Reg, Reg),
    symbolic: unsafe extern "C" fn(Address, Reg),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::bind_task_written_model"]
    fn bind_task_written_model(extent: TaskBindingExtent, context: Address, host: TaskBindingHost);
}

pub(super) fn written_task_bindings(arguments: &BTreeMap<ValueIdentity, bounds::Proof>,
    result_registers: &[Reg], result: Option<&Value>, output: &Returned, model: &Returned)
    -> BTreeMap<ValueIdentity, bounds::Proof> {
    struct WriteBindings<'a> {
        result: Option<(bounds::Proof, usize)>,
        output: &'a Returned,
        model: &'a Returned,
        alias: Option<ValueIdentity>,
        bindings: BTreeMap<ValueIdentity, bounds::Proof>,
    }

    unsafe extern "C" fn result_word(context: Address, register: Reg, index: usize) {
        let state = unsafe { &mut *context.cast::<WriteBindings<'_>>() };
        let (proof, width) = state.result.as_ref().unwrap();
        state.bindings.insert(ValueIdentity::Register(register), proof.project(&[index], *width));
    }

    unsafe extern "C" fn model_word(context: Address, index: usize) -> TaskModelRegisters {
        let state = unsafe { &mut *context.cast::<WriteBindings<'_>>() };
        let register = state.model.register(index);
        let identity = match state.model {
            Returned::Value(value) => value.component_identity(index),
            Returned::OwnedValue(value) => value.value.component_identity(index),
            Returned::Dataset(data) if index == 0 => data.root.component_identity(0),
            Returned::Dataset(data) => data.length.component_identity(0),
            Returned::Unit => unreachable!("unit task writeback has no register"),
        };
        state.alias = (identity != ValueIdentity::Register(register)).then_some(identity);
        TaskModelRegisters { model: register, actual: state.output.register(index),
            has_symbolic: u32::from(state.alias.is_some()) }
    }

    unsafe extern "C" fn physical(context: Address, model: Reg, actual: Reg) {
        let state = unsafe { &mut *context.cast::<WriteBindings<'_>>() };
        state.bindings.insert(ValueIdentity::Register(model),
            bounds::Proof::default().with_identity(ValueIdentity::Register(actual)));
    }

    unsafe extern "C" fn symbolic(context: Address, actual: Reg) {
        let state = unsafe { &mut *context.cast::<WriteBindings<'_>>() };
        let identity = state.alias.take().unwrap();
        state.bindings.entry(identity)
            .or_insert_with(|| bounds::Proof::default().with_identity(ValueIdentity::Register(actual)));
    }

    let result = result.filter(|_| !result_registers.is_empty())
        .map(|value| (bounds::Proof::capture(value), value.regs.len()));
    let extent = TaskBindingExtent { result: result_registers.as_ptr(),
        count: if result.is_some() { result_registers.len() } else { 0 },
        output_words: output.register_count(), model_words: model.register_count() };
    let mut state = WriteBindings { result, output, model, alias: None, bindings: arguments.clone() };
    let host = TaskBindingHost { result: result_word, model: model_word, physical, symbolic };
    unsafe { bind_task_written_model(extent, ptr::from_mut(&mut state).cast(), host) };
    state.bindings
}
