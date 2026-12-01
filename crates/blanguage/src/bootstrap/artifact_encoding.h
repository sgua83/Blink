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
