module bootstrap.cli;
import codec.number_text;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
import bootstrap.metadata_read;
import bootstrap.spirv_reports;

// Argument bytes and the input index array are borrowed for the duration of the call.
struct CliArgument {
    address bytes;
    u64 length;
    u64 text;
};

struct LinkCommandHost {
    address context;
    cfn<void,address,u64> append_input;
    cfn<void,address,address,u64> diagnostic;
    cfn<void,address,address,u64> help;
    cfn<void,address> version;
    cfn<u32,address,u64> link;
    cfn<u32,address,u64> archive;
    cfn<u32,address,u64> host_archive;
    cfn<u32,address,u64,u64,u64> stack_report;
    cfn<void,address,u64,address,u64> complete;
};

extern "C" void run_link_command(address arguments, u64 count, LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete);

enum RunnerProgramStatus:u32 { Failed=0; Ready=1; Missing=2; Conditional=3; NativeBindings=4; };
enum RunnerInput:u32 { DataFile=0; DataCount=1; Texture=2; Value=3; };
enum RunnerDiagnostic:u32 { MissingProgram=0; ConditionalProgram=1; MissingValue=2; NonTextValue=3; };

struct RunnerProgram {
    u64 datasets;
    u64 textures;
    u64 texture_elements;
    u64 uniforms;
};

struct RunnerCommandHost {
    address context;
    cfn<void,address,address,u64> diagnostic;
    cfn<void,address,address,u64> help;
    cfn<void,address> version;
    cfn<RunnerProgramStatus,address,u64,u64,u64,address> compile;
    cfn<void,address,RunnerDiagnostic,u64> named_error;
    cfn<u64,address,u64> texture_elements;
    cfn<u64,address,u64> uniform_elements;
    cfn<u32,address,RunnerInput,u64,u64,u64> bind;
    cfn<u32,address,u64> keep_output;
    cfn<void,address> begin;
    cfn<u32,address> run_cpu;
    cfn<u32,address,u32> run_gpu;
    cfn<u32,address,u64> make_output_dir;
    cfn<u32,address,u64,u64> write_output;
    cfn<void,address> finish;
};

extern "C" void run_runner_command(address arguments, u64 count, RunnerCommandHost host) on cpu
    requires nonzero(host.diagnostic) requires nonzero(host.help) requires nonzero(host.version)
    requires nonzero(host.compile) requires nonzero(host.named_error)
    requires nonzero(host.texture_elements) requires nonzero(host.uniform_elements)
    requires nonzero(host.bind) requires nonzero(host.keep_output) requires nonzero(host.begin)
    requires nonzero(host.run_cpu) requires nonzero(host.run_gpu)
    requires nonzero(host.make_output_dir) requires nonzero(host.write_output) requires nonzero(host.finish);

enum CompileCommand:u32 {
    Unknown=0; Version=1; Help=2; Inputs=3; X64=4; Image=5; Code=6; Spirv=7;
    Layout=8; Ir=9; Object=10; Check=11; Build=12; BootstrapBuild=13;
};

enum CompileError:u32 {
    None=0; MissingResourceOperand=1; ResourceText=2; DuplicateJobs=3; DuplicateCpus=4;
    DuplicateParameterLimit=5; EmptyNumber=6; InvalidNumber=7; Overflow=8; ZeroJobs=9;
    CpuSyntax=10; ResourceConflict=11; InputsUsage=12; CommandText=13; MissingSource=14;
    UnknownCommand=15; MissingOptionOperand=16; OptionText=17; UnknownOption=18; BudgetText=19;
    EntryText=20; InstanceText=21; BudgetWithoutReport=22; MissingOutput=23;
    CodeUsage=24; ObjectCodeUsage=25; IrUsage=26; IrModeRepeated=27; IrFunctionRepeated=28;
    IrStageRepeated=29; IrOption=30; IrFunctionMode=31; IrStageMode=32; IrInstanceMode=33;
    LayoutUsage=35; LayoutOption=36; X64Usage=37; X64Option=38;
    X64Repeated=39; ImageUsage=40; SpirvUsage=41;
    X64RangeStart=42; X64RangeOverflow=43; X64RangeOutside=44;
    BootstrapUsage=45;
};

struct CompileDiagnosticHost {
    address context;
    cfn<void,address,address,u64> text;
    cfn<void,address,u64> argument;
};

extern "C" void render_compile_error(CompileError error, u64 index, CompileDiagnosticHost host) on cpu
    requires nonzero(host.text) requires nonzero(host.argument);
extern "C" void write_compile_help(address context, cfn<void,address,address,u64> emit) on cpu
    requires nonzero(emit);

enum EntryMode:u32 { Module=0; Application=1; Program=2; };

struct OperandSink {
    address context;
    cfn<void,address,u64> import_path;
    cfn<void,address,u64> instance_name;
    cfn<void,address,u16,u8> processor;
};

enum CompilerResources:u32 { Available=0; Workers=1; Processors=2; Inherited=3; };

struct CompileCommandLine {
    CompileCommand command;
    CompileError prefix_error;
    CompileError error;
    u32 max_parameter_bytes;
    u64 command_index;
    u64 error_index;
    u64 source_index;
    u64 output_index;
    u64 root_index;
    u64 entry_index;
    u64 report_index;
    u64 budget;
    u64 has_budget;
    EntryMode mode;
    CompilerResources resources;
    u64 jobs;
    u64 has_parameter_limit;
};

// Slices borrow original values during the image callback. The shader
// and initializer accessors interpret the original Rust element layout.
struct ExportSpan { address data; u64 length; };
enum ExportTarget:u32 { Compute=0; Cpu=1; Gpu=2; };
enum ExportContent:u32 {
    Native=0; NativeJson=1; Layout=2; LayoutJson=3;
};

struct ExportGpuStage {
    ExportSpan main;
    ExportSpan tail;
    ExportSpan scan_add;
    ExportSpan dispatch;
    ExportSpan selector;
    ExportSpan finish_name;
    ExportSpan finish;
    u64 shared_bytes;
};

struct ExportGpuAdditional {
    ExportSpan sort;
    ExportSpan segmented_single_group;
    ExportSpan terminal_root;
    ExportSpan terminal_tail;
};

enum ExportContinuation:u32 { None=0; ReductionTail=1; ScanAdd=2; CompactScatter=3; SegmentedFinish=4; Scan=5; };

struct ExportCpuStage {
    address main;
    ExportContinuation continuation;
    address first;
    address second;
    bool custom_scan;
    ExportSpan initialize;
    address histogram;
    address scatter;
    address gather;
};

struct ExportPayload { ExportSpan bytes; u32 ready; };

struct ExportHost {
    address context;
    OutputDirectory directory;
    cfn<ExportSpan,address,ExportTarget> open_image;
    cfn<void,address> close_image;
    cfn<ExportGpuStage,address,u64> gpu_stage;
    cfn<void,address,address,u64> append_layout;
    cfn<ExportGpuAdditional,address,u64> gpu_additional;
    cfn<ExportSpan,ExportSpan,u64> gpu_sort_shader;
    cfn<ExportCpuStage,address,u64> cpu_stage;
    cfn<address,ExportSpan,u64> cpu_initializer;
    cfn<ExportSpan,address> relocations;
    cfn<RelocationRow,address,u64> relocation;
    cfn<void,address,u64,ExportSpan> spirv_error;
    cfn<ExportPayload,address,ExportContent,ExportSpan> render;
    cfn<void,address,u32,u32> io_error;
};

extern "C" void export_program(ExportTarget target, ExportSpan name, u64 ordinal, ExportHost host) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu_stage) requires nonzero(host.append_layout)
    requires nonzero(host.gpu_additional) requires nonzero(host.gpu_sort_shader)
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error)
    requires nonzero(host.cpu_stage) requires nonzero(host.cpu_initializer)
    requires nonzero(host.relocations) requires nonzero(host.relocation);

struct CompileDispatchHost {
    address context;
    cfn<void,address,CompileError,u64> diagnostic;
    cfn<void,address> version;
    cfn<void,address> help;
    cfn<void,address,EncodedBytes,ArtifactInput,address> inputs;
    cfn<void,address,CompileCommand> raw_query;
    cfn<void,address,ImageExportResult> image;
    cfn<void,address,u32,u32,u32> artifact_read_error;
    cfn<void,address,address,u64> append_artifact_report;
    cfn<void,address,SpirvByteEncoding> spirv;
    cfn<void,address,address,cfn<void,address,address,address>> with_compiler;
    cfn<void,address,address,address> typed_query;
    cfn<void,address,address,address> object;
    cfn<void,address,address,address> program_command;
    cfn<void,address,address,address> bootstrap_build;
};

// Arguments and operand storage belong to the caller for the synchronous command.
extern "C" void run_compile_command(address arguments,address paths,u64 count, OperandSink operands, u32 inherited,
    CompileDispatchHost host) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name) requires nonzero(operands.processor)
    requires nonzero(host.diagnostic) requires nonzero(host.version) requires nonzero(host.help)
    requires nonzero(host.inputs) requires nonzero(host.raw_query) requires nonzero(host.image)
    requires nonzero(host.artifact_read_error) requires nonzero(host.append_artifact_report)
    requires nonzero(host.spirv) requires nonzero(host.with_compiler)
    requires nonzero(host.typed_query) requires nonzero(host.object) requires nonzero(host.program_command)
    requires nonzero(host.bootstrap_build);

struct BootstrapBytes { address data; u64 count; };
struct BootstrapPlanHost {
    address context;
    cfn<void,address,BootstrapBytes,BootstrapBytes,BootstrapBytes,BootstrapBytes> module;
    cfn<u32,address,BootstrapBytes> instance;
    cfn<void,address,BootstrapBytes,BootstrapBytes> archive;
};
enum BootstrapPlanResult:u32 { Complete=0; Invalid=1; Instance=2; };
extern "C" BootstrapPlanResult read_bootstrap_plan(BootstrapBytes bytes,BootstrapPlanHost host) on cpu
    requires nonzero(host.module) requires nonzero(host.instance) requires nonzero(host.archive);

enum ProgramRequest:u32 { Check=0; All=1; Entry=2; };
struct ProgramResults { u64 count; u32 generics; u32 success; };
struct ProgramCommandHost {
    address context;
    cfn<ProgramResults,address,ProgramRequest,u64> compile;
    cfn<u32,address> report_generics;
    cfn<u32,address,u64,u32> describe;
    cfn<OutputDirectory,address,u64> output_directory;
    cfn<void,address,u32,u32> output_error;
    cfn<u32,address,OutputDirectory,u64> export_program;
    cfn<void,address> report_library;
};
extern "C" void run_program_command(CompileCommand command, u64 arguments, u64 entry, u64 output, ProgramCommandHost host) on cpu
    requires nonzero(host.compile) requires nonzero(host.report_generics) requires nonzero(host.describe)
    requires nonzero(host.output_directory) requires nonzero(host.output_error) requires nonzero(host.export_program) requires nonzero(host.report_library);

struct ObjectCommandHost {
    cfn<u32,address,u64> import_interface;
    cfn<void,address,CompileError,u64> diagnostic;
    cfn<void,address,address> compile;
};

// The parsed import indices and command line are borrowed for this call.
extern "C" void run_object_command(address command, address imports, u64 count,
    address context, ObjectCommandHost host) on cpu
    requires nonzero(host.import_interface) requires nonzero(host.diagnostic) requires nonzero(host.compile);

extern "C" void finish_object_command(address command, u64 arguments, address context,
    cfn<u32,address,u64,u64,u64> report, cfn<void,address> complete) on cpu
    requires nonzero(report) requires nonzero(complete);

enum CodeInput:u32 { Entry=0; Image=1; Object=2; };
enum CodeQuery:u32 { Code=0; Source=1; };
enum CodeSelector:u32 { Sections=0; Section=1; Function=2; };

struct CodeCommandLine {
    CodeInput input;
    CodeQuery query;
    CompileError error;
    CodeSelector selector;
    u64 source_index;
    u64 observations_index;
    u64 selected;
    u64 range_start;
    u64 range_end;
};

struct IrCommandLine {
    EntryMode mode;
    CompileError error;
    u64 error_index;
    u64 root_index;
    u64 entry_index;
    u64 function_index;
    u64 stage;
    u64 has_stage;
    u64 imports;
    u64 instances;
};

enum QueryPathKind:u32 { Source=0; Root=1; Import=2; };
enum QueryFile:u32 { Input=0; Resolved=1; Observations=2; };
enum CodeOperation:u32 {
    EntryCode=0; EntrySource=1; ImageCode=2; ImageSource=3;
    ObjectCode=4; ObjectObservedCode=5; ObjectSource=6;
};
struct CodeRequest {
    CodeOperation operation;
    CodeSelector selector;
    u64 source;
    u64 selected;
    u64 start;
    u64 end;
};
struct IrSelection {
    EntryMode mode;
    u64 arguments;
    u64 entry;
    u64 function;
    u64 stage;
    u64 has_stage;
};
struct QueryRead { u64 length; u32 ready; };
struct QueryPathView { EncodedBytes data; u32 text; };
struct QueryValue { EncodedBytes json; EncodedBytes name; u64 offset; u32 ready; };
struct QueryHost {
    address context;
    ArtifactSink sink;
    cfn<void,address,CompileError,u64> diagnostic;
    cfn<u32,address,QueryPathKind,u64> resolve;
    cfn<QueryRead,address,QueryFile,u64> read;
    cfn<QueryPathView,address,QueryPathKind,u64> path;
    cfn<EncodedBytes,address,u64> instance;
    cfn<u32,address,u64> import_interface;
    cfn<QueryValue,address,CodeRequest> code;
    cfn<QueryValue,address,IrSelection> ir;
    cfn<QueryValue,address,u64,u64,u64> layout;
    cfn<QueryValue,address,u64,u64,u64> x64;
};

extern "C" void run_observation_query(CompileCommand command,address arguments,u64 count,OperandSink operands,QueryHost host) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name)
    requires nonzero(host.sink.append) requires nonzero(host.diagnostic)
    requires nonzero(host.resolve) requires nonzero(host.read) requires nonzero(host.path)
    requires nonzero(host.instance) requires nonzero(host.import_interface)
    requires nonzero(host.code) requires nonzero(host.ir) requires nonzero(host.layout) requires nonzero(host.x64);

struct LayoutCommandLine {
    CompileError error;
    u64 error_index;
    u64 root_index;
    u64 field_index;
};

struct X64CommandLine {
    CompileError error;
    u64 error_index;
    u64 ip;
    u64 offset;
    u64 length;
    u64 has_length;
};

struct X64Range {
    u64 end;
    u64 start_ip;
    CompileError error;
};

struct MsvcText { u64 start; u64 units; };
struct MsvcWide { address data; u64 units; };
struct MsvcGroup { address spans; u64 count; };
struct MsvcArguments {
    address text;
    MsvcWide output;
    MsvcGroup inputs;
    MsvcWide import_library;
    MsvcGroup search_paths;
    MsvcGroup libraries;
    MsvcGroup exports;
    u64 stack_reserve;
};
// Paths borrow MsvcWide rows. Libraries and exports use MsvcText ranges into
// the caller's encoded names. The caller owns those inputs and the output.
extern "C" u64 write_msvc_arguments(MsvcArguments input, address output) on cpu;
