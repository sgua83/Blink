module bootstrap.artifact_encoding;
import bootstrap.spirv_observation;

struct EncodedBytes { address data; u64 length; };
enum EncodeStatus:u32 { Ready=0; FormatError=1; NoMemory=2; };
struct Encoding {
    EncodedBytes bytes;
    u64 word_offset;
    EncodeStatus status;
};

// Ready transfers JSON; FormatError transfers the decoder's reason.
extern "C" Encoding encode_spirv(address words,u64 count) on cpu;
struct SpirvByteEncoding { Encoding report; bool partial_word; };
extern "C" SpirvByteEncoding encode_spirv_bytes(address data,u64 length) on cpu;
extern "C" Encoding encode_shader(ShaderView shader) on cpu;
extern "C" Encoding encode_spirv_image(Text name,u64 count,ImageSource source) on cpu
    requires nonzero(source.stage) requires nonzero(source.additional) requires nonzero(source.sorted);
extern "C" void release_artifact_bytes(address data) on cpu;

enum RelocationKind:u32 { Print=0; External=1; Function=2; };
struct RelocationRow {
    EncodedBytes first;
    EncodedBytes second;
    u64 offset;
    RelocationKind kind;
    u32 scalar;
};
struct RelocationText {
    EncodedBytes bytes;
    u32 failed;
};

// The source and both symbol names are borrowed through this synchronous encoding.
extern "C" RelocationText encode_relocations(address source,u64 count,cfn<RelocationRow,address,u64> row) on cpu
    requires nonzero(row);

struct ArtifactSink {
    address context;
    cfn<void,address,address,u64> append;
};

extern "C" void json_string(ArtifactSink sink,EncodedBytes value) on cpu requires nonzero(sink.append);

extern "C" void json_hex(ArtifactSink sink,EncodedBytes bytes) on cpu requires nonzero(sink.append);

extern "C" void decimal(ArtifactSink sink,u64 value) on cpu requires nonzero(sink.append);

enum NativeTailKind:u32 { StackProbe=0; Alignment=1; Literal=2; };
struct NativeTailRegion { u64 end; NativeTailKind kind; };
struct NativeOffset { u64 value; u32 present; };
struct NativeTailReference { u64 target; EncodedBytes fields; };

struct NativeCodeView {
    EncodedBytes bytes;
    EncodedBytes unwind;
    EncodedBytes tails;
    EncodedBytes relocations;
    u64 function_end;
    u64 stack_bytes;
    u64 calls;
    u64 references;
    u32 has_references;
};

enum NativeOrigin:u32 { Operations=0; FunctionAbi=1; };
struct NativeCodeSource {
    address context;
    cfn<NativeOffset,address,u64> call_site;
    cfn<RelocationRow,address,u64> relocation;
    cfn<NativeTailReference,address,u64> reference_at;
    cfn<u32,address,ArtifactSink,u64,u64,u64> decode;
    cfn<void,address,ArtifactSink,NativeOrigin> origin;
};

enum NativeEncoding:u32 { Ready=0; DecodeFailed=1; InvalidRegion=2; };

// All code and facts are borrowed through the call. Decode and origin append
// facts from their original owners; this writer owns composition and order.
extern "C" NativeEncoding write_native_code(NativeCodeView code,NativeCodeSource source,u64 ip,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(source.call_site) requires nonzero(source.relocation)
    requires nonzero(source.reference_at) requires nonzero(source.decode) requires nonzero(source.origin);

struct X64Header {
    EncodedBytes bytes;
    EncodedBytes code;
    EncodedBytes mnemonic;
    EncodedBytes encoding;
    EncodedBytes flow;
    u64 offset;
    u64 ip;
    u64 next_ip;
    u32 operands;
};

struct X64NamedSize { EncodedBytes name; u64 bytes; };
enum X64OperandKind:u32 { Register=0; Near=1; Far=2; Immediate=3; Memory=4; };
struct X64Operand {
    EncodedBytes name;
    X64NamedSize register;
    u64 bits;
    u32 selector;
    X64OperandKind kind;
};

struct X64Memory {
    X64NamedSize segment;
    X64NamedSize base;
    X64NamedSize index;
    X64NamedSize size;
    u64 displacement;
    u32 scale;
    u32 ip_relative;
};

struct X64MemoryUse { EncodedBytes access; EncodedBytes address_size; u32 vsib; };
struct X64RegisterUse { X64NamedSize register; EncodedBytes access; };

struct X64Constant { u64 offset; EncodedBytes bytes; };
struct X64Constants { X64Constant displacement; X64Constant immediate; X64Constant immediate2; };

struct X64Modifiers {
    X64NamedSize segment;
    X64NamedSize op_mask;
    EncodedBytes rounding;
    u32 prefixes;
    u32 vector;
};

struct X64Effects {
    u64 registers;
    u64 memory;
    u32 read_flags;
    u32 written_flags;
    u32 cleared_flags;
    u32 set_flags;
    u32 undefined_flags;
};

struct X64InstructionView {
    address context;
    cfn<X64Header,address> header;
    cfn<X64Operand,address,u32> operand;
    cfn<X64Memory,address,u32> operand_memory;
    cfn<EncodedBytes,address,u32> operand_access;
    cfn<X64Constants,address> constants;
    cfn<X64Modifiers,address> modifiers;
    cfn<X64Effects,address> effects;
    cfn<X64RegisterUse,address,u64> used_register;
    cfn<X64Memory,address,u64> used_memory;
    cfn<X64MemoryUse,address,u64> memory_use;
};

enum X64Step:u32 { End=0; Instruction=1; DecodeFailed=2; };
enum X64Encoding:u32 { Ready=0; DecodeFailed=1; NoMemory=2; };

// The current decoded instruction and its borrowed names live through this call.
// Names from one query are consumed before asking for another query.
extern "C" void write_x64_instruction(X64InstructionView view,u64 ordinal,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(view.header) requires nonzero(view.operand)
    requires nonzero(view.operand_memory) requires nonzero(view.operand_access) requires nonzero(view.constants)
    requires nonzero(view.modifiers) requires nonzero(view.effects) requires nonzero(view.used_register)
    requires nonzero(view.used_memory) requires nonzero(view.memory_use);

extern "C" X64Encoding write_x64_instructions(address context,cfn<X64Step,address,ArtifactSink,u64> next,
    u64 ip,u64 bytes,ArtifactSink sink) on cpu requires nonzero(next) requires nonzero(sink.append);

struct X64Report {
    EncodedBytes bytes;
    X64Encoding status;
};

// The path borrows its original Windows UTF-16 units, excluding NUL.
// The caller releases the successful report with release_artifact_bytes.
extern "C" X64Report encode_x64_report(address path,u64 units,u64 ip,u64 offset,u64 start_ip,
    EncodedBytes input,address context,cfn<u32,address,EncodedBytes,u64,ArtifactSink> decode) on cpu
    requires nonzero(decode);

enum ObservationTails:u32 { Ready=0; Function=1; Region=2; Coverage=3; };
extern "C" ObservationTails cpu_observation_tails(u64 length,u64 function_end,EncodedBytes tails) on cpu;
enum ObservationReference:u32 { Ready=0; Target=1; Field=2; Displacement=3; };
extern "C" ObservationReference cpu_observation_reference(EncodedBytes code,NativeTailReference reference) on cpu;

struct ObservationQuery {
    EncodedBytes digest;
    u64 programs;
    u64 templates;
    u64 start;
    u64 end;
    u32 execution_image;
    u32 selected;
};
enum ObservationImageKind:u32 { Cpu=0; Gpu=1; Failed=2; };
struct ObservationImage { EncodedBytes code; ObservationImageKind kind; };
enum ObservationQueryStatus:u32 { Ready=0; Reversed=1; Failed=2; };
struct ObservationOutput {
    address context;
    cfn<ObservationImage,address,u64,u32> image;
    ArtifactSink sink;
};
extern "C" ObservationQueryStatus write_observation_query(ObservationQuery input,ObservationOutput output) on cpu
    requires nonzero(output.image) requires nonzero(output.sink.append);

struct ImageRange {usize start;usize end;u32 selected;};
struct ImageRegionView {usize total;usize main;EncodedBytes tails;u32 retained;};
enum ImageOriginKind:u32 {Abi=0;Operations=1;};
extern "C" void write_native_source_report(ImageRegionView view,ImageRange range,ArtifactSink sink,address context,
    cfn<void,address,ArtifactSink,ImageRange,ImageOriginKind> origin) on cpu
    requires nonzero(sink.append) requires nonzero(origin);

enum ImageLeaf:u32 {Native=0;Stage=1;Module=2;CpuResource=3;GpuResource=4;};
enum ImageStageKind:u32 {Element=0;Sort=1;};
enum ImageContinuation:u32 {None=0;ReductionTail=1;ScanAdd=2;CompactScatter=3;SegmentedFinish=4;Scan=5;};
struct ImageStage {
    ImageStageKind kind;
    ImageContinuation continuation;
    u32 values;
    usize words;
    usize source;
    usize target;
    address first;
    address second;
    address third;
    EncodedBytes initialize;
    usize stride;
};
struct ImageEmit {address context;cfn<u32,address,ImageLeaf,address,ImageRange,ArtifactSink> leaf;};
extern "C" u32 write_native_stage_report(ImageStage stage,ImageRange range,ArtifactSink sink,ImageEmit output) on cpu
    requires nonzero(sink.append) requires nonzero(output.leaf);

enum ImageProgramPart:u32 {Stage=0;Function=1;Resource=2;};
struct ImageProgram {EncodedBytes name;usize stages;usize functions;usize resources;address module_code;};
struct ImagePart {address item;EncodedBytes name;ImageLeaf kind;};
extern "C" u32 write_native_program_report(ImageProgram image,ImageRange range,ArtifactSink sink,address context,
    cfn<ImagePart,address,ImageProgramPart,usize> read,ImageEmit output) on cpu
    requires nonzero(sink.append) requires nonzero(read) requires nonzero(output.leaf);

enum ModuleImageResult:u32 {Ready=0;Decode=1;RecordWidth=2;MultipleRelocations=3;TargetSection=4;TargetOffset=5;Reversed=6;NoMemory=7;};
struct ImageSection {EncodedBytes name;EncodedBytes bytes;address section;u32 flags;usize relocations;};
struct ImageRelocation {usize offset;usize section;u32 value;u32 kind;u32 imported;EncodedBytes library;EncodedBytes symbol;};
struct ImageSymbol {EncodedBytes name;usize section;u32 value;u32 present;};
struct ModuleImageHost {
    address context;
    cfn<ImageSection,address,usize> section;
    cfn<ImageRelocation,address,usize> relocation;
    cfn<ImageSymbol,address> symbol;
    cfn<u32,address,usize,usize,usize,ArtifactSink> decode;
};
extern "C" ModuleImageResult write_module_image_report(usize sections,ArtifactSink sink,ModuleImageHost host) on cpu
    requires nonzero(sink.append) requires nonzero(host.section) requires nonzero(host.relocation)
    requires nonzero(host.symbol) requires nonzero(host.decode);
