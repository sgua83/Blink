module bootstrap.coloring;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.private_liveness;
import bootstrap.x64_instruction;
import bootstrap.frame_layout;


// The graph owns its scalar rows until the allocation is handed to emission.
extern "C" void graph_release(address graph) on cpu;
struct PacketStage { u32 writes; u32 tile; u32 selected; };
extern "C" bool prepare_packet(address graph, address context, Span code, PacketStage stage, address output, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.stride) requires nonzero(host.written);
extern "C" void color_places_drop(Span places) on cpu;

// The original declaration supplies the layout of a marked local.
struct LocalLayout { Span offsets; u32 size; u32 alignment; };
struct ScalarAllocation { ColorPositions positions; ColorLayout layout; };
extern "C" ScalarAllocation finish_scalar(address graph,u32 mode,address locals,
    cfn<LocalLayout,address,usize> ensures memory(read) local_layout) on cpu requires nonzero(local_layout);

enum GraphSpace:u32 { Register=0; Local=1; };
struct GraphHost {
    Host ir;
    cfn<Span,address> next_local;
};
struct GraphRequest {
    Span code; Span registers; usize local_slots; address locals;
    address live; address empty;
};
struct GraphBuilt {address state;u32 uses_r15;};
extern "C" GraphBuilt graph_create(address request,GraphHost host) on cpu
    requires nonzero(host.ir.inspect)
    requires nonzero(host.next_local)
    ;
extern "C" void graph_phase_interference(address graph, Span live) on cpu;
extern "C" void graph_inputs(address graph,address inputs,u64 count) on cpu;
