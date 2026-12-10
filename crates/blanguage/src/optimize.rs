//! 仅在读写与跨元素依赖允许时融合同域阶段；phase 保留全域阶段边界。
use crate::ir::*;
use crate::ir::rewrite;
use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void, mem::{offset_of, size_of}, ptr};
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

unsafe extern "C" fn truncate_code(code: *mut Vec<Inst>, count: usize) {
    unsafe { &mut *code }.truncate(count);
}

unsafe extern "C" fn set_code_len(code: *mut Vec<Inst>, count: usize) {
    unsafe { (*code).set_len(count); }
}

#[repr(C)]
pub(crate) struct InstructionStorage {
    first_code: *mut Vec<Inst>,
    second_code: *mut Vec<Inst>,
    payload: *mut c_void,
}
// Only exclusive addresses of original owning fields. B has already consumed
// the immutable scalar/tag projection before requesting these physical owners.
pub(crate) unsafe extern "C" fn instruction_storage(instruction: *mut Inst) -> InstructionStorage {
    let kind = unsafe { &mut (*instruction).kind };
    let mut fields = InstructionStorage {
        first_code: ptr::null_mut(), second_code: ptr::null_mut(),
        payload: ptr::null_mut(),
    };
    match kind {
        InstKind::Scope(body) => fields.first_code = body,
        InstKind::If { yes, no, .. } => { fields.first_code = yes; fields.second_code = no; }
        InstKind::Loop { condition, test, body } => {
            fields.first_code = condition;
            fields.second_code = body;
            fields.payload = ptr::from_mut(test).cast();
        }
        InstKind::IntegerDivide { result, .. } => fields.payload = ptr::from_mut(result).cast(),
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
    field: unsafe extern "C" fn(*const c_void, GuaranteeKind) -> StageGuarantee,
    seek: unsafe extern "C" fn(*mut c_void, usize, u64) -> WriteEnd,
    next: unsafe extern "C" fn(*mut c_void) -> WriteEnd,
}

unsafe extern "C" {
    #[link_name = "bootstrap.stage_fusion::retain_stage_guarantees"]
    fn compact_stage_guarantees(
        writes: *mut c_void, prefix: BlockSpan, element: BlockSpan, host: GuaranteeHost,
    ) -> GuaranteeCounts;
}

unsafe extern "C" fn guarantee_field(row: *const c_void, kind: GuaranteeKind) -> StageGuarantee {
    match kind {
        GuaranteeKind::Prefix => {
            let count = unsafe { &*row.cast::<PrefixRelation>() }.count;
            StageGuarantee::new(count.binding, count.word, 4)
        }
        GuaranteeKind::Element => match unsafe { &*row.cast::<ElementFact>() } {
            ElementFact::Range(range) => StageGuarantee::new(range.binding, range.offset, range.scalar.size()),
            ElementFact::Index { binding, offset, .. } => StageGuarantee::new(*binding, *offset, 4),
        },
    }
}

fn retain_stage_guarantees(previous: &mut Stage, write_regions: &BTreeMap<usize, BTreeSet<(u32, u32)>>) {
    if write_regions.is_empty()
        || (previous.prefix_guarantees.is_empty() && previous.element_guarantees.is_empty()) {
        return;
    }
    let mut writes = WriteCursor { regions: write_regions, current: None };
    let prefix = BlockSpan {
        data: previous.prefix_guarantees.as_mut_ptr().cast(),
        count: previous.prefix_guarantees.len(),
        stride: size_of::<PrefixRelation>(),
    };
    let element = BlockSpan {
        data: previous.element_guarantees.as_mut_ptr().cast(),
        count: previous.element_guarantees.len(),
        stride: size_of::<ElementFact>(),
    };
    let host = GuaranteeHost { field: guarantee_field, seek: seek_writes, next: next_write };
    let retained = unsafe { compact_stage_guarantees(ptr::from_mut(&mut writes).cast(), prefix, element, host) };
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
    access: unsafe extern "C" fn(*const c_void) -> StageAccess,
    truncate: unsafe extern "C" fn(*mut c_void, usize),
    rewrite: rewrite::Host,
    layout: unsafe extern "C" fn(*const c_void, *mut c_void) -> FusionLayout,
    commit: unsafe extern "C" fn(*mut c_void, usize, usize, usize),
}
#[repr(C)]
struct FusionOffsets { registers: usize, locals: usize }
#[repr(C)]
struct FusionLayout { code: rewrite::Span, offsets: FusionOffsets }
#[repr(C)]
struct ProgramHost {
    fusion: FusionHost,
    boundary_offset: usize,
    batch: unsafe extern "C" fn(*mut c_void, u32, Span) -> u32,
    removed: unsafe extern "C" fn(*mut c_void, usize),
    origin: unsafe extern "C" fn(*mut c_void),
}
#[repr(C)]
struct Values { project: *mut c_void, identity: *mut c_void, combine: *mut c_void }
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
    block: unsafe extern "C" fn(*mut Vec<Inst>) -> BlockSpan,
    storage: unsafe extern "C" fn(*mut Inst) -> InstructionStorage,
    start: unsafe extern "C" fn(*mut c_void, usize) -> SelectionTail,
    keep: unsafe extern "C" fn(*mut c_void, *mut Inst),
    emit: unsafe extern "C" fn(*mut c_void, Reg, SelectionValue),
    discard: unsafe extern "C" fn(*mut Inst, usize),
    set_len: unsafe extern "C" fn(*mut Vec<Inst>, usize),
    release: unsafe extern "C" fn(SelectionTail),
}
const SELECTION_HOST: SelectionHost = SelectionHost {
    block: instruction_span,
    storage: instruction_storage,
    start: selection_start,
    keep: selection_keep,
    emit: selection_emit,
    discard: discard_instructions,
    set_len: set_code_len,
    release: selection_release,
};

#[repr(C)]
struct StageHost {
    ir: crate::ir::dataflow::Host, context: *mut c_void,
    custom: unsafe extern "C" fn(*mut c_void) -> Values,
    optimize_value: unsafe extern "C" fn(*mut c_void),
    flow: unsafe extern "C" fn(*mut c_void),
    eliminate: unsafe extern "C" fn(*mut c_void),
    resize_root: unsafe extern "C" fn(*mut Vec<Inst>, usize),
    trim_publication: unsafe extern "C" fn(*mut Inst, usize),
    rewrite: rewrite::Host,
    select_source: unsafe extern "C" fn(*mut c_void) -> StageCode,
    selection: SelectionHost,
    access: unsafe extern "C" fn(*const c_void) -> StageAccess,
    commit_bindings: unsafe extern "C" fn(*mut c_void, Span, Span, Span),
    compact: unsafe extern "C" fn(*mut c_void),
}
unsafe extern "C" {
    #[link_name = "bootstrap.ir_pipeline::optimize_program"] fn b_program(stages: BlockSpan, host: ProgramHost);
    #[link_name = "bootstrap.ir_pipeline::optimize_stage"] fn b_stage(host: StageHost, has_tiles: u32);
}

struct ProgramState<'a> {
    program: &'a mut Program,
    worker: &'a crate::compiler::Worker,
    removed: Vec<OperationOrigin>,
    error: Option<std::io::Error>,
}
pub fn optimize(program: &mut Program, worker: &crate::compiler::Worker) -> std::io::Result<()> {
    let stages = BlockSpan {
        data: program.stages.as_mut_ptr().cast(),
        count: program.stages.len(),
        stride: size_of::<Stage>(),
    };
    let mut state = ProgramState { program, worker, removed: Vec::new(), error: None };
    let host = ProgramHost {
        fusion: FusionHost {
            ir: crate::ir::dataflow::HOST, context: ptr::from_mut(&mut state).cast(),
            access: stage_access, truncate: truncate_stages,
            rewrite: rewrite::HOST, layout: fusion_layout, commit: fusion_commit,
        },
        boundary_offset: offset_of!(Stage, boundary_before),
        batch, removed: removed_stage, origin,
    };
    unsafe { b_program(stages, host); }
    state.error.map_or(Ok(()), Err)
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
unsafe extern "C" fn fusion_commit(context: *mut c_void, target: usize, source: usize, local: usize) {
    let state = unsafe { &mut *context.cast::<ProgramState<'_>>() };
    let (retained, following) = state.program.stages.split_at_mut(source);
    let previous = &mut retained[target];
    let stage = &mut following[0];
    let next_origin = OperationOrigin {
        source_site: stage.operation_source.take(), generated_origin: stage.generated_origin.take(),
    };
    if let Some(GenerationAnchor::StageFusion { stages }) = previous.generated_origin.as_mut()
        .and_then(std::sync::Arc::get_mut).and_then(|origin| origin.trigger.as_mut())
    {
        stages.push(next_origin);
    } else {
        let kept_origin = OperationOrigin {
            source_site: previous.operation_source.clone(), generated_origin: previous.generated_origin.take(),
        };
        previous.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
            reason: GenerationReason::StageFusion,
            trigger: Some(GenerationAnchor::StageFusion { stages: vec![kept_origin, next_origin] }),
        }));
    }
    retain_stage_guarantees(previous, &stage.write_regions);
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
unsafe extern "C" fn batch(context: *mut c_void, joined_only: u32, joined: Span) -> u32 {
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
        let indices = unsafe { std::slice::from_raw_parts(joined.data.cast::<usize>(), joined.count) };
        let selected = indices.iter().copied().map(move |index| {
            let stage = stages.nth(index - next).unwrap();
            next = index + 1;
            stage
        });
        crate::parallel::try_map(state.worker, selected, |_| (), optimize)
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
        ir: crate::ir::dataflow::HOST, context: ptr::from_mut(stage).cast(),
        custom, optimize_value: optimize_value_code, flow: stage_flow, eliminate: stage_eliminate,
        resize_root: truncate_code, trim_publication, rewrite: rewrite::HOST,
        select_source: selection_source, selection: SELECTION_HOST,
        access: stage_access, commit_bindings, compact: stage_compact,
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
    prune_origin: unsafe extern "C" fn(*mut Inst, u32, u32),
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
unsafe extern "C" fn prune_origin(instruction: *mut Inst, original: u32, retained: u32) {
    let roles = |mask: u32| {
        [IntegerDivisionOp::Quotient, IntegerDivisionOp::Remainder].into_iter().enumerate()
            .filter_map(|(index, role)| (mask & (1u32 << index) != 0).then_some(role))
            .collect()
    };
    let instruction = unsafe { &mut *instruction };
    let origin = OperationOrigin::from_instruction(instruction);
    instruction.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
        reason: GenerationReason::IntegerDivisionResultPrune,
        trigger: Some(GenerationAnchor::IntegerDivisionResultPrune {
            retained: origin, input_results: roles(original), output_results: roles(retained),
        }),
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
    discard_prefix, record, prune_origin, collective_rows, resize_collective,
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

pub(crate) unsafe extern "C" fn selection_release(tail: SelectionTail) {
    unsafe { drop(Vec::from_raw_parts(tail.code.data.cast_mut().cast::<Inst>(), 0, tail.capacity)); }
}

unsafe extern "C" fn commit_bindings(context: *mut c_void, reads: Span, writes: Span, cross: Span) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    stage.reads.clear();
    stage.reads.extend_from_slice(unsafe { std::slice::from_raw_parts(reads.data.cast(), reads.count) });
    stage.writes.clear();
    stage.writes.extend_from_slice(unsafe { std::slice::from_raw_parts(writes.data.cast(), writes.count) });
    stage.cross_access.clear();
    stage.cross_access.extend_from_slice(unsafe { std::slice::from_raw_parts(cross.data.cast(), cross.count) });
    stage.write_regions.retain(|binding, _| stage.writes.binary_search(binding).is_ok());
}
unsafe extern "C" fn stage_compact(context: *mut c_void) {
    let stage = unsafe { &mut *context.cast::<Stage>() };
    rewrite::compact_slots(&mut stage.code, &mut stage.registers, &mut stage.locals, &mut [], &mut []);
}
pub(crate) fn value_code(value: &mut ValueCode) {
    value_flow::run_value(value);
    let removed = eliminate(&mut value.code, &value.outputs, &value.registers);
    GeneratedOrigin::eliminated_operations(&mut value.generated_origin, removed);
    rewrite::compact_slots(&mut value.code, &mut value.registers, &mut value.locals, &mut value.inputs, &mut value.outputs);
}
unsafe extern "C" fn optimize_value_code(context: *mut c_void) {
    value_code(unsafe { &mut *context.cast::<ValueCode>() });
}

mod value_flow {
    use super::*;
    use crate::ir::{dataflow::{self, ResultRole, Span}, rewrite};
    use std::{ffi::c_void, mem::{size_of, MaybeUninit}, ptr, sync::Arc};

    #[repr(u32)]
    #[derive(Clone, Copy)]
    enum ReuseKind { Expression, LocalRead, IndexedStoreRead, IndexedRead }

    #[repr(C)]
    struct OriginRow {
        result: Reg,
        kind: ReuseKind,
        pending: u32,
        role: ResultRole,
        paired: u32,
        read: MaybeUninit<OperationOrigin>,
        store: MaybeUninit<OperationOrigin>,
    }

    #[repr(C)]
    struct ResultLocation { index: usize, count: usize, role: ResultRole }

    #[derive(Default)]
    struct Origins {
        expressions: Vec<ExpressionReuse>,
        local_reads: Vec<LocalReadForward>,
        indexed_stores: Vec<IndexedStoreReadForward>,
        indexed_reads: Vec<OperationOrigin>,
    }
    unsafe extern "C" fn collect_origin(context: *mut c_void, row: *mut OriginRow, result: ResultLocation) {
        let state = unsafe { &mut *context.cast::<Origins>() };
        let row = unsafe { &*row };
        let origin = unsafe { row.read.assume_init_read() };
        match row.kind {
            ReuseKind::Expression => state.expressions.push(ExpressionReuse {
                result: row.role.reuse(), paired_input: row.paired != 0, origin,
            }),
            ReuseKind::LocalRead => state.local_reads.push(LocalReadForward {
                result_index: result.index, result_count: result.count, result: result.role.reuse(), origin,
            }),
            ReuseKind::IndexedStoreRead => state.indexed_stores.push(IndexedStoreReadForward {
                result_index: result.index, result_count: result.count, result: result.role.reuse(),
                store: unsafe { row.store.assume_init_read() }, read: origin,
            }),
            ReuseKind::IndexedRead => state.indexed_reads.push(origin),
        }
    }

    unsafe extern "C" fn attach_origin(context: *mut c_void, inst: *mut Inst, kind: ReuseKind) {
        let origins = unsafe { &mut *context.cast::<Origins>() };
        let inst = unsafe { &mut *inst };
        let retained = OperationOrigin {
            source_site: inst.source_site.clone(),
            generated_origin: inst.generated_origin.take(),
        };
        let (reason, anchor) = match kind {
            ReuseKind::Expression => (
                GenerationReason::ExpressionReuse,
                GenerationAnchor::ExpressionReuse { retained, reused: std::mem::take(&mut origins.expressions) },
            ),
            ReuseKind::LocalRead => (
                GenerationReason::LocalReadForward,
                GenerationAnchor::LocalReadForward { retained, reads: std::mem::take(&mut origins.local_reads) },
            ),
            ReuseKind::IndexedStoreRead => (
                GenerationReason::IndexedStoreReadForward,
                GenerationAnchor::IndexedStoreReadForward { retained, reads: std::mem::take(&mut origins.indexed_stores) },
            ),
            ReuseKind::IndexedRead => (
                GenerationReason::IndexedReadReuse,
                GenerationAnchor::IndexedReadReuse { retained, reused: std::mem::take(&mut origins.indexed_reads) },
            ),
        };
        inst.generated_origin = Some(Arc::new(GeneratedOrigin { reason, trigger: Some(anchor) }));
    }

    #[repr(C)]
    struct Reuse { producer: *const Inst, kind: ReuseKind, role: ResultRole, paired: u32 }

    type CollectOrigin = unsafe extern "C" fn(*mut c_void, *mut OriginRow, ResultLocation);
    type AttachOrigin = unsafe extern "C" fn(*mut c_void, *mut Inst, ReuseKind);
    type AcceptOrigin = unsafe extern "C" fn(*mut c_void, *mut OriginRow);
    type FinishReductionInput = unsafe extern "C" fn(*mut c_void, *mut c_void, u32, usize);

    #[repr(C)]
    struct InputOrigins {
        reads: *mut Vec<OperationOrigin>,
        inputs: *mut c_void,
        accept: AcceptOrigin,
        finish_input: FinishReductionInput,
    }

    #[repr(C)]
    struct OriginWriter {
        sink: *mut c_void,
        collect: CollectOrigin,
        attach: AttachOrigin,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct OriginHost {
        stride: usize,
        capture: unsafe extern "C" fn(*mut OriginRow, Reg, *const Inst, Reuse),
        discard: unsafe extern "C" fn(*mut OriginRow),
    }

    #[repr(C)]
    struct Host {
        values: dataflow::Host,
        storage: unsafe extern "C" fn(*mut Inst) -> InstructionStorage,
        rewrite: rewrite::Host,
        instruction_span: unsafe extern "C" fn(*mut Vec<Inst>) -> BlockSpan,
        truncate: unsafe extern "C" fn(*mut Vec<Inst>, usize),
        pair_origin: unsafe extern "C" fn(*mut Inst, *const Inst, *const Inst),
        origin: OriginHost,
    }

    unsafe extern "C" fn finish_reduction_input(
        reads: *mut c_void, inputs: *mut c_void, position: u32, component_index: usize,
    ) {
        let role = match position { 0 => ReductionInputRole::Left, 1 => ReductionInputRole::Right, _ => ReductionInputRole::Source };
        let reads = std::mem::take(unsafe { &mut *reads.cast::<Vec<OperationOrigin>>() });
        unsafe { &mut *inputs.cast::<Vec<ReductionInputReadForward>>() }.push(
            ReductionInputReadForward { role, component_index, reads },
        );
    }

    unsafe extern "C" fn accept_input(context: *mut c_void, row: *mut OriginRow) {
        let origin = unsafe { (*row).read.assume_init_read() };
        unsafe { &mut *context.cast::<Vec<OperationOrigin>>() }.push(origin);
    }

    #[repr(C)]
    struct BlockInput {
        code: *mut Vec<Inst>,
        registers: Span,
        inputs: Span,
        outputs: rewrite::Span,
    }
    #[repr(u32)]
    enum ReductionConsumer { Packed, CpuRange, Shader }

    #[repr(C)]
    struct ReductionEnds { invariant_end: usize, initialize_end: usize, project_end: usize }

    unsafe extern "C" {
        #[link_name = "bootstrap.stage_fusion::prepare_reduction"]
        fn prepare_reduction(input: ReductionInput, kernel: PrepareHost, consumer: ReductionConsumer,
            flow_rows: unsafe extern "C" fn(*mut ReductionParts) -> ReductionRows,
            move_part: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
            host: Host, writer: OriginWriter, origins: InputOrigins) -> ReductionEnds;
        #[link_name = "bootstrap.stage_fusion::value_block"]
        fn value_block(input: BlockInput, host: Host, writer: OriginWriter, origins: InputOrigins);
    }

    unsafe extern "C" fn finish_value_input(
        reads: *mut c_void, inputs: *mut c_void, _: u32, input_index: usize,
    ) {
        let reads = std::mem::take(unsafe { &mut *reads.cast::<Vec<OperationOrigin>>() });
        unsafe { &mut *inputs.cast::<Vec<InputReadForward>>() }.push(InputReadForward { input_index, reads });
    }

    fn run_code(code: &mut Vec<Inst>, registers: &[Scalar], inputs: &[Reg],
        outputs: &mut [Reg], input_origins: &mut Vec<InputReadForward>) {
        let mut origins = Origins::default();
        let mut reads = Vec::new();
        let input = BlockInput {
            code, registers: Span::slice(registers), inputs: Span::slice(inputs),
            outputs: rewrite::Span::slice(outputs),
        };
        let writer = OriginWriter { sink: ptr::from_mut(&mut origins).cast(), collect: collect_origin, attach: attach_origin };
        let sources = InputOrigins {
            reads: ptr::from_mut(&mut reads), inputs: ptr::from_mut(input_origins).cast(),
            accept: accept_input, finish_input: finish_value_input,
        };
        unsafe { value_block(input, HOST, writer, sources); }
    }

    pub(super) fn run(code: &mut Vec<Inst>, registers: &[Scalar]) {
        run_code(code, registers, &[], &mut [], &mut Vec::new());
    }

    pub(super) fn run_value(value: &mut ValueCode) {
        let mut inputs = Vec::new();
        run_code(&mut value.code, &value.registers, &value.inputs, &mut value.outputs, &mut inputs);
        if !inputs.is_empty() {
            let retained = value.generated_origin.take();
            value.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
                reason: GenerationReason::LocalReadForward,
                trigger: Some(GenerationAnchor::LocalInputForward { retained, inputs }),
            }));
        }
    }

    unsafe extern "C" fn pair_origin(retained: *mut Inst, quotient_from: *const Inst, remainder_from: *const Inst) {
        let quotient = OperationOrigin::from_instruction(unsafe { &*quotient_from });
        let remainder = OperationOrigin::from_instruction(unsafe { &*remainder_from });
        let instruction = unsafe { &mut *retained };
        instruction.float_preserve = true;
        instruction.source_site = None;
        instruction.generated_origin = Some(Arc::new(GeneratedOrigin {
            reason: GenerationReason::IntegerDivisionPair,
            trigger: Some(GenerationAnchor::IntegerDivisionPair { quotient, remainder }),
        }));
    }

    unsafe extern "C" fn capture_origin(row: *mut OriginRow, result: Reg, instruction: *const Inst, reuse: Reuse) {
        let read = OperationOrigin::from_instruction(unsafe { &*instruction });
        let store = if matches!(reuse.kind, ReuseKind::IndexedStoreRead) {
            MaybeUninit::new(OperationOrigin::from_instruction(unsafe { &*reuse.producer }))
        } else {
            MaybeUninit::uninit()
        };
        unsafe { row.write(OriginRow { result, kind: reuse.kind, pending: 1, role: reuse.role, paired: reuse.paired,
            read: MaybeUninit::new(read), store }); }
    }

    unsafe extern "C" fn discard_origin(row: *mut OriginRow) {
        let row = unsafe { &mut *row };
        unsafe {
            row.read.assume_init_drop();
            if matches!(row.kind, ReuseKind::IndexedStoreRead) { row.store.assume_init_drop(); }
        }
    }

    const ORIGIN_HOST: OriginHost = OriginHost {
        stride: size_of::<OriginRow>(),
        capture: capture_origin,
        discard: discard_origin,
    };


    const HOST: Host = Host {
        values: dataflow::HOST, storage: instruction_storage, rewrite: rewrite::HOST, instruction_span,
        truncate: truncate_code, pair_origin, origin: ORIGIN_HOST,
    };

    #[repr(C)]
    pub(crate) struct PrepareNode { pub(crate) data: *const c_void, kind: u32 }
    #[repr(C)]
    pub(crate) struct ReductionInput { pub(crate) source: PrepareNode, project: u32, identity: u32 }
    impl ReductionInput {
        fn new(reduction: &CustomReduction, project: u32, identity: u32) -> Self {
            Self { source: PrepareNode { data: ptr::from_ref(reduction).cast(), kind: 23 }, project, identity }
        }
    }
    #[repr(C)]
    struct CloneResult { code: rewrite::Span, registers: usize, locals: usize }
    #[repr(C)]
    struct PrepareHost {
        ir: dataflow::Host,
        context: *mut ReductionParts,
        entry: *mut Vec<Inst>,
        parts: [*mut Vec<Inst>; 3],
        roots: [*mut Vec<Reg>; 6],
        clone: unsafe extern "C" fn(*mut ReductionParts, *mut Vec<Inst>, PrepareNode, usize) -> CloneResult,
        rewrite: rewrite::Host,
        push_root: unsafe extern "C" fn(*mut Vec<Reg>, Reg),
        open_part: unsafe extern "C" fn(*mut Vec<Inst>) -> BlockSpan,
        hoist: unsafe extern "C" fn(*mut ReductionParts, usize, *mut Inst, u32, usize),
        close_part: unsafe extern "C" fn(*mut Vec<Inst>, usize),
    }
    #[repr(C)]
    struct ReductionRows {
        registers: Span,
        roots: [rewrite::Span; 6],
    }

    unsafe extern "C" fn reduction_rows(context: *mut ReductionParts) -> ReductionRows {
        let kernel = unsafe { &mut *context };
        ReductionRows {
            registers: Span::slice(&kernel.stage.registers),
            roots: [
                rewrite::Span::slice(&mut kernel.source), rewrite::Span::slice(&mut kernel.projected),
                rewrite::Span::slice(&mut kernel.initial), rewrite::Span::slice(&mut kernel.left),
                rewrite::Span::slice(&mut kernel.right), rewrite::Span::slice(&mut kernel.result),
            ],
        }
    }

    pub(crate) fn prepare(
        reduction: &CustomReduction, project: bool, identity: bool,
        inputs: &mut Vec<ReductionInputReadForward>,
    ) -> PreparedReductionKernel {
        let input = ReductionInput::new(reduction, u32::from(project), u32::from(identity));
        let (parts, ends) = assemble(input, ReductionConsumer::Packed, Some(inputs));
        let ReductionParts { stage, source, projected, initial, left, right, result, .. } = parts;
        PreparedReductionKernel { stage, invariant_end: ends.invariant_end, initialize_end: ends.initialize_end,
            project_end: ends.project_end, source, projected, initial, left, right, result }
    }

    pub(crate) fn prepare_cpu(reduction: &CustomReduction, project: u32, identity: u32) -> ReductionParts {
        assemble(ReductionInput::new(reduction, project, identity), ReductionConsumer::CpuRange, None).0
    }

    pub(crate) fn prepare_shader(input: ReductionInput) -> ReductionParts {
        assemble(input, ReductionConsumer::Shader, None).0
    }

    fn assemble(
        input: ReductionInput, consumer: ReductionConsumer, inputs: Option<&mut Vec<ReductionInputReadForward>>,
    ) -> (ReductionParts, ReductionEnds) {
        let mut kernel = ReductionParts::default();
        let context = &raw mut kernel;
        let native = PrepareHost {
            ir: dataflow::HOST, context, entry: unsafe { &raw mut (*context).stage.code },
            parts: unsafe { [&raw mut (*context).parts[0], &raw mut (*context).parts[1], &raw mut (*context).parts[2]] },
            roots: unsafe { [&raw mut (*context).source, &raw mut (*context).projected, &raw mut (*context).initial,
                &raw mut (*context).left, &raw mut (*context).right, &raw mut (*context).result] },
            clone: clone_partition, rewrite: rewrite::HOST, push_root, open_part, hoist, close_part: set_code_len,
        };
        let mut origins = Origins::default();
        let mut reads = Vec::new();
        let writer = OriginWriter { sink: ptr::from_mut(&mut origins).cast(), collect: collect_origin, attach: attach_origin };
        let input_origins = InputOrigins {
            reads: ptr::from_mut(&mut reads), inputs: inputs.map_or(ptr::null_mut(), |output| ptr::from_mut(output).cast()),
            accept: accept_input, finish_input: finish_reduction_input,
        };
        let ends = unsafe { prepare_reduction(input, native, consumer, reduction_rows, move_code, HOST, writer, input_origins) };
        (kernel, ends)
    }

    unsafe extern "C" fn clone_partition(context: *mut ReductionParts, part: *mut Vec<Inst>, source: PrepareNode, local: usize) -> CloneResult {
        let value = unsafe { &*source.data.cast::<ValueCode>() };
        unsafe { *part = value.code.clone(); }
        let stage = unsafe { &mut (*context).stage };
        stage.registers.extend(&value.registers);
        stage.locals.extend(value.locals.iter().map(|(end, ty)| (end + local, ty.clone())));
        CloneResult {
            code: rewrite::Span::slice(unsafe { &mut *part }),
            registers: stage.registers.len(),
            locals: stage.locals.last_key_value().map_or(0, |(end, _)| *end),
        }
    }
    unsafe extern "C" fn push_root(output: *mut Vec<Reg>, reg: Reg) {
        unsafe { &mut *output }.push(reg);
    }
    unsafe extern "C" fn open_part(code: *mut Vec<Inst>) -> BlockSpan {
        let code = unsafe { &mut *code };
        let span = unsafe { instruction_span(code) };
        // B holds the live slots until it returns the initialized retained prefix.
        unsafe { code.set_len(0); }
        span
    }

    unsafe extern "C" fn hoist(context: *mut ReductionParts, part: usize, instruction: *mut Inst,
        operation: u32, uniform_operand_count: usize,
    ) {
        use ReductionUniformOperation as Op;
        const OPERATIONS: [Op; 9] = [Op::Constant, Op::Uniform, Op::BufferStride, Op::Unary,
            Op::Binary, Op::Cast, Op::Math, Op::Select, Op::ConstantIntegerDivide];
        const PARTITIONS: [ReductionPartition; 3] = [ReductionPartition::Identity, ReductionPartition::Project, ReductionPartition::Combine];
        let mut inst = unsafe { instruction.read() };
        let retained = OperationOrigin::from_instruction(&inst);
        inst.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
            reason: GenerationReason::ReductionUniformExtract,
            trigger: Some(GenerationAnchor::ReductionUniformExtract {
                retained, partition: PARTITIONS[part - 1], operation: OPERATIONS[operation as usize], uniform_operand_count,
            }),
        }));
        // The final entry owns the hoisted instruction. The source part is disjoint.
        unsafe { (*context).stage.code.push(inst); }
    }

}
