//! Physical ownership at the B optimizer's synchronous native boundary.
//! B selects fusion, passes, iteration, retention and access. Rust retains the
//! original typed containers, source anchors, scoped Worker and actual errors.
use super::*;
use std::{ffi::c_void, mem::size_of, ptr};
use crate::ir::rewrite;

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
struct SelectionStage { code: *mut c_void, input: SelectionInput }
#[repr(C)]
struct SelectionChildren { first: *mut Vec<Inst>, second: *mut Vec<Inst> }
#[repr(C)]
struct SelectionTail { code: Span, capacity: usize }
#[repr(C)]
struct SelectionValue { slot: usize, destination: Reg, yes: Reg, no: Reg }
#[repr(C)]
struct SelectionPlan { values: *const SelectionValue, count: usize }
#[repr(C)]
struct SelectionEdit {
    arms: SelectionChildren,
    condition: Reg,
    plan: SelectionPlan,
    keep: *const u8,
}
#[repr(C)]
struct SelectionHost {
    ir: crate::ir::dataflow::Host,
    block: unsafe extern "C" fn(*mut c_void) -> Span,
    children: unsafe extern "C" fn(*mut c_void) -> SelectionChildren,
    start: unsafe extern "C" fn(*mut c_void, usize) -> SelectionTail,
    keep: unsafe extern "C" fn(*mut c_void, *mut Inst),
    apply: unsafe extern "C" fn(*mut c_void, *mut Inst, SelectionEdit),
    release: unsafe extern "C" fn(SelectionTail),
}
const SELECTION_HOST: SelectionHost = SelectionHost {
    ir: crate::ir::dataflow::HOST,
    block: selection_block,
    children: selection_children,
    start: selection_start,
    keep: selection_keep,
    apply: selection_apply,
    release: selection_release,
};

#[repr(C)]
struct StageHost {
    ir: crate::ir::dataflow::Host, context: *mut c_void, values: ValueHost,
    stage: unsafe extern "C" fn(*const c_void) -> *const c_void,
    custom: unsafe extern "C" fn(*mut c_void) -> Values,
    flow: unsafe extern "C" fn(*mut c_void),
    eliminate: unsafe extern "C" fn(*mut c_void),
    words: unsafe extern "C" fn(*mut c_void) -> u32,
    prune: unsafe extern "C" fn(*mut c_void, u32) -> u32,
    select_source: unsafe extern "C" fn(*mut c_void) -> SelectionStage,
    selection: SelectionHost,
    bindings: unsafe extern "C" fn(*mut c_void),
    release_words: unsafe extern "C" fn(*mut c_void),
    compact: unsafe extern "C" fn(*mut c_void),
}
#[derive(Clone, Copy)]
#[repr(C)]
struct ReadHost {
    words: Span,
    registers: *const c_void,
    scalar_bytes: unsafe extern "C" fn(*const c_void, usize) -> u32,
}
#[derive(PartialEq, Eq)]
#[repr(u32)]
enum RootAction { Keep, Drop, Trim }
#[repr(C)]
struct RootEdit { action: RootAction, count: usize }
#[repr(C)]
struct MapInput {
    code: Span, tiles: Span, prefix: Field, selection: Field,
    flags: *mut u64, flag_words: usize,
    output: *mut c_void, append: unsafe extern "C" fn(*mut c_void, usize, bool),
    cross: *mut usize, cross_count: usize,
}
unsafe extern "C" {
    #[link_name = "bootstrap.ir_pipeline::optimize_program"] fn b_program(count: usize, host: ProgramHost);
    #[link_name = "bootstrap.ir_pipeline::optimize_stage"] fn b_stage(host: StageHost, has_tiles: u32);
    #[link_name = "bootstrap.ir_pipeline::optimize_value"] fn b_value(value: *mut c_void, host: ValueHost);
    #[link_name = "bootstrap.ir_pipeline::optimize_root"]
    fn b_root(instruction: *mut c_void, preserve: u32, host: ReadHost, rewrite: crate::ir::rewrite::Host) -> RootEdit;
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
pub(super) fn run(program: &mut Program, worker: &crate::compiler::Worker) -> std::io::Result<()> {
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
    let bindings = state.program.buffers.len();
    let mut stages = state.program.stages.iter_mut();
    let optimize = |_: &mut (), stage: &mut Stage| {
        run_stage(stage, bindings);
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
struct StageState<'a> { stage: &'a mut Stage, bindings: usize, words: Vec<crate::ir::dataflow::TileUse> }
fn run_stage(stage: &mut Stage, bindings: usize) {
    let has_tiles = u32::from(!stage.tiles.is_empty());
    let mut state = StageState { stage, bindings, words: Vec::new() };
    unsafe { b_stage(StageHost {
        ir: crate::ir::dataflow::HOST, context: ptr::from_mut(&mut state).cast(), values: VALUE_HOST,
        stage: stage_owner, custom, flow: stage_flow, eliminate: stage_eliminate, words: stage_words,
        prune, select_source: selection_source, selection: SELECTION_HOST, bindings: bindings_map, release_words, compact: stage_compact,
    }, has_tiles); }
}
unsafe extern "C" fn stage_owner(context: *const c_void) -> *const c_void {
    let state = unsafe { &*context.cast::<StageState<'_>>() };
    ptr::from_ref(&*state.stage).cast()
}
unsafe extern "C" fn custom(context: *mut c_void) -> Values {
    let state = unsafe { &mut *context.cast::<StageState<'_>>() };
    match &mut state.stage.operation {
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
    let state = unsafe { &mut *context.cast::<StageState<'_>>() };
    value_flow::run(&mut state.stage.code, &state.stage.registers);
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
    swap_instructions: unsafe extern "C" fn(*mut Inst, *mut Inst),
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
    swap_instructions, discard_prefix, record, prune_division, collective_rows, resize_collective,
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
    let stage = &mut unsafe { &mut *context.cast::<StageState<'_>>() }.stage;
    let removed = eliminate(&mut stage.code, &[], &stage.registers);
    GeneratedOrigin::eliminated_operations(&mut stage.generated_origin, removed);
}
unsafe extern "C" fn stage_words(context: *mut c_void) -> u32 {
    let state = unsafe { &mut *context.cast::<StageState<'_>>() };
    let (words, preserve) = crate::ir::dataflow::storage_usage(state.stage);
    state.words = words;
    preserve
}
unsafe extern "C" fn release_words(context: *mut c_void) {
    let state = unsafe { &mut *context.cast::<StageState<'_>>() };
    state.words = Vec::new();
}
unsafe extern "C" fn scalar_bytes(registers: *const c_void, reg: usize) -> u32 {
    let scalars = unsafe { &*registers.cast::<Vec<Scalar>>() };
    scalars[reg].size()
}
unsafe extern "C" fn prune(context: *mut c_void, preserve: u32) -> u32 {
    let state = unsafe { &mut *context.cast::<StageState<'_>>() };
    let host = ReadHost {
        words: Span::of(&state.words), registers: ptr::from_ref(&state.stage.registers).cast(), scalar_bytes,
    };
    let mut changed = false;
    state.stage.code.retain_mut(|inst| {
        let edit = unsafe { b_root(ptr::from_mut(inst).cast(), preserve, host, crate::ir::rewrite::HOST) };
        changed |= edit.action != RootAction::Keep;
        if edit.action == RootAction::Trim
            && let InstKind::TilePublish(publication) = &mut inst.kind
        {
            publication.values.truncate(edit.count);
        }
        edit.action != RootAction::Drop
    });
    u32::from(changed)
}
unsafe extern "C" fn selection_source(context: *mut c_void) -> SelectionStage {
    let stage = &mut unsafe { &mut *context.cast::<StageState<'_>>() }.stage;
    SelectionStage {
        code: ptr::from_mut(&mut stage.code).cast(),
        input: SelectionInput {
            registers: Span::of(&stage.registers),
            local_count: stage.locals.last_key_value().map_or(0, |(&end, _)| end),
            domain: stage.domain,
        },
    }
}

unsafe extern "C" fn selection_block(owner: *mut c_void) -> Span {
    let code = unsafe { &mut *owner.cast::<Vec<Inst>>() };
    Span { data: code.as_mut_ptr().cast(), count: code.len(), stride: size_of::<Inst>() }
}

unsafe extern "C" fn selection_children(instruction: *mut c_void) -> SelectionChildren {
    match unsafe { &mut (*instruction.cast::<Inst>()).kind } {
        InstKind::Scope(body) => SelectionChildren { first: body, second: ptr::null_mut() },
        InstKind::If { yes, no, .. } => SelectionChildren { first: yes, second: no },
        InstKind::Loop { condition, body, .. } => {
            SelectionChildren { first: condition, second: body }
        }
        _ => SelectionChildren { first: ptr::null_mut(), second: ptr::null_mut() },
    }
}

unsafe extern "C" fn selection_start(owner: *mut c_void, prefix: usize) -> SelectionTail {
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

unsafe extern "C" fn selection_keep(owner: *mut c_void, instruction: *mut Inst) {
    unsafe { (&mut *owner.cast::<Vec<Inst>>()).push(instruction.read()); }
}

unsafe extern "C" fn selection_apply(owner: *mut c_void, replaced: *mut Inst, edit: SelectionEdit) {
    let output = unsafe { &mut *owner.cast::<Vec<Inst>>() };
    let mut mask = edit.keep;
    for arm in [edit.arms.first, edit.arms.second] {
        let arm = unsafe { &mut *arm };
        arm.retain(|_| {
            let keep = unsafe { *mask != 0 };
            mask = unsafe { mask.add(1) };
            keep
        });
        output.append(arm);
    }
    let values = unsafe { std::slice::from_raw_parts(edit.plan.values, edit.plan.count) };
    for value in values {
        output.push(Inst::new(InstKind::Select {
            dst: value.destination,
            condition: edit.condition,
            a: value.yes,
            b: value.no,
        }));
        output.push(Inst::new(InstKind::StoreLocal(value.slot, value.destination)));
    }
    unsafe { ptr::drop_in_place(ptr::slice_from_raw_parts_mut(replaced, edit.plan.count + 1)); }
}

unsafe extern "C" fn selection_release(tail: SelectionTail) {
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
unsafe extern "C" fn bindings_map(context: *mut c_void) {
    let state = unsafe { &mut *context.cast::<StageState<'_>>() };
    let stage = &mut state.stage;
    // The B access walk keeps two bits for each binding in each machine word.
    let mut flags = vec![0u64; state.bindings.div_ceil(u64::BITS as usize / 2)];
    stage.reads.clear();
    stage.writes.clear();
    let mut output = BindingOutput { reads: &mut stage.reads, writes: &mut stage.writes };
    let input = MapInput {
        code: Span::of(&stage.code), tiles: Span::of(&stage.tiles),
        prefix: stage.prefix.map(|v| (v.binding, v.word)).into(),
        selection: stage.selection.map(|v| (v.binding, v.word)).into(),
        flags: flags.as_mut_ptr(), flag_words: flags.len(),
        output: ptr::from_mut(&mut output).cast(), append: append_binding,
        cross: stage.cross_access.as_mut_ptr(), cross_count: stage.cross_access.len(),
    };
    let cross = unsafe { b_bindings(input, crate::ir::dataflow::HOST, Span::of(&state.words)) };
    stage.cross_access.truncate(cross);
    stage.write_regions.retain(|binding, _| stage.writes.binary_search(binding).is_ok());
}
unsafe extern "C" fn stage_compact(context: *mut c_void) {
    let stage = &mut unsafe { &mut *context.cast::<StageState<'_>>() }.stage;
    compact_slots(&mut stage.code, &mut stage.registers, &mut stage.locals, &mut [], &mut []);
}
pub(super) fn run_value(value: &mut ValueCode) { unsafe { b_value(ptr::from_mut(value).cast(), VALUE_HOST); } }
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
    compact_slots(&mut value.code, &mut value.registers, &mut value.locals, &mut value.inputs, &mut value.outputs);
}
