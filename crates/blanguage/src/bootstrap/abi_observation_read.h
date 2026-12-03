module bootstrap.abi_observation_read;
import bootstrap.abi_observation;
import bootstrap.artifact_encoding;
import bootstrap.source_observation_read;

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
};
struct AbiOriginReader {
    address context;
    cfn<u32,address,EncodedBytes,address,u32,ArtifactSink> origin;
};

extern "C" AbiRead read_function_abi(EncodedBytes input,u64 start,AbiSelection selection,
    AbiOriginReader host,ArtifactSink sink,u32 output) on cpu
    requires nonzero(host.origin) requires nonzero(sink.append);
