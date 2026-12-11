module bootstrap.dll_output;
import codec.layout;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.object_emit;
import bootstrap.coff;
import bootstrap.coff_write;

struct InterfaceInput {
    LayoutText prefix;
    LayoutText c_template;
    LayoutText rust_template;
    usize datasets;
    usize uniforms;
    u32 extra_resources;
};
struct InterfaceHost {
    DllLayoutHost layout;
    address source;
    LayoutInterface values;
    TypeHost types;
    address dataset_flags;
};
enum InterfaceStatus:u32 { Complete=0; Resource=1; Identifier=2; };
struct InterfaceResult { usize uniforms; LayoutText invalid; InterfaceStatus status; };
struct DllEntryArchive { EntryObject entry; address exports; u64 exports_length; u64 export_count; };
enum EntryStatus:u32 { Complete=0; NumberRange=1; StackRange=2; };
struct DllEntryResult { DllEntryArchive archive; EntryStatus status; u32 coff; };

enum DllTarget:u32 { Compute=0; Cpu=1; Gpu=2; };
struct DllCpuProduct { LayoutText image; usize functions; bool complete; };
struct DllFactoryProduct { LayoutText range_table; LayoutText factory; usize functions; bool complete; };
struct DllGpuProduct { LayoutText image; bool complete; };
struct DllProductHost {
    InterfaceHost interface;
    address context;
    address resources;
    cfn<DllCpuProduct,address> cpu;
    cfn<DllFactoryProduct,address,address> build_factory;
    cfn<DllGpuProduct,address> gpu;
    cfn<LayoutText,address,usize> function_name;
};
struct DllProduct {
    DllEntryArchive archive;
    LayoutText invalid;
    usize factory_entries;
    u32 status;
    u32 coff;
};
extern "C" DllProduct compile_product(InterfaceInput input,DllTarget target,DllProductHost host) on cpu
    requires nonzero(host.interface.layout.c.append) requires nonzero(host.interface.layout.rust.append)
    requires nonzero(host.interface.layout.shape) requires nonzero(host.interface.layout.field)
    requires nonzero(host.interface.values.buffer)
    requires nonzero(host.interface.values.uniform) requires nonzero(host.interface.types.inspect)
    requires nonzero(host.interface.types.child) requires nonzero(host.cpu) requires nonzero(host.gpu)
    requires nonzero(host.build_factory) requires nonzero(host.function_name);
extern "C" usize format_dll_error(u32 status, address out, usize cap) on cpu;
