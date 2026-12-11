module bootstrap.ir_sdk_resources;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

// SDK resource calls borrow the checked IR and its original resource directory.
// Rust holds the code and type containers until each synchronous lowering returns.
struct SdkResourceInput {
    Span bodies; Span layouts; Span completions;
};
struct SdkResourceBody { address registers; address locals; address code; usize local; };
struct SdkResourceLayout { Span uniforms; usize datasets; usize textures; };
struct SdkCompletion {
    u32 offset; u64 mask; u64 bits; Span lower; Span upper; Span parameters; Span distances;
};
struct SdkResourceState { address registers; address locals; usize local; };
enum SdkArgumentKind:u32 {
    Original=0; U32=1; U64=2; Datasets=3; Uniforms=4; Textures=5; Intervals=6; Limits=7;
};
struct SdkArgument { SdkArgumentKind kind; usize value; usize count; };
struct SdkPacketField { Span name; u8 scalar; u32 offset; };
struct SdkPacketLayout {
    Span name;
    u8 scalar; u32 size; u32 alignment; u32 fields;
    array<SdkPacketField,2> members;
};
struct SdkPacketType { SdkPacketLayout element; u32 count; u32 size; usize components; };
enum SdkResolvedKind:u32 { Original=0; Scalar=1; Packet=2; };
struct SdkResolvedArg {
    SdkResolvedKind kind;
    u8 scalar;
    usize value;
    SdkPacketType packet;
};
enum ApplicationResourceKind:u32 { Allocate=0; Run=1; Complete=2; TaskStart=3; Other=4; };
struct ApplicationResourceSlot {ApplicationResourceKind kind;usize index;};
extern "C" ApplicationResourceSlot application_resource_slot(Span library,Span symbol) on cpu;

struct SdkResourceHost {
    Host ir;
    cfn<void,address,address,address,SdkResourceHost> block;
    cfn<Node,address> next;
    cfn<address,address,u32> child;
    cfn<void,address> keep;
    cfn<usize,address,u8> register;
    cfn<void,address,address> emit;
    cfn<void,address,address,Span,u32,address,usize> call;
};
extern "C" void lower_sdk_resources(read SdkResourceInput input,SdkResourceHost host) on cpu
    requires nonzero(host.block);
extern "C" void sdk_resource_block(address state,read SdkResourceInput input,
    SdkResourceHost host,address block,address instruction_slot) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next) requires nonzero(host.child)
    requires nonzero(host.block) requires nonzero(host.keep)
    requires nonzero(host.register) requires nonzero(host.emit)
    requires nonzero(host.call);

struct ResourceCompactionInput {
    Span blocks;
    Span program_stages;
    address types;
    usize type_count;
    address programs;
    usize program_count;
    address completions;
    usize completion_count;
};
extern "C" u32 compact_application_resources(read ResourceCompactionInput input, Host ir,
    cfn<void,address,Span> rename) on cpu
    requires nonzero(ir.inspect) requires nonzero(rename);
