module bootstrap.native_entries;
import codec.ir_dataflow;
import bootstrap.coloring;
import bootstrap.cpu_range;
import bootstrap.frame_layout;
import bootstrap.private_slots;
import bootstrap.x64_encoding;
import bootstrap.x64_tile;
import bootstrap.x64_instruction;

struct EntryFrameSource {
    address request;
    GraphHost graph;
    address locals;
    cfn<LocalLayout,address,usize> ensures memory(read) local_layout;
    Span tiles;
    Span shared;
    u32 workgroup;
    u32 buffer_bytes;
    u32 stride_field;
};
struct TileEntryPhases {
    usize count;
    address context;
    cfn<Span,address,usize> ensures memory(read) live;
    cfn<u8,address,TilePrivateKey> ensures memory(read) scalar;
};
struct EntryFrame {
    address graph;
    ColorLayout scalar;
    FrameSaveLayout storage;
    u64 data_end;
    Span private_slots;
    IndexedAddressHost addresses;
    u32 uses_r15;
};

// The host borrows the source storage while the frame owns the colored positions.
extern "C" EntryFrame prepare_scalar_frame(EntryFrameSource source, Span inputs, Span outputs) on cpu
    requires nonzero(source.graph.ir.inspect) requires nonzero(source.graph.next_local) requires nonzero(source.local_layout);
extern "C" EntryFrame prepare_map_frame(EntryFrameSource source, u32 tile_scope, TileEntryPhases phases) on cpu
    requires nonzero(source.graph.ir.inspect) requires nonzero(source.graph.next_local) requires nonzero(source.local_layout)
    requires nonzero(phases.live) requires nonzero(phases.scalar);
extern "C" void release_entry_frame(EntryFrame frame) on cpu;

struct RangePlacement {
    address live;
    cfn<Span,address,address> place;
};

// Schedule reads after lowering, then seed allocation from the actual recurrence.
extern "C" CpuRangeBody prepare_collective_body(CpuRangeInput input, CpuRangePlan plan, address context,
    CpuRangeHost writer, RangePlacement placement) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.emit) requires nonzero(writer.move_block) requires nonzero(writer.take)
    requires nonzero(writer.size) requires nonzero(writer.keep_slot) requires nonzero(placement.place);

struct MapEntrySource { address graph; ColorLayout scalar; Span strides; Span written; };

// The entry consumes the graph and holds the optional packet until its last emission consumer.
extern "C" RangeBodyProduct emit_map_entry(MapRangeInput input, MapRangeHost host, MapEntrySource source) on cpu
    requires nonzero(host.frame.reserve) requires nonzero(host.frame.publish)
    requires nonzero(host.phase) requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call) requires nonzero(host.scalar.tile.observe);
