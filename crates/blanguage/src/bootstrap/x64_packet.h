module bootstrap.x64_packet;
import bootstrap.scalar_values;
import bootstrap.x64_encoding;
import codec.ir_dataflow;

enum PacketMathOperation:u32 { Sqrt=0; Abs=1; Min=2; Max=3; };

enum PacketPlanOperation:u32 {
    Constant=0; Index=1; Uniform=2; LocalLoad=3; LocalStore=4; Load=5; ViewLoad=6;
    Store=7; Unary=8; Binary=9; Divide=10; Cast=11; Copy=12; Math=13; Select=14;
    If=15; Loop=16; Scope=17; Exit=18; Break=19; Continue=20;
};

struct PacketPlanDecision {
    PacketPlanOperation operation;u32 uniform_count;PacketAddress dataset;PacketViewAddress view;PacketMathOperation math;
};

struct PacketPlanView { Span code; ColorPositions positions; };

// The plan passes IR facts and retains the returned addressing mode through emission.
enum PacketAddress:u32 { Unsupported=0; Dense=1; Contiguous=2; Selected=3; Uniform=4; Gather=5; };

enum PacketViewAddress:u32 { Unsupported=0; Varying=1; Shared=2; Broadcast=3; };

struct PacketPlanHeader {u64 registers;u64 slots;u32 selected;};

struct PacketPlanState {address bytes;u64 count;};

struct PacketPlanFlow {PacketPlanState next;PacketPlanState breaks;PacketPlanState continues;PacketPlanState exits;};

struct PacketPlanHost {
    Host ir;
    Span strides;
    Span written;
    address registers;
};

struct PacketPlanProduct { Span code; Span uses; };

struct PacketLayout { u32 sparse; u32 slots; u32 buffer_bytes; u32 stride_field; };

struct PacketOperands { ColorPositions positions; PacketLayout layout; };

// Records are in preorder. Child counts exclude the parent record.
struct PacketBodyStep {
    address instruction;
    usize first_count;
    usize second_count;
    PacketPlanDecision decision;
};

struct ViewElement {
    MoveLocation low; MoveLocation high; MoveLocation index;
    MoveLocation stride_low; MoveLocation stride_high; u64 stride; u32 dynamic;
};

struct SparseRangeEncoding {
    u64 length;
    u64 tail_field;
};

u64 packet_lane_at(u64 at, MoveLocation src, u8 lane, u8 gpr) on cpu;

MoveLocation packet_location(ColorPositions positions, usize slot) on cpu;

u64 emit_packet_step(View value, PacketPlanDecision decision, PacketOperands packet,
    ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect);

AddressEncoding view_element_memory(ViewElement source, u32 offset, address output) on cpu;

u64 view_element_base(ViewElement source, address output) on cpu;

u64 pointer_element_base(MoveLocation low, MoveLocation high, MoveLocation index,
    ScalarEncoding scalar, u32 stride, address output) on cpu;

SparseRangeEncoding sparse_collect(u32 data_offset, u32 stride_offset,
    u32 word, u32 slots, address output) on cpu;

// Restore the first pending index when the final group was incomplete.
u64 sparse_tail(u32 slots, address output) on cpu;

extern "C" void packet_plan_drop(Span plan) on cpu;

// Coloring consumes the uses. The code borrows the original instructions through emission.
bool packet_plan(Span code, PacketPlanHeader header, address output, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect);
