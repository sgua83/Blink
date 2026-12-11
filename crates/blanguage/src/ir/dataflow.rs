//! Borrow the original typed IR fields for the shared B dataflow queries.
//! The model selects roles and order; these views neither enumerate query
//! results nor own, copy, retain, or rewrite the IR containers.
use super::*;
use crate::ir::layout::ScalarCode;
use std::{ffi::c_void, mem::{align_of, offset_of, size_of}, ptr};

#[allow(dead_code)] // Constructed by shared B inspection using fixed u32 discriminants.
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

unsafe extern "C" {
    #[link_name = "codec.type_layout::same_length"]
    fn b_same_length(query: LengthQuery, source: Host) -> u32;
}

pub(crate) fn same_length(buffers: &[Buffer], relations: &[(usize, usize)], left: usize, right: usize) -> bool {
    let query = LengthQuery { buffers: Span::slice(buffers), relations: Span::slice(relations), left, right };
    unsafe { b_same_length(query, HOST) != 0 }
}

#[cfg(feature = "compiler")]
#[derive(Clone, Copy)]
#[repr(u32)]
pub(crate) enum ResultRole { Value, Quotient, Remainder }
#[cfg(feature = "compiler")]
impl ResultRole {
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

#[repr(C)]
struct DataflowLayout {
    variant_size: usize,
    field_size: usize,
    field_ty_offset: usize,
    component_size: usize,
    component_scalar: usize,
    component_byte: usize,
    sort_word: usize,
    sort_scalar: usize,
    sort_order: usize,
    pair_first: usize,
    pair_second: usize,
    tile_ty_offset: usize,
    op_payload: usize,
    reduce_ty_offset: usize,
    reduce_op_offset: usize,
    seg_reduce_head: usize,
    custom_seg_head: usize,
    custom_seg_count: usize,
    rt_seg_head: usize,
    rt_seg_count: usize,
}

const DATAFLOW_LAYOUT: DataflowLayout = DataflowLayout {
    variant_size: size_of::<Variant>(),
    field_size: size_of::<(String, u32, Box<Ty>)>(),
    field_ty_offset: offset_of!((String, u32, Box<Ty>), 2),
    component_size: size_of::<(Scalar, u32)>(),
    component_scalar: offset_of!((Scalar, u32), 0),
    component_byte: offset_of!((Scalar, u32), 1),
    sort_word: offset_of!((u32, Scalar, SortOrder), 0),
    sort_scalar: offset_of!((u32, Scalar, SortOrder), 1),
    sort_order: offset_of!((u32, Scalar, SortOrder), 2),
    pair_first: offset_of!((usize, usize), 0),
    pair_second: offset_of!((usize, usize), 1),
    tile_ty_offset: offset_of!(Tile, ty),
    op_payload: align_of::<Operation>(),
    reduce_ty_offset: offset_of!(ReductionSpec, ty),
    reduce_op_offset: offset_of!(ReductionSpec, operator),
    seg_reduce_head: offset_of!(SegmentedReduction, head_word),
    custom_seg_head: offset_of!(CustomSegmentedReduction<CustomReduction>, head_word),
    custom_seg_count: offset_of!(CustomSegmentedReduction<CustomReduction>, count),
    rt_seg_head: offset_of!(CustomSegmentedReduction<ReductionLayout>, head_word),
    rt_seg_count: offset_of!(CustomSegmentedReduction<ReductionLayout>, count),
};

const _: () = {
    assert!(offset_of!(Ty, size) == 0 && offset_of!(Ty, align) == 4 && offset_of!(Ty, components) == 8);
    assert!(offset_of!(Ty, values) == 32 && offset_of!(Ty, fields) == 56 && offset_of!(Ty, variants) == 80);
    assert!(offset_of!(Ty, view) == 104 && offset_of!(Ty, array) == 112);
    assert!(offset_of!(Variant, ty) == 0 && offset_of!(Buffer, stride) == 0 && offset_of!(Buffer, ty) == 8);
    assert!(offset_of!(Tile, source) == 0 && size_of::<TileSource>() == 24);
    assert!(align_of::<Operation>() == align_of::<Operation<ReductionLayout>>());
    assert!(offset_of!(ReductionSpec, fields) == 0 && offset_of!(SegmentedReduction, values) == 0);
    assert!(offset_of!(CustomReduction, fields) == 0 && offset_of!(ReductionLayout, fields) == 0);
    assert!(offset_of!(CustomSegmentedReduction<CustomReduction>, values) == 0);
    assert!(offset_of!(CustomSegmentedReduction<ReductionLayout>, values) == 0);
    assert!(size_of::<Option<Box<Ty>>>() == size_of::<*const c_void>());
};

unsafe extern "C" {
    #[link_name = "codec.ir_dataflow::inspect_c_instruction"]
    fn inspect_c_instruction(kind: *const c_void, float_preserve: u8, inst_stride: usize) -> View;
    #[link_name = "codec.ir_dataflow::inspect_c_node"]
    fn inspect_c_node(node: Node) -> View;
    #[link_name = "codec.ir_dataflow::inspect_c_layout_node"]
    fn inspect_c_layout_node(node: Node, layout: *const DataflowLayout) -> View;
    #[link_name = "codec.ir_dataflow::inspect_c_storage_node"]
    fn inspect_c_storage_node(node: Node) -> View;
}

// Each Node points at the original concrete Rust field with the matching
// Kind. The caller borrows that owner throughout the synchronous query or
// lazy iterator. B receives only these views; it does not retain the owner.
unsafe extern "C" fn inspect(node: Node) -> View {
    match node.kind {
        Kind::Instruction => instruction(unsafe { &*node.data.cast::<Inst>() }),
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
        Kind::DatasetBorrow | Kind::Reference | Kind::Storage | Kind::Indexed
        | Kind::Stride | Kind::Texture => unsafe { inspect_c_storage_node(node) },
        Kind::AtomicOp | Kind::Alias | Kind::Effect | Kind::Division | Kind::Divisor | Kind::Words3
        | Kind::Register | Kind::Comparison | Kind::BinaryOperation | Kind::TilePublication
        | Kind::TileCollective | Kind::CollectiveOperator | Kind::Scalar | Kind::ScalarAt
        | Kind::Compaction => unsafe { inspect_c_node(node) },
        Kind::Component | Kind::FirstComponentScalar | Kind::Buffer | Kind::PageBuffer | Kind::PageType
        | Kind::PageVariant | Kind::PageField | Kind::Tile | Kind::TileAt | Kind::LengthRelation
        | Kind::SortKey | Kind::SegmentedReduction => unsafe { inspect_c_layout_node(node, &DATAFLOW_LAYOUT) },
        Kind::Stage => {
            let stage = unsafe { &*node.data.cast::<Stage>() };
            let mut view = View::tag(0); view.first = Span::slice(&stage.code);
            view.a = usize::from(stage.prefix.is_some()); view.b = usize::from(stage.selection.is_some());
            view.left = Node::of(&stage.operation, Kind::Operation);
            view.second = Span::slice(&stage.registers); view.c = ptr::from_ref(&stage.locals).addr(); view
        }
        Kind::Operation => match unsafe { &*node.data.cast::<Operation>() } {
            Operation::CustomScan(v) => custom_scan(v, true),
            Operation::ScanExclusive(v) => scan_range(v),
            Operation::StableSort(v) => sort_range(v),
            _ => unsafe { inspect_c_layout_node(node, &DATAFLOW_LAYOUT) },
        },
        Kind::RuntimeOperation => match unsafe { &*node.data.cast::<Operation<ReductionLayout>>() } {
            Operation::CustomScan(v) => custom_scan(v, false),
            Operation::ScanExclusive(v) => scan_range(v),
            Operation::StableSort(v) => sort_range(v),
            _ => unsafe { inspect_c_layout_node(node, &DATAFLOW_LAYOUT) },
        },
        Kind::Scan => scan_range(unsafe { &*node.data.cast::<Scan>() }),
        Kind::Sorting => sort_range(unsafe { &*node.data.cast::<Sorting>() }),
        Kind::TextureBinding => {
            let texture = unsafe { &*node.data.cast::<TextureBinding>() };
            let mut view = View::tag(u32::from(texture.count.is_some()));
            view.a = texture.count.unwrap_or(0) as usize;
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
        Kind::LengthBuffer => {
            let selected = unsafe { &*node.data.cast::<SpanIndex>() };
            let buffers = unsafe { selected.values.as_slice::<Buffer>() };
            let buffer = &buffers[selected.index];
            let mut view = View::tag(u32::from(buffer.count.is_some()));
            view.a = buffer.count.unwrap_or(0) as usize;
            view.left = Node::ty(&buffer.ty);
            view
        }
    }
}

fn scan_range(value: &Scan) -> View {
    let mut view = View::tag(6);
    view.a = value.values.source; view.b = value.values.target;
    view.c = value.values.source_word as usize; view.d = value.values.target_word as usize;
    view.first = Span::slice(&value.ty.components); view.second = Span::slice(value.head_word.as_slice());
    view.left = Node::of(&value.ty, Kind::FirstComponentScalar);
    view.right = Node::of(&value.operator, Kind::CollectiveOperator);
    view
}

fn custom_scan<R: ReductionShape>(value: &CustomScan<R>, with_node: bool) -> View {
    let mut view = View::tag(3);
    view.a = value.values.fields().source; view.b = value.values.fields().target;
    if with_node {
        view.left = Node::of(&value.values, Kind::CustomReduction);
        view.second = Span::slice(value.head_word.as_slice());
    }
    view
}

fn sort_range(value: &Sorting) -> View {
    let mut view = View::tag(8);
    view.a = value.source; view.b = value.target;
    view.second = Span::slice(&value.keys);
    view
}

#[repr(C)]
struct SpanIndex { values: Span, index: usize }

fn instruction(value: &Inst) -> View {
    match &value.kind {
        InstKind::Call(call) => {
            let mut view = View::tag(20);
            view.first = Span::slice(&call.values); view.second = Span::slice(call.error.as_slice()); view.left = Node::of(call, Kind::Call);
            #[cfg(feature="compiler")]
            { view.a = usize::from(matches!(&call.failure, Some(crate::check::FailureContinuation::Scope(_)))); }
            view
        }
        _ => unsafe { inspect_c_instruction(ptr::from_ref(&value.kind).cast(), u8::from(value.float_preserve), size_of::<Inst>()) },
    }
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

    const PRESERVE_FLOATS: u32 = (1 << (crate::ir::layout::ScalarCode::F32 as u32))
        | (1 << (crate::ir::layout::ScalarCode::F64 as u32));

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct TilePlacedWord {
        pub(crate) key: TileKey,
        // A slot index until the CPU frame consumes these rows and writes byte offsets.
        pub(crate) position: usize,
        pub(crate) part: u32,
        pub(crate) unit: ScalarCode,
    }
    pub(crate) use tile::{TileLayout, TileUses};

    #[repr(C)]
    pub(crate) struct TileUse { pub(in crate::ir) key: TileKey, pub(in crate::ir) end: i64, pub(in crate::ir) read_mask: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct TileInputFragment { binding: usize, byte: u32, unit: ScalarCode }

    pub(crate) type InputFragments = crate::ir::OriginList<TileInputFragment>;

    pub(crate) fn input_snapshot_words(fragments: &[TileInputFragment]) -> BTreeSet<(usize, u32)> {
        fragments.iter().map(|fragment| (fragment.binding, fragment.byte & !3)).collect()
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
    #[derive(Clone, Copy)]
    pub(crate) struct RayQueryRow { _fields: Span, _result: usize, _ordinal: u32, _used: u32 }

    #[repr(C)]
    pub(crate) struct ShaderRayQueries {
        pub(crate) rows: crate::ir::OriginList<RayQueryRow>,
        pub(crate) position_fetch: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.shader_requirements::shader_ray_queries"]
        fn b_shader_ray_queries(code: ShaderInstructions, source: Host) -> ShaderRayQueries;
    }

    pub(crate) fn shader_ray_queries(code: ShaderInstructions) -> ShaderRayQueries {
        unsafe { b_shader_ray_queries(code, HOST) }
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

    unsafe extern "C" {
        #[link_name = "bootstrap.shader_requirements::program_requirements"]
        fn b_program_requirements(stages: Span, buffers: Span, uniforms: Span,
            requested: u32, query: u32, registers: Host,
            locals: unsafe extern "C" fn(*const c_void, *mut c_void, unsafe extern "C" fn(*mut c_void, u32)),
            out_requirements: *mut DeviceRequirements) -> ExecutionBuffers;
    }

    fn requirement_facts(program: &Program, requested: u32, query: u32) -> (DeviceRequirements, ExecutionBuffers) {
        let mut req = DeviceRequirements::default();
        if query != 2 {
            req.ray_query = !program.accelerations.is_empty();
            req.texture_indexing = program.requires_texture_indexing();
            req.position_fetch = program.requires_ray_position_fetch();
        }
        let buffers = unsafe {
            b_program_requirements(Span::slice(program.stages()), Span::slice(&program.buffers),
                Span::slice(&program.uniforms), requested, query, HOST, numeric_locals, &mut req)
        };
        (req, buffers)
    }

    pub(crate) fn shader_requirements(program: &Program) -> (bool, bool, bool, ExecutionBuffers) {
        let (req, buffers) = requirement_facts(program, 0, 2);
        (req.float64, req.integer8, req.integer16, buffers)
    }

    pub(in crate::ir) fn program_requirements(program: &Program) -> DeviceRequirements {
        requirement_facts(program, PRESERVE_FLOATS, 0).0
    }

    pub(crate) fn image_requirements(program: &Program) -> (DeviceRequirements, ExecutionBuffers) {
        requirement_facts(program, PRESERVE_FLOATS, 1)
    }

}

#[cfg(feature = "compiler")]
pub(crate) use compiler::*;
