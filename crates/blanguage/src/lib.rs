//! BLanguage .h/.b 前端、类型和访问检查、并行 IR 与原生代码生成。
#[cfg(feature = "compiler")]
pub mod application;
pub mod ast;
#[cfg(feature = "compiler")]
mod syntax;
#[cfg(feature = "compiler")]
pub mod build;
#[cfg(feature = "compiler")]
pub mod compiler;
#[cfg(feature = "compiler")]
pub use compiler::{Compiler, Processor};
#[cfg(feature = "compiler")]
mod check;
#[cfg(feature = "compiler")]
pub mod dll {
    pub use crate::application::dll::{build, compile_object};
    pub(crate) use crate::application::dll::compile_in;
}
#[cfg(feature = "compiler")]
#[path = "function_types/c_function.rs"]
mod c_function;
#[cfg(feature = "compiler")]
mod generics;
pub mod ir;
mod json;
#[cfg(feature = "compiler")]
pub(crate) use frontend::declarations as names;
#[cfg(feature = "linker")]
pub mod linker;
#[cfg(feature = "compiler")]
pub mod module {
    //! Compiled module interfaces and the native module compiler.
    pub use crate::build::{Module, compile_native_module as compile};
    pub use crate::object::CompiledInterface;
    pub(crate) use crate::{check::ContractBuild, codec, object::Requirement};
    pub(crate) use crate::build::{ModuleCode, ModuleCodeBuild, ModuleContract};
    pub(crate) use crate::frontend::declarations::{
        CompiledProviders as Imports, ContractDefinitions, ContractSlot, ContractTable, Imported,
        ModuleInterface, PublishedContracts, domain_symbol,
    };
}
pub mod native;
#[cfg(feature = "linker")]
pub mod object;
#[cfg(feature = "compiler")]
mod optimize;
#[cfg(feature = "compiler")]
pub(crate) use syntax::parser;
#[cfg(feature = "compiler")]
pub(crate) use compiler::parallel;
pub mod resource;
pub mod spirv {
    //! SPIR-V编译入口与已编译GPU映像。
    mod image {
        //! 已编译GPU映像及页绑定ABI；编译器与执行器消费同一份表示。
        use crate::ir::{ExecutionPlan, dataflow::{self, Node}};
        use std::{ffi::c_void, ptr};

        /// GPU 存储页的最大字节数；每页只容纳完整记录，页表使用 64 位设备地址。
        pub const PAGE_BYTES: u32 = 256 * 1024 * 1024;
        /// 页表绑定头为页数组地址、物理stride和字段offset；GPU view仍指向页数组。
        pub const BINDING_BYTES: u32 = 16;

        /// u32 元素域按 64 路分组递归至单组所需的最大层数。
        pub const PREFIX_LEVELS: usize = u32::BITS.div_ceil(6) as usize;

        #[derive(Clone, Debug)]
        pub struct ShaderCode {
            pub words: Vec<u32>,
            pub ranks: bool,
        }
        #[derive(Clone, Debug)]
        pub struct StageCode {
            pub main: Vec<u32>,
            pub tail: Option<Vec<u32>>,
            pub scan_add: Option<Vec<u32>>,
            pub finish: Option<(String, Vec<u32>)>,
            pub dispatch: Option<Vec<u32>>,
            pub selector: Option<Vec<u32>>,
            /// Original sort or single-group segmented entries, followed by the
            /// terminal scan alternatives that the stage's physical shape can use.
            pub additional: Option<Vec<ShaderCode>>,
        }

        pub const SCAN_WIDTH: u32 = 64;
        /// Vulkan dispatch dimensions followed by one shader-side element count.
        pub const DISPATCH_RECORD_BYTES: usize = 16;
        /// Byte offset of the histogram or the selected domain in a preparation pipeline.
        pub const DISPATCH_CONTINUATION_SPEC_ID: u32 = 0;

        pub fn sort_histogram_count(count: u32) -> u32 {
            unsafe { histogram_count(count, SCAN_WIDTH) }
        }

        #[derive(Clone, Copy)]
        #[repr(C)]
        struct ScanShape {
            operation: u32,
            selected: u32,
            count: u32,
            fixed: u32,
            width: u32,
        }

        #[repr(C)]
        struct StageScan { shape: ScanShape, sort_keys: usize }

        #[repr(C)]
        pub(super) struct ShaderWords { data: *const u32, count: usize }

        impl ShaderWords {
            const ABSENT: Self = Self { data: ptr::null(), count: 0 };
        }

        impl From<&[u32]> for ShaderWords {
            fn from(words: &[u32]) -> Self { Self { data: words.as_ptr(), count: words.len() } }
        }

        #[repr(C)]
        pub(super) struct StageShaders {
            shape: ScanShape,
            sort_keys: usize,
            additional_count: usize,
            main: ShaderWords,
            tail: ShaderWords,
            selector: ShaderWords,
            binding: u32,
        }

        #[allow(dead_code)] // Returned by the B entry query.
        #[repr(u32)]
        enum TerminalKind { Absent, Canonical, Alternate }

        #[repr(C)]
        struct TerminalEntry { index: usize, kind: TerminalKind }

        #[repr(C)]
        struct AdditionalEntries {
            sort: usize,
            single_group: usize,
            root: TerminalEntry,
            tail: TerminalEntry,
        }

        unsafe extern "C" {
            #[link_name = "spirv.scan_roles::stage_scan"]
            fn stage_scan(operation: Node, selected: u32, count: u32, fixed: u32, host: dataflow::Host) -> StageScan;
            #[link_name = "spirv.scan_roles::histogram_count"]
            fn histogram_count(count: u32, width: u32) -> u32;
            #[link_name = "spirv.scan_roles::additional_entries"]
            fn additional_entries(input: StageShaders, context: *const c_void,
                additional: unsafe extern "C" fn(*const c_void, usize) -> ShaderWords) -> AdditionalEntries;
        }

        unsafe extern "C" fn additional_words(context: *const c_void, index: usize) -> ShaderWords {
            let shaders = unsafe { *context.cast::<&[ShaderCode]>() };
            shaders[index].words.as_slice().into()
        }

        pub enum TerminalScan<'a> {
            Canonical,
            Alternate(&'a ShaderCode),
        }

        pub struct AdditionalShaders<'a> {
            pub sort: &'a [ShaderCode],
            pub segmented_single_group: Option<&'a ShaderCode>,
            /// Exclusive scan of the original records and of an upper level, respectively.
            pub terminal_scans: [Option<TerminalScan<'a>>; 2],
        }

        impl StageCode {
            pub(super) fn additional_input(
                &self, plan: &ExecutionPlan, stage: &crate::ir::ExecutionStage,
            ) -> (StageShaders, &[ShaderCode]) {
                let shaders = self.additional.as_deref().unwrap_or_default();
                let count = plan.buffers()[stage.domain].count;
                let scan = unsafe {
                    stage_scan(Node::runtime_operation(&stage.operation), u32::from(stage.selection.is_some()),
                        count.unwrap_or(0), u32::from(count.is_some()), dataflow::HOST)
                };
                let input = StageShaders {
                    shape: scan.shape,
                    sort_keys: scan.sort_keys,
                    additional_count: shaders.len(),
                    main: self.main.as_slice().into(),
                    tail: self.tail.as_deref().map_or(ShaderWords::ABSENT, ShaderWords::from),
                    selector: self.selector.as_deref().map_or(ShaderWords::ABSENT, ShaderWords::from),
                    binding: (plan.buffers().len() + plan.accelerations().len() + plan.textures().len()) as u32,
                };
                (input, shaders)
            }

            pub fn additional_shaders(&self, plan: &ExecutionPlan, stage: &crate::ir::ExecutionStage) -> AdditionalShaders<'_> {
                let (input, shaders) = self.additional_input(plan, stage);
                let entries = unsafe { additional_entries(input, ptr::from_ref(&shaders).cast(), additional_words) };
                AdditionalShaders {
                    sort: &shaders[..entries.sort],
                    segmented_single_group: shaders.get(entries.single_group),
                    terminal_scans: [entries.root, entries.tail].map(|entry| match entry.kind {
                        TerminalKind::Absent => None,
                        TerminalKind::Canonical => Some(TerminalScan::Canonical),
                        TerminalKind::Alternate => Some(TerminalScan::Alternate(&shaders[entry.index])),
                    }),
                }
            }
        }

        #[derive(Clone, Debug)]
        pub struct ProgramImage<P> {
            program: std::sync::Arc<ExecutionPlan>,
            marker: std::marker::PhantomData<fn() -> P>,
            stages: Vec<StageCode>,
        }
        impl<P> ProgramImage<P> {
            /// # Safety
            /// The original image must satisfy the entry requirements of `Q`.
            pub(crate) unsafe fn with_entry_type<Q>(self) -> ProgramImage<Q> {
                let Self { program, marker: _, stages } = self;
                ProgramImage { program, marker: std::marker::PhantomData, stages }
            }

            /// 恢复本版本编译器输出的 SPIR-V 与执行布局。
            ///
            /// # Safety
            /// 必须来自本版本编译器的同一个 P 入口，包含完整未修改的 Shader、
            /// 调度、设备需求及前缀关系；不得由宿主输入构造或伪造条件模板的证明。
            #[doc(hidden)]
            pub unsafe fn from_compiler_output(program: impl Into<std::sync::Arc<ExecutionPlan>>, stages: Vec<StageCode>) -> Self {
                Self {
                    program: program.into(),
                    stages,
                    marker: std::marker::PhantomData,
                }
            }
            pub fn program(&self) -> &ExecutionPlan {
                &self.program
            }
            pub fn shared_program(&self) -> std::sync::Arc<ExecutionPlan> {
                self.program.clone()
            }
            pub fn stages(&self) -> &[StageCode] {
                &self.stages
            }
            pub fn into_parts(self) -> (std::sync::Arc<ExecutionPlan>, Vec<StageCode>) {
                (self.program, self.stages)
            }
        }
    }
    pub use image::*;
    #[cfg(feature = "compiler")]
    pub(crate) mod program {
        use super::*;
        use crate::ir::*;
        use crate::ir::dataflow::{self, Node, ShaderInstructions, Span};
        use crate::ir::{ScalarBinaryOp, layout::ScalarCode};
        use std::{collections::BTreeMap, ffi::c_void, ops::Deref, ptr};

        #[derive(Clone, Copy, PartialEq, Eq)]
        pub enum Pass {
            Main,
            ReductionTail,
            ScanTail,
            ScanAdd,
            ScanRootAdd,
            SegmentedSingleGroup,
            CompactScatter,
            SelectionArguments,
            SelectionScan,
            SelectionScatter,
            SortHistogram(u32),
            SortScatter(u32),
            SortKey(usize),
            SortScan,
            SortGather,
            DispatchArguments(PrefixCount),
        }
        #[derive(Clone, Copy, PartialEq, Eq)]
        #[repr(u32)]
        enum EntryPass {
            Main, ReductionTail, ScanTail, ScanAdd, ScanRootAdd, SegmentedSingleGroup,
            CompactScatter, SelectionArguments, SelectionScan, SelectionScatter,
            SortHistogram, SortScatter, SortKey, SortScan, SortGather, DispatchArguments,
        }

        #[derive(Clone, Copy)]
        #[repr(C)]
        struct ShaderPass {
            kind: EntryPass,
            numeric: u32,
            parameter: usize,
            word: u32,
            arguments: u32,
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.spirv_envelope::shader_pass"]
            fn shader_pass(kind: EntryPass, parameter: usize, word: u32) -> ShaderPass;
        }

        #[derive(Clone, Copy)]
        #[repr(C)]
        struct StageRoute {
            operation: u32,
            summary_words: u32,
            root_add: u32,
            sort_keys: usize,
        }

        #[allow(dead_code)] // Produced by the B stage entry.
        #[repr(u32)]
        enum GpuStageStatus { Ready, CpuProgram, PageWidth }

        impl GpuStageStatus {
            fn into_result(self) -> Result<(), &'static str> {
                match self {
                    Self::Ready => Ok(()),
                    Self::CpuProgram => Err("CPU 专属程序不能提交给 GPU"),
                    Self::PageWidth => Err("GPU 页寻址要求单条记录能容纳于一个物理页"),
                }
            }
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.spirv_stage::stage_route"]
            fn stage_route(operation: Node, buffers: Span, host: dataflow::Host) -> StageRoute;
            #[link_name = "bootstrap.spirv_stage::gpu_stage_status"]
            fn gpu_stage_status(buffers: Span, stages: usize, page_bytes: u32, cpu: u32, host: dataflow::Host) -> GpuStageStatus;
        }

        fn program_status(program: &Program, cpu: u32) -> Result<(), &'static str> {
            unsafe { gpu_stage_status(Span::slice(&program.buffers), program.stages().len(), PAGE_BYTES, cpu, dataflow::HOST) }
                .into_result()
        }

        #[repr(u32)]
        enum TextureImageFormat { Sampled = 0, Rgba32f = 1, Rgba8 = 4, UnsupportedStorage = u32::MAX }

        #[repr(C)]
        struct TextureDeclaration {
            dimensions: u32,
            arrayed: u32,
            length: u32,
            image_format: TextureImageFormat,
        }

        unsafe extern "C" fn texture_declaration(
            textures: *const std::ffi::c_void, index: usize,
        ) -> TextureDeclaration {
            let texture = unsafe { &*textures.cast::<TextureBinding>().add(index) };
            use crate::ast::TextureFormat;
            let image_format = match (texture.kind, texture.format) {
                (TextureBindingKind::Sampled2D | TextureBindingKind::Sampled3D, _) => TextureImageFormat::Sampled,
                (TextureBindingKind::Storage2D, Some(TextureFormat::Rgba32Float)) => TextureImageFormat::Rgba32f,
                (TextureBindingKind::Storage2D, Some(TextureFormat::Rgba8Unorm)) => TextureImageFormat::Rgba8,
                (TextureBindingKind::Storage2D, _) => TextureImageFormat::UnsupportedStorage,
            };
            TextureDeclaration {
                dimensions: texture.dimension().components() as u32,
                arrayed: u32::from(texture.count.is_some()),
                length: texture.count.unwrap_or(0),
                image_format,
            }
        }

        #[repr(u32)]
        #[allow(dead_code)] // Returned by the B shader assembler.
        enum ShaderFailure {
            None,
            Print,
            CpuCall,
            CpuTexture,
            CpuAddress,
            CpuFunction,
            FloatMath,
            AtomicAddress,
            SortPass,
            SegmentedPass,
            SharedLength,
            StorageImageFormat,
        }

        impl ShaderFailure {
            fn message(&self) -> Option<&'static str> {
                Some(match self {
                    Self::None => return None,
                    Self::Print => "GPU 后端不能执行 CPU 标准输出",
                    Self::CpuCall => "GPU 后端不能执行普通 CPU ABI 调用或其函数退出",
                    Self::CpuTexture => "CPU纹理降低指令不能进入SPIR-V",
                    Self::CpuAddress => "CPU原生位置地址不能在GPU内核中使用",
                    Self::AtomicAddress => "GPU原子不能使用CPU原生地址",
                    Self::CpuFunction => "CPU函数符号地址不能在GPU内核中生成",
                    Self::SortPass => "排序操作不支持该代码生成阶段",
                    Self::SegmentedPass => "分段扫描不支持该代码生成阶段",
                    Self::StorageImageFormat => "当前 GPU 存储图像支持 rgba32_float 或 rgba8_unorm",
                    Self::SharedLength => "tile 共享数组超过 SPIR-V 长度范围",
                    Self::FloatMath => "GPU f64 超越函数尚未实现；GLSL.std.450 对应指令不接受64位浮点，不能隐式降低精度",
                })
            }
        }

        unsafe extern "C" fn value_scalar(context: *const std::ffi::c_void, register: Reg) -> ScalarCode {
            unsafe { *context.cast::<Scalar>().add(register) }.into()
        }

        unsafe extern "C" fn value_binary(op: *const BinaryOp) -> ScalarBinaryOp {
            unsafe { (*op).into() }
        }

        #[repr(C)]
        #[derive(Clone, Copy)]
        struct TextureSampling {
            bindings: *const std::ffi::c_void,
            offsets: *const usize,
            used: *mut u8,
            declaration: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TextureDeclaration,
        }

        #[repr(C)]
        struct FunctionLocal {
            end: usize,
            ty: Node,
        }

        type FunctionStorageContext = *mut std::ffi::c_void;

        #[repr(C)]
        struct FunctionStorageHost {
            context: FunctionStorageContext,
            ir: dataflow::Host,
            local_type: unsafe extern "C" fn(FunctionStorageContext, usize) -> Node,
            next_local: unsafe extern "C" fn(FunctionStorageContext) -> FunctionLocal,
        }

        struct FunctionStorage<'a> {
            declarations: &'a BTreeMap<usize, Ty>,
            locals: std::collections::btree_map::Iter<'a, usize, Ty>,
        }

        unsafe extern "C" fn function_local_type(context: FunctionStorageContext, end: usize) -> Node {
            let source = unsafe { &*context.cast::<FunctionStorage<'_>>() };
            Node::ty(&source.declarations[&end])
        }

        unsafe extern "C" fn next_function_local(context: FunctionStorageContext) -> FunctionLocal {
            let source = unsafe { &mut *context.cast::<FunctionStorage<'_>>() };
            source.locals.next().map_or(FunctionLocal { end: 0, ty: Node::EMPTY },
                |(&end, ty)| FunctionLocal { end, ty: Node::ty(ty) })
        }

        pub fn emit(program: &Program, stage_index: usize) -> Result<Vec<u32>, &'static str> {
            emit_pass(program, stage_index, Pass::Main)
        }
        #[derive(Clone, Copy)]
        #[repr(C)]
        struct ProgramShaderFeatures {
            float64: u32,
            integer8: u32,
            integer16: u32,
            acceleration: u32,
            descriptor_indexing: u32,
            buffers: ExecutionBuffers,
        }

        impl ProgramShaderFeatures {
            fn new(requirements: DeviceRequirements, buffers: ExecutionBuffers) -> Self {
                Self {
                    float64: u32::from(requirements.float64),
                    integer8: u32::from(requirements.integer8),
                    integer16: u32::from(requirements.integer16),
                    acceleration: u32::from(requirements.ray_query),
                    descriptor_indexing: u32::from(requirements.texture_indexing),
                    buffers,
                }
            }
        }

        pub fn emit_pass(
            program: &Program,
            stage_index: usize,
            pass: Pass,
        ) -> Result<Vec<u32>, &'static str> {
            let stage = &program.stages[stage_index];
            check_shader_pages(program)?;
            let (layout, inputs) = shader_stage_inputs(stage);
            let (float64, integer8, integer16, buffers) = crate::ir::dataflow::shader_requirements(program);
            let features = ProgramShaderFeatures {
                float64: u32::from(float64), integer8: u32::from(integer8), integer16: u32::from(integer16),
                acceleration: u32::from(!program.accelerations.is_empty()),
                descriptor_indexing: u32::from(program.requires_texture_indexing()),
                buffers,
            };
            let (kind, parameter, word) = match pass {
                Pass::Main => (EntryPass::Main, 0, 0),
                Pass::ReductionTail => (EntryPass::ReductionTail, 0, 0),
                Pass::ScanTail => (EntryPass::ScanTail, 0, 0),
                Pass::ScanAdd => (EntryPass::ScanAdd, 0, 0),
                Pass::ScanRootAdd => (EntryPass::ScanRootAdd, 0, 0),
                Pass::SegmentedSingleGroup => (EntryPass::SegmentedSingleGroup, 0, 0),
                Pass::CompactScatter => (EntryPass::CompactScatter, 0, 0),
                Pass::SelectionArguments => (EntryPass::SelectionArguments, 0, 0),
                Pass::SelectionScan => (EntryPass::SelectionScan, 0, 0),
                Pass::SelectionScatter => (EntryPass::SelectionScatter, 0, 0),
                Pass::SortHistogram(shift) => (EntryPass::SortHistogram, shift as usize, 0),
                Pass::SortScatter(shift) => (EntryPass::SortScatter, shift as usize, 0),
                Pass::SortKey(key) => (EntryPass::SortKey, key, 0),
                Pass::SortScan => (EntryPass::SortScan, 0, 0),
                Pass::SortGather => (EntryPass::SortGather, 0, 0),
                Pass::DispatchArguments(prefix) => (EntryPass::DispatchArguments, prefix.binding, prefix.word),
            };
            let pass = unsafe { shader_pass(kind, parameter, word) };
            let route = unsafe { stage_route(Node::operation(&stage.operation), Span::slice(&program.buffers), dataflow::HOST) };
            let reduction = prepare_reduction(stage, route, pass);
            emit_shader(program, stage, route, pass, &inputs, &layout, features, reduction.as_ref(), None, true,
                TextureSampling {
                    bindings: program.textures.as_ptr().cast(),
                    offsets: std::ptr::null(),
                    used: std::ptr::null_mut(),
                    declaration: texture_declaration,
                })
                .map(|(words, _)| words)
        }
        fn shader_stage_inputs(
            stage: &Stage,
        ) -> (PlacedTiles, crate::ir::dataflow::InputFragments) {
            let (layout, inputs, _) = stage.tile_layout(true);
            (layout, inputs)
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.spirv_envelope::custom_kernel_preparation"]
            fn custom_kernel_preparation(operation: Node, entry: u32, pass: EntryPass,
                ir: dataflow::Host) -> crate::optimize::ReductionInput;
        }

        struct ShaderStageFacts {
            ray_queries: dataflow::ShaderRayQueries,
            code: crate::ir::dataflow::ShaderCodeRequirements,
        }

        impl ShaderStageFacts {
            fn new(operation: &Operation, code: &[Inst], registers: &[Scalar], numeric: bool, subgroups: bool) -> Self {
                Self::from_instructions(operation, ShaderInstructions::stage(code), registers, numeric, subgroups)
            }

            fn from_instructions(
                operation: &Operation, code: ShaderInstructions, registers: &[Scalar], numeric: bool, subgroups: bool,
            ) -> Self {
                Self {
                    ray_queries: crate::ir::dataflow::shader_ray_queries(code),
                    code: crate::ir::dataflow::shader_code_requirements(operation, code, registers, numeric, subgroups),
                }
            }
        }

        struct PreparedReduction<'a> {
            source: &'a CustomReduction,
            kernel: ReductionParts,
            facts: ShaderStageFacts,
        }

        fn prepare_reduction(stage: &Stage, route: StageRoute, pass: ShaderPass) -> Option<PreparedReduction<'_>> {
            let input = unsafe { custom_kernel_preparation(
                Node::operation(&stage.operation), route.operation, pass.kind, dataflow::HOST,
            ) };
            // The selected node borrows the reduction inside this stage.
            let reduction = unsafe { input.source.data.cast::<CustomReduction>().as_ref()? };
            let kernel = crate::optimize::prepare_shader_reduction(input);
            let facts = ShaderStageFacts::from_instructions(
                &stage.operation, ShaderInstructions::prepared(&kernel), &kernel.stage.registers,
                pass.numeric != 0, pass.kind == EntryPass::Main,
            );
            Some(PreparedReduction { source: reduction, kernel, facts })
        }

        #[repr(C)]
        struct CollectiveComponent {
            scalar: ScalarCode,
            offset: u32,
        }

        unsafe extern "C" fn layout_component(source: *const std::ffi::c_void, index: usize) -> CollectiveComponent {
            let (scalar, offset) = unsafe { *source.cast::<(Scalar, u32)>().add(index) };
            CollectiveComponent { scalar: scalar.into(), offset }
        }

        #[repr(C)]
        struct CustomKernel {
            source_fields: Span,
            value_fields: Span,
            combine_registers: usize,
            initial: Span,
            source: Span,
            projected: Span,
            left: Span,
            right: Span,
            result: Span,
            source_word: u32,
            target_word: u32,
        }

        impl PreparedReduction<'_> {
            fn borrow(&self) -> CustomKernel {
                let kernel = &self.kernel;
                let source = self.source;
                CustomKernel {
                    source_fields: Span::slice(&source.source_ty.components),
                    value_fields: Span::slice(&source.ty.components),
                    combine_registers: source.combine.registers.len(),
                    initial: Span::slice(&kernel.initial),
                    source: Span::slice(&kernel.source),
                    projected: Span::slice(&kernel.projected),
                    left: Span::slice(&kernel.left),
                    right: Span::slice(&kernel.right),
                    result: Span::slice(&kernel.result),
                    source_word: source.fields.source_word,
                    target_word: source.fields.target_word,
                }
            }
        }

        #[repr(C)]
        struct TilePhaseView {
            code: Span,
            step: Node,
            saved: Span,
        }

        #[repr(C)]
        struct TilePhaseSource {
            context: *mut std::ffi::c_void,
            load: unsafe extern "C" fn(*mut std::ffi::c_void) -> Span,
            phase: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TilePhaseView,
        }

        struct ShaderTilePhases<'stage> {
            stage: &'stage Stage,
            phases: TilePhases<'stage>,
        }

        unsafe extern "C" fn load_tile_phases(context: *mut std::ffi::c_void) -> Span {
            let source = unsafe { &mut *context.cast::<ShaderTilePhases<'_>>() };
            source.phases = source.stage.tile_phases();
            source.phases.rows
        }

        unsafe extern "C" fn tile_phase(phases: *const std::ffi::c_void, index: usize) -> TilePhaseView {
            let phase = unsafe { &*phases.cast::<TilePhase>().add(index) };
            TilePhaseView { code: phase.code, step: phase.step, saved: phase.saved }
        }

        #[repr(C)]
        struct ShaderCount {
            binding: usize,
            word: u32,
            present: u32,
        }

        impl From<Option<PrefixCount>> for ShaderCount {
            fn from(value: Option<PrefixCount>) -> Self {
                match value {
                    Some(count) => Self { binding: count.binding, word: count.word, present: 1 },
                    None => Self { binding: 0, word: 0, present: 0 },
                }
            }
        }

        #[repr(C)]
        struct ShaderTileLayout {
            width: u32,
            present: u32,
            narrow_cells: u64,
            wide_cells: u64,
            scratch_words: u64,
        }

        #[repr(C)]
        struct ShaderPageShape {
            page_bytes: u32,
            scan_width_shift: u32,
            record_bytes: u32,
            continuation_id: u32,
            continuation_bytes: u32,
        }

        #[repr(C)]
        struct ShaderStorageSource {
            code: ShaderInstructions,
            register_types: Span,
            placed: Span,
            tiles: Span,
            fragments: Span,
            rays: Span,
            local_slots: usize,
        }

        #[repr(C)]
        struct ShaderStageInput {
            route: StageRoute,
            pass: ShaderPass,
            domain: usize,
            prefix: ShaderCount,
            selection: ShaderCount,
            capacity: ShaderCount,
            segment_count: ShaderCount,
            tile: ShaderTileLayout,
            paging: ShaderPageShape,
            storage: ShaderStorageSource,
            operation: Node,
            custom_kernel: *const CustomKernel,
            buffers: Span,
            textures: usize,
            accelerations: usize,
            uniform_bytes: u32,
            publishes_summary: u32,
            features: ProgramShaderFeatures,
            position_fetch: u32,
        }

        #[repr(C)]
        struct ShaderAssemblySource {
            locals: FunctionStorageHost,
            phases: TilePhaseSource,
            textures: TextureSampling,
            scalar: unsafe extern "C" fn(*const std::ffi::c_void, Reg) -> ScalarCode,
            binary: unsafe extern "C" fn(*const BinaryOp) -> ScalarBinaryOp,
            component: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> CollectiveComponent,
        }

        #[repr(C)]
        struct ShaderOutput {
            context: *mut std::ffi::c_void,
            reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> *mut u32,
        }

        #[repr(C)]
        struct ShaderAssemblyResult {
            failure: ShaderFailure,
            words: u64,
            shared_bytes: u64,
        }

        // B constructs the indirect Win64 assembly argument and calls this native B entry.
        type StageAssembler = unsafe extern "C" fn(*const c_void, *const dataflow::ShaderCodeRequirements,
            ShaderAssemblySource, ShaderOutput) -> ShaderAssemblyResult;

        unsafe extern "C" {
            #[link_name = "bootstrap.spirv_envelope::assemble_shader_stage"]
            fn assemble_shader_stage(input: *const c_void, code: *const dataflow::ShaderCodeRequirements,
                source: ShaderAssemblySource, output: ShaderOutput) -> ShaderAssemblyResult;
            #[link_name = "bootstrap.spirv_stage::assemble_entry_shader"]
            fn assemble_entry_shader(input: ShaderStageInput, code: &dataflow::ShaderCodeRequirements,
                source: ShaderAssemblySource, output: ShaderOutput, assemble: StageAssembler) -> ShaderAssemblyResult;
        }

        unsafe extern "C" fn reserve_shader_output(context: *mut std::ffi::c_void, capacity: usize) -> *mut u32 {
            let words = unsafe { &mut *context.cast::<Vec<u32>>() };
            words.reserve_exact(capacity);
            words.as_mut_ptr()
        }

        fn emit_shader(
            program: &Program, original_stage: &Stage, route: StageRoute, request: ShaderPass,
            inputs: &crate::ir::dataflow::InputFragments, layout: &PlacedTiles,
            program_features: ProgramShaderFeatures, reduction: Option<&PreparedReduction<'_>>,
            shared_original_facts: Option<&ShaderStageFacts>, publishes_summary: bool,
            textures: TextureSampling,
        ) -> Result<(Vec<u32>, u64), &'static str> {
            let numeric_pass = request.numeric != 0;
            let local_facts;
            let empty_tiles;
            let stage = original_stage;
            let (code, registers, locals, tile_layout, tile_width, facts) = match reduction {
                Some(prepared) => {
                    empty_tiles = PlacedTiles::default();
                    let body = &prepared.kernel.stage;
                    (ShaderInstructions::prepared(&prepared.kernel), &body.registers, &body.locals, &empty_tiles, None, &prepared.facts)
                }
                None => {
                    let facts = match shared_original_facts {
                        Some(shared) => shared,
                        None => {
                            local_facts = ShaderStageFacts::new(
                                &stage.operation, &stage.code, &stage.registers, numeric_pass, request.kind == EntryPass::Main,
                            );
                            &local_facts
                        }
                    };
                    (ShaderInstructions::stage(&stage.code), &stage.registers, &stage.locals, layout, stage.tile_workgroup_width(), facts)
                }
            };
            let capacity = program.buffers[stage.domain].count;
            let segment_count = match &stage.operation {
                Operation::SegmentedReduce(reduction) => Some(reduction.count),
                _ => None,
            };
            let tile = ShaderTileLayout {
                width: tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH),
                present: u32::from(tile_width.is_some()),
                narrow_cells: tile_layout.extents.narrow as u64,
                wide_cells: tile_layout.extents.wide as u64,
                scratch_words: 0,
            };
            let paging = ShaderPageShape {
                page_bytes: PAGE_BYTES,
                scan_width_shift: SCAN_WIDTH.trailing_zeros(),
                record_bytes: super::DISPATCH_RECORD_BYTES as u32,
                continuation_id: super::DISPATCH_CONTINUATION_SPEC_ID,
                continuation_bytes: (PREFIX_LEVELS * super::DISPATCH_RECORD_BYTES) as u32,
            };
            let storage = ShaderStorageSource {
                code,
                register_types: Span::slice(registers),
                placed: Span::slice(&tile_layout.words),
                tiles: Span::slice(&stage.tiles),
                fragments: Span::slice(inputs),
                rays: facts.ray_queries.rows,
                local_slots: locals.last_key_value().map_or(0, |(end, _)| *end),
            };
            let kernel = reduction.map(PreparedReduction::borrow);
            let input = ShaderStageInput {
                route, pass: request, domain: stage.domain,
                prefix: stage.prefix.into(), selection: stage.selection.map(|value| PrefixCount { binding: value.binding, word: value.word }).into(),
                capacity: ShaderCount { binding: 0, word: capacity.unwrap_or(0), present: u32::from(capacity.is_some()) },
                segment_count: segment_count.into(),
                tile, paging, storage,
                operation: Node::operation(&stage.operation),
                custom_kernel: kernel.as_ref().map_or(std::ptr::null(), std::ptr::from_ref),
                buffers: Span::slice(&program.buffers),
                textures: program.textures.len(),
                accelerations: program.accelerations.len(),
                uniform_bytes: program.uniform_bytes,
                publishes_summary: u32::from(publishes_summary),
                features: program_features,
                position_fetch: facts.ray_queries.position_fetch,
            };
            let mut declarations = FunctionStorage { declarations: locals, locals: locals.iter() };
            let mut phases = ShaderTilePhases { stage, phases: TilePhases::empty() };
            let source = ShaderAssemblySource {
                locals: FunctionStorageHost {
                    context: std::ptr::from_mut(&mut declarations).cast(),
                    ir: dataflow::HOST,
                    local_type: function_local_type,
                    next_local: next_function_local,
                },
                phases: TilePhaseSource {
                    context: std::ptr::from_mut(&mut phases).cast(),
                    load: load_tile_phases,
                    phase: tile_phase,
                },
                textures,
                scalar: value_scalar,
                binary: value_binary,
                component: layout_component,
            };
            let mut words = Vec::<u32>::new();
            let output = ShaderOutput {
                context: std::ptr::from_mut(&mut words).cast(),
                reserve: reserve_shader_output,
            };
            let result = unsafe { assemble_entry_shader(input, &facts.code, source, output, assemble_shader_stage) };
            if let Some(error) = result.failure.message() { return Err(error); }
            unsafe { words.set_len(result.words as usize); }
            Ok((words, result.shared_bytes))
        }

        pub fn compile_program<P: Deref<Target = Program>>(program: P) -> Result<ProgramImage<P>, String> {
            crate::Compiler::available().map_err(|error| error.to_string())?.spirv(program)
        }
        pub(crate) fn check_shader_pages(program: &Program) -> Result<(), &'static str> {
            program_status(program, 0)
        }

        fn compile_stages(worker: &crate::compiler::Worker, program: &Program) -> Result<(ExecutionPlan, Vec<StageCode>), String> {
            program_status(program, u32::from(program.target() == crate::ast::Target::Cpu))?;
            let (requirements, buffers) = crate::ir::dataflow::image_requirements(program);
            let compiled = crate::parallel::try_map(worker, 0..program.stages().len(), |_| (),
                |_, index| compile_stage(program, index, requirements, buffers)).map_err(|error| error.to_string())?;
            let (layout, stages) = compiled.into_iter().unzip();
            Ok((ExecutionPlan::from_program(program, layout, requirements, buffers), stages))
        }
        pub(crate) fn compile_in<P: Deref<Target = Program>>(
            worker: &crate::compiler::Worker, program: &P,
        ) -> Result<ProgramImage<P>, String> {
            let (plan, stages) = compile_stages(worker, program)?;
            Ok(unsafe { ProgramImage::from_compiler_output(plan, stages) })
        }
        impl crate::Compiler {
            pub fn spirv<P: Deref<Target = Program>>(&self, program: P) -> Result<ProgramImage<P>, String> {
                let source = &*program;
                let (plan, stages) = self.execute(|worker| compile_stages(worker, source))
                    .map_err(|error| error.to_string())?;
                Ok(unsafe { ProgramImage::from_compiler_output(plan, stages) })
            }
        }

        #[repr(C)]
        struct StageTextureBindings {
            bindings: *const c_void,
            count: usize,
            declaration: unsafe extern "C" fn(*const c_void, usize) -> TextureDeclaration,
        }

        #[repr(C)]
        struct StageDescriptor {
            route: StageRoute,
            prefix: ShaderCount,
            selection: ShaderCount,
            capacity: ShaderCount,
            workgroup_width: u32,
            textures: StageTextureBindings,
        }

        #[repr(C)]
        struct StageEntryRequest {
            pass: ShaderPass,
            flags: u32,
        }

        #[derive(Default)]
        #[repr(C)]
        struct StageShaderResult {
            shared_bytes: u64,
            emitted: u32,
        }

        #[repr(C)]
        struct StageFinishName { data: *const u8, length: usize }

        #[repr(u32)]
        #[allow(dead_code, reason = "The B stage emitter selects the shader slot.")]
        enum StageSlot { Main, Tail, ScanAdd, Finish, Dispatch, Selector, Additional }

        #[repr(C)]
        struct StageDestination { slot: StageSlot, name: StageFinishName, ranks: u32 }

        #[repr(C)]
        struct StageEntrySink {
            context: *mut c_void,
            pass: unsafe extern "C" fn(EntryPass, usize, u32) -> ShaderPass,
            prepare: unsafe extern "C" fn(*mut c_void, ShaderPass, u32),
            emit: unsafe extern "C" fn(*mut c_void, StageEntryRequest, u32, TextureSampling, StageDestination) -> StageShaderResult,
            texture: unsafe extern "C" fn(*mut c_void, usize),
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.spirv_stage::emit_stage_product"]
            fn emit_stage_product(input: StageDescriptor, sink: StageEntrySink) -> u64;
        }

        struct StageEmission<'a> {
            program: &'a Program,
            stage: &'a Stage,
            route: StageRoute,
            inputs: crate::ir::dataflow::InputFragments,
            tiles: PlacedTiles,
            features: ProgramShaderFeatures,
            layout: ExecutionStage,
            kernels: [Option<PreparedReduction<'a>>; 4],
            original_facts: Option<ShaderStageFacts>,
            product: StageCode,
            error: Option<&'static str>,
        }

        unsafe extern "C" fn prepare(context: *mut c_void, pass: ShaderPass, slot: u32) {
            let emission = unsafe { &mut *context.cast::<StageEmission>() };
            emission.kernels[slot as usize] = prepare_reduction(emission.stage, emission.route, pass);
        }

        unsafe extern "C" fn emit_entry(context: *mut c_void, request: StageEntryRequest,
            kernel: u32, textures: TextureSampling, destination: StageDestination) -> StageShaderResult {
            let emission = unsafe { &mut *context.cast::<StageEmission>() };
            let stage = emission.stage;
            let facts = (request.flags & 4 != 0).then(|| &*emission.original_facts.get_or_insert_with(|| {
                ShaderStageFacts::new(&stage.operation, &stage.code, &stage.registers, true, true)
            }));
            let reduction = if kernel == 4 { None } else { emission.kernels[kernel as usize].as_ref() };
            match emit_shader(emission.program, stage, emission.route, request.pass, &emission.inputs, &emission.tiles,
                emission.features, reduction, facts, request.flags & 1 != 0, textures) {
                Ok((words, shared_bytes)) => {
                    let product = &mut emission.product;
                    match destination.slot {
                        StageSlot::Main => product.main = words,
                        StageSlot::Tail => product.tail = Some(words),
                        StageSlot::ScanAdd => product.scan_add = Some(words),
                        StageSlot::Finish => {
                            let name = unsafe {
                                std::str::from_utf8_unchecked(std::slice::from_raw_parts(destination.name.data, destination.name.length))
                            };
                            product.finish = Some((name.into(), words));
                        }
                        StageSlot::Dispatch => product.dispatch = Some(words),
                        StageSlot::Selector => product.selector = Some(words),
                        StageSlot::Additional => {
                            product.additional.get_or_insert_with(Vec::new)
                                .push(super::ShaderCode { words, ranks: destination.ranks != 0 });
                        }
                    }
                    StageShaderResult { shared_bytes, emitted: 1 }
                }
                Err(error) => {
                    emission.error = Some(error);
                    StageShaderResult::default()
                }
            }
        }

        unsafe extern "C" fn texture(context: *mut c_void, slot: usize) {
            unsafe { &mut *context.cast::<StageEmission>() }.layout.texture_slots.push(slot);
        }

        pub(crate) fn compile_stage(
            program: &Program, i: usize, requirements: DeviceRequirements, buffers: ExecutionBuffers,
        ) -> Result<(ExecutionStage, StageCode), &'static str> {
            let stage = &program.stages()[i];
            let (tile_layout, inputs) = shader_stage_inputs(stage);
            // Stage metadata describes the logical input words; the shader loads each placed wide cell once.
            let layout = ExecutionStage::from_stage(stage, crate::ir::dataflow::input_snapshot_words(&inputs));
            let features = ProgramShaderFeatures::new(requirements, buffers);
            let capacity = program.buffers[stage.domain].count;
            let route = unsafe { stage_route(Node::operation(&stage.operation), Span::slice(&program.buffers), dataflow::HOST) };
            let input = StageDescriptor {
                route, prefix: stage.prefix.into(), selection: stage.selection.map(|value| PrefixCount { binding: value.binding, word: value.word }).into(),
                capacity: ShaderCount { binding: 0, word: capacity.unwrap_or(0), present: u32::from(capacity.is_some()) },
                workgroup_width: layout.workgroup_width(),
                textures: StageTextureBindings {
                    bindings: program.textures.as_ptr().cast(),
                    count: program.textures.len(),
                    declaration: texture_declaration,
                },
            };
            let mut emission = StageEmission {
                program, stage, route, inputs, tiles: tile_layout, features, layout,
                kernels: [None, None, None, None], original_facts: None, product: <StageCode as crate::codec::contracts::Native>::empty(), error: None,
            };
            let host = StageEntrySink {
                context: ptr::from_mut(&mut emission).cast(), pass: shader_pass, prepare, emit: emit_entry, texture,
            };
            emission.layout.shared_bytes = unsafe { emit_stage_product(input, host) };
            match emission.error {
                Some(error) => Err(error),
                None => Ok((emission.layout, emission.product)),
            }
        }
    }
    #[cfg(feature = "compiler")]
    pub use program::{Pass, compile_program, emit, emit_pass};

    #[cfg(feature = "compiler")]
    mod report {
        use super::{ProgramImage, ShaderCode, StageCode, image::{ShaderWords, StageShaders}};
        use std::{ffi::c_void, ptr};
        use crate::{file_bytes::{self, HostReadError}};
        use std::{error::Error, fmt, io, path::Path, slice, str};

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
        pub(super) struct Text {
            bytes: *const u8,
            count: u64,
        }

        impl Text {
            pub(super) const ABSENT: Self = Self { bytes: std::ptr::null(), count: 0 };

            pub(super) fn new(value: &str) -> Self {
                Self { bytes: value.as_ptr(), count: value.len() as u64 }
            }
        }

        #[repr(u32)]
        #[allow(dead_code)] // Produced by the Blink encoder.
        enum EncodeStatus { Ready, FormatError, NoMemory }

        #[repr(C)]
        pub(super) struct Encoding {
            data: *mut u8,
            length: u64,
            word_offset: u64,
            status: EncodeStatus,
        }

        #[doc(hidden)]
        #[repr(C)]
        pub struct SpirvByteEncoding {
            report: Encoding,
            result: ByteResult,
        }

        #[repr(u32)]
        #[allow(dead_code, reason = "The native SPIR-V reader selects the presentation of a byte error.")]
        enum ByteResult { Standard, TextError }

        impl SpirvByteEncoding {
            pub fn into_result(self) -> Result<String, Box<dyn Error>> {
                match self.result {
                    ByteResult::Standard => Ok(self.report.into_result()?),
                    ByteResult::TextError => self.report.into_result().map_err(|error| error.reason.into()),
                }
            }
        }

        #[repr(C)]
        struct FileOutcome {
            report: SpirvByteEncoding,
            read_error: HostReadError,
            open_status: u32,
            result: FileResult,
        }

        #[repr(u32)]
        #[allow(dead_code, reason = "The native file reader selects the read outcome.")]
        enum FileResult { Report, OpenError, ReadError }

        unsafe extern "C" {
            #[link_name = "bootstrap.spirv_reports::encode_spirv"]
            fn encode_spirv(input: *const u32, count: u64) -> Encoding;
            #[link_name = "bootstrap.spirv_file::read_path"]
            fn read_path(path: *const u16, units: usize) -> FileOutcome;
            #[link_name = "bootstrap.spirv_reports::encode_shader"]
            fn encode_shader(shader: ShaderView) -> Encoding;
            #[link_name = "bootstrap.spirv_reports::encode_spirv_image"]
            fn encode_spirv_image(name: Text, stages: u64, plan: u64, source: ImageSource) -> Encoding;
            #[link_name = "bootstrap.artifact_buffer::release_artifact_bytes"]
            fn release_artifact_bytes(data: *mut u8);
        }

        impl Encoding {
            fn text(&self) -> String {
                if self.length == 0 { return String::new(); }
                let bytes = unsafe { slice::from_raw_parts(self.data, self.length as usize) };
                // The encoder writes validated UTF-8 or ASCII literals and escapes.
                unsafe { str::from_utf8_unchecked(bytes) }.to_owned()
            }

            pub(super) fn into_result(self) -> Result<String, DecodeError> {
                match self.status {
                    EncodeStatus::Ready => Ok(self.text()),
                    EncodeStatus::FormatError => Err(DecodeError {
                        offset_words: (self.word_offset != u64::MAX).then_some(self.word_offset as usize),
                        reason: self.text(),
                    }),
                    EncodeStatus::NoMemory => Err(DecodeError {
                        offset_words: None,
                        reason: "cannot allocate SPIR-V report storage".into(),
                    }),
                }
            }
        }

        impl Drop for Encoding {
            fn drop(&mut self) {
                unsafe { release_artifact_bytes(self.data) };
            }
        }

        /// Borrows the original words for the synchronous Blink reader.
        pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
            unsafe { encode_spirv(input.as_ptr(), input.len() as u64) }.into_result()
        }

        pub fn module_json_file(path: &Path) -> Result<String, Box<dyn Error>> {
            let path = file_bytes::host_path(path)?;
            let outcome = unsafe { read_path(path.as_ptr(), path.len() - 1) };
            match outcome.result {
                FileResult::Report => outcome.report.into_result(),
                FileResult::OpenError => Err(io::Error::from_raw_os_error(outcome.open_status as i32).into()),
                FileResult::ReadError => Err(file_bytes::host_read_error(outcome.read_error).into()),
            }
        }

        #[repr(C)]
        struct WordSpan { data: *const u32, count: u64 }

        impl WordSpan {
            const ABSENT: Self = Self { data: ptr::null(), count: 0 };

            fn new(words: &[u32]) -> Self {
                Self { data: words.as_ptr(), count: words.len() as u64 }
            }
        }

        #[repr(C)]
        struct ShaderView {
            words: WordSpan,
            ranks: u64,
        }

        impl From<&ShaderCode> for ShaderView {
            fn from(shader: &ShaderCode) -> Self {
                Self { words: WordSpan::new(&shader.words), ranks: u64::from(shader.ranks) }
            }
        }

        #[repr(C)]
        struct StageView {
            shaders: StageShaders,
            additional: *const ShaderCode,
            scan_add: WordSpan,
            finish_words: WordSpan,
            finish_name: Text,
            dispatch: WordSpan,
            shared_bytes: u64,
        }

        #[repr(C)]
        pub struct ImageSource {
            context: *const c_void,
            stage: unsafe extern "C" fn(*const c_void, u64) -> StageView,
            words: unsafe extern "C" fn(*const ShaderCode, u64) -> ShaderWords,
            shader: unsafe extern "C" fn(*const ShaderCode, u64) -> ShaderView,
        }

        impl ImageSource {
            #[doc(hidden)]
            pub fn for_program<P>() -> Self {
                Self { context: ptr::null(), stage: stage::<P>, words, shader }
            }
        }

        unsafe extern "C" fn stage<P>(context: *const c_void, index: u64) -> StageView {
            let image = unsafe { &*context.cast::<ProgramImage<P>>() };
            let index = index as usize;
            let stage = &image.stages()[index];
            let plan = image.program();
            let execution = &plan.stages()[index];
            let (shaders, additional) = stage.additional_input(plan, execution);
            let optional = |words: &Option<Vec<u32>>| words.as_deref().map_or(WordSpan::ABSENT, WordSpan::new);
            let (finish_words, finish_name) = stage.finish.as_ref().map_or(
                (WordSpan::ABSENT, Text::ABSENT), |(name, words)| (WordSpan::new(words), Text::new(name)));
            StageView {
                shaders, additional: additional.as_ptr(), scan_add: optional(&stage.scan_add),
                finish_words, finish_name, dispatch: optional(&stage.dispatch),
                shared_bytes: execution.shared_bytes(),
            }
        }

        unsafe extern "C" fn words(shaders: *const ShaderCode, index: u64) -> ShaderWords {
            unsafe { &*shaders.add(index as usize) }.words.as_slice().into()
        }

        unsafe extern "C" fn shader(shaders: *const ShaderCode, index: u64) -> ShaderView {
            unsafe { &*shaders.add(index as usize) }.into()
        }

        impl ShaderCode {
            /// Reads these original words and the optional subgroup rank requirement.
            pub fn code_json(&self) -> Result<String, DecodeError> {
                unsafe { encode_shader(self.into()) }.into_result()
            }
        }

        impl<P> ProgramImage<P> {
            /// Reads every original stage/module; offsets and IDs are local to each module.
            pub fn code_json(&self) -> Result<String, DecodeError> {
                let source = ImageSource { context: ptr::from_ref(self).cast(), ..ImageSource::for_program::<P>() };
                unsafe {
                    encode_spirv_image(Text::new(self.program().name()), self.stages().len() as u64,
                        self.program().stages().len() as u64, source)
                }.into_result()
            }
        }
    }
    #[cfg(feature = "compiler")]
    pub use report::{DecodeError, module_json};
    #[cfg(feature = "compiler")]
    #[doc(hidden)]
    pub use report::{ImageSource, SpirvByteEncoding, module_json_file};
}

#[cfg(feature = "compiler")]
use ast::*;

#[derive(Clone, Debug)]
pub struct ExecutableProgram(ir::Program);
impl std::ops::Deref for ExecutableProgram {
    type Target = ir::Program;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}
/// 接口条件已检查的程序；只能以执行结果持有的域关系绑定，不能作为裸数据入口。
#[derive(Clone, Debug)]
pub struct TemplateProgram(ir::Program);
impl std::ops::Deref for TemplateProgram {
    type Target = ir::Program;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}
mod file_bytes;
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use file_bytes::ModuleInputs;
#[doc(hidden)]
pub use file_bytes::PluginInputIssue;
#[cfg(feature = "compiler")]
pub(crate) use file_bytes::paths as source_path;
#[cfg(all(feature = "compiler", windows))]
#[doc(hidden)]
pub use compiler::{ToolArgument, ToolArguments};

#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use source_path::canonicalize as canonicalize_source_path;

#[cfg(feature = "compiler")]
mod frontend;
#[cfg(feature = "compiler")]
pub use frontend::{Compilation, compile, compile_with_modules, compile_entry, compile_entry_with_modules,
    compile_application, compile_application_with_modules, check};
#[cfg(feature = "compiler")]
pub(crate) use frontend::*;
mod codec;
#[cfg(feature = "linker")]
#[path = "check/bounds/fact_key.rs"]
pub(crate) mod compiled_facts;
