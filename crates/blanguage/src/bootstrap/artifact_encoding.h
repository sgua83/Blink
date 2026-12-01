module bootstrap.artifact_encoding;

struct EncodedBytes { address data; u64 length; };
enum EncodeStatus:u32 { Ready=0; FormatError=1; NoMemory=2; };
struct Encoding {
    EncodedBytes bytes;
    u64 word_offset;
    EncodeStatus status;
};

// Ready transfers JSON; FormatError transfers the decoder's reason.
extern "C" Encoding encode_spirv(address words,u64 count) on cpu;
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
