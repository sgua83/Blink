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
extern "C" u32 impl_has_loop_slot(address slots, usize slot) on cpu {
    return u32(find_loop_slot(unsafe_position<OrderedTree>(slots), slot).order == 0);
}
extern "C" void impl_insert_loop_slot(inout OrderedTree slots, usize slot) on cpu {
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
void push_loop_index(inout LoopStorage storage, usize value) on cpu {
    unsafe_position<usize>(append_loop_row(storage, size_of<usize>())) = value;
}
void push_loop_row_pair(inout LoopStorage storage, usize row, usize selected) on cpu {
    unsafe_position<LoopRowPair>(append_loop_row(storage, size_of<LoopRowPair>())) = LoopRowPair(row, selected);
}
extern "C" void impl_project_loop_storage(inout LoopStorage output, address locations, usize count,
    cfn<LoopStorageSite,address,usize> ensures memory(read) site,
    address parts, usize part_count, u32 constant_index, u32 index) on cpu
    requires nonzero(site) {
    usize location = 0u64;
    while (location < count) {
        let info = site(locations, location);
        if (info.descendants != 0) {
            push_loop_storage(output, StorageWrite(info.root, LoopBytes(0u64, 0u64), StorageWriteKind::Descendants));
        } else if (info.declared == 0 || constant_index == 0) {
            push_loop_storage(output, StorageWrite(info.root, LoopBytes(0u64, 0u64), StorageWriteKind::Frame));
        } else {
            // All terms are u32. Their product has room for both additions.
            let element = u64(index) * u64(info.stride);
            usize at = 0u64;
            while (at < part_count) {
                let part = unsafe_position<LoopStoragePart>(unsafe_address(address_bits(parts) + at * size_of<LoopStoragePart>()));
                let begin = element + u64(part.word);
                push_loop_storage(output, StorageWrite(info.root, LoopBytes(begin, begin + u64(part.width)), StorageWriteKind::Bytes));
                at += 1u64;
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
u8 component_scalar_at(address parts, usize index, usize stride, usize scalar_offset) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(parts) + index * stride + scalar_offset));
}
u32 component_word_at(address parts, usize index, usize stride, usize word_offset) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(parts) + index * stride + word_offset));
}
bool loop_part_matches(address source, usize source_index, address target, usize target_index,
    usize stride, usize scalar_offset, usize word_offset, u32 offset) on cpu {
    return component_scalar_at(source, source_index, stride, scalar_offset)
        == component_scalar_at(target, target_index, stride, scalar_offset)
        && component_word_at(source, source_index, stride, word_offset)
        == component_word_at(target, target_index, stride, word_offset) + offset;
}
extern "C" LoopStorage impl_loop_field_rows(address indices, usize count) on cpu {
    LoopStorage output = LoopStorage(address(), 0u64, 0u64);
    reserve_loop_rows(output, count, size_of<LoopRowPair>());
    usize row = 0u64;
    while (row < count) {
        let selected = unsafe_position<usize>(unsafe_address(address_bits(indices) + row * size_of<usize>()));
        push_loop_row_pair(output, row, selected);
        row += 1u64;
    }
    return output;
}
extern "C" LoopStorage impl_loop_array_rows(u32 length, usize width, u32 exact, u32 index) on cpu {
    LoopStorage output = LoopStorage(address(), 0u64, 0u64);
    let elements = loop_array_elements(u64(length), exact, index);
    usize row = 0u64;
    while (row < width) {
        u64 element = elements.begin;
        while (element < elements.end) {
            push_loop_row_pair(output, row, element * width + row);
            element += 1u64;
        }
        row += 1u64;
    }
    return output;
}
extern "C" LoopStorage loop_layout_rows(address source, address target, usize count, usize stride,
    usize scalar_offset, usize word_offset, u32 offset) on cpu {
    LoopStorage output = LoopStorage(address(), 0u64, 0u64);
    reserve_loop_rows(output, count, size_of<usize>());
    usize row = 0u64;
    while (row < count) {
        usize selected = 0u64;
        while (!loop_part_matches(source, selected, target, row, stride, scalar_offset, word_offset, offset)) {
            selected += 1u64;
        }
        push_loop_index(output, selected);
        row += 1u64;
    }
    return output;
}
extern "C" u32 loop_layout_covers(address source, address target, usize count, usize stride,
    usize scalar_offset, usize word_offset, u32 offset,
    address rows, usize row_count, cfn<LoopRowInput,address,usize> read) on cpu requires nonzero(read) {
    usize row = 0u64;
    let total = min(count, row_count);
    while (row < total) {
        let candidates = read(rows, row);
        usize candidate = 0u64;
        while (candidate < candidates.count) {
            let selected = unsafe_position<usize>(unsafe_address(
                address_bits(candidates.values) + candidate * size_of<usize>()));
            if (loop_part_matches(source, selected, target, row, stride, scalar_offset, word_offset, offset)) { break; }
            candidate += 1u64;
        }
        if (candidate == candidates.count) { return 0; }
        row += 1u64;
    }
    return 1;
}
extern "C" LoopProjectionRequest impl_advance_loop_projection(inout LoopProjectionCursor cursor,
    inout LoopStorage storage, usize count, address context,
    cfn<LoopWriteInfo,address,usize> write,
    cfn<LoopContentsInfo,address,usize> ensures memory(read) contents) on cpu
    requires nonzero(write) requires nonzero(contents) {
    while (cursor.next < count) {
        let index = cursor.next;
        cursor.next += 1u64;
        let info = write(context, index);
        if (info.kind == LoopWriteKind::Move) { continue; }
        if (info.kind == LoopWriteKind::External || info.address_write != 0) {
            cursor.unknown_storage = 1;
            cursor.external = 1;
        } else if (info.kind == LoopWriteKind::Memory) {
            return LoopProjectionRequest(index, LoopProjectionAction::Memory);
        } else if (info.iterator != 0) {
            cursor.unknown_storage = 1;
        } else if (info.kind == LoopWriteKind::Contents) {
            let item = contents(context, index);
            if (item.found != 0 && item.owns_resources == 0) {
                push_loop_storage(storage, StorageWrite(item.root, LoopBytes(0u64, 0u64), StorageWriteKind::Frame));
            } else {
                cursor.unknown_storage = 1;
            }
        } else {
            return LoopProjectionRequest(index, LoopProjectionAction::Position);
        }
    }
    return LoopProjectionRequest(0u64, LoopProjectionAction::Done);
}
extern "C" void impl_record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu {
    cursor.unknown_storage |= u32(located == 0);
}
extern "C" LoopMemoryRequest impl_advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
    inout OrderedTree locals, usize origins, address context,
    cfn<LoopMemoryOrigin,address,usize> ensures memory(read) origin,
    cfn<address,address,u32> resource, cfn<LoopMemoryOwner,address> owner,
    u32 resolved, u32 located) on cpu
    requires nonzero(origin) requires nonzero(resource) requires nonzero(owner) {
    if (resolved == 0) {
        projection.unknown_storage = 1;
        projection.external = 1;
        return LoopMemoryRequest(address(), address());
    }

    if (cursor.origin != address()) {
        cursor.located |= located;
        let input = resource(context, 0);
        if (input != address()) { return LoopMemoryRequest(cursor.origin, input); }
        impl_record_loop_resource(projection, cursor.located);
        cursor.origin = address();
    }
    while (cursor.next < origins) {
        let item = origin(context, cursor.next);
        cursor.next += 1u64;
        if (item.resource == 0) {
            projection.unknown_storage |= item.active;
            continue;
        }
        let input = resource(context, 1);
        if (input != address()) {
            cursor.origin = item.source;
            cursor.located = 0;
            return LoopMemoryRequest(cursor.origin, input);
        }
        impl_record_loop_resource(projection, 0);
    }

    while (true) {
        let entry = owner(context);
        if (entry.present == 0) { break; }
        if (entry.position == LoopPosition::Local) {
            usize index = 0u64;
            while (index < entry.count) {
                let component = unsafe_position<usize>(unsafe_address(address_bits(entry.components) + index * size_of<usize>()));
                let slot = unsafe_position<usize>(unsafe_address(address_bits(entry.slots) + component * size_of<usize>()));
                impl_insert_loop_slot(locals, slot);
                index += 1u64;
            }
        } else if (entry.count != 0u64) {
            projection.unknown_storage = 1;
            projection.external |= u32(entry.position == LoopPosition::Reference);
        }
    }
    return LoopMemoryRequest(address(), address());
}
extern "C" void impl_record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu {
    if (has_binding == 0) {
        cursor.unknown_storage |= u32(direct == 0);
    } else if (position != LoopPosition::Local || written == 0) {
        cursor.unknown_storage = 1;
        cursor.external |= u32(position == LoopPosition::Reference);
    }
}
LoopWriteEntry loop_write_entry(address writes, usize index) on cpu {
    return unsafe_position<LoopWriteEntry>(unsafe_address(address_bits(writes) + index * size_of<LoopWriteEntry>()));
}
extern "C" LoopElementRequest impl_advance_loop_elements(inout LoopElementCursor cursor,
    address writes, usize count) on cpu {
    while (cursor.next < count) {
        let index = cursor.next;
        cursor.next += 1u64;
        let info = loop_write_entry(writes, index);
        if (info.kind == LoopWriteKind::Move) { continue; }
        if (info.kind == LoopWriteKind::Memory) {
            cursor.raw = 1;
            if (info.memory != address()) { return LoopElementRequest(index, LoopElementWrite::Bytes, info.memory); }
            cursor.deferred = 1;
            return LoopElementRequest(index, LoopElementWrite::Unknown, address());
        }
        if (info.kind == LoopWriteKind::External) {
            cursor.raw = 1;
            return LoopElementRequest(index, LoopElementWrite::Unknown, address());
        }
        if (info.kind == LoopWriteKind::Contents) {
            return LoopElementRequest(index, LoopElementWrite::Contents, address());
        }
        cursor.raw |= info.address_write;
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
extern "C" void impl_forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
    address context, cfn<ApplicationWriteSlot,address> next_slot,
    cfn<void,address,address,usize,usize> forget_slot) on cpu
    requires nonzero(next_slot) requires nonzero(forget_slot) {
    if (sources.count == 0u64 || changed.count == 0u64) { return; }
    address components = address();
    usize capacity = 0u64;
    ApplicationWriteSlot slot = next_slot(context);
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
            if (count != 0u64) { forget_slot(context, components, count, slot.width); }
        }
        slot = next_slot(context);
    }
    free_bytes(components);
}
extern "C" WriteIndexRange impl_write_index_range(u32 constant, u32 index) on cpu {
    if (constant != 0) { return WriteIndexRange(index, index); }
    return WriteIndexRange(0, 0xffffffff);
}
extern "C" usize impl_select_write_components(address components, usize count, usize stride, usize word_offset,
    address words, usize word_count, u32 memory, address context,
    cfn<u32,address,usize> written, address out_components) on cpu
    requires nonzero(written) {
    usize output_count = 0u64;
    if (memory != 0) {
        usize component = 0u64;
        while (component < count) {
            if (written(context, component) != 0) {
                unsafe_position<usize>(unsafe_address(address_bits(out_components) + output_count * size_of<usize>())) = component;
                output_count += 1u64;
            }
            component += 1u64;
        }
        return output_count;
    }

    usize index = 0u64;
    while (index < word_count) {
        let word = unsafe_position<u32>(unsafe_address(address_bits(words) + index * size_of<u32>()));
        usize component = 0u64;
        while (component < count) {
            let component_word = unsafe_position<u32>(unsafe_address(address_bits(components) + component * stride + word_offset));
            if (component_word == word) {
                unsafe_position<usize>(unsafe_address(address_bits(out_components) + output_count * size_of<usize>())) = component;
                output_count += 1u64;
                break;
            }
            component += 1u64;
        }
        index += 1u64;
    }
    return output_count;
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
extern "C" LoopRebind impl_select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
    address writes, usize count) on cpu {
    if (borrowed == LoopResourceBorrow::Held) { return LoopRebind::Keep; }
    if (borrowed == LoopResourceBorrow::Check) { return LoopRebind::Borrow; }
    usize index = 0u64;
    while (index < count) {
        if (same_loop_name(name, loop_write_entry(writes, index).target)) { return LoopRebind::Forget; }
        index += 1u64;
    }
    return LoopRebind::Keep;
}
extern "C" LoopComponentRequest impl_advance_loop_components(inout LoopComponentCursor cursor,
    read LoopComponentOwner owner, address writes, usize count, u32 same_element) on cpu {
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
        let write_kind = loop_write_entry(writes, index).kind;
        if (write_kind == LoopWriteKind::Move) { continue; }
        if (write_kind == LoopWriteKind::External) { return LoopComponentRequest(index, LoopComponentWrite::All); }
        if (write_kind == LoopWriteKind::Memory) {
            let action = owner.cursor != 0 ? LoopComponentWrite::OutsideElement : LoopComponentWrite::Memory;
            return LoopComponentRequest(index, action);
        }
        if (write_kind == LoopWriteKind::Contents) { return LoopComponentRequest(index, LoopComponentWrite::Contents); }
        if (owner.cursor != 0) {
            cursor.phase = LoopComponentPhase::Inspect;
            return LoopComponentRequest(index, LoopComponentWrite::Inspect);
        }
        return LoopComponentRequest(index, LoopComponentWrite::Position);
    }
    return LoopComponentRequest(0u64, LoopComponentWrite::Done);
}
extern "C" LoopProofPlan impl_loop_proof_plan(u32 raw, u32 deferred, u32 scoped, u32 entry, usize count) on cpu {
    let run_deferred = u32(scoped != 0 && deferred != 0);
    if (count == 0u64) { return LoopProofPlan(run_deferred, 0, 0, 0); }
    return LoopProofPlan(run_deferred, u32(scoped == 0 && raw != 0), 1, u32(scoped != 0 && entry != 0));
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
void bind_element_origin_row(address context, cfn<void,address,usize> row,
    cfn<ElementOriginSource,address> next, cfn<void,address,address,usize,u32> keep,
    usize component, usize target, address registers, address writes, usize count) on cpu
    requires nonzero(row) requires nonzero(next) requires nonzero(keep) {
    row(context, component);
    ElementOriginSource origin = next(context);
    while (origin.identity != address()) {
        if (registers == address() || origin.element == 0 || !written_element_origin(registers, writes, count, origin.component)) {
            keep(context, origin.identity, target, u32(registers == address()));
        }
        origin = next(context);
    }
}
extern "C" void bind_element_origins(address registers, usize width, address writes, usize count,
    address context, cfn<void,address,usize> row, cfn<ElementOriginSource,address> next,
    cfn<void,address,address,usize,u32> keep, cfn<void,address,usize> discard) on cpu
    requires nonzero(row) requires nonzero(next) requires nonzero(keep) requires nonzero(discard) {
    if (registers == address()) {
        usize index = 0u64;
        while (index < count) {
            bind_element_origin_row(context, row, next, keep, index, proof_component(writes, index), registers, writes, count);
            index += 1u64;
        }
        return;
    }

    usize index = 0u64;
    while (index < count) {
        let component = proof_component(writes, index);
        discard(context, proof_component(registers, component));
        index += 1u64;
    }

    usize component = 0u64;
    while (component < width) {
        if (!written_element_component(writes, count, component)) {
            bind_element_origin_row(context, row, next, keep, component, component, registers, writes, count);
        }
        component += 1u64;
    }
}
extern "C" LoopStorage loop_deferred_components(address components, usize word_count, usize stride, usize word_offset,
    address ranges, usize range_count) on cpu {
    LoopStorage output = LoopStorage(address(), 0u64, 0u64);
    usize component = 0u64;
    while (component < word_count) {
        let word = u64(component_word_at(components, component, stride, word_offset));
        usize index = 0u64;
        while (index < range_count) {
            let range = unsafe_position<LoopBytes>(unsafe_address(address_bits(ranges) + index * size_of<LoopBytes>()));
            if (range.begin <= word && word < range.end) { break; }
            index += 1u64;
        }
        if (index == range_count) { push_loop_index(output, component); }
        component += 1u64;
    }
    return output;
}
extern "C" LoopStorage loop_external_components(address selected, usize count, address components, usize stride, usize word_offset,
    address fields, usize field_count) on cpu {
    LoopStorage output = LoopStorage(address(), 0u64, 0u64);
    usize index = 0u64;
    while (index < field_count) {
        let field = unsafe_position<LoopProofField>(unsafe_address(address_bits(fields) + index * size_of<LoopProofField>()));
        index += 1u64;
        if (field.present == 0) { continue; }
        usize component = 0u64;
        while (component_word_at(components, component, stride, word_offset) != field.word) { component += 1u64; }
        usize candidate = 0u64;
        while (candidate < count) {
            if (proof_component(selected, candidate) == component) {
                push_loop_index(output, component);
                break;
            }
            candidate += 1u64;
        }
    }
    return output;
}
extern "C" LoopStorage impl_loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals) on cpu {
    LoopStorage output = LoopStorage(address(), 0u64, 0u64);
    usize index = 0u64;
    while (index < count) {
        let component = proof_component(selected, index);
        if (find_loop_slot(locals, proof_component(slots, component)).order != 0) {
            push_loop_index(output, component);
        }
        index += 1u64;
    }
    return output;
}
