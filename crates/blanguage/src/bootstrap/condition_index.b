module bootstrap.condition_index;
import blink.windows.native_rows;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.proof_facts;

address graph_slot(address records,u64 stride,u64 index) on cpu {
    return unsafe_address(address_bits(records)+(index-1u64)*stride);
}

i32 ordered_word(u64 left,u64 right) on cpu {
    return left==right?i32(0):(left<right?-i32(1):i32(1));
}

u64 mix_word(u64 x) on cpu {
    u64 h = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    h = (h ^ (h >> 27u64)) * 0x94d049bb133111ebu64;
    return h ^ (h >> 31u64);
}

u64 hash_identity_key(address id) on cpu {
    u32 tag = unsafe_position<u32>(id);
    u64 b = address_bits(id);
    if (tag == 0) {
        u64 x = unsafe_position<u64>(unsafe_address(b + 8u64));
        u64 h = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
        h = (h ^ (h >> 27u64)) * 0x94d049bb133111ebu64;
        return h ^ (h >> 31u64);
    }
    if (tag == u32(IdentityKind::TileLength)) { return mix_word(u64(tag)); }
    if (tag == u32(IdentityKind::TaskWorkCompletion)) {
        u64 w0 = u64(unsafe_position<u32>(unsafe_address(b + 4u64)));
        u64 w1 = u64(unsafe_position<u32>(unsafe_address(b + 8u64)));
        return mix_word(u64(tag) ^ (w0 << 16u64) ^ (w1 << 40u64));
    }
    u64 count = tag <= 16 ? ((0x159AD9685u64 >> (u64(tag) * 2u64)) & 3u64) : 1u64;
    u64 h = mix_word(u64(tag) ^ unsafe_position<u64>(unsafe_address(b + 8u64)));
    if (count >= 2u64) {
        h = mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 16u64)));
        if (count >= 3u64) {
            h = mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 24u64)));
        }
    }
    return h;
}

u64 hash_operand_key(address op) on cpu {
    u32 kind = unsafe_position<u32>(op);
    u64 b = address_bits(op);
    if (kind == 0) {
        u32 tag = unsafe_position<u32>(unsafe_address(b + 8u64));
        if (tag == 0) {
            u64 x = unsafe_position<u64>(unsafe_address(b + 16u64));
            u64 h = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
            return h ^ (h >> 31u64);
        }
        return hash_identity_key(unsafe_address(b + 8u64));
    }
    u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 4u64)));
    u64 bits = unsafe_position<u64>(unsafe_address(b + 8u64));
    u64 h = (1u64 ^ (sc << 8u64) ^ bits) * 0xbf58476d1ce4e5b9u64;
    return h ^ (h >> 31u64);
}

u64 hash_domain_key(address dom) on cpu {
    u32 a = unsafe_position<u32>(dom);
    u64 b = address_bits(dom);
    address first = unsafe_address(b + 8u64);
    if (a == u32(DomainKind::Data) || a == u32(DomainKind::DataLength)) {
        return mix_word(u64(a) ^ unsafe_position<u64>(first));
    }
    if (a == u32(DomainKind::Fixed)) {
        return mix_word(u64(a) ^ (u64(unsafe_position<u32>(unsafe_address(b + 4u64))) << 16u64));
    }
    if (a == u32(DomainKind::Tile) || a == u32(DomainKind::TileLength)) {
        return mix_word(u64(a));
    }
    if (a == u32(DomainKind::KnownBits)) {
        u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 4u64)));
        u64 m = unsafe_position<u64>(first);
        u64 v = unsafe_position<u64>(unsafe_address(b + 16u64));
        return mix_word(u64(a) ^ (sc << 8u64) ^ mix_word(m) ^ mix_word(v ^ 0x9e3779b97f4a7c15u64));
    }
    if (a == u32(DomainKind::Computed)) {
        u32 ek = unsafe_position<u32>(first);
        if (ek == 0) {
            u64 op = u64(unsafe_position<u8>(unsafe_address(b + 12u64)));
            u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 13u64)));
            u64 l = hash_operand_key(unsafe_address(b + 16u64));
            u64 r = hash_operand_key(unsafe_address(b + 56u64));
            return mix_word(u64(a) ^ (op << 8u64) ^ (sc << 16u64) ^ l ^ mix_word(r ^ 0x517cc1b727220a95u64));
        }
        u32 sk = unsafe_position<u32>(unsafe_address(b + 16u64));
        if (sk != 1) {
            return mix_word(u64(a) ^ (u64(ek) << 8u64) ^ (u64(sk) << 16u64) ^ hash_operand_key(unsafe_address(b + 24u64)));
        }
        u64 h = mix_word(u64(a) ^ (u64(ek) << 8u64) ^ hash_identity_key(unsafe_address(b + 24u64)));
        return mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 64u64)) ^ mix_word(unsafe_position<u64>(unsafe_address(b + 80u64))));
    }
    if (a == u32(DomainKind::Floating)) {
        u64 h = mix_word(u64(a) ^ hash_identity_key(first));
        h = mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 40u64)) ^ unsafe_position<u64>(unsafe_address(b + 48u64)));
        return mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 56u64)) ^ unsafe_position<u64>(unsafe_address(b + 64u64)));
    }
    if (a == u32(DomainKind::View) || a == u32(DomainKind::ViewLength)) {
        u64 h = mix_word(u64(a) ^ hash_identity_key(first));
        h = mix_word(h ^ hash_identity_key(unsafe_address(b + 40u64)));
        return mix_word(h ^ hash_identity_key(unsafe_address(b + 72u64)));
    }
    if (a == u32(DomainKind::Sum) || a == u32(DomainKind::Shifted)) {
        u64 h = mix_word(u64(a) ^ hash_identity_key(first));
        h = mix_word(h ^ hash_identity_key(unsafe_address(b + 40u64)));
        if (a == u32(DomainKind::Shifted)) {
            h = mix_word(h ^ u64(unsafe_position<u32>(unsafe_address(b + 72u64))));
        }
        return h;
    }
    u64 h = mix_word(u64(a) ^ hash_identity_key(first));
    if (a == u32(DomainKind::Upper) || a == u32(DomainKind::Lower) || a == u32(DomainKind::Offset) || a == u32(DomainKind::CommonRange)) {
        h = mix_word(h ^ u64(unsafe_position<u32>(unsafe_address(b + 40u64))));
    }
    return h;
}

u64 hash_fact_key(address key) on cpu {
    u32 kind = unsafe_position<u32>(key);
    u64 b = address_bits(key);
    if (kind == u32(FactKind::Predicate)) {
        u64 op = u64(unsafe_position<u8>(unsafe_address(b + 8u64)));
        u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 9u64)));
        u64 fl = u64(unsafe_position<u8>(unsafe_address(b + 96u64)));
        u64 l = hash_operand_key(unsafe_address(b + 16u64));
        u64 r = hash_operand_key(unsafe_address(b + 56u64));
        u64 v = u64(kind) ^ (op << 8u64) ^ (sc << 16u64) ^ (fl << 24u64) ^ l ^ ((r ^ 0x517cc1b727220a95u64) * 0xbf58476d1ce4e5b9u64);
        v = (v ^ (v >> 30u64)) * 0xbf58476d1ce4e5b9u64;
        return v ^ (v >> 31u64);
    }
    u32 id_tag = unsafe_position<u32>(unsafe_address(b + 8u64));
    u64 id_h = id_tag == 0
        ? unsafe_position<u64>(unsafe_address(b + 16u64)) * 0xbf58476d1ce4e5b9u64
        : hash_identity_key(unsafe_address(b + 8u64));
    u64 h = (u64(kind) ^ id_h);
    h = (h ^ (h >> 30u64)) * 0x94d049bb133111ebu64;
    if (kind == u32(FactKind::Minimum) || kind == u32(FactKind::Maximum)) {
        u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 40u64)));
        u64 val = unsafe_position<u64>(unsafe_address(b + 48u64));
        u64 x = h ^ (sc << 56u64) ^ val;
        x = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
        return x ^ (x >> 31u64);
    }
    if (kind == u32(FactKind::Equal) || kind == u32(FactKind::NotEqual) || kind == u32(FactKind::Below)) {
        u32 id2_tag = unsafe_position<u32>(unsafe_address(b + 40u64));
        u64 id2_h = id2_tag == 0
            ? unsafe_position<u64>(unsafe_address(b + 48u64)) * 0xbf58476d1ce4e5b9u64
            : hash_identity_key(unsafe_address(b + 40u64));
        u64 x = (h ^ id2_h) * 0xbf58476d1ce4e5b9u64;
        if (kind == u32(FactKind::Below)) {
            u64 fl = u64(unsafe_position<u8>(unsafe_address(b + 72u64)));
            u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 73u64)));
            x = (x ^ fl ^ (sc << 8u64)) * 0x94d049bb133111ebu64;
        }
        return x ^ (x >> 31u64);
    }
    if (kind == u32(FactKind::Index) || kind == u32(FactKind::Outside)) {
        u64 x = (h ^ hash_domain_key(unsafe_address(b + 40u64))) * 0xbf58476d1ce4e5b9u64;
        return x ^ (x >> 31u64);
    }
    if (kind == u32(FactKind::Boolean)) {
        u64 x = (h ^ u64(unsafe_position<u8>(unsafe_address(b + 40u64)))) * 0xbf58476d1ce4e5b9u64;
        return x ^ (x >> 31u64);
    }
    return h ^ (h >> 31u64);
}

u64 hash_condition_shape(NodeFields shape) on cpu {
    if (shape.kind == NodeKind::Impossible) { return 0x9e3779b97f4a7c15u64; }
    if (shape.kind == NodeKind::Facts) {
        OrderedTree tree = unsafe_position<OrderedTree>(shape.facts);
        u64 count = tree.count;
        if (count == 0u64) { return 0x517cc1b727220a95u64; }
        u64 base = address_bits(tree.records) + size_of<OrderedNode>();
        if (count == 1u64) {
            u64 kh = hash_fact_key(unsafe_address(base));
            u64 h = (0x517cc1b727220a95u64 ^ kh) * 0xbf58476d1ce4e5b9u64;
            return h ^ (h >> 31u64);
        }
        u64 stride = size_of<OrderedNode>() + size_of<FactKey>();
        u64 sum = 0u64;
        u64 x = 0u64;
        u64 i = 0u64;
        while (i < count) {
            u64 kh = hash_fact_key(unsafe_address(base + i * stride));
            sum += kh;
            x ^= kh;
            i += 1u64;
        }
        u64 h = (0x517cc1b727220a95u64 ^ count ^ sum ^ (x * 0x9e3779b97f4a7c15u64)) * 0xbf58476d1ce4e5b9u64;
        return h ^ (h >> 31u64);
    }
    u64 h = u64(u32(shape.kind)) ^ (shape.first * 0x9e3779b97f4a7c15u64) ^ (shape.second * 0xbf58476d1ce4e5b9u64);
    h = (h ^ (h >> 30u64)) * 0x94d049bb133111ebu64;
    return h ^ (h >> 31u64);
}

bool shape_equal(NodeFields left,NodeFields right) on cpu {
    if (left.kind != right.kind) { return false; }
    if (left.kind == NodeKind::Impossible) { return true; }
    if (left.kind == NodeKind::Facts) {
        if (left.facts == right.facts) { return true; }
        if (unsafe_position<OrderedTree>(left.facts).count != unsafe_position<OrderedTree>(right.facts).count) {
            return false;
        }
        return fact_tree_compare(left.facts, right.facts) == i32(0);
    }
    return left.first == right.first && left.second == right.second;
}

u64 intern_condition_shape(address nodes_address,address order_address,NodeFields shape) on cpu {
    HashTable table = unsafe_position<HashTable>(order_address);
    if (table.count * 2u64 >= table.capacity) {
        hash_table_grow(order_address, true);
        table = unsafe_position<HashTable>(order_address);
    }
    address nodes = unsafe_position<OrderedTree>(nodes_address).records;
    u64 h = hash_condition_shape(shape);
    u64 mask = table.capacity - 1u64;
    u64 at = h & mask;
    while (true) {
        address slot_addr = unsafe_address(address_bits(table.entries) + at * size_of<HashSlot>());
        HashSlot slot = unsafe_position<HashSlot>(slot_addr);
        if (slot.value == 0u64) {
            u64 next_idx = unsafe_position<OrderedTree>(nodes_address).count;
            address fresh = ordered_tree_prepare(nodes_address, size_of<NodeFields>());
            unsafe_position<NodeFields>(fresh) = shape;
            unsafe_position<OrderedTree>(nodes_address).count = next_idx + 1u64;
            unsafe_position<HashSlot>(slot_addr) = HashSlot(h, next_idx + 1u64);
            unsafe_position<HashTable>(order_address).count = table.count + 1u64;
            return next_idx;
        }
        if (slot.key == h) {
            NodeFields existing = unsafe_position<NodeFields>(graph_slot(nodes, size_of<NodeFields>(), slot.value));
            if (shape_equal(shape, existing)) { return slot.value - 1u64; }
        }
        at = (at + 1u64) & mask;
    }
}

u64 bind_condition_identity(inout IdentityTable table,u64 key,u64 result) on cpu {
    return hash_table_bind(address_of(table),key,result+1u64)-1u64;
}

u64 identity_value(IdentityTable table,u64 key) on cpu {
    return hash_table_find(address_of(table),key)-1u64;
}

extern "C" u64 condition_node_index(address graph,u64 key) on cpu {
    return identity_value(unsafe_position<CanonicalGraph>(graph).identities,key);
}

void drop_identity(inout IdentityTable table) on cpu {
    hash_table_drop(address_of(table));
}

extern "C" u64 contract_memo_imported(address memo,address clause) on cpu {
    return identity_value(unsafe_position<ContractClauseMemo>(memo).imported,address_bits(clause));
}

extern "C" void remember_contract_import(address memo,address clause,u64 node) on cpu {
    u64 previous=bind_condition_identity(unsafe_position<ContractClauseMemo>(memo).imported,address_bits(clause),node);
    // The live input prevents address reuse for the lifetime of the memo.
    if(previous==18446744073709551615u64){clause_retain(clause);}
}

extern "C" address contract_memo_emitted(address memo,u64 node,u32 retain) on cpu {
    u64 value=identity_value(unsafe_position<ContractClauseMemo>(memo).emitted,node);
    if(value==18446744073709551615u64){return address();}
    address result=unsafe_address(value);
    if(retain!=0){clause_retain(result);}
    return result;
}

extern "C" void remember_contract_emission(address memo,u64 node,address owned) on cpu {
    u64 previous=bind_condition_identity(unsafe_position<ContractClauseMemo>(memo).emitted,node,address_bits(owned));
    if(previous!=18446744073709551615u64){clause_release(unsafe_address(previous));}
}

extern "C" u64 contract_memo_negative(address memo,u64 node) on cpu {
    return identity_value(unsafe_position<ContractClauseMemo>(memo).negatives,node);
}

extern "C" void remember_contract_negative(address memo,u64 node,u64 negative) on cpu {
    bind_condition_identity(unsafe_position<ContractClauseMemo>(memo).negatives,node,negative);
}

extern "C" void start_contract_clause_memo(address memo) on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    remember_contract_emission(memo,0u64,clause_impossible());
    remember_contract_emission(memo,1u64,clause_facts(address_of(facts)));
    remember_contract_negative(memo,0u64,1u64);
    remember_contract_negative(memo,1u64,0u64);
}

void drop_contract_clauses(inout IdentityTable table,bool keys_are_clauses) on cpu {
    u64 index=0u64;
    while(index<table.capacity){
        address slot=unsafe_address(address_bits(table.entries)+index*size_of<HashSlot>());
        let value=unsafe_position<HashSlot>(slot);
        if(value.value!=0u64){
            u64 bits=keys_are_clauses?value.key:value.value-1u64;
            clause_release(unsafe_address(bits));
        }
        index+=1u64;
    }
    drop_identity(table);
}

extern "C" void drop_contract_clause_memo(address memo) on cpu {
    drop_contract_clauses(unsafe_position<ContractClauseMemo>(memo).imported,true);
    drop_contract_clauses(unsafe_position<ContractClauseMemo>(memo).emitted,false);
    drop_identity(unsafe_position<ContractClauseMemo>(memo).negatives);
}

extern "C" NodeFields condition_node_at(address graph,u64 index) on cpu {
    return unsafe_position<NodeFields>(graph_slot(unsafe_position<CanonicalGraph>(graph).nodes.records,
        size_of<NodeFields>(),index+1u64));
}

extern "C" ConditionNodes condition_seal(address graph) on cpu {
    drop_identity(unsafe_position<CanonicalGraph>(graph).identities);
    OrderedTree nodes=unsafe_position<CanonicalGraph>(graph).nodes;
    return ConditionNodes(nodes.records,nodes.count);
}

extern "C" void condition_graph_drop(address graph) on cpu {
    fact_tree_clear(address_of(unsafe_position<CanonicalGraph>(graph).nodes));
    drop_identity(unsafe_position<CanonicalGraph>(graph).identities);
}

void condition_index_insert(address graph,address order,u64 key,NodeFields shape,u32 keep_pairs) on cpu {
    address nodes=address_of(unsafe_position<CanonicalGraph>(graph).nodes);
    u64 index=keep_pairs==0&&(shape.kind==NodeKind::Both||shape.kind==NodeKind::Either)&&shape.first==shape.second
        ? shape.first : intern_condition_shape(nodes,order,shape);
    bind_condition_identity(unsafe_position<CanonicalGraph>(graph).identities,key,index);
}

struct ContractDecisionRow { OrderedNode links; address decision; };
enum ContractVariableKind:u32 { Range=0; Atom=1; };
struct ContractVariableKey { ContractVariableKind kind; FactKey payload; };
struct ContractRangeKey { IdentityKey identity; u8 scalar; };
struct OwnedContractDecision { ContractDecision decision; ContractVariableKey variable; };
struct DecisionIndex { HashTable table; address arena; array<HashSlot, 128> var_cache; };

extern "C" i32 order_contract_variable(address left,address right) on cpu {
    if(left==right){return i32(0);}
    let a=unsafe_position<ContractVariableKey>(left).kind;
    let b=unsafe_position<ContractVariableKey>(right).kind;
    if(a!=b){return u32(a)<u32(b)?-i32(1):i32(1);}
    address first=unsafe_address(address_bits(left)+size_of<u64>());
    address second=unsafe_address(address_bits(right)+size_of<u64>());
    if(a==ContractVariableKind::Atom){return order_fact<0>(first,second);}

    i32 order=order_identity(first,second);
    if(order!=i32(0)){return order;}
    u8 sa=unsafe_position<ContractRangeKey>(first).scalar;
    u8 sb=unsafe_position<ContractRangeKey>(second).scalar;
    return sa==sb?i32(0):(sa<sb?-i32(1):i32(1));
}


ContractDecisionCell decision_cell(ContractDecision value,usize index) on cpu {
    return unsafe_position<ContractDecisionCell>(
        unsafe_address(address_bits(value.cells)+index*size_of<ContractDecisionCell>()));
}

extern "C" i32 decision_compare(address key,address entry) on cpu {
    let left=unsafe_position<ContractDecision>(key);
    let right=unsafe_position<ContractDecision>(unsafe_position<address>(entry));
    i32 order=order_contract_variable(left.variable,right.variable);
    if(order!=i32(0)){return order;}

    usize index=0u64;
    while(index<left.count&&index<right.count){
        let a=decision_cell(left,index);
        let b=decision_cell(right,index);
        order=ordered_word(a.high,b.high);
        if(order==i32(0)){order=ordered_word(a.low,b.low);}
        if(order==i32(0)){order=ordered_word(a.child,b.child);}
        if(order!=i32(0)){return order;}
        index+=1u64;
    }
    return ordered_word(left.count,right.count);
}

u64 hash_contract_variable(address variable) on cpu {
    let kind = unsafe_position<ContractVariableKind>(variable);
    address payload = unsafe_address(address_bits(variable) + size_of<u64>());
    u64 v = kind == ContractVariableKind::Atom
        ? (1u64 ^ hash_fact_key(payload))
        : (hash_identity_key(payload) ^ (u64(unsafe_position<ContractRangeKey>(payload).scalar) << 56u64));
    v = (v ^ (v >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    return v ^ (v >> 31u64);
}

u64 finish_decision_hash(u64 var_hash,address cells,usize count) on cpu {
    u64 h = (var_hash ^ count) * 0x94d049bb133111ebu64;
    u64 base = address_bits(cells);
    usize index = 0u64;
    while (index < count) {
        let cell = unsafe_position<ContractDecisionCell>(unsafe_address(base + index * size_of<ContractDecisionCell>()));
        u64 c = (cell.high ^ (cell.child * 0x9e3779b97f4a7c15u64)) * 0xbf58476d1ce4e5b9u64;
        h = (h ^ cell.low ^ c) * 0x94d049bb133111ebu64;
        index += 1u64;
    }
    return h ^ (h >> 31u64);
}

bool decision_equal(ContractDecision left,ContractDecision right) on cpu {
    if (left.count != right.count) { return false; }
    u64 lb = address_bits(left.cells);
    u64 rb = address_bits(right.cells);
    usize index = 0u64;
    while (index < left.count) {
        let a = unsafe_position<ContractDecisionCell>(unsafe_address(lb + index * size_of<ContractDecisionCell>()));
        let b = unsafe_position<ContractDecisionCell>(unsafe_address(rb + index * size_of<ContractDecisionCell>()));
        if (a.high != b.high || a.low != b.low || a.child != b.child) { return false; }
        index += 1u64;
    }
    if (left.variable == right.variable) { return true; }
    return order_contract_variable(left.variable, right.variable) == i32(0);
}

address decision_record_at(address records,usize zero_based) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(records) + zero_based * size_of<address>()));
}

extern "C" usize intern_contract_decision(address tree,ContractDecision value) on cpu {
    OrderedTree rows = unsafe_position<OrderedTree>(tree);
    address index_owner = rows.root == 0u64 ? address() : unsafe_address(rows.root);
    if (index_owner == address()) {
        index_owner = alloc_zeroed(size_of<DecisionIndex>());
        unsafe_position<DecisionIndex>(index_owner).arena = scratch_create();
        unsafe_position<OrderedTree>(tree).root = address_bits(index_owner);
    }
    address hash_owner = address_of(unsafe_position<DecisionIndex>(index_owner).table);
    HashTable table = unsafe_position<HashTable>(hash_owner);
    if (rows.count * 2u64 >= table.capacity) {
        hash_table_grow(hash_owner, true);
        table = unsafe_position<HashTable>(hash_owner);
    }
    u64 cache_base = address_bits(address_of(unsafe_position<DecisionIndex>(index_owner).var_cache[0]));
    u64 var_bits = address_bits(value.variable);
    u64 cache_idx = ((var_bits >> 4u64) ^ (var_bits >> 11u64)) & 127u64;
    HashSlot cached_var = unsafe_position<HashSlot>(unsafe_address(cache_base + (cache_idx << 4u64)));
    bool owned_var = cached_var.key == var_bits;
    u64 var_hash = owned_var ? cached_var.value : hash_contract_variable(value.variable);
    u64 h = finish_decision_hash(var_hash, value.cells, value.count);
    u64 mask = table.capacity - 1u64;
    u64 entries_base = address_bits(table.entries);
    u64 at = h & mask;
    while (true) {
        address slot_addr = unsafe_address(entries_base + (at << 4u64));
        HashSlot slot = unsafe_position<HashSlot>(slot_addr);
        if (slot.value == 0u64) {
            let cells_bytes = value.count * size_of<ContractDecisionCell>();
            address arena = unsafe_position<DecisionIndex>(index_owner).arena;
            address saved = address();
            if (owned_var) {
                saved = scratch_alloc(arena, size_of<ContractDecision>() + cells_bytes);
                address cells = unsafe_address(address_bits(saved) + size_of<ContractDecision>());
                copy_bytes(cells, value.cells, cells_bytes);
                unsafe_position<ContractDecision>(saved) = ContractDecision(value.variable, cells, value.count);
            } else {
                saved = scratch_alloc(arena, size_of<OwnedContractDecision>() + cells_bytes);
                address variable = address_of(unsafe_position<OwnedContractDecision>(saved).variable);
                address cells = unsafe_address(address_bits(saved) + size_of<OwnedContractDecision>());
                copy_bytes(variable, value.variable, size_of<ContractVariableKey>());
                copy_bytes(cells, value.cells, cells_bytes);
                unsafe_position<OwnedContractDecision>(saved).decision = ContractDecision(variable, cells, value.count);
                u64 new_bits = address_bits(variable);
                u64 new_idx = ((new_bits >> 4u64) ^ (new_bits >> 11u64)) & 127u64;
                unsafe_position<HashSlot>(unsafe_address(cache_base + (new_idx << 4u64))) = HashSlot(new_bits, var_hash);
            }

            if (rows.count == rows.capacity) {
                u64 new_cap = rows.capacity == 0u64 ? 32u64 : rows.capacity * 2u64;
                address grown = realloc_bytes(rows.records, new_cap * size_of<address>());
                rows.records = grown;
                rows.capacity = new_cap;
                unsafe_position<OrderedTree>(tree).records = grown;
                unsafe_position<OrderedTree>(tree).capacity = new_cap;
            }
            unsafe_position<address>(unsafe_address(address_bits(rows.records) + rows.count * size_of<address>())) = saved;
            unsafe_position<OrderedTree>(tree).count = rows.count + 1u64;
            unsafe_position<HashTable>(hash_owner).count = rows.count + 1u64;
            unsafe_position<HashSlot>(slot_addr) = HashSlot(h, rows.count + 1u64);
            return rows.count + 2u64;
        }
        if (slot.key == h) {
            address existing = unsafe_position<address>(unsafe_address(address_bits(rows.records) + (slot.value - 1u64) * size_of<address>()));
            if (decision_equal(value, unsafe_position<ContractDecision>(existing))) {
                return slot.value + 1u64;
            }
        }
        at = (at + 1u64) & mask;
    }
}

extern "C" ContractDecision contract_decision_at(address tree,usize node) on cpu {
    address records = unsafe_position<OrderedTree>(tree).records;
    address saved = unsafe_position<address>(unsafe_address(address_bits(records) + (node - 2u64) * size_of<address>()));
    return unsafe_position<ContractDecision>(saved);
}

extern "C" void drop_contract_decisions(address tree) on cpu {
    let rows = unsafe_position<OrderedTree>(tree);
    free_bytes(rows.records);
    if (rows.root != 0u64) {
        address index_owner = unsafe_address(rows.root);
        hash_table_drop(address_of(unsafe_position<DecisionIndex>(index_owner).table));
        scratch_destroy(unsafe_position<DecisionIndex>(index_owner).arena);
        free_bytes(index_owner);
    }
    unsafe_position<OrderedTree>(tree) = OrderedTree(address(), 0u64, 0u64, 0u64);
}

struct NumberingFrame { address source; u32 expanded; };

u64 identity_find_fast(IdentityTable table, u64 key) on cpu {
    if (table.capacity == 0u64) { return 0u64; }
    u64 h = (key ^ (key >> 16u64)) * 0x9e3779b97f4a7c15u64;
    u64 mask = table.capacity - 1u64;
    u64 base = address_bits(table.entries);
    u64 at = (h ^ (h >> 32u64)) & mask;
    while (true) {
        HashSlot slot = unsafe_position<HashSlot>(unsafe_address(base + (at << 4u64)));
        if (slot.value == 0u64 || slot.key == key) { return slot.value; }
        at = (at + 1u64) & mask;
    }
}

void identity_bind_fast(address id_owner, u64 key, u64 idx) on cpu {
    IdentityTable table = unsafe_position<IdentityTable>(id_owner);
    if (table.count * 2u64 >= table.capacity) {
        hash_table_grow(id_owner, false);
        table = unsafe_position<IdentityTable>(id_owner);
    }
    u64 h = (key ^ (key >> 16u64)) * 0x9e3779b97f4a7c15u64;
    u64 mask = table.capacity - 1u64;
    u64 base = address_bits(table.entries);
    u64 at = (h ^ (h >> 32u64)) & mask;
    while (true) {
        address slot = unsafe_address(base + (at << 4u64));
        HashSlot existing = unsafe_position<HashSlot>(slot);
        if (existing.value == 0u64 || existing.key == key) {
            if (existing.value == 0u64) { unsafe_position<IdentityTable>(id_owner).count = table.count + 1u64; }
            unsafe_position<HashSlot>(slot) = HashSlot(key, idx + 1u64);
            return;
        }
        at = (at + 1u64) & mask;
    }
}

address grow_shape_table(address old_entries, u64 old_cap, bool free_old) on cpu {
    u64 new_cap = old_cap * 2u64;
    address entries = alloc_zeroed(new_cap * size_of<HashSlot>());
    u64 new_base = address_bits(entries);
    u64 old_base = address_bits(old_entries);
    u64 mask = new_cap - 1u64;
    u64 i = 0u64;
    while (i < old_cap) {
        HashSlot item = unsafe_position<HashSlot>(unsafe_address(old_base + (i << 4u64)));
        if (item.value != 0u64) {
            u64 at = item.key & mask;
            while (unsafe_position<HashSlot>(unsafe_address(new_base + (at << 4u64))).value != 0u64) {
                at = (at + 1u64) & mask;
            }
            unsafe_position<HashSlot>(unsafe_address(new_base + (at << 4u64))) = item;
        }
        i += 1u64;
    }
    if (free_old) { free_bytes(old_entries); }
    return entries;
}

u64 intern_shape_fast(address nodes_address, address entries, u64 cap, inout u64 count, NodeFields shape) on cpu {
    u64 h = hash_condition_shape(shape);
    u64 mask = cap - 1u64;
    u64 entries_base = address_bits(entries);
    u64 at = h & mask;
    address nodes = unsafe_position<OrderedTree>(nodes_address).records;
    while (true) {
        address slot_addr = unsafe_address(entries_base + (at << 4u64));
        HashSlot slot = unsafe_position<HashSlot>(slot_addr);
        if (slot.value == 0u64) {
            u64 next_idx = unsafe_position<OrderedTree>(nodes_address).count;
            address fresh = ordered_tree_prepare(nodes_address, size_of<NodeFields>());
            unsafe_position<NodeFields>(fresh) = shape;
            unsafe_position<OrderedTree>(nodes_address).count = next_idx + 1u64;
            unsafe_position<HashSlot>(slot_addr) = HashSlot(h, next_idx + 1u64);
            count += 1u64;
            return next_idx;
        }
        if (slot.key == h) {
            NodeFields existing = unsafe_position<NodeFields>(unsafe_address(address_bits(nodes) + (slot.value - 1u64) * size_of<NodeFields>()));
            if (shape_equal(shape, existing)) { return slot.value - 1u64; }
        }
        at = (at + 1u64) & mask;
    }
}

void push_spill_frame(address storage, NumberingFrame frame) on cpu {
    TraversalStack spill = unsafe_position<TraversalStack>(storage);
    if (spill.length == spill.capacity) {
        grow_traversal_stack(unsafe_position<TraversalStack>(storage), size_of<NumberingFrame>());
        spill = unsafe_position<TraversalStack>(storage);
    }
    unsafe_position<NumberingFrame>(unsafe_address(address_bits(spill.records) + spill.length * size_of<NumberingFrame>())) = frame;
    unsafe_position<TraversalStack>(storage).length = spill.length + 1u64;
}

struct OrderTableState {
    address entries;
    u64 cap;
    u64 count;
    bool on_heap;
};

void emit_numbered_shape(address nodes_addr, address id_addr, inout OrderTableState order, u64 key, NodeFields shape, u32 keep_pairs) on cpu {
    u64 idx = 0u64;
    if (keep_pairs == 0 && (shape.kind == NodeKind::Both || shape.kind == NodeKind::Either) && shape.first == shape.second) {
        idx = shape.first;
    } else {
        if (order.count * 2u64 >= order.cap) {
            order.entries = grow_shape_table(order.entries, order.cap, order.on_heap);
            order.cap = order.cap * 2u64;
            order.on_heap = true;
        }
        idx = intern_shape_fast(nodes_addr, order.entries, order.cap, order.count, shape);
    }
    identity_bind_fast(id_addr, key, idx);
}

void push_local_or_spill(address storage, address local_stack, inout u64 local_len, NumberingFrame frame) on cpu {
    if (unsafe_position<TraversalStack>(storage).length == 0u64 && local_len < 128u64) {
        unsafe_position<NumberingFrame>(unsafe_address(address_bits(local_stack) + local_len * size_of<NumberingFrame>())) = frame;
        local_len += 1u64;
    } else {
        push_spill_frame(storage, frame);
    }
}

void run_condition_node_ids(address storage, address graph, u32 keep_pairs, address local_stack, address local_order) on cpu {
    OrderTableState order = OrderTableState(local_order, 64u64, 0u64, false);
    u64 local_len = 0u64;
    TraversalStack init_spill = unsafe_position<TraversalStack>(storage);
    if (init_spill.length > 0u64 && init_spill.length <= 128u64) {
        copy_bytes(local_stack, init_spill.records, init_spill.length * size_of<NumberingFrame>());
        local_len = init_spill.length;
        unsafe_position<TraversalStack>(storage).length = 0u64;
    }

    address nodes_addr = address_of(unsafe_position<CanonicalGraph>(graph).nodes);
    address id_addr = address_of(unsafe_position<CanonicalGraph>(graph).identities);
    u64 local_base = address_bits(local_stack);

    while (true) {
        u64 spill_len = unsafe_position<TraversalStack>(storage).length;
        NumberingFrame frame = NumberingFrame(address(), 0);
        if (spill_len != 0u64) {
            u64 next_len = spill_len - 1u64;
            unsafe_position<TraversalStack>(storage).length = next_len;
            address rec = unsafe_position<TraversalStack>(storage).records;
            frame = unsafe_position<NumberingFrame>(unsafe_address(address_bits(rec) + next_len * size_of<NumberingFrame>()));
        } else if (local_len != 0u64) {
            local_len -= 1u64;
            frame = unsafe_position<NumberingFrame>(unsafe_address(local_base + local_len * size_of<NumberingFrame>()));
        } else {
            break;
        }

        address payload = unsafe_position<address>(frame.source);
        u64 key = address_bits(payload);
        if (frame.expanded == 0) {
            if (identity_find_fast(unsafe_position<IdentityTable>(id_addr), key) != 0u64) { continue; }
        }

        StoredClause node = unsafe_position<StoredClause>(payload);
        if (node.kind == StoredClauseKind::Impossible) {
            emit_numbered_shape(nodes_addr, id_addr, order, key, NodeFields(NodeKind::Impossible, address(), 0u64, 0u64), keep_pairs);
            continue;
        }
        if (node.kind == StoredClauseKind::Facts) {
            emit_numbered_shape(nodes_addr, id_addr, order, key, NodeFields(NodeKind::Facts, unsafe_address(key + size_of<StoredClause>()), 0u64, 0u64), keep_pairs);
            continue;
        }

        address left_slot = unsafe_address(key + size_of<StoredClause>());
        address right_slot = unsafe_address(key + size_of<StoredClause>() + size_of<address>());
        NodeKind skind = node.kind == StoredClauseKind::Either ? NodeKind::Either : NodeKind::Both;
        if (node.kind == StoredClauseKind::Branch) {
            u64 cb = address_bits(unsafe_position<address>(right_slot)) + size_of<StoredClause>();
            right_slot = node.truth == 0 ? unsafe_address(cb) : unsafe_address(cb + size_of<address>());
        }
        IdentityTable id_tab = unsafe_position<IdentityTable>(id_addr);
        u64 left_key = address_bits(unsafe_position<address>(left_slot));
        u64 right_key = address_bits(unsafe_position<address>(right_slot));
        u64 left_found = identity_find_fast(id_tab, left_key);
        u64 right_found = left_key == right_key ? left_found : identity_find_fast(id_tab, right_key);
        if (left_found != 0u64 && right_found != 0u64) {
            emit_numbered_shape(nodes_addr, id_addr, order, key, NodeFields(skind, address(), left_found - 1u64, right_found - 1u64), keep_pairs);
        } else {
            push_local_or_spill(storage, local_stack, local_len, NumberingFrame(frame.source, 1));
            if (right_found == 0u64 && right_key != left_key) {
                push_local_or_spill(storage, local_stack, local_len, NumberingFrame(right_slot, 0));
            }
            if (left_found == 0u64) {
                push_local_or_spill(storage, local_stack, local_len, NumberingFrame(left_slot, 0));
            }
        }
    }

    if (order.on_heap) { free_bytes(order.entries); }
}

extern "C" void condition_node_ids(address storage,address graph,u32 keep_pairs) on cpu {
    array<HashSlot, 64> local_order = array<HashSlot, 64>(HashSlot(0u64, 0u64));
    array<NumberingFrame, 128> local_stack = array<NumberingFrame, 128>(NumberingFrame(address(), 0));
    run_condition_node_ids(storage, graph, keep_pairs, address_of(local_stack[0]), address_of(local_order[0]));
}

NodeFields condition_fields(ConditionNodes nodes,usize index) on compute {
 return unsafe_position<NodeFields>(unsafe_address(address_bits(nodes.fields)+u64(index)*size_of<NodeFields>()));
}
