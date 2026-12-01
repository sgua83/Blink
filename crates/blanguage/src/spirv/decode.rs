//! Read-only SPIR-V module facts; parsing is independent of shader generation and execution.
use rspirv::{binary::{ParseAction as Action, Consumer}, dr::{Instruction, ModuleHeader, Operand}, spirv::Op};
use std::{error::Error, ffi::c_void, fmt, ptr};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DecodeError {
    /// The actual failing instruction start, or a known header field; None means unavailable.
    pub offset_words: Option<usize>,
    pub reason: String,
}
impl fmt::Display for DecodeError {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.offset_words {
            Some(offset) => write!(out, "SPIR-V decode failed at word {offset} / byte {}: {}", offset * 4, self.reason),
            None => write!(out, "SPIR-V decode failed (position unavailable): {}", self.reason),
        }
    }
}
impl Error for DecodeError {}

#[repr(C)]
#[derive(Clone, Copy)]
struct Text {
    bytes: *const u8,
    count: u64,
}

impl Text {
    const MISSING: Self = Self { bytes: ptr::null(), count: 0 };

    fn new(value: &str) -> Self {
        Self { bytes: value.as_ptr(), count: value.len() as u64 }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Words {
    data: *const u32,
    count: u64,
}

#[repr(C)]
#[derive(Default)]
struct Bindings {
    nodes: *mut c_void,
    count: u64,
    names: u64,
    imports: u64,
}

#[repr(C)]
#[derive(Default)]
struct Observation {
    cursor: u64,
    entry_count: u64,
    sets: Bindings,
    set_capacity: u64,
}

impl Drop for Observation {
    fn drop(&mut self) {
        unsafe { release(self) };
    }
}

#[repr(u32)]
enum OperandForm { Symbol, Id, Bits32, Bits64, String, ExtInteger, SpecOpcode }

#[repr(C)]
struct OperandFacts {
    kind: Text,
    text: Text,
    number: u64,
    form: OperandForm,
}

#[repr(u32)]
enum DetailKind { None, Entry, Import, Extended }

#[repr(C)]
struct Detail {
    name: Text,
    model: Text,
    first: u32,
    second: u32,
    kind: DetailKind,
}

#[repr(C)]
struct InstructionFacts {
    name: Text,
    detail: Detail,
    operands: u64,
    type_id: u32,
    result_id: u32,
    has_type: u32,
    has_result: u32,
}

type Append = unsafe extern "C" fn(*mut String, *const u8, u64);

#[repr(C)]
struct Host<'a> {
    context: *mut Frame<'a>,
    summary: *mut String,
    instructions: *mut String,
    operand: unsafe extern "C" fn(*mut Frame<'a>, u64) -> OperandFacts,
    extension: unsafe extern "C" fn(*mut Frame<'a>, u32) -> Text,
    append: Append,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_observation::complete_instruction_prefix"]
    fn complete_instruction_prefix(input: Words) -> u64;
    #[link_name = "bootstrap.spirv_observation::begin"]
    fn begin(state: &mut Observation, input: Words, output: *mut String, append: Append);
    #[link_name = "bootstrap.spirv_observation::write_instruction"]
    fn write_instruction(state: &mut Observation, input: Words, instruction: InstructionFacts, host: Host<'_>) -> u32;
    #[link_name = "bootstrap.spirv_observation::end"]
    fn end(output: *mut String, instructions: Text, append: Append);
    #[link_name = "bootstrap.spirv_observation::release"]
    fn release(state: &mut Observation);
}

unsafe extern "C" fn append(output: *mut String, bytes: *const u8, count: u64) {
    let bytes = unsafe { std::slice::from_raw_parts(bytes, count as usize) };
    // B writes complete UTF-8 spans, ASCII literals and ASCII escapes.
    unsafe { &mut *output }.push_str(unsafe { std::str::from_utf8_unchecked(bytes) });
}

fn kind(value: &Operand) -> &'static str {
    macro_rules! kinds { ($($name:ident),* $(,)?) => { match value { $(Operand::$name(_) => stringify!($name),)* } }; }
    kinds!(ImageOperands, FPFastMathMode, SelectionControl, LoopControl, FunctionControl,
        MemorySemantics, MemoryAccess, KernelProfilingInfo, RayFlags, FragmentShadingRate,
        RawAccessChainOperands, SourceLanguage, ExecutionModel, AddressingModel, MemoryModel,
        ExecutionMode, StorageClass, Dim, SamplerAddressingMode, SamplerFilterMode, ImageFormat,
        ImageChannelOrder, ImageChannelDataType, FPRoundingMode, FPDenormMode, QuantizationModes,
        FPOperationMode, OverflowModes, LinkageType, AccessQualifier, HostAccessQualifier,
        FunctionParameterAttribute, Decoration, BuiltIn, Scope, GroupOperation, KernelEnqueueFlags,
        Capability, RayQueryIntersection, RayQueryCommittedIntersectionType, RayQueryCandidateIntersectionType,
        PackedVectorFormat, CooperativeMatrixOperands, CooperativeMatrixLayout, CooperativeMatrixUse,
        CooperativeMatrixReduce, TensorClampMode, TensorAddressingOperands, InitializationModeQualifier,
        LoadCacheControl, StoreCacheControl, NamedMaximumNumberOfRegisters, MatrixMultiplyAccumulateOperands,
        FPEncoding, CooperativeVectorMatrixLayout, ComponentType, TensorOperands,
        IdMemorySemantics, IdScope, IdRef, LiteralBit32, LiteralBit64, LiteralExtInstInteger,
        LiteralSpecConstantOpInteger, LiteralString)
}
struct Frame<'a> {
    instruction: &'a Instruction,
    label: String,
}

unsafe extern "C" fn operand(context: *mut Frame<'_>, index: u64) -> OperandFacts {
    let frame = unsafe { &mut *context };
    let value = &frame.instruction.operands[index as usize];
    use OperandForm::*;
    let (form, number, text) = match value {
        Operand::IdRef(value) | Operand::IdScope(value) | Operand::IdMemorySemantics(value) =>
            (Id, u64::from(*value), Text::MISSING),
        Operand::LiteralBit32(value) => (Bits32, u64::from(*value), Text::MISSING),
        Operand::LiteralBit64(value) => (Bits64, *value, Text::MISSING),
        Operand::LiteralString(value) => (String, 0, Text::new(value)),
        Operand::LiteralExtInstInteger(value) => (ExtInteger, u64::from(*value), Text::MISSING),
        Operand::LiteralSpecConstantOpInteger(value) => (SpecOpcode, *value as u64, Text::MISSING),
        _ => {
            frame.label.clear();
            fmt::Write::write_fmt(&mut frame.label, format_args!("{value:?}")).unwrap();
            (Symbol, 0, Text::new(&frame.label))
        }
    };
    OperandFacts { kind: Text::new(kind(value)), text, number, form }
}

unsafe extern "C" fn extension(context: *mut Frame<'_>, number: u32) -> Text {
    let Some(value) = rspirv::spirv::GlslStd450Op::from_u32(number) else {
        return Text::MISSING;
    };
    let label = unsafe { &mut (*context).label };
    label.clear();
    fmt::Write::write_fmt(label, format_args!("{value:?}")).unwrap();
    Text::new(label)
}

fn annotation(inst: &Instruction, model_label: &mut String) -> Detail {
    let mut detail = Detail {
        name: Text::MISSING,
        model: Text::MISSING,
        first: 0,
        second: 0,
        kind: DetailKind::None,
    };
    match (inst.class.opcode, inst.operands.as_slice()) {
        (Op::ExtInstImport, [Operand::LiteralString(_)]) => {
            detail.kind = DetailKind::Import;
        }
        (Op::EntryPoint, [Operand::ExecutionModel(model), Operand::IdRef(entry), Operand::LiteralString(name), ..]) => {
            fmt::Write::write_fmt(model_label, format_args!("{model:?}")).unwrap();
            detail = Detail {
                name: Text::new(name),
                model: Text::new(model_label),
                first: *model as u32,
                second: *entry,
                kind: DetailKind::Entry,
            };
        }
        (Op::ExtInst, [Operand::IdRef(set), Operand::LiteralExtInstInteger(number), ..]) => {
            detail.first = *set;
            detail.second = *number;
            detail.kind = DetailKind::Extended;
        }
        _ => {}
    }
    detail
}

struct Query {
    input: Words,
    state: Observation,
    header: bool,
    output: String,
    instructions: String,
}

impl Consumer for Query {
    fn initialize(&mut self) -> Action { Action::Continue }
    fn finalize(&mut self) -> Action { Action::Continue }

    fn consume_header(&mut self, _: ModuleHeader) -> Action {
        self.header = true;
        unsafe { begin(&mut self.state, self.input, &mut self.output, append) };
        Action::Continue
    }

    fn consume_instruction(&mut self, inst: Instruction) -> Action {
        let opcode = format!("Op{:?}", inst.class.opcode);
        let mut model_label = String::new();
        let facts = InstructionFacts {
            name: Text::new(&opcode),
            detail: annotation(&inst, &mut model_label),
            operands: inst.operands.len() as u64,
            type_id: inst.result_type.unwrap_or(0),
            result_id: inst.result_id.unwrap_or(0),
            has_type: u32::from(inst.result_type.is_some()),
            has_result: u32::from(inst.result_id.is_some()),
        };
        let mut frame = Frame { instruction: &inst, label: String::new() };
        let status = unsafe {
            write_instruction(&mut self.state, self.input, facts, Host {
                context: &mut frame,
                summary: &mut self.output,
                instructions: &mut self.instructions,
                operand,
                extension,
                append,
            })
        };
        let reason = match status {
            0 => return Action::Continue,
            1 => "decoded operand is outside its original instruction",
            _ => "decoded operands do not cover the original instruction",
        };
        Action::Error(Box::new(DecodeError {
            offset_words: Some(self.state.cursor as usize),
            reason: reason.into(),
        }))
    }
}

/// Reads every original instruction in order. The grammar decoder and the
/// original words are borrowed synchronously by the Blink output writer.
pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
    let words = Words { data: input.as_ptr(), count: input.len() as u64 };
    let prefix = unsafe { complete_instruction_prefix(words) };
    let mut query = Query {
        input: Words { count: prefix, ..words },
        state: Observation::default(),
        header: false,
        output: String::new(),
        instructions: String::new(),
    };
    rspirv::binary::parse_words(&input[..prefix as usize], &mut query).map_err(|error| DecodeError {
        offset_words: match error {
            rspirv::binary::ParseState::HeaderIncorrect | rspirv::binary::ParseState::EndiannessUnsupported => Some(0),
            _ => query.header.then_some(query.state.cursor as usize),
        },
        reason: error.to_string(),
    })?;
    if prefix != words.count {
        return Err(DecodeError {
            offset_words: Some(prefix as usize),
            reason: "instruction extends past the original module".into(),
        });
    }
    unsafe { end(&mut query.output, Text::new(&query.instructions), append) };
    Ok(query.output)
}
