module bootstrap.x64_tile;
import bootstrap.frame_layout;
import bootstrap.ir_tiles;
import bootstrap.scalar_values;
import bootstrap.x64_encoding;
import codec.ir_dataflow;

struct TilePublishInput {
    MoveLocation location;
    ScalarEncoding scalar;
    u32 low_offset;
    u32 high_offset;
};

struct TilePublishCode {
    u64 length;
    u64 value_end;
    u64 high_start;
    u64 high_store;
};

struct TileCollectiveLayout {
    u32 length_offset;
    u32 plane_stride;
};

struct TileCollectiveField {
    u64 identity;
    u32 output_offset;
    u32 word;
    usize result;
};

struct TileCollectiveInput { u32 offset; u32 high_delta; };

struct TileCollectiveCode {
    u64 length;
    u64 identity_start;
    u64 loop_start;
    u64 accumulate_start;
    u64 fill_start;
    u64 fill_loop_start;
};

enum ParallelRangeKind:u32 {
    Enter=0; ScalarBounds=1; ScalarSelection=2; ScalarAdvance=3; ScalarBackEdge=4; Exit=5;
    PacketBounds=6; PacketCollect=7; PacketAdvance=8; PacketBackEdge=9; PacketTail=10;
    TileInputBoundary=11; TileInputCopy=12; TileBase=13; TilePhaseEnter=14; TilePhaseAdvance=15;
    TilePrivatePointer=16; TilePrivate=17; TilePublishPointer=18; TilePublishLoad=19;
    TilePublishShift=20; TilePublishStore=21; TileCollective=22;
};

struct MapRangeInput {
    Span code;
    Span inputs;
    u64 phase_count;
    usize binding;
    u32 word;
    u32 selected;
    u32 tile_scope;
    FrameSaveLayout storage;
    u64 data_end;
};

struct TilePhaseView { Span code; Node step; Span live_in; Span saved; };

struct MapRangeHost {
    address emitter;
    address plan;
    RangeFrameHost frame;
    ScalarBodyHost scalar;
    cfn<TilePhaseView,address,u64> phase;
};

// The caller owns 36 bytes for the lane index and shared plane base.
extern "C" u64 tile_index_base(MoveLocation index, ScalarEncoding scalar, u32 storage_offset, address output) on cpu;

// R15 holds the lane base and EAX the logical byte offset. The caller owns 40 bytes.
extern "C" u64 tile_field_address(u32 width, u32 byte_offset, address output) on cpu;

// The caller owns 48 bytes for reading the two shared words into the original value location.
extern "C" u64 tile_read_split(MoveLocation dst, MoveLocation low, MoveLocation high, address output) on cpu;

void emit_tile_publish(address context, View publication, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit)

    requires nonzero(host.tile.observe);

void emit_tile_query(address context, View query, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit);

u32 tile_slot(TileSlots slots, TileKey key) on cpu;

void emit_x64_tile_collective(address context, View collective, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.reserve) requires nonzero(host.commit) requires nonzero(host.tile.observe);

void map_range_detail(MapRangeHost host, u64 start, u64 end, usize index, u32 value,
    ParallelRangeKind kind) on cpu requires nonzero(host.scalar.tile.observe);

void map_range_part(MapRangeHost host, ParallelRangeKind part, u64 start, u64 end) on cpu
    requires nonzero(host.scalar.tile.observe);

u64 move_tile_base(MapRangeHost host, u32 offset, u64 phase, bool restore) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.tile.observe);

void emit_map_tile_input(MapRangeInput input, MapRangeHost host) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.tile.observe);

void emit_tile_private_values(MapRangeHost host, Span slots, u64 phase, bool restore) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.tile.observe);

void advance_tile_phase(MapRangeHost host, Span saved, u64 phase, u32 base, u64 begin) on cpu
 requires nonzero(host.scalar.reserve)
    requires nonzero(host.scalar.commit) requires nonzero(host.scalar.tile.observe);
