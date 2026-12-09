module bootstrap.condition_order;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_index;
import bootstrap.contract_codec;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

i32 compare_condition_index(u64 left,u64 right) on cpu {
 u64 a=left;u64 b=right;
 while(a!=b){
  u64 x=a&255u64;u64 y=b&255u64;
  if(x!=y){return x<y?-i32(1):i32(1);}
  a=a>>8;b=b>>8;
 }
 return i32(0);
}

// The widest fact encodes its kind, four identities, and the View domain tag.
const u32 FACT_WIRE_BYTES = 8 + 4 * (4 + 3 * 8);
struct FactWire { array<u8,FACT_WIRE_BYTES> bytes; u64 length; };

extern "C" void append_fact_wire(address output,address input,u64 length) on cpu {
    address start = address_of(unsafe_position<FactWire>(output).bytes[0]);
    u64 at = unsafe_position<FactWire>(output).length;
    RtlMoveMemory(unsafe_address(address_bits(start)+at),input,length);
    unsafe_position<FactWire>(output).length = at + length;
}

i32 compare_fact_wire(address left,address right) on cpu {
    u64 left_length = unsafe_position<FactWire>(left).length;
    u64 right_length = unsafe_position<FactWire>(right).length;
    u64 count = min(left_length,right_length);
    u64 left_bytes = address_bits(address_of(unsafe_position<FactWire>(left).bytes[0]));
    u64 right_bytes = address_bits(address_of(unsafe_position<FactWire>(right).bytes[0]));
    u64 index = 0u64;
    while (index < count) {
        u8 a = unsafe_position<u8>(unsafe_address(left_bytes+index));
        u8 b = unsafe_position<u8>(unsafe_address(right_bytes+index));
        if (a != b) { return a < b ? -i32(1) : i32(1); }
        index += 1u64;
    }
    return compare_condition_index(left_length,right_length);
}

i32 compare_fact_sequence(address left,address right) on cpu {
    u64 left_count = unsafe_position<OrderedTree>(left).count;
    u64 right_count = unsafe_position<OrderedTree>(right).count;
    i32 count_order = compare_condition_index(left_count,right_count);
    if (count_order != 0) { return count_order; }
    FactCursor left_cursor = fact_tree_cursor(left);
    FactCursor right_cursor = fact_tree_cursor(right);
    u64 index = 0u64;
    while (index < left_count) {
        let first = fact_tree_next(left, address_of(left_cursor), 0);
        let second = fact_tree_next(right, address_of(right_cursor), 0);
        if (order_fact<0>(first, second) != 0) {
            FactWire a = FactWire(array<u8,FACT_WIRE_BYTES>(u8(0)), 0u64);
            FactWire b = a;
            numeric_write_fact(first, address_of(a), c_function(append_fact_wire));
            numeric_write_fact(second, address_of(b), c_function(append_fact_wire));
            i32 order = compare_fact_wire(address_of(a), address_of(b));
            if (order != 0) { return order; }
        }
        index += 1u64;
    }
    return i32(0);
}

i32 compare_canonical_conditions(ConditionOrderRoots left,ConditionOrderRoots right,address left_graph,address right_graph) on cpu {
 u64 left_count=unsafe_position<CanonicalGraph>(left_graph).nodes.count;
 u64 right_count=unsafe_position<CanonicalGraph>(right_graph).nodes.count;
 // One condition on each side. The presence, format, and root-count bytes match.
 i32 order=compare_condition_index(left_count,right_count);
 if(order!=i32(0)){return order;}
 u64 i=0u64;
 while(i<left_count){
  NodeFields a=condition_node_at(left_graph,i);NodeFields b=condition_node_at(right_graph,i);
  u32 a_kind=u32(a.kind);u32 b_kind=u32(b.kind);
  if(a_kind!=b_kind){return a_kind<b_kind?-i32(1):i32(1);}
  if(a.kind==NodeKind::Facts){
   order=compare_fact_sequence(a.facts,b.facts);
   if(order!=i32(0)){return order;}
  }else if(a.kind==NodeKind::Both||a.kind==NodeKind::Either){
   order=compare_condition_index(a.first,b.first);
   if(order!=i32(0)){return order;}
   order=compare_condition_index(a.second,b.second);
   if(order!=i32(0)){return order;}
  }
  i+=1u64;
 }
 order=compare_condition_index(
     condition_node_index(left_graph,address_bits(unsafe_position<address>(left.when_false))),
     condition_node_index(right_graph,address_bits(unsafe_position<address>(right.when_false))));
 if(order!=i32(0)){return order;}
 return compare_condition_index(
     condition_node_index(left_graph,address_bits(unsafe_position<address>(left.when_true))),
     condition_node_index(right_graph,address_bits(unsafe_position<address>(right.when_true))));
}

struct ConditionNumberRoots {
    address first;
    address second;
    address third;
    address fourth;
};

extern "C" address next_condition_order_root(address context) on cpu {
    let roots = unsafe_position<ConditionNumberRoots>(context);
    unsafe_position<ConditionNumberRoots>(context) =
        ConditionNumberRoots(roots.second, roots.third, roots.fourth, address());
    return roots.first;
}

void number_condition_roots(address graph, ConditionNumberRoots roots) on cpu {
    TraversalStack pending = TraversalStack(address(), 0u64, 0u64);
    clause_postorder_start(pending, address_of(roots), c_function(next_condition_order_root));
    condition_node_ids(address_of(pending), graph, 0);
    traversal_stack_drop(pending);
}

enum ConditionMatch : u32 { Unnumbered = 0; Equal = 1; Different = 2; };

ConditionMatch match_condition_roots(address left, address right) on cpu {
    let a = unsafe_position<address>(left);
    let b = unsafe_position<address>(right);
    if (a == b) { return ConditionMatch::Equal; }
    let a_kind = unsafe_position<StoredClause>(a).kind;
    let b_kind = unsafe_position<StoredClause>(b).kind;
    if (u32(a_kind) > 1 || u32(b_kind) > 1) { return ConditionMatch::Unnumbered; }
    if (a_kind != b_kind || (a_kind == StoredClauseKind::Facts
        && fact_tree_compare(query_facts_read(a), query_facts_read(b)) != 0)) {
        return ConditionMatch::Different;
    }
    return ConditionMatch::Equal;
}
u64 condition_root_index(address graph, address root) on cpu {
    return condition_node_index(graph, address_bits(unsafe_position<address>(root)));
}

extern "C" bool equal_condition_structure(ConditionOrderRoots left, ConditionOrderRoots right) on cpu {
    let yes = match_condition_roots(left.when_true, right.when_true);
    if (yes == ConditionMatch::Different) { return false; }
    let no = left.when_false == address()
        ? ConditionMatch::Equal : match_condition_roots(left.when_false, right.when_false);
    if (no == ConditionMatch::Different) { return false; }
    if (yes == ConditionMatch::Equal && no == ConditionMatch::Equal) { return true; }

    ConditionNumberRoots roots = ConditionNumberRoots(address(), address(), address(), address());
    if (yes == ConditionMatch::Unnumbered) {
        roots.first = left.when_true;
        roots.second = right.when_true;
        if (no == ConditionMatch::Unnumbered) {
            roots.third = left.when_false;
            roots.fourth = right.when_false;
        }
    } else {
        roots.first = left.when_false;
        roots.second = right.when_false;
    }
    CanonicalGraph graph = CanonicalGraph(OrderedTree(address(), 0u64, 0u64, 0u64),
        IdentityTable(address(), 0u64, 0u64));
    let index = address_of(graph);
    number_condition_roots(index, roots);
    bool equal = (yes == ConditionMatch::Equal
            || condition_root_index(index, left.when_true) == condition_root_index(index, right.when_true))
        && (no == ConditionMatch::Equal
            || condition_root_index(index, left.when_false) == condition_root_index(index, right.when_false));
    condition_graph_drop(index);
    return equal;
}

extern "C" i32 compare_proof_condition(ConditionOrderRoots left, ConditionOrderRoots right) on cpu {
    if (unsafe_position<address>(left.when_false) == unsafe_position<address>(right.when_false) &&
        unsafe_position<address>(left.when_true) == unsafe_position<address>(right.when_true)) { return i32(0); }

    let empty = CanonicalGraph(OrderedTree(address(), 0u64, 0u64, 0u64), IdentityTable(address(), 0u64, 0u64));
    CanonicalGraph first = empty;
    CanonicalGraph second = empty;
    number_condition_roots(address_of(first), ConditionNumberRoots(left.when_false, left.when_true, address(), address()));
    number_condition_roots(address_of(second), ConditionNumberRoots(right.when_false, right.when_true, address(), address()));
    let order = compare_canonical_conditions(left, right, address_of(first), address_of(second));
    condition_graph_drop(address_of(first));
    condition_graph_drop(address_of(second));
    return order;
}

extern "C" i32 compare_clause_order(address left, address right) on cpu {
    let a = unsafe_position<address>(left);
    let b = unsafe_position<address>(right);
    if (a == b) { return i32(0); }
    let a_kind = unsafe_position<StoredClause>(a).kind;
    let b_kind = unsafe_position<StoredClause>(b).kind;
    if (u32(a_kind) <= 1 && u32(b_kind) <= 1) {
        if (a_kind != b_kind) { return u32(a_kind) < u32(b_kind) ? -i32(1) : i32(1); }
        return a_kind == StoredClauseKind::Facts ? compare_fact_sequence(query_facts_read(a), query_facts_read(b)) : i32(0);
    }
    // A single clause has the original impossible condition on its false side.
    StoredClause impossible = StoredClause(StoredClauseKind::Impossible, 0);
    address empty = address_of(impossible);
    return compare_proof_condition(
        ConditionOrderRoots(address_of(empty), left), ConditionOrderRoots(address_of(empty), right));
}

i32 compare_guard_exclusion(ConditionOrderRoots guard, address exclusion, bool ordered) on cpu {
    address inverse = negate_graph(guard.when_true);
    let root = unsafe_address(address_bits(address_of(inverse)));
    i32 result = ordered ? compare_clause_order(root, exclusion)
        : i32(!equal_condition_structure(ConditionOrderRoots(address(), root), ConditionOrderRoots(address(), exclusion)));
    clause_release(unsafe_address(address_bits(inverse)));
    return result;
}

extern "C" bool equal_relation_paths(ConditionOrderRoots left, ConditionOrderRoots right) on cpu {
    bool left_guard = left.when_false == address();
    bool right_guard = right.when_false == address();
    if (left_guard == right_guard) { return equal_condition_structure(left, right); }
    if (!equal_condition_structure(ConditionOrderRoots(address(), left.when_true),
        ConditionOrderRoots(address(), right.when_true))) { return false; }

    return (left_guard ? compare_guard_exclusion(left, right.when_false, false)
        : compare_guard_exclusion(right, left.when_false, false)) == 0;
}

extern "C" i32 compare_relation_path_order(ConditionOrderRoots left, ConditionOrderRoots right) on cpu {
    let order = compare_clause_order(left.when_true, right.when_true);
    if (order != 0 || (left.when_false == address() && right.when_false == address())) { return order; }

    if (left.when_false == address()) { return compare_guard_exclusion(left, right.when_false, true); }
    if (right.when_false == address()) { return -compare_guard_exclusion(right, left.when_false, true); }
    return compare_clause_order(left.when_false, right.when_false);
}

extern "C" bool equal_condition_slots(address left,address right) on cpu {
    let count=unsafe_position<OrderedTree>(left).count;
    if(count!=unsafe_position<OrderedTree>(right).count){return false;}
    usize index=0u64;
    while(index<count){
        let a=unsafe_position<address>(condition_slot_at(left,index));
        let b=unsafe_position<address>(condition_slot_at(right,index));
        if(a!=b){
            if(a==address()||b==address()){return false;}
            let a_cases=clause_source(address_of(a));
            let b_cases=clause_source(address_of(b));
            if(!equal_condition_structure(ConditionOrderRoots(a_cases.left,a_cases.right),
                                          ConditionOrderRoots(b_cases.left,b_cases.right))){return false;}
        }
        index+=1u64;
    }
    return true;
}
