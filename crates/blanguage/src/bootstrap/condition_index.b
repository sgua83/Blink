module bootstrap.condition_index;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.proof_facts;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

struct IdentitySlot { u64 key; u64 index_plus_one; };

address graph_slot(address records,u64 stride,u64 index) on cpu {
    return unsafe_address(address_bits(records)+(index-1u64)*stride);
}

i32 ordered_word(u64 left,u64 right) on cpu {
    return left==right?i32(0):(left<right?-i32(1):i32(1));
}

struct ShapeSlot { u64 hash; u64 index_plus_one; };
struct ShapeTable { address entries; u64 count; u64 capacity; };

u64 mix_word(u64 x) on cpu {
    u64 h = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    h = (h ^ (h >> 27u64)) * 0x94d049bb133111ebu64;
    return h ^ (h >> 31u64);
}

u64 hash_identity_key(address id) on cpu {
    u32 tag = unsafe_position<u32>(id);
    if (tag == u32(IdentityKind::TileLength)) { return mix_word(u64(tag)); }
    u64 b = address_bits(id);
    if (tag == u32(IdentityKind::TaskWorkCompletion)) {
        u64 w0 = u64(unsafe_position<u32>(unsafe_address(b + 4u64)));
        u64 w1 = u64(unsafe_position<u32>(unsafe_address(b + 8u64)));
        return mix_word(u64(tag) ^ (w0 << 16u64) ^ (w1 << 40u64));
    }
    u64 h = mix_word(u64(tag) ^ unsafe_position<u64>(unsafe_address(b + 8u64)));
    if (tag < 16 && ((11928 >> tag) & 1) != 0) {
        h = mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 16u64)));
        if (tag == u32(IdentityKind::DatasetContent)) {
            h = mix_word(h ^ unsafe_position<u64>(unsafe_address(b + 24u64)));
        }
    }
    return h;
}

u64 hash_operand_key(address op) on cpu {
    u32 kind = unsafe_position<u32>(op);
    u64 b = address_bits(op);
    if (kind == 0) {
        return mix_word(hash_identity_key(unsafe_address(b + 8u64)));
    }
    u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 4u64)));
    u64 bits = unsafe_position<u64>(unsafe_address(b + 8u64));
    return mix_word(1u64 ^ (sc << 8u64) ^ mix_word(bits));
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
        return mix_word(u64(kind) ^ (op << 8u64) ^ (sc << 16u64) ^ (fl << 24u64) ^ l ^ mix_word(r ^ 0x517cc1b727220a95u64));
    }
    u64 h = mix_word(u64(kind) ^ hash_identity_key(unsafe_address(b + 8u64)));
    if (kind == u32(FactKind::Minimum) || kind == u32(FactKind::Maximum)) {
        u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 40u64)));
        u64 val = unsafe_position<u64>(unsafe_address(b + 48u64));
        return mix_word(h ^ (sc << 56u64) ^ val);
    }
    if (kind == u32(FactKind::Equal) || kind == u32(FactKind::NotEqual) || kind == u32(FactKind::Below)) {
        h = mix_word(h ^ hash_identity_key(unsafe_address(b + 40u64)));
        if (kind == u32(FactKind::Below)) {
            u64 fl = u64(unsafe_position<u8>(unsafe_address(b + 72u64)));
            u64 sc = u64(unsafe_position<u8>(unsafe_address(b + 73u64)));
            h = mix_word(h ^ fl ^ (sc << 8u64));
        }
        return h;
    }
    if (kind == u32(FactKind::Index) || kind == u32(FactKind::Outside)) {
        return mix_word(h ^ hash_domain_key(unsafe_address(b + 40u64)));
    }
    if (kind == u32(FactKind::Boolean)) {
        return mix_word(h ^ u64(unsafe_position<u8>(unsafe_address(b + 40u64))));
    }
    return h;
}

u64 hash_condition_shape(NodeFields shape) on cpu {
    if (shape.kind == NodeKind::Impossible) { return 0x9e3779b97f4a7c15u64; }
    if (shape.kind == NodeKind::Facts) {
        OrderedTree tree = unsafe_position<OrderedTree>(shape.facts);
        u64 count = tree.count;
        if (count == 0u64) { return mix_word(0x517cc1b727220a95u64); }
        u64 stride = size_of<OrderedNode>() + size_of<FactKey>();
        u64 base = address_bits(tree.records) + size_of<OrderedNode>();
        u64 sum = 0u64;
        u64 x = 0u64;
        u64 i = 0u64;
        while (i < count) {
            u64 kh = hash_fact_key(unsafe_address(base + i * stride));
            sum += kh;
            x ^= kh;
            i += 1u64;
        }
        return mix_word(0x517cc1b727220a95u64 ^ count ^ sum) ^ mix_word(x ^ 0x9e3779b97f4a7c15u64);
    }
    u64 h = mix_word(u64(u32(shape.kind)) ^ mix_word(shape.first));
    return mix_word(h ^ shape.second);
}

bool shape_equal(NodeFields left,NodeFields right) on cpu {
    if (left.kind != right.kind) { return false; }
    if (left.kind == NodeKind::Impossible) { return true; }
    if (left.kind == NodeKind::Facts) {
        if (left.facts == right.facts) { return true; }
        OrderedTree a = unsafe_position<OrderedTree>(left.facts);
        OrderedTree b = unsafe_position<OrderedTree>(right.facts);
        if (a.count != b.count) { return false; }
        if (a.count == 0u64) { return true; }
        if (a.records == b.records && a.root == b.root) { return true; }
        u64 stride = size_of<OrderedNode>() + size_of<FactKey>();
        u64 ab = address_bits(a.records) + size_of<OrderedNode>();
        u64 bb = address_bits(b.records) + size_of<OrderedNode>();
        if (a.count == 1u64) {
            return order_fact<0>(unsafe_address(ab), unsafe_address(bb)) == i32(0);
        }
        if (a.count == 2u64) {
            address a0 = unsafe_address(ab);
            address a1 = unsafe_address(ab + stride);
            address b0 = unsafe_address(bb);
            address b1 = unsafe_address(bb + stride);
            if (order_fact<0>(a0, b0) == i32(0)) { return order_fact<0>(a1, b1) == i32(0); }
            return order_fact<0>(a0, b1) == i32(0) && order_fact<0>(a1, b0) == i32(0);
        }
        u64 i = 0u64;
        while (i < a.count) {
            if (order_fact<0>(unsafe_address(ab + i * stride), unsafe_address(bb + i * stride)) != i32(0)) {
                return fact_tree_compare(left.facts, right.facts) == i32(0);
            }
            i += 1u64;
        }
        return true;
    }
    return left.first == right.first && left.second == right.second;
}

void grow_shape_table(inout ShapeTable table) on cpu {
    u64 limit = 9223372036854775807u64 / size_of<ShapeSlot>();
    if (table.capacity > limit / 2u64) { abort(); return; }
    u64 capacity = table.capacity == 0u64 ? 64u64 : table.capacity * 2u64;
    handle heap = GetProcessHeap();
    address entries = HeapAlloc(heap, 8, capacity * size_of<ShapeSlot>());
    if (entries == address()) { abort(); return; }
    u64 mask = capacity - 1u64;
    u64 i = 0u64;
    while (i < table.capacity) {
        ShapeSlot item = unsafe_position<ShapeSlot>(unsafe_address(address_bits(table.entries) + i * size_of<ShapeSlot>()));
        if (item.index_plus_one != 0u64) {
            u64 at = item.hash & mask;
            while (unsafe_position<ShapeSlot>(unsafe_address(address_bits(entries) + at * size_of<ShapeSlot>())).index_plus_one != 0u64) {
                at = (at + 1u64) & mask;
            }
            unsafe_position<ShapeSlot>(unsafe_address(address_bits(entries) + at * size_of<ShapeSlot>())) = item;
        }
        i += 1u64;
    }
    if (table.entries != address()) { HeapFree(heap, 0, table.entries); }
    table = ShapeTable(entries, table.count, capacity);
}

u64 intern_condition_shape(address nodes_address,address order_address,NodeFields shape) on cpu {
    ShapeTable table = unsafe_position<ShapeTable>(order_address);
    if (table.count * 2u64 >= table.capacity) {
        grow_shape_table(unsafe_position<ShapeTable>(order_address));
        table = unsafe_position<ShapeTable>(order_address);
    }
    address nodes = unsafe_position<OrderedTree>(nodes_address).records;
    u64 h = hash_condition_shape(shape);
    u64 mask = table.capacity - 1u64;
    u64 at = h & mask;
    while (true) {
        address slot_addr = unsafe_address(address_bits(table.entries) + at * size_of<ShapeSlot>());
        ShapeSlot slot = unsafe_position<ShapeSlot>(slot_addr);
        if (slot.index_plus_one == 0u64) {
            u64 next_idx = unsafe_position<OrderedTree>(nodes_address).count;
            address fresh = ordered_tree_prepare(nodes_address, size_of<NodeFields>());
            unsafe_position<NodeFields>(fresh) = shape;
            unsafe_position<OrderedTree>(nodes_address).count = next_idx + 1u64;
            unsafe_position<ShapeSlot>(slot_addr) = ShapeSlot(h, next_idx + 1u64);
            unsafe_position<ShapeTable>(order_address).count = table.count + 1u64;
            return next_idx;
        }
        if (slot.hash == h) {
            NodeFields existing = unsafe_position<NodeFields>(graph_slot(nodes, size_of<NodeFields>(), slot.index_plus_one));
            if (shape_equal(shape, existing)) { return slot.index_plus_one - 1u64; }
        }
        at = (at + 1u64) & mask;
    }
}

address identity_slot(IdentityTable table,u64 key) on cpu {
    u64 hash=key^(key>>33u64);
    hash=hash*0xff51afd7ed558ccdu64;
    hash=hash^(hash>>33u64);
    u64 mask=table.capacity-1u64;
    u64 at=hash&mask;
    while(true){
        address slot=unsafe_address(address_bits(table.entries)+at*size_of<IdentitySlot>());
        IdentitySlot value=unsafe_position<IdentitySlot>(slot);
        if(value.index_plus_one==0u64||value.key==key){return slot;}
        at=(at+1u64)&mask;
    }
}

void grow_identity(inout IdentityTable table) on cpu {
    u64 limit=9223372036854775807u64/size_of<IdentitySlot>();
    if(table.capacity>limit/2u64){abort();return;}
    u64 capacity=table.capacity==0u64?32u64:table.capacity*2u64;
    handle heap=GetProcessHeap();
    address entries=HeapAlloc(heap,8,capacity*size_of<IdentitySlot>());
    if(entries==address()){abort();return;}
    IdentityTable grown=IdentityTable(entries,table.count,capacity);
    u64 index=0u64;
    while(index<table.capacity){
        address slot=unsafe_address(address_bits(table.entries)+index*size_of<IdentitySlot>());
        IdentitySlot value=unsafe_position<IdentitySlot>(slot);
        if(value.index_plus_one!=0u64){unsafe_position<IdentitySlot>(identity_slot(grown,value.key))=value;}
        index+=1u64;
    }
    if(table.entries!=address()){HeapFree(heap,0,table.entries);}
    table=grown;
}

u64 bind_condition_identity(inout IdentityTable table,u64 key,u64 result) on cpu {
    if(table.count==table.capacity/2u64){grow_identity(table);}
    address slot=identity_slot(table,key);
    let previous=unsafe_position<IdentitySlot>(slot).index_plus_one;
    if(previous==0u64){table.count+=1u64;}
    unsafe_position<IdentitySlot>(slot)=IdentitySlot(key,result+1u64);
    return previous-1u64;
}

u64 identity_value(IdentityTable table,u64 key) on cpu {
    if(table.capacity==0u64){return 18446744073709551615u64;}
    return unsafe_position<IdentitySlot>(identity_slot(table,key)).index_plus_one-1u64;
}

extern "C" u64 condition_node_index(address graph,u64 key) on cpu {
    return identity_value(unsafe_position<CanonicalGraph>(graph).identities,key);
}

void drop_identity(inout IdentityTable table) on cpu {
    if(table.entries!=address()){HeapFree(GetProcessHeap(),0,table.entries);}
    table=IdentityTable(address(),0u64,0u64);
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
        address slot=unsafe_address(address_bits(table.entries)+index*size_of<IdentitySlot>());
        let value=unsafe_position<IdentitySlot>(slot);
        if(value.index_plus_one!=0u64){
            u64 bits=keys_are_clauses?value.key:value.index_plus_one-1u64;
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

extern "C" i32 order_contract_variable(address left,address right) on cpu {
    let a=unsafe_position<ContractVariableKey>(left).kind;
    let b=unsafe_position<ContractVariableKey>(right).kind;
    i32 order=ordered_word(u64(u32(a)),u64(u32(b)));
    if(order!=i32(0)){return order;}
    address first=unsafe_address(address_bits(left)+size_of<u64>());
    address second=unsafe_address(address_bits(right)+size_of<u64>());
    if(a==ContractVariableKind::Atom){return order_fact<0>(first,second);}

    order=order_identity(first,second);
    if(order!=i32(0)){return order;}
    return ordered_word(u64(unsafe_position<ContractRangeKey>(first).scalar),
                        u64(unsafe_position<ContractRangeKey>(second).scalar));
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

struct DecisionHash { address entries; u64 capacity; };

u64 hash_contract_decision(ContractDecision value) on cpu {
    let kind = unsafe_position<ContractVariableKind>(value.variable);
    address payload = unsafe_address(address_bits(value.variable) + size_of<u64>());
    u64 h = kind == ContractVariableKind::Atom
        ? mix_word(1u64 ^ hash_fact_key(payload))
        : mix_word(hash_identity_key(payload) ^ (u64(unsafe_position<ContractRangeKey>(payload).scalar) << 56u64));
    h = mix_word(h ^ value.count);
    usize index = 0u64;
    while (index < value.count) {
        let cell = decision_cell(value, index);
        h = mix_word(h ^ cell.low ^ mix_word(cell.high ^ (cell.child * 0x9e3779b97f4a7c15u64)));
        index += 1u64;
    }
    return h;
}

bool decision_equal(ContractDecision left,ContractDecision right) on cpu {
    if (left.count != right.count) { return false; }
    usize index = 0u64;
    while (index < left.count) {
        let a = decision_cell(left, index);
        let b = decision_cell(right, index);
        if (a.high != b.high || a.low != b.low || a.child != b.child) { return false; }
        index += 1u64;
    }
    return order_contract_variable(left.variable, right.variable) == i32(0);
}

void grow_decision_hash(address hash_owner) on cpu {
    DecisionHash table = unsafe_position<DecisionHash>(hash_owner);
    u64 limit = 9223372036854775807u64 / size_of<ShapeSlot>();
    if (table.capacity > limit / 2u64) { abort(); return; }
    u64 capacity = table.capacity == 0u64 ? 32u64 : table.capacity * 2u64;
    handle heap = GetProcessHeap();
    address entries = HeapAlloc(heap, 8, capacity * size_of<ShapeSlot>());
    if (entries == address()) { abort(); return; }
    u64 mask = capacity - 1u64;
    u64 i = 0u64;
    while (i < table.capacity) {
        ShapeSlot item = unsafe_position<ShapeSlot>(unsafe_address(address_bits(table.entries) + i * size_of<ShapeSlot>()));
        if (item.index_plus_one != 0u64) {
            u64 at = item.hash & mask;
            while (unsafe_position<ShapeSlot>(unsafe_address(address_bits(entries) + at * size_of<ShapeSlot>())).index_plus_one != 0u64) {
                at = (at + 1u64) & mask;
            }
            unsafe_position<ShapeSlot>(unsafe_address(address_bits(entries) + at * size_of<ShapeSlot>())) = item;
        }
        i += 1u64;
    }
    if (table.entries != address()) { HeapFree(heap, 0, table.entries); }
    unsafe_position<DecisionHash>(hash_owner) = DecisionHash(entries, capacity);
}

address decision_record_at(address records,usize zero_based) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(records) + zero_based * size_of<address>()));
}

extern "C" usize intern_contract_decision(address tree,ContractDecision value) on cpu {
    OrderedTree rows = unsafe_position<OrderedTree>(tree);
    handle heap = GetProcessHeap();
    address hash_owner = rows.root == 0u64 ? address() : unsafe_address(rows.root);
    if (hash_owner == address()) {
        hash_owner = HeapAlloc(heap, 8, size_of<DecisionHash>());
        if (hash_owner == address()) { abort(); return 0u64; }
        unsafe_position<OrderedTree>(tree).root = address_bits(hash_owner);
    }
    DecisionHash table = unsafe_position<DecisionHash>(hash_owner);
    if (rows.count * 2u64 >= table.capacity) {
        grow_decision_hash(hash_owner);
        table = unsafe_position<DecisionHash>(hash_owner);
    }
    u64 h = hash_contract_decision(value);
    u64 mask = table.capacity - 1u64;
    u64 at = h & mask;
    while (true) {
        address slot_addr = unsafe_address(address_bits(table.entries) + at * size_of<ShapeSlot>());
        ShapeSlot slot = unsafe_position<ShapeSlot>(slot_addr);
        if (slot.index_plus_one == 0u64) {
            let cells_bytes = value.count * size_of<ContractDecisionCell>();
            address saved = HeapAlloc(heap, 0, size_of<OwnedContractDecision>() + cells_bytes);
            if (saved == address()) { abort(); return 0u64; }
            address variable = address_of(unsafe_position<OwnedContractDecision>(saved).variable);
            address cells = unsafe_address(address_bits(saved) + size_of<OwnedContractDecision>());
            RtlMoveMemory(variable, value.variable, size_of<ContractVariableKey>());
            RtlMoveMemory(cells, value.cells, cells_bytes);
            unsafe_position<OwnedContractDecision>(saved).decision = ContractDecision(variable, cells, value.count);

            if (rows.count == rows.capacity) {
                u64 new_cap = rows.capacity == 0u64 ? 16u64 : rows.capacity * 2u64;
                address grown = HeapAlloc(heap, 0, new_cap * size_of<address>());
                if (grown == address()) { abort(); return 0u64; }
                if (rows.records != address()) {
                    RtlMoveMemory(grown, rows.records, rows.count * size_of<address>());
                    HeapFree(heap, 0, rows.records);
                }
                rows.records = grown;
                rows.capacity = new_cap;
                unsafe_position<OrderedTree>(tree).records = grown;
                unsafe_position<OrderedTree>(tree).capacity = new_cap;
            }
            unsafe_position<address>(unsafe_address(address_bits(rows.records) + rows.count * size_of<address>())) = saved;
            unsafe_position<OrderedTree>(tree).count = rows.count + 1u64;
            unsafe_position<ShapeSlot>(slot_addr) = ShapeSlot(h, rows.count + 1u64);
            return rows.count + 2u64;
        }
        if (slot.hash == h) {
            address existing = decision_record_at(rows.records, slot.index_plus_one - 1u64);
            if (decision_equal(value, unsafe_position<ContractDecision>(existing))) {
                return slot.index_plus_one + 1u64;
            }
        }
        at = (at + 1u64) & mask;
    }
}

extern "C" ContractDecision contract_decision_at(address tree,usize node) on cpu {
    let rows = unsafe_position<OrderedTree>(tree);
    let saved = decision_record_at(rows.records, node - 2u64);
    return unsafe_position<ContractDecision>(saved);
}

extern "C" void drop_contract_decisions(address tree) on cpu {
    let rows = unsafe_position<OrderedTree>(tree);
    let heap = GetProcessHeap();
    usize index = 0u64;
    while (index < rows.count) {
        HeapFree(heap, 0, decision_record_at(rows.records, index));
        index += 1u64;
    }
    if (rows.records != address()) { HeapFree(heap, 0, rows.records); }
    if (rows.root != 0u64) {
        address hash_owner = unsafe_address(rows.root);
        address entries = unsafe_position<DecisionHash>(hash_owner).entries;
        if (entries != address()) { HeapFree(heap, 0, entries); }
        HeapFree(heap, 0, hash_owner);
    }
    unsafe_position<OrderedTree>(tree) = OrderedTree(address(), 0u64, 0u64, 0u64);
}

u64 numbered_clause_key(address clause) on cpu {
    return address_bits(unsafe_position<address>(clause));
}

extern "C" u32 numbered_clause_completed(address graph,address clause) on cpu {
    return u32(condition_node_index(graph,numbered_clause_key(clause))!=18446744073709551615u64);
}

NodeFields numbered_clause_shape(address graph,SourceNode source) on cpu {
    if(source.kind==0){return NodeFields(NodeKind::Impossible,address(),0u64,0u64);}
    if(source.kind==1){return NodeFields(NodeKind::Facts,source.left,0u64,0u64);}
    address right=source.kind==4&&source.truth==0 ? source.no : source.right;
    NodeKind kind=source.kind==3 ? NodeKind::Either : NodeKind::Both;
    u64 first=condition_node_index(graph,numbered_clause_key(source.left));
    u64 second=condition_node_index(graph,numbered_clause_key(right));
    return NodeFields(kind,address(),first,second);
}

extern "C" void condition_node_ids(address storage,address graph,u32 keep_pairs) on cpu {
    ShapeTable order = ShapeTable(address(), 0u64, 0u64);
    address source = clause_postorder_next(unsafe_position<TraversalStack>(storage), graph, c_function(numbered_clause_completed));
    while (source != address()) {
        NodeFields shape = numbered_clause_shape(graph, clause_source(source));
        condition_index_insert(graph, address_of(order), numbered_clause_key(source), shape, keep_pairs);
        source = clause_postorder_next(unsafe_position<TraversalStack>(storage), graph, c_function(numbered_clause_completed));
    }
    if (order.entries != address()) { HeapFree(GetProcessHeap(), 0, order.entries); }
}

NodeFields condition_fields(ConditionNodes nodes,usize index) on compute {
 return unsafe_position<NodeFields>(unsafe_address(address_bits(nodes.fields)+u64(index)*size_of<NodeFields>()));
}
