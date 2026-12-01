//! 普通函数入口／结果使用 Windows x64 ABI；栈布局与调用活跃性复用原后端。
use super::*;
use crate::native::{AbiRangeKind, FunctionAbi};
pub(crate) fn emit(body: &ValueCode) -> Result<NativeCode, &'static str> {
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
use super::external::{abi_component, AbiComponent, CallValueLoan};
use crate::ir::dataflow::{self, Node};
use structure::{ScalarBodyStatus, ScalarHost};
use std::ffi::c_void;

#[repr(C)]
struct FunctionParameter {
    ty: Node,
    values: usize,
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
    parameter: unsafe extern "C" fn(*const c_void, usize) -> FunctionParameter,
    loan: unsafe extern "C" fn(*const c_void, usize, usize, usize) -> CallValueLoan,
    component: AbiComponent,
    publish: unsafe extern "C" fn(*mut c_void, FunctionRange),
    result: unsafe extern "C" fn(*const c_void) -> CallValueLoan,
}

const FUNCTION_HOST: FunctionHost = FunctionHost {
    ir: dataflow::HOST,
    parameter: function_parameter,
    loan: function_loan,
    component: abi_component,
    publish: publish_function,
    result: result_value,
};

#[repr(C)]
struct FunctionCodeInput {
    data_end: u64,
    code: dataflow::Span,
    emitter: *mut c_void,
    result: Node,
    flags: u32,
    parameters: usize,
    inputs: usize,
    outputs: usize,
    saved: usize,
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

struct FunctionEmission<'a, 'ir> {
    emitter: *mut Emitter<'ir>,
    parameters: &'a [CallParameter],
    inputs: &'a [Reg],
    outputs: &'a [Reg],
    fields: &'a [(Scalar, u32)],
}

// A native reference parameter carries the two original pointer words.
const REFERENCE_FIELDS: [(Scalar, u32); 2] = [(Scalar::U32, 0), (Scalar::U32, 4)];

unsafe extern "C" fn function_parameter(context: *const c_void, index: usize) -> FunctionParameter {
    let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
    match &state.parameters[index].kind {
        CallParameterKind::Value(ty) => FunctionParameter { ty: Node::ty(ty), values: ty.components.len() },
        CallParameterKind::Reference { .. } => FunctionParameter { ty: Node::EMPTY, values: REFERENCE_FIELDS.len() },
    }
}

unsafe extern "C" fn function_loan(context: *const c_void, index: usize, first: usize, count: usize) -> CallValueLoan {
    let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
    let fields = match &state.parameters[index].kind {
        CallParameterKind::Value(ty) => ty.components.as_slice(),
        CallParameterKind::Reference { .. } => &REFERENCE_FIELDS,
    };
    let e = unsafe { &*state.emitter };
    CallValueLoan::new(fields, &state.inputs[first..first + count], e)
}

unsafe extern "C" fn publish_function(context: *mut c_void, range: FunctionRange) {
    let state = unsafe { &mut *context.cast::<FunctionEmission<'_, '_>>() };
    let e = unsafe { &mut *state.emitter };
    let slot = range.position;
    let parameter_index = range.index;
    let kind = match range.kind {
        FunctionRangeKind::HiddenHome => AbiRangeKind::HiddenResultHome { slot },
        FunctionRangeKind::Home => AbiRangeKind::ParameterHome {
            slot, parameter_index, origin: state.parameters[parameter_index].origin.clone(),
        },
        FunctionRangeKind::Input => AbiRangeKind::ParameterInput {
            slot, parameter_index, origin: state.parameters[parameter_index].origin.clone(),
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

unsafe extern "C" fn result_value(context: *const c_void) -> CallValueLoan {
    let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
    let e = unsafe { &*state.emitter };
    CallValueLoan::new(state.fields, state.outputs, e)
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
    let mut graph = allocation::Graph::with_live(
        &code,
        &registers,
        &body.locals,
        body.outputs
            .iter()
            .map(|&r| PrivateSlot::Register(r))
            .collect(),
    );
    graph.function_inputs(&body.inputs);
    let allocation = Allocation::new(&body.locals, &mut graph, false);
    let needs_r15 = u32::from(graph.needs_r15);
    drop(graph);
    let layout = Frame::new(&allocation, None);
    let flags = u32::from(fallible) | (needs_r15 << 1);
    let mut e = Emitter {
        tile_reads: super::Span::EMPTY,
        unwind: Vec::new(),
        prolog: 0,
        probe: 0,
        code: Vec::new(),
        relocations: Vec::new(),
        calls: Vec::new(),
        operation_ranges: Vec::new(),
        function_abi: Some(FunctionAbi {
            definition: definition.cloned(), instance: instance.map(str::to_owned), ranges: Vec::new(),
        }),
        literals: LiteralUses::default(),
        registers: &registers,
        tiles: &[],
        range_origin: OperationOrigin::default(),
        workgroup: Stage::DEFAULT_WORKGROUP_WIDTH,
        buffer_count: 0,
        textures: &[],
        allocation,
        frame: layout,
    };

    let fields = result.map_or(&[][..], |ty| ty.components.as_slice());
    let emitter = std::ptr::from_mut(&mut e);
    let input = FunctionCodeInput {
        data_end: e.frame.end,
        code: dataflow::Span::slice(&code),
        emitter: emitter.cast(),
        result: result.map_or(Node::EMPTY, Node::ty),
        flags,
        parameters: parameters.len(),
        inputs: body.inputs.len(),
        outputs: body.outputs.len(),
        saved: e.frame.saved_count,
    };
    let mut emission = FunctionEmission {
        emitter, parameters, inputs: &body.inputs, outputs: &body.outputs, fields,
    };
    let compiled = unsafe {
        emit_function_code(
            std::ptr::from_mut(&mut emission).cast(), input, FUNCTION_HOST, RANGE_FRAME_HOST,
            ScalarHost::new(emitter.cast()),
        )
    };
    if compiled.oversized != 0 {
        return Err("应用栈帧超出x64地址编码");
    }
    compiled.status.result()?;
    Ok(e.finish(compiled.stack as u32))
}
