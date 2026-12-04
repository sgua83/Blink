module bootstrap.frame_layout;
import bootstrap.private_slots;
import codec.ir_dataflow;
import bootstrap.stage_fusion;

struct ColorLayout { u64 end; u32 gpr; u32 xmm; };
struct SavedLayout { u64 gpr_base; u64 xmm_base; u32 gpr; u32 xmm; };
struct FrameSaveLayout { SavedLayout saved; u64 count; u64 end; };
// Both the prologue and epilogue consume the same masks and aligned starts.
extern "C" FrameSaveLayout frame_save_layout(ColorLayout scalar, ColorLayout packet) on cpu;
u64 align_frame_bytes(u64 end) on cpu;
u64 range_frame_bytes(u64 end,bool sparse) on cpu;

struct TileFrameSource {
    usize phases;
    usize registers;
    usize slots;
    address context;
    cfn<Span,address,usize> ensures memory(read) live;
    cfn<u8,address,TilePrivateKey> ensures memory(read) scalar;
};
struct TileFrameLayout { u64 end; Span private_slots; };
// Shared positions become byte offsets in place. The returned private slots
// are owned by the frame until its last emission consumer finishes.
extern "C" TileFrameLayout tile_frame(u64 data_end, u64 width, Span shared, TileFrameSource source) on cpu
    requires nonzero(source.live) requires nonzero(source.scalar);
extern "C" void drop_tile_private(Span placed) on cpu;
struct TileFramePrivateSlot { TilePrivateKey key; u32 offset; u8 scalar; };
TileFramePrivateSlot tile_private_slot(Span placed, TilePrivateKey key) on cpu;

// Code and unwind rows both belong to the original emitter. Offsets use
// the image start, including the ordinary function's register-home writes.
struct FrameOutput { address code; address operations; };
struct FramePrologue { u64 push_end; u64 allocate_end; u64 end; u64 probe_field; u64 operations; };
extern "C" FramePrologue function_frame_prologue(u32 frame, bool scratch, u64 start, FrameOutput output, FrameSaveLayout storage) on cpu;

// Committed prefix length, probe displacement and initialized unwind rows.
struct FrameEntry { u64 length; u64 probe_field; u64 operations; u8 prolog; };

struct RangeFrameHost {
    cfn<FrameOutput,address,u64,u64> reserve;
    cfn<void,address,FrameEntry> publish;
};
struct RangePrologue { u64 end; u32 stack_bytes; };
extern "C" RangePrologue range_prologue(u32 frame, FrameSaveLayout storage, address context, RangeFrameHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.publish);

// The caller lends 20 + 9 * storage.count bytes at end. Exit rel32 fields point to
// restoration after the success status write. The result is the final image end.
extern "C" u64 range_epilogue(u32 frame, FrameSaveLayout storage, address image, u64 end, u64 exits) on cpu;

// The caller lends 10 + 9 * count bytes at end. Offsets refer to the
// actual restored ranges and return in the original image.
struct FunctionEpilogue { u64 saved_end; u64 frame_end; u64 scratch_end; u64 end; };
extern "C" FunctionEpilogue function_epilogue(u32 frame, u32 scratch, SavedLayout saved,
    address image, u64 end, u64 exits) on cpu;
