module bootstrap.resource_factory;
import bootstrap.bindings;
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

struct FactoryName {
    BindingBytes bytes;
    u32 prefixed;
    u32 indexed;
    usize index;
};

struct WrapperOutput {
    FactoryName name;
    u64 code_bytes;
    u64 data_bytes;
    u32 has_data;
    BindingBytes unwind;
    address record;
    NativeFunctionPlan sections;
};

struct WrapperInput { u32 types; u32 root; u32 tasks; usize programs; usize completions; };
enum WrapperStatus:u32 { Complete=0; NumberRange=1; ProgramStack=2; CompletionStack=3; };

struct WrapperHost {
    Host ir;
    CompletionHost completion;
    cfn<ProgramCallInput,address,usize> program_at;
    cfn<Span,address,usize,usize,u16,BindingBytes> fields;
    cfn<address,address,u64> reserve;
    cfn<void,address,u64,u16,FactoryName> patch;
    cfn<void,address,WrapperOutput> publish;
    cfn<void,address,BindingBytes> export_name;
    cfn<void,address,usize> export_definition;
};
extern "C" WrapperStatus generate_wrappers(WrapperInput input, address output, WrapperHost host) on cpu
    requires nonzero(host.ir.inspect)
    requires nonzero(host.completion.field) requires nonzero(host.completion.limit)
    requires nonzero(host.completion.interval) requires nonzero(host.completion.reserve)
    requires nonzero(host.completion.relocate)
    requires nonzero(host.program_at) requires nonzero(host.fields)
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish)
    requires nonzero(host.export_name) requires nonzero(host.export_definition);
