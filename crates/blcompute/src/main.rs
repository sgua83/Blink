use blanguage::{
    ExecutableProgram, ToolArgument, ToolArguments,
    ast::{Access, TextureDimension},
    ir::{ProgramInterface, Scalar},
};
use blcompute::{
    Dataset, Result, Value,
    cpu::{CpuDataset, CpuProgram, TextureInput},
    vulkan::{Completed, Device},
};
use std::{ffi::c_void, time::Instant};


#[repr(u32)]
enum RunnerProgramStatus {
    Failed,
    Ready,
    Missing,
    Conditional,
    NativeBindings,
}

#[repr(C)]
struct RunnerProgram {
    datasets: usize,
    textures: usize,
    texture_elements: usize,
    uniforms: usize,
}

#[repr(u32)]
#[allow(dead_code)] // Constructed by the B command.
enum RunnerInput {
    DataFile,
    DataCount,
    Texture,
    Value,
}

#[repr(u32)]
#[allow(dead_code)] // Constructed by the B command.
enum RunnerDiagnostic {
    MissingProgram,
    ConditionalProgram,
    MissingValue,
    NonTextValue,
}

#[repr(C)]
struct RunnerCommandHost {
    context: *mut c_void,
    diagnostic: unsafe extern "C-unwind" fn(*mut c_void, *const u8, usize),
    help: unsafe extern "C-unwind" fn(*mut c_void, *const u8, usize),
    version: unsafe extern "C-unwind" fn(*mut c_void),
    prepare: unsafe extern "C-unwind" fn(
        *mut c_void,
        usize,
        usize,
        usize,
        u32,
        *mut RunnerProgram,
    ) -> RunnerProgramStatus,
    named_error: unsafe extern "C-unwind" fn(*mut c_void, RunnerDiagnostic, usize),
    texture_elements: unsafe extern "C-unwind" fn(*mut c_void, usize) -> usize,
    uniform_elements: unsafe extern "C-unwind" fn(*mut c_void, usize) -> usize,
    bind: unsafe extern "C-unwind" fn(*mut c_void, RunnerInput, usize, usize, usize) -> u32,
    keep_output: unsafe extern "C-unwind" fn(*mut c_void, usize) -> u32,
    begin: unsafe extern "C-unwind" fn(*mut c_void),
    run_cpu: unsafe extern "C-unwind" fn(*mut c_void) -> u32,
    run_gpu: unsafe extern "C-unwind" fn(*mut c_void, u32) -> u32,
    make_output_dir: unsafe extern "C-unwind" fn(*mut c_void, usize) -> u32,
    write_output: unsafe extern "C-unwind" fn(*mut c_void, usize, usize) -> u32,
    finish: unsafe extern "C-unwind" fn(*mut c_void),
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.cli::run_runner_command"]
    fn run_runner_command(args: *const ToolArgument, count: usize, host: RunnerCommandHost);
}

enum RunnerResult {
    Cpu(Vec<CpuDataset>),
    Gpu(Device, Completed),
}

enum ProgramInput {
    Source(ExecutableProgram),
    Image(blanguage::spirv::ProgramImage<ExecutableProgram>),
}
impl ProgramInput {
    fn interface(&self) -> &dyn ProgramInterface {
        match self {
            Self::Source(program) => program,
            Self::Image(image) => image.program(),
        }
    }
}
struct RunnerInvocation<'a> {
    arguments: &'a ToolArguments,
    program: Option<ProgramInput>,
    datasets: Vec<Dataset>,
    textures: Vec<TextureInput>,
    values: Vec<Value>,
    outputs: Vec<(usize, String)>,
    start: Option<Instant>,
    result: Option<RunnerResult>,
    failure: Option<Box<dyn std::error::Error + Send + Sync>>,
}

fn error(message: impl Into<String>) -> Box<dyn std::error::Error + Send + Sync> {
    std::io::Error::other(message.into()).into()
}

impl RunnerInvocation<'_> {
    fn program(&self) -> &dyn ProgramInterface {
        self.program.as_ref().unwrap().interface()
    }

    fn remember(&mut self, result: Result<()>) -> u32 {
        self.failure = result.err();
        u32::from(self.failure.is_none())
    }

    fn bind(
        &mut self,
        kind: RunnerInput,
        binding: usize,
        component: usize,
        arg: usize,
    ) -> Result<()> {
        match kind {
            RunnerInput::DataFile => {
                let path = self.arguments.path(arg);
                let data = Dataset::read_data(self.program(), binding, &path)?;
                self.datasets.push(data);
            }
            RunnerInput::DataCount => {
                let source = &self.arguments.native()[arg];
                let count = std::str::from_utf8(&source.as_encoded_bytes()[1..])?.parse()?;
                let data = Dataset::new(self.program(), binding, count)?;
                self.datasets.push(data);
            }
            RunnerInput::Texture => {
                let path = self.arguments.path(arg);
                let texture = match self.program().textures()[binding].dimension() {
                    TextureDimension::D2 => blcompute::Texture2D::read(&path)?.into(),
                    TextureDimension::D3 => blcompute::Texture3D::read(&path)?.into(),
                };
                self.textures.push(texture);
            }
            RunnerInput::Value => {
                let scalar = self.program().uniforms()[binding].ty.components[component].0;
                let value = self.arguments.native()[arg].as_text().unwrap();
                self.values.push(match scalar {
                    Scalar::F32 => Value::F32(value.parse()?),
                    Scalar::F64 => Value::F64(value.parse()?),
                    Scalar::U32 => Value::U32(value.parse()?),
                    Scalar::I32 => Value::I32(value.parse()?),
                    Scalar::Bool => Value::Bool(value.parse()?),
                    Scalar::U64 => Value::U64(value.parse()?),
                    Scalar::I64 => Value::I64(value.parse()?),
                    Scalar::U8 => Value::U8(value.parse()?),
                    Scalar::I8 => Value::I8(value.parse()?),
                    Scalar::U16 => Value::U16(value.parse()?),
                    Scalar::I16 => Value::I16(value.parse()?),
                });
            }
        }
        Ok(())
    }

    fn run_cpu(&mut self) -> Result<()> {
        let ProgramInput::Source(program) = self.program.take().unwrap() else {
            return Err(error("GPU 库只能由 Vulkan 执行"));
        };
        let program = CpuProgram::new(program)?;
        let bindings = blcompute::cpu::Bindings {
            datasets: std::mem::take(&mut self.datasets),
            textures: std::mem::take(&mut self.textures),
        };
        let done = program
            .run_owned(bindings, &self.values)
            .map_err(|(error, _)| error)?;
        self.result = Some(RunnerResult::Cpu(done.into_datasets()));
        Ok(())
    }

    fn run_gpu(&mut self, timestamps: bool) -> Result<()> {
        let image = match self.program.take().unwrap() {
            ProgramInput::Source(program) => blanguage::spirv::compile_program(program).map_err(error)?,
            ProgramInput::Image(image) => image,
        };
        let device = Device::for_program(image.program())?;
        println!("GPU {}", device.name());
        let compiled = device.load(image)?.with_timestamps(timestamps)?;
        let datasets = std::mem::take(&mut self.datasets)
            .into_iter()
            .map(|data| device.upload(data))
            .collect::<Result<Vec<_>>>()?;
        let textures = std::mem::take(&mut self.textures)
            .iter()
            .map(|texture| match texture {
                TextureInput::D2(t) => device.upload_texture(t).map(Into::into),
                TextureInput::D3(t) => device.upload_texture3d(t).map(Into::into),
            })
            .collect::<Result<Vec<_>>>()?;
        let bindings = blcompute::vulkan::Bindings {
            datasets,
            accelerations: Vec::new(),
            textures,
        };
        let done = compiled
            .submit(bindings, &self.values)?
            .wait()
            .map_err(|(error, _)| error)?;
        match &done.timings {
            Some(timings) => println!("GPU_program_ms={:.3}", timings.elapsed_ms),
            None => println!("GPU_program_timestamps=not_collected"),
        }
        self.result = Some(RunnerResult::Gpu(device, done));
        Ok(())
    }

    fn write_output(&self, directory: usize, index: usize) -> Result<()> {
        let (binding, name) = &self.outputs[index];
        let path = self.arguments.path(directory).join(format!("{name}.bldata"));
        match self.result.as_ref().unwrap() {
            RunnerResult::Cpu(data) => data[*binding].write_data(&path, 1),
            RunnerResult::Gpu(device, done) => device
                .download(&done.datasets()[*binding])?
                .write_data(&path, 1),
        }
    }
}

// The command borrows the invocation synchronously. Callback arrays and indices
// refer to the arguments or the live program in that same invocation.
unsafe extern "C-unwind" fn diagnostic(ctx: *mut c_void, bytes: *const u8, length: usize) {
    let text = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes, length)) };
    unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() }.failure = Some(error(text));
}

unsafe extern "C-unwind" fn help(_: *mut c_void, bytes: *const u8, length: usize) {
    let text = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes, length)) };
    println!("{text}");
}

unsafe extern "C-unwind" fn version(_: *mut c_void) {
    println!("Blink runner {}", include_str!("../../../VERSION").trim());
}

unsafe extern "C-unwind" fn prepare(
    ctx: *mut c_void,
    module: usize,
    root: usize,
    name: usize,
    image: u32,
    out: *mut RunnerProgram,
) -> RunnerProgramStatus {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let program = if image != 0 {
        let name = run.arguments.native()[name].as_text().unwrap();
        // The explicitly selected library is a trusted executable input.
        match unsafe { blcompute::gpu_plugin::load(&run.arguments.path(module), name) } {
            Ok(image) => ProgramInput::Image(image),
            Err(failure) => {
                run.failure = Some(failure.into());
                return RunnerProgramStatus::Failed;
            }
        }
    } else {
        let compiled = blanguage::compile_entry(
            &run.arguments.path(module),
            &run.arguments.path(root),
            run.arguments.native()[name].as_text().unwrap(),
        );
        let compiled = match compiled {
            Ok(compiled) => compiled,
            Err(failure) => {
                run.failure = Some(failure.into());
                return RunnerProgramStatus::Failed;
            }
        };
        let Some(program) = compiled.programs.into_iter().next() else {
            return if compiled.templates.is_empty() {
                RunnerProgramStatus::Missing
            } else {
                RunnerProgramStatus::Conditional
            };
        };
        ProgramInput::Source(program)
    };
    let interface = program.interface();
    if !interface.accelerations().is_empty()
        || interface.buffers().iter().any(|b| b.ty.contains_views())
    {
        return RunnerProgramStatus::NativeBindings;
    }
    unsafe {
        out.write(RunnerProgram {
            datasets: interface.buffers().len(),
            textures: interface.textures().len(),
            texture_elements: interface.textures().iter().map(|texture| texture.elements() as usize).sum(),
            uniforms: interface.uniforms().len(),
        });
    }
    run.program = Some(program);
    RunnerProgramStatus::Ready
}

unsafe extern "C-unwind" fn named_error(ctx: *mut c_void, kind: RunnerDiagnostic, index: usize) {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    run.failure = Some(error(match kind {
        RunnerDiagnostic::MissingProgram => {
            let name = run.arguments.native()[index].as_text().unwrap();
            format!("没有公开 program {name}")
        }
        RunnerDiagnostic::ConditionalProgram => {
            let name = run.arguments.native()[index].as_text().unwrap();
            format!(
                "{name} 具有前缀域前置条件，需要具有域所有权的原生绑定，或通过满足条件的 program 组合成无前置条件入口"
            )
        }
        RunnerDiagnostic::MissingValue => {
            format!("缺少参数 {}", run.program().uniforms()[index].name)
        }
        RunnerDiagnostic::NonTextValue => format!(
            "参数 {} 不是UTF-8文本",
            run.program().uniforms()[index].name
        ),
    }));
}

unsafe extern "C-unwind" fn texture_elements(ctx: *mut c_void, index: usize) -> usize {
    unsafe { &*ctx.cast::<RunnerInvocation<'_>>() }
        .program()
        .textures()[index]
        .elements() as usize
}

unsafe extern "C-unwind" fn uniform_elements(ctx: *mut c_void, index: usize) -> usize {
    unsafe { &*ctx.cast::<RunnerInvocation<'_>>() }
        .program()
        .uniforms()[index]
        .ty
        .components
        .len()
}

unsafe extern "C-unwind" fn bind(
    ctx: *mut c_void,
    kind: RunnerInput,
    binding: usize,
    component: usize,
    arg: usize,
) -> u32 {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let result = run.bind(kind, binding, component, arg);
    run.remember(result)
}

unsafe extern "C-unwind" fn keep_output(ctx: *mut c_void, index: usize) -> u32 {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let buffer = &run.program().buffers()[index];
    if buffer.access == Access::Read {
        return 0;
    }
    run.outputs.push((index, buffer.name.clone()));
    1
}

unsafe extern "C-unwind" fn begin(ctx: *mut c_void) {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    match run.program.as_ref().unwrap() {
        ProgramInput::Source(program) => println!("{}", program.describe()),
        ProgramInput::Image(image) => println!("GPU library program {}", image.program().name()),
    }
    run.start = Some(Instant::now());
}

unsafe extern "C-unwind" fn run_cpu(ctx: *mut c_void) -> u32 {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let result = run.run_cpu();
    run.remember(result)
}

unsafe extern "C-unwind" fn run_gpu(ctx: *mut c_void, timestamps: u32) -> u32 {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let result = run.run_gpu(timestamps != 0);
    run.remember(result)
}

unsafe extern "C-unwind" fn make_output_dir(ctx: *mut c_void, index: usize) -> u32 {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let result = std::fs::create_dir_all(run.arguments.path(index)).map_err(Into::into);
    run.remember(result)
}

unsafe extern "C-unwind" fn write_output(ctx: *mut c_void, path: usize, index: usize) -> u32 {
    let run = unsafe { &mut *ctx.cast::<RunnerInvocation<'_>>() };
    let result = run.write_output(path, index);
    run.remember(result)
}

unsafe extern "C-unwind" fn finish(ctx: *mut c_void) {
    let run = unsafe { &*ctx.cast::<RunnerInvocation<'_>>() };
    println!(
        "compute_elapsed_ms={:.3}",
        run.start.unwrap().elapsed().as_secs_f64() * 1000.0
    );
}

fn main() -> Result<()> {
    let tool_args = ToolArguments::read();
    let args = tool_args.native();
    let mut invocation = RunnerInvocation {
        arguments: &tool_args,
        program: None,
        datasets: Vec::new(),
        textures: Vec::new(),
        values: Vec::new(),
        outputs: Vec::new(),
        start: None,
        result: None,
        failure: None,
    };
    let host = RunnerCommandHost {
        context: std::ptr::from_mut(&mut invocation).cast(),
        diagnostic,
        help,
        version,
        prepare,
        named_error,
        texture_elements,
        uniform_elements,
        bind,
        keep_output,
        begin,
        run_cpu,
        run_gpu,
        make_output_dir,
        write_output,
        finish,
    };
    unsafe { run_runner_command(args.as_ptr(), args.len(), host) };
    invocation.failure.map_or(Ok(()), Err)
}
