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

enum ObservationStatus:u32 { Ready=0; Unrecognized=1; NoImages=2; CountMismatch=3; Failed=4; };
enum ObservationWrite:u32 { End=0; Row=1; Failed=2; };
struct ObservationCapture {
    ArtifactSink sink;
    cfn<ObservationWrite,address> next;
    cfn<void,address,u64,address,u64> patch;
};
extern "C" ObservationStatus capture_cpu_observation(ObservationCapture writer) on cpu
    requires nonzero(writer.sink.append) requires nonzero(writer.next) requires nonzero(writer.patch);

struct ObservationCount { u64 count; u32 valid; };
struct ObservationRestore {
    address context;
    cfn<ObservationCount,address,EncodedBytes> decode;
    cfn<u32,address,u64> verify;
    cfn<void,address,u64> apply;
};
extern "C" ObservationStatus restore_cpu_observation(EncodedBytes bytes,u64 images,ObservationRestore reader) on cpu
    requires nonzero(reader.decode) requires nonzero(reader.verify) requires nonzero(reader.apply);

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
