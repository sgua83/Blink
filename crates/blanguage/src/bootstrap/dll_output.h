module bootstrap.dll_output;
import codec.layout;
import bootstrap.type_layout;
import bootstrap.object_emit;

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

struct ImageAbi { usize bytes; usize codes; usize word; };
struct ImagePlan { usize data; usize descriptor; usize table; usize table_bytes; usize stride; u16 relocation; };
extern "C" ImagePlan write_image(usize section, usize bytes, usize codes, u32 kind, ImageAbi abi, address output) on cpu;

struct EntryInput { usize first; usize cpu; usize gpu; u32 factories; address data; usize datasets; u32 uniforms; };
struct EntryPatch { usize offset; usize section; u16 kind; LayoutText symbol; };
struct EntryOutput { LayoutText suffix; usize code; LayoutText unwind; address record; NativeFunctionPlan sections; };
struct EntryHost {
    cfn<address,address,usize> reserve;
    cfn<void,address,EntryPatch> patch;
    cfn<void,address,EntryOutput> publish;
};
enum EntryStatus:u32 { Complete=0; NumberRange=1; StackRange=2; };
extern "C" EntryStatus write_entries(EntryInput input,address output,EntryHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish);
