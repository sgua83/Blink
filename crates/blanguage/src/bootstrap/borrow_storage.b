module bootstrap.borrow_storage;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;

struct BorrowEdgeClone { usize condition; cfn<void,address,address> key; };

extern "C" void clone_borrow_edge_payload(address context,address source,address output) on cpu {
    let clone=unsafe_position<BorrowEdgeClone>(context);
    if(clone.key!=cfn<void,address,address>()){clone.key(source,output);}
    else{copy_bytes(output,source,clone.condition);}
    let path=unsafe_position<address>(unsafe_address(address_bits(source)+clone.condition));
    clause_retain(path);
    unsafe_position<address>(unsafe_address(address_bits(output)+clone.condition))=path;
}

extern "C" void clone_borrow_edge_tree(BorrowEdgeGroup source,address output,cfn<void,address,address> key) on cpu {
    let clone=BorrowEdgeClone(source.condition,key);
    ordered_tree_clone_owned(source.tree,output,source.stride,address_of(clone),c_function(clone_borrow_edge_payload));
}

extern "C" void release_borrow_edge_payload(address edge,usize condition,cfn<void,address> key) on cpu {
    if(key!=cfn<void,address>()){key(edge);}
    clause_release(unsafe_position<address>(unsafe_address(address_bits(edge)+condition)));
}

extern "C" address take_borrow_edge(BorrowEdgeGroup group,address edge,cfn<void,address> key) on cpu
    requires nonzero(group.stride) {
    if(edge==address()){return address();}
    let path=unsafe_position<address>(unsafe_address(address_bits(edge)+group.condition));
    if(key!=cfn<void,address>()){key(edge);}
    ordered_tree_erase_slot(group.tree,group.stride,edge);
    return path;
}

extern "C" void release_borrow_edge_tail(BorrowEdgeGroup group,address cursor,cfn<void,address> key) on cpu {
    address edge=ordered_tree_step(group.tree,group.stride,cursor,0);
    while(edge!=address()){
        release_borrow_edge_payload(edge,group.condition,key);
        edge=ordered_tree_step(group.tree,group.stride,cursor,0);
    }
    fact_tree_clear(group.tree);
}

extern "C" void release_borrow_edge_tree(BorrowEdgeGroup group,cfn<void,address> key) on cpu {
    FactCursor cursor=ordered_tree_cursor(group.tree,group.stride);
    release_borrow_edge_tail(group,address_of(cursor),key);
}

address borrow_edge_condition(BorrowEdgeGroup group,address edge) on cpu {
    return unsafe_address(address_bits(edge)+group.condition);
}

bool clause_is_always(address clause) on cpu {
    if (unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Facts) { return false; }
    return unsafe_position<OrderedTree>(query_facts_read(clause)).count == 0u64;
}

bool clause_is_impossible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind == StoredClauseKind::Impossible;
}

u32 write_borrow_edge(BorrowEdgeGroup group,OrderedPlace place,address key,address incoming,BorrowEdgeMode mode,
    BorrowEdgeMerge host) on cpu requires nonzero(group.stride)
    requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) {
    if (mode == BorrowEdgeMode::Union && place.entry != address()) {
        address current = borrow_edge_condition(group,place.entry);
        address existing = unsafe_position<address>(current);
        if (existing == incoming || clause_is_always(existing) || clause_is_impossible(incoming)) {
            clause_release(incoming);
            return 0;
        }
        if (clause_is_always(incoming) || clause_is_impossible(existing)) {
            clause_release(existing);
            unsafe_position<address>(current) = incoming;
            return 0;
        }
    }
    address value = incoming;
    if (place.entry != address()) {
        address current = borrow_edge_condition(group,place.entry);
        address combined = host.clauses.either(unsafe_position<address>(current),value);
        clause_release(value);
        value = combined;
    }
    if (mode == BorrowEdgeMode::Canonical && place.entry != address()) {
        address result = host.clauses.canonical(value);
        clause_release(value);
        value = result;
    }
    if (mode == BorrowEdgeMode::Normalized) {
        address result = host.clauses.normalized(host.normal,value);
        clause_release(value);
        value = result;
    }
    if (place.entry != address()) {
        address current = borrow_edge_condition(group,place.entry);
        clause_release(unsafe_position<address>(current));
        unsafe_position<address>(current) = value;
        return 0;
    }
    address slot = ordered_tree_insert_slot(group.tree,group.stride,place.parent,place.order);
    host.key(key,slot);
    unsafe_position<address>(borrow_edge_condition(group,slot)) = value;
    return 1;
}

extern "C" u32 merge_borrow_edge(BorrowEdgeGroup group,address key,address when,BorrowEdgeMode mode,BorrowEdgeMerge host) on cpu
    requires nonzero(group.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) {
    address incoming = unsafe_position<address>(when);
    clause_retain(incoming);
    let place = ordered_tree_seek(group.tree,group.stride,key,host.compare);
    return write_borrow_edge(group,place,key,incoming,mode,host);
}

extern "C" void normalize_borrow_contract(address owner,usize stride,usize condition,
    BorrowContractHost host,BorrowEdgeMerge merge) on cpu
    requires nonzero(stride)
    requires nonzero(host.sources) requires nonzero(host.project)
    requires nonzero(host.origin) requires nonzero(host.relation) requires nonzero(host.release_key)
    requires nonzero(merge.compare) requires nonzero(merge.key)
    requires nonzero(merge.clauses.either) requires nonzero(merge.clauses.canonical)
    requires nonzero(merge.clauses.normalized) {
    address tree=host.sources(owner);
    OrderedTree previous=unsafe_position<OrderedTree>(tree);
    unsafe_position<OrderedTree>(tree)=OrderedTree(address(),0u64,0u64,0u64);
    BorrowEdgeGroup group=BorrowEdgeGroup(tree,stride,condition);
    address original=address_of(previous);
    FactCursor cursor=ordered_tree_cursor(original,stride);
    while(true){
        address edge=ordered_tree_step(original,stride,address_of(cursor),0);
        if(edge==address()){break;}
        BorrowContractSource source=host.project(edge);
        if(source.origin!=address()){host.origin(merge.normal,source.origin);}
        if(source.relation!=address()){host.relation(merge.normal,source.relation);}
        if(source.first!=address()){normalize_borrow_contract(source.first,stride,condition,host,merge);}
        if(source.second!=address()){normalize_borrow_contract(source.second,stride,condition,host,merge);}
        for(sequence in 0..3){
            BorrowContractSpan children=source.children[sequence];
            usize index=0u64;
            while(index<children.count){
                address child=unsafe_address(address_bits(children.data)+index*children.stride);
                normalize_borrow_contract(child,stride,condition,host,merge);
                index+=1u64;
            }
        }
        OrderedPlace place=ordered_tree_seek(tree,stride,edge,merge.compare);
        address when=unsafe_position<address>(borrow_edge_condition(group,edge));
        if(write_borrow_edge(group,place,edge,when,BorrowEdgeMode::Normalized,merge)==0){
            host.release_key(edge);
        }
    }
    fact_tree_clear(original);
}

struct BorrowEdgeUnionClone {
    usize source_condition;
    usize group_condition;
    address path;
    cfn<void,address,address> key;
    cfn<address,address,address> both;
};

extern "C" void clone_union_borrow_edge_payload(address context,address source,address output) on cpu {
    let clone = unsafe_position<BorrowEdgeUnionClone>(context);
    if (clone.key != cfn<void,address,address>()) { clone.key(source,output); }
    address incoming = unsafe_position<address>(unsafe_address(address_bits(source)+clone.source_condition));
    if (clone.path != address() && clone.both != cfn<address,address,address>() && incoming != clone.path) {
        incoming = clone.both(incoming,clone.path);
    } else {
        clause_retain(incoming);
    }
    unsafe_position<address>(unsafe_address(address_bits(output)+clone.group_condition)) = incoming;
}

extern "C" void union_borrow_edges(BorrowEdgeGroup group,BorrowEdgeGroup source,address path,BorrowEdgeMerge host) on cpu
    requires nonzero(group.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) {
    if (unsafe_position<OrderedTree>(source.tree).count == 0u64) { return; }
    address condition = address();
    if (path != address()) {
        address candidate = unsafe_position<address>(path);
        if (!clause_is_always(candidate)) { condition = candidate; }
    }
    if (unsafe_position<OrderedTree>(group.tree).count == 0u64 && group.stride == source.stride) {
        fact_tree_clear(group.tree);
        let clone = BorrowEdgeUnionClone(source.condition,group.condition,condition,host.key,host.clauses.both);
        ordered_tree_clone_owned(source.tree,group.tree,source.stride,address_of(clone),
            c_function(clone_union_borrow_edge_payload));
        return;
    }
    FactCursor cursor = ordered_tree_cursor(source.tree,source.stride);
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(source.tree,source.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        address incoming = unsafe_position<address>(borrow_edge_condition(source,edge));
        if (condition == address() || incoming == condition) {
            clause_retain(incoming);
        } else {
            incoming = host.clauses.both(incoming,condition);
        }
        OrderedPlace place = ordered_tree_seek_next(group.tree,group.stride,edge,position,host.compare);
        write_borrow_edge(group,place,edge,incoming,BorrowEdgeMode::Union,host);
    }
}
