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
struct StageTileLayoutResult {
    TileExtents extents;
    address words;
    u64 count;
    TileInputFragments inputs;
    address uses;
    u64 use_count;
};

TileUsageResult impl_collect_tile_usage(TileUsageInput input) on cpu
    requires nonzero(input.source.fields.inspect);
extern "C" void impl_release_tile_uses(address uses) on cpu;
extern "C" StageTileLayoutResult impl_place_stage_tile_layout(Span code, StorageHost source, u32 wide, u32 publish) on cpu
    requires nonzero(source.fields.inspect);
extern "C" void impl_release_placed_words(address words) on cpu;
