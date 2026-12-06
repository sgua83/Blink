//! Blink owns the complete value flow; this boundary materializes the native IR and origins.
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

#[repr(u32)]
enum DivisionChoice { Quotient = 1, Remainder, Both }

#[repr(C)]
struct Host {
    values: dataflow::Host,
    storage: unsafe extern "C" fn(*mut Inst) -> InstructionStorage,
    rewrite: rewrite::Host,
    instruction_span: unsafe extern "C" fn(*mut Vec<Inst>) -> BlockSpan,
    truncate: unsafe extern "C" fn(*mut Vec<Inst>, usize),
    rewrite_division: unsafe extern "C" fn(*mut IntegerDivisionResult, DivisionChoice, Reg, Reg),
    pair: unsafe extern "C" fn(*mut Inst, *const Inst, *const Inst, *const IntegerDivisor, Reg, Reg, Reg),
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

unsafe extern "C" fn truncate(code: *mut Vec<Inst>, kept: usize) {
    unsafe { &mut *code }.truncate(kept);
}
unsafe extern "C" fn rewrite_division(result: *mut IntegerDivisionResult, choice: DivisionChoice, quotient: Reg, remainder: Reg) {
    unsafe { *result = match choice { DivisionChoice::Quotient => IntegerDivisionResult::Quotient(quotient),
        DivisionChoice::Remainder => IntegerDivisionResult::Remainder(remainder), DivisionChoice::Both => IntegerDivisionResult::Both { quotient, remainder } }; }
}
unsafe extern "C" fn pair(retained: *mut Inst, quotient_from: *const Inst, remainder_from: *const Inst,
    divisor: *const IntegerDivisor, src: Reg, quotient: Reg, remainder: Reg) {
    let quotient_origin = OperationOrigin::from_instruction(unsafe { &*quotient_from });
    let remainder_origin = OperationOrigin::from_instruction(unsafe { &*remainder_from });
    unsafe { *retained = Inst::generated(
        InstKind::IntegerDivide { result: IntegerDivisionResult::Both { quotient, remainder }, src, divisor: *divisor },
        std::sync::Arc::new(GeneratedOrigin { reason: GenerationReason::IntegerDivisionPair,
            trigger: Some(GenerationAnchor::IntegerDivisionPair { quotient: quotient_origin, remainder: remainder_origin }) }),
    ); }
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
    values: dataflow::HOST, storage: instruction_storage, rewrite: rewrite::HOST, instruction_span, truncate,
    rewrite_division, pair, origin: ORIGIN_HOST,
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
struct PrepareHeader { registers: usize, locals: usize }
#[repr(C)]
struct PrepareHost {
    ir: dataflow::Host,
    context: *mut ReductionParts,
    entry: *mut Vec<Inst>,
    parts: [*mut Vec<Inst>; 3],
    roots: [*mut Vec<Reg>; 6],
    header: unsafe extern "C" fn(*mut ReductionParts) -> PrepareHeader,
    clone: unsafe extern "C" fn(*mut ReductionParts, *mut Vec<Inst>, PrepareNode, usize) -> rewrite::Span,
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
        header, clone: clone_partition, rewrite: rewrite::HOST, push_root, open_part, hoist, close_part,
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

unsafe extern "C" fn header(context: *mut ReductionParts) -> PrepareHeader {
    let stage = unsafe { &(*context).stage };
    PrepareHeader { registers: stage.registers.len(), locals: stage.locals.last_key_value().map_or(0, |(end, _)| *end) }
}
unsafe extern "C" fn clone_partition(context: *mut ReductionParts, part: *mut Vec<Inst>, source: PrepareNode, local: usize) -> crate::ir::rewrite::Span {
    let value = unsafe { &*source.data.cast::<ValueCode>() };
    unsafe { *part = value.code.clone(); }
    unsafe { (*context).stage.registers.extend(&value.registers); }
    unsafe { (*context).stage.locals.extend(value.locals.iter().map(|(end, ty)| (end + local, ty.clone()))); }
    crate::ir::rewrite::Span::slice(unsafe { &mut *part })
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

unsafe extern "C" fn close_part(code: *mut Vec<Inst>, kept: usize) {
    unsafe { (*code).set_len(kept); }
}
