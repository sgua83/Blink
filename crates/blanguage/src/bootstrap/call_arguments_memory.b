module bootstrap.call_arguments_memory;
import bootstrap.call_arguments_borrows;
import bootstrap.clause_storage;
import bootstrap.ir_dataflow;
import bootstrap.names;
import blink.windows.native_rows;

CallAccess known_access(KnownSlice known, usize at) on cpu {
    return unsafe_position<CallAccess>(unsafe_address(address_bits(known.data) + at * known.stride + known.access_offset));
}
RegionBytes region_bytes_at(address data, usize at, usize stride) on cpu {
    return unsafe_position<RegionBytes>(unsafe_address(address_bits(data) + at * stride));
}
u32 impl_seed_memory_regions(PartSlice parts, usize limit, RegionSeedKind kind, u32 materialize, address out_bytes) on cpu {
    if (kind == RegionSeedKind::External) { return 0; }
    if (materialize == 0) { return 1; }
    let count = min(parts.count, limit);
    usize slot = 0u64;
    while (slot < count) {
        unsafe_position<RegionBytes>(unsafe_address(address_bits(out_bytes) + slot * size_of<RegionBytes>()))
            = RegionBytes(part_word(parts, slot), 0, part_scalar_size(parts, slot));
        slot += 1u64;
    }
    return 1;
}
u32 impl_project_memory_regions(RegionProjectInput input, address output,
    cfn<void,address,usize,RegionBytes> emit) on cpu requires nonzero(emit) {
    usize slot = 0u64;
    while (slot < input.parts.count) {
        u32 part_w = part_word(input.parts, slot);
        u32 part_off = unsafe_position<u32>(unsafe_address(address_bits(input.words) + slot * 4u64));
        u32 part_sz = part_scalar_size(input.parts, slot);
        u64 limit = u64(part_off) + u64(part_sz);
        if (limit > u64(input.parent_size)) { return 0; }
        usize at = 0u64;
        while (at < input.regions.count) {
            RegionBytes region = region_bytes_at(input.regions.data, at, input.region_stride);
            u32 first = part_off > region.word ? part_off : region.word;
            u32 region_end = region.word + region.size;
            u32 end = u32(limit) < region_end ? u32(limit) : region_end;
            if (first < end) {
                emit(output, at, RegionBytes(
                    part_w + (first - part_off),
                    region.offset + (first - region.word),
                    end - first));
            }
            at += 1u64;
        }
        slot += 1u64;
    }
    return 1;
}
u8 scalar_write_mask(u32 width) on cpu {
    return u8((1 << width) - 1);
}
u8 impl_region_written_bytes(RegionWriteFacts facts, u32 width) on cpu {
    if (facts.kind == RegionWriteKind::Unrelated) { return u8(0); }
    if (facts.kind == RegionWriteKind::Selected) { return scalar_write_mask(width); }
    i64 offset = i64(facts.offset);
    if (facts.kind == RegionWriteKind::Resource) {
        offset += i64(facts.word) - i64(facts.target);
    }
    let first = max(offset, i64(0));
    let end = min(offset + i64(facts.size), i64(width));
    if (first >= end) { return u8(0); }
    let mask = (1 << u32(end - first)) - 1;
    return u8(mask << u32(first));
}
u8 impl_project_address_write_bytes(address position, u32 width, usize position_stride, address context,
    cfn<WritePositionView,address,address> inspect,
    cfn<RegionWriteFacts,address,address,usize> region) on cpu
    requires nonzero(inspect) requires nonzero(region) {
    let view = inspect(context, position);
    if (view.kind == WritePositionKind::None) { return u8(0); }
    if (view.kind == WritePositionKind::All) { return scalar_write_mask(width); }
    if (view.kind == WritePositionKind::Pair) {
        return impl_project_address_write_bytes(view.first, width, position_stride, context, inspect, region)
            | impl_project_address_write_bytes(view.second, width, position_stride, context, inspect, region);
    }
    u8 bytes = u8(0);
    if (view.kind == WritePositionKind::Indexed) {
        usize index = 0u64;
        while (index < view.count) {
            bytes |= impl_project_address_write_bytes(
                unsafe_address(address_bits(view.first) + index * position_stride),
                width, position_stride, context, inspect, region);
            index += 1u64;
        }
    } else {
        if (view.present == 0) { return scalar_write_mask(width); }
        usize index = 0u64;
        while (index < view.count) {
            bytes |= impl_region_written_bytes(region(view.first, position, index), width);
            index += 1u64;
        }
    }
    return bytes;
}
u32 impl_collect_memory_effect_sources(BorrowEdgeGroup sources, CallAccess request, address context,
    cfn<AddressSourceInfo,address,address> inspect,
    cfn<address,address> get_path,
    cfn<u32,address> possible,
    cfn<u32,address,address> external_at,
    cfn<void,address,address,address,CallAccess,u32> push_record) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect) requires nonzero(get_path)
    requires nonzero(possible) requires nonzero(external_at) requires nonzero(push_record) {
    u32 external = 0;
    address path_slot = address();
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return external; }
        let info = inspect(edge, address());
        if (info.tag != AddressSourceTag::Position &&
            (info.tag != AddressSourceTag::External || external != 0)) { continue; }
        if (path_slot == address()) { path_slot = get_path(context); }
        address when_slot = borrow_edge_condition(sources, edge);
        address combined = combine_clause_both(unsafe_position<address>(when_slot), unsafe_position<address>(path_slot));
        if (possible(address_of(combined)) != 0) {
            if (external == 0 && external_at(edge, address_of(combined)) != 0) { external = 1; }
            if (info.tag == AddressSourceTag::Position) {
                let access = info.writable != 0 ? request : CallAccess::Read;
                push_record(context, edge, address_of(combined), access, writes(access) ? 1 : 0);
            }
        }
        clause_release(combined);
    }
}
OptionalMemoryAccess impl_merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu {
    if (left.present == 0) { return right; }
    if (right.present != 0 && left.access != right.access) { return OptionalMemoryAccess(CallAccess::InOut, 1); }
    return left;
}
struct MemoryAliasCollector {
    address keys;
    address parent;
    address context;
    cfn<u32,address,MemoryIrRow> needed;
};
OptionalMemoryAccess impl_collect_ir_memory_sources(address known, BorrowEdgeGroup sources,
    OptionalMemoryAccess external, CallAccess request, address context,
    cfn<AddressSourceInfo,address,address> inspect, cfn<address,address> get_path,
    cfn<u32,address,address> external_at, BorrowAliasWalk walk) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect) requires nonzero(get_path)
    requires nonzero(external_at) requires nonzero(walk.stride) requires nonzero(walk.inspect) requires nonzero(walk.possible) {
    OptionalMemoryAccess result = external;
    let incoming = OptionalMemoryAccess(request, 1);
    address path_slot = address();
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return result; }
        let info = inspect(edge, address());
        let merged = impl_merge_external_memory_access(result, incoming);
        let needs_external = result.present == 0 || merged.access != result.access;
        if (info.tag != AddressSourceTag::Position &&
            (info.tag != AddressSourceTag::External || !needs_external)) { continue; }
        if (path_slot == address()) { path_slot = get_path(context); }
        address when_slot = borrow_edge_condition(sources, edge);
        address combined = combine_clause_both(unsafe_position<address>(when_slot), unsafe_position<address>(path_slot));
        if (walk.possible(address_of(combined)) != 0) {
            if (needs_external && external_at(edge, address_of(combined)) != 0) { result = merged; }
            if (info.tag == AddressSourceTag::Position) {
                append_ir_memory_origin_inner(known, info.writable != 0 ? request : CallAccess::Read,
                    walk.inspect(edge), walk, 0, address(), walk.possible);
            }
        }
        clause_release(combined);
    }
}
OptionalMemoryAccess impl_collect_closed_ir_memory(address known, KnownSlice effects,
    OptionalMemoryAccess external, OptionalMemoryAccess incoming,
    cfn<MemoryAliasOrigin,address> inspect_origin, BorrowAliasWalk walk) on cpu
    requires nonzero(inspect_origin) requires nonzero(walk.stride) requires nonzero(walk.inspect) requires nonzero(walk.possible) {
    usize index = 0u64;
    while (index < effects.count) {
        address row = unsafe_address(address_bits(effects.data) + index * effects.stride);
        append_ir_memory_origin_inner(known, known_access(effects, index), inspect_origin(row), walk, 0, address(), walk.possible);
        index += 1u64;
    }
    return impl_merge_external_memory_access(external, incoming);
}
MemoryIrRow recorded_ir_access(address known, usize at) on cpu {
    return unsafe_position<MemoryIrRow>(unsafe_address(address_bits(known) + at * size_of<MemoryIrRow>()));
}
u32 contains_ir_memory_record_in(address known, usize count, MemoryIrRow sought) on cpu {
    usize at = 0u64;
    while (at < count) {
        let record = recorded_ir_access(known, at);
        if (record.kind == sought.kind && record.access == sought.access &&
            record.base == sought.base && record.length == sought.length) { return 1; }
        at += 1u64;
    }
    return 0;
}
MemoryIrRow memory_ir_row(MemoryIrRows rows, usize at) on cpu {
    if (at < rows.known_count) { return recorded_ir_access(rows.known, at); }
    let local = unsafe_position<MemoryIrLocal>(unsafe_address(address_bits(rows.locals_data) + (at - rows.known_count) * size_of<MemoryIrLocal>()));
    return MemoryIrRow(MemoryIrRowKind::Local, rows.external, local.end - local.length, local.length);
}
bool memory_alias_less(array<u64,3> left, array<u64,3> right) on cpu {
    if (left[0] != right[0]) { return left[0] < right[0]; }
    if (left[1] != right[1]) { return left[1] < right[1]; }
    return left[2] < right[2];
}
struct MemoryAliasCell { OrderedNode links; array<u64,3> key; };
struct MemoryAliasParent { address keys; address parent; };
struct MemoryAliasSearch { usize found; usize parent; i32 order; };
address memory_alias_cell(OrderedTree tree, usize at) on cpu {
    return unsafe_address(address_bits(tree.records) + (at - 1u64) * size_of<MemoryAliasCell>());
}
MemoryAliasSearch find_memory_alias(OrderedTree tree, array<u64,3> key) on cpu {
    usize at = tree.root;
    usize parent = 0u64;
    i32 order = i32(0);
    while (at != 0u64) {
        let cell = unsafe_position<MemoryAliasCell>(memory_alias_cell(tree, at));
        parent = at;
        if (memory_alias_less(key, cell.key)) {
            at = cell.links.left;
            order = i32(-1);
        } else if (memory_alias_less(cell.key, key)) {
            at = cell.links.right;
            order = i32(1);
        } else {
            return MemoryAliasSearch(at, parent, i32(0));
        }
    }
    return MemoryAliasSearch(0u64, parent, order);
}
void insert_memory_alias(address keys, array<u64,3> key) on cpu {
    let place = find_memory_alias(unsafe_position<OrderedTree>(keys), key);
    if (place.found != 0u64) { return; }
    let width = size_of<MemoryAliasCell>();
    let row = ordered_tree_prepare(keys, width);
    unsafe_position<MemoryAliasCell>(row).key = key;
    ordered_tree_publish(keys, width, place.parent, place.order);
}
bool needed_memory_alias(MemoryAliasCollector collector, MemoryIrRow row, array<u64,3> key) on cpu
    requires nonzero(collector.needed) {
    if (find_memory_alias(unsafe_position<OrderedTree>(collector.keys), key).found != 0u64) { return false; }
    address parent = collector.parent;
    while (parent != address()) {
        let state = unsafe_position<MemoryAliasParent>(parent);
        if (find_memory_alias(unsafe_position<OrderedTree>(state.keys), key).found != 0u64) { return false; }
        parent = state.parent;
    }
    return collector.needed(collector.context, row) != 0;
}
void merge_memory_aliases(address output, address incoming) on cpu {
    let tree = unsafe_position<OrderedTree>(incoming);
    if (unsafe_position<OrderedTree>(output).count == 0u64) {
        unsafe_position<OrderedTree>(output) = tree;
        unsafe_position<OrderedTree>(incoming) = OrderedTree(address(), 0u64, 0u64, 0u64);
        return;
    }
    let width = size_of<MemoryAliasCell>();
    usize at = ordered_tree_first(tree, width);
    while (at != 0u64) {
        insert_memory_alias(output, unsafe_position<MemoryAliasCell>(memory_alias_cell(tree, at)).key);
        at = ordered_tree_next(tree, width, at);
    }
}
void collect_memory_origin_aliases_inner(MemoryAliasOrigin origin, MemoryAliasCollector collector,
    BorrowAliasWalk walk, u32 check_possible, address possible_ctx, cfn<u32,address> possible_fn) on cpu
    requires nonzero(collector.needed) requires nonzero(walk.stride) requires nonzero(walk.inspect)
    requires nonzero(walk.possible) requires nonzero(possible_fn) {
    if (origin.kind == MemoryAliasRoot::Other) { return; }
    if (origin.kind != MemoryAliasRoot::Borrow) {
        let data = origin.kind == MemoryAliasRoot::Data;
        let row = MemoryIrRow(data ? MemoryIrRowKind::Data : MemoryIrRowKind::Local, CallAccess::Value, origin.base, origin.length);
        let key = array<u64,3>(data ? 1u64 : 0u64, row.base, row.length);
        if (needed_memory_alias(collector, row, key) && (check_possible == 0 || possible_fn(possible_ctx) != 0)) {
            insert_memory_alias(collector.keys, key);
        }
        return;
    }

    OrderedTree nested = OrderedTree(address(), 0u64, 0u64, 0u64);
    let parent = MemoryAliasParent(collector.keys, collector.parent);
    let child_collector = MemoryAliasCollector(address_of(nested), address_of(parent), collector.context, collector.needed);
    let group = BorrowEdgeGroup(origin.borrow, walk.stride, walk.condition);
    FactCursor cursor = ordered_tree_cursor(origin.borrow, walk.stride);
    while (true) {
        address edge = ordered_tree_step(origin.borrow, walk.stride, address_of(cursor), 0);
        if (edge == address()) { break; }
        let nested_origin = walk.inspect(edge);
        if (nested_origin.kind != MemoryAliasRoot::Other) {
            collect_memory_origin_aliases_inner(nested_origin, child_collector, walk,
                1, borrow_edge_condition(group, edge), walk.possible);
        }
    }
    if (nested.count != 0u64 && (check_possible == 0 || possible_fn(possible_ctx) != 0)) {
        merge_memory_aliases(collector.keys, address_of(nested));
    }
    fact_tree_clear(address_of(nested));
}
void impl_project_memory_aliases(MemoryAliasOrigin origin, BorrowAliasWalk walk,
    address context, cfn<u32,address,MemoryIrRow> needed, address output_records) on cpu
    requires nonzero(walk.stride) requires nonzero(walk.inspect) requires nonzero(walk.possible)
    requires nonzero(needed) {
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    collect_memory_origin_aliases_inner(origin,
        MemoryAliasCollector(address_of(keys), address(), context, needed), walk, 0, address(), walk.possible);
    let width = size_of<MemoryAliasCell>();
    usize at = ordered_tree_first(keys, width);
    while (at != 0u64) {
        let key = unsafe_position<MemoryAliasCell>(memory_alias_cell(keys, at)).key;
        let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
        let row = MemoryIrRow(kind, CallAccess::Value, key[1], key[2]);
        impl_push_memory_effect_record(output_records, size_of<MemoryIrRow>(), address_of(row));
        at = ordered_tree_next(keys, width, at);
    }
    fact_tree_clear(address_of(keys));
}
struct KnownAliasFilter { address known; usize count; CallAccess access; };
extern "C" u32 ir_memory_alias_missing(address context, MemoryIrRow row) on cpu {
    let filter = unsafe_position<KnownAliasFilter>(context);
    let sought = MemoryIrRow(row.kind, filter.access, row.base, row.length);
    return contains_ir_memory_record_in(filter.known, filter.count, sought) == 0 ? 1 : 0;
}
void append_ir_memory_origin_inner(address known, CallAccess access, MemoryAliasOrigin origin,
    BorrowAliasWalk walk, u32 check_possible, address possible_ctx, cfn<u32,address> possible_fn) on cpu
    requires nonzero(walk.stride) requires nonzero(walk.inspect) requires nonzero(walk.possible)
    requires nonzero(possible_fn) {
    let current = unsafe_position<OrderedTree>(known);
    let filter = KnownAliasFilter(current.records, current.count, access);
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    collect_memory_origin_aliases_inner(origin,
        MemoryAliasCollector(address_of(keys), address(), address_of(filter), c_function(ir_memory_alias_missing)),
        walk, check_possible, possible_ctx, possible_fn);
    let width = size_of<MemoryAliasCell>();
    usize at = ordered_tree_first(keys, width);
    while (at != 0u64) {
        let key = unsafe_position<MemoryAliasCell>(memory_alias_cell(keys, at)).key;
        let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
        let row = MemoryIrRow(kind, access, key[1], key[2]);
        impl_push_memory_effect_record(known, size_of<MemoryIrRow>(), address_of(row));
        at = ordered_tree_next(keys, width, at);
    }
    fact_tree_clear(address_of(keys));
}
extern "C" bool memory_alias_before(address left, address right, address context) on cpu {
    return memory_alias_less(unsafe_position<array<u64,3>>(left), unsafe_position<array<u64,3>>(right));
}
usize impl_materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address out_rows) on cpu {
    let count = rows.known_count + (rows.external_present != 0 ? rows.locals_count : 0u64);
    if (format == MemoryIrOutput::Call || count < 2u64) {
        usize at = 0u64;
        while (at < count) {
            unsafe_position<MemoryIrRow>(unsafe_address(address_bits(out_rows) + at * size_of<MemoryIrRow>()))
                = memory_ir_row(rows, at);
            at += 1u64;
        }
        return count;
    }

    // Sort the actual pointer keys in the original alias-type, allocation and length order.
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    let width = size_of<array<u64,3>>();
    usize at = 0u64;
    while (at < count) {
        let row = memory_ir_row(rows, at);
        let key = array<u64,3>(row.kind == MemoryIrRowKind::Local ? 0u64 : 1u64, row.base, row.length);
        impl_push_memory_effect_record(address_of(keys), width, address_of(key));
        at += 1u64;
    }
    sort_rows<array<u64,3>>(keys.records, keys.count, address(), c_function(memory_alias_before));
    array<u64,3> previous = unsafe_position<array<u64,3>>(keys.records);
    usize written = 0u64;
    at = 0u64;
    while (at < keys.count) {
        let key = unsafe_position<array<u64,3>>(unsafe_address(address_bits(keys.records) + at * width));
        if (at == 0u64 || memory_alias_less(previous, key)) {
            let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
            unsafe_position<MemoryIrRow>(unsafe_address(address_bits(out_rows) + written * size_of<MemoryIrRow>()))
                = MemoryIrRow(kind, CallAccess::Value, key[1], key[2]);
            written += 1u64;
            previous = key;
        }
        at += 1u64;
    }
    fact_tree_clear(address_of(keys));
    return written;
}
address memory_ir_item(codec.ir_dataflow::Span span, usize index) on cpu {
    return unsafe_address(address_bits(span.data) + index * span.stride);
}
void publish_pointer_memory(codec.ir_dataflow::Node source, address owner, MemoryIrOwner kind,
    address context, codec.ir_dataflow::Host ir,
    cfn<void,address,address,MemoryIrOwner,usize> pointer) on cpu
    requires nonzero(ir.inspect) requires nonzero(pointer) {
    let value = ir.inspect(source);
    if (value.tag == INDEXED_POINTER) {
        let register = unsafe_position<usize>(value.first.data);
        pointer(context, owner, kind, register);
    }
}
void publish_reference_memory(codec.ir_dataflow::Node reference, address owner, MemoryIrOwner kind,
    address context, codec.ir_dataflow::Host ir,
    cfn<void,address,address,MemoryIrOwner,usize> pointer) on cpu
    requires nonzero(ir.inspect) requires nonzero(pointer) {
    let value = ir.inspect(reference);
    let storage = ir.inspect(value.left);
    if (storage.tag == STORAGE_INDEXED) { publish_pointer_memory(storage.left, owner, kind, context, ir, pointer); }
}
void impl_publish_ir_memory(codec.ir_dataflow::Span code, address context,
    codec.ir_dataflow::Host ir,
    cfn<codec.ir_dataflow::Span,address,address> call,
    cfn<void,address,address,MemoryIrOwner,usize> pointer,
    cfn<codec.ir_dataflow::Span,address,u32> child) on cpu
    requires nonzero(ir.inspect) requires nonzero(call) requires nonzero(pointer) requires nonzero(child) {
    usize at = 0u64;
    while (at < code.count) {
        let owner = memory_ir_item(code, at);
        let instruction = ir.inspect(codec.ir_dataflow::Node(owner, N_INSTRUCTION));
        let op = instruction.tag;
        if (op == OP_INVOKE) {
            let args = call(context, owner);
            usize index = 0u64;
            while (index < args.count) {
                let argument = memory_ir_item(args, index);
                let view = ir.inspect(codec.ir_dataflow::Node(argument, N_ARGUMENT));
                if (view.tag == ARGUMENT_REFERENCE) {
                    publish_reference_memory(view.left, argument, MemoryIrOwner::Argument, context, ir, pointer);
                }
                index += 1u64;
            }
        } else if (op == OP_LOAD_INDEXED || op == OP_STORE_INDEXED || op == OP_ATOMIC) {
            publish_pointer_memory(instruction.left, owner, MemoryIrOwner::Instruction, context, ir, pointer);
        } else if (op == OP_POSITION_ADDRESS) {
            publish_reference_memory(instruction.left, owner, MemoryIrOwner::Instruction, context, ir, pointer);
        } else if (op == OP_SCOPE || op == OP_CLEANUP) {
            impl_publish_ir_memory(child(owner, 0), context, ir, call, pointer, child);
        } else if (op == OP_BRANCH || op == OP_LOOP_VALUE) {
            impl_publish_ir_memory(child(owner, 0), context, ir, call, pointer, child);
            impl_publish_ir_memory(child(owner, 1), context, ir, call, pointer, child);
        }
        at += 1u64;
    }
}
address single_tree_entry(address tree_ptr, usize stride) on cpu requires nonzero(stride) {
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    return ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
}
u32 impl_same_position_resource(address left, address right, usize sources_stride, usize inputs_stride,
    cfn<ResourceIdentityView,address> ensures memory(read) inspect,
    cfn<u32,ResourceIdentityKind,address,address> ensures memory(read) equal) on cpu
    requires nonzero(sources_stride) requires nonzero(inputs_stride)
    requires nonzero(inspect) requires nonzero(equal) {
    address a = left;
    address b = right;
    while (true) {
        let ta = unsafe_position<ProjectedBorrowTrees>(a);
        let tb = unsafe_position<ProjectedBorrowTrees>(b);
        if (ta.calls.count != 0u64 || ta.reads.count != 0u64 ||
            tb.calls.count != 0u64 || tb.reads.count != 0u64) { return 0; }
        if (ta.sources.count == 0u64 || tb.sources.count == 0u64) {
            if (ta.sources.count != 0u64 || tb.sources.count != 0u64 ||
                ta.inputs.count != 1u64 || tb.inputs.count != 1u64) { return 0; }
            address ia = single_tree_entry(unsafe_address(address_bits(a) + size_of<OrderedTree>()), inputs_stride);
            address ib = single_tree_entry(unsafe_address(address_bits(b) + size_of<OrderedTree>()), inputs_stride);
            return impl_compare_loop_borrow_key(ia, ib) == i32(0) ? 1 : 0;
        }
        if (ta.inputs.count != 0u64 || tb.inputs.count != 0u64 ||
            ta.sources.count != 1u64 || tb.sources.count != 1u64) { return 0; }
        let x = inspect(single_tree_entry(a, sources_stride));
        let y = inspect(single_tree_entry(b, sources_stride));
        if (x.kind == ResourceIdentityKind::Unknown || x.kind != y.kind ||
            equal(x.kind, x.key, y.key) == 0) { return 0; }
        if (x.kind == ResourceIdentityKind::Data) { return 1; }
        a = x.parent;
        b = y.parent;
    }
}
u32 check_memory_conflict_edge(address edge, address active, CallAccess access, usize region_stride,
    address context, cfn<ConflictStep,address,address,address> select, cfn<u32,address,usize> descendant,
    cfn<RegionSlice,address> regions, cfn<u8,address,usize> region_bytes) on cpu
    requires nonzero(select) requires nonzero(descendant)
    requires nonzero(regions) requires nonzero(region_bytes) {
    let step = select(context, edge, active);
    if (step.present == 0) { return 0; }
    // An entire held dataset also covers its elements' owned resources.
    usize held_at = 0u64;
    while (held_at < step.held.count) {
        let held_access = known_access(step.held, held_at);
        if ((writes(access) || writes(held_access)) && descendant(context, held_at) != 0) { return 1; }
        held_at += 1u64;
    }

    let reg_slice = regions(context);
    usize at = 0u64;
    while (at < reg_slice.count) {
        let r = region_bytes_at(reg_slice.data, at, region_stride);
        let bytes = u16(region_bytes(context, at)) >> u16(r.offset);
        let mask = (u16(1) << u16(r.size)) - u16(1);
        if ((bytes & mask) != u16(0)) { return 1; }
        at += 1u64;
    }
    return 0;
}
u32 impl_memory_access_conflicts(BorrowEdgeGroup accessed, address path, CallAccess access, usize region_stride,
    address context, cfn<u32,address> possible,
    cfn<ConflictStep,address,address,address> select, cfn<u32,address,usize> descendant,
    cfn<RegionSlice,address> regions, cfn<u8,address,usize> region_bytes) on cpu
    requires nonzero(accessed.stride) requires nonzero(possible) requires nonzero(select)
    requires nonzero(descendant) requires nonzero(regions) requires nonzero(region_bytes) {
    FactCursor cursor = ordered_tree_cursor(accessed.tree, accessed.stride);
    while (true) {
        address edge = ordered_tree_step(accessed.tree, accessed.stride, address_of(cursor), 0);
        if (edge == address()) { return 0; }
        address when_slot = borrow_edge_condition(accessed, edge);
        address combined = combine_clause_both(unsafe_position<address>(path), unsafe_position<address>(when_slot));
        u32 conflict = 0;
        if (possible(address_of(combined)) != 0) {
            conflict = check_memory_conflict_edge(edge, address_of(combined), access, region_stride,
                context, select, descendant, regions, region_bytes);
        }
        clause_release(combined);
        if (conflict != 0) { return 1; }
    }
}
void impl_push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width) {
    let destination = ordered_tree_prepare(records, width);
    copy_bytes(destination, record, width);
    unsafe_position<OrderedTree>(records).count += 1u64;
}
void impl_append_memory_effect_records(address records, address source, usize width) on cpu
    requires nonzero(width) {
    let incoming = unsafe_position<OrderedTree>(source);
    if (incoming.count == 0u64) { return; }
    if (unsafe_position<OrderedTree>(records).count == 0u64) {
        unsafe_position<OrderedTree>(records) = incoming;
        unsafe_position<OrderedTree>(source) = OrderedTree(address(), 0u64, 0u64, 0u64);
        return;
    }
    usize at = 0u64;
    while (at < incoming.count) {
        let record = unsafe_address(address_bits(incoming.records) + at * width);
        impl_push_memory_effect_record(records, width, record);
        at += 1u64;
    }
    fact_tree_clear(source);
}
void impl_drop_memory_effect_records(address records, cfn<void,address,usize> release) on cpu
    requires nonzero(release) {
    let current = unsafe_position<OrderedTree>(records);
    if (current.count != 0u64) { release(current.records, current.count); }
    fact_tree_clear(records);
}
u8 impl_memory_effect_bytes(MemoryEffectCoverage effect, address context,
    cfn<u8,address,usize,u32> project) on cpu requires nonzero(project) {
    let selects_reads = writes(effect.request);
    if (effect.external_present != 0 && (selects_reads || writes(effect.external))) {
        return scalar_write_mask(effect.width);
    }
    u8 bytes = u8(0);
    usize at = 0u64;
    while (at < effect.known.count) {
        if (selects_reads || writes(known_access(effect.known, at))) {
            bytes |= project(context, at, effect.outside_element);
        }
        at += 1u64;
    }
    return bytes;
}
u32 exact_written_value(u32 width, u8 all, usize region_stride, RegionSlice slice, address context,
    cfn<u32,address,usize,u8,u32> region_check) on cpu
    requires nonzero(region_check) {
    usize at = 0u64;
    u32 exact = 0;
    while (at < slice.count) {
        let r = region_bytes_at(slice.data, at, region_stride);
        u32 status = region_check(context, at, all, u32(r.offset == 0 && r.size == width));
        if (status == 2) { return 0; }
        if (status == 1) { exact = 1; }
        at += 1u64;
    }
    return exact;
}
u32 impl_written_memory_value(WrittenValueFacts facts, address context,
    cfn<WrittenValueSource,address,usize> project,
    cfn<u32,address,usize,u8,u32> region_check,
    cfn<void,address,WrittenValueBits> merge) on cpu
    requires nonzero(project) requires nonzero(region_check) requires nonzero(merge) {
    if (writes(facts.external)) { return 1; }
    let all = scalar_write_mask(facts.width);
    usize at = 0u64;
    while (at < facts.known.count) {
        if (writes(known_access(facts.known, at))) {
            let source = project(context, at);
            if (source.bytes != u8(0)) {
                u32 exact = 0;
                if (source.proof != 0) {
                    exact = exact_written_value(facts.width, all, facts.region_stride, source.regions, context, region_check);
                }
                u64 changed = 0u64;
                u64 kept = 0u64;
                u64 ordered = 0u64;
                u32 partial_integer = 0;
                if (exact == 0 && facts.integer != 0 && source.bytes != all) {
                    u32 byte = 0;
                    while (byte < facts.width) {
                        if ((u32(source.bytes) & (1 << byte)) != 0) {
                            changed |= 255u64 << u64(byte * 8);
                        }
                        byte += 1;
                    }
                    kept = facts.mask & ~changed;
                    ordered = kept ^ facts.bias;
                    partial_integer = 1;
                }
                merge(context, WrittenValueBits(changed, kept, ordered, exact, partial_integer));
            }
        }
        at += 1u64;
    }
    return 0;
}
