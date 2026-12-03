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
struct CoffSource {
    BindingBytes name;address sections;u64 section_count;u64 bound_count;u64 definition_count;
    cfn<CoffSection,address> next_section;
    cfn<BindingDefinition,address> next_definition;
    cfn<BindingRelocation,address,u64> read_relocation;
};
struct CoffPlan {CoffInput input;CoffLayout layout;CoffBindingSource binding;};
struct CoffWork {
    address context;
    cfn<void,address,CoffPlan> consume;
    address imports;
};
extern "C" u32 with_output(CoffSource source,CoffWork work) on cpu
    requires nonzero(source.next_definition) requires nonzero(work.consume);
extern "C" u64 relocation_symbol(read CoffBindingSource binding,u64 index,u64 relocation) on cpu;
extern "C" void write_generated_name(read CoffBindingSource binding,u64 kind,u64 source,address output) on cpu;
extern "C" u32 needs_body(u64 flags,u64 relocation_count) on cpu;
void write_layout(read CoffPlan plan,address output) on cpu;
extern "C" void write_native_sections(read CoffPlan plan,address output) on cpu;
struct EntryArchive {address bytes;u64 length;u32 error;};
extern "C" EntryArchive write_entry_archive(CoffPlan plan) on cpu;
extern "C" void write(read CoffPlan plan,address output,MetadataObjectHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name);
extern "C" void host_headers(address output, u64 sections, u64 symbols, u64 cache_end, u64 cache_length) on cpu;
