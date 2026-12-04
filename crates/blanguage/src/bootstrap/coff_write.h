module bootstrap.coff_write;
import bootstrap.coff_format;
import bootstrap.metadata;

extern "C" void write_generated_name(read CoffBindingSource binding,u64 kind,u64 source,address output) on cpu;
void write_layout(read CoffPlan plan,address output) on cpu;
extern "C" void write_native_sections(read CoffPlan plan,address output) on cpu;
struct EntryArchive {address bytes;u64 length;u32 error;};
extern "C" EntryArchive write_entry_archive(CoffPlan plan) on cpu;
extern "C" void write(read CoffPlan plan,address output,MetadataObjectHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name);
extern "C" void host_headers(address output, u64 sections, u64 symbols, u64 cache_end, u64 cache_length) on cpu;
