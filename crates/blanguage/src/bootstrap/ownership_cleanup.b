module bootstrap.ownership_cleanup;
import blink.windows.native_rows;
import bootstrap.clause_storage;

enum WalkRole:u32 { Owner=0; Children=1; Data=2; Awaiting=3; FinishData=4; };
struct WalkFrame {
    address parent;
    address node;
    address output;
    address nested;
    usize index;
    usize count;
    WalkRole role;
    bool conditional;
};

u32 owner_tag(address node, PayloadOffsets offsets) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(node) + offsets.ownership));
}

address owner_type(address node, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(node) + offsets.value + offsets.value_ty);
}

u32 component_word_at(PackedValueLayout layout, usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(layout.fields) + index * layout.stride + layout.offset_offset));
}

struct CleanupTypeShape { bool leaf; bool variants; u32 alignment; };

CleanupTypeShape view_type_shape(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    TypeNode node = types.inspect(ty);
    return CleanupTypeShape(node.cleanup != 0 || node.task != 0, node.variants != 0u64, node.alignment);
}

PackedValueLayout view_root_components(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    return types.inspect(ty).components;
}

address push_frame(address parent,address node,address output,usize count,WalkRole role,bool conditional,
    CleanupHost host) on cpu requires nonzero(host.initialize) {
    bool owns_borrow = role != WalkRole::Children;
    usize bytes = size_of<WalkFrame>();
    if (owns_borrow) { bytes += host.borrow_size + host.borrow_align - 1u64; }
    address storage = alloc_bytes(bytes);
    address nested = address();
    if (owns_borrow) {
        usize mask = host.borrow_align - 1u64;
        nested = unsafe_address((address_bits(storage) + size_of<WalkFrame>() + mask) & ~mask);
        host.initialize(nested);
    }
    unsafe_position<WalkFrame>(storage) = WalkFrame(parent,node,output,nested,0u64,count,role,conditional);
    return storage;
}

address push_subject(address parent,Item subject,address output,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum)
    requires nonzero(host.owner_views) requires nonzero(host.initialize) {
    if (subject.kind == 4) {
        u32 tag = owner_tag(subject.node, host.offsets);
        if (tag != 1 && tag != 3) { return parent; }
        host.owner_views(subject.node, output);
        u64 count = host.count(subject.node);
        if (count == 0u64) { return parent; }
        return push_frame(parent,subject.node,output,count,WalkRole::Owner,tag == 3,host);
    }
    if (subject.kind == 3) {
        let data = unsafe_position<address>(subject.node);
        let tag = unsafe_position<u32>(unsafe_address(address_bits(data) + host.offsets.data_ownership));
        if ((tag == 1 || tag == 3) && host.data_maximum(subject.node) != 0) {
            return push_frame(parent,subject.node,output,0u64,WalkRole::Data,tag == 3,host);
        }
    }
    return parent;
}

address pop_frame(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow) {
    let frame = unsafe_position<WalkFrame>(current);
    if (frame.nested != address()) { host.drop_borrow(frame.nested); }
    free_bytes(current);
    return frame.parent;
}

extern "C" address cleanup_begin(Item subject,address output,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum)
    requires nonzero(host.owner_views) requires nonzero(host.initialize) {
    return push_subject(address(),subject,output,host);
}

address advance_owner_frame(address current,WalkFrame frame,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum) requires nonzero(host.owner_views)
    requires nonzero(host.child) requires nonzero(host.initialize) requires nonzero(host.drop_borrow)
    requires nonzero(host.restrict) requires nonzero(host.merge) {
    if (frame.index < frame.count) {
        let child = returned_item(host.child(frame.node,frame.index));
        unsafe_position<WalkFrame>(current).index = frame.index + 1u64;
        address output = frame.role == WalkRole::Owner ? frame.nested : frame.output;
        if (child.kind == 4) {
            u32 tag = owner_tag(child.node, host.offsets);
            if (tag == 1 || tag == 3) {
                u64 count = host.count(child.node);
                if (count != 0u64) {
                    return push_frame(current,child.node,output,count,WalkRole::Children,false,host);
                }
            }
        } else if (child.kind == 3) {
            return push_subject(current,child,output,host);
        }
        return current;
    }
    if (frame.role == WalkRole::Owner) {
        if (frame.conditional) {
            host.restrict(unsafe_address(address_bits(frame.node) + host.offsets.ownership),frame.nested);
        }
        host.merge(frame.output,frame.nested);
    }
    return pop_frame(current,host);
}

struct DataAdvanceStep { address next; address awaiting; };

struct ElementKnown { u32 tag; address payload; };

address data_known_element(address data, PayloadOffsets offsets) on cpu {
    let elem = unsafe_address(address_bits(unsafe_position<address>(data)) + offsets.data_elements);
    if (unsafe_position<u32>(elem) != 1) { return address(); }
    return unsafe_position<ElementKnown>(elem).payload;
}

DataAdvanceStep advance_data_frame(address current,WalkFrame frame,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum) requires nonzero(host.owner_views)
    requires nonzero(host.initialize) {
    let element = returned_item(data_known_element(frame.node, host.offsets));
    if (element.kind == 0) {
        unsafe_position<WalkFrame>(current).role = WalkRole::Awaiting;
        return DataAdvanceStep(current,frame.node);
    }
    unsafe_position<WalkFrame>(current).role = WalkRole::FinishData;
    return DataAdvanceStep(push_subject(current,element,frame.nested,host),address());
}

address finish_data_frame(address current,WalkFrame frame,bool stored,CleanupHost host) on cpu
    requires nonzero(host.drop_borrow) requires nonzero(host.restrict)
    requires nonzero(host.unresolved) requires nonzero(host.merge) {
    if (frame.role == WalkRole::Awaiting && stored) { host.unresolved(frame.nested); }
    if (frame.conditional) {
        let data = unsafe_position<address>(frame.node);
        host.restrict(unsafe_address(address_bits(data) + host.offsets.data_ownership),frame.nested);
    }
    host.merge(frame.output,frame.nested);
    return pop_frame(current,host);
}

extern "C" address cleanup_advance(address top,bool stored,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum) requires nonzero(host.owner_views)
    requires nonzero(host.child) requires nonzero(host.initialize)
    requires nonzero(host.drop_borrow) requires nonzero(host.restrict)
    requires nonzero(host.unresolved) requires nonzero(host.merge) {
    address current = unsafe_position<address>(top);
    while (current != address()) {
        let frame = unsafe_position<WalkFrame>(current);
        if (frame.role == WalkRole::Owner || frame.role == WalkRole::Children) {
            current = advance_owner_frame(current,frame,host);
        } else if (frame.role == WalkRole::Data) {
            let step = advance_data_frame(current,frame,host);
            if (step.awaiting != address()) {
                unsafe_position<address>(top) = step.next;
                return step.awaiting;
            }
            current = step.next;
        } else {
            current = finish_data_frame(current,frame,stored,host);
        }
    }
    unsafe_position<address>(top) = address();
    return address();
}

extern "C" void cleanup_cancel(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow) {
    address frame = current;
    while (frame != address()) { frame = pop_frame(frame,host); }
}

void emit_borrow_fields(address ty, u32 base, address path, PackedValueLayout root_components,
    address context, cfn<void,address,u64,address,address> emit, FieldHost fields) on cpu
    requires nonzero(emit) requires nonzero(fields.types.inspect)
    requires nonzero(fields.types.child) requires nonzero(fields.part) {
    TypeNode node = fields.types.inspect(ty);
    if (node.task != 0 || node.view != 0 || node.address != 0) {
        u64 component = 0u64;
        while (component_word_at(root_components, component) != base) { component += 1u64; }
        emit(context, component, ty, path);
        return;
    }
    if (node.variants != 0u64) {
        usize i = 0u64;
        while (i < node.variants) {
            emit_borrow_fields(fields.types.child(ty, Child::Variant, i), base + node.alignment,
                path, root_components, context, emit, fields);
            i += 1u64;
        }
        return;
    }
    usize count = node.fields;
    if (node.array != 0) {
        if (node.count == 0) { return; }
        if (contains(fields.types.child(ty, Child::Array, 0u64), Property::Borrows, fields.types) == 0) { return; }
        count = usize(node.count);
    }
    usize i = 0u64;
    while (i < count) {
        TypePart part = fields.part(ty, i);
        emit_borrow_fields(part.value, base + part.offset, path, root_components, context, emit, fields);
        i += 1u64;
    }
}

struct ViewFrame { address node; u32 offset; address clause; };
struct ViewStack { address data; u64 count; u64 capacity; };
struct ClausePool { address data; u64 count; u64 capacity; };
struct OwnerCondition { address no; address yes; };

void push_view_frame(inout ViewStack stack, ViewFrame frame) on cpu {
    if (stack.count >= stack.capacity) {
        u64 next = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = realloc_bytes(stack.data, next * size_of<ViewFrame>());
        stack.capacity = next;
    }
    unsafe_position<ViewFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<ViewFrame>())) = frame;
    stack.count += 1u64;
}

address assume_owner_clause(inout ClausePool pool, address node, PayloadOffsets offsets, address cur_clause,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset) {
    OwnershipNode own = read_ownership(unsafe_address(address_bits(node) + offsets.ownership), presence.layout);
    OwnerCondition cond = OwnerCondition(address(), address());
    condition(address_of(cond), own.presence, presence);
    address joined = combine_clause_both(cur_clause, cond.yes);
    clause_release(cond.no);
    clause_release(cond.yes);
    if (pool.count >= pool.capacity) {
        u64 next = pool.capacity == 0u64 ? 4u64 : pool.capacity * 2u64;
        pool.data = realloc_bytes(pool.data, next * size_of<address>());
        pool.capacity = next;
    }
    unsafe_position<address>(unsafe_address(address_bits(pool.data) + pool.count * size_of<address>())) = joined;
    pool.count += 1u64;
    return joined;
}

extern "C" void views(address node,u32 offset,address path,address root_ty,address context,
    u32 mode,PayloadOffsets offsets,cfn<u64,address> count,cfn<address,address,u64> child,
    cfn<void,address,u64,address,address> emit,FieldHost fields,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(count) requires nonzero(child) requires nonzero(emit)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child)
    requires nonzero(fields.part)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset) {
    ClausePool pool = ClausePool(address(), 0u64, 0u64);
    address root_clause = unsafe_position<address>(path);
    if (mode < 2) {
        u32 tag = owner_tag(node, offsets);
        if (mode == 0 && tag != 1 && tag != 3) { return; }
        if (tag == 3) { root_clause = assume_owner_clause(pool, node, offsets, root_clause, presence); }
    }
    PackedValueLayout root_components = view_root_components(root_ty, fields.types);
    ViewStack stack = ViewStack(address(), 0u64, 0u64);
    ViewFrame cur = ViewFrame(node, offset, root_clause);
    while (true) {
        address ty = owner_type(cur.node, offsets);
        CleanupTypeShape shape = view_type_shape(ty, fields.types);
        if (shape.leaf) {
            emit_borrow_fields(ty, cur.offset, address_of(cur.clause), root_components, context, emit, fields);
        } else {
            u64 rem = count(cur.node);
            while (rem > 0u64) {
                rem -= 1u64;
                let item = returned_item(child(cur.node, rem));
                if (item.kind == 4) {
                    u32 tag = owner_tag(item.node, offsets);
                    if (tag == 1 || tag == 3) {
                        u32 child_offset = shape.variants ? shape.alignment : fields.part(ty, rem).offset;
                        address child_clause = tag == 3
                            ? assume_owner_clause(pool, item.node, offsets, cur.clause, presence)
                            : cur.clause;
                        push_view_frame(stack, ViewFrame(item.node, cur.offset + child_offset, child_clause));
                    }
                }
            }
        }
        if (stack.count == 0u64) { break; }
        stack.count -= 1u64;
        cur = unsafe_position<ViewFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<ViewFrame>()));
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
    u64 pi = 0u64;
    while (pi < pool.count) {
        clause_release(unsafe_position<address>(unsafe_address(address_bits(pool.data) + pi * size_of<address>())));
        pi += 1u64;
    }
    if (address_bits(pool.data) != 0u64) { free_bytes(pool.data); }
}

extern "C" UserInput user_input(bool wrapping,u64 count,bool cpu_application) on cpu {
    if(count != (wrapping ? 2u64 : 1u64)){return UserInput::Arity;}
    if(wrapping && !cpu_application){return UserInput::Target;}
    return UserInput::Ready;
}
extern "C" UserPayload user_payload(bool wrapping,bool owner,bool wrapper,bool resource) on cpu {
    if(wrapping){return resource ? UserPayload::Resource : UserPayload::Scalar;}
    if(!owner){return UserPayload::NeedOwner;}
    return wrapper ? UserPayload::Extract : UserPayload::NeedWrapper;
}
