module codec.condition_tree;
import blink.windows.native_rows;

struct CloneItem {
    address source;
    address parent;
    u32 slot;
};

struct CompareItem {
    address left;
    address right;
    u32 text_only;
};

address nil_addr() on cpu { return unsafe_address(0u64); }
Bytes empty_text() on cpu { return Bytes(unsafe_address(1u64), 0u64); }

Bytes copy_text_bytes(Bytes text) on cpu {
    if (text.count == 0u64) { return empty_text(); }
    address out = alloc_bytes(text.count);
    u64 i = 0u64;
    while (i < text.count) {
        unsafe_position<u8>(unsafe_address(address_bits(out) + i)) =
            unsafe_position<u8>(unsafe_address(address_bits(text.data) + i));
        i += 1u64;
    }
    return Bytes(out, text.count);
}

void free_text_bytes(Bytes text) on cpu {
    if (text.count != 0u64) { free_bytes(text.data); }
}

address alloc_node(Condition init) on cpu {
    address ptr = alloc_bytes(size_of<Condition>());
    unsafe_position<Condition>(ptr) = init;
    return ptr;
}

void push_node_addr(inout Rows stack, address value) on cpu {
    if (!reserve_one(stack, size_of<address>())) { abort_memory(); }
    unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>())) = value;
    stack.count += 1u64;
}

void push_clone_item(inout Rows stack, address source, address parent, u32 slot) on cpu {
    if (!reserve_one(stack, size_of<CloneItem>())) { abort_memory(); }
    let pos = unsafe_address(address_bits(stack.data) + stack.count * size_of<CloneItem>());
    unsafe_position<CloneItem>(pos) = CloneItem(source, parent, slot);
    stack.count += 1u64;
}

void push_compare_item(inout Rows stack, address left, address right, u32 text_only) on cpu {
    if (!reserve_one(stack, size_of<CompareItem>())) { abort_memory(); }
    let pos = unsafe_address(address_bits(stack.data) + stack.count * size_of<CompareItem>());
    unsafe_position<CompareItem>(pos) = CompareItem(left, right, text_only);
    stack.count += 1u64;
}

extern "C" address make_bool_condition(u32 value) on cpu {
    return alloc_node(Condition(2, value != 0 ? 1 : 0, empty_text(), nil_addr(), nil_addr(), nil_addr()));
}

extern "C" address make_static_u32_condition(u32 value) on cpu {
    return alloc_node(Condition(6, value, empty_text(), nil_addr(), nil_addr(), nil_addr()));
}

extern "C" address make_text_condition(u32 kind, Bytes text) on cpu {
    return alloc_node(Condition(kind, 0, copy_text_bytes(text), nil_addr(), nil_addr(), nil_addr()));
}

extern "C" address make_member_condition(address base, Bytes field) on cpu {
    return alloc_node(Condition(3, 0, copy_text_bytes(field), base, nil_addr(), nil_addr()));
}

extern "C" address make_unary_condition(Bytes op, address child) on cpu {
    return alloc_node(Condition(4, 0, copy_text_bytes(op), child, nil_addr(), nil_addr()));
}

extern "C" address make_binary_condition(Bytes op, address left, address right) on cpu {
    return alloc_node(Condition(5, 0, copy_text_bytes(op), left, right, nil_addr()));
}

extern "C" address make_constant_condition(address constant) on cpu {
    return alloc_node(Condition(7, 0, empty_text(), nil_addr(), nil_addr(), constant));
}

extern "C" Condition inspect_condition(address node) on cpu {
    return unsafe_position<Condition>(node);
}

extern "C" void set_condition_child(address parent, u32 slot, address child) on cpu {
    Condition n = unsafe_position<Condition>(parent);
    if (slot == 1) { n.a = child; }
    else { n.b = child; }
    unsafe_position<Condition>(parent) = n;
}

extern "C" void set_condition_text(address node, Bytes text) on cpu {
    Condition n = unsafe_position<Condition>(node);
    free_text_bytes(n.name);
    n.name = copy_text_bytes(text);
    unsafe_position<Condition>(node) = n;
}

extern "C" void rename_condition_prefix(address node, Bytes prefix, u64 end) on cpu {
    Condition n = unsafe_position<Condition>(node);
    u64 cut = end <= n.name.count ? end : n.name.count;
    u64 tail_len = n.name.count - cut;
    u64 total = prefix.count + tail_len;
    Bytes next = empty_text();
    if (total != 0u64) {
        address buf = alloc_bytes(total);
        u64 i = 0u64;
        while (i < prefix.count) {
            unsafe_position<u8>(unsafe_address(address_bits(buf) + i)) =
                unsafe_position<u8>(unsafe_address(address_bits(prefix.data) + i));
            i += 1u64;
        }
        u64 j = 0u64;
        while (j < tail_len) {
            unsafe_position<u8>(unsafe_address(address_bits(buf) + prefix.count + j)) =
                unsafe_position<u8>(unsafe_address(address_bits(n.name.data) + cut + j));
            j += 1u64;
        }
        next = Bytes(buf, total);
    }
    free_text_bytes(n.name);
    n.name = next;
    unsafe_position<Condition>(node) = n;
}

extern "C" void drop_plain_condition_tree(address root) on cpu {
    if (address_bits(root) == 0u64) { return; }
    Rows stack = empty_rows();
    push_node_addr(stack, root);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        Condition n = unsafe_position<Condition>(cur);
        if (n.kind != 7) {
            if (address_bits(n.b) != 0u64) { push_node_addr(stack, n.b); }
            if (address_bits(n.a) != 0u64) { push_node_addr(stack, n.a); }
            free_text_bytes(n.name);
        }
        free_bytes(cur);
    }
    free_bytes(stack.data);
}

extern "C" void replace_plain_condition_slot(address slot, address next) on cpu {
    drop_plain_condition_tree(unsafe_position<address>(slot));
    unsafe_position<address>(slot) = next;
}

extern "C" void drop_condition_tree(address root, cfn<void,address> drop_constant) on cpu
    requires nonzero(drop_constant)
{
    if (address_bits(root) == 0u64) { return; }
    Rows stack = empty_rows();
    push_node_addr(stack, root);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        Condition n = unsafe_position<Condition>(cur);
        if (n.kind == 7) {
            if (address_bits(n.constant) != 0u64) { drop_constant(n.constant); }
        } else {
            if (address_bits(n.b) != 0u64) { push_node_addr(stack, n.b); }
            if (address_bits(n.a) != 0u64) { push_node_addr(stack, n.a); }
            free_text_bytes(n.name);
        }
        free_bytes(cur);
    }
    free_bytes(stack.data);
}

extern "C" address clone_condition_tree(address root, cfn<address,address> clone_constant) on cpu
    requires nonzero(clone_constant)
{
    address out_root = nil_addr();
    Rows stack = empty_rows();
    push_clone_item(stack, root, nil_addr(), 0);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        CloneItem item = unsafe_position<CloneItem>(unsafe_address(address_bits(stack.data) + stack.count * size_of<CloneItem>()));
        Condition src = unsafe_position<Condition>(item.source);
        address dst = nil_addr();
        if (src.kind == 7) {
            dst = alloc_node(Condition(7, 0, empty_text(), nil_addr(), nil_addr(), clone_constant(src.constant)));
        } else {
            dst = alloc_node(Condition(src.kind, src.literal, copy_text_bytes(src.name), nil_addr(), nil_addr(), nil_addr()));
            if (src.kind == 5) {
                push_clone_item(stack, src.b, dst, 2);
                push_clone_item(stack, src.a, dst, 1);
            } else if (src.kind == 3 || src.kind == 4) {
                push_clone_item(stack, src.a, dst, 1);
            }
        }
        if (item.slot == 0) { out_root = dst; }
        else { set_condition_child(item.parent, item.slot, dst); }
    }
    free_bytes(stack.data);
    return out_root;
}

i32 compare_condition_text(Bytes left, Bytes right) on cpu {
    u64 length = min(left.count, right.count);
    u64 i = 0u64;
    while (i < length) {
        u8 a = unsafe_position<u8>(unsafe_address(address_bits(left.data) + i));
        u8 b = unsafe_position<u8>(unsafe_address(address_bits(right.data) + i));
        if (a != b) { return a < b ? i32(-1) : i32(1); }
        i += 1u64;
    }
    if (left.count == right.count) { return i32(0); }
    return left.count < right.count ? i32(-1) : i32(1);
}

extern "C" i32 compare_condition_trees(address left, address right,
    cfn<i32,address,address> compare_constant) on cpu requires nonzero(compare_constant)
{
    Rows stack = empty_rows();
    push_compare_item(stack, left, right, 0);
    i32 result = i32(0);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        CompareItem item = unsafe_position<CompareItem>(unsafe_address(address_bits(stack.data) + stack.count * size_of<CompareItem>()));
        Condition a = unsafe_position<Condition>(item.left);
        Condition b = unsafe_position<Condition>(item.right);
        if (item.text_only != 0) {
            result = compare_condition_text(a.name, b.name);
            if (result != i32(0)) { break; }
            continue;
        }
        if (a.kind != b.kind) {
            result = a.kind < b.kind ? i32(-1) : i32(1);
            break;
        }
        if (a.kind == 7) {
            result = compare_constant(a.constant, b.constant);
            if (result != i32(0)) { break; }
            continue;
        }
        if (a.kind == 2 || a.kind == 6) {
            if (a.literal != b.literal) {
                result = a.literal < b.literal ? i32(-1) : i32(1);
                break;
            }
            continue;
        }
        if (a.kind == 3) {
            push_compare_item(stack, item.left, item.right, 1);
            push_compare_item(stack, a.a, b.a, 0);
            continue;
        }
        result = compare_condition_text(a.name, b.name);
        if (result != i32(0)) { break; }
        if (a.kind == 4) {
            push_compare_item(stack, a.a, b.a, 0);
        } else if (a.kind == 5) {
            push_compare_item(stack, a.b, b.b, 0);
            push_compare_item(stack, a.a, b.a, 0);
        }
    }
    free_bytes(stack.data);
    return result;
}

extern "C" bool valid_utf8(Bytes text) on cpu {
    u64 i = 0u64;
    while (i < text.count) {
        u32 b0 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i)));
        if (b0 < 128) {
            i += 1u64;
            continue;
        }
        if (b0 >= 194 && b0 <= 223) {
            if (i + 1u64 >= text.count) { return false; }
            u32 b1 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i + 1u64)));
            if ((b1 & 192) != 128) { return false; }
            i += 2u64;
            continue;
        }
        if (b0 >= 224 && b0 <= 239) {
            if (i + 2u64 >= text.count) { return false; }
            u32 b1 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i + 1u64)));
            u32 b2 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i + 2u64)));
            if ((b2 & 192) != 128) { return false; }
            if (b0 == 224 && (b1 < 160 || b1 > 191)) { return false; }
            if (b0 == 237 && (b1 < 128 || b1 > 159)) { return false; }
            if (b0 != 224 && b0 != 237 && (b1 & 192) != 128) { return false; }
            i += 3u64;
            continue;
        }
        if (b0 >= 240 && b0 <= 244) {
            if (i + 3u64 >= text.count) { return false; }
            u32 b1 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i + 1u64)));
            u32 b2 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i + 2u64)));
            u32 b3 = u32(unsafe_position<u8>(unsafe_address(address_bits(text.data) + i + 3u64)));
            if ((b2 & 192) != 128 || (b3 & 192) != 128) { return false; }
            if (b0 == 240 && (b1 < 144 || b1 > 191)) { return false; }
            if (b0 == 244 && (b1 < 128 || b1 > 143)) { return false; }
            if (b0 != 240 && b0 != 244 && (b1 & 192) != 128) { return false; }
            i += 4u64;
            continue;
        }
        return false;
    }
    return true;
}
