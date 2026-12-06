module bootstrap.condition_query_plan;
import bootstrap.condition_index;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

struct Span { address data; usize count; };

void stack_push<T>(inout TraversalStack stack,T value) on cpu {
    unsafe_position<T>(traversal_append(stack,size_of<T>()))=value;
}

T stack_pop<T>(inout TraversalStack stack) on cpu {
    return unsafe_position<T>(traversal_pop(stack,size_of<T>()));
}

usize word_at(Span span,usize index) on cpu {
 return unsafe_position<usize>(unsafe_address(address_bits(span.data)+u64(index)*8u64));
}
const usize NO_QUERY_NODE=0xffffffffffffffffu64;
const usize LEFT_TERMS=0u64;
const usize RIGHT_TERMS=1u64;
const usize REQUIREMENTS=2u64;
const usize DELTA=3u64;
const usize COMMON=4u64;
const usize SUFFIX=5u64;
const usize PATHS=6u64;

struct QueryAtom { address fact; usize node; };
struct QueryAtomRow { OrderedNode link; QueryAtom atom; };
struct QueryGate { NodeKind kind; usize first; usize second; usize node; };
struct QueryGateRow { OrderedNode link; QueryGate gate; };
struct QueryPlan {
    address nodes;
    TraversalStack indices;
    TraversalStack lists;
    TraversalStack pending;
    TraversalStack seen;
    array<OrderedTree,2> atoms;
    OrderedTree gates;
};

void set_word(Span span,usize index,usize value) on cpu {
    unsafe_position<usize>(stack_slot(span.data,index,size_of<usize>()))=value;
}

address query_nodes(address plan) on cpu {
    return unsafe_position<QueryPlan>(plan).nodes;
}

NodeFields query_node(address plan,usize id) on cpu {
    let nodes=unsafe_position<OrderedTree>(query_nodes(plan));
    return condition_fields(ConditionNodes(nodes.records,nodes.count),id);
}

void query_write(address plan,usize id,NodeFields node) on cpu {
    address rows=unsafe_position<OrderedTree>(query_nodes(plan)).records;
    unsafe_position<NodeFields>(stack_slot(rows,id,size_of<NodeFields>()))=node;
}

Span query_indices(address plan,usize count) on cpu {
    address storage=address_of(unsafe_position<QueryPlan>(plan).indices);
    usize old=unsafe_position<TraversalStack>(storage).length;
    while(unsafe_position<TraversalStack>(storage).length<count){
        stack_push(unsafe_position<TraversalStack>(storage),0u64);
    }
    Span indices=Span(unsafe_position<TraversalStack>(storage).records,count);
    usize i=0u64;
    while(i<old){
        set_word(indices,i,0u64);
        i+=1u64;
    }
    return indices;
}

void query_lists(address plan,usize count) on cpu {
    address storage=address_of(unsafe_position<QueryPlan>(plan).lists);
    while(unsafe_position<TraversalStack>(storage).length<count){
        stack_push(unsafe_position<TraversalStack>(storage),TraversalStack(address(),0u64,0u64));
    }
}

address query_list_slot(address plan,usize index) on cpu {
    return stack_slot(unsafe_position<QueryPlan>(plan).lists.records,index,size_of<TraversalStack>());
}

Span query_list(address plan,usize index) on cpu {
    TraversalStack list=unsafe_position<TraversalStack>(query_list_slot(plan,index));
    return Span(list.records,list.length);
}

void query_list_push(address plan,usize list,usize id) on cpu {
    stack_push(unsafe_position<TraversalStack>(query_list_slot(plan,list)),id);
}

void query_enqueue(address seen,address pending,usize id) on cpu {
    address mark=stack_slot(seen,id,1u64);
    if(unsafe_position<u8>(mark)==u8(0)){
        unsafe_position<u8>(mark)=u8(1);
        stack_push(unsafe_position<TraversalStack>(pending),id);
    }
}

extern "C" bool query_word_less(address left,address right,address context) on cpu {
    return unsafe_position<usize>(left)<unsafe_position<usize>(right);
}

void query_terms(address plan,usize root,NodeKind kind,usize list,usize other) on cpu {
    let nodes=unsafe_position<OrderedTree>(query_nodes(plan)).count;
    address storage=address_of(unsafe_position<QueryPlan>(plan).seen);
    while(unsafe_position<TraversalStack>(storage).length<nodes){
        stack_push(unsafe_position<TraversalStack>(storage),u8(0));
    }
    address output=query_list_slot(plan,list);
    unsafe_position<TraversalStack>(output).length=0u64;
    address pending=address_of(unsafe_position<QueryPlan>(plan).pending);
    address seen=unsafe_position<QueryPlan>(plan).seen.records;
    query_enqueue(seen,pending,root);
    if(other!=NO_QUERY_NODE){query_enqueue(seen,pending,other);}
    usize next=0u64;
    while(next<unsafe_position<TraversalStack>(pending).length){
        address rows=unsafe_position<TraversalStack>(pending).records;
        usize id=unsafe_position<usize>(stack_slot(rows,next,size_of<usize>()));
        next+=1u64;
        NodeFields node=query_node(plan,id);
        if(node.kind==kind){
            query_enqueue(seen,pending,node.first);
            query_enqueue(seen,pending,node.second);
        }else{
            stack_push(unsafe_position<TraversalStack>(output),id);
        }
    }
    while(unsafe_position<TraversalStack>(pending).length!=0u64){
        usize id=stack_pop<usize>(unsafe_position<TraversalStack>(pending));
        unsafe_position<u8>(stack_slot(seen,id,1u64))=u8(0);
    }
    TraversalStack result=unsafe_position<TraversalStack>(output);
    sort_rows<u64>(result.records,result.length,address(),c_function(query_word_less));
}

i32 query_word_order(usize left,usize right) on cpu {
    return left==right ? i32(0) : (left<right ? -i32(1) : i32(1));
}

extern "C" i32 query_atom_order(address left,address right) on cpu {
    QueryAtom a=unsafe_position<QueryAtom>(left);
    QueryAtom b=unsafe_position<QueryAtom>(right);
    if(a.fact==address()){
        return b.fact==address() ? query_word_order(a.node,b.node) : i32(1);
    }
    return b.fact==address() ? -i32(1) : order_fact<0>(a.fact,b.fact);
}

void query_atom_insert(address atoms,QueryAtom atom) on cpu {
    OrderedPlace place=ordered_tree_seek(atoms,size_of<QueryAtomRow>(),address_of(atom),c_function(query_atom_order));
    if(place.entry==address()){
        address entry=ordered_tree_insert_slot(atoms,size_of<QueryAtomRow>(),place.parent,place.order);
        unsafe_position<QueryAtom>(entry)=atom;
    }
}

address query_atom_set(address plan,usize side) on cpu {
    return stack_slot(address_of(unsafe_position<QueryPlan>(plan).atoms),side,size_of<OrderedTree>());
}

void query_atoms(address plan,Span terms,usize side) on cpu {
    address atoms=query_atom_set(plan,side);
    fact_tree_clear(atoms);
    usize at=0u64;
    while(at<terms.count){
        usize id=word_at(terms,at);
        at+=1u64;
        NodeFields node=query_node(plan,id);
        if(node.kind==NodeKind::Facts){
            FactCursor cursor=fact_tree_cursor(node.facts);
            address fact=fact_tree_next(node.facts,address_of(cursor),0);
            while(fact!=address()){
                query_atom_insert(atoms,QueryAtom(fact,0u64));
                fact=fact_tree_next(node.facts,address_of(cursor),0);
            }
        }else{
            query_atom_insert(atoms,QueryAtom(address(),id));
        }
    }
}

u32 query_atoms_subset(address plan,usize left,usize right) on cpu {
    address first=query_atom_set(plan,left);
    address second=query_atom_set(plan,right);
    if(unsafe_position<OrderedTree>(first).count>unsafe_position<OrderedTree>(second).count){return 0;}
    FactCursor cursor=ordered_tree_cursor(first,size_of<QueryAtomRow>());
    address atom=ordered_tree_step(first,size_of<QueryAtomRow>(),address_of(cursor),0);
    while(atom!=address()){
        OrderedPlace place=ordered_tree_seek(second,size_of<QueryAtomRow>(),atom,c_function(query_atom_order));
        if(place.entry==address()){return 0;}
        atom=ordered_tree_step(first,size_of<QueryAtomRow>(),address_of(cursor),0);
    }
    return 1;
}

u32 query_contains(Span terms,usize id) on cpu {
 usize first=0u64;usize end=terms.count;
 while(first<end){
  usize middle=first+(end-first)/2u64;
  usize current=word_at(terms,middle);
  if(current==id){return 1;}
  if(current<id){first=middle+1u64;}else{end=middle;}
 }
 return 0;
}

u32 query_subset(Span left,Span right) on cpu {
 if(left.count>right.count){return 0;}
 usize term_at=0u64;
 while(term_at<left.count){
  usize i=term_at;term_at+=1u64;
  if(query_contains(right,word_at(left,i))==0){return 0;}
 }
 return 1;
}

QueryGate query_gate_key(NodeFields node,usize id) on cpu {
    return QueryGate(node.kind,min(node.first,node.second),max(node.first,node.second),id);
}

extern "C" i32 query_gate_order(address left,address right) on cpu {
    QueryGate a=unsafe_position<QueryGate>(left);
    QueryGate b=unsafe_position<QueryGate>(right);
    i32 order=query_word_order(u64(u32(a.kind)),u64(u32(b.kind)));
    if(order!=i32(0)){return order;}
    order=query_word_order(a.first,b.first);
    return order!=i32(0) ? order : query_word_order(a.second,b.second);
}

void query_store_gate(address gates,OrderedPlace place,QueryGate key) on cpu {
    address entry=place.entry==address()
        ? ordered_tree_insert_slot(gates,size_of<QueryGateRow>(),place.parent,place.order)
        : place.entry;
    unsafe_position<QueryGate>(entry)=key;
}

usize query_join(address plan,NodeKind kind,usize left,usize right) on cpu {
    if(left==right){return left;}
    NodeFields node=NodeFields(kind,address(),left,right);
    address nodes=query_nodes(plan);
    usize id=unsafe_position<OrderedTree>(nodes).count;
    QueryGate key=query_gate_key(node,id);
    address gates=address_of(unsafe_position<QueryPlan>(plan).gates);
    OrderedPlace place=ordered_tree_seek(gates,size_of<QueryGateRow>(),address_of(key),c_function(query_gate_order));
    if(place.entry!=address()){return unsafe_position<QueryGate>(place.entry).node;}
    address entry=ordered_tree_prepare(nodes,size_of<NodeFields>());
    unsafe_position<NodeFields>(entry)=node;
    unsafe_position<OrderedTree>(nodes).count+=1u64;
    query_store_gate(gates,place,key);
    return id;
}

usize query_join_terms(address plan,NodeKind kind,Span terms) on cpu {
    usize root=word_at(terms,0u64);
    usize term_at=1u64;
    while(term_at<terms.count){
        root=query_join(plan,kind,root,word_at(terms,term_at));
        term_at+=1u64;
    }
    return root;
}

usize query_canonical_gate(address plan,NodeFields gate) on cpu {
    if(query_node(plan,gate.first).kind!=gate.kind&&query_node(plan,gate.second).kind!=gate.kind){
        return query_join(plan,gate.kind,gate.first,gate.second);
    }
    query_terms(plan,gate.first,gate.kind,REQUIREMENTS,gate.second);
    return query_join_terms(plan,gate.kind,query_list(plan,REQUIREMENTS));
}

struct QueryRoots {usize first;usize second;usize shared;u32 directions;};

QueryRoots query_conjunctions(address plan, usize first, usize second) on cpu {
 query_terms(plan,first,NodeKind::Both,LEFT_TERMS,NO_QUERY_NODE);
 query_terms(plan,second,NodeKind::Both,RIGHT_TERMS,NO_QUERY_NODE);
 let left=query_list(plan,LEFT_TERMS);
 let right=query_list(plan,RIGHT_TERMS);
 unsafe_position<TraversalStack>(query_list_slot(plan,COMMON)).length=0u64;
 unsafe_position<TraversalStack>(query_list_slot(plan,DELTA)).length=0u64;
 unsafe_position<TraversalStack>(query_list_slot(plan,SUFFIX)).length=0u64;
 usize a=0u64;
 usize b=0u64;
 while(a<left.count&&b<right.count){
  let l=word_at(left,a);
  let r=word_at(right,b);
  if(l==r){
   query_list_push(plan,COMMON,l);
   a+=1u64;
   b+=1u64;
  }else if(l<r){
   query_list_push(plan,DELTA,l);
   a+=1u64;
  }else{
   query_list_push(plan,SUFFIX,r);
   b+=1u64;
  }
 }
 let common=query_list(plan,COMMON);
 if(common.count==0u64){return QueryRoots(first,second,NO_QUERY_NODE,2);}
 while(a<left.count){query_list_push(plan,DELTA,word_at(left,a));a+=1u64;}
 while(b<right.count){query_list_push(plan,SUFFIX,word_at(right,b));b+=1u64;}
 let remaining_left=query_list(plan,DELTA);
 let remaining_right=query_list(plan,SUFFIX);
 if(remaining_left.count==0u64&&remaining_right.count==0u64){
  return QueryRoots(0u64,0u64,NO_QUERY_NODE,0);
 }
 let context=query_join_terms(plan,NodeKind::Both,common);
 if(remaining_left.count==0u64){
  return QueryRoots(context,query_join_terms(plan,NodeKind::Both,remaining_right),NO_QUERY_NODE,1);
 }
 if(remaining_right.count==0u64){
  return QueryRoots(context,query_join_terms(plan,NodeKind::Both,remaining_left),NO_QUERY_NODE,1);
 }
 return QueryRoots(query_join_terms(plan,NodeKind::Both,remaining_left),
  query_join_terms(plan,NodeKind::Both,remaining_right),context,2);
}

QueryRoots query_comparison(address plan,usize first,usize second) on cpu {
 query_terms(plan,first,NodeKind::Either,LEFT_TERMS,NO_QUERY_NODE);
 query_terms(plan,second,NodeKind::Either,RIGHT_TERMS,NO_QUERY_NODE);
 Span older=query_list(plan,LEFT_TERMS);Span newer=query_list(plan,RIGHT_TERMS);
 usize narrower=first;
 if(query_subset(older,newer)==0){
  if(query_subset(newer,older)==0){return query_conjunctions(plan,first,second);}
  Span swap=older;older=newer;newer=swap;narrower=second;
 }
 // All old disjuncts must be false in the only remaining direction.
 query_lists(plan,PATHS+older.count);
 usize old_at=0u64;
 while(old_at<older.count){
  usize i=old_at;old_at+=1u64;
  query_terms(plan,word_at(older,i),NodeKind::Both,PATHS+i,NO_QUERY_NODE);
 }
 usize new_at=0u64;
 while(new_at<newer.count){
  usize i=new_at;new_at+=1u64;
  usize id=word_at(newer,i);
  if(query_contains(older,id)!=0){continue;}
  query_terms(plan,id,NodeKind::Both,REQUIREMENTS,NO_QUERY_NODE);
  Span requirements=query_list(plan,REQUIREMENTS);
  if(query_contains(requirements,narrower)!=0){continue;}
  u32 covered=0;
  usize path_at=0u64;
  while(path_at<older.count){
   usize p=path_at;path_at+=1u64;
   if(query_subset(query_list(plan,PATHS+p),requirements)!=0){covered=1;break;}
  }
  if(covered==0){query_list_push(plan,DELTA,id);}
 }
 Span difference=query_list(plan,DELTA);
 if(difference.count==0u64){return QueryRoots(0u64,0u64,NO_QUERY_NODE,0);}
 usize delta=query_join_terms(plan,NodeKind::Either,difference);
 if(older.count==1u64){return QueryRoots(delta,narrower,NO_QUERY_NODE,1);}

 Span first_path=query_list(plan,PATHS);
 usize first_at=0u64;
 while(first_at<first_path.count){
  usize i=first_at;first_at+=1u64;
  usize id=word_at(first_path,i);u32 common=1;
  usize path_at=1u64;
  while(path_at<older.count){
   usize p=path_at;path_at+=1u64;
   if(query_contains(query_list(plan,PATHS+p),id)==0){common=0;break;}
  }
  if(common!=0){query_list_push(plan,COMMON,id);}
 }
 Span common=query_list(plan,COMMON);
 if(common.count==0u64){return QueryRoots(delta,narrower,NO_QUERY_NODE,1);}
 // A false shared prefix rules out every old disjunct.
 usize prefix=query_join_terms(plan,NodeKind::Both,common);
 usize suffix_at=0u64;
 while(suffix_at<older.count){
  usize p=suffix_at;suffix_at+=1u64;
  Span path=query_list(plan,PATHS+p);
  usize residual=NO_QUERY_NODE;usize at=0u64;
  while(at<path.count){
   usize id=word_at(path,at);at+=1u64;
   if(query_contains(common,id)!=0){continue;}
   residual=residual==NO_QUERY_NODE ? id : query_join(plan,NodeKind::Both,residual,id);
  }
  if(residual==NO_QUERY_NODE){return QueryRoots(delta,prefix,NO_QUERY_NODE,1);}
  query_list_push(plan,SUFFIX,residual);
 }
 usize suffix=query_join_terms(plan,NodeKind::Either,query_list(plan,SUFFIX));
 return QueryRoots(delta,query_join(plan,NodeKind::Both,prefix,suffix),NO_QUERY_NODE,1);
}

QueryRoots query_normalize(address plan,usize first,usize second,usize count) on cpu {
    Span indices=query_indices(plan,count);
    query_lists(plan,PATHS);
    usize i=0u64;
    while(i<count){
        usize source=i;
        i+=1u64;
        NodeFields node=query_node(plan,source);
        if(u32(node.kind)>=2){
            node.first=word_at(indices,node.first);
            node.second=word_at(indices,node.second);
            if(node.first==node.second){set_word(indices,source,node.first);continue;}
            NodeKind split=node.kind==NodeKind::Both ? NodeKind::Either : NodeKind::Both;
            if(query_node(plan,node.first).kind==split||query_node(plan,node.second).kind==split){
                query_terms(plan,node.first,split,LEFT_TERMS,NO_QUERY_NODE);
                query_terms(plan,node.second,split,RIGHT_TERMS,NO_QUERY_NODE);
                Span left=query_list(plan,LEFT_TERMS);
                Span right=query_list(plan,RIGHT_TERMS);
                if(split==NodeKind::Both){
                    query_atoms(plan,left,LEFT_TERMS);
                    query_atoms(plan,right,RIGHT_TERMS);
                }
                u32 left_subset=split==NodeKind::Both
                    ? query_atoms_subset(plan,LEFT_TERMS,RIGHT_TERMS) : query_subset(left,right);
                if(left_subset!=0){set_word(indices,source,node.first);continue;}
                u32 right_subset=split==NodeKind::Both
                    ? query_atoms_subset(plan,RIGHT_TERMS,LEFT_TERMS) : query_subset(right,left);
                if(right_subset!=0){set_word(indices,source,node.second);continue;}
            }
            // Synthesized parents follow the canonical children in the same store.
            set_word(indices,source,query_canonical_gate(plan,node));
        }else{
            set_word(indices,source,source);
        }
    }
    usize left=word_at(indices,first);
    usize right=word_at(indices,second);
    if(left==right){return QueryRoots(0u64,0u64,NO_QUERY_NODE,0);}
    return query_comparison(plan,left,right);
}

struct PackedQuery { usize first; usize second; usize shared; };

PackedQuery query_pack(address plan,QueryRoots roots) on cpu {
    address nodes=query_nodes(plan);
    usize count=unsafe_position<OrderedTree>(nodes).count;
    Span indices=query_indices(plan,count);
    set_word(indices,roots.first,1u64);
    set_word(indices,roots.second,word_at(indices,roots.second)|2u64);
    if(roots.shared!=NO_QUERY_NODE){
        set_word(indices,roots.shared,word_at(indices,roots.shared)|4u64);
    }
    usize left_count=0u64;
    usize right_count=0u64;
    usize remaining=count;
    while(remaining!=0u64){
        remaining-=1u64;
        let side=word_at(indices,remaining);
        if(side==0u64){continue;}
        left_count+=u64((side&1u64)!=0u64);
        right_count+=u64((side&2u64)!=0u64);
        NodeFields node=query_node(plan,remaining);
        if(u32(node.kind)>=2){
            set_word(indices,node.first,word_at(indices,node.first)|side);
            set_word(indices,node.second,word_at(indices,node.second)|side);
        }
    }
    // Parents follow their children, so each live slot can hold its final index.
    usize destination=0u64;
    usize i=0u64;
    while(i<count){
        usize source=i;
        i+=1u64;
        if(word_at(indices,source)==0u64){continue;}
        NodeFields node=query_node(plan,source);
        if(u32(node.kind)>=2){
            node.first=word_at(indices,node.first);
            node.second=word_at(indices,node.second);
        }
        query_write(plan,destination,node);
        set_word(indices,source,destination);
        destination+=1u64;
    }
    unsafe_position<OrderedTree>(nodes).count=destination;
    let left=word_at(indices,roots.first);
    let right=word_at(indices,roots.second);
    // Either counterexample settles equivalence. Search from the smaller antecedent first.
    let shared=roots.shared==NO_QUERY_NODE ? NO_QUERY_NODE : word_at(indices,roots.shared);
    return roots.directions==2&&right_count<left_count
        ? PackedQuery(right,left,shared) : PackedQuery(left,right,shared);
}

void query_drop(address plan) on cpu {
    usize count=unsafe_position<QueryPlan>(plan).lists.length;
    usize i=0u64;
    while(i<count){
        traversal_stack_drop(unsafe_position<TraversalStack>(query_list_slot(plan,i)));
        i+=1u64;
    }
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).lists);
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).indices);
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).pending);
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).seen);
    fact_tree_clear(query_atom_set(plan,LEFT_TERMS));
    fact_tree_clear(query_atom_set(plan,RIGHT_TERMS));
    fact_tree_clear(address_of(unsafe_position<QueryPlan>(plan).gates));
}

extern "C" EquivalenceQuery prepare_equivalence_query(inout OrderedTree nodes,usize first,usize second) on cpu {
    usize count=nodes.count;
    TraversalStack empty=TraversalStack(address(),0u64,0u64);
    OrderedTree empty_tree=OrderedTree(address(),0u64,0u64,0u64);
    QueryPlan plan=QueryPlan(address_of(nodes),empty,empty,empty,empty,array<OrderedTree,2>(empty_tree,empty_tree),empty_tree);
    address local=address_of(plan);
    QueryRoots roots=query_normalize(local,first,second,count);
    if(roots.directions==0){
        query_drop(local);
        return EquivalenceQuery(ConditionNodes(address(),0u64),0u64,0u64,NO_QUERY_NODE,0);
    }
    PackedQuery packed=query_pack(local,roots);
    OrderedTree stored=unsafe_position<OrderedTree>(query_nodes(local));
    ConditionNodes packed_nodes=ConditionNodes(stored.records,stored.count);
    query_drop(local);
    return EquivalenceQuery(packed_nodes,packed.first,packed.second,packed.shared,roots.directions);
}
