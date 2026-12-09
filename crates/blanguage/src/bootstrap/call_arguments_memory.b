module bootstrap.call_arguments_memory;
import bootstrap.ir_dataflow;
import bootstrap.names;

extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
u32 impl_seed_memory_regions(RegionSeed seed, RegionSeedHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.reserve) requires nonzero(host.emit) {
    if (seed.kind == RegionSeedKind::External) { return 0; }
    if (seed.materialize == 0) { return 1; }
    let count = min(seed.parts, seed.kind == RegionSeedKind::Resource ? seed.words : seed.positions);
    if (count == 0u64) { return 1; }
    host.reserve(host.context, count);
    usize slot = 0u64;
    while (slot < count) {
        let part = host.part(host.context, slot);
        host.emit(host.context, slot, RegionBytes(part.word, 0, part.size));
        slot += 1u64;
    }
    return 1;
}
u32 impl_project_memory_regions(address origin, usize parts, u32 parent_size, RegionSpan parent,
    RegionHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.region) requires nonzero(host.emit) requires nonzero(host.finish) {
    usize slot=0u64;
    while (slot<parts) {
        RegionBytes part=host.part(origin,slot);
        u64 limit=u64(part.offset)+u64(part.size);
        if (limit>u64(parent_size)) { return 0; }
        usize at=parent.first;
        while (at<parent.end) {
            RegionBytes region=host.region(parent.regions,at);
            u32 first=part.offset>region.word ? part.offset : region.word;
            u32 region_end=region.word+region.size;
            u32 end=u32(limit)<region_end ? u32(limit) : region_end;
            if (first<end) {
                host.emit(parent.regions,at,RegionBytes(
                    part.word+(first-part.offset),
                    region.offset+(first-region.word),
                    end-first));
            }
            at+=1u64;
        }
        slot+=1u64;
    }
    if (parent.first < parent.end) { host.finish(parent); }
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
u8 impl_project_address_write_bytes(address position, u32 width, WriteProjectionHost host) on cpu
    requires nonzero(host.distinct_element) requires nonzero(host.position) requires nonzero(host.child)
    requires nonzero(host.regions) requires nonzero(host.region) {
    if (host.distinct_element(host.context, position) != 0) { return u8(0); }
    let view = host.position(host.context, position);
    if (view.kind == WritePositionKind::None) { return u8(0); }
    if (view.kind == WritePositionKind::All) { return scalar_write_mask(width); }
    u8 bytes = u8(0);
    if (view.kind == WritePositionKind::Composite) {
        usize index = 0u64;
        while (index < view.children) {
            bytes |= impl_project_address_write_bytes(host.child(position, index), width, host);
            index += 1u64;
        }
    } else {
        let regions = host.regions(host.context);
        if (regions.present == 0) { return scalar_write_mask(width); }
        usize index = 0u64;
        while (index < regions.count) {
            bytes |= impl_region_written_bytes(host.region(regions.data, position, index), width);
            index += 1u64;
        }
    }
    return bytes;
}
u32 impl_collect_memory_effect_sources(CallAccess request, EffectSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.external)
    requires nonzero(host.record) {
    u32 external = 0;
    while (true) {
        let source = host.next(host.context);
        if (source.kind == EffectSourceKind::End) { return external; }
        if (source.kind != EffectSourceKind::Position &&
            (source.kind != EffectSourceKind::External || external != 0)) { continue; }
        if (host.possible(host.context) == 0) { continue; }
        if (external == 0) { external = host.external(host.context); }
        if (source.kind == EffectSourceKind::Position) {
            let access = source.writable != 0 ? request : CallAccess::Read;
            host.record(host.context, access, writes(access) ? 1 : 0);
        }
    }
}
OptionalMemoryAccess impl_merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu {
    if (left.present == 0) { return right; }
    if (right.present != 0 && left.access != right.access) { return OptionalMemoryAccess(CallAccess::InOut, 1); }
    return left;
}
OptionalMemoryAccess impl_collect_ir_memory_sources(address known, OptionalMemoryAccess external, CallAccess request,
    IrMemorySourceHost host) on cpu requires nonzero(host.next) requires nonzero(host.external) requires nonzero(host.origin) {
    OptionalMemoryAccess result = external;
    let incoming = OptionalMemoryAccess(request, 1);
    while (true) {
        let source = host.next(host.context);
        if (source.kind == EffectSourceKind::End) { return result; }
        let merged = impl_merge_external_memory_access(result, incoming);
        let needs_external = result.present == 0 || merged.access != result.access;
        if (source.kind != EffectSourceKind::Position &&
            (source.kind != EffectSourceKind::External || !needs_external)) { continue; }
        if (needs_external && host.external(host.context) != 0) { result = merged; }
        if (source.kind == EffectSourceKind::Position) {
            host.origin(host.context, known, source.writable != 0 ? request : CallAccess::Read);
        }
    }
}
OptionalMemoryAccess impl_collect_closed_ir_memory(address known, usize count, OptionalMemoryAccess external,
    OptionalMemoryAccess incoming, address context, cfn<void,address,address,usize> origin) on cpu requires nonzero(origin) {
    usize index = 0u64;
    while (index < count) {
        origin(context, known, index);
        index += 1u64;
    }
    return impl_merge_external_memory_access(external, incoming);
}
void impl_append_ir_memory_aliases(address known, address aliases, usize count, CallAccess access,
    cfn<MemoryIrRow,address,usize,CallAccess> row) on cpu requires nonzero(row) {
    usize index = 0u64;
    while (index < count) {
        let record = row(aliases, index, access);
        impl_push_memory_effect_record(known, size_of<MemoryIrRow>(), address_of(record));
        index += 1u64;
    }
}
MemoryIrRow recorded_ir_access(address known, usize at) on cpu {
    return unsafe_position<MemoryIrRow>(unsafe_address(address_bits(known) + at * size_of<MemoryIrRow>()));
}
u32 impl_contains_ir_memory_record(address known, usize count, MemoryIrRow sought) on cpu {
    usize at = 0u64;
    while (at < count) {
        let record = recorded_ir_access(known, at);
        if (record.kind == sought.kind && record.access == sought.access &&
            record.base == sought.base && record.length == sought.length) { return 1; }
        at += 1u64;
    }
    return 0;
}
MemoryIrRow memory_ir_row(MemoryIrRows rows, usize at, MemoryIrRowsHost host) on cpu
    requires nonzero(host.local) {
    if (at < rows.known_count) { return recorded_ir_access(rows.known, at); }
    let local = host.local(host.context);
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
void impl_collect_memory_origin_aliases(MemoryAliasOrigin origin, MemoryAliasCollector collector, MemoryAliasOriginHost host) on cpu
    requires nonzero(collector.needed) requires nonzero(host.possible) requires nonzero(host.borrow) {
    if (origin.kind == MemoryAliasRoot::Other) { return; }
    if (origin.kind != MemoryAliasRoot::Borrow) {
        let data = origin.kind == MemoryAliasRoot::Data;
        let row = MemoryIrRow(data ? MemoryIrRowKind::Data : MemoryIrRowKind::Local, CallAccess::Value, origin.base, origin.length);
        let key = array<u64,3>(data ? 1u64 : 0u64, row.base, row.length);
        if (needed_memory_alias(collector, row, key) && host.possible(host.context) != 0) {
            insert_memory_alias(collector.keys, key);
        }
        return;
    }

    OrderedTree nested = OrderedTree(address(), 0u64, 0u64, 0u64);
    let parent = MemoryAliasParent(collector.keys, collector.parent);
    host.borrow(origin.borrow, MemoryAliasCollector(address_of(nested), address_of(parent), collector.context, collector.needed));
    if (nested.count != 0u64 && host.possible(host.context) != 0) {
        merge_memory_aliases(collector.keys, address_of(nested));
    }
    fact_tree_clear(address_of(nested));
}
void impl_collect_memory_borrow_aliases(MemoryAliasCollector collector, MemoryAliasBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.position) {
    while (true) {
        let kind = host.next(host.context);
        if (kind == EffectSourceKind::End) { return; }
        if (kind == EffectSourceKind::Position) { host.position(host.context, collector); }
    }
}
void impl_project_memory_aliases(MemoryAliasOrigin origin, MemoryAliasOriginHost host, address context,
    cfn<u32,address,MemoryIrRow> needed, address output, cfn<void,address,MemoryIrRow> emit) on cpu
    requires nonzero(host.possible) requires nonzero(host.borrow) requires nonzero(needed) requires nonzero(emit) {
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    impl_collect_memory_origin_aliases(origin, MemoryAliasCollector(address_of(keys), address(), context, needed), host);
    let width = size_of<MemoryAliasCell>();
    usize at = ordered_tree_first(keys, width);
    while (at != 0u64) {
        let key = unsafe_position<MemoryAliasCell>(memory_alias_cell(keys, at)).key;
        let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
        emit(output, MemoryIrRow(kind, CallAccess::Value, key[1], key[2]));
        at = ordered_tree_next(keys, width, at);
    }
    fact_tree_clear(address_of(keys));
}
extern "C" bool memory_alias_before(address left, address right, address context) on cpu {
    return memory_alias_less(unsafe_position<array<u64,3>>(left), unsafe_position<array<u64,3>>(right));
}
void impl_materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address output, MemoryIrRowsHost host) on cpu
    requires nonzero(host.local) requires nonzero(host.emit) {
    let count = rows.known_count + (rows.external_present != 0 ? rows.locals : 0u64);
    if (format == MemoryIrOutput::Call || count < 2u64) {
        usize at = 0u64;
        while (at < count) {
            host.emit(output, memory_ir_row(rows, at, host));
            at += 1u64;
        }
        return;
    }

    // Sort the actual pointer keys in the original alias-type, allocation and length order.
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    let width = size_of<array<u64,3>>();
    usize at = 0u64;
    while (at < count) {
        let row = memory_ir_row(rows, at, host);
        let key = array<u64,3>(row.kind == MemoryIrRowKind::Local ? 0u64 : 1u64, row.base, row.length);
        impl_push_memory_effect_record(address_of(keys), width, address_of(key));
        at += 1u64;
    }
    sort_rows<array<u64,3>>(keys.records, keys.count, address(), c_function(memory_alias_before));
    array<u64,3> previous = unsafe_position<array<u64,3>>(keys.records);
    at = 0u64;
    while (at < keys.count) {
        let key = unsafe_position<array<u64,3>>(unsafe_address(address_bits(keys.records) + at * width));
        if (at == 0u64 || memory_alias_less(previous, key)) {
            let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
            host.emit(output, MemoryIrRow(kind, CallAccess::Value, key[1], key[2]));
            previous = key;
        }
        at += 1u64;
    }
    fact_tree_clear(address_of(keys));
}
address memory_ir_item(codec.ir_dataflow::Span span, usize index) on cpu {
    return unsafe_address(address_bits(span.data) + index * span.stride);
}
void publish_pointer_memory(codec.ir_dataflow::Node source, address owner, MemoryIrOwner kind,
    address context, MemoryIrHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.pointer) {
    let value = host.ir.inspect(source);
    if (value.tag == INDEXED_POINTER) {
        let register = unsafe_position<usize>(value.first.data);
        host.pointer(context, owner, kind, register);
    }
}
void publish_reference_memory(codec.ir_dataflow::Node reference, address owner, MemoryIrOwner kind,
    address context, MemoryIrHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.pointer) {
    let value = host.ir.inspect(reference);
    let storage = host.ir.inspect(value.left);
    if (storage.tag == STORAGE_INDEXED) { publish_pointer_memory(storage.left, owner, kind, context, host); }
}
void impl_publish_ir_memory(codec.ir_dataflow::Span code, address context, MemoryIrHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.pointer) requires nonzero(host.child) {
    usize at = 0u64;
    while (at < code.count) {
        let owner = memory_ir_item(code, at);
        let instruction = host.ir.inspect(codec.ir_dataflow::Node(owner, N_INSTRUCTION));
        let op = instruction.tag;
        if (op == OP_INVOKE) {
            let args = host.call(context, owner);
            usize index = 0u64;
            while (index < args.count) {
                let argument = memory_ir_item(args, index);
                let view = host.ir.inspect(codec.ir_dataflow::Node(argument, N_ARGUMENT));
                if (view.tag == ARGUMENT_REFERENCE) {
                    publish_reference_memory(view.left, argument, MemoryIrOwner::Argument, context, host);
                }
                index += 1u64;
            }
        } else if (op == OP_LOAD_INDEXED || op == OP_STORE_INDEXED || op == OP_ATOMIC) {
            publish_pointer_memory(instruction.left, owner, MemoryIrOwner::Instruction, context, host);
        } else if (op == OP_POSITION_ADDRESS) {
            publish_reference_memory(instruction.left, owner, MemoryIrOwner::Instruction, context, host);
        } else if (op == OP_SCOPE || op == OP_CLEANUP) {
            impl_publish_ir_memory(host.child(owner, 0), context, host);
        } else if (op == OP_BRANCH || op == OP_LOOP_VALUE) {
            impl_publish_ir_memory(host.child(owner, 0), context, host);
            impl_publish_ir_memory(host.child(owner, 1), context, host);
        }
        at += 1u64;
    }
}
u32 impl_same_position_resource(address left, address right, ResourceIdentityHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal) {
    address a = left;
    address b = right;
    while (true) {
        let x = host.inspect(a);
        let y = host.inspect(b);
        if (x.kind == ResourceIdentityKind::Unknown || x.kind != y.kind ||
            host.equal(x.kind, x.key, y.key) == 0) { return 0; }
        if (x.kind == ResourceIdentityKind::Input || x.kind == ResourceIdentityKind::Data) { return 1; }
        a = x.parent;
        b = y.parent;
    }
}
u32 impl_memory_access_conflicts(CallAccess access, AccessConflictHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.held_count)
    requires nonzero(host.held) requires nonzero(host.descendant) requires nonzero(host.region_count)
    requires nonzero(host.region) {
    while (true) {
        let source = host.next(host.context);
        if (source == EffectSourceKind::End) { return 0; }
        if (source != EffectSourceKind::Position || host.possible(host.context) == 0) { continue; }

        // An entire held dataset also covers its elements' owned resources.
        let held_count = host.held_count(host.context);
        usize held_at = 0u64;
        while (held_at < held_count) {
            let held = host.held(host.context, held_at);
            if (held.whole_dataset != 0 && (writes(access) || writes(held.access)) &&
                host.descendant(host.context, held_at) != 0) { return 1; }
            held_at += 1u64;
        }

        let regions = host.region_count(host.context);
        usize at = 0u64;
        while (at < regions) {
            let region = host.region(host.context, at);
            let bytes = u16(region.bytes) >> u16(region.offset);
            let mask = (u16(1) << u16(region.size)) - u16(1);
            if ((bytes & mask) != u16(0)) { return 1; }
            at += 1u64;
        }
    }
}
void impl_push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width) {
    let destination = ordered_tree_prepare(records, width);
    RtlMoveMemory(destination, record, width);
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
u8 impl_memory_effect_bytes(MemoryEffectCoverage effect, MemoryEffectCoverageHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.same_element) requires nonzero(host.project) {
    let selects_reads = writes(effect.request);
    if (effect.external_present != 0 && (selects_reads || writes(effect.external))) {
        return scalar_write_mask(effect.width);
    }
    u8 bytes = u8(0);
    usize at = 0u64;
    while (at < effect.count) {
        if ((selects_reads || writes(host.access(host.context, at))) &&
            (effect.outside_element == 0 || host.same_element(host.context, at) == 0)) {
            bytes |= host.project(host.context, at);
        }
        at += 1u64;
    }
    return bytes;
}
u32 exact_written_value(u32 width, u8 all, WrittenValueHost host) on cpu
    requires nonzero(host.regions) requires nonzero(host.region) requires nonzero(host.retain) {
    let count = host.regions(host.context);
    usize at = 0u64;
    u32 exact = 0;
    while (at < count) {
        let region = host.region(host.context, at);
        if (region.bytes != u8(0)) {
            if (region.offset != 0 || region.size != width || region.bytes != all ||
                host.retain(host.context, at) == 0) {
                return 0;
            }
            exact = 1;
        }
        at += 1u64;
    }
    return exact;
}
u32 impl_written_memory_value(WrittenValueFacts facts, WrittenValueHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.project) requires nonzero(host.regions)
    requires nonzero(host.region) requires nonzero(host.retain) requires nonzero(host.merge) {
    if (writes(facts.external)) { return 1; }
    let all = scalar_write_mask(facts.width);
    usize at = 0u64;
    while (at < facts.count) {
        if (writes(host.access(host.context, at))) {
            let source = host.project(host.context, at);
            if (source.bytes != u8(0)) {
                u32 exact = 0;
                if (source.proof != 0) { exact = exact_written_value(facts.width, all, host); }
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
                host.merge(host.context, WrittenValueBits(changed, kept, ordered, exact, partial_integer));
            }
        }
        at += 1u64;
    }
    return 0;
}
