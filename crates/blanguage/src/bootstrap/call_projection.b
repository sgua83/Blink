module bootstrap.call_projection;
import bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct CallProjectionEntry {
    address source;
    address payload;
    CallProjected result;
    usize outputs;
    address supplemented;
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

void call_projection_insert(address results,address source,CallProjected result,bool persistent) on cpu {
    address payload = unsafe_position<address>(source);
    if (persistent) { clause_retain_identity(payload); }
    address slot = traversal_append(unsafe_position<CallProjectionMap>(results).entries, size_of<CallProjectionEntry>());
    unsafe_position<CallProjectionEntry>(slot) = CallProjectionEntry(persistent ? address() : source, payload, result, 0u64, address());
    u64 count = unsafe_position<CallProjectionMap>(results).entries.length;
    hash_table_bind(address_of(unsafe_position<CallProjectionMap>(results).index), address_bits(payload), count);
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

extern "C" address create_call_projection_scope() on cpu {
    address scope = HeapAlloc(GetProcessHeap(), 8, size_of<CallProjectionMap>());
    if (scope == address()) { abort(); }
    return scope;
}

extern "C" void drop_call_projection_scope(address scope) on cpu {
    if (scope == address()) { return; }
    TraversalStack entries = unsafe_position<CallProjectionMap>(scope).entries;
    u64 at = 0u64;
    while (at < entries.length) {
        let entry = unsafe_position<CallProjectionEntry>(call_projection_entry(entries, at));
        clause_release(entry.result.clause);
        if (entry.supplemented != address()) { clause_release(entry.supplemented); }
        clause_release_identity(entry.payload);
        at += 1u64;
    }
    hash_table_drop(address_of(unsafe_position<CallProjectionMap>(scope).index));
    traversal_stack_drop(unsafe_position<CallProjectionMap>(scope).entries);
    HeapFree(GetProcessHeap(), 0, scope);
}

void finish_scoped_projection(address results,ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.numeric) requires nonzero(host.supplement) requires nonzero(host.emit) {
    usize index = 0u64;
    bool possible = false;
    bool private_numeric = false;
    while (index < roots.count) {
        let root = call_projection_root(roots,index);
        let slot = call_projection_find(results,root);
        let projected = unsafe_position<CallProjectionEntry>(slot).result;
        possible = possible || call_projection_possible(projected.clause);
        private_numeric = private_numeric || projected.private_numeric != 0;
        index += 1u64;
    }
    let shared_numeric = shared != 0 && possible && (private_numeric || host.numeric(context,address()) != 0);
    index = 0u64;
    while (index < roots.count) {
        let root = call_projection_root(roots,index);
        let slot = call_projection_find(results,root);
        let entry = unsafe_position<CallProjectionEntry>(slot);
        bool needs_supplement = call_projection_possible(entry.result.clause)
            && (shared_numeric || (shared == 0 && (entry.result.private_numeric != 0
                || host.numeric(context,root) != 0)));
        if (needs_supplement) {
            if (entry.supplemented == address()) {
                address copy = entry.result.clause;
                clause_retain(copy);
                host.supplement(context,root,address_of(copy));
                unsafe_position<CallProjectionEntry>(slot).supplemented = copy;
            }
            let out = unsafe_position<CallProjectionEntry>(slot).supplemented;
            clause_retain(out);
            host.emit(context,out);
        } else {
            clause_retain(entry.result.clause);
            host.emit(context,entry.result.clause);
        }
        index += 1u64;
    }
}

extern "C" void project_call_in_scope(address scope,ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit) {
    if (scope == address()) { return; }
    bool all_cached = true;
    usize check_i = 0u64;
    while (check_i < roots.count) {
        if (call_projection_find(scope, call_projection_root(roots, check_i)) == address()) {
            all_cached = false;
            break;
        }
        check_i += 1u64;
    }
    if (!all_cached) {
        TraversalStack stack = TraversalStack(address(),0u64,0u64);
        usize index = roots.count;
        while (index != 0u64) {
            index -= 1u64;
            clause_postorder_push(stack,call_projection_root(roots,index));
        }
        while (true) {
            let source = clause_postorder_next(stack,scope,c_function(call_projection_complete));
            if (source == address()) { break; }
            let result = project_call_node(scope,context,clause_source(source),unsafe_position<address>(source),host);
            call_projection_insert(scope,source,result,true);
        }
        traversal_stack_drop(stack);
    }
    finish_scoped_projection(scope,roots,context,shared,host);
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
        call_projection_insert(table,source,result,false);
    }
    traversal_stack_drop(stack);
    finish_call_projection(table,roots,context,shared,host);
    hash_table_drop(address_of(results.index));
    traversal_stack_drop(results.entries);
}

extern "C" void AcquireSRWLockExclusive(address lock) on cpu from "KERNEL32.dll";
extern "C" void ReleaseSRWLockExclusive(address lock) on cpu from "KERNEL32.dll";
extern "C" void AcquireSRWLockShared(address lock) on cpu from "KERNEL32.dll";
extern "C" void ReleaseSRWLockShared(address lock) on cpu from "KERNEL32.dll";

struct CallWriteEntry {
    usize call_index;
    usize access_index;
    u32 kind;
    u32 occupied;
    address value;
};

struct CallWriteCache {
    u64 refs;
    address lock;
    address entries;
    u64 count;
    u64 capacity;
};

u64 call_write_hash(usize call_index, usize access_index, u32 kind) on cpu {
    u64 h = (call_index * 0x9e3779b97f4a7c15u64) ^ (access_index * 0xbf58476d1ce4e5b9u64) ^ (u64(kind) * 0x94d049bb133111ebu64);
    h = (h ^ (h >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    h = (h ^ (h >> 27u64)) * 0x94d049bb133111ebu64;
    return h ^ (h >> 31u64);
}

address call_write_slot(address entries, u64 index) on cpu {
    return unsafe_address(address_bits(entries) + index * size_of<CallWriteEntry>());
}

void call_write_place(address entries, u64 mask, CallWriteEntry entry) on cpu {
    u64 slot = call_write_hash(entry.call_index, entry.access_index, entry.kind) & mask;
    while (unsafe_position<CallWriteEntry>(call_write_slot(entries, slot)).occupied != 0) {
        slot = (slot + 1u64) & mask;
    }
    unsafe_position<CallWriteEntry>(call_write_slot(entries, slot)) = entry;
}

void call_write_grow(address cache) on cpu {
    CallWriteCache old = unsafe_position<CallWriteCache>(cache);
    u64 new_cap = old.capacity == 0u64 ? 64u64 : old.capacity * 2u64;
    handle heap = GetProcessHeap();
    address entries = HeapAlloc(heap, 8, new_cap * size_of<CallWriteEntry>());
    if (entries == address()) { abort(); }
    u64 mask = new_cap - 1u64;
    u64 i = 0u64;
    while (i < old.capacity) {
        CallWriteEntry e = unsafe_position<CallWriteEntry>(call_write_slot(old.entries, i));
        if (e.occupied != 0) { call_write_place(entries, mask, e); }
        i += 1u64;
    }
    if (old.entries != address()) { HeapFree(heap, 0, old.entries); }
    unsafe_position<CallWriteCache>(cache).entries = entries;
    unsafe_position<CallWriteCache>(cache).capacity = new_cap;
}

address call_write_find(CallWriteCache c, usize call_index, usize access_index, u32 kind) on cpu {
    if (c.capacity == 0u64) { return address(); }
    u64 mask = c.capacity - 1u64;
    u64 slot = call_write_hash(call_index, access_index, kind) & mask;
    while (true) {
        CallWriteEntry e = unsafe_position<CallWriteEntry>(call_write_slot(c.entries, slot));
        if (e.occupied == 0) { return address(); }
        if (e.call_index == call_index && e.access_index == access_index && e.kind == kind) { return e.value; }
        slot = (slot + 1u64) & mask;
    }
}

extern "C" address create_call_write_cache() on cpu {
    address cache = HeapAlloc(GetProcessHeap(), 8, size_of<CallWriteCache>());
    if (cache == address()) { abort(); }
    unsafe_position<CallWriteCache>(cache).refs = 1u64;
    return cache;
}

extern "C" address retain_call_write_cache(address cache) on cpu {
    if (cache == address()) { return create_call_write_cache(); }
    address counter = address_of(unsafe_position<CallWriteCache>(cache).refs);
    u64 prev = atomic_add(unsafe_position<atomic<u64>>(counter), 1u64, relaxed);
    if (prev > 9223372036854775807u64) { abort(); }
    return cache;
}

extern "C" void release_call_write_cache(address cache, cfn<void,address> drop_condition, cfn<void,address> drop_borrow) on cpu
    requires nonzero(drop_condition) requires nonzero(drop_borrow) {
    if (cache == address()) { return; }
    address counter = address_of(unsafe_position<CallWriteCache>(cache).refs);
    if (atomic_sub(unsafe_position<atomic<u64>>(counter), 1u64, acq_rel) != 1u64) { return; }
    CallWriteCache c = unsafe_position<CallWriteCache>(cache);
    handle heap = GetProcessHeap();
    u64 i = 0u64;
    while (i < c.capacity) {
        CallWriteEntry e = unsafe_position<CallWriteEntry>(call_write_slot(c.entries, i));
        if (e.occupied != 0 && e.value != address()) {
            if (e.kind == 0 || e.kind == 3) { drop_condition(e.value); } else { drop_borrow(e.value); }
            HeapFree(heap, 0, e.value);
        }
        i += 1u64;
    }
    if (c.entries != address()) { HeapFree(heap, 0, c.entries); }
    HeapFree(heap, 0, cache);
}

extern "C" void call_write_cache_get(
    address cache, usize call_index, usize access_index, u32 kind, usize value_size,
    address context, address output,
    cfn<void,address,address> compute, cfn<void,address,address> clone_value
) on cpu requires nonzero(compute) requires nonzero(clone_value) {
    address lock = address_of(unsafe_position<CallWriteCache>(cache).lock);
    AcquireSRWLockShared(lock);
    address found = call_write_find(unsafe_position<CallWriteCache>(cache), call_index, access_index, kind);
    if (found != address()) {
        clone_value(found, output);
        ReleaseSRWLockShared(lock);
        return;
    }
    ReleaseSRWLockShared(lock);

    compute(context, output);

    AcquireSRWLockExclusive(lock);
    CallWriteCache c = unsafe_position<CallWriteCache>(cache);
    if (call_write_find(c, call_index, access_index, kind) == address()) {
        if (c.capacity == 0u64 || (c.count + 1u64) * 10u64 >= c.capacity * 7u64) {
            call_write_grow(cache);
            c = unsafe_position<CallWriteCache>(cache);
        }
        address stored = HeapAlloc(GetProcessHeap(), 0, value_size);
        if (stored == address()) { abort(); }
        clone_value(output, stored);
        call_write_place(c.entries, c.capacity - 1u64, CallWriteEntry(call_index, access_index, kind, 1, stored));
        unsafe_position<CallWriteCache>(cache).count = c.count + 1u64;
    }
    ReleaseSRWLockExclusive(lock);
}
