//! 编译完整阶段及实际消费的集合／间接启动入口；GPU 资源装载不再调用 Shader 发射器。
use super::*;
use crate::spirv::image::{ScanShape, stage_output::{ShaderStageProduct, StageWords}};
use std::{ffi::c_void, mem::MaybeUninit, ops::Deref, ptr};

pub fn compile_program<P: Deref<Target = Program>>(program: P) -> Result<ProgramImage<P>, String> {
    crate::Compiler::available().map_err(|error| error.to_string())?.spirv(program)
}
pub(crate) fn check_shader_pages(program: &Program) -> Result<(), &'static str> {
    if !program.stages().is_empty() && !crate::ir::dataflow::shader_pages_fit(program, PAGE_BYTES) {
        return Err("GPU 页寻址要求单条记录能容纳于一个物理页");
    }
    Ok(())
}

fn compile_stages(worker: &crate::compiler::Worker, program: &Program) -> Result<(ExecutionPlan, Vec<StageCode>), String> {
    if program.target() == crate::ast::Target::Cpu {
        return Err("CPU 专属程序不能提交给 GPU".into());
    }
    check_shader_pages(program)?;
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
struct StageEntryInput {
    shape: ScanShape,
    prefix: u32,
    root_add: u32,
    keys: usize,
    prefix_binding: usize,
    prefix_word: u32,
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
    words: StageWords,
    shared_bytes: u64,
    emitted: u32,
}

#[repr(C)]
struct StageFinishName { data: *const u8, length: usize }

#[repr(C)]
struct StageEntrySink {
    context: *mut c_void,
    prepare: unsafe extern "C" fn(*mut c_void, ShaderPass, u32),
    emit: unsafe extern "C" fn(*mut c_void, StageEntryRequest, u32, TextureSampling) -> StageShaderResult,
    texture: unsafe extern "C" fn(*mut c_void, usize),
    complete: unsafe extern "C" fn(*mut c_void, *const ShaderStageProduct, u32, StageFinishName),
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_stage::emit_stage_product"]
    fn emit_stage_product(input: StageEntryInput, sink: StageEntrySink);
}

struct StageEmission<'a> {
    program: &'a Program,
    stage: &'a Stage,
    inputs: crate::ir::dataflow::InputFragments,
    tiles: PlacedTiles,
    features: ProgramShaderFeatures,
    layout: ExecutionStage,
    kernels: [Option<PreparedReduction<'a>>; 4],
    original_facts: Option<ShaderStageFacts>,
    product: MaybeUninit<StageCode>,
    error: Option<&'static str>,
}

unsafe extern "C" fn prepare(context: *mut c_void, pass: ShaderPass, slot: u32) {
    let emission = unsafe { &mut *context.cast::<StageEmission>() };
    emission.kernels[slot as usize] = prepare_reduction(emission.stage, pass);
}

unsafe extern "C" fn emit_entry(context: *mut c_void, request: StageEntryRequest,
    kernel: u32, textures: TextureSampling) -> StageShaderResult {
    let emission = unsafe { &mut *context.cast::<StageEmission>() };
    let stage = emission.stage;
    let facts = (request.flags & 4 != 0).then(|| &*emission.original_facts.get_or_insert_with(|| {
        ShaderStageFacts::new(&stage.operation, &stage.code, &stage.registers, true, true)
    }));
    let reduction = if kernel == 4 { None } else { emission.kernels[kernel as usize].as_ref() };
    match emit_shader(emission.program, stage, request.pass, &emission.inputs, &emission.tiles,
        emission.features, reduction, facts, request.flags & 1 != 0, textures) {
        Ok((words, shared_bytes)) => StageShaderResult { words: StageWords::from(words), shared_bytes, emitted: 1 },
        Err(error) => {
            emission.error = Some(error);
            StageShaderResult::default()
        }
    }
}

unsafe extern "C" fn texture(context: *mut c_void, slot: usize) {
    unsafe { &mut *context.cast::<StageEmission>() }.layout.texture_slots.push(slot);
}

unsafe extern "C" fn complete(context: *mut c_void, product: *const ShaderStageProduct, ready: u32,
    name: StageFinishName) {
    let emission = unsafe { &mut *context.cast::<StageEmission>() };
    // Blink transfers every completed word buffer once.
    let product = unsafe { product.read() };
    if ready != 0 {
        let name = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(name.data, name.length)) };
        let (code, shared_bytes) = unsafe { product.into_stage(name) };
        emission.layout.shared_bytes = shared_bytes;
        emission.product.write(code);
    } else {
        unsafe { product.discard() };
    }
}

pub(crate) fn compile_stage(
    program: &Program, i: usize, requirements: DeviceRequirements, buffers: ExecutionBuffers,
) -> Result<(ExecutionStage, StageCode), &'static str> {
    let stage = &program.stages()[i];
    let (tile_layout, inputs) = shader_stage_inputs(stage);
    // Stage metadata describes the logical input words; the shader loads each placed wide cell once.
    let layout = ExecutionStage::from_stage(stage, crate::ir::dataflow::input_snapshot_words(&inputs));
    let features = ProgramShaderFeatures::new(requirements, buffers);
    let (root_add, keys) = match &stage.operation {
        Operation::ScanExclusive(scan) => (scan.needs_root_add(program), 0),
        Operation::CustomScan(scan) => (scan.needs_root_add(program), 0),
        Operation::StableSort(sort) => (false, sort.keys.len()),
        _ => (false, 0),
    };
    let shape = ScanShape::new(
        (&stage.operation).into(), stage.selection.is_some(), program.buffers[stage.domain].count,
    );
    let (prefix_binding, prefix_word) = stage.prefix.map_or((0, 0), |prefix| (prefix.binding, prefix.word));
    let input = StageEntryInput {
        shape, prefix: u32::from(stage.prefix.is_some()), root_add: u32::from(root_add),
        keys, prefix_binding, prefix_word, workgroup_width: layout.workgroup_width(),
        textures: StageTextureBindings {
            bindings: program.textures.as_ptr().cast(),
            count: program.textures.len(),
            declaration: texture_declaration,
        },
    };
    let mut emission = StageEmission {
        program, stage, inputs, tiles: tile_layout, features, layout,
        kernels: [None, None, None, None], original_facts: None, product: MaybeUninit::uninit(), error: None,
    };
    let host = StageEntrySink {
        context: ptr::from_mut(&mut emission).cast(), prepare, emit: emit_entry, texture, complete,
    };
    unsafe { emit_stage_product(input, host) };
    match emission.error {
        Some(error) => Err(error),
        // The producer publishes the stage after its last successful shader.
        None => Ok((emission.layout, unsafe { emission.product.assume_init() })),
    }
}
