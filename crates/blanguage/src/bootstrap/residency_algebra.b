module bootstrap.residency_algebra;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_order;
import bootstrap.condition_evaluation;
import bootstrap.residency_store;

struct SelBranch { address cond; address yes; address no; };

SelBranch sel_branch(address node) on cpu {
    if (node == address() || unsafe_position<u32>(node) != 2) {
        return SelBranch(address(), address(), address());
    }
    let n = unsafe_position<ResidencySelectedNode>(node);
    return SelBranch(unsafe_address(address_bits(node) + 8u64), n.yes, n.no);
}

address origins_tree(address node) on cpu {
    if (node == address() || unsafe_position<u32>(node) != 1) { return address(); }
    return unsafe_address(address_bits(node) + 8u64);
}

ConditionOrderRoots condition_roots(address when) on cpu {
    return ConditionOrderRoots(when, unsafe_address(address_bits(when) + size_of<address>()));
}

bool condition_exclusive(address when, cfn<u32,address> possible) on cpu requires nonzero(possible) {
    let c = unsafe_position<EvaluatedCondition>(when);
    let both = combine_clause_both(c.no, c.yes);
    let result = possible(address_of(both)) == 0;
    clause_release(both);
    return result;
}

bool same_residency_condition(address a, address b) on cpu {
    return a != address() && b != address() && equal_condition_structure(condition_roots(a), condition_roots(b));
}

enum ChoiceAction:u32 { Absent=0; Yes=1; No=2; Join=3; Select=4; };

ChoiceAction choose_condition_action(address when, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    let c = unsafe_position<EvaluatedCondition>(when);
    address no_c = c.no;
    address yes_c = c.yes;
    if (possible(address_of(no_c)) == 0 && possible(address_of(yes_c)) == 0) { return ChoiceAction::Absent; }
    let no_source = clause_source(address_of(no_c));
    let yes_source = clause_source(address_of(yes_c));
    if (no_source.kind == 0 && yes_source.kind != 0) { return ChoiceAction::Yes; }
    if (no_source.kind != 0 && yes_source.kind == 0) { return ChoiceAction::No; }
    if (no_source.kind == 1 && no_source.empty != 0 && yes_source.kind == 1 && yes_source.empty != 0) {
        return ChoiceAction::Join;
    }
    return ChoiceAction::Select;
}

bool earlier_exclusive(address candidate, address limit, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    return candidate != address()
        && compare_proof_condition(condition_roots(candidate), condition_roots(limit)) < i32(0)
        && condition_exclusive(candidate, possible);
}

u32 choose_split_mask(address when, address left_cond, address right_cond, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    bool left_ok = earlier_exclusive(left_cond, when, possible);
    bool right_ok = earlier_exclusive(right_cond, when, possible);
    if (!left_ok && !right_ok) { return 0; }
    if (left_ok && !right_ok) { return 1; }
    if (!left_ok && right_ok) { return 2; }
    i32 cmp = compare_proof_condition(condition_roots(left_cond), condition_roots(right_cond));
    if (cmp < i32(0)) { return 1; }
    if (cmp > i32(0)) { return 2; }
    return 3;
}

// kind: 0=cond(when, yes_val, no_val, out_slot), 1=join(left_slot, right_val),
//       2=drop_two(slot_a, slot_b), 3=commit_join(left_slot, out_slot, yes_slot, no_slot),
//       4=cond_from_slots(when, yes_slot, no_slot, out_slot),
//       5=cond_peel(when, yes_val, no_val, out_slot),
//       6=cond_emit_excl(when, lv, rv, out_slot),
//       7=cond_emit_non_excl(when, lv, rv, out_slot)
struct AlgebraFrame {
    u32 kind;
    address a;
    address b;
    address c;
    address d;
};

struct AlgebraStack { address data; u64 len; u64 cap; };

void ensure_algebra_cap(address stack_ptr, u64 need) on cpu {
    AlgebraStack s = unsafe_position<AlgebraStack>(stack_ptr);
    if (need <= s.cap) { return; }
    while (s.cap < need) { s.cap = s.cap * 2u64; }
    s.data = realloc_bytes(s.data, s.cap * size_of<AlgebraFrame>());
    unsafe_position<AlgebraStack>(stack_ptr) = s;
}

void push_algebra(address stack_ptr, AlgebraFrame frame) on cpu {
    AlgebraStack s = unsafe_position<AlgebraStack>(stack_ptr);
    ensure_algebra_cap(stack_ptr, s.len + 1u64);
    s = unsafe_position<AlgebraStack>(stack_ptr);
    unsafe_position<AlgebraFrame>(unsafe_address(address_bits(s.data) + s.len * size_of<AlgebraFrame>())) = frame;
    s.len += 1u64;
    unsafe_position<AlgebraStack>(stack_ptr) = s;
}

void push_four_algebra(address stack_ptr, AlgebraFrame f0, AlgebraFrame f1, AlgebraFrame f2, AlgebraFrame f3) on cpu {
    AlgebraStack s = unsafe_position<AlgebraStack>(stack_ptr);
    ensure_algebra_cap(stack_ptr, s.len + 4u64);
    s = unsafe_position<AlgebraStack>(stack_ptr);
    u64 stride = size_of<AlgebraFrame>();
    u64 base = address_bits(s.data) + s.len * stride;
    unsafe_position<AlgebraFrame>(unsafe_address(base)) = f0;
    unsafe_position<AlgebraFrame>(unsafe_address(base + stride)) = f1;
    unsafe_position<AlgebraFrame>(unsafe_address(base + stride * 2u64)) = f2;
    unsafe_position<AlgebraFrame>(unsafe_address(base + stride * 3u64)) = f3;
    s.len += 4u64;
    unsafe_position<AlgebraStack>(stack_ptr) = s;
}

bool pop_algebra(address stack_ptr, address frame_out) on cpu {
    AlgebraStack s = unsafe_position<AlgebraStack>(stack_ptr);
    if (s.len == 0u64) { return false; }
    s.len -= 1u64;
    unsafe_position<AlgebraFrame>(frame_out) = unsafe_position<AlgebraFrame>(
        unsafe_address(address_bits(s.data) + s.len * size_of<AlgebraFrame>()));
    unsafe_position<AlgebraStack>(stack_ptr) = s;
    return true;
}

address alloc_addr_slot(address init) on cpu {
    address slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(slot) = init;
    return slot;
}

void drop_addr_slot(address slot, cfn<void,address> drop_out) on cpu requires nonzero(drop_out) {
    residency_drop(unsafe_position<address>(slot), drop_out);
    free_bytes(slot);
}

void step_conditional_action(address stack_ptr, address when, address yes, address no, address output,
    u64 out_size, cfn<void,address,address> clone_out, cfn<i32,address,address> cmp_out, cfn<u32,address> possible) on cpu
    requires nonzero(clone_out) requires nonzero(cmp_out) requires nonzero(possible) {
    let action = choose_condition_action(when, possible);
    if (action == ChoiceAction::Absent) { unsafe_position<address>(output) = address(); return; }
    if (action == ChoiceAction::Yes || action == ChoiceAction::No || action == ChoiceAction::Join) {
        address src = action == ChoiceAction::No ? no : yes;
        unsafe_position<address>(output) = residency_clone(src, out_size, clone_out, cmp_out);
        if (action == ChoiceAction::Join) {
            push_algebra(stack_ptr, AlgebraFrame(1, output, no, address(), address()));
        }
        return;
    }
    push_algebra(stack_ptr, AlgebraFrame(5, when, yes, no, output));
}

void step_conditional_peel(address stack_ptr, address when, address yes, address no, address output,
    cfn<i32,address,address> cmp_out, cfn<u32,address> possible) on cpu
    requires nonzero(cmp_out) requires nonzero(possible) {
    SelBranch lb = sel_branch(yes);
    SelBranch rb = sel_branch(no);
    if (same_residency_condition(rb.cond, when) && residency_compare(yes, rb.yes, cmp_out) == i32(0)) {
        push_algebra(stack_ptr, AlgebraFrame(5, when, yes, rb.no, output));
        return;
    }
    if (same_residency_condition(lb.cond, when) && residency_compare(no, lb.no, cmp_out) == i32(0)) {
        push_algebra(stack_ptr, AlgebraFrame(5, when, lb.yes, no, output));
        return;
    }
    if (condition_exclusive(when, possible)) {
        address lv = same_residency_condition(lb.cond, when) ? lb.yes : yes;
        address rv = same_residency_condition(rb.cond, when) ? rb.no : no;
        push_algebra(stack_ptr, AlgebraFrame(6, when, lv, rv, output));
    } else {
        push_algebra(stack_ptr, AlgebraFrame(7, when, yes, no, output));
    }
}

void step_conditional_emit(address stack_ptr, address when, address lv, address rv, address output, bool exclusive,
    u64 out_size, cfn<void,address,address> clone_out, cfn<i32,address,address> cmp_out, cfn<u32,address> possible) on cpu
    requires nonzero(clone_out) requires nonzero(cmp_out) requires nonzero(possible) {
    if (residency_compare(lv, rv, cmp_out) == i32(0)) {
        unsafe_position<address>(output) = residency_clone(lv, out_size, clone_out, cmp_out);
        return;
    }
    SelBranch lb = sel_branch(lv);
    SelBranch rb = sel_branch(rv);
    u32 mask = exclusive ? choose_split_mask(when, lb.cond, rb.cond, possible) : 0;
    if (mask == 0) {
        address cy = residency_clone(lv, out_size, clone_out, cmp_out);
        address cn = residency_clone(rv, out_size, clone_out, cmp_out);
        unsafe_position<address>(output) = residency_make_selected(when, cy, cn);
        return;
    }
    address first = (mask & 1) != 0 ? lb.cond : rb.cond;
    address yy = (mask & 1) != 0 ? lb.yes : lv;
    address yn = (mask & 1) != 0 ? lb.no : lv;
    address ny = (mask & 2) != 0 ? rb.yes : rv;
    address nn = (mask & 2) != 0 ? rb.no : rv;
    address yes_slot = alloc_addr_slot(address());
    address no_slot = alloc_addr_slot(address());
    push_four_algebra(stack_ptr,
        AlgebraFrame(2, yes_slot, no_slot, address(), address()),
        AlgebraFrame(4, first, yes_slot, no_slot, output),
        AlgebraFrame(0, when, yn, nn, no_slot),
        AlgebraFrame(0, when, yy, ny, yes_slot));
}

void step_join_frame(address stack_ptr, address left_slot, address right,
    u64 out_size, cfn<void,address,address> clone_out, cfn<void,address> drop_out,
    cfn<i32,address,address> cmp_out, cfn<u32,address> possible) on cpu
    requires nonzero(clone_out) requires nonzero(drop_out) requires nonzero(cmp_out) requires nonzero(possible) {
    address left = unsafe_position<address>(left_slot);
    if (residency_compare(left, right, cmp_out) == i32(0) || right == address()) { return; }
    if (left == address()) { unsafe_position<address>(left_slot) = residency_clone(right, out_size, clone_out, cmp_out); return; }
    address lt = origins_tree(left);
    address rt = origins_tree(right);
    if (lt != address() && rt != address()) {
        if (unsafe_position<OrderedTree>(lt).count == 0u64 || unsafe_position<OrderedTree>(rt).count == 0u64) {
            residency_drop(left, drop_out);
            unsafe_position<address>(left_slot) = residency_unknown();
        } else {
            residency_extend_origins(left, right, out_size, clone_out, cmp_out);
        }
        return;
    }
    SelBranch lb = sel_branch(left);
    SelBranch rb = sel_branch(right);
    bool split_left = lb.cond != address()
        && (rb.cond == address() || compare_proof_condition(condition_roots(lb.cond), condition_roots(rb.cond)) <= i32(0));
    address pivot = split_left ? lb.cond : rb.cond;
    address left_yes = split_left ? lb.yes : left;
    address left_no = split_left ? lb.no : left;
    bool split_right = !split_left || (rb.cond != address() && same_residency_condition(rb.cond, pivot) && condition_exclusive(pivot, possible));
    address right_yes = split_right ? rb.yes : right;
    address right_no = split_right ? rb.no : right;
    address yes_slot = alloc_addr_slot(residency_clone(left_yes, out_size, clone_out, cmp_out));
    address no_slot = alloc_addr_slot(residency_clone(left_no, out_size, clone_out, cmp_out));
    address out_slot = alloc_addr_slot(address());
    push_four_algebra(stack_ptr,
        AlgebraFrame(3, left_slot, out_slot, yes_slot, no_slot),
        AlgebraFrame(4, pivot, yes_slot, no_slot, out_slot),
        AlgebraFrame(1, no_slot, right_no, address(), address()),
        AlgebraFrame(1, yes_slot, right_yes, address(), address()));
}

bool step_algebra_stack(address stack_ptr, u64 out_size,
    cfn<void,address,address> clone_out, cfn<void,address> drop_out,
    cfn<i32,address,address> cmp_out, cfn<u32,address> possible) on cpu
    requires nonzero(clone_out) requires nonzero(drop_out) requires nonzero(cmp_out) requires nonzero(possible) {
    AlgebraStack s = unsafe_position<AlgebraStack>(stack_ptr);
    if (s.len == 0u64) { return false; }
    s.len -= 1u64;
    AlgebraFrame cur = unsafe_position<AlgebraFrame>(unsafe_address(address_bits(s.data) + s.len * size_of<AlgebraFrame>()));
    unsafe_position<AlgebraStack>(stack_ptr) = s;
    if (cur.kind == 0 || cur.kind == 4) {
        address y = cur.kind == 4 ? unsafe_position<address>(cur.b) : cur.b;
        address n = cur.kind == 4 ? unsafe_position<address>(cur.c) : cur.c;
        step_conditional_action(stack_ptr, cur.a, y, n, cur.d, out_size, clone_out, cmp_out, possible);
    } else if (cur.kind == 5) {
        step_conditional_peel(stack_ptr, cur.a, cur.b, cur.c, cur.d, cmp_out, possible);
    } else if (cur.kind == 6 || cur.kind == 7) {
        step_conditional_emit(stack_ptr, cur.a, cur.b, cur.c, cur.d, cur.kind == 6, out_size, clone_out, cmp_out, possible);
    } else if (cur.kind == 1) {
        step_join_frame(stack_ptr, cur.a, cur.b, out_size, clone_out, drop_out, cmp_out, possible);
    } else if (cur.kind == 2) {
        drop_addr_slot(cur.b, drop_out);
        drop_addr_slot(cur.a, drop_out);
    } else {
        residency_drop(unsafe_position<address>(cur.a), drop_out);
        unsafe_position<address>(cur.a) = unsafe_position<address>(cur.b);
        free_bytes(cur.b);
        drop_addr_slot(cur.d, drop_out);
        drop_addr_slot(cur.c, drop_out);
    }
    return true;
}

void run_residency_algebra(AlgebraFrame initial, u64 out_size,
    cfn<void,address,address> clone_out, cfn<void,address> drop_out,
    cfn<i32,address,address> cmp_out, cfn<u32,address> possible) on cpu
    requires nonzero(clone_out) requires nonzero(drop_out) requires nonzero(cmp_out) requires nonzero(possible) {
    address stack_ptr = alloc_bytes(size_of<AlgebraStack>());
    address buf = alloc_bytes(8u64 * size_of<AlgebraFrame>());
    unsafe_position<AlgebraFrame>(buf) = initial;
    unsafe_position<AlgebraStack>(stack_ptr) = AlgebraStack(buf, 1u64, 8u64);
    while (step_algebra_stack(stack_ptr, out_size, clone_out, drop_out, cmp_out, possible)) {}
    free_bytes(unsafe_position<AlgebraStack>(stack_ptr).data);
    free_bytes(stack_ptr);
}

extern "C" address build_residency_conditional(address when, address yes, address no,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    address out_slot = alloc_addr_slot(address());
    run_residency_algebra(AlgebraFrame(0, when, yes, no, out_slot), ops.size, ops.clone, ops.drop, ops.compare, possible);
    address result = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return result;
}

extern "C" void join_residency_into(inout address left, address right,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    address left_slot = alloc_addr_slot(left);
    run_residency_algebra(AlgebraFrame(1, left_slot, right, address(), address()), ops.size, ops.clone, ops.drop, ops.compare, possible);
    left = unsafe_position<address>(left_slot);
    free_bytes(left_slot);
}