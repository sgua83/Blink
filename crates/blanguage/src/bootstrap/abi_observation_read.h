module bootstrap.abi_observation_read;
import bootstrap.abi_observation;
import bootstrap.artifact_encoding;
import bootstrap.source_observation_read;
import bootstrap.operation_observation_read;

enum AbiReadStatus:u32 {
    Ready=0; Truncated=1; Overflow=2; Boolean=3; Utf8=4; Kind=5;
    Parameter=6; Part=7; Collective=8; TileOperation=9; Scalar=10; Source=11; Origin=12;
};
struct AbiRead {
    u64 end;
    u64 largest_end;
    EncodedBytes bad_text;
    AbiReadStatus status;
    u32 reversed;
    SourceFactStatus source_status;
    OperationReadStatus origin_status;
};
extern "C" AbiRead read_function_abi(EncodedBytes input,u64 start,AbiSelection selection,
    ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append);

struct SavedSourceView { EncodedBytes abi; EncodedBytes operations; };
extern "C" void write_saved_source(EncodedBytes bytes,u64 start,u64 end,u32 enabled,u32 kind,ArtifactSink sink) on cpu
    requires nonzero(sink.append);
