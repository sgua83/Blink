//! 仅在读写与跨元素依赖允许时融合同域阶段；phase 保留全域阶段边界。
use crate::ir::*;
use crate::ir::rewrite;
use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void, mem::size_of, ptr};
mod value_flow;
pub(crate) use value_flow::{ReductionInput, prepare as prepare_reduction,
    prepare_cpu as prepare_cpu_reduction, prepare_shader as prepare_shader_reduction};

#[repr(C)]
pub(crate) struct BlockSpan { data: *mut c_void, count: usize, stride: usize }

pub(crate) unsafe extern "C" fn instruction_span(code: *mut Vec<Inst>) -> BlockSpan {
    let code = unsafe { &mut *code };
    BlockSpan { data: code.as_mut_ptr().cast(), count: code.len(), stride: std::mem::size_of::<Inst>() }
}

pub(crate) unsafe extern "C" fn move_code(body: *mut Vec<Inst>, source: *mut Vec<Inst>) {
    let code = std::mem::take(unsafe { &mut *source });
    unsafe { &mut *body }.extend(code);
}

#[repr(C)]
pub(crate) struct InstructionStorage {
    first_code: *mut Vec<Inst>,
    second_code: *mut Vec<Inst>,
    payload: *mut c_void,
    input: *const c_void,
}
// Only exclusive addresses of original owning fields. B has already consumed
// the immutable scalar/tag projection before requesting these physical owners.
pub(crate) unsafe extern "C" fn instruction_storage(instruction: *mut Inst) -> InstructionStorage {
    let kind = unsafe { &mut (*instruction).kind };
    let mut fields = InstructionStorage {
        first_code: ptr::null_mut(), second_code: ptr::null_mut(),
        payload: ptr::null_mut(), input: ptr::null(),
    };
    match kind {
        InstKind::Scope(body) => fields.first_code = body,
        InstKind::If { yes, no, .. } => { fields.first_code = yes; fields.second_code = no; }
        InstKind::Loop { condition, test, body } => {
            fields.first_code = condition;
            fields.second_code = body;
            fields.payload = ptr::from_mut(test).cast();
        }
        InstKind::IntegerDivide { result, divisor, .. } => {
            fields.payload = ptr::from_mut(result).cast();
            fields.input = ptr::from_ref(divisor).cast();
        }
        InstKind::TileCollective(collective) => fields.payload = (collective as *mut TileCollective).cast(),
        _ => {}
    }
    fields
}
#[repr(C)]
struct BindingSpan {
    data: *const usize,
    count: usize,
}

impl From<&[usize]> for BindingSpan {
    fn from(bindings: &[usize]) -> Self {
        Self { data: bindings.as_ptr(), count: bindings.len() }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.stage_fusion::merge_bindings"]
    fn merge_bindings(output: *mut usize, left_count: usize, right: BindingSpan) -> usize;
}

fn union_bindings(left: &mut Vec<usize>, right: Vec<usize>) {
    if right.is_empty() {
        return;
    }
    if left.is_empty() {
        *left = right;
        return;
    }
    let left_count = left.len();
    let total = left_count + right.len();
    left.reserve(right.len());
    let output = left.as_mut_ptr();
    unsafe {
        let start = merge_bindings(output, left_count, right.as_slice().into());
        let count = total - start;
        left.set_len(count);
    }
}

#[repr(C)]
struct WriteEnd {
    end: u32,
    present: u32,
}

struct WriteCursor<'a> {
    regions: &'a BTreeMap<usize, BTreeSet<(u32, u32)>>,
    current: Option<std::collections::btree_set::Range<'a, (u32, u32)>>,
}

unsafe extern "C" fn seek_writes(context: *mut c_void, binding: usize, end: u64) -> WriteEnd {
    let cursor = unsafe { &mut *context.cast::<WriteCursor<'_>>() };
    cursor.current = cursor.regions.get(&binding).map(|regions| match u32::try_from(end) {
        Ok(end) => regions.range(..(end, 0)),
        Err(_) => regions.range(..),
    });
    unsafe { next_write(context) }
}

unsafe extern "C" fn next_write(context: *mut c_void) -> WriteEnd {
    let cursor = unsafe { &mut *context.cast::<WriteCursor<'_>>() };
    match cursor.current.as_mut().and_then(|regions| regions.next_back()) {
        Some(&(_, end)) => WriteEnd { end, present: 1 },
        None => WriteEnd { end: 0, present: 0 },
    }
}

#[repr(C)]
struct StageGuarantee {
    binding: usize,
    start: u64,
    end: u64,
}

impl StageGuarantee {
    fn new(binding: usize, offset: u32, bytes: u32) -> Self {
        let start = u64::from(offset);
        Self { binding, start, end: start + u64::from(bytes) }
    }
}

#[allow(dead_code)] // Passed by bootstrap.stage_fusion.
#[repr(u32)]
enum GuaranteeKind { Prefix, Element }

#[repr(C)]
struct GuaranteeCounts { prefix: usize, element: usize }

#[repr(C)]
struct GuaranteeHost {
    context: *mut c_void,

    field: unsafe extern "C" fn(*const c_void, GuaranteeKind, usize) -> StageGuarantee,
    swap_slots: unsafe extern "C" fn(*mut c_void, GuaranteeKind, usize, usize),
    seek: unsafe extern "C" fn(*mut c_void, usize, u64) -> WriteEnd,
    next: unsafe extern "C" fn(*mut c_void) -> WriteEnd,
}

unsafe extern "C" {
    #[link_name = "bootstrap.stage_fusion::retain_stage_guarantees"]
    fn compact_stage_guarantees(
        writes: *mut c_void, counts: GuaranteeCounts, host: GuaranteeHost,
    ) -> GuaranteeCounts;
}

unsafe extern "C" fn guarantee_field(context: *const c_void, kind: GuaranteeKind, index: usize) -> StageGuarantee {
    let stage = unsafe { &*context.cast::<Stage>() };
    match kind {
        GuaranteeKind::Prefix => {
            let count = stage.prefix_guarantees[index].count;
            StageGuarantee::new(count.binding, count.word, 4)
        }
        GuaranteeKind::Element => match &stage.element_guarantees[index] {
            ElementFact::Range(range) => StageGuarantee::new(range.binding, range.offset, range.scalar.size()),
            ElementFact::Index { binding, offset, .. } => StageGuarantee::new(*binding, *offset, 4),
        },
    }
}

unsafe extern "C" fn swap_guarantees(context: *mut c_void, kind: GuaranteeKind, left: usize, right: usize) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    match kind {
        GuaranteeKind::Prefix => stage.prefix_guarantees.swap(left, right),
        GuaranteeKind::Element => stage.element_guarantees.swap(left, right),
    }
}

fn retain_stage_guarantees(previous: &mut Stage, write_regions: &BTreeMap<usize, BTreeSet<(u32, u32)>>) {
    if write_regions.is_empty()
        || (previous.prefix_guarantees.is_empty() && previous.element_guarantees.is_empty()) {
        return;
    }
    let mut writes = WriteCursor { regions: write_regions, current: None };
    let counts = GuaranteeCounts {
        prefix: previous.prefix_guarantees.len(), element: previous.element_guarantees.len(),
    };
    let host = GuaranteeHost {
        context: ptr::from_mut(previous).cast(), field: guarantee_field, swap_slots: swap_guarantees,
        seek: seek_writes, next: next_write,
    };
    let retained = unsafe { compact_stage_guarantees(ptr::from_mut(&mut writes).cast(), counts, host) };
    previous.prefix_guarantees.truncate(retained.prefix);
    previous.element_guarantees.truncate(retained.element);
}

#[derive(Clone, Copy)]
#[repr(C)]
struct Span { data: *const c_void, count: usize, stride: usize }
impl Span {
    fn of<T>(values: &[T]) -> Self {
        Self { data: values.as_ptr().cast(), count: values.len(), stride: size_of::<T>() }
    }
}
#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Field { binding: usize, word: u32, present: u32 }
impl From<Option<(usize, u32)>> for Field {
    fn from(value: Option<(usize, u32)>) -> Self {
        value.map_or_else(Self::default, |(binding, word)| Self { binding, word, present: 1 })
    }
}
#[repr(C)]
struct StageAccess {
    reads: Span, writes: Span, cross: Span,
    domain: usize, prefix: Field, selection: Field, boundary: u32,
}
unsafe extern "C" fn stage_access(owner: *const c_void) -> StageAccess {
    let stage = unsafe { &*owner.cast::<Stage>() };
    StageAccess {
        reads: Span::of(&stage.reads), writes: Span::of(&stage.writes),
        cross: Span::of(&stage.cross_access), domain: stage.domain,
        prefix: stage.prefix.map(|v| (v.binding, v.word)).into(),
        selection: stage.selection.map(|v| (v.binding, v.word)).into(),
        boundary: u32::from(stage.boundary_before),
    }
}
#[repr(C)]
struct FusionHost {
    ir: crate::ir::dataflow::Host, context: *mut c_void,
    at: unsafe extern "C" fn(*mut c_void, usize) -> *mut c_void,
    access: unsafe extern "C" fn(*const c_void) -> StageAccess,
    swap: unsafe extern "C" fn(*mut c_void, usize, usize),
    truncate: unsafe extern "C" fn(*mut c_void, usize),
    rewrite: rewrite::Host,
    layout: unsafe extern "C" fn(*const c_void, *mut c_void) -> FusionLayout,
    origin: unsafe extern "C" fn(*mut c_void, *mut c_void),
    retain: unsafe extern "C" fn(*mut c_void, *const c_void),
    commit: unsafe extern "C" fn(*mut c_void, usize, usize, usize),
    joined: unsafe extern "C" fn(*mut c_void, usize),
}
#[repr(C)]
struct FusionOffsets { registers: usize, locals: usize }
#[repr(C)]
struct FusionLayout { code: rewrite::Span, offsets: FusionOffsets }
#[repr(C)]
struct ProgramHost {
    fusion: FusionHost,
    batch: unsafe extern "C" fn(*mut c_void, u32) -> u32,
    removed: unsafe extern "C" fn(*mut c_void, usize),
    boundary: unsafe extern "C" fn(*mut c_void, usize),
    origin: unsafe extern "C" fn(*mut c_void),
}
#[repr(C)]
struct Values { project: *mut c_void, identity: *mut c_void, combine: *mut c_void }
#[derive(Clone, Copy)]
#[repr(C)]
struct ValueHost {
    flow: unsafe extern "C" fn(*mut c_void),
    eliminate: unsafe extern "C" fn(*mut c_void),
    compact: unsafe extern "C" fn(*mut c_void),
}
const VALUE_HOST: ValueHost = ValueHost { flow: value_flow, eliminate: value_eliminate, compact: value_compact };
#[repr(C)]
struct SelectionInput { registers: Span, local_count: usize, domain: usize }
#[repr(C)]
struct StageCode { code: *mut c_void, input: SelectionInput, tiles: Span }
#[repr(C)]
pub(crate) struct SelectionTail { code: Span, capacity: usize }
#[repr(C)]
struct SelectionValue { slot: usize, destination: Reg, yes: Reg, no: Reg }
#[repr(C)]
struct SelectionHost {
    ir: crate::ir::dataflow::Host,
    block: unsafe extern "C" fn(*mut Vec<Inst>) -> BlockSpan,
    storage: unsafe extern "C" fn(*mut Inst) -> InstructionStorage,
    start: unsafe extern "C" fn(*mut c_void, usize) -> SelectionTail,
    keep: unsafe extern "C" fn(*mut c_void, *mut Inst),
    emit: unsafe extern "C" fn(*mut c_void, Reg, SelectionValue),
    discard: unsafe extern "C" fn(*mut Inst, usize),
    empty: unsafe extern "C" fn(*mut Vec<Inst>),
    release: unsafe extern "C" fn(SelectionTail),
}
const SELECTION_HOST: SelectionHost = SelectionHost {
    ir: crate::ir::dataflow::HOST,
    block: instruction_span,
    storage: instruction_storage,
    start: selection_start,
    keep: selection_keep,
    emit: selection_emit,
    discard: discard_instructions,
    empty: empty_arm,
    release: selection_release,
};

#[repr(C)]
struct StageHost {
    ir: crate::ir::dataflow::Host, context: *mut c_void, values: ValueHost,
    custom: unsafe extern "C" fn(*mut c_void) -> Values,
    flow: unsafe extern "C" fn(*mut c_void),
    eliminate: unsafe extern "C" fn(*mut c_void),
    tile_layout: crate::ir::dataflow::StorageLayout,
    swap_root: unsafe extern "C" fn(*mut Vec<Inst>, usize, usize),
    resize_root: unsafe extern "C" fn(*mut Vec<Inst>, usize),
    trim_publication: unsafe extern "C" fn(*mut Inst, usize),
    rewrite: rewrite::Host,
    select_source: unsafe extern "C" fn(*mut c_void) -> StageCode,
    selection: SelectionHost,
    bindings: unsafe extern "C" fn(*mut c_void, Span),
    compact: unsafe extern "C" fn(*mut c_void),
}
#[repr(C)]
struct MapInput {
    code: Span, tiles: Span, prefix: Field, selection: Field,
    output: *mut c_void, append: unsafe extern "C" fn(*mut c_void, usize, bool),
    cross: *mut usize, cross_count: usize,
}
unsafe extern "C" {
    #[link_name = "bootstrap.ir_pipeline::optimize_program"] fn b_program(count: usize, host: ProgramHost);
    #[link_name = "bootstrap.ir_pipeline::optimize_stage"] fn b_stage(host: StageHost, has_tiles: u32);
    #[link_name = "bootstrap.ir_pipeline::optimize_value"] fn b_value(value: *mut c_void, host: ValueHost);
    #[link_name = "bootstrap.ir_pipeline::optimize_bindings"]
    fn b_bindings(input: MapInput, ir: crate::ir::dataflow::Host, words: Span) -> usize;
}

struct ProgramState<'a> {
    program: &'a mut Program,
    worker: &'a crate::compiler::Worker,
    joined: Vec<usize>,
    removed: Vec<OperationOrigin>,
    error: Option<std::io::Error>,
}
pub fn optimize(program: &mut Program, worker: &crate::compiler::Worker) -> std::io::Result<()> {
    let count = program.stages.len();
    let mut state = ProgramState {
        program, worker, joined: Vec::new(), removed: Vec::new(), error: None,
    };
    let host = ProgramHost {
        fusion: FusionHost {
            ir: crate::ir::dataflow::HOST, context: ptr::from_mut(&mut state).cast(),
            at: stage_at, access: stage_access, swap: swap_stages, truncate: truncate_stages,
            rewrite: rewrite::HOST, layout: fusion_layout, origin: fusion_origin,
            retain: fusion_retain, commit: fusion_commit, joined,
        },
        batch, removed: removed_stage, boundary: carry_boundary, origin,
    };
    unsafe { b_program(count, host); }
    state.error.map_or(Ok(()), Err)
}
unsafe extern "C" fn stage_at(context: *mut c_void, index: usize) -> *mut c_void {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    // A synchronous B step uses the slot until movement or truncation of the table.
    unsafe { state.program.stages.as_mut_ptr().add(index).cast() }
}
unsafe extern "C" fn swap_stages(context: *mut c_void, first: usize, second: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    state.program.stages.swap(first, second);
}
unsafe extern "C" fn truncate_stages(context: *mut c_void, count: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    state.program.stages.truncate(count);
}
unsafe extern "C" fn fusion_layout(previous: *const c_void, current: *mut c_void) -> FusionLayout {
    let previous = unsafe { &*previous.cast::<Stage>() };
    let current = unsafe { &mut *current.cast::<Stage>() };
    FusionLayout {
        code: rewrite::Span::slice(&mut current.code),
        offsets: FusionOffsets {
            registers: previous.registers.len(),
            locals: previous.locals.last_key_value().map_or(0, |(&end, _)| end),
        },
    }
}
unsafe extern "C" fn fusion_origin(previous: *mut c_void, current: *mut c_void) {
    let previous = unsafe { &mut *previous.cast::<Stage>() };
    let stage = unsafe { &mut *current.cast::<Stage>() };
    let following = OperationOrigin {
        source_site: stage.operation_source.take(), generated_origin: stage.generated_origin.take(),
    };
    if let Some(GenerationAnchor::StageFusion { stages }) = previous.generated_origin.as_mut()
        .and_then(std::sync::Arc::get_mut).and_then(|origin| origin.trigger.as_mut())
    {
        stages.push(following);
    } else {
        let retained = OperationOrigin {
            source_site: previous.operation_source.clone(), generated_origin: previous.generated_origin.take(),
        };
        previous.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
            reason: GenerationReason::StageFusion,
            trigger: Some(GenerationAnchor::StageFusion { stages: vec![retained, following] }),
        }));
    }
}
unsafe extern "C" fn fusion_retain(previous: *mut c_void, current: *const c_void) {
    let previous = unsafe { &mut *previous.cast::<Stage>() };
    let stage = unsafe { &*current.cast::<Stage>() };
    retain_stage_guarantees(previous, &stage.write_regions);
}
unsafe extern "C" fn fusion_commit(context: *mut c_void, target: usize, source: usize, local: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    let (retained, following) = state.program.stages.split_at_mut(source);
    let previous = &mut retained[target];
    let stage = &mut following[0];
    previous.registers.extend(std::mem::take(&mut stage.registers));
    previous.locals.extend(std::mem::take(&mut stage.locals).into_iter().map(|(end, ty)| (end + local, ty)));
    previous.code.extend(std::mem::take(&mut stage.code));
    union_bindings(&mut previous.reads, std::mem::take(&mut stage.reads));
    union_bindings(&mut previous.writes, std::mem::take(&mut stage.writes));
    previous.prefix_guarantees.extend(std::mem::take(&mut stage.prefix_guarantees));
    previous.element_guarantees.extend(std::mem::take(&mut stage.element_guarantees));
    for (binding, written) in std::mem::take(&mut stage.write_regions) {
        previous.write_regions.entry(binding).or_default().extend(written);
    }
    union_bindings(&mut previous.cross_access, std::mem::take(&mut stage.cross_access));
}
unsafe extern "C" fn joined(context: *mut c_void, index: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    state.joined.push(index);
}
unsafe extern "C" fn batch(context: *mut c_void, joined_only: u32) -> u32 {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    let mut stages = state.program.stages.iter_mut();
    let optimize = |_: &mut (), stage: &mut Stage| {
        run_stage(stage);
        Ok::<_, std::convert::Infallible>(())
    };
    let result = if joined_only == 0 {
        crate::parallel::try_map(state.worker, stages, |_| (), optimize)
    } else {
        let mut next = 0;
        let joined = std::mem::take(&mut state.joined).into_iter().map(move |index| {
            let stage = stages.nth(index - next).unwrap();
            next = index + 1;
            stage
        });
        crate::parallel::try_map(state.worker, joined, |_| (), optimize)
    };
    match result {
        Ok(_) => 1,
        Err(crate::parallel::Error::Resource(error)) => { state.error = Some(error); 0 }
        Err(crate::parallel::Error::Work(error)) => match error {},
    }
}
unsafe extern "C" fn removed_stage(context: *mut c_void, index: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    let stage = &mut state.program.stages[index];
    state.removed.push(OperationOrigin {
        source_site: stage.operation_source.take(), generated_origin: stage.generated_origin.take(),
    });
}
unsafe extern "C" fn carry_boundary(context: *mut c_void, index: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    state.program.stages[index].boundary_before = true;
}
unsafe extern "C" fn origin(context: *mut c_void) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    let retained = state.program.generated_origin.take();
    state.program.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
        reason: GenerationReason::EmptyMapRemoval,
        trigger: Some(GenerationAnchor::EmptyMapRemoval { retained, stages: std::mem::take(&mut state.removed) }),
    }));
}
fn run_stage(stage: &mut Stage) {
    let has_tiles = u32::from(!stage.tiles.is_empty());
    unsafe { b_stage(StageHost {
        ir: crate::ir::dataflow::HOST, context: ptr::from_mut(stage).cast(), values: VALUE_HOST,
        custom, flow: stage_flow, eliminate: stage_eliminate,
        tile_layout: crate::ir::dataflow::StorageLayout::READS,
        swap_root, resize_root, trim_publication, rewrite: rewrite::HOST,
        select_source: selection_source, selection: SELECTION_HOST, bindings: bindings_map, compact: stage_compact,
    }, has_tiles); }
}
unsafe extern "C" fn custom(context: *mut c_void) -> Values {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    match &mut stage.operation {
        Operation::CustomReduce(value)
        | Operation::CustomScan(CustomScan { values: value, .. })
        | Operation::CustomSegmentedReduce(CustomSegmentedReduction { values: value, .. }) => Values {
            project: value.project.as_mut().map_or(ptr::null_mut(), |v| ptr::from_mut(v).cast()),
            identity: ptr::from_mut(&mut value.identity).cast(), combine: ptr::from_mut(&mut value.combine).cast(),
        },
        _ => Values { project: ptr::null_mut(), identity: ptr::null_mut(), combine: ptr::null_mut() },
    }
}
unsafe extern "C" fn stage_flow(context: *mut c_void) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    value_flow::run(&mut stage.code, &stage.registers);
}
#[repr(u32)]
enum RemovalKind { Values, Division, DirectWrite, IndexedWrite }
#[repr(u32)]
enum DivisionChoice { Quotient = 1, Remainder, Both }
#[repr(C)]
struct Removal { kind: RemovalKind, value: Reg, index: Reg, length: usize, word: usize }
#[repr(C)]
struct CollectiveRows { rows: BlockSpan, register_offset: usize }

#[repr(C)]
struct EliminateHost {
    ir: crate::ir::dataflow::Host,
    storage: unsafe extern "C" fn(*mut Inst) -> InstructionStorage,
    read_block: unsafe extern "C" fn(*mut Vec<Inst>) -> BlockSpan,
    discard_prefix: unsafe extern "C" fn(*mut Vec<Inst>, usize),
    record: unsafe extern "C" fn(*mut EliminateContext<'_>, *const Inst, Removal),
    prune_division: unsafe extern "C" fn(*mut Inst, *mut IntegerDivisionResult, DivisionChoice, Reg, Reg),
    collective_rows: unsafe extern "C" fn(*mut TileCollective) -> CollectiveRows,
    resize_collective: unsafe extern "C" fn(*mut TileCollective, usize),
}
struct EliminateContext<'a> { registers: &'a [Scalar], removed: &'a mut Vec<EliminatedOperation> }
unsafe extern "C" {
    #[link_name = "bootstrap.dead_values::eliminate_values"]
    fn eliminate_values(code: *mut Vec<Inst>, roots: Span, context: &mut EliminateContext<'_>, host: EliminateHost);
}

unsafe extern "C" fn record(context: *mut EliminateContext<'_>, instruction: *const Inst, removal: Removal) {
    let context = unsafe { &mut *context }; let inst = unsafe { &*instruction };
    let origin = OperationOrigin::from_instruction(inst);
    let operation = match removal.kind {
        RemovalKind::Values | RemovalKind::Division => {
            let mut result_types = Vec::new();
            let mut integer_division_results = None;
            crate::ir::dataflow::result_origins(inst, |reg, role| {
                result_types.push(context.registers[reg]);
                if let Some(role) = role.division() {
                    integer_division_results.get_or_insert_with(Vec::new).push(role);
                }
            });
            EliminatedOperation::ValueResults { result_types, integer_division_results, origin }
        }
        RemovalKind::DirectWrite => EliminatedOperation::DirectPrivateWrite { scalar: context.registers[removal.value], origin },
        RemovalKind::IndexedWrite => EliminatedOperation::IndexedPrivateWrite { component_count: removal.length,
            index_type: context.registers[removal.index], byte_offset: removal.word as u32,
            scalar: context.registers[removal.value], origin },
    };
    context.removed.push(operation);
}
unsafe extern "C" fn prune_division(instruction: *mut Inst, result: *mut IntegerDivisionResult,
    choice: DivisionChoice, quotient: Reg, remainder: Reg) {
    let original = unsafe { *result };
    let retained = match choice {
        DivisionChoice::Quotient => IntegerDivisionResult::Quotient(quotient),
        DivisionChoice::Remainder => IntegerDivisionResult::Remainder(remainder),
        DivisionChoice::Both => IntegerDivisionResult::Both { quotient, remainder },
    };
    unsafe { *result = retained };
    let inst = unsafe { &mut *instruction }; let origin = OperationOrigin::from_instruction(inst);
    inst.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
        reason: GenerationReason::IntegerDivisionResultPrune,
        trigger: Some(GenerationAnchor::IntegerDivisionResultPrune { retained: origin,
            input_results: original.outputs().map(|(result, _)| result).collect(),
            output_results: retained.outputs().map(|(result, _)| result).collect() }),
    }));
}
unsafe extern "C" fn collective_rows(collective: *mut TileCollective) -> CollectiveRows {
    let rows = &mut unsafe { &mut *collective }.results;
    CollectiveRows {
        rows: BlockSpan { data: rows.as_mut_ptr().cast(), count: rows.len(), stride: size_of::<(u32, Reg)>() },
        register_offset: std::mem::offset_of!((u32, Reg), 1),
    }
}

unsafe extern "C" fn resize_collective(collective: *mut TileCollective, count: usize) {
    unsafe { &mut *collective }.results.truncate(count);
}

const ELIMINATE_HOST: EliminateHost = EliminateHost {
    ir: crate::ir::dataflow::HOST, storage: instruction_storage, read_block: instruction_span,
    discard_prefix, record, prune_division, collective_rows, resize_collective,
};

unsafe extern "C" fn discard_prefix(code: *mut Vec<Inst>, count: usize) {
    drop(unsafe { &mut *code }.drain(..count));
}
fn eliminate(code: &mut Vec<Inst>, outputs: &[Reg], registers: &[Scalar]) -> Vec<EliminatedOperation> {
    let mut removed = Vec::new();
    let mut context = EliminateContext { registers, removed: &mut removed };
    unsafe { eliminate_values(code, Span::of(outputs), &mut context, ELIMINATE_HOST); }
    removed
}

unsafe extern "C" fn stage_eliminate(context: *mut c_void) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    let removed = eliminate(&mut stage.code, &[], &stage.registers);
    GeneratedOrigin::eliminated_operations(&mut stage.generated_origin, removed);
}
unsafe extern "C" fn swap_root(code: *mut Vec<Inst>, from: usize, to: usize) {
    unsafe { &mut *code }.swap(from, to);
}
unsafe extern "C" fn resize_root(code: *mut Vec<Inst>, count: usize) {
    unsafe { &mut *code }.truncate(count);
}
unsafe extern "C" fn trim_publication(inst: *mut Inst, count: usize) {
    if let InstKind::TilePublish(publication) = &mut unsafe { &mut *inst }.kind {
        publication.values.truncate(count);
    }
}

unsafe extern "C" fn selection_source(context: *mut c_void) -> StageCode {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    StageCode {
        code: ptr::from_mut(&mut stage.code).cast(),
        tiles: Span::of(&stage.tiles),
        input: SelectionInput {
            registers: Span::of(&stage.registers),
            local_count: stage.locals.last_key_value().map_or(0, |(&end, _)| end),
            domain: stage.domain,
        },
    }
}

pub(crate) unsafe extern "C" fn selection_start(owner: *mut c_void, prefix: usize) -> SelectionTail {
    let output = unsafe { &mut *owner.cast::<Vec<Inst>>() };
    let mut original = std::mem::ManuallyDrop::new(std::mem::take(output));
    let code = Span { data: original.as_mut_ptr().cast(), count: original.len(), stride: size_of::<Inst>() };
    output.reserve(prefix);
    unsafe {
        ptr::copy_nonoverlapping(code.data.cast::<Inst>(), output.as_mut_ptr(), prefix);
        output.set_len(prefix);
    }
    // B moves or discards the remaining slots before releasing this allocation.
    SelectionTail { code, capacity: original.capacity() }
}

pub(crate) unsafe extern "C" fn selection_keep(owner: *mut c_void, instruction: *mut Inst) {
    unsafe { (&mut *owner.cast::<Vec<Inst>>()).push(instruction.read()); }
}

unsafe extern "C" fn selection_emit(owner: *mut c_void, condition: Reg, value: SelectionValue) {
    let output = unsafe { &mut *owner.cast::<Vec<Inst>>() };
    output.push(Inst::new(InstKind::Select {
        dst: value.destination,
        condition,
        a: value.yes,
        b: value.no,
    }));
    output.push(Inst::new(InstKind::StoreLocal(value.slot, value.destination)));
}

unsafe extern "C" fn discard_instructions(first: *mut Inst, count: usize) {
    unsafe { ptr::drop_in_place(ptr::slice_from_raw_parts_mut(first, count)); }
}

unsafe extern "C" fn empty_arm(arm: *mut Vec<Inst>) {
    // B has already moved or released every original arm slot.
    unsafe { (&mut *arm).set_len(0); }
}

pub(crate) unsafe extern "C" fn selection_release(tail: SelectionTail) {
    unsafe { drop(Vec::from_raw_parts(tail.code.data.cast_mut().cast::<Inst>(), 0, tail.capacity)); }
}

struct BindingOutput<'a> {
    reads: &'a mut Vec<usize>,
    writes: &'a mut Vec<usize>,
}
unsafe extern "C" fn append_binding(context: *mut c_void, binding: usize, write: bool) {
    let output = unsafe { &mut *context.cast::<BindingOutput<'_>>() };
    if write {
        output.writes.push(binding);
    } else {
        output.reads.push(binding);
    }
}
unsafe extern "C" fn bindings_map(context: *mut c_void, words: Span) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    stage.reads.clear();
    stage.writes.clear();
    let mut output = BindingOutput { reads: &mut stage.reads, writes: &mut stage.writes };
    let input = MapInput {
        code: Span::of(&stage.code), tiles: Span::of(&stage.tiles),
        prefix: stage.prefix.map(|v| (v.binding, v.word)).into(),
        selection: stage.selection.map(|v| (v.binding, v.word)).into(),
        output: ptr::from_mut(&mut output).cast(), append: append_binding,
        cross: stage.cross_access.as_mut_ptr(), cross_count: stage.cross_access.len(),
    };
    let cross = unsafe { b_bindings(input, crate::ir::dataflow::HOST, words) };
    stage.cross_access.truncate(cross);
    stage.write_regions.retain(|binding, _| stage.writes.binary_search(binding).is_ok());
}
unsafe extern "C" fn stage_compact(context: *mut c_void) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    rewrite::compact_slots(&mut stage.code, &mut stage.registers, &mut stage.locals, &mut [], &mut []);
}
pub(crate) fn value_code(value: &mut ValueCode) { unsafe { b_value(ptr::from_mut(value).cast(), VALUE_HOST); } }
unsafe extern "C" fn value_flow(context: *mut c_void) {
    value_flow::run_value(unsafe { &mut *context.cast::<ValueCode>() });
}
unsafe extern "C" fn value_eliminate(context: *mut c_void) {
    let value = unsafe { &mut *context.cast::<ValueCode>() };
    let removed = eliminate(&mut value.code, &value.outputs, &value.registers);
    GeneratedOrigin::eliminated_operations(&mut value.generated_origin, removed);
}
unsafe extern "C" fn value_compact(context: *mut c_void) {
    let value = unsafe { &mut *context.cast::<ValueCode>() };
    rewrite::compact_slots(&mut value.code, &mut value.registers, &mut value.locals, &mut value.inputs, &mut value.outputs);
}
