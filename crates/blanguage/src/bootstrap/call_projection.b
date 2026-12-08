module bootstrap.call_projection;
import bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

struct CallProjectionEntry {
    address source;
    CallProjected result;
    usize outputs;
};
struct CallProjectionMap {
    HashTable index;
    TraversalStack entries;
};

u64 projection_key(address source) on cpu {
    return address_bits(unsafe_position<address>(source));
}

address call_projection_entry(TraversalStack entries,u64 index) on cpu {
    return stack_slot(entries.records,index,size_of<CallProjectionEntry>());
}

address call_projection_find(address results,address source) on cpu {
    u64 idx = hash_table_find(address_of(unsafe_position<CallProjectionMap>(results).index), projection_key(source));
    if (idx == 0u64) { return address(); }
    return call_projection_entry(unsafe_position<CallProjectionMap>(results).entries, idx - 1u64);
}

void call_projection_insert(address results,address source,CallProjected result) on cpu {
    address slot = traversal_append(unsafe_position<CallProjectionMap>(results).entries, size_of<CallProjectionEntry>());
    unsafe_position<CallProjectionEntry>(slot) = CallProjectionEntry(source, result, 0u64);
    u64 count = unsafe_position<CallProjectionMap>(results).entries.length;
    hash_table_bind(address_of(unsafe_position<CallProjectionMap>(results).index), projection_key(source), count);
}

extern "C" u32 call_projection_complete(address results,address source) on cpu {
    return u32(call_projection_find(results, source) != address());
}

address call_projection_root(ProjectionRoots roots,usize index) on cpu {
    let offset = index * size_of<address>();
    return unsafe_position<address>(unsafe_address(address_bits(roots.data) + offset));
}

CallProjected project_call_node(address results,address context,SourceNode node,address original,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) {
    if (node.kind == 0 || (node.kind == 1 && node.empty != 0)) {
        clause_retain(original);
        return CallProjected(original,0);
    }
    if (node.kind == 1) {
        let projected = host.leaf(context,node.left);
        if (unsafe_position<StoredClause>(projected.clause).kind == StoredClauseKind::Facts
            && unsafe_position<OrderedTree>(query_facts_read(projected.clause)).count == unsafe_position<OrderedTree>(node.left).count
            && fact_tree_compare(query_facts_read(projected.clause),node.left) == i32(0)) {
            clause_retain(original);
            clause_release(projected.clause);
            return CallProjected(original,projected.private_numeric);
        }
        return projected;
    }
    let right = node.kind == 4 && node.truth == 0 ? node.no : node.right;
    let a = unsafe_position<CallProjectionEntry>(call_projection_find(results,node.left)).result;
    let b = unsafe_position<CallProjectionEntry>(call_projection_find(results,right)).result;
    let flags = a.private_numeric | b.private_numeric;
    if (node.kind != 4 && a.clause == unsafe_position<address>(node.left)
        && b.clause == unsafe_position<address>(right)) {
        clause_retain(original);
        return CallProjected(original,flags);
    }
    let clause = node.kind == 3 ? combine_clause_either(a.clause,b.clause)
        : combine_clause_both(a.clause,b.clause);
    return CallProjected(clause,flags);
}

bool call_projection_possible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Impossible;
}

void finish_call_projection(address results,ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.numeric) requires nonzero(host.supplement) requires nonzero(host.emit) {
    usize index = 0u64;
    bool possible = false;
    bool private_numeric = false;
    while (index < roots.count) {
        let root = call_projection_root(roots,index);
        let slot = call_projection_find(results,root);
        unsafe_position<CallProjectionEntry>(slot).outputs += 1u64;
        let projected = unsafe_position<CallProjectionEntry>(slot).result;
        possible = possible || call_projection_possible(projected.clause);
        private_numeric = private_numeric || projected.private_numeric != 0;
        index += 1u64;
    }
    let shared_numeric = shared != 0 && possible && (private_numeric || host.numeric(context,address()) != 0);
    TraversalStack entries = unsafe_position<CallProjectionMap>(results).entries;
    u64 at = 0u64;
    while (at < entries.length) {
        let slot = call_projection_entry(entries,at);
        let entry = unsafe_position<CallProjectionEntry>(slot);
        at += 1u64;
        if (entry.outputs == 0u64) {
            clause_release(entry.result.clause);
        } else if (call_projection_possible(entry.result.clause)
                   && (shared_numeric || (shared == 0 && (entry.result.private_numeric != 0
                       || host.numeric(context,entry.source) != 0)))) {
            host.supplement(context,entry.source,address_of(unsafe_position<CallProjectionEntry>(slot).result.clause));
        }
    }
    index = 0u64;
    while (index < roots.count) {
        let slot = call_projection_find(results,call_projection_root(roots,index));
        let entry = unsafe_position<CallProjectionEntry>(slot);
        if (entry.outputs > 1u64) { clause_retain(entry.result.clause); }
        unsafe_position<CallProjectionEntry>(slot).outputs -= 1u64;
        host.emit(context,entry.result.clause);
        index += 1u64;
    }
}

extern "C" void project_call_graph(ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit) {
    TraversalStack stack = TraversalStack(address(),0u64,0u64);
    usize index = roots.count;
    while (index != 0u64) {
        index -= 1u64;
        clause_postorder_push(stack,call_projection_root(roots,index));
    }
    CallProjectionMap results = CallProjectionMap(HashTable(address(),0u64,0u64),TraversalStack(address(),0u64,0u64));
    let table = address_of(results);
    while (true) {
        let source = clause_postorder_next(stack,table,c_function(call_projection_complete));
        if (source == address()) { break; }
        let result = project_call_node(table,context,clause_source(source),unsafe_position<address>(source),host);
        call_projection_insert(table,source,result);
    }
    traversal_stack_drop(stack);
    finish_call_projection(table,roots,context,shared,host);
    hash_table_drop(address_of(results.index));
    traversal_stack_drop(results.entries);
}
