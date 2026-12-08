module bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct ClauseHeader { u64 strong; u64 identities; };

address header_at(address payload) on cpu {
    return unsafe_address(address_bits(payload) - size_of<ClauseHeader>());
}

struct ClausePair { address first; address second; };
struct ClauseChildren { address first; address second; address third; };

address payload_fields(address payload) on cpu {
    return unsafe_address(address_bits(payload) + size_of<StoredClause>());
}

SourceNode clause_source(address clause) on cpu {
    address payload = unsafe_position<address>(clause);
    StoredClause node = unsafe_position<StoredClause>(payload);
    address fields = payload_fields(payload);
    if (node.kind == StoredClauseKind::Impossible) {
        return SourceNode(0,address(),address(),address(),0,0,address());
    }
    if (node.kind == StoredClauseKind::Facts) {
        u32 empty = u32(unsafe_position<OrderedTree>(fields).count == 0u64);
        return SourceNode(1,fields,address(),address(),0,empty,address());
    }
    address left = address_of(unsafe_position<ClausePair>(fields).first);
    address right = address_of(unsafe_position<ClausePair>(fields).second);
    if (node.kind == StoredClauseKind::Branch) {
        address cases = payload_fields(unsafe_position<address>(right));
        return SourceNode(4,left,address_of(unsafe_position<ClausePair>(cases).second),
                          address_of(unsafe_position<ClausePair>(cases).first),node.truth,0,right);
    }
    return SourceNode(u32(node.kind),left,right,address(),0,0,address());
}

address allocate_clause(StoredClauseKind kind,u32 truth,u64 bytes) on cpu {
    address header = HeapAlloc(GetProcessHeap(),0,size_of<ClauseHeader>() + size_of<StoredClause>() + bytes);
    if (header == address()) { abort(); }
    // The strong group holds one identity reference until its payload is destroyed.
    unsafe_position<ClauseHeader>(header) = ClauseHeader(1u64,1u64);
    address payload = unsafe_address(address_bits(header) + size_of<ClauseHeader>());
    unsafe_position<StoredClause>(payload) = StoredClause(kind,truth);
    return payload;
}

extern "C" address clause_impossible() on cpu {
    return allocate_clause(StoredClauseKind::Impossible,0,0u64);
}

extern "C" address clause_facts(address facts) on cpu {
    address payload = allocate_clause(StoredClauseKind::Facts,0,size_of<OrderedTree>());
    unsafe_position<OrderedTree>(payload_fields(payload)) = unsafe_position<OrderedTree>(facts);
    return payload;
}

extern "C" address clause_pair(StoredClauseKind kind,u32 truth,address first,address second) on cpu {
    address payload = allocate_clause(kind,truth,size_of<ClausePair>());
    unsafe_position<ClausePair>(payload_fields(payload)) = ClausePair(first,second);
    return payload;
}

void retain_count(address counter) on cpu {
    u64 previous = atomic_add(unsafe_position<atomic<u64>>(counter),1u64,relaxed);
    if (previous > 9223372036854775807u64) { abort(); }
}

address strong_at(address payload) on cpu {
    return address_of(unsafe_position<ClauseHeader>(header_at(payload)).strong);
}

address identities_at(address payload) on cpu {
    return address_of(unsafe_position<ClauseHeader>(header_at(payload)).identities);
}

extern "C" void clause_retain(address payload) on cpu {
    retain_count(strong_at(payload));
}

u64 clause_strong_count(address payload) on cpu {
    return atomic_load(unsafe_position<atomic<u64>>(strong_at(payload)), acquire);
}

extern "C" void clause_retain_identity(address payload) on cpu {
    retain_count(identities_at(payload));
}

extern "C" void clause_release_identity(address payload) on cpu {
    if (atomic_sub(unsafe_position<atomic<u64>>(identities_at(payload)),1u64,acq_rel) == 1u64) {
        HeapFree(GetProcessHeap(),0,header_at(payload));
    }
}

struct PendingClauses { address records; u64 length; u64 capacity; };

address pending_slot(address records,u64 index) on cpu {
    return unsafe_address(address_bits(records) + index * size_of<address>());
}

void push_clause(inout PendingClauses pending,address payload) on cpu {
    if (payload == address()) { return; }
    if (pending.length == pending.capacity) {
        u64 next = pending.capacity == 0u64 ? 8u64 : pending.capacity * 2u64;
        address records = pending.records == address()
            ? HeapAlloc(GetProcessHeap(),0,next * size_of<address>())
            : HeapReAlloc(GetProcessHeap(),0,pending.records,next * size_of<address>());
        if (records == address()) { abort(); }
        pending.records = records;
        pending.capacity = next;
    }
    unsafe_position<address>(pending_slot(pending.records,pending.length)) = payload;
    pending.length += 1u64;
}

address pop_clause(inout PendingClauses pending) on cpu {
    if (pending.length == 0u64) { return address(); }
    pending.length -= 1u64;
    return unsafe_position<address>(pending_slot(pending.records,pending.length));
}

bool release_strong(address payload) on cpu {
    return atomic_sub(unsafe_position<atomic<u64>>(strong_at(payload)),1u64,acq_rel) == 1u64;
}

ClauseChildren consume_fields(address payload) on cpu {
    StoredClause node = unsafe_position<StoredClause>(payload);
    if (node.kind == StoredClauseKind::Impossible) {
        return ClauseChildren(address(),address(),address());
    }
    address fields = payload_fields(payload);
    if (node.kind == StoredClauseKind::Facts) {
        fact_tree_clear(fields);
        return ClauseChildren(address(),address(),address());
    }
    ClausePair pair = unsafe_position<ClausePair>(fields);
    if (node.kind != StoredClauseKind::Branch) {
        return ClauseChildren(pair.first,pair.second,address());
    }
    // Release the shared condition before following the branch's parent.
    if (release_strong(pair.second)) {
        ClausePair condition = unsafe_position<ClausePair>(payload_fields(pair.second));
        clause_release_identity(pair.second);
        return ClauseChildren(pair.first,condition.first,condition.second);
    }
    return ClauseChildren(pair.first,address(),address());
}

extern "C" void clause_release(address payload) on cpu {
    PendingClauses pending = PendingClauses(address(),0u64,0u64);
    address current = payload;
    while (current != address()) {
        if (release_strong(current)) {
            ClauseChildren children = consume_fields(current);
            clause_release_identity(current);
            push_clause(pending,children.second);
            push_clause(pending,children.third);
            current = children.first;
        } else {
            current = address();
        }
        if (current == address()) { current = pop_clause(pending); }
    }
    if (pending.records != address()) { HeapFree(GetProcessHeap(),0,pending.records); }
}

extern "C" address query_facts_read(address owner) on cpu {
    return payload_fields(owner);
}

extern "C" address query_facts_unique(address owner) on cpu {
    let strong = atomic_load(unsafe_position<atomic<u64>>(strong_at(owner)), acquire);
    if (strong != 1u64) { return address(); }
    let identities = atomic_load(unsafe_position<atomic<u64>>(identities_at(owner)), acquire);
    return identities == 1u64 ? payload_fields(owner) : address();
}

extern "C" void query_facts_take(address owner,address output) on cpu {
    let unique = query_facts_unique(owner);
    if (unique == address()) {
        fact_tree_copy(payload_fields(owner), output);
    } else {
        unsafe_position<OrderedTree>(output) = unsafe_position<OrderedTree>(unique);
        unsafe_position<OrderedTree>(unique) = OrderedTree(address(), 0u64, 0u64, 0u64);
    }
    clause_release(owner);
}

address retain_payload(address payload) on cpu {
    clause_retain(payload);
    return payload;
}

address pair_of(StoredClauseKind kind,u32 truth,address left,address right) on cpu {
    return clause_pair(kind,truth,retain_payload(left),retain_payload(right));
}

StoredClause clause_header(address payload) on cpu {
    return unsafe_position<StoredClause>(payload);
}

ClausePair clause_edges(address payload) on cpu {
    return unsafe_position<ClausePair>(payload_fields(payload));
}

address selected_case(address condition,u32 truth) on cpu {
    ClausePair cases=clause_edges(condition);
    return truth==0 ? cases.first : cases.second;
}

bool contains_conjunct(StoredClause source,address payload,address other) on cpu {
    if(source.kind!=StoredClauseKind::Both&&source.kind!=StoredClauseKind::Branch){return false;}
    ClausePair pair=clause_edges(payload);
    address right=source.kind==StoredClauseKind::Branch ? selected_case(pair.second,source.truth) : pair.second;
    return pair.first==other||right==other;
}

address complementary_parent(address left,address right) on cpu {
    StoredClause a=clause_header(left);
    StoredClause b=clause_header(right);
    if(a.kind==StoredClauseKind::Branch&&b.kind==StoredClauseKind::Branch&&a.truth!=b.truth){
        ClausePair x=clause_edges(left);
        ClausePair y=clause_edges(right);
        if(x.first==y.first&&x.second==y.second){return x.first;}
    }
    return address();
}

// The caller transfers this tree. A contradictory tree is released here.
extern "C" address checked_clause_facts(address facts) on cpu {
    if(contradictory_facts(facts)!=0){
        fact_tree_clear(facts);
        return clause_impossible();
    }
    return clause_facts(facts);
}

address unite_facts(address left,address right) on cpu {
    array<FactCursor,2> cursors=array<FactCursor,2>(fact_tree_cursor(left),fact_tree_cursor(right));
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    fact_tree_collect_merge(left,right,address_of(cursors[0]),0,address_of(facts));
    return checked_clause_facts(address_of(facts));
}

extern "C" address combine_clause_both(address left,address right) on cpu {
    StoredClause a=clause_header(left);
    StoredClause b=clause_header(right);
    if(a.kind==StoredClauseKind::Impossible||b.kind==StoredClauseKind::Impossible){return clause_impossible();}
    if(a.kind==StoredClauseKind::Facts&&unsafe_position<OrderedTree>(payload_fields(left)).count==0u64){
        return retain_payload(right);
    }
    if(b.kind==StoredClauseKind::Facts&&unsafe_position<OrderedTree>(payload_fields(right)).count==0u64){
        return retain_payload(left);
    }
    if(a.kind==StoredClauseKind::Facts&&b.kind==StoredClauseKind::Facts){
        return unite_facts(payload_fields(left),payload_fields(right));
    }
    if(left==right||contains_conjunct(a,left,right)){return retain_payload(left);}
    if(contains_conjunct(b,right,left)){return retain_payload(right);}
    return pair_of(StoredClauseKind::Both,0,left,right);
}

extern "C" address combine_clause_either(address left,address right) on cpu {
    address parent=complementary_parent(left,right);
    if(parent!=address()){return retain_payload(parent);}
    StoredClause a=clause_header(left);
    StoredClause b=clause_header(right);
    if(a.kind==StoredClauseKind::Either){
        ClausePair pair=clause_edges(left);
        parent=complementary_parent(pair.second,right);
        if(parent!=address()){return combine_clause_either(pair.first,parent);}
        parent=complementary_parent(pair.first,right);
        if(parent!=address()){return combine_clause_either(parent,pair.second);}
    }
    if(b.kind==StoredClauseKind::Either){
        ClausePair pair=clause_edges(right);
        parent=complementary_parent(left,pair.first);
        if(parent!=address()){return combine_clause_either(parent,pair.second);}
        parent=complementary_parent(left,pair.second);
        if(parent!=address()){return combine_clause_either(pair.first,parent);}
    }
    if(a.kind==StoredClauseKind::Impossible){return retain_payload(right);}
    if(b.kind==StoredClauseKind::Impossible){return retain_payload(left);}
    if(a.kind==StoredClauseKind::Facts&&unsafe_position<OrderedTree>(payload_fields(left)).count==0u64){
        return retain_payload(left);
    }
    if(b.kind==StoredClauseKind::Facts&&unsafe_position<OrderedTree>(payload_fields(right)).count==0u64){
        return retain_payload(right);
    }
    if(a.kind==StoredClauseKind::Facts&&b.kind==StoredClauseKind::Facts){
        address x=payload_fields(left);
        address y=payload_fields(right);
        if(fact_tree_relation(x,y,1)!=0){return retain_payload(left);}
        if(fact_tree_relation(y,x,1)!=0){return retain_payload(right);}
    }
    if(left==right){return retain_payload(left);}
    if(contains_conjunct(a,left,right)){return retain_payload(right);}
    if(contains_conjunct(b,right,left)){return retain_payload(left);}
    if(a.kind==StoredClauseKind::Both&&b.kind==StoredClauseKind::Both){
        ClausePair x=clause_edges(left);
        ClausePair y=clause_edges(right);
        address common=address();
        address first=address();
        address second=address();
        if(x.first==y.first){
            common=x.first;first=x.second;second=y.second;
        }else if(x.first==y.second){
            common=x.first;first=x.second;second=y.first;
        }else if(x.second==y.first){
            common=x.second;first=x.first;second=y.second;
        }else if(x.second==y.second){
            common=x.second;first=x.first;second=y.first;
        }
        if(common!=address()){
            address nested=combine_clause_either(first,second);
            address result=combine_clause_both(common,nested);
            clause_release(nested);
            return result;
        }
    }
    return pair_of(StoredClauseKind::Either,0,left,right);
}

extern "C" u32 clause_possible(address value,cfn<u32,address> query) on cpu
    requires nonzero(query) {
    let node = clause_header(unsafe_position<address>(value));
    if (node.kind == StoredClauseKind::Impossible) { return 0; }
    if (node.kind == StoredClauseKind::Facts) { return 1; }
    return query(value);
}

bool case_possible_on_path(address path,address condition,cfn<u32,address> query) on cpu
    requires nonzero(query) {
    let joined = combine_clause_both(path, condition);
    let possible = clause_possible(address_of(joined), query) != 0;
    clause_release(joined);
    return possible;
}

extern "C" PathTruth condition_truth_in(address value,address path,cfn<u32,address> query) on cpu
    requires nonzero(query) {
    let cases = unsafe_position<ClausePair>(value);
    let premise = unsafe_position<address>(path);
    if (!case_possible_on_path(premise, cases.first, query)) { return PathTruth::True; }
    if (!case_possible_on_path(premise, cases.second, query)) { return PathTruth::False; }
    return PathTruth::Unknown;
}

struct RequiredCacheRoot {
    address source;
    u64 empty_state;
    RequiredResult empty_result;
    OrderedTree environments;
};
struct RequiredRootSlot { u64 key; u64 index_plus_one; };
struct RequiredRootHash { address entries; u64 capacity; };
struct RequiredCacheEntry {
    OrderedTree environment;
    u64 possible;
    RequiredResult result;
};

u64 required_entry_stride() on cpu {
    return size_of<OrderedNode>() + size_of<RequiredCacheEntry>();
}

RequiredResult empty_required_result() on cpu {
    let empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    return RequiredResult(empty, empty);
}

void copy_required_result(address source, address output) on cpu {
    unsafe_position<RequiredResult>(output) = empty_required_result();
    fact_tree_copy(address_of(unsafe_position<RequiredResult>(source).facts),
        address_of(unsafe_position<RequiredResult>(output).facts));
    copy_output_bindings(address_of(unsafe_position<RequiredResult>(source).roots),
        address_of(unsafe_position<RequiredResult>(output).roots));
}

void clear_required_result(address entry) on cpu {
    if (unsafe_position<RequiredCacheEntry>(entry).possible != 0u64) {
        fact_tree_clear(address_of(unsafe_position<RequiredCacheEntry>(entry).result.facts));
        fact_tree_clear(address_of(unsafe_position<RequiredCacheEntry>(entry).result.roots));
    }
}

void clear_empty_required_result(address root) on cpu {
    if (unsafe_position<RequiredCacheRoot>(root).empty_state == 2u64) {
        fact_tree_clear(address_of(unsafe_position<RequiredCacheRoot>(root).empty_result.facts));
        fact_tree_clear(address_of(unsafe_position<RequiredCacheRoot>(root).empty_result.roots));
    }
}

address required_root_hash_slot(RequiredRootHash table,u64 key) on cpu {
    u64 hash = key ^ (key >> 33u64);
    hash = hash * 0xff51afd7ed558ccdu64;
    hash = hash ^ (hash >> 33u64);
    u64 mask = table.capacity - 1u64;
    u64 at = hash & mask;
    while (true) {
        address slot = unsafe_address(address_bits(table.entries) + at * size_of<RequiredRootSlot>());
        RequiredRootSlot val = unsafe_position<RequiredRootSlot>(slot);
        if (val.index_plus_one == 0u64 || val.key == key) { return slot; }
        at = (at + 1u64) & mask;
    }
}

void grow_required_root_hash(address hash_owner) on cpu {
    RequiredRootHash table = unsafe_position<RequiredRootHash>(hash_owner);
    u64 capacity = table.capacity == 0u64 ? 32u64 : table.capacity * 2u64;
    handle heap = GetProcessHeap();
    address entries = HeapAlloc(heap, 8, capacity * size_of<RequiredRootSlot>());
    if (entries == address()) { abort(); }
    RequiredRootHash grown = RequiredRootHash(entries, capacity);
    u64 i = 0u64;
    while (i < table.capacity) {
        RequiredRootSlot item = unsafe_position<RequiredRootSlot>(unsafe_address(address_bits(table.entries) + i * size_of<RequiredRootSlot>()));
        if (item.index_plus_one != 0u64) {
            unsafe_position<RequiredRootSlot>(required_root_hash_slot(grown, item.key)) = item;
        }
        i += 1u64;
    }
    if (table.entries != address()) { HeapFree(heap, 0, table.entries); }
    unsafe_position<RequiredRootHash>(hash_owner) = grown;
}

address required_root_row(address records,u64 zero_based) on cpu {
    return unsafe_address(address_bits(records) + zero_based * size_of<RequiredCacheRoot>());
}

address required_cache_root(address cache,address source,bool insert) on cpu {
    OrderedTree state = unsafe_position<OrderedTree>(cache);
    u64 key = address_bits(source);
    if (state.root == 0u64) {
        if (!insert) { return address(); }
        address h = HeapAlloc(GetProcessHeap(), 8, size_of<RequiredRootHash>());
        if (h == address()) { abort(); }
        state.root = address_bits(h);
        unsafe_position<OrderedTree>(cache).root = state.root;
    }
    address hash_owner = unsafe_address(state.root);
    RequiredRootHash table = unsafe_position<RequiredRootHash>(hash_owner);
    if (!insert) {
        if (table.capacity == 0u64) { return address(); }
        u64 idx = unsafe_position<RequiredRootSlot>(required_root_hash_slot(table, key)).index_plus_one;
        return idx == 0u64 ? address() : required_root_row(state.records, idx - 1u64);
    }
    if (state.count * 2u64 >= table.capacity) {
        grow_required_root_hash(hash_owner);
        table = unsafe_position<RequiredRootHash>(hash_owner);
    }
    address slot = required_root_hash_slot(table, key);
    u64 existing = unsafe_position<RequiredRootSlot>(slot).index_plus_one;
    if (existing != 0u64) { return required_root_row(state.records, existing - 1u64); }

    if (state.count == state.capacity) {
        u64 new_cap = state.capacity == 0u64 ? 16u64 : state.capacity * 2u64;
        handle heap = GetProcessHeap();
        address grown = state.records == address()
            ? HeapAlloc(heap, 0, new_cap * size_of<RequiredCacheRoot>())
            : HeapReAlloc(heap, 0, state.records, new_cap * size_of<RequiredCacheRoot>());
        if (grown == address()) { abort(); }
        state.records = grown;
        state.capacity = new_cap;
        unsafe_position<OrderedTree>(cache).records = grown;
        unsafe_position<OrderedTree>(cache).capacity = new_cap;
    }
    address root = required_root_row(state.records, state.count);
    // The weak reference reserves the identity while the cache owns the entry.
    clause_retain_identity(source);
    unsafe_position<RequiredCacheRoot>(root) = RequiredCacheRoot(source, 0u64, empty_required_result(),
        OrderedTree(address(), 0u64, 0u64, 0u64));
    unsafe_position<OrderedTree>(cache).count = state.count + 1u64;
    unsafe_position<RequiredRootSlot>(slot) = RequiredRootSlot(key, state.count + 1u64);
    return root;
}

RequiredCachePeek required_cache_peek_empty(address cache,address source) on cpu {
    let root = required_cache_root(cache, source, false);
    if (root == address()) { return RequiredCachePeek(RequiredCacheHit::Miss, address()); }
    u64 state = unsafe_position<RequiredCacheRoot>(root).empty_state;
    if (state == 0u64) { return RequiredCachePeek(RequiredCacheHit::Miss, address()); }
    if (state == 3u64) {
        unsafe_position<RequiredCacheRoot>(root).empty_state = 0u64;
        return RequiredCachePeek(RequiredCacheHit::Miss, address());
    }
    if (state == 1u64) { return RequiredCachePeek(RequiredCacheHit::Impossible, address()); }
    return RequiredCachePeek(RequiredCacheHit::Possible,
        address_of(unsafe_position<RequiredCacheRoot>(root).empty_result));
}

void required_cache_mark_possible_empty(address cache,address source) on cpu {
    let root = required_cache_root(cache, source, true);
    if (unsafe_position<RequiredCacheRoot>(root).empty_state == 0u64) {
        unsafe_position<RequiredCacheRoot>(root).empty_state = 3u64;
    }
}

extern "C" RequiredCacheHit required_cache_lookup(address cache,address source,address environment,address output) on cpu {
    let root = required_cache_root(cache, source, false);
    if (root == address()) { return RequiredCacheHit::Miss; }
    if (unsafe_position<OrderedTree>(environment).count == 0u64) {
        u64 state = unsafe_position<RequiredCacheRoot>(root).empty_state;
        if (state == 0u64) { return RequiredCacheHit::Miss; }
        if (state == 1u64) { return RequiredCacheHit::Impossible; }
        if (state == 3u64) {
            return output == address() ? RequiredCacheHit::Possible : RequiredCacheHit::Miss;
        }
        if (output != address()) {
            copy_required_result(address_of(unsafe_position<RequiredCacheRoot>(root).empty_result), output);
        }
        return RequiredCacheHit::Possible;
    }
    let environments = address_of(unsafe_position<RequiredCacheRoot>(root).environments);
    if (unsafe_position<OrderedTree>(environments).count == 0u64) { return RequiredCacheHit::Miss; }
    let entry = ordered_tree_seek(environments, required_entry_stride(), environment, c_function(fact_tree_compare)).entry;
    if (entry == address()) { return RequiredCacheHit::Miss; }
    if (unsafe_position<RequiredCacheEntry>(entry).possible == 0u64) { return RequiredCacheHit::Impossible; }
    if (output != address()) {
        copy_required_result(address_of(unsafe_position<RequiredCacheEntry>(entry).result), output);
    }
    return RequiredCacheHit::Possible;
}

extern "C" void required_cache_store(address cache,address source,address environment,address value,u32 keep) on cpu {
    let root = required_cache_root(cache, source, true);
    if (unsafe_position<OrderedTree>(environment).count == 0u64) {
        clear_empty_required_result(root);
        unsafe_position<RequiredCacheRoot>(root).empty_state = value == address() ? 1u64 : 2u64;
        if (value != address()) {
            let result = address_of(unsafe_position<RequiredCacheRoot>(root).empty_result);
            if (keep != 0) {
                copy_required_result(value, result);
            } else {
                unsafe_position<RequiredResult>(result) = unsafe_position<RequiredResult>(value);
                unsafe_position<RequiredResult>(value) = empty_required_result();
            }
        }
        return;
    }
    let environments = address_of(unsafe_position<RequiredCacheRoot>(root).environments);
    let stride = required_entry_stride();
    let found = ordered_tree_seek(environments, stride, environment, c_function(fact_tree_compare));
    address entry = found.entry;
    if (entry == address()) {
        entry = ordered_tree_insert_slot(environments, stride, found.parent, found.order);
        let key = address_of(unsafe_position<RequiredCacheEntry>(entry).environment);
        unsafe_position<OrderedTree>(key) = OrderedTree(address(), 0u64, 0u64, 0u64);
        fact_tree_copy(environment, key);
    } else {
        clear_required_result(entry);
    }

    unsafe_position<RequiredCacheEntry>(entry).possible = u64(value != address());
    if (value != address()) {
        let result = address_of(unsafe_position<RequiredCacheEntry>(entry).result);
        if (keep != 0) {
            copy_required_result(value, result);
        } else {
            unsafe_position<RequiredResult>(result) = unsafe_position<RequiredResult>(value);
            unsafe_position<RequiredResult>(value) = empty_required_result();
        }
    }
}

extern "C" void required_cache_clear(address cache) on cpu {
    OrderedTree state = unsafe_position<OrderedTree>(cache);
    let entry_stride = required_entry_stride();
    u64 idx = 0u64;
    while (idx < state.count) {
        let root = required_root_row(state.records, idx);
        clear_empty_required_result(root);
        let environments = address_of(unsafe_position<RequiredCacheRoot>(root).environments);
        if (unsafe_position<OrderedTree>(environments).count != 0u64) {
            FactCursor entries = ordered_tree_cursor(environments, entry_stride);
            while (true) {
                let entry = ordered_tree_step(environments, entry_stride, address_of(entries), 0);
                if (entry == address()) { break; }
                fact_tree_clear(address_of(unsafe_position<RequiredCacheEntry>(entry).environment));
                clear_required_result(entry);
            }
        }
        fact_tree_clear(environments);
        clause_release_identity(unsafe_position<RequiredCacheRoot>(root).source);
        idx += 1u64;
    }
    handle heap = GetProcessHeap();
    if (state.records != address()) { HeapFree(heap, 0, state.records); }
    if (state.root != 0u64) {
        address hash_owner = unsafe_address(state.root);
        address entries = unsafe_position<RequiredRootHash>(hash_owner).entries;
        if (entries != address()) { HeapFree(heap, 0, entries); }
        HeapFree(heap, 0, hash_owner);
    }
    unsafe_position<OrderedTree>(cache) = OrderedTree(address(), 0u64, 0u64, 0u64);
}

struct ConjunctionStep { u32 status; OrderedTree facts; };

// Ensure (slot, empty_env) is cached in `cache`, returning its cached RequiredResult pointer or address() if impossible.
address ensure_cached_empty(address cache,address slot,cfn<u32,address,address,address,address> evaluate) on cpu
    requires nonzero(evaluate) {
    let payload=unsafe_position<address>(slot);
    let hit=required_cache_peek_empty(cache,payload);
    if (hit.hit==RequiredCacheHit::Impossible) { return address(); }
    if (hit.hit==RequiredCacheHit::Possible) { return hit.result; }
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    let ok=evaluate(cache,slot,address_of(empty),address());
    if (ok==0) { return address(); }
    let after=required_cache_peek_empty(cache,payload);
    return after.hit==RequiredCacheHit::Possible ? after.result : address();
}

// Merge two fact trees into a new OrderedTree and return Impossible if directly contradictory.
ConjunctionStep merge_conjunction_env(address left,address right) on cpu {
    OrderedTree env=OrderedTree(address(),0u64,0u64,0u64);
    array<FactCursor,2> cursors=array<FactCursor,2>(fact_tree_cursor(left),fact_tree_cursor(right));
    fact_tree_collect_merge(left,right,address_of(cursors[0]),0,address_of(env));
    if (contradictory_facts(address_of(env))!=0) {
        fact_tree_clear(address_of(env));
        return ConjunctionStep(0,OrderedTree(address(),0u64,0u64,0u64));
    }
    return ConjunctionStep(1,env);
}

// Single-shot possibility check for a non-Facts side under a merged environment.
u32 check_side_under_env(address cache,address slot,OrderedTree env,cfn<u32,address,address,address,address> evaluate) on cpu
    requires nonzero(evaluate) {
    OrderedTree local_env=env;
    u32 ok=evaluate(cache,slot,address_of(local_env),address());
    fact_tree_clear(address_of(local_env));
    return ok;
}

// Refine a non-Facts side under a merged environment.
// Returns status: 0=impossible, 1=unchanged (fixed point reached for this side), 2=grew.
ConjunctionStep refine_conjunction_side(address cache,address slot,OrderedTree env,
    cfn<u32,address,address,address,address> evaluate) on cpu requires nonzero(evaluate) {
    OrderedTree local_env=env;
    u64 prev_count=local_env.count;
    RequiredResult out=empty_required_result();
    u32 ok=evaluate(cache,slot,address_of(local_env),address_of(out));
    fact_tree_clear(address_of(local_env));
    fact_tree_clear(address_of(out.roots));
    if (ok==0) {
        fact_tree_clear(address_of(out.facts));
        return ConjunctionStep(0,OrderedTree(address(),0u64,0u64,0u64));
    }
    u32 status=out.facts.count>prev_count ? 2 : 1;
    return ConjunctionStep(status,out.facts);
}

// Alternating fixed-point loop for Both(left, right) when neither side is Facts-only.
// By Bekic's / Tarski's theorem, lfp(X -> close(X U eval(L,X) U eval(R,X))) equals
// alternating lfp(L, X) and lfp(R, X) starting from lfp(L, {}) U lfp(R, {}).
u32 conjunction_refine_loop(address cache,address left_slot,address right_slot,OrderedTree env,bool start_right,
    cfn<u32,address,address,address,address> evaluate) on cpu requires nonzero(evaluate) {
    OrderedTree current=env;
    bool next_right=start_right;
    bool other_fixed=start_right;
    while (true) {
        address target=next_right ? right_slot : left_slot;
        ConjunctionStep step=refine_conjunction_side(cache,target,current,evaluate);
        if (step.status==0) { return 0; }
        current=step.facts;
        if (step.status==1 && other_fixed) {
            fact_tree_clear(address_of(current));
            return 1;
        }
        other_fixed=true;
        next_right=!next_right;
    }
}

// Exact pure-B conjunction decomposition for Both/Branch clauses under empty environment.
// Evaluates and caches children independently under empty env, then resolves their conjunction
// without numbering the full combined Both DAG unless both sides are Facts.
// Returns 0=impossible, 1=possible, 2=fallback to full evaluate.
u32 conjunction_possible(address cache,address left_slot,address right_slot,
    cfn<u32,address,address,address,address> evaluate) on cpu requires nonzero(evaluate) {
    SourceNode ln=clause_source(left_slot);
    SourceNode rn=clause_source(right_slot);
    if (ln.kind==0 || rn.kind==0) { return 0; }
    let left_facts_only=ln.kind==1;
    let right_facts_only=rn.kind==1;
    if (left_facts_only && right_facts_only) { return 2; }

    if (!left_facts_only) {
        let l_res=ensure_cached_empty(cache,left_slot,evaluate);
        if (l_res==address()) { return 0; }
    }
    address r_facts=right_facts_only ? rn.left : address();
    if (!right_facts_only) {
        let r_res=ensure_cached_empty(cache,right_slot,evaluate);
        if (r_res==address()) { return 0; }
        r_facts=address_of(unsafe_position<RequiredResult>(r_res).facts);
    }
    // Re-resolve left_slot after right_slot evaluation in case cache.records reallocated.
    address l_facts=left_facts_only ? ln.left : address();
    if (!left_facts_only) {
        let l_hit=required_cache_peek_empty(cache,unsafe_position<address>(left_slot));
        if (l_hit.hit!=RequiredCacheHit::Possible) { return 0; }
        l_facts=address_of(unsafe_position<RequiredResult>(l_hit.result).facts);
    }

    u64 l_count=unsafe_position<OrderedTree>(l_facts).count;
    u64 r_count=unsafe_position<OrderedTree>(r_facts).count;
    if (left_facts_only && l_count==0u64) { return 1; }
    if (right_facts_only && r_count==0u64) { return 1; }
    if (!left_facts_only && right_facts_only && fact_tree_relation(r_facts,l_facts,1)!=0) { return 1; }
    if (!right_facts_only && left_facts_only && fact_tree_relation(l_facts,r_facts,1)!=0) { return 1; }
    if (!left_facts_only && !right_facts_only && l_count==r_count && fact_tree_relation(l_facts,r_facts,1)!=0) {
        return 1;
    }

    ConjunctionStep merged=merge_conjunction_env(l_facts,r_facts);
    if (merged.status==0) { return 0; }

    // If one side is Facts-only, one single closure of the non-Facts side under (l_facts U r_facts) is exact.
    if (left_facts_only) {
        return check_side_under_env(cache,right_slot,merged.facts,evaluate);
    }
    if (right_facts_only) {
        return check_side_under_env(cache,left_slot,merged.facts,evaluate);
    }

    // Both sides are non-Facts: if merged.count == l_count, merged == l_facts is already a fixed point of left!
    bool start_right=merged.facts.count==l_count;
    return conjunction_refine_loop(cache,left_slot,right_slot,merged.facts,start_right,evaluate);
}

extern "C" u32 clause_possible_conjunction(address cache,address source_slot,address environment,u32 shared,
    cfn<u32,address,address,address,address> evaluate) on cpu requires nonzero(evaluate) {
    if (cache==address()) {
        return evaluate(address(),source_slot,environment,address());
    }
    let payload=unsafe_position<address>(source_slot);
    let cache_self=shared!=0;
    if (cache_self) {
        let hit=required_cache_lookup(cache,payload,environment,address());
        if (hit!=RequiredCacheHit::Miss) {
            return hit==RequiredCacheHit::Possible ? 1 : 0;
        }
    }
    if (unsafe_position<OrderedTree>(environment).count==0u64) {
        SourceNode node=clause_source(source_slot);
        if (node.kind==2 || node.kind==4) {
            address right_slot=node.kind==4 && node.truth==0 ? node.no : node.right;
            let quick=conjunction_possible(cache,node.left,right_slot,evaluate);
            if (quick!=2) {
                if (cache_self) {
                    if (quick==0) {
                        required_cache_store(cache,payload,environment,address(),0);
                    } else {
                        required_cache_mark_possible_empty(cache,payload);
                    }
                }
                return quick;
            }
        }
    }
    return evaluate(cache_self ? cache : address(),source_slot,environment,address());
}

extern "C" address combine_clause_branch(address parent,address condition,u32 truth) on cpu {
    if(clause_header(parent).kind==StoredClauseKind::Impossible||
       clause_header(selected_case(condition,truth)).kind==StoredClauseKind::Impossible){
        return clause_impossible();
    }
    return pair_of(StoredClauseKind::Branch,truth,parent,condition);
}

struct ClauseWalk { OrderedTree pending; OrderedTree visited; };

void push_walk_payload(address pending,address payload) on cpu {
    address slot=ordered_tree_prepare(pending,size_of<address>());
    unsafe_position<address>(slot)=payload;
    unsafe_position<OrderedTree>(pending).count+=1u64;
}

address pop_walk_payload(address pending) on cpu {
    OrderedTree stack=unsafe_position<OrderedTree>(pending);
    u64 slot=stack.count-1u64;
    address row=unsafe_address(address_bits(stack.records)+slot*size_of<address>());
    unsafe_position<OrderedTree>(pending).count=slot;
    return unsafe_position<address>(row);
}

struct ClauseVisitKey { OrderedNode node; address payload; };
struct ClauseVisitSearch { u64 index; u64 parent; i32 order; };

address visit_key(OrderedTree tree,u64 index) on cpu {
    return unsafe_address(address_bits(tree.records)+(index-1u64)*size_of<ClauseVisitKey>());
}

ClauseVisitSearch find_clause(OrderedTree visited,address payload) on cpu {
    u64 index=visited.root;
    ClauseVisitSearch result=ClauseVisitSearch(0u64,0u64,i32(0));
    while(index!=0u64){
        ClauseVisitKey row=unsafe_position<ClauseVisitKey>(visit_key(visited,index));
        if(row.payload==payload){result.index=index;return result;}
        bool before=address_bits(payload)<address_bits(row.payload);
        result.parent=index;
        result.order=before ? -i32(1) : i32(1);
        index=before ? row.node.left : row.node.right;
    }
    return result;
}

void visit_clause(address visited,address payload,ClauseVisitSearch found) on cpu {
    address entry=ordered_tree_prepare(visited,size_of<ClauseVisitKey>());
    unsafe_position<ClauseVisitKey>(entry).payload=payload;
    ordered_tree_publish(visited,size_of<ClauseVisitKey>(),found.parent,found.order);
}

extern "C" void clause_walk_drop(address owner) on cpu {
    fact_tree_clear(address_of(unsafe_position<ClauseWalk>(owner).pending));
    fact_tree_clear(address_of(unsafe_position<ClauseWalk>(owner).visited));
}

extern "C" void clause_fact_walk_start(address owner,address context,cfn<address,address> next) on cpu
    requires nonzero(next) {
    address pending=address_of(unsafe_position<ClauseWalk>(owner).pending);
    while(true){
        address root=next(context);
        if(root==address()){break;}
        push_walk_payload(pending,root);
    }
    OrderedTree stack=unsafe_position<OrderedTree>(pending);
    u64 first=0u64;
    u64 limit=stack.count;
    while(first<limit){
        limit-=1u64;
        if(first==limit){break;}
        address left=unsafe_address(address_bits(stack.records)+first*size_of<address>());
        address right=unsafe_address(address_bits(stack.records)+limit*size_of<address>());
        address payload=unsafe_position<address>(left);
        unsafe_position<address>(left)=unsafe_position<address>(right);
        unsafe_position<address>(right)=payload;
        first+=1u64;
    }
}

extern "C" address clause_fact_walk_next(address owner) on cpu {
    address pending=address_of(unsafe_position<ClauseWalk>(owner).pending);
    address visited=address_of(unsafe_position<ClauseWalk>(owner).visited);
    while(unsafe_position<OrderedTree>(pending).count!=0u64){
        address payload=pop_walk_payload(pending);
        ClauseVisitSearch found=find_clause(unsafe_position<OrderedTree>(visited),payload);
        if(found.index!=0u64){continue;}
        visit_clause(visited,payload,found);
        StoredClause node=clause_header(payload);
        if(node.kind==StoredClauseKind::Facts){return payload_fields(payload);}
        if(node.kind==StoredClauseKind::Impossible){continue;}
        ClausePair edges=clause_edges(payload);
        address right=node.kind==StoredClauseKind::Branch ? selected_case(edges.second,node.truth) : edges.second;
        push_walk_payload(pending,right);
        push_walk_payload(pending,edges.first);
    }
    return address();
}

extern "C" u32 clause_input_identities(address owner,address context,u32 nested_domains,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept) {
    while(true){
        address facts=clause_fact_walk_next(owner);
        if(facts==address()){return 0;}
        FactCursor cursor=fact_tree_cursor(facts);
        while(true){
            address fact=fact_tree_next(facts,address_of(cursor),0);
            if(fact==address()){break;}
            if(visit_fact_identities(fact,context,nested_domains,accept)!=0){return 1;}
        }
    }
}

struct PostorderFrame { address source; u32 expanded; };

address stack_slot(address records,u64 index,u64 stride) on cpu {
    return unsafe_address(address_bits(records)+index*stride);
}

extern "C" void grow_traversal_stack(inout TraversalStack stack,u64 stride) on cpu
    requires nonzero(stride) {
    u64 limit=9223372036854775807u64/stride;
    if(stack.length==limit){abort();}
    u64 capacity=stack.capacity==0u64?4u64:stack.length+min(stack.length,limit-stack.length);
    address records=stack.capacity==0u64
        ? HeapAlloc(GetProcessHeap(),0,capacity*stride)
        : HeapReAlloc(GetProcessHeap(),0,stack.records,capacity*stride);
    if(records==address()){abort();}
    stack.records=records;
    stack.capacity=capacity;
}

void push_postorder_frame(inout TraversalStack stack,PostorderFrame frame) on cpu {
    u64 stride=size_of<PostorderFrame>();
    if(stack.length==stack.capacity){grow_traversal_stack(stack,stride);}
    unsafe_position<PostorderFrame>(stack_slot(stack.records,stack.length,stride))=frame;
    stack.length+=1u64;
}

extern "C" void clause_postorder_push(inout TraversalStack stack,address root) on cpu {
    push_postorder_frame(stack,PostorderFrame(root,0));
}

extern "C" void clause_postorder_start(inout TraversalStack stack,address context,cfn<address,address> next) on cpu
    requires nonzero(next) {
    address root=next(context);
    while(root!=address()){
        clause_postorder_push(stack,root);
        root=next(context);
    }
    u64 left=0u64;
    u64 right=stack.length;
    while(left<right){
        right-=1u64;
        if(left==right){break;}
        address first=stack_slot(stack.records,left,size_of<PostorderFrame>());
        address last=stack_slot(stack.records,right,size_of<PostorderFrame>());
        PostorderFrame saved=unsafe_position<PostorderFrame>(first);
        unsafe_position<PostorderFrame>(first)=unsafe_position<PostorderFrame>(last);
        unsafe_position<PostorderFrame>(last)=saved;
        left+=1u64;
    }
}

extern "C" address clause_postorder_next(inout TraversalStack stack,address context,
    cfn<u32,address,address> completed) on cpu requires nonzero(completed) {
    while(stack.length!=0u64){
        stack.length-=1u64;
        PostorderFrame frame=unsafe_position<PostorderFrame>(stack_slot(stack.records,stack.length,size_of<PostorderFrame>()));
        // Descendants finish before this frame and cannot visit their ancestor.
        if(frame.expanded!=0){return frame.source;}
        if(completed(context,frame.source)!=0){continue;}
        SourceNode source=clause_source(frame.source);
        if(source.kind<2){return frame.source;}
        address right=source.kind==4&&source.truth==0 ? source.no : source.right;
        push_postorder_frame(stack,PostorderFrame(frame.source,1));
        clause_postorder_push(stack,right);
        clause_postorder_push(stack,source.left);
    }
    return address();
}

address traversal_append(inout TraversalStack stack,u64 stride) on cpu requires nonzero(stride) {
    if(stack.length==stack.capacity){grow_traversal_stack(stack,stride);}
    let slot=stack_slot(stack.records,stack.length,stride);
    stack.length+=1u64;
    return slot;
}

address traversal_pop(inout TraversalStack stack,u64 stride) on cpu {
    stack.length-=1u64;
    return stack_slot(stack.records,stack.length,stride);
}

extern "C" void traversal_stack_drop(inout TraversalStack stack) on cpu {
    address records=stack.records;
    if(records!=address()){HeapFree(GetProcessHeap(),0,records);}
}

address condition_slot_at(address owner,usize index) on cpu {
    return unsafe_address(address_bits(unsafe_position<OrderedTree>(owner).records)+index*size_of<address>());
}

extern "C" address condition_slots_take(address owner,usize index) on cpu {
    address slot=condition_slot_at(owner,index);
    address previous=unsafe_position<address>(slot);
    unsafe_position<address>(slot)=address();
    return previous;
}

void release_condition_slot(address owner,usize index) on cpu {
    address previous=condition_slots_take(owner,index);
    if(previous!=address()){clause_release(previous);}
}

extern "C" void condition_slots_push(address owner,address payload) on cpu {
    address slot=ordered_tree_prepare(owner,size_of<address>());
    unsafe_position<address>(slot)=payload;
    unsafe_position<OrderedTree>(owner).count+=1u64;
}

extern "C" void condition_slots_resize(address owner,usize width) on cpu {
    while(unsafe_position<OrderedTree>(owner).count>width){
        unsafe_position<OrderedTree>(owner).count-=1u64;
        release_condition_slot(owner,unsafe_position<OrderedTree>(owner).count);
    }
    while(unsafe_position<OrderedTree>(owner).count<width){
        condition_slots_push(owner,address());
    }
}

extern "C" void condition_slots_clear(address owner) on cpu {
    condition_slots_resize(owner,0u64);
    fact_tree_clear(owner);
}

extern "C" void condition_slots_copy(address original,address result) on cpu {
    ordered_tree_copy(original,result,size_of<address>());
    usize index=0u64;
    while(index<unsafe_position<OrderedTree>(result).count){
        address payload=unsafe_position<address>(condition_slot_at(result,index));
        if(payload!=address()){clause_retain(payload);}
        index+=1u64;
    }
}

extern "C" void condition_slots_set(address owner,usize index,address payload) on cpu {
    release_condition_slot(owner,index);
    unsafe_position<address>(condition_slot_at(owner,index))=payload;
}

extern "C" void condition_slots_replace_field(address output,usize index,address original,usize source) on cpu {
    address payload=address();
    if(original!=address() && source<unsafe_position<OrderedTree>(original).count){
        payload=unsafe_position<address>(condition_slot_at(original,source));
        if(payload!=address()){clause_retain(payload);}
    }
    condition_slots_set(output,index,payload);
}

extern "C" void condition_slots_move_field(address output,usize index,address original,usize source) on cpu {
    address payload=address();
    if(source<unsafe_position<OrderedTree>(original).count){payload=condition_slots_take(original,source);}
    condition_slots_set(output,index,payload);
}
