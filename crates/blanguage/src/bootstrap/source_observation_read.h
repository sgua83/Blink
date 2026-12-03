module bootstrap.source_observation_read;
import bootstrap.artifact_encoding;
import bootstrap.source_observation;

enum SourceFactStatus:u32 {
    Ready=0; Truncated=1; Overflow=2; Boolean=3; Utf8=4;
    Path=5; Syntax=6; Transition=7; Representation=8;
};
struct SourceFactRead { u64 end; EncodedBytes bad_text; SourceFactStatus status; };
extern "C" SourceFactRead read_source_fact(SourceFactKind kind,EncodedBytes input,u64 start,ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append);
extern "C" bool valid_source_utf8(EncodedBytes bytes) on cpu;
