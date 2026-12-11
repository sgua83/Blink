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

enum SavedSourceStatus:u32 {
    Ready=0; Truncated=1; Overflow=2; Boolean=3; Abi=4; Operations=5;
    TailKind=6; LayoutKind=7; Scalar=8; Memory=9;
    AbiBounds=10; OperationBounds=11;
    ReferenceTarget=12; ReferenceField=13; ReferenceDisplacement=14;
};
struct SavedSourceError {
    EncodedBytes bad_text;
    SavedSourceStatus status;
    AbiReadStatus abi_status;
    SourceFactStatus source_status;
    OperationReadStatus origin_status;
};
struct SavedSourceDecode {
    u64 end;
    SavedSourceView sources;
    u64 abi_largest_end;
    u64 op_largest_end;
    u32 abi_reversed;
    u32 op_reversed;
    SavedSourceError error;
};
struct SavedTailReferences {
    EncodedBytes items;
    u32 present;
};
struct SavedReferencesDecode {
    u64 end;
    SavedTailReferences references;
    SavedSourceStatus status;
};
struct SavedTailsDecode {
    u64 end;
    EncodedBytes tails;
    SavedSourceStatus status;
};
extern "C" SavedSourceDecode read_saved_sources(EncodedBytes input,u64 start) on cpu;
extern "C" SavedTailsDecode read_saved_tails(EncodedBytes input,u64 start) on cpu;
extern "C" SavedReferencesDecode read_saved_references(EncodedBytes input,u64 start) on cpu;
extern "C" void free_saved_references(SavedTailReferences references) on cpu;
extern "C" SavedSourceStatus verify_saved_function_facts(EncodedBytes code,u64 main_end,
    SavedTailReferences references,u64 abi_largest_end,u32 abi_reversed,
    u64 op_largest_end,u32 op_reversed) on cpu;
extern "C" u32 write_saved_source_error(SavedSourceError error,EncodedBytes memory_message,ArtifactSink sink) on cpu
    requires nonzero(sink.append);
