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
    Span tiles;
    Span shared;
    u32 workgroup;
    u32 buffer_bytes;
    u32 stride_field;
};
struct EntryEmitter {
    address emitter;
    address code;
    Host ir;
    cfn<void,address,address,NativeOperationRange> publish;
    cfn<void,address,address> observe;
    Span reads;
    u32 abi_scalar_offset;
    u32 abi_field_offset;
    Span textures;
    usize buffer_count;
};

struct MapEntryInput {
    Span inputs;
    u64 phase_count;
    usize binding;
    u32 word;
    u32 selected;
    u32 tile_scope;
    address plan;
    cfn<TilePhaseView,address,u64> phase;
    cfn<Span,address,usize> ensures memory(read) live;
    cfn<u8,address,TilePrivateKey> ensures memory(read) scalar;
    Span strides;
    Span written;
};

// Each entry prepares and releases its coloring frame internally on the stack.
extern "C" RangeBodyProduct emit_map_entry(EntryFrameSource frame, MapEntryInput input, EntryEmitter host) on cpu
    requires nonzero(input.phase) requires nonzero(input.live) requires nonzero(input.scalar)
    requires nonzero(host.ir.inspect) requires nonzero(host.publish) requires nonzero(host.observe);

struct FunctionEntryInput {
    Node result;
    u32 fallible;
    Span parameters;
    Span inputs;
    Span outputs;
};

extern "C" RangeBodyProduct emit_function_entry(EntryFrameSource frame, address context, FunctionEntryInput input,
    cfn<void,address,address,u32> publish, EntryEmitter host) on cpu
    requires nonzero(publish) requires nonzero(host.ir.inspect)
    requires nonzero(host.publish) requires nonzero(host.observe);

struct CollectivePlan {
    address state;
    u32 project;
    u32 identity;
    usize buffer_count;
};

extern "C" CollectivePlan begin_collective(CpuRangePass pass, u32 value_bytes, u32 has_head,
    u32 counted, usize buffers) on cpu;
extern "C" void release_collective(address state) on cpu;

// Schedule reads after lowering, then seed allocation from the actual recurrence.
extern "C" void prepare_collective_body(address state, CpuRangeInput input, address context,
    CpuRangeHost writer, address live, cfn<Span,address,address> place) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.emit) requires nonzero(writer.move_block) requires nonzero(writer.take)
    requires nonzero(writer.size) requires nonzero(place);

extern "C" RangeBodyProduct emit_custom_entry(EntryFrameSource frame, address state, Span summary,
    EntryEmitter host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.publish) requires nonzero(host.observe);
