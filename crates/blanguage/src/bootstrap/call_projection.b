module bootstrap.call_projection;
import bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct CallProjectionEntry {
    u64 key;
    address source;
    CallProjected result;
    usize outputs;
};
struct ProjectionTable {
    address entries;
    u64 count;
    u64 capacity;
};

u64 projection_key(address source) on cpu {
    return address_bits(unsafe_position<address>(source));
}

address projection_slot_at(ProjectionTable table,u64 key) on cpu {
    u64 hash = key ^ (key >> 33u64);
    hash = hash * 0xff51afd7ed558ccdu64;
    hash = hash ^ (hash >> 33u64);
    u64 mask = table.capacity - 1u64;
    u64 at = hash & mask;
    while (true) {
        address slot = unsafe_address(address_bits(table.entries) + at * size_of<CallProjectionEntry>());
        u64 stored = unsafe_position<CallProjectionEntry>(slot).key;
        if (stored == 0u64 || stored == key) { return slot; }
        at = (at + 1u64) & mask;
    }
}

void grow_projection_table(address owner) on cpu {
    ProjectionTable table = unsafe_position<ProjectionTable>(owner);
    u64 limit = 9223372036854775807u64 / size_of<CallProjectionEntry>();
    if (table.capacity > limit / 2u64) { abort(); }
    u64 capacity = table.capacity == 0u64 ? 16u64 : table.capacity * 2u64;
    handle heap = GetProcessHeap();
    address entries = HeapAlloc(heap, 8, capacity * size_of<CallProjectionEntry>());
    if (entries == address()) { abort(); }
    ProjectionTable grown = ProjectionTable(entries, table.count, capacity);
    u64 index = 0u64;
    while (index < table.capacity) {
        address old_slot = unsafe_address(address_bits(table.entries) + index * size_of<CallProjectionEntry>());
        CallProjectionEntry item = unsafe_position<CallProjectionEntry>(old_slot);
        if (item.key != 0u64) {
            unsafe_position<CallProjectionEntry>(projection_slot_at(grown, item.key)) = item;
        }
        index += 1u64;
    }
    if (table.entries != address()) { HeapFree(heap, 0, table.entries); }
    unsafe_position<ProjectionTable>(owner) = grown;
}

address call_projection_find(address results,address source) on cpu {
    ProjectionTable table = unsafe_position<ProjectionTable>(results);
    if (table.capacity == 0u64) { return address(); }
    address slot = projection_slot_at(table, projection_key(source));
    return unsafe_position<CallProjectionEntry>(slot).key == 0u64 ? address() : slot;
}

void call_projection_insert(address results,address source,CallProjected result) on cpu {
    ProjectionTable table = unsafe_position<ProjectionTable>(results);
    if (table.count * 2u64 >= table.capacity) {
        grow_projection_table(results);
        table = unsafe_position<ProjectionTable>(results);
    }
    u64 key = projection_key(source);
    address slot = projection_slot_at(table, key);
    if (unsafe_position<CallProjectionEntry>(slot).key == 0u64) {
        unsafe_position<ProjectionTable>(results).count = table.count + 1u64;
    }
    unsafe_position<CallProjectionEntry>(slot) = CallProjectionEntry(key, source, result, 0u64);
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
    ProjectionTable table = unsafe_position<ProjectionTable>(results);
    u64 at = 0u64;
    while (at < table.capacity) {
        let slot = unsafe_address(address_bits(table.entries) + at * size_of<CallProjectionEntry>());
        let entry = unsafe_position<CallProjectionEntry>(slot);
        at += 1u64;
        if (entry.key == 0u64) { continue; }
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
    ProjectionTable results = ProjectionTable(address(),0u64,0u64);
    let table = address_of(results);
    while (true) {
        let source = clause_postorder_next(stack,table,c_function(call_projection_complete));
        if (source == address()) { break; }
        let result = project_call_node(table,context,clause_source(source),unsafe_position<address>(source),host);
        call_projection_insert(table,source,result);
    }
    traversal_stack_drop(stack);
    finish_call_projection(table,roots,context,shared,host);
    if (results.entries != address()) { HeapFree(GetProcessHeap(),0,results.entries); }
}
