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
import bootstrap.residency_algebra;
import bootstrap.residency_analysis;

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

void merge_residency_owned(inout address acc, address added, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (added == address()) { return; }
    if (acc == address()) { acc = added; return; }
    join_residency_into(acc, added, ops, possible);
    residency_drop(added, ops.drop);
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

// --- 1. residency_model_families ---

struct SimpleTfFrame { u32 stage; u32 pad; address a; address b; address out_slot; };

bool step_model_families(address stack_ptr, u64 depth, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    Rows stack = unsafe_position<Rows>(stack_ptr);
    if (stack.count == 0u64) { return false; }
    stack.count -= 1u64;
    SimpleTfFrame cur = unsafe_position<SimpleTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<SimpleTfFrame>()));
    if (cur.stage == 1) {
        address yes_v = unsafe_position<address>(cur.b);
        address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
        unsafe_position<address>(cur.out_slot) = build_residency_conditional(cur.a, yes_v, no_v, ops, possible);
        residency_drop(no_v, ops.drop);
        residency_drop(yes_v, ops.drop);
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
        u64 stride = origin_row_stride();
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
                residency_insert_input_origin(otree, address_of(ni), ops);
                residency_input_drop(address_of(ni));
            } else if (orig.tag == 3) {
                address tmp = residency_from_output(orig.output, ops);
                residency_extend_origins(out, tmp, ops.size, ops.clone, ops.compare);
                residency_drop(tmp, ops.drop);
            } else {
                ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                    : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                residency_insert_concrete_origin(otree, ot, ops);
            }
        }
        unsafe_position<address>(cur.out_slot) = out;
    }
    unsafe_position<Rows>(stack_ptr) = stack;
    return true;
}

extern "C" address residency_model_families(address value, u64 depth,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (value == address()) { return address(); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    SimpleTfFrame root = SimpleTfFrame(0, 0, value, address(), out_slot);
    push_elem(stack, address_of(root), size_of<SimpleTfFrame>());
    while (step_model_families(address_of(stack), depth, ops, possible)) {}
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

// --- 2. residency_with_aliases ---

struct AliasTfFrame {
    u32 stage;
    u32 owns_alias;
    address node;
    address alias_clause;
    address box_mem;
    address out_slot;
    EvaluatedCondition mapped;
};

bool step_with_aliases(address stack_ptr, ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,address> map_aliases) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(map_aliases) {
    Rows stack = unsafe_position<Rows>(stack_ptr);
    if (stack.count == 0u64) { return false; }
    stack.count -= 1u64;
    AliasTfFrame cur = unsafe_position<AliasTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<AliasTfFrame>()));
    if (cur.stage == 1) {
        address yes_v = unsafe_position<address>(cur.box_mem);
        address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.box_mem) + 8u64));
        address cond_ptr = alloc_bytes(size_of<EvaluatedCondition>());
        unsafe_position<EvaluatedCondition>(cond_ptr) = cur.mapped;
        unsafe_position<address>(cur.out_slot) = build_residency_conditional(cond_ptr, yes_v, no_v, ops, possible);
        free_bytes(cond_ptr);
        clause_release(cur.mapped.no);
        clause_release(cur.mapped.yes);
        residency_drop(no_v, ops.drop);
        residency_drop(yes_v, ops.drop);
        free_bytes(cur.box_mem);
    } else if (is_selected(cur.node)) {
        let sel = unsafe_position<ResidencySelectedNode>(cur.node);
        address yes_a = combine_clause_both(cur.alias_clause, sel.when.yes);
        address no_a = combine_clause_both(cur.alias_clause, sel.when.no);
        EvaluatedCondition mapped = EvaluatedCondition(address(), address());
        map_aliases(selected_cond(cur.node), address_of(cur.alias_clause), address_of(mapped));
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
        unsafe_position<address>(cur.out_slot) = residency_clone(cur.node, ops.size, ops.clone, ops.compare);
    }
    if (cur.owns_alias != 0) { clause_release(cur.alias_clause); }
    unsafe_position<Rows>(stack_ptr) = stack;
    return true;
}

extern "C" address residency_with_aliases(address value, address aliases,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,address> map_aliases) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(map_aliases) {
    if (value == address()) { return address(); }
    if (!is_selected(value)) { return residency_clone(value, ops.size, ops.clone, ops.compare); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    AliasTfFrame root = AliasTfFrame(0, 0, value, unsafe_position<address>(aliases), address(), out_slot, EvaluatedCondition(address(), address()));
    push_elem(stack, address_of(root), size_of<AliasTfFrame>());
    while (step_with_aliases(address_of(stack), ops, possible, map_aliases)) {}
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

// --- 3. residency_project ---

address project_origins_leaf(address src_tree, address fields, u64 count, address selection_ctx,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,u64,address,address> project_output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(project_output) {
    if (unsafe_position<OrderedTree>(src_tree).count == 0u64) { return residency_unknown(); }
    address acc = address();
    u64 stride = origin_row_stride();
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
            address tmp_out = alloc_bytes(ops.size);
            project_output(orig.output, fields, count, selection_ctx, tmp_out);
            added = residency_from_output(tmp_out, ops);
            ops.drop(tmp_out);
            free_bytes(tmp_out);
        } else if (orig.tag == 4) {
            added = residency_concrete(ResidencyOriginTag::TaskTransfer);
        } else {
            added = residency_unknown();
        }
        merge_residency_owned(acc, added, ops, possible);
    }
    return acc;
}

bool step_project(address stack_ptr, address fields, u64 count, address selection_ctx,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,u64,address,address> project_output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(project_output) {
    Rows stack = unsafe_position<Rows>(stack_ptr);
    if (stack.count == 0u64) { return false; }
    stack.count -= 1u64;
    SimpleTfFrame cur = unsafe_position<SimpleTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<SimpleTfFrame>()));
    if (cur.stage == 1) {
        address yes_v = unsafe_position<address>(cur.b);
        address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
        unsafe_position<address>(cur.out_slot) = build_residency_conditional(cur.a, yes_v, no_v, ops, possible);
        residency_drop(no_v, ops.drop);
        residency_drop(yes_v, ops.drop);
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
        unsafe_position<address>(cur.out_slot) = project_origins_leaf(origins_tree(cur.a), fields, count, selection_ctx, ops, possible, project_output);
    }
    unsafe_position<Rows>(stack_ptr) = stack;
    return true;
}

extern "C" address residency_project(address value, address fields, u64 count, address selection_ctx,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,u64,address,address> project_output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(project_output) {
    if (value == address()) { return address(); }
    if (count == 0u64) { return residency_clone(value, ops.size, ops.clone, ops.compare); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    SimpleTfFrame root = SimpleTfFrame(0, 0, value, address(), out_slot);
    push_elem(stack, address_of(root), size_of<SimpleTfFrame>());
    while (step_project(address_of(stack), fields, count, selection_ctx, ops, possible, project_output)) {}
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

// --- 4. Unified Iterative Tree Transform (mode 0 = pure-B OutputBindings, mode 1 = custom BindOps) ---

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

void push_output_pending(inout Rows stack, u32 ob_mode, address orig_output, address parent_bindings,
    address dst_node, ResidencyBindOps ops) on cpu
    requires nonzero(ops.shared_args_tree) {
    address pending = alloc_bytes(size_of<OutputPending>());
    unsafe_position<OutputPending>(pending) = OutputPending(orig_output, parent_bindings, dst_node, empty_tree());
    BindTfFrame fin = BindTfFrame(2, 0, pending, address(), address(), address(), EvaluatedCondition(address(), address()));
    push_elem(stack, address_of(fin), size_of<BindTfFrame>());

    address old_args = ops.shared_args_tree(unsafe_address(address_bits(orig_output) + ops.output_args_offset));
    u64 astride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(old_args, astride);
    while (true) {
        address ae = ordered_tree_step(old_args, astride, address_of(ac), 0);
        if (ae == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(ae);
        u64 depth = residency_input_depth(row.key.fields.data, row.key.fields.count);
        address scoped = address();
        if (ob_mode != 0) {
            scoped = alloc_bytes(size_of<OrderedTree>());
            residency_scoped_names(parent_bindings, depth, scoped);
        } else if (ops.scope_bindings != cfn<address,address,u64>()) {
            scoped = ops.scope_bindings(parent_bindings, depth);
        }
        address res_slot = alloc_bytes(8u64);
        unsafe_position<address>(res_slot) = address();
        address key_copy = alloc_bytes(size_of<ResidencyInput>());
        ResidencyInput src_k = row.key;
        residency_input_clone(address_of(src_k), key_copy);
        BindTfFrame ins = BindTfFrame(3, 0, pending, key_copy, res_slot, scoped, EvaluatedCondition(address(), address()));
        BindTfFrame child = BindTfFrame(0, 0, row.value, scoped, res_slot, address(), EvaluatedCondition(address(), address()));
        push_elem(stack, address_of(ins), size_of<BindTfFrame>());
        push_elem(stack, address_of(child), size_of<BindTfFrame>());
    }
}

void transform_origins_leaf(inout Rows stack, u32 ob_mode, address src_tree, address bindings_ctx,
    address out_slot, ResidencyBindOps ops) on cpu
    requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.shared_args_tree) {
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
                    if (ob_mode != 0) {
                        residency_part_output_bound(sp, bindings_ctx, address_of(mp));
                    } else if (ops.map_part != cfn<void,address,address,address>()) {
                        ops.map_part(bindings_ctx, sp, address_of(mp));
                    }
                }
                residency_parts_push(address_of(new_fields), address_of(mp));
                pi += 1u64;
            }
            ResidencyInput ni = ResidencyInput(orig.input.parameter, new_fields);
            residency_insert_input_origin(otree, address_of(ni), ops.output);
            residency_input_drop(address_of(ni));
        } else if (orig.tag == 3) {
            push_output_pending(stack, ob_mode, orig.output, bindings_ctx, out, ops);
        } else {
            ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
            residency_insert_concrete_origin(otree, ot, ops.output);
        }
    }
}

bool step_transform_tree(address stack_ptr, u32 ob_mode, ResidencyBindOps ops) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_output_with_args) {
    Rows stack = unsafe_position<Rows>(stack_ptr);
    if (stack.count == 0u64) { return false; }
    stack.count -= 1u64;
    BindTfFrame cur = unsafe_position<BindTfFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<BindTfFrame>()));
    if (cur.stage == 1) {
        address yes_v = unsafe_position<address>(cur.b);
        address no_v = unsafe_position<address>(unsafe_address(address_bits(cur.b) + 8u64));
        address cond_ptr = alloc_bytes(size_of<EvaluatedCondition>());
        unsafe_position<EvaluatedCondition>(cond_ptr) = cur.cond;
        unsafe_position<address>(cur.c) = build_residency_conditional(cond_ptr, yes_v, no_v, ops.output, ops.possible);
        free_bytes(cond_ptr);
        clause_release(cur.cond.no);
        clause_release(cur.cond.yes);
        residency_drop(no_v, ops.output.drop);
        residency_drop(yes_v, ops.output.drop);
        free_bytes(cur.b);
    } else if (cur.stage == 2) {
        let pending = unsafe_position<OutputPending>(cur.a);
        address tmp_out = alloc_bytes(ops.output.size);
        ops.map_output_with_args(pending.orig_output, pending.parent_bindings,
            unsafe_address(address_bits(cur.a) + 24u64), tmp_out);
        address tmp_res = residency_from_output(tmp_out, ops.output);
        ops.output.drop(tmp_out);
        free_bytes(tmp_out);
        residency_extend_origins(pending.dst_node, tmp_res, ops.output.size, ops.output.clone, ops.output.compare);
        residency_drop(tmp_res, ops.output.drop);
        free_bytes(cur.a);
    } else if (cur.stage == 3) {
        residency_arguments_insert(unsafe_address(address_bits(cur.a) + 24u64), cur.b,
            unsafe_position<address>(cur.c), ops.output);
        residency_input_drop(cur.b);
        free_bytes(cur.b);
        free_bytes(cur.c);
        if (ob_mode != 0) {
            fact_tree_clear(cur.d);
            free_bytes(cur.d);
        } else if (ops.drop_bindings != cfn<void,address>()) {
            ops.drop_bindings(cur.d);
        }
    } else if (is_selected(cur.a)) {
        let sel = unsafe_position<ResidencySelectedNode>(cur.a);
        EvaluatedCondition mapped = EvaluatedCondition(address(), address());
        if (ob_mode != 0) {
            rename_output_clauses(address_of(mapped),
                OutputClauseSpan(selected_cond(cur.a), 2u64, OutputClauseLayout::Contiguous), cur.b);
        } else if (ops.map_cond != cfn<void,address,address,address>()) {
            ops.map_cond(cur.b, selected_cond(cur.a), address_of(mapped));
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
        transform_origins_leaf(stack, ob_mode, origins_tree(cur.a), cur.b, cur.c, ops);
    }
    unsafe_position<Rows>(stack_ptr) = stack;
    return true;
}

address run_transform_tree(address value, address bindings_ctx, u32 ob_mode, ResidencyBindOps ops) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_output_with_args) {
    if (value == address()) { return address(); }
    address out_slot = alloc_bytes(8u64);
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    BindTfFrame root = BindTfFrame(0, 0, value, bindings_ctx, out_slot, address(), EvaluatedCondition(address(), address()));
    push_elem(stack, address_of(root), size_of<BindTfFrame>());
    while (step_transform_tree(address_of(stack), ob_mode, ops)) {}
    if (stack.data != address()) { free_bytes(stack.data); }
    address res = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return res;
}

extern "C" address residency_transform_bindings(address value, address bindings_ctx,
    ResidencyBindOps ops) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_cond) requires nonzero(ops.map_part)
    requires nonzero(ops.scope_bindings) requires nonzero(ops.drop_bindings)
    requires nonzero(ops.map_output_with_args) {
    return run_transform_tree(value, bindings_ctx, 0, ops);
}

extern "C" address residency_output_bound(address value, address bindings, usize output_args_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,address,address> map_output_with_args) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(shared_args_tree) requires nonzero(map_output_with_args) {
    ResidencyBindOps bops = ResidencyBindOps(ops, output_args_offset, possible, shared_args_tree,
        cfn<void,address,address,address>(), cfn<void,address,address,address>(),
        cfn<address,address,u64>(), cfn<void,address>(), map_output_with_args);
    return run_transform_tree(value, bindings, 1, bops);
}

// --- 5. residency_max_element_index & residency_scope_indices ---

struct IdxCollectCtx {
    address tree;
    u64 depth;
    u64 max_next;
};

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

u64 collect_element_indices(address value, address out_tree, usize output_args_offset,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,cfn<void,address,address>> visit_cond_ids,
    cfn<void,address,address,cfn<void,address,address>> visit_output_ids,
    cfn<void,address,address> record_id) on cpu
    requires nonzero(shared_args_tree) requires nonzero(visit_cond_ids)
    requires nonzero(visit_output_ids) requires nonzero(record_id) {
    if (value == address()) { return 0u64; }
    IdxCollectCtx ctx = IdxCollectCtx(out_tree, 0u64, 0u64);
    Rows stack = empty_rows();
    IdxFrame root = IdxFrame(value, 0u64);
    push_elem(stack, address_of(root), size_of<IdxFrame>());
    u64 ostride = origin_row_stride();
    u64 astride = argument_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        IdxFrame cur = unsafe_position<IdxFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<IdxFrame>()));
        ctx.depth = cur.depth;
        if (is_selected(cur.node)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.node);
            visit_cond_ids(selected_cond(cur.node), address_of(ctx), record_id);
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
                    visit_output_ids(orig.output, address_of(ctx), record_id);
                    address atree = shared_args_tree(unsafe_address(address_bits(orig.output) + output_args_offset));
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

extern "C" u64 residency_max_element_index(address value, usize output_args_offset,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,cfn<void,address,address>> visit_cond_ids,
    cfn<void,address,address,cfn<void,address,address>> visit_output_ids,
    cfn<void,address,address> record_id) on cpu
    requires nonzero(shared_args_tree) requires nonzero(visit_cond_ids)
    requires nonzero(visit_output_ids) requires nonzero(record_id) {
    return collect_element_indices(value, address(), output_args_offset, shared_args_tree,
        visit_cond_ids, visit_output_ids, record_id);
}

extern "C" address residency_scope_indices(address value, u64 depth, u64 bound, usize output_args_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,cfn<void,address,address>> visit_cond_ids,
    cfn<void,address,address,cfn<void,address,address>> visit_output_ids,
    cfn<void,address,address> record_id,
    cfn<void,address,address,address,address> map_output_with_args) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(shared_args_tree)
    requires nonzero(visit_cond_ids) requires nonzero(visit_output_ids)
    requires nonzero(record_id) requires nonzero(map_output_with_args) {
    OrderedTree idxs = empty_tree();
    collect_element_indices(value, address_of(idxs), output_args_offset, shared_args_tree,
        visit_cond_ids, visit_output_ids, record_id);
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
    address res = residency_output_bound(value, address_of(names), output_args_offset, ops, possible,
        shared_args_tree, map_output_with_args);
    fact_tree_clear(address_of(names));
    return res;
}

// --- 6. residency_select_elements (direct iterative walk, zero c_function!) ---

struct SelWalkFrame { address value; u32 is_owned; u32 pushed_part; u32 phase; u64 next_field; u64 field_count; };

void apply_select_at_dataset(address data_slot, address parts, u64 count, address incoming, address previous,
    address choice, u64 indices, usize residency_offset, usize elements_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible, cfn<address,address,u64> field) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(field) {
    u64 depth = 0u64;
    u64 pi = 0u64;
    while (pi < count) {
        if (unsafe_position<u32>(unsafe_address(address_bits(parts) + pi * size_of<ResidencyPart>())) == 1) {
            depth += 1u64;
        }
        pi += 1u64;
    }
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

    address loc_a = find_model_location(incoming, parts, count, elements_offset, field);
    address loc_b = find_model_location(previous, parts, count, elements_offset, field);
    address res_a = loc_a != address()
        ? unsafe_position<address>(unsafe_address(address_bits(unsafe_position<address>(loc_a)) + residency_offset))
        : address();
    address res_b = loc_b != address()
        ? unsafe_position<address>(unsafe_address(address_bits(unsafe_position<address>(loc_b)) + residency_offset))
        : address();
    address new_res = (loc_a != address() || loc_b != address())
        ? build_residency_conditional(renamed_ptr, res_a, res_b, ops, possible)
        : address();
    let renamed = unsafe_position<EvaluatedCondition>(renamed_ptr);
    clause_release(renamed.no);
    clause_release(renamed.yes);
    free_bytes(renamed_ptr);

    address target_res_slot = unsafe_address(address_bits(unsafe_position<address>(data_slot)) + residency_offset);
    residency_drop(unsafe_position<address>(target_res_slot), ops.drop);
    unsafe_position<address>(target_res_slot) = new_res;
}

extern "C" void residency_select_elements(address target, address incoming, address previous,
    address choice, u64 indices, usize residency_offset, usize elements_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<u32,address> maximum, cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(maximum) requires nonzero(owned) requires nonzero(field) {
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
                    apply_select_at_dataset(slot, parts.data, parts.count, incoming, previous, choice,
                        indices, residency_offset, elements_offset, ops, possible, field);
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

// --- 7. residency_bind_arguments ---

void insert_family_into(address tree_ptr, address input_ptr) on cpu {
    Rows proj = empty_rows();
    let src = unsafe_position<ResidencyInput>(input_ptr);
    residency_parts_project(src.fields.data, src.fields.count, ResidencyInputMode::Family, 0u64, address_of(proj));
    ResidencyInput fam = ResidencyInput(src.parameter, proj);
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 cur = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (cur != 0u64) {
        u64 cell = base + (cur - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = residency_input_compare(address_of(fam), entry);
        if (order == i32(0)) { residency_input_drop(address_of(fam)); return; }
        parent = cur;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        cur = order < i32(0) ? links.left : links.right;
    }
    address dst = ordered_tree_insert_slot(tree_ptr, stride, parent, order);
    unsafe_position<ResidencyInput>(dst) = fam;
}

void collect_input_families(address value, address families_tree) on cpu {
    if (value == address()) { return; }
    Rows stack = empty_rows();
    address root = value;
    push_elem(stack, address_of(root), size_of<address>());
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (is_selected(cur)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            if (sel.no != address()) { address p = sel.no; push_elem(stack, address_of(p), size_of<address>()); }
            if (sel.yes != address()) { address p = sel.yes; push_elem(stack, address_of(p), size_of<address>()); }
        } else if (is_origins(cur)) {
            address tree = origins_tree(cur);
            FactCursor oc = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 2) {
                    ResidencyInput inp = orig.input;
                    insert_family_into(families_tree, address_of(inp));
                }
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

void drop_family_set(address tree_ptr) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    FactCursor c = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address e = ordered_tree_step(tree_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        residency_input_drop(e);
    }
    fact_tree_clear(tree_ptr);
}

void bind_declared_entry(address prefix_ptr, address source_res, address declared, address actual,
    address bindings_ctx, address outputs_ctx, address result_tree, ResidencyBindOps ops,
    cfn<address,address,address,address,address> resolve_bound,
    cfn<address,address,address,address,u64,u64,u64> project_child_value) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_cond) requires nonzero(ops.map_part)
    requires nonzero(ops.scope_bindings) requires nonzero(ops.drop_bindings)
    requires nonzero(ops.map_output_with_args)
    requires nonzero(resolve_bound) requires nonzero(project_child_value) {
    let prefix = unsafe_position<ResidencyInput>(prefix_ptr);
    u64 prefix_len = prefix.fields.count;
    u64 prefix_depth = residency_input_depth(prefix.fields.data, prefix_len);
    address scoped = ops.scope_bindings(bindings_ctx, prefix_depth);
    address value = residency_transform_bindings(source_res, scoped, ops);
    ops.drop_bindings(scoped);

    address root_resolved = resolve_bound(value, actual, outputs_ctx, address());
    residency_arguments_insert(result_tree, prefix_ptr, root_resolved, ops.output);

    OrderedTree families = empty_tree();
    collect_input_families(value, address_of(families));

    u64 fstride = size_of<OrderedNode>() + size_of<ResidencyInput>();
    u64 astride = argument_row_stride();
    ResidencyInput child = ResidencyInput(0u64, empty_rows());
    residency_input_clone(prefix_ptr, address_of(child));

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
            u64 fields = child.fields.count;
            while (fields > prefix_len) {
                residency_parts_truncate(address_of(child.fields), fields);
                if (residency_arguments_get(declared, address_of(child)) != address()) { break; }
                fields -= 1u64;
            }
            if (fields == prefix_len) {
                residency_parts_truncate(address_of(child.fields), prefix_len);
                residency_parts_extend(address_of(child.fields), suffix_ptr, suffix_count);
                Rows model = empty_rows();
                u64 model_depth = residency_parts_project(child.fields.data, child.fields.count,
                    ResidencyInputMode::Model, 0u64, address_of(model));
                u64 depth = model_depth - prefix_depth;
                address projected = project_child_value(value, address_of(model), address_of(child),
                    prefix_depth, depth, prefix_len);
                residency_parts_drop(address_of(model));
                address resolved = resolve_bound(projected, actual, outputs_ctx, address());
                residency_drop(projected, ops.output.drop);
                residency_arguments_insert(result_tree, address_of(child), resolved, ops.output);
            }
        }
    }
    residency_input_drop(address_of(child));
    drop_family_set(address_of(families));
    residency_drop(value, ops.output.drop);
}

extern "C" void residency_bind_arguments(address declared, address actual, address bindings_ctx,
    address outputs_ctx, address result_tree, ResidencyBindOps ops,
    cfn<address,address,address,address,address> resolve_bound,
    cfn<address,address,address,address,u64,u64,u64> project_child_value) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_cond) requires nonzero(ops.map_part)
    requires nonzero(ops.scope_bindings) requires nonzero(ops.drop_bindings)
    requires nonzero(ops.map_output_with_args)
    requires nonzero(resolve_bound) requires nonzero(project_child_value) {
    u64 stride = argument_row_stride();
    FactCursor dc = ordered_tree_cursor(declared, stride);
    while (true) {
        address de = ordered_tree_step(declared, stride, address_of(dc), 0);
        if (de == address()) { break; }
        let row = unsafe_position<ResidencyArgumentPayload>(de);
        bind_declared_entry(de, row.value, declared, actual, bindings_ctx, outputs_ctx, result_tree,
            ops, resolve_bound, project_child_value);
    }
}
