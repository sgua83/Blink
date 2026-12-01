module bootstrap.build_digest;
import bootstrap.declarations;
import bootstrap.names;

// The caller borrows the input and owns the 32 output bytes.
extern "C" void sha256(address input,u64 length,address output) on cpu;

struct DigestField { address bytes; u64 length; };

// Write the 69 ASCII bytes of the cache filename into the caller's buffer.
extern "C" void entry_image_name(DigestField source, DigestField root, DigestField entry,
    DigestField target, address output) on cpu;

// One caller-owned state per input stream. Update borrows the bytes only for the call.
struct DigestState {
    array<u32,8> words;
    array<u64,16> tail;
    u64 pending;
    u64 length;
};
extern "C" void digest_field(inout DigestState state, DigestField field) on cpu;
extern "C" DigestState sha256_start() on cpu;
extern "C" void sha256_update(inout DigestState state,address input,u64 length) on cpu;
extern "C" void sha256_finish(inout DigestState state,address output) on cpu;

struct CompiledSymbol {
    DigestField name;
    DigestField provider;
    DigestField contract;
    DigestField declaration;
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
    address symbol_stream;
    address declaration_stream;
    address context;
    cfn<DigestField,address> next_symbol;
    cfn<ReferenceKey,address> next_declaration;
    cfn<NameBytes,address,u64> name;
    cfn<CompiledSymbol,address,DigestField> ensures memory(read) symbol;
    cfn<u32,address,DigestField,DigestField> ensures memory(read) requirement;
    cfn<FunctionReference,address,DigestField> ensures memory(read) function;
    cfn<DigestField,address,DigestField> ensures memory(read) record;
    cfn<DigestField,address,DigestField> ensures memory(read) type_set;
    cfn<DigestField,address,DigestField,DigestField> ensures memory(read) contract;
    ReferenceNamespace value_names;
    ReferenceNamespace record_names;
    ReferenceNamespace type_set_names;
};

extern "C" void dependency_digest(u64 declaration_count, u32 imported, ReferenceHost host, address output) on cpu
    requires nonzero(host.next_symbol) requires nonzero(host.next_declaration) requires nonzero(host.name)
    requires nonzero(host.symbol) requires nonzero(host.requirement) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible);

extern "C" bool matches_dependency_reuse(u64 declarations, u32 imported, ReferenceHost host, address expected) on cpu
    requires nonzero(host.next_symbol) requires nonzero(host.next_declaration) requires nonzero(host.name)
    requires nonzero(host.symbol) requires nonzero(host.requirement) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible);

struct ObjectReuse {
    address imports;
    address runtime;
    address context;
    cfn<u32,address,address> load_runtime;
};
extern "C" u32 matches_object_reuse(u64 declarations, u32 imported, ReferenceHost host, ObjectReuse reuse) on cpu
    requires nonzero(host.next_symbol) requires nonzero(host.next_declaration) requires nonzero(host.name)
    requires nonzero(host.symbol) requires nonzero(host.requirement) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) requires nonzero(reuse.load_runtime);

struct SourceContent { address source; DigestField text; };
struct ModuleSources { SourceContent interface; SourceContent implementation; };
struct SourceFile { address source; DigestField name; };

struct SourceDefinition {
    address source; DigestField name; u64 start; u64 signature_end; u32 constant; u32 external;
};

struct SourceRequirement { DigestField name; u32 public; u32 root; u32 execution; };
enum SourceScope : u32 { Full = 0; Preamble = 1; Signatures = 2; };

struct SourceHost {
    address output;
    address declarations;
    address requirements;
    cfn<ModuleSources,address> ensures memory(read) module_sources;
    cfn<SourceDefinition,address> next_definition;
    cfn<SourceRequirement,address> next_requirement;
    cfn<i32,address,address> path_order;
    cfn<DigestField,address,u64,u64> ensures memory(read) text_range;
    cfn<void,address,SourceFile,SourceScope,address> emit_source;
    cfn<void,address,DigestField,u32> emit_requirement;
};

extern "C" void capture_sources(read Catalog modules, DigestField root, SourceHost host, u32 exports) on cpu
    requires nonzero(host.module_sources)
    requires nonzero(host.next_definition) requires nonzero(host.next_requirement)
    requires nonzero(host.path_order) requires nonzero(host.text_range)
    requires nonzero(host.emit_source)
    requires nonzero(host.emit_requirement);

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
