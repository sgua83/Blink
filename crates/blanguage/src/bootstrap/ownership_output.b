module bootstrap.ownership_output;
import blink.windows.native_rows;

struct OverlapHost {
    address context;
    PositionView positions;
    cfn<u32,address,address> equal;
    cfn<u32,address,PositionIndex,PositionIndex,address> compare;
    PresenceOps ops;
};

address alloc_presence_slot(address layout) on cpu {
    let width = unsafe_position<PresenceView>(layout).width;
    let slot = alloc_bytes(width);
    unsafe_position<PresenceTag>(slot) = PresenceTag::None;
    return slot;
}

void free_presence_slot(address slot, address layout, cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    write_truth(slot, 0, layout, drop_payload);
    free_bytes(slot);
}

address presence_truth(u32 value, bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(presence.drop_payload) {
    let slot = alloc_presence_slot(presence.layout);
    if (value != 0) { write_truth(slot, 1, presence.layout, presence.drop_payload); }
    return slot;
}

address presence_copy(address source, PresenceOps ops, bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(ops.clone_presence) {
    let slot = alloc_presence_slot(presence.layout);
    ops.clone_presence(slot, source, presence);
    return slot;
}

address presence_selection(PositionIndex index, u32 element, PresenceOps ops,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(ops.relation) {
    let slot = alloc_presence_slot(presence.layout);
    ops.relation(slot, Selection(0, index, PositionIndex(1, element, address(), 0u64)), presence);
    return slot;
}

address presence_combine(address left, address right, u32 any, PresenceOps ops,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(ops.combine) requires nonzero(presence.drop_payload) {
    ops.combine(left, right, any, presence);
    free_presence_slot(right, presence.layout, presence.drop_payload);
    return left;
}

bool same_indexed_positions(address left, address right, u64 count, OverlapHost host) on cpu
    requires nonzero(host.equal) {
    u64 index = 0u64;
    while (index < count) {
        if (host.equal(position_child(left,index,host.positions),position_child(right,index,host.positions)) == 0) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

address output_position_overlap(address left, address right, OverlapHost host,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.equal) requires nonzero(host.compare)
    requires nonzero(host.ops.clone_presence) requires nonzero(host.ops.relation)
    requires nonzero(host.ops.combine) requires nonzero(host.ops.negate)
    requires nonzero(presence.drop_payload) {
    if (host.equal(left,right) != 0) { return presence_truth(1, presence); }

    let a = inspect_position(left,host.positions);
    let b = inspect_position(right,host.positions);
    if (a.kind == 7 && b.kind == 8 && a.owner == b.owner && a.word == b.word) {
        return presence_truth(1, presence);
    }
    if (a.kind == 10 && b.kind == 10 && a.count == b.count && same_indexed_positions(left,right,a.count,host)) {
        let slot = alloc_presence_slot(presence.layout);
        if (host.compare(host.context, a.index, b.index, slot) == 0) {
            free_presence_slot(slot, presence.layout, presence.drop_payload);
            return address();
        }
        return slot;
    }

    if (a.kind == 10 || b.kind == 10) {
        let indexed = a.kind == 10 ? left : right;
        let other = a.kind == 10 ? right : left;
        let shape = a.kind == 10 ? a : b;
        address result = presence_truth(0, presence);
        u64 index = 0u64;
        while (index < shape.count) {
            let covered = output_position_overlap(position_child(indexed,index,host.positions),other,host,presence);
            if (covered == address()) {
                free_presence_slot(result, presence.layout, presence.drop_payload);
                return address();
            }
            let selected = presence_selection(shape.index, u32(index), host.ops, presence);
            let branch_cov = presence_combine(selected, covered, 0, host.ops, presence);
            result = presence_combine(result, branch_cov, 1, host.ops, presence);
            index += 1u64;
        }
        return result;
    }

    if (a.kind == 11 || b.kind == 11 || a.kind == 12 || b.kind == 12) {
        let from_left = a.kind == 11 || (b.kind != 11 && a.kind == 12);
        let branch = from_left ? left : right;
        let other = from_left ? right : left;
        let shape = from_left ? a : b;
        let yes = output_position_overlap(position_child(branch,0u64,host.positions),other,host,presence);
        if (yes == address()) { return address(); }
        let no = output_position_overlap(position_child(branch,1u64,host.positions),other,host,presence);
        if (no == address()) {
            free_presence_slot(yes, presence.layout, presence.drop_payload);
            return address();
        }
        if (shape.kind == 12) { return presence_combine(yes, no, 1, host.ops, presence); }
        let when = presence_copy(shape.condition, host.ops, presence);
        let otherwise = presence_copy(shape.condition, host.ops, presence);
        host.ops.negate(otherwise, presence);
        let yes_part = presence_combine(when, yes, 0, host.ops, presence);
        let no_part = presence_combine(otherwise, no, 0, host.ops, presence);
        return presence_combine(yes_part, no_part, 1, host.ops, presence);
    }
    return presence_truth(0, presence);
}

address output_position_writes(address value, SharedPositionSpan writes, OverlapHost host,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.equal) requires nonzero(host.compare)
    requires nonzero(host.ops.clone_presence) requires nonzero(host.ops.relation)
    requires nonzero(host.ops.combine) requires nonzero(host.ops.negate)
    requires nonzero(presence.drop_payload) {
    address covered = presence_truth(0, presence);
    usize index = 0u64;
    while (index < writes.count) {
        let write = position_frame(writes.positions,index,host.positions.stride);
        let overlap = output_position_overlap(write,value,host,presence);
        if (overlap == address()) {
            free_presence_slot(covered, presence.layout, presence.drop_payload);
            return address();
        }
        covered = presence_combine(covered, overlap, 1, host.ops, presence);
        index += 1u64;
    }
    return covered;
}

address initialized_output(bootstrap.ownership_position::Host host) on cpu requires nonzero(host.transfer) {
    let shape = PositionNode(0,0u64,0u64,0u64,absent_index(),address(),0u64);
    return make_position(shape,address(),address(),address(),host);
}

address select_output_position(address when, address a, address b, OutputInitializationHost host) on cpu
    requires nonzero(host.positions.equal) requires nonzero(host.positions.transfer)
    requires nonzero(host.release_position) {
    let choice = select(when, a, b, host.positions.equal);
    if (choice == 0) { host.release_position(b); return a; }
    if (choice == 1) { host.release_position(a); return b; }
    let shape = PositionNode(11, 0u64, 0u64, 0u64, absent_index(), when, 2u64);
    return make_position(shape, a, b, address(), host.positions);
}

address join_output_positions(address a, address b, OutputInitializationHost host) on cpu
    requires nonzero(host.positions.equal) requires nonzero(host.positions.transfer)
    requires nonzero(host.release_position) {
    let choice = both(a, b, host.positions.equal);
    if (choice == 0) { host.release_position(b); return a; }
    if (choice == 1) { host.release_position(a); return b; }
    let shape = PositionNode(12, 0u64, 0u64, 0u64, absent_index(), address(), 2u64);
    return make_position(shape, a, b, address(), host.positions);
}

address revoke_output_position(address value, SharedPositionSpan writes, OutputInitializationHost host,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.positions.equal)
    requires nonzero(host.positions.transfer) requires nonzero(host.positions.clone_position)
    requires nonzero(host.presence_ops.clone_presence) requires nonzero(host.presence_ops.relation)
    requires nonzero(host.presence_ops.combine) requires nonzero(host.presence_ops.negate)
    requires nonzero(host.compare) requires nonzero(host.release_position)
    requires nonzero(host.parts) requires nonzero(host.part) requires nonzero(host.publish_part)
    requires nonzero(host.release_part)
    requires nonzero(presence.drop_payload) {
    let shape = inspect_position(value,host.positions.positions);
    if (shape.kind == 11 || shape.kind == 12) {
        let first = revoke_output_position(position_child(value,0u64,host.positions.positions),writes,host,presence);
        if (first == address()) { return address(); }
        let second = revoke_output_position(position_child(value,1u64,host.positions.positions),writes,host,presence);
        if (second == address()) {
            host.release_position(first);
            return address();
        }
        if (shape.kind == 11) { return select_output_position(shape.condition,first,second,host); }
        return join_output_positions(first,second,host);
    }

    let overlap = OverlapHost(host.context, host.positions.positions, host.positions.equal, host.compare, host.presence_ops);
    if (shape.kind == 3) {
        let parts = host.parts(position_payload(value,host.positions.positions));
        if (parts.fact != address()) {
            address surviving = initialized_output(host.positions);
            usize index = 0u64;
            while (index < parts.count) {
                let part = host.part(host.context,parts.fact,parts.origin,index);
                address retained = address();
                if (part.position != address()) {
                    let covered = output_position_writes(part.position,writes,overlap,presence);
                    if (covered == address()) {
                        host.release_part(part.owner);
                        host.release_position(surviving);
                        return address();
                    }
                    host.presence_ops.negate(covered, presence);
                    retained = covered;
                }
                let published = host.publish_part(part.owner,retained);
                if (retained != address()) { free_presence_slot(retained, presence.layout, presence.drop_payload); }
                if (published != address()) { surviving = join_output_positions(surviving,published,host); }
                index += 1u64;
            }
            return surviving;
        }
    }

    let covered = output_position_writes(value,writes,overlap,presence);
    if (covered == address()) { return address(); }
    let remaining = select_output_position(covered,initialized_output(host.positions),host.positions.clone_position(value),host);
    free_presence_slot(covered, presence.layout, presence.drop_payload);
    return remaining;
}

extern "C" void forget_output_initialization(address previous, SharedPositionSpan writes,
    OutputInitializationHost host, bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.positions.equal) requires nonzero(host.positions.iterate)
    requires nonzero(host.positions.next) requires nonzero(host.positions.drop_iterator)
    requires nonzero(host.positions.transfer) requires nonzero(host.positions.clone_position)
    requires nonzero(host.presence_ops.clone_presence) requires nonzero(host.presence_ops.relation)
    requires nonzero(host.presence_ops.combine) requires nonzero(host.presence_ops.negate)
    requires nonzero(host.compare) requires nonzero(host.release_position)
    requires nonzero(host.parts) requires nonzero(host.part) requires nonzero(host.publish_part)
    requires nonzero(host.release_part) requires nonzero(host.publish_position)
    requires nonzero(presence.drop_payload) requires nonzero(presence.clone_input) {
    let iterator = host.positions.iterate(previous,address());
    while (true) {
        let item = host.positions.next(iterator);
        if (item.present == 0) { break; }
        let position = revoke_output_position(item.node,writes,host,presence);
        if (position == address()) { break; }
        host.publish_position(host.context,position);
    }
    host.positions.drop_iterator(iterator);
}

address slot_ptr(address array, u64 index) on cpu {
    return unsafe_address(address_bits(array) + index * size_of<address>());
}

extern "C" address resolve_position(address value, address context, ResolutionHost resolver,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(resolver.positions.equal)
    requires nonzero(resolver.positions.fresh_vector)
    requires nonzero(resolver.positions.push_vector)
    requires nonzero(resolver.positions.transfer)
    requires nonzero(resolver.positions.clone_position)
    requires nonzero(resolver.release_position)
    requires nonzero(resolver.relation)
    requires nonzero(resolver.truth)
    requires nonzero(resolver.assume)
    requires nonzero(resolver.leave)
    requires nonzero(presence.drop_payload) {
    let view = resolver.positions.positions;
    let shape = inspect_position(value, view);
    if (shape.kind == 11) {
        let truth = resolver.truth(context, shape.condition);
        if (truth != 2) {
            return resolve_position(position_child(value, truth == 1 ? 0u64 : 1u64, view), context, resolver, presence);
        }
        resolver.assume(context, shape.condition, 0);
        let left = resolve_position(position_child(value, 0u64, view), context, resolver, presence);
        resolver.leave(context);
        resolver.assume(context, shape.condition, 1);
        let right = resolve_position(position_child(value, 1u64, view), context, resolver, presence);
        resolver.leave(context);
        let choice = select(shape.condition, left, right, resolver.positions.equal);
        if (choice == 0) { resolver.release_position(right); return left; }
        if (choice == 1) { resolver.release_position(left); return right; }
        return make_position(PositionNode(11, 0u64, 0u64, 0u64, absent_index(), shape.condition, 2u64),
            left, right, address(), resolver.positions);
    }
    if (shape.kind == 12) {
        let left = resolve_position(position_child(value, 0u64, view), context, resolver, presence);
        let right = resolve_position(position_child(value, 1u64, view), context, resolver, presence);
        let choice = both(left, right, resolver.positions.equal);
        if (choice == 0) { resolver.release_position(right); return left; }
        if (choice == 1) { resolver.release_position(left); return right; }
        return make_position(PositionNode(12, 0u64, 0u64, 0u64, absent_index(), address(), 2u64),
            left, right, address(), resolver.positions);
    }
    if (shape.kind != 10) {
        return resolver.positions.clone_position(value);
    }

    // A proven index supersedes every unresolved candidate in this same selection.
    let choices = alloc_bytes(shape.count * size_of<address>());
    u64 at = 0u64;
    while (at < shape.count) {
        let slot = alloc_presence_slot(presence.layout);
        resolver.relation(slot, Selection(0, shape.index, PositionIndex(1, u32(at), address(), 0u64)), presence);
        let truth = resolver.truth(context, slot);
        if (truth == 1) {
            free_presence_slot(slot, presence.layout, presence.drop_payload);
            u64 j = 0u64;
            while (j < at) {
                let prev = unsafe_position<address>(slot_ptr(choices, j));
                if (prev != address()) { free_presence_slot(prev, presence.layout, presence.drop_payload); }
                j += 1u64;
            }
            free_bytes(choices);
            return resolve_position(position_child(value, at, view), context, resolver, presence);
        }
        if (truth == 2) {
            unsafe_position<address>(slot_ptr(choices, at)) = slot;
        } else {
            free_presence_slot(slot, presence.layout, presence.drop_payload);
            unsafe_position<address>(slot_ptr(choices, at)) = address();
        }
        at += 1u64;
    }

    let items = alloc_bytes(shape.count * size_of<address>());
    at = 0u64;
    while (at < shape.count) {
        let when = unsafe_position<address>(slot_ptr(choices, at));
        if (when != address()) {
            resolver.assume(context, when, 0);
            let resolved = resolve_position(position_child(value, at, view), context, resolver, presence);
            resolver.leave(context);
            free_presence_slot(when, presence.layout, presence.drop_payload);
            unsafe_position<address>(slot_ptr(items, at)) = resolved;
        } else {
            unsafe_position<address>(slot_ptr(items, at)) = initialized_output(resolver.positions);
        }
        at += 1u64;
    }
    free_bytes(choices);

    let first = unsafe_position<address>(slot_ptr(items, 0u64));
    bool uniform = true;
    at = 1u64;
    while (at < shape.count) {
        if (resolver.positions.equal(first, unsafe_position<address>(slot_ptr(items, at))) == 0) {
            uniform = false;
            break;
        }
        at += 1u64;
    }
    if (uniform) {
        at = 1u64;
        while (at < shape.count) {
            resolver.release_position(unsafe_position<address>(slot_ptr(items, at)));
            at += 1u64;
        }
        free_bytes(items);
        return first;
    }
    let vec = resolver.positions.fresh_vector();
    at = 0u64;
    while (at < shape.count) {
        resolver.positions.push_vector(vec, unsafe_position<address>(slot_ptr(items, at)));
        at += 1u64;
    }
    free_bytes(items);
    return make_position(PositionNode(10, 0u64, 0u64, 0u64, shape.index, address(), shape.count),
        address(), address(), vec, resolver.positions);
}
