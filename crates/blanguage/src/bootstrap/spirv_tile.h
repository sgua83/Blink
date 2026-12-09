module bootstrap.spirv_tile;
import bootstrap.ir_tiles;
import bootstrap.spirv_memory;
import bootstrap.spirv_ops;
import codec.ir_dataflow;

struct TileInputLayout {
    PageInputs page;
    address descriptors;
    TilePlanes planes;
    u32 count;
    u32 active;
    u32 width;
    u32 label;
};

// Borrow the original ordered placement and source fragments.
struct TileInputSource { Span cells; Span fragments; };

void block_tile_read(BlockValues values, TileStorage storage, TileKey key, u32 index, u32 offset,
    usize dst, ScalarHost memory) on cpu
    requires nonzero(values.scalar);

void block_tile_write(BlockValues values, TileStorage storage, TileKey key, u32 index, u32 offset,
    usize src, ScalarHost memory) on cpu
    requires nonzero(values.scalar);

void emit_tile_input(TileInputLayout input, TileInputSource source, ScalarHost memory) on cpu;

void tile_workgroup_sync(u32 semantics_value, ScalarHost memory) on cpu;

void block_tile_publish(View publication, BlockValues values, TileStorage storage, ScalarHost memory) on cpu
    requires nonzero(values.scalar);

void block_tile_collective(View operation, BlockHost emit, ScalarHost memory, StructuredHost control) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.values.scalar);
