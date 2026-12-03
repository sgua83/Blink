//! Windows x64 原生机器码后端。每个阶段编译为独立原生范围函数。
use crate::ir::*;
use super::{BufferAddress,NativeCode,NativeSymbol,Relocation,ContinuationCode,ProgramImage,RangeResult,SortCode,StageCode};
#[path="allocation.rs"]
mod allocation;
use allocation::{Allocation, Frame, PacketAllocation};
#[path="application.rs"]
mod application;
#[path="custom_reduce.rs"]
mod custom_reduce;
#[path="operands.rs"]
mod operands;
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
struct UnwindOperation {
    offset: u8,
    reg: u8,
    kind: u16,
    amount: u32,
}

#[repr(C)]
struct FrameOutput {
    code: *mut u8,
    operations: *mut UnwindOperation,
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
#[derive(Default)]
struct LiteralUses {
    data: *mut std::ffi::c_void,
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
    unwind: *mut u8,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct TailReferenceHost {
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize) -> *mut usize,
    publish: unsafe extern "C" fn(*mut NativeLeaf, usize, usize),
}

#[repr(C)]
struct TailHost {
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize, usize, usize, usize) -> TailStorage,
    references: TailReferenceHost,
}

unsafe extern "C" fn reserve_tail(
    context: *mut NativeLeaf, bytes: usize, regions: usize, references: usize, unwind: usize,
) -> TailStorage {
    let output = unsafe { &mut *context };
    output.bytes.reserve_exact(bytes);
    output.regions.reserve_exact(regions);
    output.references.reserve_exact(references);
    output.unwind.reserve_exact(unwind);
    TailStorage {
        image: output.bytes.as_mut_ptr(),
        regions: output.regions.as_mut_ptr(),
        unwind: output.unwind.as_mut_ptr(),
    }
}

unsafe extern "C" fn reserve_tail_fields(context: *mut NativeLeaf, count: usize) -> *mut usize {
    let fields = unsafe { &mut (*context).reference_fields };
    fields.reserve_exact(count);
    fields.as_mut_ptr()
}

unsafe extern "C" fn publish_tail_reference(context: *mut NativeLeaf, target: usize, count: usize) {
    let output = unsafe { &mut *context };
    // B has initialized exactly this final field range before publication.
    unsafe { output.reference_fields.set_len(count) };
    let rel32_fields = std::mem::take(&mut output.reference_fields);
    output.references.push(super::TailReference { target, rel32_fields });
}

const TAIL_REFERENCE_HOST: TailReferenceHost = TailReferenceHost {
    reserve: reserve_tail_fields,
    publish: publish_tail_reference,
};

#[repr(C)]
struct CodeTail {
    end: usize,
    region_count: usize,
    unwind_bytes: usize,
    function_end: usize,
    stack_bytes: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::release_literal_uses"]
    fn release_literal_uses(uses: &LiteralUses);
    #[link_name = "bootstrap.x64_instruction::finish_tail"]
    fn finish_tail(end: usize, stack_bytes: u32, probe: usize, literals: &LiteralUses, operations: Span, prolog: u8,
        context: *mut NativeLeaf, host: TailHost) -> CodeTail;
    #[link_name = "bootstrap.x64_instruction::emit_map_range"]
    fn emit_map_range(input: MapRangeInput, host: MapRangeHost) -> RangeBodyProduct;
}

#[repr(C)]
struct LeafOutput {
    image: *mut u8,
    unwind: *mut u8,
}

#[repr(C)]
struct CollectiveLeafOutput {
    range: LeafOutput,
    regions: *mut super::Region,
}

#[derive(Default)]
struct NativeLeaf {
    bytes: Vec<u8>,
    unwind: Vec<u8>,
    regions: Vec<super::Region>,
    references: Vec<super::TailReference>,
    reference_fields: Vec<usize>,
}

impl NativeLeaf {
    fn new() -> Self { Self::default() }

    fn storage(&mut self) -> LeafStorage { LeafStorage::new(std::ptr::from_mut(self)) }

    unsafe fn finish(&mut self, facts: CodeTail) -> NativeCode {
        unsafe {
            self.complete(facts, Vec::new(), Vec::new(),
                super::CodeSources::Emitted { operation_ranges: None, function_abi: None })
        }
    }

    unsafe fn complete(
        &mut self, facts: CodeTail, relocations: Vec<Relocation>, calls: Vec<Option<usize>>,
        sources: super::CodeSources,
    ) -> NativeCode {
        unsafe {
            self.bytes.set_len(facts.end);
            self.regions.set_len(facts.region_count);
            self.unwind.set_len(facts.unwind_bytes);
        }
        NativeCode {
            bytes: std::mem::take(&mut self.bytes),
            relocations,
            stack_bytes: facts.stack_bytes,
            calls,
            function_end: facts.function_end,
            unwind: std::mem::take(&mut self.unwind),
            tail_regions: Some(std::mem::take(&mut self.regions)),
            tail_references: Some(std::mem::take(&mut self.references)),
            sources,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LeafStorage {
    context: *mut NativeLeaf,
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize, usize) -> CollectiveLeafOutput,
    references: TailReferenceHost,
}

impl LeafStorage {
    fn new(context: *mut NativeLeaf) -> Self {
        Self { context, reserve: reserve_leaf, references: TAIL_REFERENCE_HOST }
    }
}

unsafe extern "C" fn reserve_leaf(leaf: *mut NativeLeaf, bytes: usize, regions: usize) -> CollectiveLeafOutput {
    let leaf = unsafe { &mut *leaf };
    leaf.bytes.reserve(bytes);
    leaf.unwind.reserve(20);
    leaf.regions.reserve_exact(regions);
    CollectiveLeafOutput {
        range: LeafOutput { image: leaf.bytes.as_mut_ptr(), unwind: leaf.unwind.as_mut_ptr() },
        regions: leaf.regions.as_mut_ptr(),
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
        let mut output = NativeLeaf { bytes: std::mem::take(&mut self.code), ..NativeLeaf::default() };
        let facts = unsafe {
            finish_tail(output.bytes.len(), stack_bytes, self.probe, &self.literals, Span::slice(&self.unwind),
                self.prolog, std::ptr::from_mut(&mut output),
                TailHost { reserve: reserve_tail, references: TAIL_REFERENCE_HOST })
        };
        unsafe {
            output.complete(facts, self.relocations, self.calls, super::CodeSources::Emitted {
                operation_ranges: Some(self.operation_ranges), function_abi: self.function_abi,
            })
        }
    }
    fn reserve_frame(&mut self, code_bytes: usize, operations: usize) -> FrameOutput {
        self.code.reserve(code_bytes);
        self.unwind.reserve(operations);
        FrameOutput {
            code: self.code.as_mut_ptr(), operations: self.unwind.as_mut_ptr(),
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
    tile_scope: u32,
    storage: allocation::FrameSaveLayout,
    data_end: u64,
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
struct TilePhaseView { code: Span, step: Node, live_in: Span, saved: Span }

type MapRangeSlot = *mut std::ffi::c_void;

#[repr(C)]
struct RangeBodyProduct {
    stack_bytes: u32,
    status: ScalarBodyStatus,
    oversized: u32,
}

impl RangeBodyProduct {
    fn finish(self, emitter: Emitter<'_>, oversized: &'static str) -> Result<NativeCode, &'static str> {
        if self.oversized != 0 {
            return Err(oversized);
        }
        self.status.result()?;
        Ok(emitter.finish(self.stack_bytes))
    }
}

#[repr(C)]
struct MapRangeHost {
    emitter: MapRangeSlot,
    plan: *const std::ffi::c_void,
    frame: RangeFrameHost,
    scalar: ScalarHost,
    phase: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TilePhaseView,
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

unsafe extern "C" fn map_range_phase(plan: *const std::ffi::c_void, index: usize) -> TilePhaseView {
    let phases = unsafe { &*plan.cast::<Vec<TilePhase<'_>>>() };
    let phase = &phases[index];
    TilePhaseView {
        code: Span::slice(phase.code),
        step: phase.step.map_or(Node::EMPTY, Node::instruction),
        live_in: Span::slice(&phase.live_in),
        saved: Span::slice(&phase.saved),
    }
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
        frame_layout.storage.end
    };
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
        binding, word, selected, tile_scope: u32::from(tile_scope),
        storage: e.frame.storage, data_end,
    };
    let emitter = std::ptr::from_mut(&mut e).cast();
    let emitted = unsafe {
        emit_map_range(input, MapRangeHost {
            emitter,
            plan: std::ptr::from_ref(&phases).cast(),
            frame: RANGE_FRAME_HOST,
            scalar: ScalarHost::new(emitter),
            phase: map_range_phase,
        })
    };
    emitted.finish(e, "原生 tile 栈帧超过 x64 范围函数 ABI")
}
