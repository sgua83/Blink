//! Borrow the original typed IR fields for the shared B dataflow queries.
//! The model selects roles and order; these views neither enumerate query
//! results nor own, copy, retain, or rewrite the IR containers.
use super::*;
use crate::ir::layout::ScalarCode;
use std::{ffi::c_void, mem::{size_of, MaybeUninit}, ptr, slice};

#[derive(Clone, Copy)]
#[repr(u32)]
enum Kind {
    Instruction, Call, Target, Argument, DatasetBorrow, Reference, Storage,
    Indexed, Stride, Texture, AtomicOp, Alias, Effect, Division, Divisor, Words3,
    Component, Stage, Register, Operation, Buffer, Uniform, ValueCode, CustomReduction, Scalar, Tile, Registers,
    FirstComponentScalar, PageBuffer, PageType, PageVariant, PageField, Comparison, BinaryOperation,
    TilePublication, TileCollective, Type, CollectiveOperator, Scan, SegmentedReduction, Compaction, Sorting, SortKey, TextureBinding, TileAt, ScalarAt,
    LengthBuffer, LengthRelation, RuntimeOperation,
}
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct Node { data: *const c_void, kind: Kind }
impl Node {
    pub(crate) fn instruction(value: &Inst) -> Self { Self::of(value, Kind::Instruction) }
    pub(crate) fn value_code(value: &ValueCode) -> Self { Self::of(value, Kind::ValueCode) }
    pub(crate) fn indexed(value: &IndexedSource) -> Self { Self::of(value, Kind::Indexed) }
    fn of<T>(value: &T, kind: Kind) -> Self { Self { data: ptr::from_ref(value).cast(), kind } }
    #[cfg(feature = "compiler")]
    pub(crate) fn argument(value: &CallArgument) -> Self { Self::of(value, Kind::Argument) }
    pub(crate) fn call(value: &Call) -> Self { Self::of(value, Kind::Call) }
    pub(crate) fn ty(value: &Ty) -> Self { Self::of(value, Kind::Type) }
    pub(crate) fn runtime_operation(value: &Operation<ReductionLayout>) -> Self {
        Self::of(value, Kind::RuntimeOperation)
    }
    pub(crate) fn operation(value: &Operation) -> Self { Self::of(value, Kind::Operation) }
    pub(crate) fn scan(value: &Scan) -> Self { Self::of(value, Kind::Scan) }
    pub(crate) fn segmented(value: &SegmentedReduction) -> Self { Self::of(value, Kind::SegmentedReduction) }
    pub(crate) fn compaction(value: &Compaction) -> Self { Self::of(value, Kind::Compaction) }
    pub(crate) fn sorting(value: &Sorting) -> Self { Self::of(value, Kind::Sorting) }
    pub(crate) const EMPTY: Self = Self { data: ptr::null(), kind: Kind::Instruction };
}
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct Span { data: *const c_void, pub(crate) count: usize, stride: usize }
impl Span {
    pub(crate) const EMPTY: Self = Self { data: ptr::null(), count: 0, stride: 0 };
    pub(crate) fn slice<T>(values: &[T]) -> Self { Self { data: values.as_ptr().cast(), count: values.len(), stride: size_of::<T>() } }
    pub(crate) fn mutable<T>(values: &mut [T]) -> Self {
        Self { data: values.as_mut_ptr().cast(), count: values.len(), stride: size_of::<T>() }
    }
    pub(crate) fn field<T, U>(values: &[T], field: fn(&T) -> &U) -> Self {
        let offset = values.first().map_or(0, |value| {
            ptr::from_ref(field(value)).addr() - ptr::from_ref(value).addr()
        });
        Self {
            data: values.as_ptr().cast::<u8>().wrapping_add(offset).cast(),
            count: values.len(), stride: size_of::<T>(),
        }
    }
    // The caller must pass a span borrowed from a slice of T.
    pub(crate) unsafe fn as_slice<'a, T>(self) -> &'a [T] {
        unsafe { std::slice::from_raw_parts(self.data.cast(), self.count) }
    }
    fn pairs(values: &[(u32, Reg)]) -> Self {
        Self {
            data: values.first().map_or(ptr::null(), |value| ptr::from_ref(&value.1).cast()),
            count: values.len(), stride: size_of::<(u32, Reg)>(),
        }
    }
}
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct View {
    tag: u32, pub(crate) a: usize, pub(crate) b: usize, c: usize, d: usize,
    pub(crate) first: Span, pub(crate) second: Span, left: Node, right: Node,
}
impl View {
    // The selected instruction role fixes T and the lifetime of the original loan.
    pub(crate) unsafe fn left_as<'a, T>(self) -> &'a T {
        unsafe { &*self.left.data.cast() }
    }
    fn tag(tag: u32) -> Self {
        Self { tag, a: 0, b: 0, c: 0, d: 0, first: Span::EMPTY, second: Span::EMPTY,
            left: Node::EMPTY, right: Node::EMPTY }
    }
}
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct Host { inspect: unsafe extern "C" fn(Node) -> View }
pub(crate) const HOST: Host = Host { inspect };

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.task_lower::inspect_entry"]
    fn inspect_b_entry(node: Node) -> View;
}

#[cfg(feature = "compiler")]
pub(crate) const ENTRY_HOST: Host = Host { inspect: inspect_b_entry };
#[repr(C)]
struct LengthQuery {
    buffers: Span,
    relations: Span,
    left: usize,
    right: usize,
}

#[repr(C)]
struct LengthScratch {
    context: *mut c_void,
    allocate: unsafe extern "C" fn(*mut c_void, usize) -> *mut u64,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::same_length"]
    fn b_same_length(query: LengthQuery, source: Host, scratch: LengthScratch) -> u32;
}

pub(crate) fn same_length(buffers: &[Buffer], relations: &[(usize, usize)], left: usize, right: usize) -> bool {
    unsafe extern "C" fn allocate(context: *mut c_void, words: usize) -> *mut u64 {
        let storage = unsafe { &mut *context.cast::<Vec<MaybeUninit<u64>>>() };
        storage.resize_with(words, MaybeUninit::uninit);
        storage.as_mut_ptr().cast()
    }
    let mut storage = Vec::<MaybeUninit<u64>>::new();
    let query = LengthQuery { buffers: Span::slice(buffers), relations: Span::slice(relations), left, right };
    let scratch = LengthScratch { context: ptr::from_mut(&mut storage).cast(), allocate };
    unsafe { b_same_length(query, HOST, scratch) != 0 }
}

#[cfg(feature = "compiler")]
#[derive(Clone, Copy)]
#[repr(u32)]
pub(crate) enum ResultRole { Value, Quotient, Remainder }
#[cfg(feature = "compiler")]
impl ResultRole {
    pub(crate) fn reuse(self) -> ReuseResult {
        match self {
            Self::Value => ReuseResult::Value,
            Self::Quotient => ReuseResult::Quotient,
            Self::Remainder => ReuseResult::Remainder,
        }
    }
    pub(crate) fn division(self) -> Option<IntegerDivisionOp> {
        match self {
            Self::Value => None,
            Self::Quotient => Some(IntegerDivisionOp::Quotient),
            Self::Remainder => Some(IntegerDivisionOp::Remainder),
        }
    }
}
#[cfg(feature = "compiler")]
pub(crate) type ResultOriginVisitor =
    unsafe extern "C" fn(*mut c_void, Reg, usize, usize, ResultRole) -> u32;
#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.ir_dataflow::result_origins"]
    fn b_result_origins(source: Node, host: Host, context: *mut c_void, visit: ResultOriginVisitor);
}

#[cfg(feature = "compiler")]
pub(crate) fn result_origins<F: FnMut(Reg, ResultRole)>(value: &Inst, mut visit: F) {
    unsafe extern "C" fn emit<F: FnMut(Reg, ResultRole)>(
        context: *mut c_void, reg: Reg, _: usize, _: usize, role: ResultRole,
    ) -> u32 {
        unsafe { (&mut *context.cast::<F>())(reg, role); }
        0
    }
    unsafe { b_result_origins(Node::of(value, Kind::Instruction), HOST,
        ptr::from_mut(&mut visit).cast(), emit::<F>); }
}

// Each Node points at the original concrete Rust field with the matching
// Kind. The caller borrows that owner throughout the synchronous query or
// lazy iterator. B receives only these views; it does not retain the owner.
unsafe extern "C" fn inspect(node: Node) -> View {
    match node.kind {
        Kind::Instruction => instruction(unsafe { &*node.data.cast::<Inst>() }),
        Kind::TilePublication => tile_publication(unsafe { &*node.data.cast() }),
        Kind::TileCollective => tile_collective(unsafe { &*node.data.cast() }),
        Kind::Call => {
            let call = unsafe { &*node.data.cast::<Call>() };
            let mut view = View::tag(0);
            view.first = Span::slice(&call.arguments); view.second = Span::slice(&call.memory);
            view.left = Node::of(&call.target, Kind::Target);
            view.right = call.result.as_ref().map_or(Node::EMPTY, Node::ty);
            if let Some(error) = call.error { view.a = error; view.b = 1; }
            view
        }
        Kind::Target => match unsafe { &*node.data.cast::<CallTarget>() } {
            CallTarget::External(name) => {
                let mut view = View::tag(0);
                view.first = Span::slice(name.library.as_bytes());
                view.second = Span::slice(name.symbol.as_bytes());
                view
            }
            CallTarget::Defined(name) => {
                let mut view = View::tag(1);
                view.first = Span::slice(name.as_bytes());
                view
            },
            CallTarget::Indirect(reg) => { let mut view = View::tag(2); view.a = *reg; view }
        },
        Kind::Argument => match unsafe { &*node.data.cast::<CallArgument>() } {
            CallArgument::Value { ty, values, dataset_borrow, .. } => {
                let mut view = View::tag(0); view.first = Span::slice(values);
                view.left = dataset_borrow.as_deref().map_or(Node::EMPTY, |value| Node::of(value, Kind::DatasetBorrow));
                view.right = Node::ty(ty);
                view
            }
            CallArgument::Reference { address, access, ty, .. } => {
                let mut view = View::tag(1); view.a = *access as usize;
                view.first = Span::slice(std::slice::from_ref(ty));
                view.second = Span::slice(&ty.components);
                view.left = Node::of(address, Kind::Reference); view
            }
        },
        Kind::Type => {
            let ty = unsafe { &*node.data.cast::<Ty>() };
            let mut view = View::tag(0);
            view.a = ty.size as usize;
            view.b = ty.align as usize;
            view.first = Span::slice(ty.name.as_bytes());
            view.second = Span::slice(&ty.components);
            view
        }
        Kind::DatasetBorrow => {
            let value = unsafe { &*node.data.cast::<DatasetBorrow>() };
            let mut view = View::tag(0); view.first = Span::slice(&value.frame);
            view.second = Span::slice(std::slice::from_ref(&value.handle)); view
        }
        Kind::Reference => {
            let value = unsafe { &*node.data.cast::<CallReference>() };
            let mut view = View::tag(0); view.a = value.word as usize; view.first = Span::slice(value.offset.as_slice());
            view.left = Node::of(&value.storage, Kind::Storage); view
        }
        Kind::Storage => match unsafe { &*node.data.cast::<CallStorage>() } {
            CallStorage::Local { base, len } => { let mut view = View::tag(0); view.a = *base; view.b = *len; view }
            CallStorage::Indexed(source) => { let mut view = View::tag(1); view.left = Node::of(source, Kind::Indexed); view }
        },
        Kind::Indexed => match unsafe { &*node.data.cast::<IndexedSource>() } {
            IndexedSource::Data { binding, index } => { let mut view = View::tag(0); view.a = *binding; view.b = *index; view }
            IndexedSource::View { address, index, stride } => {
                let mut view = View::tag(1); view.first = Span::slice(address); view.a = *index;
                view.left = Node::of(stride, Kind::Stride); view
            }
            IndexedSource::Pointer { address, index, stride, aliases } => {
                let mut view = View::tag(2); view.first = Span::slice(address); view.a = *index;
                view.b = *stride as usize; view.second = Span::slice(aliases); view
            }
            IndexedSource::Tile { tile, index } => { let mut view = View::tag(3); view.a = *tile; view.b = *index; view }
        },
        Kind::Stride => match unsafe { &*node.data.cast::<ElementStride>() } {
            ElementStride::Constant(bytes) => { let mut view = View::tag(0); view.a = *bytes as usize; view },
            ElementStride::Value(values) => { let mut view = View::tag(1); view.first = Span::slice(values); view }
        },
        Kind::Texture => {
            let value = unsafe { &*node.data.cast::<TextureSource>() };
            let mut view = View::tag(0); view.a = value.binding; view.first = Span::slice(value.parameter.as_slice());
            view.second = Span::slice(value.element.as_slice()); view
        }
        Kind::AtomicOp => {
            let value = unsafe { &*node.data.cast::<AtomicOp>() };
            let (tag, a, b) = match value {
                AtomicOp::Load => (0, 0, 0), AtomicOp::Store(a) => (1, *a, 0),
                AtomicOp::Add(a) => (2, *a, 0), AtomicOp::Sub(a) => (3, *a, 0),
                AtomicOp::Exchange(a) => (4, *a, 0),
                AtomicOp::CompareExchange { expected, desired, .. } => (5, *expected, *desired),
                AtomicOp::Min(a) => (6, *a, 0), AtomicOp::Max(a) => (7, *a, 0),
                AtomicOp::And(a) => (8, *a, 0), AtomicOp::Or(a) => (9, *a, 0), AtomicOp::Xor(a) => (10, *a, 0),
            };
            let mut view = View::tag(tag); view.a = a; view.b = b;
            if let AtomicOp::CompareExchange { failure, .. } = value { view.c = *failure as usize; }
            view
        }
        Kind::Alias => match unsafe { &*node.data.cast::<MemoryAlias>() } {
            MemoryAlias::Local { base, len } => { let mut view = View::tag(0); view.a = *base; view.b = *len; view }
            MemoryAlias::Data(binding) => { let mut view = View::tag(1); view.a = *binding; view }
        },
        Kind::Effect => {
            let value = unsafe { &*node.data.cast::<MemoryAccess>() };
            let mut view = View::tag(0); view.a = value.access as usize;
            view.left = Node::of(&value.alias, Kind::Alias); view
        }
        Kind::Division => {
            let (tag, a, b) = match unsafe { &*node.data.cast::<IntegerDivisionResult>() } {
                IntegerDivisionResult::Quotient(a) => (0, *a, 0),
                IntegerDivisionResult::Remainder(a) => (1, *a, 0),
                IntegerDivisionResult::Both { quotient, remainder } => (2, *quotient, *remainder),
            };
            let mut view = View::tag(tag); view.a = a; view.b = b; view
        }
        Kind::Divisor => match unsafe { &*node.data.cast::<IntegerDivisor>() } {
            IntegerDivisor::Constant(value) => { let mut view = View::tag(0); view.a = value.get() as usize; view },
            IntegerDivisor::Value(a) => { let mut view = View::tag(1); view.a = *a; view }
        },
        Kind::Words3 => {
            let values = unsafe { &*node.data.cast::<[Reg; 3]>() };
            let mut view = View::tag(0); view.first = Span::slice(values); view
        }
        Kind::Register => {
            let mut view = View::tag(0);
            view.a = unsafe { *node.data.cast::<Reg>() };
            view
        }
        Kind::Component => {
            let (scalar, byte) = unsafe { &*node.data.cast::<(Scalar, u32)>() };
            let mut view = View::tag(0); view.a = *byte as usize; view.b = scalar.size() as usize;
            view.c = crate::ir::layout::ScalarCode::from(*scalar) as usize; view
        }
        Kind::Stage => {
            let stage = unsafe { &*node.data.cast::<Stage>() };
            let mut view = View::tag(0); view.first = Span::slice(&stage.code);
            view.a = usize::from(stage.prefix.is_some()); view.b = usize::from(stage.selection.is_some());
            view.left = Node::of(&stage.operation, Kind::Operation);
            view.second = Span::slice(&stage.registers); view.c = ptr::from_ref(&stage.locals).addr(); view
        }
        Kind::Operation => operation_view(unsafe { &*node.data.cast::<Operation>() }, custom_range),
        Kind::RuntimeOperation => operation_view(
            unsafe { &*node.data.cast::<Operation<ReductionLayout>>() },
            |tag, value, _| range_bindings(tag, value.fields.source, value.fields.target),
        ),
        Kind::CollectiveOperator => View::tag(unsafe { *node.data.cast::<CollectiveOperator>() } as u32),
        Kind::Scan => scan_range(unsafe { &*node.data.cast::<Scan>() }),
        Kind::SegmentedReduction => segmented_range(unsafe { &*node.data.cast::<SegmentedReduction>() }),
        Kind::Compaction => compaction_range(unsafe { &*node.data.cast::<Compaction>() }),
        Kind::Sorting => sort_range(unsafe { &*node.data.cast::<Sorting>() }),
        Kind::SortKey => {
            let &(word, scalar, order) = unsafe { &*node.data.cast::<(u32, Scalar, SortOrder)>() };
            let mut view = View::tag(ScalarCode::from(scalar) as u32);
            view.a = word as usize;
            view.b = scalar.bit_width() as usize;
            view.c = usize::from(scalar.is_signed());
            view.d = usize::from(order == SortOrder::Descending);
            view
        }
        Kind::TextureBinding => {
            let texture = unsafe { &*node.data.cast::<TextureBinding>() };
            let mut view = View::tag(u32::from(texture.count.is_some()));
            view.a = texture.count.unwrap_or(0) as usize;
            view
        }
        Kind::Buffer => {
            let value = unsafe { &*node.data.cast::<Buffer>() };
            let mut view = View::tag(0); view.first = Span::slice(&value.ty.components);
            view.a = value.stride as usize;
            view.b = value.ty.align as usize;
            view
        }
        Kind::PageBuffer => {
            let buffer = unsafe { &*node.data.cast::<Buffer>() };
            let mut view = View::tag(0);
            view.a = buffer.stride as usize;
            view.left = Node::of(&buffer.ty, Kind::PageType);
            view
        }
        Kind::PageType => {
            let ty = unsafe { &*node.data.cast::<Ty>() };
            let mut view = View::tag(0);
            view.first = Span::slice(&ty.variants);
            view.second = Span::slice(&ty.fields);
            if let Some(element) = &ty.view {
                view.tag = 1;
                view.a = element.size as usize;
            } else if let Some(element) = &ty.array {
                view.tag = 2;
                view.b = ty.values[0] as usize;
                view.left = Node::of(element.as_ref(), Kind::PageType);
            }
            view
        }
        Kind::PageVariant => {
            let variant = unsafe { &*node.data.cast::<Variant>() };
            let mut view = View::tag(0);
            view.left = Node::of(variant.ty.as_ref(), Kind::PageType);
            view
        }
        Kind::BinaryOperation => View::tag(binary_code(unsafe { *node.data.cast::<BinaryOp>() })),
        Kind::Comparison => View::tag(unsafe { *node.data.cast::<Comparison>() } as u32),
        Kind::PageField => {
            let field = unsafe { &*node.data.cast::<(String, u32, Box<Ty>)>() };
            let mut view = View::tag(0);
            view.left = Node::of(field.2.as_ref(), Kind::PageType);
            view
        }
        Kind::Uniform => {
            let value = unsafe { &*node.data.cast::<Uniform>() };
            let mut view = View::tag(0);
            view.a = value.offset as usize;
            view.first = Span::slice(&value.ty.components);
            view.second = Span::slice(&value.ranges);
            view
        }
        Kind::ValueCode => {
            let value = unsafe { &*node.data.cast::<ValueCode>() };
            let mut view = View::tag(0); view.first = Span::slice(&value.code);
            view.second = Span::slice(&value.registers);
            view.c = ptr::from_ref(&value.locals).addr();
            view.left = Node::of(&value.inputs, Kind::Registers); view.right = Node::of(&value.outputs, Kind::Registers); view
        }
        Kind::CustomReduction => {
            let value = unsafe { &*node.data.cast::<CustomReduction>() };
            let mut view = View::tag(0); view.left = Node::of(&value.identity, Kind::ValueCode);
            view.right = Node::of(&value.combine, Kind::ValueCode); view.first = Span::slice(value.project.as_slice());
            view.a = value.ty.components.len(); view.b = value.ty.size as usize; view
        }
        Kind::Registers => {
            let values = unsafe { &*node.data.cast::<Vec<Reg>>() };
            let mut view = View::tag(0); view.first = Span::slice(values); view
        }
        Kind::Scalar => View::tag(crate::ir::layout::ScalarCode::from(unsafe { *node.data.cast::<Scalar>() }) as u32),
        Kind::FirstComponentScalar => {
            let ty = unsafe { &*node.data.cast::<Ty>() };
            let scalar = ty.components[0].0;
            let mut view = View::tag(ScalarCode::from(scalar) as u32);
            view.a = ty.size as usize;
            view.b = scalar.bit_width() as usize;
            view.c = usize::from(scalar.is_signed());
            view
        }
        Kind::Tile => tile_view(unsafe { &*node.data.cast::<Tile>() }),
        Kind::ScalarAt => {
            let selected = unsafe { &*node.data.cast::<SpanIndex>() };
            let scalars = unsafe { selected.values.as_slice::<Scalar>() };
            View::tag(ScalarCode::from(scalars[selected.index]) as u32)
        }
        Kind::LengthBuffer => {
            let selected = unsafe { &*node.data.cast::<SpanIndex>() };
            let buffers = unsafe { selected.values.as_slice::<Buffer>() };
            let buffer = &buffers[selected.index];
            let mut view = View::tag(u32::from(buffer.count.is_some()));
            view.a = buffer.count.unwrap_or(0) as usize;
            view.left = Node::ty(&buffer.ty);
            view
        }
        Kind::LengthRelation => {
            let (left, right) = unsafe { *node.data.cast::<(usize, usize)>() };
            range_bindings(0, left, right)
        }
        Kind::TileAt => {
            let selected = unsafe { &*node.data.cast::<SpanIndex>() };
            let tiles = unsafe { selected.values.as_slice::<Tile>() };
            tile_view(&tiles[selected.index])
        }
    }
}

fn operation_view<R>(operation: &Operation<R>, custom: fn(u32, &R, &[u32]) -> View) -> View {
    match operation {
        Operation::Map => View::tag(0),
        Operation::Reduce(v) => numeric_range(1, &v.fields, &v.ty, &v.operator, &[]),
        Operation::CustomReduce(v) => custom(2, v, &[]),
        Operation::CustomScan(v) => custom(3, &v.values, v.head_word.as_slice()),
        Operation::CustomSegmentedReduce(v) => {
            let mut view = custom(4, &v.values, slice::from_ref(&v.head_word));
            view.c = v.count.binding;
            view.d = v.count.word as usize;
            view
        }
        Operation::SegmentedReduce(v) => segmented_range(v),
        Operation::ScanExclusive(v) => scan_range(v),
        Operation::Compact(v) => compaction_range(v),
        Operation::StableSort(v) => sort_range(v),
    }
}

fn range_bindings(tag: u32, source: usize, target: usize) -> View {
    let mut view = View::tag(tag);
    view.a = source;
    view.b = target;
    view
}

fn numeric_range(tag: u32, fields: &Reduction, ty: &Ty, operator: &CollectiveOperator, head: &[u32]) -> View {
    let mut view = range_bindings(tag, fields.source, fields.target);
    view.c = fields.source_word as usize;
    view.d = fields.target_word as usize;
    view.first = Span::slice(&ty.components);
    view.second = Span::slice(head);
    view.left = Node::of(ty, Kind::FirstComponentScalar);
    view.right = Node::of(operator, Kind::CollectiveOperator);
    view
}

fn scan_range(value: &Scan) -> View {
    numeric_range(6, &value.values, &value.ty, &value.operator, value.head_word.as_slice())
}

fn segmented_range(value: &SegmentedReduction) -> View {
    let values = &value.values;
    numeric_range(5, &values.fields, &values.ty, &values.operator, slice::from_ref(&value.head_word))
}

fn custom_range(tag: u32, value: &CustomReduction, head: &[u32]) -> View {
    let mut view = range_bindings(tag, value.fields.source, value.fields.target);
    view.left = Node::of(value, Kind::CustomReduction);
    view.second = Span::slice(head);
    view
}

fn compaction_range(value: &Compaction) -> View {
    let mut view = range_bindings(7, value.source, value.target);
    view.c = value.flags;
    view.d = value.flag_word as usize;
    view.first = Span::slice(slice::from_ref(&value.count));
    view.second = Span::slice(slice::from_ref(&value.count_word));
    view
}

fn sort_range(value: &Sorting) -> View {
    let mut view = range_bindings(8, value.source, value.target);
    view.second = Span::slice(&value.keys);
    view
}

fn binary_code(op: BinaryOp) -> u32 {
    match op {
        BinaryOp::FAdd => 0, BinaryOp::FSub => 1, BinaryOp::FMul => 2, BinaryOp::FDiv => 3,
        BinaryOp::IAdd => 4, BinaryOp::ISub => 5, BinaryOp::IMul => 6,
        BinaryOp::Compare(cmp) => 7 + cmp as u32,
        BinaryOp::And => 13, BinaryOp::Or => 14, BinaryOp::Xor => 15,
        BinaryOp::ShiftLeft => 16, BinaryOp::ShiftRightLogical => 17, BinaryOp::ShiftRightArithmetic => 18,
    }
}

#[repr(C)]
struct SpanIndex { values: Span, index: usize }

fn tile_view(tile: &Tile) -> View {
    let mut view = match tile.source {
        TileSource::Input { binding, word } => {
            let mut view = View::tag(0); view.a = binding; view.b = word as usize; view
        }
        TileSource::Published => View::tag(1),
    };
    view.first = Span::slice(&tile.ty.components);
    view.c = tile.ty.size as usize;
    view
}

fn tile_publication(value: &Publication) -> View {
    let mut view = View::tag(13);
    view.a = value.tile;
    view.first = Span::pairs(&value.values);
    view.second = Span::field(&value.values, |field| &field.0);
    view.left = Node::of(value, Kind::TilePublication);
    view
}
fn tile_collective(value: &TileCollective) -> View {
    let mut view = View::tag(14);
    view.a = value.tile;
    view.b = value.op.operator() as usize;
    view.c = usize::from(value.op.exclusive());
    view.first = Span::pairs(&value.results);
    view.second = Span::field(&value.results, |field| &field.0);
    view.left = Node::of(value, Kind::TileCollective);
    view
}
fn instruction(value: &Inst) -> View {
    // Numeric tags follow the declaration order in the paired B model. Each
    // arm below only projects the named original fields into that handoff.
    let mut view = View::tag(0);
    match &value.kind {
        InstKind::TextureBindingAddress { dst, texture } => {
            view.tag = 0; view.a = *dst; view.left = Node::of(texture, Kind::Texture);
        }
        InstKind::TextureSample { result, texture, coordinate, lod } => {
            view.tag = 1; view.first = Span::slice(result); view.second = Span::slice(coordinate);
            view.a = *lod; view.left = Node::of(texture, Kind::Texture);
        }
        InstKind::TextureSize { result, texture, level } => {
            view.tag = 2; view.first = Span::slice(result); view.a = *level; view.left = Node::of(texture, Kind::Texture);
        }
        InstKind::TextureLevels { dst, texture } => { view.tag = 3; view.a = *dst; view.left = Node::of(texture, Kind::Texture); }
        InstKind::TextureAddress { dst, texture } => { view.tag = 4; view.a = *dst; view.left = Node::of(texture, Kind::Texture); }
        InstKind::TextureFormat { dst, texture } => { view.tag = 5; view.a = *dst; view.left = Node::of(texture, Kind::Texture); }
        InstKind::TextureRead { dst, texture, coordinate, level, width } => {
            view.tag = 6; view.a = *dst; view.b = *level; view.c = *width as usize; view.first = Span::slice(coordinate); view.left = Node::of(texture, Kind::Texture);
        }
        InstKind::TextureFetch { result, texture, coordinate, level } => {
            view.tag = 7; view.first = Span::slice(result); view.second = Span::slice(coordinate);
            view.a = *level; view.left = Node::of(texture, Kind::Texture);
        }
        InstKind::TextureStore { texture, coordinate, value } => {
            view.tag = 49;
            view.left = Node::of(texture, Kind::Texture);
            view.first = Span::slice(coordinate);
            view.second = Span::slice(value);
        }
        InstKind::LoadIndexed { dst, source, offset, word } => {
            view.tag = 8; view.a = *dst; view.b = *offset; view.c = *word as usize; view.left = Node::of(source, Kind::Indexed);
        }
        InstKind::StoreIndexed { source, offset, value, word } => {
            view.tag = 9; view.a = *offset; view.b = *value; view.c = *word as usize; view.left = Node::of(source, Kind::Indexed);
        }
        InstKind::Atomic(value) => {
            view.tag = 10; view.a = value.word as usize; view.b = value.scalar.size() as usize;
            view.c = usize::from(value.scalar.is_signed()); view.d = value.order as usize;
            view.first = Span::slice(value.result.as_slice()); view.second = Span::slice(value.offset.as_slice());
            view.left = Node::of(&value.target, Kind::Indexed); view.right = Node::of(&value.op, Kind::AtomicOp);
        }
        InstKind::Append(value) => {
            view.tag = 11; view.a = value.accepted; view.b = value.count.binding; view.c = value.target;
            view.d = value.count.word as usize;
            view.first = Span::pairs(&value.values);
            view.second = Span {
                data: value.values.first().map_or(ptr::null(), |value| ptr::from_ref(&value.0).cast()),
                count: value.values.len(), stride: size_of::<(u32, Reg)>(),
            };
        }
        InstKind::TileBarrier => view.tag = 12,
        InstKind::TilePublish(value) => return tile_publication(value),
        InstKind::TileCollective(value) => return tile_collective(value),
        InstKind::TileLength(dst) => { view.tag = 15; view.a = *dst; }
        InstKind::TileLane(dst) => { view.tag = 16; view.a = *dst; }
        InstKind::TileLoad { dst, tile, index, word } => { view.tag = 17; view.a = *dst; view.b = *tile; view.c = *index; view.d = *word as usize; }
        InstKind::Subgroup { dst, value, argument, op } => {
            view.tag = 18; view.a = *dst; view.c = *op as usize; view.first = Span::slice(value.as_slice()); view.second = Span::slice(argument.as_slice());
        }
        InstKind::Print { dst, value } => { view.tag = 19; view.a = *dst; view.b = *value; }
        InstKind::Call(call) => {
            view.tag = 20; view.first = Span::slice(&call.values); view.second = Span::slice(call.error.as_slice()); view.left = Node::of(call, Kind::Call);
            #[cfg(feature="compiler")]
            {view.a = usize::from(matches!(&call.failure, Some(crate::check::FailureContinuation::Scope(_))));}
        }
        InstKind::ViewLoad { dst, address, index, stride, word } => {
            view.tag = 21; view.a = *dst; view.b = *index; view.c = *word as usize; view.first = Span::slice(address); view.left = Node::of(stride, Kind::Stride);
        }
        InstKind::RayQuery { scene, origin, direction, minimum, maximum, cull_back_faces, result } => {
            view.tag = 22; view.first = Span::slice(match result { RayResult::Any(reg) => std::slice::from_ref(reg), RayResult::Closest(regs) => regs });
            view.second = Span::slice(origin); view.left = Node::of(direction, Kind::Words3); view.a = *minimum; view.b = *maximum;
            view.c = *scene;
            view.right = cull_back_faces.as_ref().map_or(Node::EMPTY, |register| Node::of(register, Kind::Register));
        }
        InstKind::Constant(dst, scalar, bits) => { view.tag = 23; view.a = *dst; view.b = *bits as usize; view.c = *scalar as usize; }
        InstKind::FunctionAddress(dst, target) => { view.tag = 24; view.a = *dst; view.left = Node::of(target, Kind::Target); }
        InstKind::PositionAddress { dst, address } => { view.tag = 25; view.a = *dst; view.left = Node::of(address, Kind::Reference); }
        InstKind::BufferStride(dst, binding) => { view.tag = 26; view.a = *dst; view.b = *binding; }
        InstKind::Index(dst) => { view.tag = 27; view.a = *dst; }
        InstKind::Uniform(dst, word) => { view.tag = 28; view.a = *dst; view.b = *word as usize; }
        InstKind::LoadLocal(dst, slot) => { view.tag = 29; view.a = *dst; view.b = *slot; }
        InstKind::StoreLocal(slot, value) => { view.tag = 30; view.a = *slot; view.b = *value; }
        InstKind::LoadLocalIndexed { dst, base, len, index, word } => { view.tag = 31; view.a = *dst; view.b = *base; view.c = *len; view.d = *index; view.first = Span::slice(std::slice::from_ref(word)); }
        InstKind::StoreLocalIndexed { base, len, index, value, word } => { view.tag = 32; view.a = *base; view.b = *len; view.c = *index; view.d = *value; view.first = Span::slice(std::slice::from_ref(word)); }
        InstKind::Load { dst, binding, index, word } => { view.tag = 33; view.a = *dst; view.b = *binding; view.c = *index; view.d = *word as usize; }
        InstKind::Store { binding, index, word, value } => { view.tag = 34; view.a = *binding; view.b = *index; view.c = *word as usize; view.d = *value; }
        InstKind::Unary { dst, op, a } => { view.tag = 35; view.a = *dst; view.b = *a; view.c = *op as usize; }
        InstKind::Binary { dst, op, a, b } => {
            view.tag = 36; view.a = *dst; view.b = *a; view.c = *b;
            view.d = usize::from(value.float_preserve);
            view.right = Node::of(op, Kind::BinaryOperation);
            if let BinaryOp::Compare(comparison) = op {
                view.left = Node::of(comparison, Kind::Comparison);
            }
        }
        InstKind::IntegerDivide { result, src, divisor } => {
            view.tag = 37; view.a = *src; view.left = Node::of(divisor, Kind::Divisor); view.right = Node::of(result, Kind::Division);
        }
        InstKind::Cast { dst, src } => { view.tag = 38; view.a = *dst; view.b = *src; }
        InstKind::Math { dst, args, op } => {
            view.tag = 39; view.a = *dst; view.b = *op as usize;
            view.d = usize::from(value.float_preserve);
            view.first = Span::slice(args);
        }
        InstKind::Select { dst, condition, a, b } => { view.tag = 40; view.a = *dst; view.b = *condition; view.c = *a; view.d = *b; }
        InstKind::If { condition, yes, no } => { view.tag = 41; view.a = *condition; view.first = Span::slice(yes); view.second = Span::slice(no); }
        InstKind::Loop { test, condition, body } => { view.tag = 42; view.a = *test; view.first = Span::slice(condition); view.second = Span::slice(body); }
        InstKind::Break => view.tag = 43,
        InstKind::Continue => view.tag = 44,
        InstKind::Scope(body) => { view.tag = 45; view.first = Span::slice(body); }
        InstKind::Exit => view.tag = 46,
        InstKind::Raise(error) => { view.tag = 47; view.a = *error; }
        #[cfg(feature = "compiler")]
        InstKind::Cleanup { body, failure, .. } => { view.tag = 48; view.first = Span::slice(body); view.a = usize::from(failure.is_some()); }
    }
    view
}

unsafe extern "C" {
    #[link_name = "codec.ir_dataflow::texture_binding_elements"]
    fn b_texture_binding_elements(texture: Node, host: Host) -> u32;

    #[link_name = "codec.ir_dataflow::texture_slot_count"]
    fn b_texture_slot_count(textures: Span, prefix: usize, host: Host) -> usize;

    #[link_name = "codec.ir_dataflow::texture_indexing"]
    fn b_texture_indexing(textures: Span, host: Host) -> u32;
}

pub(super) fn texture_elements(texture: &TextureBinding) -> u32 {
    unsafe { b_texture_binding_elements(Node::of(texture, Kind::TextureBinding), HOST) }
}

pub(super) fn texture_slots(textures: &[TextureBinding]) -> usize {
    unsafe { b_texture_slot_count(Span::slice(textures), textures.len(), HOST) }
}

pub(super) fn texture_indexing(textures: &[TextureBinding]) -> bool {
    unsafe { b_texture_indexing(Span::slice(textures), HOST) != 0 }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::subgroup_uses"]
    fn b_stage_subgroup_uses(stage: Node, append_only: u32, host: Host) -> u32;

    #[link_name = "codec.type_layout::program_subgroup_uses"]
    fn b_program_subgroup_uses(stages: Span, append_only: u32, host: Host) -> u32;

    #[link_name = "codec.type_layout::float_preserve"]
    fn b_float_preserve(stage: Node, requested: u32, host: Host) -> u32;
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::device_slots"]
    fn b_device_slots(stages: Span, buffers: usize, host: Host) -> ExecutionBuffers;

    #[link_name = "codec.type_layout::program_sorting"]
    fn b_program_sorting(stages: Span, host: Host) -> u32;
}

pub(super) fn device_slots(stages: &[Stage], buffers: usize) -> ExecutionBuffers {
    unsafe { b_device_slots(Span::slice(stages), buffers, HOST) }
}

pub(super) fn program_sorting(stages: &[Stage]) -> bool {
    unsafe { b_program_sorting(Span::slice(stages), HOST) != 0 }
}

pub(super) fn stage_subgroup_uses(stage: &Stage, append_only: bool) -> u32 {
    unsafe { b_stage_subgroup_uses(Node::of(stage, Kind::Stage), u32::from(append_only), HOST) }
}

pub(super) fn program_subgroup_uses(stages: &[Stage], append_only: bool) -> u32 {
    unsafe { b_program_subgroup_uses(Span::slice(stages), u32::from(append_only), HOST) }
}

pub(super) fn float_preserve(stage: &Stage, scalar: Scalar) -> bool {
    let requested = 1 << (crate::ir::layout::ScalarCode::from(scalar) as u32);
    unsafe { b_float_preserve(Node::of(stage, Kind::Stage), requested, HOST) != 0 }
}

#[cfg(feature = "compiler")]
mod compiler {
    use super::*;
    use std::mem::MaybeUninit;
    use tile::TileGroup;
    pub(crate) use tile::StorageLayout;

    #[cfg(feature="compiler")]
    unsafe extern "C" {
        #[link_name="bootstrap.ir_dataflow::parallel_frame_used"]fn b_parallel_frame_used(code:Span,frame:Span,host:Host)->u32;
        #[link_name="bootstrap.ir_dataflow::parallel_scope_required"]fn b_parallel_scope_required(code:Span,host:Host)->u32;
    }
    #[cfg(feature="compiler")]
    pub(crate) fn parallel_frame_used(code:&[Inst],frame:&[Reg])->bool {
        unsafe{b_parallel_frame_used(Span::slice(code),Span::slice(frame),HOST)!=0}
    }
    #[cfg(feature="compiler")]
    pub(crate) fn parallel_scope_required(code:&[Inst])->bool {
        unsafe{b_parallel_scope_required(Span::slice(code),HOST)!=0}
    }

    const PRESERVE_F32: u32 = 1 << (crate::ir::layout::ScalarCode::F32 as u32);
    const PRESERVE_F64: u32 = 1 << (crate::ir::layout::ScalarCode::F64 as u32);
    const PRESERVE_FLOATS: u32 = PRESERVE_F32 | PRESERVE_F64;

    fn float_modes(bits: u32) -> (bool, bool) {
        (bits & PRESERVE_F32 != 0, bits & PRESERVE_F64 != 0)
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct TilePlacedWord {
        pub(crate) key: TileKey,
        // A slot index until the CPU frame consumes these rows and writes byte offsets.
        pub(crate) position: usize,
        pub(crate) part: u32,
        pub(crate) unit: ScalarCode,
    }
    pub(crate) type TileLayout = Vec<TilePlacedWord>;

    #[repr(C)]
    pub(crate) struct TileUse { pub(in crate::ir) key: TileKey, pub(in crate::ir) end: i64, pub(in crate::ir) read_mask: u32 }

    pub(in crate::ir) struct LayoutFacts {
        pub(in crate::ir) reads: Vec<TileUse>,
        pub(in crate::ir) publication_phases: Vec<i64>,
        pub(in crate::ir) groups: Vec<MaybeUninit<TileGroup>>,
    }

    pub(in crate::ir) fn tile_layout_facts(stage: &Stage) -> LayoutFacts {
        let mut publication_phases = vec![-1i64; stage.tiles.len()];
        let mut groups = Vec::new();
        let (reads, facts) = tile::storage_usage(stage, &mut publication_phases, &mut groups);
        groups.truncate(facts.group_count);
        LayoutFacts { reads, publication_phases, groups }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct TileInputFragment { binding: usize, byte: u32, unit: ScalarCode }

    impl TileInputFragment {
        fn order(&self) -> (usize, u32, u32) { (self.binding, self.byte, self.unit as u32) }
    }

    type TileInputWord = unsafe extern "C" fn(*mut c_void, TileInputFragment);
    pub(crate) type InputFragments = Vec<TileInputFragment>;

    pub(crate) fn input_snapshot_words(fragments: &[TileInputFragment]) -> BTreeSet<(usize, u32)> {
        fragments.iter().map(|fragment| (fragment.binding, fragment.byte & !3)).collect()
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ir_tiles::tile_input_words"]
        fn b_tile_input_words(
            tiles: Span, host: Host, uses: Span, output: *mut c_void, emit: TileInputWord,
        );
    }

    pub(in crate::ir) fn input_fragments(stage: &Stage, uses: &[TileUse]) -> InputFragments {
        let mut output = Vec::new();
        if uses.is_empty() {
            return output;
        }
        unsafe {
            b_tile_input_words(
                Span::slice(&stage.tiles), HOST, Span::slice(uses),
                ptr::from_mut(&mut output).cast(), emit_input_fragment,
            );
        }
        output.sort_unstable_by_key(TileInputFragment::order);
        output.dedup_by_key(|fragment| fragment.order());
        output
    }

    unsafe extern "C" fn emit_input_fragment(output: *mut c_void, fragment: TileInputFragment) {
        unsafe { &mut *output.cast::<InputFragments>() }.push(fragment);
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct ShaderInstructions {
        parts: [Span; 4],
    }

    impl ShaderInstructions {
        pub(crate) fn stage(code: &[Inst]) -> Self {
            Self { parts: [Span::slice(code), Span::EMPTY, Span::EMPTY, Span::EMPTY] }
        }

        pub(crate) fn prepared(kernel: &ReductionParts) -> Self {
            let [identity, project, combine] = &kernel.parts;
            Self { parts: [Span::slice(&kernel.stage.code), Span::slice(identity),
                Span::slice(project), Span::slice(combine)] }
        }
    }

    #[repr(C)]
    struct ShaderSubgroups {
        capabilities: SubgroupFlags,
        builtins: u32,
        maximal_reconvergence: u32,
    }
    #[repr(C)]
    pub(crate) struct ShaderCodeRequirements {
        subgroups: ShaderSubgroups,
        atomic64: u32,
        float_preserve: u32,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.shader_requirements::shader_code_requirements"]
        fn b_shader_code_requirements(operation: Node, code: ShaderInstructions, registers: Span, requested: u32,
            subgroups: bool, host: Host) -> ShaderCodeRequirements;
    }
    pub(crate) fn shader_code_requirements(
        operation: &Operation, code: ShaderInstructions, registers: &[Scalar], float_preserve: bool, subgroups: bool,
    ) -> ShaderCodeRequirements {
        let requested = if float_preserve { PRESERVE_FLOATS } else { 0 };
        unsafe {
            b_shader_code_requirements(Node::of(operation, Kind::Operation), code, Span::slice(registers),
                requested, subgroups, HOST)
        }
    }
    #[repr(C)]
    pub(crate) struct ShaderRayQueries {
        pub(crate) rows: Span,
        pub(crate) position_fetch: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.shader_requirements::shader_ray_queries"]
        fn b_shader_ray_queries(code: ShaderInstructions, source: Host) -> ShaderRayQueries;
        #[link_name = "bootstrap.shader_requirements::release_ray_queries"]
        fn b_release_ray_queries(rows: *const c_void);
    }

    impl Drop for ShaderRayQueries {
        fn drop(&mut self) {
            unsafe { b_release_ray_queries(self.rows.data); }
        }
    }

    pub(crate) fn shader_ray_queries(code: ShaderInstructions) -> ShaderRayQueries {
        unsafe { b_shader_ray_queries(code, HOST) }
    }

    #[repr(C)]
    struct NumericRequirements { float64: u32, integer8: u32, integer16: u32 }
    #[repr(C)]
    struct RequirementHost {
        registers: Host,
        locals: unsafe extern "C" fn(*const c_void, *mut c_void, unsafe extern "C" fn(*mut c_void, u32)),
    }
    unsafe extern "C" fn numeric_locals(source: *const c_void, context: *mut c_void,
        visit: unsafe extern "C" fn(*mut c_void, u32))
    {
        for ty in unsafe { &*source.cast::<BTreeMap<usize, Ty>>() }.values() {
            for (scalar, _) in &ty.components {
                unsafe { visit(context, crate::ir::layout::ScalarCode::from(*scalar) as u32) };
            }
        }
    }
    #[repr(u32)]
    enum ProgramQuery { Requirements, Image, Shader }
    #[repr(C)]
    struct ProgramRequirements {
        subgroup: SubgroupFlags,
        atomic64: u32,
        float_preserve: u32,
        maximal_reconvergence: u32,
        numeric: NumericRequirements,
        sorting: u32,
        buffers: ExecutionBuffers,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.shader_requirements::program_requirements"]
        fn b_program_requirements(stages: Span, buffers: Span, uniforms: Span,
            requested: u32, query: ProgramQuery, host: RequirementHost) -> ProgramRequirements;
    }

    fn requirement_facts(program: &Program, requested: u32, query: ProgramQuery) -> ProgramRequirements {
        unsafe {
            b_program_requirements(Span::slice(program.stages()), Span::slice(&program.buffers),
                Span::slice(&program.uniforms), requested, query,
                RequirementHost { registers: HOST, locals: numeric_locals })
        }
    }

    pub(crate) fn shader_requirements(program: &Program) -> (bool, bool, bool, ExecutionBuffers) {
        let facts = requirement_facts(program, 0, ProgramQuery::Shader);
        let flags = facts.numeric;
        (flags.float64 != 0, flags.integer8 != 0, flags.integer16 != 0, facts.buffers)
    }

    pub(in crate::ir) fn program_requirements(program: &Program) -> DeviceRequirements {
        let facts = requirement_facts(program, PRESERVE_FLOATS, ProgramQuery::Requirements);
        device_requirements(program, &facts)
    }

    pub(crate) fn image_requirements(program: &Program) -> (DeviceRequirements, ExecutionBuffers) {
        let facts = requirement_facts(program, PRESERVE_FLOATS, ProgramQuery::Image);
        (device_requirements(program, &facts), facts.buffers)
    }

    fn device_requirements(program: &Program, facts: &ProgramRequirements) -> DeviceRequirements {
        let (atomic64, shared_atomic64) = atomic64_flags(facts.atomic64);
        let (float32_preserve, float64_preserve) = float_modes(facts.float_preserve);
        DeviceRequirements {
            float64: facts.numeric.float64 != 0,
            integer8: facts.numeric.integer8 != 0,
            integer16: facts.numeric.integer16 != 0,
            atomic64, shared_atomic64, float32_preserve, float64_preserve,
            subgroup: facts.subgroup.into(),
            maximal_reconvergence: facts.maximal_reconvergence != 0,
            sorting: facts.sorting != 0,
            ray_query: !program.accelerations.is_empty(),
            texture_indexing: program.requires_texture_indexing(),
            position_fetch: program.requires_ray_position_fetch(),
        }
    }

    fn atomic64_flags(flags: u32) -> (bool, bool) { (flags & 1 != 0, flags & 2 != 0) }

}

#[cfg(feature = "compiler")]
pub(crate) use compiler::*;

#[cfg(feature = "compiler")]
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct NativeBlocks {
    pub(crate) first: *mut c_void,
    pub(crate) second: *mut c_void,
    pub(crate) bytes: usize,
    pub(crate) take: unsafe extern "C" fn(*mut c_void, *mut c_void),
}

#[cfg(feature = "compiler")]
pub(crate) unsafe extern "C" fn take_block(source: *mut c_void, output: *mut c_void) {
    let code = std::mem::take(unsafe { &mut *source.cast::<Vec<Inst>>() });
    unsafe { output.cast::<Vec<Inst>>().write(code) };
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "codec.ir_dataflow::write_branch"]
    fn write_branch(output: *mut InstKind, condition: Reg, blocks: NativeBlocks);
}

#[cfg(feature = "compiler")]
pub(crate) fn native_branch(condition: Reg, mut yes: Vec<Inst>, mut no: Vec<Inst>) -> InstKind {
    let blocks = NativeBlocks {
        first: (&raw mut yes).cast(), second: (&raw mut no).cast(),
        bytes: size_of::<Vec<Inst>>(), take: take_block,
    };
    let mut instruction = MaybeUninit::uninit();
    unsafe {
        write_branch(instruction.as_mut_ptr(), condition, blocks);
        instruction.assume_init()
    }
}
