//! Synchronous access to the original x64 emitter and its machine observations.
use super::*;
use crate::native::{AbiRangeKind, FunctionAbi};
use std::ffi::c_void;

type Slot = *mut c_void;

unsafe fn emitter<'a, 'b>(slot: Slot) -> &'a mut Emitter<'b> {
    unsafe { &mut *slot.cast() }
}

#[repr(u32)]
#[allow(dead_code)]
pub(super) enum ScalarBodyStatus { Done, Unlowered, Subgroup, RayQuery }

impl ScalarBodyStatus {
    pub(super) fn result(self) -> Result<(), &'static str> {
        match self {
            Self::Done => Ok(()),
            Self::Unlowered => Err("原生操作尚未降低到CPU执行IR"),
            Self::Subgroup => Err("CPU 后端不能执行 GPU subgroup 协作"),
            Self::RayQuery => Err("CPU 后端不能执行硬件光线查询"),
        }
    }
}

#[repr(C)]
struct NativeOperationRange { start: usize, end: usize, nested: u32 }

#[repr(C)]
#[derive(Clone, Copy)]
struct NativeReferenceHost {
    external: unsafe extern "C" fn(Slot, usize, Span, Span),
    defined: unsafe extern "C" fn(Slot, usize, Span),
    print: unsafe extern "C" fn(Slot, usize, Scalar),
    direct_call: unsafe extern "C" fn(Slot, usize),
    indirect_call: unsafe extern "C" fn(Slot),
}

#[repr(C)]
struct ParallelMachineRange {
    values: [u64; 9],
    kind: u32,
    collective: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct TileBodyHost {
    reads: Span,
    private_slots: Span,
    stack_end: u32,
    observe: unsafe extern "C" fn(Slot, usize, usize, ParallelMachineRange),
}

unsafe extern "C" fn observe_parallel(slot: Slot, start: usize, end: usize, row: ParallelMachineRange) {
    use crate::{ir::TileOp, native::{ParallelRangePart as Part, TileCollectivePart as Collective}};
    const SCALARS: [Scalar; 11] = [
        Scalar::F32, Scalar::U32, Scalar::I32, Scalar::Bool, Scalar::U64, Scalar::I64,
        Scalar::F64, Scalar::U8, Scalar::I8, Scalar::U16, Scalar::I16,
    ];
    const OPERATIONS: [TileOp; 12] = [
        TileOp::ReduceSum, TileOp::ScanExclusiveSum, TileOp::ReduceMin, TileOp::ReduceMax,
        TileOp::ScanExclusiveMin, TileOp::ScanExclusiveMax, TileOp::ReduceBitAnd, TileOp::ReduceBitOr,
        TileOp::ReduceBitXor, TileOp::ScanExclusiveBitAnd, TileOp::ScanExclusiveBitOr, TileOp::ScanExclusiveBitXor,
    ];
    let [a, b, c, d, e, f, g, h, i] = row.values;
    let part = match row.kind {
        0 => Part::Enter { frame_bytes: a as u32 },
        1 => Part::ScalarBounds,
        2 => Part::ScalarSelection { binding: a as usize, offset: b as u32 },
        3 => Part::ScalarAdvance,
        4 => Part::ScalarBackEdge,
        5 => Part::Exit { frame_bytes: a as u32 },
        6 => Part::PacketBounds,
        7 => Part::PacketCollect { binding: a as usize, offset: b as u32 },
        8 => Part::PacketAdvance,
        9 => Part::PacketBackEdge,
        10 => Part::PacketTail,
        11 => Part::TileInputBoundary { width: a as u32 },
        12 => Part::TileInputCopy { binding: a as usize, source_offset: b as u32,
            storage_offset: c as u32, unit_bytes: d as u32 },
        13 => Part::TileBase { storage_offset: a as u32 },
        14 => Part::TilePhaseEnter { phase: a as usize },
        15 => Part::TilePhaseAdvance { phase: a as usize },
        16 => Part::TilePrivatePointer { phase: a as usize, restore: b != 0 },
        17 => Part::TilePrivate { phase: a as usize, restore: b != 0, local: c != 0,
            slot: d as usize, storage_offset: e as u32, scalar: SCALARS[f as usize] },
        18 => Part::TilePublishPointer { tile: a as usize },
        19 => Part::TilePublishLoad { tile: a as usize, word: b as u32, value: c as usize, scalar: SCALARS[d as usize] },
        20 => Part::TilePublishShift { tile: a as usize, word: b as u32, value: c as usize,
            scalar: SCALARS[d as usize], part: e as u32 },
        21 => Part::TilePublishStore { tile: a as usize, word: b as u32, value: c as usize,
            scalar: SCALARS[d as usize], part: e as u32, storage_offset: f as u32, unit_bytes: g as u32 },
        22 => {
            let part = match row.collective {
                0 => Collective::Setup { input_offset: f as u32, output_offset: g as u32,
                    length_offset: h as u32, plane_stride: i as u32 },
                1 => Collective::Identity { bits: f },
                2 => Collective::ScanOutput,
                3 => Collective::Accumulate { input_high_delta: f as u32, loop_start: g as usize },
                4 => Collective::Fill { length_offset: f as u32, loop_start: g as usize },
                _ => unreachable!(),
            };
            Part::TileCollective { tile: a as usize, word: b as u32, result: c as usize,
                scalar: SCALARS[d as usize], operation: OPERATIONS[e as usize], part }
        }
        _ => unreachable!(),
    };
    unsafe { emitter(slot) }.parallel_abi_range(start..end, part);
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ScalarHost {
    position: unsafe extern "C" fn(Slot) -> usize,
    publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
    addresses: IndexedAddressHost,
    reserve: unsafe extern "C" fn(Slot, usize) -> NativeCodeBuffer,
    commit: unsafe extern "C" fn(Slot, usize),
    literals: *mut LiteralUses,
    references: NativeReferenceHost,
    tile: TileBodyHost,
    abi_scalar_offset: u32,
    abi_field_offset: u32,
    textures: Span,
    buffer_count: usize,
}

unsafe extern "C" fn reserve_scalar(slot: Slot, count: usize) -> NativeCodeBuffer {
    unsafe { emitter(slot) }.reserve_native_code(count)
}

unsafe extern "C" fn commit_scalar(slot: Slot, end: usize) {
    unsafe { emitter(slot).commit_native_code(end) };
}

fn native_name(name: Span) -> String {
    // The caller lends UTF-8 bytes until this publication finishes.
    unsafe { std::str::from_utf8_unchecked(name.as_slice::<u8>()) }.to_owned()
}

unsafe extern "C" fn publish_external(slot: Slot, offset: usize, library: Span, symbol: Span) {
    let target = NativeSymbol::External(crate::ast::ExternalName {
        library: native_name(library), symbol: native_name(symbol),
    });
    unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
}

unsafe extern "C" fn publish_defined(slot: Slot, offset: usize, name: Span) {
    let target = NativeSymbol::Function(native_name(name));
    unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
}

unsafe extern "C" fn publish_print(slot: Slot, offset: usize, scalar: Scalar) {
    let target = NativeSymbol::Print(scalar);
    unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
}

unsafe extern "C" fn publish_direct_call(slot: Slot, offset: usize) {
    unsafe { emitter(slot) }.calls.push(Some(offset));
}

unsafe extern "C" fn publish_indirect_call(slot: Slot) {
    unsafe { emitter(slot) }.calls.push(None);
}

unsafe extern "C" fn scalar_position(slot: Slot) -> usize {
    unsafe { &*slot.cast::<Emitter<'_>>() }.code.len()
}

fn publish_operation(slot: Slot, range: NativeOperationRange, origin: OperationOrigin) {
    unsafe { emitter(slot) }.operation_ranges.push(crate::native::OperationRange {
        start: range.start, end: range.end, includes_nested_operations: range.nested != 0, origin,
    });
}

unsafe extern "C" fn publish_scalar(slot: Slot, inst: *const Inst, range: NativeOperationRange) {
    publish_operation(slot, range, OperationOrigin::from_instruction(unsafe { &*inst }));
}

unsafe extern "C" fn publish_entry(slot: Slot, _: *const Inst, range: NativeOperationRange) {
    publish_operation(slot, range, OperationOrigin::default());
}

impl ScalarHost {
    pub(super) unsafe fn new(slot: Slot) -> Self {
        let emitter = slot.cast::<Emitter<'_>>();
        let e = unsafe { &*emitter };
        Self {
            position: scalar_position,
            publish: publish_scalar,
            addresses: e.frame.result.addresses,
            reserve: reserve_scalar,
            commit: commit_scalar,
            literals: unsafe { std::ptr::addr_of_mut!((*emitter).literals) },
            references: NativeReferenceHost {
                external: publish_external,
                defined: publish_defined,
                print: publish_print,
                direct_call: publish_direct_call,
                indirect_call: publish_indirect_call,
            },
            tile: TileBodyHost { reads: e.tile_reads, private_slots: e.frame.result.private_slots,
                stack_end: e.frame.result.storage.end as u32, observe: observe_parallel },
            abi_scalar_offset: std::mem::offset_of!((Scalar, u32), 0) as u32,
            abi_field_offset: std::mem::offset_of!((Scalar, u32), 1) as u32,
            textures: Span::slice(e.textures),
            buffer_count: e.buffer_count,
        }
    }
}

pub(crate) fn emit_application(body: &ValueCode) -> Result<NativeCode, &'static str> {
    emit_value(body, &[], Some(&Ty::scalar(Scalar::U32)), false, None, None)
}
pub(crate) fn emit_function(function: &FunctionBody) -> Result<NativeCode, &'static str> {
    emit_value(
        &function.body,
        &function.parameters,
        function.result.as_ref(),
        function.fallible,
        function.source_origin.as_ref(),
        Some(&function.name),
    )
}

#[repr(u32)]
#[allow(dead_code)]
enum FunctionRangeKind {
    HiddenHome, Home, Input, ResultAddress, ScratchSave, FrameAllocate, NonvolatileSave,
    IntegerResult, FloatResult, IndirectResult, SuccessStatus, NonvolatileRestore,
    FrameRelease, ScratchRestore, FunctionReturn,
}

#[repr(C)]
struct FunctionRange {
    start: usize,
    end: usize,
    index: usize,
    position: usize,
    kind: FunctionRangeKind,
}

#[repr(C)]
struct FunctionHost {
    ir: dataflow::Host,
    parameter: unsafe extern "C" fn(*const c_void, usize) -> Node,
    publish: unsafe extern "C" fn(*mut c_void, FunctionRange),
}

const FUNCTION_HOST: FunctionHost = FunctionHost {
    ir: dataflow::HOST,
    parameter: function_parameter,
    publish: publish_function,
};

#[repr(C)]
struct FunctionCodeInput {
    storage: FrameSaveLayout,
    code: dataflow::Span,
    emitter: *mut c_void,
    result: Node,
    flags: u32,
    parameters: usize,
    inputs: dataflow::Span,
    outputs: dataflow::Span,
}

#[repr(C)]
struct FunctionCode { stack: u64, oversized: u32, status: ScalarBodyStatus }

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::emit_function_code"]
    fn emit_function_code(
        context: *mut c_void, input: FunctionCodeInput, abi: FunctionHost,
        storage: RangeFrameHost, scalar: ScalarHost,
    ) -> FunctionCode;
}

#[derive(Clone, Copy)]
enum FunctionParameters<'a> {
    Checked(&'a [CallParameter]),
    Task(Node),
}

impl FunctionParameters<'_> {
    fn len(&self) -> usize {
        match self { Self::Checked(parameters) => parameters.len(), Self::Task(_) => 3 }
    }
}

struct FunctionEmission<'a, 'ir> {
    emitter: *mut Emitter<'ir>,
    parameters: FunctionParameters<'a>,
}

unsafe extern "C" fn function_parameter(context: *const c_void, index: usize) -> Node {
    let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
    match state.parameters {
        FunctionParameters::Checked(parameters) => match &parameters[index].kind {
            CallParameterKind::Value(ty) => Node::ty(ty),
            CallParameterKind::Reference { .. } => Node::EMPTY,
        },
        FunctionParameters::Task(parameter) => parameter,
    }
}

unsafe extern "C" fn publish_function(context: *mut c_void, range: FunctionRange) {
    let state = unsafe { &mut *context.cast::<FunctionEmission<'_, '_>>() };
    let e = unsafe { &mut *state.emitter };
    let slot = range.position;
    let parameter_index = range.index;
    let origin = || match state.parameters {
        FunctionParameters::Checked(parameters) => parameters[parameter_index].origin.clone(),
        FunctionParameters::Task(_) => None,
    };
    let kind = match range.kind {
        FunctionRangeKind::HiddenHome => AbiRangeKind::HiddenResultHome { slot },
        FunctionRangeKind::Home => AbiRangeKind::ParameterHome {
            slot, parameter_index, origin: origin(),
        },
        FunctionRangeKind::Input => AbiRangeKind::ParameterInput {
            slot, parameter_index, origin: origin(),
        },
        FunctionRangeKind::ResultAddress => AbiRangeKind::ResultAddressSave { stack_offset: slot as u32 },
        FunctionRangeKind::ScratchSave => AbiRangeKind::ScratchSave,
        FunctionRangeKind::FrameAllocate => AbiRangeKind::FrameAllocate { bytes: slot as u32 },
        FunctionRangeKind::NonvolatileSave => AbiRangeKind::NonvolatileSave,
        FunctionRangeKind::IntegerResult => AbiRangeKind::IntegerResult,
        FunctionRangeKind::FloatResult => AbiRangeKind::FloatResult,
        FunctionRangeKind::IndirectResult => AbiRangeKind::IndirectResult { stack_offset: slot as u32 },
        FunctionRangeKind::SuccessStatus => AbiRangeKind::FallibleSuccessStatus,
        FunctionRangeKind::NonvolatileRestore => AbiRangeKind::NonvolatileRestore,
        FunctionRangeKind::FrameRelease => AbiRangeKind::FrameRelease { bytes: slot as u32 },
        FunctionRangeKind::ScratchRestore => AbiRangeKind::ScratchRestore,
        FunctionRangeKind::FunctionReturn => AbiRangeKind::FunctionReturn,
    };
    e.record_abi_range(range.start..range.end, kind);
}

fn emit_value(
    body: &ValueCode,
    parameters: &[CallParameter],
    result: Option<&Ty>,
    fallible: bool,
    definition: Option<&SourceOrigin>,
    instance: Option<&str>,
) -> Result<NativeCode, &'static str> {
    let (code, registers) = reads::place(&body.code, &body.registers, &[]);
    let source = ValueSource { code: Span::slice(&code), registers: Span::slice(&registers),
        locals: &body.locals, inputs: Span::slice(&body.inputs), outputs: Span::slice(&body.outputs),
        ir: dataflow::HOST, publish: publish_scalar,
        component_offsets: (std::mem::offset_of!((Scalar, u32), 0) as u32, std::mem::offset_of!((Scalar, u32), 1) as u32) };
    emit_value_source(source, FunctionParameters::Checked(parameters), result, fallible, definition, instance)
}

#[repr(C)]
struct TaskEntryProduct {
    code: Span,
    registers: Span,
    inputs: Span,
    parameter: Node,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_lower::view_entry"]
    fn view_task_entry(owner: usize) -> TaskEntryProduct;
    #[link_name = "bootstrap.task_lower::release_entry"]
    fn release_task_entry(owner: usize);
}

pub(crate) struct TaskEntry(pub(crate) usize);

impl TaskEntry {
    pub(crate) fn emit(&self, name: &str) -> Result<NativeCode, &'static str> {
        let product = unsafe { view_task_entry(self.0) };
        unsafe { emit_task_entry(name, product.code, product.registers, product.inputs, product.parameter) }
    }
}

impl Drop for TaskEntry {
    fn drop(&mut self) {
        unsafe { release_task_entry(self.0) };
    }
}

// These spans borrow the live B entry product until emission returns.
unsafe fn emit_task_entry(name: &str, code: Span, registers: Span, inputs: Span,
    parameter: Node) -> Result<NativeCode, &'static str> {
    let locals = std::collections::BTreeMap::new();
    let source = ValueSource { code, registers, locals: &locals, inputs, outputs: Span::EMPTY,
        ir: dataflow::ENTRY_HOST, publish: publish_entry, component_offsets: (4, 0) };
    emit_value_source(source, FunctionParameters::Task(parameter), None, true, None, Some(name))
}

struct ValueSource<'a> {
    code: Span,
    registers: Span,
    locals: &'a std::collections::BTreeMap<usize, Ty>,
    inputs: Span,
    outputs: Span,
    ir: dataflow::Host,
    publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
    component_offsets: (u32, u32),
}

fn emit_value_source(
    source: ValueSource<'_>, parameters: FunctionParameters<'_>, result: Option<&Ty>, fallible: bool,
    definition: Option<&SourceOrigin>, instance: Option<&str>,
) -> Result<NativeCode, &'static str> {
    let frame = NativeFrame::scalar(source.code, source.registers, source.ir, source.locals,
        PrivateSlots::default(), source.inputs, source.outputs);
    let flags = u32::from(fallible) | (frame.result.uses_r15 << 1);
    let abi = FunctionAbi { definition: definition.cloned(), instance: instance.map(str::to_owned), ranges: Vec::new() };
    let mut e = Emitter::entry(frame, Some(abi), &[], 0);

    let emitter = std::ptr::from_mut(&mut e);
    let input = FunctionCodeInput {
        storage: e.frame.result.storage,
        code: source.code,
        emitter: emitter.cast(),
        result: result.map_or(Node::EMPTY, Node::ty),
        flags,
        parameters: parameters.len(),
        inputs: source.inputs,
        outputs: source.outputs,
    };
    let mut emission = FunctionEmission { emitter, parameters };
    let function = FunctionHost { ir: source.ir, ..FUNCTION_HOST };
    let mut scalar = unsafe { ScalarHost::new(emitter.cast()) };
    scalar.publish = source.publish;
    (scalar.abi_scalar_offset, scalar.abi_field_offset) = source.component_offsets;
    let compiled = unsafe {
        emit_function_code(
            std::ptr::from_mut(&mut emission).cast(), input, function, RANGE_FRAME_HOST, scalar,
        )
    };
    if compiled.oversized != 0 {
        return Err("应用栈帧超出x64地址编码");
    }
    compiled.status.result()?;
    Ok(e.finish(compiled.stack as u32))
}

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
    #[link_name = "bootstrap.cpu_range::cpu_range_plan"]
    fn cpu_range_plan(pass: Pass, value_bytes: u32, has_head: u32, counted: u32, buffers: usize) -> RangePlan;
    #[link_name = "bootstrap.native_entries::prepare_collective_body"]
    fn prepare_collective_body(input: RangeInput, plan: RangePlan, context: *mut c_void,
        writer: RangeHost, placement: RangePlacement) -> RangeBody;
}

#[repr(C)]
struct RangePlacement {
    live: *mut PrivateSlots,
    place: unsafe extern "C" fn(*mut c_void, *mut RangeBody) -> Span,
}

struct RangeWriter<'a> {
    code: *mut Vec<Inst>,
    writes: &'a [usize],
    registers: &'a mut Vec<Scalar>,
    locals: &'a mut std::collections::BTreeMap<usize, Ty>,
    reduction: &'a CustomReduction,
    live: *mut PrivateSlots,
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
    unsafe { &mut *writer.live }.insert(if local { PrivateSlot::Local(slot) } else { PrivateSlot::Register(slot) });
}

unsafe extern "C" fn place_collective_reads(context: *mut c_void, phases: *mut RangeBody) -> Span {
    let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
    let code = unsafe { &mut *writer.code };
    reads::place_phases(code, writer.registers, writer.writes, unsafe { &mut (*phases).ends });
    Span::slice(code)
}

const RANGE_HOST: RangeHost = RangeHost {
    ir: dataflow::HOST,
    reg: range_reg, local: range_local, put: range_put,
    move_block: crate::optimize::move_code, branch: range_branch, size: range_size, keep_slot: keep_range_slot,
};

#[repr(C)]
struct CustomRangeInput {
    code: Span,
    summary: Span,
    body: RangeBody,
    plan: RangePlan,
    storage: FrameSaveLayout,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::emit_custom_range"]
    fn emit_custom_range(
        emitter: *mut c_void, input: CustomRangeInput, scalar: ScalarHost, frame: RangeFrameHost,
    ) -> RangeBodyProduct;
}

pub(super) fn emit_custom(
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
    let kernel = crate::optimize::prepare_cpu_reduction(r, plan.project, plan.identity);
    let mut lowered = kernel.stage;
    let [_, mut project, mut combine] = kernel.parts;

    let mut yes = Vec::new();
    let mut no = Vec::new();
    let mut live = PrivateSlots::default();
    let code = &raw mut lowered.code;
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
            body: code, yes: &mut yes, no: &mut no,
            project: &mut project, combine: &mut combine,
        },
    };
    let placement = RangePlacement { live: &mut live, place: place_collective_reads };
    let mut writer = RangeWriter {
        code, writes: &stage.writes, registers: &mut lowered.registers,
        locals: &mut lowered.locals, reduction: r, live: placement.live,
    };
    let body = unsafe {
        prepare_collective_body(input, plan, std::ptr::from_mut(&mut writer).cast(), RANGE_HOST, placement)
    };
    let frame = NativeFrame::scalar(Span::slice(&lowered.code), Span::slice(&lowered.registers), dataflow::HOST, &lowered.locals, live, Span::EMPTY, Span::EMPTY);
    let mut e = Emitter::entry(frame, None, &program.textures, plan.buffer_count);
    let emitter = std::ptr::from_mut(&mut e);
    let input = CustomRangeInput {
        code: Span::slice(&lowered.code), summary: Span::slice(&r.ty.components),
        body, plan, storage: e.frame.result.storage,
    };
    let emitted = unsafe {
        emit_custom_range(emitter.cast(), input, ScalarHost::new(emitter.cast()), RANGE_FRAME_HOST)
    };
    emitted.finish(e, "原生集合栈帧超过 x64 范围函数 ABI")
}
