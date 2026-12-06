module bootstrap.metadata;
import bootstrap.names;
// Windows x64 C ABI: borrowed fields and array strides.
const u64 BYTES_BYTES=16u64;
const u64 REQUIREMENT_BYTES=24u64;
const u64 BINDING_BYTES=32u64;
struct MetadataBytes {address bytes;u64 length;};
struct MetadataRequirement {MetadataBytes name;u64 kind;};
struct MetadataBinding {MetadataBytes name;MetadataBytes value;};
struct MetadataCall {u64 kind;u64 offset;MetadataBytes reason;};
struct MetadataFrame {
    MetadataBytes name;u64 has_coff;u64 section;u64 start;u64 local;
    u64 call_count;
};
struct MetadataResource {
    u64 present;
    MetadataBytes prefix;
    u64 types;
    u64 programs;
    MetadataBytes abi;
    u64 code_count;
};
struct MetadataObject {
    u64 format_version;MetadataBytes name;u64 kind;
    MetadataBytes interface;u64 stack_bytes;
    MetadataBytes prefix;MetadataBytes header;MetadataBytes binding;
    MetadataResource resource;
    u64 requirement_count;u64 library_count;u64 export_count;
    u64 definition_count;u64 import_count;u64 frame_count;
};
struct MetadataInput {
    MetadataObject object;
    address source;address requirements;address bindings;address binding_order;u64 binding_count;
};
enum MetadataStringGroup:u32 {Library=0;Export=1;Code=2;};
struct MetadataObjectHost {
    cfn<MetadataFrame,address,u64> ensures memory(read) frame;
    cfn<MetadataCall,address,u64,u64> ensures memory(read) call;
    cfn<MetadataBytes,address,MetadataStringGroup,u64> ensures memory(read) name;
};
struct MetadataRowsHost {
    cfn<MetadataRequirement,address> requirement;
    cfn<MetadataBinding,address,u64> binding;
    cfn<void,address,address,u64> consume;
};
struct MetadataPreparation {u32 error;MetadataBytes conflict;};
// The source names and contracts are borrowed until the consumer returns.
extern "C" MetadataPreparation with_object(MetadataObject object,address source,address context,
    MetadataObjectHost host,MetadataRowsHost rows) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name)
    requires nonzero(rows.requirement) requires nonzero(rows.binding) requires nonzero(rows.consume);
extern "C" void encode(read MetadataInput input,address output,MetadataObjectHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name);

// A null output measures the result. Zero means the original bytes are sufficient.
extern "C" u64 rust_link_binding(MetadataBytes binding,MetadataBytes prefix,
    MetadataBytes library,address output) on cpu;

// BLBI version 1, encoded as a little-endian word.
const u64 BUILD_MANIFEST_MAGIC = 0x0000000d4f424c42u64;
const u64 PREVIOUS_MANIFEST_MAGIC = 0x0000000c4f424c42u64;
const u64 BUILD_IMAGE_MAGIC = 0x0000000149424c42u64;
const u64 CPU_ENTRY_OBJECT_MAGIC = 0x0000000249424c42u64;

struct ManifestSelection {
    MetadataBytes first; MetadataBytes second;
    address instances; u64 instance_count; u32 tag;
};
struct ManifestSource {
    MetadataBytes module_name; MetadataBytes path; MetadataBytes scope; address fingerprint;
};
struct ManifestRequirement { MetadataBytes name; MetadataBytes kind; };
struct ManifestDeclaration {
    MetadataBytes name; MetadataBytes module_name;
    address imports; u64 import_count; u32 tag;
};
struct BuildManifest {
    MetadataBytes path; MetadataBytes root; MetadataBytes working_directory;
    MetadataBytes module_name; MetadataBytes compiler;
    u32 max_parameter_bytes; ManifestSelection selection;
    address context; u64 source_count; u64 requirement_count;
    address imports_digest; address native_digest;
    address declarations; u64 declaration_count;
};
struct ManifestHost {
    cfn<MetadataBytes,address,u64> ensures memory(read) name;
    cfn<ManifestSource,address,u64> ensures memory(read) source;
    cfn<ManifestRequirement,address,u64> ensures memory(read) requirement;
    cfn<ManifestDeclaration,address> declaration;
};

struct BuildManifestWriter {
    address output;
    cfn<void,address,MetadataBytes> append;
};

// The destination consumes each field synchronously from the original values.
extern "C" void encode_build_manifest(BuildManifest input, ManifestHost host, BuildManifestWriter writer) on cpu
    requires nonzero(host.name) requires nonzero(host.source)
    requires nonzero(host.requirement) requires nonzero(host.declaration) requires nonzero(writer.append);
