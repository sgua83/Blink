module bootstrap.coff;
import bootstrap.bindings;
import bootstrap.metadata;
// Windows x64 C ABI; all borrowed-view fields occupy eight bytes.
const u64 SYMBOL_BYTES=80u64;
const u64 COFF_RELOCATION_RECORD_BYTES=10u64;
struct CoffSection {
    address name;u64 name_length;u64 byte_length;u64 flags;
    u64 relocation_count;u64 uninitialized;u64 offset;u64 relocation_offset;
    address relocations;address associated;u64 associated_count;u64 owner;u64 symbol;
    address body;u64 body_kind;
};
struct CoffSymbol {
    address name;u64 name_length;u64 section;u64 value;
    u64 function;u64 external;u64 auxiliary;u64 owner;u64 generated;u64 source;
};
struct CoffInput {address sections;u64 section_count;address symbols;u64 symbol_count;};
struct CoffLayout {u64 length;u64 symbols;u64 strings;u64 symbol_count;u32 error;};
struct CoffBindingSource {
    address module_name;u64 module_name_length;address sections;address nodes;u64 names_root;u64 imports_root;
    cfn<BindingRelocation,address,u64> read_relocation;
};
struct BindingDefinition {BindingBytes name;u64 section;u64 value;u64 function;};
struct BindingStorage {address symbols;address nodes;};
struct CoffSource {
    BindingBytes name;address sections;u64 section_count;u64 bound_count;u64 definition_count;
    cfn<CoffSection,address> next_section;
    cfn<BindingDefinition,address> next_definition;
    cfn<BindingRelocation,address,u64> read_relocation;
};
struct CoffPlan {CoffInput input;CoffLayout layout;CoffBindingSource binding;};
struct CoffWork {
    address context;
    cfn<BindingStorage,address,u64,u64> reserve;
    address data_name;cfn<address,address,u64> name;
    cfn<void,address,CoffPlan> consume;
    address import_context;cfn<void,address,BindingKey> emit_import;
};
extern "C" u32 with_output(CoffSource source,CoffWork work) on cpu
    requires nonzero(source.next_definition) requires nonzero(work.reserve)
    requires nonzero(work.name) requires nonzero(work.consume);
extern "C" u64 relocation_symbol(read CoffBindingSource binding,u64 index,u64 relocation) on cpu;
extern "C" void write_generated_name(read CoffBindingSource binding,u64 kind,u64 source,address output) on cpu;
extern "C" u32 needs_body(u64 flags,u64 relocation_count) on cpu;
extern "C" void write(read CoffPlan plan,address output,MetadataStackHost stack) on cpu
    requires nonzero(stack.frame) requires nonzero(stack.call);
extern "C" void host_headers(address output, u64 sections, u64 symbols, u64 cache_end, u64 cache_length) on cpu;

struct NativeObjectBody { usize section; usize frame; u32 stack_bytes; u32 ready; };
struct NativeObjectAssembly { usize first_factory_frame; u32 stack_bytes; u32 ready; };
struct NativeObjectBodyHost {
    cfn<NativeObjectBody,address> entry;
    cfn<NativeObjectBody,address> body;
    cfn<void,address,usize,usize> factory;
};
extern "C" NativeObjectAssembly assemble_native_object(address context, usize functions, usize factories,
    u32 application, NativeObjectBodyHost host) on cpu
    requires nonzero(host.entry) requires nonzero(host.body) requires nonzero(host.factory);

enum NativeTargetKind:u32 { Print=0; External=1; Function=2; };
enum NativeTargetBinding:u32 { Missing=0; Local=1; Import=2; };
struct NativeObjectPlace { usize section; NativeTargetBinding binding; };
struct NativeObjectImage { usize section; usize fields; usize frame; usize calls; };
struct NativeObjectCall { usize offset; bool direct; };
struct NativeObjectField { usize offset; address target; BindingKey key; NativeTargetKind kind; };
struct NativeTargetStorage { address nodes; usize capacity; };
struct NativeObjectFixupHost {
    cfn<NativeObjectImage,address,usize> image;
    cfn<NativeObjectField,address,usize,usize> field;
    cfn<NativeObjectCall,address,usize,usize> call_site;
    cfn<void,address,usize,usize,bool> record_call;
    cfn<NativeTargetStorage,address,usize> reserve;
    cfn<usize,address,address,BindingKey> print;
    cfn<usize,address,address,BindingKey> external;
    cfn<NativeObjectPlace,address,address> function;
    cfn<void,address,usize,usize,usize> section;
    cfn<void,address,usize,usize,address> symbol;
};
extern "C" address bind_native_object_fixups(address context, usize images, NativeObjectFixupHost host) on cpu
    requires nonzero(host.image) requires nonzero(host.field) requires nonzero(host.reserve)
    requires nonzero(host.call_site) requires nonzero(host.record_call)
    requires nonzero(host.print) requires nonzero(host.external) requires nonzero(host.function)
    requires nonzero(host.section) requires nonzero(host.symbol);
