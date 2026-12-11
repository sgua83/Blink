module bootstrap.residency_resolve;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_codec;
import bootstrap.fact_key;
import bootstrap.names;
import bootstrap.residency_input_store;
import bootstrap.residency_requirements;
import bootstrap.residency_store;
import bootstrap.residency_proof_map;
import bootstrap.residency_algebra;
import bootstrap.residency_analysis;
import bootstrap.residency_transform;
import bootstrap.residency_bind;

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

struct OutputPending { address orig_output; address parent_bindings; address dst_node; OrderedTree new_args; };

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


extern "C" void residency_encode_canonical_output_key(address output_ptr, address outputs_ctx, address out_buf,
    address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr); if (ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>() || env.output_source == cfn<address,address,address,address,address>() || env.encode_output_raw == cfn<void,address,address,address>()) { return; }
    OrderedTree visited = empty_tree();
    address cur_output = output_ptr;
    address owned_buf = address();
    while (true) {
        address key_ptr = alloc_bytes(size_of<Rows>());
        unsafe_position<Rows>(key_ptr) = empty_rows();
        env.encode_output_raw(cur_output, key_ptr, host_ptr);
        Rows key = unsafe_position<Rows>(key_ptr);
        free_bytes(key_ptr);
        OrderedPlace place = seek_byte_key(address_of(visited), key.data, key.count);
        if (place.entry != address()) {
            residency_buf_append(out_buf, key.data, key.count);
            buf_drop(key);
            break;
        }
        address source = env.output_source(cur_output, outputs_ctx, host_ptr, env_ptr);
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
            residency_drop(source, ho.drop);
            residency_buf_append(out_buf, key.data, key.count);
            buf_drop(key);
            break;
        }
        insert_byte_key_copy(address_of(visited), place, key.data, key.count, 0u64);
        buf_drop(key);
        address next_owned = alloc_bytes(ho.size);
        ho.clone(next_out, next_owned);
        residency_drop(source, ho.drop);
        if (owned_buf != address()) { ho.drop(owned_buf); free_bytes(owned_buf); }
        owned_buf = next_owned;
        cur_output = owned_buf;
    }
    if (owned_buf != address()) { ho.drop(owned_buf); free_bytes(owned_buf); }
    drop_byte_key_tree(address_of(visited), false);
}


// --- 5. Iterative residency_resolve_source_active_v2 ---

struct ResolveFrame {
    u32 stage; u32 owns_path; u32 owns_value; u32 check_path;
    address value; address path; address target_slot;
    address key_data; u64 key_len; address sub_slot;
};

bool step_resolve_active_v2(address stack_ptr, address active_tree, address outputs_ctx,
    address found_slot, address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()
        || env.output_source == cfn<address,address,address,address,address>()
        || env.encode_output_raw == cfn<void,address,address,address>()) { return false; }
    Rows stack = unsafe_position<Rows>(stack_ptr);
    if (stack.count == 0u64) { return false; }
    stack.count -= 1u64;
    ResolveFrame cur = unsafe_position<ResolveFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<ResolveFrame>()));
    if (cur.stage == 2) {
        address yes_v = unsafe_position<address>(cur.sub_slot);
        address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.sub_slot) + 8u64));
        if (yes_v != address() && no_v != address()) {
            unsafe_position<address>(cur.target_slot) = build_residency_conditional(cur.value, yes_v, no_v, ho, hc.possible);
            residency_drop(no_v, ho.drop);
            residency_drop(yes_v, ho.drop);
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
                merge_residency_owned(acc, proj, ho, hc.possible);
                unsafe_position<address>(cur.target_slot) = acc;
            } else {
                residency_drop(proj, ho.drop);
            }
            free_bytes(cur.sub_slot);
        }
        if (cur.owns_value != 0) { residency_drop(cur.value, ho.drop); }
        unsafe_position<Rows>(stack_ptr) = stack;
        return true;
    }
    bool probe_only = cur.target_slot == address();
    bool skip = probe_only && unsafe_position<u32>(found_slot) != 0;
    if (!skip && (cur.check_path == 0 || hc.possible(address_of(cur.path)) != 0)) {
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
                let truth = condition_truth_in(cond, address_of(cur.path), hc.possible);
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
                    residency_drop(unsafe_position<address>(cur.target_slot), ho.drop);
                    unsafe_position<address>(cur.target_slot) = residency_unknown();
                }
            } else {
                FactCursor oc = ordered_tree_cursor(tree, ostride);
                while (true) {
                    address entry = ordered_tree_step(tree, ostride, address_of(oc), 0);
                    if (entry == address()) { break; }
                    let orig = unsafe_position<ResidencyOriginPayload>(entry);
                    if (orig.tag == 3) {
                        address key_ptr = alloc_bytes(size_of<Rows>());
                        unsafe_position<Rows>(key_ptr) = empty_rows();
                        env.encode_output_raw(orig.output, key_ptr, host_ptr);
                        Rows key = unsafe_position<Rows>(key_ptr);
                        free_bytes(key_ptr);
                        if (active_key_enter(active_tree, key.data, key.count) != 0) {
                            address src_val = env.output_source(orig.output, outputs_ctx, host_ptr, env_ptr);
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
                        merge_residency_owned(acc, residency_from_input(address_of(inp)), ho, hc.possible);
                        unsafe_position<address>(cur.target_slot) = acc;
                    } else {
                        ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                            : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                        address acc = unsafe_position<address>(cur.target_slot);
                        merge_residency_owned(acc, residency_concrete(ot), ho, hc.possible);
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

extern "C" u32 residency_resolve_source_active_v2(address outputs_ctx, address value, address path,
    address result_slot, u32 check_root, address host_ptr, address env_ptr) on cpu {
    let hc = host_core(host_ptr);
    if (value == address() || hc.possible == cfn<u32,address>()) { return 0; }
    if (check_root != 0 && hc.possible(path) == 0) { return 0; }
    OrderedTree active = empty_tree();
    u32 found = 0;
    Rows stack = empty_rows();
    ResolveFrame root = ResolveFrame(0, 0, 0, 0, value, unsafe_position<address>(path), result_slot, address(), 0u64, address());
    push_elem(stack, address_of(root), size_of<ResolveFrame>());
    while (step_resolve_active_v2(address_of(stack), address_of(active), outputs_ctx, address_of(found), host_ptr, env_ptr)) {}
    if (stack.data != address()) { free_bytes(stack.data); }
    drop_byte_key_tree(address_of(active), false);
    return found;
}

// --- 6. Pure-B bind_arguments_v2 ---

void insert_input_set(address set_tree, address inp_ptr) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(set_tree);
    u64 stride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 cur = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (cur != 0u64) {
        u64 cell = base + (cur - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = residency_input_compare(inp_ptr, entry);
        if (order == i32(0)) { return; }
        parent = cur;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        cur = order < i32(0) ? links.left : links.right;
    }
    address dst = ordered_tree_insert_slot(set_tree, stride, parent, order);
    residency_input_clone(inp_ptr, dst);
}

extern "C" void residency_drop_input_set(address set_tree) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    FactCursor c = ordered_tree_cursor(set_tree, stride);
    while (true) {
        address e = ordered_tree_step(set_tree, stride, address_of(c), 0);
        if (e == address()) { break; }
        residency_input_drop(e);
    }
    fact_tree_clear(set_tree);
}

extern "C" void residency_collect_inputs_set(address value, address set_tree, u32 family_only) on cpu {
    if (value == address()) { return; }
    Rows stack = empty_rows();
    address r = value;
    push_elem(stack, address_of(r), 8u64);
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * 8u64));
        if (is_selected(cur)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            if (sel.no != address()) { address p = sel.no; push_elem(stack, address_of(p), 8u64); }
            if (sel.yes != address()) { address p = sel.yes; push_elem(stack, address_of(p), 8u64); }
        } else if (is_origins(cur)) {
            address tree = origins_tree(cur);
            FactCursor oc = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 2) {
                    if (family_only != 0) {
                        Rows fam_f = empty_rows();
                        residency_parts_project(orig.input.fields.data, orig.input.fields.count,
                            ResidencyInputMode::Family, 0u64, address_of(fam_f));
                        ResidencyInput fam = ResidencyInput(orig.input.parameter, fam_f);
                        insert_input_set(set_tree, address_of(fam));
                        residency_input_drop(address_of(fam));
                    } else {
                        ResidencyInput inp = orig.input;
                        insert_input_set(set_tree, address_of(inp));
                    }
                }
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}


address resolve_bound_b(address value, address actual, address outputs_ctx, address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr); if (ho.drop == cfn<void,address>() || env.resolve_source_active == cfn<u32,address,address,address,address,u32,address,address>()) { return address(); }
    address bound = address();
    if (residency_bind_v2(actual, value, 1, bound, host_ptr) == 0) { return address(); }
    address empty_c = make_empty_clause();
    u32 pres = env.resolve_source_active(outputs_ctx, bound, address_of(empty_c), address(), 0, host_ptr, env_ptr);
    clause_release(empty_c);
    if (pres != 0) { return bound; }
    residency_drop(bound, ho.drop);
    return address();
}

address project_child_arg_b(address value, address model_rows_ptr, u64 prefix_depth, u64 depth, u64 prefix_len,
    address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (ho.drop == cfn<void,address>() || hp.drop == cfn<void,address>()
        || hpr.identity_of == cfn<void,address,address>()) { return address(); }
    OrderedTree shift = empty_tree();
    address kbuf = alloc_bytes(size_of<IdentityKey>());
    address tbuf = alloc_bytes(size_of<IdentityKey>());
    address pbuf = alloc_bytes(hp.size);
    u64 idx = 0u64;
    while (idx < prefix_depth) {
        unsafe_position<IdentityKey>(kbuf) = element_id_key(idx);
        unsafe_position<IdentityKey>(tbuf) = element_id_key(idx + depth);
        hpr.identity_of(tbuf, pbuf);
        proof_map_insert_move(address_of(shift), kbuf, pbuf, hp);
        idx += 1u64;
    }
    free_bytes(pbuf);
    free_bytes(tbuf);
    free_bytes(kbuf);
    address shifted = residency_element_indices_v2(value, address_of(shift), host_ptr);
    proof_map_drop(address_of(shift), hp.drop);
    address modeled = residency_model_families_v2(shifted, depth, host_ptr);
    residency_drop(shifted, ho.drop);
    Rows model = unsafe_position<Rows>(model_rows_ptr);
    OrderedTree sel = empty_tree();
    residency_path_selection(model.data, model.count, host_ptr, address_of(sel));
    u64 tail_count = model.count - prefix_len;
    address tail_ptr = tail_count != 0u64
        ? unsafe_address(address_bits(model.data) + prefix_len * size_of<ResidencyPart>())
        : address();
    address res = residency_project_v2(modeled, tail_ptr, tail_count, address_of(sel), host_ptr);
    proof_map_drop(address_of(sel), hp.drop);
    residency_drop(modeled, ho.drop);
    return res;
}

extern "C" void residency_bind_arguments_v2(address declared, address actual, address bindings_map, address outputs_ctx,
    address result_tree, address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    if (ho.drop == cfn<void,address>() || hp.drop == cfn<void,address>()) { return; }
    u64 astride = argument_row_stride();
    u64 fstride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    FactCursor dc = ordered_tree_cursor(declared, astride);
    while (true) {
        address de = ordered_tree_step(declared, astride, address_of(dc), 0);
        if (de == address()) { break; }
        let drow = unsafe_position<ResidencyArgumentPayload>(de);
        u64 prefix_len = drow.key.fields.count;
        u64 prefix_depth = residency_input_depth(drow.key.fields.data, prefix_len);
        OrderedTree scoped = empty_tree();
        residency_scoped_indices(bindings_map, prefix_depth, host_ptr, address_of(scoped));
        address value = residency_at_call_v2(drow.value, address_of(scoped), host_ptr);
        proof_map_drop(address_of(scoped), hp.drop);

        address root_res = resolve_bound_b(value, actual, outputs_ctx, host_ptr, env_ptr);
        residency_arguments_insert(result_tree, de, root_res, ho);

        OrderedTree families = empty_tree();
        residency_collect_inputs_set(value, address_of(families), 1);
        ResidencyInput child = ResidencyInput(0u64, empty_rows());
        residency_input_clone(de, address_of(child));
        FactCursor fc = ordered_tree_cursor(address_of(families), fstride);
        while (true) {
            address fe = ordered_tree_step(address_of(families), fstride, address_of(fc), 0);
            if (fe == address()) { break; }
            let fam = unsafe_position<ResidencyInput>(fe);
            FactCursor ac = ordered_tree_cursor(actual, astride);
            while (true) {
                address ae = ordered_tree_step(actual, astride, address_of(ac), 0);
                if (ae == address()) { break; }
                if (residency_input_compare(ae, fe) <= i32(0)) { continue; }
                let inp = unsafe_position<ResidencyInput>(ae);
                if (inp.parameter != fam.parameter) { break; }
                if (residency_input_starts_with(ae, fe) == 0) { break; }
                u64 suffix_count = inp.fields.count - fam.fields.count;
                address suffix_ptr = unsafe_address(address_bits(inp.fields.data) + fam.fields.count * size_of<ResidencyPart>());
                residency_parts_truncate(address_of(child.fields), prefix_len);
                residency_parts_extend(address_of(child.fields), suffix_ptr, suffix_count);
                if (residency_arguments_get(result_tree, address_of(child)) != address()) { continue; }
                u64 flen = child.fields.count;
                while (flen > prefix_len) {
                    residency_parts_truncate(address_of(child.fields), flen);
                    if (residency_arguments_get(declared, address_of(child)) != address()) { break; }
                    flen -= 1u64;
                }
                if (flen == prefix_len) {
                    residency_parts_truncate(address_of(child.fields), prefix_len);
                    residency_parts_extend(address_of(child.fields), suffix_ptr, suffix_count);
                    Rows model = empty_rows();
                    u64 model_depth = residency_parts_project(child.fields.data, child.fields.count,
                        ResidencyInputMode::Model, 0u64, address_of(model));
                    u64 depth = model_depth - prefix_depth;
                    address projected = project_child_arg_b(value, address_of(model), prefix_depth, depth, prefix_len, host_ptr);
                    residency_parts_drop(address_of(model));
                    address resolved = resolve_bound_b(projected, actual, outputs_ctx, host_ptr, env_ptr);
                    residency_drop(projected, ho.drop);
                    residency_arguments_insert(result_tree, address_of(child), resolved, ho);
                }
            }
        }
        residency_input_drop(address_of(child));
        residency_drop_input_set(address_of(families));
        residency_drop(value, ho.drop);
    }
}

