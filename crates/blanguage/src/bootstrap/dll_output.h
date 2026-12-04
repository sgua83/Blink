module bootstrap.dll_output;
import codec.layout;
import bootstrap.type_layout;
import bootstrap.object_emit;
import bootstrap.coff;
import bootstrap.coff_write;

struct DllArgument {
    address ty;
    LayoutText name;
    u32 size;
    u32 count;
    u32 fixed_count;
    u32 writes;
    u32 plain_value;
};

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
    address arguments;
    address dataset_flags;
};
enum InterfaceStatus:u32 { Complete=0; Resource=1; Identifier=2; };
struct InterfaceResult { usize uniforms; LayoutText invalid; InterfaceStatus status; };
extern "C" InterfaceResult write_interface(InterfaceInput input, InterfaceHost host) on cpu
    requires nonzero(host.layout.c.append) requires nonzero(host.layout.rust.append)
    requires nonzero(host.layout.shape) requires nonzero(host.layout.field) requires nonzero(host.layout.array_element)
    requires nonzero(host.layout.value) requires nonzero(host.layout.component);

struct DllImageAbi { usize size; usize data; usize bytes; usize code; usize codes; };
struct DllEntryInput {
    LayoutText prefix;
    LayoutText cpu;
    LayoutText gpu;
    LayoutText range_table;
    address functions;
    usize function_count;
    address dataset_flags;
    usize datasets;
    u32 uniforms;
    DllImageAbi image;
};
struct DllEntrySink {
    address context;
    cfn<void,address,LayoutText,LayoutText,LayoutText> exports;
};
enum EntryStatus:u32 { Complete=0; NumberRange=1; StackRange=2; };
struct DllEntryResult { EntryArchive archive; EntryStatus status; u32 coff; };
extern "C" DllEntryResult encode_entries(address source,DllEntrySink sink) on cpu
    requires nonzero(sink.exports);
