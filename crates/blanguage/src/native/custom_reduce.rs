//! 普通值 IR 直接成为范围累积与摘要合并机器码，不经宿主解释合并器。
use super::*;
use structure::ScalarHost;
use crate::ir::dataflow::Span;
use std::{collections::BTreeSet, ffi::c_void};

#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Pass {
    Reduce,
    ReduceTail,
    Scan,
    ScanPrefix,
    ScanAdd,
    SegmentReduce,
    SegmentPrefix,
    SegmentFinish,
}
pub fn emit_custom_reduce_tail(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
    program::emit_custom_entry(program, index, Pass::ReduceTail, "摘要合并需要自定义归约阶段")
}
pub fn emit_custom_scan_prefix(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
    program::emit_custom_entry(program, index, Pass::ScanPrefix, "自定义扫描代码生成需要扫描阶段")
}
pub fn emit_custom_scan_add(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
    program::emit_custom_entry(program, index, Pass::ScanAdd, "自定义扫描代码生成需要扫描阶段")
}
pub fn emit_custom_segmented_prefix(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
    program::emit_custom_entry(program, index, Pass::SegmentPrefix, "分段摘要与段尾代码需要自定义分段归约阶段")
}
pub fn emit_custom_segmented_finish(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
    program::emit_custom_entry(program, index, Pass::SegmentFinish, "分段摘要与段尾代码需要自定义分段归约阶段")
}
#[derive(Clone, Copy)]
#[repr(C)]
struct RangePlan {
    project: u32,
    identity: u32,
    apply: u32,
    finish: u32,
    packed: u32,
    prefix: u32,
    publish: u32,
    payload_bytes: u32,
    summary_words: usize,
    summary_extra: usize,
    buffer_count: usize,
}

#[repr(C)]
struct RangeBlocks {
    body: *mut Vec<Inst>,
    yes: *mut Vec<Inst>,
    no: *mut Vec<Inst>,
    project: *mut Vec<Inst>,
    combine: *mut Vec<Inst>,
}

#[repr(C)]
struct RangeInput {
    pass: Pass,
    has_head: u32,
    head_word: u32,
    counted: u32,
    source: usize,
    target: usize,
    temporary: usize,
    count_binding: usize,
    count_word: u32,
    source_word: u32,
    target_word: u32,
    local_end: usize,
    values: Span,
    source_values: Span,
    initial: Span,
    left: Span,
    source_registers: Span,
    projected: Span,
    result: Span,
    blocks: RangeBlocks,
}

#[repr(C)]
struct RangeBody {
    ends: [usize; 2],
    carry: usize,
    break_on_head: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum RangeType { U32, Bool, Value }

#[allow(dead_code)]
#[repr(u32)]
enum RangeOp { Index, Constant, Load, Store, LocalLoad, LocalStore,
    Add, Subtract, Equal, Or, Uniform, Break }

#[repr(C)]
struct RangeHost {
    ir: dataflow::Host,
    reg: unsafe extern "C" fn(*mut c_void, RangeType, usize) -> Reg,
    local: unsafe extern "C" fn(*mut c_void, RangeType, usize),
    put: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, RangeOp, usize, usize, usize, u32),
    move_block: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
    branch: unsafe extern "C" fn(*mut Vec<Inst>, Reg, *mut Vec<Inst>, *mut Vec<Inst>),
    size: unsafe extern "C" fn(*const Vec<Inst>) -> usize,
    keep_slot: unsafe extern "C" fn(*mut c_void, usize, bool),
}

unsafe extern "C" {
    #[link_name = "bootstrap.ir_dataflow::cpu_range_plan"]
    fn cpu_range_plan(pass: Pass, value_bytes: u32, has_head: u32, counted: u32, buffers: usize) -> RangePlan;
    #[link_name = "bootstrap.ir_dataflow::cpu_range_body"]
    fn cpu_range_body(input: RangeInput, plan: RangePlan, context: *mut c_void,
        host: RangeHost) -> RangeBody;
    #[link_name = "bootstrap.stage_fusion::private_range_live"]
    fn private_range_live(code: Span, live: *mut BTreeSet<PrivateSlot>,
        empty: *const BTreeSet<PrivateSlot>, host: PrivateLiveHost);
}

struct RangeWriter<'a> {
    registers: &'a mut Vec<Scalar>,
    locals: &'a mut std::collections::BTreeMap<usize, Ty>,
    reduction: &'a CustomReduction,
    live: &'a mut BTreeSet<PrivateSlot>,
}

unsafe extern "C" fn range_reg(context: *mut c_void, ty: RangeType, component: usize) -> Reg {
    let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
    let scalar = match ty {
        RangeType::U32 => Scalar::U32,
        RangeType::Bool => Scalar::Bool,
        RangeType::Value => writer.reduction.ty.components[component].0,
    };
    let reg = writer.registers.len();
    writer.registers.push(scalar);
    reg
}

unsafe extern "C" fn range_local(context: *mut c_void, ty: RangeType, end: usize) {
    let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
    let layout = match ty {
        RangeType::U32 => Ty::scalar(Scalar::U32),
        RangeType::Bool => Ty::scalar(Scalar::Bool),
        RangeType::Value => writer.reduction.ty.clone(),
    };
    writer.locals.insert(end, layout);
}

unsafe extern "C" fn range_put(
    context: *mut c_void, block: *mut Vec<Inst>, op: RangeOp, a: usize, b: usize, c: usize, word: u32,
) {
    let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
    let kind = match op {
        RangeOp::Index => InstKind::Index(a),
        RangeOp::Constant => InstKind::Constant(a, writer.registers[a], b as Bits),
        RangeOp::Load => InstKind::Load { dst: a, binding: b, index: c, word },
        RangeOp::Store => InstKind::Store { value: a, binding: b, index: c, word },
        RangeOp::LocalLoad => InstKind::LoadLocal(a, b),
        RangeOp::LocalStore => InstKind::StoreLocal(a, b),
        RangeOp::Add => InstKind::Binary { dst: a, op: BinaryOp::IAdd, a: b, b: c },
        RangeOp::Subtract => InstKind::Binary { dst: a, op: BinaryOp::ISub, a: b, b: c },
        RangeOp::Equal => InstKind::Binary { dst: a, op: BinaryOp::Compare(Comparison::Equal), a: b, b: c },
        RangeOp::Or => InstKind::Binary { dst: a, op: BinaryOp::Or, a: b, b: c },
        RangeOp::Uniform => InstKind::Uniform(a, word),
        RangeOp::Break => InstKind::Break,
    };
    unsafe { &mut *block }.push(Inst::new(kind));
}

unsafe extern "C" fn range_move_block(body: *mut Vec<Inst>, source: *mut Vec<Inst>) {
    let code = std::mem::take(unsafe { &mut *source });
    unsafe { &mut *body }.extend(code);
}

unsafe extern "C" fn range_branch(
    body: *mut Vec<Inst>, condition: Reg, yes: *mut Vec<Inst>, no: *mut Vec<Inst>,
) {
    let yes = std::mem::take(unsafe { &mut *yes });
    let no = std::mem::take(unsafe { &mut *no });
    unsafe { &mut *body }.push(Inst::new(InstKind::If { condition, yes, no }));
}

unsafe extern "C" fn range_size(block: *const Vec<Inst>) -> usize {
    unsafe { &*block }.len()
}

unsafe extern "C" fn keep_range_slot(context: *mut c_void, slot: usize, local: bool) {
    let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
    writer.live.insert(if local { PrivateSlot::Local(slot) } else { PrivateSlot::Register(slot) });
}

const RANGE_HOST: RangeHost = RangeHost {
    ir: dataflow::HOST,
    reg: range_reg, local: range_local, put: range_put,
    move_block: range_move_block, branch: range_branch, size: range_size, keep_slot: keep_range_slot,
};

#[repr(C)]
struct CustomRangeInput {
    code: Span,
    summary: Span,
    body: RangeBody,
    plan: RangePlan,
    frame: u32,
    saved: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::emit_custom_range"]
    fn emit_custom_range(
        emitter: *mut c_void, input: CustomRangeInput, scalar: ScalarHost, frame: RangeFrameHost,
    ) -> RangeBodyProduct;
}

pub(super) fn emit(
    program: &Program,
    index: usize,
    r: &CustomReduction,
    pass: Pass,
    head_word: Option<u32>,
    count: Option<PrefixCount>,
) -> Result<NativeCode, &'static str> {
    let private = program.buffers.len();
    let counted = count.is_some();
    let has_head = u32::from(head_word.is_some());
    let plan = unsafe { cpu_range_plan(pass, r.ty.size, has_head, u32::from(counted), private) };
    let stage = &program.stages[index];
    let mut kernel = crate::optimize::reduction_parts(r, plan.project != 0, plan.identity != 0, None);
    let mut lowered = kernel.stage;
    let [identity, mut project, mut combine] = kernel.parts;
    lowered.code.extend(identity);

    crate::ir::rewrite::bind_reduction_arguments(
        &mut combine, &mut kernel.result, &kernel.right, &kernel.projected, lowered.registers.len(),
    );

    let mut yes = Vec::new();
    let mut no = Vec::new();
    let mut live = BTreeSet::new();
    let input = RangeInput {
        pass, has_head, head_word: head_word.unwrap_or_default(), counted: u32::from(counted),
        source: r.fields.source, target: r.fields.target, temporary: private,
        count_binding: count.as_ref().map_or(0, |count| count.binding),
        count_word: count.as_ref().map_or(0, |count| count.word),
        source_word: r.fields.source_word, target_word: r.fields.target_word,
        local_end: lowered.locals.last_key_value().map_or(0, |(&end, _)| end),
        values: Span::slice(&r.ty.components), source_values: Span::slice(&r.source_ty.components),
        initial: Span::slice(&kernel.initial), left: Span::slice(&kernel.left),
        source_registers: Span::slice(&kernel.source), projected: Span::slice(&kernel.projected),
        result: Span::slice(&kernel.result),
        blocks: RangeBlocks {
            body: &mut lowered.code, yes: &mut yes, no: &mut no,
            project: &mut project, combine: &mut combine,
        },
    };
    // The borrowed blocks and the mutable register/local owner are disjoint for the B call.
    let mut writer = RangeWriter {
        registers: &mut lowered.registers, locals: &mut lowered.locals, reduction: r, live: &mut live,
    };
    let mut body = unsafe { cpu_range_body(input, plan, std::ptr::from_mut(&mut writer).cast(), RANGE_HOST) };
    reads::place_phases(&mut lowered.code, &mut lowered.registers, &stage.writes, &mut body.ends);
    let [initialize_end, loop_end] = body.ends;
    unsafe {
        private_range_live(Span::slice(&lowered.code[initialize_end..loop_end]), &mut live,
            &BTreeSet::new(), PRIVATE_LIVE_HOST);
    }
    let mut graph = allocation::Graph::with_live(&lowered.code, &lowered.registers, &lowered.locals, live);
    let allocation = Allocation::new(&lowered.locals, &mut graph, false);
    drop(graph);
    let layout = Frame::new(&allocation, None);
    let frame = i32::try_from(layout.end.div_ceil(16) * 16)
        .map_err(|_| "原生集合栈帧超过 x64 范围函数 ABI")? as u32;
    let mut e = Emitter {
        tile_reads: super::Span::EMPTY,
        unwind: Vec::new(),
        prolog: 0,
        probe: 0,
        code: Vec::new(),
        relocations: Vec::new(),
        calls: Vec::new(),
        operation_ranges: Vec::new(),
        function_abi: None,
        literals: LiteralUses::default(),
        registers: &lowered.registers,
        tiles: &[],
        range_origin: OperationOrigin::default(),
        workgroup: Stage::DEFAULT_WORKGROUP_WIDTH,
        buffer_count: plan.buffer_count,
        textures: &program.textures,
        allocation,
        frame: layout,
    };
    let saved = e.frame.saved_count;
    let emitter = std::ptr::from_mut(&mut e);
    let input = CustomRangeInput {
        code: Span::slice(&lowered.code), summary: Span::slice(&r.ty.components),
        body, plan, frame, saved,
    };
    let emitted = unsafe {
        emit_custom_range(emitter.cast(), input, ScalarHost::new(emitter.cast()), RANGE_FRAME_HOST)
    };
    emitted.status.result()?;
    Ok(e.finish(emitted.stack_bytes))
}
