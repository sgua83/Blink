pub(crate) use execution as scalar_ranges;
use crate::ast::{Access, Target, TextureDimension};
use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void, num::NonZeroU64};
#[cfg(feature = "compiler")]
mod origin {
    //! Compiler-only definition facts retain the original immutable source snapshot.
    use crate::ast::{Source, Span};

    #[derive(Clone, Debug)]
    pub struct SourceOrigin {
        pub(crate) source: Source,
        pub(crate) span: Span,
        pub(crate) module: String,
        pub(crate) definition: String,
    }
    impl SourceOrigin {
        pub fn source(&self) -> &Source { &self.source }
        pub fn span(&self) -> Span { self.span }
        pub fn module(&self) -> &str { &self.module }
        pub fn definition(&self) -> &str { &self.definition }
        /// Queries this definition snapshot; the owning IR retains its concrete instance name.
        /// This is not an instruction, inlining, optimization or machine-address mapping.
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
        pub(crate) fn write_ir_json(&self, sink: crate::codec::ArtifactSink) {
            super::query::write_record(self, sink);
        }
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum DeclarationRepresentation { Source, CompiledInterface }
    /// A real declaration snapshot, distinct from a provider implementation.
    #[derive(Clone, Debug)]
    pub struct SourceDeclaration {
        pub(crate) source: Source,
        pub(crate) span: Span,
        pub(crate) module: String,
        pub(crate) declaration: String,
        pub(crate) representation: DeclarationRepresentation,
    }
    impl SourceDeclaration {
        pub fn source(&self) -> &Source { &self.source }
        pub fn span(&self) -> Span { self.span }
        pub fn module(&self) -> &str { &self.module }
        pub fn declaration(&self) -> &str { &self.declaration }
        pub fn representation(&self) -> DeclarationRepresentation { self.representation }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }

    /// The actual syntax that drove this operation's emission, before later IR rewrites.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum SourceSyntax { Statement, Expression, Place, Parameter }
    /// One actual compiler inline expansion point, in its caller's source coordinates.
    #[derive(Clone)]
    pub struct InlineSite {
        pub(crate) origin: Option<std::sync::Arc<SourceOrigin>>,
        pub(crate) instance: Option<std::sync::Arc<str>>,
        pub(crate) span: Span,
    }
    impl std::fmt::Debug for InlineSite {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.debug_struct("InlineSite")
                .field("origin", &self.origin.as_ref().map(|o| (&o.module, &o.definition, &o.source.path)))
                .field("instance", &self.instance).field("span", &self.span).finish()
        }
    }
    #[derive(Clone, Debug)]
    pub(crate) struct SourceContext {
        pub instance: Option<std::sync::Arc<str>>,
        pub inlined_at: Box<[InlineSite]>,
        pub domain_path: std::sync::Arc<[DomainSite]>,
    }
    /// One actual domain transition, separate from ordinary function inlining.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum DomainTransition { Expanded, Compiled }
    #[derive(Clone, Debug)]
    pub struct DomainSite {
        pub(crate) origin: Option<std::sync::Arc<SourceOrigin>>,
        pub(crate) instance: Option<std::sync::Arc<str>>,
        pub(crate) span: Span,
        pub(crate) target: std::sync::Arc<str>,
        pub(crate) transition: DomainTransition,
    }
    impl DomainSite {
        pub fn origin(&self) -> Option<&SourceOrigin> { self.origin.as_deref() }
        pub fn instance(&self) -> Option<&str> { self.instance.as_deref() }
        pub fn span(&self) -> Span { self.span }
        pub fn target(&self) -> &str { &self.target }
        pub fn transition(&self) -> DomainTransition { self.transition }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub struct SourceSite {
        pub(crate) origin: std::sync::Arc<SourceOrigin>,
        pub(crate) context: std::sync::Arc<SourceContext>,
        pub(crate) span: Span,
        pub(crate) syntax: SourceSyntax,
    }
    impl InlineSite {
        pub fn origin(&self) -> Option<&SourceOrigin> { self.origin.as_deref() }
        pub fn instance(&self) -> Option<&str> { self.instance.as_deref() }
        pub fn span(&self) -> Span { self.span }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    impl SourceSite {
        pub fn origin(&self) -> &SourceOrigin { &self.origin }
        pub fn span(&self) -> Span { self.span }
        pub fn syntax(&self) -> SourceSyntax { self.syntax }
        pub fn instance(&self) -> Option<&str> { self.context.instance.as_deref() }
        /// Actual compiler inline expansion points, from the outermost to the innermost caller.
        pub fn inlined_at(&self) -> &[InlineSite] { &self.context.inlined_at }
        /// Actual source expansion and compiled domain boundaries, outermost first.
        pub fn domain_path(&self) -> &[DomainSite] { &self.context.domain_path }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
        pub(crate) fn write_ir_json(&self, sink: crate::codec::ArtifactSink) {
            super::query::write_record(self, sink);
        }
    }

    impl super::Stage {
        /// Original collective call or parallel statement, independent of generated code or later fusion.
        pub fn operation_source(&self) -> Option<&SourceSite> { self.operation_source.as_deref() }
    }

    /// The actual static value-function selection and its caller-side source facts.
    #[derive(Clone, Debug)]
    pub struct ValueCodeEntry {
        pub(crate) definition: Option<std::sync::Arc<SourceOrigin>>,
        pub(crate) instance: std::sync::Arc<str>,
        pub(crate) reference: Option<std::sync::Arc<SourceSite>>,
        pub(crate) capture_parameter_start: usize,
        pub(crate) captures: Box<[Option<std::sync::Arc<SourceSite>>]>,
    }
    impl ValueCodeEntry {
        pub fn definition(&self) -> Option<&SourceOrigin> { self.definition.as_deref() }
        pub fn instance(&self) -> &str { &self.instance }
        pub fn reference(&self) -> Option<&SourceSite> { self.reference.as_deref() }
        /// Zero-based B parameter index of the first capture, before scalar flattening.
        pub fn capture_parameter_start(&self) -> usize { self.capture_parameter_start }
        pub fn captures(&self) -> impl ExactSizeIterator<Item = Option<&SourceSite>> {
            self.captures.iter().map(|site| site.as_deref())
        }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    impl super::ValueCode {
        pub fn entry_origin(&self) -> Option<&ValueCodeEntry> { self.entry_origin.as_deref() }
    }

    /// A real compiler generation responsibility, independent of an optional syntax trigger.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    #[repr(u32)]
    pub enum GenerationReason {
        ParallelIndex, ClearPrefix, ApplicationEntry, ApplicationEntryCall,
        FrameErrorReceiver, FrameErrorContext, FrameCreate, FrameReadiness, FrameFailureExit, FrameDestroy,
        DatasetAllocate,
        DatasetInitializeCursor, DatasetInitializeCondition, DatasetInitializeCall,
        DatasetInitializeWrite, DatasetInitializeAdvance, DatasetInitializeLoop,
        DatasetBindSlots, DatasetAssignSlots, DatasetRelease,
        DatasetDropCursor, DatasetDropCondition, DatasetDropIndex,
        DatasetDropElementRead, DatasetDropAdvance, DatasetDropLoop,
        UserOwnedDrop, ConditionalDropBranch, ConditionalDropCondition,
        VariantDropBranch, VariantDropCondition,
        DatasetResizeFill,
        DatasetResizeCall,
        DatasetAddress,
        DatasetStorageAddress,
        DatasetRootAddress,
        DatasetOffsetAddress,
        DatasetWriteAddress,
        DatasetAccessLayout,
        DatasetFieldLayout,
        DatasetProjectionAddress,
        DatasetUpload, DatasetDownload,
        ApplicationDomainCall,
        DomainEntry,
        DomainCallLiteral,
        DomainPartCall,
        DatasetCallArgument,
        DatasetBorrowStrideCast,
        CpuTextureSample,
        ArrayParameterStore,
        IntegerDivisionPair,
        ExpressionReuse,
        LocalReadForward,
        IndexedStoreReadForward,
        IndexedReadReuse,
        UnusedOperations,
        EmptyMapRemoval,
        StageFusion,
        IntegerDivisionResultPrune,
        ReductionUniformExtract,
        UnaryConstantFold,
        BinaryConstantFold,
        CastConstantFold,
        BitcastConstantFold,
        MinmaxKnownValue,
        ComparisonKnownValue,
        ModuleConstantEvaluation,
        StageConstantEvaluation,
        StageIfSelection,
        StageForExpansion,
        StageConstantReference,
        DeclarationReference,
        ContractCondition,
        DatasetInitializeComplete,
        DatasetResizeComplete,
        DatasetWriteComplete,
        DatasetCallComplete,
        DatasetElementDrop,
    }
    /// Only the immutable origin facts of a consumed operation, never its IR or values.
    #[derive(Clone, Debug, Default)]
    pub struct OperationOrigin {
        pub(crate) source_site: Option<std::sync::Arc<SourceSite>>,
        pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    }
    impl OperationOrigin {
        pub(crate) fn from_instruction(value: &super::Inst) -> Self {
            Self { source_site: value.source_site.clone(), generated_origin: value.generated_origin.clone() }
        }
        pub fn source_site(&self) -> Option<&SourceSite> { self.source_site.as_deref() }
        pub fn generated_origin(&self) -> Option<&GeneratedOrigin> { self.generated_origin.as_deref() }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
        pub(crate) fn write_ir_json(&self, sink: crate::codec::ArtifactSink) {
            super::query::write_record(self, sink);
        }
    }
    #[derive(Clone, Debug)]
    pub struct StageForBound {
        pub(crate) expression: Option<std::sync::Arc<SourceSite>>,
        pub(crate) value: u32,
        pub(crate) evaluation: Option<std::sync::Arc<GeneratedOrigin>>,
    }
    impl StageForBound {
        pub fn expression(&self) -> Option<&SourceSite> { self.expression.as_deref() }
        pub fn value(&self) -> u32 { self.value }
        pub fn evaluation(&self) -> Option<&GeneratedOrigin> { self.evaluation.as_deref() }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub struct StageForIteration {
        pub(crate) index: u32,
        pub(crate) returned: bool,
        pub(crate) stages: Vec<OperationOrigin>,
        pub(crate) calls: Vec<OperationOrigin>,
        pub(crate) expansion: Option<std::sync::Arc<GeneratedOrigin>>,
    }
    impl StageForIteration {
        pub fn index(&self) -> u32 { self.index }
        pub fn returned(&self) -> bool { self.returned }
        pub fn stages(&self) -> &[OperationOrigin] { &self.stages }
        pub fn calls(&self) -> &[OperationOrigin] { &self.calls }
        pub fn expansion(&self) -> Option<&GeneratedOrigin> { self.expansion.as_deref() }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    #[repr(u32)]
    pub enum ReuseResult { Value, Quotient, Remainder }
    #[derive(Clone, Debug)]
    pub struct ExpressionReuse {
        pub(crate) result: ReuseResult,
        pub(crate) paired_input: bool,
        pub(crate) origin: OperationOrigin,
    }
    impl ExpressionReuse {
        pub fn result(&self) -> ReuseResult { self.result }
        pub fn input_results(&self) -> &[ReuseResult] {
            if self.paired_input { &[ReuseResult::Quotient, ReuseResult::Remainder] }
            else { std::slice::from_ref(&self.result) }
        }
        pub fn origin(&self) -> &OperationOrigin { &self.origin }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub struct LocalReadForward {
        pub(crate) result_index: usize,
        pub(crate) result_count: usize,
        pub(crate) result: ReuseResult,
        pub(crate) origin: OperationOrigin,
    }
    impl LocalReadForward {
        pub fn result_index(&self) -> usize { self.result_index }
        pub fn result_count(&self) -> usize { self.result_count }
        pub fn result(&self) -> ReuseResult { self.result }
        pub fn origin(&self) -> &OperationOrigin { &self.origin }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub struct IndexedStoreReadForward {
        pub(crate) result_index: usize,
        pub(crate) result_count: usize,
        pub(crate) result: ReuseResult,
        pub(crate) store: OperationOrigin,
        pub(crate) read: OperationOrigin,
    }
    impl IndexedStoreReadForward {
        pub fn result_index(&self) -> usize { self.result_index }
        pub fn result_count(&self) -> usize { self.result_count }
        pub fn result(&self) -> ReuseResult { self.result }
        pub fn store(&self) -> &OperationOrigin { &self.store }
        pub fn read(&self) -> &OperationOrigin { &self.read }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub struct InputReadForward {
        pub(crate) input_index: usize,
        pub(crate) reads: Vec<OperationOrigin>,
    }
    impl InputReadForward {
        pub fn input_index(&self) -> usize { self.input_index }
        pub fn reads(&self) -> &[OperationOrigin] { &self.reads }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    #[repr(u32)]
    pub enum ReductionInputRole { Source, Left, Right }
    #[derive(Clone, Debug)]
    pub struct ReductionInputReadForward {
        pub(crate) role: ReductionInputRole,
        pub(crate) component_index: usize,
        pub(crate) reads: Vec<OperationOrigin>,
    }
    impl ReductionInputReadForward {
        pub fn role(&self) -> ReductionInputRole { self.role }
        pub fn component_index(&self) -> usize { self.component_index }
        pub fn reads(&self) -> &[OperationOrigin] { &self.reads }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub enum EliminatedOperation {
        ValueResults {
            result_types: Vec<super::Scalar>,
            integer_division_results: Option<Vec<super::IntegerDivisionOp>>,
            origin: OperationOrigin,
        },
        DirectPrivateWrite { scalar: super::Scalar, origin: OperationOrigin },
        IndexedPrivateWrite {
            component_count: usize,
            index_type: super::Scalar,
            byte_offset: u32,
            scalar: super::Scalar,
            origin: OperationOrigin,
        },
    }
    impl EliminatedOperation {
        pub fn result_types(&self) -> Option<&[super::Scalar]> {
            match self { Self::ValueResults { result_types, .. } => Some(result_types), Self::DirectPrivateWrite { .. } | Self::IndexedPrivateWrite { .. } => None }
        }
        pub fn integer_division_results(&self) -> Option<&[super::IntegerDivisionOp]> {
            match self { Self::ValueResults { integer_division_results, .. } => integer_division_results.as_deref(), Self::DirectPrivateWrite { .. } | Self::IndexedPrivateWrite { .. } => None }
        }
        pub fn origin(&self) -> &OperationOrigin {
            match self { Self::ValueResults { origin, .. } | Self::DirectPrivateWrite { origin, .. } | Self::IndexedPrivateWrite { origin, .. } => origin }
        }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    #[repr(u32)]
    pub enum ReductionPartition { Identity, Project, Combine }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    #[repr(u32)]
    pub enum ReductionUniformOperation { Constant, Uniform, BufferStride, Unary, Binary, Cast, Math, Select, ConstantIntegerDivide }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    #[repr(u32)]
    pub enum IntegerKnownValueBasis { SingletonRange, ZeroCondition }
    #[derive(Clone, Debug)]
    pub enum GenerationAnchor {
        Syntax(std::sync::Arc<SourceSite>),
        CpuTextureSample { sample: OperationOrigin },
        Definition { origin: Option<std::sync::Arc<SourceOrigin>>, instance: std::sync::Arc<str> },
        IntegerDivisionPair { quotient: OperationOrigin, remainder: OperationOrigin },
        ExpressionReuse { retained: OperationOrigin, reused: Vec<ExpressionReuse> },
        LocalReadForward { retained: OperationOrigin, reads: Vec<LocalReadForward> },
        IndexedStoreReadForward { retained: OperationOrigin, reads: Vec<IndexedStoreReadForward> },
        IndexedReadReuse { retained: OperationOrigin, reused: Vec<OperationOrigin> },
        LocalInputForward { retained: Option<std::sync::Arc<GeneratedOrigin>>, inputs: Vec<InputReadForward> },
        ReductionInputForward { retained: Option<std::sync::Arc<GeneratedOrigin>>, inputs: Vec<ReductionInputReadForward> },
        EliminatedOperations { retained: Option<std::sync::Arc<GeneratedOrigin>>, operations: Vec<EliminatedOperation> },
        EmptyMapRemoval { retained: Option<std::sync::Arc<GeneratedOrigin>>, stages: Vec<OperationOrigin> },
        StageFusion { stages: Vec<OperationOrigin> },
        IntegerDivisionResultPrune { retained: OperationOrigin, input_results: Vec<super::IntegerDivisionOp>, output_results: Vec<super::IntegerDivisionOp> },
        ReductionUniformExtract { retained: OperationOrigin, partition: ReductionPartition, operation: ReductionUniformOperation, uniform_operand_count: usize },
        UnaryConstantFold {
            expression: Option<std::sync::Arc<SourceSite>>, operation: super::UnaryOp, scalar: super::Scalar,
            input_bits: super::Bits, result_bits: super::Bits, component_index: usize, component_count: usize,
        },
        BinaryConstantFold {
            expression: Option<std::sync::Arc<SourceSite>>, operation: std::sync::Arc<str>, scalar: super::Scalar,
            result_scalar: super::Scalar, left_bits: super::Bits, right_bits: super::Bits, result_bits: super::Bits,
            left_component_index: usize, left_component_count: usize,
            right_component_index: usize, right_component_count: usize,
            component_index: usize, component_count: usize, retained: Option<std::sync::Arc<GeneratedOrigin>>,
        },
        CastConstantFold {
            expression: Option<std::sync::Arc<SourceSite>>, source_scalar: super::Scalar, target_scalar: super::Scalar,
            input_bits: super::Bits, result_bits: super::Bits, component_index: usize, component_count: usize,
        },
        BitcastConstantFold {
            expression: Option<std::sync::Arc<SourceSite>>, source_scalar: super::Scalar, target_scalar: super::Scalar,
            bits: super::Bits, component_index: usize, component_count: usize,
        },
        MinmaxKnownValue {
            expression: Option<std::sync::Arc<SourceSite>>, operation: std::sync::Arc<str>, scalar: super::Scalar,
            left_ranges: Vec<(super::Bits, super::Bits)>, right_ranges: Vec<(super::Bits, super::Bits)>,
            left_constant_present: bool, right_constant_present: bool, same_value: bool,
            result_bits: super::Bits, basis: IntegerKnownValueBasis,
            left_component_index: usize, left_component_count: usize,
            right_component_index: usize, right_component_count: usize,
            component_index: usize, component_count: usize,
        },
        ComparisonKnownValue {
            expression: Option<std::sync::Arc<SourceSite>>, operation: std::sync::Arc<str>, scalar: super::Scalar,
            left_ranges: Option<Vec<(super::Bits, super::Bits)>>, right_ranges: Option<Vec<(super::Bits, super::Bits)>>,
            left_constant_present: bool, right_constant_present: bool, same_value: bool,
            result_bits: super::Bits, false_possible: bool, true_possible: bool,
            left_component_index: usize, left_component_count: usize, right_component_index: usize, right_component_count: usize,
            component_index: usize, component_count: usize, retained: Option<std::sync::Arc<GeneratedOrigin>>,
        },
        ModuleConstantEvaluation {
            definition: Option<std::sync::Arc<SourceOrigin>>, constant: std::sync::Arc<str>, operations: Vec<OperationOrigin>,
        },
        StageConstantEvaluation { expression: Option<std::sync::Arc<SourceSite>>, operations: Vec<OperationOrigin> },
        StageIfSelection {
            condition: Option<std::sync::Arc<SourceSite>>, value: bool,
            evaluation: Option<std::sync::Arc<GeneratedOrigin>>, returned: bool,
            stages: Vec<OperationOrigin>, calls: Vec<OperationOrigin>,
            retained: Option<std::sync::Arc<GeneratedOrigin>>,
        },
        StageForExpansion {
            statement: Option<std::sync::Arc<SourceSite>>, counter: std::sync::Arc<str>,
            first: StageForBound, last: StageForBound, iterations: Vec<StageForIteration>,
            retained: Option<std::sync::Arc<GeneratedOrigin>>,
        },
        DomainEntry { context: Option<Box<GenerationAnchor>>, expansion: Option<std::sync::Arc<GeneratedOrigin>> },
        StageConstantReference { reference: Option<std::sync::Arc<SourceSite>>, retained: Option<std::sync::Arc<GeneratedOrigin>> },
        DomainCallLiteral { call: Option<std::sync::Arc<SourceSite>>, evaluation: Option<std::sync::Arc<GeneratedOrigin>> },
        DeclarationReference { declaration: std::sync::Arc<SourceDeclaration>, retained: OperationOrigin },
        ContractCondition { declaration: std::sync::Arc<SourceDeclaration>, span: Span, retained: OperationOrigin },
    }
    impl GenerationAnchor {

        pub fn syntax(&self) -> Option<&SourceSite> { crate::native::material::anchor_location(self).0 }
        pub fn origin(&self) -> Option<&SourceOrigin> { crate::native::material::anchor_location(self).1 }
        pub fn instance(&self) -> Option<&str> { crate::native::material::anchor_location(self).2 }

        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    #[derive(Clone, Debug)]
    pub struct GeneratedOrigin {
        pub(crate) reason: GenerationReason,
        pub(crate) trigger: Option<GenerationAnchor>,
    }
    impl GeneratedOrigin {
        pub(crate) fn eliminated_operations(origin: &mut Option<std::sync::Arc<Self>>, operations: Vec<EliminatedOperation>) {
            if !operations.is_empty() {
                let retained = origin.take();
                *origin = Some(std::sync::Arc::new(Self {
                    reason: GenerationReason::UnusedOperations,
                    trigger: Some(GenerationAnchor::EliminatedOperations { retained, operations }),
                }));
            }
        }

        pub(crate) fn remove_input_prefix(origin: &mut Option<std::sync::Arc<Self>>, count: usize) {
            type Slot = Option<std::sync::Arc<GeneratedOrigin>>;
            type Inputs = Vec<InputReadForward>;

            #[repr(C)]
            #[derive(Default)]
            struct Rows { retained: *mut Slot, rows: *mut Inputs, count: usize }

            #[repr(C)]
            struct Host {
                inspect: unsafe extern "C" fn(&mut Slot) -> Rows,
                index: unsafe extern "C" fn(&mut Inputs, usize) -> *mut usize,
                move_row: unsafe extern "C" fn(&mut Inputs, usize, usize),
                truncate: unsafe extern "C" fn(&mut Inputs, usize),
                replace: unsafe extern "C" fn(&mut Slot, *mut Slot),
            }

            unsafe extern "C" {
                #[link_name = "bootstrap.ir_rewrite::trim_origin_inputs"]
                fn trim(origin: &mut Slot, prefix: usize, host: Host);
            }

            unsafe extern "C" fn inspect(slot: &mut Slot) -> Rows {
                match slot.as_mut().and_then(|value| std::sync::Arc::make_mut(value).trigger.as_mut()) {
                    Some(GenerationAnchor::LocalInputForward { retained, inputs }) =>
                        Rows { retained, count: inputs.len(), rows: inputs },
                    Some(GenerationAnchor::EliminatedOperations { retained, .. }) => Rows { retained, ..Rows::default() },
                    _ => Rows::default(),
                }
            }
            unsafe extern "C" fn index(rows: &mut Inputs, row: usize) -> *mut usize { &mut rows[row].input_index }
            unsafe extern "C" fn move_row(rows: &mut Inputs, read: usize, kept: usize) { rows.swap(read, kept); }
            unsafe extern "C" fn truncate(rows: &mut Inputs, kept: usize) { rows.truncate(kept); }
            unsafe extern "C" fn replace(slot: &mut Slot, retained: *mut Slot) {
                *slot = unsafe { (&mut *retained).take() };
            }

            unsafe { trim(origin, count, Host { inspect, index, move_row, truncate, replace }); }
        }

        pub fn reason(&self) -> GenerationReason { self.reason }
        /// Returns a single syntax trigger; definitions and multi-input rewrites use their anchor.
        pub fn trigger(&self) -> Option<&SourceSite> { self.trigger.as_ref().and_then(GenerationAnchor::syntax) }
        pub fn anchor(&self) -> Option<&GenerationAnchor> { self.trigger.as_ref() }
        pub fn ir_json(&self) -> String { super::query::report_record(self) }
    }
    impl super::Stage {
        pub fn generated_origin(&self) -> Option<&GeneratedOrigin> { self.generated_origin.as_deref() }
    }
    impl super::ValueCode {
        pub fn generated_origin(&self) -> Option<&GeneratedOrigin> { self.generated_origin.as_deref() }
    }
    impl super::Program {
        pub fn generated_origin(&self) -> Option<&GeneratedOrigin> { self.generated_origin.as_deref() }
    }

    impl super::Inst {
        pub(crate) fn reference_declaration(&mut self, declaration: std::sync::Arc<SourceDeclaration>) {
            let retained = OperationOrigin::from_instruction(self);
            self.generated_origin = Some(std::sync::Arc::new(GeneratedOrigin {
                reason: GenerationReason::DeclarationReference,
                trigger: Some(GenerationAnchor::DeclarationReference { declaration, retained }),
            }));
        }
    }
}
#[cfg(feature = "compiler")]
pub use origin::{SourceOrigin, SourceDeclaration, DeclarationRepresentation, SourceSite, SourceSyntax, InlineSite, DomainSite, DomainTransition, ValueCodeEntry, GeneratedOrigin, GenerationReason, GenerationAnchor, IntegerKnownValueBasis, OperationOrigin, StageForBound, StageForIteration, ExpressionReuse, ReuseResult, LocalReadForward, IndexedStoreReadForward, InputReadForward, ReductionInputRole, ReductionInputReadForward, ReductionPartition, ReductionUniformOperation, EliminatedOperation};
#[cfg(feature = "compiler")]
pub(crate) use origin::SourceContext;
pub(crate) mod layout {
    //! JSON of the original value and program interface layouts. Blink controls the
    //! traversal, writes the schema and owns the encoded text.
    use super::{ProgramInterface, Scalar, Ty};
    use crate::codec::{ArtifactBuffer, ArtifactSink};
    #[cfg(feature = "compiler")]
    use crate::ast::TypeName;
    #[cfg(feature = "compiler")]
    use std::collections::BTreeSet;
    use std::{ffi::c_void, ptr, slice, str};

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct Text {
        pub(crate) bytes: *const u8,
        length: usize,
    }

    impl Text {
        pub(crate) unsafe fn as_bytes(&self) -> &[u8] {
            unsafe { slice::from_raw_parts(self.bytes, self.length) }
        }

        pub(crate) unsafe fn as_str(&self) -> &str {
            unsafe { str::from_utf8_unchecked(self.as_bytes()) }
        }
    }

    impl From<&str> for Text {
        fn from(value: &str) -> Self {
            Self { bytes: value.as_ptr(), length: value.len() }
        }
    }

    #[repr(C)]
    struct LayoutComponents {
        data: *const c_void,
        count: usize,
        stride: usize,
        scalar_offset: usize,
        offset_offset: usize,
    }

    #[repr(C)]
    struct LayoutNode {
        name: Text,
        cleanup: Text,
        array: *const c_void,
        view: *const c_void,
        values_data: *const u32,
        flags: u32,
        size: u32,
        align: u32,
        arguments_data: *const c_void,
        argument_stride: usize,
        arguments: usize,
        values: usize,
        components: LayoutComponents,
        fields: usize,
        variants: usize,
    }

    #[repr(C)]
    struct LayoutField {
        name: Text,
        offset: u32,
        value: *const c_void,
    }

    #[repr(C)]
    struct LayoutVariant {
        name: Text,
        discriminant: u32,
        offset: u32,
        value: *const c_void,
    }

    #[repr(u32)]
    #[allow(dead_code)] // Blink produces the continuation actions.
    enum PartKind { Done, Value, Fields, Variants, Array, View, Dataset, End, Close, Release }

    #[repr(C)]
    struct Part {
        kind: PartKind,
        value: *const c_void,
        index: usize,
    }

    #[cfg(feature = "compiler")]
    #[repr(u32)]
    #[allow(dead_code)] // Blink produces the requests.
    enum Need { Done, Resolve, Release }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct Request {
        need: Need,
        value: *const c_void,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct LayoutSink {
        push: unsafe extern "C" fn(*mut c_void, Part),
        pop: unsafe extern "C" fn(*mut c_void) -> Part,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct LayoutSource {
        node: unsafe extern "C" fn(*const c_void) -> LayoutNode,
        field: unsafe extern "C" fn(*const c_void, usize) -> LayoutField,
        variant: unsafe extern "C" fn(*const c_void, usize) -> LayoutVariant,
        dataset_name: unsafe extern "C" fn(*mut c_void, *const c_void),
    }

    #[repr(C)]
    struct LayoutProgram {
        name: Text,
        target: u32,
        uniform_bytes: u32,
        buffers: usize,
        uniforms: usize,
    }

    #[repr(C)]
    struct LayoutBuffer {
        name: Text,
        access: u32,
        stride: u32,
        count_present: u32,
        count: u32,
        element: *const c_void,
    }

    #[repr(C)]
    struct LayoutUniform {
        name: Text,
        offset: u32,
        value: *const c_void,
    }

    #[repr(C)]
    pub(crate) struct LayoutInterface {
        owner: unsafe extern "C" fn(*const c_void) -> LayoutProgram,
        buffer: unsafe extern "C" fn(*const c_void, usize) -> LayoutBuffer,
        uniform: unsafe extern "C" fn(*const c_void, usize) -> LayoutUniform,
    }

    unsafe extern "C" {
        #[link_name = "codec.layout::write_value"]
        fn write_value(sink: ArtifactSink, out: *mut c_void, value: *const c_void, stack: LayoutSink, source: LayoutSource);
        #[cfg(feature = "compiler")]
        #[link_name = "codec.layout::next_reference"]
        fn next_reference(sink: ArtifactSink, out: *mut c_void, stack: LayoutSink, source: LayoutSource) -> Request;
        #[cfg(feature = "compiler")]
        #[link_name = "codec.layout::resolved_element"]
        fn resolved_element(sink: ArtifactSink, out: *mut c_void, value: *const c_void, repeated: u32,
            stack: LayoutSink, source: LayoutSource);
        #[link_name = "codec.layout::write_interface"]
        fn write_interface(sink: ArtifactSink, out: *mut c_void, program: *const c_void, stack: LayoutSink,
            source: LayoutSource, interface: LayoutInterface);
    }

    const SINK: LayoutSink = LayoutSink { push: push_part, pop: pop_part };
    const SOURCE: LayoutSource = LayoutSource {
        node, field, variant, dataset_name,
    };


    impl Ty {
        /// Describes this actual value layout. Referenced storage is separate from its descriptor.
        pub fn layout_json(&self) -> String {
            let mut output = ArtifactBuffer::default();
            self.layout_into(output.sink());
            output.into_text()
        }

        pub(crate) fn layout_into(&self, sink: ArtifactSink) {
            let mut parts = Vec::<Part>::new();
            unsafe { write_value(sink, ptr::from_mut(&mut parts).cast(), ptr::from_ref(self).cast(), SINK, SOURCE) };
        }
    }

    /// The source query lends its root and holds only the nominal elements still referenced by Blink.
    #[cfg(feature = "compiler")]
    pub(crate) struct ExpandedLayout<'a> {
        text: ArtifactBuffer,
        parts: Vec<Part>,
        active: BTreeSet<String>,
        resolved: Vec<Box<Ty>>,
        _root: &'a Ty,
    }

    #[cfg(feature = "compiler")]
    impl<'a> ExpandedLayout<'a> {
        pub(crate) fn new(root: &'a Ty) -> Self {
            let parts = vec![Part { kind: PartKind::Value, value: ptr::from_ref(root).cast(), index: 0 }];
            Self { text: ArtifactBuffer::default(), parts, active: BTreeSet::from([root.name.clone()]),
                resolved: Vec::new(), _root: root }
        }

        pub(crate) fn next(&mut self) -> Option<&TypeName> {
            loop {
                let request = unsafe {
                    next_reference(self.text.sink(), ptr::from_mut(&mut self.parts).cast(), SINK, SOURCE)
                };
                match request.need {
                    Need::Done => return None,
                    Need::Resolve => return unsafe { &*request.value.cast::<Ty>() }.dataset.as_deref(),
                    Need::Release => {
                        self.active.remove(&unsafe { &*request.value.cast::<Ty>() }.name);
                        self.resolved.pop();
                    }
                }
            }
        }

        pub(crate) fn expand(&mut self, value: Ty) {
            let repeated = !self.active.insert(value.name.clone());
            let pointer = if repeated {
                ptr::from_ref(&value).cast()
            } else {
                let value = Box::new(value);
                let pointer = ptr::from_ref(value.as_ref()).cast();
                self.resolved.push(value);
                pointer
            };
            unsafe { resolved_element(self.text.sink(), ptr::from_mut(&mut self.parts).cast(),
                pointer, u32::from(repeated), SINK, SOURCE) };
        }

        pub(crate) fn finish(self) -> String {
            self.text.into_text()
        }
    }

    /// JSON of the existing interface's data layouts, including interfaces loaded from an image.
    pub fn interface_layout_json<P: ProgramInterface + ?Sized>(program: &P) -> String {
        let mut output = ArtifactBuffer::default();
        interface_layout_into(program, output.sink());
        output.into_text()
    }

    #[doc(hidden)]
    pub fn interface_layout_into<P: ProgramInterface + ?Sized>(program: &P, sink: ArtifactSink) {
        let mut parts = Vec::<Part>::new();
        unsafe { write_interface(sink, ptr::from_mut(&mut parts).cast(), ptr::from_ref(&program).cast(), SINK, SOURCE,
            LayoutInterface::for_program::<P>()) };
    }

    impl LayoutInterface {
        pub(crate) fn for_program<P: ProgramInterface + ?Sized>() -> Self {
            Self { owner: interface_header::<P>, buffer: interface_buffer::<P>, uniform: interface_uniform::<P> }
        }
    }

    unsafe extern "C" fn push_part(out: *mut c_void, part: Part) {
        unsafe { &mut *out.cast::<Vec<Part>>() }.push(part);
    }

    unsafe extern "C" fn pop_part(out: *mut c_void) -> Part {
        unsafe { &mut *out.cast::<Vec<Part>>() }.pop()
            .unwrap_or(Part { kind: PartKind::Done, value: ptr::null(), index: 0 })
    }

    unsafe extern "C" fn node(value: *const c_void) -> LayoutNode {
        let ty = unsafe { &*value.cast::<Ty>() };
        let flags = u32::from(ty.dataset.is_some())
            | (u32::from(ty.view.is_some()) << 1)
            | (u32::from(ty.array.is_some()) << 2)
            | (u32::from(ty.result) << 3)
            | (u32::from(ty.enumeration) << 4)
            | (u32::from(ty.cleanup.is_some()) << 5)
            | (u32::from(ty.function.is_some()) << 6)
            | (u32::from(ty.name == "void") << 7)
            | (u32::from(ty.has_variants()) << 8)
            | (u32::from(!ty.fields.is_empty()) << 9);
        LayoutNode {
            name: ty.name.as_str().into(),
            cleanup: ty.cleanup.as_deref().unwrap_or("").into(),
            array: ty.array.as_deref().map_or(ptr::null(), |element| ptr::from_ref(element).cast()),
            view: ty.view.as_deref().map_or(ptr::null(), |element| ptr::from_ref(element).cast()),
            values_data: ty.values.as_ptr(),
            flags, size: ty.size, align: ty.align,
            arguments_data: ty.arguments.as_ptr().cast(),
            argument_stride: std::mem::size_of::<Ty>(),
            arguments: ty.arguments.len(), values: ty.values.len(),
            components: LayoutComponents {
                data: ty.components.as_ptr().cast(),
                count: ty.components.len(),
                stride: std::mem::size_of::<(Scalar, u32)>(),
                scalar_offset: std::mem::offset_of!((Scalar, u32), 0),
                offset_offset: std::mem::offset_of!((Scalar, u32), 1),
            },
            fields: ty.fields.len(), variants: ty.variants.len(),
        }
    }

    unsafe extern "C" fn field(value: *const c_void, index: usize) -> LayoutField {
        let ty = unsafe { &*value.cast::<Ty>() };
        match ty.fields.get(index) {
            Some((name, offset, field)) => LayoutField {
                name: name.as_str().into(), offset: *offset, value: ptr::from_ref(field.as_ref()).cast(),
            },
            None => LayoutField { name: "".into(), offset: 0, value: ptr::null() },
        }
    }

    unsafe extern "C" fn variant(value: *const c_void, index: usize) -> LayoutVariant {
        let ty = unsafe { &*value.cast::<Ty>() };
        match ty.variants.get(index) {
            Some(variant) => LayoutVariant {
                name: variant.name.as_str().into(), discriminant: variant.discriminant,
                offset: ty.variant_payload_offset(), value: ptr::from_ref(variant.ty.as_ref()).cast(),
            },
            None => LayoutVariant { name: "".into(), discriminant: 0, offset: 0, value: ptr::null() },
        }
    }

    unsafe extern "C" fn dataset_name(out: *mut c_void, value: *const c_void) {
        let reference = unsafe { &*value.cast::<Ty>() }.dataset.as_deref().unwrap();
        let name = crate::ast::type_name(reference);
        unsafe { &*out.cast::<ArtifactSink>() }.quoted(&name);
    }

    unsafe extern "C" fn interface_header<P: ProgramInterface + ?Sized>(context: *const c_void) -> LayoutProgram {
        let program = unsafe { *context.cast::<&P>() };
        LayoutProgram {
            name: program.name().into(), target: program.target() as u32, uniform_bytes: program.uniform_bytes(),
            buffers: program.buffers().len(), uniforms: program.uniforms().len(),
        }
    }

    unsafe extern "C" fn interface_buffer<P: ProgramInterface + ?Sized>(context: *const c_void, index: usize) -> LayoutBuffer {
        let program = unsafe { *context.cast::<&P>() };
        let buffer = &program.buffers()[index];
        LayoutBuffer {
            name: buffer.name.as_str().into(), access: buffer.access as u32, stride: buffer.stride,
            count_present: u32::from(buffer.count.is_some()), count: buffer.count.unwrap_or(0),
            element: ptr::from_ref(&buffer.ty).cast(),
        }
    }

    unsafe extern "C" fn interface_uniform<P: ProgramInterface + ?Sized>(context: *const c_void, index: usize) -> LayoutUniform {
        let program = unsafe { *context.cast::<&P>() };
        let uniform = &program.uniforms()[index];
        LayoutUniform { name: uniform.name.as_str().into(), offset: uniform.offset, value: ptr::from_ref(&uniform.ty).cast() }
    }

    #[repr(u32)]
    #[allow(dead_code, reason = "The shared B layout supplies the ABI tags.")]
    enum SlotChildKind { Argument, Field, Variant, Element }

    #[repr(C)]
    struct SlotChild { value: *mut c_void, offset: u32 }

    #[repr(C)]
    struct SlotHost {
        shape: unsafe extern "C" fn(*const c_void) -> LayoutNode,
        child: unsafe extern "C" fn(*mut c_void, SlotChildKind, usize) -> SlotChild,
        prepare: unsafe extern "C" fn(*mut c_void, usize, usize),
        copy: unsafe extern "C" fn(*mut c_void, *const c_void, u32),
        payload_word: unsafe extern "C" fn(*mut c_void, u32),
    }

    unsafe extern "C" {
        #[link_name = "codec.layout::fill_value_slots"]
        fn b_fill_value_slots(value: *mut c_void, complete: u32, host: SlotHost);
    }

    pub(super) fn fill_value_slots(value: &mut Ty, complete: bool) {
        let host = SlotHost {
            shape: node,
            child: slot_child,
            prepare: prepare_slots,
            copy: copy_slots,
            payload_word: append_payload_word,
        };
        unsafe { b_fill_value_slots(ptr::from_mut(value).cast(), u32::from(complete), host) };
    }

    unsafe extern "C" fn slot_child(value: *mut c_void, kind: SlotChildKind, index: usize) -> SlotChild {
        let ty = unsafe { &mut *value.cast::<Ty>() };
        match kind {
            SlotChildKind::Argument => SlotChild { value: ptr::from_mut(&mut ty.arguments[index]).cast(), offset: 0 },
            SlotChildKind::Field => {
                let (_, offset, field) = &mut ty.fields[index];
                SlotChild { value: ptr::from_mut(field.as_mut()).cast(), offset: *offset }
            }
            SlotChildKind::Variant => SlotChild { value: ptr::from_mut(ty.variants[index].ty.as_mut()).cast(), offset: 0 },
            SlotChildKind::Element => SlotChild { value: ptr::from_mut(ty.array.as_deref_mut().unwrap()).cast(), offset: 0 },
        }
    }

    unsafe extern "C" fn prepare_slots(value: *mut c_void, keep: usize, additional: usize) {
        let slots = unsafe { &mut (*value.cast::<Ty>()).components };
        slots.truncate(keep);
        slots.reserve(additional);
    }

    unsafe extern "C" fn copy_slots(value: *mut c_void, child: *const c_void, base: u32) {
        let slots = unsafe { &mut (*value.cast::<Ty>()).components };
        let child_slots = unsafe { &(*child.cast::<Ty>()).components };
        slots.extend(child_slots.iter().map(|&(scalar, offset)| (scalar, base + offset)));
    }

    unsafe extern "C" fn append_payload_word(value: *mut c_void, offset: u32) {
        unsafe { &mut (*value.cast::<Ty>()).components }.push((super::Scalar::U32, offset));
    }

    #[repr(C)]
    struct LayoutMatchSource {
        shape: unsafe extern "C" fn(*const c_void) -> LayoutNode,
        field: unsafe extern "C" fn(*const c_void, usize) -> LayoutField,
        variant: unsafe extern "C" fn(*const c_void, usize) -> LayoutVariant,
        contracts_match: unsafe extern "C" fn(*const c_void, *const c_void) -> u32,
    }

    unsafe extern "C" {
        #[link_name = "codec.layout::same_layout"]
        fn b_same_layout(left: *const c_void, right: *const c_void, source: LayoutMatchSource) -> u32;
    }

    pub(super) fn same_layout(left: &Ty, right: &Ty) -> bool {
        let source = LayoutMatchSource {
            shape: node,
            field,
            variant,
            contracts_match,
        };
        unsafe { b_same_layout(ptr::from_ref(left).cast(), ptr::from_ref(right).cast(), source) != 0 }
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    pub(crate) struct DllLayoutHost {
        c: ArtifactSink,
        rust: ArtifactSink,
        shape: unsafe extern "C" fn(*const c_void) -> LayoutNode,
        field: unsafe extern "C" fn(*const c_void, usize) -> LayoutField,
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn invalid_dll_identifier(value: &str) -> Box<dyn std::error::Error> {
        format!("DLL 接口标识符需要 ASCII 字母、数字和下划线：{value}").into()
    }

    #[cfg(feature = "compiler")]
    impl DllLayoutHost {
        pub(crate) fn new(c: &mut ArtifactBuffer, rust: &mut ArtifactBuffer) -> Self {
            Self {
                c: c.sink(),
                rust: rust.sink(),
                shape: node,
                field,
            }
        }
    }

    unsafe extern "C" fn contracts_match(left: *const c_void, right: *const c_void) -> u32 {
        let a = unsafe { &*left.cast::<Ty>() };
        let b = unsafe { &*right.cast::<Ty>() };
        u32::from(a.dataset == b.dataset && a.cleanup == b.cleanup && a.function == b.function)
    }

    // These discriminants are produced by the B implementation of the static C ABI.
    #[allow(dead_code)]
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    pub(crate) enum Kind {
        Missing = 0,
        Numeric = 1,
        Address = 2,
        Handle = 3,
        RayHit = 4,
        Array = 5,
        Result = 6,
        Owned = 7,
        Task = 8,
        TaskStartError = 9,
        Void = 10,
        Never = 11,
        CFunction = 12,
    }

    #[repr(u32)]
    #[derive(Clone, Copy)]
    pub(crate) enum ScalarCode { F32 = 0, U32 = 1, I32 = 2, Bool = 3, U64 = 4, I64 = 5, F64 = 6, U8 = 7, I8 = 8, U16 = 9, I16 = 10 }


    impl From<Scalar> for ScalarCode {
        fn from(scalar: Scalar) -> Self {
            match scalar {
                Scalar::F32 => Self::F32, Scalar::U32 => Self::U32, Scalar::I32 => Self::I32,
                Scalar::Bool => Self::Bool, Scalar::U64 => Self::U64, Scalar::I64 => Self::I64,
                Scalar::F64 => Self::F64, Scalar::U8 => Self::U8, Scalar::I8 => Self::I8,
                Scalar::U16 => Self::U16, Scalar::I16 => Self::I16,
            }
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct Builtin {
        pub kind: Kind,
        scalar: ScalarCode,
        pub rows: u32,
        pub columns: u32,
    }
    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    #[allow(dead_code)] // Returned by the B value layout classifier.
    pub(crate) enum BuiltinLayout { None, Scalar, Vector, Matrix, Address, Handle, RayHit }

    unsafe extern "C" {
        #[link_name = "codec.builtin_type::recognize"]
        fn recognize(name: *const u8, length: u64) -> Builtin;
        #[link_name = "codec.builtin_type::value_layout"]
        fn value_layout(builtin: Builtin) -> BuiltinLayout;
    }
    impl Builtin {
        pub fn recognize(name: &str) -> Self { unsafe { recognize(name.as_ptr(), name.len() as u64) } }
        pub(crate) fn layout(self) -> BuiltinLayout { unsafe { value_layout(self) } }
        #[cfg(feature = "compiler")]
        pub fn is_present(self) -> bool {
            self.layout() != BuiltinLayout::None
        }
        #[cfg(feature = "compiler")]
        pub fn is_scalar(self) -> bool {
            matches!(self.layout(), BuiltinLayout::Scalar | BuiltinLayout::Address)
        }
        pub fn scalar(self) -> Scalar { self.scalar.into() }
        pub(super) fn construct(self) -> Option<Ty> {
            let mut output = Ty::unit();
            write_intrinsic(self.layout(), self.scalar, self.rows as usize, self.columns as usize, &mut output)
                .then_some(output)
        }
        #[cfg(feature = "compiler")]
        pub fn canonical(self, name: &str) -> Option<&str> {
            match self.layout() {
                BuiltinLayout::None => None,
                BuiltinLayout::Scalar => Some(self.scalar().name()),
                _ => Some(name),
            }
        }
    }

    impl From<ScalarCode> for Scalar {
        fn from(scalar: ScalarCode) -> Self {
            match scalar {
                ScalarCode::F32 => Scalar::F32,
                ScalarCode::U32 => Scalar::U32,
                ScalarCode::I32 => Scalar::I32,
                ScalarCode::Bool => Scalar::Bool,
                ScalarCode::U64 => Scalar::U64,
                ScalarCode::I64 => Scalar::I64,
                ScalarCode::F64 => Scalar::F64,
                ScalarCode::U8 => Scalar::U8,
                ScalarCode::I8 => Scalar::I8,
                ScalarCode::U16 => Scalar::U16,
                ScalarCode::I16 => Scalar::I16,
            }
        }
    }

    #[repr(C)]
    struct IntrinsicSink {
        begin: unsafe extern "C" fn(*mut c_void, Text, u32, u32),
        scalar: unsafe extern "C" fn(*mut c_void, ScalarCode, u32),
        field: unsafe extern "C" fn(*mut c_void, Text, u32) -> *mut c_void,
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::intrinsic_value"]
        fn intrinsic_value(
            layout: BuiltinLayout, scalar: ScalarCode, rows: usize, columns: usize,
            output: *mut c_void, sink: IntrinsicSink,
        ) -> u32;
    }

    unsafe extern "C" fn intrinsic_begin(output: *mut c_void, name: Text, size: u32, align: u32) {
        let output = unsafe { &mut *output.cast::<Ty>() };
        unsafe { name.as_str() }.clone_into(&mut output.name);
        output.size = size;
        output.align = align;
    }

    unsafe extern "C" fn intrinsic_scalar(output: *mut c_void, scalar: ScalarCode, offset: u32) {
        unsafe { &mut *output.cast::<Ty>() }.components.push((scalar.into(), offset));
    }

    unsafe extern "C" fn intrinsic_field(output: *mut c_void, name: Text, offset: u32) -> *mut c_void {
        let mut field = Box::new(Ty::unit());
        let slot = ptr::from_mut(field.as_mut());
        unsafe { &mut *output.cast::<Ty>() }.fields.push((unsafe { name.as_str() }.to_owned(), offset, field));
        slot.cast()
    }

    fn write_intrinsic(
        layout: BuiltinLayout, scalar: ScalarCode, rows: usize, columns: usize, output: &mut Ty,
    ) -> bool {
        let sink = IntrinsicSink {
            begin: intrinsic_begin,
            scalar: intrinsic_scalar,
            field: intrinsic_field,
        };
        let ok = unsafe { intrinsic_value(layout, scalar, rows, columns, ptr::from_mut(output).cast(), sink) != 0 };
        if ok { fill_value_slots(output, true); }
        ok
    }

    pub(super) fn intrinsic(layout: BuiltinLayout, scalar: Scalar, rows: usize, columns: usize) -> Ty {
        let mut output = Ty::unit();
        write_intrinsic(layout, scalar.into(), rows, columns, &mut output);
        output
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct AddressLayout {
        pub size: u32,
        pub align: u32,
        pub parts: std::sync::Arc<[(Scalar, u32)]>,
    }
    impl AddressLayout {
        pub fn of(ty: &Ty) -> Self { Self { size: ty.size, align: ty.align, parts: ty.components.clone().into() } }
    }

    crate::codec::contracts::projected_record!(AddressLayout,
        "codec.value_format::contract_write_address_layout", "codec.value_format::contract_read_address_layout", {
            size: u32,
            align: u32,
            parts: std::sync::Arc<[(Scalar, u32)]>,
        });
}
#[doc(hidden)]
pub use properties::{PathHost, path_host};

pub(crate) mod properties {
    //! Synchronously borrow the original Ty containers for B layout queries.
    use super::{Scalar, TaskBuffers, TaskInputAccess, TaskPacket, TaskPayloadElements, TaskPayloadError, Ty};
    use super::{TaskResultAccess, TaskResultAction, TaskResultPosition, TaskResultPositions};
    use std::{ffi::c_void, ptr};

    fn address(value: &Ty) -> *const c_void { ptr::from_ref(value).cast() }

    #[repr(C)]
    struct Text { bytes: *const u8, length: usize }
    #[repr(C)]
    struct PackedValueLayout {
        fields: *const c_void,
        count: usize,
        stride: usize,
        scalar_offset: usize,
        offset_offset: usize,
    }

    impl PackedValueLayout {
        fn new(fields: &[(Scalar, u32)]) -> Self {
            Self {
                fields: fields.as_ptr().cast(),
                count: fields.len(),
                stride: std::mem::size_of::<(Scalar, u32)>(),
                scalar_offset: std::mem::offset_of!((Scalar, u32), 0),
                offset_offset: std::mem::offset_of!((Scalar, u32), 1),
            }
        }
    }

    #[derive(Clone, Copy)]
    #[repr(u32)]
    pub(super) enum Query { Dataset=0, Resources=1, Arrays=3, Views=4, Borrows=5 }
    #[derive(Clone, Copy)]
    #[repr(u32)]
    #[allow(dead_code)] // B supplies the child kind.
    enum Child { Variant, Array, Field, View }
    #[repr(C)]
    struct Node {
        name: Text,
        task: u32, cleanup: u32, dataset: u32, view: u32, array: u32, address: u32,
        function: u32, enumeration: u32,
        variants: usize, fields: usize, count: u32, alignment: u32,
        size: u32, tag_bytes: u32, swizzle_width: u32,
        components: PackedValueLayout,
        arguments: super::dataflow::Span,
    }
    #[repr(C)]
    pub(crate) struct Host {
        inspect: unsafe extern "C" fn(*const c_void) -> Node,
        child: unsafe extern "C" fn(*const c_void, Child, usize) -> *const c_void,
    }

    #[cfg(feature = "compiler")]
    pub(crate) const DATASET_PATH_TYPES: Host = Host { inspect, child };

    pub(crate) type NumericHost = Host;
    pub(crate) const NUMERIC_HOST: NumericHost = Host { inspect, child };

    #[allow(dead_code)]
    #[repr(u32)]
    pub(super) enum IndexedKind { None, Array, Vector }

    #[repr(C)]
    pub(super) struct IndexedType {
        pub(super) element: *const c_void,
        pub(super) count: u32,
        pub(super) kind: IndexedKind,
    }
    #[repr(C)]
    struct Part { value: *const c_void, offset: u32 }
    #[cfg(feature = "compiler")]
    #[repr(u32)]
    pub(super) enum FieldSelection { Borrow, Address }

    #[repr(C)]
    pub(crate) struct FieldHost {
        types: Host,
        part: unsafe extern "C" fn(*const c_void, usize) -> Part,
    }

    #[cfg(feature = "compiler")]
    pub(crate) const FIELD_HOST: FieldHost = FieldHost { types: Host { inspect, child }, part };

    #[cfg(feature = "compiler")]
    #[repr(C)]
    pub(crate) struct TaskSlots { data: *mut c_void, capacity: usize }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TaskComponentHost {
        fields: FieldHost,
        word: unsafe extern "C" fn(*const Ty, usize) -> u32,
        grow: unsafe extern "C" fn(*mut c_void, usize) -> TaskSlots,
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.task_parameters::task_components"]
        fn b_task_components(value: *const Ty, output: *mut c_void, host: TaskComponentHost) -> usize;
    }

    #[cfg(feature = "compiler")]
    pub(crate) unsafe extern "C" fn task_component_word(value: *const Ty, index: usize) -> u32 {
        let ty = unsafe { &*value };
        ty.components[index].1
    }

    #[cfg(feature = "compiler")]
    pub(crate) unsafe extern "C" fn grow_task_slots<T>(output: *mut c_void, initialized: usize) -> TaskSlots {
        let values = unsafe { &mut *output.cast::<Vec<T>>() };
        // Blink has initialized this prefix before requesting more capacity.
        unsafe { values.set_len(initialized) };
        values.reserve(1);
        TaskSlots { data: values.as_mut_ptr().cast(), capacity: values.capacity() }
    }

    #[cfg(feature = "compiler")]
    pub(super) fn task_components(value: &Ty) -> Vec<usize> {
        let mut components = Vec::new();
        let host = TaskComponentHost { fields: FIELD_HOST, word: task_component_word, grow: grow_task_slots::<usize> };
        let count = unsafe { b_task_components(value, ptr::from_mut(&mut components).cast(), host) };
        unsafe { components.set_len(count) };
        components
    }

    #[cfg(feature = "compiler")]
    type DatasetPathEmit = unsafe extern "C" fn(*mut c_void, *const usize, usize);
    #[repr(C)]
    struct PathEntry { name: Text, part: Part, discriminant: u32 }
    #[repr(C)]
    pub struct PathHost {
        fields: FieldHost,
        entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry,
    }
    #[derive(Clone, Copy)]
    #[repr(u32)]
    #[cfg(feature = "compiler")]
    pub(crate) enum StorageMode { Borrow, CleanupBorrow, CleanupRequirement }
    #[repr(u32)]
    #[cfg(feature = "compiler")]
    pub(crate) enum StorageNeed { Absent, Present, Contract, Field, Variant, Array, Dataset }
    #[repr(C)]
    #[cfg(feature = "compiler")]
    struct StorageCursor {
        next: usize,
        mode: StorageMode,
    }
    #[repr(C)]
    #[cfg(feature = "compiler")]
    pub(crate) struct StorageStep {
        pub(crate) index: usize,
        pub(crate) need: StorageNeed,
    }

    #[cfg(feature = "compiler")]
    pub(crate) struct StorageWalk<'a> {
        cursor: StorageCursor,
        node: Node,
        empty_dataset: u32,
        name: &'a str,
    }

    #[cfg(feature = "compiler")]
    impl<'a> StorageWalk<'a> {
        pub(crate) fn new(ty: &'a Ty, mode: StorageMode) -> Self {
            Self {
                cursor: StorageCursor { next: 0, mode },
                node: unsafe { inspect(address(ty)) },
                empty_dataset: u32::from(ty.values.first() == Some(&0)),
                name: &ty.name,
            }
        }

        pub(crate) fn mode(&self) -> StorageMode {
            self.cursor.mode
        }

        pub(crate) fn step(&mut self, found: bool, visited: &mut crate::frontend::ActiveTypes) -> StorageStep {
            unsafe { b_storage_step(&mut self.cursor, &self.node, self.empty_dataset, u32::from(found),
                visited, crate::names::Bytes::new(self.name)) }
        }
    }

    #[repr(u32)]
    #[cfg(feature = "compiler")]
    pub(crate) enum ReferenceNeed {
        Done, Signature, Parameter, Result, Argument, Field, Variant, Array, View, Dataset,
    }
    #[repr(C)]
    #[derive(Default)]
    #[cfg(feature = "compiler")]
    struct ReferenceCursor {
        next: usize,
        phase: u32,
    }
    #[repr(C)]
    #[cfg(feature = "compiler")]
    struct ReferenceShape {
        arguments: usize,
        fields: usize,
        variants: usize,
        parameters: usize,
        signature: u32,
        result: u32,
        array: u32,
        view: u32,
        dataset: u32,
    }
    #[repr(C)]
    #[cfg(feature = "compiler")]
    pub(crate) struct ReferenceStep {
        pub(crate) index: usize,
        pub(crate) need: ReferenceNeed,
    }

    #[cfg(feature = "compiler")]
    pub(crate) struct ReferenceWalk<'a> {
        cursor: ReferenceCursor,
        shape: ReferenceShape,
        name: &'a str,
    }

    #[cfg(feature = "compiler")]
    impl<'a> ReferenceWalk<'a> {
        pub(crate) fn new(ty: &'a Ty) -> Self {
            Self {
                cursor: ReferenceCursor::default(),
                name: &ty.name,
                shape: ReferenceShape {
                    arguments: ty.arguments.len(),
                    fields: ty.fields.len(),
                    variants: ty.variants.len(),
                    parameters: 0,
                    signature: u32::from(ty.function.is_some()),
                    result: 0,
                    array: u32::from(ty.array.is_some()),
                    view: u32::from(ty.view.is_some()),
                    dataset: u32::from(ty.dataset.is_some()),
                },
            }
        }

        pub(crate) fn signature(&mut self, parameters: usize, result: bool) {
            self.shape.parameters = parameters;
            self.shape.result = u32::from(result);
        }

        pub(crate) fn step(&mut self, visited: &mut crate::frontend::ActiveTypes) -> ReferenceStep {
            unsafe { b_reference_step(&mut self.cursor, &self.shape, visited, crate::names::Bytes::new(self.name)) }
        }
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::numeric"]
        fn b_numeric(value:*const c_void,host:NumericHost)->u32;
        #[link_name = "codec.type_layout::indexed_type"]
        fn b_indexed_type(value: *const c_void, host: NumericHost) -> IndexedType;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::reference_step"]
        fn b_reference_step(cursor: &mut ReferenceCursor, shape: &ReferenceShape,
            visited: &mut crate::frontend::ActiveTypes, name: crate::names::Bytes) -> ReferenceStep;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::storage_step"]
        fn b_storage_step(cursor: &mut StorageCursor, node: &Node, empty_dataset: u32, found: u32,
            visited: &mut crate::frontend::ActiveTypes, name: crate::names::Bytes) -> StorageStep;
        #[link_name = "codec.type_layout::contains"]
        fn b_contains(value: *const c_void, query: Query, host: Host) -> u32;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::zero_valid"]
        fn b_zero_valid(value: *const c_void, host: Host,
            entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry) -> u32;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::visit_fields"]
        fn b_visit_fields(value: *const c_void, host: FieldHost, selection: FieldSelection, context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, u32, *const c_void));
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::select_snapshot_columns"]
        fn b_select_snapshot_columns(columns: *mut SnapshotColumn, count: usize, words: PackedValueLayout,
            ranges: MetadataRanges, write: u32);
        #[link_name = "codec.type_layout::task_output_owners"]
        fn b_task_output_owners(value: *const c_void, base: u32, host: FieldHost, context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, u32, *const c_void));
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::dataset_count"]
        fn source_dataset_count(value: *const c_void, host: Host) -> usize;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::dataset_path"]
        fn source_dataset_path(value: *const c_void, ordinal: usize, host: Host, context: *mut c_void, emit: DatasetPathEmit);
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.type_layout::dataset_paths"]
        fn source_dataset_paths(value: *const c_void, host: Host, context: *mut c_void, emit: DatasetPathEmit);
        #[link_name = "codec.type_layout::field"]
        fn b_field(value: *const c_void, path: Text, words: *const u32, word_count: usize,
            active: u32, host: PathHost) -> Part;
        #[link_name = "codec.type_layout::field_layout_at"]
        fn b_field_layout_at(value: *const c_void, offset: u32, expected: *const c_void, host: PathHost,
            equal: unsafe extern "C" fn(*const c_void, *const c_void) -> u32) -> *const c_void;
        #[link_name = "codec.type_layout::linear_positions"]
        fn linear_positions(base: u32, stride: u32, count: u64, context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, u64, u32));
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn dataset_count(value: &Ty) -> usize {
        unsafe { source_dataset_count(address(value), DATASET_PATH_TYPES) }
    }

    #[cfg(feature = "compiler")]
    pub(crate) unsafe fn dataset_indices<'a>(indices: *const usize, count: usize) -> &'a [usize] {
        if count == 0 { return &[]; }
        unsafe { std::slice::from_raw_parts(indices, count) }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn dataset_path(value: &Ty, ordinal: usize) -> Option<Vec<usize>> {
        unsafe extern "C" fn emit(context: *mut c_void, indices: *const usize, count: usize) {
            *unsafe { &mut *context.cast::<Option<Vec<usize>>>() } = Some(unsafe { dataset_indices(indices, count) }.to_vec());
        }
        let mut path = None;
        unsafe {
            source_dataset_path(address(value), ordinal, DATASET_PATH_TYPES, ptr::from_mut(&mut path).cast(), emit);
        }
        path
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn dataset_paths(value: &Ty) -> Vec<Vec<usize>> {
        unsafe extern "C" fn emit(context: *mut c_void, indices: *const usize, count: usize) {
            unsafe { &mut *context.cast::<Vec<Vec<usize>>>() }.push(unsafe { dataset_indices(indices, count) }.to_vec());
        }
        let mut rows = Vec::new();
        unsafe {
            source_dataset_paths(address(value), DATASET_PATH_TYPES, ptr::from_mut(&mut rows).cast(), emit);
        }
        rows
    }

    pub(super) fn contains(value: &Ty, query: Query) -> bool {
        unsafe { b_contains(address(value), query, Host { inspect, child }) != 0 }
    }
    pub(super) fn numeric(value:&Ty)->bool {
        unsafe { b_numeric(address(value), NUMERIC_HOST) != 0 }
    }
    pub(super) fn indexed_type(value: &Ty) -> IndexedType {
        unsafe { b_indexed_type(address(value), NUMERIC_HOST) }
    }
    unsafe extern "C" fn inspect(value: *const c_void) -> Node {
        let ty = unsafe { &*value.cast::<Ty>() };
        Node {
            name: Text { bytes: ty.name.as_ptr(), length: ty.name.len() },
            task: u32::from(ty.task_result().is_some()),
            cleanup: u32::from(ty.cleanup.is_some()),
            dataset: u32::from(ty.dataset.is_some()),
            view: u32::from(ty.view.is_some()),
            array: u32::from(ty.array.is_some()),
            address: u32::from(ty.is_address()),
            function: u32::from(ty.function.is_some()),
            enumeration: u32::from(ty.enumeration),
            variants: ty.variants.len(), fields: ty.fields.len(),
            count: if ty.array.is_some() { ty.values[0] } else { 0 }, alignment: ty.align,
            size: ty.size,
            tag_bytes: ty.variants.first().and(ty.components.first()).map_or(0, |(s, _)| s.size()),
            swizzle_width: if ty.is_handle() { 0 } else { ty.components.len() as u32 },
            components: PackedValueLayout::new(&ty.components),
            arguments: super::dataflow::Span::slice(&ty.arguments),
        }
    }
    unsafe extern "C" fn child(value: *const c_void, kind: Child, index: usize) -> *const c_void {
        let ty = unsafe { &*value.cast::<Ty>() };
        address(match kind {
            Child::Variant => ty.variants[index].ty.as_ref(),
            Child::Array => ty.array.as_deref().unwrap(),
            Child::Field => ty.fields[index].2.as_ref(),
            Child::View => ty.view.as_deref().unwrap(),
        })
    }

    #[cfg(feature = "compiler")]
    pub(super) fn borrows(value: &Ty) -> Vec<(u32, &Ty)> {
        let mut output = Vec::new();
        visit_fields(value, FieldSelection::Borrow, |offset, value| output.push((offset, value)));
        output
    }

    #[cfg(feature = "compiler")]
    pub(super) fn visit_fields<'a, F: FnMut(u32, &'a Ty)>(value: &'a Ty, selection: FieldSelection, mut visit: F) {
        unsafe extern "C" fn dispatch<'a, F: FnMut(u32, &'a Ty)>(
            context: *mut c_void, offset: u32, value: *const c_void,
        ) {
            // B visits only the original value and layout children during this call.
            unsafe { (&mut *context.cast::<F>())(offset, &*value.cast::<Ty>()) };
        }
        unsafe {
            b_visit_fields(address(value), FieldHost { types: Host { inspect, child }, part }, selection,
                ptr::from_mut(&mut visit).cast(), dispatch::<F>);
        }
    }

    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, PartialEq, Eq)]
    #[repr(u8)]
    pub(crate) enum SnapshotColumn { Skip, Scalar, Address }

    #[cfg(feature = "compiler")]
    impl SnapshotColumn {
        pub(crate) fn captured(self) -> bool { self != Self::Skip }
        pub(crate) fn address(self) -> bool { self == Self::Address }
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct MetadataRanges {
        data: *const c_void,
        count: usize,
        stride: usize,
        start_offset: usize,
        end_offset: usize,
    }

    #[cfg(feature = "compiler")]
    impl Ty {
        pub(crate) fn snapshot_columns(
            &self, count: usize, write: bool, ranges: &[std::ops::Range<u32>],
        ) -> Vec<SnapshotColumn> {
            struct Marks<'a> { ty: &'a Ty, columns: &'a mut [SnapshotColumn] }

            unsafe extern "C" fn mark(context: *mut c_void, word: u32, _: *const c_void) {
                let source = unsafe { &mut *context.cast::<Marks<'_>>() };
                let component = source.ty.components.iter().position(|(_, offset)| *offset == word).unwrap();
                if let Some(mark) = source.columns.get_mut(component) {
                    *mark = SnapshotColumn::Address;
                }
            }

            let mut columns = vec![SnapshotColumn::Skip; count];
            let metadata = MetadataRanges {
                data: ranges.as_ptr().cast(),
                count: ranges.len(),
                stride: std::mem::size_of::<std::ops::Range<u32>>(),
                start_offset: std::mem::offset_of!(std::ops::Range<u32>, start),
                end_offset: std::mem::offset_of!(std::ops::Range<u32>, end),
            };
            unsafe {
                let mut marks = Marks { ty: self, columns: &mut columns };
                b_visit_fields(address(self), FieldHost { types: Host { inspect, child }, part },
                    FieldSelection::Address, ptr::from_mut(&mut marks).cast(), mark);
                b_select_snapshot_columns(columns.as_mut_ptr(), count,
                    PackedValueLayout::new(&self.components), metadata, u32::from(write));
            }
            columns
        }
    }

    pub(super) fn task_output_owners(value: &Ty) -> Vec<(u32, &Ty)> {
        let mut output: Vec<(u32, &Ty)> = Vec::new();
        unsafe {
            b_task_output_owners(address(value), 0, FieldHost { types: Host { inspect, child }, part },
                ptr::from_mut(&mut output).cast(), emit);
        }
        output
    }

    unsafe extern "C" fn part(value: *const c_void, index: usize) -> Part {
        let (offset, value) = unsafe { &*value.cast::<Ty>() }.aggregate_part(index);
        Part { value: address(value), offset }
    }
    // B emits only the original value or its owned layout children. The result
    // remains borrowed from the input Ty; no reference escapes that ownership.
    unsafe extern "C" fn emit(context: *mut c_void, offset: u32, value: *const c_void) {
        let output = unsafe { &mut *context.cast::<Vec<(u32, &Ty)>>() };
        output.push((offset, unsafe { &*value.cast::<Ty>() }));
    }

    #[cfg(feature = "compiler")]
    pub(super) fn zero_valid(value: &Ty) -> bool {
        unsafe { b_zero_valid(address(value), Host { inspect, child }, entry) != 0 }
    }

    pub(super) fn field<'a>(value: &'a Ty, path: &str, words: Option<&[u32]>) -> Option<(u32, &'a Ty)> {
        let (words, word_count, active) = match words {
            Some(words) => (words.as_ptr(), words.len(), 1),
            None => (ptr::null(), 0, 0),
        };
        let found = unsafe {
            b_field(address(value), Text { bytes: path.as_ptr(), length: path.len() }, words, word_count,
                active, path_host())
        };
        if found.value.is_null() { None } else { Some((found.offset, unsafe { &*found.value.cast::<Ty>() })) }
    }
    unsafe extern "C" fn entry(value: *const c_void, kind: Child, index: usize) -> PathEntry {
        let ty = unsafe { &*value.cast::<Ty>() };
        let (name, offset, value, discriminant) = if matches!(kind, Child::Variant) {
            let variant = &ty.variants[index];
            (&variant.name, ty.variant_payload_offset(), variant.ty.as_ref(), variant.discriminant)
        } else {
            let (name, offset, field) = &ty.fields[index];
            (name, *offset, field.as_ref(), 0)
        };
        PathEntry { name: Text { bytes: name.as_ptr(), length: name.len() },
            part: Part { value: address(value), offset }, discriminant }
    }

    pub fn path_host() -> PathHost {
        PathHost { fields: FieldHost { types: Host { inspect, child }, part }, entry }
    }

    #[repr(C)]
    struct TaskPayloadStorage {
        element: *const c_void,
        data: *const u8,
        stride: u32,
        count: u32,
        owned: u32,
    }

    #[repr(C)]
    struct TaskPayloadHost {
        paths: PathHost,
        context: *mut c_void,
        consumed: unsafe extern "C" fn(*const c_void, *const u8, u32) -> u32,
        dataset: unsafe extern "C" fn(*mut c_void, usize) -> TaskPayloadStorage,
        borrowed_field: Text,
        selection: *mut c_void,
        shared: u32,
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::select_task_payload"]
        fn b_select_task_payload(value: *const c_void, data: *const u8, host: TaskPayloadHost) -> u32;
    }

    struct TaskPayloadInput<Consumed, Dataset> {
        consumed: Consumed,
        dataset: Dataset,
    }

    unsafe extern "C" fn task_payload_consumed<Consumed, Dataset>(
        ctx: *const c_void, value: *const u8, size: u32,
    ) -> u32
    where
        Consumed: Fn(*const u8, u32) -> bool,
    {
        let host = unsafe { &*ctx.cast::<TaskPayloadInput<Consumed, Dataset>>() };
        u32::from((host.consumed)(value, size))
    }

    unsafe extern "C" fn task_payload_dataset<'a, Consumed, Dataset>(
        ctx: *mut c_void, slot: usize,
    ) -> TaskPayloadStorage
    where
        Dataset: FnMut(usize) -> Option<TaskPayloadElements<'a>>,
    {
        let host = unsafe { &mut *ctx.cast::<TaskPayloadInput<Consumed, Dataset>>() };
        if let Some(storage) = (host.dataset)(slot) {
            return TaskPayloadStorage {
                element: address(storage.layout), data: storage.data, stride: storage.stride,
                count: storage.count, owned: u32::from(storage.owned),
            };
        }
        TaskPayloadStorage { element: ptr::null(), data: ptr::null(), stride: 0, count: 0, owned: 0 }
    }

    pub(super) unsafe fn select_task_payload<'a, Consumed, Dataset>(
        value: &Ty, data: *const u8, selection: *mut c_void, shared: bool,
        consumed: Consumed, dataset: Dataset,
    ) -> Result<(), TaskPayloadError>
    where
        Consumed: Fn(*const u8, u32) -> bool,
        Dataset: FnMut(usize) -> Option<TaskPayloadElements<'a>>,
    {
        let mut input = TaskPayloadInput { consumed, dataset };
        let host = TaskPayloadHost { paths: path_host(),
            context: ptr::from_mut(&mut input).cast(), consumed: task_payload_consumed::<Consumed, Dataset>,
            dataset: task_payload_dataset::<Consumed, Dataset>,
            borrowed_field: task_bytes(Ty::TASK_READ_FIELD_PREFIX.as_bytes()), selection, shared: u32::from(shared) };
        match unsafe { b_select_task_payload(address(value),data,host) } {
            0 => Ok(()),
            2 => Err(TaskPayloadError::OwnedStorage),
            3 => Err(TaskPayloadError::CpuStorage),
            4 => Err(TaskPayloadError::CrossBorrow),
            _ => panic!("active task payload must use a declared variant tag"),
        }
    }

    #[repr(C)]
    struct TaskResultInput {
        layout: *const c_void,
        types: super::dataflow::Span,
        input: Text,
        flags: Text,
        position_prefix: Text,
        dataset_prefix: Text,
        flag_stride: usize,
    }

    #[repr(C)]
    struct TaskResultSink {
        context: *mut c_void,
        visit: unsafe extern "C" fn(*mut c_void, TaskResultPosition, TaskResultAction) -> u32,
    }

    #[repr(C)]
    struct TaskResultStorage {
        check: unsafe extern "C" fn(*mut c_void, usize) -> u32,
        writable_base: unsafe extern "C" fn(*mut c_void, usize) -> *mut u8,
    }

    #[repr(u32)]
    #[allow(dead_code)] // B supplies the action.
    enum TaskInputAction { Owned, Shared, Consumed }

    #[repr(C)]
    struct TaskInputValues {
        context: *mut c_void,
        visit: unsafe extern "C" fn(*mut c_void, TaskResultPosition, TaskInputAction) -> u32,
    }

    #[repr(C)]
    struct TaskInputStorage {
        lend: unsafe extern "C" fn(*mut c_void, usize, u32) -> u32,
        row_base: unsafe extern "C" fn(*mut c_void, usize, u32) -> *const u8,
        install: unsafe extern "C" fn(*mut c_void) -> u32,
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::bind_task_inputs"]
        fn b_bind_task_inputs(input: TaskResultInput, read_prefix: Text, host: PathHost,
            values: TaskInputValues, storage: TaskInputStorage) -> u32;
        #[link_name = "codec.type_layout::retire_task_inputs"]
        fn b_retire_task_inputs(input: TaskResultInput, host: PathHost, values: TaskInputValues) -> u32;
        #[link_name = "codec.type_layout::consume_task_result_positions"]
        fn b_consume_task_result_positions(positions: &TaskResultPositions, values: TaskInputValues);
        #[link_name = "codec.type_layout::capture_task_results"]
        fn b_capture_task_results(input: TaskResultInput, result: *const c_void, success: u32,
            nested: *const TaskResultPosition, nested_count: usize,
            host: PathHost, sink: TaskResultSink, storage: TaskResultStorage) -> u32;
        #[link_name = "codec.type_layout::record_task_results"]
        fn b_record_task_results(input: TaskResultInput, host: PathHost, positions: &mut TaskResultPositions) -> u32;
        #[link_name = "codec.type_layout::merge_task_result_positions"]
        fn b_merge_task_result_positions(parent: &mut TaskResultPositions, nested: &mut TaskResultPositions);
        #[link_name = "codec.type_layout::release_task_result_positions"]
        fn b_release_task_result_positions(positions: &mut TaskResultPositions);
        #[link_name = "codec.type_layout::matches_task_completion"]
        fn b_matches_task_completion(layout: *const c_void, output: *const u8, completion: *const u8,
            host: PathHost) -> u32;
    }

    fn task_bytes(bytes: &[u8]) -> Text { Text { bytes: bytes.as_ptr(), length: bytes.len() } }

    fn task_packet_input(types: &[Ty], input_type: usize, input: Text, flags: Text) -> TaskResultInput {
        TaskResultInput {
            layout: address(&types[input_type]), types: super::dataflow::Span::slice(types), input, flags,
            position_prefix: task_bytes(Ty::TASK_OWNED_REFERENCE_PREFIX.as_bytes()),
            dataset_prefix: task_bytes(Ty::TASK_BORROWED_DATASET_PREFIX.as_bytes()),
            flag_stride: Scalar::Bool.size() as usize,
        }
    }

    struct TaskBinding<'a,A: TaskInputAccess> {
        access: &'a mut A,
        error: Option<A::Error>,
    }

    impl<A: TaskInputAccess> TaskBinding<'_,A> {
        unsafe extern "C" fn visit(
            context: *mut c_void, position: TaskResultPosition, action: TaskInputAction,
        ) -> u32 {
            let binding = unsafe { &mut *context.cast::<Self>() };
            binding.error = binding.access.gather(position, matches!(action, TaskInputAction::Shared)).err();
            u32::from(binding.error.is_none())
        }

        unsafe extern "C" fn lend(context: *mut c_void, slot: usize, writable: u32) -> u32 {
            let binding = unsafe { &mut *context.cast::<Self>() };
            binding.error = binding.access.lend(slot,writable != 0).err();
            u32::from(binding.error.is_none())
        }

        unsafe extern "C" fn row_base(context: *mut c_void, slot: usize, writable: u32) -> *const u8 {
            let binding = unsafe { &mut *context.cast::<Self>() };
            binding.access.row_base(slot,writable != 0)
        }

        unsafe extern "C" fn install(context: *mut c_void) -> u32 {
            let binding = unsafe { &mut *context.cast::<Self>() };
            binding.error = binding.access.install().err();
            u32::from(binding.error.is_none())
        }
    }

    pub(super) unsafe fn bind_task_inputs<A: TaskInputAccess>(
        types: &[Ty], input_type: usize, input: &mut [u8], access: &mut A,
    ) -> Result<(), A::Error> {
        let input = task_packet_input(types,input_type,
            Text { bytes: input.as_mut_ptr(), length: input.len() },task_bytes(&[]));
        let mut binding = TaskBinding { access, error: None };
        let values = TaskInputValues { context: ptr::from_mut(&mut binding).cast(), visit: TaskBinding::<A>::visit };
        let storage = TaskInputStorage { lend: TaskBinding::<A>::lend, row_base: TaskBinding::<A>::row_base,
            install: TaskBinding::<A>::install };
        let status = unsafe {
            b_bind_task_inputs(input,task_bytes(Ty::TASK_READ_FIELD_PREFIX.as_bytes()),path_host(),values,storage)
        };
        match status {
            1 => Ok(()),
            0 => Err(binding.error.expect("task binding stopped at the original storage error")),
            _ => panic!("task input descriptors must match the generated packet"),
        }
    }

    unsafe extern "C" fn consume_task_position<F: FnMut(&Ty,*mut u8)>(
        context: *mut c_void, position: TaskResultPosition, _: TaskInputAction,
    ) -> u32 {
        let consumed = unsafe { &mut *context.cast::<F>() };
        let (ty,address) = unsafe { position.parts() };
        consumed(ty,address);
        1
    }

    pub(super) unsafe fn retire_task_inputs<F: FnMut(&Ty,*mut u8)>(packet: TaskPacket<'_>, mut consumed: F) {
        let input = task_packet_input(packet.types,packet.input_type,task_bytes(packet.input),task_bytes(&[]));
        let values = TaskInputValues { context: ptr::from_mut(&mut consumed).cast(), visit: consume_task_position::<F> };
        assert_eq!(unsafe { b_retire_task_inputs(input,path_host(),values) },1,
            "retired task descriptors must match the generated packet");
    }

    pub(super) unsafe fn consume_task_result_positions<F: FnMut(&Ty,*mut u8)>(
        positions: &TaskResultPositions, mut consumed: F,
    ) {
        let values = TaskInputValues { context: ptr::from_mut(&mut consumed).cast(), visit: consume_task_position::<F> };
        unsafe { b_consume_task_result_positions(positions,values); }
    }

    struct TaskCapture<'a, A: TaskResultAccess> {
        access: &'a mut A,
        error: Option<A::Error>,
    }

    impl<A: TaskResultAccess> TaskCapture<'_, A> {
        unsafe extern "C" fn visit(
            context: *mut c_void, position: TaskResultPosition, action: TaskResultAction,
        ) -> u32 {
            let capture = unsafe { &mut *context.cast::<Self>() };
            capture.error = capture.access.visit(position, action).err();
            u32::from(capture.error.is_none())
        }

        unsafe extern "C" fn check(context: *mut c_void, slot: usize) -> u32 {
            let capture = unsafe { &mut *context.cast::<Self>() };
            capture.error = capture.access.check_cpu(slot).err();
            u32::from(capture.error.is_none())
        }

        unsafe extern "C" fn writable_base(context: *mut c_void, slot: usize) -> *mut u8 {
            let capture = unsafe { &mut *context.cast::<Self>() };
            capture.access.writable_base(slot)
        }
    }

    pub(super) unsafe fn capture_task_results<A: TaskResultAccess>(
        packet: TaskPacket<'_>, output: &mut [u8], success: bool,
        nested: Option<&TaskResultPositions>, access: &mut A,
    ) -> Result<(), A::Error> {
        let mut capture = TaskCapture { access, error: None };
        let input = task_packet_input(packet.types,packet.input_type,task_bytes(packet.input),
            Text { bytes: output.as_mut_ptr(), length: output.len() });
        let sink = TaskResultSink { context: ptr::from_mut(&mut capture).cast(), visit: TaskCapture::<A>::visit };
        let storage = TaskResultStorage { check: TaskCapture::<A>::check, writable_base: TaskCapture::<A>::writable_base };
        let result = address(&packet.types[packet.input_type + 1]);
        let (positions,count) = nested.map_or((ptr::null(),0), |nested| (nested.rows.cast_const(),nested.count));
        let status = unsafe {
            b_capture_task_results(input, result, u32::from(success), positions, count,
                path_host(), sink, storage)
        };
        match status {
            1 => Ok(()),
            0 => Err(capture.error.expect("task result capture stopped at the original storage error")),
            _ => panic!("task result descriptors must match the generated output"),
        }
    }

    pub(super) unsafe fn record_task_results(
        packet: TaskPacket<'_>, output: &[u8], positions: &mut TaskResultPositions,
    ) {
        let input = task_packet_input(packet.types,packet.input_type,task_bytes(packet.input),task_bytes(output));
        let status = unsafe { b_record_task_results(input,path_host(),positions) };
        assert_eq!(status, 1, "task result descriptors must match the generated output");
    }

    pub(super) unsafe fn merge_task_result_positions(parent: &mut TaskResultPositions, nested: &mut TaskResultPositions) {
        unsafe { b_merge_task_result_positions(parent,nested); }
    }

    pub(super) unsafe fn release_task_result_positions(positions: &mut TaskResultPositions) {
        unsafe { b_release_task_result_positions(positions); }
    }

    pub(super) fn matches_task_completion(value: &Ty, output: *const u8, completion: *const u8) -> bool {
        unsafe { b_matches_task_completion(address(value), output, completion, path_host()) != 0 }
    }

    #[repr(C)]
    struct TaskCompletionWords { state: u32, extent: u32, payload: u32, success: u32, failed: u32 }
    const TASK_COMPLETION_WORDS: TaskCompletionWords = TaskCompletionWords {
        state: Ty::TASK_COMPLETION_STATUS, extent: Ty::TASK_COMPLETION_EXTENT,
        payload: Ty::TASK_COMPLETION_PAYLOAD, success: Ty::TASK_COMPLETION_SUCCESS,
        failed: Ty::TASK_COMPLETION_FAILED,
    };

    unsafe extern "C" {
        #[link_name = "codec.type_layout::create_task_buffers"]
        fn b_create_task_buffers(input: *const c_void, output: *const c_void, source: *const u8,
            fields: PackedValueLayout, words: TaskCompletionWords, host: PathHost) -> TaskBuffers;
        #[link_name = "codec.type_layout::release_task_buffers"]
        fn b_release_task_buffers(allocation: *mut u8);
        #[link_name = "codec.type_layout::clear_task_storage"]
        fn b_clear_task_storage(output: *mut u8, bytes: usize);
        #[link_name = "codec.type_layout::publish_task_start"]
        fn b_publish_task_start(layout: *const c_void, output: *mut u8, success: u32, value: u64, host: PathHost);
        #[link_name = "codec.type_layout::publish_task_completion"]
        fn b_publish_task_completion(output: *mut u8, result: *const u8, count: usize,
            error: *const c_void, words: TaskCompletionWords);
        #[link_name = "codec.type_layout::copy_record_fields"]
        fn b_copy_record_fields(source: *const u8, target: *mut u8, records: usize,
            source_stride: usize, target_stride: usize, layout: PackedValueLayout);
        #[link_name = "codec.type_layout::encode_packed_uniform"]
        fn b_encode_packed_uniform(source: *const c_void, layout: PackedValueLayout, target: *mut crate::resource::Value);
    }

    pub(super) unsafe fn create_task_buffers(input: &Ty, output: &Ty, source: *const u8) -> TaskBuffers {
        let fields = PackedValueLayout::new(&input.components);
        unsafe { b_create_task_buffers(address(input),address(output),source,fields,TASK_COMPLETION_WORDS,path_host()) }
    }

    pub(super) unsafe fn release_task_buffers(allocation: *mut u8) {
        unsafe { b_release_task_buffers(allocation); }
    }

    pub(super) unsafe fn clear_task_storage(output: *mut u8, bytes: usize) {
        unsafe { b_clear_task_storage(output,bytes); }
    }

    pub(super) unsafe fn copy_initialized_fields(
        layout: &Ty, records: usize, source_stride: usize, target_stride: usize, source: *const u8, target: *mut u8,
    ) {
        let fields = PackedValueLayout::new(&layout.components);
        unsafe { b_copy_record_fields(source,target,records,source_stride,target_stride,fields); }
    }

    pub(super) unsafe fn decode_packed_uniform(layout: &Ty, source: *const c_void, target: *mut crate::resource::Value) {
        let fields = PackedValueLayout::new(&layout.components);
        unsafe { b_encode_packed_uniform(source,fields,target); }
    }

    pub(super) unsafe fn publish_task_start(value: &Ty, output: *mut u8, success: bool, payload: u64) {
        unsafe { b_publish_task_start(address(value), output, u32::from(success), payload, path_host()) }
    }

    pub(super) unsafe fn publish_task_completion(output: *mut u8, result: &[u8], error: *const c_void) {
        unsafe { b_publish_task_completion(output, result.as_ptr(), result.len(), error, TASK_COMPLETION_WORDS) }
    }

    pub(super) unsafe extern "C" fn layout_equal(left: *const c_void, right: *const c_void) -> u32 {
        u32::from(unsafe { *left.cast::<Ty>() == *right.cast::<Ty>() })
    }

    pub(super) fn field_layout_at<'a>(value: &'a Ty, offset: u32, expected: &Ty) -> Option<&'a Ty> {
        let found = unsafe { b_field_layout_at(address(value), offset, address(expected), path_host(), layout_equal) };
        unsafe { found.cast::<Ty>().as_ref() }
    }

    pub(super) fn vector_slots(scalar: Scalar, count: usize) -> Vec<(Scalar, u32)> {
        let mut result = Vec::with_capacity(count);
        append_linear_slots(&mut result, 0, scalar, count);
        result
    }

    pub(super) fn append_linear_slots(result: &mut Vec<(Scalar, u32)>, base: u32, scalar: Scalar, count: usize) {
        struct Slots<'a> {
            scalar: Scalar,
            result: &'a mut Vec<(Scalar, u32)>,
        }
        unsafe extern "C" fn append(context: *mut c_void, _: u64, offset: u32) {
            let slots = unsafe { &mut *context.cast::<Slots<'_>>() };
            slots.result.push((slots.scalar, offset));
        }

        let mut slots = Slots { scalar, result };
        unsafe { linear_positions(base, scalar.size(), count as u64, ptr::from_mut(&mut slots).cast(), append) };
    }

    #[repr(u32)]
    #[cfg(feature = "compiler")]
    enum MemberKind {
        Missing,
        Variant,
        HiddenView,
        Length,
        Declared,
        Swizzle,
        UnknownComponent,
        ComponentBounds,
    }
    #[repr(C)]
    #[cfg(feature = "compiler")]
    struct MemberSelection {
        kind: MemberKind,
        count: u32,
        part: Part,
        lanes: [u32; 4],
    }
    #[repr(C)]
    #[cfg(feature = "compiler")]
    pub(crate) struct MemberHost {
        inspect: unsafe extern "C" fn(*const c_void) -> Node,
        entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry,
    }

    #[cfg(feature = "compiler")]
    #[repr(u32)]
    pub(crate) enum MemberIssue {
        Missing = 0,
        Variant = 1,
        HiddenView = 2,
        UnknownComponent = 6,
        ComponentBounds = 7,
    }

    #[cfg(feature = "compiler")]
    pub(crate) enum SourceMember<'a> {
        Issue(MemberIssue),
        Length,
        Declared { ty: &'a Ty, offset: u32 },
        Swizzle { lanes: [u32; 4], count: u32 },
    }
    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.type_layout::source_member"]
        fn b_source_member(value: *const c_void, name: Text, host: MemberHost) -> MemberSelection;
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn member_host() -> MemberHost {
        MemberHost { inspect, entry }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn source_member<'a>(value: &'a Ty, name: &str) -> SourceMember<'a> {
        let selected = unsafe {
            b_source_member(address(value), Text { bytes: name.as_ptr(), length: name.len() },
                member_host())
        };
        match selected.kind {
            MemberKind::Missing => SourceMember::Issue(MemberIssue::Missing),
            MemberKind::Variant => SourceMember::Issue(MemberIssue::Variant),
            MemberKind::HiddenView => SourceMember::Issue(MemberIssue::HiddenView),
            MemberKind::Length => SourceMember::Length,
            MemberKind::Declared => SourceMember::Declared {
                ty: unsafe { &*selected.part.value.cast::<Ty>() }, offset: selected.part.offset,
            },
            MemberKind::Swizzle => SourceMember::Swizzle { lanes: selected.lanes, count: selected.count },
            MemberKind::UnknownComponent => SourceMember::Issue(MemberIssue::UnknownComponent),
            MemberKind::ComponentBounds => SourceMember::Issue(MemberIssue::ComponentBounds),
        }
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.type_layout::declared_variant"]
        fn b_declared_variant(value: *const c_void, name: Text, count: usize,
            entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry) -> PathEntry;
    }
    #[cfg(feature = "compiler")]
    impl Ty {
        fn variant_entry(&self, name: &str) -> PathEntry {
            unsafe {
                b_declared_variant(address(self), Text { bytes: name.as_ptr(), length: name.len() },
                    self.variants.len(), entry)
            }
        }

        pub(crate) fn declared_variant(&self, name: &str) -> Option<u32> {
            let selected = self.variant_entry(name);
            (!selected.part.value.is_null()).then_some(selected.discriminant)
        }

        pub(crate) fn declared_variant_payload(&self, name: &str) -> Option<&Ty> {
            unsafe { self.variant_entry(name).part.value.cast::<Ty>().as_ref() }
        }
    }
}
#[cfg(feature = "compiler")]
pub(crate) use properties::{ReferenceNeed, ReferenceWalk, SourceMember, StorageMode, StorageNeed, StorageWalk, source_member, dataset_count, dataset_path, dataset_paths, dataset_indices, Host as DatasetPathTypeHost, DATASET_PATH_TYPES, MemberHost, MemberIssue, member_host};
pub use layout::interface_layout_json;
#[doc(hidden)]
pub use layout::interface_layout_into;
#[cfg(feature = "compiler")]
pub(crate) use layout::ExpandedLayout;
mod external {
    //! 原生调用共用实际值与位置 ABI；模块函数和外部符号明确区分。
    use super::*;
    /// Original allocation roots reached through a CPU address; these do not own storage.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub enum MemoryAlias {
        Local { base: usize, len: usize },
        Data(usize),
    }
    #[derive(Clone, Copy, Debug)]
    #[repr(C)]
    pub struct MemoryAccess {
        pub alias: MemoryAlias,
        pub access: Access,
    }
    #[derive(Clone, Debug)]
    pub enum CallStorage {
        Local { base: usize, len: usize },
        Indexed(IndexedSource),
    }
    #[derive(Clone, Debug)]
    pub struct CallReference {
        pub storage: CallStorage,
        pub offset: Option<Reg>,
        pub word: u32,
    }
    #[derive(Clone, Debug)]
    pub struct DatasetBorrow {
        pub frame: [Reg; 2],
        pub handle: Reg,
        pub parameter: usize,
        pub call: usize,
    }
    #[derive(Clone, Debug)]
    pub enum CallArgument {
        Value {
            ty: Ty,
            values: Vec<Reg>,
            dataset_borrow: Option<Box<DatasetBorrow>>,
            #[cfg(feature = "compiler")]
            origin: Option<std::sync::Arc<ArgumentOrigin>>,
        },
        Reference {
            ty: Ty,
            access: Access,
            address: CallReference,
            #[cfg(feature = "compiler")]
            origin: Option<std::sync::Arc<ArgumentOrigin>>,
        },
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    pub enum ArgumentOrigin {
        Frame,
        Parameter {
            index: usize,
            name: String,
            site: Option<std::sync::Arc<SourceSite>>,
        },
    }
    #[cfg(feature = "compiler")]
    impl CallArgument {
        pub fn origin(&self) -> Option<&ArgumentOrigin> {
            match self { Self::Value { origin, .. } | Self::Reference { origin, .. } => origin.as_deref() }
        }
    }
    #[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub enum CallTarget {
        External(crate::ast::ExternalName),
        Defined(String),
        Indirect(Reg),
    }
    #[derive(Clone, Debug)]
    pub enum CallParameterKind {
        Value(Ty),
        Reference { ty: Ty, access: Access },
    }
    /// The same logical ABI parameter owns its optional compiler observation facts.
    #[derive(Clone, Debug)]
    pub struct CallParameter {
        pub kind: CallParameterKind,
        #[cfg(feature = "compiler")]
        pub(crate) origin: Option<std::sync::Arc<ParameterOrigin>>,
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    pub enum ParameterOrigin {
        Frame,
        Parameter {
            index: usize,
            name: String,
            instance: std::sync::Arc<str>,
            generated: bool,
            site: Option<std::sync::Arc<SourceSite>>,
        },
    }
    impl CallParameter {
        pub fn new(kind: CallParameterKind) -> Self {
            Self { kind, #[cfg(feature = "compiler")] origin: None }
        }
        pub fn value(ty: Ty) -> Self { Self::new(CallParameterKind::Value(ty)) }
        pub fn reference(ty: Ty, access: Access) -> Self { Self::new(CallParameterKind::Reference { ty, access }) }
        #[cfg(feature = "compiler")]
        pub fn origin(&self) -> Option<&ParameterOrigin> { self.origin.as_deref() }
        #[cfg(feature = "compiler")]
        pub(crate) fn with_origin(mut self, origin: Option<std::sync::Arc<ParameterOrigin>>) -> Self {
            self.origin = origin; self
        }
    }
    #[derive(Clone, Debug)]
    pub struct FunctionBody {
        /// 可失败B函数返回唯一拥有错误，业务结果只在成功时写出。
        pub fallible: bool,
        pub name: String,
        #[cfg(feature = "compiler")]
        pub source_origin: Option<SourceOrigin>,
        pub parameters: Vec<CallParameter>,
        pub result: Option<Ty>,
        pub body: ValueCode,
    }
    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct CallInputSpan {
        first: usize,
        count: usize,
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "codec.ir_dataflow::call_input_span"]
        fn call_input_span(offset: &mut usize, components: usize, reference: u32) -> CallInputSpan;
    }

    impl FunctionBody {
        /// Logical IR inputs only; final machine register and stack locations belong to the backend.
        #[cfg(feature = "compiler")]
        pub fn parameter_inputs(&self) -> impl ExactSizeIterator<Item = (&CallParameter, &[Reg])> {
            let mut offset = 0;
            self.parameters.iter().map(move |parameter| {
                let (components, reference) = match &parameter.kind {
                    CallParameterKind::Value(ty) => (ty.components.len(), 0),
                    CallParameterKind::Reference { .. } => (0, 1),
                };
                let slots = unsafe { call_input_span(&mut offset, components, reference) };
                let inputs = &self.body.inputs[slots.first..slots.first + slots.count];
                (parameter, inputs)
            })
        }
    }
    #[derive(Clone, Debug)]
    pub struct Call {
        #[cfg(feature = "compiler")]
        pub(crate) failure: Option<crate::check::FailureContinuation>,
        /// 同次实际调用交回的拥有错误；None保持普通调用ABI。
        pub error: Option<Reg>,
        pub target: CallTarget,
        pub arguments: Vec<CallArgument>,
        pub memory: Vec<MemoryAccess>,
        pub memory_use: Option<usize>,
        pub result: Option<Ty>,
        pub values: Vec<Reg>,
    }
}
pub(crate) use external::DatasetBorrow;
#[cfg(feature = "compiler")]
pub use external::{ParameterOrigin, ArgumentOrigin};
pub use external::{
    Call, CallArgument, CallParameter, CallParameterKind, CallReference, CallStorage, CallTarget, FunctionBody, MemoryAccess, MemoryAlias,
};
pub(crate) mod execution {
    //! 原生执行只消费接口、访问依赖和调度布局；值函数与指令属于编译阶段。
    use super::*;
    use super::dataflow::{Host, Node, Span, HOST};
    use crate::resource::Value;
    use std::{ffi::c_void, ptr};
    use std::{collections::{BTreeMap, BTreeSet}, ops::Deref};

    /// A common field value in the original Scalar's ordered numeric encoding.
    /// Binding and byte offset name the actual logical input, never an SSA value.
    #[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub struct ElementRange {
        pub binding: usize,
        pub offset: u32,
        pub scalar: Scalar,
        pub intervals: Vec<(Bits, Bits)>,
        /// Fixed raw bits (mask, value), intersected with these ordered intervals.
        pub known_bits: (Bits, Bits),
    }
    impl ElementRange {
        pub fn within(&self, required: &Self) -> bool {
            within(self.scalar, &self.intervals, &required.intervals, self.known_bits, required.known_bits)
        }

        /// Intersect the two interval unions and fixed bits, keeping ordered, disjoint intervals.
        pub fn intersect(&mut self, other: &Self) {
            let (intervals, known_bits) = intersect(
                &self.intervals, &other.intervals, self.known_bits, other.known_bits,
            );
            self.known_bits = known_bits;
            if intervals.is_empty() {
                self.intervals.clear();
            } else {
                self.intervals = intervals;
            }
        }
    }
    pub(crate) type Pair = (Bits, Bits);
    type Read = unsafe extern "C" fn(*const c_void, usize) -> BitRange;
    type Push = unsafe extern "C" fn(*mut c_void, BitRange);

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    #[repr(C)]
    pub(crate) struct BitRange {
        pub(crate) lower: Bits,
        pub(crate) upper: Bits,
    }

    impl From<Pair> for BitRange {
        fn from((lower, upper): Pair) -> Self {
            Self { lower, upper }
        }
    }

    impl From<BitRange> for Pair {
        fn from(range: BitRange) -> Self {
            (range.lower, range.upper)
        }
    }

    #[repr(C)]
    pub(crate) struct BitPattern {
        mask: Bits,
        value: Bits,
    }

    impl From<Pair> for BitPattern {
        fn from((mask, value): Pair) -> Self {
            Self { mask, value }
        }
    }

    #[repr(C)]
    struct RangeQuery {
        order_bias: Bits,
        range: BitRange,
        known: BitPattern,
        required: BitPattern,
    }

    #[repr(C)]
    pub(crate) struct RangeInput {
        values: *const c_void,
        count: usize,
        get: Read,
    }

    impl RangeInput {
        pub(crate) fn borrowed(values: &&[Pair]) -> Self {
            Self { values: ptr::from_ref(values).cast(), count: values.len(), get: interval }
        }

        #[cfg(feature = "compiler")]
        pub(crate) fn records(values: &[BitRange], get: Read) -> Self {
            Self { values: values.as_ptr().cast(), count: values.len(), get }
        }
    }

    unsafe extern "C" {
        #[link_name = "codec.scalar_ranges::covers_range"]
        fn covers_range(query: &RangeQuery, intervals: *const c_void, count: usize, get: Read) -> u32;
        #[link_name = "codec.scalar_ranges::element_ranges_within"]
        fn element_ranges_within(actual: RangeInput, allowed: RangeInput, order_bias: Bits,
            known: BitPattern, required: BitPattern) -> u32;
        #[link_name = "codec.scalar_ranges::intersect_element_ranges"]
        fn intersect_element_ranges(left: RangeInput, right: RangeInput, left_bits: BitPattern, right_bits: BitPattern, output: *mut c_void,
            push: Push) -> BitPattern;
    }

    pub(crate) unsafe extern "C" fn interval(source: *const c_void, index: usize) -> BitRange {
        let ranges = unsafe { &*source.cast::<&[Pair]>() };
        ranges[index].into()
    }

    pub(crate) unsafe extern "C" fn push(source: *mut c_void, value: BitRange) {
        unsafe { &mut *source.cast::<Vec<Pair>>() }.push(value.into());
    }

    pub(super) fn covers(scalar: Scalar, range: Pair, known: Pair, intervals: &[Pair], required: Pair) -> bool {
        let query = RangeQuery { order_bias: scalar.order_bias(), range: range.into(),
            known: known.into(), required: required.into() };
        let input = RangeInput::borrowed(&intervals);
        unsafe { covers_range(&query, input.values, input.count, input.get) != 0 }
    }

    pub(super) fn within(scalar: Scalar, actual: &[Pair], allowed: &[Pair], known: Pair, required: Pair) -> bool {
        unsafe {
            element_ranges_within(RangeInput::borrowed(&actual), RangeInput::borrowed(&allowed),
                scalar.order_bias(), known.into(), required.into()) != 0
        }
    }

    fn intersect(left: &[Pair], right: &[Pair], left_bits: Pair, right_bits: Pair) -> (Vec<Pair>, Pair) {
        let mut output = Vec::new();
        let bits = unsafe {
            intersect_element_ranges(RangeInput::borrowed(&left), RangeInput::borrowed(&right),
                left_bits.into(), right_bits.into(), ptr::from_mut(&mut output).cast(), push)
        };
        (output, (bits.mask, bits.value))
    }

    #[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub enum ElementFact {
        Range(ElementRange),
        Index { binding: usize, offset: u32, target: usize },
    }

    #[repr(C)]
    #[derive(Clone, Copy, Debug, Default)]
    pub struct DeviceRequirements {
        pub ray_query: bool,
        pub float64: bool,
        pub integer8: bool,
        pub integer16: bool,
        pub atomic64: bool,
        pub shared_atomic64: bool,
        pub float32_preserve: bool,
        pub float64_preserve: bool,
        pub sorting: bool,
        pub maximal_reconvergence: bool,
        pub texture_indexing: bool,
        pub position_fetch: bool,
        pub subgroup: SubgroupCapabilities,
    }

    impl DeviceRequirements {
        /// Include the features required by another program on the same logical device.
        pub fn include(&mut self, required: Self) {
            unsafe extern "C" {
                #[link_name = "codec.value_wire::union_device_requirements"]
                fn include(existing: &mut DeviceRequirements, required: &DeviceRequirements);
            }
            unsafe { include(self, &required) };
        }
    }

    const _: () = {
        use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};

        unsafe extern "C" {
            #[link_name = "codec.value_wire::contract_write_device_requirements"]
            fn write(value: &DeviceRequirements, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "codec.value_wire::contract_read_device_requirements"]
            fn read(input: contracts::Bytes, position: *mut usize, output: &mut DeviceRequirements) -> ReadStatus;
        }

        impl Native for DeviceRequirements {
            fn empty() -> Self { Self::default() }
            unsafe fn write(&self, output: Slot) {
                unsafe { write(self, output, contracts::append) }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe { read(bytes, position, output) }
            }
        }
        contracts::codec!(DeviceRequirements);
    };

    pub trait ProgramInterface {
        fn name(&self) -> &str;
        fn target(&self) -> crate::ast::Target;
        fn buffers(&self) -> &[Buffer];
        fn accelerations(&self) -> &[String];
        fn textures(&self) -> &[TextureBinding];
        fn uniforms(&self) -> &[Uniform];
        fn uniform_bytes(&self) -> u32;
        fn writable_texture_count(&self) -> u32 {
            self.textures().iter().filter(|texture| texture.writable()).count() as u32
        }
        fn texture_row_width_start(&self) -> u32 {
            self.uniform_bytes() - 4 * self.writable_texture_count()
        }
        fn prefix_requirements(&self) -> &[PrefixRelation];
        fn prefix_guarantees(&self) -> &[PrefixRelation];
        fn element_requirements(&self) -> &[ElementFact];
        fn element_guarantees(&self) -> &[ElementFact];
        fn requires_bindings(&self) -> bool {
            !self.prefix_requirements().is_empty() || !self.element_requirements().is_empty()
        }
        fn length_requirements(&self) -> &[(usize, usize)];
        fn same_length(&self, a: usize, b: usize) -> bool {
            let relations = self.length_requirements();
            dataflow::same_length(self.buffers(), relations, a, b)
        }
        fn requirements(&self) -> DeviceRequirements;
    }
    macro_rules! interface_fields {
        ($vis:vis,) => {
            $vis fn name(&self) -> &str { &self.name }
            $vis fn target(&self) -> crate::ast::Target { self.target }
            $vis fn buffers(&self) -> &[Buffer] { &self.buffers }
            $vis fn accelerations(&self) -> &[String] { &self.accelerations }
            $vis fn textures(&self) -> &[TextureBinding] { &self.textures }
            $vis fn uniforms(&self) -> &[Uniform] { &self.uniforms }
            $vis fn uniform_bytes(&self) -> u32 { self.uniform_bytes }
            $vis fn prefix_requirements(&self) -> &[PrefixRelation] { &self.prefix_requirements }
            $vis fn prefix_guarantees(&self) -> &[PrefixRelation] { &self.prefix_guarantees }
            $vis fn element_requirements(&self) -> &[ElementFact] { &self.element_requirements }
            $vis fn element_guarantees(&self) -> &[ElementFact] { &self.element_guarantees }
            $vis fn length_requirements(&self) -> &[(usize, usize)] { &self.length_requirements }
        };
    }
    #[cfg(feature = "compiler")]
    impl ProgramInterface for Program {
        interface_fields!(,);
        fn requirements(&self) -> DeviceRequirements {
            dataflow::program_requirements(self)
        }
    }
    impl<T: Deref> ProgramInterface for T
    where
        T::Target: ProgramInterface,
    {
        fn name(&self) -> &str {
            self.deref().name()
        }
        fn target(&self) -> crate::ast::Target {
            self.deref().target()
        }
        fn buffers(&self) -> &[Buffer] {
            self.deref().buffers()
        }
        fn accelerations(&self) -> &[String] {
            self.deref().accelerations()
        }
        fn textures(&self) -> &[TextureBinding] {
            self.deref().textures()
        }
        fn uniforms(&self) -> &[Uniform] {
            self.deref().uniforms()
        }
        fn uniform_bytes(&self) -> u32 {
            self.deref().uniform_bytes()
        }
        fn prefix_requirements(&self) -> &[PrefixRelation] {
            self.deref().prefix_requirements()
        }
        fn prefix_guarantees(&self) -> &[PrefixRelation] {
            self.deref().prefix_guarantees()
        }
        fn element_requirements(&self) -> &[ElementFact] {
            self.deref().element_requirements()
        }
        fn element_guarantees(&self) -> &[ElementFact] {
            self.deref().element_guarantees()
        }
        fn length_requirements(&self) -> &[(usize, usize)] {
            self.deref().length_requirements()
        }
        fn requirements(&self) -> DeviceRequirements {
            self.deref().requirements()
        }
    }
    #[derive(Clone, Debug)]
    pub struct ProgramLayout {
        pub write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
        pub name: String,
        pub target: crate::ast::Target,
        pub buffers: Vec<Buffer>,
        pub accelerations: Vec<String>,
        pub textures: Vec<TextureBinding>,
        pub uniforms: Vec<Uniform>,
        pub uniform_bytes: u32,
        pub prefix_requirements: Vec<PrefixRelation>,
        pub prefix_guarantees: Vec<PrefixRelation>,
        pub element_requirements: Vec<ElementFact>,
        pub element_guarantees: Vec<ElementFact>,
        pub length_requirements: Vec<(usize, usize)>,
        pub requirements: DeviceRequirements,
    }
    crate::codec::contracts::projected_record!(ProgramLayout,
        "codec.resource_plan::resource_write_program_layout", "codec.resource_plan::resource_read_program_layout", {
            write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
            name: String,
            target: crate::ast::Target,
            buffers: Vec<Buffer>,
            accelerations: Vec<String>,
            textures: Vec<TextureBinding>,
            uniforms: Vec<Uniform>,
            uniform_bytes: u32,
            prefix_requirements: Vec<PrefixRelation>,
            prefix_guarantees: Vec<PrefixRelation>,
            element_requirements: Vec<ElementFact>,
            element_guarantees: Vec<ElementFact>,
            length_requirements: Vec<(usize, usize)>,
            requirements: DeviceRequirements,
        });

    impl ProgramInterface for ProgramLayout {
        interface_fields!(,);
        fn requirements(&self) -> DeviceRequirements {
            self.requirements
        }
    }
    impl ProgramLayout {
        interface_fields!(pub,);
        pub fn requirements(&self) -> DeviceRequirements {
            self.requirements
        }
        pub fn has_writable_textures(&self) -> bool {
            self.writable_texture_count() != 0
        }
        pub fn texture_count(&self) -> usize {
            dataflow::texture_slots(&self.textures)
        }
        pub fn texture_offset(&self, binding: usize) -> usize {
            dataflow::texture_slots(&self.textures[..binding])
        }
    }
    #[derive(Clone, Debug)]
    #[repr(C)]
    pub struct ReductionLayout {
        pub fields: Reduction,
        pub ty: Ty,
    }
    impl ReductionShape for ReductionLayout {
        fn value_type(&self) -> &Ty {
            &self.ty
        }
        fn fields(&self) -> &Reduction {
            &self.fields
        }
    }
    #[cfg(feature = "compiler")]
    impl From<&CustomReduction> for ReductionLayout {
        fn from(value: &CustomReduction) -> Self {
            Self {
                fields: value.fields.clone(),
                ty: value.ty.clone(),
            }
        }
    }
    #[derive(Clone, Debug)]
    pub struct ExecutionStage {
        pub domain: usize,
        pub prefix: Option<PrefixCount>,
        pub selection: Option<Selection>,
        pub operation: Operation<ReductionLayout>,
        pub reads: Vec<usize>,
        pub writes: Vec<usize>,
        pub write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
        pub prefix_guarantees: Vec<PrefixRelation>,
        pub element_guarantees: Vec<ElementFact>,
        pub inputs: BTreeSet<(usize, u32)>,
        pub tile_scope: bool,
        pub width: u32,
        /// 该阶段实际着色器使用的展平纹理绑定位置。
        pub texture_slots: Vec<usize>,
        /// GPU各入口静态Workgroup声明总字节的峰值，由发射者交出；CPU映像不分配Workgroup。
        pub shared_bytes: u64,
    }
    impl ExecutionStage {
        #[cfg(feature = "compiler")]
        pub(crate) fn from_stage(stage: &Stage, inputs: BTreeSet<(usize, u32)>) -> Self {
            let operation = wire::operation(&stage.operation);
            let tile_width = stage.tile_workgroup_width();
            Self {
                domain: stage.domain,
                prefix: stage.prefix,
                selection: stage.selection,
                operation,
                reads: stage.reads.clone(),
                writes: stage.writes.clone(),
                write_regions: stage.write_regions.clone(),
                prefix_guarantees: stage.prefix_guarantees.clone(),
                element_guarantees: stage.element_guarantees.clone(),
                inputs,
                tile_scope: tile_width.is_some(),
                width: tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH),
                shared_bytes: 0,
                texture_slots: Vec::new(),
            }
        }

        pub fn has_tile_scope(&self) -> bool {
            self.tile_scope
        }
        pub fn workgroup_width(&self) -> u32 {
            self.width
        }
        pub fn shared_bytes(&self) -> u64 {
            self.shared_bytes
        }
        /// 借用本计划持有的实际输入字；集合不复制，寿命归原执行计划。
        pub fn input_words(&self) -> &BTreeSet<(usize, u32)> {
            &self.inputs
        }
    }
    #[derive(Clone, Debug)]
    pub struct ExecutionPlan {
        pub interface: ProgramLayout,
        pub stages: Vec<ExecutionStage>,
        pub indirect_buffer: usize,
        pub auxiliary_buffers: usize,
        pub(crate) native_frame: Option<u32>,
    }
    impl Deref for ExecutionPlan {
        type Target = ProgramLayout;
        fn deref(&self) -> &Self::Target {
            &self.interface
        }
    }
    impl ExecutionPlan {
        /// 本次CPU范围私有Frame在原参数块中的真实字节位置；不属于用户uniform。
        pub fn native_frame(&self) -> Option<u32> { self.native_frame }
        pub fn stages(&self) -> &[ExecutionStage] {
            &self.stages
        }
        pub fn indirect_buffer(&self) -> usize {
            self.indirect_buffer
        }
        pub fn selection_buffer(&self) -> usize {
            self.indirect_buffer + 1
        }
        pub fn scan_source_buffer(&self) -> usize {
            self.selection_buffer() + 1
        }
        pub fn auxiliary_buffers(&self) -> usize {
            self.auxiliary_buffers
        }
        pub fn requires_sort(&self) -> bool {
            self.requirements().sorting
        }
        pub fn requires_ray_position_fetch(&self) -> bool {
            self.requirements().position_fetch
        }
        pub fn requires_maximal_reconvergence(&self) -> bool {
            self.requirements().maximal_reconvergence
        }
        pub fn requires_texture_indexing(&self) -> bool {
            self.requirements().texture_indexing
        }
        pub fn subgroup_capabilities(&self) -> SubgroupCapabilities {
            self.requirements().subgroup
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn from_program(
            program: &Program, stages: Vec<ExecutionStage>, requirements: DeviceRequirements,
            buffers: ExecutionBuffers,
        ) -> Self {
            Self {
                interface: ProgramLayout {
                    write_regions: program.write_regions(),
                    name: program.name.clone(),
                    target: program.target,
                    buffers: program.buffers.clone(),
                    accelerations: program.accelerations.clone(),
                    textures: program.textures.clone(),
                    uniforms: program.uniforms.clone(),
                    uniform_bytes: program.uniform_bytes,
                    prefix_requirements: program.prefix_requirements.clone(),
                    prefix_guarantees: program.prefix_guarantees.clone(),
                    element_requirements: program.element_requirements.clone(),
                    element_guarantees: program.element_guarantees.clone(),
                    length_requirements: program.length_requirements.clone(),
                    requirements,
                },
                stages,
                indirect_buffer: buffers.indirect,
                auxiliary_buffers: buffers.auxiliary,
                native_frame: program.native_frame,
            }
        }
    }

    #[repr(C)]
    struct ArgumentLayout {
        buffers: Span,
        relations: Span,
        uniforms: Span,
        stages: usize,
        words: *mut u32,
    }

    #[repr(C)]
    struct ArgumentShape {
        ty: *const c_void,
        count: u32,
        byte_offset: u32,
        projected: u32,
    }

    #[repr(C)]
    struct ArgumentStage {
        domain: usize,
        selection: usize,
        has_selection: u32,
        has_prefix: u32,
        operation: Node,
    }

    #[repr(C)]
    struct ArgumentInput { binding: usize, present: u32 }

    #[repr(C)]
    struct ArgumentRange { component: usize, intervals: Span, lower_offset: usize, upper_offset: usize }

    #[repr(C)]
    struct ArgumentHost {
        inspect: Host,
        fields: properties::PathHost,
        equal: unsafe extern "C" fn(*const c_void, *const c_void) -> u32,
        shape: unsafe extern "C" fn(*mut c_void) -> ArgumentShape,
        stage: unsafe extern "C" fn(*mut c_void, usize) -> ArgumentStage,
        input: unsafe extern "C" fn(*mut c_void) -> ArgumentInput,
        range: unsafe extern "C" fn(*const c_void) -> ArgumentRange,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum ExecutionArgumentStatus {
        Valid, DatasetCount, Layout, FixedCount, SameLength, Selection, Tile, Compact, Sort, Scan,
        CustomScan, CustomSegmentedReduce, SegmentedReduce, UniformCount, UniformType, UniformRange,
    }

    #[repr(C)]
    struct ExecutionArgumentResult { status: ExecutionArgumentStatus, index: usize }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::prepare_execution_arguments"]
        fn b_prepare_arguments(layout: ArgumentLayout, shapes: usize, values: Span,
            context: *mut c_void, host: ArgumentHost) -> ExecutionArgumentResult;
    }

    struct ExecutionArguments<'p, I> {
        program: &'p ExecutionPlan,
        shapes: I,
        inputs: Option<std::collections::btree_set::Iter<'p, (usize, u32)>>,
    }

    impl<'a, I: ExactSizeIterator<Item = (&'a Ty, u32, Option<u32>)>> ExecutionArguments<'_, I> {
        fn host() -> ArgumentHost {
            ArgumentHost {
                inspect: HOST, fields: properties::path_host(), equal: properties::layout_equal,
                shape: Self::shape, stage: Self::stage, input: Self::input,
                range: Self::range,
            }
        }

        unsafe extern "C" fn shape(context: *mut c_void) -> ArgumentShape {
            let state = unsafe { &mut *context.cast::<Self>() };
            let (ty, count, offset) = state.shapes.next().unwrap();
            ArgumentShape { ty: ptr::from_ref(ty).cast(), count, byte_offset: offset.unwrap_or(0), projected: u32::from(offset.is_some()) }
        }

        unsafe extern "C" fn stage(context: *mut c_void, index: usize) -> ArgumentStage {
            let state = unsafe { &mut *context.cast::<Self>() };
            let stage = &state.program.stages()[index];
            state.inputs = Some(stage.input_words().iter());
            ArgumentStage {
                domain: stage.domain,
                selection: stage.selection.map_or(0, |source| source.binding),
                has_selection: u32::from(stage.selection.is_some()),
                has_prefix: u32::from(stage.prefix.is_some()),
                operation: Node::runtime_operation(&stage.operation),
            }
        }

        unsafe extern "C" fn input(context: *mut c_void) -> ArgumentInput {
            let state = unsafe { &mut *context.cast::<Self>() };
            match state.inputs.as_mut().unwrap().next() {
                Some(&(binding, _)) => ArgumentInput { binding, present: 1 },
                None => ArgumentInput { binding: 0, present: 0 },
            }
        }

        unsafe extern "C" fn range(row: *const c_void) -> ArgumentRange {
            let (component, intervals) = unsafe { &*row.cast::<(usize, Vec<(Bits, Bits)>)>() };
            ArgumentRange {
                component: *component,
                intervals: Span::slice(intervals),
                lower_offset: std::mem::offset_of!((Bits, Bits), 0),
                upper_offset: std::mem::offset_of!((Bits, Bits), 1),
            }
        }
    }

    impl ExecutionPlan {
        #[doc(hidden)]
        pub fn prepare_arguments<'a, I>(&self, shapes: I, values: &[Value]) -> std::result::Result<Vec<u32>, String>
        where
            I: ExactSizeIterator<Item = (&'a Ty, u32, Option<u32>)>,
        {
            use ExecutionArgumentStatus as Status;

            let program = self;
            let count = shapes.len();
            let mut words = vec![0u32; if count == program.buffers().len() { (program.uniform_bytes() / 4) as usize } else { 0 }];
            let layout = ArgumentLayout {
                buffers: Span::slice(program.buffers()),
                relations: Span::slice(program.length_requirements()),
                uniforms: Span::slice(program.uniforms()),
                stages: program.stages().len(),
                words: words.as_mut_ptr(),
            };
            let mut input = ExecutionArguments { program, shapes, inputs: None };
            let result = unsafe {
                b_prepare_arguments(layout, count, Span::slice(values), ptr::from_mut(&mut input).cast(),
                    ExecutionArguments::<I>::host())
            };
            let index = result.index;
            let message = match result.status {
                Status::Valid => return Ok(words),
                Status::DatasetCount => "设备调用的数据集数量不匹配".into(),
                Status::Layout => format!("绑定 {} 的数据布局与程序不一致", program.buffers()[index].name),
                Status::FixedCount => {
                    let expected = &program.buffers()[index];
                    format!("绑定 {} 的元素数不满足程序形状 {:?}", expected.name, expected.count)
                }
                Status::SameLength => {
                    let (left, right) = program.length_requirements()[index];
                    format!("程序 {} 的 same_length({}, {}) 不满足：实际元素数 {} 与 {}",
                        program.name(), program.buffers()[left].name, program.buffers()[right].name,
                        words[2 + left], words[2 + right])
                }
                Status::Selection => "where 实际谓词容量不能小于原始域容量".into(),
                Status::Tile => "tile 实际源容量不能小于阶段域容量".into(),
                Status::Compact => "compact 实际输入／谓词长度或输出容量不满足并行写入要求".into(),
                Status::Sort => "排序的实际输出容量不足以容纳输入域".into(),
                Status::Scan => "扫描的实际输出容量不满足输入域".into(),
                Status::CustomScan => "自定义扫描的实际输出容量不足以容纳输入域".into(),
                Status::CustomSegmentedReduce => "自定义分段归约的实际输出容量不足以容纳输入段".into(),
                Status::SegmentedReduce => "分段归约的实际输出容量不足以容纳输入段".into(),
                Status::UniformCount => format!("需要 {index} 个标量参数，实际 {}", values.len()),
                Status::UniformType => format!("参数 {} 的分量类型不匹配", program.uniforms()[index].name),
                Status::UniformRange => format!("参数 {} 的数值不满足统一值入口条件", program.uniforms()[index].name),
            };
            Err(message)
        }
    }

    mod wire {
        //! Physical typed construction for the fixed B execution-plan format.
        use crate::codec::{
            ReadStatus,
            contracts::{self, Native, Read, Slot, Write},
        };
        use crate::ir::*;
        use std::collections::{BTreeMap, BTreeSet};

        use crate::codec::contracts::projected_record;

        projected_record!(Reduction,"codec.resource_plan::resource_write_reduction","codec.resource_plan::resource_read_reduction", {
            source: usize,
            source_word: u32,
            target: usize,
            target_word: u32,
        });

        projected_record!(ReductionSpec,"codec.resource_plan::resource_write_reduction_spec","codec.resource_plan::resource_read_reduction_spec", {
            fields: Reduction,
            ty: Ty,
            operator: CollectiveOperator,
        });

        projected_record!(SegmentedReduction,"codec.resource_plan::resource_write_segmented_reduction","codec.resource_plan::resource_read_segmented_reduction", {
            values: ReductionSpec,
            head_word: u32,
            count: PrefixCount,
        });

        projected_record!(Scan,"codec.resource_plan::resource_write_scan","codec.resource_plan::resource_read_scan", {
            values: Reduction,
            ty: Ty,
            operator: CollectiveOperator,
            head_word: Option<u32>,
        });

        projected_record!(Compaction,"codec.resource_plan::resource_write_compaction","codec.resource_plan::resource_read_compaction", {
            source: usize,
            flags: usize,
            flag_word: u32,
            target: usize,
            count: usize,
            count_word: u32,
        });

        projected_record!(Sorting,"codec.resource_plan::resource_write_sorting","codec.resource_plan::resource_read_sorting", {
            source: usize,
            keys: Vec<(u32, Scalar, SortOrder)>,
            target: usize,
        });

        projected_record!(ReductionLayout,"codec.resource_plan::resource_write_reduction_layout","codec.resource_plan::resource_read_reduction_layout", {
            fields: Reduction,
            ty: Ty,
        });

        projected_record!(CustomScan<ReductionLayout>,"codec.resource_plan::resource_write_custom_scan","codec.resource_plan::resource_read_custom_scan", {
            values: ReductionLayout,
            head_word: Option<u32>,
        });

        projected_record!(CustomSegmentedReduction<ReductionLayout>,"codec.resource_plan::resource_write_custom_segmented_reduction","codec.resource_plan::resource_read_custom_segmented_reduction", {
            values: ReductionLayout,
            head_word: u32,
            count: PrefixCount,
        });

        projected_record!(Selection,"codec.resource_plan::resource_write_selection","codec.resource_plan::resource_read_selection", {
            binding: usize,
            word: u32,
        });

        projected_record!(@ [],ExecutionStage,"codec.resource_plan::resource_write_execution_stage","codec.resource_plan::resource_read_execution_stage", {
            domain: usize,
            prefix: Option<PrefixCount>,
            selection: Option<Selection>,
            operation: Operation<ReductionLayout>,
            reads: Vec<usize>,
            writes: Vec<usize>,
            write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
            prefix_guarantees: Vec<PrefixRelation>,
            element_guarantees: Vec<ElementFact>,
            inputs: BTreeSet<(usize, u32)>,
            tile_scope: bool,
            width: u32,
            shared_bytes: u64,
        },{ texture_slots: Vec::new() });

        projected_record!(ExecutionPlan,"codec.resource_plan::resource_write_execution_plan","codec.resource_plan::resource_read_execution_plan", {
            interface: ProgramLayout,
            stages: Vec<ExecutionStage>,
            indirect_buffer: usize,
            auxiliary_buffers: usize,
            native_frame: Option<u32>,
        });


        unsafe extern "C" {
            #[link_name = "codec.resource_plan::resource_write_plan_tag"]
            fn write_plan_tag(output: Slot, tag: u32, append: unsafe extern "C" fn(Slot, *const u8, usize));
        }

        macro_rules! plan_native_tag {
            ($ty:ty, $empty:ident, $read:literal) => {
                const _: () = {
                    unsafe extern "C" {
                        #[link_name = $read]
                        fn read_tag(input: contracts::Bytes, position: *mut usize, output: Slot) -> ReadStatus;
                    }
                    impl Native for $ty {
                        fn empty() -> Self { Self::$empty }
                        unsafe fn write(&self, output: Slot) {
                            unsafe { write_plan_tag(output, *self as u32, contracts::append) };
                        }
                        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                            let (bytes, position) = unsafe { contracts::input(context) };
                            unsafe { read_tag(bytes, position, contracts::slot(output)) }
                        }
                    }
                };
                contracts::codec!($ty);
            };
        }
        plan_native_tag!(SortOrder, Ascending, "codec.resource_plan::resource_read_sort_order");
        plan_native_tag!(CollectiveOperator, Sum, "codec.resource_plan::resource_read_collective_operator");

        type PlanOperation = Operation<ReductionLayout>;
        const PLAN_PAYLOAD: usize = std::mem::align_of::<PlanOperation>();

        #[repr(C)]
        struct Writer {
            reduce: Write,
            custom_reduce: Write,
            custom_scan: Write,
            custom_segmented_reduce: Write,
            segmented_reduce: Write,
            scan_exclusive: Write,
            compact: Write,
            stable_sort: Write,
        }

        #[repr(C)]
        struct Reader {
            reduce: Read,
            custom_reduce: Read,
            custom_scan: Read,
            custom_segmented_reduce: Read,
            segmented_reduce: Read,
            scan_exclusive: Read,
            compact: Read,
            stable_sort: Read,
        }

        const WRITE_OPERATION: Writer = Writer {
            reduce: contracts::write_value::<ReductionSpec>,
            custom_reduce: contracts::write_value::<ReductionLayout>,
            custom_scan: contracts::write_value::<CustomScan<ReductionLayout>>,
            custom_segmented_reduce: contracts::write_value::<CustomSegmentedReduction<ReductionLayout>>,
            segmented_reduce: contracts::write_value::<SegmentedReduction>,
            scan_exclusive: contracts::write_value::<Scan>,
            compact: contracts::write_value::<Compaction>,
            stable_sort: contracts::write_value::<Sorting>,
        };

        unsafe extern "C" fn read_payload<T: Native>(context: Slot, output: Slot) -> ReadStatus {
            let mut value = T::empty();
            let status = unsafe { T::read(context, &mut value) };
            if status == ReadStatus::Success {
                unsafe { output.cast::<T>().write(value) };
            }
            status
        }

        const READ_OPERATION: Reader = Reader {
            reduce: read_payload::<ReductionSpec>,
            custom_reduce: read_payload::<ReductionLayout>,
            custom_scan: read_payload::<CustomScan<ReductionLayout>>,
            custom_segmented_reduce: read_payload::<CustomSegmentedReduction<ReductionLayout>>,
            segmented_reduce: read_payload::<SegmentedReduction>,
            scan_exclusive: read_payload::<Scan>,
            compact: read_payload::<Compaction>,
            stable_sort: read_payload::<Sorting>,
        };

        unsafe extern "C" {
            #[link_name = "codec.resource_plan::resource_write_operation"]
            fn write_operation(source: contracts::Address, payload_offset: usize, output: Slot, host: Writer,
                append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "codec.resource_plan::resource_read_operation"]
            fn read_operation(input: contracts::Bytes, position: *mut usize, context: Slot,
                output: Slot, payload_offset: usize, host: Reader) -> ReadStatus;
        }

        impl Native for PlanOperation {
            fn empty() -> Self { Self::Map }

            unsafe fn write(&self, output: Slot) {
                unsafe { write_operation(contracts::address(self), PLAN_PAYLOAD, output, WRITE_OPERATION, contracts::append) };
            }

            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                let mut operation = std::mem::MaybeUninit::<Self>::uninit();
                let status = unsafe {
                    read_operation(bytes, position, context, operation.as_mut_ptr().cast(), PLAN_PAYLOAD, READ_OPERATION)
                };
                if status == ReadStatus::Success {
                    *output = unsafe { operation.assume_init() };
                }
                status
            }
        }
        contracts::codec!(Operation<ReductionLayout>);

        #[cfg(feature = "compiler")]
        mod projection {
            use super::*;
            use std::mem::{align_of, offset_of, MaybeUninit};

            #[repr(C)]
            struct Projection {
                source_payload: usize,
                target_payload: usize,
                source_ty: usize,
                target_ty: usize,
                source_scan_head: usize,
                target_scan_head: usize,
                source_segment_tail: usize,
                target_segment_tail: usize,
            }

            type CopyPayload = unsafe extern "C" fn(contracts::Address, Slot);

            #[repr(C)]
            struct Copies {
                reduce: CopyPayload,
                segmented_reduce: CopyPayload,
                scan_exclusive: CopyPayload,
                compact: CopyPayload,
                stable_sort: CopyPayload,
                ty: CopyPayload,
                optional_word: CopyPayload,
            }

            const LAYOUT: Projection = Projection {
                source_payload: align_of::<Operation>(),
                target_payload: PLAN_PAYLOAD,
                source_ty: offset_of!(CustomReduction, ty),
                target_ty: offset_of!(ReductionLayout, ty),
                source_scan_head: offset_of!(CustomScan<CustomReduction>, head_word),
                target_scan_head: offset_of!(CustomScan<ReductionLayout>, head_word),
                source_segment_tail: offset_of!(CustomSegmentedReduction<CustomReduction>, head_word),
                target_segment_tail: offset_of!(CustomSegmentedReduction<ReductionLayout>, head_word),
            };

            unsafe extern "C" fn clone_payload<T: Clone>(source: contracts::Address, output: Slot) {
                let value = unsafe { (&*source.cast::<T>()).clone() };
                unsafe { output.cast::<T>().write(value) };
            }

            const COPIES: Copies = Copies {
                reduce: clone_payload::<ReductionSpec>,
                segmented_reduce: clone_payload::<SegmentedReduction>,
                scan_exclusive: clone_payload::<Scan>,
                compact: clone_payload::<Compaction>,
                stable_sort: clone_payload::<Sorting>,
                ty: clone_payload::<Ty>,
                optional_word: clone_payload::<Option<u32>>,
            };

            unsafe extern "C" {
                #[link_name = "codec.resource_plan::project_execution_operation"]
                fn project_operation(output: Slot, source: contracts::Address, layout: Projection, host: Copies);
            }

            pub(in crate::ir::execution) fn operation(source: &Operation) -> PlanOperation {
                let mut output = MaybeUninit::<PlanOperation>::uninit();
                unsafe {
                    project_operation(output.as_mut_ptr().cast(), contracts::address(source), LAYOUT, COPIES);
                    output.assume_init()
                }
            }
        }

        #[cfg(feature = "compiler")]
        pub(super) use projection::operation;
    }
}
pub use execution::{
    DeviceRequirements, ElementRange, ElementFact, ExecutionPlan, ExecutionStage, ProgramInterface, ProgramLayout,
    ReductionLayout,
};
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum MemoryOrder {
    Relaxed,
    Acquire,
    Release,
    AcquireRelease,
}
impl MemoryOrder {
    pub fn from_source(name: &str) -> Option<Self> {
        match unsafe { atomic_order_from_name(name.as_ptr(), name.len()) } {
            1 => Some(Self::Relaxed),
            2 => Some(Self::Acquire),
            3 => Some(Self::Release),
            4 => Some(Self::AcquireRelease),
            _ => None,
        }
    }
}
#[derive(Clone, Debug)]
#[repr(C, u32)]
pub enum AtomicOp {
    Load,
    Store(Reg),
    Add(Reg),
    Sub(Reg),
    Exchange(Reg),
    CompareExchange {
        expected: Reg,
        desired: Reg,
        failure: MemoryOrder,
    },
    Min(Reg),
    Max(Reg),
    And(Reg),
    Or(Reg),
    Xor(Reg),
}
impl AtomicOp {
    pub fn reads(&self) -> bool {
        (unsafe { atomic_effect(self) } & 1) != 0
    }
    pub fn writes(&self) -> bool {
        (unsafe { atomic_effect(self) } & 2) != 0
    }
}
#[derive(Clone, Debug)]
pub struct Atomic {
    pub result: Option<Reg>,
    pub scalar: Scalar,
    pub target: IndexedSource,
    pub word: u32,
    pub offset: Option<Reg>,
    pub op: AtomicOp,
    pub order: MemoryOrder,
}

unsafe extern "C" {
    #[link_name = "codec.ir_dataflow::atomic_order_from_name"]
    fn atomic_order_from_name(bytes: *const u8, length: usize) -> u32;
    #[link_name = "codec.ir_dataflow::atomic_effect"]
    fn atomic_effect(operation: &AtomicOp) -> u32;
}

pub type Reg = usize;
pub type Bits = u64;
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum Scalar {
    F32,
    U32,
    I32,
    Bool,
    U64,
    I64,
    F64,
    U8,
    I8,
    U16,
    I16,
}
impl Scalar {
    pub const fn name(self) -> &'static str {
        match self {
            Self::F32 => "f32",
            Self::F64 => "f64",
            Self::U32 => "u32",
            Self::I32 => "i32",
            Self::Bool => "bool",
            Self::U64 => "u64",
            Self::I64 => "i64",
            Self::U8 => "u8",
            Self::I8 => "i8",
            Self::U16 => "u16",
            Self::I16 => "i16",
        }
    }
    pub const fn size(self) -> u32 {
        match self {
            Self::U8 | Self::I8 => 1,
            Self::U16 | Self::I16 => 2,
            Self::F32 | Self::U32 | Self::I32 | Self::Bool => 4,
            Self::U64 | Self::I64 | Self::F64 => 8,
        }
    }
    pub const fn align(self) -> u32 {
        self.size()
    }
    pub const fn is_signed(self) -> bool {
        matches!(self, Self::I8 | Self::I16 | Self::I32 | Self::I64)
    }
    pub const fn is_integer(self) -> bool {
        !self.is_float() && !matches!(self, Self::Bool)
    }
    pub const fn is_float(self) -> bool {
        matches!(self, Self::F32 | Self::F64)
    }
    pub const fn bit_width(self) -> u32 {
        self.size() * 8
    }
    pub const fn bit_mask(self) -> Bits {
        self.truncate(Bits::MAX)
    }
    pub const fn order_bias(self) -> Bits {
        if self.is_signed() { 1 << (self.bit_width() - 1) } else { 0 }
    }
    pub const fn truncate(self, bits: Bits) -> Bits {
        bits & (Bits::MAX >> (64 - self.bit_width()))
    }
    /// The actual ordered interval and fixed raw bits must imply the required set.
    pub fn covers_range(self, range: (Bits, Bits), known_bits: (Bits, Bits), intervals: &[(Bits, Bits)], required_bits: (Bits, Bits)) -> bool {
        scalar_ranges::covers(self, range, known_bits, intervals, required_bits)
    }
    pub const fn signed(self, bits: Bits) -> i64 {
        let shift = 64 - self.bit_width();
        ((bits << shift) as i64) >> shift
    }
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Variant {
    pub name: String,
    pub discriminant: u32,
    pub ty: Box<Ty>,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct CFunctionType {
    pub result: crate::ast::TypeName,
    pub parameters: Vec<(crate::ast::Access, crate::ast::TypeName)>,
    pub contracts: Vec<crate::ast::ContractPredicate>,
}
#[cfg(feature = "compiler")]
#[repr(C)]
struct VariantLayout {
    size: u64,
    alignment: u32,
}

#[repr(C)]
pub(crate) struct ArrayLayout {
    pub(crate) size: u64,
    pub(crate) stride: u64,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct FieldPlacement {
    offset: u64,
    end: u64,
    alignment: u32,
}

unsafe extern "C" {
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::place"]
    fn place_field(size: u32, alignment: u32, field_size: u32, field_alignment: u32) -> FieldPlacement;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::natural_size"]
    fn natural_record_size(size: u32, alignment: u32) -> u64;
    #[link_name = "codec.type_layout::task_wait_size"]
    fn task_wait_size(size: u32, alignment: u32, sources: usize) -> u64;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::task_completion"]
    fn task_completion_layout(size: u32, alignment: u32, header_size: u32, header_alignment: u32) -> FieldPlacement;
    #[link_name = "codec.type_layout::fixed_array"]
    pub(crate) fn fixed_array_layout(element_size: u32, alignment: u32, count: u32) -> ArrayLayout;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::tagged_variant"]
    fn tagged_variant_layout(payload_size: u32, payload_alignment: u32) -> VariantLayout;
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Ty {
    pub name: String,
    pub arguments: Vec<Ty>,
    pub values: Vec<u32>,
    pub size: u32,
    pub align: u32,
    pub components: Vec<(Scalar, u32)>,
    pub fields: Vec<(String, u32, Box<Ty>)>,
    pub view: Option<Box<Ty>>,
    pub array: Option<Box<Ty>>,
    pub enumeration: bool,
    pub result: bool,
    pub variants: Vec<Variant>,
    pub dataset: Option<Box<crate::ast::TypeName>>,
    pub cleanup: Option<String>,
    pub function: Option<Box<CFunctionType>>,
}
impl Ty {
    pub(crate) fn syntax(&self) -> crate::ast::TypeName { crate::codec::types::syntax(self) }
    pub(crate) fn task_result(&self) -> Option<&Self> {
        if self.name.starts_with("task<") { self.arguments.first() } else { None }
    }
    pub(crate) fn task(result: Self) -> Self {
        let mut ty=Self::scalar(Scalar::U64);
        ty.name=format!("task<{}>",result.name);
        ty.arguments.push(result);
        ty
    }
    pub(crate) const TASK_COMPLETION: &'static str = "__blink_task_completion";
    pub(crate) const TASK_RETURN_SOURCE: &'static str = "__blink_task_return_source";
    #[cfg(feature = "compiler")]
    pub(crate) fn task_components(&self) -> Vec<usize> {
        properties::task_components(self)
    }
    pub(crate) fn task_return_layout(components:&[usize]) -> Self {
        let mut ty=Self::unit();
        ty.name=Self::TASK_RETURN_SOURCE.into();
        ty.align=Scalar::U32.align();
        ty.size=unsafe { task_wait_size(0, ty.align, components.len()) } as u32;
        ty.components=properties::vector_slots(Scalar::U32, components.len());
        ty
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_wait_layout(&self) -> Option<Self> {
        self.task_wait_layout_for_sources(self.task_components().len())
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_wait_layout_for_sources(&self, sources: usize) -> Option<Self> {
        let size=unsafe { task_wait_size(self.size, self.align, sources) };
        let size=u32::try_from(size).ok()?;
        let mut ty=self.clone();
        ty.size=size;
        ty.components.reserve(sources);
        properties::append_linear_slots(&mut ty.components, self.size, Scalar::U32, sources);
        Some(ty)
    }
    pub const TASK_COMPLETION_STATUS:u32=0;
    pub const TASK_COMPLETION_PENDING:u32=0;
    pub const TASK_COMPLETION_SUCCESS:u32=1;
    pub const TASK_COMPLETION_FAILED:u32=2;
    pub const TASK_COMPLETION_EXTENT:u32=4;
    pub const TASK_COMPLETION_PAYLOAD:u32=8;
    #[cfg(feature = "compiler")]
    pub(crate) fn task_completion(&self) -> Option<Self> {
        self.task_wait_layout()?.task_completion_storage()
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_completion_storage(&self) -> Option<Self> {
        let header=Self::TASK_COMPLETION_PAYLOAD+Scalar::U32.size();
        let placement=unsafe { task_completion_layout(self.size, self.align, header, Scalar::U32.align()) };
        let size=u32::try_from(placement.end).ok()?;
        let payload=placement.offset as u32;
        let mut ty=Self::unit();
        ty.name=Self::TASK_COMPLETION.into();
        ty.align=placement.alignment;
        ty.size=size;
        ty.components.extend([
            (Scalar::U32,Self::TASK_COMPLETION_STATUS),
            (Scalar::U32,Self::TASK_COMPLETION_EXTENT),
            (Scalar::U32,Self::TASK_COMPLETION_PAYLOAD),
        ]);
        ty.components.extend(self.components.iter().map(|&(scalar,word)|(scalar,payload+word)));
        ty.fields.push(("result".into(),payload,Box::new(self.clone())));
        Some(ty)
    }
    pub fn task_completion_payload(&self) -> (u32,&Self) {
        let (_,offset,ty)=&self.fields[0];
        (*offset,ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn append_field_layout(&mut self, field: &Self) -> Option<u32> {
        let offset = self.place_field_layout(field)?;
        self.components.extend(field.components.iter().map(|&(scalar, word)| (scalar, offset + word)));
        Some(offset)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn place_field_layout(&mut self, field: &Self) -> Option<u32> {
        // Bound field types carry nonzero alignment.
        let placement = unsafe { place_field(self.size, self.align, field.size, field.align) };
        self.size = u32::try_from(placement.end).ok()?;
        self.align = placement.alignment;
        Some(placement.offset as u32)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn finish_record_layout(&mut self) -> Option<()> {
        let size = unsafe { natural_record_size(self.size, self.align) };
        self.size = u32::try_from(size).ok()?;
        Some(())
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_start_error(input: Self) -> Option<Self> {
        let mut ty = Self::task_start_error_layout(input)?;
        ty.fill_components();
        Some(ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_start_error_layout(input: Self) -> Option<Self> {
        let mut ty = Self::scalar(Scalar::U32);
        ty.name = format!("task_start_error<{}>", input.name);
        let offset = ty.place_field_layout(&input)?;
        ty.components.clear();
        ty.finish_record_layout()?;
        ty.fields = vec![
            ("code".into(), 0, Box::new(Self::scalar(Scalar::U32))),
            ("input".into(), offset, Box::new(input.clone())),
        ];
        ty.arguments.push(input);
        Some(ty)
    }
    // A variant, a user-owned value and a task have presence on the value itself.
    #[cfg(feature = "compiler")]
    pub(crate) fn has_owned_presence(&self) -> bool {
        self.has_variants() || self.cleanup.is_some() || self.task_result().is_some()
    }
    /// A task packet stores the ordinary ABI field, marked read when its Frame data stays owned by the caller.
    pub const TASK_READ_FIELD_PREFIX: &'static str = "read:";
    pub const TASK_BORROWED_DATASET_PREFIX: &'static str = "borrow:dataset:";
    pub const TASK_OWNED_REFERENCE_PREFIX: &'static str = "owned-reference:";

    pub fn contains_dataset(&self) -> bool {
        properties::contains(self, properties::Query::Dataset)
    }

    /// Independently present owners within a task's actual output position.
    pub fn task_output_owners(&self) -> Vec<(u32, &Self)> {
        properties::task_output_owners(self)
    }
    pub fn owns_resources(&self) -> bool {
        properties::contains(self, properties::Query::Resources)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn aggregate_len(&self) -> usize {
        if self.array.is_some() {
            self.values[0] as usize
        } else {
            self.fields.len()
        }
    }
    pub(crate) fn aggregate_part(&self, index: usize) -> (u32, &Self) {
        if let Some(element) = &self.array {
            (
                index as u32 * align_up(element.size, element.align),
                element,
            )
        } else {
            (self.fields[index].1, &self.fields[index].2)
        }
    }
    pub fn owned(payload: Self, cleanup: String) -> Self {
        Self {name:format!("owned<{},{}>",payload.name,cleanup),arguments:vec![payload.clone()],values:Vec::new(),size:payload.size,align:payload.align,components:payload.components.clone(),fields:vec![("value".into(),0,Box::new(payload))],view:None,array:None,enumeration:false,result:false,variants:Vec::new(),dataset:None,cleanup:Some(cleanup),function:None}
    }
    pub fn owned_dataset(element: crate::ast::TypeName, count: Option<u32>) -> Self {
        Self {
            name: format!(
                "dataset<{}{}>",
                crate::ast::type_name(&element),
                count.map(|v| format!(",{v}")).unwrap_or_default()
            ),
            arguments: Vec::new(),
            values: count.into_iter().collect(),
            size: 8,
            align: 4,
            components: vec![(Scalar::U32, 0), (Scalar::U32, 4)],
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: Some(Box::new(element)), cleanup: None, function: None,
        }
    }
    #[cfg(feature = "compiler")]
    pub fn result(ok: Self, error: Self) -> Option<Self> {
        let mut ty = Self::result_layout(ok, error)?;
        ty.fill_components();
        Some(ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn result_layout(ok: Self, error: Self) -> Option<Self> {
        let layout = unsafe { tagged_variant_layout(ok.size.max(error.size), ok.align.max(error.align)) };
        Some(Self::result_with_extent(ok, error, u32::try_from(layout.size).ok()?, layout.alignment))
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn result_with_extent(ok: Self, error: Self, size: u32, align: u32) -> Self {
        let name = format!("result<{},{}>", ok.name, error.name);
        let arguments = vec![ok.clone(), error.clone()];
        let variants = vec![
            Variant { name: "Ok".into(), discriminant: 0, ty: Box::new(ok) },
            Variant { name: "Err".into(), discriminant: 1, ty: Box::new(error) },
        ];
        let mut ty = Self::variant_with_extent(name, arguments, Vec::new(), Scalar::Bool, variants, size, align);
        ty.result = true;
        ty
    }
    #[cfg(feature = "compiler")]
    pub fn variant(name: String, arguments: Vec<Self>, values: Vec<u32>, tag: Scalar, variants: Vec<Variant>) -> Option<Self> {
        let mut ty = Self::variant_layout(name, arguments, values, tag, variants)?;
        ty.fill_components();
        Some(ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn variant_layout(name: String, arguments: Vec<Self>, values: Vec<u32>, tag: Scalar, variants: Vec<Variant>) -> Option<Self> {
        let (payload_size, payload_alignment) = variants.iter().fold((0, 0), |(size, align), variant| {
            (size.max(variant.ty.size), align.max(variant.ty.align))
        });
        let layout = unsafe { tagged_variant_layout(payload_size, payload_alignment) };
        Some(Self::variant_with_extent(name, arguments, values, tag, variants,
            u32::try_from(layout.size).ok()?, layout.alignment))
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn variant_with_extent(name: String, arguments: Vec<Self>, values: Vec<u32>,
        tag: Scalar, variants: Vec<Variant>, size: u32, align: u32) -> Self {
        Self {
            name, arguments, values, size, align,
            components: vec![(tag, 0)],
            fields: Vec::new(), view: None, array: None, enumeration: false, result: false,
            variants, dataset: None, cleanup: None, function: None,
        }
    }
    /// Materialize the scalar value slots along inline storage. A view already
    /// has its own slots, and its referenced storage stays in layout form.
    #[doc(hidden)]
    pub fn complete_value_layout(&mut self) {
        layout::fill_value_slots(self, true);
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn fill_components(&mut self) {
        layout::fill_value_slots(self, false);
    }

    /// Compare the referenced storage with actual storage, whose derived
    /// array, record and variant slots may already have been materialized.
    pub fn same_layout(&self, other: &Self) -> bool {
        layout::same_layout(self, other)
    }
    pub fn has_variants(&self) -> bool { !self.variants.is_empty() }
    pub(crate) fn variant_tag(&self, bits: u32) -> u32 {
        if self.components[0].0 == Scalar::Bool { u32::from(bits != 0) } else { bits }
    }
    pub(crate) fn variant_payload_offset(&self) -> u32 {
        // The four-byte tag occupies the first aligned block.
        self.align
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn zero_valid(&self)->bool { properties::zero_valid(self) }
    pub fn unit() -> Self {
        Self {
            name: "void".into(),
            arguments: Vec::new(),
            values: Vec::new(),
            size: 0,
            align: 1,
            components: Vec::new(),
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: None, cleanup: None, function: None,
        }
    }
    pub fn scalar(s: Scalar) -> Self {
        Self {
            name: s.name().into(),
            arguments: Vec::new(),
            values: Vec::new(),
            size: s.size(),
            align: s.align(),
            components: vec![(s, 0)],
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: None, cleanup: None, function: None,
        }
    }
    pub fn vector(scalar: Scalar, lanes: usize) -> Self {
        layout::intrinsic(layout::BuiltinLayout::Vector, scalar, 1, lanes)
    }
    pub fn matrix(rows: usize, columns: usize) -> Self {
        layout::intrinsic(layout::BuiltinLayout::Matrix, Scalar::F32, rows, columns)
    }
    pub fn matrix_shape(&self) -> Option<(usize, usize)> {
        let name = crate::ir::layout::Builtin::recognize(&self.name);
        (name.layout() == layout::BuiltinLayout::Matrix)
            .then_some((name.rows as usize, name.columns as usize))
    }
    pub fn builtin(name: &str) -> Option<Self> {
        Self::from_builtin(crate::ir::layout::Builtin::recognize(name))
    }
    pub(crate) fn from_builtin(builtin: layout::Builtin) -> Option<Self> {
        builtin.construct()
    }
    pub fn is_address(&self) -> bool {
        crate::ir::layout::Builtin::recognize(&self.name).kind == crate::ir::layout::Kind::Address
    }
    pub fn is_handle(&self) -> bool {
        crate::ir::layout::Builtin::recognize(&self.name).kind == crate::ir::layout::Kind::Handle
    }
    pub fn is_c_function(&self) -> bool {
        self.function.is_some()
    }
    pub fn is_numeric(&self) -> bool { properties::numeric(self) }
    pub fn contains_arrays(&self) -> bool { properties::contains(self, properties::Query::Arrays) }
    pub fn contains_views(&self) -> bool { properties::contains(self, properties::Query::Views) }
    pub fn contains_borrows(&self) -> bool { properties::contains(self, properties::Query::Borrows) }
    /// Borrow-bearing values in this layout, without following their pointees.
    #[cfg(feature = "compiler")]
    pub(crate) fn borrow_fields(&self) -> Vec<(u32, &Ty)> { properties::borrows(self) }
    /// 全部可能的view字段，仅用于类型能力；重叠载荷不同时活动。
    pub fn view_fields(&self) -> Vec<(u32, &Ty)> { crate::codec::types::view_fields(self) }
    /// 只遍历本条记录的实际活动载荷，引用子存储由其自身类型和所有者处理。
    pub fn visit_view_fields<'a>(&'a self, words:&[u32], field:impl FnMut(u32,&'a Ty))->Result<(),String> {
        crate::codec::types::visit_view_fields(self,words,field)
    }
    /// 已编译逻辑参数按真实字节位置借用同一声明字段；不改写物理根类型。
    pub fn field_layout_at(&self, offset: u32, expected: &Ty) -> Option<&Ty> {
        properties::field_layout_at(self, offset, expected)
    }
    pub fn field(&self, path: &str) -> Option<(u32, &Ty)> {self.field_in(path,None)}
    /// 与field共用声明路径，在绑定原生引用时同时选择实际活动分支。
    pub fn field_at(&self,path:&str,words:&[u32])->Option<(u32,&Ty)> {self.field_in(path,Some(words))}
    fn field_in(&self, path: &str, words: Option<&[u32]>) -> Option<(u32, &Ty)> {
        properties::field(self, path, words)
    }
}
#[derive(Clone, Debug)]
pub struct Buffer {
    pub name: String,
    pub access: Access,
    pub ty: Ty,
    pub stride: u32,
    pub count: Option<u32>,
}
#[derive(Clone, Debug)]
pub struct Uniform {
    pub name: String,
    pub ty: Ty,
    pub offset: u32,
    /// Integer component index and its allowed intervals in the scalar's ordered encoding.
    pub ranges: Vec<(usize, Vec<(Bits, Bits)>)>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum Comparison {
    Equal,
    NotEqual,
    Less,
    Greater,
    LessEqual,
    GreaterEqual,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum UnaryOp {
    FloatNegate,
    SignedNegate,
    UnsignedNegate,
    LogicalNot,
    BitNot,
    Bitcast,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C, u32)]
pub enum BinaryOp {
    FAdd,
    FSub,
    FMul,
    FDiv,
    IAdd,
    ISub = 5,
    IMul,
    Compare(Comparison) = 7,
    And,
    Or,
    Xor,
    ShiftLeft,
    ShiftRightLogical,
    ShiftRightArithmetic,
}
impl BinaryOp {
    pub fn from_source(op: &str, scalar: Scalar) -> Option<Self> {
        unsafe extern "C" {
            #[link_name = "codec.ir_dataflow::binary_op_from_source"]
            fn parse(bytes: *const u8, length: usize, floating: u8, signed: u8, out: *mut BinaryOp) -> u32;
        }
        let mut out = std::mem::MaybeUninit::<Self>::uninit();
        let ok = unsafe { parse(op.as_ptr(), op.len(), u8::from(scalar.is_float()), u8::from(scalar.is_signed()), out.as_mut_ptr()) };
        (ok != 0).then(|| unsafe { out.assume_init() })
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C, u32)]
pub enum IntegerDivisor {
    Constant(NonZeroU64),
    /// 当前控制域内已证明非零的整数 SSA 值；不得移出该证明成立的控制流。
    Value(Reg),
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum IntegerDivisionOp {
    Quotient,
    Remainder,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C, u32)]
pub enum IntegerDivisionResult {
    Quotient(Reg),
    Remainder(Reg),
    Both { quotient: Reg, remainder: Reg },
}
impl IntegerDivisionResult {
    pub fn quotient(self) -> Option<Reg> {
        match self {
            Self::Quotient(r) | Self::Both { quotient: r, .. } => Some(r),
            Self::Remainder(_) => None,
        }
    }
    pub fn remainder(self) -> Option<Reg> {
        match self {
            Self::Remainder(r) | Self::Both { remainder: r, .. } => Some(r),
            Self::Quotient(_) => None,
        }
    }
    pub fn from_parts(quotient: Option<Reg>, remainder: Option<Reg>) -> Option<Self> {
        match (quotient, remainder) {
            (Some(quotient), Some(remainder)) => Some(Self::Both {
                quotient,
                remainder,
            }),
            (Some(r), None) => Some(Self::Quotient(r)),
            (None, Some(r)) => Some(Self::Remainder(r)),
            (None, None) => None,
        }
    }
    pub fn outputs(self) -> impl Iterator<Item = (IntegerDivisionOp, Reg)> {
        self.quotient()
            .map(|r| (IntegerDivisionOp::Quotient, r))
            .into_iter()
            .chain(self.remainder().map(|r| (IntegerDivisionOp::Remainder, r)))
    }
    pub fn map(&mut self, f: &impl Fn(Reg) -> Reg) {
        match self {
            Self::Quotient(r) | Self::Remainder(r) => *r = f(*r),
            Self::Both {
                quotient,
                remainder,
            } => {
                *quotient = f(*quotient);
                *remainder = f(*remainder);
            }
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum MathOp {
    Abs,
    Floor,
    Sin,
    Cos,
    Pow,
    Exp,
    Log,
    Exp2,
    Log2,
    Sqrt,
    Min,
    Max,
    Ceil,
}
impl MathOp {
    pub fn from_source(name: &str) -> Option<Self> { crate::codec::types::SourceMath::recognize(name).operation() }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ElementStride {
    Constant(u64),
    Value([Reg; 2]),
}
#[derive(Clone, Debug)]
pub enum IndexedSource {
    Data {
        binding: usize,
        index: Reg,
    },
    View {
        address: [Reg; 2],
        index: Reg,
        stride: ElementStride,
    },
    Pointer {
        address: [Reg; 2],
        index: Reg,
        stride: u32,
        aliases: Vec<MemoryAlias>,
    },
    Tile {
        tile: usize,
        index: Reg,
    },
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum TextureReadWidth {
    Byte = 1,
    Half = 2,
    Word = 4,
}

#[derive(Clone, Copy, Debug)]
pub struct TextureSource {
    pub binding: usize,
    pub element: Option<Reg>,
    /// 普通CPU形参借用的原BufferAddress列表；绑定入口由原范围参数表提供。
    pub parameter: Option<Reg>,
}
// The sampled variants retain the dimension words in existing execution images.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum TextureBindingKind {
    Sampled2D = 2,
    Sampled3D = 3,
    Storage2D = 4,
}

#[derive(Clone, Debug)]
pub struct TextureBinding {
    pub name: String,
    pub count: Option<u32>,
    pub kind: TextureBindingKind,
    pub format: Option<crate::ast::TextureFormat>,
}
impl TextureBinding {
    pub fn writable(&self) -> bool {
        self.kind == TextureBindingKind::Storage2D
    }
    pub fn dimension(&self) -> TextureDimension {
        match self.kind {
            TextureBindingKind::Sampled2D | TextureBindingKind::Storage2D => TextureDimension::D2,
            TextureBindingKind::Sampled3D => TextureDimension::D3,
        }
    }
    pub fn elements(&self) -> u32 {
        dataflow::texture_elements(self)
    }
}
#[derive(Clone, Debug)]
pub struct Inst {
    pub kind: InstKind,
    // Semantic requirement from this operation's operand and result facts, not source provenance.
    pub(crate) float_preserve: bool,
    #[cfg(feature = "compiler")]
    pub(crate) source_site: Option<std::sync::Arc<SourceSite>>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
}
impl Inst {
    pub fn new(kind: InstKind) -> Self {
        Self { kind, float_preserve: true, #[cfg(feature = "compiler")] source_site: None, #[cfg(feature = "compiler")] generated_origin: None }
    }
    #[cfg(feature = "compiler")]
    pub fn source_site(&self) -> Option<&SourceSite> { self.source_site.as_deref() }
    #[cfg(feature = "compiler")]
    pub(crate) fn generated(kind: InstKind, origin: std::sync::Arc<GeneratedOrigin>) -> Self {
        Self { kind, float_preserve: true, source_site: None, generated_origin: Some(origin) }
    }
    #[cfg(feature = "compiler")]
    pub fn generated_origin(&self) -> Option<&GeneratedOrigin> { self.generated_origin.as_deref() }
}
#[derive(Clone, Debug)]
#[repr(u32)]
pub enum InstKind {
    /// 普通CPU调用借用原纹理绑定项或固定数组首项，不交接所有权。
    TextureBindingAddress { dst: Reg, texture: TextureSource },
    TextureSample {
        result: [Reg; 4],
        texture: TextureSource,
        coordinate: Vec<Reg>,
        lod: Reg,
    },
    TextureSize {
        result: Vec<Reg>,
        texture: TextureSource,
        level: Reg,
    },
    TextureLevels {
        dst: Reg,
        texture: TextureSource,
    },
    /// CPU采样降低阶段读取原资源描述符中的逐轴寻址位；不属于B可见指令。
    TextureAddress {
        dst: Reg,
        texture: TextureSource,
    },
    TextureFormat {
        dst: Reg,
        texture: TextureSource,
    },
    TextureRead {
        dst: Reg,
        texture: TextureSource,
        coordinate: Vec<Reg>,
        level: Reg,
        width: TextureReadWidth,
    },
    TextureFetch {
        result: [Reg; 4],
        texture: TextureSource,
        coordinate: Vec<Reg>,
        level: Reg,
    },
    LoadIndexed {
        dst: Reg,
        source: IndexedSource,
        offset: Reg,
        word: u32,
    },
    StoreIndexed {
        source: IndexedSource,
        offset: Reg,
        word: u32,
        value: Reg,
    },
    Atomic(Atomic),
    Append(Append),
    TileBarrier,
    TilePublish(Publication),
    TileCollective(TileCollective),
    TileLength(Reg),
    TileLane(Reg),
    TileLoad {
        dst: Reg,
        tile: usize,
        index: Reg,
        word: u32,
    },
    Subgroup {
        dst: Reg,
        op: SubgroupOp,
        value: Option<Reg>,
        argument: Option<Reg>,
    },
    Print {
        dst: Reg,
        value: Reg,
    },
    Call(Call),
    ViewLoad {
        dst: Reg,
        address: [Reg; 2],
        index: Reg,
        stride: ElementStride,
        word: u32,
    },
    RayQuery {
        scene: usize,
        origin: [Reg; 3],
        direction: [Reg; 3],
        minimum: Reg,
        maximum: Reg,
        cull_back_faces: Option<Reg>,
        result: RayResult,
    },
    Constant(Reg, Scalar, Bits) = 23,
    FunctionAddress(Reg, CallTarget),
    PositionAddress { dst: Reg, address: CallReference },
    /// Actual CPU BufferAddress stride; metadata only, never a payload read.
    BufferStride(Reg, usize),
    Index(Reg),
    Uniform(Reg, u32),
    LoadLocal(Reg, usize) = 29,
    StoreLocal(usize, Reg) = 30,
    LoadLocalIndexed {
        dst: Reg,
        base: usize,
        len: usize,
        index: Reg,
        word: u32,
    },
    StoreLocalIndexed {
        base: usize,
        len: usize,
        index: Reg,
        word: u32,
        value: Reg,
    },
    Load {
        dst: Reg,
        binding: usize,
        index: Reg,
        word: u32,
    },
    Store {
        binding: usize,
        index: Reg,
        word: u32,
        value: Reg,
    },
    Unary {
        dst: Reg,
        op: UnaryOp,
        a: Reg,
    },
    Binary {
        dst: Reg,
        op: BinaryOp,
        a: Reg,
        b: Reg,
    } = 36,
    IntegerDivide {
        result: IntegerDivisionResult,
        src: Reg,
        divisor: IntegerDivisor,
    },
    Cast {
        dst: Reg,
        src: Reg,
    },
    Math {
        dst: Reg,
        op: MathOp,
        args: Vec<Reg>,
    },
    Select {
        dst: Reg,
        condition: Reg,
        a: Reg,
        b: Reg,
    } = 40,
    If {
        condition: Reg,
        yes: Vec<Inst>,
        no: Vec<Inst>,
    } = 41,
    Loop {
        condition: Vec<Inst>,
        test: Reg,
        body: Vec<Inst>,
    } = 42,
    Break,
    Continue,
    // 当前静态展开函数的退出域；Exit 只离开最近的 Scope，不结束 invocation。
    Scope(Vec<Inst>),
    Exit,
    /// 将唯一拥有错误交回本普通函数的真实调用者，不退出最近的Scope。
    Raise(Reg) = 47,
    #[cfg(feature = "compiler")]
    Cleanup { slot:usize, body:Vec<Inst>, failure:Option<Box<crate::check::FailureScope>> },
    TextureStore {
        texture: TextureSource,
        coordinate: [Reg; 2],
        value: [Reg; 4],
    },
}
#[derive(Clone, Debug)]
#[repr(C, u32)]
pub enum RayResult {
    Any(Reg),
    Closest([Reg; 39]), // 基础命中、物体空间顶点、object_to_world、world_to_object。
}
impl RayResult {
    pub fn registers(&self) -> &[Reg] {
        match self {
            Self::Any(r) => std::slice::from_ref(r),
            Self::Closest(r) => r,
        }
    }
    pub fn map(&mut self, f: &impl Fn(Reg) -> Reg) {
        match self {
            Self::Any(r) => *r = f(*r),
            Self::Closest(r) => r.iter_mut().for_each(|r| *r = f(*r)),
        }
    }
}
#[derive(Clone, Debug)]
pub struct ValueCode {
    #[cfg(feature = "compiler")]
    pub(crate) entry_origin: Option<std::sync::Arc<ValueCodeEntry>>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    pub registers: Vec<Scalar>,
    pub locals: BTreeMap<usize, Ty>,
    pub code: Vec<Inst>,
    pub inputs: Vec<Reg>,
    pub outputs: Vec<Reg>,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct CustomReduction {
    pub fields: Reduction,
    pub source_ty: Ty,
    pub ty: Ty,
    pub project: Option<ValueCode>,
    pub identity: ValueCode,
    pub combine: ValueCode,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct CustomScan<R = CustomReduction> {
    pub values: R,
    pub head_word: Option<u32>,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct CustomSegmentedReduction<R = CustomReduction> {
    pub values: R,
    pub head_word: u32,
    pub count: PrefixCount,
}
unsafe extern "C" {
    #[link_name = "codec.resource_plan::collective_summary_words"]
    fn summary_words(value_bytes: u32, extra: u32) -> usize;
    #[link_name = "codec.resource_plan::custom_scan_root"]
    fn custom_scan_root(count: u32, known: u32) -> u32;
}
fn collective_summary_words(value_bytes: u32, extra: u32) -> usize {
    unsafe { summary_words(value_bytes, extra) }
}
pub trait ReductionShape {
    fn value_type(&self) -> &Ty;
    fn fields(&self) -> &Reduction;
}
impl ReductionShape for CustomReduction {
    fn value_type(&self) -> &Ty {
        &self.ty
    }
    fn fields(&self) -> &Reduction {
        &self.fields
    }
}
impl<R: ReductionShape> CustomSegmentedReduction<R> {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.values.value_type().size, 2)
    }
}
impl<R: ReductionShape> CustomScan<R> {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.values.value_type().size, u32::from(self.head_word.is_some()))
    }
    pub fn needs_root_add(&self, program: &dyn ProgramInterface) -> bool {
        let count = program.buffers()[self.values.fields().source].count;
        unsafe { custom_scan_root(count.unwrap_or_default(), u32::from(count.is_some())) != 0 }
    }
}
#[cfg(feature = "compiler")]
pub struct Kernel<S> {
    pub stage: S,
    pub invariant_end: usize,
    pub initialize_end: usize,
    pub project_end: usize,
    pub source: Vec<Reg>,
    pub projected: Vec<Reg>,
    pub initial: Vec<Reg>,
    pub left: Vec<Reg>,
    pub right: Vec<Reg>,
    pub result: Vec<Reg>,
}
#[cfg(feature = "compiler")]
pub type ReductionKernel = Kernel<Stage>;

#[cfg(feature = "compiler")]
pub(crate) type PreparedReductionKernel = Kernel<ReductionBody>;

#[cfg(feature = "compiler")]
#[derive(Default)]
pub(crate) struct ReductionBody {
    pub(crate) registers: Vec<Scalar>,
    pub(crate) locals: BTreeMap<usize, Ty>,
    pub(crate) code: Vec<Inst>,
}

#[cfg(feature = "compiler")]
#[derive(Default)]
pub(crate) struct ReductionParts {
    pub(crate) stage: ReductionBody,
    pub(crate) parts: [Vec<Inst>; 3], // identity, project, combine
    pub(crate) source: Vec<Reg>,
    pub(crate) projected: Vec<Reg>,
    pub(crate) initial: Vec<Reg>,
    pub(crate) left: Vec<Reg>,
    pub(crate) right: Vec<Reg>,
    pub(crate) result: Vec<Reg>,
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.ir_reduction::reduction_prefix_definitions"]
    fn reduction_prefix_definitions(code: dataflow::Span, ir: dataflow::Host, definitions: *mut u8);
}

#[cfg(feature = "compiler")]
fn prefix_definitions(code: &[Inst], registers: usize) -> Vec<u8> {
    let mut definitions = vec![0; registers];
    unsafe {
        reduction_prefix_definitions(dataflow::Span::slice(code), dataflow::HOST, definitions.as_mut_ptr());
    }
    definitions
}

#[cfg(feature = "compiler")]
impl ReductionKernel {
    pub(crate) fn prefix_definitions(&self) -> Vec<u8> {
        prefix_definitions(&self.stage.code[..self.invariant_end], self.stage.registers.len())
    }
}

#[cfg(feature = "compiler")]
impl CustomReduction {
    /// The original CPU and SPIR-V consumers share this B preparation.
    pub fn kernel(&self, stage: &Stage, project: bool, identity: bool) -> ReductionKernel {
        let mut inputs = Vec::new();
        let PreparedReductionKernel {
            stage: body, invariant_end, initialize_end, project_end, source, projected,
            initial, left, right, result,
        } = crate::optimize::prepare_reduction(self, project, identity, &mut inputs);
        let generated_origin = if inputs.is_empty() {
            stage.generated_origin.clone()
        } else {
            Some(std::sync::Arc::new(GeneratedOrigin {
                reason: GenerationReason::LocalReadForward,
                trigger: Some(GenerationAnchor::ReductionInputForward {
                    retained: stage.generated_origin.clone(), inputs,
                }),
            }))
        };
        let stage = Stage {
            domain: stage.domain, prefix: stage.prefix, selection: stage.selection,
            operation: stage.operation.clone(), operation_source: stage.operation_source.clone(),
            generated_origin, boundary_before: stage.boundary_before,
            registers: body.registers, locals: body.locals, code: body.code,
            reads: stage.reads.clone(), writes: stage.writes.clone(), write_regions: stage.write_regions.clone(),
            prefix_guarantees: stage.prefix_guarantees.clone(), element_guarantees: stage.element_guarantees.clone(),
            cross_access: stage.cross_access.clone(), tiles: Vec::new(),
        };
        ReductionKernel { stage, invariant_end, initialize_end, project_end, source, projected, initial, left, right, result }
    }
}

#[derive(Clone, Debug)]
#[repr(C)]
pub struct Reduction {
    pub source: usize,
    pub source_word: u32,
    pub target: usize,
    pub target_word: u32,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct ReductionSpec {
    pub fields: Reduction,
    pub ty: Ty,
    pub operator: CollectiveOperator,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct SegmentedReduction {
    pub values: ReductionSpec,
    pub head_word: u32,
    pub count: PrefixCount,
}
impl SegmentedReduction {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.values.ty.size, 2)
    }
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Scan {
    pub values: Reduction,
    pub ty: Ty,
    pub operator: CollectiveOperator,
    /// 同一不可变源记录的 bool 段起点；None 表示普通连续扫描。
    pub head_word: Option<u32>,
}
impl Scan {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.ty.size, u32::from(self.head_word.is_some()))
    }
    pub fn needs_root_add(&self, program: &dyn ProgramInterface) -> bool {
        self.head_word.is_some()
            || self.values.target_word != 0
            || program.buffers()[self.values.target].stride != self.ty.size.div_ceil(4) * 4
    }
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Compaction {
    pub source: usize,
    pub flags: usize,
    pub flag_word: u32,
    pub target: usize,
    pub count: usize,
    pub count_word: u32,
}
impl Compaction {
    pub fn scan(&self) -> Reduction {
        Reduction {
            source: self.flags,
            source_word: self.flag_word,
            target: self.target,
            target_word: 0,
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum SortOrder {
    Ascending,
    Descending,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Sorting {
    pub source: usize,
    pub keys: Vec<(u32, Scalar, SortOrder)>,
    pub target: usize,
}
#[derive(Clone, Debug)]
#[repr(C, u32)]
pub enum Operation<R = CustomReduction> {
    Map = 0,
    Reduce(ReductionSpec) = 1,
    CustomReduce(R) = 2,
    CustomScan(CustomScan<R>) = 3,
    CustomSegmentedReduce(CustomSegmentedReduction<R>) = 4,
    SegmentedReduce(SegmentedReduction) = 5,
    ScanExclusive(Scan) = 6,
    Compact(Compaction) = 7,
    StableSort(Sorting) = 8,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C)]
pub struct PrefixCount {
    pub binding: usize,
    pub word: u32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct PrefixRelation {
    pub domain: usize,
    pub domain_region: Option<(u32,u32)>,
    pub count: PrefixCount,
}
impl PrefixRelation {
    pub fn domain_layout(&self,buffers:&[Buffer])->(u32,u32){self.domain_region.unwrap_or((0,buffers[self.domain].ty.size))}
    pub fn covers(&self,required:&Self,buffers:&[Buffer])->bool {
        let(a,bytes)=self.domain_layout(buffers);let(b,needed)=required.domain_layout(buffers);
        self.domain==required.domain&&self.count==required.count&&a<=b&&u64::from(b)+u64::from(needed)<=u64::from(a)+u64::from(bytes)
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Selection {
    pub binding: usize,
    pub word: u32,
}
#[derive(Clone, Debug)]
pub struct Stage {
    pub domain: usize,
    pub prefix: Option<PrefixCount>,
    pub selection: Option<Selection>,
    pub operation: Operation,
    #[cfg(feature = "compiler")]
    pub(crate) operation_source: Option<std::sync::Arc<SourceSite>>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    pub boundary_before: bool,
    pub registers: Vec<Scalar>,
    // Key is the first logical component after this declaration; padding has no slot.
    pub locals: BTreeMap<usize, Ty>,
    pub code: Vec<Inst>,
    pub reads: Vec<usize>,
    pub writes: Vec<usize>,
    pub write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    pub prefix_guarantees: Vec<PrefixRelation>,
    pub element_guarantees: Vec<ElementFact>,
    pub cross_access: Vec<usize>,
    pub tiles: Vec<Tile>,
}
#[derive(Clone, Debug)]
pub struct Tile {
    pub source: TileSource,
    pub ty: Ty,
    pub width: u32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TileSource {
    Input { binding: usize, word: u32 },
    Published,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Publication {
    pub tile: usize,
    pub values: Vec<(u32, Reg)>,
}
/// 一次有界接纳包含预留与完整记录写入；不向源码泄露可散写票号。
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Append {
    pub accepted: Reg,
    pub target: usize,
    pub count: PrefixCount,
    pub values: Vec<(u32, Reg)>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum TileOp {
    ReduceSum,
    ScanExclusiveSum,
    ReduceMin,
    ReduceMax,
    ScanExclusiveMin,
    ScanExclusiveMax,
    ReduceBitAnd,
    ReduceBitOr,
    ReduceBitXor,
    ScanExclusiveBitAnd,
    ScanExclusiveBitOr,
    ScanExclusiveBitXor,
}
impl TileOp {
    pub fn operator(self) -> CollectiveOperator {
        unsafe extern "C" { #[link_name = "codec.ir_dataflow::tile_op_operator"] fn b_op(op: TileOp) -> CollectiveOperator; }
        unsafe { b_op(self) }
    }
    pub fn exclusive(self) -> bool {
        unsafe extern "C" { #[link_name = "codec.ir_dataflow::tile_op_exclusive"] fn b_ex(op: TileOp) -> u32; }
        unsafe { b_ex(self) != 0 }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum CollectiveOperator {
    Sum,
    Min,
    Max,
    BitAnd,
    BitOr,
    BitXor,
}
impl CollectiveOperator {
    pub fn identity(self, scalar: Scalar) -> Bits {
        unsafe extern "C" {
            #[link_name = "codec.builtin_type::collective_identity"]
            fn identity(
                operator: CollectiveOperator, width: u32, signed: u32, floating: u32,
            ) -> Bits;
        }
        unsafe { identity(self, scalar.bit_width(), u32::from(scalar.is_signed()), u32::from(scalar.is_float())) }
    }
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct TileCollective {
    pub op: TileOp,
    pub tile: usize,
    pub results: Vec<(u32, Reg)>,
}
pub(crate) mod dataflow;
pub use tile::SharedWord;
#[cfg(feature = "compiler")]
pub(crate) use tile::{PrivateSlots, TilePhase, TilePhases};
#[cfg(feature = "compiler")]
#[cfg(feature = "compiler")]
pub(crate) use tile::{PlacedTiles, PrivateSlot, TileKey};
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum SubgroupOp {
    Lane,
    Size,
    Id,
    Elect,
    Any,
    All,
    Count,
    PrefixCount,
    BroadcastFirst,
    Shuffle,
    ShuffleXor,
    ShuffleUp,
    ShuffleDown,
    Sum,
    ExclusiveSum,
    Min,
    Max,
    BitAnd,
    BitOr,
    BitXor,
    ExclusiveBitAnd,
    ExclusiveBitOr,
    ExclusiveBitXor,
}
// Decode the paired private instruction discriminants into the original enum;
// its Rust representation and the public query result remain unchanged.
const SUBGROUP_OPERATIONS: [SubgroupOp; 23] = [
    SubgroupOp::Lane, SubgroupOp::Size, SubgroupOp::Id, SubgroupOp::Elect,
    SubgroupOp::Any, SubgroupOp::All, SubgroupOp::Count, SubgroupOp::PrefixCount,
    SubgroupOp::BroadcastFirst, SubgroupOp::Shuffle, SubgroupOp::ShuffleXor,
    SubgroupOp::ShuffleUp, SubgroupOp::ShuffleDown, SubgroupOp::Sum, SubgroupOp::ExclusiveSum,
    SubgroupOp::Min, SubgroupOp::Max, SubgroupOp::BitAnd, SubgroupOp::BitOr, SubgroupOp::BitXor,
    SubgroupOp::ExclusiveBitAnd, SubgroupOp::ExclusiveBitOr, SubgroupOp::ExclusiveBitXor,
];
#[derive(Clone, Copy, Default)]
#[repr(C)]
struct SubgroupFlags {
    basic: u32, vote: u32, arithmetic: u32, ballot: u32,
    shuffle: u32, shuffle_relative: u32, extended_types: u32,
}
impl From<SubgroupFlags> for SubgroupCapabilities {
    fn from(value: SubgroupFlags) -> Self {
        Self { basic: value.basic != 0, vote: value.vote != 0, arithmetic: value.arithmetic != 0,
            ballot: value.ballot != 0, shuffle: value.shuffle != 0,
            shuffle_relative: value.shuffle_relative != 0, extended_types: value.extended_types != 0 }
    }
}
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct SubgroupCapabilities {
    pub basic: bool,
    pub vote: bool,
    pub arithmetic: bool,
    pub ballot: bool,
    pub shuffle: bool,
    pub shuffle_relative: bool,
    pub extended_types: bool,
}

const _: () = {
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};

    unsafe extern "C" {
        #[link_name = "codec.value_wire::contract_write_subgroup_capabilities"]
        fn write(value: &SubgroupCapabilities, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "codec.value_wire::contract_read_subgroup_capabilities"]
        fn read(input: contracts::Bytes, position: *mut usize, output: &mut SubgroupCapabilities) -> ReadStatus;
    }

    impl Native for SubgroupCapabilities {
        fn empty() -> Self { Self::default() }
        unsafe fn write(&self, output: Slot) {
            unsafe { write(self, output, contracts::append) }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read(bytes, position, output) }
        }
    }
    contracts::codec!(SubgroupCapabilities);
};

mod ray {
    use super::*;

    use super::dataflow::{Host, Span, HOST};

    #[repr(C)]
    struct Code { parts: [Span; 4] }

    #[repr(C)]
    struct ResultRanges { ranges: Span, start_offset: usize, end_offset: usize }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::visit_ray_results"]
        fn visit_ray_results(code: Code, ranges: ResultRanges, source: Host,
            context: *mut c_void,
            visit: unsafe extern "C" fn(*mut c_void, usize, Reg) -> u32) -> u32;
    }

    unsafe extern "C" fn forward<F: FnMut(usize, Reg) -> bool>(context: *mut c_void, group: usize, reg: Reg) -> u32 {
        u32::from(unsafe { &mut *context.cast::<F>() }(group, reg))
    }

    pub(super) fn result<F: FnMut(usize, Reg) -> bool>(
        stage: &Stage, ranges: &[std::ops::Range<usize>], visit: &mut F,
    ) -> bool {
        let spans = Code { parts: [Span::slice(&stage.code), Span::EMPTY, Span::EMPTY, Span::EMPTY] };
        let input = ResultRanges {
            ranges: Span::slice(ranges),
            start_offset: std::mem::offset_of!(std::ops::Range<usize>, start),
            end_offset: std::mem::offset_of!(std::ops::Range<usize>, end),
        };
        let status = unsafe { visit_ray_results(spans, input, HOST,
            std::ptr::from_mut(visit).cast(), forward::<F>) };
        match status {
            0 => false,
            1 => true,
            _ => panic!("ray query result range out of bounds"),
        }
    }
}

impl Stage {
    /// 对实际消费的命中字段发射设备读取；未消费的顶点和矩阵不生成读取。
    pub fn ray_result_queries(&self, range: std::ops::Range<usize>) -> BTreeSet<Reg> {
        let mut queries = BTreeSet::new();
        self.visit_ray_result_queries(&[range], &mut |_, query| { queries.insert(query); true });
        queries
    }
    fn visit_ray_result_queries(&self, ranges: &[std::ops::Range<usize>],
        visit: &mut impl FnMut(usize, Reg) -> bool) -> bool {
        ray::result(self, ranges, visit)
    }
    pub fn requires_maximal_reconvergence(&self) -> bool {
        dataflow::stage_subgroup_uses(self, true) != 0
    }
    pub fn requires_float_preserve(&self, scalar: Scalar) -> bool {
        dataflow::float_preserve(self, scalar)
    }
    pub fn has_tile_scope(&self) -> bool {
        self.has_tile_scope_for(&self.code)
    }

    fn has_tile_scope_for(&self, code: &[Inst]) -> bool {
        tile::inspect_tile_uses(code, !self.tiles.is_empty(), None)
    }
    pub fn storage_tiles(&self) -> std::collections::BTreeSet<usize> {
        let mut output = BTreeSet::new();
        tile::inspect_tile_uses(&self.code, !self.tiles.is_empty(), Some(&mut output));
        output
    }
    pub(crate) const DEFAULT_WORKGROUP_WIDTH: u32 = 64;

    pub(crate) fn tile_workgroup_width(&self) -> Option<u32> {
        self.tile_workgroup_width_for(&self.code)
    }

    pub(crate) fn tile_workgroup_width_for(&self, code: &[Inst]) -> Option<u32> {
        self.has_tile_scope_for(code).then(|| self.tiles[0].width)
    }

    pub fn workgroup_width(&self) -> u32 {
        self.tile_workgroup_width().unwrap_or(Self::DEFAULT_WORKGROUP_WIDTH)
    }
    pub fn subgroup_operations(&self) -> BTreeSet<SubgroupOp> {
        let used = dataflow::stage_subgroup_uses(self, false);
        SUBGROUP_OPERATIONS.into_iter()
            .filter(|operation| (used & (1 << *operation as u32)) != 0)
            .collect()
    }
}
impl SubgroupCapabilities {
    pub fn from_operations(ops: impl IntoIterator<Item = SubgroupOp>) -> Self {
        let used = ops.into_iter().fold(0, |used, operation| used | (1 << operation as u32));
        subgroup_flags(used)
    }
}

fn subgroup_flags(used: u32) -> SubgroupCapabilities {
    unsafe { b_subgroup_flags(used).into() }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::subgroup_flags"]
    fn b_subgroup_flags(used: u32) -> SubgroupFlags;
}

#[derive(Clone, Debug)]
pub struct Program {
    pub(crate) name: String,
    #[cfg(feature = "compiler")]
    pub(crate) source_origin: Option<SourceOrigin>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    pub(crate) target: Target,
    pub(crate) buffers: Vec<Buffer>,
    pub(crate) accelerations: Vec<String>,
    pub(crate) textures: Vec<TextureBinding>,
    pub(crate) uniforms: Vec<Uniform>,
    pub(crate) uniform_bytes: u32,
    pub(crate) native_frame: Option<u32>,
    pub(crate) source_stages: usize,
    pub(crate) stages: Vec<Stage>,
    pub(crate) imports: BTreeMap<String, Vec<u8>>,
    #[cfg(feature = "compiler")]
    pub(crate) functions: std::sync::Arc<[FunctionBody]>,
    #[cfg(feature = "compiler")]
    pub(crate) resources: Option<Box<crate::application::Resources>>,
    pub(crate) prefix_requirements: Vec<PrefixRelation>,
    pub(crate) prefix_guarantees: Vec<PrefixRelation>,
    pub(crate) element_requirements: Vec<ElementFact>,
    pub(crate) element_guarantees: Vec<ElementFact>,
    pub(crate) length_requirements: Vec<(usize, usize)>,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct ExecutionBuffers {
    pub(crate) indirect: usize,
    pub(crate) auxiliary: usize,
}
impl Program {
    pub(crate) fn write_regions(&self) -> BTreeMap<usize, BTreeSet<(u32, u32)>> {
        Self::stage_write_regions(&self.stages)
    }
    pub(crate) fn stage_write_regions(stages: &[Stage]) -> BTreeMap<usize, BTreeSet<(u32, u32)>> {
        let mut regions = BTreeMap::new();
        for stage in stages {
            for (&binding, written) in &stage.write_regions {
                regions.entry(binding).or_insert_with(BTreeSet::new).extend(written.iter().copied());
            }
        }
        regions
    }
    #[cfg(feature = "compiler")]
    pub fn source_origin(&self) -> Option<&SourceOrigin> { self.source_origin.as_ref() }
    pub fn textures(&self) -> &[TextureBinding] {
        &self.textures
    }
    pub fn texture_count(&self) -> usize {
        dataflow::texture_slots(&self.textures)
    }
    pub fn texture_offset(&self, binding: usize) -> usize {
        dataflow::texture_slots(&self.textures[..binding])
    }
    pub fn requires_ray_position_fetch(&self) -> bool {
        self.stages.iter().any(|stage|
            !stage.visit_ray_result_queries(&[6..15], &mut |_, _| false))
    }
    pub fn requires_texture_indexing(&self) -> bool {
        dataflow::texture_indexing(&self.textures)
    }
    pub fn requires_maximal_reconvergence(&self) -> bool {
        dataflow::program_subgroup_uses(&self.stages, true) != 0
    }
    pub fn subgroup_capabilities(&self) -> SubgroupCapabilities {
        subgroup_flags(dataflow::program_subgroup_uses(&self.stages, false))
    }

    /// 内部设备绑定：集合中间量与间接域参数各有一个必要槽，不占源码参数。
    pub fn indirect_buffer(&self) -> usize { self.execution_buffers().indirect }
    pub fn selection_buffer(&self) -> usize { self.indirect_buffer() + 1 }
    pub fn scan_source_buffer(&self) -> usize { self.indirect_buffer() + 2 }
    pub fn auxiliary_buffers(&self) -> usize { self.execution_buffers().auxiliary }
    pub(crate) fn execution_buffers(&self) -> ExecutionBuffers {
        dataflow::device_slots(&self.stages, self.buffers.len())
    }

    pub fn requires_sort(&self) -> bool {
        dataflow::program_sorting(&self.stages)
    }
    pub fn prefix_requirements(&self) -> &[PrefixRelation] {
        &self.prefix_requirements
    }
    pub fn prefix_guarantees(&self) -> &[PrefixRelation] {
        &self.prefix_guarantees
    }
    pub fn element_requirements(&self) -> &[ElementFact] { &self.element_requirements }
    pub fn element_guarantees(&self) -> &[ElementFact] { &self.element_guarantees }
    pub fn name(&self) -> &str {
        &self.name
    }
    pub fn target(&self) -> Target {
        self.target
    }
    pub fn buffers(&self) -> &[Buffer] {
        &self.buffers
    }
    pub fn accelerations(&self) -> &[String] {
        &self.accelerations
    }
    pub fn uniforms(&self) -> &[Uniform] {
        &self.uniforms
    }
    pub fn uniform_bytes(&self) -> u32 {
        self.uniform_bytes
    }
    pub fn stages(&self) -> &[Stage] {
        &self.stages
    }
    #[cfg(feature = "compiler")]
    pub fn describe(&self) -> String {
        query::describe_summary(self)
    }
}
pub fn align_up(n: u32, a: u32) -> u32 {
    (n + a - 1) & !(a - 1)
}

#[doc(hidden)]
pub struct TaskPayloadElements<'a> {
    pub layout: &'a Ty,
    pub data: *const u8,
    pub stride: u32,
    pub count: u32,
    pub owned: bool,
}

#[doc(hidden)]
#[derive(Debug, PartialEq, Eq)]
pub enum TaskPayloadError { OwnedStorage, CpuStorage, CrossBorrow }

#[doc(hidden)]
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TaskResultPosition {
    layout: *const Ty,
    data: *mut u8,
}

impl TaskResultPosition {
    /// # Safety
    /// The immutable Definitions that supplied the layout must still be alive.
    pub unsafe fn parts(&self) -> (&Ty, *mut u8) {
        (unsafe { &*self.layout }, self.data)
    }
}

#[doc(hidden)]
#[repr(C)]
#[derive(Default)]
pub struct TaskResultPositions {
    rows: *mut TaskResultPosition,
    count: usize,
    capacity: usize,
}

impl TaskResultPositions {
    pub fn merge(&mut self, nested: &mut Self) {
        unsafe { properties::merge_task_result_positions(self,nested); }
    }

    /// # Safety
    /// The original Definitions and recorded storage live through cleanup.
    pub unsafe fn consume(&self, consumed: impl FnMut(&Ty,*mut u8)) {
        unsafe { properties::consume_task_result_positions(self,consumed); }
    }
}

impl Drop for TaskResultPositions {
    fn drop(&mut self) { unsafe { properties::release_task_result_positions(self); } }
}

#[doc(hidden)]
#[repr(u32)]
pub enum TaskResultAction { Gather, Borrowed, Consume }

#[doc(hidden)]
pub trait TaskResultAccess {
    type Error;
    fn visit(&mut self, position: TaskResultPosition, action: TaskResultAction) -> Result<(), Self::Error>;
    fn check_cpu(&mut self, slot: usize) -> Result<(), Self::Error>;
    fn writable_base(&mut self, slot: usize) -> *mut u8;
}

#[doc(hidden)]
pub struct TaskPacket<'a> {
    pub types: &'a [Ty],
    pub input_type: usize,
    pub input: &'a [u8],
}

#[doc(hidden)]
pub trait TaskInputAccess {
    type Error;
    fn gather(&mut self, position: TaskResultPosition, shared: bool) -> Result<(), Self::Error>;
    fn lend(&mut self, slot: usize, writable: bool) -> Result<(), Self::Error>;
    fn row_base(&mut self, slot: usize, writable: bool) -> *const u8;
    fn install(&mut self) -> Result<(), Self::Error>;
}

impl TaskPacket<'_> {
    /// # Safety
    /// The input matches the generated task layout. The caller owns this
    /// storage and each resource lent by the binding through its handoff.
    pub unsafe fn bind<A: TaskInputAccess>(
        types: &[Ty], input_type: usize, input: &mut [u8], access: &mut A,
    ) -> Result<(), A::Error> {
        unsafe { properties::bind_task_inputs(types, input_type, input, access) }
    }

    /// # Safety
    /// This packet belongs to the work whose input references are being
    /// retired. Its original Definitions must stay alive during retirement.
    pub unsafe fn retire(self, consumed: impl FnMut(&Ty, *mut u8)) {
        unsafe { properties::retire_task_inputs(self, consumed) }
    }

    /// # Safety
    /// Input, output and nested positions must belong to the completed work
    /// Frame. The selected data and its layout must outlive the handoff.
    pub unsafe fn capture<A: TaskResultAccess>(
        self, output: &mut [u8], success: bool, nested: Option<&TaskResultPositions>, access: &mut A,
    ) -> Result<(), A::Error> {
        unsafe { properties::capture_task_results(self, output, success, nested, access) }
    }

    /// # Safety
    /// The generated packet and output must belong to the worker. The
    /// originating Definitions and recorded storage must live through cleanup.
    pub unsafe fn record(self, output: &[u8], positions: &mut TaskResultPositions) {
        unsafe { properties::record_task_results(self, output, positions) }
    }
}

#[doc(hidden)]
#[repr(C)]
pub struct TaskBuffers {
    allocation: *mut u8,
    input: *mut u8,
    input_bytes: usize,
    output: *mut u8,
    output_bytes: usize,
    nested: u32,
}

impl TaskBuffers {
    pub fn input_address(&self) -> *const u8 { self.input }

    pub fn output_address(&mut self) -> *mut u8 { self.output }

    pub fn input(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.input,self.input_bytes) }
    }

    pub fn input_mut(&mut self) -> &mut [u8] {
        unsafe { std::slice::from_raw_parts_mut(self.input,self.input_bytes) }
    }

    pub fn output(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.output,self.output_bytes) }
    }

    pub fn execution(&mut self) -> (&[u8],&mut [u8]) {
        // The native owner reserves separate input and output byte spans.
        unsafe {
            (std::slice::from_raw_parts(self.input,self.input_bytes),
             std::slice::from_raw_parts_mut(self.output,self.output_bytes))
        }
    }

    pub fn has_nested_completions(&self) -> bool { self.nested != 0 }

    pub fn clear_output(&mut self) {
        unsafe { properties::clear_task_storage(self.output,self.output_bytes); }
    }
}

impl Drop for TaskBuffers {
    fn drop(&mut self) { unsafe { properties::release_task_buffers(self.allocation); } }
}

impl Ty {
    #[doc(hidden)]
    pub fn matches_task_completion(&self, output: *const u8, completion: *const u8) -> bool {
        properties::matches_task_completion(self, output, completion)
    }

    /// # Safety
    /// The declared input fields are initialized at source. The output type
    /// is the generated completion layout for this packet.
    #[doc(hidden)]
    pub unsafe fn task_buffers(&self, output: &Ty, source: *const u8) -> TaskBuffers {
        unsafe { properties::create_task_buffers(self,output,source) }
    }

    /// # Safety
    /// Each source and destination record covers this type's fields and the
    /// source fields are initialized. Each record starts at the given stride.
    #[doc(hidden)]
    pub unsafe fn copy_initialized_fields(
        &self, records: usize, stride: usize, source: *const u8, target: *mut u8,
    ) {
        unsafe { properties::copy_initialized_fields(self,records,stride,stride,source,target); }
    }

    /// # Safety
    /// The source record is initialized and disjoint from all destination records.
    #[doc(hidden)]
    pub unsafe fn fill_initialized_fields(
        &self, records: usize, stride: usize, source: *const u8, target: *mut u8,
    ) {
        unsafe { properties::copy_initialized_fields(self,records,0,stride,source,target); }
    }

    /// # Safety
    /// Source fields are initialized and target has a Value slot per component.
    #[doc(hidden)]
    pub unsafe fn decode_packed_uniform(&self, source: *const c_void, target: *mut crate::resource::Value) {
        unsafe { properties::decode_packed_uniform(self,source,target); }
    }

    /// # Safety
    /// The output covers this generated task start result layout.
    #[doc(hidden)]
    pub unsafe fn clear_task_start(&self, output: *mut u8) {
        unsafe { properties::clear_task_storage(output,self.size as usize) }
    }

    /// # Safety
    /// The output is the cleared start result for this task. The payload is its
    /// owned task handle on success, or the original system error code.
    #[doc(hidden)]
    pub unsafe fn publish_task_start(&self, output: *mut u8, success: bool, payload: u64) {
        unsafe { properties::publish_task_start(self, output, success, payload) }
    }

    /// # Safety
    /// The output is the original caller-owned completion with valid extent and
    /// payload offsets. The result bytes do not overlap that completion.
    #[doc(hidden)]
    pub unsafe fn publish_task_completion(output: *mut u8, result: &[u8], error: *const c_void) {
        unsafe { properties::publish_task_completion(output, result, error) }
    }

    /// Select the active dataset handles of a task value and its CPU elements.
    ///
    /// # Safety
    /// The original layout, initialized bytes and all returned elements must
    /// stay readable during the call. The native selection is exclusive to
    /// this call and stays alive through the subsequent transfer.
    #[doc(hidden)]
    pub unsafe fn select_task_payload<'a>(
        &self,
        data: *const u8,
        selection: *mut c_void,
        shared: bool,
        consumed: impl Fn(*const u8, u32) -> bool,
        dataset: impl FnMut(usize) -> Option<TaskPayloadElements<'a>>,
    ) -> Result<(), TaskPayloadError> {
        unsafe { properties::select_task_payload(self, data, selection, shared, consumed, dataset) }
    }

    pub(crate) fn indexed_count(&self) -> Option<u32> {
        let indexed = properties::indexed_type(self);
        (!matches!(indexed.kind, properties::IndexedKind::None)).then_some(indexed.count)
    }

    pub(crate) fn indexed_element(&self) -> Option<(Self, u32)> {
        let indexed = properties::indexed_type(self);
        let element = match indexed.kind {
            properties::IndexedKind::None => return None,
            properties::IndexedKind::Array => unsafe { (&*indexed.element.cast::<Ty>()).clone() },
            properties::IndexedKind::Vector => Self::scalar(self.components[0].0),
        };
        Some((element, indexed.count))
    }
}

impl CFunctionType {

    pub(crate) fn into_syntax(self) -> crate::ast::TypeName { crate::codec::types::function_syntax(self) }

    #[cfg(feature = "compiler")]
    pub(crate) fn into_ty(self) -> Ty {
        let name=crate::codec::types::function_name(&self);
        let mut ty=Ty::scalar(Scalar::U64);
        ty.name=name;
        ty.function=Some(Box::new(self));
        ty
    }
}

pub(crate) mod query;

// Shared bootstrap.scalar_fold::BinaryOperation ABI used by folding and SPIR-V.
#[cfg(feature = "compiler")]
#[repr(u32)]
pub(crate) enum ScalarBinaryOp {
    Add,
    Subtract,
    Multiply,
    Divide,
    And,
    Or,
    Xor,
    ShiftLeft,
    ShiftRight,
    ShiftRightSigned,
    Equal,
    NotEqual,
    Less,
    Greater,
    LessEqual,
    GreaterEqual,
}

#[cfg(feature = "compiler")]
impl From<BinaryOp> for ScalarBinaryOp {
    fn from(op: BinaryOp) -> Self {
        match op {
            BinaryOp::IAdd | BinaryOp::FAdd => Self::Add,
            BinaryOp::ISub | BinaryOp::FSub => Self::Subtract,
            BinaryOp::IMul | BinaryOp::FMul => Self::Multiply,
            BinaryOp::FDiv => Self::Divide,
            BinaryOp::And => Self::And,
            BinaryOp::Or => Self::Or,
            BinaryOp::Xor => Self::Xor,
            BinaryOp::ShiftLeft => Self::ShiftLeft,
            BinaryOp::ShiftRightLogical => Self::ShiftRight,
            BinaryOp::ShiftRightArithmetic => Self::ShiftRightSigned,
            BinaryOp::Compare(comparison) => match comparison {
                Comparison::Equal => Self::Equal,
                Comparison::NotEqual => Self::NotEqual,
                Comparison::Less => Self::Less,
                Comparison::Greater => Self::Greater,
                Comparison::LessEqual => Self::LessEqual,
                Comparison::GreaterEqual => Self::GreaterEqual,
            },
        }
    }
}

#[cfg(feature = "compiler")]
pub(crate) mod rewrite {
    use super::*;
    use std::{collections::btree_map, ffi::c_void, mem::{size_of, MaybeUninit}, ptr};

    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum Kind {
        Instruction, Call, Target, Argument, DatasetBorrow, Reference, Storage,
        Indexed, Stride, Texture, AtomicOp, Alias, Effect, Division, Divisor,
        Ray = 16,
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Node { data: *mut c_void, kind: Kind }
    impl Node {
        fn of<T>(value: &mut T, kind: Kind) -> Self { Self { data: ptr::from_mut(value).cast(), kind } }
        const EMPTY: Self = Self { data: ptr::null_mut(), kind: Kind::Instruction };
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct Span { data: *mut c_void, count: usize, stride: usize }
    impl Span {
        const EMPTY: Self = Self { data: ptr::null_mut(), count: 0, stride: 0 };
        pub(crate) fn slice<T>(values: &mut [T]) -> Self {
            let count=values.len();
            Self { data: values.as_mut_ptr().cast(), count, stride: size_of::<T>() }
        }
        fn pairs(values: &mut [(u32, Reg)]) -> Self {
            let count=values.len();
            Self { data: if count==0 { ptr::null_mut() } else {
                    // Keep the full slice's provenance while selecting the pair field.
                    unsafe { ptr::addr_of_mut!((*values.as_mut_ptr()).1).cast() }
                },
                count, stride: size_of::<(u32, Reg)>() }
        }
        fn publication_pairs(values: &mut [(u32, Reg)]) -> (Self, Self) {
            let count = values.len();
            if count == 0 { return (Self::EMPTY, Self::EMPTY); }
            let base = values.as_mut_ptr();
            let stride = size_of::<(u32, Reg)>();
            // Both fields keep the provenance of the same exclusive slice.
            let (word, register) = unsafe { (ptr::addr_of_mut!((*base).0), ptr::addr_of_mut!((*base).1)) };
            (Self { data: register.cast(), count, stride }, Self { data: word.cast(), count, stride })
        }
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct View {
        tag: u32, a: *mut usize, b: *mut usize, c: *mut usize, d: *mut usize,
        first: Span, second: Span, third: Span, left: Node, right: Node, len: usize,
    }
    impl View {
        fn tag(tag: u32) -> Self {
            Self { tag, a: ptr::null_mut(), b: ptr::null_mut(), c: ptr::null_mut(), d: ptr::null_mut(),
                first: Span::EMPTY, second: Span::EMPTY, third: Span::EMPTY,
                left: Node::EMPTY, right: Node::EMPTY, len: 0 }
        }
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct Host { inspect: unsafe extern "C" fn(Node) -> View }
    pub(crate) const HOST: Host = Host { inspect };
    fn optional(value: &mut Option<usize>) -> *mut usize {
        value.as_mut().map_or(ptr::null_mut(), ptr::from_mut)
    }

    // Nodes originate in exclusive original owners, never in the read-only query
    // views. Each projection splits disjoint concrete fields once. The B caller
    // finishes using those fields before projecting the same node again; it never
    // resizes/replaces containers, retains a view, or reborrows an enclosing owner
    // while a projected child is in use. Only genuine structured blocks recurse.
    unsafe extern "C" fn inspect(node: Node) -> View {
        match node.kind {
            Kind::Instruction => instruction(unsafe { &mut *node.data.cast::<Inst>() }),
            Kind::Call => {
                let call = unsafe { &mut *node.data.cast::<Call>() };
                let mut v = View::tag(0);
                v.first = Span::slice(&mut call.arguments); v.second = Span::slice(&mut call.memory);
                v.third = Span::slice(&mut call.values); v.a = optional(&mut call.error);
                v.left = Node::of(&mut call.target, Kind::Target); v
            }
            Kind::Target => match unsafe { &mut *node.data.cast::<CallTarget>() } {
                CallTarget::External(_) => View::tag(0), CallTarget::Defined(_) => View::tag(1),
                CallTarget::Indirect(reg) => { let mut v=View::tag(2); v.a=reg; v }
            },
            Kind::Argument => match unsafe { &mut *node.data.cast::<CallArgument>() } {
                CallArgument::Value { values, dataset_borrow, .. } => {
                    let mut v=View::tag(0); v.first=Span::slice(values);
                    v.left=dataset_borrow.as_deref_mut().map_or(Node::EMPTY, |b| Node::of(b, Kind::DatasetBorrow)); v
                }
                CallArgument::Reference { address, .. } => { let mut v=View::tag(1); v.left=Node::of(address, Kind::Reference); v }
            },
            Kind::DatasetBorrow => {
                let b=unsafe { &mut *node.data.cast::<DatasetBorrow>() }; let mut v=View::tag(0);
                v.first=Span::slice(&mut b.frame); v.a=&mut b.handle; v
            }
            Kind::Reference => {
                let r=unsafe { &mut *node.data.cast::<CallReference>() }; let mut v=View::tag(0);
                v.a=optional(&mut r.offset); v.left=Node::of(&mut r.storage, Kind::Storage); v
            }
            Kind::Storage => match unsafe { &mut *node.data.cast::<CallStorage>() } {
                CallStorage::Local { base, len } => { let mut v=View::tag(0); v.a=base; v.len=*len; v }
                CallStorage::Indexed(source) => { let mut v=View::tag(1); v.left=Node::of(source, Kind::Indexed); v }
            },
            Kind::Indexed => match unsafe { &mut *node.data.cast::<IndexedSource>() } {
                IndexedSource::Data { index, .. } => { let mut v=View::tag(0); v.a=index; v }
                IndexedSource::View { address, index, stride } => {
                    let mut v=View::tag(1); v.first=Span::slice(address); v.a=index; v.left=Node::of(stride, Kind::Stride); v
                }
                IndexedSource::Pointer { address, index, aliases, .. } => {
                    let mut v=View::tag(2); v.first=Span::slice(address); v.a=index; v.second=Span::slice(aliases); v
                }
                IndexedSource::Tile { index, .. } => { let mut v=View::tag(3); v.a=index; v }
            },
            Kind::Stride => match unsafe { &mut *node.data.cast::<ElementStride>() } {
                ElementStride::Constant(_) => View::tag(0),
                ElementStride::Value(words) => { let mut v=View::tag(1); v.first=Span::slice(words); v }
            },
            Kind::Texture => {
                let t=unsafe { &mut *node.data.cast::<TextureSource>() }; let mut v=View::tag(0);
                v.a=optional(&mut t.element); v.b=optional(&mut t.parameter); v
            }
            Kind::AtomicOp => {
                let mut v=View::tag(0);
                match unsafe { &mut *node.data.cast::<AtomicOp>() } {
                    AtomicOp::Load => {}
                    AtomicOp::Store(a)|AtomicOp::Add(a)|AtomicOp::Sub(a)|AtomicOp::Exchange(a)
                    |AtomicOp::Min(a)|AtomicOp::Max(a)|AtomicOp::And(a)|AtomicOp::Or(a)|AtomicOp::Xor(a) => { v.tag=1; v.a=a; }
                    AtomicOp::CompareExchange { expected, desired, .. } => { v.tag=2; v.a=expected; v.b=desired; }
                } v
            }
            Kind::Alias | Kind::Effect | Kind::Division | Kind::Divisor | Kind::Ray => {
                unsafe extern "C" { #[link_name = "bootstrap.ir_rewrite::inspect_c_mut"] fn c_mut(node: Node) -> View; }
                unsafe { c_mut(node) }
            }
        }
    }

    fn instruction(value: &mut Inst) -> View {
        let kind = &mut value.kind;
        // InstKind's native discriminant is the original instruction tag.
        let mut v = View::tag(unsafe { ptr::from_mut(kind).cast::<u32>().read() });
        match kind {
            InstKind::TextureBindingAddress { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureSample { result, texture, coordinate, lod } => {
                v.first=Span::slice(result); v.second=Span::slice(coordinate); v.a=lod; v.left=Node::of(texture,Kind::Texture);
            }
            InstKind::TextureSize { result, texture, level } => { v.first=Span::slice(result); v.a=level; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureLevels { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureAddress { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureFormat { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureRead { dst, texture, coordinate, level, .. } => { v.a=dst; v.b=level; v.first=Span::slice(coordinate); v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureFetch { result, texture, coordinate, level } => { v.first=Span::slice(result); v.second=Span::slice(coordinate); v.a=level; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureStore { texture, coordinate, value } => {
                v.left = Node::of(texture, Kind::Texture);
                v.first = Span::slice(coordinate);
                v.second = Span::slice(value);
            }
            InstKind::LoadIndexed { dst, source, offset, .. } => { v.a=dst; v.b=offset; v.left=Node::of(source,Kind::Indexed); }
            InstKind::StoreIndexed { source, offset, value, .. } => { v.a=offset; v.b=value; v.left=Node::of(source,Kind::Indexed); }
            InstKind::Atomic(a) => { v.a=optional(&mut a.result); v.b=optional(&mut a.offset); v.left=Node::of(&mut a.target,Kind::Indexed); v.right=Node::of(&mut a.op,Kind::AtomicOp); }
            InstKind::Append(a) => { v.a=&mut a.accepted; v.first=Span::pairs(&mut a.values); }
            InstKind::TilePublish(publication) => {
                v.a = ptr::from_mut(&mut publication.tile);
                (v.first, v.second) = Span::publication_pairs(&mut publication.values);
            }
            InstKind::TileCollective(c) => { v.first=Span::pairs(&mut c.results); }
            InstKind::Subgroup { dst, value, argument, .. } => { v.a=dst; v.first=Span::slice(value.as_mut_slice()); v.second=Span::slice(argument.as_mut_slice()); }
            InstKind::Call(call) => { v.left=Node::of(call,Kind::Call); }
            InstKind::ViewLoad { dst, address, index, stride, .. } => { v.a=dst; v.b=index; v.first=Span::slice(address); v.left=Node::of(stride,Kind::Stride); }
            InstKind::RayQuery { origin, direction, minimum, maximum, cull_back_faces, result, .. } => {
                v.first=Span::slice(origin); v.second=Span::slice(direction); v.a=minimum; v.b=maximum; v.c=optional(cull_back_faces); v.left=Node::of(result,Kind::Ray);
            }
            InstKind::FunctionAddress(dst, target) => { v.a=dst; v.left=Node::of(target,Kind::Target); }
            InstKind::PositionAddress { dst, address } => { v.a=dst; v.left=Node::of(address,Kind::Reference); }
            InstKind::IntegerDivide { result, src, divisor } => { v.a=src; v.left=Node::of(divisor,Kind::Divisor); v.right=Node::of(result,Kind::Division); }
            InstKind::Math { dst, args, .. } => { v.a=dst; v.first=Span::slice(args); }
            InstKind::If { condition, yes, no } => { v.a=condition; v.first=Span::slice(yes); v.second=Span::slice(no); }
            InstKind::Loop { condition, test, body } => { v.a=test; v.first=Span::slice(condition); v.second=Span::slice(body); }
            InstKind::Scope(body) => { v.first=Span::slice(body); }
            fixed @ (
                InstKind::TileLength(_) | InstKind::TileLane(_) | InstKind::TileLoad { .. } |
                InstKind::Print { .. } | InstKind::Constant(..) | InstKind::BufferStride(..) |
                InstKind::Index(_) | InstKind::Uniform(..) | InstKind::LoadLocal(..) |
                InstKind::StoreLocal(..) | InstKind::LoadLocalIndexed { .. } |
                InstKind::StoreLocalIndexed { .. } | InstKind::Load { .. } |
                InstKind::Store { .. } | InstKind::Unary { .. } | InstKind::Binary { .. } |
                InstKind::Cast { .. } | InstKind::Select { .. } | InstKind::Raise(_)
            ) => v.left = Node::of(fixed, Kind::Instruction),
            InstKind::TileBarrier | InstKind::Break | InstKind::Continue |
            InstKind::Exit | InstKind::Cleanup { .. } => {}
        }
        v
    }

    #[repr(C)]
    struct CompactInput {
        code: dataflow::Span,
        registers: dataflow::Span,
        inputs: dataflow::Span,
        outputs: dataflow::Span,
        local_count: usize,
    }

    #[repr(C)]
    struct CompactDeclaration { present: u32, end: usize, count: usize }

    #[repr(C)]
    struct CompactHost {
        ir: dataflow::Host,
        context: *mut CompactLocals,
        declaration: *mut Ty,
        next: unsafe extern "C" fn(*mut CompactLocals, *mut Ty) -> CompactDeclaration,
        whole: unsafe extern "C" fn(*mut CompactLocals, *mut Ty, usize),
        scalar: unsafe extern "C" fn(*mut CompactLocals, *const Ty, usize, usize),
        release: unsafe extern "C" fn(*mut Ty),
        rewrite: Host,
    }

    struct CompactLocals {
        original: btree_map::IntoIter<usize, Ty>,
        output: *mut BTreeMap<usize, Ty>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ir_rewrite::compact_slots"]
        fn write_compact_slots(input: CompactInput, host: CompactHost) -> usize;
    }

    unsafe extern "C" fn take_declaration(context: *mut CompactLocals, declaration: *mut Ty) -> CompactDeclaration {
        let locals = unsafe { &mut *context };
        match locals.original.next() {
            Some((end, ty)) => {
                let count = ty.components.len();
                unsafe { declaration.write(ty); }
                CompactDeclaration { present: 1, end, count }
            }
            None => CompactDeclaration { present: 0, end: 0, count: 0 },
        }
    }

    unsafe extern "C" fn keep_declaration(context: *mut CompactLocals, declaration: *mut Ty, end: usize) {
        unsafe { (&mut *(*context).output).insert(end, declaration.read()); }
    }

    unsafe extern "C" fn keep_component(context: *mut CompactLocals, declaration: *const Ty, index: usize, end: usize) {
        let scalar = unsafe { &*declaration }.components[index].0;
        unsafe { (&mut *(*context).output).insert(end, Ty::scalar(scalar)); }
    }

    unsafe extern "C" fn release_declaration(declaration: *mut Ty) {
        unsafe { ptr::drop_in_place(declaration); }
    }

    pub(crate) fn compact_slots(
        code: &mut [Inst], registers: &mut Vec<Scalar>, locals: &mut BTreeMap<usize, Ty>,
        inputs: &mut [Reg], outputs: &mut [Reg],
    ) {
        let mut declaration = MaybeUninit::uninit();
        let input = CompactInput {
            code: dataflow::Span::mutable(code), registers: dataflow::Span::mutable(registers),
            inputs: dataflow::Span::mutable(inputs), outputs: dataflow::Span::mutable(outputs),
            local_count: locals.last_key_value().map_or(0, |(&end, _)| end),
        };
        let mut context = CompactLocals { original: std::mem::take(locals).into_iter(), output: locals };
        let host = CompactHost {
            ir: dataflow::HOST, context: &mut context, declaration: declaration.as_mut_ptr(),
            next: take_declaration, whole: keep_declaration, scalar: keep_component,
            release: release_declaration, rewrite: HOST,
        };
        // The original Rust vector contains the initialized prefix written by B.
        let kept = unsafe { write_compact_slots(input, host) };
        unsafe { registers.set_len(kept); }
    }
}

mod tile {
    //! 发布点切分块内阶段；私有值与共享 word 分别按实际消费者安排生命周期。
    use super::*;
    use std::ffi::c_void;
    #[cfg(feature = "compiler")]
    use std::collections::{BTreeMap, BTreeSet};
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub enum SharedWord {
        Input { binding: usize, word: u32 },
        Published { tile: usize, word: u32 },
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct TileKey { storage: u64, owner: usize, pub(super) byte: u32 }

    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    pub(crate) struct TileExtents {
        pub(crate) narrow: usize,
        pub(crate) wide: usize,
    }

    #[cfg(feature = "compiler")]
    #[derive(Default)]
    pub(crate) struct PlacedTiles {
        pub(crate) words: dataflow::TileLayout,
        pub(crate) extents: TileExtents,
    }

    #[cfg(feature = "compiler")]
    pub(crate) struct TileLayout { data: *mut dataflow::TilePlacedWord, count: usize }
    #[cfg(feature = "compiler")]
    impl Default for TileLayout { fn default() -> Self { Self { data: std::ptr::null_mut(), count: 0 } } }
    #[cfg(feature = "compiler")]
    impl std::ops::Deref for TileLayout {
        type Target = [dataflow::TilePlacedWord];
        fn deref(&self) -> &[dataflow::TilePlacedWord] { if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.data, self.count) } } }
    }
    #[cfg(feature = "compiler")]
    impl std::ops::DerefMut for TileLayout {
        fn deref_mut(&mut self) -> &mut [dataflow::TilePlacedWord] { if self.count == 0 { &mut [] } else { unsafe { std::slice::from_raw_parts_mut(self.data, self.count) } } }
    }
    #[cfg(feature = "compiler")]
    impl Drop for TileLayout { fn drop(&mut self) { unsafe { release_placed_words(self.data.cast()); } } }

    #[cfg(feature = "compiler")]
    pub(crate) struct TileUses { data: *mut dataflow::TileUse, count: usize }
    #[cfg(feature = "compiler")]
    impl Default for TileUses { fn default() -> Self { Self { data: std::ptr::null_mut(), count: 0 } } }
    #[cfg(feature = "compiler")]
    impl std::ops::Deref for TileUses {
        type Target = [dataflow::TileUse];
        fn deref(&self) -> &[dataflow::TileUse] { if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.data, self.count) } } }
    }
    #[cfg(feature = "compiler")]
    impl std::ops::DerefMut for TileUses {
        fn deref_mut(&mut self) -> &mut [dataflow::TileUse] { if self.count == 0 { &mut [] } else { unsafe { std::slice::from_raw_parts_mut(self.data, self.count) } } }
    }
    #[cfg(feature = "compiler")]
    impl Drop for TileUses { fn drop(&mut self) { unsafe { release_tile_uses(self.data.cast()); } } }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileLayoutResult { extents: TileExtents, words: *mut dataflow::TilePlacedWord, count: usize }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileLayoutInput {
        tiles: dataflow::Span,
        groups: dataflow::Span,
        publication_phases: dataflow::Span,
        uses: *mut dataflow::TileUse,
        use_count: usize,
        wide: u32,
        publish: u32,
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.stage_fusion::place_tile"]
        fn place_tile(input: TileLayoutInput, ir: dataflow::Host) -> TileLayoutResult;
        #[link_name = "bootstrap.stage_fusion::release_placed_words"]
        fn release_placed_words(words: *mut c_void);
    }


    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(u64)]
    pub(crate) enum PrivateSlot {
        Register(Reg),
        Local(usize),
    }
    #[cfg(feature = "compiler")]
    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct TilePhase {
        pub code: dataflow::Span,
        pub step: dataflow::Node,
        pub live_in: dataflow::Span,
        pub saved: dataflow::Span,
    }

    #[cfg(feature = "compiler")]
    pub(crate) struct TilePhases<'code> {
        pub(crate) rows: dataflow::Span,
        code: std::marker::PhantomData<&'code [Inst]>,
    }

    #[cfg(feature = "compiler")]
    impl<'code> TilePhases<'code> {
        pub(crate) fn empty() -> Self {
            Self { rows: dataflow::Span::EMPTY, code: std::marker::PhantomData }
        }

        pub(crate) fn from_code(code: &'code [Inst]) -> Self {
            let rows = unsafe { build_tile_phases(dataflow::Span::slice(code), dataflow::HOST) };
            Self { rows, code: std::marker::PhantomData }
        }

        pub(crate) fn len(&self) -> usize { self.rows.count }

        pub(crate) fn phase(&self, index: usize) -> TilePhase {
            (unsafe { self.rows.as_slice::<TilePhase>() })[index]
        }
    }

    #[cfg(feature = "compiler")]
    impl Drop for TilePhases<'_> {
        fn drop(&mut self) { unsafe { release_tile_phase_rows(self.rows) } }
    }

    #[cfg(feature = "compiler")]
    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct PrivateSlots {
        records: *mut c_void,
        root: usize,
        count: usize,
        capacity: usize,
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.private_slots::private_slots_insert"]
        fn insert_private_slot(slots: &mut PrivateSlots, key: PrivateSlot);
        #[link_name = "bootstrap.private_slots::private_slots_clear"]
        fn clear_private_slots(slots: &mut PrivateSlots);
        #[link_name = "bootstrap.tile_liveness::build_tile_phases"]
        fn build_tile_phases(code: dataflow::Span, ir: dataflow::Host) -> dataflow::Span;
        #[link_name = "bootstrap.tile_liveness::release_tile_phase_rows"]
        fn release_tile_phase_rows(phases: dataflow::Span);
    }

    #[cfg(feature = "compiler")]
    impl PrivateSlots {
        pub(crate) fn insert(&mut self, slot: PrivateSlot) {
            unsafe { insert_private_slot(self, slot) }
        }

    }

    #[cfg(feature = "compiler")]
    impl FromIterator<PrivateSlot> for PrivateSlots {
        fn from_iter<T: IntoIterator<Item = PrivateSlot>>(source: T) -> Self {
            let mut slots = Self::default();
            for slot in source { slots.insert(slot); }
            slots
        }
    }

    #[cfg(feature = "compiler")]
    impl Drop for PrivateSlots {
        fn drop(&mut self) { unsafe { clear_private_slots(self) } }
    }

    #[cfg(feature = "compiler")]
    impl PrivateSlot {
        pub(crate) fn scalar<'a>(
            self, registers: &'a [Scalar], locals: &'a BTreeMap<usize, Ty>,
        ) -> &'a Scalar {
            match self {
                Self::Register(reg) => &registers[reg],
                Self::Local(slot) => {
                    let (end, ty) = locals.range(slot + 1..).next().unwrap();
                    &ty.components[slot + ty.components.len() - end].0
                }
            }
        }
    }

    #[repr(C)]
    struct StorageHost {
        tiles: dataflow::Span,
        registers: dataflow::Span,
        fields: dataflow::Host,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(super) struct TileGroup {
        storage: u64,
        owner: usize,
        first: u32,
        end: u32,
    }

    type StorageRead = unsafe extern "C" fn(*mut c_void, u64, usize, u32, i64);

    #[repr(C)]
    struct StorageOutput {
        context: *mut c_void,
        read: StorageRead,
        publication_phases: *mut i64,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileUsageInput {
        code: dataflow::Span,
        source: StorageHost,
        publication_phases: *mut i64,
        first_phase: i64,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileUsageResult { storage: StorageFacts, uses: *mut dataflow::TileUse, count: usize }

    #[repr(C)]
    struct StorageFacts { _preserve: u32, groups: *const TileGroup, group_count: usize }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::storage_facts"]
        fn b_storage_facts(code: dataflow::Span, host: StorageHost, phase: i64, output: StorageOutput) -> StorageFacts;
        #[cfg(feature = "compiler")]
        #[link_name = "codec.type_layout::release_tile_groups"]
        fn release_tile_groups(groups: *const c_void);
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.stage_fusion::collect_tile_usage"]
        fn b_collect_tile_usage(input: TileUsageInput) -> TileUsageResult;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.stage_fusion::release_tile_uses"]
        fn release_tile_uses(uses: *mut c_void);
    }

    fn storage_host(stage: &Stage) -> StorageHost {
        StorageHost {
            tiles: dataflow::Span::slice(&stage.tiles),
            registers: dataflow::Span::slice(&stage.registers),
            fields: dataflow::HOST,
        }
    }

    #[cfg(feature = "compiler")]
    fn storage_usage(stage: &Stage, phases: &mut [i64]) -> (TileUses, *const TileGroup, usize) {
        let input = TileUsageInput {
            code: dataflow::Span::slice(&stage.code), source: storage_host(stage),
            publication_phases: phases.as_mut_ptr(), first_phase: 0,
        };
        let result = unsafe { b_collect_tile_usage(input) };
        (TileUses { data: result.uses, count: result.count }, result.storage.groups, result.storage.group_count)
    }

    impl Tile {
        pub(crate) fn shared_word(&self, tile: usize, word: u32) -> SharedWord {
            match self.source {
                TileSource::Input {
                    binding,
                    word: base,
                } => SharedWord::Input {
                    binding,
                    word: base + word,
                },
                TileSource::Published => SharedWord::Published { tile, word },
            }
        }
    }
    impl Stage {
        pub fn storage_words(&self) -> BTreeSet<SharedWord> {
            let mut words = BTreeSet::new();
            if !self.tiles.is_empty() {
                unsafe extern "C" fn read(context: *mut c_void, storage: u64, owner: usize, word: u32, _phase: i64) {
                    let words = unsafe { &mut *context.cast::<BTreeSet<SharedWord>>() };
                    words.insert(if storage == 0 {
                        SharedWord::Input { binding: owner, word }
                    } else {
                        SharedWord::Published { tile: owner, word }
                    });
                }
                let output = StorageOutput {
                    context: std::ptr::from_mut(&mut words).cast(), read,
                    publication_phases: std::ptr::null_mut(),
                };
                unsafe { b_storage_facts(dataflow::Span::slice(&self.code), storage_host(self), -1, output); }
            }
            words
        }

        pub fn shared_word(&self, tile: usize, word: u32) -> SharedWord {
            self.tiles[tile].shared_word(tile, word)
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn tile_phases(&self) -> TilePhases<'_> {
            TilePhases::from_code(&self.code)
        }
        // (实际单元类型，所属类型平面的槽，单元内字节)；CPU继续使用原u32字流。
        #[cfg(feature = "compiler")]
        pub(crate) fn tile_layout(
            &self, wide: bool,
        ) -> (PlacedTiles, dataflow::InputFragments, dataflow::TileUses) {
            self.place_tile_layout(wide, true)
        }

        #[cfg(feature = "compiler")]
        fn place_tile_layout(
            &self, wide: bool, publish: bool,
        ) -> (PlacedTiles, dataflow::InputFragments, dataflow::TileUses) {
            if self.tiles.is_empty() {
                return (PlacedTiles::default(), dataflow::InputFragments::default(), dataflow::TileUses::default());
            }
            let mut publication_phases = vec![-1i64; self.tiles.len()];
            let (mut uses, group_ptr, group_count) = storage_usage(self, &mut publication_phases);
            let groups = if group_count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(group_ptr, group_count) } };
            // Vulkan normalizes the layout input to cells after the exact reads are consumed.
            let inputs = if publish { dataflow::input_fragments(self, &uses) } else { dataflow::InputFragments::default() };
            let input = TileLayoutInput {
                tiles: dataflow::Span::slice(&self.tiles), groups: dataflow::Span::slice(groups),
                publication_phases: dataflow::Span::slice(&publication_phases),
                uses: uses.as_mut_ptr(), use_count: uses.len(), wide: u32::from(wide), publish: u32::from(publish),
            };
            let result = unsafe { place_tile(input, dataflow::HOST) };
            unsafe { release_tile_groups(group_ptr.cast()); }
            (PlacedTiles { words: TileLayout { data: result.words, count: result.count }, extents: result.extents }, inputs, uses)
        }


        #[cfg(feature = "compiler")]
        pub fn tile_data_bytes(&self) -> u64 {
            self.tile_data_bytes_for(self.workgroup_width())
        }
        #[cfg(feature = "compiler")]
        pub(super) fn tile_data_bytes_for(&self, width: u32) -> u64 {
            let words = self.place_tile_layout(false, false).0.extents.narrow;
            words as u64 * u64::from(width) * 4
        }
        pub fn tile_scratch_bytes(&self) -> u64 {
            // A stage with a contributing collective uses the original tile width.
            let width = self.tiles.first().map_or(Self::DEFAULT_WORKGROUP_WIDTH, |tile| tile.width);
            self.tile_scratch_bytes_for(width)
        }
        pub(super) fn tile_scratch_bytes_for(&self, width: u32) -> u64 {
            unsafe {
                tile_scratch_bytes(width, dataflow::Span::slice(&self.code),
                    dataflow::Span::slice(&self.registers), dataflow::HOST)
            }
        }
        #[cfg(feature = "compiler")]
        pub fn tile_bytes(&self) -> u64 {
            let width = self.workgroup_width();
            self.tile_data_bytes_for(width) + self.tile_scratch_bytes_for(width)
        }
    }

    pub(super) fn inspect_tile_uses(code: &[Inst], has_tiles: bool, output: Option<&mut BTreeSet<usize>>) -> bool {
        let output = output.map_or(std::ptr::null_mut(), |set| std::ptr::from_mut(set).cast());
        // Both the original code and the optional set are lent through this synchronous query.
        unsafe { b_tile_uses(dataflow::Span::slice(code), u32::from(has_tiles), dataflow::HOST, output, include_tile) != 0 }
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::tile_uses"]
        fn b_tile_uses(code: dataflow::Span, has_tiles: u32, host: dataflow::Host, output: *mut c_void,
            include: unsafe extern "C" fn(*mut c_void, usize)) -> u32;
    }

    unsafe extern "C" fn include_tile(output: *mut c_void, tile: usize) {
        unsafe { &mut *output.cast::<BTreeSet<usize>>() }.insert(tile);
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::tile_scratch_bytes"]
        fn tile_scratch_bytes(width: u32, code: dataflow::Span, registers: dataflow::Span,
            host: dataflow::Host) -> u64;
    }
}
