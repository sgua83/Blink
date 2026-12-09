module bootstrap.coff_write;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.coff;
import bootstrap.host_file;

extern "C" void write_generated_name(read CoffBindingSource binding,u64 kind,u64 source,address output) on cpu;
void write_layout(read CoffPlan plan,address output) on cpu;
extern "C" void write_native_sections(read CoffPlan plan,address output) on cpu;
struct EntryObject {address bytes;u64 length;u32 error;};
extern "C" EntryObject write_entry_object(CoffPlan plan) on cpu;
struct CoffEncoded {HostBytes bytes;u32 error;};
extern "C" CoffEncoded encode_coff_bytes(BindingBytes name,address sections,u64 section_count,u64 bound_count,
    address definitions,u64 definition_count,cfn<BindingRelocation,address,u64> read_relocation,address imports) on cpu;
extern "C" u32 with_flat_coff_plan(BindingBytes name,address sections,u64 section_count,u64 bound_count,
    address definitions,u64 definition_count,cfn<BindingRelocation,address,u64> read_relocation,
    address context,cfn<void,address,address> consume) on cpu requires nonzero(consume);
extern "C" void host_headers(address output, u64 sections, u64 symbols, u64 cache_end, u64 cache_length) on cpu;
