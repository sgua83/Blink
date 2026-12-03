module bootstrap.operation_observation_read;
import bootstrap.operation_observation;
import bootstrap.artifact_encoding;
import bootstrap.source_observation_read;

enum OperationReadStatus:u32 { Ready=0; Truncated=1; Overflow=2; Boolean=3; Utf8=4; Source=5; Anchor=6; Eliminated=7; Scalar=8; Unary=9; Reuse=10; Role=11; Division=12; Partition=13; Uniform=14; Basis=15; };
struct OperationRead {
    u64 end;
    u64 largest_end;
    EncodedBytes bad_text;
    OperationReadStatus status;
    u32 reversed;
    SourceFactStatus source_status;
};
extern "C" OperationRead read_operation_origin(EncodedBytes input,u64 start,ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append);
extern "C" OperationRead read_operation_ranges(EncodedBytes input,u64 start,OperationSelection selection,ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append);
