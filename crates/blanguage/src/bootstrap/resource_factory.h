module bootstrap.resource_factory;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_write;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.object_emit;
import bootstrap.x64_instruction;

struct ModuleFactoryPlan {
    usize image;
    usize ranges;
    usize text;
    u64 range_bytes;
    u64 code_bytes;
    u64 image_field;
    u64 ranges_field;
    u32 text_flags;
    u16 relocation;
};
extern "C" ModuleFactoryPlan plan_module_factory(usize section, u64 bytes, u64 entries, address code) on cpu;
extern "C" usize write_factory_suffix(address output) on cpu;
// output holds prefix.length + 35 bytes, enough for a 64-bit range index.
extern "C" usize write_range_name(BindingBytes prefix,usize index,address output) on cpu;

struct WrapperInput { BindingBytes prefix;u32 types;u32 root;u32 tasks;usize programs;usize completions; };
enum WrapperStatus:u32 { Complete=0; NumberRange=1; ProgramStack=2; CompletionStack=3; };
struct WrapperResult {EntryArchive archive;WrapperStatus status;u32 coff;};

struct WrapperHost {
    Host ir;
    cfn<ProgramCallInput,address,usize> program_at;
    cfn<codec.ir_dataflow::Span,address,usize> fields;
    cfn<CompletionField,address,u32> field;
    cfn<CompletionLimit,address,usize> limit;
    cfn<CompletionInterval,address,usize> interval;
    address exports;
    cfn<void,address,BindingBytes> export_name;
};
extern "C" WrapperResult encode_wrappers(WrapperInput input,address resources,WrapperHost host) on cpu
    requires nonzero(host.ir.inspect)
    requires nonzero(host.field) requires nonzero(host.limit) requires nonzero(host.interval)
    requires nonzero(host.program_at) requires nonzero(host.fields)
    requires nonzero(host.export_name);
