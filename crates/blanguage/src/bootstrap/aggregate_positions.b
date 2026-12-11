module bootstrap.aggregate_positions;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ownership_position;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import codec.builtin_type;

address aggregate_word(address base, usize offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

address empty_choice_clause() on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    return checked_clause_facts(unsafe_address(address_bits(address_of(facts))));
}

extern "C" address aggregate_index_clause(PositionIndex index, usize element) on cpu {
    if (index.kind == 1) {
        return usize(index.value) == element ? empty_choice_clause() : clause_impossible();
    }
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    let owner = unsafe_address(address_bits(address_of(facts)));
    u8 scalar = u8(u32(BuiltinScalar::U32));
    let unsigned32 = unsafe_address(address_bits(address_of(scalar)));
    FactKey key;
    let fact = unsafe_address(address_bits(address_of(key)));
    materialize_fact(fact_bound(index.identity, unsigned32, u64(element), 1), fact);
    fact_tree_insert(owner, fact);
    materialize_fact(fact_bound(index.identity, unsigned32, u64(element), 0), fact);
    fact_tree_insert(owner, fact);
    return checked_clause_facts(owner);
}

address bound_u32_clause(address identity, u32 value, u32 minimum) on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    let owner = unsafe_address(address_bits(address_of(facts)));
    u8 scalar = u8(u32(BuiltinScalar::U32));
    FactKey key;
    let fact = unsafe_address(address_bits(address_of(key)));
    materialize_fact(fact_bound(identity, address_of(scalar), u64(value), minimum), fact);
    fact_tree_insert(owner, fact);
    return checked_clause_facts(owner);
}

extern "C" AggregateCondition aggregate_index_condition(PositionIndex index, usize element) on cpu {
    if (index.kind != 2) {
        if (index.kind == 1 && usize(index.value) == element) {
            return AggregateCondition(clause_impossible(), empty_choice_clause());
        }
        return AggregateCondition(empty_choice_clause(), clause_impossible());
    }
    u32 n = u32(element);
    address no = clause_impossible();
    if (n != 0) {
        address below = bound_u32_clause(index.identity, n - 1, 0);
        address next = combine_clause_either(no, below);
        clause_release(no);
        clause_release(below);
        no = next;
    }
    if (n != 4294967295) {
        address above = bound_u32_clause(index.identity, n + 1, 1);
        address next = combine_clause_either(no, above);
        clause_release(no);
        clause_release(above);
        no = next;
    }
    return AggregateCondition(no, aggregate_index_clause(index, element));
}

usize find_owner_component(OwnedSelection input, address target, cfn<u32,address,address> equal) on cpu
    requires nonzero(equal) {
    usize component = 0u64;
    while (component < input.owner.count) {
        let owner = aggregate_word(input.owner.data, component * input.positions.stride);
        if (equal(owner, target) != 0) { return component; }
        component += 1u64;
    }
    return component;
}

struct ChoiceFrame { PositionIndex index; usize element; usize count; address path; };
enum OwnedResolution:u32 { Invalid=0; Skip=1; Expand=2; Ready=3; };
struct Resolution { OwnedResolution kind; PositionIndex index; usize count; };

address choice_frame(OrderedTree stack, usize at) on cpu {
    return aggregate_word(stack.records, at * size_of<ChoiceFrame>());
}

address selected_frame(OrderedTree stack, PositionIndex index) on cpu {
    usize depth = stack.count;
    while (depth != 0u64) {
        depth -= 1u64;
        let frame = choice_frame(stack, depth);
        if (compare_position_index(unsafe_position<ChoiceFrame>(frame).index, index) == 0) { return frame; }
    }
    return address();
}

Resolution resolve_owned_targets(OwnedSelection input, OrderedTree stack, cfn<u32,address,address> equal) on cpu
    requires nonzero(equal) {
    let no_index = PositionIndex(0, 0, address(), 0u64);
    usize output = 0u64;
    while (output < input.targets.count) {
        address target = aggregate_word(input.targets.data, output * input.positions.stride);
        while (true) {
            let component = find_owner_component(input, target, equal);
            if (component < input.owner.count) {
                unsafe_position<usize>(aggregate_word(input.scratch, output * size_of<usize>())) = component;
                break;
            }
            let position = inspect_position(target, input.positions);
            if (position.kind != 10) { return Resolution(OwnedResolution::Invalid, no_index, 0u64); }
            let previous = selected_frame(stack, position.index);
            if (previous == address()) { return Resolution(OwnedResolution::Expand, position.index, position.count); }
            let element = unsafe_position<ChoiceFrame>(previous).element;
            if (element >= position.count) { return Resolution(OwnedResolution::Skip, no_index, 0u64); }
            target = position_child(target, element, input.positions);
        }
        output += 1u64;
    }
    return Resolution(OwnedResolution::Ready, no_index, 0u64);
}

address choice_path(OrderedTree stack, usize depth, address initial) on cpu {
    if (depth == 0u64) { return initial; }
    return unsafe_position<ChoiceFrame>(choice_frame(stack, depth - 1u64)).path;
}

address bind_choice_path(address parent, PositionIndex index, usize element) on cpu {
    let guard = aggregate_index_clause(index, element);
    let result = combine_clause_both(parent, guard);
    clause_release(guard);
    return result;
}

bool advance_choice(address owner, address initial) on cpu {
    OrderedTree stack = unsafe_position<OrderedTree>(owner);
    while (stack.count != 0u64) {
        let depth = stack.count - 1u64;
        let slot = choice_frame(stack, depth);
        ChoiceFrame last = unsafe_position<ChoiceFrame>(slot);
        clause_release(last.path);
        last.element += 1u64;
        if (last.element < last.count) {
            last.path = bind_choice_path(choice_path(stack, depth, initial), last.index, last.element);
            unsafe_position<ChoiceFrame>(slot) = last;
            return true;
        }
        stack.count = depth;
        unsafe_position<OrderedTree>(owner).count = depth;
    }
    return false;
}

void release_choices(address owner) on cpu {
    let stack = unsafe_position<OrderedTree>(owner);
    usize count = stack.count;
    while (count != 0u64) {
        count -= 1u64;
        clause_release(unsafe_position<ChoiceFrame>(choice_frame(stack, count)).path);
    }
    fact_tree_clear(owner);
}

extern "C" u32 collect_owned_proof_choices(OwnedSelection input, OwnedSelectionHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.emit) {
    OrderedTree stack = OrderedTree(address(), 0u64, 0u64, 0u64);
    let owner = unsafe_address(address_bits(address_of(stack)));
    let initial = empty_choice_clause();
    u32 valid = 1;
    while (true) {
        let frames = unsafe_position<OrderedTree>(owner);
        let resolution = resolve_owned_targets(input, frames, host.equal);
        if (resolution.kind == OwnedResolution::Invalid) {
            valid = 0;
            break;
        }
        let path = choice_path(frames, frames.count, initial);
        if (resolution.kind == OwnedResolution::Expand && resolution.count != 0u64) {
            let selected = bind_choice_path(path, resolution.index, 0u64);
            let slot = ordered_tree_prepare(owner, size_of<ChoiceFrame>());
            unsafe_position<ChoiceFrame>(slot) = ChoiceFrame(resolution.index, 0u64, resolution.count, selected);
            unsafe_position<OrderedTree>(owner).count = frames.count + 1u64;
            continue;
        }
        if (resolution.kind == OwnedResolution::Ready) {
            clause_retain(path);
            host.emit(host.context, AggregateChoice(AggregateComponents(input.scratch, input.targets.count), path));
        }
        if (!advance_choice(owner, initial)) { break; }
    }
    release_choices(owner);
    clause_release(initial);
    return valid;
}
