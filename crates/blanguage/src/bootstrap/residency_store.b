module bootstrap.residency_store;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_order;
import bootstrap.condition_evaluation;
import bootstrap.condition_codec;
import bootstrap.condition_contract;
import bootstrap.residency_input_store;
import codec.value_wire;

u64 origin_row_stride() on cpu {
    return size_of<OrderedNode>() + size_of<ResidencyOriginPayload>();
}

u64 argument_row_stride() on cpu {
    return size_of<OrderedNode>() + size_of<ResidencyArgumentPayload>();
}

i32 cmp_u32(u32 a, u32 b) on cpu {
    if (a < b) { return i32(-1); }
    if (a > b) { return i32(1); }
    return i32(0);
}

OrderedTree empty_tree() on cpu {
    return OrderedTree(address(), 0u64, 0u64, 0u64);
}

EvaluatedCondition retain_condition(EvaluatedCondition cond) on cpu {
    clause_retain(cond.no);
    clause_retain(cond.yes);
    return cond;
}

void release_condition(EvaluatedCondition cond) on cpu {
    clause_release(cond.no);
    clause_release(cond.yes);
}

i32 compare_origin_payload(address left, address right, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(cmp_output) {
    let a = unsafe_position<ResidencyOriginPayload>(left);
    let b = unsafe_position<ResidencyOriginPayload>(right);
    if (a.tag != b.tag) { return cmp_u32(a.tag, b.tag); }
    if (a.tag == 2) {
        ResidencyInput ai = a.input;
        ResidencyInput bi = b.input;
        return residency_input_compare(address_of(ai), address_of(bi));
    }
    if (a.tag == 3) {
        return cmp_output(a.output, b.output);
    }
    return i32(0);
}

OrderedPlace seek_origin_tree(address tree_ptr, address key_payload, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(cmp_output) {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = origin_row_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        u64 cell = base + (current - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = compare_origin_payload(key_payload, entry, cmp_output);
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = current;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        current = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

void drop_origin_payload(address entry, cfn<void,address> drop_output) on cpu
    requires nonzero(drop_output) {
    let payload = unsafe_position<ResidencyOriginPayload>(entry);
    if (payload.tag == 2) {
        ResidencyInput inp = payload.input;
        residency_input_drop(address_of(inp));
    } else if (payload.tag == 3 && payload.output != address()) {
        drop_output(payload.output);
        free_bytes(payload.output);
    }
}

void insert_origin_owned(address tree_ptr, ResidencyOriginPayload owned, cfn<void,address> drop_output,
    cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(drop_output) requires nonzero(cmp_output) {
    OrderedPlace place = seek_origin_tree(tree_ptr, address_of(owned), cmp_output);
    if (place.entry != address()) {
        drop_origin_payload(address_of(owned), drop_output);
        return;
    }
    address slot = ordered_tree_insert_slot(tree_ptr, origin_row_stride(), place.parent, place.order);
    unsafe_position<ResidencyOriginPayload>(slot) = owned;
}

void insert_origin_cloned(address tree_ptr, address src_entry, u64 out_size,
    cfn<void,address,address> clone_output, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(clone_output) requires nonzero(cmp_output) {
    let src = unsafe_position<ResidencyOriginPayload>(src_entry);
    OrderedPlace place = seek_origin_tree(tree_ptr, src_entry, cmp_output);
    if (place.entry != address()) { return; }
    ResidencyOriginPayload copy = ResidencyOriginPayload(src.tag, 0, ResidencyInput(0u64, empty_rows()), address());
    if (src.tag == 2) {
        ResidencyInput src_inp = src.input;
        ResidencyInput dst_inp = ResidencyInput(0u64, empty_rows());
        residency_input_clone(address_of(src_inp), address_of(dst_inp));
        copy.input = dst_inp;
    } else if (src.tag == 3) {
        copy.output = alloc_bytes(out_size);
        clone_output(src.output, copy.output);
    }
    address slot = ordered_tree_insert_slot(tree_ptr, origin_row_stride(), place.parent, place.order);
    unsafe_position<ResidencyOriginPayload>(slot) = copy;
}

address alloc_origins_node() on cpu {
    address node = alloc_bytes(size_of<ResidencyOriginsNode>());
    unsafe_position<ResidencyOriginsNode>(node) = ResidencyOriginsNode(1, 0, empty_tree());
    return node;
}

extern "C" address residency_unknown() on cpu {
    return alloc_origins_node();
}

extern "C" address residency_concrete(ResidencyOriginTag tag) on cpu {
    address node = alloc_origins_node();
    address tree = unsafe_address(address_bits(node) + 8u64);
    address slot = ordered_tree_insert_slot(tree, origin_row_stride(), 0u64, i32(0));
    unsafe_position<ResidencyOriginPayload>(slot) = ResidencyOriginPayload(u32(tag), 0, ResidencyInput(0u64, empty_rows()), address());
    return node;
}

extern "C" address residency_from_input(address input) on cpu {
    address node = alloc_origins_node();
    address tree = unsafe_address(address_bits(node) + 8u64);
    ResidencyInput cloned = ResidencyInput(0u64, empty_rows());
    residency_input_clone(input, address_of(cloned));
    address slot = ordered_tree_insert_slot(tree, origin_row_stride(), 0u64, i32(0));
    unsafe_position<ResidencyOriginPayload>(slot) = ResidencyOriginPayload(2, 0, cloned, address());
    return node;
}

extern "C" address residency_from_output(address output_src, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.clone) {
    address node = alloc_origins_node();
    address tree = unsafe_address(address_bits(node) + 8u64);
    address out_buf = alloc_bytes(ops.size);
    ops.clone(output_src, out_buf);
    address slot = ordered_tree_insert_slot(tree, origin_row_stride(), 0u64, i32(0));
    unsafe_position<ResidencyOriginPayload>(slot) = ResidencyOriginPayload(3, 0, ResidencyInput(0u64, empty_rows()), out_buf);
    return node;
}

extern "C" address residency_make_selected(address when_cond, address yes, address no) on cpu {
    address node = alloc_bytes(size_of<ResidencySelectedNode>());
    let when = retain_condition(unsafe_position<EvaluatedCondition>(when_cond));
    unsafe_position<ResidencySelectedNode>(node) = ResidencySelectedNode(2, 0, when, yes, no);
    return node;
}

extern "C" void residency_insert_concrete_origin(address origins_tree, ResidencyOriginTag tag, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) {
    let owned = ResidencyOriginPayload(u32(tag), 0, ResidencyInput(0u64, empty_rows()), address());
    insert_origin_owned(origins_tree, owned, ops.drop, ops.compare);
}

extern "C" void residency_insert_input_origin(address origins_tree, address input, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) {
    ResidencyInput cloned = ResidencyInput(0u64, empty_rows());
    residency_input_clone(input, address_of(cloned));
    let owned = ResidencyOriginPayload(2, 0, cloned, address());
    insert_origin_owned(origins_tree, owned, ops.drop, ops.compare);
}

extern "C" void residency_extend_origins(address dst_node, address src_node, u64 out_size,
    cfn<void,address,address> clone_output, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(clone_output) requires nonzero(cmp_output) {
    if (dst_node == address() || src_node == address()) { return; }
    address dst_tree = unsafe_address(address_bits(dst_node) + 8u64);
    address src_tree = unsafe_address(address_bits(src_node) + 8u64);
    u64 stride = origin_row_stride();
    FactCursor cursor = ordered_tree_cursor(src_tree, stride);
    while (true) {
        address entry = ordered_tree_step(src_tree, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        insert_origin_cloned(dst_tree, entry, out_size, clone_output, cmp_output);
    }
}

struct AddrPair { address a; address b; };

void push_addr(inout Rows stack, address item) on cpu {
    if (stack.count + 1u64 > stack.capacity) {
        u64 cap = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = stack.capacity == 0u64 ? alloc_bytes(cap * size_of<address>()) : realloc_bytes(stack.data, cap * size_of<address>());
        stack.capacity = cap;
    }
    unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>())) = item;
    stack.count += 1u64;
}

void push_pair(inout Rows stack, address a, address b) on cpu {
    if (stack.count + 1u64 > stack.capacity) {
        u64 cap = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = stack.capacity == 0u64 ? alloc_bytes(cap * size_of<AddrPair>()) : realloc_bytes(stack.data, cap * size_of<AddrPair>());
        stack.capacity = cap;
    }
    unsafe_position<AddrPair>(unsafe_address(address_bits(stack.data) + stack.count * size_of<AddrPair>())) = AddrPair(a, b);
    stack.count += 1u64;
}

extern "C" void residency_drop(address root, cfn<void,address> drop_output) on cpu
    requires nonzero(drop_output) {
    if (root == address()) { return; }
    Rows stack = empty_rows();
    push_addr(stack, root);
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (cur == address()) { continue; }
        u32 tag = unsafe_position<u32>(cur);
        if (tag == 1) {
            address tree = unsafe_address(address_bits(cur) + 8u64);
            FactCursor cursor = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
                if (entry == address()) { break; }
                drop_origin_payload(entry, drop_output);
            }
            fact_tree_clear(tree);
            free_bytes(cur);
        } else {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            release_condition(sel.when);
            if (sel.no != address()) { push_addr(stack, sel.no); }
            if (sel.yes != address()) { push_addr(stack, sel.yes); }
            free_bytes(cur);
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

extern "C" address residency_clone(address root, u64 out_size, cfn<void,address,address> clone_output,
    cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(clone_output) requires nonzero(cmp_output) {
    if (root == address()) { return address(); }
    u32 root_tag = unsafe_position<u32>(root);
    if (root_tag == 1) {
        address node = alloc_origins_node();
        residency_extend_origins(node, root, out_size, clone_output, cmp_output);
        return node;
    }
    let root_sel = unsafe_position<ResidencySelectedNode>(root);
    address result = alloc_bytes(size_of<ResidencySelectedNode>());
    unsafe_position<ResidencySelectedNode>(result) = ResidencySelectedNode(2, 0, retain_condition(root_sel.when), address(), address());
    Rows stack = empty_rows();
    push_pair(stack, root_sel.no, unsafe_address(address_bits(result) + 32u64));
    push_pair(stack, root_sel.yes, unsafe_address(address_bits(result) + 24u64));
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        AddrPair cur = unsafe_position<AddrPair>(unsafe_address(address_bits(stack.data) + stack.count * size_of<AddrPair>()));
        if (cur.a == address()) {
            unsafe_position<address>(cur.b) = address();
            continue;
        }
        u32 tag = unsafe_position<u32>(cur.a);
        if (tag == 1) {
            address node = alloc_origins_node();
            residency_extend_origins(node, cur.a, out_size, clone_output, cmp_output);
            unsafe_position<address>(cur.b) = node;
        } else {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            address node = alloc_bytes(size_of<ResidencySelectedNode>());
            unsafe_position<ResidencySelectedNode>(node) = ResidencySelectedNode(2, 0, retain_condition(sel.when), address(), address());
            unsafe_position<address>(cur.b) = node;
            push_pair(stack, sel.no, unsafe_address(address_bits(node) + 32u64));
            push_pair(stack, sel.yes, unsafe_address(address_bits(node) + 24u64));
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    return result;
}

extern "C" i32 residency_compare(address left, address right, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(cmp_output) {
    if (address_bits(left) == address_bits(right)) { return i32(0); }
    Rows stack = empty_rows();
    push_pair(stack, left, right);
    i32 result = i32(0);
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        AddrPair cur = unsafe_position<AddrPair>(unsafe_address(address_bits(stack.data) + stack.count * size_of<AddrPair>()));
        if (address_bits(cur.a) == address_bits(cur.b)) { continue; }
        u32 ta = cur.a == address() ? 0 : unsafe_position<u32>(cur.a);
        u32 tb = cur.b == address() ? 0 : unsafe_position<u32>(cur.b);
        if (ta != tb) { result = cmp_u32(ta, tb); break; }
        if (ta == 1) {
            address tree_a = unsafe_address(address_bits(cur.a) + 8u64);
            address tree_b = unsafe_address(address_bits(cur.b) + 8u64);
            FactCursor ca = ordered_tree_cursor(tree_a, stride);
            FactCursor cb = ordered_tree_cursor(tree_b, stride);
            while (true) {
                address ea = ordered_tree_step(tree_a, stride, address_of(ca), 0);
                address eb = ordered_tree_step(tree_b, stride, address_of(cb), 0);
                if (ea == address() && eb == address()) { break; }
                if (ea == address()) { result = i32(-1); break; }
                if (eb == address()) { result = i32(1); break; }
                i32 c = compare_origin_payload(ea, eb, cmp_output);
                if (c != i32(0)) { result = c; break; }
            }
            if (result != i32(0)) { break; }
        } else if (ta == 2) {
            let sa = unsafe_position<ResidencySelectedNode>(cur.a);
            let sb = unsafe_position<ResidencySelectedNode>(cur.b);
            address wa = unsafe_address(address_bits(cur.a) + 8u64);
            address wb = unsafe_address(address_bits(cur.b) + 8u64);
            i32 c = compare_proof_condition(ConditionOrderRoots(wa, unsafe_address(address_bits(wa) + size_of<address>())),
                ConditionOrderRoots(wb, unsafe_address(address_bits(wb) + size_of<address>())));
            if (c != i32(0)) { result = c; break; }
            push_pair(stack, sa.no, sb.no);
            push_pair(stack, sa.yes, sb.yes);
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    return result;
}

extern "C" u32 residency_is_unbound(address root) on cpu {
    if (root == address()) { return 1; }
    Rows stack = empty_rows();
    push_addr(stack, root);
    u32 ok = 1;
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (cur == address()) { continue; }
        u32 tag = unsafe_position<u32>(cur);
        if (tag == 1) {
            address tree = unsafe_address(address_bits(cur) + 8u64);
            if (unsafe_position<OrderedTree>(tree).count == 0u64) { ok = 0; break; }
            FactCursor cursor = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
                if (entry == address()) { break; }
                if (unsafe_position<ResidencyOriginPayload>(entry).tag != 2) { ok = 0; break; }
            }
            if (ok == 0) { break; }
        } else {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            push_addr(stack, sel.no);
            push_addr(stack, sel.yes);
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    return ok;
}

extern "C" void residency_write(address root, address output, ResidencyOutputOps ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(ops.write) requires nonzero(append) {
    Rows stack = empty_rows();
    push_addr(stack, root);
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (cur == address()) {
            word(0, output, append);
            continue;
        }
        u32 tag = unsafe_position<u32>(cur);
        word(tag, output, append);
        if (tag == 1) {
            address tree = unsafe_address(address_bits(cur) + 8u64);
            wide(unsafe_position<OrderedTree>(tree).count, output, append);
            FactCursor cursor = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                word(orig.tag, output, append);
                if (orig.tag == 2) {
                    ResidencyInput inp = orig.input;
                    residency_input_write(address_of(inp), output, append);
                } else if (orig.tag == 3) {
                    ops.write(orig.output, output);
                }
            }
        } else {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            array<address, 2> cases = array<address, 2>(sel.when.no, sel.when.yes);
            write_proof_condition(address_of(cases), output, append);
            push_addr(stack, sel.no);
            push_addr(stack, sel.yes);
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

ReadStatus read_origins_node(Bytes input, inout u64 position, address context, inout address out_node,
    ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.read) {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 4u64) { return ReadStatus::Truncated; }
    address node = alloc_origins_node();
    address tree = unsafe_address(address_bits(node) + 8u64);
    u64 index = 0u64;
    while (index < count.value) {
        let otag = fixed_value(input, position, 4);
        if (otag.status != ReadStatus::Success) { residency_drop(node, ops.drop); return otag.status; }
        if (otag.value > 4u64) { residency_drop(node, ops.drop); return ReadStatus::ContractResidencyOrigin; }
        u32 kind = u32(otag.value);
        if (kind == 2) {
            ResidencyInput inp = ResidencyInput(0u64, empty_rows());
            let s = residency_input_read(input, position, address_of(inp));
            if (s != ReadStatus::Success) { residency_drop(node, ops.drop); return s; }
            insert_origin_owned(tree, ResidencyOriginPayload(2, 0, inp, address()), ops.drop, ops.compare);
        } else if (kind == 3) {
            address out_buf = alloc_bytes(ops.size);
            zero_bytes(out_buf, ops.size);
            let s = ops.read(context, out_buf);
            if (s != ReadStatus::Success) { free_bytes(out_buf); residency_drop(node, ops.drop); return s; }
            insert_origin_owned(tree, ResidencyOriginPayload(3, 0, ResidencyInput(0u64, empty_rows()), out_buf), ops.drop, ops.compare);
        } else {
            insert_origin_owned(tree, ResidencyOriginPayload(kind, 0, ResidencyInput(0u64, empty_rows()), address()), ops.drop, ops.compare);
        }
        index += 1u64;
    }
    out_node = node;
    return ReadStatus::Success;
}

extern "C" ReadStatus residency_read(Bytes input, inout u64 position, address context, inout address output,
    ResidencyOutputOps ops, inout u32 invalid_reference) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.read) {
    let first_tag = fixed_value(input, position, 4);
    if (first_tag.status != ReadStatus::Success) { return first_tag.status; }
    if (first_tag.value > 2u64) { return ReadStatus::ContractResidency; }
    if (first_tag.value == 0u64) {
        residency_drop(output, ops.drop);
        output = address();
        return ReadStatus::Success;
    }
    if (first_tag.value == 1u64) {
        address node = address();
        let s = read_origins_node(input, position, context, node, ops);
        if (s != ReadStatus::Success) { return s; }
        residency_drop(output, ops.drop);
        output = node;
        return ReadStatus::Success;
    }
    array<address, 2> root_cases = array<address, 2>(address(), address());
    let root_c = read_proof_condition(input, position, address_of(root_cases));
    if (root_c.invalid_reference != 0) { invalid_reference = 1; return ReadStatus::RustError; }
    if (root_c.wire != ReadStatus::Success) { return root_c.wire; }
    address root = alloc_bytes(size_of<ResidencySelectedNode>());
    unsafe_position<ResidencySelectedNode>(root) = ResidencySelectedNode(2, 0, EvaluatedCondition(root_cases[0], root_cases[1]), address(), address());
    Rows stack = empty_rows();
    push_addr(stack, unsafe_address(address_bits(root) + 32u64));
    push_addr(stack, unsafe_address(address_bits(root) + 24u64));
    ReadStatus status = ReadStatus::Success;
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address slot = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        let raw_tag = fixed_value(input, position, 4);
        if (raw_tag.status != ReadStatus::Success) { status = raw_tag.status; break; }
        if (raw_tag.value > 2u64) { status = ReadStatus::ContractResidency; break; }
        u32 tag = u32(raw_tag.value);
        if (tag == 0) {
            unsafe_position<address>(slot) = address();
        } else if (tag == 1) {
            address node = address();
            status = read_origins_node(input, position, context, node, ops);
            if (status != ReadStatus::Success) { break; }
            unsafe_position<address>(slot) = node;
        } else {
            array<address, 2> cond_cases = array<address, 2>(address(), address());
            let read_c = read_proof_condition(input, position, address_of(cond_cases));
            if (read_c.invalid_reference != 0) {
                invalid_reference = 1;
                status = ReadStatus::RustError;
                break;
            }
            if (read_c.wire != ReadStatus::Success) { status = read_c.wire; break; }
            address node = alloc_bytes(size_of<ResidencySelectedNode>());
            unsafe_position<ResidencySelectedNode>(node) = ResidencySelectedNode(2, 0, EvaluatedCondition(cond_cases[0], cond_cases[1]), address(), address());
            unsafe_position<address>(slot) = node;
            push_addr(stack, unsafe_address(address_bits(node) + 32u64));
            push_addr(stack, unsafe_address(address_bits(node) + 24u64));
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    if (status != ReadStatus::Success) {
        residency_drop(root, ops.drop);
        return status;
    }
    residency_drop(output, ops.drop);
    output = root;
    return ReadStatus::Success;
}

extern "C" void residency_normalize(address normal, inout address root, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.normalize) {
    if (root == address()) { return; }
    Rows stack = empty_rows();
    push_addr(stack, root);
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (cur == address()) { continue; }
        u32 tag = unsafe_position<u32>(cur);
        if (tag == 1) {
            address tree = unsafe_address(address_bits(cur) + 8u64);
            OrderedTree rebuilt = empty_tree();
            FactCursor cursor = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
                if (entry == address()) { break; }
                ResidencyOriginPayload owned = unsafe_position<ResidencyOriginPayload>(entry);
                if (owned.tag == 3) {
                    ops.normalize(normal, owned.output);
                }
                insert_origin_owned(address_of(rebuilt), owned, ops.drop, ops.compare);
            }
            fact_tree_clear(tree);
            unsafe_position<OrderedTree>(tree) = rebuilt;
        } else {
            normalize_condition_slot(normal, unsafe_address(address_bits(cur) + 8u64));
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            if (sel.no != address()) { push_addr(stack, sel.no); }
            if (sel.yes != address()) { push_addr(stack, sel.yes); }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

OrderedPlace seek_argument_tree(address tree_ptr, address input) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = argument_row_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        u64 cell = base + (current - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = residency_input_compare(input, entry);
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = current;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        current = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

extern "C" void residency_arguments_drop(address tree_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) {
    u64 stride = argument_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        residency_input_drop(entry);
        residency_drop(unsafe_position<ResidencyArgumentPayload>(entry).value, ops.drop);
    }
    fact_tree_clear(tree_ptr);
}

extern "C" void residency_arguments_clone(address source_ptr, address output_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) {
    unsafe_position<OrderedTree>(output_ptr) = empty_tree();
    u64 stride = argument_row_stride();
    FactCursor cursor = ordered_tree_cursor(source_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(source_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        address cloned_val = residency_clone(unsafe_position<ResidencyArgumentPayload>(entry).value, ops.size, ops.clone, ops.compare);
        residency_arguments_insert(output_ptr, entry, cloned_val, ops);
    }
}

extern "C" i32 residency_arguments_compare(address left_ptr, address right_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.compare) {
    u64 stride = argument_row_stride();
    FactCursor ca = ordered_tree_cursor(left_ptr, stride);
    FactCursor cb = ordered_tree_cursor(right_ptr, stride);
    while (true) {
        address ea = ordered_tree_step(left_ptr, stride, address_of(ca), 0);
        address eb = ordered_tree_step(right_ptr, stride, address_of(cb), 0);
        if (ea == address() && eb == address()) { return i32(0); }
        if (ea == address()) { return i32(-1); }
        if (eb == address()) { return i32(1); }
        i32 c = residency_input_compare(ea, eb);
        if (c != i32(0)) { return c; }
        c = residency_compare(unsafe_position<ResidencyArgumentPayload>(ea).value,
            unsafe_position<ResidencyArgumentPayload>(eb).value, ops.compare);
        if (c != i32(0)) { return c; }
    }
}

extern "C" void residency_arguments_insert(address tree_ptr, address input, address residency_owned, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) {
    OrderedPlace place = seek_argument_tree(tree_ptr, input);
    if (place.entry != address()) {
        address old = unsafe_position<ResidencyArgumentPayload>(place.entry).value;
        unsafe_position<ResidencyArgumentPayload>(place.entry).value = residency_owned;
        residency_drop(old, ops.drop);
        return;
    }
    ResidencyInput key = ResidencyInput(0u64, empty_rows());
    residency_input_clone(input, address_of(key));
    address slot = ordered_tree_insert_slot(tree_ptr, argument_row_stride(), place.parent, place.order);
    unsafe_position<ResidencyArgumentPayload>(slot) = ResidencyArgumentPayload(key, residency_owned);
}

extern "C" address residency_arguments_get(address tree_ptr, address input) on cpu {
    OrderedPlace place = seek_argument_tree(tree_ptr, input);
    if (place.entry == address()) { return address(); }
    return unsafe_address(address_bits(place.entry) + 32u64);
}

extern "C" ResidencyPrefix residency_arguments_find_prefix(address tree_ptr, address input) on cpu {
    ResidencyInput key = unsafe_position<ResidencyInput>(input);
    u64 count = key.fields.count;
    while (true) {
        ResidencyInput probe = ResidencyInput(key.parameter, Rows(key.fields.data, count, key.fields.capacity));
        OrderedPlace place = seek_argument_tree(tree_ptr, address_of(probe));
        if (place.entry != address()) {
            return ResidencyPrefix(unsafe_address(address_bits(place.entry) + 32u64), count);
        }
        if (count == 0u64) { return ResidencyPrefix(address(), 0u64); }
        count -= 1u64;
    }
}

extern "C" void residency_arguments_write(address tree_ptr, address output, ResidencyOutputOps ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(ops.write) requires nonzero(append) {
    wide(unsafe_position<OrderedTree>(tree_ptr).count, output, append);
    u64 stride = argument_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        residency_input_write(entry, output, append);
        residency_write(unsafe_position<ResidencyArgumentPayload>(entry).value, output, ops, append);
    }
}

extern "C" ReadStatus residency_arguments_read(Bytes input, inout u64 position, address context, address tree_ptr,
    ResidencyOutputOps ops, inout u32 invalid_reference) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.read) {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 16u64) { return ReadStatus::Truncated; }
    OrderedTree result = empty_tree();
    u64 index = 0u64;
    while (index < count.value) {
        ResidencyInput key = ResidencyInput(0u64, empty_rows());
        let s0 = residency_input_read(input, position, address_of(key));
        if (s0 != ReadStatus::Success) {
            residency_arguments_drop(address_of(result), ops);
            return s0;
        }
        address val = address();
        let s1 = residency_read(input, position, context, val, ops, invalid_reference);
        if (s1 != ReadStatus::Success) {
            residency_input_drop(address_of(key));
            residency_arguments_drop(address_of(result), ops);
            return s1;
        }
        OrderedPlace place = seek_argument_tree(address_of(result), address_of(key));
        if (place.entry != address()) {
            residency_input_drop(address_of(key));
            address old = unsafe_position<ResidencyArgumentPayload>(place.entry).value;
            unsafe_position<ResidencyArgumentPayload>(place.entry).value = val;
            residency_drop(old, ops.drop);
        } else {
            address slot = ordered_tree_insert_slot(address_of(result), argument_row_stride(), place.parent, place.order);
            unsafe_position<ResidencyArgumentPayload>(slot) = ResidencyArgumentPayload(key, val);
        }
        index += 1u64;
    }
    residency_arguments_drop(tree_ptr, ops);
    unsafe_position<OrderedTree>(tree_ptr) = result;
    return ReadStatus::Success;
}

extern "C" void residency_arguments_normalize(address normal, address tree_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.normalize) {
    u64 stride = argument_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        address val = unsafe_position<ResidencyArgumentPayload>(entry).value;
        residency_normalize(normal, val, ops);
        unsafe_position<ResidencyArgumentPayload>(entry).value = val;
    }
}
