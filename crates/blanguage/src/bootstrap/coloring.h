module bootstrap.coloring;
import codec.ir_dataflow;
import bootstrap.x64_encoding;
import bootstrap.x64_packet;
import bootstrap.frame_layout;


// The graph owns its scalar rows until the allocation is handed to emission.
extern "C" void graph_release(address graph) on cpu;
struct PreparedPacket { PacketPlanView view; ColorLayout layout; };
bool prepare_packet(address graph, Span code, u32 tile, u32 selected, address output, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect);
extern "C" void color_places_drop(Span places) on cpu;

// The original declarations supply component scalars and layouts in ascending end order.
struct LocalDeclaration { usize end; Span scalars; Span offsets; u32 size; u32 alignment; };
struct ScalarAllocation { ColorPositions positions; ColorLayout layout; };
extern "C" ScalarAllocation finish_scalar(address graph,u32 mode,Span locals) on cpu;

enum GraphSpace:u32 { Register=0; Local=1; };
struct GraphRequest {
    Span code; Span registers; usize local_slots; Span locals;
    address live; address empty;
};
struct GraphBuilt {address state;u32 uses_r15;};
extern "C" GraphBuilt graph_create(address request,Host ir) on cpu
    requires nonzero(ir.inspect);
extern "C" void graph_phase_interference(address graph, Span live) on cpu;
extern "C" void graph_inputs(address graph,address inputs,u64 count) on cpu;
