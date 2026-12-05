//! Borrowed Rust SDK IR for the shared Blink report writer.
use super::*;
use crate::json::ArtifactSink;
use std::{ffi::c_void, ptr, slice, str};

#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)]
pub(super) enum Record {
    Prefix = 0,
    Selection = 1,
    Region = 2,
    Relation = 3,
    Fact = 4,
    BitsPair = 5,
    Alias = 6,
    Stride = 7,
    Indexed = 8,
    Storage = 9,
    Reference = 10,
    Target = 11,
    Parameter = 12,
    #[cfg(feature = "compiler")]
    ParameterInput = 13,
    #[cfg(feature = "compiler")]
    ParameterOrigin = 14,
    #[cfg(feature = "compiler")]
    ArgumentOrigin = 15,
    Argument = 16,
    MemoryAccess = 17,
    Texture = 18,
    AtomicOperation = 19,
    RayResult = 20,
    BinaryOperator = 21,
    DivisionResult = 22,
    Divisor = 23,
    Instruction = 24,
    Component = 25,
    Local = 26,
    ValueCode = 27,
    Function = 28,
    Reduction = 29,
    ReductionSpec = 30,
    CustomReduction = 31,
    Operation = 32,
    SortKey = 33,
    Tile = 34,
    TileBinding = 35,
    Stage = 36,
    #[cfg(feature = "compiler")]
    ReductionKernel = 37,
    #[cfg(feature = "compiler")]
    TextureBinding = 38,
    #[cfg(feature = "compiler")]
    SameLength = 39,
    #[cfg(feature = "compiler")]
    Program = 40,
    #[cfg(feature = "compiler")]
    Resources = 41,
    #[cfg(feature = "compiler")]
    ResourceProgram = 42,
    #[cfg(feature = "compiler")]
    Application = 43,
    #[cfg(feature = "compiler")]
    Module = 44,
    #[cfg(feature = "compiler")]
    SourceOrigin = 45,
    #[cfg(feature = "compiler")]
    SourceDeclaration = 46,
    #[cfg(feature = "compiler")]
    InlineSite = 47,
    #[cfg(feature = "compiler")]
    DomainSite = 48,
    #[cfg(feature = "compiler")]
    SourceSite = 49,
    #[cfg(feature = "compiler")]
    ValueCodeEntry = 50,
    #[cfg(feature = "compiler")]
    OriginCapture = 51,
    #[cfg(feature = "compiler")]
    OperationOrigin = 52,
    #[cfg(feature = "compiler")]
    StageForBound = 53,
    #[cfg(feature = "compiler")]
    StageForIteration = 54,
    #[cfg(feature = "compiler")]
    ExpressionReuse = 55,
    #[cfg(feature = "compiler")]
    LocalReadForward = 56,
    #[cfg(feature = "compiler")]
    IndexedStoreReadForward = 57,
    #[cfg(feature = "compiler")]
    InputReadForward = 58,
    #[cfg(feature = "compiler")]
    ReductionInputReadForward = 59,
    #[cfg(feature = "compiler")]
    EliminatedOperation = 60,
    #[cfg(feature = "compiler")]
    OriginInterval = 61,
    #[cfg(feature = "compiler")]
    GeneratedOrigin = 62,
    #[cfg(feature = "compiler")]
    GenerationAnchor = 63,
}
#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)]
enum List {
    Intervals = 0,
    Registers = 1,
    Aliases = 2,
    Components = 3,
    Arguments = 4,
    MemoryAccesses = 5,
    Instructions = 6,
    Scalars = 7,
    SortKeys = 8,
    Relations = 9,
    Facts = 10,
    Tiles = 11,
    Strings = 12,
    #[cfg(feature = "compiler")]
    TextureBindings = 13,
    #[cfg(feature = "compiler")]
    LengthRequirements = 14,
    Stages = 15,
    Types = 16,
    Functions = 17,
    Locals = 18,
    FunctionParameters = 19,
    #[cfg(feature = "compiler")]
    Invariants = 20,
    #[cfg(feature = "compiler")]
    ResourcePrograms = 21,
    #[cfg(feature = "compiler")]
    ApplicationImports = 22,
    #[cfg(feature = "compiler")]
    ModuleImports = 23,
    #[cfg(feature = "compiler")]
    ModuleExports = 24,
    #[cfg(feature = "compiler")]
    OriginInlineSites = 25,
    #[cfg(feature = "compiler")]
    OriginDomainSites = 26,
    #[cfg(feature = "compiler")]
    OriginOperations = 27,
    #[cfg(feature = "compiler")]
    OriginForIterations = 28,
    #[cfg(feature = "compiler")]
    OriginReuseResults = 29,
    #[cfg(feature = "compiler")]
    OriginExpressionReuse = 30,
    #[cfg(feature = "compiler")]
    OriginLocalReads = 31,
    #[cfg(feature = "compiler")]
    OriginIndexedReads = 32,
    #[cfg(feature = "compiler")]
    OriginInputs = 33,
    #[cfg(feature = "compiler")]
    OriginReductionInputs = 34,
    #[cfg(feature = "compiler")]
    OriginEliminated = 35,
    #[cfg(feature = "compiler")]
    OriginDivisionResults = 36,
    #[cfg(all(feature = "compiler", windows))]
    SourcePathUtf16 = 37,
    #[cfg(all(feature = "compiler", unix))]
    SourcePathBytes = 38,
    #[cfg(feature = "compiler")]
    OriginCaptures = 39,
    #[cfg(feature = "compiler")]
    OriginIntervals = 40,
}
#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)]
enum Raw {
    Type = 0,
    #[cfg(feature = "compiler")]
    SourceDigest = 1,
    #[cfg(feature = "compiler")]
    Interface = 2,
}
#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)]
enum Label {
    Scalar = 0,
    Access = 1,
    MemoryOrder = 2,
    Comparison = 3,
    TileOp = 4,
    SubgroupOp = 5,
    UnaryOp = 6,
    MathOp = 7,
    CollectiveOperator = 8,
    SortOrder = 9,
    Target = 10,
    OriginProtocol = 11,
    SourceSyntax = 12,
    SourceRepresentation = 13,
    DomainTransition = 14,
    ReuseResult = 15,
    ReductionInputRole = 16,
    IntegerDivisionOp = 17,
}
#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)]
enum ValueKind {
    Missing = 0,
    Null = 1,
    Boolean = 2,
    Number = 3,
    Hex = 4,
    Text = 5,
    Label = 6,
    Record = 7,
    List = 8,
    Raw = 9,
    Position = 10,
    IntervalOrder = 11,
}
#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)]
enum Shape {
    Prefix = 0,
    Selection = 1,
    Region = 2,
    Relation = 3,
    ElementRange = 4,
    ElementIndex = 5,
    BitsPair = 6,
    LocalStorage = 7,
    DataAlias = 8,
    ConstantStride = 9,
    RegisterStride = 10,
    DataSource = 11,
    ViewSource = 12,
    PointerSource = 13,
    TileSource = 14,
    Reference = 15,
    External = 16,
    Defined = 17,
    Indirect = 18,
    ValueParameter = 19,
    ReferenceParameter = 20,
    SourceParameter = 21,
    GeneratedParameter = 22,
    ImplicitFrame = 23,
    ImplicitFrameArgument = 24,
    ParameterArgument = 25,
    ValueArgument = 26,
    ReferenceArgument = 27,
    MemoryAccess = 28,
    Texture = 29,
    AtomicStore = 30,
    AtomicAdd = 31,
    AtomicSub = 32,
    AtomicExchange = 33,
    AtomicMin = 34,
    AtomicMax = 35,
    AtomicAnd = 36,
    AtomicOr = 37,
    AtomicXor = 38,
    AtomicLoad = 39,
    AtomicCompareExchange = 40,
    RayAny = 41,
    RayClosest = 42,
    BinaryFAdd = 43,
    BinaryFSub = 44,
    BinaryFMul = 45,
    BinaryFDiv = 46,
    BinaryIAdd = 47,
    BinaryISub = 48,
    BinaryIMul = 49,
    BinaryAnd = 50,
    BinaryOr = 51,
    BinaryXor = 52,
    BinaryShiftLeft = 53,
    BinaryShiftRightLogical = 54,
    BinaryShiftRightArithmetic = 55,
    BinaryCompare = 56,
    DivisionQuotient = 57,
    DivisionRemainder = 58,
    DivisionBoth = 59,
    ConstantDivisor = 60,
    RegisterDivisor = 61,
    InstructionTextureSample = 62,
    InstructionTextureSize = 63,
    InstructionTextureBindingAddress = 64,
    InstructionTextureLevels = 65,
    InstructionTextureAddress = 66,
    InstructionTextureFormat = 67,
    InstructionTextureRead = 68,
    InstructionTextureFetch = 69,
    InstructionLoadIndexed = 70,
    InstructionStoreIndexed = 71,
    InstructionAtomic = 72,
    InstructionAppend = 73,
    InstructionTileBarrier = 74,
    InstructionTilePublish = 75,
    InstructionTileCollective = 76,
    InstructionTileLength = 77,
    InstructionTileLane = 78,
    InstructionTileLoad = 79,
    InstructionSubgroup = 80,
    InstructionPrint = 81,
    InstructionCall = 82,
    InstructionViewLoad = 83,
    InstructionRayQuery = 84,
    InstructionConstant = 85,
    InstructionFunctionAddress = 86,
    InstructionPositionAddress = 87,
    InstructionBufferStride = 88,
    InstructionIndex = 89,
    InstructionUniform = 90,
    InstructionLoadLocal = 91,
    InstructionStoreLocal = 92,
    InstructionLoadLocalIndexed = 93,
    InstructionStoreLocalIndexed = 94,
    InstructionLoad = 95,
    InstructionStore = 96,
    InstructionUnary = 97,
    InstructionBinary = 98,
    InstructionIntegerDivide = 99,
    InstructionCast = 100,
    InstructionMath = 101,
    InstructionSelect = 102,
    InstructionIf = 103,
    InstructionLoop = 104,
    InstructionBreak = 105,
    InstructionContinue = 106,
    InstructionScope = 107,
    InstructionExit = 108,
    InstructionRaise = 109,
    InstructionCleanup = 110,
    Component = 111,
    Local = 112,
    ValueCode = 113,
    Function = 114,
    Reduction = 115,
    ReductionSpec = 116,
    CustomReduction = 117,
    Map = 118,
    Reduce = 119,
    CustomReduce = 120,
    CustomScan = 121,
    CustomSegmentedReduce = 122,
    SegmentedReduce = 123,
    ScanExclusive = 124,
    Compact = 125,
    StableSort = 126,
    SortKey = 127,
    Tile = 128,
    TileInput = 129,
    TilePublished = 130,
    Stage = 131,
    ReductionKernel = 132,
    TextureBinding = 133,
    SameLength = 134,
    Program = 135,
    Resources = 136,
    ResourceProgram = 137,
    Application = 138,
    Module = 139,
    SourceOrigin = 140,
    SourceDeclaration = 141,
    InlineSite = 142,
    DomainSite = 143,
    SourceSite = 144,
    ValueCodeEntry = 145,
    OriginCapture = 146,
    OperationOrigin = 147,
    StageForBound = 148,
    StageForIteration = 149,
    ExpressionReuse = 150,
    LocalReadForward = 151,
    IndexedStoreReadForward = 152,
    InputReadForward = 153,
    ReductionInputReadForward = 154,
    EliminatedValue = 155,
    EliminatedDirectWrite = 156,
    EliminatedIndexedWrite = 157,
    OriginInterval = 158,
    GeneratedOrigin = 159,
    AnchorCpuTextureSample = 160,
    AnchorDefinition = 161,
    AnchorIntegerDivisionPair = 162,
    AnchorExpressionReuse = 163,
    AnchorLocalReadForward = 164,
    AnchorIndexedStoreReadForward = 165,
    AnchorIndexedReadReuse = 166,
    AnchorLocalInputForward = 167,
    AnchorReductionInputForward = 168,
    AnchorEliminatedOperations = 169,
    AnchorEmptyMapRemoval = 170,
    AnchorStageFusion = 171,
    AnchorIntegerDivisionResultPrune = 172,
    AnchorReductionUniformExtract = 173,
    AnchorUnaryConstantFold = 174,
    AnchorBinaryConstantFold = 175,
    AnchorCastConstantFold = 176,
    AnchorBitcastConstantFold = 177,
    AnchorMinmaxKnownValue = 178,
    AnchorComparisonKnownValue = 179,
    AnchorModuleConstantEvaluation = 180,
    AnchorStageConstantEvaluation = 181,
    AnchorStageIfSelection = 182,
    AnchorStageForExpansion = 183,
    AnchorDomainEntry = 184,
    AnchorStageConstantReference = 185,
    AnchorDomainCallLiteral = 186,
    AnchorDeclarationReference = 187,
    AnchorContractCondition = 188,
    InstructionTextureStore = 189,
}

pub(super) trait ReportRecord {
    const KIND: Record;
}

impl ReportRecord for PrefixCount {
    const KIND: Record = Record::Prefix;
}
impl ReportRecord for super::Selection {
    const KIND: Record = Record::Selection;
}
impl ReportRecord for (u32, u32) {
    const KIND: Record = Record::Region;
}
impl ReportRecord for PrefixRelation {
    const KIND: Record = Record::Relation;
}
impl ReportRecord for ElementFact {
    const KIND: Record = Record::Fact;
}
impl ReportRecord for (u64, u64) {
    const KIND: Record = Record::BitsPair;
}
impl ReportRecord for MemoryAlias {
    const KIND: Record = Record::Alias;
}
impl ReportRecord for ElementStride {
    const KIND: Record = Record::Stride;
}
impl ReportRecord for IndexedSource {
    const KIND: Record = Record::Indexed;
}
impl ReportRecord for CallStorage {
    const KIND: Record = Record::Storage;
}
impl ReportRecord for CallReference {
    const KIND: Record = Record::Reference;
}
impl ReportRecord for CallTarget {
    const KIND: Record = Record::Target;
}
impl ReportRecord for CallParameter {
    const KIND: Record = Record::Parameter;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ParameterInput<'_> {
    const KIND: Record = Record::ParameterInput;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ParameterOrigin {
    const KIND: Record = Record::ParameterOrigin;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ArgumentOrigin {
    const KIND: Record = Record::ArgumentOrigin;
}
impl ReportRecord for CallArgument {
    const KIND: Record = Record::Argument;
}
impl ReportRecord for MemoryAccess {
    const KIND: Record = Record::MemoryAccess;
}
impl ReportRecord for TextureSource {
    const KIND: Record = Record::Texture;
}
impl ReportRecord for AtomicOp {
    const KIND: Record = Record::AtomicOperation;
}
impl ReportRecord for RayResult {
    const KIND: Record = Record::RayResult;
}
impl ReportRecord for BinaryOp {
    const KIND: Record = Record::BinaryOperator;
}
impl ReportRecord for IntegerDivisionResult {
    const KIND: Record = Record::DivisionResult;
}
impl ReportRecord for IntegerDivisor {
    const KIND: Record = Record::Divisor;
}
impl ReportRecord for Inst {
    const KIND: Record = Record::Instruction;
}
impl ReportRecord for (u32, Reg) {
    const KIND: Record = Record::Component;
}
impl ReportRecord for Local<'_> {
    const KIND: Record = Record::Local;
}
impl ReportRecord for ValueCode {
    const KIND: Record = Record::ValueCode;
}
impl ReportRecord for FunctionBody {
    const KIND: Record = Record::Function;
}
impl ReportRecord for Reduction {
    const KIND: Record = Record::Reduction;
}
impl ReportRecord for ReductionSpec {
    const KIND: Record = Record::ReductionSpec;
}
impl ReportRecord for CustomReduction {
    const KIND: Record = Record::CustomReduction;
}
impl ReportRecord for Operation {
    const KIND: Record = Record::Operation;
}
impl ReportRecord for (u32, Scalar, SortOrder) {
    const KIND: Record = Record::SortKey;
}
impl ReportRecord for Tile {
    const KIND: Record = Record::Tile;
}
impl ReportRecord for TileSource {
    const KIND: Record = Record::TileBinding;
}
impl ReportRecord for Stage {
    const KIND: Record = Record::Stage;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ReductionKernel {
    const KIND: Record = Record::ReductionKernel;
}
#[cfg(feature = "compiler")]
impl ReportRecord for TextureBinding {
    const KIND: Record = Record::TextureBinding;
}
#[cfg(feature = "compiler")]
impl ReportRecord for (usize, usize) {
    const KIND: Record = Record::SameLength;
}
#[cfg(feature = "compiler")]
impl ReportRecord for Program {
    const KIND: Record = Record::Program;
}
#[cfg(feature = "compiler")]
impl ReportRecord for crate::application::Resources {
    const KIND: Record = Record::Resources;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ResourceProgram<'_> {
    const KIND: Record = Record::ResourceProgram;
}
#[cfg(feature = "compiler")]
impl ReportRecord for crate::application::Application {
    const KIND: Record = Record::Application;
}
#[cfg(feature = "compiler")]
impl ReportRecord for crate::module::Module {
    const KIND: Record = Record::Module;
}

trait ReportItem {
    const KIND: List;
}

impl ReportItem for (u64, u64) {
    const KIND: List = List::Intervals;
}
impl ReportItem for Reg {
    const KIND: List = List::Registers;
}
impl ReportItem for MemoryAlias {
    const KIND: List = List::Aliases;
}
impl ReportItem for (u32, Reg) {
    const KIND: List = List::Components;
}
impl ReportItem for CallArgument {
    const KIND: List = List::Arguments;
}
impl ReportItem for MemoryAccess {
    const KIND: List = List::MemoryAccesses;
}
impl ReportItem for Inst {
    const KIND: List = List::Instructions;
}
impl ReportItem for Scalar {
    const KIND: List = List::Scalars;
}
impl ReportItem for (u32, Scalar, SortOrder) {
    const KIND: List = List::SortKeys;
}
impl ReportItem for PrefixRelation {
    const KIND: List = List::Relations;
}
impl ReportItem for ElementFact {
    const KIND: List = List::Facts;
}
impl ReportItem for Tile {
    const KIND: List = List::Tiles;
}
impl ReportItem for String {
    const KIND: List = List::Strings;
}
#[cfg(feature = "compiler")]
impl ReportItem for TextureBinding {
    const KIND: List = List::TextureBindings;
}
#[cfg(feature = "compiler")]
impl ReportItem for (usize, usize) {
    const KIND: List = List::LengthRequirements;
}
impl ReportItem for Stage {
    const KIND: List = List::Stages;
}
impl ReportItem for Ty {
    const KIND: List = List::Types;
}
impl ReportItem for FunctionBody {
    const KIND: List = List::Functions;
}

#[cfg(feature = "compiler")]
impl ReportRecord for SourceOrigin {
    const KIND: Record = Record::SourceOrigin;
}
#[cfg(feature = "compiler")]
impl ReportRecord for SourceDeclaration {
    const KIND: Record = Record::SourceDeclaration;
}
#[cfg(feature = "compiler")]
impl ReportRecord for InlineSite {
    const KIND: Record = Record::InlineSite;
}
#[cfg(feature = "compiler")]
impl ReportRecord for DomainSite {
    const KIND: Record = Record::DomainSite;
}
#[cfg(feature = "compiler")]
impl ReportRecord for SourceSite {
    const KIND: Record = Record::SourceSite;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ValueCodeEntry {
    const KIND: Record = Record::ValueCodeEntry;
}
#[cfg(feature = "compiler")]
impl ReportRecord for OriginCapture<'_> {
    const KIND: Record = Record::OriginCapture;
}
#[cfg(feature = "compiler")]
impl ReportRecord for OperationOrigin {
    const KIND: Record = Record::OperationOrigin;
}
#[cfg(feature = "compiler")]
impl ReportRecord for StageForBound {
    const KIND: Record = Record::StageForBound;
}
#[cfg(feature = "compiler")]
impl ReportRecord for StageForIteration {
    const KIND: Record = Record::StageForIteration;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ExpressionReuse {
    const KIND: Record = Record::ExpressionReuse;
}
#[cfg(feature = "compiler")]
impl ReportRecord for LocalReadForward {
    const KIND: Record = Record::LocalReadForward;
}
#[cfg(feature = "compiler")]
impl ReportRecord for IndexedStoreReadForward {
    const KIND: Record = Record::IndexedStoreReadForward;
}
#[cfg(feature = "compiler")]
impl ReportRecord for InputReadForward {
    const KIND: Record = Record::InputReadForward;
}
#[cfg(feature = "compiler")]
impl ReportRecord for ReductionInputReadForward {
    const KIND: Record = Record::ReductionInputReadForward;
}
#[cfg(feature = "compiler")]
impl ReportRecord for EliminatedOperation {
    const KIND: Record = Record::EliminatedOperation;
}
#[cfg(feature = "compiler")]
impl ReportRecord for OriginInterval<'_> {
    const KIND: Record = Record::OriginInterval;
}
#[cfg(feature = "compiler")]
impl ReportRecord for GeneratedOrigin {
    const KIND: Record = Record::GeneratedOrigin;
}
#[cfg(feature = "compiler")]
impl ReportRecord for GenerationAnchor {
    const KIND: Record = Record::GenerationAnchor;
}

#[cfg(feature = "compiler")]
impl ReportItem for InlineSite {
    const KIND: List = List::OriginInlineSites;
}
#[cfg(feature = "compiler")]
impl ReportItem for DomainSite {
    const KIND: List = List::OriginDomainSites;
}
#[cfg(feature = "compiler")]
impl ReportItem for OperationOrigin {
    const KIND: List = List::OriginOperations;
}
#[cfg(feature = "compiler")]
impl ReportItem for StageForIteration {
    const KIND: List = List::OriginForIterations;
}
#[cfg(feature = "compiler")]
impl ReportItem for ReuseResult {
    const KIND: List = List::OriginReuseResults;
}
#[cfg(feature = "compiler")]
impl ReportItem for ExpressionReuse {
    const KIND: List = List::OriginExpressionReuse;
}
#[cfg(feature = "compiler")]
impl ReportItem for LocalReadForward {
    const KIND: List = List::OriginLocalReads;
}
#[cfg(feature = "compiler")]
impl ReportItem for IndexedStoreReadForward {
    const KIND: List = List::OriginIndexedReads;
}
#[cfg(feature = "compiler")]
impl ReportItem for InputReadForward {
    const KIND: List = List::OriginInputs;
}
#[cfg(feature = "compiler")]
impl ReportItem for ReductionInputReadForward {
    const KIND: List = List::OriginReductionInputs;
}
#[cfg(feature = "compiler")]
impl ReportItem for EliminatedOperation {
    const KIND: List = List::OriginEliminated;
}
#[cfg(feature = "compiler")]
impl ReportItem for IntegerDivisionOp {
    const KIND: List = List::OriginDivisionResults;
}

trait OriginalReport {
    const KIND: Raw;
}

impl OriginalReport for Ty {
    const KIND: Raw = Raw::Type;
}
#[cfg(feature = "compiler")]
impl OriginalReport for Program {
    const KIND: Raw = Raw::Interface;
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Value {
    data: *const c_void,
    word: u64,
    detail: u64,
    kind: ValueKind,
    role: u32,
}

impl Value {
    const MISSING: Self = Self::word(ValueKind::Missing, 0);
    const NULL: Self = Self::word(ValueKind::Null, 0);

    const fn word(kind: ValueKind, word: u64) -> Self {
        Self {
            data: ptr::null(),
            word,
            detail: 0,
            kind,
            role: 0,
        }
    }

    fn borrowed<T>(data: &T, count: u64, kind: ValueKind, role: u32) -> Self {
        Self {
            data: ptr::from_ref(data).cast(),
            word: count,
            detail: 0,
            kind,
            role,
        }
    }
    #[cfg(feature = "compiler")]
    fn position(point: &crate::ast::SourcePoint) -> Self {
        Self {
            detail: point.column as u64,
            ..Self::word(ValueKind::Position, point.line as u64)
        }
    }

    #[cfg(feature = "compiler")]
    fn origin_intervals(values: &[(Bits, Bits)]) -> Self {
        Self {
            data: values.as_ptr().cast(),
            word: values.len() as u64,
            detail: 0,
            kind: ValueKind::List,
            role: List::OriginIntervals as u32,
        }
    }

    fn boolean(value: bool) -> Self {
        Self::word(ValueKind::Boolean, u64::from(value))
    }

    fn hex(value: u64) -> Self {
        Self::word(ValueKind::Hex, value)
    }

    fn text(value: &str) -> Self {
        Self {
            data: value.as_ptr().cast(),
            word: value.len() as u64,
            detail: 0,
            kind: ValueKind::Text,
            role: 0,
        }
    }

    fn label(kind: Label, value: u64) -> Self {
        Self {
            role: kind as u32,
            ..Self::word(ValueKind::Label, value)
        }
    }

    fn node<T: ReportRecord>(value: &T) -> Self {
        Self::borrowed(value, 0, ValueKind::Record, T::KIND as u32)
    }

    fn raw<T: OriginalReport>(value: &T) -> Self {
        Self::borrowed(value, 0, ValueKind::Raw, T::KIND as u32)
    }

    fn list<T: ReportItem>(values: &[T]) -> Self {
        Self {
            data: values.as_ptr().cast(),
            word: values.len() as u64,
            detail: 0,
            kind: ValueKind::List,
            role: T::KIND as u32,
        }
    }

    fn iterator<T>(list: List, value: &T) -> Self {
        Self::borrowed(value, 0, ValueKind::List, list as u32)
    }

    unsafe fn get<T>(&self) -> &T {
        unsafe { &*self.data.cast::<T>() }
    }

    unsafe fn slice<T>(&self) -> &[T] {
        unsafe { slice::from_raw_parts(self.data.cast::<T>(), self.word as usize) }
    }
}

macro_rules! number {
    ($value:expr) => {
        Value::word(ValueKind::Number, $value as u64)
    };
}

macro_rules! label {
    ($kind:expr, $value:expr) => {
        Value::label($kind, $value as u64)
    };
}

macro_rules! compiler_value {
    ($value:expr) => {{
        #[cfg(feature = "compiler")]
        {
            $value
        }
        #[cfg(not(feature = "compiler"))]
        {
            Value::MISSING
        }
    }};
}

#[repr(C)]
struct Row {
    values: [Value; 21],
    shape: Shape,
    used: u32,
}

impl Row {
    fn new(shape: Shape, values: impl AsRef<[Value]>) -> Self {
        let values = values.as_ref();
        let mut row = Self {
            values: [Value::MISSING; 21],
            shape,
            used: values.len() as u32,
        };
        row.values[..values.len()].copy_from_slice(values);
        row
    }

    #[cfg(feature = "compiler")]
    fn with_tail(mut self, values: [Value; 2]) -> Self {
        let start = self.used as usize;
        self.values[start..start + values.len()].copy_from_slice(&values);
        self.used += values.len() as u32;
        self
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Text {
    data: *const u8,
    bytes: usize,
}

impl From<&str> for Text {
    fn from(value: &str) -> Self {
        Self {
            data: value.as_ptr(),
            bytes: value.len(),
        }
    }
}

impl Text {
    unsafe fn get(&self) -> &str {
        unsafe { str::from_utf8_unchecked(slice::from_raw_parts(self.data, self.bytes)) }
    }
}

#[derive(Clone, Copy)]
struct ListConsumer {
    out: *const ArtifactSink,
    name: Text,
    named: u32,
}

impl ListConsumer {
    fn item(self, value: Value, index: usize) -> u32 {
        if self.named != 0 {
            unsafe { write_named_item(value, self.name, self.out, host()) }
        } else {
            unsafe {
                write_report_item(value, index, self.out, host());
            }
            1
        }
    }
}

#[repr(C)]
struct Host {
    project: unsafe extern "C" fn(Value) -> Row,
    visit: unsafe extern "C" fn(Value, *const ArtifactSink, Text, u32) -> u32,
    raw: unsafe extern "C" fn(Value, *const ArtifactSink),
    text: unsafe extern "C" fn(*const ArtifactSink, Text),
    string: unsafe extern "C" fn(*const ArtifactSink, Text),
    number: unsafe extern "C" fn(*const ArtifactSink, u64),
}

unsafe extern "C" {
    #[link_name = "codec.ir_inspection::write_report"]
    fn write_report(value: Value, out: *const ArtifactSink, host: Host);
    #[link_name = "codec.ir_inspection::write_report_item"]
    fn write_report_item(value: Value, ordinal: usize, out: *const ArtifactSink, host: Host);
    #[link_name = "codec.ir_inspection::write_named_item"]
    fn write_named_item(value: Value, name: Text, out: *const ArtifactSink, host: Host) -> u32;
    #[link_name = "codec.ir_inspection::write_named_report"]
    fn write_named_report(functions: Value, name: Text, out: *const ArtifactSink, host: Host) -> u32;
}

unsafe extern "C" fn emit_text(out: *const ArtifactSink, text: Text) {
    unsafe {
        (&*out).append(text.get());
    }
}

unsafe extern "C" fn emit_string(out: *const ArtifactSink, text: Text) {
    unsafe {
        (&*out).quoted(text.get());
    }
}

unsafe extern "C" fn emit_number(out: *const ArtifactSink, number: u64) {
    unsafe {
        (&*out).append(&number.to_string());
    }
}

struct Local<'a> {
    end: usize,
    ty: &'a Ty,
}

#[cfg(feature = "compiler")]
struct ParameterInput<'a> {
    parameter: &'a CallParameter,
    inputs: &'a [Reg],
}

#[cfg(feature = "compiler")]
struct ResourceProgram<'a> {
    target: &'a crate::ast::Target,
    program: &'a Program,
}

fn visit_items<I>(
    consumer: ListConsumer,
    items: I,
    mut project: impl FnMut(I::Item) -> Value,
) -> u32
where
    I: IntoIterator,
{
    for (index, item) in items.into_iter().enumerate() {
        if consumer.item(project(item), index) == 0 {
            return 0;
        }
    }
    1
}

#[cfg(feature = "compiler")]
impl OriginalReport for crate::ast::Source {
    const KIND: Raw = Raw::SourceDigest;
}

#[cfg(feature = "compiler")]
#[repr(u32)]
enum OriginProtocol {
    Utf8Byte = 0,
    HalfOpen = 1,
    UnicodeScalar = 2,
    OutermostFirst = 3,
    Direct = 4,
    Indexed = 5,
    Inclusive = 6,
    ScalarNumeric = 7,
    FloatBitOrder = 8,
}

#[cfg(feature = "compiler")]
struct OriginCapture<'a> {
    parameter: usize,
    site: Option<&'a SourceSite>,
}

#[cfg(feature = "compiler")]
struct OriginInterval<'a>(&'a (Bits, Bits));

#[cfg(all(feature = "compiler", windows))]
fn path_utf16(path: &std::path::PathBuf) -> Value {
    Value::iterator(List::SourcePathUtf16, path)
}

#[cfg(all(feature = "compiler", not(windows)))]
fn path_utf16(_: &std::path::PathBuf) -> Value {
    Value::MISSING
}

#[cfg(all(feature = "compiler", unix))]
fn path_bytes(path: &std::path::PathBuf) -> Value {
    Value::iterator(List::SourcePathBytes, path)
}

#[cfg(all(feature = "compiler", not(unix)))]
fn path_bytes(_: &std::path::PathBuf) -> Value {
    Value::MISSING
}

unsafe extern "C" fn project(value: Value) -> Row {
    let record = unsafe { std::mem::transmute::<u32, Record>(value.role) };
    match record {
        #[cfg(feature = "compiler")]
        Record::SourceOrigin => describe_source_origin(unsafe { value.get::<SourceOrigin>() }),
        #[cfg(feature = "compiler")]
        Record::SourceDeclaration => {
            describe_source_declaration(unsafe { value.get::<SourceDeclaration>() })
        }
        #[cfg(feature = "compiler")]
        Record::InlineSite => describe_inline_site(unsafe { value.get::<InlineSite>() }),
        #[cfg(feature = "compiler")]
        Record::DomainSite => describe_domain_site(unsafe { value.get::<DomainSite>() }),
        #[cfg(feature = "compiler")]
        Record::SourceSite => describe_source_site(unsafe { value.get::<SourceSite>() }),
        #[cfg(feature = "compiler")]
        Record::ValueCodeEntry => {
            describe_value_code_entry(unsafe { value.get::<ValueCodeEntry>() })
        }
        #[cfg(feature = "compiler")]
        Record::OriginCapture => {
            describe_origin_capture(unsafe { value.get::<OriginCapture<'_>>() })
        }
        #[cfg(feature = "compiler")]
        Record::OperationOrigin => {
            describe_operation_origin(unsafe { value.get::<OperationOrigin>() })
        }
        #[cfg(feature = "compiler")]
        Record::StageForBound => describe_stage_for_bound(unsafe { value.get::<StageForBound>() }),
        #[cfg(feature = "compiler")]
        Record::StageForIteration => {
            describe_stage_for_iteration(unsafe { value.get::<StageForIteration>() })
        }
        #[cfg(feature = "compiler")]
        Record::ExpressionReuse => {
            describe_expression_reuse(unsafe { value.get::<ExpressionReuse>() })
        }
        #[cfg(feature = "compiler")]
        Record::LocalReadForward => {
            describe_local_read_forward(unsafe { value.get::<LocalReadForward>() })
        }
        #[cfg(feature = "compiler")]
        Record::IndexedStoreReadForward => {
            describe_indexed_store_read_forward(unsafe { value.get::<IndexedStoreReadForward>() })
        }
        #[cfg(feature = "compiler")]
        Record::InputReadForward => {
            describe_input_read_forward(unsafe { value.get::<InputReadForward>() })
        }
        #[cfg(feature = "compiler")]
        Record::ReductionInputReadForward => describe_reduction_input_read_forward(unsafe {
            value.get::<ReductionInputReadForward>()
        }),
        #[cfg(feature = "compiler")]
        Record::EliminatedOperation => {
            describe_eliminated_operation(unsafe { value.get::<EliminatedOperation>() })
        }
        #[cfg(feature = "compiler")]
        Record::OriginInterval => {
            describe_origin_interval(unsafe { value.get::<OriginInterval<'_>>() })
        }
        #[cfg(feature = "compiler")]
        Record::GeneratedOrigin => {
            describe_generated_origin(unsafe { value.get::<GeneratedOrigin>() })
        }
        #[cfg(feature = "compiler")]
        Record::GenerationAnchor => {
            describe_generation_anchor(unsafe { value.get::<GenerationAnchor>() })
        }
        Record::Prefix => describe_prefix(unsafe { value.get::<PrefixCount>() }),
        Record::Selection => describe_selection(unsafe { value.get::<super::Selection>() }),
        Record::Region => describe_region(unsafe { value.get::<(u32, u32)>() }),
        Record::Relation => describe_relation(unsafe { value.get::<PrefixRelation>() }),
        Record::Fact => describe_fact(unsafe { value.get::<ElementFact>() }),
        Record::BitsPair => describe_bits_pair(unsafe { value.get::<(u64, u64)>() }),
        Record::Alias => describe_alias(unsafe { value.get::<MemoryAlias>() }),
        Record::Stride => describe_stride(unsafe { value.get::<ElementStride>() }),
        Record::Indexed => describe_indexed(unsafe { value.get::<IndexedSource>() }),
        Record::Storage => describe_storage(unsafe { value.get::<CallStorage>() }),
        Record::Reference => describe_reference(unsafe { value.get::<CallReference>() }),
        Record::Target => describe_target(unsafe { value.get::<CallTarget>() }),
        Record::Parameter => describe_parameter(unsafe { value.get::<CallParameter>() }),
        #[cfg(feature = "compiler")]
        Record::ParameterInput => {
            describe_parameter_input(unsafe { value.get::<ParameterInput<'_>>() })
        }
        #[cfg(feature = "compiler")]
        Record::ParameterOrigin => {
            describe_parameter_origin(unsafe { value.get::<ParameterOrigin>() })
        }
        #[cfg(feature = "compiler")]
        Record::ArgumentOrigin => {
            describe_argument_origin(unsafe { value.get::<ArgumentOrigin>() })
        }
        Record::Argument => describe_argument(unsafe { value.get::<CallArgument>() }),
        Record::MemoryAccess => describe_memory_access(unsafe { value.get::<MemoryAccess>() }),
        Record::Texture => describe_texture(unsafe { value.get::<TextureSource>() }),
        Record::AtomicOperation => describe_atomic_operation(unsafe { value.get::<AtomicOp>() }),
        Record::RayResult => describe_ray_result(unsafe { value.get::<RayResult>() }),
        Record::BinaryOperator => describe_binary_operator(unsafe { value.get::<BinaryOp>() }),
        Record::DivisionResult => {
            describe_division_result(unsafe { value.get::<IntegerDivisionResult>() })
        }
        Record::Divisor => describe_divisor(unsafe { value.get::<IntegerDivisor>() }),
        Record::Instruction => describe_instruction(unsafe { value.get::<Inst>() }),
        Record::Component => describe_component(unsafe { value.get::<(u32, Reg)>() }),
        Record::Local => describe_local(unsafe { value.get::<Local<'_>>() }),
        Record::ValueCode => describe_value_code(unsafe { value.get::<ValueCode>() }),
        Record::Function => describe_function(unsafe { value.get::<FunctionBody>() }),
        Record::Reduction => describe_reduction(unsafe { value.get::<Reduction>() }),
        Record::ReductionSpec => describe_reduction_spec(unsafe { value.get::<ReductionSpec>() }),
        Record::CustomReduction => {
            describe_custom_reduction(unsafe { value.get::<CustomReduction>() })
        }
        Record::Operation => describe_operation(unsafe { value.get::<Operation>() }),
        Record::SortKey => describe_sort_key(unsafe { value.get::<(u32, Scalar, SortOrder)>() }),
        Record::Tile => describe_tile(unsafe { value.get::<Tile>() }),
        Record::TileBinding => describe_tile_binding(unsafe { value.get::<TileSource>() }),
        Record::Stage => describe_stage(unsafe { value.get::<Stage>() }),
        #[cfg(feature = "compiler")]
        Record::ReductionKernel => {
            describe_reduction_kernel(unsafe { value.get::<ReductionKernel>() })
        }
        #[cfg(feature = "compiler")]
        Record::TextureBinding => {
            describe_texture_binding(unsafe { value.get::<TextureBinding>() })
        }
        #[cfg(feature = "compiler")]
        Record::SameLength => describe_same_length(unsafe { value.get::<(usize, usize)>() }),
        #[cfg(feature = "compiler")]
        Record::Program => describe_program(unsafe { value.get::<Program>() }),
        #[cfg(feature = "compiler")]
        Record::Resources => {
            describe_resources(unsafe { value.get::<crate::application::Resources>() })
        }
        #[cfg(feature = "compiler")]
        Record::ResourceProgram => {
            describe_resource_program(unsafe { value.get::<ResourceProgram<'_>>() })
        }
        #[cfg(feature = "compiler")]
        Record::Application => {
            describe_application(unsafe { value.get::<crate::application::Application>() })
        }
        #[cfg(feature = "compiler")]
        Record::Module => describe_module(unsafe { value.get::<crate::module::Module>() }),
    }
}

unsafe extern "C" fn visit(value: Value, out: *const ArtifactSink, name: Text, named: u32) -> u32 {
    let consumer = ListConsumer { out, name, named };
    let list = unsafe { std::mem::transmute::<u32, List>(value.role) };
    match list {
        #[cfg(feature = "compiler")]
        List::OriginInlineSites => {
            visit_items(consumer, unsafe { value.slice::<InlineSite>() }, |item| {
                Value::node(item)
            })
        }
        #[cfg(feature = "compiler")]
        List::OriginDomainSites => {
            visit_items(consumer, unsafe { value.slice::<DomainSite>() }, |item| {
                Value::node(item)
            })
        }
        #[cfg(feature = "compiler")]
        List::OriginOperations => visit_items(
            consumer,
            unsafe { value.slice::<OperationOrigin>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginForIterations => visit_items(
            consumer,
            unsafe { value.slice::<StageForIteration>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginReuseResults => {
            visit_items(consumer, unsafe { value.slice::<ReuseResult>() }, |item| {
                label!(Label::ReuseResult, *item)
            })
        }
        #[cfg(feature = "compiler")]
        List::OriginExpressionReuse => visit_items(
            consumer,
            unsafe { value.slice::<ExpressionReuse>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginLocalReads => visit_items(
            consumer,
            unsafe { value.slice::<LocalReadForward>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginIndexedReads => visit_items(
            consumer,
            unsafe { value.slice::<IndexedStoreReadForward>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginInputs => visit_items(
            consumer,
            unsafe { value.slice::<InputReadForward>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginReductionInputs => visit_items(
            consumer,
            unsafe { value.slice::<ReductionInputReadForward>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginEliminated => visit_items(
            consumer,
            unsafe { value.slice::<EliminatedOperation>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::OriginDivisionResults => visit_items(
            consumer,
            unsafe { value.slice::<IntegerDivisionOp>() },
            |item| label!(Label::IntegerDivisionOp, *item),
        ),

        #[cfg(feature = "compiler")]
        List::OriginCaptures => {
            let owner = unsafe { value.get::<ValueCodeEntry>() };
            let first = owner.capture_parameter_start();
            for (index, site) in owner.captures().enumerate() {
                let item = OriginCapture {
                    parameter: first + index,
                    site,
                };
                if consumer.item(Value::node(&item), index) == 0 {
                    return 0;
                }
            }
            1
        }
        #[cfg(feature = "compiler")]
        List::OriginIntervals => {
            for (index, interval) in unsafe { value.slice::<(Bits, Bits)>() }.iter().enumerate() {
                if consumer.item(Value::node(&OriginInterval(interval)), index) == 0 {
                    return 0;
                }
            }
            1
        }
        #[cfg(all(feature = "compiler", windows))]
        List::SourcePathUtf16 => {
            use std::os::windows::ffi::OsStrExt;
            let path = unsafe { value.get::<std::path::PathBuf>() };
            visit_items(consumer, path.as_os_str().encode_wide(), |unit| {
                number!(unit)
            })
        }
        #[cfg(all(feature = "compiler", unix))]
        List::SourcePathBytes => {
            use std::os::unix::ffi::OsStrExt;
            let path = unsafe { value.get::<std::path::PathBuf>() };
            visit_items(consumer, path.as_os_str().as_bytes(), |byte| number!(*byte))
        }
        List::Intervals => visit_items(consumer, unsafe { value.slice::<(u64, u64)>() }, |item| {
            Value::node(item)
        }),
        List::Registers => visit_items(consumer, unsafe { value.slice::<Reg>() }, |item| {
            number!(*item)
        }),
        List::Aliases => visit_items(consumer, unsafe { value.slice::<MemoryAlias>() }, |item| {
            Value::node(item)
        }),
        List::Components => visit_items(consumer, unsafe { value.slice::<(u32, Reg)>() }, |item| {
            Value::node(item)
        }),
        List::Arguments => {
            visit_items(consumer, unsafe { value.slice::<CallArgument>() }, |item| {
                Value::node(item)
            })
        }
        List::MemoryAccesses => {
            visit_items(consumer, unsafe { value.slice::<MemoryAccess>() }, |item| {
                Value::node(item)
            })
        }
        List::Instructions => visit_items(consumer, unsafe { value.slice::<Inst>() }, |item| {
            Value::node(item)
        }),
        List::Scalars => visit_items(consumer, unsafe { value.slice::<Scalar>() }, |item| {
            label!(Label::Scalar, *item)
        }),
        List::SortKeys => visit_items(
            consumer,
            unsafe { value.slice::<(u32, Scalar, SortOrder)>() },
            |item| Value::node(item),
        ),
        List::Relations => visit_items(
            consumer,
            unsafe { value.slice::<PrefixRelation>() },
            |item| Value::node(item),
        ),
        List::Facts => visit_items(consumer, unsafe { value.slice::<ElementFact>() }, |item| {
            Value::node(item)
        }),
        List::Tiles => visit_items(consumer, unsafe { value.slice::<Tile>() }, |item| {
            Value::node(item)
        }),
        List::Strings => visit_items(consumer, unsafe { value.slice::<String>() }, |item| {
            Value::text(item)
        }),
        #[cfg(feature = "compiler")]
        List::TextureBindings => visit_items(
            consumer,
            unsafe { value.slice::<TextureBinding>() },
            |item| Value::node(item),
        ),
        #[cfg(feature = "compiler")]
        List::LengthRequirements => visit_items(
            consumer,
            unsafe { value.slice::<(usize, usize)>() },
            |item| Value::node(item),
        ),
        List::Stages => visit_items(consumer, unsafe { value.slice::<Stage>() }, |item| {
            Value::node(item)
        }),
        List::Types => visit_items(consumer, unsafe { value.slice::<Ty>() }, |item| {
            Value::raw(item)
        }),
        List::Functions => {
            visit_items(consumer, unsafe { value.slice::<FunctionBody>() }, |item| {
                Value::node(item)
            })
        }

        List::Locals => {
            for (index, (&end, ty)) in unsafe { value.get::<BTreeMap<usize, Ty>>() }
                .iter()
                .enumerate()
            {
                let local = Local { end, ty };
                if consumer.item(Value::node(&local), index) == 0 {
                    return 0;
                }
            }
            1
        }
        List::FunctionParameters => {
            let function = unsafe { value.get::<FunctionBody>() };
            #[cfg(feature = "compiler")]
            {
                for (index, (parameter, inputs)) in function.parameter_inputs().enumerate() {
                    let value = ParameterInput { parameter, inputs };
                    if consumer.item(Value::node(&value), index) == 0 {
                        return 0;
                    }
                }
                1
            }
            #[cfg(not(feature = "compiler"))]
            {
                visit_items(consumer, &function.parameters, |p| Value::node(p))
            }
        }
        #[cfg(feature = "compiler")]
        List::Invariants => {
            let kernel = unsafe { value.get::<ReductionKernel>() };
            let definitions = kernel.prefix_definitions();
            let registers = definitions
                .iter()
                .enumerate()
                .filter_map(|(reg, flag)| (*flag != 0).then_some(reg));
            visit_items(consumer, registers, |reg| number!(reg))
        }
        #[cfg(feature = "compiler")]
        List::ResourcePrograms => {
            let resources = unsafe { value.get::<crate::application::Resources>() };
            for (index, (target, program)) in resources.programs.iter().enumerate() {
                let entry = ResourceProgram { target, program };
                if consumer.item(Value::node(&entry), index) == 0 {
                    return 0;
                }
            }
            1
        }
        #[cfg(feature = "compiler")]
        List::ApplicationImports => {
            let application = unsafe { value.get::<crate::application::Application>() };
            visit_items(consumer, application.imports.keys(), |name| {
                Value::text(name)
            })
        }
        #[cfg(feature = "compiler")]
        List::ModuleImports => {
            let module = unsafe { value.get::<crate::module::Module>() };
            visit_items(consumer, module.contract.definitions.imports.keys(), |name| Value::text(name))
        }
        #[cfg(feature = "compiler")]
        List::ModuleExports => {
            let module = unsafe { value.get::<crate::module::Module>() };
            visit_items(consumer, module.contract.definitions.exports.keys(), |name| Value::text(name))
        }
    }
}

unsafe extern "C" fn emit_raw(value: Value, out: *const ArtifactSink) {
    let kind = unsafe { std::mem::transmute::<u32, Raw>(value.role) };
    let json = match kind {
        #[cfg(feature = "compiler")]
        Raw::SourceDigest => {
            let source = unsafe { value.get::<crate::ast::Source>() };
            let digest = crate::build::hash::digest(source.text.as_bytes());
            unsafe {
                (&*out).hex(&digest);
            }
            return;
        }
        Raw::Type => {
            let value = unsafe { value.get::<Ty>() };
            value.layout_json()
        }
        #[cfg(feature = "compiler")]
        Raw::Interface => {
            let value = unsafe { value.get::<Program>() };
            interface_layout_json(value)
        }
    };
    unsafe {
        (&*out).append(&json);
    }
}

fn parameter_fields(value: &CallParameter, origin: Value, registers: Value) -> Row {
    match &value.kind {
        CallParameterKind::Value(ty) => {
            Row::new(Shape::ValueParameter, [Value::raw(ty), origin, registers])
        }
        CallParameterKind::Reference { ty, access } => Row::new(
            Shape::ReferenceParameter,
            [
                Value::raw(ty),
                label!(Label::Access, *access),
                origin,
                registers,
            ],
        ),
    }
}

fn describe_prefix(value: &PrefixCount) -> Row {
    let v = value;
    Row::new(Shape::Prefix, [number!(v.binding), number!(v.word)])
}

fn describe_selection(value: &super::Selection) -> Row {
    let v = value;
    Row::new(Shape::Selection, [number!(v.binding), number!(v.word)])
}

fn describe_region(value: &(u32, u32)) -> Row {
    let v = value;
    Row::new(Shape::Region, [number!(v.0), number!(v.1)])
}

fn describe_relation(value: &PrefixRelation) -> Row {
    let v = value;
    Row::new(
        Shape::Relation,
        [
            number!(v.domain),
            v.domain_region
                .as_ref()
                .map_or(Value::NULL, |item| Value::node(item)),
            Value::node(&v.count),
        ],
    )
}

fn describe_fact(value: &ElementFact) -> Row {
    match value {
        ElementFact::Range(v) => Row::new(
            Shape::ElementRange,
            [
                number!(v.binding),
                number!(v.offset),
                label!(Label::Scalar, v.scalar),
                Value::list(&v.intervals),
                Value::node(&v.known_bits),
            ],
        ),
        ElementFact::Index {
            binding,
            offset,
            target,
        } => Row::new(
            Shape::ElementIndex,
            [number!(*binding), number!(*offset), number!(*target)],
        ),
    }
}

fn describe_bits_pair(value: &(u64, u64)) -> Row {
    Row::new(Shape::BitsPair, [number!(value.0), number!(value.1)])
}

fn describe_alias(value: &MemoryAlias) -> Row {
    match value {
        MemoryAlias::Local { base, len } => {
            Row::new(Shape::LocalStorage, [number!(*base), number!(*len)])
        }
        MemoryAlias::Data(binding) => Row::new(Shape::DataAlias, [number!(*binding)]),
    }
}

fn describe_stride(value: &ElementStride) -> Row {
    match value {
        ElementStride::Constant(bytes) => Row::new(Shape::ConstantStride, [number!(*bytes)]),
        ElementStride::Value(words) => Row::new(Shape::RegisterStride, [Value::list(words)]),
    }
}

fn describe_indexed(value: &IndexedSource) -> Row {
    match value {
        IndexedSource::Data { binding, index } => {
            Row::new(Shape::DataSource, [number!(*binding), number!(*index)])
        }
        IndexedSource::View {
            address,
            index,
            stride,
        } => Row::new(
            Shape::ViewSource,
            [Value::list(address), number!(*index), Value::node(stride)],
        ),
        IndexedSource::Pointer {
            address,
            index,
            stride,
            aliases,
        } => Row::new(
            Shape::PointerSource,
            [
                Value::list(address),
                number!(*index),
                number!(*stride),
                Value::list(aliases),
            ],
        ),
        IndexedSource::Tile { tile, index } => {
            Row::new(Shape::TileSource, [number!(*tile), number!(*index)])
        }
    }
}

fn describe_storage(value: &CallStorage) -> Row {
    match value {
        CallStorage::Local { base, len } => {
            Row::new(Shape::LocalStorage, [number!(*base), number!(*len)])
        }
        CallStorage::Indexed(source) => describe_indexed(source),
    }
}

fn describe_reference(value: &CallReference) -> Row {
    let v = value;
    Row::new(
        Shape::Reference,
        [
            Value::node(&v.storage),
            v.offset
                .as_ref()
                .map_or(Value::NULL, |number| number!(*number)),
            number!(v.word),
        ],
    )
}

fn describe_target(value: &CallTarget) -> Row {
    match value {
        CallTarget::External(v) => Row::new(
            Shape::External,
            [Value::text(&v.library), Value::text(&v.symbol)],
        ),
        CallTarget::Defined(v) => Row::new(Shape::Defined, [Value::text(v)]),
        CallTarget::Indirect(v) => Row::new(Shape::Indirect, [number!(*v)]),
    }
}

fn describe_parameter(value: &CallParameter) -> Row {
    parameter_fields(value, Value::MISSING, Value::MISSING)
}

#[cfg(feature = "compiler")]
fn describe_parameter_input(value: &ParameterInput<'_>) -> Row {
    parameter_fields(
        value.parameter,
        value
            .parameter
            .origin()
            .map_or(Value::NULL, |origin| Value::node(origin)),
        Value::list(value.inputs),
    )
}

#[cfg(feature = "compiler")]
fn describe_parameter_origin(value: &ParameterOrigin) -> Row {
    match value {
        ParameterOrigin::Frame => Row::new(Shape::ImplicitFrame, []),
        ParameterOrigin::Parameter {
            index,
            name,
            instance,
            generated,
            site,
        } => {
            let fields = [
                number!(*index),
                Value::text(name),
                Value::text(instance),
                site.as_deref().map_or(Value::NULL, Value::node),
            ];
            Row::new(
                if *generated {
                    Shape::GeneratedParameter
                } else {
                    Shape::SourceParameter
                },
                fields,
            )
        }
    }
}

#[cfg(feature = "compiler")]
fn describe_argument_origin(value: &ArgumentOrigin) -> Row {
    match value {
        ArgumentOrigin::Frame => Row::new(Shape::ImplicitFrameArgument, []),
        ArgumentOrigin::Parameter { index, name, site } => Row::new(
            Shape::ParameterArgument,
            [
                number!(*index),
                Value::text(name),
                site.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
    }
}

fn describe_argument(value: &CallArgument) -> Row {
    #[cfg(feature = "compiler")]
    let origin = value
        .origin()
        .map_or(Value::NULL, |origin| Value::node(origin));
    #[cfg(not(feature = "compiler"))]
    let origin = Value::MISSING;
    match value {
        CallArgument::Value { ty, values, .. } => Row::new(
            Shape::ValueArgument,
            [Value::raw(ty), Value::list(values), origin],
        ),
        CallArgument::Reference {
            ty,
            access,
            address,
            ..
        } => Row::new(
            Shape::ReferenceArgument,
            [
                Value::raw(ty),
                label!(Label::Access, *access),
                Value::node(address),
                origin,
            ],
        ),
    }
}

fn describe_memory_access(value: &MemoryAccess) -> Row {
    let v = value;
    Row::new(
        Shape::MemoryAccess,
        [Value::node(&v.alias), label!(Label::Access, v.access)],
    )
}

fn describe_texture(value: &TextureSource) -> Row {
    let v = value;
    Row::new(
        Shape::Texture,
        [
            number!(v.binding),
            v.element
                .as_ref()
                .map_or(Value::NULL, |number| number!(*number)),
            v.parameter
                .as_ref()
                .map_or(Value::NULL, |number| number!(*number)),
        ],
    )
}

fn describe_atomic_operation(value: &AtomicOp) -> Row {
    match value {
        AtomicOp::Load => Row::new(Shape::AtomicLoad, []),
        AtomicOp::Store(v) => Row::new(Shape::AtomicStore, [number!(*v)]),
        AtomicOp::Add(v) => Row::new(Shape::AtomicAdd, [number!(*v)]),
        AtomicOp::Sub(v) => Row::new(Shape::AtomicSub, [number!(*v)]),
        AtomicOp::Exchange(v) => Row::new(Shape::AtomicExchange, [number!(*v)]),
        AtomicOp::Min(v) => Row::new(Shape::AtomicMin, [number!(*v)]),
        AtomicOp::Max(v) => Row::new(Shape::AtomicMax, [number!(*v)]),
        AtomicOp::And(v) => Row::new(Shape::AtomicAnd, [number!(*v)]),
        AtomicOp::Or(v) => Row::new(Shape::AtomicOr, [number!(*v)]),
        AtomicOp::Xor(v) => Row::new(Shape::AtomicXor, [number!(*v)]),
        AtomicOp::CompareExchange {
            expected,
            desired,
            failure,
        } => Row::new(
            Shape::AtomicCompareExchange,
            [
                number!(*expected),
                number!(*desired),
                label!(Label::MemoryOrder, *failure),
            ],
        ),
    }
}

fn describe_ray_result(value: &RayResult) -> Row {
    match value {
        RayResult::Any(register) => Row::new(Shape::RayAny, [number!(*register)]),
        RayResult::Closest(registers) => Row::new(Shape::RayClosest, [Value::list(registers)]),
    }
}

fn describe_binary_operator(value: &BinaryOp) -> Row {
    match value {
        BinaryOp::FAdd => Row::new(Shape::BinaryFAdd, []),
        BinaryOp::FSub => Row::new(Shape::BinaryFSub, []),
        BinaryOp::FMul => Row::new(Shape::BinaryFMul, []),
        BinaryOp::FDiv => Row::new(Shape::BinaryFDiv, []),
        BinaryOp::IAdd => Row::new(Shape::BinaryIAdd, []),
        BinaryOp::ISub => Row::new(Shape::BinaryISub, []),
        BinaryOp::IMul => Row::new(Shape::BinaryIMul, []),
        BinaryOp::And => Row::new(Shape::BinaryAnd, []),
        BinaryOp::Or => Row::new(Shape::BinaryOr, []),
        BinaryOp::Xor => Row::new(Shape::BinaryXor, []),
        BinaryOp::ShiftLeft => Row::new(Shape::BinaryShiftLeft, []),
        BinaryOp::ShiftRightLogical => Row::new(Shape::BinaryShiftRightLogical, []),
        BinaryOp::ShiftRightArithmetic => Row::new(Shape::BinaryShiftRightArithmetic, []),
        BinaryOp::Compare(predicate) => Row::new(
            Shape::BinaryCompare,
            [label!(Label::Comparison, *predicate)],
        ),
    }
}

fn describe_division_result(value: &IntegerDivisionResult) -> Row {
    match value {
        IntegerDivisionResult::Quotient(dst) => Row::new(Shape::DivisionQuotient, [number!(*dst)]),
        IntegerDivisionResult::Remainder(dst) => {
            Row::new(Shape::DivisionRemainder, [number!(*dst)])
        }
        IntegerDivisionResult::Both {
            quotient,
            remainder,
        } => Row::new(
            Shape::DivisionBoth,
            [number!(*quotient), number!(*remainder)],
        ),
    }
}

fn describe_divisor(value: &IntegerDivisor) -> Row {
    match value {
        IntegerDivisor::Constant(bits) => {
            Row::new(Shape::ConstantDivisor, [Value::hex(bits.get())])
        }
        IntegerDivisor::Value(reg) => Row::new(Shape::RegisterDivisor, [number!(*reg)]),
    }
}

fn describe_instruction(value: &Inst) -> Row {
    use InstKind::*;
    let result = match &value.kind {
        TextureSample {
            result,
            texture: source,
            coordinate,
            lod,
        } => Row::new(
            Shape::InstructionTextureSample,
            [
                Value::list(result),
                Value::node(source),
                Value::list(coordinate),
                number!(*lod),
            ],
        ),
        TextureSize {
            result,
            texture: source,
            level,
        } => Row::new(
            Shape::InstructionTextureSize,
            [Value::list(result), Value::node(source), number!(*level)],
        ),
        TextureBindingAddress {
            dst,
            texture: source,
        } => Row::new(
            Shape::InstructionTextureBindingAddress,
            [number!(*dst), Value::node(source)],
        ),
        TextureLevels {
            dst,
            texture: source,
        } => Row::new(
            Shape::InstructionTextureLevels,
            [number!(*dst), Value::node(source)],
        ),
        TextureAddress {
            dst,
            texture: source,
        } => Row::new(
            Shape::InstructionTextureAddress,
            [number!(*dst), Value::node(source)],
        ),
        TextureFormat {
            dst,
            texture: source,
        } => Row::new(
            Shape::InstructionTextureFormat,
            [number!(*dst), Value::node(source)],
        ),
        TextureRead {
            dst,
            texture: source,
            coordinate,
            level,
            width,
        } => Row::new(
            Shape::InstructionTextureRead,
            [
                number!(*dst),
                Value::node(source),
                Value::list(coordinate),
                number!(*level),
                number!(*width as u8),
            ],
        ),
        TextureStore { texture, coordinate, value } => Row::new(
            Shape::InstructionTextureStore,
            [Value::node(texture), Value::list(coordinate), Value::list(value)],
        ),
        TextureFetch {
            result,
            texture: source,
            coordinate,
            level,
        } => Row::new(
            Shape::InstructionTextureFetch,
            [
                Value::list(result),
                Value::node(source),
                Value::list(coordinate),
                number!(*level),
            ],
        ),
        LoadIndexed {
            dst,
            source,
            offset,
            word,
        } => Row::new(
            Shape::InstructionLoadIndexed,
            [
                number!(*dst),
                Value::node(source),
                number!(*offset),
                number!(*word),
            ],
        ),
        StoreIndexed {
            source,
            offset,
            word,
            value,
        } => Row::new(
            Shape::InstructionStoreIndexed,
            [
                Value::node(source),
                number!(*offset),
                number!(*word),
                number!(*value),
            ],
        ),
        Atomic(v) => Row::new(
            Shape::InstructionAtomic,
            [
                v.result
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
                label!(Label::Scalar, v.scalar),
                Value::node(&v.target),
                number!(v.word),
                v.offset
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
                Value::node(&v.op),
                label!(Label::MemoryOrder, v.order),
            ],
        ),
        Append(v) => Row::new(
            Shape::InstructionAppend,
            [
                number!(v.accepted),
                number!(v.target),
                Value::node(&v.count),
                Value::list(&v.values),
            ],
        ),
        TileBarrier => Row::new(Shape::InstructionTileBarrier, []),
        TilePublish(v) => Row::new(
            Shape::InstructionTilePublish,
            [number!(v.tile), Value::list(&v.values)],
        ),
        TileCollective(v) => Row::new(
            Shape::InstructionTileCollective,
            [
                label!(Label::TileOp, v.op),
                number!(v.tile),
                Value::list(&v.results),
            ],
        ),
        TileLength(dst) => Row::new(Shape::InstructionTileLength, [number!(*dst)]),
        TileLane(dst) => Row::new(Shape::InstructionTileLane, [number!(*dst)]),
        TileLoad {
            dst,
            tile,
            index,
            word,
        } => Row::new(
            Shape::InstructionTileLoad,
            [
                number!(*dst),
                number!(*tile),
                number!(*index),
                number!(*word),
            ],
        ),
        Subgroup {
            dst,
            op,
            value,
            argument,
        } => Row::new(
            Shape::InstructionSubgroup,
            [
                number!(*dst),
                label!(Label::SubgroupOp, *op),
                value
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
                argument
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
            ],
        ),
        Print { dst, value } => Row::new(Shape::InstructionPrint, [number!(*dst), number!(*value)]),
        Call(v) => Row::new(
            Shape::InstructionCall,
            [
                Value::node(&v.target),
                Value::list(&v.arguments),
                Value::list(&v.memory),
                v.memory_use
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
                v.result
                    .as_ref()
                    .map_or(Value::NULL, |item| Value::raw(item)),
                Value::list(&v.values),
                v.error
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
            ],
        ),
        ViewLoad {
            dst,
            address,
            index,
            stride,
            word,
        } => Row::new(
            Shape::InstructionViewLoad,
            [
                number!(*dst),
                Value::list(address),
                number!(*index),
                Value::node(stride),
                number!(*word),
            ],
        ),
        RayQuery {
            scene,
            origin,
            direction,
            minimum,
            maximum,
            cull_back_faces,
            result,
        } => Row::new(
            Shape::InstructionRayQuery,
            [
                number!(*scene),
                Value::list(origin),
                Value::list(direction),
                number!(*minimum),
                number!(*maximum),
                cull_back_faces
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
                Value::node(result),
            ],
        ),
        Constant(dst, scalar, bits) => Row::new(
            Shape::InstructionConstant,
            [
                number!(*dst),
                label!(Label::Scalar, *scalar),
                Value::hex(*bits),
            ],
        ),
        FunctionAddress(dst, value) => Row::new(
            Shape::InstructionFunctionAddress,
            [number!(*dst), Value::node(value)],
        ),
        PositionAddress { dst, address } => Row::new(
            Shape::InstructionPositionAddress,
            [number!(*dst), Value::node(address)],
        ),
        BufferStride(dst, binding) => Row::new(
            Shape::InstructionBufferStride,
            [number!(*dst), number!(*binding)],
        ),
        Index(dst) => Row::new(Shape::InstructionIndex, [number!(*dst)]),
        Uniform(dst, offset) => {
            Row::new(Shape::InstructionUniform, [number!(*dst), number!(*offset)])
        }
        LoadLocal(dst, slot) => {
            Row::new(Shape::InstructionLoadLocal, [number!(*dst), number!(*slot)])
        }
        StoreLocal(slot, value) => Row::new(
            Shape::InstructionStoreLocal,
            [number!(*slot), number!(*value)],
        ),
        LoadLocalIndexed {
            dst,
            base,
            len,
            index,
            word,
        } => Row::new(
            Shape::InstructionLoadLocalIndexed,
            [
                number!(*dst),
                number!(*base),
                number!(*len),
                number!(*index),
                number!(*word),
            ],
        ),
        StoreLocalIndexed {
            base,
            len,
            index,
            word,
            value,
        } => Row::new(
            Shape::InstructionStoreLocalIndexed,
            [
                number!(*base),
                number!(*len),
                number!(*index),
                number!(*word),
                number!(*value),
            ],
        ),
        Load {
            dst,
            binding,
            index,
            word,
        } => Row::new(
            Shape::InstructionLoad,
            [
                number!(*dst),
                number!(*binding),
                number!(*index),
                number!(*word),
            ],
        ),
        Store {
            binding,
            index,
            word,
            value,
        } => Row::new(
            Shape::InstructionStore,
            [
                number!(*binding),
                number!(*index),
                number!(*word),
                number!(*value),
            ],
        ),
        Unary { dst, op, a } => Row::new(
            Shape::InstructionUnary,
            [number!(*dst), label!(Label::UnaryOp, *op), number!(*a)],
        ),
        Binary { dst, op, a, b } => Row::new(
            Shape::InstructionBinary,
            [number!(*dst), Value::node(op), number!(*a), number!(*b)],
        ),
        IntegerDivide {
            result,
            src,
            divisor,
        } => Row::new(
            Shape::InstructionIntegerDivide,
            [Value::node(result), number!(*src), Value::node(divisor)],
        ),
        Cast { dst, src } => Row::new(Shape::InstructionCast, [number!(*dst), number!(*src)]),
        Math { dst, op, args } => Row::new(
            Shape::InstructionMath,
            [number!(*dst), label!(Label::MathOp, *op), Value::list(args)],
        ),
        Select {
            dst,
            condition,
            a,
            b,
        } => Row::new(
            Shape::InstructionSelect,
            [number!(*dst), number!(*condition), number!(*a), number!(*b)],
        ),
        If { condition, yes, no } => Row::new(
            Shape::InstructionIf,
            [number!(*condition), Value::list(yes), Value::list(no)],
        ),
        Loop {
            condition,
            test,
            body: instructions,
        } => Row::new(
            Shape::InstructionLoop,
            [
                Value::list(condition),
                number!(*test),
                Value::list(instructions),
            ],
        ),
        Break => Row::new(Shape::InstructionBreak, []),
        Continue => Row::new(Shape::InstructionContinue, []),
        Scope(instructions) => Row::new(Shape::InstructionScope, [Value::list(instructions)]),
        Exit => Row::new(Shape::InstructionExit, []),
        Raise(error) => Row::new(Shape::InstructionRaise, [number!(*error)]),
        #[cfg(feature = "compiler")]
        Cleanup {
            slot,
            body: instructions,
            ..
        } => Row::new(
            Shape::InstructionCleanup,
            [number!(*slot), Value::list(instructions)],
        ),
    };
    #[cfg(feature = "compiler")]
    {
        result.with_tail([
            value.source_site().map_or(Value::NULL, Value::node),
            value.generated_origin().map_or(Value::NULL, Value::node),
        ])
    }
    #[cfg(not(feature = "compiler"))]
    {
        result
    }
}

fn describe_component(value: &(u32, Reg)) -> Row {
    let v = value;
    Row::new(Shape::Component, [number!(v.0), number!(v.1)])
}

fn describe_local(value: &Local<'_>) -> Row {
    let v = value;
    Row::new(Shape::Local, [number!(v.end), Value::raw(v.ty)])
}

fn describe_value_code(value: &ValueCode) -> Row {
    let v = value;
    Row::new(
        Shape::ValueCode,
        [
            compiler_value!(v.entry_origin().map_or(Value::NULL, Value::node)),
            compiler_value!(v.generated_origin().map_or(Value::NULL, Value::node)),
            Value::list(&v.registers),
            Value::iterator(List::Locals, &v.locals),
            Value::list(&v.inputs),
            Value::list(&v.outputs),
            Value::list(&v.code),
        ],
    )
}

fn describe_function(value: &FunctionBody) -> Row {
    let v = value;
    Row::new(
        Shape::Function,
        [
            Value::text(&v.name),
            Value::boolean(v.fallible),
            compiler_value!(v.source_origin.as_ref().map_or(Value::NULL, Value::node)),
            Value::iterator(List::FunctionParameters, v),
            v.result
                .as_ref()
                .map_or(Value::NULL, |item| Value::raw(item)),
            Value::node(&v.body),
        ],
    )
}

fn describe_reduction(value: &Reduction) -> Row {
    let v = value;
    Row::new(
        Shape::Reduction,
        [
            number!(v.source),
            number!(v.source_word),
            number!(v.target),
            number!(v.target_word),
        ],
    )
}

fn describe_reduction_spec(value: &ReductionSpec) -> Row {
    let v = value;
    Row::new(
        Shape::ReductionSpec,
        [
            Value::node(&v.fields),
            Value::raw(&v.ty),
            label!(Label::CollectiveOperator, v.operator),
        ],
    )
}

fn describe_custom_reduction(value: &CustomReduction) -> Row {
    let v = value;
    Row::new(
        Shape::CustomReduction,
        [
            Value::node(&v.fields),
            Value::raw(&v.source_ty),
            Value::raw(&v.ty),
            v.project
                .as_ref()
                .map_or(Value::NULL, |item| Value::node(item)),
            Value::node(&v.identity),
            Value::node(&v.combine),
        ],
    )
}

fn describe_operation(value: &Operation) -> Row {
    match value {
        Operation::Map => Row::new(Shape::Map, []),
        Operation::Reduce(v) => Row::new(Shape::Reduce, [Value::node(v)]),
        Operation::CustomReduce(v) => Row::new(Shape::CustomReduce, [Value::node(v)]),
        Operation::CustomScan(v) => Row::new(
            Shape::CustomScan,
            [
                Value::node(&v.values),
                v.head_word
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
            ],
        ),
        Operation::CustomSegmentedReduce(v) => Row::new(
            Shape::CustomSegmentedReduce,
            [
                Value::node(&v.values),
                number!(v.head_word),
                Value::node(&v.count),
            ],
        ),
        Operation::SegmentedReduce(v) => Row::new(
            Shape::SegmentedReduce,
            [
                Value::node(&v.values),
                number!(v.head_word),
                Value::node(&v.count),
            ],
        ),
        Operation::ScanExclusive(v) => Row::new(
            Shape::ScanExclusive,
            [
                Value::node(&v.values),
                Value::raw(&v.ty),
                label!(Label::CollectiveOperator, v.operator),
                v.head_word
                    .as_ref()
                    .map_or(Value::NULL, |number| number!(*number)),
            ],
        ),
        Operation::Compact(v) => Row::new(
            Shape::Compact,
            [
                number!(v.source),
                number!(v.flags),
                number!(v.flag_word),
                number!(v.target),
                number!(v.count),
                number!(v.count_word),
            ],
        ),
        Operation::StableSort(v) => Row::new(
            Shape::StableSort,
            [number!(v.source), number!(v.target), Value::list(&v.keys)],
        ),
    }
}

fn describe_sort_key(value: &(u32, Scalar, SortOrder)) -> Row {
    let v = value;
    Row::new(
        Shape::SortKey,
        [
            number!(v.0),
            label!(Label::Scalar, v.1),
            label!(Label::SortOrder, v.2),
        ],
    )
}

fn describe_tile(value: &Tile) -> Row {
    let v = value;
    Row::new(
        Shape::Tile,
        [Value::node(&v.source), Value::raw(&v.ty), number!(v.width)],
    )
}

fn describe_tile_binding(value: &TileSource) -> Row {
    match value {
        TileSource::Input { binding, word } => {
            Row::new(Shape::TileInput, [number!(*binding), number!(*word)])
        }
        TileSource::Published => Row::new(Shape::TilePublished, []),
    }
}

fn describe_stage(value: &Stage) -> Row {
    let v = value;
    Row::new(
        Shape::Stage,
        [
            number!(v.domain),
            v.prefix
                .as_ref()
                .map_or(Value::NULL, |item| Value::node(item)),
            v.selection
                .as_ref()
                .map_or(Value::NULL, |item| Value::node(item)),
            Value::node(&v.operation),
            Value::boolean(v.boundary_before),
            compiler_value!(v.operation_source().map_or(Value::NULL, Value::node)),
            compiler_value!(v.generated_origin().map_or(Value::NULL, Value::node)),
            Value::list(&v.registers),
            Value::iterator(List::Locals, &v.locals),
            Value::list(&v.code),
            Value::list(&v.reads),
            Value::list(&v.writes),
            Value::list(&v.cross_access),
            Value::list(&v.prefix_guarantees),
            Value::list(&v.element_guarantees),
            Value::list(&v.tiles),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_reduction_kernel(value: &ReductionKernel) -> Row {
    let v = value;
    Row::new(
        Shape::ReductionKernel,
        [
            Value::node(&v.stage),
            number!(v.invariant_end),
            number!(v.initialize_end),
            number!(v.project_end),
            Value::iterator(List::Invariants, v),
            Value::list(&v.source),
            Value::list(&v.projected),
            Value::list(&v.initial),
            Value::list(&v.left),
            Value::list(&v.right),
            Value::list(&v.result),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_texture_binding(value: &TextureBinding) -> Row {
    let v = value;
    Row::new(
        Shape::TextureBinding,
        [
            Value::text(&v.name),
            number!(v.dimension().components()),
            v.count
                .as_ref()
                .map_or(Value::NULL, |number| number!(*number)),
            v.format
                .as_ref()
                .map_or(Value::NULL, |format| Value::text(format.name())),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_same_length(value: &(usize, usize)) -> Row {
    Row::new(Shape::SameLength, [number!(value.0), number!(value.1)])
}

#[cfg(feature = "compiler")]
fn describe_program(value: &Program) -> Row {
    let v = value;
    Row::new(
        Shape::Program,
        [
            Value::raw(v),
            number!(v.source_stages),
            v.source_origin.as_ref().map_or(Value::NULL, Value::node),
            v.generated_origin().map_or(Value::NULL, Value::node),
            Value::list(&v.accelerations),
            Value::list(&v.textures),
            Value::list(&v.prefix_requirements),
            Value::list(&v.prefix_guarantees),
            Value::list(&v.element_requirements),
            Value::list(&v.element_guarantees),
            Value::list(&v.length_requirements),
            Value::list(&v.stages),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_resources(value: &crate::application::Resources) -> Row {
    let v = value;
    Row::new(
        Shape::Resources,
        [
            Value::list(&v.types),
            Value::iterator(List::ResourcePrograms, v),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_resource_program(value: &ResourceProgram<'_>) -> Row {
    let v = value;
    Row::new(
        Shape::ResourceProgram,
        [label!(Label::Target, *v.target), Value::node(v.program)],
    )
}

#[cfg(feature = "compiler")]
fn describe_application(value: &crate::application::Application) -> Row {
    let v = value;
    Row::new(
        Shape::Application,
        [
            Value::text(&v.name),
            Value::node(&v.body),
            Value::list(&v.functions),
            Value::iterator(List::ApplicationImports, v),
            v.resources
                .as_ref()
                .map_or(Value::NULL, |item| Value::node(item)),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_module(value: &crate::module::Module) -> Row {
    let v = value;
    Row::new(
        Shape::Module,
        [
            Value::text(v.name()),
            Value::list(&v.code.functions),
            Value::iterator(List::ModuleImports, v),
            Value::iterator(List::ModuleExports, v),
            v.code.resources
                .as_ref()
                .map_or(Value::NULL, |item| Value::node(item)),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_source_origin(value: &SourceOrigin) -> Row {
    let v = value;
    let source = v.source();
    let span = v.span();
    let coordinates = Some(crate::ast::source_span(&source.text, span));
    Row::new(
        Shape::SourceOrigin,
        [
            Value::text(v.module()),
            Value::text(v.definition()),
            source.path.to_str().map_or(Value::NULL, Value::text),
            Value::raw(source),
            number!(source.text.len()),
            label!(Label::OriginProtocol, OriginProtocol::Utf8Byte),
            label!(Label::OriginProtocol, OriginProtocol::HalfOpen),
            number!(span.start),
            number!(span.end),
            label!(Label::OriginProtocol, OriginProtocol::UnicodeScalar),
            number!(1),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.first)),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.last)),
            path_utf16(&source.path),
            path_bytes(&source.path),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_source_declaration(value: &SourceDeclaration) -> Row {
    let v = value;
    let source = v.source();
    let span = v.span();
    let coordinates = Some(crate::ast::source_span(&source.text, span));
    Row::new(
        Shape::SourceDeclaration,
        [
            Value::text(v.module()),
            Value::text(v.declaration()),
            label!(Label::SourceRepresentation, v.representation()),
            source.path.to_str().map_or(Value::NULL, Value::text),
            Value::raw(source),
            number!(source.text.len()),
            label!(Label::OriginProtocol, OriginProtocol::Utf8Byte),
            label!(Label::OriginProtocol, OriginProtocol::HalfOpen),
            number!(span.start),
            number!(span.end),
            label!(Label::OriginProtocol, OriginProtocol::UnicodeScalar),
            number!(1),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.first)),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.last)),
            path_utf16(&source.path),
            path_bytes(&source.path),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_inline_site(value: &InlineSite) -> Row {
    let v = value;
    let span = v.span();
    let coordinates = v
        .origin()
        .map(|origin| crate::ast::source_span(&origin.source().text, span));
    Row::new(
        Shape::InlineSite,
        [
            v.origin().map_or(Value::NULL, Value::node),
            v.instance().map_or(Value::NULL, Value::text),
            label!(Label::OriginProtocol, OriginProtocol::Utf8Byte),
            label!(Label::OriginProtocol, OriginProtocol::HalfOpen),
            number!(span.start),
            number!(span.end),
            label!(Label::OriginProtocol, OriginProtocol::UnicodeScalar),
            number!(1),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.first)),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.last)),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_domain_site(value: &DomainSite) -> Row {
    let v = value;
    let span = v.span();
    let coordinates = v
        .origin()
        .map(|origin| crate::ast::source_span(&origin.source().text, span));
    Row::new(
        Shape::DomainSite,
        [
            label!(Label::DomainTransition, v.transition()),
            v.origin().map_or(Value::NULL, Value::node),
            v.instance().map_or(Value::NULL, Value::text),
            Value::text(v.target()),
            label!(Label::OriginProtocol, OriginProtocol::Utf8Byte),
            label!(Label::OriginProtocol, OriginProtocol::HalfOpen),
            number!(span.start),
            number!(span.end),
            label!(Label::OriginProtocol, OriginProtocol::UnicodeScalar),
            number!(1),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.first)),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.last)),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_source_site(value: &SourceSite) -> Row {
    let v = value;
    let span = v.span();
    let coordinates = Some(crate::ast::source_span(&v.origin().source().text, span));
    Row::new(
        Shape::SourceSite,
        [
            label!(Label::SourceSyntax, v.syntax()),
            Value::node(v.origin()),
            v.instance().map_or(Value::NULL, Value::text),
            label!(Label::OriginProtocol, OriginProtocol::OutermostFirst),
            Value::list(v.inlined_at()),
            label!(Label::OriginProtocol, OriginProtocol::OutermostFirst),
            Value::list(v.domain_path()),
            label!(Label::OriginProtocol, OriginProtocol::Utf8Byte),
            label!(Label::OriginProtocol, OriginProtocol::HalfOpen),
            number!(span.start),
            number!(span.end),
            label!(Label::OriginProtocol, OriginProtocol::UnicodeScalar),
            number!(1),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.first)),
            coordinates
                .as_ref()
                .map_or(Value::NULL, |p| Value::position(&p.last)),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_value_code_entry(value: &ValueCodeEntry) -> Row {
    let v = value;
    Row::new(
        Shape::ValueCodeEntry,
        [
            v.definition().map_or(Value::NULL, Value::node),
            Value::text(v.instance()),
            v.reference().map_or(Value::NULL, Value::node),
            number!(0),
            number!(v.capture_parameter_start()),
            Value::iterator(List::OriginCaptures, v),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_origin_capture(value: &OriginCapture<'_>) -> Row {
    let v = value;
    Row::new(
        Shape::OriginCapture,
        [
            number!(v.parameter),
            v.site.map_or(Value::NULL, Value::node),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_operation_origin(value: &OperationOrigin) -> Row {
    let v = value;
    Row::new(
        Shape::OperationOrigin,
        [
            v.source_site().map_or(Value::NULL, Value::node),
            v.generated_origin().map_or(Value::NULL, Value::node),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_stage_for_bound(value: &StageForBound) -> Row {
    let v = value;
    Row::new(
        Shape::StageForBound,
        [
            v.expression().map_or(Value::NULL, Value::node),
            number!(v.value()),
            v.evaluation().map_or(Value::NULL, Value::node),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_stage_for_iteration(value: &StageForIteration) -> Row {
    let v = value;
    Row::new(
        Shape::StageForIteration,
        [
            number!(v.index()),
            Value::boolean(v.returned()),
            Value::list(v.stages()),
            Value::list(v.calls()),
            v.expansion().map_or(Value::NULL, Value::node),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_expression_reuse(value: &ExpressionReuse) -> Row {
    let v = value;
    Row::new(
        Shape::ExpressionReuse,
        [
            label!(Label::ReuseResult, v.result()),
            Value::list(v.input_results()),
            Value::node(v.origin()),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_local_read_forward(value: &LocalReadForward) -> Row {
    let v = value;
    Row::new(
        Shape::LocalReadForward,
        [
            number!(v.result_index()),
            number!(v.result_count()),
            label!(Label::ReuseResult, v.result()),
            Value::node(v.origin()),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_indexed_store_read_forward(value: &IndexedStoreReadForward) -> Row {
    let v = value;
    Row::new(
        Shape::IndexedStoreReadForward,
        [
            number!(v.result_index()),
            number!(v.result_count()),
            label!(Label::ReuseResult, v.result()),
            Value::node(v.store()),
            Value::node(v.read()),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_input_read_forward(value: &InputReadForward) -> Row {
    let v = value;
    Row::new(
        Shape::InputReadForward,
        [number!(v.input_index()), Value::list(v.reads())],
    )
}

#[cfg(feature = "compiler")]
fn describe_reduction_input_read_forward(value: &ReductionInputReadForward) -> Row {
    let v = value;
    Row::new(
        Shape::ReductionInputReadForward,
        [
            label!(Label::ReductionInputRole, v.role()),
            number!(v.component_index()),
            Value::list(v.reads()),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_eliminated_operation(value: &EliminatedOperation) -> Row {
    match value {
        EliminatedOperation::ValueResults {
            result_types,
            integer_division_results,
            origin,
        } => Row::new(
            Shape::EliminatedValue,
            [
                Value::list(result_types),
                integer_division_results
                    .as_deref()
                    .map_or(Value::NULL, Value::list),
                Value::node(origin),
            ],
        ),
        EliminatedOperation::DirectPrivateWrite { scalar, origin } => Row::new(
            Shape::EliminatedDirectWrite,
            [
                label!(Label::OriginProtocol, OriginProtocol::Direct),
                label!(Label::Scalar, *scalar),
                Value::node(origin),
            ],
        ),
        EliminatedOperation::IndexedPrivateWrite {
            component_count,
            index_type,
            byte_offset,
            scalar,
            origin,
        } => Row::new(
            Shape::EliminatedIndexedWrite,
            [
                label!(Label::OriginProtocol, OriginProtocol::Indexed),
                number!(*component_count),
                label!(Label::Scalar, *index_type),
                number!(*byte_offset),
                label!(Label::Scalar, *scalar),
                Value::node(origin),
            ],
        ),
    }
}

#[cfg(feature = "compiler")]
fn describe_origin_interval(value: &OriginInterval<'_>) -> Row {
    let v = value;
    Row::new(
        Shape::OriginInterval,
        [Value::hex(v.0.0), Value::hex(v.0.1)],
    )
}

#[cfg(feature = "compiler")]
fn describe_generated_origin(value: &GeneratedOrigin) -> Row {
    let v = value;
    Row::new(
        Shape::GeneratedOrigin,
        [
            Value::text(v.reason().ir_name()),
            v.anchor().map_or(Value::NULL, Value::node),
        ],
    )
}

#[cfg(feature = "compiler")]
fn describe_generation_anchor(value: &GenerationAnchor) -> Row {
    match value {
        GenerationAnchor::Syntax(site) => describe_source_site(site),
        GenerationAnchor::CpuTextureSample { sample } => {
            Row::new(Shape::AnchorCpuTextureSample, [Value::node(sample)])
        }
        GenerationAnchor::Definition { origin, instance } => Row::new(
            Shape::AnchorDefinition,
            [
                origin.as_deref().map_or(Value::NULL, Value::node),
                Value::text(instance),
            ],
        ),
        GenerationAnchor::IntegerDivisionPair {
            quotient,
            remainder,
        } => Row::new(
            Shape::AnchorIntegerDivisionPair,
            [Value::node(quotient), Value::node(remainder)],
        ),
        GenerationAnchor::ExpressionReuse { retained, reused } => Row::new(
            Shape::AnchorExpressionReuse,
            [Value::node(retained), Value::list(reused)],
        ),
        GenerationAnchor::LocalReadForward { retained, reads } => Row::new(
            Shape::AnchorLocalReadForward,
            [number!(0), Value::node(retained), Value::list(reads)],
        ),
        GenerationAnchor::IndexedStoreReadForward { retained, reads } => Row::new(
            Shape::AnchorIndexedStoreReadForward,
            [number!(0), Value::node(retained), Value::list(reads)],
        ),
        GenerationAnchor::IndexedReadReuse { retained, reused } => Row::new(
            Shape::AnchorIndexedReadReuse,
            [Value::node(retained), Value::list(reused)],
        ),
        GenerationAnchor::LocalInputForward { retained, inputs } => Row::new(
            Shape::AnchorLocalInputForward,
            [
                number!(0),
                retained.as_deref().map_or(Value::NULL, Value::node),
                Value::list(inputs),
            ],
        ),
        GenerationAnchor::ReductionInputForward { retained, inputs } => Row::new(
            Shape::AnchorReductionInputForward,
            [
                number!(0),
                retained.as_deref().map_or(Value::NULL, Value::node),
                Value::list(inputs),
            ],
        ),
        GenerationAnchor::EliminatedOperations {
            retained,
            operations,
        } => Row::new(
            Shape::AnchorEliminatedOperations,
            [
                retained.as_deref().map_or(Value::NULL, Value::node),
                Value::list(operations),
            ],
        ),
        GenerationAnchor::EmptyMapRemoval { retained, stages } => Row::new(
            Shape::AnchorEmptyMapRemoval,
            [
                retained.as_deref().map_or(Value::NULL, Value::node),
                Value::list(stages),
            ],
        ),
        GenerationAnchor::StageFusion { stages } => {
            Row::new(Shape::AnchorStageFusion, [Value::list(stages)])
        }
        GenerationAnchor::IntegerDivisionResultPrune {
            retained,
            input_results,
            output_results,
        } => Row::new(
            Shape::AnchorIntegerDivisionResultPrune,
            [
                Value::node(retained),
                Value::list(input_results),
                Value::list(output_results),
            ],
        ),
        GenerationAnchor::ReductionUniformExtract {
            retained,
            partition,
            operation,
            uniform_operand_count,
        } => Row::new(
            Shape::AnchorReductionUniformExtract,
            [
                Value::node(retained),
                Value::text(partition.ir_name()),
                Value::text(operation.ir_name()),
                number!(*uniform_operand_count),
            ],
        ),
        GenerationAnchor::UnaryConstantFold {
            expression,
            operation,
            scalar,
            input_bits,
            result_bits,
            component_index,
            component_count,
        } => Row::new(
            Shape::AnchorUnaryConstantFold,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                label!(Label::UnaryOp, *operation),
                label!(Label::Scalar, *scalar),
                Value::hex(*input_bits),
                Value::hex(*result_bits),
                number!(0),
                number!(*component_index),
                number!(*component_count),
            ],
        ),
        GenerationAnchor::BinaryConstantFold {
            expression,
            operation,
            scalar,
            result_scalar,
            left_bits,
            right_bits,
            result_bits,
            left_component_index,
            left_component_count,
            right_component_index,
            right_component_count,
            component_index,
            component_count,
            retained,
        } => Row::new(
            Shape::AnchorBinaryConstantFold,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                Value::text(operation),
                label!(Label::Scalar, *scalar),
                label!(Label::Scalar, *result_scalar),
                Value::hex(*left_bits),
                Value::hex(*right_bits),
                Value::hex(*result_bits),
                number!(0),
                number!(*left_component_index),
                number!(*left_component_count),
                number!(*right_component_index),
                number!(*right_component_count),
                number!(*component_index),
                number!(*component_count),
                retained.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::CastConstantFold {
            expression,
            source_scalar,
            target_scalar,
            input_bits,
            result_bits,
            component_index,
            component_count,
        } => Row::new(
            Shape::AnchorCastConstantFold,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                label!(Label::Scalar, *source_scalar),
                label!(Label::Scalar, *target_scalar),
                Value::hex(*input_bits),
                Value::hex(*result_bits),
                number!(0),
                number!(*component_index),
                number!(*component_count),
            ],
        ),
        GenerationAnchor::BitcastConstantFold {
            expression,
            source_scalar,
            target_scalar,
            bits,
            component_index,
            component_count,
        } => Row::new(
            Shape::AnchorBitcastConstantFold,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                label!(Label::Scalar, *source_scalar),
                label!(Label::Scalar, *target_scalar),
                Value::hex(*bits),
                number!(0),
                number!(*component_index),
                number!(*component_count),
            ],
        ),
        GenerationAnchor::MinmaxKnownValue {
            expression,
            operation,
            scalar,
            left_ranges,
            right_ranges,
            left_constant_present,
            right_constant_present,
            same_value,
            result_bits,
            basis,
            left_component_index,
            left_component_count,
            right_component_index,
            right_component_count,
            component_index,
            component_count,
        } => Row::new(
            Shape::AnchorMinmaxKnownValue,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                Value::text(operation),
                label!(Label::Scalar, *scalar),
                label!(Label::OriginProtocol, OriginProtocol::ScalarNumeric),
                label!(Label::OriginProtocol, OriginProtocol::Inclusive),
                Value::origin_intervals(left_ranges),
                Value::origin_intervals(right_ranges),
                Value::boolean(*left_constant_present),
                Value::boolean(*right_constant_present),
                Value::boolean(*same_value),
                Value::hex(*result_bits),
                Value::text(basis.ir_name()),
                number!(0),
                number!(*left_component_index),
                number!(*left_component_count),
                number!(*right_component_index),
                number!(*right_component_count),
                number!(*component_index),
                number!(*component_count),
            ],
        ),
        GenerationAnchor::ComparisonKnownValue {
            expression,
            operation,
            scalar,
            left_ranges,
            right_ranges,
            left_constant_present,
            right_constant_present,
            same_value,
            result_bits,
            false_possible,
            true_possible,
            left_component_index,
            left_component_count,
            right_component_index,
            right_component_count,
            component_index,
            component_count,
            retained,
        } => Row::new(
            Shape::AnchorComparisonKnownValue,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                Value::text(operation),
                label!(Label::Scalar, *scalar),
                Value::word(ValueKind::IntervalOrder, *scalar as u64),
                label!(Label::OriginProtocol, OriginProtocol::Inclusive),
                left_ranges
                    .as_deref()
                    .map_or(Value::NULL, Value::origin_intervals),
                right_ranges
                    .as_deref()
                    .map_or(Value::NULL, Value::origin_intervals),
                Value::boolean(*left_constant_present),
                Value::boolean(*right_constant_present),
                Value::boolean(*same_value),
                Value::hex(*result_bits),
                Value::boolean(*false_possible),
                Value::boolean(*true_possible),
                number!(0),
                number!(*left_component_index),
                number!(*left_component_count),
                number!(*right_component_index),
                number!(*right_component_count),
                number!(*component_index),
                number!(*component_count),
                retained.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::ModuleConstantEvaluation {
            definition,
            constant,
            operations,
        } => Row::new(
            Shape::AnchorModuleConstantEvaluation,
            [
                definition.as_deref().map_or(Value::NULL, Value::node),
                Value::text(constant),
                Value::list(operations),
            ],
        ),
        GenerationAnchor::StageConstantEvaluation {
            expression,
            operations,
        } => Row::new(
            Shape::AnchorStageConstantEvaluation,
            [
                expression.as_deref().map_or(Value::NULL, Value::node),
                Value::list(operations),
            ],
        ),
        GenerationAnchor::StageIfSelection {
            condition,
            value,
            evaluation,
            returned,
            stages,
            calls,
            retained,
        } => Row::new(
            Shape::AnchorStageIfSelection,
            [
                condition.as_deref().map_or(Value::NULL, Value::node),
                Value::boolean(*value),
                evaluation.as_deref().map_or(Value::NULL, Value::node),
                Value::boolean(*returned),
                Value::list(stages),
                Value::list(calls),
                retained.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::StageForExpansion {
            statement,
            counter,
            first,
            last,
            iterations,
            retained,
        } => Row::new(
            Shape::AnchorStageForExpansion,
            [
                statement.as_deref().map_or(Value::NULL, Value::node),
                Value::text(counter),
                Value::node(first),
                Value::node(last),
                Value::list(iterations),
                retained.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::DomainEntry { context, expansion } => Row::new(
            Shape::AnchorDomainEntry,
            [
                context.as_deref().map_or(Value::NULL, Value::node),
                expansion.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::StageConstantReference {
            reference,
            retained,
        } => Row::new(
            Shape::AnchorStageConstantReference,
            [
                reference.as_deref().map_or(Value::NULL, Value::node),
                retained.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::DomainCallLiteral { call, evaluation } => Row::new(
            Shape::AnchorDomainCallLiteral,
            [
                call.as_deref().map_or(Value::NULL, Value::node),
                evaluation.as_deref().map_or(Value::NULL, Value::node),
            ],
        ),
        GenerationAnchor::DeclarationReference {
            declaration,
            retained,
        } => Row::new(
            Shape::AnchorDeclarationReference,
            [Value::node(declaration.as_ref()), Value::node(retained)],
        ),
        GenerationAnchor::ContractCondition {
            declaration,
            span,
            retained,
        } => {
            let coordinates = Some(crate::ast::source_span(&declaration.source().text, *span));
            Row::new(
                Shape::AnchorContractCondition,
                [
                    Value::node(declaration.as_ref()),
                    Value::node(retained),
                    label!(Label::OriginProtocol, OriginProtocol::Utf8Byte),
                    label!(Label::OriginProtocol, OriginProtocol::HalfOpen),
                    number!(span.start),
                    number!(span.end),
                    label!(Label::OriginProtocol, OriginProtocol::UnicodeScalar),
                    number!(1),
                    coordinates
                        .as_ref()
                        .map_or(Value::NULL, |p| Value::position(&p.first)),
                    coordinates
                        .as_ref()
                        .map_or(Value::NULL, |p| Value::position(&p.last)),
                ],
            )
        }
    }
}

#[cfg(feature = "compiler")]
pub(super) fn report_record(value: &impl ReportRecord) -> String {
    report(Value::node(value))
}

fn host() -> Host {
    Host {
        project,
        visit,
        raw: emit_raw,
        text: emit_text,
        string: emit_string,
        number: emit_number,
    }
}

fn report(value: Value) -> String {
    let mut text = String::new();
    unsafe { write_report(value, &ArtifactSink::string(&mut text), host()); }
    text
}

#[cfg(feature = "compiler")]
pub(super) fn write_record(value: &impl ReportRecord, sink: ArtifactSink) {
    unsafe { write_report(Value::node(value), &sink, host()); }
}

#[cfg(feature = "compiler")]
fn named_report(functions: &[FunctionBody], name: &str) -> Option<String> {
    let mut text = String::new();
    let found =
        unsafe { write_named_report(Value::list(functions), name.into(), &ArtifactSink::string(&mut text), host()) };
    (found != 0).then_some(text)
}

impl ValueCode {
    /// Serializes this value; its construction/optimization phase belongs to the caller.
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

impl FunctionBody {
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

impl Stage {
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

#[cfg(feature = "compiler")]
impl ReductionKernel {
    /// Serializes this lowered kernel; operation retains the original value functions.
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

#[cfg(feature = "compiler")]
impl Program {
    /// Borrows the actual compiler result. No optimization, lowering or codegen is performed.
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

#[cfg(feature = "compiler")]
impl ParameterOrigin {
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

#[cfg(feature = "compiler")]
impl ArgumentOrigin {
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
}

#[cfg(feature = "compiler")]
impl crate::application::Application {
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
    pub fn function_ir_json(&self, name: &str) -> Option<String> {
        named_report(&self.functions, name)
    }
}

#[cfg(feature = "compiler")]
impl crate::module::Module {
    pub fn ir_json(&self) -> String {
        report(Value::node(self))
    }
    pub fn function_ir_json(&self, name: &str) -> Option<String> {
        named_report(&self.code.functions, name)
    }
}
