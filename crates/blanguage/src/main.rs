use std::{borrow::Cow, ffi::{OsStr, OsString, c_void}, io::{Read, Write}, num::NonZeroUsize, os::windows::ffi::OsStringExt, path::{Path, PathBuf}, process::ExitCode};

use blanguage::{ToolArgument as Argument, ToolArguments};
use blanguage::{
    ast::Target,
    ir::{Operation, Program, interface_layout_into},
    native::{self, ArtifactSink, ImageStage, NativeCode, NativeCodeSource, NativeCodeView, NativeEncoding},
    spirv::{self, ImageSource},
};
use std::{io, ptr, slice};



#[repr(C)]
struct OperandSink {
    context: *mut c_void,
    import_path: unsafe extern "C" fn(*mut c_void, usize),
    instance_name: unsafe extern "C" fn(*mut c_void, usize),
    processor: unsafe extern "C" fn(*mut c_void, u16, u8),
}

#[derive(Default)]
struct Operands {
    imports: Vec<usize>,
    instances: Vec<usize>,
    processors: Vec<blanguage::Processor>,
}

impl Operands {
    fn sink(&mut self) -> OperandSink {
        OperandSink {
            context: std::ptr::from_mut(self).cast(),
            import_path: collect_import,
            instance_name: collect_instance,
            processor: collect_processor,
        }
    }

    fn instances(&self, args: &[Argument]) -> Vec<String> {
        self.instances.iter().map(|&index| {
            // The parser emits instance operands only after checking their text flag.
            unsafe { parsed_text(&args[index]) }.to_owned()
        }).collect()
    }
}

unsafe extern "C" fn collect_import(context: *mut c_void, index: usize) {
    unsafe { &mut *context.cast::<Operands>() }.imports.push(index);
}

unsafe extern "C" fn collect_instance(context: *mut c_void, index: usize) {
    unsafe { &mut *context.cast::<Operands>() }.instances.push(index);
}

unsafe extern "C" fn collect_processor(context: *mut c_void, group: u16, number: u8) {
    unsafe { &mut *context.cast::<Operands>() }.processors.push(blanguage::Processor { group, number });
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
    report_index: usize,
    budget: u64,
    has_budget: u64,
    mode: EntryMode,
    resources: CompilerResources,
    jobs: usize,
    has_parameter_limit: u64,
}

type CommandResult = Result<(), Box<dyn std::error::Error>>;
type CompilerAction = unsafe extern "C-unwind" fn(*mut c_void, *const c_void, &CompileCommandLine);

#[repr(C)]
struct CompileDispatchHost {
    context: *mut c_void,
    diagnostic: unsafe extern "C-unwind" fn(*mut c_void, CompileError, usize),
    version: unsafe extern "C-unwind" fn(*mut c_void),
    help: unsafe extern "C-unwind" fn(*mut c_void),
    inputs: unsafe extern "C-unwind" fn(*mut c_void, QueryBytes, blanguage::build::ArtifactInput, &[u8; 32]),
    raw_query: unsafe extern "C-unwind" fn(*mut c_void, CompileCommand),
    image: unsafe extern "C-unwind" fn(*mut c_void, blanguage::build::ImageExportResult),
    artifact_read_error: unsafe extern "C-unwind" fn(*mut c_void, u32, u32, u32),
    append_artifact_report: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    spirv: unsafe extern "C-unwind" fn(*mut c_void, blanguage::spirv::SpirvByteEncoding),
    with_compiler: unsafe extern "C-unwind" fn(*mut c_void, &CompileCommandLine, CompilerAction),
    typed_query: CompilerAction,
    object: CompilerAction,
    program_command: CompilerAction,
    bootstrap_build: CompilerAction,
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.cli::run_compile_command"]
    fn run_compile_command(
        arguments: *const Argument,
        paths: *const c_void,
        count: usize,
        operands: OperandSink,
        inherited: u32,
        host: CompileDispatchHost,
    );
}

#[repr(C)]
struct CompileDiagnosticHost {
    context: *mut c_void,
    text: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    argument: unsafe extern "C" fn(*mut c_void, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::render_compile_error"]
    fn render_compile_error(error: CompileError, index: usize, host: CompileDiagnosticHost);
    #[link_name = "bootstrap.cli::write_compile_help"]
    fn write_compile_help(context: *mut c_void, emit: unsafe extern "C" fn(*mut c_void, *const u8, usize));
}

struct CompileDiagnostic<'a> {
    args: &'a ToolArguments,
    message: String,
}

unsafe extern "C" fn append_compile_text(context: *mut c_void, data: *const u8, length: usize) {
    let output = unsafe { &mut *context.cast::<CompileDiagnostic<'_>>() };
    // The B command module borrows a UTF-8 literal for this call.
    let text = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(data, length)) };
    output.message.push_str(text);
}

unsafe extern "C" fn append_compile_argument(context: *mut c_void, index: usize) {
    let output = unsafe { &mut *context.cast::<CompileDiagnostic<'_>>() };
    output.message.push_str(&output.args.path(index).to_string_lossy());
}

unsafe extern "C" fn print_compile_help(_: *mut c_void, data: *const u8, length: usize) {
    // The B command module borrows a UTF-8 literal for this call.
    let text = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(data, length)) };
    print!("{text}");
}

impl CompileError {
    const IR_USAGE: Self = Self(26);
    const LAYOUT_USAGE: Self = Self(35);

    fn message(self, args: &ToolArguments, index: usize) -> Box<dyn std::error::Error> {
        let mut output = CompileDiagnostic { args, message: String::new() };
        unsafe {
            render_compile_error(self, index, CompileDiagnosticHost {
                context: std::ptr::from_mut(&mut output).cast(),
                text: append_compile_text,
                argument: append_compile_argument,
            });
        }
        output.message.into()
    }

    fn result(self, args: &ToolArguments, index: usize) -> Result<(), Box<dyn std::error::Error>> {
        if self.0 == 0 { return Ok(()); }
        Err(self.message(args, index))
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
mod worker_protocol;
fn attach_compiler_devices(compiler: blanguage::Compiler) -> std::io::Result<blanguage::Compiler> {
    use blcompute::compiler_devices::{attach, configured_grants};
    use std::io;

    let Some(selection) = std::env::var_os("BLINK_BOOTSTRAP_GPUS") else {
        return Ok(compiler);
    };
    let selection = selection.to_str().ok_or_else(|| {
        io::Error::new(io::ErrorKind::InvalidInput, "Vulkan adapter list is not UTF-8")
    })?;
    let grants = configured_grants(selection)?;
    let executable = std::env::current_exe()?;
    let root = executable.parent().and_then(Path::parent)
        .ok_or_else(|| io::Error::other("Blink 工具缺少安装根"))?;
    let descriptor = root.join("Plugins/compiler/BlinkConditionEval/plugin.blplugin");
    let image = unsafe { blcompute::gpu_plugin::load(&descriptor, "raw_required::evaluate") }?;
    unsafe { attach(compiler, grants, image) }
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
    operands: &'a mut Operands,
    result: CommandResult,
    artifact_report: String,
}

fn run() -> CommandResult {
    let tool_args = ToolArguments::read();
    let arguments = tool_args.native();
    let inherited = std::env::var_os(worker_protocol::BOOTSTRAP_JOBSERVER).as_deref() == Some(OsStr::new("1"));
    let mut operands = Operands::default();
    let mut invocation = CompileInvocation {
        args: &tool_args, operands: &mut operands, result: Ok(()), artifact_report: String::new(),
    };
    let host = CompileDispatchHost {
        context: std::ptr::from_mut(&mut invocation).cast(),
        diagnostic: command_diagnostic,
        version: command_version,
        help: command_help,
        inputs: command_inputs,
        raw_query: command_raw_query,
        image: command_image,
        artifact_read_error,
        append_artifact_report,
        spirv: command_spirv,
        with_compiler: with_compiler,
        typed_query: command_typed_query,
        object: command_object,
        program_command: command_program,
        bootstrap_build: command_bootstrap_build,
    };
    // B parses into the original operands before synchronously using the invocation.
    unsafe {
        run_compile_command(arguments.as_ptr(), tool_args.native_paths(), arguments.len(),
            invocation.operands.sink(), u32::from(inherited), host);
    }
    invocation.result?;
    if !invocation.artifact_report.is_empty() {
        println!("{}", invocation.artifact_report);
    }
    Ok(())
}

unsafe extern "C-unwind" fn command_diagnostic(context: *mut c_void, error: CompileError, index: usize) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = Err(error.message(invocation.args, index));
}

unsafe extern "C-unwind" fn command_version(_: *mut c_void) {
    println!("Blink compiler {}", include_str!("../../../VERSION").trim());
}

unsafe extern "C-unwind" fn command_help(_: *mut c_void) {
    unsafe { write_compile_help(std::ptr::null_mut(), print_compile_help); }
    println!("{}", worker_protocol::BOOTSTRAP_JOBSERVER_HELP);
}

unsafe extern "C-unwind" fn command_inputs(
    context: *mut c_void,
    artifact: QueryBytes,
    manifest: blanguage::build::ArtifactInput,
    digest: &[u8; 32],
) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let bytes = unsafe { std::slice::from_raw_parts(artifact.data, artifact.length) };
    invocation.result = unsafe { manifest.report(bytes, digest) }
        .map(|report| invocation.artifact_report = report)
        .map_err(|error| error as Box<dyn std::error::Error>);
}

unsafe extern "C-unwind" fn command_image(context: *mut c_void, result: blanguage::build::ImageExportResult) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = result.into_result().map(|_| ())
        .map_err(|error| error as Box<dyn std::error::Error>);
}

unsafe extern "C-unwind" fn artifact_read_error(context: *mut c_void, open: u32, kind: u32, code: u32) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = Err(blanguage::build::artifact_read_error(open, kind, code).into());
}

unsafe extern "C" fn append_artifact_report(context: *mut c_void, bytes: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    unsafe { append_query(std::ptr::from_mut(&mut invocation.artifact_report).cast(), bytes, length); }
}

unsafe extern "C-unwind" fn command_spirv(context: *mut c_void, report: blanguage::spirv::SpirvByteEncoding) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = report.into_result().map(|facts| invocation.artifact_report = facts);
}

unsafe extern "C-unwind" fn with_compiler(context: *mut c_void, line: &CompileCommandLine, action: CompilerAction) {
    let compiler = {
        let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
        match line.compiler(std::mem::take(&mut invocation.operands.processors))
            .and_then(attach_compiler_devices)
        {
            Ok(compiler) => compiler,
            Err(error) => {
                invocation.result = Err(error.into());
                return;
            }
        }
    };
    unsafe { action(context, std::ptr::from_ref(&compiler).cast(), line); }
}

#[repr(C)]
struct QueryBytes {
    data: *const u8,
    length: usize,
}
impl From<&[u8]> for QueryBytes {
    fn from(bytes: &[u8]) -> Self { Self { data: bytes.as_ptr(), length: bytes.len() } }
}

#[repr(C)]
struct QueryPathView { data: QueryBytes, text: u32 }

#[repr(C)]
struct QueryRead { length: usize, ready: u32 }

#[repr(C)]
struct QueryValue { json: QueryBytes, name: QueryBytes, offset: u64, ready: u32 }

#[repr(u32)]
#[expect(dead_code, reason = "the B command chooses the path kind")]
enum QueryPathKind { Source, Root, Import }

#[repr(u32)]
#[expect(dead_code, reason = "the B command chooses the file kind")]
enum QueryFile { Input, Resolved, Observations }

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
    arguments: usize,
    entry: usize,
    function: usize,
    stage: usize,
    has_stage: u64,
}

#[repr(C)]
struct QueryOutput {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

#[repr(C)]
struct QueryHost {
    context: *mut c_void,
    sink: QueryOutput,
    diagnostic: unsafe extern "C" fn(*mut c_void, CompileError, usize),
    resolve: unsafe extern "C" fn(*mut c_void, QueryPathKind, usize) -> u32,
    read: unsafe extern "C" fn(*mut c_void, QueryFile, usize) -> QueryRead,
    path: unsafe extern "C" fn(*const c_void, QueryPathKind, usize) -> QueryPathView,
    instance: unsafe extern "C" fn(*const c_void, usize) -> QueryBytes,
    import_interface: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    code: unsafe extern "C" fn(*mut c_void, CodeRequest) -> QueryValue,
    ir: unsafe extern "C" fn(*mut c_void, IrSelection) -> QueryValue,
    layout: unsafe extern "C" fn(*mut c_void, usize, usize, usize) -> QueryValue,
    x64: unsafe extern "C" fn(*mut c_void, usize, usize, u64) -> QueryValue,
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::run_observation_query"]
    fn run_observation_query(
        command: CompileCommand, arguments: *const Argument, count: usize, operands: OperandSink, host: QueryHost,
    );
}

struct Query<'a> {
    command: CompileCommand,
    args: &'a ToolArguments,
    first_arg: usize,
    compiler: Option<&'a blanguage::Compiler>,
    operands: Operands,
    source: std::path::PathBuf,
    root: Option<std::path::PathBuf>,
    imports: Vec<std::path::PathBuf>,
    module_inputs: blink_plugin::ModuleInputs,
    interfaces: Vec<blanguage::module::CompiledInterface>,
    bytes: Vec<u8>,
    observations: Option<Vec<u8>>,
    json: String,
    name: String,
    error: Option<Box<dyn std::error::Error>>,
}

impl Query<'_> {
    fn arguments(&self) -> &[Argument] {
        &self.args.native()[self.first_arg..]
    }

    fn input_path(&self, index: usize) -> Cow<'_, Path> {
        self.args.path(self.first_arg + index)
    }

    fn path(&self, kind: QueryPathKind, index: usize) -> &Path {
        match kind {
            QueryPathKind::Source => &self.source,
            QueryPathKind::Root => self.root.as_deref().unwrap_or_else(|| self.source.parent().unwrap()),
            QueryPathKind::Import => &self.imports[index],
        }
    }

    fn resolve(&mut self, kind: QueryPathKind, index: usize) -> CommandResult {
        let canonicalize = |arg| blanguage::canonicalize_source_path(self.input_path(arg).as_ref());
        match kind {
            QueryPathKind::Source => self.source = canonicalize(index)?,
            QueryPathKind::Root if index != self.arguments().len() => self.root = Some(canonicalize(index)?),
            QueryPathKind::Root => {
                if self.source.parent().is_none() {
                    let usage = if self.command.0 == 8 { CompileError::LAYOUT_USAGE } else { CompileError::IR_USAGE };
                    return Err(usage.message(self.args, self.first_arg));
                }
            }
            QueryPathKind::Import => self.imports.push(canonicalize(self.operands.imports[index])?),
        }
        Ok(())
    }

    fn output(&mut self, result: Result<String, Box<dyn std::error::Error>>, offset: u64) -> QueryValue {
        match result {
            Ok(json) => {
                self.json = json;
                QueryValue { json: self.json.as_bytes().into(), name: self.name.as_bytes().into(), offset, ready: 1 }
            }
            Err(error) => {
                self.error = Some(error);
                QueryValue { json: (&[][..]).into(), name: (&[][..]).into(), offset: 0, ready: 0 }
            }
        }
    }

    fn code(&self, request: CodeRequest) -> Result<String, Box<dyn std::error::Error>> {
        use blanguage::{build, object::{self, CodeSelection}};
        let range = request.start..request.end;
        let observations = self.observations.as_deref();
        let selection = || match request.selector {
            CodeSelector::Sections => CodeSelection::CodeSections,
            CodeSelector::Section => CodeSelection::Section(request.selected),
            // B emits Function after checking that the operand is UTF-8.
            CodeSelector::Function => CodeSelection::Function(unsafe { parsed_text(&self.arguments()[request.selected]) }),
        };
        let built = match request.operation {
            CodeOperation::EntryCode => build::code_facts(self.input_path(request.source).as_ref(), observations),
            CodeOperation::EntrySource => build::source_facts(self.input_path(request.source).as_ref(), range, observations),
            CodeOperation::ImageCode => build::image_code_facts(&self.bytes, observations),
            CodeOperation::ImageSource => build::image_source_facts(&self.bytes, range, observations),
            CodeOperation::ObjectCode => return Ok(object::code_facts(&self.bytes, selection())?),
            CodeOperation::ObjectObservedCode => {
                return Ok(object::code_facts_with_observations(&self.bytes, selection(), observations.unwrap())?);
            }
            CodeOperation::ObjectSource => return Ok(object::source_facts(&self.bytes, selection(), range, observations)?),
        };
        built.map_err(|error| error.to_string().into())
    }

    fn ir(&mut self, selected: IrSelection) -> Result<String, Box<dyn std::error::Error>> {
        let interfaces = std::mem::take(&mut self.interfaces);
        let root = self.path(QueryPathKind::Root, 0);
        let compiler = self.compiler.unwrap();
        let arguments = self.arguments();
        let text = |index: usize| (index != selected.arguments).then(|| unsafe { parsed_text(&arguments[index]) });
        let entry = text(selected.entry).unwrap_or("");
        let function = text(selected.function);
        Ok(match selected.mode {
            EntryMode::Application => {
                let application = compiler.compile_application_with_interfaces(&self.source, root, entry, interfaces)?;
                if let Some(name) = function {
                    application.function_ir_json(name).ok_or_else(|| format!("本次应用没有保留普通函数 {name}"))?
                } else { application.ir_json() }
            }
            EntryMode::Program | EntryMode::GpuProgram => {
                let compilation = compiler.compile_entry_with_interfaces(&self.source, root, entry, interfaces)?;
                let program = compilation.programs.iter().map(|p| &**p)
                    .chain(compilation.templates.iter().map(|p| &**p)).next().ok_or("本次入口没有并行IR")?;
                if selected.has_stage != 0 {
                    let stage = selected.stage;
                    program.stages().get(stage).ok_or_else(|| format!("本次入口只有{}个优化后阶段，没有阶段{stage}", program.stages().len()))?.ir_json()
                } else { program.ir_json() }
            }
            EntryMode::Module => {
                let instances = self.operands.instances(arguments);
                let module = compiler.compile_native_module_with_interfaces(&self.source, root, interfaces, &instances)?;
                if let Some(name) = function {
                    module.function_ir_json(name).ok_or_else(|| format!("本次模块没有保留普通函数 {name}"))?
                } else { module.ir_json() }
            }
        })
    }
}

unsafe extern "C" fn query_diagnostic(context: *mut c_void, error: CompileError, index: usize) {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    query.error = Some(error.message(query.args, query.first_arg + index));
}
unsafe extern "C" fn query_resolve(context: *mut c_void, kind: QueryPathKind, index: usize) -> u32 {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    if let Err(error) = query.resolve(kind, index) {
        query.error = Some(error);
        return 0;
    }
    1
}
unsafe extern "C" fn query_read(context: *mut c_void, file: QueryFile, index: usize) -> QueryRead {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    let path = match file {
        QueryFile::Resolved => Cow::Borrowed(query.source.as_path()),
        _ => query.input_path(index),
    };
    match std::fs::read(path.as_ref()) {
        Ok(bytes) => {
            let length = bytes.len();
            match file {
                QueryFile::Observations => query.observations = Some(bytes),
                QueryFile::Input | QueryFile::Resolved => query.bytes = bytes,
            }
            QueryRead { length, ready: 1 }
        }
        Err(error) => {
            query.error = Some(error.into());
            QueryRead { length: 0, ready: 0 }
        }
    }
}
unsafe extern "C" fn query_path(context: *const c_void, kind: QueryPathKind, index: usize) -> QueryPathView {
    let query = unsafe { &*context.cast::<Query<'_>>() };
    let path = query.path(kind, index);
    QueryPathView { data: path.as_os_str().as_encoded_bytes().into(), text: u32::from(path.to_str().is_some()) }
}
unsafe extern "C" fn query_instance(context: *const c_void, index: usize) -> QueryBytes {
    let query = unsafe { &*context.cast::<Query<'_>>() };
    query.arguments()[query.operands.instances[index]].as_encoded_bytes().into()
}
unsafe extern "C" fn query_import(context: *mut c_void, index: usize) -> u32 {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    match read_interfaces(&mut query.module_inputs, &query.imports[index]) {
        Ok(interfaces) => { query.interfaces.extend(interfaces); 1 }
        Err(error) => { query.error = Some(error); 0 }
    }
}
unsafe extern "C" fn query_code(context: *mut c_void, request: CodeRequest) -> QueryValue {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    let result = query.code(request);
    query.output(result, 0)
}
unsafe extern "C" fn query_ir(context: *mut c_void, selected: IrSelection) -> QueryValue {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    let result = query.ir(selected);
    query.output(result, 0)
}
unsafe extern "C" fn query_layout(context: *mut c_void, request: usize, field: usize, count: usize) -> QueryValue {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    let text = |index: usize| unsafe { parsed_text(&query.arguments()[index]) };
    let field = (field != count).then(|| text(field));
    match query.compiler.unwrap().type_layout_json(&query.source, query.path(QueryPathKind::Root, 0), text(request), field) {
        Ok((name, offset, layout)) => {
            query.name = name;
            query.output(Ok(layout), u64::from(offset))
        }
        Err(error) => query.output(Err(error.into()), 0),
    }
}
unsafe extern "C" fn query_x64(context: *mut c_void, offset: usize, end: usize, ip: u64) -> QueryValue {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    // B resolved this range against the length of this exact buffer.
    let bytes = unsafe { query.bytes.get_unchecked(offset..end) };
    let decoded = blanguage::native::instructions_json(bytes, ip).map_err(Into::into);
    query.output(decoded, 0)
}
unsafe extern "C" fn append_query(context: *mut c_void, bytes: *const u8, length: usize) {
    let output = unsafe { &mut *context.cast::<String>() };
    let text = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes, length)) };
    output.push_str(text);
}

fn observe(command: CompileCommand, compiler: Option<&blanguage::Compiler>, args: &ToolArguments, first_arg: usize) -> CommandResult {
    let mut query = Query {
        command, args, first_arg, compiler, operands: Operands::default(), source: std::path::PathBuf::new(), root: None,
        imports: Vec::new(), module_inputs: Default::default(), interfaces: Vec::new(), bytes: Vec::new(), observations: None,
        json: String::new(), name: String::new(), error: None,
    };
    let arguments = &args.native()[first_arg..];
    let mut output = String::new();
    let context = std::ptr::from_mut(&mut query);
    let sink = unsafe { (*context).operands.sink() };
    let host = QueryHost {
        context: context.cast(),
        sink: QueryOutput { context: std::ptr::from_mut(&mut output).cast(), append: append_query },
        diagnostic: query_diagnostic, resolve: query_resolve, read: query_read, path: query_path,
        instance: query_instance, import_interface: query_import, code: query_code, ir: query_ir,
        layout: query_layout, x64: query_x64,
    };
    unsafe { run_observation_query(command, arguments.as_ptr(), arguments.len(), sink, host); }
    if let Some(error) = query.error { return Err(error); }
    print!("{output}");
    Ok(())
}

unsafe extern "C-unwind" fn command_raw_query(context: *mut c_void, command: CompileCommand) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = observe(command, None, invocation.args, 0);
}
unsafe extern "C-unwind" fn command_typed_query(context: *mut c_void, compiler: *const c_void, line: &CompileCommandLine) {
    let compiler = unsafe { &*compiler.cast::<blanguage::Compiler>() };
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = observe(line.command, Some(compiler), invocation.args, line.command_index);
}

unsafe extern "C-unwind" fn command_object(context: *mut c_void, compiler: *const c_void, line: &CompileCommandLine) {
    let compiler = unsafe { &*compiler.cast::<blanguage::Compiler>() };
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = build_object(compiler, invocation.args, invocation.operands, line);
}

unsafe extern "C-unwind" fn command_program(context: *mut c_void, compiler: *const c_void, line: &CompileCommandLine) {
    let compiler = unsafe { &*compiler.cast::<blanguage::Compiler>() };
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = run_program(compiler, invocation.args, line);
}

unsafe extern "C-unwind" fn command_bootstrap_build(context: *mut c_void, compiler: *const c_void, line: &CompileCommandLine) {
    let compiler = unsafe { &*compiler.cast::<blanguage::Compiler>() };
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = line.error.result(invocation.args, line.error_index)
        .and_then(|()| build_bootstrap(compiler));
}

#[derive(Clone, Copy)]
#[repr(C)]
struct BootstrapBytes {
    data: *const u8,
    count: usize,
}

impl BootstrapBytes {
    unsafe fn bytes(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.data, self.count) }
    }

    unsafe fn path(&self) -> PathBuf {
        let units: Vec<_> = unsafe { self.bytes() }.chunks_exact(2)
            .map(|code| u16::from_le_bytes(code.try_into().unwrap())).collect();
        OsString::from_wide(&units).into()
    }

    unsafe fn indices(&self) -> impl Iterator<Item = usize> + '_ {
        unsafe { self.bytes() }.chunks_exact(8)
            .map(|index| usize::from_le_bytes(index.try_into().unwrap()))
    }
}

#[repr(C)]
struct BootstrapPlanHost {
    context: *mut c_void,
    module: unsafe extern "C" fn(*mut c_void, BootstrapBytes, BootstrapBytes, BootstrapBytes, BootstrapBytes),
    instance: unsafe extern "C" fn(*mut c_void, BootstrapBytes) -> u32,
}

#[expect(dead_code, reason = "B returns the request decoding result")]
#[repr(u32)]
enum BootstrapPlanResult { Complete, Invalid, Instance }

unsafe extern "C" {
    #[link_name = "bootstrap.cli::read_bootstrap_plan"]
    fn read_bootstrap_plan(bytes: BootstrapBytes, host: BootstrapPlanHost) -> BootstrapPlanResult;
}

struct BootstrapModule {
    path: PathBuf,
    root: PathBuf,
    output: PathBuf,
    dependencies: Vec<blanguage::build::Dependency<'static>>,
    instances: Vec<String>,
}

#[derive(Default)]
struct BootstrapPlan {
    modules: Vec<BootstrapModule>,
}

unsafe extern "C" fn bootstrap_module(
    context: *mut c_void, source: BootstrapBytes, root: BootstrapBytes, output: BootstrapBytes, dependencies: BootstrapBytes,
) {
    let plan = unsafe { &mut *context.cast::<BootstrapPlan>() };
    plan.modules.push(BootstrapModule {
        path: unsafe { source.path() },
        root: unsafe { root.path() },
        output: unsafe { output.path() },
        dependencies: unsafe { dependencies.indices() }.map(blanguage::build::Dependency::Unit).collect(),
        instances: Vec::new(),
    });
}

unsafe extern "C" fn bootstrap_instance(context: *mut c_void, name: BootstrapBytes) -> u32 {
    let plan = unsafe { &mut *context.cast::<BootstrapPlan>() };
    let Ok(name) = std::str::from_utf8(unsafe { name.bytes() }) else { return 0; };
    plan.modules.last_mut().unwrap().instances.push(name.to_owned());
    1
}


fn build_bootstrap(compiler: &blanguage::Compiler) -> CommandResult {
    use blanguage::build::{ObjectKind, Unit, UnitKind};
    let mut input = Vec::new();
    std::io::stdin().lock().read_to_end(&mut input)?;
    let mut plan = BootstrapPlan::default();
    let host = BootstrapPlanHost { context: std::ptr::from_mut(&mut plan).cast(),
        module: bootstrap_module, instance: bootstrap_instance };
    match unsafe { read_bootstrap_plan(BootstrapBytes { data: input.as_ptr(), count: input.len() }, host) } {
        BootstrapPlanResult::Complete => {}
        BootstrapPlanResult::Invalid => return Err("B 引导构建请求的长度或记录不完整".into()),
        BootstrapPlanResult::Instance => return Err("B 引导构建的具体实例名称不是 UTF-8".into()),
    }
    drop(input);
    let units: Vec<_> = plan.modules.iter().map(|module| Unit {
        path: &module.path, root: &module.root, output: &module.output,
        kind: UnitKind::Object(ObjectKind::Module(&module.instances)), dependencies: &module.dependencies,
    }).collect();
    let library = std::env::var_os(worker_protocol::BOOTSTRAP_LIBRARY)
        .map(PathBuf::from).ok_or("B 引导构建缺少库源码根")?;
    compiler.build_bootstrap(&units, &library).map_err(|error| error as Box<dyn std::error::Error>)
}

fn run_program(compiler: &blanguage::Compiler, args: &ToolArguments, line: &CompileCommandLine) -> CommandResult {
    line.error.result(args, line.error_index)?;
    let path = args.path(line.source_index);
    let root = (line.root_index < args.native().len()).then(|| args.path(line.root_index));
    let root = root.as_deref().unwrap_or_else(|| path.parent().unwrap());
    let mut program = ProgramCommand { compiler, args, path: path.as_ref(), root, compilation: None, descriptions: Vec::new(), output_units: Vec::new(), error: None };
    let host = ProgramCommandHost {
        context: std::ptr::from_mut(&mut program).cast(),
        compile: compile_programs,
        report_generics: report_open_generics,
        describe: describe_program,
        output_directory,
        output_error: program_output_error,
        export_program: export_requested_program,
        report_library: report_checked_library,
    };
    unsafe { run_program_command(line.command, args.native().len(), line.entry_index, line.output_index, host); }
    program.error.map_or(Ok(()), Err)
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

#[repr(C)]
struct ProgramCommandHost {
    context: *mut c_void,
    compile: unsafe extern "C" fn(*mut c_void, ProgramRequest, usize) -> ProgramResults,
    report_generics: unsafe extern "C" fn(*mut c_void) -> u32,
    describe: unsafe extern "C" fn(*mut c_void, usize, u32) -> u32,
    output_directory: unsafe extern "C" fn(*mut c_void, usize) -> OutputDirectory,
    output_error: unsafe extern "C" fn(*mut c_void, u32, u32),
    export_program: unsafe extern "C" fn(*mut c_void, OutputDirectory, usize) -> u32,
    report_library: unsafe extern "C" fn(*mut c_void),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::run_program_command"]
    fn run_program_command(command: CompileCommand, arguments: usize, entry: usize, output: usize, host: ProgramCommandHost);
}

struct ProgramCommand<'a> {
    compiler: &'a blanguage::Compiler,
    args: &'a ToolArguments,
    path: &'a Path,
    root: &'a Path,
    compilation: Option<blanguage::Compilation>,
    descriptions: Vec<String>,
    output_units: Vec<u16>,
    error: Option<Box<dyn std::error::Error>>,
}

impl ProgramCommand<'_> {
    fn program(&self, index: usize) -> &blanguage::ir::Program {
        let compilation = self.compilation.as_ref().unwrap();
        if index < compilation.programs.len() {
            &compilation.programs[index]
        } else {
            &compilation.templates[index - compilation.programs.len()]
        }
    }

    fn report(&mut self, text: std::fmt::Arguments<'_>) -> u32 {
        self.record(std::io::stdout().lock().write_fmt(text).map_err(Into::into))
    }

    fn record(&mut self, result: Result<(), Box<dyn std::error::Error>>) -> u32 {
        match result {
            Ok(()) => 1,
            Err(error) => {
                self.error = Some(error);
                0
            }
        }
    }
}

unsafe extern "C" fn compile_programs(
    context: *mut c_void,
    request: ProgramRequest,
    entry: usize,
) -> ProgramResults {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let result = match request {
        ProgramRequest::Check => command.compiler.check(command.path, command.root),
        ProgramRequest::All => command.compiler.compile(command.path, command.root),
        ProgramRequest::Entry => {
            let entry = unsafe { parsed_text(&command.args.native()[entry]) };
            command.compiler.compile_entry(command.path, command.root, entry)
        }
    };
    match result {
        Ok(compilation) => {
            let count = compilation.programs.len() + compilation.templates.len();
            let generics = u32::from(!compilation.open_generics.is_empty());
            command.compilation = Some(compilation);
            ProgramResults { count, generics, success: 1 }
        }
        Err(error) => {
            command.error = Some(error.into());
            ProgramResults { count: 0, generics: 0, success: 0 }
        }
    }
}

unsafe extern "C" fn report_open_generics(context: *mut c_void) -> u32 {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let names = command.compilation.as_ref().unwrap().open_generics.join(", ");
    command.report(format_args!("open generic declarations (body checked on instantiation): {names}\n"))
}

unsafe extern "C" fn describe_program(context: *mut c_void, index: usize, retain_for_export: u32) -> u32 {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let description = command.program(index).describe();
    let result = command.report(format_args!("{description}"));
    if result != 0 && retain_for_export != 0 {
        command.descriptions.push(description);
    }
    result
}

unsafe extern "C" fn output_directory(context: *mut c_void, output: usize) -> OutputDirectory {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    if output >= command.args.native().len() {
        command.error = Some("缺少输出目录".into());
        return OutputDirectory::MISSING;
    }
    command.output_units.clear();
    command.output_units.extend_from_slice(unsafe { command.args.wide(output) });
    command.output_units.push(0);
    OutputDirectory::new(&command.output_units)
}

unsafe extern "C" fn program_output_error(context: *mut c_void, kind: u32, status: u32) {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    command.error = Some(output_error(kind, status).into());
}

unsafe extern "C" fn export_requested_program(context: *mut c_void, directory: OutputDirectory, index: usize) -> u32 {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let description = std::mem::take(&mut command.descriptions[index]);
    let result = export_artifacts(command.compiler, command.program(index), directory, index, description);
    command.record(result)
}

unsafe extern "C" fn report_checked_library(context: *mut c_void) {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let path = command.path;
    command.report(format_args!("library {} checked\n", path.display()));
}

type ObjectCommandResult = Result<(), Box<dyn std::error::Error>>;

#[repr(C)]
struct ObjectCommandHost {
    import_interface: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    diagnostic: unsafe extern "C" fn(*mut c_void, CompileError, usize),
    compile: unsafe extern "C" fn(*mut c_void, *const CompileCommandLine),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::run_object_command"]
    fn run_object_command(line: *const CompileCommandLine, imports: *const usize,
        count: usize, context: *mut c_void, host: ObjectCommandHost);

    #[link_name = "bootstrap.cli::finish_object_command"]
    fn finish_object_command(line: *const CompileCommandLine, arguments: usize, context: *mut c_void,
        report: unsafe extern "C" fn(*mut c_void, usize, u64, u64) -> u32,
        complete: unsafe extern "C" fn(*mut c_void));
}

struct ObjectCommand<'a> {
    compiler: &'a blanguage::Compiler,
    args: &'a ToolArguments,
    operands: &'a Operands,
    module_inputs: blink_plugin::ModuleInputs,
    imports: Vec<blanguage::module::CompiledInterface>,
    result: ObjectCommandResult,
}

fn build_object(
    compiler: &blanguage::Compiler,
    args: &ToolArguments,
    operands: &Operands,
    line: &CompileCommandLine,
) -> ObjectCommandResult {
    let mut command = ObjectCommand { compiler, args, operands, module_inputs: Default::default(), imports: Vec::new(), result: Ok(()) };
    let host = ObjectCommandHost { import_interface, diagnostic: object_diagnostic, compile: compile_requested_object };
    unsafe {
        run_object_command(line, operands.imports.as_ptr(), operands.imports.len(),
            std::ptr::from_mut(&mut command).cast(), host);
    }
    command.result
}

fn read_interfaces(
    modules: &mut blink_plugin::ModuleInputs, path: &Path,
) -> Result<Vec<blanguage::module::CompiledInterface>, Box<dyn std::error::Error>> {
    let mut interfaces = Vec::new();
    for input in modules.expand(path)? {
        interfaces.extend(blanguage::module::CompiledInterface::read(&input)?);
    }
    Ok(interfaces)
}

unsafe extern "C" fn import_interface(context: *mut c_void, index: usize) -> u32 {
    let command = unsafe { &mut *context.cast::<ObjectCommand<'_>>() };
    match read_interfaces(&mut command.module_inputs, command.args.path(index).as_ref()) {
        Ok(interfaces) => {
            command.imports.extend(interfaces);
            1
        }
        Err(error) => {
            command.result = Err(error);
            0
        }
    }
}

unsafe extern "C" fn object_diagnostic(context: *mut c_void, error: CompileError, index: usize) {
    let command = unsafe { &mut *context.cast::<ObjectCommand<'_>>() };
    command.result = error.result(command.args, index);
}

unsafe extern "C" fn compile_requested_object(context: *mut c_void, line: *const CompileCommandLine) {
    let command = unsafe { &mut *context.cast::<ObjectCommand<'_>>() };
    command.result = command.compile(unsafe { &*line });
}

impl ObjectCommand<'_> {
    fn compile(&mut self, line: &CompileCommandLine) -> ObjectCommandResult {
        let arguments = self.args.native();
        let path = self.args.path(line.source_index);
        let root = (line.root_index < arguments.len()).then(|| self.args.path(line.root_index));
        let root = root.as_deref()
            .or_else(|| path.parent().filter(|parent| !parent.as_os_str().is_empty()))
            .unwrap_or_else(|| Path::new("."));
        let output = self.args.path(line.output_index);
        use blanguage::build::ObjectKind;
        let instances;
        let kind = match line.mode {
            EntryMode::Module => {
                instances = self.operands.instances(arguments);
                ObjectKind::Module(&instances)
            }
            EntryMode::GpuProgram => {
                let entry = unsafe { parsed_text(&arguments[line.entry_index]) };
                self.compiler.build_gpu_object(
                    path.as_ref(), root, entry, std::mem::take(&mut self.imports), output.as_ref(),
                ).map_err(|error| -> Box<dyn std::error::Error> { error })?;
                use std::io::Write;
                writeln!(std::io::stdout().lock(), "GPU object {entry} -> {}", output.display())?;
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
        let imports = std::mem::take(&mut self.imports);
        let compiled = self.compiler.build_object_with_interfaces(path.as_ref(), root, imports, kind, output.as_ref())
            .map_err(|error| -> Box<dyn std::error::Error> { error })?;
        let mut completion = ObjectCompletion { args: self.args, output: output.as_ref(), compiled, result: Ok(()) };
        unsafe {
            finish_object_command(line, arguments.len(), std::ptr::from_mut(&mut completion).cast(),
                write_object_report, announce_object);
        }
        completion.result
    }
}

struct ObjectCompletion<'a> {
    args: &'a ToolArguments,
    output: &'a Path,
    compiled: blanguage::build::ObjectCompilation,
    result: ObjectCommandResult,
}

unsafe extern "C" fn write_object_report(context: *mut c_void, index: usize, budget: u64, has_budget: u64) -> u32 {
    let output = unsafe { &mut *context.cast::<ObjectCompletion<'_>>() };
    output.result = output.compiled.write_stack_report(output.args.path(index).as_ref(), (has_budget != 0).then_some(budget))
        .map_err(Into::into);
    u32::from(output.result.is_ok())
}

unsafe extern "C" fn announce_object(context: *mut c_void) {
    use std::io::Write;
    let output = unsafe { &mut *context.cast::<ObjectCompletion<'_>>() };
    output.result = writeln!(std::io::stdout().lock(), "object {} -> {}{}", output.compiled.object.name(),
        output.output.display(), if output.compiled.reused { " (reused)" } else { "" }).map_err(Into::into);
}

type GpuImage<'a> = spirv::ProgramImage<&'a Program>;
type CpuImage<'a> = native::ProgramImage<&'a Program>;

#[repr(C)]
#[derive(Clone, Copy)]
struct Span {
    data: *const c_void,
    length: usize,
}

impl Span {
    fn new<T>(items: &[T]) -> Self {
        Self {
            data: items.as_ptr().cast(),
            length: items.len(),
        }
    }

    fn absent() -> Self {
        Self {
            data: ptr::null(),
            length: 0,
        }
    }

    // The item type and lifetime are those of the original borrowed slice.
    unsafe fn as_slice<'a, T>(self) -> &'a [T] {
        unsafe { slice::from_raw_parts(self.data.cast(), self.length) }
    }
}

#[repr(C)]
struct CpuStage {
    image: ImageStage,
    custom_scan: bool,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct OutputDirectory {
    data: *const u16,
    length: usize,
}

impl OutputDirectory {
    pub(crate) const MISSING: Self = Self { data: ptr::null(), length: 0 };

    pub(crate) fn new(units: &[u16]) -> Self {
        Self { data: units.as_ptr(), length: units.len() - 1 }
    }
}

#[repr(C)]
struct ExportHost {
    context: *mut c_void,
    directory: OutputDirectory,
    open_image: unsafe extern "C" fn(*mut c_void, Target) -> Span,
    close_image: unsafe extern "C" fn(*mut c_void),
    gpu: ImageSource,
    cpu_stage: unsafe extern "C" fn(*const c_void, usize) -> CpuStage,
    spirv_error: unsafe extern "C" fn(*mut c_void, u64, Span),
    layout: Span,
    native_view: unsafe extern "C" fn(*const c_void) -> NativeCodeView,
    native: NativeCodeSource,
    native_error: unsafe extern "C" fn(*mut c_void, NativeEncoding),
    layout_json: unsafe extern "C" fn(*mut c_void, ArtifactSink),
    io_error: unsafe extern "C" fn(*mut c_void, u32, u32),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::export_program_artifacts"]
    fn export_program_artifacts(
        target: Target,
        name: Span,
        ordinal: usize,
        host: ExportHost,
    );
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
    directory: OutputDirectory,
    ordinal: usize,
    layout: String,
) -> Result<(), Box<dyn std::error::Error>> {
    let name = program.name().as_bytes();
    let mut image = None;
    let mut decode_error = None;
    let mut export = Export {
        compiler,
        program,
        image: ptr::from_mut(&mut image),
        error: None,
    };
    // B only borrows these objects synchronously. The image outlives every
    // shader and machine code borrow and is released before the next target.
    unsafe {
        export_program_artifacts(
            program.target(),
            Span::new(name),
            ordinal,
            host(ptr::from_mut(&mut export).cast(), directory, Span::new(layout.as_bytes()), NativeCodeSource::new(ptr::from_mut(&mut decode_error))),
        );
    }
    export.error.or(decode_error).map_or(Ok(()), Err)
}

fn host(context: *mut c_void, directory: OutputDirectory, layout: Span, native: NativeCodeSource) -> ExportHost {
    ExportHost {
        context,
        directory,
        open_image,
        close_image,
        gpu: ImageSource::for_program::<&Program>(),
        cpu_stage,
        spirv_error,
        layout,
        native_view: NativeCode::artifact_view,
        native,
        native_error,
        layout_json,
        io_error,
    }
}

enum ExportedImage<'a> { Gpu(GpuImage<'a>), Cpu(CpuImage<'a>) }

unsafe extern "C" fn open_image(context: *mut c_void, target: Target) -> Span {
    let export = unsafe { &mut *context.cast::<Export>() };
    let image = match target {
        Target::Gpu => export.compiler.spirv(export.program).map(ExportedImage::Gpu),
        Target::Cpu => export.compiler.native(export.program).map(ExportedImage::Cpu),
        Target::Compute => unreachable!("the export owner requests one concrete target"),
    };
    match image {
        Ok(image) => match unsafe { &mut *export.image }.insert(image) {
            ExportedImage::Gpu(image) => Span { data: ptr::from_ref(image).cast(), length: image.stages().len() },
            ExportedImage::Cpu(image) => Span { data: ptr::from_ref(image).cast(), length: image.stages().len() },
        },
        Err(error) => {
            export.error = Some(io::Error::other(error).into());
            Span::absent()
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

unsafe extern "C" fn spirv_error(context: *mut c_void, word_offset: u64, reason: Span) {
    let export = unsafe { &mut *context.cast::<Export>() };
    let reason = unsafe { std::str::from_utf8_unchecked(reason.as_slice()) };
    export.error = Some(spirv::DecodeError {
        offset_words: (word_offset != u64::MAX).then_some(word_offset as usize),
        reason: reason.to_owned(),
    }.into());
}

pub(crate) fn output_error(kind: u32, status: u32) -> io::Error {
    if kind == 3 {
        io::Error::new(io::ErrorKind::WriteZero, "failed to write whole buffer")
    } else {
        io::Error::from_raw_os_error(status as i32)
    }
}

unsafe extern "C" fn io_error(context: *mut c_void, kind: u32, status: u32) {
    let export = unsafe { &mut *context.cast::<Export>() };
    export.error = Some(output_error(kind, status).into());
}

unsafe extern "C" fn native_error(context: *mut c_void, status: NativeEncoding) {
    unsafe { &mut *context.cast::<Export>() }.error = status.result(None).err();
}

unsafe extern "C" fn layout_json(context: *mut c_void, sink: ArtifactSink) {
    interface_layout_into(unsafe { &*context.cast::<Export>() }.program, sink);
}
