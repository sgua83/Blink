module bootstrap.condition_query_plan;
import blink.windows.native_rows;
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

struct QueryGate { u64 kind; usize first; usize second; usize node; };
struct QueryGateTable { address entries; u64 count; u64 capacity; };
struct QueryPlan {
    address nodes;
    TraversalStack indices;
    TraversalStack lists;
    TraversalStack pending;
    TraversalStack seen;
    array<OrderedTree,2> atoms;
    QueryGateTable gates;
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
    ordered_tree_reset(atoms);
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

u64 query_gate_hash(u64 kind,usize first,usize second) on cpu {
    u64 h=first*0x9e3779b97f4a7c15u64^(second*0xbf58476d1ce4e5b9u64)^(kind*0x94d049bb133111ebu64);
    h=(h^(h>>30u64))*0xbf58476d1ce4e5b9u64;
    h=(h^(h>>27u64))*0x94d049bb133111ebu64;
    return h^(h>>31u64);
}

address query_gate_slot(address entries,u64 index) on cpu {
    return unsafe_address(address_bits(entries)+index*size_of<QueryGate>());
}

void query_gate_place(address entries,u64 mask,QueryGate e) on cpu {
    u64 slot=query_gate_hash(e.kind,e.first,e.second)&mask;
    while(unsafe_position<QueryGate>(query_gate_slot(entries,slot)).kind!=0u64){
        slot=(slot+1u64)&mask;
    }
    unsafe_position<QueryGate>(query_gate_slot(entries,slot))=e;
}

void query_gate_grow(address table) on cpu {
    QueryGateTable old=unsafe_position<QueryGateTable>(table);
    u64 new_cap=old.capacity==0u64 ? 64u64 : old.capacity*2u64;
    address entries=alloc_zeroed(new_cap*size_of<QueryGate>());
    u64 mask=new_cap-1u64;
    u64 i=0u64;
    while(i<old.capacity){
        QueryGate e=unsafe_position<QueryGate>(query_gate_slot(old.entries,i));
        if(e.kind!=0u64){query_gate_place(entries,mask,e);}
        i+=1u64;
    }
    if(old.entries!=address()){free_bytes(old.entries);}
    unsafe_position<QueryGateTable>(table).entries=entries;
    unsafe_position<QueryGateTable>(table).capacity=new_cap;
}

usize query_gate_find(QueryGateTable t,u64 k,usize lo,usize hi) on cpu {
    if(t.capacity==0u64){return NO_QUERY_NODE;}
    u64 mask=t.capacity-1u64;
    u64 slot=query_gate_hash(k,lo,hi)&mask;
    while(true){
        QueryGate e=unsafe_position<QueryGate>(query_gate_slot(t.entries,slot));
        if(e.kind==0u64){return NO_QUERY_NODE;}
        if(e.kind==k&&e.first==lo&&e.second==hi){return e.node;}
        slot=(slot+1u64)&mask;
    }
}

usize query_join(address plan,NodeKind kind,usize left,usize right) on cpu {
    if(left==right){return left;}
    u64 k=u64(u32(kind));
    usize lo=min(left,right);
    usize hi=max(left,right);
    address gates=address_of(unsafe_position<QueryPlan>(plan).gates);
    QueryGateTable t=unsafe_position<QueryGateTable>(gates);
    usize found=query_gate_find(t,k,lo,hi);
    if(found!=NO_QUERY_NODE){return found;}
    if(t.capacity==0u64||(t.count+1u64)*10u64>=t.capacity*7u64){
        query_gate_grow(gates);
        t=unsafe_position<QueryGateTable>(gates);
    }
    NodeFields node=NodeFields(kind,address(),left,right);
    address nodes=query_nodes(plan);
    usize id=unsafe_position<OrderedTree>(nodes).count;
    address entry=ordered_tree_prepare(nodes,size_of<NodeFields>());
    unsafe_position<NodeFields>(entry)=node;
    unsafe_position<OrderedTree>(nodes).count+=1u64;
    query_gate_place(t.entries,t.capacity-1u64,QueryGate(k,lo,hi,id));
    unsafe_position<QueryGateTable>(gates).count=t.count+1u64;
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

void query_spine_terms(address plan,usize root,NodeKind kind,usize list) on cpu {
    address output=query_list_slot(plan,list);
    unsafe_position<TraversalStack>(output).length=0u64;
    usize cur=root;
    while(true){
        NodeFields node=query_node(plan,cur);
        if(node.kind==kind){
            stack_push(unsafe_position<TraversalStack>(output),node.second);
            cur=node.first;
        }else{
            stack_push(unsafe_position<TraversalStack>(output),cur);
            break;
        }
    }
    TraversalStack result=unsafe_position<TraversalStack>(output);
    usize lo=0u64;
    usize hi=result.length;
    while(lo+1u64<hi){
        hi-=1u64;
        address pa=stack_slot(result.records,lo,size_of<usize>());
        address pb=stack_slot(result.records,hi,size_of<usize>());
        usize tmp=unsafe_position<usize>(pa);
        unsafe_position<usize>(pa)=unsafe_position<usize>(pb);
        unsafe_position<usize>(pb)=tmp;
        lo+=1u64;
    }
}

usize query_merge_spines(address plan,NodeKind kind,usize orig_a,usize orig_b) on cpu {
    query_spine_terms(plan,orig_a,kind,LEFT_TERMS);
    query_spine_terms(plan,orig_b,kind,RIGHT_TERMS);
    Span left=query_list(plan,LEFT_TERMS);
    Span right=query_list(plan,RIGHT_TERMS);
    unsafe_position<TraversalStack>(query_list_slot(plan,REQUIREMENTS)).length=0u64;
    usize a=0u64;
    usize b=0u64;
    while(a<left.count&&b<right.count){
        usize l=word_at(left,a);
        usize r=word_at(right,b);
        if(l==r){
            query_list_push(plan,REQUIREMENTS,l);a+=1u64;b+=1u64;
        }else if(l<r){
            query_list_push(plan,REQUIREMENTS,l);a+=1u64;
        }else{
            query_list_push(plan,REQUIREMENTS,r);b+=1u64;
        }
    }
    while(a<left.count){query_list_push(plan,REQUIREMENTS,word_at(left,a));a+=1u64;}
    while(b<right.count){query_list_push(plan,REQUIREMENTS,word_at(right,b));b+=1u64;}
    Span merged=query_list(plan,REQUIREMENTS);
    if(merged.count==left.count){return orig_a;}
    if(merged.count==right.count){return orig_b;}
    return query_join_terms(plan,kind,merged);
}

usize query_canonical_gate(address plan,NodeFields gate) on cpu {
    NodeFields a=query_node(plan,gate.first);
    NodeFields b=query_node(plan,gate.second);
    bool a_same=a.kind==gate.kind;
    bool b_same=b.kind==gate.kind;
    if(!a_same&&!b_same){
        return query_join(plan,gate.kind,min(gate.first,gate.second),max(gate.first,gate.second));
    }
    if(a_same&&!b_same){
        if(gate.second>a.second){return query_join(plan,gate.kind,gate.first,gate.second);}
        if(gate.second==a.second){return gate.first;}
    }
    if(b_same&&!a_same){
        if(gate.first>b.second){return query_join(plan,gate.kind,gate.second,gate.first);}
        if(gate.first==b.second){return gate.second;}
    }
    return query_merge_spines(plan,gate.kind,gate.first,gate.second);
}

u32 query_both_subset_possible(address plan,Span left,Span right) on cpu {
    bool left_has_facts=false;
    usize i=0u64;
    while(i<left.count){
        usize id=word_at(left,i);i+=1u64;
        NodeFields n=query_node(plan,id);
        if(n.kind==NodeKind::Facts){
            if(unsafe_position<OrderedTree>(n.facts).count!=0u64){left_has_facts=true;}
        }else if(query_contains(right,id)==0){
            return 0;
        }
    }
    if(!left_has_facts){return 1;}
    usize j=0u64;
    while(j<right.count){
        usize id=word_at(right,j);j+=1u64;
        NodeFields n=query_node(plan,id);
        if(n.kind==NodeKind::Facts&&unsafe_position<OrderedTree>(n.facts).count!=0u64){return 1;}
    }
    return 0;
}

struct QueryRoots {usize first;usize second;usize shared;u32 directions;};

u32 query_disjunction_absorbed(address plan,usize id,Span common) on cpu {
    if(query_node(plan,id).kind!=NodeKind::Either){return 0;}
    query_spine_terms(plan,id,NodeKind::Either,REQUIREMENTS);
    Span disjuncts=query_list(plan,REQUIREMENTS);
    usize i=0u64;
    while(i<disjuncts.count){
        if(query_contains(common,word_at(disjuncts,i))!=0){return 1;}
        i+=1u64;
    }
    return 0;
}

void query_filter_absorbed(address plan,usize list,Span common) on cpu {
    if(common.count==0u64){return;}
    Span items=query_list(plan,list);
    usize write=0u64;
    usize read=0u64;
    while(read<items.count){
        usize id=word_at(items,read);
        read+=1u64;
        if(query_disjunction_absorbed(plan,id,common)!=0){continue;}
        if(write!=read-1u64){set_word(items,write,id);}
        write+=1u64;
    }
    unsafe_position<TraversalStack>(query_list_slot(plan,list)).length=write;
}

QueryRoots query_conjunctions(address plan, usize first, usize second) on cpu {
 query_spine_terms(plan,first,NodeKind::Both,LEFT_TERMS);
 query_spine_terms(plan,second,NodeKind::Both,RIGHT_TERMS);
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
 while(a<left.count){query_list_push(plan,DELTA,word_at(left,a));a+=1u64;}
 while(b<right.count){query_list_push(plan,SUFFIX,word_at(right,b));b+=1u64;}
 let common=query_list(plan,COMMON);
 if(common.count!=0u64){
  query_filter_absorbed(plan,DELTA,common);
  query_filter_absorbed(plan,SUFFIX,common);
 }
 let remaining_left=query_list(plan,DELTA);
 let remaining_right=query_list(plan,SUFFIX);
 if(remaining_left.count==0u64&&remaining_right.count==0u64){
  return QueryRoots(0u64,0u64,NO_QUERY_NODE,0);
 }
 u32 can_left=query_both_subset_possible(plan,left,right);
 u32 can_right=query_both_subset_possible(plan,right,left);
 bool left_sub=false;
 bool right_sub=false;
 if(can_left!=0||can_right!=0){
  query_atoms(plan,left,LEFT_TERMS);
  query_atoms(plan,right,RIGHT_TERMS);
  left_sub=can_left!=0&&query_atoms_subset(plan,LEFT_TERMS,RIGHT_TERMS)!=0;
  right_sub=can_right!=0&&query_atoms_subset(plan,RIGHT_TERMS,LEFT_TERMS)!=0;
  if(left_sub&&right_sub){return QueryRoots(0u64,0u64,NO_QUERY_NODE,0);}
 }
 if(common.count==0u64){
  if(left_sub){return QueryRoots(first,second,NO_QUERY_NODE,1);}
  if(right_sub){return QueryRoots(second,first,NO_QUERY_NODE,1);}
  return QueryRoots(first,second,NO_QUERY_NODE,2);
 }
 let context=query_join_terms(plan,NodeKind::Both,common);
 if(remaining_left.count==0u64){
  return QueryRoots(context,query_join_terms(plan,NodeKind::Both,remaining_right),NO_QUERY_NODE,1);
 }
 if(remaining_right.count==0u64){
  return QueryRoots(context,query_join_terms(plan,NodeKind::Both,remaining_left),NO_QUERY_NODE,1);
 }
 let rem_l=query_join_terms(plan,NodeKind::Both,remaining_left);
 let rem_r=query_join_terms(plan,NodeKind::Both,remaining_right);
 if(left_sub){return QueryRoots(rem_l,rem_r,context,1);}
 if(right_sub){return QueryRoots(rem_r,rem_l,context,1);}
 return QueryRoots(rem_l,rem_r,context,2);
}

QueryRoots query_comparison(address plan,usize first,usize second) on cpu {
 query_spine_terms(plan,first,NodeKind::Either,LEFT_TERMS);
 query_spine_terms(plan,second,NodeKind::Either,RIGHT_TERMS);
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
  query_spine_terms(plan,word_at(older,i),NodeKind::Both,PATHS+i);
 }
 usize new_at=0u64;
 while(new_at<newer.count){
  usize i=new_at;new_at+=1u64;
  usize id=word_at(newer,i);
  if(query_contains(older,id)!=0){continue;}
  query_spine_terms(plan,id,NodeKind::Both,REQUIREMENTS);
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
                query_spine_terms(plan,node.first,split,LEFT_TERMS);
                query_spine_terms(plan,node.second,split,RIGHT_TERMS);
                Span left=query_list(plan,LEFT_TERMS);
                Span right=query_list(plan,RIGHT_TERMS);
                if(split==NodeKind::Both){
                    u32 can_left=query_both_subset_possible(plan,left,right);
                    u32 can_right=query_both_subset_possible(plan,right,left);
                    if(can_left!=0||can_right!=0){
                        query_atoms(plan,left,LEFT_TERMS);
                        query_atoms(plan,right,RIGHT_TERMS);
                        if(can_left!=0&&query_atoms_subset(plan,LEFT_TERMS,RIGHT_TERMS)!=0){
                            set_word(indices,source,node.first);continue;
                        }
                        if(can_right!=0&&query_atoms_subset(plan,RIGHT_TERMS,LEFT_TERMS)!=0){
                            set_word(indices,source,node.second);continue;
                        }
                    }
                }else{
                    if(query_subset(left,right)!=0){set_word(indices,source,node.first);continue;}
                    if(query_subset(right,left)!=0){set_word(indices,source,node.second);continue;}
                }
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

void query_plan_drop(address plan) on cpu {
    usize i=0u64;
    usize count=unsafe_position<QueryPlan>(plan).lists.length;
    while(i<count){
        traversal_stack_drop(unsafe_position<TraversalStack>(query_list_slot(plan,i)));
        i+=1u64;
    }
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).lists);
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).indices);
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).pending);
    traversal_stack_drop(unsafe_position<QueryPlan>(plan).seen);
    fact_tree_clear(query_atom_set(plan,0u64));
    fact_tree_clear(query_atom_set(plan,1u64));
    address gate_entries=unsafe_position<QueryPlan>(plan).gates.entries;
    if(gate_entries!=address()){free_bytes(gate_entries);}
}

extern "C" EquivalenceQuery prepare_equivalence_query(inout OrderedTree nodes,usize first,usize second) on cpu {
    usize count=nodes.count;
    TraversalStack empty=TraversalStack(address(),0u64,0u64);
    OrderedTree empty_tree=OrderedTree(address(),0u64,0u64,0u64);
    QueryPlan plan=QueryPlan(address_of(nodes),empty,empty,empty,empty,array<OrderedTree,2>(empty_tree,empty_tree),QueryGateTable(address(),0u64,0u64));
    address local=address_of(plan);
    QueryRoots roots=query_normalize(local,first,second,count);
    if(roots.directions==0){
        query_plan_drop(local);
        return EquivalenceQuery(ConditionNodes(address(),0u64),0u64,0u64,NO_QUERY_NODE,0);
    }
    PackedQuery packed=query_pack(local,roots);
    OrderedTree stored=unsafe_position<OrderedTree>(query_nodes(local));
    ConditionNodes packed_nodes=ConditionNodes(stored.records,stored.count);
    query_plan_drop(local);
    return EquivalenceQuery(packed_nodes,packed.first,packed.second,packed.shared,roots.directions);
}
