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

extern "C" void dependency_digest(address entries, u64 declaration_count,
    cfn<NameBytes,address,u64> import_name, u32 imported, ReferenceHost host, address output) on cpu
    requires nonzero(import_name)
    requires nonzero(host.symbol) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible);

extern "C" bool matches_dependency_reuse(DigestField declarations, u64 count, u32 imported, ReferenceHost host, address expected) on cpu
    requires nonzero(host.symbol) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible);

struct SourceContent { address source; DigestField text; };
struct ModuleSources { SourceContent interface; SourceContent implementation; };

struct SourceDefinition {
    address source; DigestField name; u64 start; u64 signature_end; u32 constant; u32 external;
};

struct SourceRequirement { DigestField name; u32 public; u32 root; u32 execution; };
enum SourceScope : u32 { Full = 0; Preamble = 1; Signatures = 2; };

struct SourceHost {
    cfn<ModuleSources,address> ensures memory(read) module_sources;
    cfn<i32,address,address> path_order;
    cfn<DigestField,address,u64,u64> ensures memory(read) text_range;
};

struct CapturedSourceRow {
    address source;
    DigestField module_name;
    SourceScope scope;
    u32 reserved;
    array<u8,32> fingerprint;
};

struct CapturedRequirementRow {
    DigestField name;
    u32 execution;
};

struct CapturedSources {
    address sources;
    u64 source_count;
    address requirements;
    u64 requirement_count;
};

extern "C" CapturedSources capture_sources(
    read Catalog modules, DigestField root,
    address definitions, u64 definition_count,
    address requirements, u64 requirement_count,
    SourceHost host, u32 exports
) on cpu
    requires nonzero(host.module_sources)
    requires nonzero(host.path_order) requires nonzero(host.text_range);

extern "C" void release_captured_sources(CapturedSources captured) on cpu;

extern "C" void insert_input_declaration(address owner, u32 bytes, address row,
    cfn<i32,address,address> compare, cfn<void,address,address> store) on cpu
    requires nonzero(compare) requires nonzero(store);
extern "C" void merge_input_declarations(address owner, address source, u32 bytes, u32 consume,
    cfn<i32,address,address> compare, cfn<void,address,address> store) on cpu
    requires nonzero(compare) requires nonzero(store);
extern "C" address next_input_declaration(address owner, address cursor, u32 bytes) on cpu;
extern "C" void release_input_declarations(address owner, u32 bytes, cfn<void,address> release) on cpu
    requires nonzero(release);

// The original declaration and constant name are borrowed through the ordered output.
struct UsedDeclaration { address declaration; DigestField constant; };
extern "C" void insert_used_declaration(address owner, UsedDeclaration row, cfn<i32,address,address> compare) on cpu
    requires nonzero(compare);
extern "C" void complete_declarations(address owner, address world, cfn<void,address,address,DigestField> inputs) on cpu
    requires nonzero(inputs);
extern "C" address next_used_declaration(address owner, address cursor) on cpu;
