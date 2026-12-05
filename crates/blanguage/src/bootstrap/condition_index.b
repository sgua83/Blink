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

i32 shape_order(NodeFields left,NodeFields right) on cpu {
    i32 order=ordered_word(u64(u32(left.kind)),u64(u32(right.kind)));
    if(order!=i32(0)){return order;}
    if(left.kind==NodeKind::Facts){return fact_tree_compare(left.facts,right.facts);}
    order=ordered_word(left.first,right.first);
    return order!=i32(0)?order:ordered_word(left.second,right.second);
}

u64 intern_condition_shape(address nodes_address,address order_address,NodeFields shape) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(order_address);
    address nodes=unsafe_position<OrderedTree>(nodes_address).records;
    u64 index=tree.root;
    u64 parent=0u64;
    i32 order=i32(0);
    while(index!=0u64){
        NodeFields value=unsafe_position<NodeFields>(graph_slot(nodes,size_of<NodeFields>(),index));
        order=shape_order(shape,value);
        if(order==i32(0)){return index-1u64;}
        parent=index;
        OrderedNode link=unsafe_position<OrderedNode>(graph_slot(tree.records,size_of<OrderedNode>(),index));
        index=order<i32(0)?link.left:link.right;
    }
    address fresh=ordered_tree_prepare(nodes_address,size_of<NodeFields>());
    unsafe_position<NodeFields>(fresh)=shape;
    unsafe_position<OrderedTree>(nodes_address).count+=1u64;
    address link=ordered_tree_prepare(order_address,size_of<OrderedNode>());
    ordered_tree_publish(order_address,size_of<OrderedNode>(),parent,order);
    return tree.count;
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
    u64 capacity=table.capacity==0u64?8u64:table.capacity*2u64;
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

extern "C" usize intern_contract_decision(address tree,ContractDecision value) on cpu {
    let stride=size_of<ContractDecisionRow>();
    let place=ordered_tree_seek(tree,stride,address_of(value),c_function(decision_compare));
    let rows=unsafe_position<OrderedTree>(tree);
    if(place.entry!=address()){
        return (address_bits(place.entry)-address_bits(rows.records)-size_of<OrderedNode>())/stride+2u64;
    }

    let cells_bytes=value.count*size_of<ContractDecisionCell>();
    address saved=HeapAlloc(GetProcessHeap(),0,size_of<OwnedContractDecision>()+cells_bytes);
    if(saved==address()){abort();return 0u64;}
    address variable=address_of(unsafe_position<OwnedContractDecision>(saved).variable);
    address cells=unsafe_address(address_bits(saved)+size_of<OwnedContractDecision>());
    RtlMoveMemory(variable,value.variable,size_of<ContractVariableKey>());
    RtlMoveMemory(cells,value.cells,cells_bytes);
    unsafe_position<OwnedContractDecision>(saved).decision=ContractDecision(variable,cells,value.count);

    // The tree may grow. Its numbered rows point to fixed decision allocations.
    address entry=ordered_tree_insert_slot(tree,stride,place.parent,place.order);
    unsafe_position<address>(entry)=saved;
    return rows.count+2u64;
}

extern "C" ContractDecision contract_decision_at(address tree,usize node) on cpu {
    let rows=unsafe_position<OrderedTree>(tree);
    let row=unsafe_position<ContractDecisionRow>(graph_slot(rows.records,size_of<ContractDecisionRow>(),node-1u64));
    return unsafe_position<ContractDecision>(row.decision);
}

extern "C" void drop_contract_decisions(address tree) on cpu {
    let rows=unsafe_position<OrderedTree>(tree);
    let heap=GetProcessHeap();
    usize index=1u64;
    while(index<=rows.count){
        let row=unsafe_position<ContractDecisionRow>(graph_slot(rows.records,size_of<ContractDecisionRow>(),index));
        HeapFree(heap,0,row.decision);
        index+=1u64;
    }
    fact_tree_clear(tree);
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
    OrderedTree order=OrderedTree(address(),0u64,0u64,0u64);
    address source=clause_postorder_next(unsafe_position<TraversalStack>(storage),graph,c_function(numbered_clause_completed));
    while(source!=address()){
        NodeFields shape=numbered_clause_shape(graph,clause_source(source));
        condition_index_insert(graph,address_of(order),numbered_clause_key(source),shape,keep_pairs);
        source=clause_postorder_next(unsafe_position<TraversalStack>(storage),graph,c_function(numbered_clause_completed));
    }
    fact_tree_clear(address_of(order));
}

NodeFields condition_fields(ConditionNodes nodes,usize index) on compute {
 return unsafe_position<NodeFields>(unsafe_address(address_bits(nodes.fields)+u64(index)*size_of<NodeFields>()));
}
