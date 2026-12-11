module bootstrap.residency_transform;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_slots;
import bootstrap.output_bindings;
import bootstrap.fact_key;
import bootstrap.residency_input_store;
import bootstrap.residency_store;
import bootstrap.residency_proof_map;
import bootstrap.residency_algebra;
import bootstrap.residency_analysis;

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

struct BoxedPayload { u32 tag; u32 pad; address payload; };
struct ElementFactsHdr { u32 tag; u32 pad; address value; };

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

IdentityKey element_id_key(u64 index) on cpu {
    return IdentityKey(IdentityKind::ElementIndex, 0, index, 0u64, 0u64);
}

void write_binding_keys(address owner, IdentityKey s, IdentityKey t) on cpu {
    address pair = alloc_bytes(2u64 * size_of<IdentityKey>());
    unsafe_position<IdentityKey>(pair) = s;
    address second = unsafe_address(address_bits(pair) + size_of<IdentityKey>());
    unsafe_position<IdentityKey>(second) = t;
    write_output_binding(owner, pair, second);
    free_bytes(pair);
}

extern "C" void residency_part_output_bound(address part, address bindings, address out_part) on cpu {
    copy_bytes(out_part, part, size_of<ResidencyPart>());
    let p = unsafe_position<ResidencyPart>(out_part);
    if (p.tag != 2 || u32(p.first) == 0) { return; }
    address sel = unsafe_address(address_bits(out_part) + 32u64);
    SelectorKeyView sv = inspect_selector_key(sel);
    address id_slot = sv.kind == 1 ? sv.base : operand_identity(sv.operand);
    if (id_slot == address()) { return; }
    address mapped = find_output_binding(bindings, id_slot);
    if (mapped != address()) { copy_bytes(id_slot, mapped, size_of<IdentityKey>()); }
}

IdentityKey shift_element_id(address id_ptr, u64 depth) on cpu {
    IdentityKey id = unsafe_position<IdentityKey>(id_ptr);
    if (id.kind == IdentityKind::ElementIndex) { id.first += depth; }
    return id;
}

extern "C" void residency_scoped_names(address bindings, u64 depth, address out_bindings) on cpu {
    unsafe_position<OrderedTree>(out_bindings) = empty_tree();
    u64 cursor = 0u64;
    while (true) {
        OutputBindingEntry entry = next_output_binding(bindings, address_of(cursor));
        if (entry.source == address()) { break; }
        write_binding_keys(out_bindings, shift_element_id(entry.source, depth), shift_element_id(entry.target, depth));
    }
}

// --- 1. Pure-B ProofMap builders (input_parameters, loop_input_bindings, path_selection, scoped_indices) ---

extern "C" void residency_input_parameters(address ob_tree, u64 width, address host_ptr, address out_map) on cpu {
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (hp.drop == cfn<void,address>() || hpr.identity_of == cfn<void,address,address>()) { return; }
    unsafe_position<OrderedTree>(out_map) = empty_tree();
    address tmp = alloc_bytes(hp.size);
    u64 cursor = 0u64;
    while (true) {
        OutputBindingEntry entry = next_output_binding(ob_tree, address_of(cursor));
        if (entry.source == address()) { break; }
        let tgt = unsafe_position<IdentityKey>(entry.target);
        bool keep = (tgt.kind == IdentityKind::Register && tgt.first < width)
            || tgt.kind == IdentityKind::ParameterContent
            || tgt.kind == IdentityKind::ResourceParameter;
        if (keep) {
            hpr.identity_of(entry.target, tmp);
            proof_map_insert_move(out_map, entry.source, tmp, hp);
        }
    }
    free_bytes(tmp);
}

extern "C" void residency_loop_input_bindings(address params_map, address host_ptr, address out_map) on cpu {
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (hp.drop == cfn<void,address>() || hpr.identity_of == cfn<void,address,address>()
        || hpr.known_id == cfn<u32,address,address>()) { return; }
    unsafe_position<OrderedTree>(out_map) = empty_tree();
    address id_buf = alloc_bytes(size_of<IdentityKey>());
    address tmp = alloc_bytes(hp.size);
    u64 stride = proof_map_row_stride();
    FactCursor c = ordered_tree_cursor(params_map, stride);
    while (true) {
        address e = ordered_tree_step(params_map, stride, address_of(c), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        if (hpr.known_id(row.value, id_buf) != 0) {
            let tgt = unsafe_position<IdentityKey>(id_buf);
            bool existing = proof_map_get(out_map, id_buf) != address();
            bool prefer = tgt.kind != IdentityKind::Register && order_identity(e, id_buf) == i32(0);
            if (!existing || prefer) {
                hpr.identity_of(e, tmp);
                proof_map_insert_move(out_map, id_buf, tmp, hp);
            }
        }
    }
    free_bytes(tmp);
    free_bytes(id_buf);
}

extern "C" void residency_path_selection(address parts, u64 count, address host_ptr, address out_map) on cpu {
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (hp.drop == cfn<void,address>() || hpr.element_from_part == cfn<void,address,address>()) { return; }
    unsafe_position<OrderedTree>(out_map) = empty_tree();
    address tmp = alloc_bytes(hp.size);
    address key_buf = alloc_bytes(size_of<IdentityKey>());
    u64 ordinal = 0u64;
    u64 i = count;
    while (i != 0u64) {
        i -= 1u64;
        address sp = unsafe_address(address_bits(parts) + i * size_of<ResidencyPart>());
        u32 tag = unsafe_position<u32>(sp);
        if (tag != 0) {
            hpr.element_from_part(sp, tmp);
            unsafe_position<IdentityKey>(key_buf) = element_id_key(ordinal);
            proof_map_insert_move(out_map, key_buf, tmp, hp);
            ordinal += 1u64;
        }
    }
    free_bytes(key_buf);
    free_bytes(tmp);
}

extern "C" void residency_scoped_indices(address proof_map, u64 depth, address host_ptr, address out_map) on cpu {
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (hp.drop == cfn<void,address>() || hpr.scope_indices == cfn<void,address,u64,address>()
        || hpr.identity_of == cfn<void,address,address>()) { return; }
    unsafe_position<OrderedTree>(out_map) = empty_tree();
    address tmp = alloc_bytes(hp.size);
    address key_buf = alloc_bytes(size_of<IdentityKey>());
    u64 stride = proof_map_row_stride();
    FactCursor c = ordered_tree_cursor(proof_map, stride);
    while (true) {
        address e = ordered_tree_step(proof_map, stride, address_of(c), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        unsafe_position<IdentityKey>(key_buf) = shift_element_id(e, depth);
        hpr.scope_indices(row.value, depth, tmp);
        proof_map_insert_move(out_map, key_buf, tmp, hp);
    }
    u64 idx = 0u64;
    while (idx < depth) {
        unsafe_position<IdentityKey>(key_buf) = element_id_key(idx);
        hpr.identity_of(key_buf, tmp);
        proof_map_insert_move(out_map, key_buf, tmp, hp);
        idx += 1u64;
    }
    free_bytes(key_buf);
    free_bytes(tmp);
}

// --- 2. residency_model_families_v2 ---

struct SimpleTfFrame { u32 stage; u32 pad; address a; address b; address out_slot; };

extern "C" address residency_model_families_v2(address value, u64 depth, address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    if (value == address() || ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()) { return address(); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    SimpleTfFrame root = SimpleTfFrame(0, 0, value, address(), out_slot);
    push_elem(stack, address_of(root), size_of<SimpleTfFrame>());
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        SimpleTfFrame cur = unsafe_position<SimpleTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<SimpleTfFrame>()));
        if (cur.stage == 1) {
            address yes_v = unsafe_position<address>(cur.b);
            address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
            unsafe_position<address>(cur.out_slot) = build_residency_conditional(cur.a, yes_v, no_v, ho, hc.possible);
            residency_drop(no_v, ho.drop);
            residency_drop(yes_v, ho.drop);
            free_bytes(cur.b);
        } else if (is_selected(cur.a)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            address box_mem = alloc_bytes(16u64);
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            SimpleTfFrame f1 = SimpleTfFrame(1, 0, selected_cond(cur.a), box_mem, cur.out_slot);
            SimpleTfFrame f2 = SimpleTfFrame(0, 0, sel.no, address(), unsafe_address(address_bits(box_mem) + 8u64));
            SimpleTfFrame f3 = SimpleTfFrame(0, 0, sel.yes, address(), box_mem);
            push_elem(stack, address_of(f1), size_of<SimpleTfFrame>());
            push_elem(stack, address_of(f2), size_of<SimpleTfFrame>());
            push_elem(stack, address_of(f3), size_of<SimpleTfFrame>());
        } else if (is_origins(cur.a)) {
            address out = residency_unknown();
            address otree = origins_tree(out);
            address src_tree = origins_tree(cur.a);
            FactCursor oc = ordered_tree_cursor(src_tree, stride);
            while (true) {
                address entry = ordered_tree_step(src_tree, stride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 2) {
                    Rows proj = empty_rows();
                    residency_parts_project(orig.input.fields.data, orig.input.fields.count,
                        ResidencyInputMode::ScopedModel, depth, address_of(proj));
                    ResidencyInput ni = ResidencyInput(orig.input.parameter, proj);
                    residency_insert_input_origin(otree, address_of(ni), ho);
                    residency_input_drop(address_of(ni));
                } else if (orig.tag == 3) {
                    address tmp = residency_from_output(orig.output, ho);
                    residency_extend_origins(out, tmp, ho.size, ho.clone, ho.compare);
                    residency_drop(tmp, ho.drop);
                } else {
                    ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                        : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                    residency_insert_concrete_origin(otree, ot, ho);
                }
            }
            unsafe_position<address>(cur.out_slot) = out;
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

// --- 3. residency_with_aliases_v2 ---

struct AliasTfFrame { u32 stage; u32 owns_alias; address node; address alias_clause; address box_mem; address out_slot; EvaluatedCondition cond; };

extern "C" address residency_with_aliases_v2(address value, address aliases, address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    let hcd = host_conds(host_ptr);
    if (value == address() || ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()
        || hcd.with_aliases == cfn<void,address,address,address>()) { return address(); }
    if (!is_selected(value)) { return residency_clone(value, ho.size, ho.clone, ho.compare); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    AliasTfFrame root = AliasTfFrame(0, 0, value, unsafe_position<address>(aliases), address(), out_slot, EvaluatedCondition(address(), address()));
    push_elem(stack, address_of(root), size_of<AliasTfFrame>());
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        AliasTfFrame cur = unsafe_position<AliasTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<AliasTfFrame>()));
        if (cur.stage == 1) {
            address yes_v = unsafe_position<address>(cur.box_mem);
            address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.box_mem) + 8u64));
            address cond_ptr = alloc_bytes(size_of<EvaluatedCondition>());
            unsafe_position<EvaluatedCondition>(cond_ptr) = cur.cond;
            unsafe_position<address>(cur.out_slot) = build_residency_conditional(cond_ptr, yes_v, no_v, ho, hc.possible);
            free_bytes(cond_ptr);
            clause_release(cur.cond.no);
            clause_release(cur.cond.yes);
            residency_drop(no_v, ho.drop);
            residency_drop(yes_v, ho.drop);
            free_bytes(cur.box_mem);
        } else if (is_selected(cur.node)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.node);
            address yes_a = combine_clause_both(cur.alias_clause, sel.when.yes);
            address no_a = combine_clause_both(cur.alias_clause, sel.when.no);
            EvaluatedCondition mapped = EvaluatedCondition(address(), address());
            hcd.with_aliases(selected_cond(cur.node), address_of(cur.alias_clause), address_of(mapped));
            address box_mem = alloc_bytes(16u64);
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            AliasTfFrame f1 = AliasTfFrame(1, 0, address(), address(), box_mem, cur.out_slot, mapped);
            AliasTfFrame f2 = AliasTfFrame(0, 1, sel.no, no_a, address(), unsafe_address(address_bits(box_mem) + 8u64), EvaluatedCondition(address(), address()));
            AliasTfFrame f3 = AliasTfFrame(0, 1, sel.yes, yes_a, address(), box_mem, EvaluatedCondition(address(), address()));
            push_elem(stack, address_of(f1), size_of<AliasTfFrame>());
            push_elem(stack, address_of(f2), size_of<AliasTfFrame>());
            push_elem(stack, address_of(f3), size_of<AliasTfFrame>());
        } else if (cur.node != address()) {
            unsafe_position<address>(cur.out_slot) = residency_clone(cur.node, ho.size, ho.clone, ho.compare);
        }
        if (cur.owns_alias != 0) { clause_release(cur.alias_clause); }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

// --- 4. residency_project_v2 (ZERO Rust output callback!) ---

void build_projected_output(address orig_out, address fields, u64 count, address selection_map,
    address host_ptr, address dst_out) on cpu {
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    if (hc.clone_shared_args == cfn<void,address,address>() || hp.clone == cfn<void,address,address>()
        || hp.drop == cfn<void,address>()) { return; }
    residency_name_clone(orig_out, dst_out);
    unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(dst_out) + 24u64)) =
        unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(orig_out) + 24u64));
    Rows new_fields = empty_rows();
    residency_parts_clone(unsafe_address(address_bits(orig_out) + 40u64), address_of(new_fields));
    u64 depth = residency_input_depth(fields, count);
    Rows fam_parts = empty_rows();
    residency_parts_project(fields, count, ResidencyInputMode::Family, 0u64, address_of(fam_parts));
    residency_parts_extend(address_of(new_fields), fam_parts.data, fam_parts.count);
    residency_parts_drop(address_of(fam_parts));
    unsafe_position<Rows>(unsafe_address(address_bits(dst_out) + 40u64)) = new_fields;
    hc.clone_shared_args(unsafe_address(address_bits(orig_out) + 64u64), unsafe_address(address_bits(dst_out) + 64u64));

    OrderedTree new_bindings = empty_tree();
    address orig_bindings = unsafe_address(address_bits(orig_out) + 72u64);
    u64 pstride = proof_map_row_stride();
    address key_buf = alloc_bytes(size_of<IdentityKey>());
    FactCursor bc = ordered_tree_cursor(orig_bindings, pstride);
    while (true) {
        address e = ordered_tree_step(orig_bindings, pstride, address_of(bc), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        unsafe_position<IdentityKey>(key_buf) = shift_element_id(e, depth);
        proof_map_insert_clone(address_of(new_bindings), key_buf, row.value, hp);
    }
    if (selection_map != address()) {
        FactCursor sc = ordered_tree_cursor(selection_map, pstride);
        while (true) {
            address e = ordered_tree_step(selection_map, pstride, address_of(sc), 0);
            if (e == address()) { break; }
            let row = unsafe_position<ProofMapRow>(e);
            if (row.key.kind == IdentityKind::ElementIndex && row.key.first < depth) {
                proof_map_insert_clone(address_of(new_bindings), e, row.value, hp);
            }
        }
    }
    free_bytes(key_buf);
    unsafe_position<OrderedTree>(unsafe_address(address_bits(dst_out) + 72u64)) = new_bindings;
}

extern "C" address residency_project_v2(address value, address fields, u64 count, address selection_map, address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    if (value == address() || ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()) { return address(); }
    if (count == 0u64) { return residency_clone(value, ho.size, ho.clone, ho.compare); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    SimpleTfFrame root = SimpleTfFrame(0, 0, value, address(), out_slot);
    push_elem(stack, address_of(root), size_of<SimpleTfFrame>());
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        SimpleTfFrame cur = unsafe_position<SimpleTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<SimpleTfFrame>()));
        if (cur.stage == 1) {
            address yes_v = unsafe_position<address>(cur.b);
            address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
            unsafe_position<address>(cur.out_slot) = build_residency_conditional(cur.a, yes_v, no_v, ho, hc.possible);
            residency_drop(no_v, ho.drop);
            residency_drop(yes_v, ho.drop);
            free_bytes(cur.b);
        } else if (is_selected(cur.a)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            address box_mem = alloc_bytes(16u64);
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            SimpleTfFrame f1 = SimpleTfFrame(1, 0, selected_cond(cur.a), box_mem, cur.out_slot);
            SimpleTfFrame f2 = SimpleTfFrame(0, 0, sel.no, address(), unsafe_address(address_bits(box_mem) + 8u64));
            SimpleTfFrame f3 = SimpleTfFrame(0, 0, sel.yes, address(), box_mem);
            push_elem(stack, address_of(f1), size_of<SimpleTfFrame>());
            push_elem(stack, address_of(f2), size_of<SimpleTfFrame>());
            push_elem(stack, address_of(f3), size_of<SimpleTfFrame>());
        } else if (is_origins(cur.a)) {
            address src_tree = origins_tree(cur.a);
            if (unsafe_position<OrderedTree>(src_tree).count == 0u64) {
                unsafe_position<address>(cur.out_slot) = residency_unknown();
            } else {
                address acc = address();
                FactCursor oc = ordered_tree_cursor(src_tree, stride);
                while (true) {
                    address entry = ordered_tree_step(src_tree, stride, address_of(oc), 0);
                    if (entry == address()) { break; }
                    let orig = unsafe_position<ResidencyOriginPayload>(entry);
                    address added = address();
                    if (orig.tag == 2) {
                        ResidencyInput inp = ResidencyInput(0u64, empty_rows());
                        ResidencyInput src_inp = orig.input;
                        residency_input_clone(address_of(src_inp), address_of(inp));
                        residency_parts_extend(address_of(inp.fields), fields, count);
                        added = residency_from_input(address_of(inp));
                        residency_input_drop(address_of(inp));
                    } else if (orig.tag == 3) {
                        address tmp_out = alloc_bytes(ho.size);
                        build_projected_output(orig.output, fields, count, selection_map, host_ptr, tmp_out);
                        added = residency_from_output(tmp_out, ho);
                        ho.drop(tmp_out);
                        free_bytes(tmp_out);
                    } else if (orig.tag == 4) {
                        added = residency_concrete(ResidencyOriginTag::TaskTransfer);
                    } else {
                        added = residency_unknown();
                    }
                    merge_residency_owned(acc, added, ho, hc.possible);
                }
                unsafe_position<address>(cur.out_slot) = acc;
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

// --- 5. Unified residency_transform (mode: 0=at_call, 1=rebind, 2=output_bound) ---

struct OutputPending {
    address orig_output;
    address parent_bindings;
    address dst_node;
    OrderedTree new_args;
};

struct BindTfFrame {
    u32 stage;
    u32 pad;
    address a;
    address b;
    address c;
    address d;
    EvaluatedCondition cond;
};

void build_transformed_output(address orig_out, address parent_bindings, address new_args_ptr,
    u32 mode, address host_ptr, address dst_out) on cpu {
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (hc.wrap_shared_args == cfn<void,address,address>() || hp.drop == cfn<void,address>()
        || hpr.at_call == cfn<void,address,address,address>()
        || hpr.substitute == cfn<void,address,address,address>()
        || hpr.output_bound == cfn<void,address,address,address>()) { return; }
    residency_name_clone(orig_out, dst_out);
    unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(dst_out) + 24u64)) =
        unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(orig_out) + 24u64));
    residency_parts_clone(unsafe_address(address_bits(orig_out) + 40u64), unsafe_address(address_bits(dst_out) + 40u64));
    hc.wrap_shared_args(new_args_ptr, unsafe_address(address_bits(dst_out) + 64u64));

    OrderedTree new_bindings = empty_tree();
    address orig_bindings = unsafe_address(address_bits(orig_out) + 72u64);
    address tmp = alloc_bytes(hp.size);
    u64 pstride = proof_map_row_stride();
    FactCursor bc = ordered_tree_cursor(orig_bindings, pstride);
    while (true) {
        address e = ordered_tree_step(orig_bindings, pstride, address_of(bc), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        if (mode == 2) { hpr.output_bound(row.value, parent_bindings, tmp); }
        else if (mode == 1) { hpr.substitute(row.value, parent_bindings, tmp); }
        else { hpr.at_call(row.value, parent_bindings, tmp); }
        proof_map_insert_move(address_of(new_bindings), e, tmp, hp);
    }
    free_bytes(tmp);
    unsafe_position<OrderedTree>(unsafe_address(address_bits(dst_out) + 72u64)) = new_bindings;
}

void push_output_pending(inout Rows stack, u32 mode, address orig_output, address parent_bindings,
    address dst_node, address host_ptr) on cpu {
    let hc = host_core(host_ptr);
    if (hc.shared_args_tree == cfn<address,address>()) { return; }
    address pending = alloc_bytes(size_of<OutputPending>());
    unsafe_position<OutputPending>(pending) = OutputPending(orig_output, parent_bindings, dst_node, empty_tree());
    BindTfFrame fin = BindTfFrame(2, 0, pending, address(), address(), address(), EvaluatedCondition(address(), address()));
    push_elem(stack, address_of(fin), size_of<BindTfFrame>());

    address atree = hc.shared_args_tree(unsafe_address(address_bits(orig_output) + 64u64));
    u64 astride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(atree, astride);
    while (true) {
        address ae = ordered_tree_step(atree, astride, address_of(ac), 0);
        if (ae == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(ae);
        u64 d = residency_input_depth(row.key.fields.data, row.key.fields.count);
        address scoped = alloc_bytes(size_of<OrderedTree>());
        if (mode == 2) { residency_scoped_names(parent_bindings, d, scoped); }
        else { residency_scoped_indices(parent_bindings, d, host_ptr, scoped); }
        address key_copy = alloc_bytes(size_of<ResidencyInput>());
        residency_input_clone(ae, key_copy);
        address val_slot = alloc_bytes(8u64);
        unsafe_position<address>(val_slot) = address();
        BindTfFrame ins = BindTfFrame(3, 0, pending, key_copy, val_slot, scoped, EvaluatedCondition(address(), address()));
        BindTfFrame child = BindTfFrame(0, 0, row.value, scoped, val_slot, address(), EvaluatedCondition(address(), address()));
        push_elem(stack, address_of(ins), size_of<BindTfFrame>());
        push_elem(stack, address_of(child), size_of<BindTfFrame>());
    }
}

void transform_origins_leaf(inout Rows stack, u32 mode, address src_tree, address bindings_ctx,
    address out_slot, address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (ho.drop == cfn<void,address>() || ho.compare == cfn<i32,address,address>()
        || hpr.part_bind == cfn<void,address,address,u32,address>()) { return; }
    address out = residency_unknown();
    unsafe_position<address>(out_slot) = out;
    address otree = origins_tree(out);
    u64 stride = origin_row_stride();
    FactCursor oc = ordered_tree_cursor(src_tree, stride);
    while (true) {
        address entry = ordered_tree_step(src_tree, stride, address_of(oc), 0);
        if (entry == address()) { break; }
        let orig = unsafe_position<ResidencyOriginPayload>(entry);
        if (orig.tag == 2) {
            Rows new_fields = empty_rows();
            u64 pi = 0u64;
            while (pi < orig.input.fields.count) {
                address sp = unsafe_address(address_bits(orig.input.fields.data) + pi * size_of<ResidencyPart>());
                ResidencyPart mp = unsafe_position<ResidencyPart>(sp);
                if (mp.tag == 2 && u32(mp.first) != 0) {
                    if (mode == 2) { residency_part_output_bound(sp, bindings_ctx, address_of(mp)); }
                    else { hpr.part_bind(bindings_ctx, sp, mode, address_of(mp)); }
                }
                residency_parts_push(address_of(new_fields), address_of(mp));
                pi += 1u64;
            }
            ResidencyInput ni = ResidencyInput(orig.input.parameter, new_fields);
            residency_insert_input_origin(otree, address_of(ni), ho);
            residency_input_drop(address_of(ni));
        } else if (orig.tag == 3) {
            push_output_pending(stack, mode, orig.output, bindings_ctx, out, host_ptr);
        } else {
            ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
            residency_insert_concrete_origin(otree, ot, ho);
        }
    }
}

address run_transform_tree(address value, address bindings_ctx, u32 mode, address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hcd = host_conds(host_ptr);
    if (value == address() || ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()
        || hp.drop == cfn<void,address>() || hcd.at_call == cfn<void,address,address,address>()
        || hcd.substitute_indices == cfn<void,address,address,address>()) { return address(); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    BindTfFrame root = BindTfFrame(0, 0, value, bindings_ctx, out_slot, address(), EvaluatedCondition(address(), address()));
    push_elem(stack, address_of(root), size_of<BindTfFrame>());
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        BindTfFrame cur = unsafe_position<BindTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<BindTfFrame>()));
        if (cur.stage == 1) {
            address yes_v = unsafe_position<address>(cur.b);
            address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
            address cond_ptr = alloc_bytes(size_of<EvaluatedCondition>());
            unsafe_position<EvaluatedCondition>(cond_ptr) = cur.cond;
            unsafe_position<address>(cur.c) = build_residency_conditional(cond_ptr, yes_v, no_v, ho, hc.possible);
            free_bytes(cond_ptr);
            clause_release(cur.cond.no);
            clause_release(cur.cond.yes);
            residency_drop(no_v, ho.drop);
            residency_drop(yes_v, ho.drop);
            free_bytes(cur.b);
        } else if (cur.stage == 2) {
            let pending = unsafe_position<OutputPending>(cur.a);
            address tmp_out = alloc_bytes(ho.size);
            build_transformed_output(pending.orig_output, pending.parent_bindings,
                unsafe_address(address_bits(cur.a) + 24u64), mode, host_ptr, tmp_out);
            address tmp_res = residency_from_output(tmp_out, ho);
            ho.drop(tmp_out);
            free_bytes(tmp_out);
            residency_extend_origins(pending.dst_node, tmp_res, ho.size, ho.clone, ho.compare);
            residency_drop(tmp_res, ho.drop);
            free_bytes(cur.a);
        } else if (cur.stage == 3) {
            residency_arguments_insert(unsafe_address(address_bits(cur.a) + 24u64), cur.b,
                unsafe_position<address>(cur.c), ho);
            residency_input_drop(cur.b);
            free_bytes(cur.b);
            free_bytes(cur.c);
            if (mode == 2) { fact_tree_clear(cur.d); }
            else { proof_map_drop(cur.d, hp.drop); }
            free_bytes(cur.d);
        } else if (is_selected(cur.a)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            EvaluatedCondition mapped = EvaluatedCondition(address(), address());
            if (mode == 2) {
                rename_output_clauses(address_of(mapped),
                    OutputClauseSpan(selected_cond(cur.a), 2u64, OutputClauseLayout::Contiguous), cur.b);
            } else if (mode == 1) {
                hcd.substitute_indices(cur.b, selected_cond(cur.a), address_of(mapped));
            } else {
                hcd.at_call(cur.b, selected_cond(cur.a), address_of(mapped));
            }
            address box_mem = alloc_bytes(16u64);
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            BindTfFrame f1 = BindTfFrame(1, 0, address(), box_mem, cur.c, address(), mapped);
            BindTfFrame f2 = BindTfFrame(0, 0, sel.no, cur.b, unsafe_address(address_bits(box_mem) + 8u64), address(), EvaluatedCondition(address(), address()));
            BindTfFrame f3 = BindTfFrame(0, 0, sel.yes, cur.b, box_mem, address(), EvaluatedCondition(address(), address()));
            push_elem(stack, address_of(f1), size_of<BindTfFrame>());
            push_elem(stack, address_of(f2), size_of<BindTfFrame>());
            push_elem(stack, address_of(f3), size_of<BindTfFrame>());
        } else if (is_origins(cur.a)) {
            transform_origins_leaf(stack, mode, origins_tree(cur.a), cur.b, cur.c, host_ptr);
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

extern "C" address residency_at_call_v2(address value, address bindings_map, address host_ptr) on cpu {
    return run_transform_tree(value, bindings_map, 0, host_ptr);
}

extern "C" address residency_output_bound_v2(address value, address ob_tree, address host_ptr) on cpu {
    return run_transform_tree(value, ob_tree, 2, host_ptr);
}

// --- 6. Element index collection, element_indices_v2, scope_indices_v2 ---

struct IdxCollectCtx { address tree; u64 depth; u64 max_next; };

void insert_u64_index(address tree_ptr, u64 val) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = size_of<OrderedNode>() + 8u64;
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 cur = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (cur != 0u64) {
        u64 cell = base + (cur - 1u64) * stride;
        u64 existing = unsafe_position<u64>(unsafe_address(cell + hdr));
        if (val == existing) { return; }
        order = val < existing ? i32(-1) : i32(1);
        parent = cur;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        cur = order < i32(0) ? links.left : links.right;
    }
    address dst = ordered_tree_insert_slot(tree_ptr, stride, parent, order);
    unsafe_position<u64>(dst) = val;
}

extern "C" void residency_record_element_id(address ctx_ptr, address id_ptr) on cpu {
    let id = unsafe_position<IdentityKey>(id_ptr);
    if (id.kind != IdentityKind::ElementIndex) { return; }
    IdxCollectCtx ctx = unsafe_position<IdxCollectCtx>(ctx_ptr);
    if (id.first < ctx.depth) { return; }
    u64 adj = id.first - ctx.depth;
    if (ctx.tree != address()) { insert_u64_index(ctx.tree, adj); }
    if (adj + 1u64 > ctx.max_next) {
        ctx.max_next = adj + 1u64;
        unsafe_position<IdxCollectCtx>(ctx_ptr) = ctx;
    }
}

struct IdxFrame { address node; u64 depth; };

u64 collect_element_indices_v2(address value, address out_tree, address host_ptr) on cpu {
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    let hcd = host_conds(host_ptr);
    if (value == address() || hc.shared_args_tree == cfn<address,address>()
        || hcd.scalar_ids == cfn<void,address,address,cfn<void,address,address>>()
        || hpr.scalar_ids == cfn<void,address,address,cfn<void,address,address>>()
        || hcd.record_id == cfn<void,address,address>()) { return 0u64; }
    IdxCollectCtx ctx = IdxCollectCtx(out_tree, 0u64, 0u64);
    Rows stack = empty_rows();
    IdxFrame root = IdxFrame(value, 0u64);
    push_elem(stack, address_of(root), size_of<IdxFrame>());
    u64 ostride = origin_row_stride();
    u64 astride = argument_row_stride();
    u64 pstride = proof_map_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        IdxFrame cur = unsafe_position<IdxFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<IdxFrame>()));
        ctx.depth = cur.depth;
        if (is_selected(cur.node)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.node);
            hcd.scalar_ids(selected_cond(cur.node), address_of(ctx), hcd.record_id);
            if (sel.no != address()) { IdxFrame fn_ = IdxFrame(sel.no, cur.depth); push_elem(stack, address_of(fn_), size_of<IdxFrame>()); }
            if (sel.yes != address()) { IdxFrame fy = IdxFrame(sel.yes, cur.depth); push_elem(stack, address_of(fy), size_of<IdxFrame>()); }
        } else if (is_origins(cur.node)) {
            address tree = origins_tree(cur.node);
            FactCursor oc = ordered_tree_cursor(tree, ostride);
            while (true) {
                address entry = ordered_tree_step(tree, ostride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 2) {
                    u64 pi = 0u64;
                    while (pi < orig.input.fields.count) {
                        address sp = unsafe_address(address_bits(orig.input.fields.data) + pi * size_of<ResidencyPart>());
                        let p = unsafe_position<ResidencyPart>(sp);
                        if (p.tag == 2 && u32(p.first) != 0) {
                            SelectorKeyView sv = inspect_selector_key(unsafe_address(address_bits(sp) + 32u64));
                            address id_slot = sv.kind == 1 ? sv.base : operand_identity(sv.operand);
                            if (id_slot != address()) { residency_record_element_id(address_of(ctx), id_slot); }
                        }
                        pi += 1u64;
                    }
                } else if (orig.tag == 3) {
                    address obind = unsafe_address(address_bits(orig.output) + 72u64);
                    FactCursor bc = ordered_tree_cursor(obind, pstride);
                    while (true) {
                        address be = ordered_tree_step(obind, pstride, address_of(bc), 0);
                        if (be == address()) { break; }
                        hpr.scalar_ids(unsafe_position<ProofMapRow>(be).value, address_of(ctx), hcd.record_id);
                    }
                    address atree = hc.shared_args_tree(unsafe_address(address_bits(orig.output) + 64u64));
                    FactCursor ac = ordered_tree_cursor(atree, astride);
                    while (true) {
                        address ae = ordered_tree_step(atree, astride, address_of(ac), 0);
                        if (ae == address()) { break; }
                        let row = unsafe_position<ResidencyArgumentPayload>(ae);
                        if (row.value != address()) {
                            u64 d = residency_input_depth(row.key.fields.data, row.key.fields.count);
                            IdxFrame fa = IdxFrame(row.value, cur.depth + d);
                            push_elem(stack, address_of(fa), size_of<IdxFrame>());
                        }
                    }
                }
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    return ctx.max_next;
}

extern "C" u64 residency_max_element_index_v2(address value, address host_ptr) on cpu {
    return collect_element_indices_v2(value, address(), host_ptr);
}

extern "C" address residency_element_indices_v2(address value, address indices_map, address host_ptr) on cpu {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hpr = host_proofs(host_ptr);
    let hcd = host_conds(host_ptr);
    if (value == address() || ho.clone == cfn<void,address,address>() || ho.compare == cfn<i32,address,address>()
        || hp.clone == cfn<void,address,address>() || hp.drop == cfn<void,address>()
        || hpr.unnamed_affine == cfn<u32,address>() || hpr.with_identity == cfn<void,address,address>()
        || hpr.scalar_ids == cfn<void,address,address,cfn<void,address,address>>()
        || hcd.record_id == cfn<void,address,address>()) { return address(); }
    if (unsafe_position<OrderedTree>(indices_map).count == 0u64) {
        return residency_clone(value, ho.size, ho.clone, ho.compare);
    }
    u64 pstride = proof_map_row_stride();
    bool has_unnamed = false;
    FactCursor c0 = ordered_tree_cursor(indices_map, pstride);
    while (true) {
        address e = ordered_tree_step(indices_map, pstride, address_of(c0), 0);
        if (e == address()) { break; }
        if (hpr.unnamed_affine(unsafe_position<ProofMapRow>(e).value) != 0) { has_unnamed = true; break; }
    }
    if (!has_unnamed) { return run_transform_tree(value, indices_map, 1, host_ptr); }
    IdxCollectCtx ctx = IdxCollectCtx(address(), 0u64, collect_element_indices_v2(value, address(), host_ptr));
    FactCursor c1 = ordered_tree_cursor(indices_map, pstride);
    while (true) {
        address e = ordered_tree_step(indices_map, pstride, address_of(c1), 0);
        if (e == address()) { break; }
        residency_record_element_id(address_of(ctx), e);
        hpr.scalar_ids(unsafe_position<ProofMapRow>(e).value, address_of(ctx), hcd.record_id);
    }
    u64 next_id = ctx.max_next;
    OrderedTree cloned = empty_tree();
    proof_map_clone(indices_map, address_of(cloned), hp);
    address id_buf = alloc_bytes(size_of<IdentityKey>());
    FactCursor c2 = ordered_tree_cursor(address_of(cloned), pstride);
    while (true) {
        address e = ordered_tree_step(address_of(cloned), pstride, address_of(c2), 0);
        if (e == address()) { break; }
        address vp = unsafe_position<ProofMapRow>(e).value;
        if (hpr.unnamed_affine(vp) != 0) {
            unsafe_position<IdentityKey>(id_buf) = element_id_key(next_id);
            hpr.with_identity(vp, id_buf);
            next_id += 1u64;
        }
    }
    free_bytes(id_buf);
    address res = run_transform_tree(value, address_of(cloned), 1, host_ptr);
    proof_map_drop(address_of(cloned), hp.drop);
    return res;
}

extern "C" address residency_scope_indices_v2(address value, u64 depth, u64 bound, address host_ptr) on cpu {
    OrderedTree idxs = empty_tree();
    collect_element_indices_v2(value, address_of(idxs), host_ptr);
    OrderedTree names = empty_tree();
    u64 stride = size_of<OrderedNode>() + 8u64;
    FactCursor c = ordered_tree_cursor(address_of(idxs), stride);
    while (true) {
        address e = ordered_tree_step(address_of(idxs), stride, address_of(c), 0);
        if (e == address()) { break; }
        u64 idx = unsafe_position<u64>(e);
        if (idx >= bound) {
            write_binding_keys(address_of(names), element_id_key(idx), element_id_key(idx + depth));
        }
    }
    fact_tree_clear(address_of(idxs));
    address res = run_transform_tree(value, address_of(names), 2, host_ptr);
    fact_tree_clear(address_of(names));
    return res;
}

// --- 8. residency_select_elements & residency_assign_output ---

struct SelWalkFrame { address value; u32 is_owned; u32 pushed_part; u32 phase; u64 next_field; u64 field_count; };

extern "C" void residency_select_elements(address target, address incoming, address previous,
    address choice, u64 indices, usize residency_offset, usize elements_offset,
    address host_ptr, cfn<u32,address> maximum, cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field) {
    let ho = host_output(host_ptr);
    let hc = host_core(host_ptr);
    if (ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.possible == cfn<u32,address>()) { return; }
    Rows frames = empty_rows();
    Rows parts = empty_rows();
    SelWalkFrame f0 = SelWalkFrame(target, 0, 0, 0, 0u64, 0u64);
    push_elem(frames, address_of(f0), size_of<SelWalkFrame>());
    while (frames.count != 0u64) {
        u64 top = frames.count - 1u64;
        address top_slot = unsafe_address(address_bits(frames.data) + top * size_of<SelWalkFrame>());
        SelWalkFrame cur = unsafe_position<SelWalkFrame>(top_slot);
        if (cur.phase == 0) {
            address owned_value = address();
            if (cur.is_owned != 0) {
                owned_value = cur.value;
            } else {
                let ret = unsafe_position<BoxedPayload>(cur.value);
                address slot = unsafe_address(address_bits(cur.value) + 8u64);
                if (ret.tag == 2) {
                    u64 depth = residency_input_depth(parts.data, parts.count);
                    OrderedTree shifts = empty_tree();
                    u64 ii = 0u64;
                    while (ii < indices) {
                        write_binding_keys(address_of(shifts), element_id_key(ii), element_id_key(ii + depth));
                        ii += 1u64;
                    }
                    address renamed_ptr = alloc_bytes(size_of<EvaluatedCondition>());
                    unsafe_position<EvaluatedCondition>(renamed_ptr) = EvaluatedCondition(address(), address());
                    rename_output_clauses(renamed_ptr, OutputClauseSpan(choice, 2u64, OutputClauseLayout::Contiguous), address_of(shifts));
                    fact_tree_clear(address_of(shifts));
                    address loc_a = find_model_location(incoming, parts.data, parts.count, elements_offset, field);
                    address loc_b = find_model_location(previous, parts.data, parts.count, elements_offset, field);
                    address res_a = loc_a != address()
                        ? unsafe_position<address>(unsafe_address(address_bits(unsafe_position<address>(loc_a)) + residency_offset))
                        : address();
                    address res_b = loc_b != address()
                        ? unsafe_position<address>(unsafe_address(address_bits(unsafe_position<address>(loc_b)) + residency_offset))
                        : address();
                    address new_res = (loc_a != address() || loc_b != address())
                        ? build_residency_conditional(renamed_ptr, res_a, res_b, ho, hc.possible)
                        : address();
                    let renamed = unsafe_position<EvaluatedCondition>(renamed_ptr);
                    clause_release(renamed.no);
                    clause_release(renamed.yes);
                    free_bytes(renamed_ptr);
                    address target_res_slot = unsafe_address(address_bits(unsafe_position<address>(slot)) + residency_offset);
                    residency_drop(unsafe_position<address>(target_res_slot), ho.drop);
                    unsafe_position<address>(target_res_slot) = new_res;

                    address child = maximum(slot) != 0 ? element_known_ptr(ret.payload, elements_offset) : address();
                    if (child != address()) {
                        cur.phase = 2;
                        unsafe_position<SelWalkFrame>(top_slot) = cur;
                        ResidencyPart ep = ResidencyPart(1, 0, 0u64, 0u64, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                        residency_parts_push(address_of(parts), address_of(ep));
                        SelWalkFrame fc = SelWalkFrame(child, 0, 1, 0, 0u64, 0u64);
                        push_elem(frames, address_of(fc), size_of<SelWalkFrame>());
                    } else {
                        frames.count -= 1u64;
                        if (cur.pushed_part != 0) { parts.count -= 1u64; }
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
                unsafe_position<SelWalkFrame>(top_slot) = cur;
            }
        } else if (cur.phase == 1) {
            if (cur.next_field < cur.field_count) {
                u64 fi = cur.next_field;
                cur.next_field += 1u64;
                unsafe_position<SelWalkFrame>(top_slot) = cur;
                address child = field(cur.value, fi);
                if (child != address()) {
                    ResidencyPart fp = ResidencyPart(0, 0, 0u64, fi, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                    residency_parts_push(address_of(parts), address_of(fp));
                    SelWalkFrame fc = SelWalkFrame(child, 0, 1, 0, 0u64, 0u64);
                    push_elem(frames, address_of(fc), size_of<SelWalkFrame>());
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

extern "C" void residency_assign_output(address model, address fn_data, u64 fn_len, address kind_ptr,
    address shared_args_slot, address bindings_map, usize residency_offset, usize elements_offset,
    address host_ptr, cfn<u32,address> maximum, cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field) {
    let ho = host_output(host_ptr);
    let hp = host_proof(host_ptr);
    let hc = host_core(host_ptr);
    let hpr = host_proofs(host_ptr);
    if (ho.clone == cfn<void,address,address>() || ho.drop == cfn<void,address>()
        || ho.compare == cfn<i32,address,address>() || hc.clone_shared_args == cfn<void,address,address>()
        || hp.clone == cfn<void,address,address>() || hp.drop == cfn<void,address>()
        || hpr.identity_of == cfn<void,address,address>()) { return; }
    Rows frames = empty_rows();
    Rows parts = empty_rows();
    SelWalkFrame f0 = SelWalkFrame(model, 0, 0, 0, 0u64, 0u64);
    push_elem(frames, address_of(f0), size_of<SelWalkFrame>());
    address tmp_proof = alloc_bytes(hp.size);
    address key_buf = alloc_bytes(size_of<IdentityKey>());
    address tmp_out = alloc_bytes(ho.size);
    while (frames.count != 0u64) {
        u64 top = frames.count - 1u64;
        address top_slot = unsafe_address(address_bits(frames.data) + top * size_of<SelWalkFrame>());
        SelWalkFrame cur = unsafe_position<SelWalkFrame>(top_slot);
        if (cur.phase == 0) {
            address owned_value = address();
            if (cur.is_owned != 0) {
                owned_value = cur.value;
            } else {
                let ret = unsafe_position<BoxedPayload>(cur.value);
                address slot = unsafe_address(address_bits(cur.value) + 8u64);
                if (ret.tag == 2) {
                    residency_name_from_bytes(fn_data, fn_len, tmp_out);
                    unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(tmp_out) + 24u64)) =
                        unsafe_position<ResidencyOutputKind>(kind_ptr);
                    Rows cloned_parts = empty_rows();
                    if (parts.count != 0u64) { residency_parts_extend(address_of(cloned_parts), parts.data, parts.count); }
                    unsafe_position<Rows>(unsafe_address(address_bits(tmp_out) + 40u64)) = cloned_parts;
                    hc.clone_shared_args(shared_args_slot, unsafe_address(address_bits(tmp_out) + 64u64));
                    OrderedTree bmap = empty_tree();
                    proof_map_clone(bindings_map, address_of(bmap), hp);
                    u64 depth = residency_input_depth(parts.data, parts.count);
                    u64 di = 0u64;
                    while (di < depth) {
                        unsafe_position<IdentityKey>(key_buf) = element_id_key(di);
                        hpr.identity_of(key_buf, tmp_proof);
                        proof_map_insert_move(address_of(bmap), key_buf, tmp_proof, hp);
                        di += 1u64;
                    }
                    unsafe_position<OrderedTree>(unsafe_address(address_bits(tmp_out) + 72u64)) = bmap;
                    address new_res = residency_from_output(tmp_out, ho);
                    ho.drop(tmp_out);
                    address target_res_slot = unsafe_address(address_bits(unsafe_position<address>(slot)) + residency_offset);
                    residency_drop(unsafe_position<address>(target_res_slot), ho.drop);
                    unsafe_position<address>(target_res_slot) = new_res;

                    address child = maximum(slot) != 0 ? element_known_ptr(ret.payload, elements_offset) : address();
                    if (child != address()) {
                        cur.phase = 2;
                        unsafe_position<SelWalkFrame>(top_slot) = cur;
                        ResidencyPart ep = ResidencyPart(1, 0, 0u64, 0u64, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                        residency_parts_push(address_of(parts), address_of(ep));
                        SelWalkFrame fc = SelWalkFrame(child, 0, 1, 0, 0u64, 0u64);
                        push_elem(frames, address_of(fc), size_of<SelWalkFrame>());
                    } else {
                        frames.count -= 1u64;
                        if (cur.pushed_part != 0) { parts.count -= 1u64; }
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
                unsafe_position<SelWalkFrame>(top_slot) = cur;
            }
        } else if (cur.phase == 1) {
            if (cur.next_field < cur.field_count) {
                u64 fi = cur.next_field;
                cur.next_field += 1u64;
                unsafe_position<SelWalkFrame>(top_slot) = cur;
                address child = field(cur.value, fi);
                if (child != address()) {
                    ResidencyPart fp = ResidencyPart(0, 0, 0u64, fi, 0u64, array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
                    residency_parts_push(address_of(parts), address_of(fp));
                    SelWalkFrame fc = SelWalkFrame(child, 0, 1, 0, 0u64, 0u64);
                    push_elem(frames, address_of(fc), size_of<SelWalkFrame>());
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
    free_bytes(tmp_out);
    free_bytes(key_buf);
    free_bytes(tmp_proof);
    residency_parts_drop(address_of(parts));
    if (frames.data != address()) { free_bytes(frames.data); }
}
