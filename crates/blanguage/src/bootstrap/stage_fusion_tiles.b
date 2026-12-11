module bootstrap.stage_fusion_tiles;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.names;
import bootstrap.ordered_tree;
import codec.builtin_type;
import blink.windows.native_rows;

address tile_span_at(Span code, u64 index) on cpu {
    return unsafe_address(address_bits(code.data) + index * u64(code.stride));
}

struct TilePlacement { i64 begin; i64 end; u64 first; u64 count; u64 width; u32 bytes; };
struct TileCell { u32 byte; u32 bytes; };
struct TileCellRow { TileKey key; TileCell cell; u64 ordinal; };
struct TilePlan { ReadList rows; ReadList members; Span cells; Span publication_phases; };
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

address tile_piece<T>(address data, u64 index) on cpu {
    return unsafe_address(address_bits(data) + index * size_of<T>());
}

struct TileReadNode { OrderedNode links; TileUse usage; };

extern "C" void record_tile_read(address owner, u64 storage, usize binding, u32 byte, i64 phase) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    TileKey key = TileKey(storage, binding, byte & ~u32(3));
    u32 mask = 1 << (byte % 4);
    usize current = tree.root;
    usize parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address row = tile_piece<TileReadNode>(tree.records, current - 1u64);
        TileKey prior = unsafe_position<TileReadNode>(row).usage.key;
        if (tile_key_less(key, prior)) {
            order = -i32(1);
        } else if (tile_key_less(prior, key)) {
            order = i32(1);
        } else {
            unsafe_position<TileReadNode>(row).usage.end = max(unsafe_position<TileReadNode>(row).usage.end, phase);
            unsafe_position<TileReadNode>(row).usage.read_mask |= mask;
            return;
        }
        parent = current;
        OrderedNode links = unsafe_position<TileReadNode>(row).links;
        current = order < i32(0) ? links.left : links.right;
    }
    address row = ordered_tree_prepare(owner, size_of<TileReadNode>());
    unsafe_position<TileReadNode>(row).usage = TileUse(key, phase, mask);
    ordered_tree_publish(owner, size_of<TileReadNode>(), parent, order);
}

TileUsageResult impl_collect_tile_usage(TileUsageInput input) on cpu
    requires nonzero(input.source.fields.inspect) {
    OrderedTree tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    address owner = address_of(tree);
    StorageFacts storage = storage_facts(input.code, input.source, input.first_phase,
        StorageOutput(owner, c_function(record_tile_read), input.publication_phases));
    Rows uses = empty_rows();
    usize row = ordered_tree_first(tree, size_of<TileReadNode>());
    while (row != 0u64) {
        if (!reserve_one(uses, size_of<TileUse>())) { abort_memory(); }
        unsafe_position<TileUse>(tile_piece<TileUse>(uses.data, uses.count)) =
            unsafe_position<TileReadNode>(tile_piece<TileReadNode>(tree.records, row - 1u64)).usage;
        uses.count += 1u64;
        row = ordered_tree_next(tree, size_of<TileReadNode>(), row);
    }
    fact_tree_clear(owner);
    return TileUsageResult(storage, uses.data, uses.count);
}

extern "C" void impl_release_tile_uses(address uses) on cpu { free_bytes(uses); }

void tile_push<T>(inout ReadList rows, T value) on cpu {
    unsafe_position<T>(append_read(rows,size_of<T>())) = value;
}

extern "C" bool tile_cell_before(address left, address right, address context) on cpu {
    TileCellRow a = unsafe_position<TileCellRow>(left);
    TileCellRow b = unsafe_position<TileCellRow>(right);
    if (tile_key_less(a.key, b.key)) { return true; }
    if (tile_key_less(b.key, a.key)) { return false; }
    return a.ordinal < b.ordinal;
}

ReadList tile_describe_cells(Span tiles, Host ir) on cpu
    requires nonzero(ir.inspect) {
    ReadList cells = ReadList(ReadStorage(address(),0u64),0u64);
    u64 index = 0u64;
    while (index < tiles.count) {
        View tile = ir.inspect(Node(tile_span_at(tiles, index), N_TILE));
        TileKey origin = tile_key_for_view(tile, index, 0);
        u64 component = 0u64;
        while (component < tile.first.count) {
            View field = ir.inspect(Node(tile_span_at(tile.first, component), N_COMPONENT));
            u32 low = (origin.byte + u32(field.a)) & 0xfffffffc;
            u32 bytes = field.b == 8u64 ? 8 : 4;
            TileCellRow row = TileCellRow(
                TileKey(origin.storage, origin.owner, low), TileCell(low, bytes), cells.count);
            tile_push<TileCellRow>(cells, row);
            if (bytes == 8) {
                row.key.byte += 4;
                row.ordinal = cells.count;
                tile_push<TileCellRow>(cells, row);
            }
            component += 1u64;
        }
        index += 1u64;
    }
    // Move the complete five-word record. The comparison reads the original key and ordinal.
    sort_rows<array<u64,5>>(cells.storage.data, cells.count, address(), c_function(tile_cell_before));
    // Overlapping tile views retain the latest description of the same key.
    u64 kept = 0u64;
    index = 0u64;
    while (index < cells.count) {
        TileCellRow row = unsafe_position<TileCellRow>(tile_piece<TileCellRow>(cells.storage.data, index));
        if (kept == 0u64 || tile_key_less(
                unsafe_position<TileCellRow>(tile_piece<TileCellRow>(cells.storage.data, kept - 1u64)).key, row.key)) {
            kept += 1u64;
        }
        unsafe_position<TileCellRow>(tile_piece<TileCellRow>(cells.storage.data, kept - 1u64)) = row;
        index += 1u64;
    }
    cells.count=kept;
    return cells;
}

TileCell tile_cell(Span cells, TileKey key) on cpu {
    address row = tile_key_row(cells, key);
    return row == address() ? TileCell(0, 0) : unsafe_position<TileCellRow>(row).cell;
}

u64 tile_join_uses(address uses, u64 count, Span cells) on cpu {
    // Normalizing to a low word preserves the order of aligned input keys.
    u64 kept = 0u64;
    u64 index = 0u64;
    while (index < count) {
        TileUse item = unsafe_position<TileUse>(tile_piece<TileUse>(uses, index));
        index += 1u64;
        if (item.end < i64(0)) { continue; }
        item.key.byte = tile_cell(cells, item.key).byte;
        if (kept != 0u64) {
            address previous = tile_piece<TileUse>(uses, kept - 1u64);
            if (!tile_key_less(unsafe_position<TileUse>(previous).key, item.key)) {
                unsafe_position<TileUse>(previous).end =
                    max(unsafe_position<TileUse>(previous).end, item.end);
                continue;
            }
        }
        unsafe_position<TileUse>(tile_piece<TileUse>(uses, kept)) = item;
        kept += 1u64;
    }
    return kept;
}

i64 tile_take_use(address uses, u64 count, TileKey key) on cpu {
    address at = tile_key_row(Span(uses, count, size_of<TileUse>()), key);
    if (at == address()) { return -i64(1); }
    i64 end = unsafe_position<TileUse>(at).end;
    unsafe_position<TileUse>(at).end = -i64(1);
    return end;
}

i64 tile_begin(TileKey key, Span publication_phases) on cpu {
    if (key.storage == 0u64) { return -i64(1); }
    i64 phase = unsafe_position<i64>(tile_span_at(publication_phases, key.owner));
    // A placed publication has its original defining step in this Stage.
    if (phase < i64(0)) { abort_memory(); }
    return phase;
}

void tile_make_row(inout TilePlan plan, u64 first, i64 end, bool wide) on cpu {
    TileKey low = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.storage.data, first));
    TileKey high = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.storage.data, plan.members.count - 1u64));
    u32 bytes = wide ? tile_cell(plan.cells, low).bytes : 4;
    u32 shift = bytes == 4 ? 2 : 3;
    u64 width = u64((high.byte - low.byte) >> shift) + 1u64;
    TilePlacement row = TilePlacement(tile_begin(low, plan.publication_phases), end, first, plan.members.count - first, width, bytes);
    tile_push<TilePlacement>(plan.rows, row);
}

void tile_collect_group(inout TilePlan plan, TileGroup group, u32 bytes, address uses, u64 count,
    bool wide) on cpu {
    u64 first = plan.members.count;
    i64 end = -i64(1);
    u32 word = group.first;
    while (word < group.end) {
        TileKey key = TileKey(group.storage, group.owner, word * 4);
        TileCell cell = wide ? tile_cell(plan.cells, key) : TileCell(key.byte, 4);
        if (cell.bytes == bytes) {
            key.byte = cell.byte;
            // A high word can only repeat the immediately preceding low word.
            if (plan.members.count == first || unsafe_position<TileKey>(
                    tile_piece<TileKey>(plan.members.storage.data, plan.members.count - 1u64)).byte != key.byte) {
                tile_push<TileKey>(plan.members, key);
                end = max(end, tile_take_use(uses, count, key));
            }
        }
        word += 1;
    }
    if (plan.members.count != first) { tile_make_row(plan, first, end, wide); }
}

extern "C" bool tile_row_before(address left, address right, address context) on cpu {
    TilePlan plan = unsafe_position<TilePlan>(context);
    TilePlacement a = unsafe_position<TilePlacement>(
        tile_piece<TilePlacement>(plan.rows.storage.data, unsafe_position<u64>(left)));
    TilePlacement b = unsafe_position<TilePlacement>(
        tile_piece<TilePlacement>(plan.rows.storage.data, unsafe_position<u64>(right)));
    address members = plan.members.storage.data;
    if (a.begin != b.begin) { return a.begin < b.begin; }
    u64 index = 0u64;
    while (index < min(a.count, b.count)) {
        TileKey x = unsafe_position<TileKey>(tile_piece<TileKey>(members, a.first + index));
        TileKey y = unsafe_position<TileKey>(tile_piece<TileKey>(members, b.first + index));
        if (tile_key_less(x, y)) { return true; }
        if (tile_key_less(y, x)) { return false; }
        index += 1u64;
    }
    if (a.count != b.count) { return a.count < b.count; }
    return a.end < b.end;
}

void tile_write_word(inout Rows output, TilePlacedWord word) on cpu {
    if (!reserve_one(output, size_of<TilePlacedWord>())) { abort_memory(); }
    unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, output.count)) = word;
    output.count += 1u64;
}

void tile_publish_word(inout Rows output, TileKey key, BuiltinScalar unit, u64 slot, bool wide, Span cells) on cpu {
    if (!wide) {
        tile_write_word(output, TilePlacedWord(key, usize(slot), 0, unit));
    } else {
        TileCell low = tile_cell(cells, key);
        if (low.bytes != 0 && low.byte == key.byte) {
            tile_write_word(output, TilePlacedWord(key, usize(slot), 0, unit));
        }
        TileKey next = TileKey(key.storage, key.owner, key.byte + 4);
        TileCell cell = tile_cell(cells, next);
        if (cell.bytes != 0 && cell.byte == key.byte) {
            tile_write_word(output, TilePlacedWord(next, usize(slot), 4, unit));
        }
    }
}

extern "C" bool tile_output_before(address left, address right, address words) on cpu {
    u64 a = unsafe_position<u64>(left);
    u64 b = unsafe_position<u64>(right);
    TileKey first = unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(words, a)).key;
    TileKey next = unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(words, b)).key;
    if (tile_key_less(first, next)) { return true; }
    if (tile_key_less(next, first)) { return false; }
    return a < b;
}

u64 tile_order_output(Span output, address order) on cpu {
    u64 index = 0u64;
    while (index < output.count) {
        unsafe_position<u64>(tile_piece<u64>(order, index)) = index;
        index += 1u64;
    }
    sort_rows<u64>(order, output.count, output.data, c_function(tile_output_before));
    // Apply the destination-to-source permutation in the same table.
    index = 0u64;
    while (index < output.count) {
        u64 source = unsafe_position<u64>(tile_piece<u64>(order, index));
        if (source != index) {
            TilePlacedWord first = unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, index));
            u64 destination = index;
            while (source != index) {
                unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, destination)) =
                    unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, source));
                unsafe_position<u64>(tile_piece<u64>(order, destination)) = destination;
                destination = source;
                source = unsafe_position<u64>(tile_piece<u64>(order, destination));
            }
            unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, destination)) = first;
            unsafe_position<u64>(tile_piece<u64>(order, destination)) = destination;
        }
        index += 1u64;
    }
    u64 kept = 0u64;
    index = 0u64;
    while (index < output.count) {
        TilePlacedWord row = unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, index));
        if (kept == 0u64 || tile_key_less(
                unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, kept - 1u64)).key, row.key)) {
            kept += 1u64;
        }
        unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, kept - 1u64)) = row;
        index += 1u64;
    }
    return kept;
}

TileLayoutResult tile_place_rows(TilePlan plan, bool wide, bool publish) on cpu {
    TileExtents capacity = TileExtents(0u64, 0u64);
    u64 index = 0u64;
    while (index < plan.rows.count) {
        TilePlacement row = unsafe_position<TilePlacement>(tile_piece<TilePlacement>(plan.rows.storage.data, index));
        if (row.bytes == 4) { capacity.narrow += row.width; }
        else { capacity.wide += row.width; }
        index += 1u64;
    }
    u64 word_capacity = publish ? plan.members.count * (wide ? 2u64 : 1u64) : 0u64;
    // The order and narrow plane storage are dead before the final output permutation.
    ReadStorage narrow_order = ReadStorage(address(), 0u64);
    reserve_reads(narrow_order, max(plan.rows.count + capacity.narrow, word_capacity), size_of<i64>(), 0);
    address order = narrow_order.data;
    address narrow = tile_piece<i64>(order, plan.rows.count);
    ReadStorage wide_plane = ReadStorage(address(), 0u64);
    reserve_reads(wide_plane, capacity.wide, size_of<i64>(), 0);
    address large = wide_plane.data;
    Rows output = empty_rows();
    index = 0u64;
    while (index < plan.rows.count) {
        unsafe_position<u64>(tile_piece<u64>(order, index)) = index;
        index += 1u64;
    }
    sort_rows<u64>(order, plan.rows.count, address_of(plan), c_function(tile_row_before));
    TileExtents placed = TileExtents(0u64, 0u64);
    index = 0u64;
    while (index < plan.rows.count) {
        u64 ordinal = unsafe_position<u64>(tile_piece<u64>(order, index));
        TilePlacement row = unsafe_position<TilePlacement>(tile_piece<TilePlacement>(plan.rows.storage.data, ordinal));
        address plane = row.bytes == 4 ? narrow : large;
        u64 used = row.bytes == 4 ? placed.narrow : placed.wide;
        u64 slot = 0u64;
        u64 next = 0u64;
        while (next < used && next < slot + row.width) {
            if (unsafe_position<i64>(tile_piece<i64>(plane, next)) >= row.begin) { slot = next + 1u64; }
            next += 1u64;
        }
        next = slot;
        while (next < slot + row.width) {
            unsafe_position<i64>(tile_piece<i64>(plane, next)) = row.end;
            next += 1u64;
        }
        if (row.bytes == 4) { placed.narrow = max(used, next); }
        else { placed.wide = max(used, next); }
        if (publish) {
            TileKey first = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.storage.data, row.first));
            u32 shift = row.bytes == 4 ? 2 : 3;
            BuiltinScalar unit = row.bytes == 8 ? BuiltinScalar::U64 : BuiltinScalar::U32;
            u64 member = 0u64;
            while (member < row.count) {
                TileKey key = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.storage.data, row.first + member));
                tile_publish_word(output, key, unit, slot + u64((key.byte - first.byte) >> shift), wide, plan.cells);
                member += 1u64;
            }
        }
        index += 1u64;
    }
    u64 count = publish ? tile_order_output(Span(output.data, output.count, size_of<TilePlacedWord>()), order) : 0u64;
    release_reads(wide_plane);
    release_reads(narrow_order);
    return TileLayoutResult(placed, output.data, count);
}

TileLayoutResult impl_place_tile(TileLayoutInput input, Host ir) on cpu
    requires nonzero(ir.inspect) {
    bool wide = input.wide != 0;
    u64 count = input.use_count;
    ReadList empty = ReadList(ReadStorage(address(),0u64),0u64);
    ReadList cell_rows = wide ? tile_describe_cells(input.tiles,ir) : empty;
    Span cells = Span(cell_rows.storage.data,cell_rows.count,size_of<TileCellRow>());
    if (wide) { count = tile_join_uses(input.uses,count,cells); }
    TilePlan plan = TilePlan(empty, empty, cells, input.publication_phases);
    u64 index = 0u64;
    while (index < input.groups.count) {
        TileGroup group = unsafe_position<TileGroup>(tile_span_at(input.groups, index));
        tile_collect_group(plan, group, 4, input.uses, count, wide);
        if (wide) { tile_collect_group(plan, group, 8, input.uses, count, true); }
        index += 1u64;
    }
    index = 0u64;
    while (index < count) {
        TileUse item = unsafe_position<TileUse>(tile_piece<TileUse>(input.uses, index));
        if (item.end >= i64(0)) {
            u64 first = plan.members.count;
            tile_push<TileKey>(plan.members, item.key);
            tile_make_row(plan, first, item.end, wide);
        }
        index += 1u64;
    }
    TileLayoutResult result = tile_place_rows(plan, wide, input.publish != 0);
    release_reads(plan.rows.storage);
    release_reads(plan.members.storage);
    release_reads(cell_rows.storage);
    return result;
}

extern "C" StageTileLayoutResult impl_place_stage_tile_layout(Span code, StorageHost source, u32 wide, u32 publish) on cpu
    requires nonzero(source.fields.inspect) {
    ReadStorage phases = ReadStorage(address(), 0u64);
    reserve_reads(phases, source.tiles.count, size_of<i64>(), 0);
    usize index = 0u64;
    while (index < source.tiles.count) {
        unsafe_position<i64>(tile_piece<i64>(phases.data, index)) = i64(-1);
        index += 1u64;
    }
    TileUsageResult usage = impl_collect_tile_usage(TileUsageInput(code, source, phases.data, i64(0)));
    TileInputFragments inputs = (publish != 0 && usage.count != 0u64)
        ? tile_input_words(source.tiles, source.fields, Span(usage.uses, usage.count, size_of<TileUse>()))
        : TileInputFragments(address(), 0u64);
    TileLayoutResult layout = impl_place_tile(TileLayoutInput(
        source.tiles,
        Span(usage.storage.groups, usage.storage.group_count, size_of<TileGroup>()),
        Span(phases.data, source.tiles.count, size_of<i64>()),
        usage.uses, usage.count, wide, publish
    ), source.fields);
    release_tile_groups(usage.storage.groups);
    release_reads(phases);
    return StageTileLayoutResult(layout.extents, layout.words, layout.count, inputs, usage.uses, usage.count);
}

extern "C" void impl_release_placed_words(address words) on cpu { free_bytes(words); }
