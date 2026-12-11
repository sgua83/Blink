module bootstrap.ownership_presence;
import blink.windows.memory;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.ownership_position;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import bootstrap.value_conditions;
import bootstrap.predicate_cases_types;
import bootstrap.predicate_cases;

const u64 PRESENCE_FULL_MAX = 18446744073709551615u64;

struct PresenceInputRecord {
    IdentityKey identity;
    u64 reg;
    u8 scalar;
    u32 has_constant;
    u64 constant;
    address base;
    OrderedTree domains;
    ProofRangeStorage ranges;
    u32 nonzero;
};

address alloc_presence(address layout) on cpu {
    let width = unsafe_position<PresenceView>(layout).width;
    let slot = HeapAlloc(GetProcessHeap(), 0, width);
    unsafe_position<PresenceTag>(slot) = PresenceTag::None;
    return slot;
}

void free_presence(address slot, address layout, cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    write_truth(slot, 0, layout, drop_payload);
    HeapFree(GetProcessHeap(), 0, slot);
}

struct PresenceCore {
    address layout;
    cfn<void,address,SharedNodeKind> drop_payload;
};

PresenceCore host_core(Host host) on cpu {
    return PresenceCore(host.layout, host.drop_payload);
}

void clone_presence_input(address output, address src, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    write_truth(output, 0, core.layout, core.drop_payload);
    unsafe_position<PresenceTag>(output) = PresenceTag::Input;
    let payload_offset = unsafe_position<PresenceView>(core.layout).payload_offset;
    let dst = unsafe_address(address_bits(output) + payload_offset);
    let s = unsafe_position<PresenceInputRecord>(src);
    OrderedTree empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProofRangeStorage empty_ranges = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    unsafe_position<PresenceInputRecord>(dst) = PresenceInputRecord(
        s.identity, s.reg, s.scalar, s.has_constant, s.constant, s.base, empty_tree, empty_ranges, s.nonzero
    );
    if (s.base != address()) { clause_retain(s.base); }
    domain_tree_copy(
        address_of(unsafe_position<PresenceInputRecord>(src).domains),
        address_of(unsafe_position<PresenceInputRecord>(dst).domains)
    );
    proof_range_clone(
        address_of(unsafe_position<PresenceInputRecord>(src).ranges),
        address_of(unsafe_position<PresenceInputRecord>(dst).ranges)
    );
}

void take_shared_presence_core(address shared, address output, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    let width = unsafe_position<PresenceView>(core.layout).width;
    if (take_unique_shared_position(shared, output, width) == 0) {
        clone_presence_core(output, shared, core);
        release_shared_presence(shared, core.layout, core.drop_payload);
    }
}

Node read_presence(address value, address layout) on cpu {
    let kind = unsafe_position<PresenceTag>(value);
    Node result = Node(u32(kind), 0, omitted_index(), omitted_index(), address(), address(), address());
    if (kind == PresenceTag::None || kind == PresenceTag::All) { return result; }

    let view = unsafe_position<PresenceView>(layout);
    let payload = address_bits(value) + view.payload_offset;
    if (kind == PresenceTag::Input) {
        result.value = unsafe_address(payload);
    } else if (kind == PresenceTag::Selected) {
        let positions = unsafe_position<PositionView>(view.positions);
        let a = payload + view.first_index_offset;
        result.operation = u32(unsafe_position<u8>(unsafe_address(payload)));
        result.a = bootstrap.ownership_position::read_index(unsafe_address(a), positions);
        result.b = bootstrap.ownership_position::read_index(unsafe_address(a + positions.index_width), positions);
    } else if (kind == PresenceTag::Not) {
        result.first = unsafe_position<address>(unsafe_address(payload));
    } else {
        let branches = unsafe_position<PresenceBranches>(unsafe_address(payload));
        result.first = branches.first;
        result.second = branches.second;
    }
    return result;
}

void clone_presence_core(address output,address source,PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    if (address_bits(output) == address_bits(source)) { return; }
    let node = read_presence(source, core.layout);
    if (node.kind < 2) { write_truth(output, node.kind, core.layout, core.drop_payload); return; }
    if (node.kind == 2) { clone_presence_input(output, node.value, core); return; }
    if (node.kind == 3) {
        write_comparison(output, Selection(node.operation, node.a, node.b), core.layout, core.drop_payload);
        return;
    }
    clone_presence_branches(output, unsafe_position<PresenceTag>(source),
        PresenceBranches(node.first, node.second), core.layout, core.drop_payload);
}

extern "C" void clone_presence(address output,address source,Host host) on cpu
    requires nonzero(host.drop_payload) {
    clone_presence_core(output, source, host_core(host));
}

OwnershipNode read_ownership(address value, address layout) on cpu {
    let kind = unsafe_position<u32>(value);
    if (kind != 3) { return OwnershipNode(kind, address()); }
    let view = unsafe_position<PresenceView>(layout);
    let payload = unsafe_address(address_bits(value) + view.ownership_payload_offset);
    return OwnershipNode(kind, unsafe_position<address>(payload));
}

u32 comparison_mask(u32 operation) on cpu {
if(operation==0){return 2;} if(operation==1){return 5;}
    if(operation==2){return 1;} if(operation==3){return 4;}
    return operation==4 ? 3 : 6;
}

u32 reverse_comparison(u32 operation) on cpu {
if(operation==2){return 3;} if(operation==3){return 2;}
    if(operation==4){return 5;} if(operation==5){return 4;}
    return operation;
}

u32 inverse_comparison(u32 operation) on cpu {
if(operation==0){return 1;} if(operation==1){return 0;}
    if(operation==2){return 5;} if(operation==5){return 2;}
    return operation==3 ? 4 : 3;
}

void relation_core(address output,Selection value,PresenceCore core) on cpu
    requires nonzero(core.drop_payload)
     {
Selection current=value;
    if(compare_position_index(current.a,current.b)==0){write_truth(output,(comparison_mask(current.operation)&2)!=0 ? 1 : 0, core.layout, core.drop_payload);return;}
    if(current.a.kind==1&&current.b.kind==1){
        u32 bit=current.a.value<current.b.value ? 1 : (current.a.value==current.b.value ? 2 : 4);
        write_truth(output,(comparison_mask(current.operation)&bit)!=0 ? 1 : 0, core.layout, core.drop_payload);return;
    }
    if(current.a.kind==1){PositionIndex saved=current.a;current.a=current.b;current.b=saved;current.operation=reverse_comparison(current.operation);}
    if(current.b.kind==1&&current.b.value==0){
        if(current.operation==2){write_truth(output,0, core.layout, core.drop_payload);return;}
        if(current.operation==5){write_truth(output,1, core.layout, core.drop_payload);return;}
        if(current.operation==4){current.operation=0;}else if(current.operation==3){current.operation=1;}
    }
    if(current.b.kind==1&&current.b.value==0xffffffff){
        if(current.operation==3){write_truth(output,0, core.layout, core.drop_payload);return;}
        if(current.operation==4){write_truth(output,1, core.layout, core.drop_payload);return;}
        if(current.operation==5){current.operation=0;}else if(current.operation==2){current.operation=1;}
    }
    write_comparison(output,current, core.layout, core.drop_payload);
}

extern "C" void relation(address output,Selection value,Host host) on cpu
    requires nonzero(host.drop_payload) {
    relation_core(output, value, host_core(host));
}

i32 compare_layout(address a,address b,address layout) on cpu {
Node left=read_presence(a, layout);Node right=read_presence(b, layout);
    if(left.kind!=right.kind){return left.kind<right.kind ? i32(-1) : i32(1);}
    if(left.kind==2){return bootstrap.fact_key::order_identity(left.value,right.value);}
    if(left.kind==3){
        if(left.operation!=right.operation){return left.operation<right.operation ? i32(-1) : i32(1);}
        i32 first=compare_position_index(left.a,right.a);
        return first!=0 ? first : compare_position_index(left.b,right.b);
    }
    if(left.kind==4){return compare_layout(left.first,right.first,layout);}
    if(left.kind==5||left.kind==6){i32 first=compare_layout(left.first,right.first,layout);return first!=0 ? first : compare_layout(left.second,right.second,layout);}
    return i32(0);
}

extern "C" i32 compare(address a,address b,Host host) on cpu {
    return compare_layout(a, b, host.layout);
}

struct PresenceWalkState { ConditionCases cases; u32 index; };
struct PresenceClauseWalk { OrderedTree pending; OrderedTree visited; };

void project_presence_input(address output, address src) on cpu {
    let s = unsafe_position<PresenceInputRecord>(src);
    ProjectionCases base = ProjectionCases(address(), address());
    if (s.base != address()) {
        ProofConditionCases bc = borrowed_condition_cases(s.base);
        base = ProjectionCases(bc.no, bc.yes);
    }
    ProofRangeSpan sp = proof_range_span(address_of(unsafe_position<PresenceInputRecord>(src).ranges));
    ValueConditionInput input = ValueConditionInput(
        address_of(unsafe_position<PresenceInputRecord>(src).identity),
        address_of(unsafe_position<PresenceInputRecord>(src).scalar),
        ProofComponentInput(sp.rows, sp.count, s.constant, s.has_constant),
        address_of(unsafe_position<PresenceInputRecord>(src).domains),
        base,
        s.nonzero
    );
    ProjectionCases res = value_condition(input);
    unsafe_position<ConditionCases>(output) = ConditionCases(res.no, res.yes);
}

extern "C" address next_presence_walk_root(address ctx) on cpu {
    u32 i = unsafe_position<PresenceWalkState>(ctx).index;
    if (i == 0) {
        unsafe_position<PresenceWalkState>(ctx).index = 1;
        return unsafe_position<PresenceWalkState>(ctx).cases.no;
    }
    if (i == 1) {
        unsafe_position<PresenceWalkState>(ctx).index = 2;
        return unsafe_position<PresenceWalkState>(ctx).cases.yes;
    }
    return address();
}

extern "C" u32 match_presence_identity(address wanted, address candidate) on cpu {
    return bootstrap.fact_key::order_identity(wanted, candidate) == i32(0) ? 1 : 0;
}

u32 presence_input_mentions(address src, address wanted_id) on cpu {
    ConditionCases cases = ConditionCases(address(), address());
    project_presence_input(address_of(cases), src);
    PresenceWalkState st = PresenceWalkState(cases, 0);
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    PresenceClauseWalk walk = PresenceClauseWalk(empty, empty);
    clause_fact_walk_start(address_of(walk), address_of(st), c_function(next_presence_walk_root));
    u32 found = clause_input_identities(address_of(walk), wanted_id, 0, c_function(match_presence_identity));
    clause_walk_drop(address_of(walk));
    release_cases(cases);
    return found;
}

extern "C" u32 uses_index_direct(address value,PositionIndex wanted,address layout) on cpu {
Node node=read_presence(value, layout);
    if(node.kind==3){return compare_position_index(node.a,wanted)==0||compare_position_index(node.b,wanted)==0 ? 1 : 0;}
    if (node.kind == 2) {
        if (wanted.kind == 1) { return 0; }
        if (bootstrap.fact_key::order_identity(node.value, wanted.identity) == 0) { return 1; }
        return presence_input_mentions(node.value, wanted.identity);
    }
    if(node.kind==4){return uses_index_direct(node.first,wanted,layout);}
    if(node.kind==5||node.kind==6){return uses_index_direct(node.first,wanted,layout)!=0||uses_index_direct(node.second,wanted,layout)!=0 ? 1 : 0;}
    return 0;
}

extern "C" u32 uses_index(address value,PositionIndex wanted,Host host) on cpu {
    return uses_index_direct(value, wanted, host.layout);
}

extern "C" void from_value(address output, address value, u32 constant, address layout,
    cfn<void,address,address> capture, cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(capture)
    requires nonzero(drop_payload) {
    if (constant == 0) { capture(output, value); }
    else { write_truth(output, constant == 2 ? 1 : 0, layout, drop_payload); }
}

u32 pair_mask(Selection left,Node right,u32 any) on cpu {
if(right.kind!=3){return 8;}
    u32 mask=comparison_mask(right.operation);
    if(compare_position_index(left.a,right.b)==0&&compare_position_index(left.b,right.a)==0){mask=((mask&1)<<2)|(mask&2)|((mask&4)>>2);}
    else if(compare_position_index(left.a,right.a)!=0||compare_position_index(left.b,right.b)!=0){return 8;}
    return any!=0 ? (comparison_mask(left.operation)|mask) : (comparison_mask(left.operation)&mask);
}

void masked_relation(address output,Selection value,u32 mask,PresenceCore core) on cpu
    requires nonzero(core.drop_payload)
     {
Selection current=value;
    if(mask==0||mask==7){write_truth(output,mask==7 ? 1 : 0, core.layout, core.drop_payload);return;}
    if(mask==1){current.operation=2;}else if(mask==2){current.operation=0;}
    else if(mask==4){current.operation=3;}else if(mask==3){current.operation=4;}
    else{current.operation=mask==5 ? 1 : 5;}
    relation_core(output,current,core);
}

void combine_cloned_core(address output, address other, u32 any, u32 prepend, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    let temporary = alloc_presence(core.layout);
    clone_presence_core(temporary, other, core);
    if (prepend != 0) {
        combine_core(temporary, output, any, core);
        move_presence(output, temporary, core.layout, core.drop_payload);
    } else {
        combine_core(output, temporary, any, core);
    }
    free_presence(temporary, core.layout, core.drop_payload);
}

void combine_cloned(address output, address other, u32 any, u32 prepend, Host host) on cpu
    requires nonzero(host.drop_payload) {
    combine_cloned_core(output, other, any, prepend, host_core(host));
}

struct PresenceReductionFrame { address first; address second; u32 kind; u32 right; };
struct PresenceReduction { u32 mask; usize depth; };

PresenceReduction find_presence_match(address other, Selection original, address layout,
    inout PositionFrames frames) on cpu {
    usize depth = 0u64;
    address current = other;
    while (true) {
        let node = read_presence(current, layout);
        let mask = pair_mask(original, node, 0);
        if (mask != 8) { return PresenceReduction(mask, depth); }
        if (node.kind == 5 || node.kind == 6) {
            let slot = reserve_position_frame(frames, depth, size_of<PresenceReductionFrame>());
            unsafe_position<PresenceReductionFrame>(slot) = PresenceReductionFrame(node.first, node.second, node.kind, 0);
            depth += 1u64;
            current = node.first;
            continue;
        }

        bool next = false;
        while (depth != 0u64) {
            let slot = position_frame(frames.data, depth - 1u64, size_of<PresenceReductionFrame>());
            if (unsafe_position<PresenceReductionFrame>(slot).right == 0) {
                unsafe_position<PresenceReductionFrame>(slot).right = 1;
                current = unsafe_position<PresenceReductionFrame>(slot).second;
                next = true;
                break;
            }
            depth -= 1u64;
        }
        if (!next) { return PresenceReduction(8, 0u64); }
    }
}

void apply_presence_match(address output, Selection original, PresenceReduction selected,
    PositionFrames frames, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    masked_relation(output, original, selected.mask, core);
    usize depth = selected.depth;
    while (depth != 0u64) {
        depth -= 1u64;
        let slot = position_frame(frames.data, depth, size_of<PresenceReductionFrame>());
        let frame = unsafe_position<PresenceReductionFrame>(slot);
        let sibling = frame.right == 0 ? frame.second : frame.first;
        if (frame.kind == 5) {
            combine_cloned_core(output, sibling, 0, frame.right, core);
        } else {
            let temporary = alloc_presence(core.layout);
            relation_core(temporary, original, core);
            combine_cloned_core(temporary, sibling, 0, 0, core);
            if (frame.right != 0) {
                combine_core(temporary, output, 1, core);
                move_presence(output, temporary, core.layout, core.drop_payload);
            } else {
                combine_core(output, temporary, 1, core);
            }
            free_presence(temporary, core.layout, core.drop_payload);
        }
    }
}

extern "C" u32 within_selected(address output, address other, Selection original, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    PositionFrames frames = PositionFrames(address(), 0u64);
    let selected = find_presence_match(other, original, core.layout, frames);
    if (selected.mask != 8) { apply_presence_match(output, original, selected, frames, core); }
    release_position_frames(frames);
    return selected.mask != 8 ? 1 : 0;
}

u32 with_saved_selection(address output, address other, Selection value, PresenceCore core,
    cfn<u32,address,address,Selection,PresenceCore>
    requires nonzero(argument3.drop_payload) apply) on cpu
    requires nonzero(apply)
    requires nonzero(core.drop_payload) {
    SavedIdentities storage = selection_storage();
    let saved = save_selection(value, address_of(storage.a), address_of(storage.b));
    return apply(output, other, saved, core);
}

u32 within(address output, address other, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    Node node = read_presence(output, core.layout);
    if (node.kind != 3) { return 0; }
    return with_saved_selection(output, other, Selection(node.operation, node.a, node.b),
        core, c_function(within_selected));
}

void combine_core(address left, address right, u32 any, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    if (compare_layout(left, right, core.layout) == 0) { return; }
    Node a = read_presence(left, core.layout);
    Node b = read_presence(right, core.layout);
    if ((a.kind == 4 && compare_layout(a.first, right, core.layout) == 0)
        || (b.kind == 4 && compare_layout(left, b.first, core.layout) == 0)) {
        write_truth(left, any, core.layout, core.drop_payload);
        return;
    }
    if (any == 0) {
        if (within(left, right, core) != 0) { return; }
        if (within(right, left, core) != 0) { move_presence(left, right, core.layout, core.drop_payload); return; }
        if (a.kind == 0 || b.kind == 0) { write_truth(left, 0, core.layout, core.drop_payload); return; }
        if (a.kind == 1) { move_presence(left, right, core.layout, core.drop_payload); return; }
        if (b.kind == 1) { return; }
    } else {
        if (a.kind == 3) {
            u32 mask = pair_mask(Selection(a.operation, a.a, a.b), b, 1);
            if (mask != 8) { masked_relation(left, Selection(a.operation, a.a, a.b), mask, core); return; }
        }
        if (a.kind == 1 || b.kind == 1) { write_truth(left, 1, core.layout, core.drop_payload); return; }
        if (a.kind == 0) { move_presence(left, right, core.layout, core.drop_payload); return; }
        if (b.kind == 0) { return; }
    }
    pair_presence(left, right, any, core.layout);
}

extern "C" void combine(address left, address right, u32 any, Host host) on cpu
    requires nonzero(host.drop_payload) {
    combine_core(left, right, any, host_core(host));
}

void negate_core(address value, PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    Node node = read_presence(value, core.layout);
    if (node.kind == 0 || node.kind == 1) {
        write_truth(value, node.kind == 0 ? 1 : 0, core.layout, core.drop_payload);
        return;
    }
    if (node.kind == 3) {
        relation_core(value, Selection(inverse_comparison(node.operation), node.a, node.b), core);
        return;
    }
    if (node.kind == 4 || node.kind == 5 || node.kind == 6) {
        unsafe_position<PresenceTag>(value) = PresenceTag::None;
        let left = alloc_presence(core.layout);
        take_shared_presence_core(node.first, left, core);
        if (node.kind != 4) {
            let right = alloc_presence(core.layout);
            take_shared_presence_core(node.second, right, core);
            negate_core(left, core);
            negate_core(right, core);
            combine_core(left, right, node.kind == 5 ? 1 : 0, core);
            free_presence(right, core.layout, core.drop_payload);
        }
        move_presence(value, left, core.layout, core.drop_payload);
        free_presence(left, core.layout, core.drop_payload);
        return;
    }
    wrap_not_presence(value, core.layout);
}

extern "C" void negate(address value, Host host) on cpu
    requires nonzero(host.drop_payload) {
    negate_core(value, host_core(host));
}

void project_position_choices(address output, address position, address wanted,
    PositionIndex index, u64 count, PositionView view, Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.position_equal) {
    let predicate = alloc_presence(host.layout);
    let actual = alloc_presence(host.layout);
    u64 at = 0u64;
    while (at < count) {
        let choice = bootstrap.ownership_position::position_child(position, at, view);
        PositionIndex constant = PositionIndex(1, u32(at), address(), 0u64);
        relation(predicate, Selection(0, index, constant), host);
        selected(actual, choice, wanted, host);
        combine(predicate, actual, 0, host);
        combine(output, predicate, 1, host);
        at += 1u64;
    }
    free_presence(actual, host.layout, host.drop_payload);
    free_presence(predicate, host.layout, host.drop_payload);
}

extern "C" void selected(address output, address position, address wanted, Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.position_equal) {
    let layout = unsafe_position<PresenceView>(host.layout);
    let view = unsafe_position<PositionView>(layout.positions);
    let node = bootstrap.ownership_position::inspect_position(position, view);
    if (node.kind != 10) {
        write_truth(output, host.position_equal(position, wanted), host.layout, host.drop_payload);
        return;
    }
    write_truth(output, 0, host.layout, host.drop_payload);
    if (node.index.kind == 1) {
        let at = u64(node.index.value);
        if (at < node.count) {
            selected(output, bootstrap.ownership_position::position_child(position, at, view), wanted, host);
        }
        return;
    }
    project_position_choices(output, position, wanted, node.index, node.count, view, host);
}

PositionIndex omitted_index() on cpu {
return PositionIndex(0,0,address(),0u64);
}

// The initialized pair owns two strong references from the existing clause graph.
struct ConditionCases { address no; address yes; };

ConditionCases flipped(ConditionCases cases) on cpu {
    return ConditionCases(cases.yes, cases.no);
}

void release_cases(ConditionCases cases) on cpu {
    clause_release(cases.no);
    clause_release(cases.yes);
}

ConditionCases join_cases(ConditionCases left, ConditionCases right, u32 either) on cpu {
    if (either != 0) {
        let no = combine_clause_both(left.no, right.no);
        let yes = combine_clause_either(left.yes, right.yes);
        return ConditionCases(no, yes);
    }
    let no = combine_clause_either(left.no, right.no);
    let yes = combine_clause_both(left.yes, right.yes);
    return ConditionCases(no, yes);
}

void substitute_condition(address output, address inputs, PositionIndex a, PositionIndex b, Host host) on cpu
    requires nonzero(host.condition_substitute) {
    ConditionCases result = ConditionCases(address(), address());
    host.condition_substitute(address_of(result), output, inputs, a, b);
    release_cases(unsafe_position<ConditionCases>(output));
    unsafe_position<ConditionCases>(output) = result;
}

void project_truth(address output, u32 truth, address inputs, u32 looped, Host host) on cpu
    requires nonzero(host.condition_substitute) {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    let possible = clause_facts(address_of(facts));
    let impossible = clause_impossible();
    unsafe_position<ConditionCases>(output) = truth == 0
        ? ConditionCases(possible, impossible) : ConditionCases(impossible, possible);
    if (looped != 0) { substitute_condition(output, inputs, omitted_index(), omitted_index(), host); }
}

OperandKey position_index_operand(PositionIndex idx) on cpu {
    if (idx.kind == 1) { return constant_operand_key(u8(u32(BuiltinScalar::U32)), u64(idx.value)); }
    return value_operand_key(idx.identity);
}

void index_condition(address output, Selection value) on cpu {
    OperandKey a_op = position_index_operand(value.a);
    OperandKey b_op = position_index_operand(value.b);
    address a_addr = physical_key(address_of(a_op));
    address b_addr = physical_key(address_of(b_op));
    if (value.operation == 0 || value.operation == 1) {
        ComparisonCases res = compare_index_equal(a_addr, b_addr);
        ConditionCases out = ConditionCases(res.no, res.yes);
        if (value.operation == 1) { out = flipped(out); }
        unsafe_position<ConditionCases>(output) = out;
        return;
    }
    BitRange full = BitRange(0u64, PRESENCE_FULL_MAX);
    RangeRecords rr = RangeRecords(address_of(full), 1u64);
    bool swap = value.operation == 3 || value.operation == 5;
    u32 strict = (value.operation == 2 || value.operation == 3) ? 1 : 0;
    address lo = swap ? b_addr : a_addr;
    address ro = swap ? a_addr : b_addr;
    ComparisonCases res = compare_index_below(
        IndexConditionInput(lo, address(), rr, 0),
        IndexConditionInput(ro, address(), rr, 0),
        strict
    );
    unsafe_position<ConditionCases>(output) = ConditionCases(res.no, res.yes);
}

void project(address output, address value, address inputs, u32 looped, Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset) {
    Node node = read_presence(value, host.layout);
    if (node.kind == 0 || node.kind == 1) { project_truth(output, node.kind, inputs, looped, host); return; }
    if (node.kind == 2) {
        project_presence_input(output, node.value);
        if (looped != 0) { substitute_condition(output, inputs, omitted_index(), omitted_index(), host); }
        return;
    }
    if (node.kind == 3) {
        Selection actual = Selection(node.operation, node.a, node.b);
        if (looped == 0) { index_condition(output, actual); return; }
        PositionIndex omit_a = omitted_index();
        PositionIndex omit_b = omitted_index();
        if (host.input_offset(inputs, node.b) != 0) {
            if (actual.operation == 5) { actual.operation = 3; omit_b = node.b; }
            else if (actual.operation == 2) { actual.operation = 4; omit_b = node.b; }
        }
        if (host.input_offset(inputs, node.a) != 0) {
            if (actual.operation == 4) { actual.operation = 2; omit_a = node.a; }
            else if (actual.operation == 3) { actual.operation = 5; omit_a = node.a; }
        }
        let temporary = alloc_presence(host.layout);
        relation(temporary, actual, host);
        project(output, temporary, address(), 0, host);
        substitute_condition(output, inputs, omit_a, omit_b, host);
        free_presence(temporary, host.layout, host.drop_payload);
        return;
    }
    project(output, node.first, inputs, looped, host);
    let left = unsafe_position<ConditionCases>(output);
    if (node.kind == 4) {
        unsafe_position<ConditionCases>(output) = flipped(left);
        return;
    }
    ConditionCases right = ConditionCases(address(), address());
    project(address_of(right), node.second, inputs, looped, host);
    unsafe_position<ConditionCases>(output) = join_cases(left, right, node.kind == 6 ? 1 : 0);
    release_cases(right);
    release_cases(left);
}

extern "C" void condition(address output, address value, Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset) {
    project(output, value, address(), 0, host);
}

extern "C" void loop_condition(address output, address value, address inputs, Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset) {
    project(output, value, inputs, 1, host);
}

extern "C" u32 ownership_may_own(address value,Host host) on cpu
    {
OwnershipNode node=read_ownership(value, host.layout);return node.kind==1||node.kind==3 ? 1 : 0;
}

extern "C" u32 ownership_available(address value,Host host) on cpu
    {
OwnershipNode node=read_ownership(value, host.layout);return node.kind==1||node.kind==2 ? 1 : 0;
}

void ownership_presence_core(address output,address value,PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
OwnershipNode node=read_ownership(value, core.layout);
    if(node.kind==3){clone_presence_core(output,node.presence,core);}else{write_truth(output,node.kind==0 ? 0 : 1, core.layout, core.drop_payload);}
}

extern "C" void ownership_presence(address output,address value,Host host) on cpu
    requires nonzero(host.drop_payload) {
    ownership_presence_core(output, value, host_core(host));
}

void ownership_from_presence_core(address output,address value,PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
Node node=read_presence(value, core.layout);
    if(node.kind==0||node.kind==1){write_ownership_constant(output,node.kind, core.layout, core.drop_payload);}else{conditional_ownership(output,value, core.layout, core.drop_payload);}
}

extern "C" void ownership_from_presence(address output,address value,Host host) on cpu
    requires nonzero(host.drop_payload) {
    ownership_from_presence_core(output, value, host_core(host));
}

extern "C" u32 same_presence(address a,address b,address layout) on cpu {
    return compare_layout(a, b, layout) == 0 ? 1 : 0;
}

extern "C" u32 same_ownership(address a,address b,address layout) on cpu {
OwnershipNode left=read_ownership(a, layout);OwnershipNode right=read_ownership(b, layout);
    if(left.kind!=right.kind){return 0;}
    return left.kind!=3||compare_layout(left.presence,right.presence,layout)==0 ? 1 : 0;
}

void ownership_either_core(address output, address a, address b, address choice, u32 has_choice,
    PresenceCore core) on cpu
    requires nonzero(core.drop_payload) {
    if (same_ownership(a, b, core.layout) != 0) {
        if (address_bits(output) != address_bits(a)) { clone_ownership(output, a, core.layout, core.drop_payload); }
        return;
    }
    OwnershipNode left = read_ownership(a, core.layout);
    OwnershipNode right = read_ownership(b, core.layout);
    if (left.kind == 2 || right.kind == 2) { write_ownership_constant(output, 0, core.layout, core.drop_payload); return; }
    let a_presence = alloc_presence(core.layout);
    let b_presence = alloc_presence(core.layout);
    ownership_presence_core(a_presence, a, core);
    ownership_presence_core(b_presence, b, core);
    if (has_choice == 0) {
        combine_core(a_presence, b_presence, 0, core);
        ownership_from_presence_core(output, a_presence, core);
    } else {
        let left_choice = alloc_presence(core.layout);
        let right_choice = alloc_presence(core.layout);
        clone_presence_core(left_choice, choice, core);
        combine_core(left_choice, a_presence, 0, core);
        clone_presence_core(right_choice, choice, core);
        negate_core(right_choice, core);
        combine_core(right_choice, b_presence, 0, core);
        combine_core(left_choice, right_choice, 1, core);
        ownership_from_presence_core(output, left_choice, core);
        free_presence(right_choice, core.layout, core.drop_payload);
        free_presence(left_choice, core.layout, core.drop_payload);
    }
    free_presence(b_presence, core.layout, core.drop_payload);
    free_presence(a_presence, core.layout, core.drop_payload);
}

extern "C" void ownership_either(address output, address a, address b, address choice, u32 has_choice, Host host) on cpu
    requires nonzero(host.drop_payload) {
    ownership_either_core(output, a, b, choice, has_choice, host_core(host));
}

extern "C" void ownership_select(address dest, address alternatives, u64 count, Host host) on cpu
    requires nonzero(host.drop_payload) {
    let core = host_core(host);
    address first = unsafe_position<OwnershipAlternative>(alternatives).owner;
    u32 same = 1;
    u32 borrowed = unsafe_position<u32>(first) == 2 ? 1 : 0;
    u64 at = 1u64;
    while (at < count) {
        address owner = unsafe_position<OwnershipAlternative>(unsafe_address(address_bits(alternatives) + at * size_of<OwnershipAlternative>())).owner;
        if (same != 0) { same = same_ownership(first, owner, core.layout); }
        if (unsafe_position<u32>(owner) == 2) { borrowed = 1; }
        at += 1u64;
    }
    if (same != 0) {
        clone_ownership(dest, first, core.layout, core.drop_payload);
    } else if (borrowed != 0) {
        write_ownership_constant(dest, 0, core.layout, core.drop_payload);
    } else {
        let combined = alloc_presence(core.layout);
        let term = alloc_presence(core.layout);
        let own_p = alloc_presence(core.layout);
        at = 0u64;
        while (at < count) {
            let cand = unsafe_position<OwnershipAlternative>(unsafe_address(address_bits(alternatives) + at * size_of<OwnershipAlternative>()));
            ownership_presence_core(own_p, cand.owner, core);
            clone_presence_core(term, cand.when, core);
            combine_core(term, own_p, 0, core);
            combine_core(combined, term, 1, core);
            at += 1u64;
        }
        ownership_from_presence_core(dest, combined, core);
        free_presence(own_p, core.layout, core.drop_payload);
        free_presence(term, core.layout, core.drop_payload);
        free_presence(combined, core.layout, core.drop_payload);
    }
}

extern "C" void ownership_restricted(address output, address value, address when, Host host) on cpu
    requires nonzero(host.drop_payload) {
    OwnershipNode node = read_ownership(value, host.layout);
    if (node.kind == 2) { write_ownership_constant(output, 2, host.layout, host.drop_payload); return; }
    let left = alloc_presence(host.layout);
    let right = alloc_presence(host.layout);
    ownership_presence(left, value, host);
    clone_presence(right, when, host);
    combine(left, right, 0, host);
    ownership_from_presence(output, left, host);
    free_presence(right, host.layout, host.drop_payload);
    free_presence(left, host.layout, host.drop_payload);
}

extern "C" u32 ownership_compatible(address a, address b, address inputs, address path, Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset)
    requires nonzero(host.condition_query) {
OwnershipNode left=read_ownership(a, host.layout);OwnershipNode right=read_ownership(b, host.layout);
    if((left.kind==2&&right.kind==2)||(left.kind==1&&right.kind==1)){return 1;}
    if(left.kind==2||right.kind==2){return 0;}
    ConditionCases expected = ConditionCases(address(), address());
    if (left.kind == 3) { project(address_of(expected), left.presence, inputs, 1, host); }
    else { project_truth(address_of(expected), u32(left.kind != 0), inputs, 1, host); }
    ConditionCases actual = ConditionCases(address(), address());
    if (right.kind == 3) { project(address_of(actual), right.presence, address(), 0, host); }
    else { project_truth(address_of(actual), u32(right.kind != 0), address(), 0, host); }

    // Borrow the original cases in both directions. Only the joins produce new references.
    let missing = join_cases(expected, flipped(actual), 0);
    let excess = join_cases(flipped(expected), actual, 0);
    let difference = join_cases(missing, excess, 1);
    release_cases(excess);
    release_cases(missing);
    let matches = condition_truth_in(address_of(difference), path, host.condition_query) == PathTruth::False;
    release_cases(difference);
    release_cases(actual);
    release_cases(expected);
    return u32(matches);
}

u64 emit_index(address context,PositionIndex index,cfn<u64,address,u32,u32> literal) on cpu
    requires nonzero(literal) {
    if(index.kind==1){return literal(context,index.value,1);}
    return index.reg;
}

extern "C" u64 emit_presence(address context,address value,EmitHost host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.compare)
    requires nonzero(host.invert)
    requires nonzero(host.slot)
    requires nonzero(host.load)
    requires nonzero(host.scoped_branch) {
    Node node=read_presence(value, host.layout);
    if(node.kind<=1){return host.constant(context,node.kind,0);}
    if(node.kind==2){return unsafe_position<PresenceInputRecord>(node.value).reg;}
    if(node.kind==3){
        u64 a=emit_index(context,node.a,host.constant);
        u64 b=emit_index(context,node.b,host.constant);
        return host.compare(context,node.operation,a,b);
    }
    if(node.kind==4){
        u64 input=emit_presence(context,node.first,host);
        return host.invert(context,input);
    }
    u64 condition=emit_presence(context,node.first,host);
    u64 slot=host.slot(context);
    host.scoped_branch(context,EmitBranch(node.second,slot,condition,node.kind==6 ? 1 : 0));
    return host.load(context,slot);
}

extern "C" void emit_presence_branch(address context,EmitBranch work,address right,address fixed,EmitHost host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.compare)
    requires nonzero(host.invert)
    requires nonzero(host.slot)
    requires nonzero(host.store)
    requires nonzero(host.load)
    requires nonzero(host.scoped_branch)
    requires nonzero(host.swap_code)
    requires nonzero(host.fixed_store)
    requires nonzero(host.branch) {
    host.swap_code(context,right);
    u64 rhs=emit_presence(context,work.value,host);
    host.store(context,work.slot,rhs);
    host.swap_code(context,right);
    u64 bit=host.constant(context,work.either,0);
    host.fixed_store(context,fixed,work.slot,bit);
    if(work.either==0){
        host.branch(context,work.condition,right,fixed);
    }else{
        host.branch(context,work.condition,fixed,right);
    }
}

const u64 TASK_ENVIRONMENT_CONTROL=0xffffffffffffffffu64;
struct TaskControlRow { u64 register; u64 source; u32 truth; address value; };
struct TaskControlCell { OrderedNode node; TaskControlRow row; };
struct TaskCandidate { u64 register; address value; ConditionCases cond; u32 owned_cond; };
struct TaskCandidateList { address data; u64 count; u64 capacity; };

extern "C" i32 order_task_controls(address left,address right) on cpu {
    let a=unsafe_position<TaskControlRow>(left);
    let b=unsafe_position<TaskControlRow>(right);
    if(a.register!=b.register) { return a.register<b.register ? i32(-1) : i32(1); }
    return a.source==b.source ? i32(0) : a.source<b.source ? i32(-1) : i32(1);
}

void add_task_control(address rows,u64 stride,TaskControlRow row) on cpu requires nonzero(stride) {
    let found=ordered_tree_seek(rows,stride,address_of(row),c_function(order_task_controls));
    let slot=found.entry==address()
        ? ordered_tree_insert_slot(rows,stride,found.parent,found.order) : found.entry;
    unsafe_position<TaskControlRow>(slot)=row;
}

void push_task_candidate(inout TaskCandidateList list,TaskCandidate item) on cpu {
    if(list.count>=list.capacity) {
        u64 next=list.capacity==0u64 ? 8u64 : list.capacity*2u64;
        address grown=HeapAlloc(GetProcessHeap(),0,next*size_of<TaskCandidate>());
        if(list.data!=address()) {
            u64 copy_i=0u64;
            while(copy_i<list.count) {
                unsafe_position<TaskCandidate>(unsafe_address(address_bits(grown)+copy_i*size_of<TaskCandidate>()))=
                    unsafe_position<TaskCandidate>(unsafe_address(address_bits(list.data)+copy_i*size_of<TaskCandidate>()));
                copy_i+=1u64;
            }
            HeapFree(GetProcessHeap(),0,list.data);
        }
        list.data=grown;
        list.capacity=next;
    }
    unsafe_position<TaskCandidate>(unsafe_address(address_bits(list.data)+list.count*size_of<TaskCandidate>()))=item;
    list.count+=1u64;
}

void free_task_candidates(TaskCandidateList list) on cpu {
    u64 i=0u64;
    while(i<list.count) {
        let cand=unsafe_position<TaskCandidate>(unsafe_address(address_bits(list.data)+i*size_of<TaskCandidate>()));
        if(cand.owned_cond!=0) { release_cases(cand.cond); }
        i+=1u64;
    }
    if(list.data!=address()) { HeapFree(GetProcessHeap(),0,list.data); }
}

TaskCandidateList collect_task_candidates(address clauses,u64 sources,address env_controls,u64 env_count,
    address required_ctx,cfn<address,address,address> required_fn) on cpu
    requires nonzero(required_fn) {
    OrderedTree controls=OrderedTree(address(),0u64,0u64,0u64);
    let rows=address_of(controls);
    let stride=size_of<TaskControlCell>();
    u64 env_index=0u64;
    while(env_index<env_count) {
        let entry_ptr=unsafe_address(address_bits(env_controls)+env_index*size_of<TaskEnvControl>());
        let ec=unsafe_position<TaskEnvControl>(entry_ptr);
        add_task_control(rows,stride,TaskControlRow(ec.register,TASK_ENVIRONMENT_CONTROL,0,entry_ptr));
        env_index+=1u64;
    }
    u64 valid=0u64;
    u64 source=0u64;
    while(source<sources) {
        let clause_slot=unsafe_address(address_bits(clauses)+source*size_of<address>());
        let required=required_fn(required_ctx,clause_slot);
        if(required!=address()) {
            valid+=1u64;
            FactCursor facts=fact_tree_kind_range(required,u32(FactKind::Boolean),u32(FactKind::Boolean));
            address item=fact_tree_next(required,address_of(facts),0);
            while(item!=address()) {
                let fact=inspect_fact(item);
                let identity=capture_key_identity(fact.first);
                if(identity.kind==IdentityKind::TaskControl) {
                    add_task_control(rows,stride,TaskControlRow(identity.first,source,fact.flag,address()));
                }
                item=fact_tree_next(required,address_of(facts),0);
            }
        }
        source+=1u64;
    }
    TaskCandidateList list=TaskCandidateList(address(),0u64,0u64);
    FactCursor cursor=ordered_tree_cursor(rows,stride);
    address entry=ordered_tree_step(rows,stride,address_of(cursor),0);
    while(entry!=address()) {
        let register=unsafe_position<TaskControlRow>(entry).register;
        address begin=entry;
        FactCursor cases=cursor;
        u64 votes=0u64;
        address env_ptr=address();
        while(entry!=address()) {
            let row=unsafe_position<TaskControlRow>(entry);
            if(row.register!=register) { break; }
            if(row.source==TASK_ENVIRONMENT_CONTROL) { env_ptr=row.value; }
            else { votes+=1u64; }
            entry=ordered_tree_step(rows,stride,address_of(cursor),0);
        }
        if(valid!=0u64 && votes==valid) {
            ConditionCases cond=ConditionCases(clause_impossible(),clause_impossible());
            u64 remaining=votes;
            while(remaining!=0u64) {
                let row=unsafe_position<TaskControlRow>(begin);
                let src_clause=unsafe_position<address>(unsafe_address(address_bits(clauses)+row.source*size_of<address>()));
                if(row.truth==0) {
                    let prev=cond.no;
                    cond.no=combine_clause_either(prev,src_clause);
                    clause_release(prev);
                } else {
                    let prev=cond.yes;
                    cond.yes=combine_clause_either(prev,src_clause);
                    clause_release(prev);
                }
                begin=ordered_tree_step(rows,stride,address_of(cases),0);
                remaining-=1u64;
            }
            push_task_candidate(list,TaskCandidate(register,address(),cond,1));
        } else if(env_ptr!=address()) {
            let ec=unsafe_position<TaskEnvControl>(env_ptr);
            push_task_candidate(list,TaskCandidate(ec.register,ec.value,ConditionCases(ec.no,ec.yes),0));
        }
    }
    fact_tree_clear(rows);
    return list;
}

void release_clause_slice(address clauses,u64 count) on cpu {
    u64 i=0u64;
    while(i<count) {
        clause_release(unsafe_position<address>(unsafe_address(address_bits(clauses)+i*size_of<address>())));
        i+=1u64;
    }
}

struct TaskSelectFrame {
    address no_matches;
    address no_clauses;
    u64 no_count;
    address yes_res;
    address no_res;
    address output;
    u64 register;
    address value;
    ConditionCases cond;
    u32 owned_cond;
    u32 stage;
};
struct TaskSelectStack { address data; u64 count; u64 capacity; };

void push_task_frame(inout TaskSelectStack stack,TaskSelectFrame frame) on cpu {
    if(stack.count>=stack.capacity) {
        u64 next=stack.capacity==0u64 ? 8u64 : stack.capacity*2u64;
        address grown=HeapAlloc(GetProcessHeap(),0,next*size_of<TaskSelectFrame>());
        if(stack.data!=address()) {
            u64 i=0u64;
            while(i<stack.count) {
                unsafe_position<TaskSelectFrame>(unsafe_address(address_bits(grown)+i*size_of<TaskSelectFrame>()))=
                    unsafe_position<TaskSelectFrame>(unsafe_address(address_bits(stack.data)+i*size_of<TaskSelectFrame>()));
                i+=1u64;
            }
            HeapFree(GetProcessHeap(),0,stack.data);
        }
        stack.data=grown;
        stack.capacity=next;
    }
    unsafe_position<TaskSelectFrame>(unsafe_address(address_bits(stack.data)+stack.count*size_of<TaskSelectFrame>()))=frame;
    stack.count+=1u64;
}

void release_task_slice(address matches,address clauses,u64 count) on cpu {
    if(clauses!=address()) {
        release_clause_slice(clauses,count);
        HeapFree(GetProcessHeap(),0,clauses);
    }
    if(matches!=address()) { HeapFree(GetProcessHeap(),0,matches); }
}

void cleanup_task_stack(inout TaskSelectStack stack,Host presence) on cpu
    requires nonzero(presence.drop_payload) {
    while(stack.count>0u64) {
        stack.count-=1u64;
        let f=unsafe_position<TaskSelectFrame>(unsafe_address(address_bits(stack.data)+stack.count*size_of<TaskSelectFrame>()));
        release_task_slice(f.no_matches,f.no_clauses,f.no_count);
        free_presence(f.no_res,presence.layout,presence.drop_payload);
        free_presence(f.yes_res,presence.layout,presence.drop_payload);
        if(f.owned_cond!=0) { release_cases(f.cond); }
    }
    if(stack.data!=address()) { HeapFree(GetProcessHeap(),0,stack.data); }
}

extern "C" u32 task_source_select(address matches,address clauses,u64 count,
    address env_controls,u64 env_count,address output,address required_ctx,
    cfn<address,address,address> required_fn,
    cfn<void,address,u64,address,address> capture_fn,
    Host presence) on cpu
    requires nonzero(required_fn)
    requires nonzero(capture_fn)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_query) {
    let heap=GetProcessHeap();
    let core=host_core(presence);
    TaskSelectStack stack=TaskSelectStack(address(),0u64,0u64);
    address cur_matches=matches;
    address cur_clauses=clauses;
    u64 cur_count=count;
    bool cur_owned=false;
    address cur_output=output;
    while(true) {
        bool matching=false;
        bool other=false;
        u64 index=0u64;
        while(index<cur_count && !(matching && other)) {
            if(unsafe_position<u8>(unsafe_address(address_bits(cur_matches)+index))!=0) { matching=true; }
            else { other=true; }
            index+=1u64;
        }
        bool resolved=false;
        bool pushed=false;
        if(!matching || !other) {
            write_truth(cur_output,u32(matching),presence.layout,presence.drop_payload);
            resolved=true;
        } else {
            let candidates=collect_task_candidates(cur_clauses,cur_count,env_controls,env_count,required_ctx,required_fn);
            u64 ci=0u64;
            while(ci<candidates.count) {
                address cand_slot=unsafe_address(address_bits(candidates.data)+ci*size_of<TaskCandidate>());
                let cand=unsafe_position<TaskCandidate>(cand_slot);
                address yes_matches=HeapAlloc(heap,0,cur_count);
                address yes_clauses=HeapAlloc(heap,0,cur_count*size_of<address>());
                address no_matches=HeapAlloc(heap,0,cur_count);
                address no_clauses=HeapAlloc(heap,0,cur_count*size_of<address>());
                u64 yes_count=0u64;
                u64 no_count=0u64;
                u64 i=0u64;
                while(i<cur_count) {
                    u8 m=unsafe_position<u8>(unsafe_address(address_bits(cur_matches)+i));
                    address c=unsafe_position<address>(unsafe_address(address_bits(cur_clauses)+i*size_of<address>()));
                    address y=combine_clause_both(c,cand.cond.yes);
                    if(clause_possible(address_of(y),presence.condition_query)!=0) {
                        unsafe_position<u8>(unsafe_address(address_bits(yes_matches)+yes_count))=m;
                        unsafe_position<address>(unsafe_address(address_bits(yes_clauses)+yes_count*size_of<address>()))=y;
                        yes_count+=1u64;
                    } else {
                        clause_release(y);
                    }
                    address n=combine_clause_both(c,cand.cond.no);
                    if(clause_possible(address_of(n),presence.condition_query)!=0) {
                        unsafe_position<u8>(unsafe_address(address_bits(no_matches)+no_count))=m;
                        unsafe_position<address>(unsafe_address(address_bits(no_clauses)+no_count*size_of<address>()))=n;
                        no_count+=1u64;
                    } else {
                        clause_release(n);
                    }
                    i+=1u64;
                }
                if(yes_count>=cur_count || no_count>=cur_count) {
                    release_task_slice(yes_matches,yes_clauses,yes_count);
                    release_task_slice(no_matches,no_clauses,no_count);
                    ci+=1u64;
                    continue;
                }
                let yes_res=alloc_presence(presence.layout);
                let no_res=alloc_presence(presence.layout);
                u32 owned_cond=cand.owned_cond;
                unsafe_position<TaskCandidate>(cand_slot).owned_cond=0;
                push_task_frame(stack,TaskSelectFrame(
                    no_matches,no_clauses,no_count,yes_res,no_res,cur_output,
                    cand.register,cand.value,cand.cond,owned_cond,0
                ));
                if(cur_owned) { release_task_slice(cur_matches,cur_clauses,cur_count); }
                cur_matches=yes_matches;
                cur_clauses=yes_clauses;
                cur_count=yes_count;
                cur_owned=true;
                cur_output=yes_res;
                pushed=true;
                break;
            }
            free_task_candidates(candidates);
        }
        if(pushed) { continue; }
        if(cur_owned) { release_task_slice(cur_matches,cur_clauses,cur_count); cur_owned=false; }
        if(!resolved) {
            cleanup_task_stack(stack,presence);
            return 0;
        }
        bool resume_no=false;
        while(stack.count>0u64) {
            address slot=unsafe_address(address_bits(stack.data)+(stack.count-1u64)*size_of<TaskSelectFrame>());
            let f=unsafe_position<TaskSelectFrame>(slot);
            if(f.stage==0) {
                unsafe_position<TaskSelectFrame>(slot).stage=1;
                unsafe_position<TaskSelectFrame>(slot).no_matches=address();
                unsafe_position<TaskSelectFrame>(slot).no_clauses=address();
                unsafe_position<TaskSelectFrame>(slot).no_count=0u64;
                cur_matches=f.no_matches;
                cur_clauses=f.no_clauses;
                cur_count=f.no_count;
                cur_owned=true;
                cur_output=f.no_res;
                resume_no=true;
                break;
            }
            stack.count-=1u64;
            let cond_yes=alloc_presence(presence.layout);
            let cond_no=alloc_presence(presence.layout);
            ConditionCases cond=f.cond;
            capture_fn(cond_yes,f.register,f.value,address_of(cond));
            clone_presence_core(cond_no,cond_yes,core);
            negate_core(cond_no,core);
            combine_core(cond_yes,f.yes_res,0,core);
            combine_core(cond_no,f.no_res,0,core);
            combine_core(cond_yes,cond_no,1,core);
            move_presence(f.output,cond_yes,presence.layout,presence.drop_payload);
            free_presence(cond_no,presence.layout,presence.drop_payload);
            free_presence(cond_yes,presence.layout,presence.drop_payload);
            free_presence(f.no_res,presence.layout,presence.drop_payload);
            free_presence(f.yes_res,presence.layout,presence.drop_payload);
            if(f.owned_cond!=0) { release_cases(f.cond); }
        }
        if(!resume_no) {
            if(stack.data!=address()) { HeapFree(heap,0,stack.data); }
            return 1;
        }
    }
}

extern "C" void merge_output_guards(address values,address declared,address components,usize count,
    address when,Host host) on cpu
    requires nonzero(host.drop_payload) {
    let width=unsafe_position<PresenceView>(host.layout).width;
    usize cursor=0u64;
    while(cursor<count) {
        let component=unsafe_position<usize>(unsafe_address(address_bits(components)+cursor*size_of<usize>()));
        let entry=unsafe_address(address_bits(values)+component*width);
        let state=unsafe_address(address_bits(declared)+component);
        if(unsafe_position<u8>(state)==0) {
            clone_presence(entry,when,host);
            unsafe_position<u8>(state)=u8(1);
        } else {
            combine_cloned(entry,when,1,0,host);
        }
        cursor+=1u64;
    }
}

extern "C" void finish_output_guards(address values,address declared,usize count,Host host) on cpu
    requires nonzero(host.drop_payload) {
    let width=unsafe_position<PresenceView>(host.layout).width;
    usize index=0u64;
    while(index<count) {
        if(unsafe_position<u8>(unsafe_address(address_bits(declared)+index))==0) {
            let entry=unsafe_address(address_bits(values)+index*width);
            write_truth(entry,1,host.layout,host.drop_payload);
        }
        index+=1u64;
    }
}

address slot_address(address array, u64 index) on cpu {
    return unsafe_address(address_bits(array) + index * size_of<address>());
}

address initialized_position(bootstrap.ownership_position::Host positions) on cpu
    requires nonzero(positions.transfer) {
    return make_position(PositionNode(0, 0u64, 0u64, 0u64, absent_index(), address(), 0u64),
        address(), address(), address(), positions);
}

address pair_condition(address pair, address layout) on cpu {
    let width = unsafe_position<PresenceView>(layout).width;
    return unsafe_address(address_bits(pair) + width);
}

address alloc_assumed_pair(address current_presence, address branch_when, u32 invert, Host presence) on cpu
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset) {
    let width = unsafe_position<PresenceView>(presence.layout).width;
    let pair = HeapAlloc(GetProcessHeap(), 0, width + size_of<ConditionCases>());
    unsafe_position<PresenceTag>(pair) = PresenceTag::None;
    if (current_presence != address()) {
        clone_presence(pair, current_presence, presence);
    } else {
        write_truth(pair, 1, presence.layout, presence.drop_payload);
    }
    combine_cloned(pair, branch_when, 0, invert, presence);
    let cond = pair_condition(pair, presence.layout);
    unsafe_position<ConditionCases>(cond) = ConditionCases(address(), address());
    condition(cond, pair, presence);
    return pair;
}

void free_assumed_pair(address pair, Host presence) on cpu
    requires nonzero(presence.drop_payload) {
    release_cases(unsafe_position<ConditionCases>(pair_condition(pair, presence.layout)));
    write_truth(pair, 0, presence.layout, presence.drop_payload);
    HeapFree(GetProcessHeap(), 0, pair);
}

u32 presence_truth_in(address when, address current_condition, address builder,
    cfn<u32,address,address,address> condition_truth, Host presence) on cpu
    requires nonzero(condition_truth)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset) {
    ConditionCases when_cond = ConditionCases(address(), address());
    condition(address_of(when_cond), when, presence);
    let result = condition_truth(builder, address_of(when_cond), current_condition);
    release_cases(when_cond);
    return result;
}

address finish_indexed_items(PositionNode shape, address items, bootstrap.ownership_position::Host positions,
    cfn<void,address> release_position) on cpu
    requires nonzero(positions.equal)
    requires nonzero(positions.transfer)
    requires nonzero(release_position) {
    let first = unsafe_position<address>(slot_address(items, 0u64));
    bool uniform = true;
    u64 at = 1u64;
    while (at < shape.count) {
        if (positions.equal(first, unsafe_position<address>(slot_address(items, at))) == 0) {
            uniform = false;
            break;
        }
        at += 1u64;
    }
    if (uniform) {
        at = 1u64;
        while (at < shape.count) {
            release_position(unsafe_position<address>(slot_address(items, at)));
            at += 1u64;
        }
        HeapFree(GetProcessHeap(), 0, items);
        return first;
    }
    let built = make_position(PositionNode(10, 0u64, 0u64, 0u64, shape.index, address(), shape.count),
        address(), address(), items, positions);
    HeapFree(GetProcessHeap(), 0, items);
    return built;
}

struct IndexedChoicesScan { address choices; u64 proven_at; bool proven; };

IndexedChoicesScan scan_indexed_choices(PositionNode shape, address cur_c, address builder,
    cfn<u32,address,address,address> condition_truth, Host presence) on cpu
    requires nonzero(condition_truth)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset) {
    let choices = HeapAlloc(GetProcessHeap(), 0, shape.count * size_of<address>());
    u64 at = 0u64;
    while (at < shape.count) {
        let slot = alloc_presence(presence.layout);
        relation(slot, Selection(0, shape.index, PositionIndex(1, u32(at), address(), 0u64)), presence);
        let truth = presence_truth_in(slot, cur_c, builder, condition_truth, presence);
        if (truth == 1) {
            free_presence(slot, presence.layout, presence.drop_payload);
            u64 j = 0u64;
            while (j < at) {
                let prev = unsafe_position<address>(slot_address(choices, j));
                if (prev != address()) { free_presence(prev, presence.layout, presence.drop_payload); }
                j += 1u64;
            }
            HeapFree(GetProcessHeap(), 0, choices);
            return IndexedChoicesScan(address(), at, true);
        }
        if (truth == 2) {
            unsafe_position<address>(slot_address(choices, at)) = slot;
        } else {
            free_presence(slot, presence.layout, presence.drop_payload);
            unsafe_position<address>(slot_address(choices, at)) = address();
        }
        at += 1u64;
    }
    return IndexedChoicesScan(choices, 0u64, false);
}

u64 skip_absent_choices(address choices, address items, u64 start, u64 count,
    bootstrap.ownership_position::Host positions) on cpu
    requires nonzero(positions.transfer) {
    u64 at = start;
    while (at < count && unsafe_position<address>(slot_address(choices, at)) == address()) {
        unsafe_position<address>(slot_address(items, at)) = initialized_position(positions);
        at += 1u64;
    }
    return at;
}

struct ResolveFrame {
    address source;
    PositionNode shape;
    u32 stage;
    u64 at;
    address left;
    address choices;
    address items;
    address saved_presence;
    address saved_condition;
    address owned_pair;
};

struct ResolveStack { address data; usize depth; usize cap; };

void push_resolve_frame(inout ResolveStack stack, ResolveFrame frame) on cpu {
    if (stack.depth == stack.cap) {
        stack.cap = stack.cap == 0u64 ? 16u64 : stack.cap * 2u64;
        stack.data = stack.data == address()
            ? HeapAlloc(GetProcessHeap(), 0, stack.cap * size_of<ResolveFrame>())
            : HeapReAlloc(GetProcessHeap(), 0, stack.data, stack.cap * size_of<ResolveFrame>());
    }
    unsafe_position<ResolveFrame>(unsafe_address(address_bits(stack.data) + stack.depth * size_of<ResolveFrame>())) = frame;
    stack.depth += 1u64;
}

extern "C" address resolve_position(address value, address initial_presence, address initial_condition,
    address builder, bootstrap.ownership_position::Host positions, cfn<void,address> release_position,
    cfn<u32,address,address,address> condition_truth, Host presence) on cpu
    requires nonzero(positions.equal)
    requires nonzero(positions.transfer)
    requires nonzero(positions.clone_position)
    requires nonzero(release_position)
    requires nonzero(condition_truth)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset) {
    let view = positions.positions;
    ResolveStack stack = ResolveStack(address(), 0u64, 0u64);
    address cur_node = value;
    address cur_p = initial_presence;
    address cur_c = initial_condition;
    address result = address();
    bool descending = true;
    while (true) {
        if (descending) {
            let shape = inspect_position(cur_node, view);
            if (shape.kind == 11) {
                let truth = presence_truth_in(shape.condition, cur_c, builder, condition_truth, presence);
                if (truth != 2) {
                    cur_node = position_child(cur_node, truth == 1 ? 0u64 : 1u64, view);
                } else {
                    let next_pair = alloc_assumed_pair(cur_p, shape.condition, 0, presence);
                    push_resolve_frame(stack, ResolveFrame(cur_node, shape, 0, 0u64, address(), address(), address(), cur_p, cur_c, next_pair));
                    cur_p = next_pair;
                    cur_c = pair_condition(next_pair, presence.layout);
                    cur_node = position_child(cur_node, 0u64, view);
                }
            } else if (shape.kind == 12) {
                push_resolve_frame(stack, ResolveFrame(cur_node, shape, 2, 0u64, address(), address(), address(), cur_p, cur_c, address()));
                cur_node = position_child(cur_node, 0u64, view);
            } else if (shape.kind != 10) {
                result = positions.clone_position(cur_node);
                descending = false;
            } else {
                let scan = scan_indexed_choices(shape, cur_c, builder, condition_truth, presence);
                if (scan.proven) {
                    cur_node = position_child(cur_node, scan.proven_at, view);
                } else {
                    let items = HeapAlloc(GetProcessHeap(), 0, shape.count * size_of<address>());
                    let at = skip_absent_choices(scan.choices, items, 0u64, shape.count, positions);
                    if (at == shape.count) {
                        HeapFree(GetProcessHeap(), 0, scan.choices);
                        result = finish_indexed_items(shape, items, positions, release_position);
                        descending = false;
                    } else {
                        let when = unsafe_position<address>(slot_address(scan.choices, at));
                        unsafe_position<address>(slot_address(scan.choices, at)) = address();
                        let next_pair = alloc_assumed_pair(cur_p, when, 0, presence);
                        free_presence(when, presence.layout, presence.drop_payload);
                        push_resolve_frame(stack, ResolveFrame(cur_node, shape, 4, at, address(), scan.choices, items, cur_p, cur_c, next_pair));
                        cur_p = next_pair;
                        cur_c = pair_condition(next_pair, presence.layout);
                        cur_node = position_child(cur_node, at, view);
                    }
                }
            }
        } else {
            if (stack.depth == 0u64) { break; }
            let slot = unsafe_address(address_bits(stack.data) + (stack.depth - 1u64) * size_of<ResolveFrame>());
            ResolveFrame frame = unsafe_position<ResolveFrame>(slot);
            if (frame.owned_pair != address()) {
                free_assumed_pair(frame.owned_pair, presence);
                frame.owned_pair = address();
            }
            cur_p = frame.saved_presence;
            cur_c = frame.saved_condition;
            if (frame.stage == 0) {
                frame.left = result;
                frame.stage = 1;
                let next_pair = alloc_assumed_pair(cur_p, frame.shape.condition, 1, presence);
                frame.owned_pair = next_pair;
                unsafe_position<ResolveFrame>(slot) = frame;
                cur_p = next_pair;
                cur_c = pair_condition(next_pair, presence.layout);
                cur_node = position_child(frame.source, 1u64, view);
                descending = true;
            } else if (frame.stage == 1) {
                let choice = select(frame.shape.condition, frame.left, result, positions.equal);
                if (choice == 0) { release_position(result); result = frame.left; }
                else if (choice == 1) { release_position(frame.left); }
                else {
                    result = make_position(PositionNode(11, 0u64, 0u64, 0u64, absent_index(), frame.shape.condition, 2u64),
                        frame.left, result, address(), positions);
                }
                stack.depth -= 1u64;
            } else if (frame.stage == 2) {
                frame.left = result;
                frame.stage = 3;
                unsafe_position<ResolveFrame>(slot) = frame;
                cur_node = position_child(frame.source, 1u64, view);
                descending = true;
            } else if (frame.stage == 3) {
                let choice = both(frame.left, result, positions.equal);
                if (choice == 0) { release_position(result); result = frame.left; }
                else if (choice == 1) { release_position(frame.left); }
                else {
                    result = make_position(PositionNode(12, 0u64, 0u64, 0u64, absent_index(), address(), 2u64),
                        frame.left, result, address(), positions);
                }
                stack.depth -= 1u64;
            } else {
                unsafe_position<address>(slot_address(frame.items, frame.at)) = result;
                let next_at = skip_absent_choices(frame.choices, frame.items, frame.at + 1u64, frame.shape.count, positions);
                if (next_at < frame.shape.count) {
                    let when = unsafe_position<address>(slot_address(frame.choices, next_at));
                    unsafe_position<address>(slot_address(frame.choices, next_at)) = address();
                    let next_pair = alloc_assumed_pair(cur_p, when, 0, presence);
                    free_presence(when, presence.layout, presence.drop_payload);
                    frame.at = next_at;
                    frame.owned_pair = next_pair;
                    unsafe_position<ResolveFrame>(slot) = frame;
                    cur_p = next_pair;
                    cur_c = pair_condition(next_pair, presence.layout);
                    cur_node = position_child(frame.source, next_at, view);
                    descending = true;
                } else {
                    HeapFree(GetProcessHeap(), 0, frame.choices);
                    result = finish_indexed_items(frame.shape, frame.items, positions, release_position);
                    stack.depth -= 1u64;
                }
            }
        }
    }
    if (stack.data != address()) { HeapFree(GetProcessHeap(), 0, stack.data); }
    return result;
}

bool initialization_matches(PositionNode position, InitializationFilter filter) on cpu {
    if (filter.kind == 0) { return position.kind == 2 || position.kind == 3; }
    if (position.owner != filter.owner || position.word != filter.word) { return false; }
    if (filter.kind == 7) { return position.kind == 7; }
    if (filter.kind == 8) { return position.kind == 7 || position.kind == 8; }
    return position.kind == 9 && position.member == filter.member
        && (filter.indexed != 0 || position.index.kind == 0);
}

struct EffectWalk {
    address context;
    address remaining;
    PositionIndex wanted;
    cfn<u32,address,address,address> effect;
};

struct EffectFrame { address position; ConditionCases cond; bool owns; };

bool apply_field_cover(address remaining_slot, ConditionCases when, PositionIndex wanted, PositionIndex actual,
    Host presence) on cpu
    requires nonzero(presence.condition_query) {
    address old_rem = unsafe_position<address>(remaining_slot);
    address next_rem = address();
    if (wanted.kind != 0 && actual.kind != 0 && compare_position_index(wanted, actual) != 0) {
        ConditionCases eq_c = ConditionCases(address(), address());
        index_condition(address_of(eq_c), Selection(0, wanted, actual));
        address combined_no = combine_clause_either(when.no, eq_c.no);
        release_cases(eq_c);
        next_rem = combine_clause_both(old_rem, combined_no);
        clause_release(combined_no);
    } else {
        next_rem = combine_clause_both(old_rem, when.no);
    }
    clause_release(old_rem);
    unsafe_position<address>(remaining_slot) = next_rem;
    return clause_possible(remaining_slot, presence.condition_query) == 0;
}

bool walk_effect_iter(address root_pos, ConditionCases root_cond, EffectWalk walk, InitializationFilter filter,
    PositionView view, Host presence) on cpu
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    usize cap = 16u64;
    usize len = 1u64;
    address buf = HeapAlloc(GetProcessHeap(), 0, cap * size_of<EffectFrame>());
    unsafe_position<EffectFrame>(buf) = EffectFrame(root_pos, root_cond, false);
    bool done = false;
    while (len > 0u64) {
        len -= 1u64;
        EffectFrame cur = unsafe_position<EffectFrame>(unsafe_address(address_bits(buf) + len * size_of<EffectFrame>()));
        PositionNode shape = inspect_position(cur.position, view);
        if (initialization_matches(shape, filter)) {
            if (walk.remaining != address()) {
                done = apply_field_cover(walk.remaining, cur.cond, walk.wanted, shape.index, presence);
            } else {
                done = walk.effect != cfn<u32,address,address,address>()
                    && walk.effect(walk.context, cur.position, address_of(cur.cond)) != 0;
            }
        } else if (shape.kind == 10 || shape.kind == 11 || shape.kind == 12) {
            if (len + shape.count > cap) {
                while (len + shape.count > cap) { cap *= 2u64; }
                buf = HeapReAlloc(GetProcessHeap(), 0, buf, cap * size_of<EffectFrame>());
            }
            if (shape.kind == 12) {
                u64 rem = shape.count;
                while (rem > 0u64) {
                    rem -= 1u64;
                    clause_retain(cur.cond.no);
                    clause_retain(cur.cond.yes);
                    unsafe_position<EffectFrame>(unsafe_address(address_bits(buf) + len * size_of<EffectFrame>())) =
                        EffectFrame(position_child(cur.position, rem, view), cur.cond, true);
                    len += 1u64;
                }
            } else if (shape.kind == 11) {
                ConditionCases wc = ConditionCases(address(), address());
                condition(address_of(wc), shape.condition, presence);
                unsafe_position<EffectFrame>(unsafe_address(address_bits(buf) + len * size_of<EffectFrame>())) =
                    EffectFrame(position_child(cur.position, 1u64, view), join_cases(cur.cond, flipped(wc), 0), true);
                len += 1u64;
                unsafe_position<EffectFrame>(unsafe_address(address_bits(buf) + len * size_of<EffectFrame>())) =
                    EffectFrame(position_child(cur.position, 0u64, view), join_cases(cur.cond, wc, 0), true);
                len += 1u64;
                release_cases(wc);
            } else {
                u64 rem = shape.count;
                while (rem > 0u64) {
                    rem -= 1u64;
                    ConditionCases bc = ConditionCases(address(), address());
                    index_condition(address_of(bc), Selection(0, shape.index, PositionIndex(1, u32(rem), address(), 0u64)));
                    unsafe_position<EffectFrame>(unsafe_address(address_bits(buf) + len * size_of<EffectFrame>())) =
                        EffectFrame(position_child(cur.position, rem, view), join_cases(cur.cond, bc, 0), true);
                    len += 1u64;
                    release_cases(bc);
                }
            }
        }
        if (cur.owns) { release_cases(cur.cond); }
        if (done) { break; }
    }
    while (len > 0u64) {
        len -= 1u64;
        EffectFrame f = unsafe_position<EffectFrame>(unsafe_address(address_bits(buf) + len * size_of<EffectFrame>()));
        if (f.owns) { release_cases(f.cond); }
    }
    HeapFree(GetProcessHeap(), 0, buf);
    return done;
}

u32 walk_effect_set(address initialized, address root_condition, EffectWalk walk, InitializationFilter filter,
    bootstrap.ownership_position::Host host, Host presence) on cpu
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    ConditionCases root = unsafe_position<ConditionCases>(root_condition);
    address iterator = host.iterate(initialized, address());
    bool done = false;
    while (true) {
        PositionItem item = host.next(iterator);
        if (item.present == 0) { break; }
        done = walk_effect_iter(item.node, root, walk, filter, host.positions, presence);
        if (done) { break; }
    }
    host.drop_iterator(iterator);
    return done ? 1 : 0;
}

extern "C" u32 visit_initialization_effects(address initialized, address root_condition, address context,
    InitializationFilter filter, bootstrap.ownership_position::Host host,
    cfn<u32,address,address,address> effect, Host presence) on cpu
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(effect)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    return walk_effect_set(initialized, root_condition,
        EffectWalk(context, address(), absent_index(), effect), filter, host, presence);
}

extern "C" u32 cover_field_set(address initialized, address root_condition, address remaining_slot,
    PositionIndex wanted, InitializationFilter filter, bootstrap.ownership_position::Host host,
    Host presence) on cpu
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    return walk_effect_set(initialized, root_condition,
        EffectWalk(address(), remaining_slot, wanted, cfn<u32,address,address,address>()), filter, host, presence);
}

extern "C" u32 cover_field_position(address position, address root_condition, address remaining_slot,
    PositionIndex wanted, InitializationFilter filter, PositionView view,
    Host presence) on cpu
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    ConditionCases root = unsafe_position<ConditionCases>(root_condition);
    return walk_effect_iter(position, root,
        EffectWalk(address(), remaining_slot, wanted, cfn<u32,address,address,address>()), filter, view, presence) ? 1 : 0;
}
