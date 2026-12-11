module bootstrap.build_dependencies;
import bootstrap.build_digest;
import bootstrap.declarations;
import bootstrap.names;

struct CompiledSymbol {
    DigestField contract;
    DigestField declaration;
    u32 requirement;
};

struct ReferenceKey {
    DigestField name;
    DigestField module_name;
    address imports;
    u64 import_count;
    u32 tag;
};

struct FunctionReference {
    DigestField declaration;
    u32 constant;
    u32 external;
    u32 implementation;
    u32 execution;
};

struct ReferenceNamespace { address catalog; cfn<u32,address> visible; };

struct ReferenceHost {
    address symbols;
    u64 symbol_count;
    address context;
    cfn<CompiledSymbol,address,DigestField> ensures memory(read) symbol;
    cfn<FunctionReference,address,DigestField> ensures memory(read) function;
    cfn<DigestField,address,DigestField> ensures memory(read) record;
    cfn<DigestField,address,DigestField> ensures memory(read) type_set;
    cfn<DigestField,address,DigestField,DigestField> ensures memory(read) contract;
    ReferenceNamespace value_names;
    ReferenceNamespace record_names;
    ReferenceNamespace type_set_names;
};

extern "C" void dependency_digest_set(address declarations, u32 imported, ReferenceHost host, address output) on cpu
    requires nonzero(host.symbol) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible);

extern "C" bool matches_dependency_reuse(DigestField declarations, u64 count, u32 imported, ReferenceHost host, address expected) on cpu
    requires nonzero(host.symbol) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible);

struct SourceContent { DigestField text; DigestField path; };
struct SourceModule { DigestField name; SourceContent interface; SourceContent implementation; };

struct SourceDefinition {
    DigestField path; DigestField name; u64 start; u64 signature_end; u32 constant; u32 external;
};

struct SourceRequirement { DigestField name; u32 public; u32 root; u32 execution; };
enum SourceScope : u32 { Full = 0; Preamble = 1; Signatures = 2; };

struct SourceManifestRequest {
    DigestField path;
    DigestField root;
    DigestField working_directory;
    DigestField module_name;
    DigestField compiler;
    u32 max_parameter_bytes;
    u32 selection_tag;
    DigestField selection_first;
    DigestField selection_second;
    address selection_instances;
    u64 selection_instance_count;
};

struct ManifestHostBytes {
    address data;
    u64 length;
    u32 error_kind;
    u32 error_code;
};

extern "C" address capture_source_manifest(
    SourceManifestRequest request,
    address modules, u64 module_count,
    address definitions, u64 definition_count,
    address requirements, u64 requirement_count,
    u32 exports
) on cpu;

extern "C" void release_source_manifest(address manifest) on cpu;
struct ReuseMatch {
    address imports_digest;
    address native_digest;
    DigestField declarations;
    u64 declaration_count;
    DigestField invalid_text;
    u32 status;
};

struct EntryContract {
    DigestField name;
    DigestField bytes;
};

extern "C" ReuseMatch match_source_manifest(DigestField input, address manifest) on cpu;
extern "C" ManifestHostBytes encode_source_manifest(
    address manifest, address imports_digest, address native_digest, address declarations
) on cpu;
extern "C" ManifestHostBytes encode_entry_contracts(address entries, u64 count) on cpu;

extern "C" void decl_set_insert(
    inout address set, u32 tag, DigestField name, DigestField module_name, address imports, u64 import_count
) on cpu;
extern "C" void decl_set_merge(inout address dst, inout address src, u32 consume) on cpu;
extern "C" void decl_set_release(address set) on cpu;
extern "C" address decl_set_complete(
    address direct, address world, cfn<address,address,DigestField> constant_inputs
) on cpu requires nonzero(constant_inputs);
