module bootstrap.resource_factory;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_write;
import codec.ir_dataflow;
import bootstrap.object_emit;
import bootstrap.x64_instruction;

struct FactoryRelocation { usize offset; usize section; u16 kind; };
struct ModuleFactoryPlan {
    usize image;
    usize ranges;
    usize text;
    u64 range_bytes;
    u64 code_bytes;
    array<FactoryRelocation,2> relocations;
    u32 text_flags;
    u32 data_flags;
};
extern "C" ModuleFactoryPlan plan_module_factory(usize section, u64 bytes, u64 entries, address code) on cpu;
enum FactorySuffix:u32 { Resource=0; Ranges=1; };
extern "C" usize write_factory_name(BindingBytes prefix,FactorySuffix kind,address output) on cpu;
// output holds prefix.length + 35 bytes, enough for a 64-bit range index.
extern "C" usize write_range_name(BindingBytes prefix,usize index,address output) on cpu;

struct WrapperInput { BindingBytes prefix;BindingBytes factory;u32 types;u32 root;u32 tasks;usize programs;usize completions; };
enum WrapperStatus:u32 { Complete=0; NumberRange=1; ProgramStack=2; CompletionStack=3; };
struct WrapperResult {EntryArchive archive;WrapperStatus status;u32 coff;};

struct WrapperHost {
    Host ir;
    cfn<ProgramCallInput,address,usize> program_at;
    cfn<codec.ir_dataflow::Span,address,usize> fields;
    cfn<CompletionField,address,u32> field;
    address exports;
    cfn<void,address,BindingBytes> export_name;
};
extern "C" WrapperResult encode_wrappers(WrapperInput input,address resources,WrapperHost host) on cpu
    requires nonzero(host.ir.inspect)
    requires nonzero(host.field)
    requires nonzero(host.program_at) requires nonzero(host.fields)
    requires nonzero(host.export_name);
