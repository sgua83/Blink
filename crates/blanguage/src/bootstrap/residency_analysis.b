module bootstrap.residency_analysis;
import blink.windows.native_rows;
import bootstrap.clause_storage;
import bootstrap.condition_order;

struct ResidencyBranch { address condition; address yes; address no; };
struct ResidencyHeader { u32 tag; u32 pad; };
struct ResidencySelectedLayout { u32 tag; u32 pad; address condition; address yes; address no; };
struct BoxedPayloadLayout { u32 tag; u32 pad; address payload; };
struct ResidencyNode { ResidencyBranch branch; address origins; };
enum ResidencyOriginTag:u32 { Cpu=0; Gpu=1; Input=2; Output=3; TaskTransfer=4; };
enum ReturnedTag:u32 { Unit=0; Value=1; Dataset=2; OwnedValue=3; };

void write_part_tag(address dst, u32 tag) on cpu {
    unsafe_position<u32>(dst) = tag;
}

void write_part_field(address dst, usize payload_offset, usize index) on cpu {
    unsafe_position<u32>(dst) = 0;
    unsafe_position<usize>(unsafe_address(address_bits(dst) + payload_offset)) = index;
}

ResidencyBranch residency_branch(address value) on cpu {
    let selected = unsafe_position<ResidencySelectedLayout>(value);
    if (selected.tag == 2) {
        return ResidencyBranch(selected.condition, selected.yes, selected.no);
    }
    return ResidencyBranch(address(), address(), address());
}

ResidencyNode residency_node(address value) on cpu {
    let selected = unsafe_position<ResidencySelectedLayout>(value);
    if (selected.tag == 2) {
        return ResidencyNode(ResidencyBranch(selected.condition, selected.yes, selected.no), address());
    }
    if (selected.tag == 1) {
        return ResidencyNode(ResidencyBranch(address(), address(), address()),
            unsafe_address(address_bits(value) + size_of<ResidencyHeader>()));
    }
    return ResidencyNode(ResidencyBranch(address(), address(), address()), address());
}

address origin_payload(address origin) on cpu {
    return unsafe_address(address_bits(origin) + size_of<ResidencyHeader>());
}

address element_known(address data, usize elements_offset) on cpu {
    let elements = unsafe_position<BoxedPayloadLayout>(unsafe_address(address_bits(data) + elements_offset));
    return elements.tag == 1 ? elements.payload : address();
}

address condition_case_slot(address when, u32 truth) on cpu {
    return truth != 0 ? unsafe_address(address_bits(when) + size_of<address>()) : when;
}

address assume_condition_clause(address condition, address path, u32 truth) on cpu {
    return combine_clause_both(unsafe_position<address>(path),
        unsafe_position<address>(condition_case_slot(condition, truth)));
}

ConditionOrderRoots condition_roots(address when) on cpu {
    return ConditionOrderRoots(condition_case_slot(when, 0), condition_case_slot(when, 1));
}

bool condition_exclusive(address when, cfn<u32,address> possible) on cpu requires nonzero(possible) {
    let both = combine_clause_both(unsafe_position<address>(condition_case_slot(when, 0)),
        unsafe_position<address>(condition_case_slot(when, 1)));
    let result = possible(address_of(both)) == 0;
    clause_release(both);
    return result;
}

address input_path_part(ResidencyInputPath path, usize index) on cpu {
    return unsafe_address(address_bits(path.parts) + index * path.stride);
}

extern "C" usize residency_input_depth(ResidencyInputPath path) on cpu {
    usize count = 0u64;
    usize index = 0u64;
    while (index < path.count) {
        if (unsafe_position<ResidencyInputPart>(input_path_part(path, index)) != ResidencyInputPart::Field) {
            count += 1u64;
        }
        index += 1u64;
    }
    return count;
}

extern "C" usize project_residency_input(ResidencyInputPath path, ResidencyInputMode mode, usize base,
    address output, cfn<void,address,usize,usize> emit_model) on cpu
    requires nonzero(emit_model) {
    usize index = path.count;
    usize ordinal = base;
    // Number logical elements from the leaf; fields never consume an ordinal.
    while (index != 0u64) {
        index -= 1u64;
        address part = input_path_part(path, index);
        ResidencyInputPart kind = unsafe_position<ResidencyInputPart>(part);
        u32 action = 0;
        if (kind != ResidencyInputPart::Field) {
            if (mode == ResidencyInputMode::Family) { action = 1; }
            if (mode == ResidencyInputMode::FamilyModel || kind == ResidencyInputPart::Family &&
                (mode == ResidencyInputMode::Model || mode == ResidencyInputMode::ScopedModel)) {
                action = 2;
            }
        }
        address dst = unsafe_address(address_bits(output) + index * path.stride);
        if (action == 0) {
            copy_bytes(dst, part, path.stride);
        } else if (action == 1) {
            zero_bytes(dst, path.stride);
            write_part_tag(dst, u32(ResidencyInputPart::Family));
        } else {
            emit_model(output, index, ordinal);
        }
        if (kind != ResidencyInputPart::Field &&
            (mode != ResidencyInputMode::ScopedModel || kind == ResidencyInputPart::Family)) {
            ordinal += 1u64;
        }
    }
    return ordinal - base;
}

extern "C" void select_residency_input(ResidencyInputPath path, address output,
    cfn<void,address,address,usize> emit) on cpu requires nonzero(emit) {
    usize index = path.count;
    usize ordinal = 0u64;
    while (index != 0u64) {
        index -= 1u64;
        address part = input_path_part(path, index);
        if (unsafe_position<ResidencyInputPart>(part) != ResidencyInputPart::Field) {
            emit(output, part, ordinal);
            ordinal += 1u64;
        }
    }
}

struct PhysicalTargetState { cfn<address,address> next; };

extern "C" u64 physical_target_body(address state_ptr, address iterator, usize count) on cpu {
    let state = unsafe_position<PhysicalTargetState>(state_ptr);
    let fn_next = state.next;
    if (count == 0u64 || fn_next == cfn<address,address>()) { return 0u64; }
    u32 seen = 0;
    ResidencyTarget found = ResidencyTarget::Compute;
    address origin = fn_next(iterator);
    while (origin != address()) {
        let tag = unsafe_position<ResidencyOriginTag>(origin);
        ResidencyTarget cur = ResidencyTarget::Compute;
        if (tag == ResidencyOriginTag::Cpu || tag == ResidencyOriginTag::TaskTransfer) {
            cur = ResidencyTarget::Cpu;
        } else if (tag == ResidencyOriginTag::Gpu) {
            cur = ResidencyTarget::Gpu;
        }
        if (cur == ResidencyTarget::Compute) { return 0u64; }
        if (seen == 0) {
            found = cur;
            seen = 1;
        } else if (found != cur) {
            return 0u64;
        }
        origin = fn_next(iterator);
    }
    return u64(u32(found));
}

ResidencyTarget physical_residency_target(address value,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin) on cpu
    requires nonzero(visit_origins) requires nonzero(next_origin) {
    let node = residency_node(value);
    if (node.origins == address()) { return ResidencyTarget::Compute; }
    let state = PhysicalTargetState(next_origin);
    u32 raw = u32(visit_origins(node.origins, address_of(state), c_function(physical_target_body)));
    if (raw == u32(ResidencyTarget::Cpu)) { return ResidencyTarget::Cpu; }
    if (raw == u32(ResidencyTarget::Gpu)) { return ResidencyTarget::Gpu; }
    return ResidencyTarget::Compute;
}

bool equivalent_residency(address left, address right,
    cfn<u32,address,address> equal,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin) on cpu
    requires nonzero(equal) requires nonzero(visit_origins) requires nonzero(next_origin) {
    if (equal(left, right) != 0) { return true; }
    ResidencyTarget lt = physical_residency_target(left, visit_origins, next_origin);
    return lt != ResidencyTarget::Compute && physical_residency_target(right, visit_origins, next_origin) == lt;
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

struct CompareWalkFrame { address left; address right; address path; u32 owned; };
struct CompareSplit { address cond; address yes_left; address yes_right; address no_left; address no_right; };

CompareSplit compare_split_pair(address cur_left, address cur_right) on cpu {
    ResidencyBranch lb = residency_branch(cur_left);
    if (lb.condition != address()) {
        return CompareSplit(lb.condition, lb.yes, cur_right, lb.no, cur_right);
    }
    ResidencyBranch rb = residency_branch(cur_right);
    if (rb.condition != address()) {
        return CompareSplit(rb.condition, cur_left, rb.yes, cur_left, rb.no);
    }
    return CompareSplit(address(), address(), address(), address(), address());
}

u32 compare_residency_leaf(u32 leaf_mode, address required, address left, address right, address path,
    cfn<u32,address> possible,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(possible) requires nonzero(visit_origins) requires nonzero(next_origin) {
    if (leaf_mode == 0) { return 0; }
    if (leaf_mode == 2) {
        return overlaps != cfn<u32,address>() && overlaps(path) == 0 ? 1 : 0;
    }
    if (overlaps == cfn<u32,address>() || same_input == cfn<u32,address,address>()
        || insert == cfn<u32,address,address,ResidencyTarget,address>()) {
        return 0;
    }
    ResidencyTarget lt = physical_residency_target(left, visit_origins, next_origin);
    if (lt != ResidencyTarget::Compute) {
        let visit = ResidencyVisit(right, path, address(), lt, ResidencyCheckMode::Require, 0);
        return check_residency(required, visit, possible, visit_origins, next_origin, overlaps, same_input, insert).accepted;
    }
    ResidencyTarget rt = physical_residency_target(right, visit_origins, next_origin);
    if (rt != ResidencyTarget::Compute) {
        let visit = ResidencyVisit(left, path, address(), rt, ResidencyCheckMode::Require, 0);
        return check_residency(required, visit, possible, visit_origins, next_origin, overlaps, same_input, insert).accepted;
    }
    return 1;
}

u32 compare_residency(address left, address right, address path, u32 leaf_mode, address required,
    cfn<u32,address> possible,
    cfn<u32,address,address> equal,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(possible) requires nonzero(equal)
    requires nonzero(visit_origins) requires nonzero(next_origin) {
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
            && !equivalent_residency(cur.left, cur.right, equal, visit_origins, next_origin)) {
            CompareSplit split = compare_split_pair(cur.left, cur.right);
            if (split.cond != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<CompareWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(split.cond, 0)));
                address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(split.cond, 1)));
                unsafe_position<CompareWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<CompareWalkFrame>())) = CompareWalkFrame(split.no_left, split.no_right, no_path, 1);
                unsafe_position<CompareWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<CompareWalkFrame>())) = CompareWalkFrame(split.yes_left, split.yes_right, yes_path, 1);
                len += 2u64;
            } else if (compare_residency_leaf(leaf_mode, required, cur.left, cur.right, address_of(cur.path),
                possible, visit_origins, next_origin, overlaps, same_input, insert) == 0) {
                same = 0;
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return same;
}

bool residency_is_physical(address value, ResidencyTarget target, address path,
    cfn<u32,address> possible,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin) on cpu
    requires nonzero(possible) requires nonzero(visit_origins) requires nonzero(next_origin) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(value, unsafe_position<address>(path), 0);
    bool ok = true;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (ok && possible(address_of(cur.path)) != 0
            && physical_residency_target(cur.value, visit_origins, next_origin) != target) {
            ResidencyBranch br = residency_branch(cur.value);
            if (br.condition != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(br.condition, 0)));
                address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(br.condition, 1)));
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(br.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(br.yes, yes_path, 1);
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
    cfn<u32,address> possible,
    cfn<u32,address,address> equal,
    cfn<u32,address,address> guard_implied,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next) on cpu
    requires nonzero(possible) requires nonzero(equal) requires nonzero(guard_implied)
    requires nonzero(visit_origins) requires nonzero(next) {
    if (target == ResidencyTarget::Compute) { return 0; }
    if (residency_is_physical(value, target, path, possible, visit_origins, next)) { return 1; }
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 0) {
            ResidencyTarget actual = unsafe_position<ResidencyTarget>(unsafe_address(address_bits(item) + at_target_offset));
            if (actual == target) {
                address when = unsafe_address(address_bits(item) + at_path_offset);
                address used = unsafe_address(address_bits(item) + at_value_offset);
                if (guard_implied(when, path) != 0
                    && compare_residency(value, used, path, 0, address(), possible, equal, visit_origins, next,
                        cfn<u32,address>(), cfn<u32,address,address>(), cfn<u32,address,address,ResidencyTarget,address>()) != 0) {
                    return 1;
                }
            }
        }
        index += 1u64;
    }
    return 0;
}

extern "C" address find_model_location(address model, address parts, usize count, usize stride,
    usize payload_offset, usize elements_offset,
    cfn<address,address,u64> field) on cpu
    requires nonzero(field) {
    address cur = model;
    usize index = 0u64;
    while (index < count) {
        address part = unsafe_address(address_bits(parts) + index * stride);
        ResidencyInputPart kind = unsafe_position<ResidencyInputPart>(part);
        let returned = unsafe_position<BoxedPayloadLayout>(cur);
        address slot = unsafe_address(address_bits(cur) + size_of<ResidencyHeader>());
        if (kind == ResidencyInputPart::Field && returned.tag == u32(ReturnedTag::OwnedValue)) {
            usize fi = unsafe_position<usize>(unsafe_address(address_bits(part) + payload_offset));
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

struct ResidencyWalkFrame { address value; address path; u32 owned; };

struct CheckOriginsState {
    address context;
    ResidencyVisit visit;
    u32 accepted;
    u32 deferred;
    cfn<address,address> next;
    cfn<u32,address> overlaps;
    cfn<u32,address,address> same_input;
    cfn<u32,address,address,ResidencyTarget,address> insert;
};

extern "C" u64 check_origins_body(address state_ptr, address iterator, usize count) on cpu {
    let state = unsafe_position<CheckOriginsState>(state_ptr);
    let fn_next = state.next;
    let fn_overlaps = state.overlaps;
    let fn_same_input = state.same_input;
    let fn_insert = state.insert;
    if (fn_next == cfn<address,address>()) {
        return 0u64;
    }
    if (state.visit.mode == ResidencyCheckMode::Known) {
        if (count == 0u64) {
            state.accepted = 0;
            unsafe_position<CheckOriginsState>(state_ptr) = state;
            return 0u64;
        }
        address origin = fn_next(iterator);
        while (origin != address()) {
            let tag = unsafe_position<ResidencyOriginTag>(origin);
            if (tag == ResidencyOriginTag::Cpu || tag == ResidencyOriginTag::TaskTransfer || tag == ResidencyOriginTag::Gpu) {
                ResidencyTarget target = tag == ResidencyOriginTag::Gpu ? ResidencyTarget::Gpu : ResidencyTarget::Cpu;
                if (state.visit.target != target) {
                    state.accepted = 0;
                    unsafe_position<CheckOriginsState>(state_ptr) = state;
                    return 0u64;
                }
            }
            origin = fn_next(iterator);
        }
        state.accepted = 1;
        unsafe_position<CheckOriginsState>(state_ptr) = state;
        return 1u64;
    }
    if (fn_overlaps == cfn<u32,address>()
        || fn_same_input == cfn<u32,address,address>()
        || fn_insert == cfn<u32,address,address,ResidencyTarget,address>()) {
        return 0u64;
    }
    u32 deferred = state.deferred;
    bool query = state.visit.mode == ResidencyCheckMode::Query;
    if (count == 0u64) {
        state.accepted = u32(query && fn_overlaps(state.visit.path) == 0);
        state.deferred = deferred;
        unsafe_position<CheckOriginsState>(state_ptr) = state;
        return 0u64;
    }
    address origin = fn_next(iterator);
    while (origin != address()) {
        let tag = unsafe_position<ResidencyOriginTag>(origin);
        u32 accepted = 1;
        if (tag == ResidencyOriginTag::Cpu || tag == ResidencyOriginTag::TaskTransfer || tag == ResidencyOriginTag::Gpu) {
            ResidencyTarget target = tag == ResidencyOriginTag::Gpu ? ResidencyTarget::Gpu : ResidencyTarget::Cpu;
            accepted = u32(state.visit.target == target || (query && fn_overlaps(state.visit.path) == 0));
        } else if (tag == ResidencyOriginTag::Output) {
            accepted = u32(state.visit.mode == ResidencyCheckMode::Known || (query && fn_overlaps(state.visit.path) == 0));
        } else if (state.visit.mode == ResidencyCheckMode::Require) {
            accepted = fn_insert(state.context, origin_payload(origin), state.visit.target, state.visit.path);
        } else if (query) {
            address input = origin_payload(origin);
            bool wanted = state.visit.wanted != address();
            bool matches = wanted && fn_same_input(state.visit.wanted, input) != 0;
            if ((deferred == 0 || matches) && (wanted || fn_overlaps(state.visit.path) != 0)) {
                deferred = 1;
                if (matches) { accepted = fn_insert(state.context, input, state.visit.target, state.visit.path); }
            }
        }
        if (accepted == 0) {
            state.accepted = 0;
            state.deferred = deferred;
            unsafe_position<CheckOriginsState>(state_ptr) = state;
            return 0u64;
        }
        origin = fn_next(iterator);
    }
    state.accepted = 1;
    state.deferred = deferred;
    unsafe_position<CheckOriginsState>(state_ptr) = state;
    return 1u64;
}

ResidencyVisitResult check_residency(address context, ResidencyVisit visit,
    cfn<u32,address> possible,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(possible) requires nonzero(visit_origins) requires nonzero(next) {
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
            let shape = residency_node(cur.value);
            if (shape.branch.condition != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(shape.branch.condition, 0)));
                address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(shape.branch.condition, 1)));
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(shape.branch.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(shape.branch.yes, yes_path, 1);
                len += 2u64;
            } else if (shape.origins != address()) {
                ResidencyVisit leaf = visit;
                leaf.value = cur.value;
                leaf.path = address_of(cur.path);
                leaf.deferred = deferred;
                let state = CheckOriginsState(context, leaf, 1, deferred, next, overlaps, same_input, insert);
                visit_origins(shape.origins, address_of(state), c_function(check_origins_body));
                deferred = state.deferred;
                if (state.accepted == 0) { accepted = 0; }
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return ResidencyVisitResult(accepted, deferred);
}

extern "C" u32 residency_known(address value, ResidencyTarget target, address path,
    cfn<u32,address> possible,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next) on cpu
    requires nonzero(possible) requires nonzero(visit_origins) requires nonzero(next) {
    let visit = ResidencyVisit(value, path, address(), target, ResidencyCheckMode::Known, 0);
    return check_residency(address(), visit, possible, visit_origins, next,
        cfn<u32,address>(), cfn<u32,address,address>(), cfn<u32,address,address,ResidencyTarget,address>()).accepted;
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
            while (fields > prefix && declared_at(context, fields) == 0) {
                fields -= 1u64;
            }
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

extern "C" address infer_residency_uses(address outputs, address required, address evaluated0, address evaluated1,
    address uses, usize count, usize stride,
    usize at_value_offset, usize at_path_offset, usize at_target_offset,
    usize same_before_offset, usize same_after_offset, usize same_path_offset,
    cfn<u32,address,address,address,address> evaluate,
    cfn<u32,address> possible,
    cfn<u32,address,address> equal,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(evaluate) requires nonzero(possible) requires nonzero(equal)
    requires nonzero(visit_origins) requires nonzero(next_origin)
    requires nonzero(overlaps) requires nonzero(same_input) requires nonzero(insert) {
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        u32 tag = unsafe_position<u32>(item);
        if (tag == 0) {
            address first = unsafe_address(address_bits(item) + at_value_offset);
            address path = unsafe_address(address_bits(item) + at_path_offset);
            ResidencyTarget target = unsafe_position<ResidencyTarget>(unsafe_address(address_bits(item) + at_target_offset));
            if (evaluate(outputs, first, path, evaluated0) != 0) {
                let visit = ResidencyVisit(evaluated0, path, address(), target, ResidencyCheckMode::Require, 0);
                if (check_residency(required, visit, possible, visit_origins, next_origin, overlaps, same_input, insert).accepted == 0) {
                    return item;
                }
            }
        } else {
            address first = unsafe_address(address_bits(item) + same_before_offset);
            address second = unsafe_address(address_bits(item) + same_after_offset);
            address path = unsafe_address(address_bits(item) + same_path_offset);
            if (evaluate(outputs, first, path, evaluated0) != 0
                && evaluate(outputs, second, path, evaluated1) != 0
                && compare_residency(evaluated0, evaluated1, path, 1, required,
                    possible, equal, visit_origins, next_origin, overlaps, same_input, insert) == 0) {
                return item;
            }
        }
        index += 1u64;
    }
    return address();
}

struct SourceOriginsState {
    address context;
    address path;
    address result;
    cfn<address,address> next;
    cfn<void,address> unknown;
    cfn<void,address,address> append;
    cfn<u32,address,address,address,address> output;
};

extern "C" u64 source_origins_body(address state_ptr, address iterator, usize count) on cpu {
    let state = unsafe_position<SourceOriginsState>(state_ptr);
    let fn_next = state.next;
    let fn_unknown = state.unknown;
    let fn_append = state.append;
    let fn_output = state.output;
    if (fn_next == cfn<address,address>()
        || fn_unknown == cfn<void,address>()
        || fn_append == cfn<void,address,address>()
        || fn_output == cfn<u32,address,address,address,address>()) {
        return 0u64;
    }
    bool collect = state.result != address();
    if (count == 0u64) {
        if (collect) { fn_unknown(state.result); }
        return 1u64;
    }
    address origin = fn_next(iterator);
    while (origin != address()) {
        if (unsafe_position<ResidencyOriginTag>(origin) == ResidencyOriginTag::Output) {
            if (fn_output(state.context, state.path, state.result, origin_payload(origin)) != 0 && !collect) {
                return 1u64;
            }
        } else {
            if (!collect) { return 1u64; }
            fn_append(state.result, origin);
        }
        origin = fn_next(iterator);
    }
    return 0u64;
}

struct SourceEvalFrame {
    address value;
    address path;
    address target;
    address cond;
    address yes_buf;
    address no_buf;
    u32 stage;
    u32 owns_path;
};

struct SourceEvalStack { address data; u64 len; u64 cap; };

void push_source_eval(inout SourceEvalStack stack, SourceEvalFrame frame) on cpu {
    if (stack.len + 1u64 > stack.cap) {
        stack.cap = stack.cap * 2u64;
        stack.data = realloc_bytes(stack.data, stack.cap * size_of<SourceEvalFrame>());
    }
    unsafe_position<SourceEvalFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<SourceEvalFrame>())) = frame;
    stack.len += 1u64;
}

extern "C" u32 resolve_residency_source(address context, address value, address path, address result,
    u32 check_root, usize residency_size,
    cfn<u32,address> possible,
    cfn<void,address,address,address,address> finish_choice,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<void,address> unknown,
    cfn<void,address,address> append,
    cfn<u32,address,address,address,address> output) on cpu
    requires nonzero(possible) requires nonzero(finish_choice) requires nonzero(visit_origins)
    requires nonzero(next) requires nonzero(unknown) requires nonzero(append) requires nonzero(output) {
    if (check_root != 0 && possible(path) == 0) { return 0; }
    if (result != address()) {
        SourceEvalStack stack = SourceEvalStack(alloc_bytes(4u64 * size_of<SourceEvalFrame>()), 1u64, 4u64);
        unsafe_position<SourceEvalFrame>(stack.data) =
            SourceEvalFrame(value, unsafe_position<address>(path), result, address(), address(), address(), 0, 0);
        while (stack.len != 0u64) {
            stack.len -= 1u64;
            SourceEvalFrame cur = unsafe_position<SourceEvalFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<SourceEvalFrame>()));
            if (cur.stage == 1) {
                finish_choice(cur.cond, cur.yes_buf, cur.no_buf, cur.target);
                free_bytes(cur.no_buf);
                free_bytes(cur.yes_buf);
            } else {
                if (cur.owns_path == 0 || possible(address_of(cur.path)) != 0) {
                    address current = cur.value;
                    while (true) {
                        let node = residency_node(current);
                        if (node.branch.condition == address()) {
                            if (node.origins != address()) {
                                let state = SourceOriginsState(context, address_of(cur.path), cur.target, next, unknown, append, output);
                                visit_origins(node.origins, address_of(state), c_function(source_origins_body));
                            }
                            break;
                        }
                        let truth = condition_truth_in(node.branch.condition, address_of(cur.path), possible);
                        if (truth == PathTruth::Unknown) {
                            let yes_buf = alloc_bytes(residency_size);
                            let no_buf = alloc_bytes(residency_size);
                            zero_bytes(yes_buf, residency_size);
                            zero_bytes(no_buf, residency_size);
                            let yes_path = assume_condition_clause(node.branch.condition, address_of(cur.path), 1);
                            let no_path = assume_condition_clause(node.branch.condition, address_of(cur.path), 0);
                            push_source_eval(stack, SourceEvalFrame(address(), address(), cur.target, node.branch.condition, yes_buf, no_buf, 1, 0));
                            push_source_eval(stack, SourceEvalFrame(node.branch.no, no_path, no_buf, address(), address(), address(), 0, 1));
                            push_source_eval(stack, SourceEvalFrame(node.branch.yes, yes_path, yes_buf, address(), address(), address(), 0, 1));
                            break;
                        }
                        current = truth == PathTruth::True ? node.branch.yes : node.branch.no;
                    }
                }
                if (cur.owns_path != 0) { clause_release(cur.path); }
            }
        }
        free_bytes(stack.data);
        return 0;
    }
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(value, unsafe_position<address>(path), 0);
    u32 found = 0;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (found == 0 && (cur.owned == 0 || possible(address_of(cur.path)) != 0)) {
            let node = residency_node(cur.value);
            if (node.branch.condition != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(node.branch.condition, 0)));
                address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(node.branch.condition, 1)));
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(node.branch.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(node.branch.yes, yes_path, 1);
                len += 2u64;
            } else if (node.origins != address()) {
                let state = SourceOriginsState(context, address_of(cur.path), address(), next, unknown, append, output);
                if (visit_origins(node.origins, address_of(state), c_function(source_origins_body)) != 0u64) {
                    found = 1;
                }
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return found;
}

struct DepOriginsState {
    u32 mode;
    address names;
    address wanted;
    usize output_fn_offset;
    usize output_args_offset;
    cfn<address,address> next_origin;
    cfn<void,address,address> insert;
    cfn<void,address,address> walk_arguments;
    cfn<u32,address,address> matches;
    cfn<void,address,KeyOriginProjection,address> append;
};

extern "C" u64 dep_origins_body(address state_ptr, address iterator, usize count) on cpu {
    let state = unsafe_position<DepOriginsState>(state_ptr);
    let fn_next_origin = state.next_origin;
    if (count == 0u64 || fn_next_origin == cfn<address,address>()) {
        return 0u64;
    }
    if (state.mode == 0) {
        let fn_insert = state.insert;
        let fn_walk_arguments = state.walk_arguments;
        if (fn_insert == cfn<void,address,address>() || fn_walk_arguments == cfn<void,address,address>()) {
            return 0u64;
        }
        address origin = fn_next_origin(iterator);
        while (origin != address()) {
            if (unsafe_position<ResidencyOriginTag>(origin) == ResidencyOriginTag::Output) {
                address out = origin_payload(origin);
                fn_insert(state.names, unsafe_address(address_bits(out) + state.output_fn_offset));
                fn_walk_arguments(state.names, unsafe_address(address_bits(out) + state.output_args_offset));
            }
            origin = fn_next_origin(iterator);
        }
        return 0u64;
    }
    if (state.mode == 1) {
        let fn_emit = state.insert;
        if (fn_emit == cfn<void,address,address>()) { return 0u64; }
        address origin = fn_next_origin(iterator);
        while (origin != address()) {
            if (unsafe_position<ResidencyOriginTag>(origin) == ResidencyOriginTag::Input) {
                fn_emit(state.names, origin_payload(origin));
            }
            origin = fn_next_origin(iterator);
        }
        return 0u64;
    }
    let fn_matches = state.matches;
    let fn_append = state.append;
    if (fn_matches == cfn<u32,address,address>() || fn_append == cfn<void,address,KeyOriginProjection,address>()) {
        return 0u64;
    }
    address origin = fn_next_origin(iterator);
    while (origin != address()) {
        let tag = unsafe_position<ResidencyOriginTag>(origin);
        if (tag == ResidencyOriginTag::Input) {
            address input = origin_payload(origin);
            address matched = state.wanted != address() && fn_matches(state.wanted, input) != 0 ? input : address();
            fn_append(state.names, KeyOriginProjection::Input, matched);
        } else if (tag == ResidencyOriginTag::Output) {
            fn_append(state.names, KeyOriginProjection::Output, origin_payload(origin));
        } else {
            fn_append(state.names, KeyOriginProjection::Concrete, origin);
        }
        origin = fn_next_origin(iterator);
    }
    return 0u64;
}

void walk_residency_origins(address value, DepOriginsState state,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins) on cpu
    requires nonzero(visit_origins) {
    address stack = alloc_bytes(4u64 * size_of<address>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<address>(stack) = value;
    while (len != 0u64) {
        len -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack) + len * size_of<address>()));
        let shape = residency_node(cur);
        if (shape.branch.condition != address()) {
            if (len + 2u64 > cap) {
                cap = cap * 2u64;
                stack = realloc_bytes(stack, cap * size_of<address>());
            }
            unsafe_position<address>(unsafe_address(address_bits(stack) + len * size_of<address>())) = shape.branch.no;
            unsafe_position<address>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<address>())) = shape.branch.yes;
            len += 2u64;
        } else if (shape.origins != address()) {
            visit_origins(shape.origins, address_of(state), c_function(dep_origins_body));
        }
    }
    free_bytes(stack);
}

void walk_residency_dependency(address names, address value,
    usize output_fn_offset, usize output_args_offset,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address,address> insert,
    cfn<void,address,address> walk_arguments) on cpu
    requires nonzero(visit_origins) requires nonzero(next_origin)
    requires nonzero(insert) requires nonzero(walk_arguments) {
    let state = DepOriginsState(0, names, address(), output_fn_offset, output_args_offset,
        next_origin, insert, walk_arguments, cfn<u32,address,address>(), cfn<void,address,KeyOriginProjection,address>());
    walk_residency_origins(value, state, visit_origins);
}

extern "C" void visit_residency_inputs(address value, address context,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address,address> emit) on cpu
    requires nonzero(visit_origins) requires nonzero(next_origin) requires nonzero(emit) {
    let state = DepOriginsState(1, context, address(), 0u64, 0u64,
        next_origin, emit, cfn<void,address,address>(), cfn<u32,address,address>(), cfn<void,address,KeyOriginProjection,address>());
    walk_residency_origins(value, state, visit_origins);
}

struct AddressStack { address data; u64 len; u64 cap; };

void push_address(inout AddressStack stack, address item) on cpu {
    if (stack.len + 1u64 > stack.cap) {
        stack.cap = stack.cap * 2u64;
        stack.data = realloc_bytes(stack.data, stack.cap * size_of<address>());
    }
    unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.len * size_of<address>())) = item;
    stack.len += 1u64;
}

void walk_dependency_model(address names, address root,
    usize residency_offset, usize elements_offset, usize output_fn_offset, usize output_args_offset,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address,address> insert,
    cfn<void,address,address> walk_arguments) on cpu
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field)
    requires nonzero(visit_origins) requires nonzero(next_origin)
    requires nonzero(insert) requires nonzero(walk_arguments) {
    AddressStack stack = AddressStack(alloc_bytes(4u64 * size_of<address>()), 1u64, 4u64);
    unsafe_position<address>(stack.data) = root;
    while (stack.len != 0u64) {
        stack.len -= 1u64;
        address value = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.len * size_of<address>()));
        let returned = unsafe_position<BoxedPayloadLayout>(value);
        address slot = unsafe_address(address_bits(value) + size_of<ResidencyHeader>());
        if (returned.tag == u32(ReturnedTag::Dataset)) {
            walk_residency_dependency(names, unsafe_address(address_bits(returned.payload) + residency_offset),
                output_fn_offset, output_args_offset, visit_origins, next_origin, insert, walk_arguments);
            if (maximum(slot) != 0) {
                let element = element_known(returned.payload, elements_offset);
                if (element != address()) { push_address(stack, element); }
            }
        } else if (returned.tag == u32(ReturnedTag::OwnedValue)) {
            let node = owned(slot);
            u64 fi = node.fields;
            while (fi != 0u64) {
                fi -= 1u64;
                address child = field(slot, fi);
                if (child != address()) { push_address(stack, child); }
            }
        }
    }
    free_bytes(stack.data);
}

extern "C" void collect_residency_dependencies(address names, address cursor,
    address calls, usize call_count, usize call_stride, usize call_fn_offset, usize call_args_offset,
    usize residency_offset, usize elements_offset, usize output_fn_offset, usize output_args_offset,
    cfn<DependencyItem,address> next,
    cfn<void,address,address> insert,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address,address> walk_arguments) on cpu
    requires nonzero(next) requires nonzero(insert) requires nonzero(maximum)
    requires nonzero(owned) requires nonzero(field) requires nonzero(visit_origins)
    requires nonzero(next_origin) requires nonzero(walk_arguments) {
    usize ci = 0u64;
    while (ci < call_count) {
        address call = unsafe_address(address_bits(calls) + ci * call_stride);
        insert(names, unsafe_address(address_bits(call) + call_fn_offset));
        walk_arguments(names, unsafe_address(address_bits(call) + call_args_offset));
        ci += 1u64;
    }
    DependencyItem item = next(cursor);
    while (item.kind != DependencyItemKind::End) {
        if (item.kind == DependencyItemKind::Model) {
            walk_dependency_model(names, item.value, residency_offset, elements_offset,
                output_fn_offset, output_args_offset, maximum, owned, field,
                visit_origins, next_origin, insert, walk_arguments);
        } else if (item.kind == DependencyItemKind::Residency) {
            walk_residency_dependency(names, item.value, output_fn_offset, output_args_offset,
                visit_origins, next_origin, insert, walk_arguments);
        }
        item = next(cursor);
    }
}

bool same_residency_condition(address a, address b) on cpu {
    return a != address() && equal_condition_structure(condition_roots(a), condition_roots(b));
}

enum ChoiceAction:u32 { Absent=0; Yes=1; No=2; Join=3; Select=4; };

ChoiceAction choose_condition_action(address when, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    let roots = condition_roots(when);
    if (possible(roots.when_false) == 0 && possible(roots.when_true) == 0) { return ChoiceAction::Absent; }
    let no_source = clause_source(roots.when_false);
    let yes_source = clause_source(roots.when_true);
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
        && compare_proof_condition(condition_roots(candidate), condition_roots(limit)) < 0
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
    if (cmp < 0) { return 1; }
    if (cmp > 0) { return 2; }
    return 3;
}

struct AlgebraFrame {
    u32 kind;
    address a;
    address b;
    address c;
    address d;
};

struct AlgebraStack { address data; u64 len; u64 cap; };

void push_algebra_frame(inout AlgebraStack stack, AlgebraFrame frame) on cpu {
    if (stack.len + 1u64 > stack.cap) {
        stack.cap = stack.cap * 2u64;
        stack.data = realloc_bytes(stack.data, stack.cap * size_of<AlgebraFrame>());
    }
    unsafe_position<AlgebraFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<AlgebraFrame>())) = frame;
    stack.len += 1u64;
}

void step_conditional_frame(inout AlgebraStack stack, AlgebraFrame cur, usize residency_size,
    cfn<u32,address,address> equal, cfn<u32,address> possible,
    cfn<void,address,address> clone, cfn<void,address,address,address,address> make_selected) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(clone) requires nonzero(make_selected) {
    address when = cur.a;
    address yes = cur.b;
    address no = cur.c;
    address output = cur.d;
    let action = choose_condition_action(when, possible);
    if (action == ChoiceAction::Absent) { return; }
    if (action == ChoiceAction::Yes) { clone(yes, output); return; }
    if (action == ChoiceAction::No) { clone(no, output); return; }
    if (action == ChoiceAction::Join) {
        clone(yes, output);
        push_algebra_frame(stack, AlgebraFrame(1, output, no, address(), address()));
        return;
    }

    address left_value = yes;
    address right_value = no;
    ResidencyBranch left = residency_branch(left_value);
    ResidencyBranch right = residency_branch(right_value);
    while (true) {
        if (same_residency_condition(right.condition, when) && equal(left_value, right.yes) != 0) {
            right_value = right.no;
            right = residency_branch(right_value);
        } else if (same_residency_condition(left.condition, when) && equal(right_value, left.no) != 0) {
            left_value = left.yes;
            left = residency_branch(left_value);
        } else {
            break;
        }
    }
    bool exclusive = condition_exclusive(when, possible);
    if (exclusive) {
        if (same_residency_condition(left.condition, when)) {
            left_value = left.yes;
            left = residency_branch(left_value);
        }
        if (same_residency_condition(right.condition, when)) {
            right_value = right.no;
            right = residency_branch(right_value);
        }
    }
    if (equal(left_value, right_value) != 0) {
        clone(left_value, output);
        return;
    }
    u32 mask = exclusive ? choose_split_mask(when, left.condition, right.condition, possible) : 0;
    if (mask == 0) {
        make_selected(when, left_value, right_value, output);
        return;
    }
    address first = (mask & 1) != 0 ? left.condition : right.condition;
    address yy = (mask & 1) != 0 ? left.yes : left_value;
    address yn = (mask & 1) != 0 ? left.no : left_value;
    address ny = (mask & 2) != 0 ? right.yes : right_value;
    address nn = (mask & 2) != 0 ? right.no : right_value;
    address yes_buf = alloc_bytes(residency_size);
    address no_buf = alloc_bytes(residency_size);
    zero_bytes(yes_buf, residency_size);
    zero_bytes(no_buf, residency_size);
    push_algebra_frame(stack, AlgebraFrame(2, yes_buf, no_buf, address(), address()));
    push_algebra_frame(stack, AlgebraFrame(0, first, yes_buf, no_buf, output));
    push_algebra_frame(stack, AlgebraFrame(0, when, yn, nn, no_buf));
    push_algebra_frame(stack, AlgebraFrame(0, when, yy, ny, yes_buf));
}

void step_join_frame(inout AlgebraStack stack, AlgebraFrame cur, usize residency_size,
    cfn<u32,address,address> equal, cfn<u32,address> possible, cfn<u32,address> empty,
    cfn<void,address,address> clone, cfn<void,address,address> extend_origins, cfn<void,address> set_unknown) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty)
    requires nonzero(clone) requires nonzero(extend_origins) requires nonzero(set_unknown) {
    address left = cur.a;
    address right = cur.b;
    if (equal(left, right) != 0) { return; }
    ResidencyNode a = residency_node(left);
    ResidencyNode b = residency_node(right);
    bool left_selected = a.branch.condition != address();
    bool right_selected = b.branch.condition != address();
    bool left_origins = a.origins != address();
    bool right_origins = b.origins != address();
    if (!right_selected && !right_origins) { return; }
    if (!left_selected && !left_origins) { clone(right, left); return; }
    if (left_origins && right_origins) {
        if (empty(a.origins) != 0 || empty(b.origins) != 0) { set_unknown(left); }
        else { extend_origins(left, right); }
        return;
    }
    bool split_left = left_selected
        && (!right_selected || compare_proof_condition(condition_roots(a.branch.condition), condition_roots(b.branch.condition)) <= 0);
    address pivot = split_left ? a.branch.condition : b.branch.condition;
    address right_yes = right;
    address right_no = right;
    if (!split_left || (same_residency_condition(b.branch.condition, pivot) && condition_exclusive(pivot, possible))) {
        right_yes = b.branch.yes;
        right_no = b.branch.no;
    }
    address yes_buf = alloc_bytes(residency_size);
    address no_buf = alloc_bytes(residency_size);
    address out_buf = alloc_bytes(residency_size);
    zero_bytes(yes_buf, residency_size);
    zero_bytes(no_buf, residency_size);
    zero_bytes(out_buf, residency_size);
    clone(split_left ? a.branch.yes : left, yes_buf);
    clone(split_left ? a.branch.no : left, no_buf);
    push_algebra_frame(stack, AlgebraFrame(3, left, out_buf, yes_buf, no_buf));
    push_algebra_frame(stack, AlgebraFrame(0, pivot, yes_buf, no_buf, out_buf));
    push_algebra_frame(stack, AlgebraFrame(1, no_buf, right_no, address(), address()));
    push_algebra_frame(stack, AlgebraFrame(1, yes_buf, right_yes, address(), address()));
}

void run_residency_algebra(AlgebraFrame initial, usize residency_size,
    cfn<u32,address,address> equal, cfn<u32,address> possible, cfn<u32,address> empty,
    cfn<void,address,address> clone, cfn<void,address,address,address,address> make_selected,
    cfn<void,address,address> extend_origins, cfn<void,address> set_unknown, cfn<void,address> drop_residency) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty)
    requires nonzero(clone) requires nonzero(make_selected)
    requires nonzero(extend_origins) requires nonzero(set_unknown) requires nonzero(drop_residency) {
    AlgebraStack stack = AlgebraStack(alloc_bytes(8u64 * size_of<AlgebraFrame>()), 1u64, 8u64);
    unsafe_position<AlgebraFrame>(stack.data) = initial;
    while (stack.len != 0u64) {
        stack.len -= 1u64;
        AlgebraFrame cur = unsafe_position<AlgebraFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<AlgebraFrame>()));
        if (cur.kind == 0) {
            step_conditional_frame(stack, cur, residency_size, equal, possible, clone, make_selected);
        } else if (cur.kind == 1) {
            step_join_frame(stack, cur, residency_size, equal, possible, empty, clone, extend_origins, set_unknown);
        } else if (cur.kind == 2) {
            drop_residency(cur.b);
            drop_residency(cur.a);
            free_bytes(cur.b);
            free_bytes(cur.a);
        } else {
            drop_residency(cur.a);
            copy_bytes(cur.a, cur.b, residency_size);
            free_bytes(cur.b);
            drop_residency(cur.d);
            drop_residency(cur.c);
            free_bytes(cur.d);
            free_bytes(cur.c);
        }
    }
    free_bytes(stack.data);
}

extern "C" void build_residency_conditional(address when, address yes, address no, address output, usize residency_size,
    cfn<u32,address,address> equal, cfn<u32,address> possible, cfn<u32,address> empty,
    cfn<void,address,address> clone, cfn<void,address,address,address,address> make_selected,
    cfn<void,address,address> extend_origins, cfn<void,address> set_unknown, cfn<void,address> drop_residency) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty)
    requires nonzero(clone) requires nonzero(make_selected)
    requires nonzero(extend_origins) requires nonzero(set_unknown) requires nonzero(drop_residency) {
    run_residency_algebra(AlgebraFrame(0, when, yes, no, output), residency_size,
        equal, possible, empty, clone, make_selected, extend_origins, set_unknown, drop_residency);
}

extern "C" void join_residency_into(address left, address right, usize residency_size,
    cfn<u32,address,address> equal, cfn<u32,address> possible, cfn<u32,address> empty,
    cfn<void,address,address> clone, cfn<void,address,address,address,address> make_selected,
    cfn<void,address,address> extend_origins, cfn<void,address> set_unknown, cfn<void,address> drop_residency) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty)
    requires nonzero(clone) requires nonzero(make_selected)
    requires nonzero(extend_origins) requires nonzero(set_unknown) requires nonzero(drop_residency) {
    run_residency_algebra(AlgebraFrame(1, left, right, address(), address()), residency_size,
        equal, possible, empty, clone, make_selected, extend_origins, set_unknown, drop_residency);
}

extern "C" void collect_query_value_key(address context, address value, address path, address wanted,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<u32,address,address> matches,
    cfn<void,address,KeyOriginProjection,address> append,
    cfn<void,address,address> finish_group) on cpu
    requires nonzero(visit_origins) requires nonzero(next)
    requires nonzero(matches) requires nonzero(append) requires nonzero(finish_group) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(value, unsafe_position<address>(path), 0);
    let state = DepOriginsState(2, context, wanted, 0u64, 0u64,
        next, cfn<void,address,address>(), cfn<void,address,address>(), matches, append);
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        let node = residency_node(cur.value);
        if (node.branch.condition != address()) {
            if (len + 2u64 > cap) {
                cap = cap * 2u64;
                stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
            }
            address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(node.branch.condition, 0)));
            address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(node.branch.condition, 1)));
            unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(node.branch.no, no_path, 1);
            unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(node.branch.yes, yes_path, 1);
            len += 2u64;
        } else if (node.origins != address()) {
            walk_residency_origins(cur.value, state, visit_origins);
            finish_group(context, address_of(cur.path));
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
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

address reserve_part_slot(inout PathWalkBufs bufs, usize part_stride) on cpu {
    if (bufs.depth + 1u64 > bufs.part_cap) {
        bufs.part_cap = bufs.part_cap * 2u64;
        bufs.parts = realloc_bytes(bufs.parts, bufs.part_cap * part_stride);
    }
    return unsafe_address(address_bits(bufs.parts) + bufs.depth * part_stride);
}

extern "C" void walk_resource_paths(address context, address value, u32 is_owned,
    usize residency_offset, usize elements_offset, usize part_stride, usize part_payload_offset,
    EmptyElements empty,
    cfn<void,address,address,address,usize> dataset,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(dataset) requires nonzero(maximum) requires nonzero(owned) requires nonzero(field) {
    PathWalkBufs bufs = PathWalkBufs(
        alloc_bytes(4u64 * size_of<PathWalkFrame>()), 4u64, 1u64,
        alloc_bytes(4u64 * part_stride), 4u64, 0u64
    );
    unsafe_position<PathWalkFrame>(bufs.frames) = PathWalkFrame(value, is_owned, 0, 0, 0u64, 0u64);
    let absent = ResidencySelectedLayout(0, 0, address(), address(), address());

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
                            address pdst = reserve_part_slot(bufs, part_stride);
                            zero_bytes(pdst, part_stride);
                            write_part_tag(pdst, u32(ResidencyInputPart::Family));
                            dataset(context, address_of(absent), bufs.parts, bufs.depth + 1u64);
                        }
                        bufs.frame_len -= 1u64;
                        if (cur.pushed_part != 0) { bufs.depth -= 1u64; }
                    } else {
                        address child = element_known(returned.payload, elements_offset);
                        if (child != address()) {
                            cur.phase = 2;
                            unsafe_position<PathWalkFrame>(top_slot) = cur;
                            address pdst = reserve_part_slot(bufs, part_stride);
                            zero_bytes(pdst, part_stride);
                            write_part_tag(pdst, u32(ResidencyInputPart::Family));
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
                    address pdst = reserve_part_slot(bufs, part_stride);
                    zero_bytes(pdst, part_stride);
                    write_part_field(pdst, part_payload_offset, fi);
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
    free_bytes(bufs.parts);
    free_bytes(bufs.frames);
}

extern "C" ResidencyPrefix find_residency_prefix(address context, u64 fields,
    cfn<address,address,u64> lookup) on cpu
    requires nonzero(lookup) {
    u64 count = fields;
    address residency = lookup(context, count);
    while (residency == address() && count != 0u64) {
        count -= 1u64;
        residency = lookup(context, count);
    }
    return ResidencyPrefix(residency, count);
}

extern "C" u32 resolve_output_availability(address source, address value, usize elements_offset,
    cfn<AvailabilityNode,address> owned,
    cfn<u32,address,address> present,
    cfn<u32,address> maximum,
    cfn<address,address,u64> field,
    cfn<void,address,u64> discard) on cpu
    requires nonzero(owned) requires nonzero(present) requires nonzero(maximum)
    requires nonzero(field) requires nonzero(discard) {
    let returned = unsafe_position<BoxedPayloadLayout>(value);
    address slot = unsafe_address(address_bits(value) + size_of<ResidencyHeader>());
    if (returned.tag == u32(ReturnedTag::Dataset)) {
        if (present(source, slot) == 0) { return 0; }
        if (maximum(slot) != 0) {
            address element = element_known(returned.payload, elements_offset);
            if (element != address()) {
                resolve_output_availability(source, element, elements_offset, owned, present, maximum, field, discard);
            }
        }
        return 1;
    }
    if (returned.tag != u32(ReturnedTag::OwnedValue)) { return 1; }

    AvailabilityNode node = owned(slot);
    u32 available = 1;
    u64 index = 0u64;
    while (index < node.fields) {
        address child = field(slot, index);
        if (child != address()
            && resolve_output_availability(source, child, elements_offset, owned, present, maximum, field, discard) == 0) {
            if (node.kind == AvailabilityKind::Variant) { discard(slot, index); }
            else { available = 0; }
        }
        index += 1u64;
    }
    return available;
}

struct BindOriginsState {
    ResidencyBinding visit;
    cfn<address,address> next;
    cfn<void,address> unknown;
    cfn<u32,ResidencyBinding,address> input;
    cfn<void,ResidencyBinding,address> output;
    cfn<void,address,address> concrete;
};

extern "C" u64 bind_origins_body(address state_ptr, address iterator, usize count) on cpu {
    let state = unsafe_position<BindOriginsState>(state_ptr);
    let fn_next = state.next;
    let fn_unknown = state.unknown;
    let fn_input = state.input;
    let fn_output = state.output;
    let fn_concrete = state.concrete;
    if (fn_next == cfn<address,address>()
        || fn_unknown == cfn<void,address>()
        || fn_input == cfn<u32,ResidencyBinding,address>()
        || fn_output == cfn<void,ResidencyBinding,address>()
        || fn_concrete == cfn<void,address,address>()) {
        return 0u64;
    }
    if (count == 0u64) {
        if (state.visit.materialize != 0) { fn_unknown(state.visit.result); }
        return 1u64;
    }
    address origin = fn_next(iterator);
    if (state.visit.materialize == 0 && count == 1u64) {
        if (origin != address() && unsafe_position<ResidencyOriginTag>(origin) == ResidencyOriginTag::Input) {
            return u64(fn_input(state.visit, origin_payload(origin)));
        }
        return 1u64;
    }
    while (origin != address()) {
        let tag = unsafe_position<ResidencyOriginTag>(origin);
        if (tag == ResidencyOriginTag::Input) { fn_input(state.visit, origin_payload(origin)); }
        else if (tag == ResidencyOriginTag::Output) { fn_output(state.visit, origin_payload(origin)); }
        else { fn_concrete(state.visit.result, origin); }
        origin = fn_next(iterator);
    }
    return u64(unsafe_position<ResidencySelectedLayout>(state.visit.result).tag != 0);
}

struct ChoiceEvalFrame {
    address value;
    address target;
    address cond;
    address yes_buf;
    address no_buf;
    u32 stage;
    u32 materialize;
};

struct ChoiceEvalStack { address data; u64 len; u64 cap; };

void push_choice_eval(inout ChoiceEvalStack stack, ChoiceEvalFrame frame) on cpu {
    if (stack.len + 1u64 > stack.cap) {
        stack.cap = stack.cap * 2u64;
        stack.data = realloc_bytes(stack.data, stack.cap * size_of<ChoiceEvalFrame>());
    }
    unsafe_position<ChoiceEvalFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<ChoiceEvalFrame>())) = frame;
    stack.len += 1u64;
}

extern "C" u32 bind_residency(ResidencyBinding visit, address value, usize residency_size,
    cfn<void,address,address,address,address> finish_choice,
    cfn<void,address> drop_residency,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<void,address> unknown,
    cfn<u32,ResidencyBinding,address> input,
    cfn<void,ResidencyBinding,address> output,
    cfn<void,address,address> concrete) on cpu
    requires nonzero(finish_choice) requires nonzero(drop_residency) requires nonzero(visit_origins) requires nonzero(next)
    requires nonzero(unknown) requires nonzero(input) requires nonzero(output) requires nonzero(concrete) {
    ResidencyNode root = residency_node(value);
    if (root.branch.condition == address() && root.origins == address()) { return 0; }
    bool temp_out = visit.materialize == 0 && root.branch.condition != address();
    address out_target = temp_out ? alloc_bytes(residency_size) : visit.result;
    if (temp_out) { zero_bytes(out_target, residency_size); }
    ChoiceEvalStack stack = ChoiceEvalStack(alloc_bytes(4u64 * size_of<ChoiceEvalFrame>()), 1u64, 4u64);
    unsafe_position<ChoiceEvalFrame>(stack.data) =
        ChoiceEvalFrame(value, out_target, address(), address(), address(), 0, temp_out ? 1 : visit.materialize);
    u32 leaf_ret = 0;
    while (stack.len != 0u64) {
        stack.len -= 1u64;
        ChoiceEvalFrame cur = unsafe_position<ChoiceEvalFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<ChoiceEvalFrame>()));
        if (cur.stage == 1) {
            finish_choice(cur.cond, cur.yes_buf, cur.no_buf, cur.target);
            free_bytes(cur.no_buf);
            free_bytes(cur.yes_buf);
        } else {
            ResidencyNode node = residency_node(cur.value);
            if (node.branch.condition != address()) {
                let yes_buf = alloc_bytes(residency_size);
                let no_buf = alloc_bytes(residency_size);
                zero_bytes(yes_buf, residency_size);
                zero_bytes(no_buf, residency_size);
                push_choice_eval(stack, ChoiceEvalFrame(address(), cur.target, node.branch.condition, yes_buf, no_buf, 1, 1));
                push_choice_eval(stack, ChoiceEvalFrame(node.branch.no, no_buf, address(), address(), address(), 0, 1));
                push_choice_eval(stack, ChoiceEvalFrame(node.branch.yes, yes_buf, address(), address(), address(), 0, 1));
            } else if (node.origins != address()) {
                let state = BindOriginsState(ResidencyBinding(visit.arguments, cur.target, cur.materialize), next, unknown, input, output, concrete);
                leaf_ret = u32(visit_origins(node.origins, address_of(state), c_function(bind_origins_body)));
            }
        }
    }
    free_bytes(stack.data);
    u32 bound = root.branch.condition != address() ? u32(unsafe_position<u32>(out_target) != 0) : leaf_ret;
    if (temp_out) {
        drop_residency(out_target);
        free_bytes(out_target);
    }
    return bound;
}

struct RefineOriginsState {
    address required;
    address result;
    cfn<address,address> next;
    cfn<void,address> unknown;
    cfn<void,address,address,address> apply_input;
    cfn<void,address,address> concrete;
};

extern "C" u64 refine_origins_body(address state_ptr, address iterator, usize count) on cpu {
    let state = unsafe_position<RefineOriginsState>(state_ptr);
    let fn_next = state.next;
    let fn_unknown = state.unknown;
    let fn_apply = state.apply_input;
    let fn_concrete = state.concrete;
    if (fn_next == cfn<address,address>()
        || fn_unknown == cfn<void,address>()
        || fn_apply == cfn<void,address,address,address>()
        || fn_concrete == cfn<void,address,address>()) {
        return 0u64;
    }
    if (count == 0u64) {
        fn_unknown(state.result);
        return 0u64;
    }
    address origin = fn_next(iterator);
    while (origin != address()) {
        if (unsafe_position<ResidencyOriginTag>(origin) == ResidencyOriginTag::Input) {
            fn_apply(state.required, origin_payload(origin), state.result);
        } else {
            fn_concrete(state.result, origin);
        }
        origin = fn_next(iterator);
    }
    return 0u64;
}

void refine_loop_residency(address required, address value, address result, usize residency_size,
    cfn<void,address,address,address,address> finish_choice,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address> unknown,
    cfn<void,address,address,address> apply_input,
    cfn<void,address,address> concrete) on cpu
    requires nonzero(finish_choice) requires nonzero(visit_origins) requires nonzero(next_origin)
    requires nonzero(unknown) requires nonzero(apply_input) requires nonzero(concrete) {
    ChoiceEvalStack stack = ChoiceEvalStack(alloc_bytes(4u64 * size_of<ChoiceEvalFrame>()), 1u64, 4u64);
    unsafe_position<ChoiceEvalFrame>(stack.data) =
        ChoiceEvalFrame(value, result, address(), address(), address(), 0, 0);
    while (stack.len != 0u64) {
        stack.len -= 1u64;
        ChoiceEvalFrame cur = unsafe_position<ChoiceEvalFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<ChoiceEvalFrame>()));
        if (cur.stage == 1) {
            finish_choice(cur.cond, cur.yes_buf, cur.no_buf, cur.target);
            free_bytes(cur.no_buf);
            free_bytes(cur.yes_buf);
        } else {
            ResidencyNode node = residency_node(cur.value);
            if (node.branch.condition != address()) {
                let yes_buf = alloc_bytes(residency_size);
                let no_buf = alloc_bytes(residency_size);
                zero_bytes(yes_buf, residency_size);
                zero_bytes(no_buf, residency_size);
                push_choice_eval(stack, ChoiceEvalFrame(address(), cur.target, node.branch.condition, yes_buf, no_buf, 1, 0));
                push_choice_eval(stack, ChoiceEvalFrame(node.branch.no, no_buf, address(), address(), address(), 0, 0));
                push_choice_eval(stack, ChoiceEvalFrame(node.branch.yes, yes_buf, address(), address(), address(), 0, 0));
            } else if (node.origins != address()) {
                let state = RefineOriginsState(required, cur.target, next_origin, unknown, apply_input, concrete);
                visit_origins(node.origins, address_of(state), c_function(refine_origins_body));
            }
        }
    }
    free_bytes(stack.data);
}

extern "C" address check_loop_residency(address context, address source_ctx, address local_req,
    address uses, usize count, usize stride, usize payload_offset,
    usize before_offset, usize after_offset, usize path_offset, usize residency_size,
    cfn<void,address> begin,
    cfn<u32,address,address> collect,
    cfn<u32,address> possible,
    cfn<u32,address,address> equal,
    cfn<void,address,address,address,address> finish_choice,
    cfn<void,address> drop_residency,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<void,address> unknown,
    cfn<void,address,address> append,
    cfn<u32,address,address,address,address> output,
    cfn<void,address,address,address> apply_input,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(begin) requires nonzero(collect) requires nonzero(possible)
    requires nonzero(equal) requires nonzero(finish_choice) requires nonzero(drop_residency)
    requires nonzero(visit_origins) requires nonzero(next) requires nonzero(unknown)
    requires nonzero(append) requires nonzero(output) requires nonzero(apply_input) requires nonzero(overlaps) {
    usize first = count;
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1) {
            first = index;
            break;
        }
        index += 1u64;
    }
    if (first == count) { return address(); }

    begin(context);
    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1
            && collect(context, unsafe_address(address_bits(item) + payload_offset)) == 0) {
            return address();
        }
        index += 1u64;
    }

    let eval_a = alloc_bytes(residency_size);
    let eval_b = alloc_bytes(residency_size);
    let ref_a = alloc_bytes(residency_size);
    let ref_b = alloc_bytes(residency_size);
    address failed = address();
    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1) {
            address edge = unsafe_address(address_bits(item) + payload_offset);
            address before = unsafe_address(address_bits(edge) + before_offset);
            address after = unsafe_address(address_bits(edge) + after_offset);
            address path = unsafe_address(address_bits(edge) + path_offset);
            zero_bytes(eval_a, residency_size);
            zero_bytes(eval_b, residency_size);
            resolve_residency_source(source_ctx, before, path, eval_a, 1, residency_size,
                possible, finish_choice, visit_origins, next, unknown, append, output);
            resolve_residency_source(source_ctx, after, path, eval_b, 1, residency_size,
                possible, finish_choice, visit_origins, next, unknown, append, output);
            u32 ok = 1;
            if (unsafe_position<u32>(eval_a) != 0 && unsafe_position<u32>(eval_b) != 0) {
                zero_bytes(ref_a, residency_size);
                zero_bytes(ref_b, residency_size);
                refine_loop_residency(local_req, eval_a, ref_a, residency_size,
                    finish_choice, visit_origins, next, unknown, apply_input, append);
                refine_loop_residency(local_req, eval_b, ref_b, residency_size,
                    finish_choice, visit_origins, next, unknown, apply_input, append);
                ok = compare_residency(ref_a, ref_b, path, 2, address(),
                    possible, equal, visit_origins, next, overlaps,
                    cfn<u32,address,address>(), cfn<u32,address,address,ResidencyTarget,address>());
                drop_residency(ref_b);
                drop_residency(ref_a);
            }
            drop_residency(eval_b);
            drop_residency(eval_a);
            if (ok == 0) {
                failed = edge;
                break;
            }
        }
        index += 1u64;
    }
    free_bytes(ref_b);
    free_bytes(ref_a);
    free_bytes(eval_b);
    free_bytes(eval_a);
    return failed;
}

extern "C" RequirementAdmission admit_residency_requirement(address path, ResidencyTarget target,
    address guards, usize guard_count,
    cfn<u32,address> possible,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(overlaps) {
    if (possible(path) == 0) { return RequirementAdmission::Inactive; }
    usize index = 0u64;
    while (index < guard_count) {
        ResidencyGuard guard = unsafe_position<ResidencyGuard>(
            unsafe_address(address_bits(guards) + index * size_of<ResidencyGuard>()));
        if (guard.target != target) {
            let assumed = assume_condition_clause(guard.condition, path, 1);
            let conflict = overlaps(address_of(assumed)) != 0;
            clause_release(assumed);
            if (conflict) { return RequirementAdmission::Conflict; }
        }
        index += 1u64;
    }
    return RequirementAdmission::Accept;
}

extern "C" address check_residency_query_guards(address query_ctx, address source_ctx, address required,
    address value, address wanted, address deferred_slot, address guards, usize guard_count, usize residency_size,
    cfn<address,address,address> project_guard,
    cfn<u32,address> possible,
    cfn<void,address,address,address,address> finish_choice,
    cfn<void,address> drop_residency,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<void,address> unknown,
    cfn<void,address,address> append,
    cfn<u32,address,address,address,address> output,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(project_guard) requires nonzero(possible) requires nonzero(finish_choice)
    requires nonzero(drop_residency) requires nonzero(visit_origins) requires nonzero(next)
    requires nonzero(unknown) requires nonzero(append) requires nonzero(output)
    requires nonzero(overlaps) requires nonzero(same_input) requires nonzero(insert) {
    let eval_buf = alloc_bytes(residency_size);
    u32 deferred = unsafe_position<u32>(deferred_slot);
    address failed = address();
    usize index = 0u64;
    while (index < guard_count) {
        address guard_ptr = unsafe_address(address_bits(guards) + index * size_of<ResidencyGuard>());
        ResidencyGuard guard = unsafe_position<ResidencyGuard>(guard_ptr);
        address path = project_guard(query_ctx, guard.condition);
        zero_bytes(eval_buf, residency_size);
        resolve_residency_source(source_ctx, value, address_of(path), eval_buf, 1, residency_size,
            possible, finish_choice, visit_origins, next, unknown, append, output);
        let visit = ResidencyVisit(eval_buf, address_of(path), wanted, guard.target, ResidencyCheckMode::Query, deferred);
        let res = check_residency(required, visit, possible, visit_origins, next, overlaps, same_input, insert);
        deferred = res.deferred;
        drop_residency(eval_buf);
        clause_release(path);
        if (res.accepted == 0) {
            failed = guard_ptr;
            break;
        }
        index += 1u64;
    }
    unsafe_position<u32>(deferred_slot) = deferred;
    free_bytes(eval_buf);
    return failed;
}

extern "C" void refine_loop_guards(address value, address guards, usize guard_count,
    cfn<void,address,ResidencyGuard> select) on cpu
    requires nonzero(select) {
    usize index = 0u64;
    while (index < guard_count) {
        ResidencyGuard guard = unsafe_position<ResidencyGuard>(
            unsafe_address(address_bits(guards) + index * size_of<ResidencyGuard>()));
        select(value, guard);
        index += 1u64;
    }
}
