module bootstrap.resource_factory;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_write;
import codec.ir_dataflow;
import bootstrap.object_emit;
import bootstrap.x64_instruction;

struct FactoryNames { BindingBytes factory; BindingBytes ranges; };
struct FactoryInfo { BindingBytes prefix; FactoryNames names; u32 types; u32 programs; };
extern "C" FactoryInfo own_factory(BindingBytes prefix,u32 types,u32 programs,bool expose_ranges) on cpu;
extern "C" void release_factory(FactoryInfo info) on cpu;
struct FactoryRelocation { usize offset; usize section; u16 kind; };
enum FactorySectionKind:u32 { Image=0; Ranges=1; Code=2; };
struct FactorySection {
    BindingBytes name; address bytes; usize length; address relocations; usize relocation_count;
    u32 flags; FactorySectionKind kind;
};
struct FactoryObject {
    cfn<void,address,FactorySection> section;
    cfn<void,address,BindingBytes,usize,bool> define;
    cfn<void,address,FactoryInfo,usize> bind;
};
extern "C" void emit_module_factory(FactoryInfo info,usize section,u64 bytes,u64 entries,address context,FactoryObject output)
    on cpu requires nonzero(output.section) requires nonzero(output.define) requires nonzero(output.bind);
// output holds prefix.length + 35 bytes, enough for a 64-bit range index.
extern "C" usize write_range_name(BindingBytes prefix,usize index,address output) on cpu;

struct WrapperInput { BindingBytes prefix;BindingBytes factory;u32 types;u32 root;u32 tasks;usize programs;usize completions; };
enum WrapperStatus:u32 { Complete=0; NumberRange=1; ProgramStack=2; CompletionStack=3; };
struct WrapperResult {EntryObject entry;WrapperStatus status;u32 coff;};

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
