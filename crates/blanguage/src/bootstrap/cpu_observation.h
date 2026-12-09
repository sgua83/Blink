module bootstrap.cpu_observation;
import bootstrap.artifact_encoding;
import bootstrap.abi_observation_read;

enum RangeStatus:u32 {
    Ready=0; Unrecognized=1; NoImages=2; CountMismatch=3; SourceError=4;
    Truncated=5; Extra=6; BadTailKind=7; MissingTail=8; Identity=9;
    Function=10; Region=11; Coverage=12; Memory=13;
};
enum RangeKind:u32 { End=0; Code=1; Missing=2; };
struct RangeCode {
    EncodedBytes encoded;
    EncodedBytes raw;
    EncodedBytes tails;
    u64 length;
    u64 function_end;
    RangeKind kind;
};
struct RestoredRange {
    EncodedBytes tails;
    SavedTailReferences references;
    SavedSourceView sources;
};
struct RestoreResult {
    SavedSourceError source;
    RangeStatus status;
};

struct RangeWriter {
    ArtifactSink sink;
    cfn<RangeCode,address> next;
    cfn<void,address> write_source;
    cfn<void,address,u64,address,u64> patch;
};
extern "C" RangeStatus capture_cpu_ranges(RangeWriter writer) on cpu
    requires nonzero(writer.sink.append) requires nonzero(writer.next)
    requires nonzero(writer.write_source) requires nonzero(writer.patch);

struct RangeReader {
    address context;
    cfn<RangeCode,address,u64> code;
    cfn<void,address,u64,RestoredRange> apply;
};
extern "C" RestoreResult restore_cpu_ranges(EncodedBytes bytes,u64 images,RangeReader reader) on cpu
    requires nonzero(reader.code) requires nonzero(reader.apply);
