//! 已编译CPU映像与范围ABI；编译器和执行器共享同一份代码及布局。
use crate::ir::{ExecutionPlan,Scalar};
#[cfg(feature = "compiler")]
use crate::names::Bytes;
#[cfg(feature = "compiler")]
use std::{ffi::c_void, marker::PhantomData};

/// CPU范围入口的同一绑定表：原地址和实际记录步长。纹理槽只消费地址。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct BufferAddress {
    pub address: *mut u32,
    pub stride: usize,
}
/// 同一CPU范围入口：空指针成功，非空是调用者唯一拥有的原资源错误；算法结果仅写入output。
/// buffers、uniforms及output由本次调用保持到入口完成；无算法结果时output不解引用。
pub type RangeEntry = unsafe extern "C" fn(
    *const BufferAddress, *const u32, u32, u32, *mut u32,
) -> *mut std::ffi::c_void;
#[derive(Clone, Debug)]
pub struct Relocation {
    pub offset: usize,
    pub target: NativeSymbol,
}
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum NativeSymbol {
    Print(Scalar),
    External(crate::ast::ExternalName),
    Function(String),
}
#[cfg(feature = "compiler")]
#[repr(C)]
pub(super) struct BorrowedBytes {
    data: *const std::ffi::c_void,
    length: usize,
}

#[cfg(feature = "compiler")]
impl BorrowedBytes {
    pub(super) fn new<T>(items: &[T]) -> Self {
        Self { data: items.as_ptr().cast(), length: items.len() }
    }
}

#[cfg(feature = "compiler")]
#[repr(u32)]
enum RelocationKind {
    Print,
    External,
    Function,
}

#[cfg(feature = "compiler")]
#[repr(C)]
#[doc(hidden)]
pub struct RelocationRow {
    first: BorrowedBytes,
    second: BorrowedBytes,
    offset: usize,
    kind: RelocationKind,
    scalar: u32,
}

#[cfg(feature = "compiler")]
impl Relocation {
    /// # Safety
    /// The caller lends a live array of relocations with a valid index.
    #[doc(hidden)]
    pub unsafe extern "C" fn encoded(rows: *const Self, index: usize) -> RelocationRow {
        let row = unsafe { &*rows.add(index) };
        let (kind, scalar, first, second) = match &row.target {
            NativeSymbol::Print(scalar) => (RelocationKind::Print, *scalar as u32, "", ""),
            NativeSymbol::External(name) => (RelocationKind::External, 0, name.library.as_str(), name.symbol.as_str()),
            NativeSymbol::Function(name) => (RelocationKind::Function, 0, name.as_str(), ""),
        };
        RelocationRow {
            first: BorrowedBytes::new(first.as_bytes()),
            second: BorrowedBytes::new(second.as_bytes()),
            offset: row.offset,
            kind,
            scalar,
        }
    }
}

impl std::fmt::Debug for NativeSymbol {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Print(v) => f.debug_tuple("Print").field(v).finish(),
            Self::Function(v) => f.debug_tuple("Function").field(v).finish(),
            Self::External(v) => f
                .debug_struct("External")
                .field("library", &v.library)
                .field("symbol", &v.symbol)
                .finish(),
        }
    }
}
#[derive(Clone, Debug)]
pub struct NativeCode {
    pub bytes: Vec<u8>,
    pub relocations: Vec<Relocation>,
    pub stack_bytes: u32,
    pub calls: Vec<Option<usize>>,
    /// 主函数末端；不包括同映像的无帧探栈叶辅助与常量。
    pub function_end: usize,
    /// 发射器产生的Windows x64展开字节，与本映像一起交接。
    pub unwind: Vec<u8>,
    /// 仅compiler持有的尾部分区；执行编码不保留，主函数仍沿function_end。
    #[cfg(feature = "compiler")]
    pub tail_regions: Option<Vec<Region>>,
    /// 原尾部目标与实际rel32字段；执行编码不保留。
    #[cfg(feature = "compiler")]
    pub tail_references: Option<Vec<TailReference>>,
    /// The same owner holds emitted facts or source-free restored facts, never both.
    /// Execution encoding does not retain either representation.
    #[cfg(feature = "compiler")]
    pub sources: CodeSources,
}
/// Compiler-only source representations at the real persistence boundary.
#[cfg(feature = "compiler")]
#[derive(Clone, Debug)]
pub enum CodeSources {
    Unavailable,
    Emitted {
        operation_ranges: Option<Vec<OperationRange>>,
        function_abi: Option<FunctionAbi>,
    },
    Restored(Box<super::SavedSources>),
}
#[cfg(feature = "compiler")]
#[derive(Clone, Debug)]
pub struct TailReference {
    pub target: usize,
    pub rel32_fields: Vec<usize>,
}
#[cfg(feature = "compiler")]
#[derive(Clone, Debug)]
pub struct OperationRange {
    pub start: usize,
    pub end: usize,
    pub includes_nested_operations: bool,
    pub origin: crate::ir::OperationOrigin,
}
#[cfg(feature = "compiler")]
#[derive(Clone, Debug)]
pub struct FunctionAbi {
    pub definition: Option<crate::ir::SourceOrigin>,
    pub instance: Option<String>,
    pub ranges: Vec<AbiRange>,
}
#[cfg(feature = "compiler")]
#[derive(Clone, Debug)]
pub struct AbiRange {
    pub start: usize,
    pub end: usize,
    pub kind: AbiRangeKind,
}
#[cfg(feature = "compiler")]
#[derive(Clone, Debug)]
pub enum AbiRangeKind {
    HiddenResultHome { slot: usize },
    ParameterHome { slot: usize, parameter_index: usize, origin: Option<std::sync::Arc<crate::ir::ParameterOrigin>> },
    ParameterInput { slot: usize, parameter_index: usize, origin: Option<std::sync::Arc<crate::ir::ParameterOrigin>> },
    ScratchSave,
    ScratchRestore,
    FrameAllocate { bytes: u32 },
    FrameRelease { bytes: u32 },
    NonvolatileSave,
    NonvolatileRestore,
    ResultAddressSave { stack_offset: u32 },
    IndirectResult { stack_offset: u32 },
    FloatResult,
    IntegerResult,
    FallibleSuccessStatus,
    FunctionReturn,
    ParallelRange { part: ParallelRangePart, origin: crate::ir::OperationOrigin },
}
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug)]
pub enum ParallelRangePart {
    Enter { frame_bytes: u32 },
    ScalarBounds,
    ScalarSelection { binding: usize, offset: u32 },
    ScalarAdvance,
    ScalarBackEdge,
    Exit { frame_bytes: u32 },
    PacketBounds,
    PacketCollect { binding: usize, offset: u32 },
    PacketAdvance,
    PacketBackEdge,
    PacketTail,
    TileInputBoundary { width: u32 },
    TileInputCopy { binding: usize, source_offset: u32, storage_offset: u32, unit_bytes: u32 },
    TileBase { storage_offset: u32 },
    TilePhaseEnter { phase: usize },
    TilePhaseAdvance { phase: usize },
    TilePrivatePointer { phase: usize, restore: bool },
    TilePrivate { phase: usize, restore: bool, local: bool, slot: usize, storage_offset: u32, scalar: crate::ir::Scalar },
    TilePublishPointer { tile: usize },
    TilePublishLoad { tile: usize, word: u32, value: usize, scalar: crate::ir::Scalar },
    TilePublishShift { tile: usize, word: u32, value: usize, scalar: crate::ir::Scalar, part: u32 },
    TilePublishStore { tile: usize, word: u32, value: usize, scalar: crate::ir::Scalar, part: u32, storage_offset: u32, unit_bytes: u32 },
    TileCollective { tile: usize, word: u32, result: usize, scalar: crate::ir::Scalar, operation: crate::ir::TileOp, part: TileCollectivePart },
}
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug)]
pub enum TileCollectivePart {
    Setup { input_offset: u32, output_offset: u32, length_offset: u32, plane_stride: u32 },
    Identity { bits: crate::ir::Bits },
    ScanOutput,
    Accumulate { input_high_delta: u32, loop_start: usize },
    Fill { length_offset: u32, loop_start: usize },
}
#[derive(Clone, Copy, Debug)]
pub enum RangeResult {
    None,
    Values(usize),
}
impl RangeResult {
    pub fn words(self) -> usize {
        match self {
            Self::None => 0,
            Self::Values(n) => n,
        }
    }
}
#[derive(Clone, Debug)]
pub enum ContinuationCode<C = NativeCode> {
    ReductionTail(C),
    ScanAdd(C),
    CompactScatter(C),
    SegmentedFinish(C),
    Scan {
        prefix: C,
        apply: C,
        source: usize,
        target: usize,
    },
}
#[derive(Clone, Debug)]
pub struct SortCode<C = NativeCode> {
    pub source: usize,
    pub target: usize,
    pub initialize: Vec<C>,
    pub histogram: C,
    pub scatter: C,
    pub gather: C,
}
#[derive(Clone, Debug)]
pub enum StageCode<C = NativeCode> {
    Element {
        main: C,
        continuation: Option<ContinuationCode<C>>,
        result: RangeResult,
    },
    Sort(SortCode<C>),
}
#[derive(Clone, Debug)]
pub struct ProgramImage<P, C = NativeCode> {
    program: ExecutionPlan,
    marker: std::marker::PhantomData<fn() -> P>,
    stages: Vec<StageCode<C>>,
    functions: Vec<(String, C)>,
    pub(crate) resources: Option<crate::resource::Module<C>>,
    pub(crate) module_code: Option<super::ModuleCode>,
}
impl<C> StageCode<C> {
    pub(crate) fn map_code<D>(self, mut code: impl FnMut(C) -> D) -> StageCode<D> {
        match self {
            Self::Element { main, continuation, result } => {
                let main = code(main);
                let continuation = continuation.map(|continuation| match continuation {
                    ContinuationCode::ReductionTail(entry) => ContinuationCode::ReductionTail(code(entry)),
                    ContinuationCode::ScanAdd(entry) => ContinuationCode::ScanAdd(code(entry)),
                    ContinuationCode::CompactScatter(entry) => ContinuationCode::CompactScatter(code(entry)),
                    ContinuationCode::SegmentedFinish(entry) => ContinuationCode::SegmentedFinish(code(entry)),
                    ContinuationCode::Scan { prefix, apply, source, target } => ContinuationCode::Scan {
                        prefix: code(prefix), apply: code(apply), source, target,
                    },
                });
                StageCode::Element { main, continuation, result }
            }
            Self::Sort(sort) => StageCode::Sort(SortCode {
                source: sort.source, target: sort.target,
                initialize: sort.initialize.into_iter().map(&mut code).collect(),
                histogram: code(sort.histogram), scatter: code(sort.scatter), gather: code(sort.gather),
            }),
        }
    }
}

impl<P, C> ProgramImage<P, C> {
    /// # Safety
    /// The original image must satisfy the entry requirements of `Q`.
    #[cfg(feature = "compiler")]
    pub(crate) unsafe fn with_entry_type<Q>(self) -> ProgramImage<Q, C> {
        let Self { program, marker: _, stages, functions, resources, module_code } = self;
        ProgramImage { program, marker: std::marker::PhantomData, stages, functions, resources, module_code }
    }

    /// 恢复本版本编译器输出的原生代码与执行布局。
    ///
    /// # Safety
    /// 必须来自本版本编译器的同一个P入口，携带完整机器码／重定位或同源原生代码绑定、
    /// 入口 ABI、调度及前缀关系；不得由宿主输入构造或伪造条件模板的证明。
    #[doc(hidden)]
    pub unsafe fn from_compiler_output(program: ExecutionPlan, stages: Vec<StageCode<C>>, functions: Vec<(String, C)>, resources: Option<crate::resource::Module<C>>) -> Self {
        Self {
            program,
            stages,
            functions,
            resources,
            module_code: None,
            marker: std::marker::PhantomData,
        }
    }
    pub fn program(&self) -> &ExecutionPlan {
        &self.program
    }
    pub fn stages(&self) -> &[StageCode<C>] {
        &self.stages
    }
    pub fn functions(&self) -> &[(String, C)] { &self.functions }
    pub fn module_code(&self) -> Option<&super::ModuleCode> { self.module_code.as_ref() }
    fn stage_code(stages: &[StageCode<C>]) -> impl Iterator<Item = &C> {
        stages.iter().flat_map(|stage| {
            let (initialize, entries): (&[C], [Option<&C>; 3]) = match stage {
                StageCode::Sort(code) => (&code.initialize, [Some(&code.histogram), Some(&code.scatter), Some(&code.gather)]),
                StageCode::Element { main, continuation, .. } => {
                    let (first, second) = match continuation {
                        None => (None, None),
                        Some(ContinuationCode::ReductionTail(code) | ContinuationCode::ScanAdd(code)
                            | ContinuationCode::CompactScatter(code) | ContinuationCode::SegmentedFinish(code)) => (Some(code), None),
                        Some(ContinuationCode::Scan { prefix, apply, .. }) => (Some(prefix), Some(apply)),
                    };
                    (&[], [Some(main), first, second])
                }
            };
            initialize.iter().chain(entries.into_iter().flatten())
        })
    }
    fn own_code<'a>(stages: &'a [StageCode<C>], functions: &'a [(String, C)]) -> impl Iterator<Item = &'a C> {
        Self::stage_code(stages).chain(functions.iter().map(|(_, code)| code))
    }
    /// Number of code entries in this image's stages, before its ordinary functions.
    #[doc(hidden)]
    pub fn stage_code_count(&self) -> usize {
        Self::stage_code(&self.stages).count()
    }
    fn cpu_resources(resources: Option<&crate::resource::Module<C>>) -> impl Iterator<Item = &ProgramImage<crate::TemplateProgram, C>> {
        resources.into_iter().flat_map(|module| &module.images)
            .filter_map(|image| match image { crate::resource::Image::Cpu(image) => Some(image), _ => None })
    }
    fn image_code<'a>(
        stages: &'a [StageCode<C>], functions: &'a [(String, C)], resources: Option<&'a crate::resource::Module<C>>,
    ) -> impl Iterator<Item = &'a C> {
        Self::own_code(stages, functions).chain(Self::cpu_resources(resources)
            .flat_map(|image| Self::own_code(&image.stages, &image.functions)))
    }
    pub fn code(&self) -> impl Iterator<Item = &C> {
        Self::image_code(&self.stages, &self.functions, self.resources.as_ref())
    }
    pub fn into_parts(self) -> (ExecutionPlan, Vec<StageCode<C>>, Vec<(String, C)>, Option<crate::resource::Module<C>>) {
        (self.program, self.stages, self.functions, self.resources)
    }

    /// 同一编译映像只改变代码引用的表示；执行布局及入口类别保持。
    pub(crate) fn map_code<D, F: FnMut(C) -> D>(self, code: &mut F) -> ProgramImage<P, D> {
        let stages = self.stages.into_iter()
            .map(|stage| stage.map_code(&mut *code))
            .collect();
        let functions = self.functions.into_iter().map(|(name, value)| (name, code(value))).collect();
        let resources=self.resources.map(|module|crate::resource::Module{
            types:module.types,
            images:module.images.into_iter().map(|image|match image{
                crate::resource::Image::Cpu(image)=>crate::resource::Image::Cpu(image.map_code(code)),
                crate::resource::Image::Gpu(image)=>crate::resource::Image::Gpu(image),
            }).collect(),
        });
        ProgramImage { program: self.program, marker: std::marker::PhantomData, stages, functions, resources, module_code: self.module_code }
    }

}

/// 原发射者写入的尾部分区；end是同一bytes中的排他末端。
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Region {
    pub end: usize,
    pub kind: RegionKind,
}
#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum RegionKind {
    StackProbe,
    Alignment,
    Literal,
}

#[cfg(feature = "compiler")]
#[derive(Clone, Copy)]
#[repr(transparent)]
pub(crate) struct ModuleName<'a>(Bytes, PhantomData<&'a str>);

#[cfg(feature = "compiler")]
impl<'a> ModuleName<'a> {
    fn new(value: &'a str) -> Self {
        Self(Bytes::new(value), PhantomData)
    }

    pub(crate) fn as_str(&self) -> &'a str {
        // The original image owns the UTF-8, and B only reorders these views.
        unsafe { self.0.text() }
    }
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.names::collect_external_module_names"]
    fn collect_external_module_names(
        local: *const ModuleName<'_>, local_count: usize,
        references: *mut c_void, next: unsafe extern "C" fn(*mut c_void) -> Bytes,
        external: *mut c_void, push: unsafe extern "C" fn(*mut c_void, Bytes),
    );
    #[link_name = "bootstrap.names::order_imports"]
    fn order_imports(names: *mut Bytes, count: u64) -> u64;
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn next_module_reference<'a, I: Iterator<Item = &'a str>>(source: *mut c_void) -> Bytes {
    let references = unsafe { &mut *source.cast::<I>() };
    references.next().map_or(Bytes::absent(), Bytes::new)
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn push_module_reference(output: *mut c_void, name: Bytes) {
    let external = unsafe { &mut *output.cast::<Vec<ModuleName<'_>>>() };
    external.push(ModuleName(name, PhantomData));
}

#[cfg(feature = "compiler")]
fn module_names<'a, R: IntoIterator<Item = &'a str>>(
    local: impl IntoIterator<Item = &'a str>, references: R,
) -> (Vec<ModuleName<'a>>, Vec<ModuleName<'a>>) {
    let mut local: Vec<_> = local.into_iter().map(ModuleName::new).collect();
    let defined = unsafe { order_imports(local.as_mut_ptr().cast(), local.len() as u64) };
    local.truncate(defined as usize);

    let mut references = references.into_iter();
    let mut external: Vec<ModuleName<'a>> = Vec::new();
    // B borrows source names for this call; the original image outlives both outputs.
    unsafe {
        collect_external_module_names(local.as_ptr(), local.len(),
            std::ptr::from_mut(&mut references).cast(), next_module_reference::<R::IntoIter>,
            std::ptr::from_mut(&mut external).cast(), push_module_reference);
    }
    let used = unsafe { order_imports(external.as_mut_ptr().cast(), external.len() as u64) };
    external.truncate(used as usize);
    (local, external)
}

/// The names borrow existing code. The linker may replace only the assembled module.
#[cfg(feature = "compiler")]
pub(crate) struct ModuleLink<'a> {
    pub(crate) local: Vec<ModuleName<'a>>,
    pub(crate) external: Vec<ModuleName<'a>>,
    pub(crate) types: usize,
    pub(crate) programs: usize,
    pub(crate) output: &'a mut Option<super::ModuleCode>,
}

#[cfg(feature = "compiler")]
impl<P> ProgramImage<P> {
    pub(crate) fn module_link(&mut self) -> ModuleLink<'_> {
        let resources = self.resources.as_ref();
        let local = self.functions.iter().chain(Self::cpu_resources(resources)
            .flat_map(|image| &image.functions)).map(|(name, _)| name.as_str());
        let references = Self::image_code(&self.stages, &self.functions, resources)
            .flat_map(|code| &code.relocations).filter_map(|relocation| {
                match &relocation.target {
                    NativeSymbol::Function(name) => Some(name.as_str()),
                    _ => None,
                }
            });
        let (local, external) = module_names(local, references);
        let (types, programs) = resources.map_or((0, 0), |module| (module.types.len(), module.images.len()));
        ModuleLink { local, external, types, programs, output: &mut self.module_code }
    }

    fn own_code_mut<'a>(stages: &'a mut [StageCode], functions: &'a mut [(String, NativeCode)]) -> impl Iterator<Item = &'a mut NativeCode> {
        stages.iter_mut().flat_map(|stage| {
            let (initialize, entries): (&mut [NativeCode], [Option<&mut NativeCode>; 3]) = match stage {
                StageCode::Sort(code) => (&mut code.initialize, [Some(&mut code.histogram), Some(&mut code.scatter), Some(&mut code.gather)]),
                StageCode::Element { main, continuation, .. } => {
                    let (first, second) = match continuation {
                        None => (None, None),
                        Some(ContinuationCode::ReductionTail(code) | ContinuationCode::ScanAdd(code)
                            | ContinuationCode::CompactScatter(code) | ContinuationCode::SegmentedFinish(code)) => (Some(code), None),
                        Some(ContinuationCode::Scan { prefix, apply, .. }) => (Some(prefix), Some(apply)),
                    };
                    (std::slice::from_mut(main), [first, second, None])
                }
            };
            initialize.iter_mut().chain(entries.into_iter().flatten())
        }).chain(functions.iter_mut().map(|(_, code)| code))
    }
    pub(crate) fn code_mut(&mut self) -> impl Iterator<Item = &mut NativeCode> {
        Self::own_code_mut(&mut self.stages, &mut self.functions).chain(self.resources.iter_mut()
            .flat_map(|module| &mut module.images)
            .filter_map(|image| match image { crate::resource::Image::Cpu(image) => Some(image), _ => None })
            .flat_map(|image| Self::own_code_mut(&mut image.stages, &mut image.functions)))
    }
}
