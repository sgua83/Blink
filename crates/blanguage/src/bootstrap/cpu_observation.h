module bootstrap.cpu_observation;
import bootstrap.artifact_encoding;

enum RangeStatus:u32 {
    Ready=0; Unrecognized=1; NoImages=2; CountMismatch=3; TypedError=4;
    Truncated=5; Extra=6; BadTailKind=7; MissingTail=8; Identity=9;
    Function=10; Region=11; Coverage=12;
};
enum RangeKind:u32 { End=0; Code=1; Missing=2; };
struct RangeCode { EncodedBytes encoded; EncodedBytes tails; u64 length; u64 function_end; RangeKind kind; };
struct SavedRange { address identity; EncodedBytes tails; };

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
    cfn<void,address,address> start_row;
    cfn<void,address,u64,NativeTailKind> append_tail;
    cfn<bool,address,EncodedBytes,address> read_source;
    cfn<RangeCode,address,u64> code;
    cfn<SavedRange,address,u64> saved;
    cfn<bool,address,u64,u64> validate_source;
    cfn<void,address,u64> apply;
};
extern "C" RangeStatus restore_cpu_ranges(EncodedBytes bytes,u64 images,RangeReader reader) on cpu
    requires nonzero(reader.start_row) requires nonzero(reader.append_tail) requires nonzero(reader.read_source)
    requires nonzero(reader.code) requires nonzero(reader.saved)
    requires nonzero(reader.validate_source) requires nonzero(reader.apply);
