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
extern "C" InterfaceResult write_interface(InterfaceInput input, InterfaceHost host) on cpu
    requires nonzero(host.layout.c.append) requires nonzero(host.layout.rust.append)
    requires nonzero(host.layout.shape) requires nonzero(host.layout.field) requires nonzero(host.layout.array_element)
    requires nonzero(host.layout.value) requires nonzero(host.layout.component)
    requires nonzero(host.values.buffer) requires nonzero(host.values.uniform)
    requires nonzero(host.types.inspect) requires nonzero(host.types.child);

struct DllEntryInput {
    LayoutText prefix;
    LayoutText cpu;
    LayoutText gpu;
    LayoutText range_table;
    address functions;
    cfn<LayoutText,address,usize> function_name;
    usize function_count;
    address dataset_flags;
    usize datasets;
    u32 uniforms;
};
struct DllEntrySink {
    address context;
    cfn<void,address,LayoutText,LayoutText,LayoutText> exports;
};
enum EntryStatus:u32 { Complete=0; NumberRange=1; StackRange=2; };
struct DllEntryResult { EntryArchive archive; EntryStatus status; u32 coff; };
extern "C" DllEntryResult encode_entries(DllEntryInput input,DllEntrySink sink) on cpu
    requires nonzero(input.function_name) requires nonzero(sink.exports);
