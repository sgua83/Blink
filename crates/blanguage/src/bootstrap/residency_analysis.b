module bootstrap.residency_analysis;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_order;
import bootstrap.condition_evaluation;
import bootstrap.residency_input_store;
import bootstrap.residency_requirements;
import bootstrap.residency_store;
import bootstrap.residency_algebra;

struct ResidencyHeader { u32 tag; u32 pad; };
struct BoxedPayloadLayout { u32 tag; u32 pad; address payload; };
enum ReturnedTag:u32 { Unit=0; Value=1; Dataset=2; OwnedValue=3; };

bool is_selected(address node) on cpu {
    return node != address() && unsafe_position<u32>(node) == 2;
}

bool is_origins(address node) on cpu {
    return node != address() && unsafe_position<u32>(node) == 1;
}

address origins_tree(address node) on cpu {
    return unsafe_address(address_bits(node) + 8u64);
}

address selected_cond(address node) on cpu {
    return unsafe_address(address_bits(node) + 8u64);
}

address element_known(address data, usize elements_offset) on cpu {
    let elements = unsafe_position<BoxedPayloadLayout>(unsafe_address(address_bits(data) + elements_offset));
    return elements.tag == 1 ? elements.payload : address();
}

void push_addr(inout Rows stack, address item) on cpu {
    if (stack.count + 1u64 > stack.capacity) {
        u64 cap = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = stack.capacity == 0u64 ? alloc_bytes(cap * size_of<address>()) : realloc_bytes(stack.data, cap * size_of<address>());
        stack.capacity = cap;
    }
    unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>())) = item;
    stack.count += 1u64;
}

extern "C" void select_residency_input(address parts, u64 count, address output,
    cfn<void,address,address,u64> emit) on cpu requires nonzero(emit) {
    u64 index = count;
    u64 ordinal = 0u64;
    while (index != 0u64) {
        index -= 1u64;
        address part = unsafe_address(address_bits(parts) + index * size_of<ResidencyPart>());
        if (unsafe_position<ResidencyInputPart>(part) != ResidencyInputPart::Field) {
            emit(output, part, ordinal);
            ordinal += 1u64;
        }
    }
}

void merge_residency_owned(inout address target, address incoming, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (target == address()) {
        target = incoming;
    } else {
        join_residency_into(target, incoming, ops, possible);
        residency_drop(incoming, ops.drop);
    }
}

struct UnderFrame {
    u32 stage;
    u32 owns_path;
    address a;
    address b;
    address c;
};

void push_under(inout Rows stack, UnderFrame frame) on cpu {
    if (stack.count + 1u64 > stack.capacity) {
        u64 cap = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = stack.capacity == 0u64 ? alloc_bytes(cap * size_of<UnderFrame>()) : realloc_bytes(stack.data, cap * size_of<UnderFrame>());
        stack.capacity = cap;
    }
    unsafe_position<UnderFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<UnderFrame>())) = frame;
    stack.count += 1u64;
}

extern "C" address residency_under(address value, address path,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (!is_selected(value)) { return residency_clone(value, ops.size, ops.clone, ops.compare); }
    address out_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    push_under(stack, UnderFrame(0, 0, value, unsafe_position<address>(path), out_slot));
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        UnderFrame cur = unsafe_position<UnderFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<UnderFrame>()));
        if (cur.stage == 1) {
            address box_mem = cur.b;
            address yes_val = unsafe_position<address>(box_mem);
            address no_val = unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64));
            unsafe_position<address>(cur.c) = build_residency_conditional(cur.a, yes_val, no_val, ops, possible);
            residency_drop(no_val, ops.drop);
            residency_drop(yes_val, ops.drop);
            free_bytes(box_mem);
        } else {
            address node = cur.a;
            address cur_path = cur.b;
            if (is_selected(node)) {
                let sel = unsafe_position<ResidencySelectedNode>(node);
                address cond = selected_cond(node);
                let truth = condition_truth_in(cond, address_of(cur_path), possible);
                if (truth == PathTruth::Unknown) {
                    address box_mem = alloc_bytes(2u64 * size_of<address>());
                    unsafe_position<address>(box_mem) = address();
                    unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
                    address yes_path = combine_clause_both(cur_path, sel.when.yes);
                    address no_path = combine_clause_both(cur_path, sel.when.no);
                    push_under(stack, UnderFrame(1, 0, cond, box_mem, cur.c));
                    push_under(stack, UnderFrame(0, 1, sel.no, no_path, unsafe_address(address_bits(box_mem) + 8u64)));
                    push_under(stack, UnderFrame(0, 1, sel.yes, yes_path, box_mem));
                } else {
                    address next_node = truth == PathTruth::True ? sel.yes : sel.no;
                    push_under(stack, UnderFrame(0, cur.owns_path, next_node, cur_path, cur.c));
                    cur.owns_path = 0;
                }
            } else {
                unsafe_position<address>(cur.c) = residency_clone(node, ops.size, ops.clone, ops.compare);
            }
            if (cur.owns_path != 0) { clause_release(cur_path); }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address result = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return result;
}

extern "C" address resolve_path_residency(address context, address value,
    ResidencyOutputOps ops,
    cfn<u32,address,address> truth,
    cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(truth) requires nonzero(possible) {
    if (!is_selected(value)) { return residency_clone(value, ops.size, ops.clone, ops.compare); }
    address out_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    push_under(stack, UnderFrame(0, 0, value, address(), out_slot));
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        UnderFrame cur = unsafe_position<UnderFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<UnderFrame>()));
        if (cur.stage == 1) {
            address box_mem = cur.b;
            address yes_val = unsafe_position<address>(box_mem);
            address no_val = unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64));
            unsafe_position<address>(cur.c) = build_residency_conditional(cur.a, yes_val, no_val, ops, possible);
            residency_drop(no_val, ops.drop);
            residency_drop(yes_val, ops.drop);
            free_bytes(box_mem);
        } else {
            address node = cur.a;
            bool split = false;
            while (is_selected(node)) {
                let sel = unsafe_position<ResidencySelectedNode>(node);
                address cond = selected_cond(node);
                u32 res = truth(context, cond);
                if (res == 2) {
                    address box_mem = alloc_bytes(2u64 * size_of<address>());
                    unsafe_position<address>(box_mem) = address();
                    unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
                    push_under(stack, UnderFrame(1, 0, cond, box_mem, cur.c));
                    push_under(stack, UnderFrame(0, 0, sel.no, address(), unsafe_address(address_bits(box_mem) + 8u64)));
                    push_under(stack, UnderFrame(0, 0, sel.yes, address(), box_mem));
                    split = true;
                    break;
                }
                node = res == 1 ? sel.yes : sel.no;
            }
            if (!split) {
                unsafe_position<address>(cur.c) = residency_clone(node, ops.size, ops.clone, ops.compare);
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address result = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return result;
}

// --- Direct Pure-B Queries on Residency & Requirements ---

ResidencyTarget physical_residency_target(address value) on cpu {
    if (!is_origins(value)) { return ResidencyTarget::Compute; }
    address tree = origins_tree(value);
    if (unsafe_position<OrderedTree>(tree).count == 0u64) { return ResidencyTarget::Compute; }
    u64 stride = origin_row_stride();
    u32 seen = 0;
    ResidencyTarget found = ResidencyTarget::Compute;
    FactCursor cursor = ordered_tree_cursor(tree, stride);
    while (true) {
        address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        u32 tag = unsafe_position<ResidencyOriginPayload>(entry).tag;
        ResidencyTarget cur = ResidencyTarget::Compute;
        if (tag == 0 || tag == 4) { cur = ResidencyTarget::Cpu; }
        else if (tag == 1) { cur = ResidencyTarget::Gpu; }
        if (cur == ResidencyTarget::Compute) { return ResidencyTarget::Compute; }
        if (seen == 0) { found = cur; seen = 1; }
        else if (found != cur) { return ResidencyTarget::Compute; }
    }
    return found;
}

bool equivalent_residency(address left, address right, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.compare) {
    if (residency_compare(left, right, ops.compare) == i32(0)) { return true; }
    ResidencyTarget lt = physical_residency_target(left);
    return lt != ResidencyTarget::Compute && physical_residency_target(right) == lt;
}

enum ResidencyCheckMode:u32 { Known=0; Require=1; Query=2; };
struct ResidencyVisit {
    address value;
    address path;
    address wanted;
    ResidencyTarget target;
    ResidencyCheckMode mode;
    u32 deferred;
};
struct ResidencyVisitResult { u32 accepted; u32 deferred; };
struct ResidencyWalkFrame { address value; address path; u32 owned; };

struct OriginsCheckOutcome { u32 accepted; u32 deferred; };

u32 check_origins_known(address tree, ResidencyTarget target) on cpu {
    if (unsafe_position<OrderedTree>(tree).count == 0u64) { return 0; }
    u64 stride = origin_row_stride();
    FactCursor oc = ordered_tree_cursor(tree, stride);
    while (true) {
        address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
        if (entry == address()) { break; }
        u32 tag = unsafe_position<ResidencyOriginPayload>(entry).tag;
        if (tag == 0 || tag == 1 || tag == 4) {
            ResidencyTarget ot = tag == 1 ? ResidencyTarget::Gpu : ResidencyTarget::Cpu;
            if (target != ot) { return 0; }
        }
    }
    return 1;
}

OriginsCheckOutcome check_origin_entry(address entry, address path_ptr, address required_tree, ResidencyVisit visit,
    u32 deferred_in, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(overlaps) {
    bool query = visit.mode == ResidencyCheckMode::Query;
    u32 tag = unsafe_position<ResidencyOriginPayload>(entry).tag;
    if (tag == 0 || tag == 1 || tag == 4) {
        ResidencyTarget ot = tag == 1 ? ResidencyTarget::Gpu : ResidencyTarget::Cpu;
        return OriginsCheckOutcome(u32(visit.target == ot || (query && overlaps(path_ptr) == 0)), deferred_in);
    }
    if (tag == 3) {
        return OriginsCheckOutcome(u32(query && overlaps(path_ptr) == 0), deferred_in);
    }
    ResidencyInput inp = unsafe_position<ResidencyOriginPayload>(entry).input;
    u32 deferred = deferred_in;
    bool do_admit = visit.mode == ResidencyCheckMode::Require;
    if (!do_admit) {
        bool has_wanted = visit.wanted != address();
        bool matches = has_wanted && residency_input_compare(visit.wanted, address_of(inp)) == i32(0);
        if ((deferred == 0 || matches) && (has_wanted || overlaps(path_ptr) != 0)) {
            deferred = 1;
            do_admit = matches;
        }
    }
    u32 ok = do_admit ? residency_requirements_admit(required_tree, address_of(inp), visit.target, path_ptr, possible, overlaps) : 1;
    return OriginsCheckOutcome(ok, deferred);
}

OriginsCheckOutcome check_origins_leaf(address tree, address path_ptr, address required_tree, ResidencyVisit visit,
    u32 deferred_in, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) {
    if (visit.mode == ResidencyCheckMode::Known) {
        return OriginsCheckOutcome(check_origins_known(tree, visit.target), deferred_in);
    }
    if (overlaps == cfn<u32,address>()) { return OriginsCheckOutcome(0, deferred_in); }
    if (unsafe_position<OrderedTree>(tree).count == 0u64) {
        return OriginsCheckOutcome(u32(visit.mode == ResidencyCheckMode::Query && overlaps(path_ptr) == 0), deferred_in);
    }
    u64 stride = origin_row_stride();
    u32 deferred = deferred_in;
    FactCursor oc = ordered_tree_cursor(tree, stride);
    while (true) {
        address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
        if (entry == address()) { break; }
        let out = check_origin_entry(entry, path_ptr, required_tree, visit, deferred, possible, overlaps);
        deferred = out.deferred;
        if (out.accepted == 0) { return OriginsCheckOutcome(0, deferred); }
    }
    return OriginsCheckOutcome(1, deferred);
}

ResidencyVisitResult check_residency(address required_tree, ResidencyVisit visit,
    cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(visit.value, unsafe_position<address>(visit.path), 0);
    u32 deferred = visit.deferred;
    u32 accepted = 1;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (accepted != 0 && (visit.mode == ResidencyCheckMode::Query || possible(address_of(cur.path)) != 0)) {
            if (is_selected(cur.value)) {
                let sel = unsafe_position<ResidencySelectedNode>(cur.value);
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, sel.when.no);
                address yes_path = combine_clause_both(cur.path, sel.when.yes);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.yes, yes_path, 1);
                len += 2u64;
            } else if (is_origins(cur.value)) {
                let out = check_origins_leaf(origins_tree(cur.value), address_of(cur.path), required_tree, visit, deferred, possible, overlaps);
                accepted = out.accepted;
                deferred = out.deferred;
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return ResidencyVisitResult(accepted, deferred);
}

extern "C" u32 residency_known(address value, ResidencyTarget target, address path,
    cfn<u32,address> possible) on cpu requires nonzero(possible) {
    let visit = ResidencyVisit(value, path, address(), target, ResidencyCheckMode::Known, 0);
    return check_residency(address(), visit, possible, cfn<u32,address>()).accepted;
}

struct CompareWalkFrame { address left; address right; address path; u32 owned; };
struct CompareSplit { address cond; address yes_left; address yes_right; address no_left; address no_right; };

CompareSplit compare_split_pair(address cur_left, address cur_right) on cpu {
    if (is_selected(cur_left)) {
        let s = unsafe_position<ResidencySelectedNode>(cur_left);
        return CompareSplit(selected_cond(cur_left), s.yes, cur_right, s.no, cur_right);
    }
    if (is_selected(cur_right)) {
        let s = unsafe_position<ResidencySelectedNode>(cur_right);
        return CompareSplit(selected_cond(cur_right), cur_left, s.yes, cur_left, s.no);
    }
    return CompareSplit(address(), address(), address(), address(), address());
}

u32 compare_residency_leaf(address cur_left, address cur_right, address path_ptr, u32 leaf_mode,
    address required_tree, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) {
    if (leaf_mode == 2) {
        return overlaps != cfn<u32,address>() && overlaps(path_ptr) == 0 ? 1 : 0;
    }
    if (leaf_mode != 1 || overlaps == cfn<u32,address>()) { return 0; }
    ResidencyTarget lt = physical_residency_target(cur_left);
    if (lt != ResidencyTarget::Compute) {
        let v = ResidencyVisit(cur_right, path_ptr, address(), lt, ResidencyCheckMode::Require, 0);
        return check_residency(required_tree, v, possible, overlaps).accepted;
    }
    ResidencyTarget rt = physical_residency_target(cur_right);
    if (rt != ResidencyTarget::Compute) {
        let v = ResidencyVisit(cur_left, path_ptr, address(), rt, ResidencyCheckMode::Require, 0);
        return check_residency(required_tree, v, possible, overlaps).accepted;
    }
    return 1;
}

u32 compare_residency(address left, address right, address path, u32 leaf_mode, address required_tree,
    ResidencyOutputOps ops, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(ops.compare) requires nonzero(possible) {
    address stack = alloc_bytes(4u64 * size_of<CompareWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<CompareWalkFrame>(stack) = CompareWalkFrame(left, right, unsafe_position<address>(path), 0);
    u32 same = 1;
    while (len != 0u64) {
        len -= 1u64;
        CompareWalkFrame cur = unsafe_position<CompareWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<CompareWalkFrame>()));
        if (same != 0 && possible(address_of(cur.path)) != 0
            && address_bits(cur.left) != address_bits(cur.right)
            && !equivalent_residency(cur.left, cur.right, ops)) {
            CompareSplit split = compare_split_pair(cur.left, cur.right);
            if (split.cond != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<CompareWalkFrame>());
                }
                let c = unsafe_position<EvaluatedCondition>(split.cond);
                address no_path = combine_clause_both(cur.path, c.no);
                address yes_path = combine_clause_both(cur.path, c.yes);
                unsafe_position<CompareWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<CompareWalkFrame>())) = CompareWalkFrame(split.no_left, split.no_right, no_path, 1);
                unsafe_position<CompareWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<CompareWalkFrame>())) = CompareWalkFrame(split.yes_left, split.yes_right, yes_path, 1);
                len += 2u64;
            } else if (compare_residency_leaf(cur.left, cur.right, address_of(cur.path), leaf_mode, required_tree, possible, overlaps) == 0) {
                same = 0;
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return same;
}

bool residency_is_physical(address value, ResidencyTarget target, address path,
    cfn<u32,address> possible) on cpu requires nonzero(possible) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(value, unsafe_position<address>(path), 0);
    bool ok = true;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (ok && possible(address_of(cur.path)) != 0 && physical_residency_target(cur.value) != target) {
            if (is_selected(cur.value)) {
                let sel = unsafe_position<ResidencySelectedNode>(cur.value);
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, sel.when.no);
                address yes_path = combine_clause_both(cur.path, sel.when.yes);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.yes, yes_path, 1);
                len += 2u64;
            } else {
                ok = false;
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return ok;
}

extern "C" u32 residency_known_at(address value, ResidencyTarget target, address path,
    address uses, usize count, usize stride,
    usize at_value_offset, usize at_path_offset, usize at_target_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.compare) requires nonzero(possible) {
    if (target == ResidencyTarget::Compute) { return 0; }
    if (residency_is_physical(value, target, path, possible)) { return 1; }
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 0) {
            ResidencyTarget actual = unsafe_position<ResidencyTarget>(unsafe_address(address_bits(item) + at_target_offset));
            if (actual == target) {
                address when_clause = unsafe_address(address_bits(item) + at_path_offset);
                address neg = negate_graph(when_clause);
                array<address, 2> guard = array<address, 2>(neg, unsafe_position<address>(when_clause));
                bool implied = condition_truth_in(address_of(guard), path, possible) == PathTruth::True;
                clause_release(neg);
                if (implied) {
                    address used = unsafe_position<address>(unsafe_address(address_bits(item) + at_value_offset));
                    if (compare_residency(value, used, path, 0, address(), ops, possible, cfn<u32,address>()) != 0) {
                        return 1;
                    }
                }
            }
        }
        index += 1u64;
    }
    return 0;
}

extern "C" void visit_residency_inputs(address value, address context,
    cfn<void,address,address> emit) on cpu requires nonzero(emit) {
    if (value == address()) { return; }
    Rows stack = empty_rows();
    push_addr(stack, value);
    u64 stride = origin_row_stride();
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (is_selected(cur)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            if (sel.no != address()) { push_addr(stack, sel.no); }
            if (sel.yes != address()) { push_addr(stack, sel.yes); }
        } else if (is_origins(cur)) {
            address tree = origins_tree(cur);
            FactCursor oc = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 2) {
                    ResidencyInput inp = orig.input;
                    emit(context, address_of(inp));
                }
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

extern "C" void collect_query_value_key(address context, address value, address path, address wanted,
    cfn<void,address,KeyOriginProjection,address> append,
    cfn<void,address,address> finish_group) on cpu
    requires nonzero(append) requires nonzero(finish_group) {
    if (value == address()) { return; }
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(value, unsafe_position<address>(path), 0);
    u64 stride = origin_row_stride();
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (is_selected(cur.value)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.value);
            if (len + 2u64 > cap) {
                cap = cap * 2u64;
                stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
            }
            address no_path = combine_clause_both(cur.path, sel.when.no);
            address yes_path = combine_clause_both(cur.path, sel.when.yes);
            unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.no, no_path, 1);
            unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.yes, yes_path, 1);
            len += 2u64;
        } else if (is_origins(cur.value)) {
            address tree = origins_tree(cur.value);
            FactCursor oc = ordered_tree_cursor(tree, stride);
            while (true) {
                address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 2) {
                    ResidencyInput inp = orig.input;
                    address matched = wanted != address() && residency_input_starts_with(wanted, address_of(inp)) != 0 ? address_of(inp) : address();
                    append(context, KeyOriginProjection::Input, matched);
                } else if (orig.tag == 3) {
                    append(context, KeyOriginProjection::Output, orig.output);
                } else {
                    append(context, KeyOriginProjection::Concrete, entry);
                }
            }
            finish_group(context, address_of(cur.path));
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
}

// --- Source Resolution & Bind & Inference & Loop Check ---

void resolve_source_origins_leaf(address context, address tree, address path_ptr, address out_slot,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<u32,address,address,address,address> output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(output) {
    if (unsafe_position<OrderedTree>(tree).count == 0u64) {
        residency_drop(unsafe_position<address>(out_slot), ops.drop);
        unsafe_position<address>(out_slot) = residency_unknown();
        return;
    }
    u64 stride = origin_row_stride();
    FactCursor oc = ordered_tree_cursor(tree, stride);
    while (true) {
        address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
        if (entry == address()) { break; }
        let orig = unsafe_position<ResidencyOriginPayload>(entry);
        if (orig.tag == 3) {
            output(context, path_ptr, out_slot, orig.output);
        } else {
            address added = address();
            if (orig.tag == 2) {
                ResidencyInput inp = orig.input;
                added = residency_from_input(address_of(inp));
            } else {
                ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                    : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                added = residency_concrete(ot);
            }
            address acc = unsafe_position<address>(out_slot);
            merge_residency_owned(acc, added, ops, possible);
            unsafe_position<address>(out_slot) = acc;
        }
    }
}

void resolve_source_materialize(address context, address value, address path, address result_slot,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<u32,address,address,address,address> output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(output) {
    Rows stack = empty_rows();
    push_under(stack, UnderFrame(0, 0, value, unsafe_position<address>(path), result_slot));
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        UnderFrame cur = unsafe_position<UnderFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<UnderFrame>()));
        if (cur.stage == 1) {
            address box_mem = cur.b;
            address yes_val = unsafe_position<address>(box_mem);
            address no_val = unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64));
            unsafe_position<address>(cur.c) = build_residency_conditional(cur.a, yes_val, no_val, ops, possible);
            residency_drop(no_val, ops.drop);
            residency_drop(yes_val, ops.drop);
            free_bytes(box_mem);
        } else {
            if (cur.owns_path == 0 || possible(address_of(cur.b)) != 0) {
                address current = cur.a;
                address cur_path = cur.b;
                if (is_selected(current)) {
                    let sel = unsafe_position<ResidencySelectedNode>(current);
                    address cond = selected_cond(current);
                    let truth = condition_truth_in(cond, address_of(cur_path), possible);
                    if (truth == PathTruth::Unknown) {
                        address box_mem = alloc_bytes(2u64 * size_of<address>());
                        unsafe_position<address>(box_mem) = address();
                        unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
                        address yes_path = combine_clause_both(cur_path, sel.when.yes);
                        address no_path = combine_clause_both(cur_path, sel.when.no);
                        push_under(stack, UnderFrame(1, 0, cond, box_mem, cur.c));
                        push_under(stack, UnderFrame(0, 1, sel.no, no_path, unsafe_address(address_bits(box_mem) + 8u64)));
                        push_under(stack, UnderFrame(0, 1, sel.yes, yes_path, box_mem));
                    } else {
                        address next_node = truth == PathTruth::True ? sel.yes : sel.no;
                        push_under(stack, UnderFrame(0, cur.owns_path, next_node, cur_path, cur.c));
                        cur.owns_path = 0;
                    }
                } else if (is_origins(current)) {
                    resolve_source_origins_leaf(context, origins_tree(current), address_of(cur_path), cur.c, ops, possible, output);
                }
            }
            if (cur.owns_path != 0) { clause_release(cur.b); }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
}

u32 probe_source_origins_leaf(address context, address tree, address path_ptr,
    cfn<u32,address,address,address,address> output) on cpu requires nonzero(output) {
    if (unsafe_position<OrderedTree>(tree).count == 0u64) { return 1; }
    u64 stride = origin_row_stride();
    FactCursor oc = ordered_tree_cursor(tree, stride);
    while (true) {
        address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
        if (entry == address()) { break; }
        let orig = unsafe_position<ResidencyOriginPayload>(entry);
        if (orig.tag != 3 || output(context, path_ptr, address(), orig.output) != 0) { return 1; }
    }
    return 0;
}

u32 resolve_source_probe(address context, address value, address path,
    cfn<u32,address> possible,
    cfn<u32,address,address,address,address> output) on cpu
    requires nonzero(possible) requires nonzero(output) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(value, unsafe_position<address>(path), 0);
    u32 found = 0;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (found == 0 && (cur.owned == 0 || possible(address_of(cur.path)) != 0)) {
            if (is_selected(cur.value)) {
                let sel = unsafe_position<ResidencySelectedNode>(cur.value);
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, sel.when.no);
                address yes_path = combine_clause_both(cur.path, sel.when.yes);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(sel.yes, yes_path, 1);
                len += 2u64;
            } else if (is_origins(cur.value)) {
                found = probe_source_origins_leaf(context, origins_tree(cur.value), address_of(cur.path), output);
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return found;
}

extern "C" u32 resolve_residency_source(address context, address value, address path, address result_slot,
    u32 check_root, ResidencyOutputOps ops,
    cfn<u32,address> possible,
    cfn<u32,address,address,address,address> output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(output) {
    if (check_root != 0 && possible(path) == 0) { return 0; }
    if (result_slot != address()) {
        resolve_source_materialize(context, value, path, result_slot, ops, possible, output);
        return 0;
    }
    return resolve_source_probe(context, value, path, possible, output);
}

extern "C" u32 bind_residency(address arguments, address value, u32 materialize, inout address result,
    ResidencyOutputOps ops,
    cfn<u32,address> possible,
    cfn<u32,address,address,address> bind_input,
    cfn<void,address,address,address> bind_output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(bind_input) requires nonzero(bind_output) {
    if (value == address()) { return 0; }
    u64 stride = origin_row_stride();
    if (!is_selected(value)) {
        address tree = origins_tree(value);
        u64 count = unsafe_position<OrderedTree>(tree).count;
        if (count == 0u64) {
            if (materialize != 0) {
                residency_drop(result, ops.drop);
                result = residency_unknown();
            }
            return 1;
        }
        FactCursor oc = ordered_tree_cursor(tree, stride);
        if (materialize == 0 && count == 1u64) {
            address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
            if (entry != address() && unsafe_position<ResidencyOriginPayload>(entry).tag == 2) {
                ResidencyInput inp = unsafe_position<ResidencyOriginPayload>(entry).input;
                address tmp = address();
                u32 present = bind_input(arguments, address_of(inp), address_of(tmp));
                residency_drop(tmp, ops.drop);
                return present;
            }
            return 1;
        }
        address out_slot = alloc_bytes(size_of<address>());
        unsafe_position<address>(out_slot) = result;
        while (true) {
            address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
            if (entry == address()) { break; }
            let orig = unsafe_position<ResidencyOriginPayload>(entry);
            if (orig.tag == 2) {
                ResidencyInput inp = orig.input;
                bind_input(arguments, address_of(inp), out_slot);
            } else if (orig.tag == 3) {
                bind_output(arguments, orig.output, out_slot);
            } else {
                ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                    : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                address acc = unsafe_position<address>(out_slot);
                merge_residency_owned(acc, residency_concrete(ot), ops, possible);
                unsafe_position<address>(out_slot) = acc;
            }
        }
        result = unsafe_position<address>(out_slot);
        free_bytes(out_slot);
        return u32(result != address());
    }
    address out_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(out_slot) = materialize != 0 ? result : address();
    Rows stack = empty_rows();
    push_under(stack, UnderFrame(0, 0, value, address(), out_slot));
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        UnderFrame cur = unsafe_position<UnderFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<UnderFrame>()));
        if (cur.stage == 1) {
            address box_mem = cur.b;
            address yes_val = unsafe_position<address>(box_mem);
            address no_val = unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64));
            unsafe_position<address>(cur.c) = build_residency_conditional(cur.a, yes_val, no_val, ops, possible);
            residency_drop(no_val, ops.drop);
            residency_drop(yes_val, ops.drop);
            free_bytes(box_mem);
        } else if (is_selected(cur.a)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            address box_mem = alloc_bytes(2u64 * size_of<address>());
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            push_under(stack, UnderFrame(1, 0, selected_cond(cur.a), box_mem, cur.c));
            push_under(stack, UnderFrame(0, 0, sel.no, address(), unsafe_address(address_bits(box_mem) + 8u64)));
            push_under(stack, UnderFrame(0, 0, sel.yes, address(), box_mem));
        } else if (is_origins(cur.a)) {
            address tree = origins_tree(cur.a);
            if (unsafe_position<OrderedTree>(tree).count == 0u64) {
                residency_drop(unsafe_position<address>(cur.c), ops.drop);
                unsafe_position<address>(cur.c) = residency_unknown();
            } else {
                FactCursor oc = ordered_tree_cursor(tree, stride);
                while (true) {
                    address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
                    if (entry == address()) { break; }
                    let orig = unsafe_position<ResidencyOriginPayload>(entry);
                    if (orig.tag == 2) {
                        ResidencyInput inp = orig.input;
                        bind_input(arguments, address_of(inp), cur.c);
                    } else if (orig.tag == 3) {
                        bind_output(arguments, orig.output, cur.c);
                    } else {
                        ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                            : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
                        address acc = unsafe_position<address>(cur.c);
                        merge_residency_owned(acc, residency_concrete(ot), ops, possible);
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
    if (materialize != 0) { result = built; }
    else { residency_drop(built, ops.drop); }
    return bound;
}

extern "C" address infer_residency_uses(address outputs, address required_tree,
    address uses, usize count, usize stride,
    usize at_value_offset, usize at_path_offset, usize at_target_offset,
    usize same_before_offset, usize same_after_offset, usize same_path_offset,
    ResidencyOutputOps ops,
    cfn<u32,address,address,address,address> evaluate,
    cfn<u32,address> possible,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(evaluate) requires nonzero(possible) requires nonzero(overlaps) {
    address eval0 = alloc_bytes(size_of<address>());
    address eval1 = alloc_bytes(size_of<address>());
    unsafe_position<address>(eval0) = address();
    unsafe_position<address>(eval1) = address();
    address failed = address();
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        u32 tag = unsafe_position<u32>(item);
        if (tag == 0) {
            address first = unsafe_address(address_bits(item) + at_value_offset);
            address path = unsafe_address(address_bits(item) + at_path_offset);
            ResidencyTarget target = unsafe_position<ResidencyTarget>(unsafe_address(address_bits(item) + at_target_offset));
            if (evaluate(outputs, first, path, eval0) != 0) {
                let visit = ResidencyVisit(unsafe_position<address>(eval0), path, address(), target, ResidencyCheckMode::Require, 0);
                if (check_residency(required_tree, visit, possible, overlaps).accepted == 0) {
                    failed = item;
                    break;
                }
            }
        } else {
            address first = unsafe_address(address_bits(item) + same_before_offset);
            address second = unsafe_address(address_bits(item) + same_after_offset);
            address path = unsafe_address(address_bits(item) + same_path_offset);
            if (evaluate(outputs, first, path, eval0) != 0 && evaluate(outputs, second, path, eval1) != 0) {
                if (compare_residency(unsafe_position<address>(eval0), unsafe_position<address>(eval1), path, 1,
                    required_tree, ops, possible, overlaps) == 0) {
                    failed = item;
                    break;
                }
            }
        }
        index += 1u64;
    }
    residency_drop(unsafe_position<address>(eval1), ops.drop);
    residency_drop(unsafe_position<address>(eval0), ops.drop);
    free_bytes(eval1);
    free_bytes(eval0);
    return failed;
}

address apply_target_guards(address required_tree, address input, ResidencyTarget rt, address current_in,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    address row = residency_requirements_find(required_tree, input, rt);
    if (row == address()) { return current_in; }
    address current = current_in;
    address guards = unsafe_address(address_bits(row) + 40u64);
    u64 gstride = guard_row_stride();
    FactCursor gc = ordered_tree_cursor(guards, gstride);
    while (true) {
        address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
        if (ge == address()) { break; }
        address physical = residency_concrete(rt == ResidencyTarget::Cpu ? ResidencyOriginTag::Cpu : ResidencyOriginTag::Gpu);
        address next = build_residency_conditional(ge, physical, current, ops, possible);
        residency_drop(physical, ops.drop);
        residency_drop(current, ops.drop);
        current = next;
    }
    return current;
}

address refine_input_with_requirements(address required_tree, address input, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    address current = residency_from_input(input);
    current = apply_target_guards(required_tree, input, ResidencyTarget::Compute, current, ops, possible);
    current = apply_target_guards(required_tree, input, ResidencyTarget::Cpu, current, ops, possible);
    current = apply_target_guards(required_tree, input, ResidencyTarget::Gpu, current, ops, possible);
    return current;
}

address refine_origins_leaf(address required_tree, address tree, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (unsafe_position<OrderedTree>(tree).count == 0u64) { return residency_unknown(); }
    u64 stride = origin_row_stride();
    address acc = address();
    FactCursor oc = ordered_tree_cursor(tree, stride);
    while (true) {
        address entry = ordered_tree_step(tree, stride, address_of(oc), 0);
        if (entry == address()) { break; }
        let orig = unsafe_position<ResidencyOriginPayload>(entry);
        address added = address();
        if (orig.tag == 2) {
            ResidencyInput inp = orig.input;
            added = refine_input_with_requirements(required_tree, address_of(inp), ops, possible);
        } else if (orig.tag == 3) {
            added = residency_from_output(orig.output, ops);
        } else {
            ResidencyOriginTag ot = orig.tag == 0 ? ResidencyOriginTag::Cpu
                : (orig.tag == 1 ? ResidencyOriginTag::Gpu : ResidencyOriginTag::TaskTransfer);
            added = residency_concrete(ot);
        }
        merge_residency_owned(acc, added, ops, possible);
    }
    return acc;
}

address refine_loop_residency(address required_tree, address value, ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible) {
    if (value == address()) { return address(); }
    address out_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(out_slot) = address();
    Rows stack = empty_rows();
    push_under(stack, UnderFrame(0, 0, value, address(), out_slot));
    while (stack.count != 0u64) {
        stack.count -= 1u64;
        UnderFrame cur = unsafe_position<UnderFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<UnderFrame>()));
        if (cur.stage == 1) {
            address box_mem = cur.b;
            address yes_val = unsafe_position<address>(box_mem);
            address no_val = unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64));
            unsafe_position<address>(cur.c) = build_residency_conditional(cur.a, yes_val, no_val, ops, possible);
            residency_drop(no_val, ops.drop);
            residency_drop(yes_val, ops.drop);
            free_bytes(box_mem);
        } else if (is_selected(cur.a)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur.a);
            address box_mem = alloc_bytes(2u64 * size_of<address>());
            unsafe_position<address>(box_mem) = address();
            unsafe_position<address>(unsafe_address(address_bits(box_mem) + 8u64)) = address();
            push_under(stack, UnderFrame(1, 0, selected_cond(cur.a), box_mem, cur.c));
            push_under(stack, UnderFrame(0, 0, sel.no, address(), unsafe_address(address_bits(box_mem) + 8u64)));
            push_under(stack, UnderFrame(0, 0, sel.yes, address(), box_mem));
        } else if (is_origins(cur.a)) {
            unsafe_position<address>(cur.c) = refine_origins_leaf(required_tree, origins_tree(cur.a), ops, possible);
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    address result = unsafe_position<address>(out_slot);
    free_bytes(out_slot);
    return result;
}

extern "C" address check_loop_residency(address context, address source_ctx, address local_req_tree,
    address uses, usize count, usize stride, usize payload_offset,
    usize before_offset, usize after_offset, usize path_offset,
    ResidencyOutputOps ops,
    cfn<void,address> begin,
    cfn<u32,address,address> collect,
    cfn<u32,address> possible,
    cfn<u32,address,address,address,address> output,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(begin) requires nonzero(collect) requires nonzero(possible)
    requires nonzero(output) requires nonzero(overlaps) {
    usize first = count;
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1) { first = index; break; }
        index += 1u64;
    }
    if (first == count) { return address(); }
    begin(context);
    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1 && collect(context, unsafe_address(address_bits(item) + payload_offset)) == 0) {
            return address();
        }
        index += 1u64;
    }
    address eval_a = alloc_bytes(size_of<address>());
    address eval_b = alloc_bytes(size_of<address>());
    address failed = address();
    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1) {
            address edge = unsafe_address(address_bits(item) + payload_offset);
            address before = unsafe_position<address>(unsafe_address(address_bits(edge) + before_offset));
            address after = unsafe_position<address>(unsafe_address(address_bits(edge) + after_offset));
            address path = unsafe_address(address_bits(edge) + path_offset);
            unsafe_position<address>(eval_a) = address();
            unsafe_position<address>(eval_b) = address();
            resolve_residency_source(source_ctx, before, path, eval_a, 1, ops, possible, output);
            resolve_residency_source(source_ctx, after, path, eval_b, 1, ops, possible, output);
            u32 ok = 1;
            address ea = unsafe_position<address>(eval_a);
            address eb = unsafe_position<address>(eval_b);
            if (ea != address() && eb != address()) {
                address ra = refine_loop_residency(local_req_tree, ea, ops, possible);
                address rb = refine_loop_residency(local_req_tree, eb, ops, possible);
                ok = compare_residency(ra, rb, path, 2, address(), ops, possible, overlaps);
                residency_drop(rb, ops.drop);
                residency_drop(ra, ops.drop);
            }
            residency_drop(eb, ops.drop);
            residency_drop(ea, ops.drop);
            if (ok == 0) { failed = edge; break; }
        }
        index += 1u64;
    }
    free_bytes(eval_b);
    free_bytes(eval_a);
    return failed;
}

extern "C" u32 check_residency_query_guards(address query_ctx, address source_ctx, address required_tree,
    address value, address wanted, address deferred_slot, address guards_tree, ResidencyTarget target,
    ResidencyOutputOps ops,
    cfn<address,address,address> project_guard,
    cfn<u32,address> possible,
    cfn<u32,address,address,address,address> output,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(project_guard) requires nonzero(possible) requires nonzero(output) requires nonzero(overlaps) {
    address eval_slot = alloc_bytes(size_of<address>());
    u32 deferred = unsafe_position<u32>(deferred_slot);
    u32 ok = 1;
    u64 gstride = guard_row_stride();
    FactCursor gc = ordered_tree_cursor(guards_tree, gstride);
    while (true) {
        address ge = ordered_tree_step(guards_tree, gstride, address_of(gc), 0);
        if (ge == address()) { break; }
        address path = project_guard(query_ctx, ge);
        unsafe_position<address>(eval_slot) = address();
        resolve_residency_source(source_ctx, value, address_of(path), eval_slot, 1, ops, possible, output);
        address ev = unsafe_position<address>(eval_slot);
        let visit = ResidencyVisit(ev, address_of(path), wanted, target, ResidencyCheckMode::Query, deferred);
        let res = check_residency(required_tree, visit, possible, overlaps);
        deferred = res.deferred;
        residency_drop(ev, ops.drop);
        clause_release(path);
        if (res.accepted == 0) { ok = 0; break; }
    }
    unsafe_position<u32>(deferred_slot) = deferred;
    free_bytes(eval_slot);
    return ok;
}

// --- Model Path Walks & Dependencies ---

extern "C" address find_model_location(address model, address parts, usize count,
    usize elements_offset, cfn<address,address,u64> field) on cpu requires nonzero(field) {
    address cur = model;
    usize index = 0u64;
    while (index < count) {
        address part = unsafe_address(address_bits(parts) + index * size_of<ResidencyPart>());
        ResidencyInputPart kind = unsafe_position<ResidencyInputPart>(part);
        let returned = unsafe_position<BoxedPayloadLayout>(cur);
        address slot = unsafe_address(address_bits(cur) + size_of<ResidencyHeader>());
        if (kind == ResidencyInputPart::Field && returned.tag == u32(ReturnedTag::OwnedValue)) {
            usize fi = unsafe_position<ResidencyPart>(part).first;
            cur = field(slot, fi);
            if (cur == address()) { return address(); }
        } else if (kind == ResidencyInputPart::Family && returned.tag == u32(ReturnedTag::Dataset)) {
            cur = element_known(returned.payload, elements_offset);
            if (cur == address()) { return address(); }
        } else {
            return address();
        }
        index += 1u64;
    }
    if (unsafe_position<BoxedPayloadLayout>(cur).tag == u32(ReturnedTag::Dataset)) {
        return unsafe_address(address_bits(cur) + size_of<ResidencyHeader>());
    }
    return address();
}

extern "C" void bind_argument(address context, u64 prefix,
    cfn<void,address> bind_root,
    cfn<ArgumentDescendant,address> next_descendant,
    cfn<u32,address,u64> declared_at,
    cfn<void,address> bind_child) on cpu
    requires nonzero(bind_root) requires nonzero(next_descendant)
    requires nonzero(declared_at) requires nonzero(bind_child) {
    bind_root(context);
    ArgumentDescendant next = next_descendant(context);
    while (next.fields != 0u64) {
        if (next.bound == 0) {
            u64 fields = next.fields;
            while (fields > prefix && declared_at(context, fields) == 0) { fields -= 1u64; }
            if (fields == prefix) { bind_child(context); }
        }
        next = next_descendant(context);
    }
}

extern "C" void traverse_residency_query(address context,
    cfn<u32,address> consume,
    cfn<address,address> next_child,
    cfn<u32,address> leave,
    cfn<address,address,address> project,
    cfn<u32,address> possible,
    cfn<u32,address,address,address> enter) on cpu
    requires nonzero(consume) requires nonzero(next_child) requires nonzero(leave)
    requires nonzero(project) requires nonzero(possible) requires nonzero(enter) {
    if (consume(context) == 0) { return; }
    while (true) {
        let child = next_child(context);
        if (child == address()) {
            if (leave(context) == 0) { return; }
        } else {
            address child_path = project(context, child);
            if (possible(address_of(child_path)) == 0) {
                clause_release(child_path);
            } else if (enter(context, child, address_of(child_path)) != 0 && consume(context) == 0) {
                return;
            }
        }
    }
}

void push_arg_residency_deps(inout Rows work, address args_tree) on cpu {
    u64 stride = argument_row_stride();
    FactCursor ac = ordered_tree_cursor(args_tree, stride);
    while (true) {
        address entry = ordered_tree_step(args_tree, stride, address_of(ac), 0);
        if (entry == address()) { break; }
        address val = unsafe_position<ResidencyArgumentPayload>(entry).value;
        if (val != address()) { push_addr(work, val); }
    }
}

void drain_residency_deps(inout Rows work, address names,
    usize output_fn_offset, usize output_args_offset,
    cfn<void,address,address> insert,
    cfn<address,address> arguments_tree) on cpu
    requires nonzero(insert) requires nonzero(arguments_tree) {
    u64 ostride = origin_row_stride();
    while (work.count != 0u64) {
        work.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(work.data) + work.count * size_of<address>()));
        if (is_selected(cur)) {
            let sel = unsafe_position<ResidencySelectedNode>(cur);
            if (sel.no != address()) { push_addr(work, sel.no); }
            if (sel.yes != address()) { push_addr(work, sel.yes); }
        } else if (is_origins(cur)) {
            address tree = origins_tree(cur);
            FactCursor oc = ordered_tree_cursor(tree, ostride);
            while (true) {
                address entry = ordered_tree_step(tree, ostride, address_of(oc), 0);
                if (entry == address()) { break; }
                let orig = unsafe_position<ResidencyOriginPayload>(entry);
                if (orig.tag == 3) {
                    insert(names, unsafe_address(address_bits(orig.output) + output_fn_offset));
                    address atree = arguments_tree(unsafe_address(address_bits(orig.output) + output_args_offset));
                    push_arg_residency_deps(work, atree);
                }
            }
        }
    }
}

extern "C" void collect_residency_dependencies(address names, address cursor,
    address calls, usize call_count, usize call_stride, usize call_fn_offset, usize call_args_offset,
    usize residency_offset, usize elements_offset, usize output_fn_offset, usize output_args_offset,
    cfn<DependencyItem,address> next,
    cfn<void,address,address> insert,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    cfn<address,address> arguments_tree) on cpu
    requires nonzero(next) requires nonzero(insert) requires nonzero(maximum)
    requires nonzero(owned) requires nonzero(field) requires nonzero(arguments_tree) {
    Rows res_work = empty_rows();
    Rows model_work = empty_rows();
    usize ci = 0u64;
    while (ci < call_count) {
        address call = unsafe_address(address_bits(calls) + ci * call_stride);
        insert(names, unsafe_address(address_bits(call) + call_fn_offset));
        push_arg_residency_deps(res_work, arguments_tree(unsafe_address(address_bits(call) + call_args_offset)));
        ci += 1u64;
    }
    DependencyItem item = next(cursor);
    while (item.kind != DependencyItemKind::End) {
        if (item.kind == DependencyItemKind::Model) {
            push_addr(model_work, item.value);
            while (model_work.count != 0u64) {
                model_work.count -= 1u64;
                address mv = unsafe_position<address>(unsafe_address(address_bits(model_work.data) + model_work.count * size_of<address>()));
                let returned = unsafe_position<BoxedPayloadLayout>(mv);
                address slot = unsafe_address(address_bits(mv) + size_of<ResidencyHeader>());
                if (returned.tag == u32(ReturnedTag::Dataset)) {
                    address r = unsafe_position<address>(unsafe_address(address_bits(returned.payload) + residency_offset));
                    if (r != address()) { push_addr(res_work, r); }
                    if (maximum(slot) != 0) {
                        let element = element_known(returned.payload, elements_offset);
                        if (element != address()) { push_addr(model_work, element); }
                    }
                } else if (returned.tag == u32(ReturnedTag::OwnedValue)) {
                    let node = owned(slot);
                    u64 fi = node.fields;
                    while (fi != 0u64) {
                        fi -= 1u64;
                        address child = field(slot, fi);
                        if (child != address()) { push_addr(model_work, child); }
                    }
                }
            }
        } else if (item.kind == DependencyItemKind::Residency) {
            if (item.value != address()) { push_addr(res_work, item.value); }
        }
        item = next(cursor);
    }
    drain_residency_deps(res_work, names, output_fn_offset, output_args_offset, insert, arguments_tree);
    if (model_work.data != address()) { free_bytes(model_work.data); }
    if (res_work.data != address()) { free_bytes(res_work.data); }
}

struct PathWalkFrame {
    address value;
    u32 is_owned;
    u32 pushed_part;
    u32 phase;
    u64 next_field;
    u64 field_count;
};

struct PathWalkBufs {
    address frames;
    u64 frame_cap;
    u64 frame_len;
    address parts;
    u64 part_cap;
    usize depth;
};

void push_walk_frame(inout PathWalkBufs bufs, PathWalkFrame frame) on cpu {
    if (bufs.frame_len + 1u64 > bufs.frame_cap) {
        bufs.frame_cap = bufs.frame_cap * 2u64;
        bufs.frames = realloc_bytes(bufs.frames, bufs.frame_cap * size_of<PathWalkFrame>());
    }
    unsafe_position<PathWalkFrame>(unsafe_address(address_bits(bufs.frames) + bufs.frame_len * size_of<PathWalkFrame>())) = frame;
    bufs.frame_len += 1u64;
}

address reserve_part_slot(inout PathWalkBufs bufs) on cpu {
    if (bufs.depth + 1u64 > bufs.part_cap) {
        bufs.part_cap = bufs.part_cap * 2u64;
        bufs.parts = realloc_bytes(bufs.parts, bufs.part_cap * size_of<ResidencyPart>());
    }
    return unsafe_address(address_bits(bufs.parts) + bufs.depth * size_of<ResidencyPart>());
}

extern "C" void walk_resource_paths(address context, address value, u32 is_owned,
    usize residency_offset, usize elements_offset,
    EmptyElements empty,
    cfn<void,address,address,address,usize> dataset,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(dataset) requires nonzero(maximum) requires nonzero(owned) requires nonzero(field) {
    PathWalkBufs bufs = PathWalkBufs(
        alloc_bytes(4u64 * size_of<PathWalkFrame>()), 4u64, 1u64,
        alloc_bytes(4u64 * size_of<ResidencyPart>()), 4u64, 0u64
    );
    unsafe_position<PathWalkFrame>(bufs.frames) = PathWalkFrame(value, is_owned, 0, 0, 0u64, 0u64);
    address absent_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(absent_slot) = address();

    while (bufs.frame_len != 0u64) {
        u64 top = bufs.frame_len - 1u64;
        address top_slot = unsafe_address(address_bits(bufs.frames) + top * size_of<PathWalkFrame>());
        PathWalkFrame cur = unsafe_position<PathWalkFrame>(top_slot);
        if (cur.phase == 0) {
            address owned_value = address();
            if (cur.is_owned != 0) {
                owned_value = cur.value;
            } else {
                let returned = unsafe_position<BoxedPayloadLayout>(cur.value);
                address slot = unsafe_address(address_bits(cur.value) + size_of<ResidencyHeader>());
                if (returned.tag == u32(ReturnedTag::Dataset)) {
                    if (empty == EmptyElements::Skip) {
                        dataset(context, slot, bufs.parts, bufs.depth);
                    } else {
                        dataset(context, unsafe_address(address_bits(returned.payload) + residency_offset), bufs.parts, bufs.depth);
                    }
                    if (maximum(slot) == 0) {
                        if (empty == EmptyElements::Record) {
                            address pdst = reserve_part_slot(bufs);
                            zero_bytes(pdst, size_of<ResidencyPart>());
                            unsafe_position<u32>(pdst) = u32(ResidencyInputPart::Family);
                            dataset(context, absent_slot, bufs.parts, bufs.depth + 1u64);
                        }
                        bufs.frame_len -= 1u64;
                        if (cur.pushed_part != 0) { bufs.depth -= 1u64; }
                    } else {
                        address child = element_known(returned.payload, elements_offset);
                        if (child != address()) {
                            cur.phase = 2;
                            unsafe_position<PathWalkFrame>(top_slot) = cur;
                            address pdst = reserve_part_slot(bufs);
                            zero_bytes(pdst, size_of<ResidencyPart>());
                            unsafe_position<u32>(pdst) = u32(ResidencyInputPart::Family);
                            bufs.depth += 1u64;
                            push_walk_frame(bufs, PathWalkFrame(child, 0, 1, 0, 0u64, 0u64));
                        } else {
                            bufs.frame_len -= 1u64;
                            if (cur.pushed_part != 0) { bufs.depth -= 1u64; }
                        }
                    }
                } else if (returned.tag == u32(ReturnedTag::OwnedValue)) {
                    owned_value = slot;
                } else {
                    bufs.frame_len -= 1u64;
                    if (cur.pushed_part != 0) { bufs.depth -= 1u64; }
                }
            }
            if (owned_value != address()) {
                AvailabilityNode node = owned(owned_value);
                cur.value = owned_value;
                cur.is_owned = 1;
                cur.phase = 1;
                cur.next_field = 0u64;
                cur.field_count = node.fields;
                unsafe_position<PathWalkFrame>(top_slot) = cur;
            }
        } else if (cur.phase == 1) {
            if (cur.next_field < cur.field_count) {
                u64 fi = cur.next_field;
                cur.next_field += 1u64;
                unsafe_position<PathWalkFrame>(top_slot) = cur;
                address child = field(cur.value, fi);
                if (child != address()) {
                    address pdst = reserve_part_slot(bufs);
                    zero_bytes(pdst, size_of<ResidencyPart>());
                    unsafe_position<ResidencyPart>(pdst).first = fi;
                    bufs.depth += 1u64;
                    push_walk_frame(bufs, PathWalkFrame(child, 0, 1, 0, 0u64, 0u64));
                }
            } else {
                bufs.frame_len -= 1u64;
                if (cur.pushed_part != 0) { bufs.depth -= 1u64; }
            }
        } else {
            bufs.frame_len -= 1u64;
            if (cur.pushed_part != 0) { bufs.depth -= 1u64; }
        }
    }
    free_bytes(absent_slot);
    free_bytes(bufs.parts);
    free_bytes(bufs.frames);
}

extern "C" ResidencyPrefix find_residency_prefix(address context, u64 fields,
    cfn<address,address,u64> lookup) on cpu requires nonzero(lookup) {
    u64 count = fields;
    address residency = lookup(context, count);
    while (residency == address() && count != 0u64) {
        count -= 1u64;
        residency = lookup(context, count);
    }
    return ResidencyPrefix(residency, count);
}

struct AvailFrame {
    address slot;
    u32 variant;
    u32 available;
    u32 phase;
    u64 index;
    u64 count;
    u64 parent_field;
};

void push_avail(inout Rows stack, AvailFrame frame) on cpu {
    if (stack.count + 1u64 > stack.capacity) {
        u64 cap = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = stack.capacity == 0u64 ? alloc_bytes(cap * size_of<AvailFrame>()) : realloc_bytes(stack.data, cap * size_of<AvailFrame>());
        stack.capacity = cap;
    }
    unsafe_position<AvailFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<AvailFrame>())) = frame;
    stack.count += 1u64;
}

extern "C" u32 resolve_output_availability(address source, address value, usize elements_offset,
    cfn<AvailabilityNode,address> owned,
    cfn<u32,address,address> present,
    cfn<u32,address> maximum,
    cfn<address,address,u64> field,
    cfn<void,address,u64> discard) on cpu
    requires nonzero(owned) requires nonzero(present) requires nonzero(maximum)
    requires nonzero(field) requires nonzero(discard) {
    Rows stack = empty_rows();
    push_avail(stack, AvailFrame(value, 0, 1, 0, 0u64, 0u64, 0u64));
    u32 last_ret = 1;
    while (stack.count != 0u64) {
        u64 top = stack.count - 1u64;
        address top_ptr = unsafe_address(address_bits(stack.data) + top * size_of<AvailFrame>());
        AvailFrame cur = unsafe_position<AvailFrame>(top_ptr);
        if (cur.phase == 0) {
            let returned = unsafe_position<BoxedPayloadLayout>(cur.slot);
            address slot = unsafe_address(address_bits(cur.slot) + size_of<ResidencyHeader>());
            if (returned.tag == u32(ReturnedTag::Dataset)) {
                if (present(source, slot) == 0) {
                    last_ret = 0;
                    stack.count -= 1u64;
                } else if (maximum(slot) != 0) {
                    address element = element_known(returned.payload, elements_offset);
                    if (element != address()) {
                        cur.phase = 2;
                        unsafe_position<AvailFrame>(top_ptr) = cur;
                        push_avail(stack, AvailFrame(element, 0, 1, 0, 0u64, 0u64, 0u64));
                    } else {
                        last_ret = 1;
                        stack.count -= 1u64;
                    }
                } else {
                    last_ret = 1;
                    stack.count -= 1u64;
                }
            } else if (returned.tag == u32(ReturnedTag::OwnedValue)) {
                AvailabilityNode node = owned(slot);
                cur.slot = slot;
                cur.variant = u32(node.kind == AvailabilityKind::Variant);
                cur.available = 1;
                cur.phase = 1;
                cur.index = 0u64;
                cur.count = node.fields;
                unsafe_position<AvailFrame>(top_ptr) = cur;
            } else {
                last_ret = 1;
                stack.count -= 1u64;
            }
        } else if (cur.phase == 2) {
            last_ret = 1;
            stack.count -= 1u64;
        } else if (cur.phase == 3) {
            if (last_ret == 0) {
                if (cur.variant != 0) { discard(cur.slot, cur.parent_field); }
                else { cur.available = 0; }
            }
            cur.phase = 1;
            unsafe_position<AvailFrame>(top_ptr) = cur;
        } else {
            if (cur.index < cur.count) {
                u64 fi = cur.index;
                cur.index += 1u64;
                address child = field(cur.slot, fi);
                if (child != address()) {
                    cur.phase = 3;
                    cur.parent_field = fi;
                    unsafe_position<AvailFrame>(top_ptr) = cur;
                    push_avail(stack, AvailFrame(child, 0, 1, 0, 0u64, 0u64, 0u64));
                } else {
                    unsafe_position<AvailFrame>(top_ptr) = cur;
                }
            } else {
                last_ret = cur.available;
                stack.count -= 1u64;
            }
        }
    }
    if (stack.data != address()) { free_bytes(stack.data); }
    return last_ret;
}
