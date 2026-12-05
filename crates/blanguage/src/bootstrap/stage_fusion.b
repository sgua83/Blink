module bootstrap.stage_fusion;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import bootstrap.ir_tiles;
import codec.ir_dataflow;
import bootstrap.names;
import bootstrap.ordered_tree;
import codec.builtin_type;
import codec.type_layout;

extern "C" void abort() on cpu from "ucrtbase.dll";

u64 binding_at(address data, u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(data) + index * 8u64));
}

extern "C" u64 merge_bindings(address output, u64 left_count, BindingSpan right) on cpu {
    u64 left_at = left_count;
    u64 right_at = right.count;
    u64 write_at = left_count + right.count;
    while (left_at != 0u64 && right_at != 0u64) {
        u64 left = binding_at(output, left_at - 1u64);
        u64 next = binding_at(right.data, right_at - 1u64);
        u64 binding = left;
        if (left >= next) { left_at -= 1u64; }
        if (left <= next) { right_at -= 1u64; binding = next; }
        write_at -= 1u64;
        unsafe_position<u64>(unsafe_address(address_bits(output) + write_at * 8u64)) = binding;
    }
    while (right_at != 0u64) {
        right_at -= 1u64;
        write_at -= 1u64;
        unsafe_position<u64>(unsafe_address(address_bits(output) + write_at * 8u64)) =
            binding_at(right.data, right_at);
    }
    while (left_at != 0u64 && write_at != left_at) {
        left_at -= 1u64;
        write_at -= 1u64;
        unsafe_position<u64>(unsafe_address(address_bits(output) + write_at * 8u64)) =
            binding_at(output, left_at);
    }
    return write_at - left_at;
}

struct TilePlacement { i64 begin; i64 end; u64 first; u64 count; u64 width; u32 bytes; };
struct TileBuffer { address data; u64 count; u64 capacity; };
struct TileCell { u32 byte; u32 bytes; };
struct TileCellRow { TileKey key; TileCell cell; u64 ordinal; };
struct TilePlan { TileBuffer rows; TileBuffer members; Span cells; Span publication_phases; };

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

extern "C" TileUsageResult collect_tile_usage(TileUsageInput input, TileUsageOutput output) on cpu
    requires nonzero(input.source.fields.inspect)
    requires nonzero(input.layout.reserve_groups) requires nonzero(output.reserve) {
    OrderedTree tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    address owner = address_of(tree);
    StorageFacts storage = storage_facts(input.code, input.source, input.first_phase,
        StorageOutput(owner, c_function(record_tile_read), input.layout));
    address words = output.reserve(output.context, tree.count);
    usize row = ordered_tree_first(tree, size_of<TileReadNode>());
    usize index = 0u64;
    while (row != 0u64) {
        unsafe_position<TileUse>(tile_piece<TileUse>(words, index)) =
            unsafe_position<TileReadNode>(tile_piece<TileReadNode>(tree.records, row - 1u64)).usage;
        row = ordered_tree_next(tree, size_of<TileReadNode>(), row);
        index += 1u64;
    }
    fact_tree_clear(owner);
    return TileUsageResult(storage, index);
}

void tile_push<T>(inout TileBuffer buffer, TileScratch bank, T value, TileLayoutHost host) on cpu
    requires nonzero(host.reserve) {
    if (buffer.count == buffer.capacity) {
        u64 capacity = max(8u64, buffer.capacity * 2u64);
        buffer.data = host.reserve(host.context, bank, capacity * (size_of<T>() / 8u64));
        buffer.capacity = capacity;
    }
    unsafe_position<T>(tile_piece<T>(buffer.data, buffer.count)) = value;
    buffer.count += 1u64;
}

extern "C" bool tile_cell_before(address left, address right, address context) on cpu {
    TileCellRow a = unsafe_position<TileCellRow>(left);
    TileCellRow b = unsafe_position<TileCellRow>(right);
    if (tile_key_less(a.key, b.key)) { return true; }
    if (tile_key_less(b.key, a.key)) { return false; }
    return a.ordinal < b.ordinal;
}

Span tile_describe_cells(Span tiles, TileLayoutHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.reserve) {
    TileBuffer cells = TileBuffer(address(), 0u64, 0u64);
    u64 index = 0u64;
    while (index < tiles.count) {
        View tile = host.ir.inspect(Node(span_item_at(tiles, index), N_TILE));
        TileKey origin = tile_key_for_view(tile, index, 0);
        u64 component = 0u64;
        while (component < tile.first.count) {
            View field = host.ir.inspect(Node(span_item_at(tile.first, component), N_COMPONENT));
            u32 low = (origin.byte + u32(field.a)) & 0xfffffffc;
            u32 bytes = field.b == 8u64 ? 8 : 4;
            TileCellRow row = TileCellRow(
                TileKey(origin.storage, origin.owner, low), TileCell(low, bytes), cells.count);
            tile_push<TileCellRow>(cells, TileScratch::Cells, row, host);
            if (bytes == 8) {
                row.key.byte += 4;
                row.ordinal = cells.count;
                tile_push<TileCellRow>(cells, TileScratch::Cells, row, host);
            }
            component += 1u64;
        }
        index += 1u64;
    }
    // Move the complete five-word record. The comparison reads the original key and ordinal.
    sort_rows<array<u64,5>>(cells.data, cells.count, address(), c_function(tile_cell_before));
    // Overlapping tile views retain the latest description of the same key.
    u64 kept = 0u64;
    index = 0u64;
    while (index < cells.count) {
        TileCellRow row = unsafe_position<TileCellRow>(tile_piece<TileCellRow>(cells.data, index));
        if (kept == 0u64 || tile_key_less(
                unsafe_position<TileCellRow>(tile_piece<TileCellRow>(cells.data, kept - 1u64)).key, row.key)) {
            kept += 1u64;
        }
        unsafe_position<TileCellRow>(tile_piece<TileCellRow>(cells.data, kept - 1u64)) = row;
        index += 1u64;
    }
    return Span(cells.data, kept, size_of<TileCellRow>());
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
    i64 phase = unsafe_position<i64>(span_item_at(publication_phases, key.owner));
    // A placed publication has its original defining step in this Stage.
    if (phase < i64(0)) { abort(); }
    return phase;
}

void tile_make_row(inout TilePlan plan, u64 first, i64 end, bool wide, TileLayoutHost host) on cpu
    requires nonzero(host.reserve) {
    TileKey low = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.data, first));
    TileKey high = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.data, plan.members.count - 1u64));
    u32 bytes = wide ? tile_cell(plan.cells, low).bytes : 4;
    u32 shift = bytes == 4 ? 2 : 3;
    u64 width = u64((high.byte - low.byte) >> shift) + 1u64;
    TilePlacement row = TilePlacement(tile_begin(low, plan.publication_phases), end, first, plan.members.count - first, width, bytes);
    tile_push<TilePlacement>(plan.rows, TileScratch::Rows, row, host);
}

void tile_collect_group(inout TilePlan plan, TileGroup group, u32 bytes, address uses, u64 count,
    bool wide, TileLayoutHost host) on cpu
    requires nonzero(host.reserve) {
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
                    tile_piece<TileKey>(plan.members.data, plan.members.count - 1u64)).byte != key.byte) {
                tile_push<TileKey>(plan.members, TileScratch::Members, key, host);
                end = max(end, tile_take_use(uses, count, key));
            }
        }
        word += 1;
    }
    if (plan.members.count != first) { tile_make_row(plan, first, end, wide, host); }
}

extern "C" bool tile_row_before(address left, address right, address context) on cpu {
    TilePlan plan = unsafe_position<TilePlan>(context);
    TilePlacement a = unsafe_position<TilePlacement>(
        tile_piece<TilePlacement>(plan.rows.data, unsafe_position<u64>(left)));
    TilePlacement b = unsafe_position<TilePlacement>(
        tile_piece<TilePlacement>(plan.rows.data, unsafe_position<u64>(right)));
    address members = plan.members.data;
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

void tile_write_word(inout Span output, TilePlacedWord word) on cpu {
    unsafe_position<TilePlacedWord>(tile_piece<TilePlacedWord>(output.data, output.count)) = word;
    output.count += 1u64;
}

void tile_publish_word(inout Span output, TileKey key, BuiltinScalar unit, u64 slot, bool wide, Span cells) on cpu {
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

TileLayoutResult tile_place_rows(TilePlan plan, bool wide, bool publish, TileLayoutHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.words) {
    TileExtents capacity = TileExtents(0u64, 0u64);
    u64 index = 0u64;
    while (index < plan.rows.count) {
        TilePlacement row = unsafe_position<TilePlacement>(tile_piece<TilePlacement>(plan.rows.data, index));
        if (row.bytes == 4) { capacity.narrow += row.width; }
        else { capacity.wide += row.width; }
        index += 1u64;
    }
    u64 word_capacity = publish ? plan.members.count * (wide ? 2u64 : 1u64) : 0u64;
    // The order and narrow plane storage are dead before the final output permutation.
    address order = host.reserve(host.context, TileScratch::Narrow, max(plan.rows.count + capacity.narrow, word_capacity));
    address narrow = tile_piece<i64>(order, plan.rows.count);
    address large = host.reserve(host.context, TileScratch::Wide, capacity.wide);
    Span output = Span(publish ? host.words(host.context, word_capacity) : address(), 0u64, size_of<TilePlacedWord>());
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
        TilePlacement row = unsafe_position<TilePlacement>(tile_piece<TilePlacement>(plan.rows.data, ordinal));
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
            TileKey first = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.data, row.first));
            u32 shift = row.bytes == 4 ? 2 : 3;
            BuiltinScalar unit = row.bytes == 8 ? BuiltinScalar::U64 : BuiltinScalar::U32;
            u64 member = 0u64;
            while (member < row.count) {
                TileKey key = unsafe_position<TileKey>(tile_piece<TileKey>(plan.members.data, row.first + member));
                tile_publish_word(output, key, unit, slot + u64((key.byte - first.byte) >> shift), wide, plan.cells);
                member += 1u64;
            }
        }
        index += 1u64;
    }
    return TileLayoutResult(placed, publish ? tile_order_output(output, order) : 0u64);
}

extern "C" TileLayoutResult place_tile(TileLayoutInput input, TileLayoutHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.reserve)
    requires nonzero(host.words) {
    bool wide = input.wide != 0;
    u64 count = input.use_count;
    Span cells = Span(address(), 0u64, 0u64);
    if (wide) {
        cells = tile_describe_cells(input.tiles, host);
        count = tile_join_uses(input.uses, count, cells);
    }
    TileBuffer empty = TileBuffer(address(), 0u64, 0u64);
    TilePlan plan = TilePlan(empty, empty, cells, input.publication_phases);
    u64 index = 0u64;
    while (index < input.groups.count) {
        TileGroup group = unsafe_position<TileGroup>(span_item_at(input.groups, index));
        tile_collect_group(plan, group, 4, input.uses, count, wide, host);
        if (wide) { tile_collect_group(plan, group, 8, input.uses, count, true, host); }
        index += 1u64;
    }
    index = 0u64;
    while (index < count) {
        TileUse item = unsafe_position<TileUse>(tile_piece<TileUse>(input.uses, index));
        if (item.end >= i64(0)) {
            u64 first = plan.members.count;
            tile_push<TileKey>(plan.members, TileScratch::Members, item.key, host);
            tile_make_row(plan, first, item.end, wide, host);
        }
        index += 1u64;
    }
    return tile_place_rows(plan, wide, input.publish != 0, host);
}


bool overwrites_stage_guarantee(address writes, StageGuarantee guarantee, GuaranteeHost host) on cpu
    requires nonzero(host.seek) requires nonzero(host.next) {
    WriteEnd write = host.seek(writes, guarantee.binding, guarantee.end);
    while (write.present != 0) {
        if (u64(write.end) > guarantee.start) { return true; }
        write = host.next(writes);
    }
    return false;
}

u64 retain_guarantee_kind(address writes, GuaranteeKind kind, u64 count, GuaranteeHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.swap_slots)
    requires nonzero(host.seek) requires nonzero(host.next) {
    u64 retained = 0u64;
    u64 index = 0u64;
    while (index < count) {
        let guarantee = host.field(host.context, kind, index);
        if (!overwrites_stage_guarantee(writes, guarantee, host)) {
            if (index != retained) { host.swap_slots(host.context, kind, index, retained); }
            retained += 1u64;
        }
        index += 1u64;
    }
    return retained;
}

extern "C" GuaranteeCounts retain_stage_guarantees(address writes, GuaranteeCounts counts, GuaranteeHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.swap_slots)
    requires nonzero(host.seek) requires nonzero(host.next) {
    let prefix = retain_guarantee_kind(writes, GuaranteeKind::Prefix, counts.prefix, host);
    let element = retain_guarantee_kind(writes, GuaranteeKind::Element, counts.element, host);
    return GuaranteeCounts(prefix, element);
}

address local_value_at(address values, u64 index) on cpu {
    return unsafe_address(address_bits(values) + index * size_of<LocalValue>());
}

u64 intersect_local_values(address left, u64 left_count,
    address right, u64 right_count) on cpu {
    u64 kept = 0u64;
    u64 a = 0u64;
    u64 b = 0u64;
    while (a < left_count && b < right_count) {
        LocalValue lhs = unsafe_position<LocalValue>(local_value_at(left, a));
        LocalValue rhs = unsafe_position<LocalValue>(local_value_at(right, b));
        if (lhs.slot == rhs.slot && lhs.value == rhs.value) {
            unsafe_position<LocalValue>(local_value_at(left, kept)) = lhs;
            kept += 1u64;
        }
        if (lhs.slot <= rhs.slot) { a += 1u64; }
        if (rhs.slot <= lhs.slot) { b += 1u64; }
    }
    return kept;
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

address span_item_at(Span code,u64 index) on cpu {
    return unsafe_address(address_bits(code.data)+index*u64(code.stride));
}



VfRows vf_empty_rows() on cpu {
    return VfRows(0u64,0u64,0u64);
}

address vf_rows_at(address values,VfRegMap map) on cpu {
    if(map==VfRegMap::Aliases){return address_of(unsafe_position<VfRegisters>(values).aliases);}
    return address_of(unsafe_position<VfRegisters>(values).locals);
}

address vf_row(VfRows rows,u64 index) on cpu {
    return unsafe_address(rows.data+index*size_of<LocalValue>());
}

u64 vf_lower(VfRows rows,u64 slot) on cpu {
    u64 start=0u64;
    u64 end=rows.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        if(unsafe_position<LocalValue>(vf_row(rows,middle)).slot<slot){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

void vf_reserve(inout VfRows rows,u64 required,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    if(required>rows.capacity){
        u64 capacity=rows.capacity==0u64 ? 4u64 : rows.capacity*2u64;
        if(capacity<required){capacity=required;}
        rows.data=address_bits(resize(unsafe_address(rows.data),rows.capacity,capacity));
        rows.capacity=capacity;
    }
}

void vf_release(VfRows rows,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    if(rows.capacity!=0u64){resize(unsafe_address(rows.data),rows.capacity,0u64);}
}

void vf_move_rows(address target,address source,VfRegMap map,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    address dest=vf_rows_at(target,map);
    address origin=vf_rows_at(source,map);
    vf_release(unsafe_position<VfRows>(dest),resize);
    unsafe_position<VfRows>(dest)=unsafe_position<VfRows>(origin);
    unsafe_position<VfRows>(origin)=vf_empty_rows();
}

VfRows vf_copy_rows(VfRows original,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    VfRows copy=vf_empty_rows();
    vf_reserve(copy,original.count,resize);
    u64 index=0u64;
    while(index<original.count){
        unsafe_position<LocalValue>(vf_row(copy,index))=unsafe_position<LocalValue>(vf_row(original,index));
        index+=1u64;
    }
    copy.count=original.count;
    return copy;
}

extern "C" void value_release_registers(address values,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    VfRegisters registers=unsafe_position<VfRegisters>(values);
    vf_release(registers.aliases,resize);
    vf_release(registers.locals,resize);
}

void vf_merge_aliases(address target,address source,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    VfRows left=unsafe_position<VfRegisters>(target).aliases;
    VfRows right=unsafe_position<VfRegisters>(source).aliases;
    if(right.count==0u64){return;}
    u64 size=left.count+right.count;
    vf_reserve(left,size,resize);
    u64 a=left.count;
    u64 b=right.count;
    u64 at=size;
    // Retain RHS bindings on duplicate keys, as for the original extend.
    while(b!=0u64){
        LocalValue right_row=unsafe_position<LocalValue>(vf_row(right,b-1u64));
        while(a!=0u64 && unsafe_position<LocalValue>(vf_row(left,a-1u64)).slot>right_row.slot){
            a-=1u64;
            at-=1u64;
            unsafe_position<LocalValue>(vf_row(left,at))=unsafe_position<LocalValue>(vf_row(left,a));
        }
        if(a!=0u64 && unsafe_position<LocalValue>(vf_row(left,a-1u64)).slot==right_row.slot){a-=1u64;}
        b-=1u64;
        at-=1u64;
        unsafe_position<LocalValue>(vf_row(left,at))=right_row;
    }
    u64 size_out=a+size-at;
    while(at<size){
        unsafe_position<LocalValue>(vf_row(left,a))=unsafe_position<LocalValue>(vf_row(left,at));
        a+=1u64;
        at+=1u64;
    }
    left.count=size_out;
    unsafe_position<VfRegisters>(target).aliases=left;
}

VfOptional vf_get(address values,VfRegMap map,u64 slot) on cpu {
    VfRows rows=unsafe_position<VfRows>(vf_rows_at(values,map));
    u64 index=vf_lower(rows,slot);
    if(index<rows.count){
        LocalValue row=unsafe_position<LocalValue>(vf_row(rows,index));
        if(row.slot==slot){return VfOptional(row.value,1);}
    }
    return VfOptional(0u64,0);
}

void vf_put(address values,VfRegMap map,u64 slot,u64 value,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    address state=vf_rows_at(values,map);
    VfRows rows=unsafe_position<VfRows>(state);
    u64 index=vf_lower(rows,slot);
    if(index==rows.count || unsafe_position<LocalValue>(vf_row(rows,index)).slot!=slot){
        vf_reserve(rows,rows.count+1u64,resize);
        u64 move=rows.count;
        while(move>index){
            unsafe_position<LocalValue>(vf_row(rows,move))=unsafe_position<LocalValue>(vf_row(rows,move-1u64));
            move-=1u64;
        }
        rows.count+=1u64;
        unsafe_position<VfRows>(state)=rows;
    }
    unsafe_position<LocalValue>(vf_row(rows,index))=LocalValue(slot,value);
}

void vf_remove_range(address values,u64 start,u64 end) on cpu {
    VfRows rows=unsafe_position<VfRegisters>(values).locals;
    u64 write=vf_lower(rows,start);
    u64 read=vf_lower(rows,end);
    if(write==read){return;}
    while(read<rows.count){
        unsafe_position<LocalValue>(vf_row(rows,write))=unsafe_position<LocalValue>(vf_row(rows,read));
        write+=1u64;
        read+=1u64;
    }
    unsafe_position<VfRegisters>(values).locals.count=write;
}

extern "C" void vf_remove_local(address values,usize slot) on cpu {
    vf_remove_range(values,slot,slot+1u64);
}

extern "C" u64 value_root(address values,u64 reg) on cpu {
    u64 result=reg;
    VfOptional next=vf_get(values,VfRegMap::Aliases,result);
    while(next.present!=0){result=next.value;next=vf_get(values,VfRegMap::Aliases,result);}
    return result;
}

extern "C" void value_rebind_roots(address registers,RewriteSpan roots) on cpu {
    if(unsafe_position<VfRegisters>(registers).aliases.count==0u64){return;}
    u64 index=0u64;
    while(index<roots.count){
        address field=unsafe_address(address_bits(roots.data)+index*roots.stride);
        unsafe_position<usize>(field)=value_root(registers,unsafe_position<usize>(field));
        index+=1u64;
    }
}

struct VfPath { VfRows rows; u32 reached; };
struct VfFlow { VfPath next; VfPath exits; };

VfPath vf_no_path() on cpu { return VfPath(vf_empty_rows(),0); }

VfPath vf_snapshot(address values,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    VfRows original=unsafe_position<VfRegisters>(values).locals;
    VfRows rows=vf_empty_rows();
    vf_reserve(rows,original.count,resize);
    u64 index=0u64;
    while(index<original.count){
        LocalValue row=unsafe_position<LocalValue>(vf_row(original,index));
        unsafe_position<LocalValue>(vf_row(rows,index))=LocalValue(row.slot,value_root(values,row.value));
        index+=1u64;
    }
    rows.count=original.count;
    return VfPath(rows,1);
}


struct VfMemoryEntry { u64 binding; u64 index; u32 word; u32 has_origin; u64 value; };

struct VfValues { VfRegisters registers; VfRows memory; };

address vf_registers(address values) on cpu {
    return address_of(unsafe_position<VfValues>(values).registers);
}

address vf_memory_rows(address values) on cpu {
    return address_of(unsafe_position<VfValues>(values).memory);
}

address vf_memory_row(VfRows rows,u64 index,u64 stride) on cpu {
    return unsafe_address(rows.data+index*stride);
}

u64 vf_memory_lower(VfRows rows,u64 binding,u64 index,u32 word,u64 stride) on cpu {
    u64 start=0u64;
    u64 end=rows.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        VfMemoryEntry row=unsafe_position<VfMemoryEntry>(vf_memory_row(rows,middle,stride));
        bool before=row.binding<binding || (row.binding==binding &&
            (row.index<index || (row.index==index && row.word<word)));
        if(before){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

void vf_clear_memory(address state,VfMemoryHost memory) on cpu
    requires nonzero(memory.drop_origin) {
    VfRows rows=unsafe_position<VfRows>(state);
    u64 index=0u64;
    while(index<rows.count){
        address row=vf_memory_row(rows,index,memory.stride);
        if(unsafe_position<VfMemoryEntry>(row).has_origin!=0){memory.drop_origin(row);}
        index+=1u64;
    }
    unsafe_position<VfRows>(state).count=0u64;
}

extern "C" void value_release_memory(address state,VfMemoryHost memory) on cpu
    requires nonzero(memory.resize) requires nonzero(memory.drop_origin) {
    vf_clear_memory(state,memory);
    vf_release(unsafe_position<VfRows>(state),memory.resize);
}

void vf_copy_memory(address target,address source,VfMemoryHost memory) on cpu
    requires nonzero(memory.resize) requires nonzero(memory.copy_origin) {
    VfRows original=unsafe_position<VfRows>(source);
    VfRows rows=vf_empty_rows();
    vf_reserve(rows,original.count,memory.resize);
    u64 index=0u64;
    while(index<original.count){
        address src=vf_memory_row(original,index,memory.stride);
        address dst=vf_memory_row(rows,index,memory.stride);
        VfMemoryEntry entry=unsafe_position<VfMemoryEntry>(src);
        unsafe_position<VfMemoryEntry>(dst)=entry;
        if(entry.has_origin!=0){memory.copy_origin(dst,src);}
        index+=1u64;
    }
    rows.count=original.count;
    unsafe_position<VfRows>(target)=rows;
}

VfMemory vf_memory_get(address values,u64 binding,u64 index,u32 word,VfMemoryHost memory) on cpu {
    VfRows rows=unsafe_position<VfRows>(vf_memory_rows(values));
    u64 at=vf_memory_lower(rows,binding,index,word,memory.stride);
    if(at<rows.count){
        address element=vf_memory_row(rows,at,memory.stride);
        VfMemoryEntry row=unsafe_position<VfMemoryEntry>(element);
        if(row.binding==binding && row.index==index && row.word==word){
            u64 origin=row.has_origin!=0 ? address_bits(element)+memory.origin_offset : 0u64;
            return VfMemory(row.value,origin,1);
        }
    }
    return VfMemory(0u64,0u64,0);
}

void vf_memory_insert(address values,u64 binding,u64 index,u32 word,u64 value,address instruction,VfMemoryHost memory) on cpu
    requires nonzero(memory.resize) requires nonzero(memory.move_rows) requires nonzero(memory.capture_origin) {
    address state=vf_memory_rows(values);
    VfRows rows=unsafe_position<VfRows>(state);
    u64 at=vf_memory_lower(rows,binding,index,word,memory.stride);
    vf_reserve(rows,rows.count+1u64,memory.resize);
    if(at<rows.count){
        memory.move_rows(vf_memory_row(rows,at+1u64,memory.stride),vf_memory_row(rows,at,memory.stride),rows.count-at);
    }
    address dst=vf_memory_row(rows,at,memory.stride);
    bool written=address_bits(instruction)!=0u64;
    unsafe_position<VfMemoryEntry>(dst)=VfMemoryEntry(binding,index,word,u32(written),value);
    if(written){memory.capture_origin(dst,instruction);}
    rows.count+=1u64;
    unsafe_position<VfRows>(state)=rows;
}

void vf_memory_forget(address values,u64 binding,bool store,u64 index,u32 word,VfMemoryHost memory) on cpu
    requires nonzero(memory.move_rows) requires nonzero(memory.drop_origin) {
    address state=vf_memory_rows(values);
    VfRows rows=unsafe_position<VfRows>(state);
    u64 read=vf_memory_lower(rows,binding,0u64,0,memory.stride);
    u64 write=read;
    // The contiguous binding range is the only range a write can invalidate.
    while(read<rows.count){
        address old=vf_memory_row(rows,read,memory.stride);
        VfMemoryEntry entry=unsafe_position<VfMemoryEntry>(old);
        if(entry.binding!=binding){break;}
        if(store && entry.index==index && entry.word!=word){
            if(write!=read){memory.move_rows(vf_memory_row(rows,write,memory.stride),old,1u64);}
            write+=1u64;
        }else if(entry.has_origin!=0){memory.drop_origin(old);}
        read+=1u64;
    }
    if(write!=read){
        if(read<rows.count){
            memory.move_rows(vf_memory_row(rows,write,memory.stride),vf_memory_row(rows,read,memory.stride),rows.count-read);
        }
        unsafe_position<VfRows>(state).count=rows.count-(read-write);
    }
}

void vf_forget_alias(View alias,address values,bool memory,VfHost host) on cpu
    requires nonzero(host.memory.move_rows) requires nonzero(host.memory.drop_origin) {
    if(alias.tag==ALIAS_LOCAL){vf_remove_range(vf_registers(values),alias.a,alias.a+alias.b);}
    else if(memory){vf_memory_forget(values,alias.a,false,0u64,0,host.memory);}
}
void vf_forget_indexed(View indexed,address values,bool memory,VfHost host) on cpu
    requires nonzero(host.values.inspect)
    requires nonzero(host.memory.move_rows) requires nonzero(host.memory.drop_origin) {
    if(indexed.tag==INDEXED_DATA && memory){
        vf_memory_forget(values,indexed.a,false,0u64,0,host.memory);
    }else if(indexed.tag==INDEXED_POINTER){
        usize index=0u64;
        while(index<indexed.second.count){
            View alias=host.values.inspect(Node(span_item_at(indexed.second,index),N_MEMORY_ALIAS));
            vf_forget_alias(alias,values,memory,host);
            index+=1u64;
        }
    }
}
void vf_forget_call(Node source,address values,VfHost host) on cpu
    requires nonzero(host.values.inspect)
    requires nonzero(host.memory.move_rows) requires nonzero(host.memory.drop_origin) {
    Host ir=host.values;
    View call=ir.inspect(source);
    usize index=0u64;
    while(index<call.first.count){
        View argument=ir.inspect(Node(span_item_at(call.first,index),N_ARGUMENT));
        if(argument.tag==ARGUMENT_REFERENCE && accessed(argument.a,1)){
            View reference=ir.inspect(argument.left);
            View storage=ir.inspect(reference.left);
            if(storage.tag==STORAGE_INDEXED){
                View indexed=ir.inspect(storage.left);
                if(indexed.tag==INDEXED_POINTER){vf_forget_indexed(indexed,values,true,host);}
                else{vf_clear_memory(vf_memory_rows(values),host.memory);}
            }else{
                vf_remove_range(vf_registers(values),storage.a,storage.a+storage.b);
            }
        }
        index+=1u64;
    }
    index=0u64;
    while(index<call.second.count){
        View effect=ir.inspect(Node(span_item_at(call.second,index),N_MEMORY_EFFECT));
        if(accessed(effect.a,1)){vf_forget_alias(ir.inspect(effect.left),values,true,host);}
        index+=1u64;
    }
}
void vf_merge(inout VfPath left,VfPath right,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    if(right.reached!=0){
        if(left.reached==0){left=right;}
        else{
            left.rows.count=intersect_local_values(unsafe_address(left.rows.data),left.rows.count,unsafe_address(right.rows.data),right.rows.count);
            vf_release(right.rows,resize);
        }
    }
}

bool vf_resume(address values,inout VfFlow flow,VfFlow step,VfHost host,bool keep_exits) on cpu
    requires nonzero(host.resize_rows) requires nonzero(host.memory.drop_origin) {
    if(keep_exits){vf_merge(flow.exits,step.exits,host.resize_rows);}
    else{vf_release(step.exits.rows,host.resize_rows);}
    address local=vf_rows_at(vf_registers(values),VfRegMap::Locals);
    bool continuing=step.next.reached!=0;
    vf_release(unsafe_position<VfRows>(local),host.resize_rows);
    unsafe_position<VfRows>(local)=step.next.rows;
    vf_clear_memory(vf_memory_rows(values),host.memory);
    return continuing;
}

VfValues vf_empty_values() on cpu {
    return VfValues(VfRegisters(vf_empty_rows(),vf_empty_rows()),vf_empty_rows());
}

VfValues vf_fork_values(address values,VfHost host) on cpu
    requires nonzero(host.resize_rows) requires nonzero(host.memory.resize) requires nonzero(host.memory.copy_origin) {
    VfRegisters original=unsafe_position<VfRegisters>(vf_registers(values));
    VfRows aliases=vf_copy_rows(original.aliases,host.resize_rows);
    VfRows locals=vf_copy_rows(original.locals,host.resize_rows);
    VfValues child=VfValues(VfRegisters(aliases,locals),vf_empty_rows());
    vf_copy_memory(vf_memory_rows(address_of(child)),vf_memory_rows(values),host.memory);
    return child;
}

VfValues vf_take_values(address values) on cpu {
    VfValues child=unsafe_position<VfValues>(values);
    unsafe_position<VfValues>(values)=vf_empty_values();
    return child;
}

void vf_release_values(address values,VfHost host) on cpu
    requires nonzero(host.resize_rows) requires nonzero(host.memory.resize) requires nonzero(host.memory.drop_origin) {
    value_release_registers(vf_registers(values),host.resize_rows);
    value_release_memory(vf_memory_rows(values),host.memory);
}

struct VfExpressionEntry {
    VfExpression key;
    u64 arguments;
    u64 hash;
    u64 next;
    u64 result;
};
struct VfExpressionMark { u64 entries; u64 arguments; };

address vf_word(u64 base,u64 index) on cpu {
    return unsafe_address(base+index*size_of<u64>());
}

address vf_expression_entry(VfRows entries,u64 index) on cpu {
    return unsafe_address(entries.data+index*size_of<VfExpressionEntry>());
}

u64 vf_hash_word(u64 hash,u64 word) on cpu {
    u64 mixed=(hash ^ word)*1099511628211u64;
    return mixed ^ (mixed >> 32u64);
}

u64 vf_expression_hash(VfExpression key,u64 arguments) on cpu {
    u64 hash=vf_hash_word(14695981039346656037u64,(u64(key.kind)<<32u64)|u64(key.operation));
    hash=vf_hash_word(hash,key.first);
    hash=vf_hash_word(hash,key.second);
    hash=vf_hash_word(hash,key.third);
    hash=vf_hash_word(hash,key.count);
    u64 index=0u64;
    while(index<key.count){
        hash=vf_hash_word(hash,unsafe_position<u64>(vf_word(arguments,index)));
        index+=1u64;
    }
    return hash;
}

bool vf_same_expression(VfExpression left,VfExpression right,u64 stored,u64 input) on cpu {
    if(left.kind!=right.kind || left.operation!=right.operation || left.first!=right.first ||
        left.second!=right.second || left.third!=right.third || left.count!=right.count){return false;}
    u64 index=0u64;
    while(index<left.count){
        if(unsafe_position<u64>(vf_word(stored,index))!=unsafe_position<u64>(vf_word(input,index))){return false;}
        index+=1u64;
    }
    return true;
}

address vf_expression_bucket(VfRows buckets,u64 hash) on cpu {
    return vf_word(buckets.data,hash & (buckets.count-1u64));
}

void vf_grow_expressions(inout VfExpressions table,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    u64 count=table.buckets.count==0u64 ? 8u64 : table.buckets.count*2u64;
    vf_reserve(table.buckets,count,resize);
    table.buckets.count=count;
    u64 index=0u64;
    while(index<count){unsafe_position<u64>(vf_word(table.buckets.data,index))=0u64;index+=1u64;}
    index=0u64;
    // Insertion order keeps each bucket newest-first for lexical rollback.
    while(index<table.entries.count){
        address entry=vf_expression_entry(table.entries,index);
        address bucket=vf_expression_bucket(table.buckets,unsafe_position<VfExpressionEntry>(entry).hash);
        unsafe_position<VfExpressionEntry>(entry).next=unsafe_position<u64>(bucket);
        unsafe_position<u64>(bucket)=index+1u64;
        index+=1u64;
    }
}

VfOptional vf_expression(address state,VfExpression key,u64 arguments,u64 result,
    cfn<address,address,u64,u64> resize) on cpu requires nonzero(resize) {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    u64 hash=vf_expression_hash(key,arguments);
    if(table.buckets.count!=0u64){
        u64 next=unsafe_position<u64>(vf_expression_bucket(table.buckets,hash));
        while(next!=0u64){
            VfExpressionEntry entry=unsafe_position<VfExpressionEntry>(vf_expression_entry(table.entries,next-1u64));
            if(entry.hash==hash && vf_same_expression(entry.key,key,address_bits(vf_word(table.arguments.data,entry.arguments)),arguments)){
                return VfOptional(entry.result,1);
            }
            next=entry.next;
        }
    }
    if(table.entries.count==table.buckets.count){vf_grow_expressions(table,resize);}
    u64 start=table.arguments.count;
    vf_reserve(table.arguments,start+key.count,resize);
    u64 index=0u64;
    while(index<key.count){
        unsafe_position<u64>(vf_word(table.arguments.data,start+index))=unsafe_position<u64>(vf_word(arguments,index));
        index+=1u64;
    }
    table.arguments.count=start+key.count;
    vf_reserve(table.entries,(table.entries.count+1u64)*(size_of<VfExpressionEntry>()/size_of<u64>()),resize);
    address bucket=vf_expression_bucket(table.buckets,hash);
    unsafe_position<VfExpressionEntry>(vf_expression_entry(table.entries,table.entries.count))=
        VfExpressionEntry(key,start,hash,unsafe_position<u64>(bucket),result);
    table.entries.count+=1u64;
    unsafe_position<u64>(bucket)=table.entries.count;
    unsafe_position<VfExpressions>(state)=table;
    return VfOptional(0u64,0);
}

VfExpressionMark vf_mark_expressions(address state) on cpu {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    return VfExpressionMark(table.entries.count,table.arguments.count);
}

void vf_rewind_expressions(address state,VfExpressionMark mark) on cpu {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    while(table.entries.count>mark.entries){
        table.entries.count-=1u64;
        VfExpressionEntry entry=unsafe_position<VfExpressionEntry>(vf_expression_entry(table.entries,table.entries.count));
        unsafe_position<u64>(vf_expression_bucket(table.buckets,entry.hash))=entry.next;
    }
    table.arguments.count=mark.arguments;
    unsafe_position<VfExpressions>(state)=table;
}

extern "C" void value_release_expressions(address state,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    vf_release(table.entries,resize);
    vf_release(table.arguments,resize);
    vf_release(table.buckets,resize);
}

struct VfDivisionEntry { u64 source; u64 kind; u64 divisor; VfDivision value; };

address vf_division_entry(VfRows table,u64 index) on cpu {
    return unsafe_address(table.data+index*size_of<VfDivisionEntry>());
}

u64 vf_division_lower(VfRows table,u64 source,u64 kind,u64 divisor) on cpu {
    u64 start=0u64;
    u64 end=table.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        VfDivisionEntry entry=unsafe_position<VfDivisionEntry>(vf_division_entry(table,middle));
        bool before=entry.source<source || (entry.source==source &&
            (entry.kind<kind || (entry.kind==kind && entry.divisor<divisor)));
        if(before){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

VfDivision vf_take_division(inout VfRows table,u64 at,u64 source,u64 kind,u64 divisor) on cpu {
    if(at<table.count){
        VfDivisionEntry entry=unsafe_position<VfDivisionEntry>(vf_division_entry(table,at));
        if(entry.source==source && entry.kind==kind && entry.divisor==divisor){
            table.count-=1u64;
            u64 index=at;
            while(index<table.count){
                unsafe_position<VfDivisionEntry>(vf_division_entry(table,index))=
                    unsafe_position<VfDivisionEntry>(vf_division_entry(table,index+1u64));
                index+=1u64;
            }
            return entry.value;
        }
    }
    return VfDivision(0u64,0u64,0u64,0);
}

void vf_insert_division(inout VfRows table,u64 at,VfDivisionEntry entry,
    cfn<address,address,u64,u64> resize) on cpu requires nonzero(resize) {
    vf_reserve(table,(table.count+1u64)*(size_of<VfDivisionEntry>()/size_of<u64>()),resize);
    u64 index=table.count;
    while(index>at){
        unsafe_position<VfDivisionEntry>(vf_division_entry(table,index))=
            unsafe_position<VfDivisionEntry>(vf_division_entry(table,index-1u64));
        index-=1u64;
    }
    unsafe_position<VfDivisionEntry>(vf_division_entry(table,at))=entry;
    table.count+=1u64;
}

struct VfOriginHead { u64 result; u32 kind; u32 pending; };
struct VfOriginBook { VfRows order; VfRows facts; };
struct VfOriginOrder { VfRows facts; u64 stride; };

address vf_origin_fact(VfRows facts,u64 ordinal,u64 stride) on cpu {
    return unsafe_address(facts.data+ordinal*stride);
}

address vf_ordered_origin(VfOriginBook book,u64 index,u64 stride) on cpu {
    u64 ordinal=unsafe_position<u64>(vf_word(book.order.data,index));
    return vf_origin_fact(book.facts,ordinal,stride);
}

void vf_note_origin(address state,u64 result,address instruction,VfReuse reuse,VfHost host) on cpu
    requires nonzero(host.scratch) requires nonzero(host.origin.resize) requires nonzero(host.origin.capture) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    u64 ordinal=book.order.count;
    u64 count=ordinal+1u64;
    vf_reserve(book.order,count,host.scratch);
    vf_reserve(book.facts,count,host.origin.resize);
    host.origin.capture(vf_origin_fact(book.facts,ordinal,host.origin.stride),result,instruction,reuse);
    unsafe_position<u64>(vf_word(book.order.data,ordinal))=ordinal;
    book.order.count=count;
    book.facts.count=count;
    unsafe_position<VfOriginBook>(state)=book;
}

extern "C" bool vf_origin_before(address left,address right,address context) on cpu {
    VfOriginOrder order=unsafe_position<VfOriginOrder>(context);
    u64 a=unsafe_position<u64>(left);
    u64 b=unsafe_position<u64>(right);
    u64 x=unsafe_position<VfOriginHead>(vf_origin_fact(order.facts,a,order.stride)).result;
    u64 y=unsafe_position<VfOriginHead>(vf_origin_fact(order.facts,b,order.stride)).result;
    return x<y || (x==y && a<b);
}

extern "C" void value_order_origins(address state,u64 stride) on cpu {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    VfOriginOrder input=VfOriginOrder(book.facts,stride);
    sort_rows<u64>(unsafe_address(book.order.data),book.order.count,address_of(input),c_function(vf_origin_before));
}

u64 vf_origin_lower(VfOriginBook book,u64 result,u64 stride) on cpu {
    u64 start=0u64;
    u64 end=book.order.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        address fact=vf_ordered_origin(book,middle,stride);
        if(unsafe_position<VfOriginHead>(fact).result<result){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

u32 vf_collect_origins(address state,u64 result,VfResultLocation location,u64 stride,VfOriginWriter writer) on cpu
    requires nonzero(writer.collect) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    u64 at=vf_origin_lower(book,result,stride);
    u32 kinds=0;
    while(at<book.order.count){
        address fact=vf_ordered_origin(book,at,stride);
        VfOriginHead head=unsafe_position<VfOriginHead>(fact);
        if(head.result!=result || head.pending==0){break;}
        kinds|=u32(1)<<head.kind;
        writer.collect(writer.sink,fact,location);
        unsafe_position<VfOriginHead>(fact).pending=0;
        book.facts.count-=1u64;
        at+=1u64;
    }
    if(kinds!=0){unsafe_position<VfOriginBook>(state).facts.count=book.facts.count;}
    return kinds;
}

bool vf_retain_origin_block(RewriteSpan code,address state,Host read,RewriteHost write,u64 stride,VfOriginWriter writer) on cpu
    requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.collect) requires nonzero(writer.attach) {
    u64 index=0u64;
    while(index<code.count){
        address inst=unsafe_address(address_bits(code.data)+index*code.stride);
        View value=read.inspect(Node(inst,N_INSTRUCTION));
        OriginResults results=origin_results(value,read);
        u64 at=0u64;
        u32 kinds=0;
        while(at<results.count){
            OriginResult result=next_origin_result(results);
            kinds|=vf_collect_origins(state,result.reg,VfResultLocation(at,results.count,result.role),stride,writer);
            at+=1u64;
        }
        if(kinds!=0){
            if((kinds&1)!=0){writer.attach(writer.sink,inst,VfReuseKind::Expression);}
            if((kinds&2)!=0){writer.attach(writer.sink,inst,VfReuseKind::LocalRead);}
            if((kinds&4)!=0){writer.attach(writer.sink,inst,VfReuseKind::IndexedStoreRead);}
            if((kinds&8)!=0){writer.attach(writer.sink,inst,VfReuseKind::IndexedRead);}
            if(unsafe_position<VfOriginBook>(state).facts.count==0u64){return false;}
        }
        if(value.tag==OP_SCOPE || value.tag==OP_BRANCH || value.tag==OP_LOOP_VALUE){
            RewriteView children=write.inspect(RewriteNode(inst,N_INSTRUCTION));
            if(!vf_retain_origin_block(children.first,state,read,write,stride,writer) ||
               !vf_retain_origin_block(children.second,state,read,write,stride,writer)){return false;}
        }
        index+=1u64;
    }
    return true;
}

extern "C" void value_retain_origins(RewriteSpan code,address state,Host read,RewriteHost write,
    u64 stride,VfOriginWriter writer) on cpu requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.collect) requires nonzero(writer.attach) {
    if(unsafe_position<VfOriginBook>(state).facts.count!=0u64){
        vf_retain_origin_block(code,state,read,write,stride,writer);
    }
}

extern "C" bool value_take_input_origins(address state,u64 result,address sink,VfOriginHost host,
    cfn<void,address,address> accept) on cpu requires nonzero(host.discard) requires nonzero(accept) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    u64 at=vf_origin_lower(book,result,host.stride);
    bool accepted=false;
    while(at<book.order.count){
        address fact=vf_ordered_origin(book,at,host.stride);
        VfOriginHead head=unsafe_position<VfOriginHead>(fact);
        if(head.result!=result || head.pending==0){break;}
        if(head.kind==u32(VfReuseKind::LocalRead)){accept(sink,fact);accepted=true;}
        else{host.discard(fact);}
        unsafe_position<VfOriginHead>(fact).pending=0;
        book.facts.count-=1u64;
        at+=1u64;
    }
    unsafe_position<VfOriginBook>(state).facts.count=book.facts.count;
    return accepted;
}

extern "C" void value_release_origins(address state,cfn<address,address,u64,u64> resize,VfOriginHost host) on cpu
    requires nonzero(resize) requires nonzero(host.resize) requires nonzero(host.discard) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    if(book.facts.count!=0u64){
        u64 ordinal=0u64;
        while(ordinal<book.order.count){
            address fact=vf_origin_fact(book.facts,ordinal,host.stride);
            if(unsafe_position<VfOriginHead>(fact).pending!=0){host.discard(fact);}
            ordinal+=1u64;
        }
    }
    vf_release(book.order,resize);
    vf_release(book.facts,host.resize);
}

VfExpression value_expression(View node,Span registers,Host host) on cpu
    requires nonzero(host.inspect) {
    u32 kind=node.tag;
    if(kind==OP_CONSTANT){return VfExpression(1,u32(node.c),node.b,0u64,0u64,0u64);}
    if(kind==OP_INDEX_VALUE){return VfExpression(2,0,0u64,0u64,0u64,0u64);}
    if(kind==OP_UNIFORM){return VfExpression(3,0,node.b,0u64,0u64,0u64);}
    if(kind==OP_BUFFER_STRIDE){return VfExpression(4,0,node.b,0u64,0u64,0u64);}
    if(kind==OP_UNARY){return VfExpression(5,u32(node.c),node.b,u64(register_scalar(registers,node.a,host)),0u64,0u64);}
    if(kind==OP_BINARY){return VfExpression(6,host.inspect(node.right).tag,node.b,node.c,0u64,0u64);}
    if(kind==OP_CAST){return VfExpression(7,register_scalar(registers,node.a,host),node.b,0u64,0u64,0u64);}
    if(kind==OP_MATH){return VfExpression(8,u32(node.b),0u64,0u64,0u64,node.first.count);}
    if(kind==OP_SELECT_VALUE){return VfExpression(9,0,node.b,node.c,node.d,0u64);}
    return VfExpression(0,0,0u64,0u64,0u64,0u64);
}
enum ValuePending:u32 { None=0; Scope=1; BranchThen=2; BranchElse=3; LoopTest=4; LoopBody=5; };
struct ValueJoin { VfFlow flow; VfValues else_values; VfExpressionMark mark; };
struct ValueFrame {
    address block;
    Span code;
    VfValues values;
    VfFlow flow;
    VfRows divisions;
    VfExpressionMark mark;
    u64 index;
    u64 kept;
    bool keep_expressions;
    bool continuing;
    ValuePending pending;
    ValueJoin join;
};
struct ValueChild { address block; VfValues values; bool keep_expressions; };

address value_frame_at(VfRows storage,usize index) on cpu {
    return unsafe_address(storage.data+index*size_of<ValueFrame>());
}

address value_frame_values(address frame) on cpu {
    return address_of(unsafe_position<ValueFrame>(frame).values);
}

VfRows value_frame_push(VfRows storage,usize index,ValueChild input,address expressions,VfHost host) on cpu
    requires nonzero(host.instruction_span) requires nonzero(host.scratch) {
    VfRows frames=storage;
    vf_reserve(frames,(index+1u64)*(size_of<ValueFrame>()/size_of<u64>()),host.scratch);
    address frame=value_frame_at(frames,index);
    unsafe_position<ValueFrame>(frame)=ValueFrame(input.block,host.instruction_span(input.block),input.values,
        VfFlow(vf_no_path(),vf_no_path()),vf_empty_rows(),vf_mark_expressions(expressions),0u64,0u64,
        input.keep_expressions,true,ValuePending::None,ValueJoin(VfFlow(vf_no_path(),vf_no_path()),vf_empty_values(),VfExpressionMark(0u64,0u64)));
    return frames;
}

bool value_frame_ready(address frame) on cpu {
    return unsafe_position<ValueFrame>(frame).continuing &&
        unsafe_position<ValueFrame>(frame).index<unsafe_position<ValueFrame>(frame).code.count;
}

void value_frame_keep(address frame,VfAction action,VfHost host) on cpu
    requires nonzero(host.swap_instructions) {
    if(action!=VfAction::Discard){
        usize kept=unsafe_position<ValueFrame>(frame).kept;
        usize index=unsafe_position<ValueFrame>(frame).index;
        if(kept!=index){
            Span code=unsafe_position<ValueFrame>(frame).code;
            host.swap_instructions(span_item_at(code,index),span_item_at(code,kept));
        }
        unsafe_position<ValueFrame>(frame).kept=kept+1u64;
        unsafe_position<ValueFrame>(frame).continuing=action!=VfAction::Stop;
    }
    unsafe_position<ValueFrame>(frame).index+=1u64;
}

void value_frame_close(address frame,address expressions,VfHost host) on cpu
    requires nonzero(host.truncate) requires nonzero(host.scratch) {
    vf_release(unsafe_position<ValueFrame>(frame).divisions,host.scratch);
    if(!unsafe_position<ValueFrame>(frame).keep_expressions){
        vf_rewind_expressions(expressions,unsafe_position<ValueFrame>(frame).mark);
    }
    usize kept=unsafe_position<ValueFrame>(frame).kept;
    if(kept!=unsafe_position<ValueFrame>(frame).code.count){
        host.truncate(unsafe_position<ValueFrame>(frame).block,kept);
    }
}

VfFlow value_frame_finish(address frame,address expressions,VfHost host) on cpu
    requires nonzero(host.truncate) requires nonzero(host.scratch) requires nonzero(host.resize_rows) {
    value_frame_close(frame,expressions,host);
    VfFlow result=unsafe_position<ValueFrame>(frame).flow;
    if(unsafe_position<ValueFrame>(frame).continuing){
        result.next=vf_snapshot(vf_registers(value_frame_values(frame)),host.resize_rows);
    }
    return result;
}

ValueChild value_no_child() on cpu {
    return ValueChild(address(),vf_empty_values(),false);
}

VfAction value_instruction(View node,address instruction,address retained_at,address values,address expressions,
    inout VfRows divisions,inout VfFlow flow,address context,Span registers,VfHost host,bool keep_exits) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect) requires nonzero(host.resize_rows) requires nonzero(host.scratch)
    requires nonzero(host.rewrite_division) requires nonzero(host.pair)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.resize)
    requires nonzero(host.memory.resize) requires nonzero(host.memory.move_rows)
    requires nonzero(host.memory.capture_origin) requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.copy_origin)
    {
    address register_state=vf_registers(values);
    u32 kind=node.tag;
    address none=address();
    if(kind==OP_INTEGER_DIVIDE){
        View result=host.values.inspect(node.right);
        View divisor=host.values.inspect(node.left);
        u32 mask=result.tag==2 ? 3 : result.tag+1;
        u64 quotient_result=result.tag==1 ? 0u64 : result.a;
        u64 remainder_result=result.tag==2 ? result.b : (result.tag==1 ? result.a : 0u64);
        u64 divisor_kind=u64(divisor.tag)+1u64;
        u32 retained=0;
        u32 paired=mask==3 ? 1 : 0;
        if((mask&1)!=0){
            VfExpression key=VfExpression(10,0,node.a,divisor_kind,divisor.a,0u64);
            VfOptional old=vf_expression(expressions,key,0u64,quotient_result,host.scratch);
            if(old.present!=0){
                vf_put(register_state,VfRegMap::Aliases,quotient_result,old.value,host.resize_rows);
                vf_note_origin(context,old.value,instruction,VfReuse(none,VfReuseKind::Expression,VfRole::Quotient,paired),host);
            } else {retained|=1;}
        }
        if((mask&2)!=0){
            VfExpression key=VfExpression(10,1,node.a,divisor_kind,divisor.a,0u64);
            VfOptional old=vf_expression(expressions,key,0u64,remainder_result,host.scratch);
            if(old.present!=0){
                vf_put(register_state,VfRegMap::Aliases,remainder_result,old.value,host.resize_rows);
                vf_note_origin(context,old.value,instruction,VfReuse(none,VfReuseKind::Expression,VfRole::Remainder,paired),host);
            } else {retained|=2;}
        }
        if(retained==0){return VfAction::Discard;}
        VfDivisionChoice choice;
        if(retained==1){choice=VfDivisionChoice::Quotient;}
        else if(retained==2){choice=VfDivisionChoice::Remainder;}
        else {choice=VfDivisionChoice::Both;}
        InstructionStorage storage=host.storage(instruction);
        host.rewrite_division(storage.payload,choice,quotient_result,remainder_result);
        u64 division=vf_division_lower(divisions,node.a,divisor_kind,divisor.a);
        VfDivision previous=vf_take_division(divisions,division,node.a,divisor_kind,divisor.a);
        if((previous.mask==1 && retained==2)||(previous.mask==2 && retained==1)){
            u64 quotient=retained==1 ? quotient_result : previous.quotient;
            u64 remainder=retained==2 ? remainder_result : previous.remainder;
            address earlier=unsafe_address(previous.instruction);
            address quotient_from=retained==1 ? instruction : earlier;
            address remainder_from=retained==2 ? instruction : earlier;
            host.pair(earlier,quotient_from,remainder_from,storage.input,node.a,quotient,remainder);
            return VfAction::Discard;
        }
        if(retained!=3){
            VfDivision next=VfDivision(address_bits(retained_at),quotient_result,remainder_result,retained);
            vf_insert_division(divisions,division,VfDivisionEntry(node.a,divisor_kind,divisor.a,next),host.scratch);
        }
    }
    VfExpression expression=value_expression(node,registers,host.values);
    if(expression.kind!=0){
        VfOptional old=vf_expression(expressions,expression,address_bits(node.first.data),node.a,host.scratch);
        if(old.present!=0){
            vf_put(register_state,VfRegMap::Aliases,node.a,old.value,host.resize_rows);
            vf_note_origin(context,old.value,instruction,VfReuse(none,VfReuseKind::Expression,VfRole::Value,0),host);
            return VfAction::Discard;
        }
    }
    if(kind==OP_EXIT_VALUE){
        if(keep_exits){vf_merge(flow.exits,vf_snapshot(register_state,host.resize_rows),host.resize_rows);}
        return VfAction::Stop;
    }
    if(kind==OP_RAISE || kind==OP_BREAK_VALUE || kind==OP_CONTINUE_VALUE){return VfAction::Stop;}
    if(kind==OP_ATOMIC){
        if(host.values.inspect(node.right).tag!=0){
            vf_forget_indexed(host.values.inspect(node.left),values,false,host);
        }
        vf_clear_memory(vf_memory_rows(values),host.memory);
    } else if(kind==OP_APPEND || kind==OP_TILE_BARRIER){vf_clear_memory(vf_memory_rows(values),host.memory);}
    else if(kind==OP_LOAD_LOCAL){
        VfOptional old=vf_get(register_state,VfRegMap::Locals,node.b);
        if(old.present!=0){
            u64 value=value_root(register_state,old.value);
            vf_put(register_state,VfRegMap::Aliases,node.a,value,host.resize_rows);
            vf_note_origin(context,value,instruction,VfReuse(none,VfReuseKind::LocalRead,VfRole::Value,0),host);
        }
        vf_put(register_state,VfRegMap::Locals,node.b,node.a,host.resize_rows);
    } else if(kind==OP_STORE_LOCAL){vf_put(register_state,VfRegMap::Locals,node.a,node.b,host.resize_rows);}
    else if(kind==OP_STORE_LOCAL_INDEXED){vf_remove_range(register_state,node.a,node.a+node.b);}
    else if(kind==OP_STORE_INDEXED){vf_forget_indexed(host.values.inspect(node.left),values,true,host);}
    else if(kind==OP_LOAD){
        VfMemory old=vf_memory_get(values,node.b,node.c,u32(node.d),host.memory);
        if(old.present!=0){
            vf_put(register_state,VfRegMap::Aliases,node.a,old.value,host.resize_rows);
            VfReuseKind reuse;
            if(old.origin!=0u64){reuse=VfReuseKind::IndexedStoreRead;}
            else {reuse=VfReuseKind::IndexedRead;}
            vf_note_origin(context,old.value,instruction,VfReuse(unsafe_address(old.origin),reuse,VfRole::Value,0),host);
            return VfAction::Discard;
        }
        vf_memory_insert(values,node.b,node.c,u32(node.d),node.a,none,host.memory);
    } else if(kind==OP_STORE){
        vf_memory_forget(values,node.a,true,node.b,u32(node.c),host.memory);
        vf_memory_insert(values,node.a,node.b,u32(node.c),node.d,instruction,host.memory);
    } else if(kind==OP_INVOKE){vf_forget_call(node.left,values,host);}
    return VfAction::Keep;
}
ValueChild value_frame_step(address frame,address expressions,address context,Span registers,VfHost host,bool keep_exits) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.resize_rows) requires nonzero(host.scratch) requires nonzero(host.origin.resize)
    requires nonzero(host.memory.resize) requires nonzero(host.memory.move_rows)
    requires nonzero(host.rewrite.inspect) requires nonzero(host.rewrite_division) requires nonzero(host.pair)
    requires nonzero(host.origin.capture) requires nonzero(host.memory.capture_origin)
    requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.copy_origin)
    requires nonzero(host.swap_instructions) {
    address values=value_frame_values(frame);
    address register_state=vf_registers(values);
    Span code=unsafe_position<ValueFrame>(frame).code;
    address instruction=span_item_at(code,unsafe_position<ValueFrame>(frame).index);
    if(unsafe_position<VfRegisters>(register_state).aliases.count!=0u64){
        rewrite_operands(RewriteNode(instruction,N_INSTRUCTION),host.rewrite,
            RewriteInputMap(register_state,c_function(value_root)));
    }
    View node=host.values.inspect(Node(instruction,N_INSTRUCTION));
    u32 kind=node.tag;
    if(kind==OP_BRANCH || kind==OP_LOOP_VALUE || kind==OP_SCOPE || kind==OP_EXIT_VALUE || kind==OP_RAISE ||
        kind==OP_TILE_PUBLISH || kind==OP_TILE_COLLECTIVE || kind==OP_TILE_BARRIER || kind==OP_BREAK_VALUE ||
        kind==OP_CONTINUE_VALUE){
        unsafe_position<ValueFrame>(frame).divisions.count=0u64;
    }
    if(kind==OP_SCOPE){
        unsafe_position<ValueFrame>(frame).pending=ValuePending::Scope;
        return ValueChild(host.storage(instruction).first_code,vf_take_values(values),false);
    }
    if(kind==OP_BRANCH){
        VfValues yes=vf_fork_values(values,host);
        unsafe_position<ValueFrame>(frame).join.else_values=vf_take_values(values);
        unsafe_position<ValueFrame>(frame).pending=ValuePending::BranchThen;
        return ValueChild(host.storage(instruction).first_code,yes,false);
    }
    if(kind==OP_LOOP_VALUE){
        visit_local_writes(node.first,host.values,register_state,c_function(vf_remove_local));
        visit_local_writes(node.second,host.values,register_state,c_function(vf_remove_local));
        unsafe_position<ValueFrame>(frame).join.flow.next=vf_snapshot(register_state,host.resize_rows);
        vf_clear_memory(vf_memory_rows(values),host.memory);
        unsafe_position<ValueFrame>(frame).pending=ValuePending::LoopTest;
        return ValueChild(host.storage(instruction).first_code,vf_take_values(values),true);
    }
    address retained=span_item_at(code,unsafe_position<ValueFrame>(frame).kept);
    VfAction action=value_instruction(node,instruction,retained,values,expressions,
        unsafe_position<ValueFrame>(frame).divisions,unsafe_position<ValueFrame>(frame).flow,
        context,registers,host,keep_exits);
    value_frame_keep(frame,action,host);
    return value_no_child();
}

ValueChild value_frame_join(address frame,address descendant,VfFlow child,address expressions,VfHost host,
    bool keep_exits) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.resize)
    requires nonzero(host.resize_rows) requires nonzero(host.swap_instructions) {
    address values=value_frame_values(frame);
    address registers=vf_registers(values);
    address child_values=value_frame_values(descendant);
    address child_registers=vf_registers(child_values);
    Span code=unsafe_position<ValueFrame>(frame).code;
    address instruction=span_item_at(code,unsafe_position<ValueFrame>(frame).index);
    ValuePending pending=unsafe_position<ValueFrame>(frame).pending;
    VfFlow result=child;
    if(pending==ValuePending::Scope){
        vf_move_rows(registers,child_registers,VfRegMap::Aliases,host.resize_rows);
        vf_merge(result.next,result.exits,host.resize_rows);
        result.exits=vf_no_path();
    } else if(pending==ValuePending::BranchThen){
        vf_move_rows(registers,child_registers,VfRegMap::Aliases,host.resize_rows);
        vf_release_values(child_values,host);
        unsafe_position<ValueFrame>(frame).join.flow=child;
        VfValues next=unsafe_position<ValueFrame>(frame).join.else_values;
        unsafe_position<ValueFrame>(frame).join.else_values=vf_empty_values();
        unsafe_position<ValueFrame>(frame).pending=ValuePending::BranchElse;
        return ValueChild(host.storage(instruction).second_code,next,false);
    } else if(pending==ValuePending::BranchElse){
        result=unsafe_position<ValueFrame>(frame).join.flow;
        vf_merge(result.next,child.next,host.resize_rows);
        vf_merge(result.exits,child.exits,host.resize_rows);
        vf_merge_aliases(registers,child_registers,host.resize_rows);
    } else if(pending==ValuePending::LoopTest){
        InstructionStorage storage=host.storage(instruction);
        View node=host.values.inspect(Node(instruction,N_INSTRUCTION));
        unsafe_position<u64>(storage.payload)=value_root(child_registers,node.a);
        VfPath after=unsafe_position<ValueFrame>(frame).join.flow.next;
        if(child.next.reached!=0){
            vf_release(child.next.rows,host.resize_rows);
            unsafe_position<ValueFrame>(frame).join.flow.exits=child.exits;
            unsafe_position<ValueFrame>(frame).pending=ValuePending::LoopBody;
            unsafe_position<ValueFrame>(frame).join.mark=unsafe_position<ValueFrame>(descendant).mark;
            VfValues next=vf_take_values(child_values);
            return ValueChild(storage.second_code,next,true);
        }
        vf_release(after.rows,host.resize_rows);
        result=VfFlow(vf_no_path(),child.exits);
        vf_rewind_expressions(expressions,unsafe_position<ValueFrame>(descendant).mark);
        vf_move_rows(registers,child_registers,VfRegMap::Aliases,host.resize_rows);
    } else {
        vf_release(child.next.rows,host.resize_rows);
        result=unsafe_position<ValueFrame>(frame).join.flow;
        vf_merge(result.exits,child.exits,host.resize_rows);
        vf_rewind_expressions(expressions,unsafe_position<ValueFrame>(frame).join.mark);
        vf_move_rows(registers,child_registers,VfRegMap::Aliases,host.resize_rows);
    }
    bool continuing=vf_resume(values,unsafe_position<ValueFrame>(frame).flow,result,host,keep_exits);
    vf_release_values(child_values,host);
    value_frame_keep(frame,continuing ? VfAction::Keep : VfAction::Stop,host);
    return value_no_child();
}

extern "C" void value_block(address block,address values,address expressions,address context,
    Span registers,VfHost host,bool keep_expressions) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect) requires nonzero(host.resize_rows) requires nonzero(host.scratch)
    requires nonzero(host.rewrite_division) requires nonzero(host.pair)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.resize)
    requires nonzero(host.memory.resize) requires nonzero(host.memory.move_rows)
    requires nonzero(host.memory.capture_origin) requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.copy_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.swap_instructions) requires nonzero(host.truncate) {
    ValueChild root=ValueChild(block,vf_take_values(values),keep_expressions);
    VfRows frames=value_frame_push(vf_empty_rows(),0u64,root,expressions,host);
    u64 depth=1u64;
    while(true){
        u64 index=depth-1u64;
        address frame=value_frame_at(frames,index);
        ValueChild next;
        if(value_frame_ready(frame)){
            next=value_frame_step(frame,expressions,context,registers,host,index!=0u64);
        }else{
            if(index==0u64){break;}
            VfFlow done=value_frame_finish(frame,expressions,host);
            depth=index;
            next=value_frame_join(value_frame_at(frames,index-1u64),frame,done,expressions,host,index!=1u64);
        }
        if(next.block!=address()){
            frames=value_frame_push(frames,depth,next,expressions,host);
            depth+=1u64;
        }
    }
    address frame=value_frame_at(frames,0u64);
    value_frame_close(frame,expressions,host);
    unsafe_position<VfValues>(values)=vf_take_values(value_frame_values(frame));
    vf_release(frames,host.scratch);
}

address vf_reduction_part(address blocks,u64 part) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(blocks)+part*size_of<address>()));
}

RewriteSpan vf_reduction_root(address roots,u64 index) on cpu {
    return unsafe_position<RewriteSpan>(unsafe_address(address_bits(roots)+index*size_of<RewriteSpan>()));
}

extern "C" void value_reduction(VfReduction input,VfHost host,VfOriginWriter writer,VfReductionOrigins origins) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect) requires nonzero(host.resize_rows) requires nonzero(host.scratch)
    requires nonzero(host.rewrite_division) requires nonzero(host.pair)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.resize) requires nonzero(host.origin.discard)
    requires nonzero(host.memory.resize) requires nonzero(host.memory.move_rows)
    requires nonzero(host.memory.capture_origin) requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.copy_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.swap_instructions) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input) {
    VfValues entry=vf_empty_values();
    VfExpressions expressions=VfExpressions(vf_empty_rows(),vf_empty_rows(),vf_empty_rows());
    VfOriginBook pending=VfOriginBook(vf_empty_rows(),vf_empty_rows());
    address state=address_of(entry);
    address table=address_of(expressions);
    address book=address_of(pending);
    address entry_block=vf_reduction_part(input.parts,0u64);
    value_block(entry_block,state,table,book,input.registers,host,true);
    VfRows seed=unsafe_position<VfRegisters>(vf_registers(state)).aliases;
    VfRegisters aliases=VfRegisters(vf_copy_rows(seed,host.resize_rows),vf_empty_rows());
    address merged=address_of(aliases);
    u64 last=3u64;
    while(last!=0u64 && host.instruction_span(vf_reduction_part(input.parts,last)).count==0u64){last-=1u64;}
    u64 part=1u64;
    while(part<=last){
        address block=vf_reduction_part(input.parts,part);
        if(host.instruction_span(block).count!=0u64){
            bool final_part=part==last;
            VfValues working=final_part ? vf_take_values(state) : vf_fork_values(state,host);
            address active=address_of(working);
            value_block(block,active,table,book,input.registers,host,final_part);
            vf_merge_aliases(merged,vf_registers(active),host.resize_rows);
            vf_release_values(active,host);
        }
        part+=1u64;
    }
    vf_release_values(state,host);
    value_release_expressions(table,host.scratch);
    value_order_origins(book,host.origin.stride);
    part=0u64;
    while(part<4u64){
        Span code=host.instruction_span(vf_reduction_part(input.parts,part));
        value_retain_origins(RewriteSpan(code.data,code.count,code.stride),book,host.values,host.rewrite,host.origin.stride,writer);
        part+=1u64;
    }
    if(origins.inputs!=address()){
        // The original input registers still identify the reads waiting for a real input.
        u64 role=0u64;
        while(role<3u64){
            RewriteSpan root=vf_reduction_root(input.roots,role==2u64 ? 0u64 : 3u64+role);
            u64 index=0u64;
            while(index<root.count){
                u64 reg=unsafe_position<u64>(unsafe_address(address_bits(root.data)+index*root.stride));
                if(value_take_input_origins(book,reg,origins.reads,host.origin,origins.accept)){
                    origins.finish_input(origins.reads,origins.inputs,u32(role),index);
                }
                index+=1u64;
            }
            role+=1u64;
        }
    }
    value_release_origins(book,host.scratch,host.origin);
    u64 root=0u64;
    while(root<6u64){
        value_rebind_roots(merged,vf_reduction_root(input.roots,root));
        root+=1u64;
    }
    value_release_registers(merged,host.resize_rows);
}
