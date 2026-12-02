module bootstrap.source_observation;
import bootstrap.artifact_encoding;

enum SourceFactKind:u32 { Range=0; Definition=1; Declaration=2; Site=3; };
struct SourceFactDefinition {
    EncodedBytes module_name;
    EncodedBytes name;
    EncodedBytes path;
    EncodedBytes path_units;
    EncodedBytes source;
    u64 start;
    u64 end;
    u32 has_path;
    u32 path_kind;
};
struct SourceFactNode {
    SourceFactDefinition definition;
    EncodedBytes instance;
    EncodedBytes target;
    u64 start;
    u64 end;
    u32 has_source;
    u32 has_instance;
    u32 tag;
};
struct SourceFactCapture {
    address context;
    cfn<SourceFactNode,address,u32,u64> node;
    u64 inlines;
    u64 domains;
};
extern "C" void capture_source_fact(SourceFactKind kind,SourceFactCapture input,ArtifactSink sink) on cpu
    requires nonzero(input.node) requires nonzero(sink.append);
