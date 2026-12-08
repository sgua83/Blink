module bootstrap.source_writes;
import bootstrap.integer_ranges;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.proof_facts;
import codec.builtin_type;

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

extern "C" u32 has_loop_slot(address slots, usize slot) on cpu {
    return u32(find_loop_slot(unsafe_position<OrderedTree>(slots), slot).order == 0);
}

extern "C" void insert_loop_slot(inout OrderedTree slots, usize slot) on cpu {
    let selected = find_loop_slot(slots, slot);
    if (selected.order == 0) { return; }
    let owner = unsafe_address(address_bits(address_of(slots)));
    let cell = ordered_tree_prepare(owner, size_of<LoopSlotCell>());
    unsafe_position<LoopSlotCell>(cell).slot = slot;
    ordered_tree_publish(owner, size_of<LoopSlotCell>(), selected.parent, selected.order);
}

extern "C" address realloc(address data, usize bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

void reserve_loop_rows(inout LoopStorage storage, usize count, usize width) on cpu requires nonzero(width) {
    if (count<=storage.capacity) { return; }
    let limit = 9223372036854775807u64 / width;
    if (count>limit) { abort(); }
    let next = min(limit,max(count,max(8u64,storage.capacity*2u64)));
    let data = realloc(storage.data,next*width);
    if (data==address()) { abort(); }
    storage.data = data;
    storage.capacity = next;
}

address append_loop_row(inout LoopStorage storage, usize width) on cpu requires nonzero(width) {
    let next = storage.count+1u64;
    reserve_loop_rows(storage,next,width);
    let row = unsafe_address(address_bits(storage.data)+storage.count*width);
    storage.count += 1u64;
    return row;
}

void push_loop_storage(inout LoopStorage storage, StorageWrite written) on cpu {
    unsafe_position<StorageWrite>(append_loop_row(storage,size_of<StorageWrite>())) = written;
}

void push_effect_binding(inout LoopStorage rows,StatementBinding row) on cpu {
    unsafe_position<StatementBinding>(append_loop_row(rows,size_of<StatementBinding>())) = row;
}

extern "C" LoopStorage copy_effect_bindings(EffectBindingTable table) on cpu {
    LoopStorage rows = LoopStorage(address(),0u64,0u64);
    reserve_loop_rows(rows,table.count,size_of<StatementBinding>());
    usize index = 0u64;
    while (index<table.count) {
        let source = effect_binding_source(table,index);
        let destination = unsafe_address(address_bits(rows.data)+index*size_of<StatementBinding>());
        unsafe_position<StatementBinding>(destination) = unsafe_position<StatementBinding>(source.row);
        index += 1u64;
    }
    rows.count = table.count;
    return rows;
}

Optional<ExprRef> immutable_effect_initializer(EffectBindingTable locals,usize index,NameBytes name,
    ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name) {
    if (uses.uses==address()) { return Optional<ExprRef>(0,ExprRef(0u64)); }
    let initial=effect_inferred_initializer(effect_binding_source(locals,index));
    if (initial.present!=0 && uses.mutable_name(uses.uses,name)!=0) {
        return Optional<ExprRef>(0,initial.value);
    }
    return initial;
}

WriteComparison ordered_write_comparison(u32 reverse,u32 strict) on cpu {
    return WriteComparison(WriteComparisonKind::Ordered,reverse,strict,0);
}

WriteComparison snapshot_comparison(EffectOperator operation) on cpu {
    if (operation==EffectOperator::Equal || operation==EffectOperator::Distinct) {
        return WriteComparison(WriteComparisonKind::Equality,0,0,u32(operation==EffectOperator::Distinct));
    }
    return ordered_write_comparison(u32(operation==EffectOperator::Above || operation==EffectOperator::AtLeast),
        u32(operation==EffectOperator::Below || operation==EffectOperator::Above));
}

extern "C" SnapshotSource snapshot_source(SignatureNode source,EffectBindingTable locals,BindingView bindings,
    NameBytes ordinal,ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name) {
    let syntax=effect_expression(source);
    SnapshotSource result=SnapshotSource(SnapshotNeed::Place,0,locals.count,syntax.left,syntax.right,
        syntax.text,syntax.types.value,ordered_write_comparison(0,0));
    if (syntax.kind==EffectExprKind::Name) {
        let name=source_text(source.storage,syntax.text);
        let value=bound_value(bindings,name);
        if (value.present!=0) {
            result.need=SnapshotNeed::Value;
            result.value=value.value;
        } else if (ordinal.bytes!=address() && compare_name(name,ordinal)==0) {
            result.need=SnapshotNeed::Ordinal;
        } else {
            let index=effect_binding(locals,name);
            if (index!=locals.count) {
                let initial=immutable_effect_initializer(locals,index,name,uses);
                if (initial.present!=0) {
                    result.need=SnapshotNeed::Initializer;
                    result.limit=index;
                    result.query=initial.value;
                }
            }
        }
    } else if (syntax.kind==EffectExprKind::Member && syntax.value==1) {
        result.need=SnapshotNeed::DatasetLength;
    } else if (syntax.kind==EffectExprKind::Call &&
        ((syntax.value==0 && syntax.call==EffectCallKind::Address) ||
            (syntax.value==1 && syntax.call==EffectCallKind::Position))) {
        if (syntax.arguments.count!=1u64) {
            result.need=SnapshotNeed::Missing;
        } else {
            result.need=syntax.call==EffectCallKind::Address ? SnapshotNeed::AddressOf : SnapshotNeed::Position;
            result.query=ExprRef(member(source.storage,syntax.arguments,0u64));
        }
    } else if (syntax.kind==EffectExprKind::Member || syntax.kind==EffectExprKind::Element) {
        let base=bootstrap.ownership_projection::Source(source.storage.nodes,source.storage.source,source.storage.text,syntax.left);
        if (bootstrap.ownership_projection::place_root(base).kind==PlaceRootKind::Address) {
            result.need=syntax.kind==EffectExprKind::Member ? SnapshotNeed::AddressMember : SnapshotNeed::AddressElement;
        }
    } else if (syntax.kind==EffectExprKind::U32) {
        result.need=SnapshotNeed::Value;
        result.value=syntax.value;
    } else if (syntax.kind==EffectExprKind::Number) {
        result.need=SnapshotNeed::Number;
    } else if (syntax.kind==EffectExprKind::Binary) {
        if (syntax.operation==EffectOperator::And || syntax.operation==EffectOperator::Or) {
            result.need=SnapshotNeed::Boolean;
            result.value=u32(syntax.operation==EffectOperator::Or);
        } else if (syntax.operation!=EffectOperator::Other) {
            result.need=SnapshotNeed::Comparison;
            result.comparison=snapshot_comparison(syntax.operation);
        }
    } else if (syntax.kind==EffectExprKind::Bool) {
        result.need=SnapshotNeed::Literal;
        result.value=syntax.value;
    }
    return result;
}

extern "C" SnapshotRoot snapshot_root(bootstrap.ownership_projection::Source source,EffectBindingTable locals) on cpu {
    let root=bootstrap.ownership_projection::place_root(source);
    let name=NameBytes(root.name.data,root.name.count);
    let absent=NameBytes(address(),0u64);
    if (root.kind!=PlaceRootKind::Named) { return SnapshotRoot(SnapshotRootKind::Missing,name,absent); }
    let index=effect_binding(locals,name);
    if (index==locals.count) { return SnapshotRoot(SnapshotRootKind::Current,name,absent); }
    let element=effect_named_element(effect_binding_source(locals,index));
    let prefix=EffectBindingTable(locals.storage,locals.rows,index);
    if (element.present!=0 && effect_binding(prefix,element.value)==index) {
        return SnapshotRoot(SnapshotRootKind::Element,name,element.value);
    }
    return SnapshotRoot(SnapshotRootKind::Missing,name,absent);
}

extern "C" void drop_loop_storage(inout LoopStorage storage) on cpu {
    free(storage.data);
    storage = LoopStorage(address(), 0u64, 0u64);
}

extern "C" address append_deferred_write(inout DeferredWrites writes,usize width) on cpu requires nonzero(width) {
    return append_loop_row(writes.storage,width);
}

extern "C" address take_deferred_write(inout DeferredWrites writes,usize width) on cpu {
    if (writes.next==writes.storage.count) { return address(); }
    let row=unsafe_address(address_bits(writes.storage.data)+writes.next*width);
    writes.next+=1u64;
    if (writes.next==writes.storage.count) {
        writes.next=0u64;
        writes.storage.count=0u64;
    }
    return row;
}

extern "C" void drop_deferred_writes(inout DeferredWrites writes,usize width,cfn<void,address> release) on cpu
    requires nonzero(release) {
    address item=take_deferred_write(writes,width);
    while(item!=address()) {
        release(item);
        item=take_deferred_write(writes,width);
    }
    drop_loop_storage(writes.storage);
}

extern "C" void project_loop_storage(inout LoopStorage output, LoopStorageHost host, usize count, u32 constant_index, u32 index) on cpu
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

extern "C" void loop_field_rows(address indices, usize count, LoopRowsOutput output) on cpu
    requires nonzero(output.append) {
    usize row = 0u64;
    while (row < count) {
        let selected = unsafe_position<usize>(unsafe_address(address_bits(indices) + row * size_of<usize>()));
        output.append(output.context, row, selected);
        row += 1u64;
    }
}

extern "C" void loop_array_rows(u32 length, usize width, u32 exact, u32 index, LoopRowsOutput output) on cpu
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

extern "C" void loop_layout_rows(LoopLayoutInput layout, u32 offset, LoopRowsOutput output) on cpu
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

extern "C" u32 loop_layout_covers(LoopLayoutInput layout, u32 offset, LoopRowsInput rows) on cpu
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

extern "C" LoopProjectionRequest advance_loop_projection(inout LoopProjectionCursor cursor,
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

extern "C" void record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu {
    cursor.unknown_storage |= u32(located == 0);
}

extern "C" LoopMemoryRequest advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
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
        record_loop_resource(projection, cursor.located);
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
        record_loop_resource(projection, 0);
    }

    while (true) {
        let owner = host.owner(host.context);
        if (owner.present == 0) { break; }
        if (owner.position == LoopPosition::Local) {
            usize index = 0u64;
            while (index < owner.count) {
                let component = unsafe_position<usize>(unsafe_address(address_bits(owner.components) + index * size_of<usize>()));
                let slot = unsafe_position<usize>(unsafe_address(address_bits(owner.slots) + component * size_of<usize>()));
                insert_loop_slot(locals, slot);
                index += 1u64;
            }
        } else if (owner.count != 0u64) {
            projection.unknown_storage = 1;
            projection.external |= u32(owner.position == LoopPosition::Reference);
        }
    }
    return LoopMemoryRequest(address(), address());
}

extern "C" void record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu {
    if (has_binding == 0) {
        cursor.unknown_storage |= u32(direct == 0);
    } else if (position != LoopPosition::Local || written == 0) {
        cursor.unknown_storage = 1;
        cursor.external |= u32(position == LoopPosition::Reference);
    }
}

extern "C" LoopElementRequest advance_loop_elements(inout LoopElementCursor cursor, usize count,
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

extern "C" void forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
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
                        if (count == limit) { abort(); }
                        capacity = min(limit, max(8u64, capacity * 2u64));
                        components = realloc(components, capacity * size_of<usize>());
                        if (components == address()) { abort(); }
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
    free(components);
}

extern "C" WriteIndexRange write_index_range(u32 constant, u32 index) on cpu {
    if (constant != 0) { return WriteIndexRange(index, index); }
    return WriteIndexRange(0, 0xffffffff);
}

extern "C" AddressElementStep advance_address_element(AddressElementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) {
    AddressElementOrigin source = host.next(host.context);
    while (source.kind != AddressElementKind::End) {
        if (source.kind != AddressElementKind::Ignore && source.writable != 0
            && host.possible(source.condition) != 0) {
            return AddressElementStep(source, write_index_range(source.constant, source.index));
        }
        source = host.next(host.context);
    }
    return AddressElementStep(source, WriteIndexRange(0, 0));
}

extern "C" void select_write_components(usize count, address words, usize word_count, u32 memory,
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

extern "C" LoopRebind select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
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

extern "C" LoopComponentRequest advance_loop_components(inout LoopComponentCursor cursor,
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

extern "C" void apply_loop_proof(u32 raw, u32 deferred, u32 scoped, u32 entry,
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

extern "C" void bind_element_origins(address registers, usize width, address writes, usize count,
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

extern "C" void loop_deferred_components(LoopProofWords layout, LoopProofMetadata metadata,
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

extern "C" void loop_external_components(address selected, usize count, LoopProofWords layout,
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

extern "C" void loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals,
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

address at(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}
T node<T>(StorageView storage, u64 offset) on cpu {
    return unsafe_position<T>(at(storage.nodes, offset));
}
u64 member(StorageView storage, Slice list, u64 index) on cpu {
    return node<u64>(storage, list.offset + index * 8u64);
}
NameBytes source_text(StorageView storage, bootstrap.ast_storage::Text text) on cpu {
    address base = text.kind == 0 ? storage.source : storage.text;
    return NameBytes(at(base, text.range.start), text.range.end - text.range.start);
}
PlaceRoot write_root(StorageView storage, ExprRef target) on cpu {
    return bootstrap.ownership_projection::place_root(
        bootstrap.ownership_projection::Source(storage.nodes, storage.source, storage.text, target));
}
bool spelling<const N:u32>(StorageView storage, bootstrap.ast_storage::Text text, read array<u8,N> expected) on cpu {
    let token = source_text(storage, text);
    if (token.length != u64(N)) { return false; }
    for (i in 0..N) {
        if (unsafe_position<u8>(at(token.bytes, u64(i))) != expected[i]) { return false; }
    }
    return true;
}
ExpressionStep expression_result(ExpressionAction kind) on cpu {
    return ExpressionStep(kind,ExprRef(0u64),Access::Value,WritePath::Direct,
        EvaluatedCondition(address(),address()));
}
ExpressionStep action(inout ExpressionCursor cursor,u32 phase,ExpressionAction kind) on cpu {
    cursor.phase = phase;
    cursor.argument = 0u64;
    return expression_result(kind);
}
ExpressionStep visit(inout ExpressionCursor cursor,u32 phase,ExprRef child,Access access,WritePath path) on cpu {
    ExpressionStep step=action(cursor,phase,ExpressionAction::Visit);
    step.child = child; step.access = access; step.path = path;
    return step;
}
ExpressionStep control(inout ExpressionCursor cursor,ExprRef child) on cpu {
    ExpressionStep step=visit(cursor,1,child,Access::Value,WritePath::Direct);
    cursor.capture = Capture::Control;
    return step;
}
ExpressionStep resource_step(inout ExpressionCursor cursor,u32 phase,Access access,u32 resource) on cpu {
    if (access==Access::Value) {
        if (phase==4) { return action(cursor,5,ExpressionAction::Resource); }
        if (phase==5 && resource!=0) { return action(cursor,6,ExpressionAction::Move); }
    }
    return expression_result(ExpressionAction::Finish);
}
Truth write_truth(address condition) on cpu {
    if (condition == address()) { return Truth::Absent; }
    let value = unsafe_position<EvaluatedCondition>(condition);
    let no = unsafe_position<StoredClause>(value.no).kind == StoredClauseKind::Impossible;
    let yes = unsafe_position<StoredClause>(value.yes).kind == StoredClauseKind::Impossible;
    if (no == yes) { return Truth::Conditional; }
    return no ? Truth::True : Truth::False;
}

address empty_write_clause() on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    return clause_facts(address_of(facts));
}

EvaluatedCondition literal_write_condition(bool truth) on cpu {
    return truth ? EvaluatedCondition(clause_impossible(), empty_write_clause())
        : EvaluatedCondition(empty_write_clause(), clause_impossible());
}

EvaluatedCondition retained_write_condition(address predicate) on cpu {
    if (predicate == address()) { return EvaluatedCondition(address(), address()); }
    let condition = unsafe_position<EvaluatedCondition>(predicate);
    clause_retain(condition.no);
    clause_retain(condition.yes);
    return condition;
}

EvaluatedCondition write_path_condition(WritePath path,address predicate) on cpu {
    bool positive=path==WritePath::WhenTrue || path==WritePath::TrueMoves;
    bool negative=path==WritePath::WhenFalse || path==WritePath::FalseMoves;
    if ((!positive && !negative) || predicate==address()) {
        return EvaluatedCondition(empty_write_clause(),empty_write_clause());
    }
    let condition = retained_write_condition(predicate);
    return negative ? EvaluatedCondition(condition.yes,condition.no) : condition;
}

EvaluatedCondition combine_write_conditions(EvaluatedCondition a, EvaluatedCondition b, bool any) on cpu {
    return any
        ? EvaluatedCondition(combine_clause_both(a.no, b.no), combine_clause_either(a.yes, b.yes))
        : EvaluatedCondition(combine_clause_either(a.no, b.no), combine_clause_both(a.yes, b.yes));
}

extern "C" void release_write_condition(read EvaluatedCondition value) on cpu {
    clause_release(value.no);
    clause_release(value.yes);
}

extern "C" void restrict_write_position(inout EvaluatedCondition previous,EvaluatedCondition condition) on cpu {
    if (previous.no == address()) {
        previous = condition;
        return;
    }
    let restricted = combine_write_conditions(previous,condition,false);
    release_write_condition(previous);
    release_write_condition(condition);
    previous = restricted;
}

extern "C" void restrict_write_path(WritePath path,inout EvaluatedCondition previous,address predicate) on cpu {
    restrict_write_position(previous,write_path_condition(path,predicate));
}

extern "C" EvaluatedCondition write_boolean(address left,address right,u32 any) on cpu {
    let absent = EvaluatedCondition(address(), address());
    if (left == address() && right == address()) { return absent; }
    let empty=left==address() || right==address() ? empty_write_clause() : address();
    let unknown = EvaluatedCondition(empty, empty);
    let a = left == address() ? unknown : unsafe_position<EvaluatedCondition>(left);
    let b = right == address() ? unknown : unsafe_position<EvaluatedCondition>(right);
    let combined = combine_write_conditions(a, b, any!=0);
    if (empty != address()) { clause_release(empty); }
    if (clause_source(address_of(combined.no)).empty != 0
        && clause_source(address_of(combined.yes)).empty != 0) {
        release_write_condition(combined);
        return absent;
    }
    return combined;
}

extern "C" ExpressionStep expression_step(SignatureNode source,inout ExpressionCursor cursor,
    Access access,ExpressionBindings bindings,u32 loop_scope,EvaluatedCondition previous,u32 fact)
    on cpu requires nonzero(bindings.mutable_name) {
    if (cursor.capture == Capture::Control) {
        cursor.control = previous;
    } else if (cursor.capture == Capture::Right) {
        cursor.right = previous;
    } else {
        release_write_condition(previous);
    }
    cursor.capture = Capture::Discard;
    let branch_condition = cursor.control.no == address() ? address() :
        unsafe_address(address_bits(address_of(cursor.control)));
    let right_condition = cursor.right.no == address() ? address() :
        unsafe_address(address_bits(address_of(cursor.right)));
    let current = u32(bindings.uses!=address());
    let truth = write_truth(branch_condition);
    StorageView storage = source.storage;
    ExprNode expression = node<ExprNode>(storage, source.offset);
    let phase=cursor.phase;
    let argument=cursor.argument;
    ExpressionStep finished=expression_result(ExpressionAction::Finish);
    match (expression.kind) {
        ExprKind::Bool(value) {
            finished.condition = literal_write_condition(value != 0);
        }
        ExprKind::Name(name) {
            if (phase == 0 && (loop_scope != 0 ||
                (current != 0 && bindings.mutable_name(bindings.uses,source_text(storage,name))==0))) {
                cursor.capture = Capture::Right;
                return action(cursor,4, ExpressionAction::Name);
            }
            ExpressionStep step = resource_step(cursor,phase < 4 ? 4 : phase, access, fact);
            if (step.action==ExpressionAction::Finish) { step.condition = retained_write_condition(right_condition); }
            return step;
        }
        ExprKind::Member(value) {
            if (phase == 0) { return visit(cursor,4, value.base, Access::Read, WritePath::Direct); }
            return resource_step(cursor,phase, access, fact);
        }
        ExprKind::Index(value) {
            if (phase == 0) { return visit(cursor,1, value.base, Access::Read, WritePath::Direct); }
            if (phase == 1) { return visit(cursor,4, value.index, Access::Value, WritePath::Direct); }
            return resource_step(cursor,phase, access, fact);
        }
        ExprKind::Target(value) {
            if (phase == 0) { return visit(cursor,1, value.value, access, WritePath::Direct); }
        }
        ExprKind::Unary(value) {
            if (phase == 0) { return control(cursor,value.value); }
            if (truth != Truth::Absent && spelling(storage, value.operation, "!")) {
                finished.condition = write_path_condition(WritePath::WhenFalse, branch_condition);
            }
        }
        ExprKind::Binary(value) {
            if (phase == 0) { return control(cursor,value.left); }
            bool and = spelling(storage, value.operation, "&&");
            bool or = spelling(storage, value.operation, "||");
            if (phase == 1 && (current == 0 || !((and && truth == Truth::False) || (or && truth == Truth::True)))) {
                ExpressionStep step = visit(cursor,2, value.right, Access::Value, and ? WritePath::TrueMoves : or ? WritePath::FalseMoves : WritePath::Direct);
                if (and || or) { cursor.capture = Capture::Right; }
                return step;
            }
            if (and || or) {
                finished.condition = write_boolean(branch_condition,right_condition,u32(or));
            } else {
                if (phase < 3 && current != 0 && (spelling(storage, value.operation, "==") || spelling(storage, value.operation, "!=")
                    || spelling(storage, value.operation, "<") || spelling(storage, value.operation, "<=")
                    || spelling(storage, value.operation, ">") || spelling(storage, value.operation, ">="))) {
                    cursor.capture = Capture::Right;
                    return action(cursor,3, ExpressionAction::Comparison);
                }
                finished.condition = retained_write_condition(right_condition);
            }
        }
        ExprKind::Select(value) {
            if (phase == 0) { return control(cursor,value.condition); }
            if (phase == 1 && (current == 0 || truth != Truth::False)) { return visit(cursor,2, value.yes, access, WritePath::TrueMoves); }
            if (phase < 3 && (current == 0 || truth != Truth::True)) { return visit(cursor,3, value.no, access, WritePath::FalseMoves); }
        }
        ExprKind::Construct(value) {
            if (argument < value.arguments.count) {
                ExpressionStep result = visit(cursor,1, ExprRef(member(storage, value.arguments, argument)), Access::Value, WritePath::Direct);
                cursor.argument=argument+1u64;
                return result;
            }
        }
        ExprKind::Invoke(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Call(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Specialize(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Cooperate(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Number(unused) {}
        ExprKind::StaticU32(unused) {}
        ExprKind::FunctionRef(unused) {}
    }
    return finished;
}

StatementBinding parallel_scope_binding(bootstrap.ast_storage::Text name, bootstrap.ast_storage::Text dataset) on cpu {
    return StatementBinding(EffectLocalKind::NamedElement, name, dataset,
        Optional<TypeRef>(0, TypeRef(0u64)), ExprRef(0u64), Slice(0u64, 0u64));
}

extern "C" void parallel_effect_binding(inout LoopStorage rows,SignatureNode domain,bootstrap.ast_storage::Text name) on cpu {
    let dataset = node<ParallelNode>(domain.storage, domain.offset).dataset;
    push_effect_binding(rows,parallel_scope_binding(name,dataset));
}

extern "C" StatementStep statement_step(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,EvaluatedCondition previous,u32 present,inout LoopStorage locals,usize outer) on cpu {
    if (cursor.feedback == StatementFeedback::Branch) {
        release_write_condition(cursor.condition);
        cursor.condition = previous;
    } else if (cursor.feedback == StatementFeedback::Range) {
        if (previous.no != address()) { restrict_write_position(cursor.range,previous); }
    } else if (cursor.feedback == StatementFeedback::Routed) {
        release_write_condition(cursor.range);
        cursor.range = EvaluatedCondition(address(),address());
    }
    let step = next_statement_write(storage,body,cursor,current,present,locals,outer);
    cursor.feedback = step.action == StatementAction::Expression ? StatementFeedback::Branch :
        step.action == StatementAction::Range ? StatementFeedback::Range :
        step.action == StatementAction::Block && step.path != WritePath::Direct && step.path != WritePath::Loop ?
            StatementFeedback::Routed : StatementFeedback::Discard;
    return step;
}

StatementStep next_statement_write(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,u32 present,inout LoopStorage locals,usize outer) on cpu {
    let condition = cursor.condition.no == address() ? address() :
        unsafe_address(address_bits(address_of(cursor.condition)));
    let truth = write_truth(condition);
    let empty = bootstrap.ast_storage::Text(0, Span(0u64, 0u64));
    let none = ExprRef(0u64);
    let untyped = Optional<TypeRef>(0, TypeRef(0u64));
    let no_body = Slice(0u64, 0u64);
    while (cursor.index < body.count) {
        StatementStep step = StatementStep(StatementAction::Finish, WritePath::Direct, Access::Value,
            none, no_body, empty, current,ordered_write_comparison(0,0));
        StmtNode statement = node<StmtNode>(storage, member(storage, body, cursor.index));
        u32 phase = cursor.phase;
        cursor.phase += 1;
        match (statement.kind) {
            StmtKind::Declare(value) {
                push_effect_binding(locals, StatementBinding(EffectLocalKind::Typed, value.name, empty,
                    Optional<TypeRef>(1, value.ty), none, no_body));
            }
            StmtKind::Let(value) {
                step.value = value.value;
                if (phase == 0) { step.action = StatementAction::Expression; return step; }
                let after = cursor.index+1u64;
                push_effect_binding(locals, StatementBinding(EffectLocalKind::Initialized, value.name, empty,
                    value.annotation, value.value, Slice(body.offset + after*size_of<u64>(), body.count-after)));
            }
            StmtKind::Assign(value) {
                step.value = value.target;
                if (phase == 0 && current != 0) {
                    let root = write_root(storage, value.target);
                    if (root.kind == PlaceRootKind::Named) {
                        let table = EffectBindingTable(storage,locals.data,locals.count);
                        let index = effect_binding(table,NameBytes(root.name.data,root.name.count));
                        if (index!=table.count && effect_named_element(effect_binding_source(table,index)).present != 0) {
                            step.action = StatementAction::MemoryQuery;
                            cursor.phase = 2;
                            return step;
                        }
                    }
                }
                if (phase < 3) {
                    cursor.phase = 3;
                    step.action = phase == 2 && present != 0 ? StatementAction::Memory : StatementAction::Position;
                    return step;
                }
                if (phase == 3) { step.action = StatementAction::Expression; step.access = Access::Write; return step; }
                if (phase == 4) { step.action = StatementAction::Expression; step.value = value.value; return step; }
            }
            StmtKind::Expr(value) { if (phase == 0) { step.action = StatementAction::Expression; step.value = value; return step; } }
            StmtKind::Return(value) { if (phase == 0 && value.present != 0) { step.action = StatementAction::Expression; step.value = value.value; return step; } }
            StmtKind::Seek(value) { if (phase == 0) { step.action = StatementAction::Expression; step.value = value.value; return step; } }
            StmtKind::If(value) {
                if (phase == 0) { step.action = StatementAction::Expression; step.value = value.condition; return step; }
                if (phase == 1 && truth != Truth::False) {
                    step.action = StatementAction::Block; step.body = value.yes;
                    step.path = truth == Truth::True ? WritePath::Direct : truth == Truth::Absent ? WritePath::Unknown : WritePath::WhenTrue;
                    return step;
                }
                if (phase < 3 && truth != Truth::True) {
                    cursor.phase = 3; step.action = StatementAction::Block; step.body = value.no;
                    step.path = truth == Truth::False ? WritePath::Direct : truth == Truth::Absent ? WritePath::Unknown : WritePath::WhenFalse;
                    return step;
                }
            }
            StmtKind::Match(value) {
                if (phase == 0) { step.action = StatementAction::Expression; step.value = value.value; return step; }
                if (phase == 4) {
                    ArmNode finished = node<ArmNode>(storage, member(storage, value.arms, cursor.arm));
                    if (finished.binding.present != 0) { locals.count -= 1u64; }
                    cursor.arm += 1u64;
                }
                if (cursor.arm < value.arms.count) {
                    ArmNode arm = node<ArmNode>(storage, member(storage, value.arms, cursor.arm));
                    if (arm.binding.present != 0) {
                        push_effect_binding(locals, StatementBinding(EffectLocalKind::Payload, arm.binding.value, arm.variant,
                            untyped, value.value, no_body));
                    }
                    cursor.phase = 4; step.action = StatementAction::Block; step.body = arm.body;
                    step.path = WritePath::Unknown;
                    return step;
                }
            }
            StmtKind::While(value) {
                step.value = value.condition; step.body = value.body;
                if (phase == 0) { step.action = StatementAction::Expression; step.path = WritePath::Loop; return step; }
                if (phase == 1) { step.action = StatementAction::Block; step.path = WritePath::Loop; return step; }
                if (phase == 2 && current != 0) { step.action = StatementAction::WhileBounds; return step; }
                if (phase < 4) { cursor.phase = 4; step.action = StatementAction::Drain; return step; }
            }
            StmtKind::For(value) {
                step.value = value.start; step.body = value.body; step.name = value.name;
                if (phase == 0) { step.action = StatementAction::Expression; return step; }
                if (phase == 1 && value.end.present != 0) {
                    step.action = StatementAction::Expression; step.value = value.end.value; return step;
                }
                if (phase == 2 && current != 0 && value.end.present != 0
                    && !numeric_loop_control(storage, value.body, 1)) {
                    step.action=StatementAction::Range;
                    step.comparison=ordered_write_comparison(0,0);
                    return step;
                }
                if (phase <= 3 && current != 0 && value.end.present != 0) {
                    cursor.phase = 4;
                    step.action=StatementAction::Range;
                    step.comparison=ordered_write_comparison(1,1);
                    step.value = value.end.value;
                    return step;
                }
                if (phase <= 4) {
                    let kind = value.end.present != 0 ? EffectLocalKind::Range : EffectLocalKind::Element;
                    push_effect_binding(locals, StatementBinding(kind, value.name, empty, untyped, value.start, no_body));
                    cursor.phase = 5;
                    step.action = StatementAction::Block;
                    step.path = value.end.present != 0 ? WritePath::Range : WritePath::Elements;
                    return step;
                }
                if (phase == 5) { locals.count -= 1u64; }
            }
            StmtKind::Parallel(value) {
                ParallelNode domain = node<ParallelNode>(storage, value.domain.offset);
                if (phase == 0 && domain.count.present != 0) {
                    step.action = StatementAction::Expression; step.value = domain.count.value; return step;
                }
                if (phase <= 1 && domain.selection.present != 0) {
                    cursor.phase = 2; step.action = StatementAction::Expression; step.value = domain.selection.value; return step;
                }
                if (phase <= 2) {
                    push_effect_binding(locals, parallel_scope_binding(value.name, domain.dataset));
                    cursor.phase = 4; step.action = StatementAction::Block;
                    step.body = value.body; step.path = WritePath::Unknown;
                    return step;
                }
                if (phase == 4) { locals.count -= 1u64; }
            }
            StmtKind::Break() {}
            StmtKind::Continue() {}
            StmtKind::Phase() {}
        }
        cursor.index += 1u64;
        cursor.arm = 0u64;
        cursor.phase = 0;
    }
    locals.count = outer;
    return StatementStep(StatementAction::Finish, WritePath::Direct, Access::Value,
        none, no_body, empty, current,ordered_write_comparison(0,0));
}

bool position_access(Access access) on cpu {
    return access == Access::Write || access == Access::InOut;
}
ParamNode parameter(SignatureNode declaration, Slice parameters, u64 index) on cpu {
    return node<ParamNode>(declaration.storage, member(declaration.storage, parameters, index));
}
Access declared_access(ParamNode value) on cpu {
    if (value.access == 0) { return Access::Value; }
    if (value.access == 1) { return Access::Read; }
    if (value.access == 2) { return Access::Write; }
    if (value.access == 3) { return Access::InOut; }
    return Access::Atomic;
}

struct IndirectArgument { u64 index; Access access; };

IndirectArgument next_indirect_effect(u64 first, u64 end, address function, bool declared,
    cfn<Access,address,u64> ensures memory(read) parameter_access) on cpu
    requires nonzero(parameter_access) {
    u64 index = first;
    while (index < end) {
        let access = parameter_access(function, index);
        if (position_access(access) || (declared && access == Access::Read)) {
            return IndirectArgument(index, access);
        }
        index += 1u64;
    }
    return IndirectArgument(end, Access::Value);
}

struct EffectFunctionReference { NameBytes name; Optional<Slice> types; };

EffectFunctionReference effect_function_reference(StorageView storage,ExprRef source) on cpu {
    let absent=Optional<Slice>(0,Slice(0u64,0u64));
    let expression=node<ExprNode>(storage,source.offset);
    match (expression.kind) {
        ExprKind::Name(name) { return EffectFunctionReference(source_text(storage,name),absent); }
        ExprKind::FunctionRef(value) {
            return EffectFunctionReference(source_text(storage,value.name),Optional<Slice>(1,value.types));
        }
        ExprKind::Number(unused) {}
        ExprKind::StaticU32(unused) {}
        ExprKind::Bool(unused) {}
        ExprKind::Member(unused) {}
        ExprKind::Index(unused) {}
        ExprKind::Call(unused) {}
        ExprKind::Invoke(unused) {}
        ExprKind::Construct(unused) {}
        ExprKind::Specialize(unused) {}
        ExprKind::Cooperate(unused) {}
        ExprKind::Target(unused) {}
        ExprKind::Unary(unused) {}
        ExprKind::Binary(unused) {}
        ExprKind::Select(unused) {}
    }
    return EffectFunctionReference(NameBytes(address(),0u64),absent);
}

extern "C" u32 can_close_factory_effect(SignatureNode declaration) on cpu {
    let function=node<FunctionNode>(declaration.storage,declaration.offset);
    return u32(function.c_abi==0 && function.kind==0 && function.target==1 && function.params.count==1u64
        && declared_access(parameter(declaration,function.params,0u64))==Access::Value);
}

extern "C" CallCursor start_call(SignatureNode source) on cpu {
    let expression=effect_expression(source);
    let form=expression.kind==EffectExprKind::Invoke ? WriteCallForm::Indirect :
        expression.value==2 ? WriteCallForm::Cooperative :
        expression.value==1 ? WriteCallForm::Specialized : WriteCallForm::Named;
    let syntax=WriteCallSource(form,expression.text,expression.types,expression.arguments,expression.left);
    return CallCursor(0u64,0u64,0,0,Access::Value,source,syntax,0,0);
}

extern "C" CallStep call_step(SignatureNode source,inout CallCursor cursor,u32 previous,
    IndirectSignature signature, EffectCallHost host) on cpu
    requires nonzero(host.names.declared_type) requires nonzero(host.names.function)
    requires nonzero(host.parameter) requires nonzero(host.uses.mutable_name) requires nonzero(host.empty_extent) {
    let current = u32(host.current != address());
    let call=cursor.syntax;
    let args=call.arguments;
    CallStep step = CallStep(CallAction::Finish, ExprRef(0u64), NameBytes(address(), 0u64),
        Span(0u64, 0u64), Literal(0u64, BuiltinScalar::U32, LiteralError::None),
        Optional<Slice>(0,Slice(0u64,0u64)),args,Access::Value,0,0);
    StorageView storage = source.storage;
    bool indirect=call.form==WriteCallForm::Indirect;
    bool named=call.form==WriteCallForm::Named;
    bool specialized=call.form==WriteCallForm::Specialized;
    bool cooperative=call.form==WriteCallForm::Cooperative;

    if (cursor.phase == 0) {
        cursor.phase = 1;
        if (indirect) { step.action = CallAction::Target; step.value = call.callee; cursor.phase = 4; return step; }
        if (current == 0 && args.count == 1u64 && spelling(storage, call.text, "address_of")) {
            step.action = CallAction::Position; step.value = ExprRef(member(storage, args, 0u64)); return step;
        }
    }
    if (cursor.phase == 1) {
        let name = source_text(storage, call.text);
        bool bound_type = named && bootstrap.generic_bindings::bound_type(host.bindings, name) != address();
        bool value = bound_type || spelling(storage, call.text, "own") || spelling(storage, call.text, "into_inner")
            || spelling(storage, call.text, "try") || spelling(storage, call.text, "Ok")
            || spelling(storage, call.text, "Err") || spelling(storage, call.text, "array");
        cursor.default_access = value || intrinsic_effect_type(name)
            ? Access::Value : Access::Read;
        // Record resolution registers the actual source dependency.
        bool record = (cursor.default_access == Access::Read || specialized)
            && host.names.declared_type(host.context,name) != 0;
        if (record) { cursor.default_access = Access::Value; }
        cursor.phase = bound_type || (specialized && record) ? 18 : 3;
        if (!bound_type && named) { step.action=CallAction::Local; step.name=name; return step; }
    }
    if (cursor.phase == 3) {
        cursor.phase = 4;
        if (signature.typed == 0) {
            let resolution = host.names.function(host.context, source_text(storage, call.text), address_of(cursor.declaration));
            if (resolution == EffectResolution::Unique) {
                cursor.phase = 8; cursor.signature = 2;
                if (current != 0 && !cooperative) {
                    let declared = cursor.declaration;
                    let declaration = node<FunctionNode>(declared.storage, declared.offset);
                    // The sealed declaration encodes ordinary value as kind 0 and GPU as target 2.
                    if (declaration.c_abi == 0 && declaration.kind == 0 && declaration.target != 2) {
                        cursor.instantiated = 1;
                        step.action = CallAction::Instance;
                        step.types = call.types;
                        return step;
                    }
                }
            } else {
                cursor.phase = resolution == EffectResolution::Missing ? 14 : 18;
            }
        }
    }
    if (cursor.phase == 4) {
        if (signature.function == address()) { step.action = CallAction::BadSignature; return step; }
        cursor.signature = 1;
        cursor.phase = 10;
        if (current != 0 && signature.writes_memory != 0) { step.action = CallAction::External; return step; }
    }

    let declared = cursor.declaration;
    Slice parameters = Slice(0u64, 0u64);
    bool external = false;
    if (cursor.signature == 2) {
        FunctionNode declaration = node<FunctionNode>(declared.storage, declared.offset);
        parameters = declaration.params;
        external = declaration.external.present != 0;
    }
    if (cursor.phase == 8) {
        cursor.phase = 11;
        if (cursor.instantiated != 0) {
            u64 i = 0u64;
            while (i < parameters.count && i < args.count) {
                ParamNode param = parameter(declared, parameters, i);
                if (position_access(declared_access(param)) && node<TypeNode>(declared.storage, param.ty.offset).tile == 0) {
                    cursor.phase = 9;
                    step.action = CallAction::ReadOnly; return step;
                }
                i += 1u64;
            }
        }
    }
    if (cursor.phase == 9) {
        cursor.read_only = previous;
        cursor.phase = 11;
    }
    if (cursor.phase == 12) {
        u64 index = cursor.index;
        cursor.index += 1u64; cursor.phase = 11;
        if (cursor.read_only == 0 && (current != 0 || previous == 0)) {
            step.action = CallAction::Position; step.value = ExprRef(member(storage, args, index));
            step.contents = previous; step.local = current; return step;
        }
    }
    if (cursor.phase == 10) {
        let end = min(args.count, signature.parameters);
        let next = next_indirect_effect(cursor.index, end, signature.function, current == 0, host.parameter);
        if (next.index != end) {
            cursor.index = next.index + 1u64;
            step.action = next.access == Access::Read ? CallAction::ReadPlace : CallAction::Position;
            step.value = ExprRef(member(storage, args, next.index));
            step.local = current;
            return step;
        }
        cursor.index = 0u64;
        cursor.phase = indirect ? 22 : 18;
    }
    if (cursor.phase == 11) {
        while (cursor.index < args.count && cursor.index < parameters.count) {
            u64 index = cursor.index;
            ParamNode param = parameter(declared, parameters, index);
            TypeNode ty = node<TypeNode>(declared.storage, param.ty.offset);
            if (position_access(declared_access(param)) && ty.tile == 0) {
                if (ty.dataset == 0) {
                    cursor.phase = 12; step.action = CallAction::Contents;
                    step.value = ExprRef(member(storage, args, index)); return step;
                }
                cursor.index += 1u64;
                if (current != 0 && cursor.read_only == 0) {
                    step.action = CallAction::Position; step.value = ExprRef(member(storage, args, index));
                    step.contents = 1; step.local = current; return step;
                }
            } else {
                cursor.index += 1u64;
                if (current == 0 && declared_access(param) == Access::Read && ty.tile == 0) {
                    step.action = CallAction::ReadPlace;
                    step.value = ExprRef(member(storage, args, index));
                    return step;
                }
            }
        }
        cursor.index = 0u64; cursor.phase = 18;
        if (current != 0 && (!external || function_writes_memory(declared) != 0)) {
            step.action = CallAction::External;
            return step;
        }
    }
    if (cursor.phase == 14) {
        cursor.phase = 16;
        if (current == 0 && args.count >= 2u64 && spelling(storage, call.text, "start_task")) {
            let worker=effect_function_reference(storage,ExprRef(member(storage,args,0u64)));
            if (worker.name.bytes!=address() && worker.types.value.count==0u64
                && host.names.function(host.context,worker.name,address_of(cursor.declaration))==EffectResolution::Unique) {
                cursor.phase=15;
            }
        }
    }
    if (cursor.phase == 15) {
        let worker = cursor.declaration;
        let params = node<FunctionNode>(worker.storage, worker.offset).params;
        while (cursor.parameter < params.count && cursor.index < args.count - 2u64) {
            ParamNode param = parameter(worker, params, cursor.parameter);
            cursor.parameter += 1u64;
            if (declared_access(param) != Access::Value) {
                step.action = CallAction::Position;
                step.value = ExprRef(member(storage, args, cursor.index + 2u64));
                cursor.index += 1u64; return step;
            }
        }
        cursor.index = 0u64; cursor.phase = 16;
    }
    if (cursor.phase == 16) {
        cursor.phase = 18;
        if (args.count == 2u64 && spelling(storage, call.text, "take_last")) {
            step.action = CallAction::Position; step.value = ExprRef(member(storage, args, 1u64)); return step;
        }
    }
    if (cursor.phase == 18) {
        cursor.phase = 19;
        if (specialized && args.count == 2u64 && spelling(storage, call.text, "dataset")) {
            SignatureNode length = SignatureNode(storage, member(storage, args, 0u64));
            EffectExpr extent = effect_expression(length);
            if (extent.kind == EffectExprKind::Name) {
                let name = source_text(storage, extent.text);
                let index = effect_binding(host.locals, name);
                if (index != host.locals.count) {
                    let initial = immutable_effect_initializer(host.locals,index,name,host.uses);
                    if (initial.present != 0) {
                        length = SignatureNode(host.locals.storage, initial.value.offset);
                        extent = effect_expression(length);
                    }
                } else if (current != 0 && host.empty_extent(host.current, name) != 0) {
                    cursor.phase = 23;
                }
            }
            if (extent.kind == EffectExprKind::U32 && extent.value == 0) { cursor.phase = 23; }
            if (extent.kind == EffectExprKind::Number) {
                let text = source_text(length.storage, extent.text);
                let literal = bootstrap.numeric_literal::decode(text.bytes, text.length, false);
                if (literal.error != LiteralError::None) {
                    step.action = CallAction::LengthProblem;
                    step.name = text;
                    step.span = node<ExprNode>(length.storage, length.offset).span;
                    step.literal = literal;
                    return step;
                }
                if (literal.bits == 0u64) { cursor.phase = 23; }
            }
        } else {
            cursor.phase = 23;
        }
    }
    if (cursor.phase == 19) {
        cursor.phase = 23;
        if (current != 0) {
            step.value=ExprRef(member(storage,args,1u64));
            let factory=effect_function_reference(storage,step.value);
            if (factory.name.bytes!=address()
                && host.names.function(host.context,factory.name,address())==EffectResolution::Unique) {
                cursor.phase=20;
                step.action=CallAction::Factory;
                step.types=factory.types;
                step.span=node<ExprNode>(storage,step.value.offset).span;
            } else {
                step.action=CallAction::Generator;
            }
            return step;
        }
    }
    if (cursor.phase == 20) {
        cursor.phase = 21;
        if (previous == 0) {
            step.action = CallAction::FactoryEffects; return step;
        }
        cursor.phase = 23; step.action = CallAction::Generator;
        step.value = ExprRef(member(storage, args, 1u64)); step.contents = previous; return step;
    }
    if (cursor.phase == 21) {
        cursor.phase = 23;
        if (previous == 0) {
            step.action = CallAction::Generator; step.value = ExprRef(member(storage, args, 1u64)); return step;
        }
    }
    if (cursor.phase == 22) {
        cursor.phase = 23;
        step.action = CallAction::Visit; step.value = call.callee; step.access = Access::Read; return step;
    }
    if (cursor.phase == 23) {
        u64 index = cursor.index;
        if (index >= args.count || (indirect && index >= signature.parameters)) { return step; }
        cursor.index += 1u64;
        step.action = CallAction::Visit; step.value = ExprRef(member(storage, args, index));
        if (cursor.signature == 1 && index < signature.parameters) {
            step.access = host.parameter(signature.function, index);
        } else {
            step.access = cursor.signature == 2 && index < parameters.count
                ? declared_access(parameter(declared, parameters, index)) : cursor.default_access;
        }
        return step;
    }
    return step;
}

IntegerWide wide(u64 value) on cpu { return IntegerWide(value, 0u64); }

NumericTransfer numeric_kind(NumericKind kind, u32 flags) on cpu {
    IntegerWide zero = wide(0u64);
    return NumericTransfer(kind, flags, zero, zero, zero, zero);
}

extern "C" NumericTransfer numeric_shift(u32 amount, u32 subtract) on cpu {
    IntegerWide zero = wide(0u64);
    IntegerWide step = wide(u64(amount));
    if (subtract != 0) {
        step = range_negate(step);
        return NumericTransfer(NumericKind::Shift, 0, step, step, step, zero);
    }
    return NumericTransfer(NumericKind::Shift, 0, step, step, zero, step);
}

bool is_zero(IntegerWide value) on cpu {
    return value.low == 0u64 && value.high == 0u64;
}

extern "C" bool numeric_zero_delta(NumericTransfer effect) on cpu {
    return effect.kind == NumericKind::Shift && is_zero(effect.low) && is_zero(effect.high);
}

extern "C" bool numeric_identity(NumericTransfer effect) on cpu {
    return numeric_zero_delta(effect)
        && is_zero(effect.least) && is_zero(effect.most);
}

NumericTransfer numeric_ordered(u32 flags) on cpu {
    return numeric_kind(flags == 0 ? NumericKind::Unknown : NumericKind::Ordered, flags);
}

extern "C" NumericCombination numeric_then(NumericTransfer left, NumericTransfer right) on cpu {
    NumericTransfer unknown = numeric_kind(NumericKind::Unknown, 0);
    if (right.kind == NumericKind::Assign) { return NumericCombination(right, NumericProofAction::Right); }
    if ((left.kind == NumericKind::Assign || left.kind == NumericKind::Reflect || left.kind == NumericKind::Ordered)
        && numeric_identity(right)) { return NumericCombination(left, NumericProofAction::Left); }
    if (numeric_identity(left) && (right.kind == NumericKind::Ordered || right.kind == NumericKind::Reflect)) {
        return NumericCombination(right, NumericProofAction::Right);
    }
    if (left.kind == NumericKind::Assign && right.kind == NumericKind::Ordered) {
        return NumericCombination(left, NumericProofAction::Retain);
    }
    if (left.kind == NumericKind::Ordered && right.kind == NumericKind::Ordered) {
        return NumericCombination(numeric_ordered(left.flags & right.flags), NumericProofAction::None);
    }
    if (left.kind == NumericKind::Assign && right.kind == NumericKind::Shift) {
        return NumericCombination(left, NumericProofAction::Shift);
    }
    if (left.kind == NumericKind::Reflect && right.kind == NumericKind::Reflect && left.flags == right.flags) {
        return NumericCombination(left, NumericProofAction::None);
    }
    if (left.kind != NumericKind::Shift || right.kind != NumericKind::Shift) {
        return NumericCombination(unknown, NumericProofAction::None);
    }
    IntegerWideChecked low = integer_wide_checked_add(left.low, right.low);
    IntegerWideChecked high = integer_wide_checked_add(left.high, right.high);
    IntegerWideChecked least = integer_wide_checked_add(left.low, right.least);
    IntegerWideChecked most = integer_wide_checked_add(left.high, right.most);
    if (low.present == 0 || high.present == 0 || least.present == 0 || most.present == 0) {
        return NumericCombination(unknown, NumericProofAction::None);
    }
    return NumericCombination(NumericTransfer(NumericKind::Shift, 0, low.value, high.value,
        range_min(left.least, least.value), range_max(left.most, most.value)), NumericProofAction::None);
}

bool numeric_join_identity(NumericTransfer effect) on cpu {
    return effect.kind == NumericKind::Assign || effect.kind == NumericKind::Ordered || effect.kind == NumericKind::Reflect;
}

extern "C" NumericCombination numeric_join(NumericTransfer left, NumericTransfer right) on cpu {
    if (left.kind == NumericKind::Missing) { return NumericCombination(right, NumericProofAction::Right); }
    if (right.kind == NumericKind::Missing) { return NumericCombination(left, NumericProofAction::Left); }
    if (left.kind == NumericKind::Assign && right.kind == NumericKind::Assign) {
        return NumericCombination(left, NumericProofAction::Join);
    }
    if (left.kind == NumericKind::Ordered && right.kind == NumericKind::Ordered) {
        return NumericCombination(numeric_ordered(left.flags & right.flags), NumericProofAction::None);
    }
    if (left.kind == NumericKind::Reflect && right.kind == NumericKind::Reflect && left.flags == right.flags) {
        return NumericCombination(left, NumericProofAction::None);
    }
    if (numeric_identity(right) && numeric_join_identity(left)) { return NumericCombination(left, NumericProofAction::Left); }
    if (numeric_identity(left) && numeric_join_identity(right)) { return NumericCombination(right, NumericProofAction::Right); }
    if (left.kind == NumericKind::Shift && right.kind == NumericKind::Shift) {
        return NumericCombination(NumericTransfer(NumericKind::Shift, 0, range_min(left.low, right.low),
            range_max(left.high, right.high), range_min(left.least, right.least), range_max(left.most, right.most)),
            NumericProofAction::None);
    }
    return NumericCombination(numeric_kind(NumericKind::Unknown, 0), NumericProofAction::None);
}

bool numeric_no_wrap(NumericTransfer effect, IntegerWide lower, IntegerWide upper) on cpu {
    IntegerWideChecked least = integer_wide_checked_add(lower, effect.least);
    IntegerWideChecked most = integer_wide_checked_add(upper, effect.most);
    return least.present != 0 && most.present != 0 && !range_less(least.value, wide(0u64))
        && !range_less(wide(4294967295u64), most.value);
}

u32 numeric_order(bool lower, bool upper) on cpu {
    return (lower ? 1 : 0) | (upper ? 2 : 0);
}

u32 numeric_shift_order(NumericTransfer effect) on cpu {
    return numeric_order(!range_less(effect.low, wide(0u64)), !range_less(wide(0u64), effect.high));
}

extern "C" NumericTransfer numeric_nested_order(NumericTransfer effect, NumericRange guard, NumericRange assigned) on cpu {
    if (effect.kind == NumericKind::Missing) { return numeric_ordered(3); }
    if (effect.kind == NumericKind::Ordered) { return effect; }
    if (effect.kind == NumericKind::Assign) {
        return numeric_ordered(numeric_order(assigned.lower >= guard.upper, assigned.upper <= guard.lower));
    }
    if (effect.kind == NumericKind::Shift && numeric_no_wrap(effect, wide(u64(guard.lower)), wide(u64(guard.upper)))) {
        return numeric_ordered(numeric_shift_order(effect));
    }
    return numeric_kind(NumericKind::Unknown, 0);
}

NumericIterations numeric_iterations(NumericTransfer effect, NumericRange input, NumericRange guard) on cpu {
    if (effect.kind != NumericKind::Shift) { return NumericIterations(0, 0u64); }
    if (input.upper < guard.lower || input.lower > guard.upper) { return NumericIterations(1, 0u64); }
    if (!numeric_no_wrap(effect, wide(u64(guard.lower)), wide(u64(guard.upper)))) {
        return NumericIterations(0, 0u64);
    }
    IntegerWide divisor;
    u32 distance;
    if (range_less(effect.high, wide(0u64))) {
        divisor = range_negate(effect.high);
        if (range_less(divisor, wide(0u64))) { return NumericIterations(0, 0u64); }
        distance = input.upper - guard.lower;
    } else if (range_less(wide(0u64), effect.low)) {
        divisor = effect.low;
        distance = guard.upper - input.lower;
    } else {
        return NumericIterations(0, 0u64);
    }
    return NumericIterations(1, integer_wide_unsigned_divide(wide(u64(distance)), divisor).quotient.low + 1u64);
}

extern "C" NumericIterations numeric_loop_limit(NumericIterations limit, NumericTransfer effect,
    NumericRange input, NumericRange guard, NumericLimitUse consumer) on cpu {
    NumericIterations candidate = effect.kind == NumericKind::Missing && consumer == NumericLimitUse::Write
        ? NumericIterations(1, 1u64)
        : numeric_iterations(effect, input, guard);
    if (candidate.present != 0 && (limit.present == 0 || candidate.count < limit.count)) {
        return candidate;
    }
    return limit;
}

IntegerWideChecked numeric_endpoint(u32 input, u64 iterations, IntegerWide shift, bool lower) on cpu {
    IntegerWideChecked delta = integer_wide_checked_multiply(wide(iterations), shift);
    if (delta.present == 0) { return delta; }
    IntegerWide extreme = lower ? range_min(delta.value, wide(0u64)) : range_max(delta.value, wide(0u64));
    return integer_wide_checked_add(wide(u64(input)), extreme);
}

NumericRanges numeric_ranges(NumericTransfer effect, NumericRange input, NumericIterations iterations) on cpu {
    NumericRange empty = NumericRange(0, 0);
    NumericRanges missing = NumericRanges(0, empty, empty);
    if (iterations.present == 0 || effect.kind != NumericKind::Shift) { return missing; }
    // The entry remains a sound range for a body that never executes.
    u64 before = iterations.count == 0u64 ? 0u64 : iterations.count - 1u64;
    IntegerWideChecked body_low = numeric_endpoint(input.lower, before, effect.low, true);
    IntegerWideChecked body_high = numeric_endpoint(input.upper, before, effect.high, false);
    if (body_low.present == 0 || body_high.present == 0 || !numeric_no_wrap(effect, body_low.value, body_high.value)) {
        return missing;
    }
    IntegerWideChecked header_low = numeric_endpoint(input.lower, iterations.count, effect.low, true);
    IntegerWideChecked header_high = numeric_endpoint(input.upper, iterations.count, effect.high, false);
    if (header_low.present == 0 || header_high.present == 0) { return missing; }
    return NumericRanges(1, NumericRange(u32(body_low.value.low), u32(body_high.value.low)),
        NumericRange(u32(header_low.value.low), u32(header_high.value.low)));
}

NumericRetention numeric_retention(NumericTransfer effect, NumericRange input, NumericRange guard, u32 bounded) on cpu {
    if (effect.kind == NumericKind::Missing) { return NumericRetention(3, NumericProofAction::None); }
    if (effect.kind == NumericKind::Ordered) { return NumericRetention(effect.flags, NumericProofAction::None); }
    if (effect.kind == NumericKind::Assign) { return NumericRetention(3, NumericProofAction::Join); }
    if (effect.kind == NumericKind::Reflect) { return NumericRetention(3, NumericProofAction::Reflect); }
    if (effect.kind == NumericKind::Shift) {
        u32 flags = numeric_shift_order(effect);
        u32 lower = max(guard.lower, (flags & 1) != 0 ? input.lower : 0);
        u32 upper = min(guard.upper, (flags & 2) != 0 ? input.upper : u32(4294967295u64));
        if (bounded != 0 || numeric_no_wrap(effect, wide(u64(lower)), wide(u64(upper)))) {
            return NumericRetention(flags, NumericProofAction::None);
        }
    }
    return NumericRetention(0, NumericProofAction::None);
}

extern "C" NumericBounds numeric_loop_bounds(NumericTransfer effect, NumericRange input,
    NumericRange guard, NumericIterations limit) on cpu {
    NumericRanges ranges = numeric_ranges(effect, input, limit);
    return NumericBounds(ranges, numeric_retention(effect, input, guard, ranges.present));
}

address write_ordinal_bound(address ordinal, u32 value, u32 minimum) on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    let owner = address_of(facts);
    u8 scalar = u8(u32(BuiltinScalar::U32));
    let key = fact_tree_prepare_key(owner);
    materialize_fact(fact_bound(ordinal, address_of(scalar), u64(value), minimum), key);
    fact_tree_insert(owner, key);
    return checked_clause_facts(owner);
}

EvaluatedCondition write_range_endpoint(address ordinal, u32 value, bool lower) on cpu {
    let yes = write_ordinal_bound(ordinal, value, u32(lower));
    if (lower) {
        let no = value == 0 ? clause_impossible() : write_ordinal_bound(ordinal, value - 1, 0);
        return EvaluatedCondition(no, yes);
    }
    let no = value == u32(4294967295u64) ? clause_impossible() : write_ordinal_bound(ordinal, value + 1, 1);
    return EvaluatedCondition(no, yes);
}

EvaluatedCondition write_range_condition(NumericRange range, address guard) on cpu {
    let key = make_key_identity(NumericIdentity(IdentityKind::ElementIndex, 0u64, 0u64, 0u64));
    let ordinal = address_of(key);
    EvaluatedCondition first = write_range_endpoint(ordinal, range.lower, true);
    if (guard != address()) {
        let combined = combine_write_conditions(unsafe_position<EvaluatedCondition>(guard), first, false);
        release_write_condition(first);
        first = combined;
    }
    let last = write_range_endpoint(ordinal, range.upper, false);
    let condition = combine_write_conditions(first, last, false);
    release_write_condition(first);
    release_write_condition(last);
    return condition;
}

NumericCandidate numeric_write_candidate(inout usize index,u32 ambient_live,NumericCandidateHost host) on cpu
    requires nonzero(host.ambient) {
    while(index<host.locals.count) {
        let at=index;
        index+=1u64;
        let source=effect_binding_source(host.locals,at);
        let local=unsafe_position<StatementBinding>(source.row);
        if(local.kind==EffectLocalKind::Initialized) {
            return NumericCandidate(NumericCandidateKind::Local,at,source_text(source.storage,local.name),
                address(),local.value,local.after);
        }
    }
    if(ambient_live!=0) {
        while(true) {
            let item=host.ambient(host.environment);
            if(item.present==0) { break; }
            if(item.ordinal!=0 && item.located!=0
                && effect_binding(host.locals,item.name)==host.locals.count) {
                return NumericCandidate(NumericCandidateKind::Ambient,index,item.name,item.owner,ExprRef(0u64),Slice(0u64,0u64));
            }
        }
    }
    return NumericCandidate(NumericCandidateKind::Finish,index,NameBytes(address(),0u64),address(),ExprRef(0u64),Slice(0u64,0u64));
}

extern "C" NumericPreparationNeed prepare_numeric_write(inout NumericPreparation cursor,inout NumericWriteSet writes,
    read NumericPreparationResult result,u32 ambient_live,NumericCandidateHost host) on cpu
    requires nonzero(host.ambient) {
    let previous = cursor.need;
    cursor.need = NumericPreparationNeed::Next;
    if (previous == NumericPreparationNeed::Type && result.present != 0) {
        cursor.need = NumericPreparationNeed::Initializer;
    } else if (previous == NumericPreparationNeed::Initializer && result.present != 0) {
        cursor.need = NumericPreparationNeed::Entry;
    } else if (previous == NumericPreparationNeed::Entry && result.transfer.kind == NumericKind::Assign) {
        cursor.input = result.range;
        cursor.need = NumericPreparationNeed::Before;
    } else if (previous == NumericPreparationNeed::Before && numeric_zero_delta(result.transfer)) {
        cursor.need = NumericPreparationNeed::Guard;
    } else if (previous == NumericPreparationNeed::Guard) {
        cursor.guard = result.range;
        cursor.need = NumericPreparationNeed::Body;
    } else if (previous == NumericPreparationNeed::Body) {
        record_numeric_write(writes,cursor,result.transfer);
    }
    if (cursor.need == NumericPreparationNeed::Next) {
        cursor.candidate = numeric_write_candidate(cursor.next,ambient_live,host);
        cursor.need = cursor.candidate.kind == NumericCandidateKind::Finish ? NumericPreparationNeed::Complete :
            cursor.candidate.kind == NumericCandidateKind::Local ? NumericPreparationNeed::Type : NumericPreparationNeed::Entry;
    }
    return cursor.need;
}

void record_numeric_write(inout NumericWriteSet writes,read NumericPreparation cursor,
    NumericTransfer effect) on cpu {
    let limit = numeric_loop_limit(writes.limit,effect,cursor.input,cursor.guard,NumericLimitUse::Write);
    unsafe_position<NumericWriteBound>(append_loop_row(writes.rows,size_of<NumericWriteBound>())) =
        NumericWriteBound(cursor.candidate.name,effect,cursor.input);
    writes.limit = limit;
}

extern "C" NumericWriteSelection numeric_write_selection(read NumericWriteSet writes,
    bootstrap.c_function::Text name, address guard) on cpu {
    let limit = writes.limit;
    let guard_only = NumericWriteSelection(guard == address()
        ? NumericWriteSelectionKind::None : NumericWriteSelectionKind::Guard, NumericRange(0, 0));
    if (limit.present == 0) { return guard_only; }
    if (limit.count == 0u64) { return NumericWriteSelection(NumericWriteSelectionKind::Never, NumericRange(0, 0)); }
    usize index = 0u64;
    while (index < writes.rows.count) {
        let entry = unsafe_position<NumericWriteBound>(unsafe_address(
            address_bits(writes.rows.data) + index * size_of<NumericWriteBound>()));
        if (compare_name(NameBytes(name.bytes,name.length),entry.name) == 0) {
            if (entry.transfer.kind == NumericKind::Missing) {
                return NumericWriteSelection(NumericWriteSelectionKind::Range, entry.input);
            }
            let ranges = numeric_ranges(entry.transfer, entry.input, limit);
            if (ranges.present != 0) { return NumericWriteSelection(NumericWriteSelectionKind::Range, ranges.body); }
            break;
        }
        index += 1u64;
    }
    return guard_only;
}

extern "C" EvaluatedCondition numeric_write_condition(NumericWriteSelection selection, address guard,
    NumericTransfer observed) on cpu {
    if (selection.kind == NumericWriteSelectionKind::None) { return EvaluatedCondition(address(), address()); }
    if (selection.kind == NumericWriteSelectionKind::Never || observed.kind == NumericKind::Missing) {
        return literal_write_condition(false);
    }
    if (!numeric_zero_delta(observed)) { return EvaluatedCondition(address(), address()); }
    return selection.kind == NumericWriteSelectionKind::Range
        ? write_range_condition(selection.range, guard) : retained_write_condition(guard);
}

bool numeric_arguments_contain(StorageView storage, Slice arguments, ExprRef selected) on cpu {
    u64 i = 0u64; while (i < arguments.count) {
        if (numeric_expression_contains(storage, ExprRef(member(storage, arguments, i)), selected)) { return true; }
        i += 1u64;
    }
    return false;
}

bool numeric_expression_contains(StorageView storage, ExprRef root, ExprRef selected) on cpu {
    if (root.offset == selected.offset) { return true; }
    match (node<ExprNode>(storage, root.offset).kind) {
        ExprKind::Member(value) { return numeric_expression_contains(storage, value.base, selected); }
        ExprKind::Index(value) { return numeric_expression_contains(storage, value.base, selected)
            || numeric_expression_contains(storage, value.index, selected); }
        ExprKind::Call(value) { return numeric_arguments_contain(storage, value.arguments, selected); }
        ExprKind::Invoke(value) { return numeric_expression_contains(storage, value.callee, selected)
            || numeric_arguments_contain(storage, value.arguments, selected); }
        ExprKind::Construct(value) { return numeric_arguments_contain(storage, value.arguments, selected); }
        ExprKind::Specialize(value) { return numeric_arguments_contain(storage, value.arguments, selected); }
        ExprKind::Cooperate(value) { return numeric_arguments_contain(storage, value.arguments, selected); }
        ExprKind::Target(value) { return numeric_expression_contains(storage, value.value, selected); }
        ExprKind::Unary(value) { return numeric_expression_contains(storage, value.value, selected); }
        ExprKind::Binary(value) { return numeric_expression_contains(storage, value.left, selected)
            || numeric_expression_contains(storage, value.right, selected); }
        ExprKind::Select(value) { return numeric_expression_contains(storage, value.condition, selected)
            || numeric_expression_contains(storage, value.yes, selected)
            || numeric_expression_contains(storage, value.no, selected); }
        ExprKind::Number(value) {}
        ExprKind::StaticU32(value) {}
        ExprKind::Bool(value) {}
        ExprKind::Name(value) {}
        ExprKind::FunctionRef(value) {}
    }
    return false;
}

extern "C" bool numeric_contains_expression(SignatureNode root, SignatureNode selected) on cpu {
    return address_bits(root.storage.nodes) == address_bits(selected.storage.nodes)
        && numeric_expression_contains(root.storage, ExprRef(root.offset), ExprRef(selected.offset));
}

bool numeric_block_contains(StorageView storage, Slice body, ExprRef selected) on cpu {
    u64 i = 0u64; while (i < body.count) {
        if (numeric_statement_contains(storage, StmtRef(member(storage, body, i)), selected)) { return true; }
        i += 1u64;
    }
    return false;
}

bool numeric_statement_contains(StorageView storage, StmtRef root, ExprRef selected) on cpu {
    match (node<StmtNode>(storage, root.offset).kind) {
        StmtKind::Let(value) { return numeric_expression_contains(storage, value.value, selected); }
        StmtKind::Expr(value) { return numeric_expression_contains(storage, value, selected); }
        StmtKind::Return(value) { return value.present != 0 && numeric_expression_contains(storage, value.value, selected); }
        StmtKind::Seek(value) { return numeric_expression_contains(storage, value.value, selected); }
        StmtKind::Assign(value) { return numeric_expression_contains(storage, value.target, selected)
            || numeric_expression_contains(storage, value.value, selected); }
        StmtKind::If(value) { return numeric_expression_contains(storage, value.condition, selected)
            || numeric_block_contains(storage, value.yes, selected) || numeric_block_contains(storage, value.no, selected); }
        StmtKind::Match(value) {
            if (numeric_expression_contains(storage, value.value, selected)) { return true; }
            u64 i = 0u64; while (i < value.arms.count) {
                if (numeric_block_contains(storage, node<ArmNode>(storage, member(storage, value.arms, i)).body, selected)) { return true; }
                i += 1u64;
            }
        }
        StmtKind::While(value) { return numeric_expression_contains(storage, value.condition, selected)
            || numeric_block_contains(storage, value.body, selected); }
        StmtKind::For(value) { return numeric_expression_contains(storage, value.start, selected)
            || (value.end.present != 0 && numeric_expression_contains(storage, value.end.value, selected))
            || numeric_block_contains(storage, value.body, selected); }
        StmtKind::Parallel(value) {
            ParallelNode domain = node<ParallelNode>(storage, value.domain.offset);
            return (domain.count.present != 0 && numeric_expression_contains(storage, domain.count.value, selected))
                || (domain.selection.present != 0 && numeric_expression_contains(storage, domain.selection.value, selected))
                || numeric_block_contains(storage, value.body, selected);
        }
        StmtKind::Declare(value) {}
        StmtKind::Break() {}
        StmtKind::Continue() {}
        StmtKind::Phase() {}
    }
    return false;
}

extern "C" bool numeric_contains_statement(SignatureNode root, SignatureNode selected) on cpu {
    return address_bits(root.storage.nodes) == address_bits(selected.storage.nodes)
        && numeric_statement_contains(root.storage, StmtRef(root.offset), ExprRef(selected.offset));
}

extern "C" bool numeric_loop_control(StorageView storage, Slice body, u32 seek) on cpu {
    u64 i = 0u64; while (i < body.count) {
        match (node<StmtNode>(storage, member(storage, body, i)).kind) {
            StmtKind::Break() { if (seek == 0) { return true; } }
            StmtKind::Seek(value) { if (seek != 0) { return true; } }
            StmtKind::If(value) {
                if (numeric_loop_control(storage, value.yes, seek) || numeric_loop_control(storage, value.no, seek)) { return true; }
            }
            StmtKind::Match(value) {
                u64 arm = 0u64; while (arm < value.arms.count) {
                    if (numeric_loop_control(storage, node<ArmNode>(storage, member(storage, value.arms, arm)).body, seek)) { return true; }
                    arm += 1u64;
                }
            }
            StmtKind::Declare(value) {}
            StmtKind::Let(value) {}
            StmtKind::Assign(value) {}
            StmtKind::Expr(value) {}
            StmtKind::While(value) {}
            StmtKind::For(value) {}
            StmtKind::Parallel(value) {}
            StmtKind::Return(value) {}
            StmtKind::Continue() {}
            StmtKind::Phase() {}
        }
        i += 1u64;
    }
    return false;
}

NumericPathStep numeric_value(NumericPathStep step, NumericPathAction action, ExprRef value, u32 observe) on cpu {
    NumericPathStep updated = step;
    updated.action = action;
    updated.value = value;
    updated.observe = observe;
    return updated;
}

extern "C" NumericPathStep numeric_path_step(StorageView storage, Slice block, NumericPathCursor cursor,
    Truth truth, u32 reaches, Optional<SignatureNode> point,inout LoopStorage locals,usize outer) on cpu {
    bootstrap.ast_storage::Text empty = bootstrap.ast_storage::Text(0, Span(0u64, 0u64));
    let none = ExprRef(0u64);
    let untyped = Optional<TypeRef>(0, TypeRef(0u64));
    let no_body = Slice(0u64, 0u64);
    NumericPathStep step = NumericPathStep(cursor, NumericPathAction::Next, StmtRef(0u64), none, no_body, 0);
    if (cursor.child_binding!=0) {
        locals.count -= 1u64;
        step.cursor.child_binding = 0;
    }
    if (reaches == 0 || cursor.index >= block.count) {
        locals.count = outer;
        step.action = NumericPathAction::Finish;
        return step;
    }
    step.cursor.phase += 1;
    step.statement = StmtRef(member(storage, block, cursor.index));
    SignatureNode source = SignatureNode(storage, step.statement.offset);
    u32 phase = cursor.phase;
    match (node<StmtNode>(storage, source.offset).kind) {
        StmtKind::Declare(value) {
            push_effect_binding(locals,StatementBinding(EffectLocalKind::Typed,value.name,empty,
                Optional<TypeRef>(1,value.ty),none,no_body));
        }
        StmtKind::Let(value) {
            if (phase == 0) { return numeric_value(step, NumericPathAction::Expression, value.value, 1); }
            if (phase == 1) {
                let after = cursor.index + 1u64;
                push_effect_binding(locals,StatementBinding(EffectLocalKind::Initialized,value.name,empty,
                    value.annotation,value.value,Slice(block.offset+after*size_of<u64>(),block.count-after)));
            }
        }
        StmtKind::Assign(value) {
            if (phase == 0) { return numeric_value(step, NumericPathAction::Target, value.target, 0); }
            if (phase == 1) { return numeric_value(step, NumericPathAction::Expression, value.value, 1); }
            if (phase == 2) { step.action = NumericPathAction::Assignment; }
        }
        StmtKind::Expr(value) {
            if (phase == 0) { return numeric_value(step, NumericPathAction::Expression, value, 1); }
        }
        StmtKind::If(value) {
            if (phase == 0) { return numeric_value(step, NumericPathAction::Expression, value.condition, 1); }
            if (phase == 1) { return numeric_value(step, NumericPathAction::Condition, value.condition, 0); }
            if (phase == 2 && truth != Truth::False) {
                step.action = NumericPathAction::Yes;
                step.body = value.yes;
                return step;
            }
            if (phase <= 3 && truth != Truth::True) {
                step.action = NumericPathAction::No;
                step.cursor.phase = 4;
                step.body = value.no;
            }
        }
        StmtKind::Match(value) {
            if (phase == 0) { return numeric_value(step, NumericPathAction::Expression, value.value, 2); }
            if (cursor.arm < value.arms.count) {
                ArmNode arm = node<ArmNode>(storage, member(storage, value.arms, cursor.arm));
                step.action = NumericPathAction::Arm;
                step.cursor.arm += 1u64;
                step.body = arm.body;
                if (arm.binding.present!=0) {
                    push_effect_binding(locals,StatementBinding(EffectLocalKind::Payload,arm.binding.value,
                        arm.variant,untyped,value.value,no_body));
                    step.cursor.child_binding = 1;
                }
            }
        }
        StmtKind::Seek(value) {
            if (phase == 0) { return numeric_value(step, NumericPathAction::Expression, value.value, 0); }
            step.action = NumericPathAction::Reenter;
        }
        StmtKind::Continue() { step.action = NumericPathAction::Reenter; }
        StmtKind::Break() { step.action = NumericPathAction::Stop; }
        StmtKind::Return(value) { step.action = NumericPathAction::Stop; }
        StmtKind::While(value) {
            if (phase == 0) {
                if (point.present != 0 && address_bits(storage.nodes) == address_bits(point.value.storage.nodes)
                    && value.condition.offset == point.value.offset) {
                    locals.count = outer;
                    step.action = NumericPathAction::ObserveLoop;
                    return step;
                }
                step.action = NumericPathAction::Nested;
                step.value = value.condition;
                step.body = value.body;
                step.observe = 1;
            } else if (phase == 1 && point.present != 0 && numeric_contains_statement(source, point.value)) {
                step.action = NumericPathAction::NestedPoint;
                step.body = value.body;
            }
        }
        StmtKind::For(value) {
            if (phase == 0) { step.action = NumericPathAction::Nested; }
            if (phase == 1 && point.present != 0 && numeric_contains_statement(source, point.value)) {
                step.action = NumericPathAction::NestedPoint;
                step.body = value.body;
                let kind = value.end.present != 0 ? EffectLocalKind::Range : EffectLocalKind::Element;
                push_effect_binding(locals,StatementBinding(kind,value.name,empty,untyped,value.start,no_body));
                step.cursor.child_binding = 1;
            }
        }
        StmtKind::Parallel(value) {
            if (phase == 0) { step.action = NumericPathAction::Nested; }
            if (phase == 1 && point.present != 0 && numeric_contains_statement(source, point.value)) {
                step.action = NumericPathAction::NestedPoint;
                step.body = value.body;
                let dataset = node<ParallelNode>(storage, value.domain.offset).dataset;
                push_effect_binding(locals,parallel_scope_binding(value.name,dataset));
                step.cursor.child_binding = 1;
            }
        }
        StmtKind::Phase() {}
    }
    if (step.action == NumericPathAction::Next) {
        step.cursor = NumericPathCursor(cursor.index + 1u64, 0u64, 0, 0);
    }
    if (step.action == NumericPathAction::Stop || step.action == NumericPathAction::Reenter) {
        locals.count = outer;
    }
    return step;
}

extern "C" NumericRhsStep numeric_rhs_step(SignatureNode source, u32 phase, u32 accepted,
    u32 length, u32 same_name) on cpu {
    StorageView storage = source.storage;
    match (node<StmtNode>(storage, source.offset).kind) {
        StmtKind::Assign(assign) {
            bool equal = spelling(storage, assign.operation, "=");
            if (length != 0) {
                if (!equal) { return NumericRhsStep(0, NumericRhsAction::Unknown, assign.value); }
                match (node<ExprNode>(storage, assign.value.offset).kind) {
                    ExprKind::Call(value) {
                        if (spelling(storage, value.name, "resize") && value.arguments.count == 3u64) {
                            if (phase == 0) { return NumericRhsStep(1, NumericRhsAction::Resize, assign.value); }
                            if (accepted != 0) { return NumericRhsStep(0, NumericRhsAction::Length,
                                ExprRef(member(storage, value.arguments, 1u64))); }
                        }
                    }
                    ExprKind::Specialize(value) {
                        if (spelling(storage, value.name, "dataset") && value.arguments.count != 0u64) {
                            return NumericRhsStep(0, NumericRhsAction::Length, ExprRef(member(storage, value.arguments, 0u64)));
                        }
                    }
                    ExprKind::Name(value) {
                        if (same_name != 0) { return NumericRhsStep(0, NumericRhsAction::Preserve, assign.value); }
                    }
                    ExprKind::Number(unused) {}
                    ExprKind::StaticU32(unused) {}
                    ExprKind::Bool(unused) {}
                    ExprKind::Member(unused) {}
                    ExprKind::Index(unused) {}
                    ExprKind::Invoke(unused) {}
                    ExprKind::Construct(unused) {}
                    ExprKind::FunctionRef(unused) {}
                    ExprKind::Cooperate(unused) {}
                    ExprKind::Target(unused) {}
                    ExprKind::Unary(unused) {}
                    ExprKind::Binary(unused) {}
                    ExprKind::Select(unused) {}
                }
                return NumericRhsStep(0, NumericRhsAction::Unknown, assign.value);
            }
            if (spelling(storage, assign.operation, "+=")) { return NumericRhsStep(0, NumericRhsAction::Shift, assign.value); }
            if (spelling(storage, assign.operation, "-=")) { return NumericRhsStep(0, NumericRhsAction::Subtract, assign.value); }
            if (equal) {
                match (node<ExprNode>(storage, assign.value.offset).kind) {
                    ExprKind::Binary(value) {
                        bool plus = spelling(storage, value.operation, "+");
                        bool minus = spelling(storage, value.operation, "-");
                        if (plus || minus) {
                            if (phase == 0) { return NumericRhsStep(1, NumericRhsAction::Relative, value.left); }
                            if (phase == 1 && accepted != 0) {
                                return NumericRhsStep(0, plus ? NumericRhsAction::Shift : NumericRhsAction::Subtract, value.right);
                            }
                            if (phase == 1) { return NumericRhsStep(2, NumericRhsAction::Relative, value.right); }
                            if (phase == 2 && accepted != 0) {
                                return NumericRhsStep(0, plus ? NumericRhsAction::Shift : NumericRhsAction::Reflect, value.left);
                            }
                        }
                    }
                    ExprKind::Number(unused) {}
                    ExprKind::StaticU32(unused) {}
                    ExprKind::Bool(unused) {}
                    ExprKind::Name(unused) {}
                    ExprKind::Member(unused) {}
                    ExprKind::Index(unused) {}
                    ExprKind::Call(unused) {}
                    ExprKind::Invoke(unused) {}
                    ExprKind::Construct(unused) {}
                    ExprKind::Specialize(unused) {}
                    ExprKind::FunctionRef(unused) {}
                    ExprKind::Cooperate(unused) {}
                    ExprKind::Target(unused) {}
                    ExprKind::Unary(unused) {}
                    ExprKind::Select(unused) {}
                }
                if (phase < 3) { return NumericRhsStep(3, NumericRhsAction::Relative, assign.value); }
                return NumericRhsStep(0, accepted != 0 ? NumericRhsAction::Preserve : NumericRhsAction::Value, assign.value);
            }
        }
        StmtKind::Declare(unused) {}
        StmtKind::Let(unused) {}
        StmtKind::Expr(unused) {}
        StmtKind::If(unused) {}
        StmtKind::Match(unused) {}
        StmtKind::While(unused) {}
        StmtKind::For(unused) {}
        StmtKind::Parallel(unused) {}
        StmtKind::Return(unused) {}
        StmtKind::Break() {}
        StmtKind::Continue() {}
        StmtKind::Phase() {}
        StmtKind::Seek(unused) {}
    }
    return NumericRhsStep(0, NumericRhsAction::Unknown, ExprRef(0u64));
}

extern "C" ElementWriteCoverage begin_element_write(u32 unique, u32 exact, u32 whole, u32 singleton,
    address index, address when, address context, cfn<void,address,ElementWriteTerm,address> select) on cpu
    requires nonzero(select) {
    let scoped = unique != 0 && exact != 0;
    if (scoped) {
        select(context, ElementWriteTerm::Parents, address());
        select(context, index != address() ? ElementWriteTerm::Index : ElementWriteTerm::Unknown, index);
    } else if (when != address()) {
        select(context, ElementWriteTerm::Unknown, address());
    }
    if (when != address()) { select(context, ElementWriteTerm::When, when); }

    if (!scoped) { return ElementWriteCoverage::Partial; }
    if (whole != 0) { return ElementWriteCoverage::Whole; }
    return singleton != 0 ? ElementWriteCoverage::Singleton : ElementWriteCoverage::Partial;
}

extern "C" u32 finish_element_write(ElementWriteCoverage coverage, address one, address when, address context,
    cfn<void,address,ElementCoverageTerm,address> include, cfn<u32,address> complete) on cpu
    requires nonzero(include) requires nonzero(complete) {
    if (coverage == ElementWriteCoverage::Singleton) { include(context, ElementCoverageTerm::Length, one); }
    if (when != address()) { include(context, ElementCoverageTerm::When, when); }
    return complete(context) == 0 ? 1 : 0;
}

DatasetWriteCursor next_dataset_write_resource(DatasetWriteCursor previous, usize resources) on cpu {
    DatasetWriteCursor cursor = previous;
    cursor.resource += 1u64;
    cursor.need = cursor.resource < resources ? DatasetWriteNeed::Resource : DatasetWriteNeed::Commit;
    return cursor;
}

extern "C" DatasetWriteCursor application_dataset_write_step(DatasetWriteCursor previous,
        DatasetWriteFacts facts) on cpu {
    DatasetWriteCursor cursor = previous;
    if (cursor.need == DatasetWriteNeed::Start || cursor.need == DatasetWriteNeed::Commit) {
        if (cursor.need == DatasetWriteNeed::Commit) { cursor.binding += 1u64; }
        cursor.need = cursor.binding < facts.bindings ? DatasetWriteNeed::Binding : DatasetWriteNeed::Complete;
        return cursor;
    }
    if (cursor.need == DatasetWriteNeed::Binding) {
        cursor.resource = 0u64;
        cursor.need = facts.resources != 0u64 ? DatasetWriteNeed::Resource : DatasetWriteNeed::Commit;
        return cursor;
    }
    if (cursor.need == DatasetWriteNeed::Resource) {
        if (facts.scopes == 0u64) { return next_dataset_write_resource(cursor, facts.resources); }
        cursor.scope = 0u64;
        cursor.need = DatasetWriteNeed::Scope;
        return cursor;
    }
    if (cursor.need == DatasetWriteNeed::Scope) {
        cursor.precise = u32(facts.scopes == 1u64 && facts.exact != 0);
        cursor.action = cursor.precise == 0 ? DatasetModelAction::Merge :
            facts.projected == 0u64 ? DatasetModelAction::Replace : DatasetModelAction::Project;
        cursor.parent = 0u64;
    } else if (cursor.need == DatasetWriteNeed::Descend) {
        if (facts.present == 0) {
            cursor.need = DatasetWriteNeed::Discard;
            return cursor;
        }
        if (facts.minimum != 1 || facts.maximum != 1) { cursor.action = DatasetModelAction::Merge; }
        cursor.parent += 1u64;
    } else if (cursor.need == DatasetWriteNeed::Publish || cursor.need == DatasetWriteNeed::Discard) {
        cursor.scope += 1u64;
        if (cursor.scope >= facts.scopes) { return next_dataset_write_resource(cursor, facts.resources); }
        cursor.need = DatasetWriteNeed::Scope;
        return cursor;
    }
    cursor.need = cursor.parent < facts.parents ? DatasetWriteNeed::Descend : DatasetWriteNeed::Publish;
    return cursor;
}

extern "C" Optional<NameBytes> dataset_write_index(SignatureNode expression,u32 dataset,NameBytes selected) on cpu {
    if (dataset!=0) {
        let index = effect_expression(expression);
        if (index.kind == EffectExprKind::Name) {
            let name = source_text(expression.storage,index.text);
            if (selected.bytes==address() || compare_name(name,selected)==0) {
                return Optional<NameBytes>(1,name);
            }
        }
    }
    return Optional<NameBytes>(0,NameBytes(address(),0u64));
}

extern "C" void route_move(inout EvaluatedCondition when,address next) on cpu {
    address pending = next;
    while (pending != address()) {
        let route = unsafe_position<WriteRoute>(pending);
        restrict_write_path(route.path,when,route.predicate);
        pending = route.parent;
    }
}

extern "C" RoutePosition route_position(inout address next,address condition,
    bootstrap.ownership_projection::Source source) on cpu {
    while (next != address()) {
        let current = next;
        let route = unsafe_position<WriteRoute>(current);
        next = route.parent;
        if ((route.path == WritePath::WhenTrue || route.path == WritePath::WhenFalse) && condition != address()) {
            restrict_write_path(route.path,unsafe_position<EvaluatedCondition>(condition),route.predicate);
        } else if (route.path == WritePath::Range && condition != address() && route.range != address()) {
            return RoutePosition(RouteAction::Range,current);
        } else if (route.path == WritePath::Elements) {
            let root = bootstrap.ownership_projection::place_root(source);
            if (root.kind == PlaceRootKind::Named &&
                compare_name(route.name,NameBytes(root.name.data,root.name.count)) == 0) {
                return RoutePosition(RouteAction::Element,current);
            }
        }
    }
    return RoutePosition(RouteAction::Done,address());
}
