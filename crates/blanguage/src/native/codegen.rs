//! Windows x64 原生机器码后端。每个阶段编译为独立原生范围函数。
use crate::builtin_types::ScalarEncoding;
use crate::ir::*;
use super::{BufferAddress,NativeCode,NativeSymbol,Relocation,ContinuationCode,ProgramImage,RangeResult,SortCode,StageCode};
#[path="allocation.rs"]
mod allocation;
use allocation::{Allocation, Frame, PacketAllocation};
#[path="application.rs"]
mod application;
#[path="unwind.rs"]
mod unwind;
pub(crate) use unwind::{encode as unwind_info, Operation as UnwindOperation};
#[path="custom_reduce.rs"]
mod custom_reduce;
#[path="external.rs"]
mod external;
#[path="operands.rs"]
mod operands;
use operands::MoveLocation;
#[path="packet.rs"]
mod packet;
#[path="program.rs"]
pub(crate) mod program;
#[path="reads.rs"]
mod reads;
pub use program::{compile_program, emit};
#[path="structure.rs"]
mod structure;
use structure::{ScalarBodyStatus, ScalarHost};
use crate::ir::dataflow::{self, Node, Span};
#[path="texture.rs"]
mod texture;
pub(crate) use application::{
    emit as emit_application, emit_function,
};
#[path="tile.rs"]
mod tile;
pub use custom_reduce::{
    emit_custom_reduce_tail, emit_custom_scan_add, emit_custom_scan_prefix,
    emit_custom_segmented_finish, emit_custom_segmented_prefix,
};
pub use program::{
    emit_compact_scatter, emit_scan_add, emit_segmented_reduce_finish, emit_sort_gather,
    emit_sort_histogram, emit_sort_key, emit_sort_scatter,
};

const BUFFER_BYTES: u32 = std::mem::size_of::<BufferAddress>() as u32;
const BUFFER_STRIDE: u32 = std::mem::offset_of!(BufferAddress, stride) as u32;

#[repr(C)]
struct FrameOutput {
    code: *mut u8,
    operations: *mut UnwindOperation,
    saved: allocation::SavedLayout,
    count: usize,
}

#[repr(C)]
struct FrameEntry {
    length: usize,
    probe_field: usize,
    operations: usize,
    prolog: u8,
}

#[repr(C)]
struct RangeFrameHost {
    reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize) -> FrameOutput,
    publish: unsafe extern "C" fn(*mut std::ffi::c_void, FrameEntry),
}

#[repr(C)]
struct LiteralUse {
    bits: Bits,
    field: usize,
    ordinal: usize,
    wide: u64,
}

#[repr(C)]
#[derive(Default)]
struct LiteralUses {
    data: *mut LiteralUse,
    count: usize,
    capacity: usize,
}

impl Drop for LiteralUses {
    fn drop(&mut self) {
        unsafe { release_literal_uses(self) }
    }
}

#[repr(C)]
struct TailStorage {
    image: *mut u8,
    regions: *mut super::Region,
}

#[repr(C)]
struct TailHost {
    reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize, usize) -> TailStorage,
    probe: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize),
    literal: unsafe extern "C" fn(*mut std::ffi::c_void, usize, *const LiteralUse, usize),
}

struct TailOutput<'a> {
    image: &'a mut Vec<u8>,
    regions: Vec<super::Region>,
    references: Vec<super::TailReference>,
}

unsafe extern "C" fn reserve_tail(
    context: *mut std::ffi::c_void, bytes: usize, regions: usize, references: usize,
) -> TailStorage {
    let output = unsafe { &mut *context.cast::<TailOutput<'_>>() };
    output.image.reserve_exact(bytes);
    output.regions.reserve_exact(regions);
    output.references.reserve_exact(references);
    TailStorage { image: output.image.as_mut_ptr(), regions: output.regions.as_mut_ptr() }
}

unsafe extern "C" fn publish_probe_reference(context: *mut std::ffi::c_void, target: usize, field: usize) {
    let references = unsafe { &mut (*context.cast::<TailOutput<'_>>()).references };
    references.push(super::TailReference { target, rel32_fields: vec![field] });
}

unsafe extern "C" fn publish_literal_references(
    context: *mut std::ffi::c_void,
    target: usize,
    uses: *const LiteralUse,
    count: usize,
) {
    let references = unsafe { &mut (*context.cast::<TailOutput<'_>>()).references };
    let uses = unsafe { std::slice::from_raw_parts(uses, count) };
    references.push(super::TailReference { target, rel32_fields: uses.iter().map(|item| item.field).collect() });
}

#[repr(C)]
struct CodeTail {
    end: usize,
    region_count: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::release_literal_uses"]
    fn release_literal_uses(uses: &LiteralUses);
    #[link_name = "bootstrap.x64_instruction::finish_tail"]
    fn finish_tail(end: usize, probe: usize, literals: &LiteralUses,
        context: *mut std::ffi::c_void, host: TailHost) -> CodeTail;
    #[link_name = "bootstrap.x64_instruction::emit_map_range"]
    fn emit_map_range(input: MapRangeInput, host: MapRangeHost) -> RangeBodyProduct;

}

#[repr(C)]
struct LeafOutput {
    image: *mut u8,
    unwind: *mut u8,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LeafRange {
    end: usize,
    unwind_bytes: usize,
    stack_bytes: u32,
}

#[repr(C)]
struct CollectiveLeafOutput {
    range: LeafOutput,
    references: *mut usize,
    regions: *mut super::Region,
}

#[repr(C)]
struct CollectiveLeaf {
    range: LeafRange,
    function_end: usize,
    literal_target: usize,
    reference_count: usize,
    region_count: usize,
}

struct NativeLeaf {
    bytes: Vec<u8>,
    unwind: Vec<u8>,
    references: [std::mem::MaybeUninit<usize>; 4],
    regions: [std::mem::MaybeUninit<super::Region>; 2],
}

impl NativeLeaf {
    fn new() -> Self {
        Self {
            bytes: Vec::new(),
            unwind: Vec::new(),
            references: [std::mem::MaybeUninit::uninit(); 4],
            regions: [std::mem::MaybeUninit::uninit(); 2],
        }
    }

    fn storage(&mut self) -> LeafStorage {
        LeafStorage { context: std::ptr::from_mut(self), reserve: reserve_leaf }
    }

    unsafe fn finish(&mut self, facts: CollectiveLeaf) -> NativeCode {
        let tail = unsafe { std::slice::from_raw_parts(self.regions.as_ptr().cast(), facts.region_count) };
        let fields = unsafe { std::slice::from_raw_parts(self.references.as_ptr().cast(), facts.reference_count) };
        let references = if fields.is_empty() {
            Vec::new()
        } else {
            vec![super::TailReference { target: facts.literal_target, rel32_fields: fields.to_vec() }]
        };
        unsafe {
            self.bytes.set_len(facts.range.end);
            self.unwind.set_len(facts.range.unwind_bytes);
        }
        NativeCode {
            bytes: std::mem::take(&mut self.bytes),
            relocations: Vec::new(),
            stack_bytes: facts.range.stack_bytes,
            calls: Vec::new(),
            function_end: facts.function_end,
            unwind: std::mem::take(&mut self.unwind),
            tail_regions: Some(tail.to_vec()),
            tail_references: Some(references),
            sources: super::CodeSources::Emitted { operation_ranges: None, function_abi: None },
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LeafStorage {
    context: *mut NativeLeaf,
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize) -> CollectiveLeafOutput,
}

unsafe extern "C" fn reserve_leaf(leaf: *mut NativeLeaf, body_capacity: usize) -> CollectiveLeafOutput {
    let leaf = unsafe { &mut *leaf };
    leaf.bytes.reserve(body_capacity + 16);
    leaf.unwind.reserve(20);
    CollectiveLeafOutput {
        range: LeafOutput { image: leaf.bytes.as_mut_ptr(), unwind: leaf.unwind.as_mut_ptr() },
        references: leaf.references.as_mut_ptr().cast(),
        regions: leaf.regions.as_mut_ptr().cast(),
    }
}

struct Emitter<'a> {
    tile_reads: Span,
    code: Vec<u8>,
    unwind: Vec<UnwindOperation>,
    prolog: u8,
    probe: usize,
    relocations: Vec<Relocation>,
    calls: Vec<Option<usize>>,
    operation_ranges: Vec<super::OperationRange>,
    function_abi: Option<super::FunctionAbi>,
    literals: LiteralUses,
    registers: &'a [Scalar],
    tiles: &'a [Tile],
    range_origin: OperationOrigin,
    workgroup: u32,
    buffer_count: usize,
    textures: &'a [TextureBinding],
    allocation: Allocation,
    frame: Frame,
}
impl Emitter<'_> {
    // Literal bytes belong to this code image, after all returning instructions
    // and any local helpers. Their references move with the same image.
    fn finish(mut self, stack_bytes: u32) -> NativeCode {
        let function_end = self.code.len();
        let unwind = unwind::encode(self.prolog, &self.unwind);
        let mut output = TailOutput { image: &mut self.code, regions: Vec::new(), references: Vec::new() };
        unsafe {
            let tail = finish_tail(
                function_end, self.probe, &self.literals,
                std::ptr::from_mut(&mut output).cast(),
                TailHost { reserve: reserve_tail, probe: publish_probe_reference, literal: publish_literal_references },
            );
            output.image.set_len(tail.end);
            output.regions.set_len(tail.region_count);
        }
        let TailOutput { regions, references, .. } = output;
        NativeCode {
            bytes: self.code,
            relocations: self.relocations,
            stack_bytes,
            calls: self.calls,
            function_end,
            unwind,
            tail_regions: Some(regions),
            tail_references: Some(references),
            sources: super::CodeSources::Emitted {
                operation_ranges: Some(self.operation_ranges),
                function_abi: self.function_abi,
            },
        }
    }
    fn reserve_frame(&mut self, code_bytes: usize, operations: usize) -> FrameOutput {
        self.code.reserve(code_bytes);
        self.unwind.reserve(operations);
        FrameOutput {
            code: self.code.as_mut_ptr(), operations: self.unwind.as_mut_ptr(),
            saved: self.frame.saved, count: self.frame.saved_count,
        }
    }
    unsafe fn publish_frame(&mut self, entry: FrameEntry) {
        unsafe {
            self.code.set_len(entry.length);
            self.unwind.set_len(entry.operations);
        }
        self.probe = entry.probe_field;
        self.prolog = entry.prolog;
    }
    fn bytes(&mut self, b: &[u8]) {
        self.code.extend_from_slice(b);
    }
    fn abi_range(&mut self, start: usize, kind: super::AbiRangeKind) {
        self.record_abi_range(start..self.code.len(), kind);
    }
    fn record_abi_range(&mut self, range: std::ops::Range<usize>, kind: super::AbiRangeKind) {
        if let Some(abi) = &mut self.function_abi {
            abi.ranges.push(super::AbiRange { start: range.start, end: range.end, kind });
        }
    }
    fn parallel_abi_range(&mut self, range: std::ops::Range<usize>, part: super::ParallelRangePart) {
        self.record_abi_range(range, super::AbiRangeKind::ParallelRange { part, origin: self.range_origin.clone() });
    }
    fn operation_range(&mut self, inst: &Inst, start: usize, first: usize) {
        let includes_nested_operations = self.operation_ranges.len() != first;
        self.operation_ranges.push(super::OperationRange {
            start, end: self.code.len(), includes_nested_operations, origin: OperationOrigin::from_instruction(inst),
        });
    }
}
/// 所有范围共用RangeEntry：buffers、uniforms、end、begin、output，返回执行状态。
/// 算法输出（包括计数）只写第五参数，map及无摘要续阶段不读取该指针。
#[repr(C)]
struct MapRangeInput {
    code: Span,
    inputs: Span,
    packet: *const packet::PlanView,
    phase_count: usize,
    binding: usize,
    word: u32,
    selected: u32,
    frame: u32,
    tile_scope: u32,
    saved: usize,
}

#[repr(u32)]
enum MapRangePart {
    Enter, PacketBounds, PacketCollect, PacketAdvance, PacketBackEdge, PacketTail,
    ScalarBounds, ScalarSelection, ScalarAdvance, ScalarBackEdge, Exit,
    TileBase, TilePhaseEnter, TilePhaseAdvance, TileInputBoundary, TilePrivatePointer,
}

#[repr(C)]
pub(super) struct NativeCodeBuffer { image: *mut u8, end: usize }

impl NativeCodeBuffer {
    fn reserve(code: &mut Vec<u8>, count: usize) -> Self {
        code.reserve(count);
        Self { image: code.as_mut_ptr(), end: code.len() }
    }
}

#[repr(C)]
struct MapRangeObservation {
    start: usize,
    end: usize,
    index: usize,
    value: u32,
    part: MapRangePart,
}

#[repr(C)]
struct TilePhaseView { code: Span, step: Node, live_in: Span, saved: Span }

#[repr(C)]
struct TilePrivatePlace {
    location: operands::MoveLocation,
    scalar: ScalarEncoding,
    scalar_origin: *const Scalar,
}

type MapRangeSlot = *mut std::ffi::c_void;

#[repr(C)]
struct RangeBodyProduct {
    stack_bytes: u32,
    status: ScalarBodyStatus,
}

#[repr(C)]
struct MapRangeHost {
    emitter: MapRangeSlot,
    plan: *const std::ffi::c_void,
    frame: RangeFrameHost,
    scalar: ScalarHost,
    observe_input: unsafe extern "C" fn(MapRangeSlot, usize, usize, usize, u32, u32, u32),
    phase: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TilePhaseView,
    private_place: unsafe extern "C" fn(MapRangeSlot, *const std::ffi::c_void, PrivateSlot) -> TilePrivatePlace,
    observe_private: unsafe extern "C" fn(MapRangeSlot, usize, usize, usize, u32, PrivateSlot, u32, *const Scalar),
    observe: unsafe extern "C" fn(MapRangeSlot, MapRangeObservation),
}

struct MapPlan<'a, 'b> {
    stage: &'b Stage,
    phases: &'a [TilePhase<'b>],
}

const RANGE_FRAME_HOST: RangeFrameHost = RangeFrameHost {
    reserve: reserve_range_frame,
    publish: publish_range_frame,
};

unsafe extern "C" fn reserve_range_frame(slot: MapRangeSlot, code_bytes: usize, operations: usize) -> FrameOutput {
    unsafe { &mut *slot.cast::<Emitter<'_>>() }.reserve_frame(code_bytes, operations)
}

unsafe extern "C" fn publish_range_frame(slot: MapRangeSlot, entry: FrameEntry) {
    unsafe { (&mut *slot.cast::<Emitter<'_>>()).publish_frame(entry) };
}

impl Emitter<'_> {
    pub(super) fn reserve_native_code(&mut self, count: usize) -> NativeCodeBuffer {
        NativeCodeBuffer::reserve(&mut self.code, count)
    }

    pub(super) unsafe fn commit_native_code(&mut self, end: usize) {
        unsafe { self.code.set_len(end) };
    }
}

unsafe extern "C" fn map_range_observe_input(
    slot: MapRangeSlot, start: usize, end: usize, binding: usize,
    source_offset: u32, storage_offset: u32, unit_bytes: u32,
) {
    let e = unsafe { &mut *slot.cast::<Emitter<'_>>() };
    e.parallel_abi_range(start..end, super::ParallelRangePart::TileInputCopy {
        binding, source_offset, storage_offset, unit_bytes,
    });
}

unsafe extern "C" fn map_range_phase(plan: *const std::ffi::c_void, index: usize) -> TilePhaseView {
    let plan = unsafe { &*plan.cast::<MapPlan<'_, '_>>() };
    let phase = &plan.phases[index];
    TilePhaseView {
        code: Span::slice(phase.code),
        step: phase.step.map_or(Node::EMPTY, Node::instruction),
        live_in: Span::slice(&phase.live_in),
        saved: Span::slice(&phase.saved),
    }
}

unsafe extern "C" fn map_range_private_place(
    slot: MapRangeSlot, plan: *const std::ffi::c_void, value: PrivateSlot,
) -> TilePrivatePlace {
    let e = unsafe { &*slot.cast::<Emitter<'_>>() };
    let plan = unsafe { &*plan.cast::<MapPlan<'_, '_>>() };
    let scalar = value.scalar(e.registers, &plan.stage.locals);
    TilePrivatePlace {
        location: e.allocation.location(value).into(),
        scalar: (*scalar).into(),
        scalar_origin: scalar,
    }
}

unsafe extern "C" fn map_range_observe_private(
    slot: MapRangeSlot, start: usize, end: usize, phase: usize, restore: u32, value: PrivateSlot,
    storage_offset: u32, scalar: *const Scalar,
) {
    let e = unsafe { &mut *slot.cast::<Emitter<'_>>() };
    let (local, index) = match value {
        PrivateSlot::Register(index) => (false, index),
        PrivateSlot::Local(index) => (true, index),
    };
    e.parallel_abi_range(start..end, super::ParallelRangePart::TilePrivate {
        phase, restore: restore != 0, local, slot: index,
        storage_offset, scalar: unsafe { *scalar },
    });
}

unsafe extern "C" fn map_range_observe(slot: MapRangeSlot, event: MapRangeObservation) {
    use super::ParallelRangePart as Part;
    let e = unsafe { &mut *slot.cast::<Emitter<'_>>() };
    let part = match event.part {
        MapRangePart::Enter => Part::Enter { frame_bytes: event.value },
        MapRangePart::Exit => Part::Exit { frame_bytes: event.value },
        MapRangePart::PacketBounds => Part::PacketBounds,
        MapRangePart::PacketCollect => Part::PacketCollect { binding: event.index, offset: event.value },
        MapRangePart::PacketAdvance => Part::PacketAdvance,
        MapRangePart::PacketBackEdge => Part::PacketBackEdge,
        MapRangePart::PacketTail => Part::PacketTail,
        MapRangePart::ScalarBounds => Part::ScalarBounds,
        MapRangePart::ScalarSelection => Part::ScalarSelection { binding: event.index, offset: event.value },
        MapRangePart::ScalarAdvance => Part::ScalarAdvance,
        MapRangePart::ScalarBackEdge => Part::ScalarBackEdge,
        MapRangePart::TileBase => Part::TileBase { storage_offset: event.value },
        MapRangePart::TilePhaseEnter => Part::TilePhaseEnter { phase: event.index },
        MapRangePart::TilePhaseAdvance => Part::TilePhaseAdvance { phase: event.index },
        MapRangePart::TileInputBoundary => Part::TileInputBoundary { width: event.value },
        MapRangePart::TilePrivatePointer => Part::TilePrivatePointer { phase: event.index, restore: event.value != 0 },
    };
    e.parallel_abi_range(event.start..event.end, part);
}


fn emit_map(
    program: &Program, index: usize, inputs: &crate::ir::dataflow::InputFragments,
    reads: &[crate::ir::dataflow::TileUse], layout: crate::ir::dataflow::TileLayout,
) -> Result<NativeCode, &'static str> {
    let stage = &program.stages[index];
    let (code, registers) = reads::place(&stage.code, &stage.registers, &stage.writes);
    let tile_width = stage.tile_workgroup_width_for(&code);
    let tile_scope = tile_width.is_some();
    let workgroup = tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH);
    let mut graph = allocation::Graph::with_live(
        &code, &registers, &stage.locals, Default::default(),
    );
    let phases = if tile_scope { TilePhase::from_code(&code) } else { Vec::new() };
    graph.tile_interference(&phases);
    let allocation = Allocation::new(&stage.locals, &mut graph, tile_scope);
    let packet = packet::Plan::new(program, stage, &code, &registers, tile_scope, &graph);
    drop(graph);
    let mut frame_layout = Frame::new(
        &allocation,
        packet.as_ref().map(|(_, allocation)| allocation),
    );
    let data_end = if tile_scope {
        frame_layout.layout_tile(&allocation, &registers, &stage.locals, workgroup, &phases, layout)
    } else {
        frame_layout.end
    };
    let bytes = data_end + if packet.is_some() && stage.selection.is_some() { 16 } else { 0 };
    let frame = i32::try_from(bytes.div_ceil(16) * 16)
        .map_err(|_| "原生 tile 栈帧超过 x64 范围函数 ABI")? as u32;
    let mut e = Emitter {
        tile_reads: Span::slice(reads),
        unwind: Vec::new(),
        prolog: 0,
        probe: 0,
        code: Vec::new(),
        relocations: Vec::new(),
        calls: Vec::new(),
        operation_ranges: Vec::new(),
        function_abi: Some(super::FunctionAbi { definition: None, instance: None, ranges: Vec::new() }),
        literals: LiteralUses::default(),
        registers: &registers,
        tiles: &stage.tiles,
        range_origin: OperationOrigin {
            source_site: stage.operation_source.clone(),
            generated_origin: stage.generated_origin.clone(),
        },
        workgroup,
        buffer_count: program.buffers.len(),
        textures: &program.textures,
        allocation,
        frame: frame_layout,
    };
    let (binding, word, selected) = stage.selection.map_or((0, 0, 0), |selection| {
        (selection.binding, selection.word, 1)
    });
    let packet_input = packet.as_ref().map(|(plan, allocation)| plan.view(allocation));
    let input = MapRangeInput {
        code: Span::slice(&code),
        inputs: Span::slice(inputs),
        phase_count: phases.len(),
        packet: packet_input.as_ref().map_or(std::ptr::null(), std::ptr::from_ref),
        binding, word, selected, frame,
        tile_scope: u32::from(tile_scope), saved: e.frame.saved_count,
    };
    let plan = MapPlan { stage, phases: &phases };
    let emitter = std::ptr::from_mut(&mut e).cast();
    let emitted = unsafe {
        emit_map_range(input, MapRangeHost {
            emitter,
            plan: std::ptr::from_ref(&plan).cast(),
            frame: RANGE_FRAME_HOST,
            scalar: ScalarHost::new(emitter),
            observe_input: map_range_observe_input,
            phase: map_range_phase,
            private_place: map_range_private_place,
            observe_private: map_range_observe_private,
            observe: map_range_observe,
        })
    };
    emitted.status.result()?;
    Ok(e.finish(emitted.stack_bytes))
}
