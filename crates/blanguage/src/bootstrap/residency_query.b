module bootstrap.residency_query;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_codec;
import bootstrap.names;
import bootstrap.ownership_diagnostics;
import bootstrap.residency_input_store;
import bootstrap.residency_requirements;
import bootstrap.residency_store;
import bootstrap.residency_algebra;
import bootstrap.residency_analysis;
import codec.value_wire;

OrderedTree empty_tree() on cpu { return OrderedTree(address(), 0u64, 0u64, 0u64); }
Rows empty_rows() on cpu { return Rows(address(), 0u64, 0u64); }
bool is_origins(address node) on cpu { return node != address() && unsafe_position<u32>(node) == 1; }
bool is_selected(address node) on cpu { return node != address() && unsafe_position<u32>(node) == 2; }
address origins_tree(address node) on cpu { return unsafe_address(address_bits(node) + 8u64); }
address selected_cond(address node) on cpu { return unsafe_address(address_bits(node) + 8u64); }

struct BoxedPayload { u32 tag; u32 pad; address payload; };
struct ElementFactsHdr { u32 tag; u32 pad; address value; };
struct CollectFrame { address value; u32 is_owned; u32 pushed_part; u32 phase; u64 next_field; u64 field_count; };

address element_known_ptr(address data_payload, usize elements_offset) on cpu {
    let elem = unsafe_position<ElementFactsHdr>(unsafe_address(address_bits(data_payload) + elements_offset));
    return elem.tag == 2 ? elem.value : address();
}

void push_elem(inout Rows stack, address item, u64 stride) on cpu {
    if (stack.count + 1u64 > stack.capacity) {
        u64 cap = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = stack.capacity == 0u64 ? alloc_bytes(cap * stride) : realloc_bytes(stack.data, cap * stride);
        stack.capacity = cap;
    }
    copy_bytes(unsafe_address(address_bits(stack.data) + stack.count * stride), item, stride);
    stack.count += 1u64;
}

void merge_residency_owned(inout address acc, address added, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (added == address()) { return; }
    if (acc == address()) { acc = added; return; }
    join_residency_into(acc, added, ops, possible);
    residency_drop(added, ops.drop);
}

// --- 1. Pure-B OutputPaths OrderedTree ---

struct OutputPathRow {
    Rows fields;
    address residency;
};

u64 output_path_stride() on cpu { return size_of<OrderedNode>() + size_of<OutputPathRow>(); }

OrderedPlace seek_output_path(address tree_ptr, address parts, u64 count) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = output_path_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 cur = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (cur != 0u64) {
        u64 cell = base + (cur - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        let row = unsafe_position<OutputPathRow>(entry);
        order = residency_parts_compare(parts, count, row.fields.data, row.fields.count);
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = cur;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        cur = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

extern "C" void residency_output_paths_drop(address tree_ptr, cfn<void,address> drop_output) on cpu
    requires nonzero(drop_output) {
    u64 stride = output_path_stride();
    FactCursor c = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address e = ordered_tree_step(tree_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        let row = unsafe_position<OutputPathRow>(e);
        residency_parts_drop(e);
        residency_drop(row.residency, drop_output);
    }
    fact_tree_clear(tree_ptr);
}

extern "C" ResidencyPrefix residency_output_paths_find_prefix(address tree_ptr, address parts, u64 count) on cpu {
    u64 n = count;
    while (true) {
        OrderedPlace place = seek_output_path(tree_ptr, parts, n);
        if (place.entry != address()) {
            return ResidencyPrefix(unsafe_address(address_bits(place.entry) + 24u64), n);
        }
        if (n == 0u64) { break; }
        n -= 1u64;
    }
    return ResidencyPrefix(address(), 0u64);
}

void insert_output_path(address out_tree, address src_res, address parts, u64 count, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) {
    address cloned = residency_clone(src_res, ops.size, ops.clone, ops.compare);
    OrderedPlace place = seek_output_path(out_tree, parts, count);
    if (place.entry != address()) {
        address slot = unsafe_address(address_bits(place.entry) + 24u64);
        residency_drop(unsafe_position<address>(slot), ops.drop);
        unsafe_position<address>(slot) = cloned;
        return;
    }
    Rows cloned_parts = empty_rows();
    if (count != 0u64) { residency_parts_extend(address_of(cloned_parts), parts, count); }
    address dst = ordered_tree_insert_slot(out_tree, output_path_stride(), place.parent, place.order);
    unsafe_position<OutputPathRow>(dst) = OutputPathRow(cloned_parts, cloned);
}

extern "C" void residency_collect_output_paths(address model, usize residency_offset, usize elements_offset,
    ResidencyOutputOps ops,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    address out_tree) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field) {
    unsafe_position<OrderedTree>(out_tree) = empty_tree();
    Rows frames = empty_rows();
    Rows parts = empty_rows();
    CollectFrame f0 = CollectFrame(model, 0, 0, 0, 0u64, 0u64);
    push_elem(frames, address_of(f0), size_of<CollectFrame>());
    while (frames.count != 0u64) {
        u64 top = frames.count - 1u64;
        address top_slot = unsafe_address(address_bits(frames.data) + top * size_of<CollectFrame>());
        CollectFrame cur = unsafe_position<CollectFrame>(top_slot);
        if (cur.phase == 0) {
            address owned_value = address();
            if (cur.is_owned != 0) {
                owned_value = cur.value;
            } else {
                let ret = unsafe_position<BoxedPayload>(cur.value);
                address slot = unsafe_address(address_bits(cur.value) + 8u64);
                if (ret.tag == 2) {
                    address res_val = unsafe_position<address>(unsafe_address(address_bits(ret.payload) + residency_offset));
                    insert_output_path(out_tree, res_val, parts.data, parts.count, ops);
                    if (maximum(slot) == 0) {
                        ResidencyPart ep = ResidencyPart(1, 0, 0u64, 0u64, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                        residency_parts_push(address_of(parts), address_of(ep));
                        insert_output_path(out_tree, address(), parts.data, parts.count, ops);
                        parts.count -= 1u64;
                        frames.count -= 1u64;
                        if (cur.pushed_part != 0) { parts.count -= 1u64; }
                    } else {
                        address child = element_known_ptr(ret.payload, elements_offset);
                        if (child != address()) {
                            cur.phase = 2;
                            unsafe_position<CollectFrame>(top_slot) = cur;
                            ResidencyPart ep = ResidencyPart(1, 0, 0u64, 0u64, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                            residency_parts_push(address_of(parts), address_of(ep));
                            CollectFrame fc = CollectFrame(child, 0, 1, 0, 0u64, 0u64);
                            push_elem(frames, address_of(fc), size_of<CollectFrame>());
                        } else {
                            frames.count -= 1u64;
                            if (cur.pushed_part != 0) { parts.count -= 1u64; }
                        }
                    }
                } else if (ret.tag == 3) {
                    owned_value = slot;
                } else {
                    frames.count -= 1u64;
                    if (cur.pushed_part != 0) { parts.count -= 1u64; }
                }
            }
            if (owned_value != address()) {
                AvailabilityNode node = owned(owned_value);
                cur.value = owned_value;
                cur.is_owned = 1;
                cur.phase = 1;
                cur.next_field = 0u64;
                cur.field_count = node.fields;
                unsafe_position<CollectFrame>(top_slot) = cur;
            }
        } else if (cur.phase == 1) {
            if (cur.next_field < cur.field_count) {
                u64 fi = cur.next_field;
                cur.next_field += 1u64;
                unsafe_position<CollectFrame>(top_slot) = cur;
                address child = field(cur.value, fi);
                if (child != address()) {
                    ResidencyPart fp = ResidencyPart(0, 0, 0u64, fi, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                    residency_parts_push(address_of(parts), address_of(fp));
                    CollectFrame fc = CollectFrame(child, 0, 1, 0, 0u64, 0u64);
                    push_elem(frames, address_of(fc), size_of<CollectFrame>());
                }
            } else {
                frames.count -= 1u64;
                if (cur.pushed_part != 0) { parts.count -= 1u64; }
            }
        } else {
            frames.count -= 1u64;
            if (cur.pushed_part != 0) { parts.count -= 1u64; }
        }
    }
    residency_parts_drop(address_of(parts));
    if (frames.data != address()) { free_bytes(frames.data); }
}

// --- 2. Pure-B ByteBuf & ByteKeyTree ---

extern "C" void residency_buf_append(address buf_ptr, address data, u64 len) on cpu {
    if (len == 0u64) { return; }
    Rows buf = unsafe_position<Rows>(buf_ptr);
    if (buf.count + len > buf.capacity) {
        u64 cap = buf.capacity == 0u64 ? 64u64 : buf.capacity * 2u64;
        while (cap < buf.count + len) { cap = cap * 2u64; }
        buf.data = buf.capacity == 0u64 ? alloc_bytes(cap) : realloc_bytes(buf.data, cap);
        buf.capacity = cap;
    }
    copy_bytes(unsafe_address(address_bits(buf.data) + buf.count), data, len);
    buf.count += len;
    unsafe_position<Rows>(buf_ptr) = buf;
}

void buf_drop(inout Rows buf) on cpu {
    if (buf.data != address()) { free_bytes(buf.data); }
    buf = empty_rows();
}

void buf_write_u8(address buf_ptr, u8 v) on cpu {
    u8 tmp = v;
    residency_buf_append(buf_ptr, address_of(tmp), 1u64);
}

void buf_write_u32(address buf_ptr, u32 v) on cpu {
    u32 tmp = v;
    residency_buf_append(buf_ptr, address_of(tmp), 4u64);
}

void buf_write_u64(address buf_ptr, u64 v) on cpu {
    u64 tmp = v;
    residency_buf_append(buf_ptr, address_of(tmp), 8u64);
}

i32 compare_byte_slices(address a, u64 alen, address b, u64 blen) on cpu {
    u64 n = alen < blen ? alen : blen;
    u64 i = 0u64;
    while (i < n) {
        u8 x = unsafe_position<u8>(unsafe_address(address_bits(a) + i));
        u8 y = unsafe_position<u8>(unsafe_address(address_bits(b) + i));
        if (x < y) { return i32(-1); }
        if (x > y) { return i32(1); }
        i += 1u64;
    }
    if (alen < blen) { return i32(-1); }
    if (alen > blen) { return i32(1); }
    return i32(0);
}

struct ByteKeyRow {
    address data;
    u64 len;
    u64 value;
};

u64 byte_key_stride() on cpu { return size_of<OrderedNode>() + size_of<ByteKeyRow>(); }

OrderedPlace seek_byte_key(address tree_ptr, address data, u64 len) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = byte_key_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 cur = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (cur != 0u64) {
        u64 cell = base + (cur - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        let row = unsafe_position<ByteKeyRow>(entry);
        order = compare_byte_slices(data, len, row.data, row.len);
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = cur;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        cur = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

address insert_byte_key_copy(address tree_ptr, OrderedPlace place, address data, u64 len, u64 value) on cpu {
    address copy = len != 0u64 ? alloc_bytes(len) : address();
    if (len != 0u64) { copy_bytes(copy, data, len); }
    address dst = ordered_tree_insert_slot(tree_ptr, byte_key_stride(), place.parent, place.order);
    unsafe_position<ByteKeyRow>(dst) = ByteKeyRow(copy, len, value);
    return dst;
}

void drop_byte_key_tree(address tree_ptr, bool release_clause_values) on cpu {
    u64 stride = byte_key_stride();
    FactCursor c = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address e = ordered_tree_step(tree_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ByteKeyRow>(e);
        if (row.data != address()) { free_bytes(row.data); }
        if (release_clause_values && row.value != 0u64) { clause_release(unsafe_address(row.value)); }
    }
    fact_tree_clear(tree_ptr);
}

u32 active_key_enter(address tree_ptr, address data, u64 len) on cpu {
    OrderedPlace place = seek_byte_key(tree_ptr, data, len);
    if (place.entry != address()) {
        ByteKeyRow row = unsafe_position<ByteKeyRow>(place.entry);
        if (row.value != 0u64) { return 0; }
        row.value = 1u64;
        unsafe_position<ByteKeyRow>(place.entry) = row;
        return 1;
    }
    insert_byte_key_copy(tree_ptr, place, data, len, 1u64);
    return 1;
}

void active_key_leave(address tree_ptr, address data, u64 len) on cpu {
    OrderedPlace place = seek_byte_key(tree_ptr, data, len);
    if (place.entry != address()) {
        unsafe_position<ByteKeyRow>(place.entry).value = 0u64;
    }
}

// --- 3. residency_query_value_key ---

struct KeyWalkFrame {
    address value;
    address path;
    u32 owned;
    u32 pad;
};

void encode_leaf_group(address orig_tree, address cur_path, address wanted, address outputs_ctx,
    address terms_tree,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,address,cfn<void,address,address,u64>> encode_output_canonical) on cpu
    requires nonzero(buf_append_fn) requires nonzero(encode_output_canonical) {
    OrderedTree encoded = empty_tree();
    address item_ptr = alloc_bytes(size_of<Rows>());
    u64 ostride = origin_row_stride();
    FactCursor oc = ordered_tree_cursor(orig_tree, ostride);
    while (true) {
        address entry = ordered_tree_step(orig_tree, ostride, address_of(oc), 0);
        if (entry == address()) { break; }
        let orig = unsafe_position<ResidencyOriginPayload>(entry);
        unsafe_position<Rows>(item_ptr) = empty_rows();
        if (orig.tag == 2) {
            buf_write_u8(item_ptr, u8(2));
            ResidencyInput inp = orig.input;
            if (wanted != address() && residency_input_starts_with(wanted, address_of(inp)) != 0) {
                buf_write_u8(item_ptr, u8(1));
                residency_input_write(address_of(inp), item_ptr, buf_append_fn);
            } else {
                buf_write_u8(item_ptr, u8(0));
            }
        } else if (orig.tag == 3) {
            encode_output_canonical(orig.output, outputs_ctx, item_ptr, buf_append_fn);
        } else {
            buf_write_u32(item_ptr, orig.tag);
        }
        Rows item = unsafe_position<Rows>(item_ptr);
        OrderedPlace place = seek_byte_key(address_of(encoded), item.data, item.count);
        if (place.entry == address()) {
            insert_byte_key_copy(address_of(encoded), place, item.data, item.count, 0u64);
        }
        buf_drop(item);
    }
    free_bytes(item_ptr);

    Rows group = empty_rows();
    u64 bstride = byte_key_stride();
    buf_write_u64(address_of(group), encoded.count);
    FactCursor ec = ordered_tree_cursor(address_of(encoded), bstride);
    while (true) {
        address ee = ordered_tree_step(address_of(encoded), bstride, address_of(ec), 0);
        if (ee == address()) { break; }
        let er = unsafe_position<ByteKeyRow>(ee);
        buf_write_u64(address_of(group), er.len);
        residency_buf_append(address_of(group), er.data, er.len);
    }
    drop_byte_key_tree(address_of(encoded), false);

    OrderedPlace tplace = seek_byte_key(terms_tree, group.data, group.count);
    if (tplace.entry != address()) {
        address old_c = unsafe_address(unsafe_position<ByteKeyRow>(tplace.entry).value);
        address merged = combine_clause_either(old_c, cur_path);
        clause_release(old_c);
        unsafe_position<ByteKeyRow>(tplace.entry).value = address_bits(merged);
    } else {
        clause_retain(cur_path);
        insert_byte_key_copy(terms_tree, tplace, group.data, group.count, address_bits(cur_path));
    }
    buf_drop(group);
}

extern "C" void residency_query_value_key(address value, address wanted, address outputs_ctx, address out_writer,
    cfn<void,address,address,u64> append,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,address,cfn<void,address,address,u64>> encode_output_canonical) on cpu
    requires nonzero(append) requires nonzero(buf_append_fn) requires nonzero(encode_output_canonical) {
    address terms_ptr = alloc_bytes(size_of<OrderedTree>());
    unsafe_position<OrderedTree>(terms_ptr) = empty_tree();
    if (value != address()) {
        address empty_facts_ptr = alloc_bytes(size_of<OrderedTree>());
        unsafe_position<OrderedTree>(empty_facts_ptr) = empty_tree();
        address empty_clause = checked_clause_facts(empty_facts_ptr);
        free_bytes(empty_facts_ptr);
        Rows stack = empty_rows();
        KeyWalkFrame root = KeyWalkFrame(value, empty_clause, 1, 0);
        push_elem(stack, address_of(root), size_of<KeyWalkFrame>());
        while (stack.count != 0u64) {
            stack.count -= 1u64;
            KeyWalkFrame cur = unsafe_position<KeyWalkFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<KeyWalkFrame>()));
            if (is_selected(cur.value)) {
                let sel = unsafe_position<ResidencySelectedNode>(cur.value);
                address no_path = combine_clause_both(cur.path, sel.when.no);
                address yes_path = combine_clause_both(cur.path, sel.when.yes);
                KeyWalkFrame fno = KeyWalkFrame(sel.no, no_path, 1, 0);
                KeyWalkFrame fyes = KeyWalkFrame(sel.yes, yes_path, 1, 0);
                push_elem(stack, address_of(fno), size_of<KeyWalkFrame>());
                push_elem(stack, address_of(fyes), size_of<KeyWalkFrame>());
            } else if (is_origins(cur.value)) {
                encode_leaf_group(origins_tree(cur.value), cur.path, wanted, outputs_ctx, terms_ptr, buf_append_fn, encode_output_canonical);
            }
            if (cur.owned != 0) { clause_release(cur.path); }
        }
        if (stack.data != address()) { free_bytes(stack.data); }
    }

    address scratch = alloc_bytes(16u64);
    unsafe_position<u64>(scratch) = unsafe_position<OrderedTree>(terms_ptr).count;
    append(out_writer, scratch, 8u64);
    u64 bstride = byte_key_stride();
    FactCursor tc = ordered_tree_cursor(terms_ptr, bstride);
    while (true) {
        address te = ordered_tree_step(terms_ptr, bstride, address_of(tc), 0);
        if (te == address()) { break; }
        let row = unsafe_position<ByteKeyRow>(te);
        append(out_writer, row.data, row.len);
        address yes_c = unsafe_address(row.value);
        unsafe_position<address>(unsafe_address(address_bits(scratch) + 8u64)) = yes_c;
        address no_c = negate_graph(unsafe_address(address_bits(scratch) + 8u64));
        unsafe_position<address>(scratch) = no_c;
        write_proof_condition(scratch, out_writer, append);
        clause_release(no_c);
    }
    free_bytes(scratch);
    drop_byte_key_tree(terms_ptr, true);
    free_bytes(terms_ptr);
}

// --- 4. residency_canonical_output_key ---

extern "C" void residency_canonical_output_key(address output, address outputs_ctx, address out_writer,
    ResidencyOutputOps ops,
    cfn<void,address,address,u64> append,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,cfn<void,address,address,u64>> encode_output_raw,
    cfn<address,address,address> resolve_output_source) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop)
    requires nonzero(append) requires nonzero(buf_append_fn)
    requires nonzero(encode_output_raw) requires nonzero(resolve_output_source) {
    OrderedTree visited = empty_tree();
    address cur_output = output;
    address owned_buf = address();
    while (true) {
        Rows key = empty_rows();
        encode_output_raw(cur_output, address_of(key), buf_append_fn);
        OrderedPlace place = seek_byte_key(address_of(visited), key.data, key.count);
        if (place.entry != address()) {
            append(out_writer, key.data, key.count);
            buf_drop(key);
            break;
        }
        address source = resolve_output_source(cur_output, outputs_ctx);
        address next_out = address();
        if (is_origins(source)) {
            address tree = origins_tree(source);
            if (unsafe_position<OrderedTree>(tree).count == 1u64) {
                FactCursor oc = ordered_tree_cursor(tree, origin_row_stride());
                address entry = ordered_tree_step(tree, origin_row_stride(), address_of(oc), 0);
                if (entry != address() && unsafe_position<ResidencyOriginPayload>(entry).tag == 3) {
                    next_out = unsafe_position<ResidencyOriginPayload>(entry).output;
                }
            }
        }
        if (next_out == address()) {
            residency_drop(source, ops.drop);
            append(out_writer, key.data, key.count);
            buf_drop(key);
            break;
        }
        insert_byte_key_copy(address_of(visited), place, key.data, key.count, 0u64);
        buf_drop(key);
        address next_owned = alloc_bytes(ops.size);
        ops.clone(next_out, next_owned);
        residency_drop(source, ops.drop);
        if (owned_buf != address()) { ops.drop(owned_buf); free_bytes(owned_buf); }
        owned_buf = next_owned;
        cur_output = owned_buf;
    }
    if (owned_buf != address()) { ops.drop(owned_buf); free_bytes(owned_buf); }
    drop_byte_key_tree(address_of(visited), false);
}

// --- 5. Iterative residency_resolve_source_active (ZERO recursion across Output chains!) ---

struct ResolveFrame {
    u32 stage;
    u32 owns_path;
    u32 owns_value;
    u32 check_path;
    address value;
    address path;
    address target_slot;
    address key_data;
    u64 key_len;
    address sub_slot;
};

bool step_resolve_active(address stack_ptr, address active_tree, address outputs_ctx,
    address found_slot, ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,cfn<void,address,address,u64>> encode_output_raw,
    cfn<address,address,address> resolve_output_source) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(buf_append_fn)
    requires nonzero(encode_output_raw) requires nonzero(resolve_output_source) {
    Rows stack = unsafe_position<Rows>(stack_ptr);
    if (stack.count == 0u64) { return false; }
    stack.count -= 1u64;
    ResolveFrame cur = unsafe_position<ResolveFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<ResolveFrame>()));
    if (cur.stage == 2) {
        address yes_v = unsafe_position<address>(cur.sub_slot);
        address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.sub_slot) + 8u64));
        if (yes_v != address() && no_v != address()) {
            unsafe_position<address>(cur.target_slot) = build_residency_conditional(cur.value, yes_v, no_v, ops, possible);
            residency_drop(no_v, ops.drop);
            residency_drop(yes_v, ops.drop);
        } else if (yes_v != address()) {
            unsafe_position<address>(cur.target_slot) = yes_v;
        } else {
            unsafe_position<address>(cur.target_slot) = no_v;
        }
        free_bytes(cur.sub_slot);
        unsafe_position<Rows>(stack_ptr) = stack;
        return true;
    }
    if (cur.stage == 1) {
        active_key_leave(active_tree, cur.key_data, cur.key_len);
        if (cur.key_data != address()) { free_bytes(cur.key_data); }
        if (cur.sub_slot != address()) {
            address proj = unsafe_position<address>(cur.sub_slot);
            if (cur.target_slot != address()) {
                address acc = unsafe_position<address>(cur.target_slot);
                merge_residency_owned(acc, proj, ops, possible);
                unsafe_position<address>(cur.target_slot) = acc;
            } else {
                residency_drop(proj, ops.drop);
            }
            free_bytes(cur.sub_slot);
        }
        if (cur.owns_value != 0) { residency_drop(cur.value, ops.drop); }
        unsafe_position<Rows>(stack_ptr) = stack;
        return true;
    }
    bool probe_only = cur.target_slot == address();
    bool skip = probe_only && unsafe_position<u32>(found_slot) != 0;
    if (!skip && (cur.check_path == 0 || possible(address_of(cur.path)) != 0)) {
        if (is_selected(cur.value)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.value);
            if (probe_only) {
                address no_path = combine_clause_both(cur.path, sel.when.no);
                address yes_path = combine_clause_both(cur.path, sel.when.yes);
                ResolveFrame fno = ResolveFrame(0, 1, 0, 1, sel.no, no_path, address(), address(), 0u64, address());
                ResolveFrame fyes = ResolveFrame(0, 1, 0, 1, sel.yes, yes_path, address(), address(), 0u64, address());
                push_elem(stack, address_of(fno), size_of<ResolveFrame>());
                push_elem(stack, address_of(fyes), size_of<ResolveFrame>());
            } else {
                address cond = selected_cond(cur.value);
                let truth = condition_truth_in(cond, address_of(cur.path), possible);
                if (truth == PathTruth::Unknown) {
                    address box_mem = alloc_bytes(16u64);
                    unsafe_position<address>(box_mem) = address();
                    unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
                    address no_path = combine_clause_both(cur.path, sel.when.no);
                    address yes_path = combine_clause_both(cur.path, sel.when.yes);
                    ResolveFrame ffin = ResolveFrame(2, 0, 0, 0, cond, address(), cur.target_slot, address(), 0u64, box_mem);
                    ResolveFrame fno = ResolveFrame(0, 1, 0, 1, sel.no, no_path, unsafe_address(address_bits(box_mem) + 8u64), address(), 0u64, address());
                    ResolveFrame fyes = ResolveFrame(0, 1, 0, 1, sel.yes, yes_path, box_mem, address(), 0u64, address());
                    push_elem(stack, address_of(ffin), size_of<ResolveFrame>());
                    push_elem(stack, address_of(fno), size_of<ResolveFrame>());
                    push_elem(stack, address_of(fyes), size_of<ResolveFrame>());
                } else {
                    address next_node = truth == PathTruth::True ? sel.yes : sel.no;
                    ResolveFrame fnxt = ResolveFrame(0, cur.owns_path, 0, 0, next_node, cur.path, cur.target_slot, address(), 0u64, address());
                    push_elem(stack, address_of(fnxt), size_of<ResolveFrame>());
                    cur.owns_path = 0;
                }
            }
        } else if (is_origins(cur.value)) {
            address tree = origins_tree(cur.value);
            u64 ostride = origin_row_stride();
            if (unsafe_position<OrderedTree>(tree).count == 0u64) {
                if (probe_only) {
                    unsafe_position<u32>(found_slot) = 1;
                } else {
                    residency_drop(unsafe_position<address>(cur.target_slot), ops.drop);
                    unsafe_position<address>(cur.target_slot) = residency_unknown();
                }
            } else {
                FactCursor oc = ordered_tree_cursor(tree, ostride);
                while (true) {
                    address entry = ordered_tree_step(tree, ostride, address_of(oc), 0);
                    if (entry == address()) { break; }
                    let orig = unsafe_position<ResidencyOriginPayload>(entry);
                    if (orig.tag == 3) {
                        Rows key = empty_rows();
                        encode_output_raw(orig.output, address_of(key), buf_append_fn);
                        if (active_key_enter(active_tree, key.data, key.count) != 0) {
                            address src_val = resolve_output_source(orig.output, outputs_ctx);
                            if (src_val != address()) {
                                address sub_slot = probe_only ? address() : alloc_bytes(8u64);
                                if (sub_slot != address()) { unsafe_position<address>(sub_slot) = address(); }
                                clause_retain(cur.path);
                                ResolveFrame fin = ResolveFrame(1, 0, 1, 0, src_val, address(), cur.target_slot, key.data, key.count, sub_slot);
                                ResolveFrame go = ResolveFrame(0, 1, 0, 0, src_val, cur.path, sub_slot, address(), 0u64, address());
                                push_elem(stack, address_of(fin), size_of<ResolveFrame>());
                                push_elem(stack, address_of(go), size_of<ResolveFrame>());
                                key = empty_rows();
                            } else {
                                active_key_leave(active_tree, key.data, key.count);
                            }
                        }
                        buf_drop(key);
                    } else if (probe_only) {
                        unsafe_position<u32>(found_slot) = 1;
                        break;
                    } else if (orig.tag == 2) {
                        ResidencyInput inp = orig.input;
                        address acc = unsafe_position<address>(cur.target_slot);
                        merge_residency_owned(acc, residency_from_input(address_of(inp)), ops, possible);
                        unsafe_position<address>(cur.target_slot) = acc;
                    } else {
                        ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                            : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                        address acc = unsafe_position<address>(cur.target_slot);
                        merge_residency_owned(acc, residency_concrete(ot), ops, possible);
                        unsafe_position<address>(cur.target_slot) = acc;
                    }
                }
            }
        }
    }
    if (cur.owns_path != 0) { clause_release(cur.path); }
    unsafe_position<Rows>(stack_ptr) = stack;
    return true;
}

extern "C" u32 residency_resolve_source_active(address outputs_ctx, address value, address path, address result_slot,
    u32 check_root, ResidencyOutputOps ops,
    cfn<u32,address> possible,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,cfn<void,address,address,u64>> encode_output_raw,
    cfn<address,address,address> resolve_output_source) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(buf_append_fn)
    requires nonzero(encode_output_raw) requires nonzero(resolve_output_source) {
    if (value == address()) { return 0; }
    if (check_root != 0 && possible(path) == 0) { return 0; }
    OrderedTree active = empty_tree();
    u32 found = 0;
    Rows stack = empty_rows();
    ResolveFrame root = ResolveFrame(0, 0, 0, 0, value, unsafe_position<address>(path), result_slot, address(), 0u64, address());
    push_elem(stack, address_of(root), size_of<ResolveFrame>());
    while (step_resolve_active(address_of(stack), address_of(active), outputs_ctx, address_of(found),
        ops, possible, buf_append_fn, encode_output_raw, resolve_output_source)) {}
    if (stack.data != address()) { free_bytes(stack.data); }
    drop_byte_key_tree(address_of(active), false);
    return found;
}

// --- 6. residency_canonical_requirements & residency_project_loop_requirements ---

void map_input_parts(address src_input, address bindings, address dst_input,
    cfn<void,address,address,address> map_part) on cpu requires nonzero(map_part) {
    let src = unsafe_position<ResidencyInput>(src_input);
    Rows new_fields = empty_rows();
    u64 pi = 0u64;
    while (pi < src.fields.count) {
        address sp = unsafe_address(address_bits(src.fields.data) + pi * size_of<ResidencyPart>());
        ResidencyPart mp = unsafe_position<ResidencyPart>(sp);
        if (mp.tag == 2 && u32(mp.first) != 0) { map_part(bindings, sp, address_of(mp)); }
        residency_parts_push(address_of(new_fields), address_of(mp));
        pi += 1u64;
    }
    unsafe_position<ResidencyInput>(dst_input) = ResidencyInput(src.parameter, new_fields);
}

extern "C" u32 residency_canonical_requirements(address req_tree, address params_ctx, address out_req_tree,
    cfn<address,address,u64> scope_bindings,
    cfn<void,address> drop_bindings,
    cfn<void,address,address,address> map_part,
    cfn<address,address,address> project_guard_true,
    cfn<u32,address> possible,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(scope_bindings) requires nonzero(drop_bindings) requires nonzero(map_part)
    requires nonzero(project_guard_true) requires nonzero(possible) requires nonzero(overlaps) {
    u64 rstride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor rc = ordered_tree_cursor(req_tree, rstride);
    while (true) {
        address re = ordered_tree_step(req_tree, rstride, address_of(rc), 0);
        if (re == address()) { break; }
        let row = unsafe_position<RequirementPayload>(re);
        u64 depth = residency_input_depth(row.input.fields.data, row.input.fields.count);
        address bindings = scope_bindings(params_ctx, depth);
        ResidencyInput mapped_in = ResidencyInput(0u64, empty_rows());
        map_input_parts(re, bindings, address_of(mapped_in), map_part);
        address guards = unsafe_address(address_bits(re) + 40u64);
        ResidencyTarget rt = row.target == 1 ? ResidencyTarget::Cpu
            : (row.target == 2 ? ResidencyTarget::Gpu : ResidencyTarget::Compute);
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        u32 ok = 1;
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            address projected = project_guard_true(bindings, ge);
            ok = residency_requirements_admit(out_req_tree, address_of(mapped_in), rt, address_of(projected), possible, overlaps);
            clause_release(projected);
            if (ok == 0) { break; }
        }
        residency_input_drop(address_of(mapped_in));
        drop_bindings(bindings);
        if (ok == 0) { return 0; }
    }
    return 1;
}

extern "C" void residency_project_loop_requirements(address local_req_tree, address req_tree, address inverse_ctx,
    cfn<address,address,u64> scope_bindings,
    cfn<void,address> drop_bindings,
    cfn<void,address,address,address> map_part,
    cfn<void,address,address,address> project_guard_cond) on cpu
    requires nonzero(scope_bindings) requires nonzero(drop_bindings)
    requires nonzero(map_part) requires nonzero(project_guard_cond) {
    u64 rstride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor rc = ordered_tree_cursor(req_tree, rstride);
    while (true) {
        address re = ordered_tree_step(req_tree, rstride, address_of(rc), 0);
        if (re == address()) { break; }
        let row = unsafe_position<RequirementPayload>(re);
        u64 depth = residency_input_depth(row.input.fields.data, row.input.fields.count);
        address bindings = scope_bindings(inverse_ctx, depth);
        ResidencyInput mapped_in = ResidencyInput(0u64, empty_rows());
        map_input_parts(re, bindings, address_of(mapped_in), map_part);
        address guards = unsafe_address(address_bits(re) + 40u64);
        ResidencyTarget rt = row.target == 1 ? ResidencyTarget::Cpu
            : (row.target == 2 ? ResidencyTarget::Gpu : ResidencyTarget::Compute);
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            EvaluatedCondition projected = EvaluatedCondition(address(), address());
            project_guard_cond(bindings, ge, address_of(projected));
            residency_requirements_insert_guard(local_req_tree, address_of(mapped_in), rt, address_of(projected));
            clause_release(projected.no);
            clause_release(projected.yes);
        }
        residency_input_drop(address_of(mapped_in));
        drop_bindings(bindings);
    }
}

// --- 7. residency_run_query (full pure-B frame traversal + active key set + B266 formatting) ---

struct QueryStackFrame {
    address call;
    u32 owned_call;
    u32 pad;
    address key_data;
    u64 key_len;
    address required;
    address calls;
    u64 call_count;
    u64 next_child;
};

u32 consume_frame_requirements(address cur_call, address req_tree, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, ResidencyQueryHost host) on cpu
    requires nonzero(host.output.clone) requires nonzero(host.output.drop) requires nonzero(host.output.compare)
    requires nonzero(host.possible) requires nonzero(host.overlaps) requires nonzero(host.call_function_name)
    requires nonzero(host.argument_for_input) requires nonzero(host.project_guard)
    requires nonzero(host.encode_output_raw) requires nonzero(host.resolve_output_source)
    requires nonzero(host.format_part_path) requires nonzero(host.emit_diagnostic)
    requires nonzero(host.buf_append) {
    u64 rstride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor rc = ordered_tree_cursor(req_tree, rstride);
    while (true) {
        address re = ordered_tree_step(req_tree, rstride, address_of(rc), 0);
        if (re == address()) { break; }
        address guards = unsafe_address(address_bits(re) + 40u64);
        if (unsafe_position<OrderedTree>(guards).count == 0u64) { continue; }
        u32 has_arg = 0;
        address val = host.argument_for_input(cur_call, re, address_of(has_arg));
        if (has_arg == 0) { continue; }
        let row = unsafe_position<RequirementPayload>(re);
        ResidencyTarget rt = row.target == 1 ? ResidencyTarget::Cpu
            : (row.target == 2 ? ResidencyTarget::Gpu : ResidencyTarget::Compute);
        u32 ok = 1;
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            address path = host.project_guard(cur_call, re, ge);
            address ev = address();
            residency_resolve_source_active(outputs_ctx, val, address_of(path), address_of(ev), 1,
                host.output, host.possible, host.buf_append, host.encode_output_raw, host.resolve_output_source);
            ok = check_residency_query_value(required_out, ev, address_of(path), wanted, rt,
                deferred_slot, host.possible, host.overlaps);
            residency_drop(ev, host.output.drop);
            clause_release(path);
            if (ok == 0) { break; }
        }
        residency_drop(val, host.output.drop);
        if (ok == 0) {
            NameBytes fn_name = host.call_function_name(cur_call);
            Rows path_buf = empty_rows();
            host.format_part_path(re, address_of(path_buf), host.buf_append);
            NameBytes path_name = NameBytes(path_buf.data, path_buf.count);
            format_residency_parameter_diagnostic(fn_name, row.input.parameter + 1u64, path_name,
                u32(rt != ResidencyTarget::Cpu), diag_ctx, host.emit_diagnostic);
            buf_drop(path_buf);
            return 0;
        }
    }
    return 1;
}

extern "C" u32 residency_run_query(address root_call, address known_ctx, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, ResidencyQueryHost host) on cpu
    requires nonzero(host.output.clone) requires nonzero(host.output.drop) requires nonzero(host.output.compare)
    requires nonzero(host.possible) requires nonzero(host.overlaps) requires nonzero(host.lookup_contract)
    requires nonzero(host.call_function_name) requires nonzero(host.argument_for_input)
    requires nonzero(host.project_guard) requires nonzero(host.encode_output_raw)
    requires nonzero(host.resolve_output_source) requires nonzero(host.format_part_path)
    requires nonzero(host.emit_diagnostic) requires nonzero(host.project_child_call_path)
    requires nonzero(host.build_child_call) requires nonzero(host.drop_owned_call)
    requires nonzero(host.encode_root_key) requires nonzero(host.buf_append) {
    OrderedTree active = empty_tree();
    Rows root_key = empty_rows();
    host.encode_root_key(root_call, wanted, outputs_ctx, address_of(root_key), host.buf_append);
    active_key_enter(address_of(active), root_key.data, root_key.count);

    ContractView rc0 = host.lookup_contract(known_ctx, root_call);
    Rows frames = empty_rows();
    QueryStackFrame f0 = QueryStackFrame(root_call, 0, 0, root_key.data, root_key.count, rc0.required, rc0.calls, rc0.call_count, 0u64);
    push_elem(frames, address_of(f0), size_of<QueryStackFrame>());

    u32 ok = consume_frame_requirements(root_call, rc0.required, outputs_ctx, wanted, required_out, deferred_slot, diag_ctx, host);
    while (ok != 0 && frames.count != 0u64) {
        u64 top = frames.count - 1u64;
        address top_ptr = unsafe_address(address_bits(frames.data) + top * size_of<QueryStackFrame>());
        QueryStackFrame cur = unsafe_position<QueryStackFrame>(top_ptr);
        if (cur.next_child >= cur.call_count) {
            active_key_leave(address_of(active), cur.key_data, cur.key_len);
            if (cur.key_data != address()) { free_bytes(cur.key_data); }
            if (cur.owned_call != 0) { host.drop_owned_call(cur.call); }
            frames.count -= 1u64;
        } else {
            address declared_child = unsafe_address(address_bits(cur.calls) + cur.next_child * host.call_stride);
            cur.next_child += 1u64;
            unsafe_position<QueryStackFrame>(top_ptr) = cur;
            address child_path = host.project_child_call_path(cur.call, declared_child);
            if (host.possible(address_of(child_path)) == 0) {
                clause_release(child_path);
            } else {
                Rows ckey = empty_rows();
                address owned_child = host.build_child_call(cur.call, declared_child, address_of(child_path),
                    wanted, outputs_ctx, address_of(ckey), host.buf_append);
                if (active_key_enter(address_of(active), ckey.data, ckey.count) == 0) {
                    buf_drop(ckey);
                    host.drop_owned_call(owned_child);
                } else {
                    ContractView cc = host.lookup_contract(known_ctx, owned_child);
                    QueryStackFrame nf = QueryStackFrame(owned_child, 1, 0, ckey.data, ckey.count, cc.required, cc.calls, cc.call_count, 0u64);
                    push_elem(frames, address_of(nf), size_of<QueryStackFrame>());
                    ok = consume_frame_requirements(owned_child, cc.required, outputs_ctx, wanted, required_out, deferred_slot, diag_ctx, host);
                }
            }
        }
    }
    while (frames.count != 0u64) {
        frames.count -= 1u64;
        QueryStackFrame rem = unsafe_position<QueryStackFrame>(unsafe_address(address_bits(frames.data) + frames.count * size_of<QueryStackFrame>()));
        if (rem.key_data != address()) { free_bytes(rem.key_data); }
        if (rem.owned_call != 0) { host.drop_owned_call(rem.call); }
    }
    if (frames.data != address()) { free_bytes(frames.data); }
    drop_byte_key_tree(address_of(active), false);
    return ok;
}
