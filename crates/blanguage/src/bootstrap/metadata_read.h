module bootstrap.metadata_read;
import blink.windows.coff;
// One borrowed input and the original sequential read position.
struct MetaCursor {ReadBytes input;u64 position;};
struct MetaWord {u64 value;u32 error;};
struct MetaField {ReadBytes value;u32 error;};
struct MetaHeader {
    ReadBytes name;u64 kind;ReadBytes interface;ReadBytes prefix;ReadBytes header;ReadBytes binding;
    u64 requirements;u64 stack;u32 error;
};
struct MetaBinding {ReadBytes name;ReadBytes value;u32 error;};
// Borrowed format ranges; cursor continues at the first binding.
struct MetaPrefix {
    MetaHeader header;ReadBytes requirements;ReadBytes libraries;ReadBytes exports;
    ReadBytes resource;u64 binding_count;
};
enum MetaNameGroup:u32 { Requirement=1; Library=2; Export=4; RequirementText=8; };
struct MetaNameSink { address context; cfn<void,address,MetaNameGroup,ReadBytes,u64> emit; u32 groups; };
extern "C" MetaPrefix prefix(inout MetaCursor cursor,u64 format,MetaNameSink sink) on cpu requires nonzero(sink.emit);
extern "C" u32 project_names(MetaPrefix prefix,MetaNameSink sink) on cpu requires nonzero(sink.emit);
struct MetaFrame {ReadBytes name;u64 has_coff;u64 section;u64 start;u64 local;u64 calls;u32 error;};
struct MetaCall {u64 kind;u64 offset;ReadBytes reason;u32 error;};
struct MetaResourceHead {u64 present;ReadBytes prefix;u32 error;};
struct MetaResourceBody {u64 types;u64 programs;ReadBytes abi;u64 code_count;u32 error;};
extern "C" MetaResourceHead resource_head(inout MetaCursor cursor) on cpu;
extern "C" MetaResourceBody resource_body(inout MetaCursor cursor) on cpu;
extern "C" MetaField resource_text(inout MetaCursor cursor) on cpu;
extern "C" MetaWord word(inout MetaCursor cursor) on cpu;
extern "C" MetaHeader header(inout MetaCursor cursor,u64 format) on cpu;
extern "C" MetaBinding binding(inout MetaCursor cursor) on cpu;
extern "C" MetaFrame frame(inout MetaCursor cursor) on cpu;
extern "C" MetaCall call(inout MetaCursor cursor) on cpu;

// Recovery consumes the original cursor and writes through the owning value operations.
struct MetaRecovery { u32 error; u32 complete; };
struct MetaRows {address values;u64 count;u64 capacity;};
struct MetaStack {MetaRows frames;MetaRows calls;};
struct MetaReceiver {
    address context;
    cfn<u32,address,MetaHeader> kind;
    cfn<u32,address,ReadBytes> valid_text;
    cfn<u32,address,MetaBinding,u32> binding;
    cfn<void,address,ReadBytes,MetaResourceBody> resource;
    cfn<void,address,ReadBytes> code;
};
extern "C" u32 restore_kind(MetaHeader header, MetaReceiver sink) on cpu
    requires nonzero(sink.kind) requires nonzero(sink.valid_text);

extern "C" MetaRecovery restore_bindings(inout MetaCursor cursor, u64 count, u32 same_producer,
    address context, cfn<u32,address,MetaBinding,u32> consume) on cpu requires nonzero(consume);
extern "C" MetaRecovery restore_metadata(inout MetaCursor cursor, MetaPrefix fields, u32 archive,
    u32 same_producer, MetaReceiver sink, inout MetaStack stack) on cpu
    requires nonzero(sink.kind) requires nonzero(sink.valid_text) requires nonzero(sink.binding)
    requires nonzero(sink.resource) requires nonzero(sink.code);

struct BuildImage {ReadBytes identity;ReadBytes image;ReadBytes contracts;u32 status;};
extern "C" BuildImage read_build_image(ReadBytes input) on cpu;
struct ArtifactInput { ReadBuild record; u32 envelope_status; };
extern "C" ArtifactInput read_artifact_input(ReadBytes input) on cpu;

struct ManifestIdentity {
    ReadBytes path;
    ReadBytes root;
    ReadBytes working_directory;
    ReadBytes module_name;
    ReadBytes compiler;
    u32 max_parameter_bytes;
};
struct ManifestVariant { ReadBytes first; ReadBytes second; u32 tag; };
struct ManifestReadSource { ReadBytes module_name; ReadBytes path; ReadBytes scope; address fingerprint; };
struct ManifestReadRequirement { ReadBytes name; ReadBytes kind; };
struct ManifestChoice { ReadBytes first; ReadBytes second; address instances; u64 instance_count; u32 tag; };
struct ManifestExpected {
    ManifestIdentity identity; ManifestChoice selection;
    address context; u64 source_count; u64 requirement_count;
};
struct ManifestReferences { ReadBytes bytes; u64 count; };
struct CachedManifestKey {
    ReadBytes encoding;
    ReadBytes name;
    ReadBytes module_name;
    ReadBytes imports;
    u64 import_count;
    u32 tag;
};
struct ManifestReadResult {
    ManifestIdentity identity;
    address imports_digest;
    address native_digest;
    ManifestReferences declarations;
    u32 same_source;
    u32 status;
};

// Consume one row from a declaration range returned by a successful manifest read.
extern "C" CachedManifestKey next_cached_manifest_key(inout MetaCursor cursor) on cpu;

struct ManifestWriter { address output; cfn<void,address,ReadBytes> append; };

// The receiver builds the original records synchronously. All fields borrow input.
struct ManifestReceiver {
    address context;
    cfn<u32,address,ReadBytes,u32> valid_text;
    cfn<void,address,ReadBytes> name;
    cfn<void,address,ManifestVariant> selection;
    cfn<void,address,ManifestReadSource> source;
    cfn<void,address,ManifestReadRequirement> requirement;
    cfn<void,address,ManifestVariant> declaration;
    cfn<ReadBytes,address,u64> current_name;
    cfn<ManifestReadSource,address,u64> current_source;
    cfn<ManifestReadRequirement,address,u64> current_requirement;
    ManifestWriter json;
    ReadBytes artifact_digest;
};
// With an expected identity, an incompatible source is absent from the reuse path.
extern "C" ManifestReadResult read_manifest(ReadBytes input, ManifestReceiver receiver, address expected) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.name)
    requires nonzero(receiver.selection) requires nonzero(receiver.source)
    requires nonzero(receiver.requirement) requires nonzero(receiver.declaration)
    requires nonzero(receiver.current_name) requires nonzero(receiver.current_source)
    requires nonzero(receiver.current_requirement) requires nonzero(receiver.json.append);
