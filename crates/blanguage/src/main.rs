use std::{borrow::Cow, ffi::{OsString, c_void}, io::Write, num::NonZeroUsize, os::windows::ffi::OsStringExt, path::{Path, PathBuf}, process::ExitCode};

use blanguage::{ToolArgument as Argument, ToolArguments};
use blanguage::{
    ast::Target,
    ir::{Operation, Program, interface_layout_into},
    native::{self, ArtifactSink, ImageStage, NativeCodeSource, NativeEncoding},
    spirv::{self, ImageSource},
};
use std::{io, ptr, slice};



#[repr(C)]
struct CliOperands {
    imports: *const usize,
    import_count: usize,
    instances: *const usize,
    instance_count: usize,
    processors: *const blanguage::Processor,
    processor_count: usize,
}

impl CliOperands {
    unsafe fn slice<'a, T>(ptr: *const T, count: usize) -> &'a [T] {
        if count == 0 { &[] } else { unsafe { slice::from_raw_parts(ptr, count) } }
    }

    fn instances(&self, args: &[Argument]) -> Vec<String> {
        instances_from_indices(unsafe { Self::slice(self.instances, self.instance_count) }, args)
    }

    fn processors(&self) -> Vec<blanguage::Processor> {
        unsafe { Self::slice(self.processors, self.processor_count) }.to_vec()
    }
}

fn instances_from_indices(indices: &[usize], args: &[Argument]) -> Vec<String> {
    indices.iter().map(|&index| {
        // The parser emits instance operands only after checking their text flag.
        unsafe { parsed_text(&args[index]) }.to_owned()
    }).collect()
}

/// The operand must have passed B's text check.
unsafe fn parsed_text(arg: &Argument) -> &str {
    unsafe { std::str::from_utf8_unchecked(arg.as_encoded_bytes()) }
}

#[derive(Clone, Copy)]
#[repr(transparent)]
struct CompileCommand(u32);

#[derive(Clone, Copy)]
#[repr(transparent)]
struct CompileError(u32);

#[derive(Clone, Copy, PartialEq)]
#[repr(u32)]
enum EntryMode {
    Module,
    Application,
    Program,
    GpuProgram,
    CpuProgram,
}

#[repr(u32)]
#[expect(dead_code, reason = "B produces the selected compiler resource discriminant")]
enum CompilerResources {
    Available,
    Workers,
    Processors,
    Inherited,
}

#[repr(C)]
struct CompileCommandLine {
    command: CompileCommand,
    prefix_error: CompileError,
    error: CompileError,
    max_parameter_bytes: u32,
    command_index: usize,
    error_index: usize,
    source_index: usize,
    output_index: usize,
    root_index: usize,
    entry_index: usize,
    mode: EntryMode,
    resources: CompilerResources,
    jobs: usize,
    has_parameter_limit: u64,
}

type CommandResult = Result<(), Box<dyn std::error::Error>>;

#[repr(C)]
struct DispatchOutcome {
    error: CompileError,
    open_status: u32,
    read_kind: u32,
    read_code: u32,
    io_kind: u32,
    io_status: u32,
    missing_output: u32,
    error_index: usize,
}

#[repr(C)]
struct CompileDispatchHost {
    context: *mut c_void,
    inputs: unsafe extern "C-unwind" fn(*mut c_void, Bytes, blanguage::build::ArtifactInput, &[u8; 32]),
    spirv: unsafe extern "C-unwind" fn(*mut c_void, blanguage::spirv::SpirvByteEncoding),
    create_compiler: unsafe extern "C-unwind" fn(*mut c_void, &CompileCommandLine, &CliOperands) -> u32,
    import_interface: unsafe extern "C-unwind" fn(*mut c_void, WidePath) -> u32,
    code: unsafe extern "C-unwind" fn(*mut c_void, CodeRequest, Bytes, Bytes, u32) -> QueryValue,
    ir: unsafe extern "C-unwind" fn(*mut c_void, WidePath, WidePath, IrSelection, *const usize, usize) -> QueryValue,
    layout: unsafe extern "C-unwind" fn(*mut c_void, WidePath, WidePath, usize, usize, usize) -> QueryValue,
    x64: unsafe extern "C-unwind" fn(*mut c_void, Bytes, u64) -> QueryValue,
    compile_object: unsafe extern "C-unwind" fn(*mut c_void, &CompileCommandLine, &CliOperands),
    compile_programs: unsafe extern "C-unwind" fn(*mut c_void, ProgramRequest, usize, usize, usize) -> ProgramResults,
    report_generics: unsafe extern "C-unwind" fn(*mut c_void) -> u32,
    describe_program: unsafe extern "C-unwind" fn(*mut c_void, usize) -> Bytes,
    export_program: unsafe extern "C-unwind" fn(*mut c_void, WidePath, usize, Bytes) -> u32,
    bootstrap_build: unsafe extern "C-unwind" fn(*mut c_void),
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.cli::run_compile_command"]
    fn run_compile_command(
        arguments: *const Argument,
        paths: *const c_void,
        count: usize,
        version: Bytes,
        host: CompileDispatchHost,
    ) -> DispatchOutcome;
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::format_compile_error"]
    fn format_compile_error(error: CompileError, argument: Bytes) -> Bytes;
    #[link_name = "bootstrap.cli::release_cli_bytes"]
    fn release_cli_bytes(data: *const u8);
}

fn take_cli_text(bytes: Bytes) -> String {
    let text = unsafe { bytes.as_str() }.to_owned();
    unsafe { release_cli_bytes(bytes.data) };
    text
}

impl CompileError {
    fn result(self, args: &ToolArguments, index: usize) -> CommandResult {
        if self.0 == 0 { return Ok(()); }
        let path = (index < args.native().len()).then(|| args.path(index));
        let arg = path.as_deref().map_or(Cow::Borrowed(""), |p| p.to_string_lossy());
        Err(take_cli_text(unsafe { format_compile_error(self, arg.as_bytes().into()) }).into())
    }
}

impl CompileCommandLine {
    fn compiler(&self, processors: Vec<blanguage::Processor>) -> std::io::Result<blanguage::Compiler> {
        let compiler = match self.resources {
            CompilerResources::Available => blanguage::Compiler::available()?,
            CompilerResources::Workers => {
                // B selects Workers only after parsing a nonzero count.
                blanguage::Compiler::with_workers(unsafe { NonZeroUsize::new_unchecked(self.jobs) })
            }
            CompilerResources::Processors => blanguage::Compiler::on_processors(processors)?,
            CompilerResources::Inherited => blanguage::Compiler::bootstrap_worker()?,
        };
        Ok(if self.has_parameter_limit != 0 {
            compiler.with_max_parameter_bytes(self.max_parameter_bytes)
        } else {
            compiler
        })
    }
}
fn attach_compiler_devices(compiler: blanguage::Compiler) -> std::io::Result<blanguage::Compiler> {
    let root = std::env::current_exe()?.parent().and_then(Path::parent)
        .ok_or_else(|| std::io::Error::other("Blink 工具缺少安装根"))?.to_path_buf();
    unsafe { blcompute::compiler_devices::attach_default(compiler, &root.join("Plugins/compiler/BConditionEval/BConditionEval.blplugin")) }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

struct CompileInvocation<'a> {
    args: &'a ToolArguments,
    compiler: Option<blanguage::Compiler>,
    module_inputs: blanguage::ModuleInputs,
    interfaces: Vec<blanguage::module::CompiledInterface>,
    compilation: Option<blanguage::Compilation>,
    text: String,
    name: String,
    result: CommandResult,
}

impl CompileInvocation<'_> {
    fn compiler(&self) -> &blanguage::Compiler { self.compiler.as_ref().unwrap() }

    fn record(&mut self, result: CommandResult) -> u32 {
        match result {
            Ok(()) => 1,
            Err(error) => {
                self.result = Err(error);
                0
            }
        }
    }

    fn output(&mut self, result: Result<String, Box<dyn std::error::Error>>, offset: u64) -> QueryValue {
        match result {
            Ok(json) => {
                self.text = json;
                QueryValue { json: self.text.as_bytes().into(), name: self.name.as_bytes().into(), offset, ready: 1 }
            }
            Err(error) => {
                self.result = Err(error);
                QueryValue { json: Bytes::EMPTY, name: Bytes::EMPTY, offset: 0, ready: 0 }
            }
        }
    }

    fn program(&self, index: usize) -> &Program {
        let compilation = self.compilation.as_ref().unwrap();
        if index < compilation.programs.len() {
            &compilation.programs[index]
        } else {
            &compilation.templates[index - compilation.programs.len()]
        }
    }
}

fn run() -> CommandResult {
    let tool_args = ToolArguments::read();
    let arguments = tool_args.native();
    let mut invocation = CompileInvocation {
        args: &tool_args,
        compiler: None,
        module_inputs: Default::default(),
        interfaces: Vec::new(),
        compilation: None,
        text: String::new(),
        name: String::new(),
        result: Ok(()),
    };
    let host = CompileDispatchHost {
        context: ptr::from_mut(&mut invocation).cast(),
        inputs: command_inputs,
        spirv: command_spirv,
        create_compiler,
        import_interface,
        code: query_code,
        ir: query_ir,
        layout: query_layout,
        x64: query_x64,
        compile_object,
        compile_programs,
        report_generics: report_open_generics,
        describe_program,
        export_program: export_requested_program,
        bootstrap_build: command_bootstrap_build,
    };
    let version = include_str!("../../../VERSION").trim().as_bytes();
    let outcome = unsafe {
        run_compile_command(arguments.as_ptr(), tool_args.native_paths(), arguments.len(), version.into(), host)
    };
    invocation.result?;
    if outcome.open_status != 0 || outcome.read_kind != 0 {
        return Err(blanguage::build::artifact_read_error(outcome.open_status, outcome.read_kind, outcome.read_code).into());
    }
    if outcome.missing_output != 0 { return Err("缺少输出目录".into()); }
    if outcome.io_kind != 0 { return Err(output_error(outcome.io_kind, outcome.io_status).into()); }
    outcome.error.result(&tool_args, outcome.error_index)
}

unsafe extern "C-unwind" fn command_inputs(
    context: *mut c_void,
    artifact: Bytes,
    manifest: blanguage::build::ArtifactInput,
    digest: &[u8; 32],
) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = unsafe { manifest.report(artifact.as_bytes(), digest) }
        .map(|report| println!("{report}"))
        .map_err(|error| error as Box<dyn std::error::Error>);
}

unsafe extern "C-unwind" fn command_spirv(context: *mut c_void, report: blanguage::spirv::SpirvByteEncoding) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = report.into_result().map(|facts| println!("{facts}"));
}

unsafe extern "C-unwind" fn create_compiler(
    context: *mut c_void,
    line: &CompileCommandLine,
    operands: &CliOperands,
) -> u32 {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    match line.compiler(operands.processors()).and_then(attach_compiler_devices) {
        Ok(compiler) => {
            invocation.compiler = Some(compiler);
            1
        }
        Err(error) => {
            invocation.result = Err(error.into());
            0
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Bytes {
    data: *const u8,
    length: usize,
}
impl Bytes {
    const EMPTY: Self = Self { data: ptr::null(), length: 0 };
    unsafe fn as_bytes<'a>(self) -> &'a [u8] {
        if self.length == 0 { &[] } else { unsafe { slice::from_raw_parts(self.data, self.length) } }
    }
    unsafe fn as_str<'a>(self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(self.as_bytes()) }
    }
    unsafe fn path(&self) -> PathBuf {
        let units: Vec<_> = unsafe { self.as_bytes() }.chunks_exact(2)
            .map(|code| u16::from_le_bytes(code.try_into().unwrap())).collect();
        OsString::from_wide(&units).into()
    }
    unsafe fn deps(&self) -> Vec<blanguage::build::Dependency<'static>> {
        unsafe { self.as_bytes() }.chunks_exact(8)
            .map(|index| blanguage::build::Dependency::Unit(usize::from_le_bytes(index.try_into().unwrap())))
            .collect()
    }
}
impl From<&[u8]> for Bytes {
    fn from(bytes: &[u8]) -> Self { Self { data: bytes.as_ptr(), length: bytes.len() } }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct WidePath {
    data: *const u16,
    length: usize,
}
impl WidePath {
    unsafe fn to_path(self) -> PathBuf {
        let units = if self.length == 0 { &[] } else { unsafe { slice::from_raw_parts(self.data, self.length) } };
        OsString::from_wide(units).into()
    }
}

#[repr(C)]
struct QueryValue { json: Bytes, name: Bytes, offset: u64, ready: u32 }

#[repr(u32)]
#[expect(dead_code, reason = "the B command selects the original fact producer")]
enum CodeOperation { EntryCode, EntrySource, ImageCode, ImageSource, ObjectCode, ObjectObservedCode, ObjectSource }

#[repr(u32)]
#[expect(dead_code, reason = "the B command selects the native object query")]
enum CodeSelector { Sections, Section, Function }

#[repr(C)]
struct CodeRequest {
    operation: CodeOperation,
    selector: CodeSelector,
    source: usize,
    selected: usize,
    start: usize,
    end: usize,
}

#[repr(C)]
struct IrSelection {
    mode: EntryMode,
    first_arg: usize,
    arguments: usize,
    entry: usize,
    function: usize,
    stage: usize,
    has_stage: u64,
}

impl CompileInvocation<'_> {
    fn code(&self, request: CodeRequest, bytes: &[u8], observations: Option<&[u8]>) -> Result<String, Box<dyn std::error::Error>> {
        use blanguage::{build, object::{self, CodeSelection}};
        let range = request.start..request.end;
        let selection = || match request.selector {
            CodeSelector::Sections => CodeSelection::CodeSections,
            CodeSelector::Section => CodeSelection::Section(request.selected),
            // B emits Function after checking that the operand is UTF-8.
            CodeSelector::Function => CodeSelection::Function(unsafe { parsed_text(&self.args.native()[request.selected]) }),
        };
        let built = match request.operation {
            CodeOperation::EntryCode => build::code_facts(self.args.path(request.source).as_ref(), observations),
            CodeOperation::EntrySource => build::source_facts(self.args.path(request.source).as_ref(), range, observations),
            CodeOperation::ImageCode => build::image_code_facts(bytes, observations),
            CodeOperation::ImageSource => build::image_source_facts(bytes, range, observations),
            CodeOperation::ObjectCode => return Ok(object::code_facts(bytes, selection())?),
            CodeOperation::ObjectObservedCode => {
                return Ok(object::code_facts_with_observations(bytes, selection(), observations.unwrap())?);
            }
            CodeOperation::ObjectSource => return Ok(object::source_facts(bytes, selection(), range, observations)?),
        };
        built.map_err(|error| error.to_string().into())
    }

    fn ir(&mut self, source: &Path, root: &Path, selected: IrSelection, instance_indices: &[usize]) -> Result<String, Box<dyn std::error::Error>> {
        let interfaces = std::mem::take(&mut self.interfaces);
        let compiler = self.compiler();
        let arguments = &self.args.native()[selected.first_arg..];
        let text = |index: usize| (index != selected.arguments).then(|| unsafe { parsed_text(&arguments[index]) });
        let entry = text(selected.entry).unwrap_or("");
        let function = text(selected.function);
        Ok(match selected.mode {
            EntryMode::Application => {
                let application = compiler.compile_application_with_interfaces(source, root, entry, interfaces)?;
                if let Some(name) = function {
                    application.function_ir_json(name).ok_or_else(|| format!("本次应用没有保留普通函数 {name}"))?
                } else { application.ir_json() }
            }
            EntryMode::Program | EntryMode::GpuProgram | EntryMode::CpuProgram => {
                let compilation = compiler.compile_entry_with_interfaces(source, root, entry, interfaces)?;
                let program = compilation.programs.iter().map(|p| &**p)
                    .chain(compilation.templates.iter().map(|p| &**p)).next().ok_or("本次入口没有并行IR")?;
                if selected.has_stage != 0 {
                    let stage = selected.stage;
                    program.stages().get(stage).ok_or_else(|| format!("本次入口只有{}个优化后阶段，没有阶段{stage}", program.stages().len()))?.ir_json()
                } else { program.ir_json() }
            }
            EntryMode::Module => {
                let instances = instances_from_indices(instance_indices, arguments);
                let module = compiler.compile_native_module_with_interfaces(source, root, interfaces, &instances)?;
                if let Some(name) = function {
                    module.function_ir_json(name).ok_or_else(|| format!("本次模块没有保留普通函数 {name}"))?
                } else { module.ir_json() }
            }
        })
    }
}

unsafe extern "C-unwind" fn query_code(
    context: *mut c_void, request: CodeRequest, bytes: Bytes, obs: Bytes, observed: u32,
) -> QueryValue {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let observations = (observed != 0).then(|| unsafe { obs.as_bytes() });
    let result = invocation.code(request, unsafe { bytes.as_bytes() }, observations);
    invocation.output(result, 0)
}
unsafe extern "C-unwind" fn query_ir(
    context: *mut c_void, source: WidePath, root: WidePath, selected: IrSelection, instances: *const usize, count: usize,
) -> QueryValue {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let source = unsafe { source.to_path() };
    let root = unsafe { root.to_path() };
    let result = invocation.ir(&source, &root, selected, unsafe { CliOperands::slice(instances, count) });
    invocation.output(result, 0)
}
unsafe extern "C-unwind" fn query_layout(
    context: *mut c_void, source: WidePath, root: WidePath, request: usize, field: usize, count: usize,
) -> QueryValue {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let source = unsafe { source.to_path() };
    let root = unsafe { root.to_path() };
    let text = |index: usize| unsafe { parsed_text(&invocation.args.native()[index]) };
    let field = (field != count).then(|| text(field));
    match invocation.compiler().type_layout_json(&source, &root, text(request), field) {
        Ok((name, offset, layout)) => {
            invocation.name = name;
            invocation.output(Ok(layout), u64::from(offset))
        }
        Err(error) => invocation.output(Err(error.into()), 0),
    }
}
unsafe extern "C-unwind" fn query_x64(context: *mut c_void, bytes: Bytes, ip: u64) -> QueryValue {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let decoded = blanguage::native::instructions_json(unsafe { bytes.as_bytes() }, ip).map_err(Into::into);
    invocation.output(decoded, 0)
}
unsafe extern "C-unwind" fn command_bootstrap_build(context: *mut c_void) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = build_bootstrap(invocation.compiler());
}

#[repr(C)]
struct BootstrapModuleView {
    source: Bytes,
    root: Bytes,
    output: Bytes,
    dependencies: Bytes,
    instance_start: usize,
    instance_count: usize,
}

#[expect(dead_code, reason = "B returns the request decoding result")]
#[repr(u32)]
enum BootstrapPlanKind { Complete, Invalid, Instance, Library, Input }

#[repr(C)]
struct BootstrapPlanView {
    owner: *mut c_void,
    modules: *const BootstrapModuleView,
    module_count: usize,
    instances: *const Bytes,
    instance_count: usize,
    library: Bytes,
    kind: BootstrapPlanKind,
    status: u32,
}

struct OwnedBootstrapPlan(BootstrapPlanView);
impl Drop for OwnedBootstrapPlan {
    fn drop(&mut self) { unsafe { release_bootstrap_plan(self.0.owner); } }
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::load_bootstrap_plan"]
    fn load_bootstrap_plan() -> BootstrapPlanView;
    #[link_name = "bootstrap.cli::release_bootstrap_plan"]
    fn release_bootstrap_plan(owner: *mut c_void);
}

fn build_bootstrap(compiler: &blanguage::Compiler) -> CommandResult {
    use blanguage::build::{ObjectKind, Unit, UnitKind};
    let plan = OwnedBootstrapPlan(unsafe { load_bootstrap_plan() });
    match plan.0.kind {
        BootstrapPlanKind::Complete => {}
        BootstrapPlanKind::Invalid => return Err("B 引导构建请求的长度或记录不完整".into()),
        BootstrapPlanKind::Instance => return Err("B 引导构建的具体实例名称不是 UTF-8".into()),
        BootstrapPlanKind::Library if plan.0.status == 203 => return Err("B 引导构建缺少库源码根".into()),
        BootstrapPlanKind::Library | BootstrapPlanKind::Input => return Err(io::Error::from_raw_os_error(plan.0.status as i32).into()),
    }
    let all_instances = unsafe { CliOperands::slice(plan.0.instances, plan.0.instance_count) };
    let owned: Vec<_> = unsafe { CliOperands::slice(plan.0.modules, plan.0.module_count) }.iter().map(|m| {
        let insts: Vec<String> = all_instances[m.instance_start..m.instance_start + m.instance_count].iter()
            .map(|b| unsafe { b.as_str() }.to_owned()).collect();
        (unsafe { m.source.path() }, unsafe { m.root.path() }, unsafe { m.output.path() }, unsafe { m.dependencies.deps() }, insts)
    }).collect();
    let library = unsafe { plan.0.library.path() };
    let units: Vec<_> = owned.iter().map(|(path, root, output, dependencies, instances)| Unit {
        path, root, output,
        kind: UnitKind::Object(ObjectKind::Module(instances)),
        dependencies,
    }).collect();
    compiler.build_bootstrap(&units, &library).map_err(|error| error as Box<dyn std::error::Error>)
}

#[repr(u32)]
#[expect(dead_code, reason = "the B command module supplies the ABI discriminants")]
enum ProgramRequest {
    Check,
    All,
    Entry,
}

#[repr(C)]
struct ProgramResults {
    count: usize,
    generics: u32,
    success: u32,
}

unsafe extern "C-unwind" fn compile_programs(
    context: *mut c_void,
    request: ProgramRequest,
    source_index: usize,
    root_index: usize,
    entry: usize,
) -> ProgramResults {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let path = invocation.args.path(source_index);
    let root = (root_index < invocation.args.native().len()).then(|| invocation.args.path(root_index));
    let root = root.as_deref().unwrap_or_else(|| path.parent().unwrap());
    let result = match request {
        ProgramRequest::Check => invocation.compiler().check(path.as_ref(), root),
        ProgramRequest::All => invocation.compiler().compile(path.as_ref(), root),
        ProgramRequest::Entry => {
            let entry = unsafe { parsed_text(&invocation.args.native()[entry]) };
            invocation.compiler().compile_entry(path.as_ref(), root, entry)
        }
    };
    match result {
        Ok(compilation) => {
            let count = compilation.programs.len() + compilation.templates.len();
            let generics = u32::from(!compilation.open_generics.is_empty());
            invocation.compilation = Some(compilation);
            ProgramResults { count, generics, success: 1 }
        }
        Err(error) => {
            invocation.result = Err(error.into());
            ProgramResults { count: 0, generics: 0, success: 0 }
        }
    }
}

unsafe extern "C-unwind" fn report_open_generics(context: *mut c_void) -> u32 {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let names = invocation.compilation.as_ref().unwrap().open_generics.join(", ");
    let written = writeln!(io::stdout().lock(), "open generic declarations (body checked on instantiation): {names}")
        .map_err(Into::into);
    invocation.record(written)
}

unsafe extern "C-unwind" fn describe_program(context: *mut c_void, index: usize) -> Bytes {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.text = invocation.program(index).describe();
    invocation.text.as_bytes().into()
}

unsafe extern "C-unwind" fn export_requested_program(
    context: *mut c_void, directory: WidePath, index: usize, layout: Bytes,
) -> u32 {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let result = export_artifacts(invocation.compiler(), invocation.program(index), directory, index, layout);
    invocation.record(result)
}

unsafe extern "C-unwind" fn import_interface(context: *mut c_void, path: WidePath) -> u32 {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let path = unsafe { path.to_path() };
    let result = (|| -> CommandResult {
        for input in invocation.module_inputs.expand(&path)? {
            invocation.interfaces.extend(blanguage::module::CompiledInterface::read(&input)?);
        }
        Ok(())
    })();
    invocation.record(result)
}

unsafe extern "C-unwind" fn compile_object(
    context: *mut c_void, line: &CompileCommandLine, operands: &CliOperands,
) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = invocation.compile_object(line, operands);
}

impl CompileInvocation<'_> {
    fn compile_object(&mut self, line: &CompileCommandLine, operands: &CliOperands) -> CommandResult {
        let arguments = self.args.native();
        let path = self.args.path(line.source_index);
        let root = (line.root_index < arguments.len()).then(|| self.args.path(line.root_index));
        let root = root.as_deref()
            .or_else(|| path.parent().filter(|parent| !parent.as_os_str().is_empty()))
            .unwrap_or_else(|| Path::new("."));
        let output = self.args.path(line.output_index);
        let imports = std::mem::take(&mut self.interfaces);
        use blanguage::build::ObjectKind;
        let instances;
        let kind = match line.mode {
            EntryMode::Module => {
                instances = operands.instances(arguments);
                ObjectKind::Module(&instances)
            }
            EntryMode::GpuProgram | EntryMode::CpuProgram => {
                let entry = unsafe { parsed_text(&arguments[line.entry_index]) };
                let (target, label) = if line.mode == EntryMode::CpuProgram {
                    (blanguage::ast::Target::Cpu, "CPU")
                } else {
                    (blanguage::ast::Target::Gpu, "GPU")
                };
                self.compiler().build_entry_object(
                    path.as_ref(), root, entry, target, imports, output.as_ref(),
                ).map_err(|error| -> Box<dyn std::error::Error> { error })?;
                writeln!(std::io::stdout().lock(), "{label} object {entry} -> {}", output.display())?;
                return Ok(());
            }
            EntryMode::Program => {
                let entry = unsafe { parsed_text(&arguments[line.entry_index]) };
                let prefix = output.file_stem().and_then(|value| value.to_str()).ok_or("目标文件名不是UTF-8")?;
                ObjectKind::Library { entry, prefix }
            }
            EntryMode::Application => {
                let entry = arguments.get(line.entry_index)
                    .map(|entry| unsafe { parsed_text(entry) })
                    .unwrap_or("main");
                ObjectKind::Application(entry)
            }
        };
        let compiled = self.compiler().build_object_with_interfaces(path.as_ref(), root, imports, kind, output.as_ref())
            .map_err(|error| -> Box<dyn std::error::Error> { error })?;
        writeln!(std::io::stdout().lock(), "object {} -> {}{}", compiled.object.name(), output.display(), if compiled.reused { " (reused)" } else { "" })?;
        Ok(())
    }
}

type GpuImage<'a> = spirv::ProgramImage<&'a Program>;
type CpuImage<'a> = native::ProgramImage<&'a Program>;

#[repr(C)]
struct CpuStage {
    image: ImageStage,
    custom_scan: bool,
}

#[repr(C)]
struct ExportOutcome {
    io_kind: u32,
    io_status: u32,
    native_status: NativeEncoding,
}

#[repr(C)]
struct ExportHost {
    context: *mut c_void,
    directory: WidePath,
    open_image: unsafe extern "C" fn(*mut c_void, Target) -> Bytes,
    close_image: unsafe extern "C" fn(*mut c_void),
    gpu: ImageSource,
    cpu_stage: unsafe extern "C" fn(*const c_void, usize) -> CpuStage,
    spirv_error: unsafe extern "C" fn(*mut c_void, u64, Bytes),
    layout: Bytes,
    native: NativeCodeSource,
    layout_json: unsafe extern "C" fn(*mut c_void, ArtifactSink),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::export_program_artifacts"]
    fn export_program_artifacts(
        target: Target,
        name: Bytes,
        ordinal: usize,
        host: ExportHost,
    ) -> ExportOutcome;
}

struct Export<'a> {
    compiler: &'a blanguage::Compiler,
    program: &'a Program,
    image: *mut Option<ExportedImage<'a>>,
    error: Option<Box<dyn std::error::Error>>,
}

fn export_artifacts(
    compiler: &blanguage::Compiler,
    program: &Program,
    directory: WidePath,
    ordinal: usize,
    layout: Bytes,
) -> CommandResult {
    let mut image = None;
    let mut decode_error = None;
    let mut export = Export {
        compiler,
        program,
        image: ptr::from_mut(&mut image),
        error: None,
    };
    let host = ExportHost {
        context: ptr::from_mut(&mut export).cast(),
        directory,
        open_image,
        close_image,
        gpu: ImageSource::for_program::<&Program>(),
        cpu_stage,
        spirv_error,
        layout,
        native: NativeCodeSource::new(ptr::from_mut(&mut decode_error)),
        layout_json,
    };
    // B only borrows these objects synchronously. The image outlives every
    // shader and machine code borrow and is released before the next target.
    let outcome = unsafe {
        export_program_artifacts(program.target(), program.name().as_bytes().into(), ordinal, host)
    };
    if let Some(error) = export.error.or(decode_error) { return Err(error); }
    if outcome.io_kind != 0 { return Err(output_error(outcome.io_kind, outcome.io_status).into()); }
    outcome.native_status.result(None)
}

enum ExportedImage<'a> { Gpu(GpuImage<'a>), Cpu(CpuImage<'a>) }

unsafe extern "C" fn open_image(context: *mut c_void, target: Target) -> Bytes {
    let export = unsafe { &mut *context.cast::<Export>() };
    let image = match target {
        Target::Gpu => export.compiler.spirv(export.program).map(ExportedImage::Gpu),
        Target::Cpu => export.compiler.compile_native(export.program).map(ExportedImage::Cpu),
        Target::Compute => unreachable!("the export owner requests one concrete target"),
    };
    match image {
        Ok(image) => match unsafe { &mut *export.image }.insert(image) {
            ExportedImage::Gpu(image) => Bytes { data: ptr::from_ref(image).cast(), length: image.stages().len() },
            ExportedImage::Cpu(image) => Bytes { data: ptr::from_ref(image).cast(), length: image.stages().len() },
        },
        Err(error) => {
            export.error = Some(io::Error::other(error).into());
            Bytes::EMPTY
        }
    }
}

unsafe extern "C" fn close_image(context: *mut c_void) {
    let export = unsafe { &*context.cast::<Export>() };
    unsafe { *export.image = None; }
}

unsafe extern "C" fn cpu_stage(image: *const c_void, index: usize) -> CpuStage {
    let image = unsafe { &*image.cast::<CpuImage>() };
    CpuStage {
        image: image.stages()[index].image_stage(),
        custom_scan: matches!(image.program().stages()[index].operation, Operation::CustomScan(_)),
    }
}

unsafe extern "C" fn spirv_error(context: *mut c_void, word_offset: u64, reason: Bytes) {
    let export = unsafe { &mut *context.cast::<Export>() };
    export.error = Some(spirv::DecodeError {
        offset_words: (word_offset != u64::MAX).then_some(word_offset as usize),
        reason: unsafe { reason.as_str() }.to_owned(),
    }.into());
}

pub(crate) fn output_error(kind: u32, status: u32) -> io::Error {
    if kind == 3 {
        io::Error::new(io::ErrorKind::WriteZero, "failed to write whole buffer")
    } else {
        io::Error::from_raw_os_error(status as i32)
    }
}

unsafe extern "C" fn layout_json(context: *mut c_void, sink: ArtifactSink) {
    interface_layout_into(unsafe { &*context.cast::<Export>() }.program, sink);
}
