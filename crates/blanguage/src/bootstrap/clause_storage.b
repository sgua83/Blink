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

struct ClausePairEntry {
    u64 kind;
    u64 first;
    u64 second;
    u64 value;
};
struct ClausePairTable {
    address entries;
    u64 count;
    u64 capacity;
};
struct RequiredCacheTables {
    HashTable pointers;
    ClausePairTable pairs;
    TraversalStack aliases;
};
struct ClauseResolveFrame {
    address node;
    u64 left_id;
    u32 stage;
    u32 pad;
};

u64 clause_pair_hash(u64 kind,u64 first,u64 second) on cpu {
    u64 h = first * 0x9e3779b97f4a7c15u64 ^ (second * 0xbf58476d1ce4e5b9u64) ^ (kind * 0x94d049bb133111ebu64);
    h = (h ^ (h >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    h = (h ^ (h >> 27u64)) * 0x94d049bb133111ebu64;
    return h ^ (h >> 31u64);
}

address clause_pair_slot(address entries,u64 index) on cpu {
    return unsafe_address(address_bits(entries) + index * size_of<ClausePairEntry>());
}

u64 clause_pair_find(address table,u64 kind,u64 first,u64 second) on cpu {
    ClausePairTable t = unsafe_position<ClausePairTable>(table);
    if (t.capacity == 0u64) { return 0u64; }
    u64 mask = t.capacity - 1u64;
    u64 slot = clause_pair_hash(kind, first, second) & mask;
    while (true) {
        ClausePairEntry e = unsafe_position<ClausePairEntry>(clause_pair_slot(t.entries, slot));
        if (e.kind == 0u64) { return 0u64; }
        if (e.kind == kind && e.first == first && e.second == second) { return e.value; }
        slot = (slot + 1u64) & mask;
    }
}

void clause_pair_grow(address table) on cpu {
    ClausePairTable old = unsafe_position<ClausePairTable>(table);
    u64 new_cap = old.capacity == 0u64 ? 64u64 : old.capacity * 2u64;
    handle heap = GetProcessHeap();
    address entries = HeapAlloc(heap, 8, new_cap * size_of<ClausePairEntry>());
    if (entries == address()) { abort(); }
    u64 mask = new_cap - 1u64;
    u64 idx = 0u64;
    while (idx < old.capacity) {
        ClausePairEntry e = unsafe_position<ClausePairEntry>(clause_pair_slot(old.entries, idx));
        if (e.kind != 0u64) {
            u64 slot = clause_pair_hash(e.kind, e.first, e.second) & mask;
            while (unsafe_position<ClausePairEntry>(clause_pair_slot(entries, slot)).kind != 0u64) {
                slot = (slot + 1u64) & mask;
            }
            unsafe_position<ClausePairEntry>(clause_pair_slot(entries, slot)) = e;
        }
        idx += 1u64;
    }
    if (old.entries != address()) { HeapFree(heap, 0, old.entries); }
    unsafe_position<ClausePairTable>(table).entries = entries;
    unsafe_position<ClausePairTable>(table).capacity = new_cap;
}

void clause_pair_bind(address table,u64 kind,u64 first,u64 second,u64 value) on cpu {
    ClausePairTable t = unsafe_position<ClausePairTable>(table);
    if (t.capacity == 0u64 || (t.count + 1u64) * 10u64 >= t.capacity * 7u64) {
        clause_pair_grow(table);
        t = unsafe_position<ClausePairTable>(table);
    }
    u64 mask = t.capacity - 1u64;
    u64 slot = clause_pair_hash(kind, first, second) & mask;
    while (true) {
        address p = clause_pair_slot(t.entries, slot);
        ClausePairEntry e = unsafe_position<ClausePairEntry>(p);
        if (e.kind == 0u64) {
            unsafe_position<ClausePairEntry>(p) = ClausePairEntry(kind, first, second, value);
            unsafe_position<ClausePairTable>(table).count = t.count + 1u64;
            return;
        }
        if (e.kind == kind && e.first == first && e.second == second) {
            unsafe_position<ClausePairEntry>(p).value = value;
            return;
        }
        slot = (slot + 1u64) & mask;
    }
}

address required_root_row(address records,u64 zero_based) on cpu {
    return unsafe_address(address_bits(records) + zero_based * size_of<RequiredCacheRoot>());
}

u64 required_cache_alloc_root(address cache,address pointers,address source) on cpu {
    OrderedTree state = unsafe_position<OrderedTree>(cache);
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
    u64 id = state.count + 1u64;
    unsafe_position<OrderedTree>(cache).count = id;
    hash_table_bind(pointers, address_bits(source), id);
    return id;
}

address resolve_frame_slot(address frames,u64 index) on cpu {
    return unsafe_address(address_bits(frames) + index * size_of<ClauseResolveFrame>());
}

u64 required_cache_resolve_deep(address cache,address tables,address source,bool insert) on cpu {
    address pointers = address_of(unsafe_position<RequiredCacheTables>(tables).pointers);
    address pairs = address_of(unsafe_position<RequiredCacheTables>(tables).pairs);
    handle heap = GetProcessHeap();
    u64 cap = 32u64;
    address stack = HeapAlloc(heap, 0, cap * size_of<ClauseResolveFrame>());
    if (stack == address()) { abort(); }
    HashTable local_seen = HashTable(address(), 0u64, 0u64);
    address seen = address_of(local_seen);
    unsafe_position<ClauseResolveFrame>(resolve_frame_slot(stack, 0u64)) = ClauseResolveFrame(source, 0u64, 0, 0);
    u64 depth = 1u64;
    u64 result = 0u64;
    while (depth != 0u64) {
        address top = resolve_frame_slot(stack, depth - 1u64);
        ClauseResolveFrame f = unsafe_position<ClauseResolveFrame>(top);
        if (f.stage == 0) {
            u64 key = address_bits(f.node);
            u64 id = hash_table_find(pointers, key);
            if (id == 0u64 && local_seen.capacity != 0u64) { id = hash_table_find(seen, key); }
            if (id != 0u64) {
                result = id;
                depth -= 1u64;
                continue;
            }
            StoredClause hdr = clause_header(f.node);
            if (hdr.kind != StoredClauseKind::Both && hdr.kind != StoredClauseKind::Either) {
                if (!insert) { result = 0u64; break; }
                result = required_cache_alloc_root(cache, pointers, f.node);
                depth -= 1u64;
                continue;
            }
            unsafe_position<ClauseResolveFrame>(top).stage = 1;
            ClausePair children = clause_edges(f.node);
            if (depth == cap) {
                cap *= 2u64;
                stack = HeapReAlloc(heap, 0, stack, cap * size_of<ClauseResolveFrame>());
                if (stack == address()) { abort(); }
            }
            unsafe_position<ClauseResolveFrame>(resolve_frame_slot(stack, depth)) = ClauseResolveFrame(children.first, 0u64, 0, 0);
            depth += 1u64;
        } else if (f.stage == 1) {
            if (result == 0u64) { break; }
            unsafe_position<ClauseResolveFrame>(top).left_id = result;
            unsafe_position<ClauseResolveFrame>(top).stage = 2;
            ClausePair children = clause_edges(f.node);
            if (depth == cap) {
                cap *= 2u64;
                stack = HeapReAlloc(heap, 0, stack, cap * size_of<ClauseResolveFrame>());
                if (stack == address()) { abort(); }
            }
            unsafe_position<ClauseResolveFrame>(resolve_frame_slot(stack, depth)) = ClauseResolveFrame(children.second, 0u64, 0, 0);
            depth += 1u64;
        } else {
            if (result == 0u64) { break; }
            u64 id_a = f.left_id;
            u64 id_b = result;
            u64 resolved = id_a;
            if (id_a != id_b) {
                u64 lo = id_a < id_b ? id_a : id_b;
                u64 hi = id_a < id_b ? id_b : id_a;
                u64 kind = u64(u32(clause_header(f.node).kind));
                resolved = clause_pair_find(pairs, kind, lo, hi);
                if (resolved == 0u64) {
                    if (!insert) { result = 0u64; break; }
                    resolved = required_cache_alloc_root(cache, pointers, f.node);
                    clause_pair_bind(pairs, kind, lo, hi, resolved);
                } else if (f.node != source) {
                    clause_retain_identity(f.node);
                    address aslot = traversal_append(unsafe_position<RequiredCacheTables>(tables).aliases, size_of<address>());
                    unsafe_position<address>(aslot) = f.node;
                    hash_table_bind(pointers, address_bits(f.node), resolved);
                } else {
                    hash_table_bind(seen, address_bits(f.node), resolved);
                }
            } else if (f.node != source) {
                clause_retain_identity(f.node);
                address aslot = traversal_append(unsafe_position<RequiredCacheTables>(tables).aliases, size_of<address>());
                unsafe_position<address>(aslot) = f.node;
                hash_table_bind(pointers, address_bits(f.node), resolved);
            } else {
                hash_table_bind(seen, address_bits(f.node), resolved);
            }
            result = resolved;
            depth -= 1u64;
        }
    }
    hash_table_drop(seen);
    HeapFree(heap, 0, stack);
    return result;
}

address required_cache_root(address cache,address source,bool insert) on cpu {
    OrderedTree state = unsafe_position<OrderedTree>(cache);
    if (state.root == 0u64) {
        if (!insert) { return address(); }
        address t = HeapAlloc(GetProcessHeap(), 8, size_of<RequiredCacheTables>());
        if (t == address()) { abort(); }
        state.root = address_bits(t);
        unsafe_position<OrderedTree>(cache).root = state.root;
    }
    address tables = unsafe_address(state.root);
    address pointers = address_of(unsafe_position<RequiredCacheTables>(tables).pointers);
    u64 existing = hash_table_find(pointers, address_bits(source));
    if (existing != 0u64) { return required_root_row(state.records, existing - 1u64); }

    StoredClause hdr = clause_header(source);
    if (hdr.kind != StoredClauseKind::Both && hdr.kind != StoredClauseKind::Either) {
        if (!insert) { return address(); }
        u64 id = required_cache_alloc_root(cache, pointers, source);
        return required_root_row(unsafe_position<OrderedTree>(cache).records, id - 1u64);
    }

    // Fast path for 1-level Both/Either over already-registered children (zero heap allocation).
    ClausePair children = clause_edges(source);
    u64 id_a = hash_table_find(pointers, address_bits(children.first));
    u64 id_b = hash_table_find(pointers, address_bits(children.second));
    u64 resolved = 0u64;
    if (id_a != 0u64 && id_b != 0u64) {
        if (id_a == id_b) {
            resolved = id_a;
        } else {
            u64 lo = id_a < id_b ? id_a : id_b;
            u64 hi = id_a < id_b ? id_b : id_a;
            address pairs = address_of(unsafe_position<RequiredCacheTables>(tables).pairs);
            resolved = clause_pair_find(pairs, u64(u32(hdr.kind)), lo, hi);
            if (resolved == 0u64 && insert) {
                resolved = required_cache_alloc_root(cache, pointers, source);
                clause_pair_bind(pairs, u64(u32(hdr.kind)), lo, hi, resolved);
            }
        }
    } else {
        resolved = required_cache_resolve_deep(cache, tables, source, insert);
    }
    if (resolved == 0u64) { return address(); }
    return required_root_row(unsafe_position<OrderedTree>(cache).records, resolved - 1u64);
}

extern "C" RequiredCacheHit required_cache_lookup(address cache,address source,address environment,address output) on cpu {
    let root = required_cache_root(cache, source, false);
    if (root == address()) { return RequiredCacheHit::Miss; }
    if (unsafe_position<OrderedTree>(environment).count == 0u64) {
        u64 state = unsafe_position<RequiredCacheRoot>(root).empty_state;
        if (state == 0u64) { return RequiredCacheHit::Miss; }
        if (state == 1u64) { return RequiredCacheHit::Impossible; }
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
        address tables = unsafe_address(state.root);
        TraversalStack aliases = unsafe_position<RequiredCacheTables>(tables).aliases;
        u64 ai = 0u64;
        while (ai < aliases.length) {
            clause_release_identity(unsafe_position<address>(stack_slot(aliases.records, ai, size_of<address>())));
            ai += 1u64;
        }
        traversal_stack_drop(unsafe_position<RequiredCacheTables>(tables).aliases);
        hash_table_drop(address_of(unsafe_position<RequiredCacheTables>(tables).pointers));
        address pair_entries = unsafe_position<RequiredCacheTables>(tables).pairs.entries;
        if (pair_entries != address()) { HeapFree(heap, 0, pair_entries); }
        HeapFree(heap, 0, tables);
    }
    unsafe_position<OrderedTree>(cache) = OrderedTree(address(), 0u64, 0u64, 0u64);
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
