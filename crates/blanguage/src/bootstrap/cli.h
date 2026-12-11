module bootstrap.cli;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
import bootstrap.metadata_read;
import bootstrap.spirv_reports;
import bootstrap.spirv_observation;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_image;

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
    cfn<RunnerProgramStatus,address,u64,u64,u64,u32,address> prepare;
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
    requires nonzero(host.prepare) requires nonzero(host.named_error)
    requires nonzero(host.texture_elements) requires nonzero(host.uniform_elements)
    requires nonzero(host.bind) requires nonzero(host.keep_output) requires nonzero(host.begin)
    requires nonzero(host.run_cpu) requires nonzero(host.run_gpu)
    requires nonzero(host.make_output_dir) requires nonzero(host.write_output) requires nonzero(host.finish);

enum CompileCommand:u32 {
    Unknown=0; Version=1; Help=2; Inputs=3; X64=4; Code=6; Spirv=7;
    Layout=8; Ir=9; Object=10; Check=11; Build=12; BootstrapBuild=13;
};

enum CompileError:u32 {
    None=0; MissingResourceOperand=1; ResourceText=2; DuplicateJobs=3; DuplicateCpus=4;
    DuplicateParameterLimit=5; EmptyNumber=6; InvalidNumber=7; Overflow=8; ZeroJobs=9;
    CpuSyntax=10; ResourceConflict=11; InputsUsage=12; CommandText=13; MissingSource=14;
    UnknownCommand=15; MissingOptionOperand=16; OptionText=17; UnknownOption=18;
    EntryText=20; InstanceText=21; MissingOutput=23;
    CodeUsage=24; ObjectCodeUsage=25; IrUsage=26; IrModeRepeated=27; IrFunctionRepeated=28;
    IrStageRepeated=29; IrOption=30; IrFunctionMode=31; IrStageMode=32; IrInstanceMode=33;
    LayoutUsage=35; LayoutOption=36; X64Usage=37; X64Option=38;
    X64Repeated=39; SpirvUsage=41;
    X64RangeStart=42; X64RangeOverflow=43; X64RangeOutside=44;
    BootstrapUsage=45;
};

extern "C" EncodedBytes format_compile_error(CompileError error, EncodedBytes argument) on cpu;
extern "C" void release_cli_bytes(address data) on cpu;

enum EntryMode:u32 { Module=0; Application=1; Program=2; GpuProgram=3; CpuProgram=4; };

struct CliProcessor { u16 group; u8 number; u8 reserved; };
struct CliOperands {
    address imports;
    u64 import_count;
    address instances;
    u64 instance_count;
    address processors;
    u64 processor_count;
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
    EntryMode mode;
    CompilerResources resources;
    u64 jobs;
    u64 has_parameter_limit;
};

// Slices borrow the original images during synchronous export.
struct ExportSpan { address data; u64 length; };
enum ExportTarget:u32 { Compute=0; Cpu=1; Gpu=2; };
struct ExportCpuStage {
    ImageStage image;
    bool custom_scan;
};

struct ExportOutcome {
    u32 io_kind;
    u32 io_status;
    NativeEncoding native_status;
};

struct ExportHost {
    address context;
    OutputDirectory directory;
    cfn<ExportSpan,address,ExportTarget> open_image;
    cfn<void,address> close_image;
    ImageSource gpu;
    cfn<ExportCpuStage,address,u64> cpu_stage;
    cfn<void,address,u64,ExportSpan> spirv_error;
    ExportSpan layout;
    NativeCodeSource native;
    cfn<void,address,ArtifactSink> layout_json;
};

extern "C" ExportOutcome export_program_artifacts(ExportTarget target, ExportSpan name, u64 ordinal, ExportHost host) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu.stage) requires nonzero(host.gpu.words)
    requires nonzero(host.spirv_error)
    requires nonzero(host.cpu_stage)
    requires nonzero(host.native.decode) requires nonzero(host.native.origin) requires nonzero(host.layout_json);

struct DispatchOutcome {
    CompileError error;
    u32 open_status;
    u32 read_kind;
    u32 read_code;
    u64 error_index;
};

struct CompileDispatchHost {
    address context;
    cfn<void,address> version;
    cfn<void,address,EncodedBytes,ArtifactInput,address> inputs;
    cfn<void,address,CompileCommand> raw_query;
    cfn<void,address,SpirvByteEncoding> spirv;
    cfn<void,address,address,address,cfn<void,address,address,address,address>> with_compiler;
    cfn<void,address,address,address,address> typed_query;
    cfn<void,address,address,address,address> object;
    cfn<void,address,address,address,address> program_command;
    cfn<void,address,address,address,address> bootstrap_build;
};

// Arguments are borrowed for the synchronous command; parsed operands are owned by B.
extern "C" DispatchOutcome run_compile_command(address arguments,address paths,u64 count,
    CompileDispatchHost host) on cpu
    requires nonzero(host.version)
    requires nonzero(host.inputs) requires nonzero(host.raw_query)
    requires nonzero(host.spirv) requires nonzero(host.with_compiler)
    requires nonzero(host.typed_query) requires nonzero(host.object) requires nonzero(host.program_command)
    requires nonzero(host.bootstrap_build);

struct BootstrapBytes { address data; u64 count; };
struct BootstrapModuleView {
    BootstrapBytes source;
    BootstrapBytes root;
    BootstrapBytes output;
    BootstrapBytes dependencies;
    u64 instance_start;
    u64 instance_count;
};
enum BootstrapPlanKind:u32 { Complete=0; Invalid=1; Instance=2; Library=3; Input=4; };
struct BootstrapPlanView {
    address owner;
    address modules;
    u64 module_count;
    address instances;
    u64 instance_count;
    BootstrapBytes library;
    BootstrapPlanKind kind;
    u32 status;
};
extern "C" BootstrapPlanView load_bootstrap_plan() on cpu;
extern "C" void release_bootstrap_plan(address owner) on cpu;

enum ProgramRequest:u32 { Check=0; All=1; Entry=2; };
struct ProgramResults { u64 count; u32 generics; u32 success; };
struct ProgramOutcome { u32 missing_output; u32 io_kind; u32 io_status; };
struct ProgramCommandHost {
    address context;
    cfn<ProgramResults,address,ProgramRequest,u64> compile;
    cfn<u32,address> report_generics;
    cfn<u32,address,u64,u32> describe;
    cfn<u32,address,OutputDirectory,u64> export_program_artifacts;
    cfn<void,address> report_library;
};
extern "C" ProgramOutcome run_program_command(
    CompileCommand command, address paths, u64 arguments, u64 entry, u64 output, ProgramCommandHost host
) on cpu
    requires nonzero(host.compile) requires nonzero(host.report_generics) requires nonzero(host.describe)
    requires nonzero(host.export_program_artifacts) requires nonzero(host.report_library);

struct ObjectCommandHost {
    cfn<u32,address,u64> import_interface;
    cfn<void,address,address> compile;
};

// The parsed import indices and command line are borrowed for this call.
extern "C" CompileError run_object_command(address command, address imports, u64 count,
    address context, ObjectCommandHost host) on cpu
    requires nonzero(host.import_interface) requires nonzero(host.compile);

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
struct QueryPathView { EncodedBytes data; u32 text; };
struct QueryValue { EncodedBytes json; EncodedBytes name; u64 offset; u32 ready; };
struct QueryOutcome {
    EncodedBytes output;
    CompileError error;
    u32 open_status;
    u32 read_kind;
    u32 read_code;
    u64 error_index;
};
struct QueryHost {
    address context;
    cfn<u32,address,QueryPathKind,u64> resolve;
    cfn<QueryPathView,address,QueryPathKind,u64> path;
    cfn<u32,address,u64> import_interface;
    cfn<QueryValue,address,CodeRequest,EncodedBytes,EncodedBytes,u32> code;
    cfn<QueryValue,address,IrSelection,address,u64> ir;
    cfn<QueryValue,address,u64,u64,u64> layout;
    cfn<QueryValue,address,EncodedBytes,u64> x64;
};

extern "C" QueryOutcome run_observation_query(CompileCommand command,address arguments,address paths,u64 count,QueryHost host) on cpu
    requires nonzero(host.resolve) requires nonzero(host.path)
    requires nonzero(host.import_interface)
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
