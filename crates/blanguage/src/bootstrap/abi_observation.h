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
struct SavedSourcesHost {
    IrHost ir;
    cfn<void,address,ArtifactSink> span;
};
extern "C" address saved_sources_begin(u32 retain,u32 has_abi,address definition,EncodedBytes instance,
    u32 has_instance,SavedSourcesHost host) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw);
extern "C" void saved_sources_record_abi(address handle,AbiEvent row,SavedSourcesHost host) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span);
extern "C" void saved_sources_record_op(address handle,u64 start,u64 end,address origin,u32 nested,SavedSourcesHost host) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span);
extern "C" void saved_sources_commit(address handle,address native_code) on cpu;
extern "C" void saved_sources_drop(address handle) on cpu;

extern "C" array<AbiField,9> abi_range_layout(u32 kind) on cpu;
extern "C" array<AbiField,9> abi_parallel_layout(u32 part) on cpu;
extern "C" array<AbiField,9> abi_collective_layout(u32 part) on cpu;
extern "C" bool abi_selected(u64 start,u64 end,AbiSelection selection) on cpu;
extern "C" void abi_event_start(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append);
extern "C" void abi_part_start(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append);
extern "C" void abi_part_fields(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append);
extern "C" void abi_parameter_start(AbiParameter parameter,ArtifactSink sink) on cpu requires nonzero(sink.append);
