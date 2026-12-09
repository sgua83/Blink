module bootstrap.source_writes_loop;
import blink.windows.native_rows;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.proof_facts;

T node<T>(StorageView storage, u64 offset) on cpu {
    return unsafe_position<T>(at(storage.nodes, offset));
}
struct LoopSlotCell { OrderedNode node; usize slot; };
struct LoopSlotSearch { usize parent; i32 order; };
LoopSlotSearch find_loop_slot(OrderedTree tree, usize slot) on cpu {
    usize current = tree.root;
    usize parent = 0u64;
    i32 order = i32(1);
    while (current != 0u64) {
        let row = unsafe_address(address_bits(tree.records) + (current - 1u64) * size_of<LoopSlotCell>());
        let cell = unsafe_position<LoopSlotCell>(row);
        if (slot == cell.slot) { return LoopSlotSearch(current, i32(0)); }
        order = slot < cell.slot ? i32(-1) : i32(1);
        parent = current;
        current = order < 0 ? cell.node.left : cell.node.right;
    }
    return LoopSlotSearch(parent, order);
}
u32 impl_has_loop_slot(address slots, usize slot) on cpu {
    return u32(find_loop_slot(unsafe_position<OrderedTree>(slots), slot).order == 0);
}
void impl_insert_loop_slot(inout OrderedTree slots, usize slot) on cpu {
    let selected = find_loop_slot(slots, slot);
    if (selected.order == 0) { return; }
    let owner = unsafe_address(address_bits(address_of(slots)));
    let cell = ordered_tree_prepare(owner, size_of<LoopSlotCell>());
    unsafe_position<LoopSlotCell>(cell).slot = slot;
    ordered_tree_publish(owner, size_of<LoopSlotCell>(), selected.parent, selected.order);
}
void push_loop_storage(inout LoopStorage storage, StorageWrite written) on cpu {
    unsafe_position<StorageWrite>(append_loop_row(storage,size_of<StorageWrite>())) = written;
}
void impl_project_loop_storage(inout LoopStorage output, LoopStorageHost host, usize count, u32 constant_index, u32 index) on cpu
    requires nonzero(host.site) requires nonzero(host.start_parts) requires nonzero(host.next_part) {
    usize location = 0u64;
    while (location < count) {
        let site = host.site(host.context, location);
        if (site.descendants != 0) {
            push_loop_storage(output, StorageWrite(site.root, LoopBytes(0u64, 0u64), StorageWriteKind::Descendants));
        } else if (site.declared == 0 || constant_index == 0) {
            push_loop_storage(output, StorageWrite(site.root, LoopBytes(0u64, 0u64), StorageWriteKind::Frame));
        } else {
            let stride = host.start_parts(host.context, location);
            // All terms are u32. Their product has room for both additions.
            let element = u64(index) * u64(stride);
            while (true) {
                let part = host.next_part(host.context);
                if (part.present == 0) { break; }
                let begin = element + u64(part.word);
                push_loop_storage(output, StorageWrite(site.root, LoopBytes(begin, begin + u64(part.width)), StorageWriteKind::Bytes));
            }
        }
        location += 1u64;
    }
}
LoopBytes loop_array_elements(u64 length, u32 exact, u32 index) on cpu {
    if (exact == 0) { return LoopBytes(0u64, length); }
    let element = u64(index);
    if (element < length) { return LoopBytes(element, element + 1u64); }
    return LoopBytes(0u64, 0u64);
}
bool loop_part_matches(LoopLayoutPart source, LoopLayoutPart target, u32 offset) on cpu {
    return source.scalar == target.scalar && source.word == target.word + offset;
}
void impl_loop_field_rows(address indices, usize count, LoopRowsOutput output) on cpu
    requires nonzero(output.append) {
    usize row = 0u64;
    while (row < count) {
        let selected = unsafe_position<usize>(unsafe_address(address_bits(indices) + row * size_of<usize>()));
        output.append(output.context, row, selected);
        row += 1u64;
    }
}
void impl_loop_array_rows(u32 length, usize width, u32 exact, u32 index, LoopRowsOutput output) on cpu
    requires nonzero(output.append) {
    let elements = loop_array_elements(u64(length), exact, index);
    usize row = 0u64;
    while (row < width) {
        u64 element = elements.begin;
        while (element < elements.end) {
            output.append(output.context, row, element * width + row);
            element += 1u64;
        }
        row += 1u64;
    }
}
void impl_loop_layout_rows(LoopLayoutInput layout, u32 offset, LoopRowsOutput output) on cpu
    requires nonzero(layout.part) requires nonzero(output.append) {
    usize row = 0u64;
    while (row < layout.count) {
        let target = layout.part(layout.context, 1, row);
        usize selected = 0u64;
        while (!loop_part_matches(layout.part(layout.context, 0, selected), target, offset)) {
            selected += 1u64;
        }
        output.append(output.context, row, selected);
        row += 1u64;
    }
}
u32 impl_loop_layout_covers(LoopLayoutInput layout, u32 offset, LoopRowsInput rows) on cpu
    requires nonzero(layout.part) requires nonzero(rows.read) {
    usize row = 0u64;
    let count = min(layout.count, rows.count);
    while (row < count) {
        let target = layout.part(layout.context, 1, row);
        let candidates = rows.read(rows.context, row);
        usize candidate = 0u64;
        while (candidate < candidates.count) {
            let selected = unsafe_position<usize>(unsafe_address(
                address_bits(candidates.values) + candidate * size_of<usize>()));
            if (loop_part_matches(layout.part(layout.context, 0, selected), target, offset)) { break; }
            candidate += 1u64;
        }
        if (candidate == candidates.count) { return 0; }
        row += 1u64;
    }
    return 1;
}
LoopProjectionRequest impl_advance_loop_projection(inout LoopProjectionCursor cursor,
    inout LoopStorage storage, usize count, LoopProjectionHost host) on cpu
    requires nonzero(host.write) requires nonzero(host.contents) {
    while (cursor.next < count) {
        let index = cursor.next;
        cursor.next += 1u64;
        let write = host.write(host.context, index);
        if (write.kind == LoopWriteKind::Move) { continue; }
        if (write.kind == LoopWriteKind::External || write.address_write != 0) {
            cursor.unknown_storage = 1;
            cursor.external = 1;
        } else if (write.kind == LoopWriteKind::Memory) {
            return LoopProjectionRequest(index, LoopProjectionAction::Memory);
        } else if (write.iterator != 0) {
            cursor.unknown_storage = 1;
        } else if (write.kind == LoopWriteKind::Contents) {
            let contents = host.contents(host.context, index);
            if (contents.found != 0 && contents.owns_resources == 0) {
                push_loop_storage(storage, StorageWrite(contents.root, LoopBytes(0u64, 0u64), StorageWriteKind::Frame));
            } else {
                cursor.unknown_storage = 1;
            }
        } else {
            return LoopProjectionRequest(index, LoopProjectionAction::Position);
        }
    }
    return LoopProjectionRequest(0u64, LoopProjectionAction::Done);
}
void impl_record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu {
    cursor.unknown_storage |= u32(located == 0);
}
LoopMemoryRequest impl_advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
    inout OrderedTree locals, usize origins, LoopMemoryHost host, u32 resolved, u32 located) on cpu
    requires nonzero(host.origin) requires nonzero(host.resource) requires nonzero(host.owner) {
    if (resolved == 0) {
        projection.unknown_storage = 1;
        projection.external = 1;
        return LoopMemoryRequest(address(), address());
    }

    if (cursor.origin != address()) {
        cursor.located |= located;
        let input = host.resource(host.context, 0);
        if (input != address()) { return LoopMemoryRequest(cursor.origin, input); }
        impl_record_loop_resource(projection, cursor.located);
        cursor.origin = address();
    }
    while (cursor.next < origins) {
        let origin = host.origin(host.context, cursor.next);
        cursor.next += 1u64;
        if (origin.resource == 0) {
            projection.unknown_storage |= origin.active;
            continue;
        }
        let input = host.resource(host.context, 1);
        if (input != address()) {
            cursor.origin = origin.source;
            cursor.located = 0;
            return LoopMemoryRequest(cursor.origin, input);
        }
        impl_record_loop_resource(projection, 0);
    }

    while (true) {
        let owner = host.owner(host.context);
        if (owner.present == 0) { break; }
        if (owner.position == LoopPosition::Local) {
            usize index = 0u64;
            while (index < owner.count) {
                let component = unsafe_position<usize>(unsafe_address(address_bits(owner.components) + index * size_of<usize>()));
                let slot = unsafe_position<usize>(unsafe_address(address_bits(owner.slots) + component * size_of<usize>()));
                impl_insert_loop_slot(locals, slot);
                index += 1u64;
            }
        } else if (owner.count != 0u64) {
            projection.unknown_storage = 1;
            projection.external |= u32(owner.position == LoopPosition::Reference);
        }
    }
    return LoopMemoryRequest(address(), address());
}
void impl_record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu {
    if (has_binding == 0) {
        cursor.unknown_storage |= u32(direct == 0);
    } else if (position != LoopPosition::Local || written == 0) {
        cursor.unknown_storage = 1;
        cursor.external |= u32(position == LoopPosition::Reference);
    }
}
LoopElementRequest impl_advance_loop_elements(inout LoopElementCursor cursor, usize count,
    LoopElementInput input) on cpu requires nonzero(input.write) {
    while (cursor.next < count) {
        let index = cursor.next;
        cursor.next += 1u64;
        let write = input.write(input.context, index);
        if (write.kind == LoopWriteKind::Move) { continue; }
        if (write.kind == LoopWriteKind::Memory) {
            cursor.raw = 1;
            if (write.memory != address()) { return LoopElementRequest(index, LoopElementWrite::Bytes, write.memory); }
            cursor.deferred = 1;
            return LoopElementRequest(index, LoopElementWrite::Unknown, address());
        }
        if (write.kind == LoopWriteKind::External) {
            cursor.raw = 1;
            return LoopElementRequest(index, LoopElementWrite::Unknown, address());
        }
        if (write.kind == LoopWriteKind::Contents) {
            return LoopElementRequest(index, LoopElementWrite::Contents, address());
        }
        cursor.raw |= write.address_write;
        return LoopElementRequest(index, LoopElementWrite::Position, address());
    }
    return LoopElementRequest(0u64, LoopElementWrite::Done, address());
}
address application_write_source(ApplicationWriteSpan sources, usize index) on cpu {
    return unsafe_address(address_bits(sources.items) + index * size_of<IdentityKey>());
}
bool application_write_aliases(ApplicationWriteSpan actual, ApplicationWriteSpan sources) on cpu {
    usize index = 0u64;
    while (index < actual.count) {
        let identity = application_write_source(actual, index);
        usize source = 0u64;
        while (source < sources.count) {
            if (order_identity(identity, application_write_source(sources, source)) == 0) { return true; }
            source += 1u64;
        }
        index += 1u64;
    }
    return false;
}
u32 application_write_word(ApplicationWriteSpan words, usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(words.items) + index * size_of<u32>()));
}
bool application_word_written(ApplicationWriteSpan changed, u32 word) on cpu {
    usize index = 0u64;
    while (index < changed.count) {
        if (application_write_word(changed, index) == word) { return true; }
        index += 1u64;
    }
    return false;
}
void impl_forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
    ApplicationWriteHost host) on cpu requires nonzero(host.next) requires nonzero(host.forget) {
    if (sources.count == 0u64 || changed.count == 0u64) { return; }
    address components = address();
    usize capacity = 0u64;
    ApplicationWriteSlot slot = host.next(host.context);
    while (slot.present != 0) {
        if (application_write_aliases(slot.sources, sources)) {
            usize count = 0u64;
            usize component = 0u64;
            while (component < slot.words.count) {
                if (application_word_written(changed, application_write_word(slot.words, component))) {
                    if (count == capacity) {
                        // The consumer borrows this initialized prefix as a native slice.
                        let limit = 9223372036854775807u64 / size_of<usize>();
                        if (count == limit) { abort_memory(); }
                        capacity = min(limit, max(8u64, capacity * 2u64));
                        components = realloc_bytes(components, capacity * size_of<usize>());
                        if (components == address()) { abort_memory(); }
                    }
                    unsafe_position<usize>(unsafe_address(address_bits(components) + count * size_of<usize>())) = component;
                    count += 1u64;
                }
                component += 1u64;
            }
            if (count != 0u64) { host.forget(host.context, components, count, slot.width); }
        }
        slot = host.next(host.context);
    }
    free_bytes(components);
}
WriteIndexRange impl_write_index_range(u32 constant, u32 index) on cpu {
    if (constant != 0) { return WriteIndexRange(index, index); }
    return WriteIndexRange(0, 0xffffffff);
}
AddressElementStep impl_advance_address_element(AddressElementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) {
    AddressElementOrigin source = host.next(host.context);
    while (source.kind != AddressElementKind::End) {
        if (source.kind != AddressElementKind::Ignore && source.writable != 0
            && host.possible(source.condition) != 0) {
            return AddressElementStep(source, impl_write_index_range(source.constant, source.index));
        }
        source = host.next(host.context);
    }
    return AddressElementStep(source, WriteIndexRange(0, 0));
}
void impl_select_write_components(usize count, address words, usize word_count, u32 memory,
    WriteComponentHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.written) requires nonzero(host.emit) {
    if (memory != 0) {
        usize component = 0u64;
        while (component < count) {
            if (host.written(host.context, component) != 0) { host.emit(host.context, component); }
            component += 1u64;
        }
        return;
    }

    usize index = 0u64;
    while (index < word_count) {
        let word = unsafe_position<u32>(unsafe_address(address_bits(words) + index * size_of<u32>()));
        usize component = 0u64;
        while (component < count) {
            if (host.word(host.context, component) == word) {
                host.emit(host.context, component);
                break;
            }
            component += 1u64;
        }
        index += 1u64;
    }
}
bool same_loop_name(bootstrap.c_function::Text left, bootstrap.c_function::Text right) on cpu {
    if (right.bytes == address() || left.length != right.length) { return false; }
    u64 offset = 0u64;
    while (offset < left.length) {
        if (unsafe_position<u8>(unsafe_address(address_bits(left.bytes) + offset)) !=
            unsafe_position<u8>(unsafe_address(address_bits(right.bytes) + offset))) { return false; }
        offset += 1u64;
    }
    return true;
}
LoopRebind impl_select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
    usize count, LoopRebindInput input) on cpu requires nonzero(input.target) {
    if (borrowed == LoopResourceBorrow::Held) { return LoopRebind::Keep; }
    if (borrowed == LoopResourceBorrow::Check) { return LoopRebind::Borrow; }
    usize index = 0u64;
    while (index < count) {
        if (same_loop_name(name, input.target(input.context, index))) { return LoopRebind::Forget; }
        index += 1u64;
    }
    return LoopRebind::Keep;
}
LoopComponentRequest impl_advance_loop_components(inout LoopComponentCursor cursor,
    read LoopComponentOwner owner, usize count, LoopComponentInput writes, u32 same_element) on cpu
    requires nonzero(writes.kind) {
    if (cursor.phase == LoopComponentPhase::Begin) {
        cursor.phase = LoopComponentPhase::Scan;
        if (owner.conditional != 0 && owner.owned != 0 && owner.unsigned_scalar != 0
            && (owner.position == LoopPosition::Local || owner.position == LoopPosition::Reference)) {
            return LoopComponentRequest(0u64, LoopComponentWrite::Done);
        }
    } else if (cursor.phase == LoopComponentPhase::Inspect) {
        cursor.phase = LoopComponentPhase::Scan;
        if (same_element == 0) {
            return LoopComponentRequest(cursor.next - 1u64, LoopComponentWrite::Position);
        }
    }

    while (cursor.next < count) {
        let index = cursor.next;
        cursor.next += 1u64;
        let kind = writes.kind(writes.context, index);
        if (kind == LoopWriteKind::Move) { continue; }
        if (kind == LoopWriteKind::External) { return LoopComponentRequest(index, LoopComponentWrite::All); }
        if (kind == LoopWriteKind::Memory) {
            let action = owner.cursor != 0 ? LoopComponentWrite::OutsideElement : LoopComponentWrite::Memory;
            return LoopComponentRequest(index, action);
        }
        if (kind == LoopWriteKind::Contents) { return LoopComponentRequest(index, LoopComponentWrite::Contents); }
        if (owner.cursor != 0) {
            cursor.phase = LoopComponentPhase::Inspect;
            return LoopComponentRequest(index, LoopComponentWrite::Inspect);
        }
        return LoopComponentRequest(index, LoopComponentWrite::Position);
    }
    return LoopComponentRequest(0u64, LoopComponentWrite::Done);
}
void impl_apply_loop_proof(u32 raw, u32 deferred, u32 scoped, u32 entry,
    usize count, LoopProofHost host) on cpu
    requires nonzero(host.deferred) requires nonzero(host.external) requires nonzero(host.forget) {
    if (scoped != 0 && deferred != 0) { host.deferred(host.context); }
    if (count == 0u64) { return; }
    if (scoped == 0 && raw != 0) { host.external(host.context); }
    host.forget(host.context, u32(scoped != 0 && entry != 0));
}
usize proof_component(address components, usize index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(components) + index * size_of<usize>()));
}
bool written_element_component(address writes, usize count, usize component) on cpu {
    usize index = 0u64;
    while (index < count) {
        if (proof_component(writes, index) == component) { return true; }
        index += 1u64;
    }
    return false;
}
bool written_element_origin(address registers, address writes, usize count, usize component) on cpu {
    usize index = 0u64;
    while (index < count) {
        usize written = proof_component(writes, index);
        if (proof_component(registers, written) == component) { return true; }
        index += 1u64;
    }
    return false;
}
void bind_element_origin_row(ElementOriginHost host, usize component, usize target, address registers,
    address writes, usize count) on cpu
    requires nonzero(host.row) requires nonzero(host.next) requires nonzero(host.keep) {
    host.row(host.context, component);
    ElementOriginSource origin = host.next(host.context);
    while (origin.identity != address()) {
        if (registers == address() || origin.element == 0 || !written_element_origin(registers, writes, count, origin.component)) {
            host.keep(host.context, origin.identity, target, u32(registers == address()));
        }
        origin = host.next(host.context);
    }
}
void impl_bind_element_origins(address registers, usize width, address writes, usize count,
    ElementOriginHost host) on cpu
    requires nonzero(host.row) requires nonzero(host.next) requires nonzero(host.keep) requires nonzero(host.discard) {
    if (registers == address()) {
        usize index = 0u64;
        while (index < count) {
            bind_element_origin_row(host, index, proof_component(writes, index), registers, writes, count);
            index += 1u64;
        }
        return;
    }

    usize index = 0u64;
    while (index < count) {
        let component = proof_component(writes, index);
        host.discard(host.context, proof_component(registers, component));
        index += 1u64;
    }

    usize component = 0u64;
    while (component < width) {
        if (!written_element_component(writes, count, component)) {
            bind_element_origin_row(host, component, component, registers, writes, count);
        }
        component += 1u64;
    }
}
void impl_loop_deferred_components(LoopProofWords layout, LoopProofMetadata metadata,
    LoopProofOutput output) on cpu
    requires nonzero(layout.word) requires nonzero(metadata.range) requires nonzero(output.apply) {
    usize component = 0u64;
    while (component < layout.count) {
        let word = u64(layout.word(layout.context, component));
        usize index = 0u64;
        while (index < metadata.count) {
            let range = metadata.range(metadata.context, index);
            if (range.begin <= word && word < range.end) { break; }
            index += 1u64;
        }
        if (index == metadata.count) { output.apply(output.context, component); }
        component += 1u64;
    }
}
void impl_loop_external_components(address selected, usize count, LoopProofWords layout,
    LoopProofFields fields, LoopProofOutput output) on cpu
    requires nonzero(layout.word) requires nonzero(fields.field) requires nonzero(output.apply) {
    usize index = 0u64;
    while (index < fields.count) {
        let field = fields.field(fields.context, index);
        index += 1u64;
        if (field.present == 0) { continue; }
        usize component = 0u64;
        while (layout.word(layout.context, component) != field.word) { component += 1u64; }
        usize candidate = 0u64;
        while (candidate < count) {
            if (proof_component(selected, candidate) == component) {
                output.apply(output.context, component);
                break;
            }
            candidate += 1u64;
        }
    }
}
void impl_loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals,
    LoopProofOutput output) on cpu requires nonzero(output.apply) {
    usize index = 0u64;
    while (index < count) {
        let component = proof_component(selected, index);
        if (find_loop_slot(locals, proof_component(slots, component)).order != 0) {
            output.apply(output.context, component);
        }
        index += 1u64;
    }
}
