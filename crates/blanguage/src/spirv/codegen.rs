//! 按 SPIR-V 1.4 标准直接编码；不调用 HLSL/GLSL 或第三方编译器。
use crate::ir::*;
use crate::ir::dataflow::{self, Node, ShaderInstructions, Span};
use super::image::EntryOperation;
use crate::ir::{ScalarBinaryOp, layout::ScalarCode};
use super::{PAGE_BYTES, PREFIX_LEVELS, SCAN_WIDTH, ProgramImage, ShaderCode, StageCode};
#[path = "program.rs"]
pub(crate) mod program;
pub use program::compile_program;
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
use std::collections::BTreeMap;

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

#[repr(C)]
struct ShaderModuleRequest {
    operation: EntryOperation,
    pass: EntryPass,
    selected: u32,
    summary_words: u32,
    scan_width: u32,
    numeric: u32,
    float64: u32,
    integer8: u32,
    integer16: u32,
    acceleration: u32,
    position_fetch: u32,
    descriptor_indexing: u32,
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
struct ProgramShaderFeatures {
    float64: bool,
    integer8: bool,
    integer16: bool,
    acceleration: bool,
    descriptor_indexing: bool,
    buffers: ExecutionBuffers,
}

impl ProgramShaderFeatures {
    fn new(requirements: DeviceRequirements, buffers: ExecutionBuffers) -> Self {
        Self {
            float64: requirements.float64,
            integer8: requirements.integer8,
            integer16: requirements.integer16,
            acceleration: requirements.ray_query,
            descriptor_indexing: requirements.texture_indexing,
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
    program::check_shader_pages(program)?;
    let (layout, inputs) = shader_stage_inputs(stage);
    let (float64, integer8, integer16, buffers) = crate::ir::dataflow::shader_requirements(program);
    let features = ProgramShaderFeatures {
        float64, integer8, integer16,
        acceleration: !program.accelerations.is_empty(),
        descriptor_indexing: program.requires_texture_indexing(),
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
    let reduction = prepare_reduction(stage, pass);
    emit_shader(program, stage, pass, &inputs, &layout, features, reduction.as_ref(), None, true, &[], &mut [])
        .map(|(words, _)| words)
}
fn shader_stage_inputs(
    stage: &Stage,
) -> (PlacedTiles, crate::ir::dataflow::InputFragments) {
    let (layout, inputs, _) = stage.tile_layout(true);
    (layout, inputs)
}
#[allow(dead_code)]
#[repr(u32)]
enum KernelPreparation {
    Original,
    ProjectIdentity,
    Identity,
    Combine,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_envelope::custom_kernel_preparation"]
    fn custom_kernel_preparation(pass: EntryPass, segmented: u32) -> KernelPreparation;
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

fn prepare_reduction(stage: &Stage, pass: ShaderPass) -> Option<PreparedReduction<'_>> {
    let (reduction, segmented) = match &stage.operation {
        Operation::CustomReduce(value)
        | Operation::CustomScan(CustomScan { values: value, .. }) => (value, false),
        Operation::CustomSegmentedReduce(value) => (&value.values, true),
        _ => return None,
    };
    let (project, identity) = match unsafe { custom_kernel_preparation(pass.kind, u32::from(segmented)) } {
        KernelPreparation::Original => return None,
        KernelPreparation::ProjectIdentity => (true, true),
        KernelPreparation::Identity => (false, true),
        KernelPreparation::Combine => (false, false),
    };
    let kernel = crate::optimize::reduction_parts(reduction, project, identity, None);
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
    phases: Vec<TilePhase<'stage>>,
}

unsafe extern "C" fn load_tile_phases(context: *mut std::ffi::c_void) -> Span {
    let source = unsafe { &mut *context.cast::<ShaderTilePhases<'_>>() };
    source.phases = source.stage.tile_phases();
    Span::slice(&source.phases)
}

unsafe extern "C" fn tile_phase(phases: *const std::ffi::c_void, index: usize) -> TilePhaseView {
    let phase = unsafe { &*phases.cast::<TilePhase<'_>>().add(index) };
    let step = phase.step.map_or(Node::EMPTY, Node::instruction);
    TilePhaseView { code: Span::slice(phase.code), step, saved: Span::slice(&phase.saved) }
}

#[repr(C)]
struct ShaderCount {
    binding: usize,
    word: u32,
    present: u32,
}

#[repr(C)]
struct ShaderDomainSource {
    domain: usize,
    prefix: ShaderCount,
    selection: ShaderCount,
    capacity: u32,
    fixed_capacity: u32,
    indirect: usize,
    auxiliary: usize,
    selection_target: usize,
    scan_source: usize,
    segment_counter: usize,
    segment_count_word: u32,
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
struct ShaderAssemblyInput {
    module_request: ShaderModuleRequest,
    pass: ShaderPass,
    domain: ShaderDomainSource,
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

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_envelope::assemble_shader_stage"]
    fn assemble_shader_stage(input: ShaderAssemblyInput, code: &dataflow::ShaderCodeRequirements,
        source: ShaderAssemblySource, output: ShaderOutput) -> ShaderAssemblyResult;
}

unsafe extern "C" fn reserve_shader_output(context: *mut std::ffi::c_void, capacity: usize) -> *mut u32 {
    let words = unsafe { &mut *context.cast::<Vec<u32>>() };
    words.reserve_exact(capacity);
    words.as_mut_ptr()
}

fn emit_shader(
    program: &Program, original_stage: &Stage, request: ShaderPass,
    inputs: &crate::ir::dataflow::InputFragments, layout: &PlacedTiles,
    program_features: ProgramShaderFeatures, reduction: Option<&PreparedReduction<'_>>,
    shared_original_facts: Option<&ShaderStageFacts>, publishes_summary: bool,
    texture_offsets: &[usize], used_textures: &mut [u8],
) -> Result<(Vec<u32>, u64), &'static str> {
    let numeric_pass = request.numeric != 0;
    let local_facts;
    let empty_tiles;
    let stage = original_stage;
    let (code, registers, locals, tile_layout, tile_width, facts) = match reduction {
        Some(prepared) => {
            empty_tiles = PlacedTiles {
                words: Vec::new(),
                extents: Default::default(),
            };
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
    let ProgramShaderFeatures { float64, integer8, integer16, acceleration, descriptor_indexing, buffers } = program_features;
    let summary_words = match &stage.operation {
        Operation::Reduce(r) => r.ty.size.div_ceil(4),
        Operation::CustomReduce(r) => r.ty.size.div_ceil(4),
        Operation::CustomScan(r) => r.summary_words() as u32,
        Operation::CustomSegmentedReduce(r) => r.summary_words() as u32,
        Operation::ScanExclusive(r) => r.summary_words() as u32,
        Operation::SegmentedReduce(r) => r.summary_words() as u32,
        _ => 1,
    };
    let module_request = ShaderModuleRequest {
        operation: EntryOperation::from(&stage.operation),
        pass: request.kind,
        selected: u32::from(stage.selection.is_some()),
        summary_words,
        scan_width: SCAN_WIDTH,
        numeric: request.numeric,
        float64: u32::from(float64),
        integer8: u32::from(integer8),
        integer16: u32::from(integer16),
        acceleration: u32::from(acceleration),
        position_fetch: facts.ray_queries.position_fetch,
        descriptor_indexing: u32::from(descriptor_indexing),
    };
    let prefix = ShaderCount {
        binding: stage.prefix.map_or(0, |prefix| prefix.binding),
        word: stage.prefix.map_or(0, |prefix| prefix.word),
        present: u32::from(stage.prefix.is_some()),
    };
    let selection = ShaderCount {
        binding: stage.selection.map_or(0, |selection| selection.binding),
        word: stage.selection.map_or(0, |selection| selection.word),
        present: u32::from(stage.selection.is_some()),
    };
    let capacity = if request.arguments != 0 { program.buffers[stage.domain].count } else { None };
    let segment_count = match &stage.operation {
        Operation::SegmentedReduce(reduction) => Some(&reduction.count),
        _ => None,
    };
    let domain = ShaderDomainSource {
        domain: stage.domain,
        prefix, selection,
        capacity: capacity.unwrap_or(0),
        fixed_capacity: u32::from(capacity.is_some()),
        indirect: buffers.indirect,
        auxiliary: buffers.auxiliary,
        selection_target: buffers.selection(),
        scan_source: buffers.scan_source(),
        segment_counter: segment_count.map_or(0, |count| count.binding),
        segment_count_word: segment_count.map_or(0, |count| count.word),
    };
    let tile = ShaderTileLayout {
        width: tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH),
        present: u32::from(tile_width.is_some()),
        narrow_cells: tile_layout.extents.narrow as u64,
        wide_cells: tile_layout.extents.wide as u64,
        scratch_words: if tile_width.is_some() && request.kind == EntryPass::Main { stage.tile_scratch_bytes() / 4 } else { 0 },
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
    let input = ShaderAssemblyInput {
        module_request,
        pass: request,
        domain, tile, paging, storage,
        operation: Node::operation(&stage.operation),
        custom_kernel: kernel.as_ref().map_or(std::ptr::null(), std::ptr::from_ref),
        buffers: Span::slice(&program.buffers),
        textures: program.textures.len(),
        accelerations: program.accelerations.len(),
        uniform_bytes: program.uniform_bytes,
        publishes_summary: u32::from(publishes_summary),
    };
    let mut declarations = FunctionStorage { declarations: locals, locals: locals.iter() };
    let mut phases = ShaderTilePhases { stage, phases: Vec::new() };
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
        textures: TextureSampling {
            bindings: program.textures.as_ptr().cast(),
            offsets: texture_offsets.as_ptr(),
            used: if used_textures.is_empty() { std::ptr::null_mut() } else { used_textures.as_mut_ptr() },
            declaration: texture_declaration,
        },
        scalar: value_scalar,
        binary: value_binary,
        component: layout_component,
    };
    let mut words = Vec::<u32>::new();
    let output = ShaderOutput {
        context: std::ptr::from_mut(&mut words).cast(),
        reserve: reserve_shader_output,
    };
    let result = unsafe { assemble_shader_stage(input, &facts.code, source, output) };
    if let Some(error) = result.failure.message() { return Err(error); }
    unsafe { words.set_len(result.words as usize); }
    Ok((words, result.shared_bytes))
}
