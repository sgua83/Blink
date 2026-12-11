module bootstrap.residency_requirements;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_order;
import bootstrap.condition_evaluation;
import bootstrap.condition_codec;
import bootstrap.condition_contract;
import bootstrap.residency_input_store;
import codec.value_wire;

u64 guard_row_stride() on cpu {
    return size_of<OrderedNode>() + size_of<RequirementGuardPayload>();
}

u64 requirement_row_stride() on cpu {
    return size_of<OrderedNode>() + size_of<RequirementPayload>();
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

OrderedPlace seek_guard_tree(address tree_ptr, EvaluatedCondition key) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = guard_row_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    EvaluatedCondition key_copy = key;
    let key_roots = ConditionOrderRoots(address_of(key_copy.no), address_of(key_copy.yes));
    while (current != 0u64) {
        u64 cell = base + (current - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = compare_proof_condition(key_roots, ConditionOrderRoots(entry, unsafe_address(address_bits(entry) + size_of<address>())));
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = current;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        current = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

void drop_guard_tree(address tree_ptr) on cpu {
    u64 stride = guard_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        release_condition(unsafe_position<RequirementGuardPayload>(entry).condition);
    }
    fact_tree_clear(tree_ptr);
}

void insert_guard_owned(address tree_ptr, EvaluatedCondition owned_cond) on cpu {
    OrderedPlace place = seek_guard_tree(tree_ptr, owned_cond);
    if (place.entry != address()) {
        release_condition(owned_cond);
        return;
    }
    address slot = ordered_tree_insert_slot(tree_ptr, guard_row_stride(), place.parent, place.order);
    unsafe_position<RequirementGuardPayload>(slot) = RequirementGuardPayload(owned_cond);
}

OrderedPlace seek_requirement_tree(address tree_ptr, address input, u32 target) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = requirement_row_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        u64 cell = base + (current - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = residency_input_compare(input, entry);
        if (order == i32(0)) {
            order = cmp_u32(target, unsafe_position<RequirementPayload>(entry).target);
        }
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = current;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        current = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

address ensure_requirement_row(address tree_ptr, address input, u32 target) on cpu {
    OrderedPlace place = seek_requirement_tree(tree_ptr, input, target);
    if (place.entry != address()) { return place.entry; }
    address slot = ordered_tree_insert_slot(tree_ptr, requirement_row_stride(), place.parent, place.order);
    ResidencyInput cloned = ResidencyInput(0u64, empty_rows());
    residency_input_clone(input, address_of(cloned));
    unsafe_position<RequirementPayload>(slot) = RequirementPayload(cloned, target, 0, empty_tree());
    return slot;
}

extern "C" address residency_requirements_find(address tree_ptr, address input, ResidencyTarget target) on cpu {
    return seek_requirement_tree(tree_ptr, input, u32(target)).entry;
}

extern "C" void residency_requirements_drop(address tree_ptr) on cpu {
    u64 stride = requirement_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        residency_input_drop(entry);
        drop_guard_tree(unsafe_address(address_bits(entry) + 40u64));
    }
    fact_tree_clear(tree_ptr);
}

extern "C" void residency_requirements_clone(address source_ptr, address output_ptr) on cpu {
    unsafe_position<OrderedTree>(output_ptr) = empty_tree();
    u64 stride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor cursor = ordered_tree_cursor(source_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(source_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        u32 target = unsafe_position<RequirementPayload>(entry).target;
        address dst_row = ensure_requirement_row(output_ptr, entry, target);
        address src_guards = unsafe_address(address_bits(entry) + 40u64);
        address dst_guards = unsafe_address(address_bits(dst_row) + 40u64);
        FactCursor gc = ordered_tree_cursor(src_guards, gstride);
        while (true) {
            address ge = ordered_tree_step(src_guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            insert_guard_owned(dst_guards, retain_condition(unsafe_position<RequirementGuardPayload>(ge).condition));
        }
    }
}

extern "C" void residency_requirements_insert_guard(address tree_ptr, address input, ResidencyTarget target, address condition) on cpu {
    address row = ensure_requirement_row(tree_ptr, input, u32(target));
    EvaluatedCondition cond = retain_condition(unsafe_position<EvaluatedCondition>(condition));
    insert_guard_owned(unsafe_address(address_bits(row) + 40u64), cond);
}

extern "C" void residency_requirements_insert_clause(address tree_ptr, address input, ResidencyTarget target, address clause) on cpu {
    address row = ensure_requirement_row(tree_ptr, input, u32(target));
    address yes = unsafe_position<address>(clause);
    clause_retain(yes);
    address no = negate_graph(clause);
    insert_guard_owned(unsafe_address(address_bits(row) + 40u64), EvaluatedCondition(no, yes));
}

extern "C" void residency_requirements_normalize(address normal, address tree_ptr) on cpu {
    u64 stride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        address guards = unsafe_address(address_bits(entry) + 40u64);
        OrderedTree empty = empty_tree();
        OrderedTree merged = empty_tree();
        address dst = ordered_tree_insert_slot(address_of(merged), gstride, 0u64, i32(0));
        unsafe_position<RequirementGuardPayload>(dst) = RequirementGuardPayload(
            EvaluatedCondition(checked_clause_facts(address_of(empty)), clause_impossible()));
        normalize_condition_slot(normal, dst);
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            normalize_condition_union(normal, dst, ge);
        }
        fact_tree_clear(guards);
        unsafe_position<OrderedTree>(guards) = merged;
    }
}

extern "C" void residency_requirements_write(address tree_ptr, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    wide(tree.count, output, append);
    u64 stride = requirement_row_stride();
    u64 gstride = guard_row_stride();
    FactCursor cursor = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address entry = ordered_tree_step(tree_ptr, stride, address_of(cursor), 0);
        if (entry == address()) { break; }
        OrderedTree empty = empty_tree();
        EvaluatedCondition combined = EvaluatedCondition(checked_clause_facts(address_of(empty)), clause_impossible());
        address guards = unsafe_address(address_bits(entry) + 40u64);
        FactCursor gc = ordered_tree_cursor(guards, gstride);
        while (true) {
            address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
            if (ge == address()) { break; }
            let guard = unsafe_position<RequirementGuardPayload>(ge).condition;
            let next = EvaluatedCondition(combine_clause_both(combined.no, guard.no),
                combine_clause_either(combined.yes, guard.yes));
            release_condition(combined);
            combined = next;
        }
        residency_input_write(entry, output, append);
        word(unsafe_position<RequirementPayload>(entry).target, output, append);
        wide(1u64, output, append);
        array<address, 2> out_cond = array<address, 2>(combined.no, combined.yes);
        write_proof_condition(address_of(out_cond), output, append);
        release_condition(combined);
    }
}

extern "C" ReadStatus residency_requirements_read(Bytes input, inout u64 position, address tree_ptr,
    inout u32 invalid_reference) on cpu {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 16u64) { return ReadStatus::Truncated; }
    OrderedTree result = empty_tree();
    u64 index = 0u64;
    while (index < count.value) {
        ResidencyInput req_input = ResidencyInput(0u64, empty_rows());
        let s0 = residency_input_read(input, position, address_of(req_input));
        if (s0 != ReadStatus::Success) {
            residency_requirements_drop(address_of(result));
            return s0;
        }
        let target = fixed_value(input, position, 4);
        if (target.status != ReadStatus::Success || target.value > 2u64) {
            residency_input_drop(address_of(req_input));
            residency_requirements_drop(address_of(result));
            return target.status != ReadStatus::Success ? target.status : ReadStatus::Target;
        }
        let gcount = fixed_value(input, position, 8);
        if (gcount.status != ReadStatus::Success || gcount.value > (input.count - position) / 4u64) {
            residency_input_drop(address_of(req_input));
            residency_requirements_drop(address_of(result));
            return gcount.status != ReadStatus::Success ? gcount.status : ReadStatus::Truncated;
        }
        OrderedTree guards = empty_tree();
        u64 gi = 0u64;
        while (gi < gcount.value) {
            array<address, 2> cond_cases = array<address, 2>(address(), address());
            let read_c = read_proof_condition(input, position, address_of(cond_cases));
            if (read_c.invalid_reference != 0) {
                drop_guard_tree(address_of(guards));
                residency_input_drop(address_of(req_input));
                residency_requirements_drop(address_of(result));
                invalid_reference = 1;
                return ReadStatus::RustError;
            }
            if (read_c.wire != ReadStatus::Success) {
                drop_guard_tree(address_of(guards));
                residency_input_drop(address_of(req_input));
                residency_requirements_drop(address_of(result));
                return read_c.wire;
            }
            insert_guard_owned(address_of(guards), EvaluatedCondition(cond_cases[0], cond_cases[1]));
            gi += 1u64;
        }
        OrderedPlace place = seek_requirement_tree(address_of(result), address_of(req_input), u32(target.value));
        if (place.entry != address()) {
            residency_input_drop(address_of(req_input));
            drop_guard_tree(unsafe_address(address_bits(place.entry) + 40u64));
            unsafe_position<RequirementPayload>(place.entry).guards = guards;
        } else {
            address slot = ordered_tree_insert_slot(address_of(result), requirement_row_stride(), place.parent, place.order);
            unsafe_position<RequirementPayload>(slot) = RequirementPayload(req_input, u32(target.value), 0, guards);
        }
        index += 1u64;
    }
    residency_requirements_drop(tree_ptr);
    unsafe_position<OrderedTree>(tree_ptr) = result;
    return ReadStatus::Success;
}

bool target_guards_conflict(address required_tree, address input, ResidencyTarget other_target,
    address path, cfn<u32,address> overlaps) on cpu requires nonzero(overlaps) {
    address row = residency_requirements_find(required_tree, input, other_target);
    if (row == address()) { return false; }
    address guards = unsafe_address(address_bits(row) + 40u64);
    u64 gstride = guard_row_stride();
    FactCursor gc = ordered_tree_cursor(guards, gstride);
    while (true) {
        address ge = ordered_tree_step(guards, gstride, address_of(gc), 0);
        if (ge == address()) { break; }
        let guard = unsafe_position<RequirementGuardPayload>(ge).condition;
        address assumed = combine_clause_both(unsafe_position<address>(path), guard.yes);
        bool conflict = overlaps(address_of(assumed)) != 0;
        clause_release(assumed);
        if (conflict) { return true; }
    }
    return false;
}

extern "C" u32 residency_requirements_admit(address required_tree, address input, ResidencyTarget target,
    address path, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(overlaps) {
    if (possible(path) == 0) { return 1; }
    if (target != ResidencyTarget::Compute && target_guards_conflict(required_tree, input, ResidencyTarget::Compute, path, overlaps)) { return 0; }
    if (target != ResidencyTarget::Cpu && target_guards_conflict(required_tree, input, ResidencyTarget::Cpu, path, overlaps)) { return 0; }
    if (target != ResidencyTarget::Gpu && target_guards_conflict(required_tree, input, ResidencyTarget::Gpu, path, overlaps)) { return 0; }
    residency_requirements_insert_clause(required_tree, input, target, path);
    return 1;
}
