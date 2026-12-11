module bootstrap.residency_bind;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_codec;
import bootstrap.contract_codec;
import bootstrap.fact_key;
import bootstrap.names;
import bootstrap.residency_input_store;
import bootstrap.residency_requirements;
import bootstrap.residency_store;
import bootstrap.residency_proof_map;
import bootstrap.residency_algebra;
import bootstrap.residency_analysis;
import bootstrap.residency_transform;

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

// --- 2. ByteBuf & ByteKeyTree ---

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

void buf_write_u8(address buf_ptr, u8 v) on cpu { u8 tmp = v; residency_buf_append(buf_ptr, address_of(tmp), 1u64); }
void buf_write_u32(address buf_ptr, u32 v) on cpu { u32 tmp = v; residency_buf_append(buf_ptr, address_of(tmp), 4u64); }
void buf_write_u64(address buf_ptr, u64 v) on cpu { u64 tmp = v; residency_buf_append(buf_ptr, address_of(tmp), 8u64); }


// --- 7. residency_argument_value & residency_bind_v2 (100% pure B, ZERO input/output callbacks!) ---

extern "C" address residency_argument_value(address arguments, address input_ptr, address selection_map,
    address host_ptr, address has_out) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (hp.clone == cfn<void,address,address>() || hp.drop == cfn<void,address>()
        || hpr.part_bind == cfn<void,address,address,u32,address>()) {
        unsafe_position<u32>(has_out) = 0;
        return address();
    }
    let inp = unsafe_position<ResidencyInput>(input_ptr);
    Rows fam_fields = empty_rows();
    residency_parts_project(inp.fields.data, inp.fields.count, ResidencyInputMode::Family, 0u64, address_of(fam_fields));
    ResidencyInput fam = ResidencyInput(inp.parameter, fam_fields);
    ResidencyPrefix found = residency_arguments_find_prefix(arguments, address_of(fam));
    residency_input_drop(address_of(fam));
    if (found.residency == address()) {
        unsafe_position<u32>(has_out) = 0;
        return address();
    }
    unsafe_position<u32>(has_out) = 1;
    address base_val = unsafe_position<address>(found.residency);
    if (base_val == address()) { return address(); }

    OrderedTree own_sel = empty_tree();
    address sel_ptr = selection_map;
    if (sel_ptr == address()) {
        residency_path_selection(inp.fields.data, inp.fields.count, host_ptr, address_of(own_sel));
        sel_ptr = address_of(own_sel);
    }

    u64 tail_count = inp.fields.count - found.fields;
    address tail_ptr = tail_count != 0u64
        ? unsafe_address(address_bits(inp.fields.data) + found.fields * size_of<ResidencyPart>())
        : address();
    Rows selected = empty_rows();
    u64 removed = residency_parts_project(tail_ptr, tail_count, ResidencyInputMode::FamilyModel, 0u64, address_of(selected));
    address val = address();
    if (removed == 0u64) {
        val = residency_element_indices_v2(base_val, sel_ptr, host_ptr);
    } else {
        OrderedTree prefix_sel = empty_tree();
        u64 pstride = proof_map_row_stride();
        address key_buf = alloc_bytes(size_of<IdentityKey>());
        FactCursor sc = ordered_tree_cursor(sel_ptr, pstride);
        while (true) {
            address e = ordered_tree_step(sel_ptr, pstride, address_of(sc), 0);
            if (e == address()) { break; }
            let row = unsafe_position<ProofMapRow>(e);
            if (row.key.kind == IdentityKind::ElementIndex && row.key.first >= removed) {
                unsafe_position<IdentityKey>(key_buf) = element_id_key(row.key.first - removed);
                proof_map_insert_clone(address_of(prefix_sel), key_buf, row.value, hp);
            }
        }
        free_bytes(key_buf);
        val = residency_element_indices_v2(base_val, address_of(prefix_sel), host_ptr);
        proof_map_drop(address_of(prefix_sel), hp.drop);
    }
    if (selected.count != 0u64) {
        u64 si = 0u64;
        while (si < selected.count) {
            address sp = unsafe_address(address_bits(selected.data) + si * size_of<ResidencyPart>());
            ResidencyPart mp = unsafe_position<ResidencyPart>(sp);
            if (mp.tag == 2 && u32(mp.first) != 0) {
                hpr.part_bind(sel_ptr, sp, 1, address_of(mp));
                unsafe_position<ResidencyPart>(sp) = mp;
            }
            si += 1u64;
        }
        address projected = residency_project_v2(val, selected.data, selected.count, sel_ptr, host_ptr);
        if (ho.drop != cfn<void,address>()) { residency_drop(val, ho.drop); }
        val = projected;
    }
    residency_parts_drop(address_of(selected));
    if (selection_map == address()) { proof_map_drop(address_of(own_sel), hp.drop); }
    return val;
}

struct BindNodeFrame { u32 stage; u32 pad; address a; address b; address c; address d; };

void push_bind_output(inout Rows stack, address orig_out, address out_slot, address host_ptr) on cpu {
    let hc = host_core(host_ptr);
    if (hc.shared_args_tree == cfn<address,address>()) { return; }
    address pending = alloc_bytes(size_of<OutputPending>());
    unsafe_position<OutputPending>(pending) = OutputPending(orig_out, address(), out_slot, empty_tree());
    BindNodeFrame fin = BindNodeFrame(2, 0, pending, address(), address(), address());
    push_elem(stack, address_of(fin), size_of<BindNodeFrame>());

    address atree = hc.shared_args_tree(unsafe_address(address_bits(orig_out) + 64u64));
    u64 astride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(atree, astride);
    while (true) {
        address ae = ordered_tree_step(atree, astride, address_of(ac), 0);
        if (ae == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(ae);
        address key_copy = alloc_bytes(size_of<ResidencyInput>());
        residency_input_clone(ae, key_copy);
        address val_slot = alloc_bytes(8u64);
        unsafe_position<address>(val_slot) = address();
        BindNodeFrame ins = BindNodeFrame(3, 0, pending, key_copy, val_slot, address());
        BindNodeFrame child = BindNodeFrame(0, 0, row.value, address(), val_slot, address());
        push_elem(stack, address_of(ins), size_of<BindNodeFrame>());
        push_elem(stack, address_of(child), size_of<BindNodeFrame>());
    }
}

extern "C" u32 residency_bind_v2(address arguments, address value, u32 materialize, inout address result,
    address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    if (value == address() || ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()
        || hc.wrap_shared_args == cfn<void,address,address>() || hp.clone == cfn<void,address,address>()) { return 0; }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    BindNodeFrame root = BindNodeFrame(0, 0, value, address(), out_slot, address());
    push_elem(stack, address_of(root), size_of<BindNodeFrame>());
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        BindNodeFrame cur = unsafe_position<BindNodeFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<BindNodeFrame>()));
        if (cur.stage == 1) {
            address yes_v = unsafe_position<address>(cur.b);
            address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
            unsafe_position<address>(cur.c) = build_residency_conditional(cur.a, yes_v, no_v, ho, hc.possible);
            residency_drop(no_v, ho.drop);
            residency_drop(yes_v, ho.drop);
            free_bytes(cur.b);
        } else if (cur.stage == 2) {
            let pending = unsafe_position<OutputPending>(cur.a);
            address tmp_out = alloc_bytes(ho.size);
            residency_name_clone(pending.orig_output, tmp_out);
            unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(tmp_out) + 24u64)) =
                unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(pending.orig_output) + 24u64));
            residency_parts_clone(unsafe_address(address_bits(pending.orig_output) + 40u64),
                unsafe_address(address_bits(tmp_out) + 40u64));
            hc.wrap_shared_args(unsafe_address(address_bits(cur.a) + 24u64), unsafe_address(address_bits(tmp_out) + 64u64));
            proof_map_clone(unsafe_address(address_bits(pending.orig_output) + 72u64),
                unsafe_address(address_bits(tmp_out) + 72u64), hp);
            address added = residency_from_output(tmp_out, ho);
            ho.drop(tmp_out);
            free_bytes(tmp_out);
            address acc = unsafe_position<address>(pending.dst_node);
            merge_residency_owned(acc, added, ho, hc.possible);
            unsafe_position<address>(pending.dst_node) = acc;
            free_bytes(cur.a);
        } else if (cur.stage == 3) {
            address val = unsafe_position<address>(cur.c);
            if (val != address()) {
                residency_arguments_insert(unsafe_address(address_bits(cur.a) + 24u64), cur.b, val, ho);
            }
            residency_input_drop(cur.b);
            free_bytes(cur.b);
            free_bytes(cur.c);
        } else if (is_selected(cur.a)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            address box_mem = alloc_bytes(16u64);
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            BindNodeFrame f1 = BindNodeFrame(1, 0, selected_cond(cur.a), box_mem, cur.c, address());
            BindNodeFrame f2 = BindNodeFrame(0, 0, sel.no, address(), unsafe_address(address_bits(box_mem) + 8u64), address());
            BindNodeFrame f3 = BindNodeFrame(0, 0, sel.yes, address(), box_mem, address());
            push_elem(stack, address_of(f1), size_of<BindNodeFrame>());
            push_elem(stack, address_of(f2), size_of<BindNodeFrame>());
            push_elem(stack, address_of(f3), size_of<BindNodeFrame>());
        } else if (is_origins(cur.a)) {
            address tree = origins_tree(cur.a);
            if (unsafe_position<OrderedTree>(tree).count == 0u64) {
                residency_drop(unsafe_position<address>(cur.c), ho.drop);
                unsafe_position<address>(cur.c) = residency_unknown();
            } else {
                FactCursor oc = ordered_tree_cursor(tree, stride);
                while (true) {
                    address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
                    if (entry == address()) { break; }
                    let orig = unsafe_position<ResidencyOriginPayload>(entry);
                    if (orig.tag == 2) {
                        ResidencyInput inp = orig.input;
                        u32 has_v = 0;
                        address av = residency_argument_value(arguments, address_of(inp), address(), host_ptr, address_of(has_v));
                        if (has_v != 0 && av != address()) {
                            address acc = unsafe_position<address>(cur.c);
                            merge_residency_owned(acc, av, ho, hc.possible);
                            unsafe_position<address>(cur.c) = acc;
                        }
                    } else if (orig.tag == 3) {
                        push_bind_output(stack, orig.output, cur.c, host_ptr);
                    } else {
                        ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                            : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                        address acc = unsafe_position<address>(cur.c);
                        merge_residency_owned(acc, residency_concrete(ot), ho, hc.possible);
                        unsafe_position<address>(cur.c) = acc;
                    }
                }
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address built = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    u32 bound = u32(built != address());
    if (materialize != 0) {
        residency_drop(result, ho.drop);
        result = built;
    } else {
        residency_drop(built, ho.drop);
    }
    return bound;
}



// --- 3. Pure-B output_source & iterative output_source_key ---

extern "C" address residency_output_source_v2(address output_ptr, address outputs_ctx, address host_ptr, address env_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    let env = unsafe_position<ResidencyQueryEnv>(env_ptr);
    if (ho.drop == cfn<void,address>() || hp.clone == cfn<void,address,address>() || hp.drop == cfn<void,address>()
        || hc.shared_args_tree == cfn<address,address>() || hpr.identity_of == cfn<void,address,address>()
        || env.lookup_outputs == cfn<address,address,NameBytes,address>()) { return address(); }
    let out = unsafe_position<ResidencyOutput>(output_ptr);
    address paths_tree = env.lookup_outputs(outputs_ctx, NameBytes(out.function.data, out.function.count),
        unsafe_address(address_bits(output_ptr) + 24u64));
    if (paths_tree == address()) { return address(); }
    ResidencyPrefix found = residency_output_paths_find_prefix(paths_tree, out.fields.data, out.fields.count);
    if (found.residency == address()) { return address(); }
    address base_val = unsafe_position<address>(found.residency);
    if (base_val == address()) { return address(); }

    Rows fields = empty_rows();
    u64 depth = residency_parts_project(out.fields.data, out.fields.count, ResidencyInputMode::Model, 0u64, address_of(fields));
    OrderedTree selection = empty_tree();
    residency_path_selection(fields.data, fields.count, host_ptr, address_of(selection));

    OrderedTree non_elem = empty_tree();
    OrderedTree selected = empty_tree();
    address obind = unsafe_address(address_bits(output_ptr) + 72u64);
    u64 pstride = proof_map_row_stride();
    FactCursor bc = ordered_tree_cursor(obind, pstride);
    while (true) {
        address e = ordered_tree_step(obind, pstride, address_of(bc), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        if (row.key.kind != IdentityKind::ElementIndex) {
            proof_map_insert_clone(address_of(non_elem), e, row.value, hp);
        } else if (row.key.first < depth) {
            proof_map_insert_clone(address_of(selected), e, row.value, hp);
        }
    }
    OrderedTree bindings = empty_tree();
    residency_scoped_indices(address_of(non_elem), depth, host_ptr, address_of(bindings));
    proof_map_drop(address_of(non_elem), hp.drop);

    OrderedTree arguments = empty_tree();
    address atree = hc.shared_args_tree(unsafe_address(address_bits(output_ptr) + 64u64));
    u64 astride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(atree, astride);
    while (true) {
        address ae = ordered_tree_step(atree, astride, address_of(ac), 0);
        if (ae == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(ae);
        u64 d = residency_input_depth(row.key.fields.data, row.key.fields.count);
        address sv = residency_scope_indices_v2(row.value, depth, d, host_ptr);
        residency_arguments_insert(address_of(arguments), ae, sv, ho);
    }

    u64 tail_count = fields.count - found.fields;
    address tail_ptr = tail_count != 0u64
        ? unsafe_address(address_bits(fields.data) + found.fields * size_of<ResidencyPart>())
        : address();
    u64 removed = residency_input_depth(tail_ptr, tail_count);
    address v1 = residency_scope_indices_v2(base_val, removed, 0u64, host_ptr);
    address v2 = residency_project_v2(v1, tail_ptr, tail_count, address_of(selection), host_ptr);
    residency_drop(v1, ho.drop);
    address v3 = residency_at_call_v2(v2, address_of(bindings), host_ptr);
    residency_drop(v2, ho.drop);
    address v4 = residency_element_indices_v2(v3, address_of(selected), host_ptr);
    residency_drop(v3, ho.drop);
    address bound_val = address();
    u32 ok = residency_bind_v2(address_of(arguments), v4, 1, bound_val, host_ptr);
    residency_drop(v4, ho.drop);

    residency_arguments_drop(address_of(arguments), ho);
    proof_map_drop(address_of(bindings), hp.drop);
    proof_map_drop(address_of(selected), hp.drop);
    proof_map_drop(address_of(selection), hp.drop);
    residency_parts_drop(address_of(fields));

    if (ok == 0) { return address(); }
    if (depth != 0u64) {
        u64 max_next = residency_max_element_index_v2(bound_val, host_ptr);
        if (max_next > depth) {
            OrderedTree outer = empty_tree();
            address kbuf = alloc_bytes(size_of<IdentityKey>());
            address tbuf = alloc_bytes(size_of<IdentityKey>());
            address pbuf = alloc_bytes(hp.size);
            u64 idx = depth;
            while (idx < max_next) {
                unsafe_position<IdentityKey>(kbuf) = element_id_key(idx);
                unsafe_position<IdentityKey>(tbuf) = element_id_key(idx - depth);
                hpr.identity_of(tbuf, pbuf);
                proof_map_insert_move(address_of(outer), kbuf, pbuf, hp);
                idx += 1u64;
            }
            free_bytes(pbuf);
            free_bytes(tbuf);
            free_bytes(kbuf);
            address v5 = residency_element_indices_v2(bound_val, address_of(outer), host_ptr);
            residency_drop(bound_val, ho.drop);
            proof_map_drop(address_of(outer), hp.drop);
            return v5;
        }
    }
    return bound_val;
}

extern "C" void residency_encode_query_bindings(address map_ptr, address out_buf, address host_ptr) on cpu {
    let hpr = host_proofs(host_ptr);
    let hcd = host_conds(host_ptr);
    if (hpr.known_id == cfn<u32,address,address>()
        || hpr.write_bytes == cfn<void,address,address,cfn<void,address,address,u64>>()
        || hcd.buf_append == cfn<void,address,address,u64>()) { return; }
    buf_write_u64(out_buf, unsafe_position<OrderedTree>(map_ptr).count);
    address id_buf = alloc_bytes(size_of<IdentityKey>());
    u64 pstride = proof_map_row_stride();
    FactCursor bc = ordered_tree_cursor(map_ptr, pstride);
    while (true) {
        address e = ordered_tree_step(map_ptr, pstride, address_of(bc), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        numeric_write_identity_key(e, out_buf, hcd.buf_append);
        if (hpr.known_id(row.value, id_buf) == 2) {
            buf_write_u8(out_buf, u8(1));
            numeric_write_identity_key(id_buf, out_buf, hcd.buf_append);
        } else {
            buf_write_u8(out_buf, u8(0));
            hpr.write_bytes(row.value, out_buf, hcd.buf_append);
        }
    }
    free_bytes(id_buf);
}

struct EncFrame { u32 kind; u32 tag; address ptr; };

extern "C" void residency_encode_output_raw(address output_ptr, address out_buf, address host_ptr) on cpu {
    let hc = host_core(host_ptr);
    let hcd = host_conds(host_ptr);
    if (hc.shared_args_tree == cfn<address,address>() || hcd.buf_append == cfn<void,address,address,u64>()) { return; }
    Rows stack = empty_rows();
    EncFrame f0 = EncFrame(1, 0, output_ptr);
    push_elem(stack, address_of(f0), size_of<EncFrame>());
    u64 ostride = origin_row_stride();
    u64 astride = argument_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        EncFrame cur = unsafe_position<EncFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<EncFrame>()));
        if (cur.kind == 1) {
            let out = unsafe_position<ResidencyOutput>(cur.ptr);
            buf_write_u8(out_buf, u8(3));
            residency_name_write(cur.ptr, out_buf, hcd.buf_append);
            buf_write_u32(out_buf, out.kind.tag);
            if (out.kind.tag == 1) { buf_write_u64(out_buf, out.kind.parameter); }
            buf_write_u64(out_buf, out.fields.count);
            u64 pi = 0u64;
            while (pi < out.fields.count) {
                residency_part_write(unsafe_address(address_bits(out.fields.data) + pi * size_of<ResidencyPart>()), out_buf, hcd.buf_append);
                pi += 1u64;
            }
            address atree = hc.shared_args_tree(unsafe_address(address_bits(cur.ptr) + 64u64));
            buf_write_u64(out_buf, unsafe_position<OrderedTree>(atree).count);
            EncFrame fbind = EncFrame(2, 0, unsafe_address(address_bits(cur.ptr) + 72u64));
            push_elem(stack, address_of(fbind), size_of<EncFrame>());
            FactCursor ac = ordered_tree_cursor(atree, astride);
            while (true) {
                address ae = ordered_tree_step(atree, astride, address_of(ac), 1);
                if (ae == address()) { break; }
                EncFrame farg = EncFrame(3, 0, ae);
                push_elem(stack, address_of(farg), size_of<EncFrame>());
            }
        } else if (cur.kind == 2) {
            residency_encode_query_bindings(cur.ptr, out_buf, host_ptr);
        } else if (cur.kind == 3) {
            residency_input_write(cur.ptr, out_buf, hcd.buf_append);
            let row = unsafe_position<ResidencyArgumentPayload>(cur.ptr);
            EncFrame fres = EncFrame(0, 0, row.value);
            push_elem(stack, address_of(fres), size_of<EncFrame>());
        } else if (cur.kind == 4) {
            buf_write_u8(out_buf, u8(cur.tag));
        } else if (cur.kind == 5) {
            buf_write_u8(out_buf, u8(2));
            residency_input_write(cur.ptr, out_buf, hcd.buf_append);
        } else if (cur.ptr == address()) {
            buf_write_u8(out_buf, u8(0));
        } else if (is_origins(cur.ptr)) {
            address tree = origins_tree(cur.ptr);
            buf_write_u8(out_buf, u8(1));
            buf_write_u64(out_buf, unsafe_position<OrderedTree>(tree).count);
            FactCursor oc = ordered_tree_cursor(tree, ostride);
            while (true) {
                address oe = ordered_tree_step(tree, ostride, address_of(oc), 1);
                if (oe == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(oe);
                if (orig.tag == 3) {
                    EncFrame fo = EncFrame(1, 0, orig.output);
                    push_elem(stack, address_of(fo), size_of<EncFrame>());
                } else if (orig.tag == 2) {
                    EncFrame fi = EncFrame(5, 0, unsafe_address(address_bits(oe) + 8u64));
                    push_elem(stack, address_of(fi), size_of<EncFrame>());
                } else {
                    EncFrame fc = EncFrame(4, orig.tag, address());
                    push_elem(stack, address_of(fc), size_of<EncFrame>());
                }
            }
        } else if (is_selected(cur.ptr)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.ptr);
            buf_write_u8(out_buf, u8(2));
            write_proof_condition(selected_cond(cur.ptr), out_buf, hcd.buf_append);
            EncFrame fno = EncFrame(0, 0, sel.no);
            EncFrame fyes = EncFrame(0, 0, sel.yes);
            push_elem(stack, address_of(fno), size_of<EncFrame>());
            push_elem(stack, address_of(fyes), size_of<EncFrame>());
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

