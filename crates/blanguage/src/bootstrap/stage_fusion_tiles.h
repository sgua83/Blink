module bootstrap.stage_fusion_tiles;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import codec.ir_dataflow;
import codec.type_layout;

struct TileUsageInput {
    Span code;
    StorageHost source;
    address publication_phases;
    i64 first_phase;
};
struct TileUsageResult { StorageFacts storage; address uses; usize count; };
struct TileExtents { u64 narrow; u64 wide; };
struct TileLayoutResult { TileExtents extents; address words; u64 count; };
struct TileLayoutInput {
    Span tiles;
    Span groups;
    Span publication_phases;
    address uses;
    u64 use_count;
    u32 wide;
    u32 publish;
};

TileUsageResult impl_collect_tile_usage(TileUsageInput input) on cpu
    requires nonzero(input.source.fields.inspect);
void impl_release_tile_uses(address uses) on cpu;
TileLayoutResult impl_place_tile(TileLayoutInput input, Host ir) on cpu
    requires nonzero(ir.inspect);
void impl_release_placed_words(address words) on cpu;
