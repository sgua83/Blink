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
bool tile_phase_step(u32 tag) on cpu;
void private_spans(Span code,Host host,address context,
                              cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit);

// Borrow the Stage tiles and used words for this call and deliver only matching input fragments.
extern "C" void tile_input_words(Span tiles,Host host,Span uses,address output,
 cfn<void,address,TileInputFragment> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit);
