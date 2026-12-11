module bootstrap.abi_observation;
import bootstrap.artifact_encoding;
import codec.ir_inspection;

struct AbiSelection { u64 start; u64 end; u32 enabled; };
enum AbiField:u32 { End=0; Word=1; Double=2; Flag=3; Scalar=4; TileOperation=5; };
struct AbiParameter {
    EncodedBytes name;
    EncodedBytes instance;
    address site;
    u64 index;
    u32 kind;
    u32 generated;
};
struct AbiEvent {
    u64 start;
    u64 end;
    array<u64,9> values;
    AbiParameter parameter;
    address origin;
    u32 kind;
    u32 part;
    u32 collective;
};
struct AbiInput {
    address context;
    address definition;
    EncodedBytes instance;
    u64 count;
    u32 has_instance;
    cfn<AbiEvent,address,u64> event;
    IrHost ir;
    cfn<void,address,ArtifactSink> span;
};
extern "C" void capture_function_abi(AbiInput input,ArtifactSink sink) on cpu
    requires nonzero(input.event) requires nonzero(input.ir.project) requires nonzero(input.ir.visit)
    requires nonzero(input.ir.raw) requires nonzero(input.span) requires nonzero(sink.append);
extern "C" void report_function_abi(AbiInput input,AbiSelection selection,ArtifactSink sink) on cpu
    requires nonzero(input.event)
    requires nonzero(input.ir.project) requires nonzero(input.ir.visit) requires nonzero(input.ir.raw)
    requires nonzero(input.ir.ir.inspect) requires nonzero(input.ir.instruction)
    requires nonzero(sink.append);

extern "C" array<AbiField,9> abi_range_layout(u32 kind) on cpu;
extern "C" array<AbiField,9> abi_parallel_layout(u32 part) on cpu;
extern "C" array<AbiField,9> abi_collective_layout(u32 part) on cpu;
extern "C" bool abi_selected(u64 start,u64 end,AbiSelection selection) on cpu;
extern "C" void abi_event_start(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append);
extern "C" void abi_part_start(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append);
extern "C" void abi_part_fields(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append);
extern "C" void abi_parameter_start(AbiParameter parameter,ArtifactSink sink) on cpu requires nonzero(sink.append);
