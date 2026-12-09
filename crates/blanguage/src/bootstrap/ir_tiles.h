module bootstrap.ir_tiles;
import codec.ir_dataflow;
import codec.builtin_type;

struct TileKey { u64 storage; u64 owner; u32 byte; };
struct TileUse { TileKey key; i64 end; u32 read_mask; };
bool tile_word_read(Span uses, TileKey key) on cpu;
struct TilePlacedWord { TileKey key; usize position; u32 part; BuiltinScalar unit; };
bool tile_key_less(TileKey a, TileKey b) on cpu;
// Each row starts with its TileKey; the span supplies the actual row stride.
address tile_key_row(Span rows, TileKey key) on cpu;
struct TileInputFragment { usize binding; u32 byte; BuiltinScalar unit; };
TileInputFragment tile_input_fragment(Span fragments, usize index) on cpu;
TileKey tile_key_for_view(View tile, usize index, u32 byte) on cpu;
TileKey tile_key(Span tiles, usize index, u32 byte, Host ir) on cpu requires nonzero(ir.inspect);
// Query only the tile usage facts consumed by the original Stage caller.
void private_spans(Span code,Host host,address context,
                              cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit);

// Borrow the Stage tiles and used words for this call and return sorted, deduplicated input fragments.
struct TileInputFragments { address data; usize count; };
extern "C" TileInputFragments tile_input_words(Span tiles,Host host,Span uses) on cpu
 requires nonzero(host.inspect);
extern "C" void release_tile_input_fragments(address data) on cpu;

// Borrow the typed component spans, fill the original IR storage, and publish once.
struct TileInstruction {
    NativeEmitter emitter;
    Span pairs;
    usize word_offset;
    usize register_offset;
    address owner;
    cfn<void,address,address,usize> take_pairs;
};
extern "C" void write_tile_words(Span fields,Span projection,address output) on cpu;
extern "C" void emit_tile_publication(usize tile,Span fields,Span registers,TileInstruction host) on cpu
 requires nonzero(host.emitter.emit) requires nonzero(host.take_pairs);
extern "C" void emit_tile_collective(usize tile,u8 operation,Span scalars,Span fields,address registers,TileInstruction host) on cpu
 requires nonzero(host.emitter.reg) requires nonzero(host.emitter.emit) requires nonzero(host.take_pairs);
extern "C" usize emit_tile_length(NativeEmitter emitter) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit);
extern "C" usize emit_tile_lane(NativeEmitter emitter) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit);
extern "C" void emit_tile_barrier(NativeEmitter emitter) on cpu requires nonzero(emitter.emit);
