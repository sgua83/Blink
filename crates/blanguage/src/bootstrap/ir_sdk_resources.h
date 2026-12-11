module bootstrap.ir_sdk_resources;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

// SDK resource calls borrow the checked IR and its original resource directory.
// Rust holds the code and type containers until each synchronous lowering returns.
struct SdkResourceInput {
    Span functions; Span root; address programs; usize program_count; address completions;
};
struct SdkResourceBody { address registers; address locals; address code; usize local; };
struct SdkResourceStage {
    SdkResourceBody main; SdkResourceBody project; SdkResourceBody identity; SdkResourceBody combine;
};
struct SdkResourceLayout { Span uniforms; usize datasets; usize textures; };
struct SdkCompletion {
    u32 offset; u64 mask; u64 bits; Span lower; Span upper; Span parameters; Span distances;
};
struct SdkResourceState { address registers; address locals; usize local; };
enum SdkArgumentKind:u32 {
    Original=0; U32=1; U64=2; Datasets=3; Uniforms=4; Textures=5; Intervals=6; Limits=7;
};
struct SdkArgument { SdkArgumentKind kind; usize value; usize count; };
struct SdkPacketName { u32 length; array<u8,22> text; };
struct SdkPacketField { SdkPacketName name; u8 scalar; u32 offset; };
struct SdkPacketLayout {
    SdkPacketName name;
    u8 scalar; u32 size; u32 alignment; u32 fields;
    array<SdkPacketField,2> members;
};
struct SdkPacketType { SdkPacketLayout element; u32 count; u32 size; usize components; };
extern "C" void sdk_call_arguments(address arguments,usize count,address context,
    cfn<void,address,usize> original,cfn<void,address,u8,usize> scalar,
    cfn<void,address,usize,SdkPacketType> packet) on cpu
    requires nonzero(original) requires nonzero(scalar) requires nonzero(packet);
enum ApplicationResourceKind:u32 { Allocate=0; Run=1; Complete=2; TaskStart=3; Other=4; };
struct ApplicationResourceSlot {ApplicationResourceKind kind;usize index;};
extern "C" ApplicationResourceSlot application_resource_slot(Span library,Span symbol) on cpu;

struct SdkResourceHost {
    Host ir;
    cfn<SdkResourceBody,address> function;
    cfn<Span,address,usize> stages;
    cfn<SdkResourceStage,address> stage;
    cfn<SdkResourceLayout,address,usize> layout;
    cfn<Span,address,usize> completions;
    cfn<SdkCompletion,address> completion;
    cfn<void,address,address,address,SdkResourceHost> block;
    cfn<Node,address> next;
    cfn<address,address,u32> child;
    cfn<void,address> keep;
    cfn<usize,address,u8> register;
    cfn<void,address,address> emit;
    cfn<void,address,address,Span,u32,address,usize> call;
};
extern "C" void lower_sdk_resources(read SdkResourceInput input,SdkResourceHost host) on cpu
    requires nonzero(host.function) requires nonzero(host.stages) requires nonzero(host.stage)
    requires nonzero(host.block);
extern "C" void sdk_resource_block(address state,read SdkResourceInput input,
    SdkResourceHost host,address block,address instruction_slot) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next) requires nonzero(host.child)
    requires nonzero(host.block) requires nonzero(host.keep)
    requires nonzero(host.register) requires nonzero(host.emit)
    requires nonzero(host.call) requires nonzero(host.layout)
    requires nonzero(host.completions) requires nonzero(host.completion);

struct StageCodeSpans { Span main; Span project; Span identity; Span combine; };
struct ResourceCompactionInput {
    Span blocks;
    address programs;
    address resources;
    usize type_count;
    usize program_count;
    usize completion_count;
};
struct ResourceCompactionHost {
    Host ir;
    cfn<Span,address,usize> stages;
    cfn<StageCodeSpans,address> stage;
    cfn<void,address,ApplicationResourceKind,usize> rename;
    cfn<void,address,address,address,address> retain;
};
extern "C" u32 compact_application_resources(read ResourceCompactionInput input, ResourceCompactionHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.stages) requires nonzero(host.stage)
    requires nonzero(host.rename) requires nonzero(host.retain);
