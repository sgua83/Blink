//! 编译完整阶段及实际消费的集合／间接启动入口；GPU 资源装载不再调用 Shader 发射器。
use super::*;
use crate::spirv::image::{ScanShape, stage_output::{ShaderStageProduct, StageWords}};
use std::{ffi::c_void, mem::MaybeUninit, ops::Deref};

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

#[allow(dead_code)] // Passed by bootstrap.spirv_envelope.
#[repr(u32)]
enum EntryKernel { None, PrepareMain, PrepareTail, PrepareAdd, Temporary, Main, Tail, Add }

#[repr(C)]
struct StageEntryInput {
    shape: ScanShape,
    prefix: u32,
    root_add: u32,
    keys: usize,
    prefix_binding: usize,
    prefix_word: u32,
    workgroup_width: u32,
}

#[repr(C)]
struct StageEntryRequest {
    pass: ShaderPass,
    kernel: EntryKernel,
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
struct StageEntrySink {
    context: *mut c_void,
    emit: unsafe extern "C" fn(*mut c_void, StageEntryRequest) -> StageShaderResult,
    complete: unsafe extern "C" fn(*mut c_void, *const ShaderStageProduct, u32),
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_envelope::emit_stage_product"]
    fn emit_stage_product(input: StageEntryInput, sink: StageEntrySink);
}

struct StageAssembly<F> {
    emit: F,
    product: MaybeUninit<(StageCode, u64)>,
    error: Option<&'static str>,
}

fn compile_entries<F>(input: StageEntryInput, emit: F) -> Result<(StageCode, u64), &'static str>
where
    F: FnMut(StageEntryRequest) -> Result<(Vec<u32>, u64), &'static str>,
{
    unsafe extern "C" fn emit_entry<F>(context: *mut c_void, request: StageEntryRequest) -> StageShaderResult
    where
        F: FnMut(StageEntryRequest) -> Result<(Vec<u32>, u64), &'static str>,
    {
        let assembly = unsafe { &mut *context.cast::<StageAssembly<F>>() };
        match (assembly.emit)(request) {
            Ok((words, shared_bytes)) => StageShaderResult { words: StageWords::from(words), shared_bytes, emitted: 1 },
            Err(error) => {
                assembly.error = Some(error);
                StageShaderResult::default()
            }
        }
    }

    unsafe extern "C" fn complete<F>(context: *mut c_void, product: *const ShaderStageProduct, ready: u32) {
        let assembly = unsafe { &mut *context.cast::<StageAssembly<F>>() };
        // Blink keeps the descriptor array live through this call and transfers each word buffer once.
        let product = unsafe { product.read() };
        if ready != 0 {
            assembly.product.write(unsafe { product.into_stage() });
        } else {
            unsafe { product.discard() };
        }
    }

    let mut assembly = StageAssembly { emit, product: MaybeUninit::uninit(), error: None };
    let context = std::ptr::from_mut(&mut assembly).cast();
    unsafe { emit_stage_product(input, StageEntrySink { context, emit: emit_entry::<F>, complete: complete::<F> }); }
    match assembly.error {
        Some(error) => Err(error),
        // The native producer completes the product after the last successful entry.
        None => Ok(unsafe { assembly.product.assume_init() }),
    }
}

pub(crate) fn compile_stage(
    program: &Program, i: usize, requirements: DeviceRequirements, buffers: ExecutionBuffers,
) -> Result<(ExecutionStage, StageCode), &'static str> {
    let stage = &program.stages()[i];
    let (tile_layout, inputs) = shader_stage_inputs(stage);
    // Stage metadata describes the logical input words; the shader loads each placed wide cell once.
    let mut layout = ExecutionStage::from_stage(stage, crate::ir::dataflow::input_snapshot_words(&inputs));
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
    };
    let mut texture_offsets = Vec::new();
    let mut used_textures = Vec::new();
    if program.textures.iter().any(|binding| binding.kind == TextureBindingKind::Storage2D) {
        let mut slots = 0;
        for texture in &program.textures {
            texture_offsets.push(slots);
            slots += texture.elements() as usize;
        }
        used_textures.resize(slots, 0);
    }
    let mut original_facts = None;
    let mut main_kernel = None;
    let mut tail_kernel = None;
    let mut add_kernel = None;
    let (code, shared_bytes) = compile_entries(input, |request| {
        const SUMMARY: u32 = 1;
        const SHARED_FACTS: u32 = 4;
        let pass = request.pass;
        let temporary;
        let kernel = match request.kernel {
            EntryKernel::None => None,
            EntryKernel::PrepareMain => {
                main_kernel = prepare_reduction(stage, pass);
                main_kernel.as_ref()
            }
            EntryKernel::PrepareTail => {
                tail_kernel = prepare_reduction(stage, pass);
                tail_kernel.as_ref()
            }
            EntryKernel::PrepareAdd => {
                add_kernel = prepare_reduction(stage, pass);
                add_kernel.as_ref()
            }
            EntryKernel::Temporary => {
                temporary = prepare_reduction(stage, pass);
                temporary.as_ref()
            }
            EntryKernel::Main => main_kernel.as_ref(),
            EntryKernel::Tail => tail_kernel.as_ref(),
            EntryKernel::Add => add_kernel.as_ref(),
        };
        let facts = (request.flags & SHARED_FACTS != 0)
            .then(|| &*original_facts.get_or_insert_with(|| {
                ShaderStageFacts::new(&stage.operation, &stage.code, &stage.registers, true, true)
            }));
        emit_shader(
            program, stage, pass, &inputs, &tile_layout, features, kernel, facts,
            request.flags & SUMMARY != 0, &texture_offsets, &mut used_textures,
        )
    })?;
    layout.shared_bytes = shared_bytes;
    layout.texture_slots.extend(used_textures.into_iter().enumerate().filter_map(|(slot, used)| {
        (used != 0).then_some(slot)
    }));
    Ok((layout, code))
}
