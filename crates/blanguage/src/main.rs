mod process_arguments;
mod export;
mod input_facts;
mod image_export;
mod code_facts;
mod ir_facts;
mod json;
mod text;
mod layout_facts;
mod x64_facts;

use std::{ffi::{OsStr, OsString, c_void}, io::Write, num::NonZeroUsize, os::windows::ffi::OsStrExt, path::Path, process::ExitCode};

#[repr(C)]
struct Argument {
    bytes: *const u8,
    length: u64,
    text: u64,
}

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

    fn instances(&self, args: &[OsString]) -> Vec<String> {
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

/// The index must name an operand whose original OsString was marked as UTF-8 by B's caller.
unsafe fn parsed_text(arg: &OsStr) -> &str {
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
    inputs: unsafe extern "C-unwind" fn(*mut c_void, usize),
    x64: unsafe extern "C-unwind" fn(*mut c_void),
    image: unsafe extern "C-unwind" fn(*mut c_void, usize, usize),
    code: unsafe extern "C-unwind" fn(*mut c_void),
    spirv: unsafe extern "C-unwind" fn(*mut c_void, usize),
    with_compiler: unsafe extern "C-unwind" fn(*mut c_void, &CompileCommandLine, CompilerAction),
    layout: CompilerAction,
    ir: CompilerAction,
    object: CompilerAction,
    program_command: CompilerAction,
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.cli::run_compile_command"]
    fn run_compile_command(
        arguments: *const Argument,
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
    args: &'a [OsString],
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
    output.message.push_str(&output.args[index].to_string_lossy());
}

unsafe extern "C" fn print_compile_help(_: *mut c_void, data: *const u8, length: usize) {
    // The B command module borrows a UTF-8 literal for this call.
    let text = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(data, length)) };
    print!("{text}");
}

impl CompileError {
    const IR_USAGE: Self = Self(26);
    const LAYOUT_USAGE: Self = Self(35);
    const X64_USAGE: Self = Self(37);

    fn message(self, args: &[OsString], index: usize) -> Box<dyn std::error::Error> {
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

    fn result(self, args: &[OsString], index: usize) -> Result<(), Box<dyn std::error::Error>> {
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
    args: &'a [OsString],
    arguments: &'a [Argument],
    operands: &'a mut Operands,
    result: CommandResult,
}

fn run() -> CommandResult {
    let args = process_arguments::read();
    let arguments: Vec<_> = args.iter().map(|arg| {
        let bytes = arg.as_encoded_bytes();
        Argument { bytes: bytes.as_ptr(), length: bytes.len() as u64, text: u64::from(arg.to_str().is_some()) }
    }).collect();
    let inherited = std::env::var_os(worker_protocol::BOOTSTRAP_JOBSERVER).as_deref() == Some(OsStr::new("1"));
    let mut operands = Operands::default();
    let mut invocation = CompileInvocation {
        args: &args, arguments: &arguments, operands: &mut operands, result: Ok(()),
    };
    let host = CompileDispatchHost {
        context: std::ptr::from_mut(&mut invocation).cast(),
        diagnostic: command_diagnostic,
        version: command_version,
        help: command_help,
        inputs: command_inputs,
        x64: command_x64,
        image: command_image,
        code: command_code,
        spirv: command_spirv,
        with_compiler: with_compiler,
        layout: command_layout,
        ir: command_ir,
        object: command_object,
        program_command: command_program,
    };
    // B parses into the original operands before synchronously using the invocation.
    unsafe { run_compile_command(arguments.as_ptr(), arguments.len(), invocation.operands.sink(), u32::from(inherited), host); }
    invocation.result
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

unsafe extern "C-unwind" fn command_inputs(context: *mut c_void, source: usize) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = input_facts::print(Path::new(&invocation.args[source]));
}

unsafe extern "C-unwind" fn command_x64(context: *mut c_void) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = x64_facts::print(invocation.args, invocation.arguments);
}

unsafe extern "C-unwind" fn command_image(context: *mut c_void, source: usize, output: usize) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = image_export::export(Path::new(&invocation.args[source]), Path::new(&invocation.args[output]));
}

unsafe extern "C-unwind" fn command_code(context: *mut c_void) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = code_facts::print(invocation.args, invocation.arguments);
}

unsafe extern "C-unwind" fn command_spirv(context: *mut c_void, source: usize) {
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    invocation.result = blanguage::spirv::module_json_file(Path::new(&invocation.args[source]))
        .map(|facts| println!("{facts}"));
}

unsafe extern "C-unwind" fn with_compiler(context: *mut c_void, line: &CompileCommandLine, action: CompilerAction) {
    let compiler = {
        let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
        match line.compiler(std::mem::take(&mut invocation.operands.processors)) {
            Ok(compiler) => compiler,
            Err(error) => {
                invocation.result = Err(error.into());
                return;
            }
        }
    };
    unsafe { action(context, std::ptr::from_ref(&compiler).cast(), line); }
}

unsafe extern "C-unwind" fn command_layout(context: *mut c_void, compiler: *const c_void, line: &CompileCommandLine) {
    let compiler = unsafe { &*compiler.cast::<blanguage::Compiler>() };
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let start = line.command_index;
    invocation.result = layout_facts::print(compiler, &invocation.args[start..], &invocation.arguments[start..]);
}

unsafe extern "C-unwind" fn command_ir(context: *mut c_void, compiler: *const c_void, line: &CompileCommandLine) {
    let compiler = unsafe { &*compiler.cast::<blanguage::Compiler>() };
    let invocation = unsafe { &mut *context.cast::<CompileInvocation<'_>>() };
    let start = line.command_index;
    invocation.result = ir_facts::print(compiler, &invocation.args[start..], &invocation.arguments[start..]);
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

fn run_program(compiler: &blanguage::Compiler, args: &[OsString], line: &CompileCommandLine) -> CommandResult {
    line.error.result(args, line.error_index)?;
    let path = Path::new(&args[line.source_index]);
    let root = args.get(line.root_index).map(Path::new).unwrap_or_else(|| path.parent().unwrap());
    let mut program = ProgramCommand { compiler, args, path, root, compilation: None, descriptions: Vec::new(), output_units: Vec::new(), error: None };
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
    unsafe { run_program_command(line.command, args.len(), line.entry_index, line.output_index, host); }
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
    output_directory: unsafe extern "C" fn(*mut c_void, usize) -> export::OutputDirectory,
    output_error: unsafe extern "C" fn(*mut c_void, u32, u32),
    export_program: unsafe extern "C" fn(*mut c_void, export::OutputDirectory, usize) -> u32,
    report_library: unsafe extern "C" fn(*mut c_void),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::run_program_command"]
    fn run_program_command(command: CompileCommand, arguments: usize, entry: usize, output: usize, host: ProgramCommandHost);
}

struct ProgramCommand<'a> {
    compiler: &'a blanguage::Compiler,
    args: &'a [OsString],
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
            let entry = unsafe { parsed_text(&command.args[entry]) };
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

unsafe extern "C" fn output_directory(context: *mut c_void, output: usize) -> export::OutputDirectory {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let Some(path) = command.args.get(output) else {
        command.error = Some("缺少输出目录".into());
        return export::OutputDirectory::MISSING;
    };
    command.output_units = path.encode_wide().chain([0]).collect();
    export::OutputDirectory::new(&command.output_units)
}

unsafe extern "C" fn program_output_error(context: *mut c_void, kind: u32, status: u32) {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    command.error = Some(export::output_error(kind, status).into());
}

unsafe extern "C" fn export_requested_program(context: *mut c_void, directory: export::OutputDirectory, index: usize) -> u32 {
    let command = unsafe { &mut *context.cast::<ProgramCommand<'_>>() };
    let description = std::mem::take(&mut command.descriptions[index]);
    let result = export::program(command.compiler, command.program(index), directory, index, description);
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
    args: &'a [OsString],
    operands: &'a Operands,
    imports: Vec<blanguage::module::CompiledInterface>,
    result: ObjectCommandResult,
}

fn build_object(
    compiler: &blanguage::Compiler,
    args: &[OsString],
    operands: &Operands,
    line: &CompileCommandLine,
) -> ObjectCommandResult {
    let mut command = ObjectCommand { compiler, args, operands, imports: Vec::new(), result: Ok(()) };
    let host = ObjectCommandHost { import_interface, diagnostic: object_diagnostic, compile: compile_requested_object };
    unsafe {
        run_object_command(line, operands.imports.as_ptr(), operands.imports.len(),
            std::ptr::from_mut(&mut command).cast(), host);
    }
    command.result
}

unsafe extern "C" fn import_interface(context: *mut c_void, index: usize) -> u32 {
    let command = unsafe { &mut *context.cast::<ObjectCommand<'_>>() };
    match blanguage::module::CompiledInterface::read(Path::new(&command.args[index])) {
        Ok(interfaces) => {
            command.imports.extend(interfaces);
            1
        }
        Err(error) => {
            command.result = Err(error.into());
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
        let path = Path::new(&self.args[line.source_index]);
        let root = self.args.get(line.root_index).map(Path::new)
            .or_else(|| path.parent().filter(|parent| !parent.as_os_str().is_empty()))
            .unwrap_or_else(|| Path::new("."));
        let output = Path::new(&self.args[line.output_index]);
        use blanguage::build::ObjectKind;
        let instances;
        let kind = match line.mode {
            EntryMode::Module => {
                instances = self.operands.instances(self.args);
                ObjectKind::Module(&instances)
            }
            EntryMode::Program => {
                let entry = unsafe { parsed_text(&self.args[line.entry_index]) };
                let prefix = output.file_stem().and_then(|value| value.to_str()).ok_or("目标文件名不是UTF-8")?;
                ObjectKind::Library { entry, prefix }
            }
            EntryMode::Application => {
                let entry = self.args.get(line.entry_index)
                    .map(|entry| unsafe { parsed_text(entry) })
                    .unwrap_or("main");
                ObjectKind::Application(entry)
            }
        };
        let imports = std::mem::take(&mut self.imports);
        let compiled = self.compiler.build_object_with_interfaces(path, root, imports, kind, output)
            .map_err(|error| -> Box<dyn std::error::Error> { error })?;
        let mut completion = ObjectCompletion { args: self.args, output, compiled, result: Ok(()) };
        unsafe {
            finish_object_command(line, self.args.len(), std::ptr::from_mut(&mut completion).cast(),
                write_object_report, announce_object);
        }
        completion.result
    }
}

struct ObjectCompletion<'a> {
    args: &'a [OsString],
    output: &'a Path,
    compiled: blanguage::build::ObjectCompilation,
    result: ObjectCommandResult,
}

unsafe extern "C" fn write_object_report(context: *mut c_void, index: usize, budget: u64, has_budget: u64) -> u32 {
    let output = unsafe { &mut *context.cast::<ObjectCompletion<'_>>() };
    output.result = output.compiled.write_stack_report(Path::new(&output.args[index]), (has_budget != 0).then_some(budget))
        .map_err(Into::into);
    u32::from(output.result.is_ok())
}

unsafe extern "C" fn announce_object(context: *mut c_void) {
    use std::io::Write;
    let output = unsafe { &mut *context.cast::<ObjectCompletion<'_>>() };
    output.result = writeln!(std::io::stdout().lock(), "object {} -> {}{}", output.compiled.object.name(),
        output.output.display(), if output.compiled.reused { " (reused)" } else { "" }).map_err(Into::into);
}
