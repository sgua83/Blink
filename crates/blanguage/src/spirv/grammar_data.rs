//! The SPIR-V catalog and names supplied by the pinned SDK grammar.
use super::{Context, Text};
use rspirv::{
    grammar::{INSTRUCTION_TABLE, LogicalOperand, OperandKind, OperandQuantifier},
    spirv,
};
use std::{ffi::c_void, fmt::Write, ptr};

#[repr(C)]
pub(super) struct Syntax {
    operands: *const c_void,
    count: u64,
    name: Text,
    type_definition: u32,
}

#[repr(C)]
pub(super) struct Logical {
    kind: u32,
    quantifier: u32,
}

#[repr(C)]
pub(super) struct Symbol {
    kind: Text,
    name: Text,
}

#[repr(C)]
pub(super) struct Parameters {
    rows: *const Parameter,
    count: u64,
}

impl Parameters {
    const fn of(rows: &'static [Parameter]) -> Self {
        Self { rows: rows.as_ptr(), count: rows.len() as u64 }
    }
}

#[repr(C)]
struct Parameter {
    mask: u32,
    value: u32,
    operands: *const u32,
    count: u64,
}

impl Parameter {
    const fn flags(value: u32, operands: &'static [u32]) -> Self {
        Self { mask: value, value, operands: operands.as_ptr(), count: operands.len() as u64 }
    }

    const fn value(value: u32, operands: &'static [u32]) -> Self {
        Self { mask: u32::MAX, value, operands: operands.as_ptr(), count: operands.len() as u64 }
    }
}

pub(super) unsafe extern "C" fn syntax(context: *mut Context, opcode: u32) -> Syntax {
    let Some(inst) = INSTRUCTION_TABLE.lookup_opcode(opcode) else {
        return Syntax { operands: ptr::null(), count: 0, name: Text::MISSING, type_definition: 0 };
    };
    let label = unsafe { &mut (*context).label };
    label.clear();
    write!(label, "Op{:?}", inst.opcode).unwrap();
    Syntax {
        operands: inst.operands.as_ptr().cast(),
        count: inst.operands.len() as u64,
        name: Text::new(label),
        type_definition: u32::from(inst.opcode.is_type()),
    }
}

pub(super) unsafe extern "C" fn logical(operands: *const c_void, index: u64) -> Logical {
    let operand = unsafe { &*operands.cast::<LogicalOperand>().add(index as usize) };
    let kind = match operand.kind {
        OperandKind::ImageOperands => 32,
        OperandKind::FPFastMathMode => 33,
        OperandKind::SelectionControl => 34,
        OperandKind::LoopControl => 35,
        OperandKind::FunctionControl => 36,
        OperandKind::MemorySemantics => 37,
        OperandKind::MemoryAccess => 38,
        OperandKind::KernelProfilingInfo => 39,
        OperandKind::RayFlags => 40,
        OperandKind::FragmentShadingRate => 41,
        OperandKind::RawAccessChainOperands => 42,
        OperandKind::SourceLanguage => 43,
        OperandKind::ExecutionModel => 44,
        OperandKind::AddressingModel => 45,
        OperandKind::MemoryModel => 46,
        OperandKind::ExecutionMode => 47,
        OperandKind::StorageClass => 48,
        OperandKind::Dim => 49,
        OperandKind::SamplerAddressingMode => 50,
        OperandKind::SamplerFilterMode => 51,
        OperandKind::ImageFormat => 52,
        OperandKind::ImageChannelOrder => 53,
        OperandKind::ImageChannelDataType => 54,
        OperandKind::FPRoundingMode => 55,
        OperandKind::FPDenormMode => 56,
        OperandKind::QuantizationModes => 57,
        OperandKind::FPOperationMode => 58,
        OperandKind::OverflowModes => 59,
        OperandKind::LinkageType => 60,
        OperandKind::AccessQualifier => 61,
        OperandKind::HostAccessQualifier => 62,
        OperandKind::FunctionParameterAttribute => 63,
        OperandKind::Decoration => 64,
        OperandKind::BuiltIn => 65,
        OperandKind::Scope => 66,
        OperandKind::GroupOperation => 67,
        OperandKind::KernelEnqueueFlags => 68,
        OperandKind::Capability => 69,
        OperandKind::RayQueryIntersection => 70,
        OperandKind::RayQueryCommittedIntersectionType => 71,
        OperandKind::RayQueryCandidateIntersectionType => 72,
        OperandKind::PackedVectorFormat => 73,
        OperandKind::CooperativeMatrixOperands => 74,
        OperandKind::CooperativeMatrixLayout => 75,
        OperandKind::CooperativeMatrixUse => 76,
        OperandKind::CooperativeMatrixReduce => 77,
        OperandKind::TensorClampMode => 78,
        OperandKind::TensorAddressingOperands => 79,
        OperandKind::InitializationModeQualifier => 80,
        OperandKind::LoadCacheControl => 81,
        OperandKind::StoreCacheControl => 82,
        OperandKind::NamedMaximumNumberOfRegisters => 83,
        OperandKind::MatrixMultiplyAccumulateOperands => 84,
        OperandKind::FPEncoding => 85,
        OperandKind::CooperativeVectorMatrixLayout => 86,
        OperandKind::ComponentType => 87,
        OperandKind::TensorOperands => 88,
        OperandKind::IdResultType => 1,
        OperandKind::IdResult => 2,
        OperandKind::IdRef => 3,
        OperandKind::IdScope => 4,
        OperandKind::IdMemorySemantics => 5,
        OperandKind::LiteralInteger => 6,
        OperandKind::LiteralFloat => 6,
        OperandKind::LiteralString => 7,
        OperandKind::LiteralExtInstInteger => 8,
        OperandKind::LiteralSpecConstantOpInteger => 9,
        OperandKind::LiteralContextDependentNumber => 10,
        OperandKind::PairLiteralIntegerIdRef => 11,
        OperandKind::PairIdRefLiteralInteger => 12,
        OperandKind::PairIdRefIdRef => 13,
        _ => unreachable!("extended operand kind in core grammar"),
    };
    let quantifier = match operand.quantifier {
        OperandQuantifier::One => 0,
        OperandQuantifier::ZeroOrOne => 1,
        OperandQuantifier::ZeroOrMore => 2,
    };
    Logical { kind, quantifier }
}

macro_rules! checked_symbol {
    ($value:expr, $kind:literal, $context:expr) => {{
        let name = if let Some(value) = $value {
            let label = unsafe { &mut (*$context).label };
            label.clear();
            write!(label, "{value:?}").unwrap();
            Text::new(label)
        } else {
            Text::MISSING
        };
        Symbol { kind: Text::new($kind), name }
    }};
}

pub(super) unsafe extern "C" fn symbol(context: *mut Context, kind: u32, value: u32) -> Symbol {
    match kind {
        32 => checked_symbol!(spirv::ImageOperands::from_bits(value), "ImageOperands", context),
        33 => checked_symbol!(spirv::FPFastMathMode::from_bits(value), "FPFastMathMode", context),
        34 => checked_symbol!(spirv::SelectionControl::from_bits(value), "SelectionControl", context),
        35 => checked_symbol!(spirv::LoopControl::from_bits(value), "LoopControl", context),
        36 => checked_symbol!(spirv::FunctionControl::from_bits(value), "FunctionControl", context),
        37 => checked_symbol!(spirv::MemorySemantics::from_bits(value), "MemorySemantics", context),
        38 => checked_symbol!(spirv::MemoryAccess::from_bits(value), "MemoryAccess", context),
        39 => checked_symbol!(spirv::KernelProfilingInfo::from_bits(value), "KernelProfilingInfo", context),
        40 => checked_symbol!(spirv::RayFlags::from_bits(value), "RayFlags", context),
        41 => checked_symbol!(spirv::FragmentShadingRate::from_bits(value), "FragmentShadingRate", context),
        42 => checked_symbol!(spirv::RawAccessChainOperands::from_bits(value), "RawAccessChainOperands", context),
        43 => checked_symbol!(spirv::SourceLanguage::from_u32(value), "SourceLanguage", context),
        44 => checked_symbol!(spirv::ExecutionModel::from_u32(value), "ExecutionModel", context),
        45 => checked_symbol!(spirv::AddressingModel::from_u32(value), "AddressingModel", context),
        46 => checked_symbol!(spirv::MemoryModel::from_u32(value), "MemoryModel", context),
        47 => checked_symbol!(spirv::ExecutionMode::from_u32(value), "ExecutionMode", context),
        48 => checked_symbol!(spirv::StorageClass::from_u32(value), "StorageClass", context),
        49 => checked_symbol!(spirv::Dim::from_u32(value), "Dim", context),
        50 => checked_symbol!(spirv::SamplerAddressingMode::from_u32(value), "SamplerAddressingMode", context),
        51 => checked_symbol!(spirv::SamplerFilterMode::from_u32(value), "SamplerFilterMode", context),
        52 => checked_symbol!(spirv::ImageFormat::from_u32(value), "ImageFormat", context),
        53 => checked_symbol!(spirv::ImageChannelOrder::from_u32(value), "ImageChannelOrder", context),
        54 => checked_symbol!(spirv::ImageChannelDataType::from_u32(value), "ImageChannelDataType", context),
        55 => checked_symbol!(spirv::FPRoundingMode::from_u32(value), "FPRoundingMode", context),
        56 => checked_symbol!(spirv::FPDenormMode::from_u32(value), "FPDenormMode", context),
        57 => checked_symbol!(spirv::QuantizationModes::from_u32(value), "QuantizationModes", context),
        58 => checked_symbol!(spirv::FPOperationMode::from_u32(value), "FPOperationMode", context),
        59 => checked_symbol!(spirv::OverflowModes::from_u32(value), "OverflowModes", context),
        60 => checked_symbol!(spirv::LinkageType::from_u32(value), "LinkageType", context),
        61 => checked_symbol!(spirv::AccessQualifier::from_u32(value), "AccessQualifier", context),
        62 => checked_symbol!(spirv::HostAccessQualifier::from_u32(value), "HostAccessQualifier", context),
        63 => checked_symbol!(spirv::FunctionParameterAttribute::from_u32(value), "FunctionParameterAttribute", context),
        64 => checked_symbol!(spirv::Decoration::from_u32(value), "Decoration", context),
        65 => checked_symbol!(spirv::BuiltIn::from_u32(value), "BuiltIn", context),
        66 => checked_symbol!(spirv::Scope::from_u32(value), "Scope", context),
        67 => checked_symbol!(spirv::GroupOperation::from_u32(value), "GroupOperation", context),
        68 => checked_symbol!(spirv::KernelEnqueueFlags::from_u32(value), "KernelEnqueueFlags", context),
        69 => checked_symbol!(spirv::Capability::from_u32(value), "Capability", context),
        70 => checked_symbol!(spirv::RayQueryIntersection::from_u32(value), "RayQueryIntersection", context),
        71 => checked_symbol!(spirv::RayQueryCommittedIntersectionType::from_u32(value), "RayQueryCommittedIntersectionType", context),
        72 => checked_symbol!(spirv::RayQueryCandidateIntersectionType::from_u32(value), "RayQueryCandidateIntersectionType", context),
        73 => checked_symbol!(spirv::PackedVectorFormat::from_u32(value), "PackedVectorFormat", context),
        74 => checked_symbol!(spirv::CooperativeMatrixOperands::from_bits(value), "CooperativeMatrixOperands", context),
        75 => checked_symbol!(spirv::CooperativeMatrixLayout::from_u32(value), "CooperativeMatrixLayout", context),
        76 => checked_symbol!(spirv::CooperativeMatrixUse::from_u32(value), "CooperativeMatrixUse", context),
        77 => checked_symbol!(spirv::CooperativeMatrixReduce::from_bits(value), "CooperativeMatrixReduce", context),
        78 => checked_symbol!(spirv::TensorClampMode::from_u32(value), "TensorClampMode", context),
        79 => checked_symbol!(spirv::TensorAddressingOperands::from_bits(value), "TensorAddressingOperands", context),
        80 => checked_symbol!(spirv::InitializationModeQualifier::from_u32(value), "InitializationModeQualifier", context),
        81 => checked_symbol!(spirv::LoadCacheControl::from_u32(value), "LoadCacheControl", context),
        82 => checked_symbol!(spirv::StoreCacheControl::from_u32(value), "StoreCacheControl", context),
        83 => checked_symbol!(spirv::NamedMaximumNumberOfRegisters::from_u32(value), "NamedMaximumNumberOfRegisters", context),
        84 => checked_symbol!(spirv::MatrixMultiplyAccumulateOperands::from_bits(value), "MatrixMultiplyAccumulateOperands", context),
        85 => checked_symbol!(spirv::FPEncoding::from_u32(value), "FPEncoding", context),
        86 => checked_symbol!(spirv::CooperativeVectorMatrixLayout::from_u32(value), "CooperativeVectorMatrixLayout", context),
        87 => checked_symbol!(spirv::ComponentType::from_u32(value), "ComponentType", context),
        88 => checked_symbol!(spirv::TensorOperands::from_bits(value), "TensorOperands", context),
        _ => unreachable!("operand kind has no SDK symbol"),
    }
}

pub(super) extern "C" fn parameters(kind: u32) -> Parameters {
    match kind {
        32 => Parameters::of(IMAGE_OPERANDS_PARAMETERS),
        35 => Parameters::of(LOOP_CONTROL_PARAMETERS),
        38 => Parameters::of(MEMORY_ACCESS_PARAMETERS),
        47 => Parameters::of(EXECUTION_MODE_PARAMETERS),
        64 => Parameters::of(DECORATION_PARAMETERS),
        79 => Parameters::of(TENSOR_ADDRESSING_OPERANDS_PARAMETERS),
        88 => Parameters::of(TENSOR_OPERANDS_PARAMETERS),
        _ => Parameters::of(&[]),
    }
}

// Operand parameter rows from the pinned rspirv core grammar. The Blink reader
// consumes these in order after each accepted enum or mask value.
const IMAGE_OPERANDS_PARAMETERS: &[Parameter] = &[
    Parameter::flags(spirv::ImageOperands::BIAS.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::LOD.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::GRAD.bits(), &[3, 3]),
    Parameter::flags(spirv::ImageOperands::CONST_OFFSET.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::OFFSET.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::CONST_OFFSETS.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::SAMPLE.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::MIN_LOD.bits(), &[3]),
    Parameter::flags(spirv::ImageOperands::MAKE_TEXEL_AVAILABLE.bits(), &[4]),
    Parameter::flags(spirv::ImageOperands::MAKE_TEXEL_VISIBLE.bits(), &[4]),
    Parameter::flags(spirv::ImageOperands::OFFSETS.bits(), &[3]),
];

const LOOP_CONTROL_PARAMETERS: &[Parameter] = &[
    Parameter::flags(spirv::LoopControl::DEPENDENCY_LENGTH.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::MIN_ITERATIONS.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::MAX_ITERATIONS.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::ITERATION_MULTIPLE.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::PEEL_COUNT.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::PARTIAL_COUNT.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::INITIATION_INTERVAL_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::MAX_CONCURRENCY_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::DEPENDENCY_ARRAY_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::PIPELINE_ENABLE_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::LOOP_COALESCE_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::MAX_INTERLEAVING_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::SPECULATED_ITERATIONS_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::LOOP_COUNT_ALTERA.bits(), &[6]),
    Parameter::flags(spirv::LoopControl::MAX_REINVOCATION_DELAY_ALTERA.bits(), &[6]),
];

const MEMORY_ACCESS_PARAMETERS: &[Parameter] = &[
    Parameter::flags(spirv::MemoryAccess::ALIGNED.bits(), &[6]),
    Parameter::flags(spirv::MemoryAccess::MAKE_POINTER_AVAILABLE.bits(), &[4]),
    Parameter::flags(spirv::MemoryAccess::MAKE_POINTER_VISIBLE.bits(), &[4]),
    Parameter::flags(spirv::MemoryAccess::ALIAS_SCOPE_INTEL_MASK.bits(), &[3]),
    Parameter::flags(spirv::MemoryAccess::NO_ALIAS_INTEL_MASK.bits(), &[3]),
];

const EXECUTION_MODE_PARAMETERS: &[Parameter] = &[
    Parameter::value(spirv::ExecutionMode::Invocations as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::LocalSize as u32, &[6, 6, 6]),
    Parameter::value(spirv::ExecutionMode::LocalSizeHint as u32, &[6, 6, 6]),
    Parameter::value(spirv::ExecutionMode::OutputVertices as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::VecTypeHint as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::SubgroupSize as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::SubgroupsPerWorkgroup as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::SubgroupsPerWorkgroupId as u32, &[3]),
    Parameter::value(spirv::ExecutionMode::LocalSizeId as u32, &[3, 3, 3]),
    Parameter::value(spirv::ExecutionMode::LocalSizeHintId as u32, &[3, 3, 3]),
    Parameter::value(spirv::ExecutionMode::DenormPreserve as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::DenormFlushToZero as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::SignedZeroInfNanPreserve as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::RoundingModeRTE as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::RoundingModeRTZ as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::TileShadingRateQCOM as u32, &[6, 6, 6]),
    Parameter::value(spirv::ExecutionMode::IsApiEntryAMDX as u32, &[3]),
    Parameter::value(spirv::ExecutionMode::MaxNodeRecursionAMDX as u32, &[3]),
    Parameter::value(spirv::ExecutionMode::StaticNumWorkgroupsAMDX as u32, &[3, 3, 3]),
    Parameter::value(spirv::ExecutionMode::ShaderIndexAMDX as u32, &[3]),
    Parameter::value(spirv::ExecutionMode::MaxNumWorkgroupsAMDX as u32, &[3, 3, 3]),
    Parameter::value(spirv::ExecutionMode::SharesInputWithAMDX as u32, &[3, 3]),
    Parameter::value(spirv::ExecutionMode::OutputPrimitivesEXT as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::SharedLocalMemorySizeINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::RoundingModeRTPINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::RoundingModeRTNINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::FloatingPointModeALTINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::FloatingPointModeIEEEINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::MaxWorkgroupSizeINTEL as u32, &[6, 6, 6]),
    Parameter::value(spirv::ExecutionMode::MaxWorkDimINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::NumSIMDWorkitemsINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::SchedulerTargetFmaxMhzINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::FPFastMathDefault as u32, &[3, 3]),
    Parameter::value(spirv::ExecutionMode::StreamingInterfaceINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::RegisterMapInterfaceINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::NamedBarrierCountINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::MaximumRegistersINTEL as u32, &[6]),
    Parameter::value(spirv::ExecutionMode::MaximumRegistersIdINTEL as u32, &[3]),
    Parameter::value(spirv::ExecutionMode::NamedMaximumRegistersINTEL as u32, &[83]),
];

const DECORATION_PARAMETERS: &[Parameter] = &[
    Parameter::value(spirv::Decoration::SpecId as u32, &[6]),
    Parameter::value(spirv::Decoration::ArrayStride as u32, &[6]),
    Parameter::value(spirv::Decoration::MatrixStride as u32, &[6]),
    Parameter::value(spirv::Decoration::BuiltIn as u32, &[65]),
    Parameter::value(spirv::Decoration::UniformId as u32, &[4]),
    Parameter::value(spirv::Decoration::Stream as u32, &[6]),
    Parameter::value(spirv::Decoration::Location as u32, &[6]),
    Parameter::value(spirv::Decoration::Component as u32, &[6]),
    Parameter::value(spirv::Decoration::Index as u32, &[6]),
    Parameter::value(spirv::Decoration::Binding as u32, &[6]),
    Parameter::value(spirv::Decoration::DescriptorSet as u32, &[6]),
    Parameter::value(spirv::Decoration::Offset as u32, &[6]),
    Parameter::value(spirv::Decoration::XfbBuffer as u32, &[6]),
    Parameter::value(spirv::Decoration::XfbStride as u32, &[6]),
    Parameter::value(spirv::Decoration::FuncParamAttr as u32, &[63]),
    Parameter::value(spirv::Decoration::FPRoundingMode as u32, &[55]),
    Parameter::value(spirv::Decoration::FPFastMathMode as u32, &[33]),
    Parameter::value(spirv::Decoration::LinkageAttributes as u32, &[7, 60]),
    Parameter::value(spirv::Decoration::InputAttachmentIndex as u32, &[6]),
    Parameter::value(spirv::Decoration::Alignment as u32, &[6]),
    Parameter::value(spirv::Decoration::MaxByteOffset as u32, &[6]),
    Parameter::value(spirv::Decoration::AlignmentId as u32, &[3]),
    Parameter::value(spirv::Decoration::MaxByteOffsetId as u32, &[3]),
    Parameter::value(spirv::Decoration::NodeSharesPayloadLimitsWithAMDX as u32, &[3]),
    Parameter::value(spirv::Decoration::NodeMaxPayloadsAMDX as u32, &[3]),
    Parameter::value(spirv::Decoration::PayloadNodeNameAMDX as u32, &[3]),
    Parameter::value(spirv::Decoration::PayloadNodeBaseIndexAMDX as u32, &[3]),
    Parameter::value(spirv::Decoration::PayloadNodeArraySizeAMDX as u32, &[3]),
    Parameter::value(spirv::Decoration::ArrayStrideIdEXT as u32, &[3]),
    Parameter::value(spirv::Decoration::OffsetIdEXT as u32, &[3]),
    Parameter::value(spirv::Decoration::SecondaryViewportRelativeNV as u32, &[6]),
    Parameter::value(spirv::Decoration::MemberOffsetNV as u32, &[6]),
    Parameter::value(spirv::Decoration::BankNV as u32, &[6]),
    Parameter::value(spirv::Decoration::SIMTCallINTEL as u32, &[6]),
    Parameter::value(spirv::Decoration::ClobberINTEL as u32, &[7]),
    Parameter::value(spirv::Decoration::FuncParamIOKindINTEL as u32, &[6]),
    Parameter::value(spirv::Decoration::GlobalVariableOffsetINTEL as u32, &[6]),
    Parameter::value(spirv::Decoration::CounterBuffer as u32, &[3]),
    Parameter::value(spirv::Decoration::UserSemantic as u32, &[7]),
    Parameter::value(spirv::Decoration::UserTypeGOOGLE as u32, &[7]),
    Parameter::value(spirv::Decoration::FunctionRoundingModeINTEL as u32, &[6, 55]),
    Parameter::value(spirv::Decoration::FunctionDenormModeINTEL as u32, &[6, 56]),
    Parameter::value(spirv::Decoration::MemoryALTERA as u32, &[7]),
    Parameter::value(spirv::Decoration::NumbanksALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::BankwidthALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MaxPrivateCopiesALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MaxReplicatesALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MergeALTERA as u32, &[7, 7]),
    Parameter::value(spirv::Decoration::BankBitsALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::ForcePow2DepthALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::StridesizeALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::WordsizeALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::CacheSizeALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::PrefetchALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MathOpDSPModeALTERA as u32, &[6, 6]),
    Parameter::value(spirv::Decoration::AliasScopeINTEL as u32, &[3]),
    Parameter::value(spirv::Decoration::NoAliasINTEL as u32, &[3]),
    Parameter::value(spirv::Decoration::InitiationIntervalALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MaxConcurrencyALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::PipelineEnableALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::BufferLocationALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::IOPipeStorageALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::FunctionFloatingPointModeINTEL as u32, &[6, 58]),
    Parameter::value(spirv::Decoration::FPMaxErrorDecorationINTEL as u32, &[6]),
    Parameter::value(spirv::Decoration::LatencyControlLabelALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::LatencyControlConstraintALTERA as u32, &[6, 6, 6]),
    Parameter::value(spirv::Decoration::MMHostInterfaceAddressWidthALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MMHostInterfaceDataWidthALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MMHostInterfaceLatencyALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MMHostInterfaceReadWriteModeALTERA as u32, &[61]),
    Parameter::value(spirv::Decoration::MMHostInterfaceMaxBurstALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::MMHostInterfaceWaitRequestALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::HostAccessINTEL as u32, &[62, 7]),
    Parameter::value(spirv::Decoration::InitModeALTERA as u32, &[80]),
    Parameter::value(spirv::Decoration::ImplementInRegisterMapALTERA as u32, &[6]),
    Parameter::value(spirv::Decoration::ConditionalINTEL as u32, &[3]),
    Parameter::value(spirv::Decoration::CacheControlLoadINTEL as u32, &[6, 81]),
    Parameter::value(spirv::Decoration::CacheControlStoreINTEL as u32, &[6, 82]),
];

const TENSOR_ADDRESSING_OPERANDS_PARAMETERS: &[Parameter] = &[
    Parameter::flags(spirv::TensorAddressingOperands::TENSOR_VIEW.bits(), &[3]),
    Parameter::flags(spirv::TensorAddressingOperands::DECODE_FUNC.bits(), &[3]),
];

const TENSOR_OPERANDS_PARAMETERS: &[Parameter] = &[
    Parameter::flags(spirv::TensorOperands::OUT_OF_BOUNDS_VALUE_ARM.bits(), &[3]),
    Parameter::flags(spirv::TensorOperands::MAKE_ELEMENT_AVAILABLE_ARM.bits(), &[3]),
    Parameter::flags(spirv::TensorOperands::MAKE_ELEMENT_VISIBLE_ARM.bits(), &[3]),
];

