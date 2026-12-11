module bootstrap.residency_query;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_codec;
import bootstrap.fact_key;
import bootstrap.names;
import bootstrap.ownership_diagnostics;
import bootstrap.residency_input_store;
import bootstrap.residency_requirements;
import bootstrap.residency_store;
import bootstrap.residency_proof_map;
import bootstrap.residency_algebra;
import bootstrap.residency_analysis;
import bootstrap.residency_transform;
import bootstrap.residency_bind;
import bootstrap.residency_resolve;

ResidencyOutputOps host_output(address host_ptr) on cpu {
    return unsafe_position<ResidencyOutputOps>(host_ptr);
}
ProofMapOps host_proof(address host_ptr) on cpu {
    return unsafe_position<ProofMapOps>(unsafe_address(address_bits(host_ptr) + size_of<ResidencyOutputOps>()));
}
ResidencyCoreOps host_core(address host_ptr) on cpu {
    return unsafe_position<ResidencyCoreOps>(unsafe_address(address_bits(host_ptr)
        + size_of<ResidencyOutputOps>() + size_of<ProofMapOps>()));
}
ResidencyProofOps host_proofs(address host_ptr) on cpu {
    return unsafe_position<ResidencyProofOps>(unsafe_address(address_bits(host_ptr)
        + size_of<ResidencyOutputOps>() + size_of<ProofMapOps>() + size_of<ResidencyCoreOps>()));
}
ResidencyCondOps host_conds(address host_ptr) on cpu {
    return unsafe_position<ResidencyCondOps>(unsafe_address(address_bits(host_ptr)
        + size_of<ResidencyOutputOps>() + size_of<ProofMapOps>() + size_of<ResidencyCoreOps>() + size_of<ResidencyProofOps>()));
}

OrderedTree empty_tree() on cpu { return OrderedTree(address(), 0u64, 0u64, 0u64); }
Rows empty_rows() on cpu { return Rows(address(), 0u64, 0u64); }
bool is_origins(address node) on cpu { return node != address() && unsafe_position<u32>(node) == 1; }
bool is_selected(address node) on cpu { return node != address() && unsafe_position<u32>(node) == 2; }
address origins_tree(address node) on cpu { return unsafe_address(address_bits(node) + 8u64); }
address selected_cond(address node) on cpu { return unsafe_address(address_bits(node) + 8u64); }

IdentityKey element_id_key(u64 index) on cpu {
    return IdentityKey(IdentityKind::ElementIndex, 0, index, 0u64, 0u64);
}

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

address make_empty_clause() on cpu {
    address empty_facts = alloc_bytes(size_of<OrderedTree>());
    unsafe_position<OrderedTree>(empty_facts) = empty_tree();
    address c = checked_clause_facts(empty_facts);
    free_bytes(empty_facts);
    return c;
}

address project_clause_guard(address src_clause, address bindings_map, address host_ptr) on cpu {
    let hcd = host_conds(host_ptr);
    if (hcd.projected_true == cfn<address,address,address>()) { return make_empty_clause(); }
    address cslot = alloc_bytes(16u64);
    clause_retain(src_clause);
    unsafe_position<address>(unsafe_address(address_bits(cslot) + 8u64)) = src_clause;
    address c_no = negate_graph(unsafe_address(address_bits(cslot) + 8u64));
    unsafe_position<address>(cslot) = c_no;
    address proj = hcd.projected_true(bindings_map, cslot);
    clause_release(c_no);
    clause_release(src_clause);
    free_bytes(cslot);
    return proj;
}

void buf_drop(inout Rows buf) on cpu {
    if (buf.data != address()) { free_bytes(buf.data); }
    buf = empty_rows();
}

void buf_write_u8(address buf_ptr, u8 v) on cpu { u8 tmp = v; residency_buf_append(buf_ptr, address_of(tmp), 1u64); }
void buf_write_u32(address buf_ptr, u32 v) on cpu { u32 tmp = v; residency_buf_append(buf_ptr, address_of(tmp), 4u64); }
void buf_write_u64(address buf_ptr, u64 v) on cpu { u64 tmp = v; residency_buf_append(buf_ptr, address_of(tmp), 8u64); }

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

struct ByteKeyRow { address data; u64 len; u64 value; };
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
    if (place.entry != address()) { unsafe_position<ByteKeyRow>(place.entry).value = 0u64; }
}

// --- 4. Query Value Key & Query Call Key ---

struct KeyWalkFrame { address value; address path; u32 owned; u32 pad; };

void encode_leaf_group_b(address orig_tree, address cur_path, address wanted, address outputs_ctx,
    address terms_tree, address host_ptr, address env_ptr) on cpu {
    let hcd = host_conds(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr); if (hcd.buf_append == cfn<void,address,address,u64>() || env.encode_canonical_output_key == cfn<void,address,address,address,address,address>()) { return; }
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
                residency_input_write(address_of(inp), item_ptr, hcd.buf_append);
            } else {
                buf_write_u8(item_ptr, u8(0));
            }
        } else if (orig.tag == 3) {
            env.encode_canonical_output_key(orig.output, outputs_ctx, item_ptr, host_ptr, env_ptr);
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

extern "C" void residency_encode_query_value_key(address value, address wanted, address outputs_ctx, address out_buf,
    address host_ptr, address env_ptr) on cpu {
    let hcd = host_conds(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr); if (hcd.buf_append == cfn<void,address,address,u64>() || env.encode_canonical_output_key == cfn<void,address,address,address,address,address>()) { return; }
    address terms_ptr = alloc_bytes(size_of<OrderedTree>());
    unsafe_position<OrderedTree>(terms_ptr) = empty_tree();
    if (value != address()) {
        address empty_clause = make_empty_clause();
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
                encode_leaf_group_b(origins_tree(cur.value), cur.path, wanted, outputs_ctx, terms_ptr, host_ptr, env_ptr);
            }
            if (cur.owned != 0) { clause_release(cur.path); }
        }
        if (stack.data != address()) { free_bytes(stack.data); }
    }
    address scratch = alloc_bytes(16u64);
    buf_write_u64(out_buf, unsafe_position<OrderedTree>(terms_ptr).count);
    u64 bstride = byte_key_stride();
    FactCursor tc = ordered_tree_cursor(terms_ptr, bstride);
    while (true) {
        address te = ordered_tree_step(terms_ptr, bstride, address_of(tc), 0);
        if (te == address()) { break; }
        let row = unsafe_position<ByteKeyRow>(te);
        residency_buf_append(out_buf, row.data, row.len);
        address yes_c = unsafe_address(row.value);
        unsafe_position<address>(unsafe_address(address_bits(scratch) + 8u64)) = yes_c;
        address no_c = negate_graph(unsafe_address(address_bits(scratch) + 8u64));
        unsafe_position<address>(scratch) = no_c;
        write_proof_condition(scratch, out_buf, hcd.buf_append);
        clause_release(no_c);
    }
    free_bytes(scratch);
    drop_byte_key_tree(terms_ptr, true);
    free_bytes(terms_ptr);
}

extern "C" void residency_encode_query_call_key(address call_ptr, address wanted, address outputs_ctx, address out_buf,
    address host_ptr, address env_ptr, address tfs_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr); if (tfs.encode_value_key == cfn<void,address,address,address,address,address,address>()) { return; }
    let hc = host_core(host_ptr);
    let hcd = host_conds(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (hc.shared_args_tree == cfn<address,address>() || hcd.buf_append == cfn<void,address,address,u64>()
        || env.string_bytes == cfn<NameBytes,address>()
        || env.encode_query_bindings == cfn<void,address,address,address>()) { return; }
    NameBytes fn_name = env.string_bytes(call_ptr);
    buf_write_u64(out_buf, fn_name.length);
    residency_buf_append(out_buf, fn_name.bytes, fn_name.length);
    env.encode_query_bindings(unsafe_address(address_bits(call_ptr) + 32u64), out_buf, host_ptr);
    address atree = hc.shared_args_tree(unsafe_address(address_bits(call_ptr) + 24u64));
    buf_write_u64(out_buf, unsafe_position<OrderedTree>(atree).count);
    u64 astride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(atree, astride);
    while (true) {
        address ae = ordered_tree_step(atree, astride, address_of(ac), 0);
        if (ae == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(ae);
        residency_input_write(ae, out_buf, hcd.buf_append);
        tfs.encode_value_key(row.value, wanted, outputs_ctx, out_buf, host_ptr, env_ptr);
    }
}

// --- 7. Canonical Requirements, Loop Projection, Call Projection ---

void map_input_at_call(address src_input, address bindings_map, address dst_input, address host_ptr) on cpu {
    let hpr = host_proofs(host_ptr);
    if (hpr.part_bind == cfn<void,address,address,u32,address>()) { return; }
    let src = unsafe_position<ResidencyInput>(src_input);
    Rows new_fields = empty_rows();
    u64 pi = 0u64;
    while (pi < src.fields.count) {
        address sp = unsafe_address(address_bits(src.fields.data) + pi * size_of<ResidencyPart>());
        ResidencyPart mp = unsafe_position<ResidencyPart>(sp);
        if (mp.tag == 2 && u32(mp.first) != 0) { hpr.part_bind(bindings_map, sp, 0, address_of(mp)); }
        residency_parts_push(address_of(new_fields), address_of(mp));
        pi += 1u64;
    }
    unsafe_position<ResidencyInput>(dst_input) = ResidencyInput(src.parameter, new_fields);
}

extern "C" u32 residency_canonical_requirements_v2(address req_tree, address params_map,
    address out_req_tree, address host_ptr, address tfs_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (tfs.scoped_indices == cfn<void,address,u64,address,address>()) { return 0; }
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hcd = host_conds(host_ptr);
    if (hp.drop == cfn<void,address>() || hc.possible == cfn<u32,address>()
        || hc.overlaps == cfn<u32,address>() || hcd.projected_true == cfn<address,address,address>()) { return 0; }
    u64 rstride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor rc = ordered_tree_cursor(req_tree, rstride);
    while (true) {
        address re = ordered_tree_step(req_tree, rstride, address_of(rc), 0);
        if (re == address()) { break; }
        let row = unsafe_position<RequirementPayload>(re);
        u64 depth = residency_input_depth(row.input.fields.data, row.input.fields.count);
        OrderedTree bindings = empty_tree();
        tfs.scoped_indices(params_map, depth, host_ptr, address_of(bindings));
        ResidencyInput mapped_in = ResidencyInput(0u64, empty_rows());
        map_input_at_call(re, address_of(bindings), address_of(mapped_in), host_ptr);
        address guards = unsafe_address(address_bits(re) + 40u64);
        ResidencyTarget rt = row.target == 1 ? ResidencyTarget::Cpu
            : (row.target == 2 ? ResidencyTarget::Gpu : ResidencyTarget::Compute);
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        u32 ok = 1;
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            address projected = hcd.projected_true(address_of(bindings), ge);
            ok = residency_requirements_admit(out_req_tree, address_of(mapped_in), rt, address_of(projected), hc.possible, hc.overlaps);
            clause_release(projected);
            if (ok == 0) { break; }
        }
        residency_input_drop(address_of(mapped_in));
        proof_map_drop(address_of(bindings), hp.drop);
        if (ok == 0) { return 0; }
    }
    return 1;
}

extern "C" void residency_project_loop_reqs_v2(address local_req_tree, address req_tree, address inverse_map, address host_ptr, address tfs_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (tfs.scoped_indices == cfn<void,address,u64,address,address>()) { return; }
    let hp = host_proof(host_ptr);
    let hcd = host_conds(host_ptr);
    if (hp.drop == cfn<void,address>() || hcd.guard_at_call == cfn<void,address,address,address>()) { return; }
    u64 rstride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor rc = ordered_tree_cursor(req_tree, rstride);
    while (true) {
        address re = ordered_tree_step(req_tree, rstride, address_of(rc), 0);
        if (re == address()) { break; }
        let row = unsafe_position<RequirementPayload>(re);
        u64 depth = residency_input_depth(row.input.fields.data, row.input.fields.count);
        OrderedTree bindings = empty_tree();
        tfs.scoped_indices(inverse_map, depth, host_ptr, address_of(bindings));
        ResidencyInput mapped_in = ResidencyInput(0u64, empty_rows());
        map_input_at_call(re, address_of(bindings), address_of(mapped_in), host_ptr);
        address guards = unsafe_address(address_bits(re) + 40u64);
        ResidencyTarget rt = row.target == 1 ? ResidencyTarget::Cpu
            : (row.target == 2 ? ResidencyTarget::Gpu : ResidencyTarget::Compute);
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            EvaluatedCondition projected = EvaluatedCondition(address(), address());
            hcd.guard_at_call(address_of(bindings), ge, address_of(projected));
            residency_requirements_insert_guard(local_req_tree, address_of(mapped_in), rt, address_of(projected));
            clause_release(projected.no);
            clause_release(projected.yes);
        }
        residency_input_drop(address_of(mapped_in));
        proof_map_drop(address_of(bindings), hp.drop);
    }
}

extern "C" void residency_project_call_v2(address src_call, address params_map, address dst_call,
    address host_ptr, address env_ptr, address tfs_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (tfs.scoped_indices == cfn<void,address,u64,address,address>() || tfs.at_call == cfn<address,address,address,address>()) { return; }
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (ho.drop == cfn<void,address>() || hp.drop == cfn<void,address>()
        || hc.shared_args_tree == cfn<address,address>() || hc.wrap_shared_args == cfn<void,address,address>()
        || hpr.at_call == cfn<void,address,address,address>() || env.string_clone == cfn<void,address,address>()) { return; }
    env.string_clone(src_call, dst_call);
    OrderedTree new_args = empty_tree();
    address atree = hc.shared_args_tree(unsafe_address(address_bits(src_call) + 24u64));
    u64 astride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(atree, astride);
    while (true) {
        address ae = ordered_tree_step(atree, astride, address_of(ac), 0);
        if (ae == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(ae);
        u64 d = residency_input_depth(row.key.fields.data, row.key.fields.count);
        OrderedTree scoped = empty_tree();
        tfs.scoped_indices(params_map, d, host_ptr, address_of(scoped));
        address mv = tfs.at_call(row.value, address_of(scoped), host_ptr);
        proof_map_drop(address_of(scoped), hp.drop);
        residency_arguments_insert(address_of(new_args), ae, mv, ho);
    }
    hc.wrap_shared_args(address_of(new_args), unsafe_address(address_bits(dst_call) + 24u64));
    OrderedTree new_bindings = empty_tree();
    address src_bind = unsafe_address(address_bits(src_call) + 32u64);
    address tmp = alloc_bytes(hp.size);
    u64 pstride = proof_map_row_stride();
    FactCursor bc = ordered_tree_cursor(src_bind, pstride);
    while (true) {
        address be = ordered_tree_step(src_bind, pstride, address_of(bc), 0);
        if (be == address()) { break; }
        hpr.at_call(unsafe_position<ProofMapRow>(be).value, params_map, tmp);
        proof_map_insert_move(address_of(new_bindings), be, tmp, hp);
    }
    free_bytes(tmp);
    unsafe_position<OrderedTree>(unsafe_address(address_bits(dst_call) + 32u64)) = new_bindings;
    address src_path = unsafe_position<address>(unsafe_address(address_bits(src_call) + 64u64));
    unsafe_position<address>(unsafe_address(address_bits(dst_call) + 64u64)) = project_clause_guard(src_path, params_map, host_ptr);
}

// --- 8. residency_run_query_v2 & residency_check_loops_v2 ---

void drop_owned_call_b(address call_ptr, address host_ptr, address env_ptr) on cpu {
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (env.string_drop != cfn<void,address>()) { env.string_drop(call_ptr); }
    if (hc.drop_shared_args != cfn<void,address>()) { hc.drop_shared_args(unsafe_address(address_bits(call_ptr) + 24u64)); }
    if (hp.drop != cfn<void,address>()) { proof_map_drop(unsafe_address(address_bits(call_ptr) + 32u64), hp.drop); }
    clause_release(unsafe_position<address>(unsafe_address(address_bits(call_ptr) + 64u64)));
    free_bytes(call_ptr);
}

struct QueryStackFrame {
    address call; u32 owned_call; u32 pad;
    address key_data; u64 key_len;
    address required; address calls; u64 call_count; u64 next_child;
};

void emit_req_b266_diag(address cur_call, address req_row, u64 param_idx, u32 is_gpu,
    address diag_ctx, address host_ptr, address env_ptr) on cpu {
    let hcd = host_conds(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (hcd.buf_append == cfn<void,address,address,u64>() || env.string_bytes == cfn<NameBytes,address>()
        || env.format_part_path == cfn<void,address,address,cfn<void,address,address,u64>>()
        || env.emit_diagnostic == cfn<void,address,u32,NameBytes>()) { return; }
    NameBytes fn_name = env.string_bytes(cur_call);
    address pbuf_ptr = alloc_bytes(size_of<Rows>());
    unsafe_position<Rows>(pbuf_ptr) = empty_rows();
    env.format_part_path(req_row, pbuf_ptr, hcd.buf_append);
    Rows path_buf = unsafe_position<Rows>(pbuf_ptr);
    free_bytes(pbuf_ptr);
    format_residency_parameter_diagnostic(fn_name, param_idx,
        NameBytes(path_buf.data, path_buf.count), is_gpu, diag_ctx, env.emit_diagnostic);
    buf_drop(path_buf);
}

address prepare_req_arg(address call_args, address req_row, address scoped_ptr, address host_ptr,
    address env_ptr, address tfs_ptr, address has_arg_out) on cpu {
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (hp.drop == cfn<void,address>() || hpr.at_call == cfn<void,address,address,address>()
        || env.argument_value == cfn<address,address,address,address,address,address>()
        || tfs.path_selection == cfn<void,address,u64,address,address>()) {
        unsafe_position<u32>(has_arg_out) = 0;
        return address();
    }
    let row = unsafe_position<RequirementPayload>(req_row);
    OrderedTree raw_sel = empty_tree();
    tfs.path_selection(row.input.fields.data, row.input.fields.count, host_ptr, address_of(raw_sel));
    OrderedTree mapped_sel = empty_tree();
    address tmp_proof = alloc_bytes(hp.size);
    u64 pstride = proof_map_row_stride();
    FactCursor sc = ordered_tree_cursor(address_of(raw_sel), pstride);
    while (true) {
        address se = ordered_tree_step(address_of(raw_sel), pstride, address_of(sc), 0);
        if (se == address()) { break; }
        hpr.at_call(unsafe_position<ProofMapRow>(se).value, scoped_ptr, tmp_proof);
        proof_map_insert_move(address_of(mapped_sel), se, tmp_proof, hp);
    }
    free_bytes(tmp_proof);
    proof_map_drop(address_of(raw_sel), hp.drop);
    address val = env.argument_value(call_args, req_row, address_of(mapped_sel), host_ptr, has_arg_out);
    proof_map_drop(address_of(mapped_sel), hp.drop);
    return val;
}

u32 check_req_guards(address guards, address val, address call_path, address scoped_ptr,
    address outputs_ctx, address wanted, ResidencyTarget rt, address required_out, address deferred_slot,
    address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    let hcd = host_conds(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (ho.drop == cfn<void,address>() || hc.possible == cfn<u32,address>() || hc.overlaps == cfn<u32,address>()
        || hcd.projected_true == cfn<address,address,address>()
        || env.resolve_source_active == cfn<u32,address,address,address,address,u32,address,address>()) { return 0; }
    u64 gstride = guard_row_stride();
    FactCursor gc = ordered_tree_cursor(guards, gstride);
    while (true) {
        address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
        if (ge == address()) { break; }
        address proj = hcd.projected_true(scoped_ptr, ge);
        address path = combine_clause_both(call_path, proj);
        clause_release(proj);
        address ev = address();
        env.resolve_source_active(outputs_ctx, val, address_of(path), address_of(ev), 1, host_ptr, env_ptr);
        u32 ok = check_residency_query_value(required_out, ev, address_of(path), wanted, rt,
            deferred_slot, hc.possible, hc.overlaps);
        residency_drop(ev, ho.drop);
        clause_release(path);
        if (ok == 0) { return 0; }
    }
    return 1;
}

extern "C" u32 residency_consume_frame_reqs(address cur_call, address req_tree, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, address host_ptr, address env_ptr, address tfs_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (ho.drop == cfn<void,address>() || hp.drop == cfn<void,address>()
        || hc.shared_args_tree == cfn<address,address>()
        || tfs.scoped_indices == cfn<void,address,u64,address,address>()) { return 0; }
    address call_args = hc.shared_args_tree(unsafe_address(address_bits(cur_call) + 24u64));
    address call_bindings = unsafe_address(address_bits(cur_call) + 32u64);
    address call_path = unsafe_position<address>(unsafe_address(address_bits(cur_call) + 64u64));
    u64 rstride = requirement_row_stride();
    FactCursor rc = ordered_tree_cursor(req_tree, rstride);
    while (true) {
        address re = ordered_tree_step(req_tree, rstride, address_of(rc), 0);
        if (re == address()) { break; }
        address guards = unsafe_address(address_bits(re) + 40u64);
        if (unsafe_position<OrderedTree>(guards).count == 0u64) { continue; }
        let row = unsafe_position<RequirementPayload>(re);
        u64 depth = residency_input_depth(row.input.fields.data, row.input.fields.count);
        OrderedTree scoped = empty_tree();
        tfs.scoped_indices(call_bindings, depth, host_ptr, address_of(scoped));
        u32 has_arg = 0;
        address val = prepare_req_arg(call_args, re, address_of(scoped), host_ptr, env_ptr, tfs_ptr, address_of(has_arg));
        if (has_arg == 0) {
            proof_map_drop(address_of(scoped), hp.drop);
            continue;
        }
        ResidencyTarget rt = row.target == 1 ? ResidencyTarget::Cpu
            : (row.target == 2 ? ResidencyTarget::Gpu : ResidencyTarget::Compute);
        u32 ok = check_req_guards(guards, val, call_path, address_of(scoped), outputs_ctx, wanted, rt,
            required_out, deferred_slot, host_ptr, env_ptr);
        residency_drop(val, ho.drop);
        proof_map_drop(address_of(scoped), hp.drop);
        if (ok == 0) {
            emit_req_b266_diag(cur_call, re, row.input.parameter + 1u64, u32(rt != ResidencyTarget::Cpu),
                diag_ctx, host_ptr, env_ptr);
            return 0;
        }
    }
    return 1;
}
extern "C" address residency_build_child_call(address parent_call, address declared_child, address child_path,
    address outputs_ctx, address host_ptr, address env_ptr) on cpu {
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (hp.drop == cfn<void,address>() || hc.shared_args_tree == cfn<address,address>()
        || hc.wrap_shared_args == cfn<void,address,address>()
        || hpr.at_call == cfn<void,address,address,address>()
        || env.string_clone == cfn<void,address,address>() || env.bind_arguments == cfn<void,address,address,address,address,address,address,address>()) { return address(); }
    address owned = alloc_bytes(env.call_size);
    env.string_clone(declared_child, owned);
    OrderedTree child_args = empty_tree();
    env.bind_arguments(
        hc.shared_args_tree(unsafe_address(address_bits(declared_child) + 24u64)),
        hc.shared_args_tree(unsafe_address(address_bits(parent_call) + 24u64)),
        unsafe_address(address_bits(parent_call) + 32u64),
        outputs_ctx, address_of(child_args), host_ptr, env_ptr);
    hc.wrap_shared_args(address_of(child_args), unsafe_address(address_bits(owned) + 24u64));
    OrderedTree child_bindings = empty_tree();
    address decl_bind = unsafe_address(address_bits(declared_child) + 32u64);
    address parent_bind = unsafe_address(address_bits(parent_call) + 32u64);
    address tmp = alloc_bytes(hp.size);
    u64 pstride = proof_map_row_stride();
    FactCursor bc = ordered_tree_cursor(decl_bind, pstride);
    while (true) {
        address be = ordered_tree_step(decl_bind, pstride, address_of(bc), 0);
        if (be == address()) { break; }
        hpr.at_call(unsafe_position<ProofMapRow>(be).value, parent_bind, tmp);
        proof_map_insert_move(address_of(child_bindings), be, tmp, hp);
    }
    free_bytes(tmp);
    unsafe_position<OrderedTree>(unsafe_address(address_bits(owned) + 32u64)) = child_bindings;
    unsafe_position<address>(unsafe_address(address_bits(owned) + 64u64)) = child_path;
    return owned;
}

u32 call_possible(address host_ptr, address clause_ptr) on cpu {
    let hc = host_core(host_ptr);
    return hc.possible != cfn<u32,address>() ? hc.possible(clause_ptr) : 0;
}
ContractView call_lookup_contract(address env_ptr, address known_ctx, address call_ptr) on cpu {
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (env.lookup_contract == cfn<ContractView,address,NameBytes>() || env.string_bytes == cfn<NameBytes,address>()) {
        return ContractView(address(), address(), 0u64);
    }
    return env.lookup_contract(known_ctx, env.string_bytes(call_ptr));
}
void call_encode_key(address tfs_ptr, address call_ptr, address wanted, address outputs_ctx,
    address key_ptr, address host_ptr, address env_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (tfs.encode_call_key != cfn<void,address,address,address,address,address,address,address>()) {
        tfs.encode_call_key(call_ptr, wanted, outputs_ctx, key_ptr, host_ptr, env_ptr, tfs_ptr);
    }
}
u32 call_consume_frame(address tfs_ptr, address call_ptr, address req_tree, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, address host_ptr, address env_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    return tfs.consume_frame != cfn<u32,address,address,address,address,address,address,address,address,address,address>()
        ? tfs.consume_frame(call_ptr, req_tree, outputs_ctx, wanted, required_out, deferred_slot, diag_ctx, host_ptr, env_ptr, tfs_ptr) : 0;
}
address call_build_child(address tfs_ptr, address parent, address decl, address path, address outputs_ctx,
    address host_ptr, address env_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    return tfs.build_child != cfn<address,address,address,address,address,address,address>()
        ? tfs.build_child(parent, decl, path, outputs_ctx, host_ptr, env_ptr) : address();
}
void call_resolve_active(address env_ptr, address outputs_ctx, address val, address path_ptr,
    address out_slot, address host_ptr) on cpu {
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (env.resolve_source_active != cfn<u32,address,address,address,address,u32,address,address>()) {
        env.resolve_source_active(outputs_ctx, val, path_ptr, out_slot, 1, host_ptr, env_ptr);
    }
}
void call_drop_residency(address host_ptr, address val) on cpu {
    let ho = host_output(host_ptr);
    if (ho.drop != cfn<void,address>()) { residency_drop(val, ho.drop); }
}
void call_drop_proof_map(address host_ptr, address map_ptr) on cpu {
    let hp = host_proof(host_ptr);
    if (hp.drop != cfn<void,address>()) { proof_map_drop(map_ptr, hp.drop); }
}
u32 call_check_loop_edge(address host_ptr, address local_req, address ev_a, address ev_b, address path_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    if (ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()
        || hc.overlaps == cfn<u32,address>()) { return 1; }
    return residency_check_loop_edge(local_req, ev_a, ev_b, path_ptr, ho, hc.possible, hc.overlaps);
}
u32 call_run_query(address tfs_ptr, address root_call, address known_ctx, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, address host_ptr, address env_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    return tfs.run_query != cfn<u32,address,address,address,address,address,address,address,address,address,address>()
        ? tfs.run_query(root_call, known_ctx, outputs_ctx, wanted, required_out, deferred_slot, diag_ctx, host_ptr, env_ptr, tfs_ptr) : 0;
}
void call_project_loop_reqs(address tfs_ptr, address local_req, address req_tree, address inverse_map, address host_ptr) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (tfs.project_loop_reqs != cfn<void,address,address,address,address,address>()) {
        tfs.project_loop_reqs(local_req, req_tree, inverse_map, host_ptr, tfs_ptr);
    }
}
void call_loop_input_bindings(address tfs_ptr, address params_map, address host_ptr, address out_map) on cpu {
    let tfs = unsafe_position<ResidencyTfFns>(tfs_ptr);
    if (tfs.loop_input_bindings != cfn<void,address,address,address>()) {
        tfs.loop_input_bindings(params_map, host_ptr, out_map);
    }
}

extern "C" u32 residency_run_query_v2(address root_call, address known_ctx, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, address host_ptr, address env_ptr,
    address tfs_ptr) on cpu {
    if (call_possible(host_ptr, unsafe_address(address_bits(root_call) + 64u64)) == 0) { return 1; }
    usize call_size = unsafe_position<ResidencyQueryEnv>(env_ptr).call_size;
    OrderedTree active = empty_tree();
    address rkey_ptr = alloc_bytes(size_of<Rows>());
    unsafe_position<Rows>(rkey_ptr) = empty_rows();
    call_encode_key(tfs_ptr, root_call, wanted, outputs_ctx, rkey_ptr, host_ptr, env_ptr);
    Rows root_key = unsafe_position<Rows>(rkey_ptr);
    free_bytes(rkey_ptr);
    active_key_enter(address_of(active), root_key.data, root_key.count);

    ContractView rc0 = call_lookup_contract(env_ptr, known_ctx, root_call);
    Rows frames = empty_rows();
    QueryStackFrame f0 = QueryStackFrame(root_call, 0, 0, root_key.data, root_key.count, rc0.required, rc0.calls, rc0.call_count, 0u64);
    push_elem(frames, address_of(f0), size_of<QueryStackFrame>());

    u32 ok = call_consume_frame(tfs_ptr, root_call, rc0.required, outputs_ctx, wanted, required_out, deferred_slot, diag_ctx, host_ptr, env_ptr);
    while (ok != 0 && frames.count != 0u64) {
        u64 top = frames.count - 1u64;
        address top_ptr = unsafe_address(address_bits(frames.data) + top * size_of<QueryStackFrame>());
        QueryStackFrame cur = unsafe_position<QueryStackFrame>(top_ptr);
        if (cur.next_child >= cur.call_count) {
            active_key_leave(address_of(active), cur.key_data, cur.key_len);
            if (cur.key_data != address()) { free_bytes(cur.key_data); }
            if (cur.owned_call != 0) { drop_owned_call_b(cur.call, host_ptr, env_ptr); }
            frames.count -= 1u64;
        } else {
            address declared_child = unsafe_address(address_bits(cur.calls) + cur.next_child * call_size);
            cur.next_child += 1u64;
            unsafe_position<QueryStackFrame>(top_ptr) = cur;
            address decl_path = unsafe_position<address>(unsafe_address(address_bits(declared_child) + 64u64));
            address proj = project_clause_guard(decl_path, unsafe_address(address_bits(cur.call) + 32u64), host_ptr);
            address child_path = combine_clause_both(unsafe_position<address>(unsafe_address(address_bits(cur.call) + 64u64)), proj);
            clause_release(proj);
            if (call_possible(host_ptr, address_of(child_path)) == 0) {
                clause_release(child_path);
            } else {
                address owned_child = call_build_child(tfs_ptr, cur.call, declared_child, child_path, outputs_ctx, host_ptr, env_ptr);
                address ckey_ptr = alloc_bytes(size_of<Rows>());
                unsafe_position<Rows>(ckey_ptr) = empty_rows();
                call_encode_key(tfs_ptr, owned_child, wanted, outputs_ctx, ckey_ptr, host_ptr, env_ptr);
                Rows ckey = unsafe_position<Rows>(ckey_ptr);
                free_bytes(ckey_ptr);
                if (active_key_enter(address_of(active), ckey.data, ckey.count) == 0) {
                    buf_drop(ckey);
                    drop_owned_call_b(owned_child, host_ptr, env_ptr);
                } else {
                    ContractView cc = call_lookup_contract(env_ptr, known_ctx, owned_child);
                    QueryStackFrame nf = QueryStackFrame(owned_child, 1, 0, ckey.data, ckey.count, cc.required, cc.calls, cc.call_count, 0u64);
                    push_elem(frames, address_of(nf), size_of<QueryStackFrame>());
                    ok = call_consume_frame(tfs_ptr, owned_child, cc.required, outputs_ctx, wanted, required_out, deferred_slot, diag_ctx, host_ptr, env_ptr);
                }
            }
        }
    }
    while (frames.count != 0u64) {
        frames.count -= 1u64;
        QueryStackFrame rem = unsafe_position<QueryStackFrame>(unsafe_address(address_bits(frames.data) + frames.count * size_of<QueryStackFrame>()));
        if (rem.key_data != address()) { free_bytes(rem.key_data); }
        if (rem.owned_call != 0) { drop_owned_call_b(rem.call, host_ptr, env_ptr); }
    }
    if (frames.data != address()) { free_bytes(frames.data); }
    drop_byte_key_tree(address_of(active), false);
    return ok;
}

address make_loop_root_call(NameBytes fn_name, u64 param_count, address params_map,
    address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (ho.drop == cfn<void,address>() || hp.drop == cfn<void,address>()
        || hc.wrap_shared_args == cfn<void,address,address>()
        || hpr.known_id == cfn<u32,address,address>() || hpr.identity_of == cfn<void,address,address>()
        || env.string_from_bytes == cfn<void,NameBytes,address>()) { return address(); }
    address call = alloc_bytes(env.call_size);
    env.string_from_bytes(fn_name, call);
    OrderedTree args = empty_tree();
    u64 p = 0u64;
    while (p < param_count) {
        ResidencyInput inp = ResidencyInput(p, empty_rows());
        address res = residency_from_input(address_of(inp));
        residency_arguments_insert(address_of(args), address_of(inp), res, ho);
        p += 1u64;
    }
    hc.wrap_shared_args(address_of(args), unsafe_address(address_bits(call) + 24u64));
    OrderedTree bindings = empty_tree();
    address id_buf = alloc_bytes(size_of<IdentityKey>());
    address tmp = alloc_bytes(hp.size);
    u64 pstride = proof_map_row_stride();
    FactCursor bc = ordered_tree_cursor(params_map, pstride);
    while (true) {
        address be = ordered_tree_step(params_map, pstride, address_of(bc), 0);
        if (be == address()) { break; }
        if (hpr.known_id(unsafe_position<ProofMapRow>(be).value, id_buf) != 0) {
            hpr.identity_of(id_buf, tmp);
            proof_map_insert_move(address_of(bindings), id_buf, tmp, hp);
        }
    }
    free_bytes(tmp);
    free_bytes(id_buf);
    unsafe_position<OrderedTree>(unsafe_address(address_bits(call) + 32u64)) = bindings;
    unsafe_position<address>(unsafe_address(address_bits(call) + 64u64)) = make_empty_clause();
    return call;
}

u32 collect_loop_edge_reqs(address edge, usize before_offset, usize after_offset, address empty_c_ptr,
    address root_call, address params_map, address outputs_ctx, address known_ctx,
    address local_req_ptr, address inverse_ptr, address host_ptr, address env_ptr,
    address diag_ctx, address tfs_ptr) on cpu {
    address before_val = unsafe_position<address>(unsafe_address(address_bits(edge) + before_offset));
    address after_val = unsafe_position<address>(unsafe_address(address_bits(edge) + after_offset));
    address ev_a = address();
    address ev_b = address();
    call_resolve_active(env_ptr, outputs_ctx, before_val, empty_c_ptr, address_of(ev_a), host_ptr);
    call_resolve_active(env_ptr, outputs_ctx, after_val, empty_c_ptr, address_of(ev_b), host_ptr);
    OrderedTree wanted_set = empty_tree();
    residency_collect_inputs_set(ev_a, address_of(wanted_set), 0);
    residency_collect_inputs_set(ev_b, address_of(wanted_set), 0);
    call_drop_residency(host_ptr, ev_a);
    call_drop_residency(host_ptr, ev_b);
    u64 istride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    u32 ok = 1;
    FactCursor wc = ordered_tree_cursor(address_of(wanted_set), istride);
    while (true) {
        address we = ordered_tree_step(address_of(wanted_set), istride, address_of(wc), 0);
        if (we == address()) { break; }
        ResidencyInput mapped = ResidencyInput(0u64, empty_rows());
        map_input_at_call(we, params_map, address_of(mapped), host_ptr);
        OrderedTree queried = empty_tree();
        u32 dummy_def = 0;
        ok = call_run_query(tfs_ptr, root_call, known_ctx, outputs_ctx, address_of(mapped),
            address_of(queried), address_of(dummy_def), diag_ctx, host_ptr, env_ptr);
        residency_input_drop(address_of(mapped));
        if (ok == 0) {
            residency_requirements_drop(address_of(queried));
            break;
        }
        call_project_loop_reqs(tfs_ptr, local_req_ptr, address_of(queried), inverse_ptr, host_ptr);
        residency_requirements_drop(address_of(queried));
    }
    residency_drop_input_set(address_of(wanted_set));
    return ok;
}

u32 verify_loop_edge(address edge, usize before_offset, usize after_offset, usize path_offset,
    address outputs_ctx, address local_req_ptr, address host_ptr, address env_ptr) on cpu {
    address before_val = unsafe_position<address>(unsafe_address(address_bits(edge) + before_offset));
    address after_val = unsafe_position<address>(unsafe_address(address_bits(edge) + after_offset));
    address path_ptr = unsafe_address(address_bits(edge) + path_offset);
    address ev_a = address();
    address ev_b = address();
    call_resolve_active(env_ptr, outputs_ctx, before_val, path_ptr, address_of(ev_a), host_ptr);
    call_resolve_active(env_ptr, outputs_ctx, after_val, path_ptr, address_of(ev_b), host_ptr);
    u32 ok = 1;
    if (ev_a != address() && ev_b != address()) {
        ok = call_check_loop_edge(host_ptr, local_req_ptr, ev_a, ev_b, path_ptr);
    }
    call_drop_residency(host_ptr, ev_a);
    call_drop_residency(host_ptr, ev_b);
    return ok;
}

extern "C" u32 residency_check_loops_v2(NameBytes fn_name, address uses, usize count, usize stride,
    usize payload_offset, usize before_offset, usize after_offset, usize path_offset,
    address req_tree, address params_map, address outputs_ctx, address known_ctx, u64 param_count,
    address host_ptr, address env_ptr, address diag_ctx, address out_failed_edge, address tfs_ptr) on cpu {
    usize first = count;
    usize index = 0u64;
    while (index < count) {
        if (unsafe_position<u32>(unsafe_address(address_bits(uses) + index * stride)) == 1) { first = index; break; }
        index += 1u64;
    }
    if (first == count) { return 0; }

    OrderedTree inverse = empty_tree();
    call_loop_input_bindings(tfs_ptr, params_map, host_ptr, address_of(inverse));
    OrderedTree local_req = empty_tree();
    call_project_loop_reqs(tfs_ptr, address_of(local_req), req_tree, address_of(inverse), host_ptr);
    address root_call = make_loop_root_call(fn_name, param_count, params_map, host_ptr, env_ptr);
    address empty_c = make_empty_clause();
    u32 status = 0;

    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1) {
            address edge = unsafe_address(address_bits(item) + payload_offset);
            if (collect_loop_edge_reqs(edge, before_offset, after_offset, address_of(empty_c),
                root_call, params_map, outputs_ctx, known_ctx, address_of(local_req), address_of(inverse),
                host_ptr, env_ptr, diag_ctx, tfs_ptr) == 0) {
                unsafe_position<address>(out_failed_edge) = edge;
                status = 1;
                break;
            }
        }
        index += 1u64;
    }

    if (status == 0) {
        index = first;
        while (index < count) {
            address item = unsafe_address(address_bits(uses) + index * stride);
            if (unsafe_position<u32>(item) == 1) {
                address edge = unsafe_address(address_bits(item) + payload_offset);
                if (verify_loop_edge(edge, before_offset, after_offset, path_offset,
                    outputs_ctx, address_of(local_req), host_ptr, env_ptr) == 0) {
                    unsafe_position<address>(out_failed_edge) = edge;
                    status = 2;
                    break;
                }
            }
            index += 1u64;
        }
    }

    clause_release(empty_c);
    if (root_call != address()) { drop_owned_call_b(root_call, host_ptr, env_ptr); }
    residency_requirements_drop(address_of(local_req));
    call_drop_proof_map(host_ptr, address_of(inverse));
    return status;
}