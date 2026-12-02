module bootstrap.condition_graph;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.proof_facts;
import bootstrap.numeric_bounds;
import bootstrap.common_facts;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

struct PostorderFrame { address source; u32 expanded; };

address stack_slot(address records,u64 index,u64 stride) on cpu {
    return unsafe_address(address_bits(records)+index*stride);
}

void stack_push<T>(inout TraversalStack stack,T value) on cpu {
    u64 stride=size_of<T>();
    if(stack.length==stack.capacity){
        u64 limit=9223372036854775807u64/stride;
        if(stack.length==limit){abort();return;}
        u64 capacity=stack.capacity==0u64?4u64:stack.length+min(stack.length,limit-stack.length);
        address records=stack.capacity==0u64
            ? HeapAlloc(GetProcessHeap(),0,capacity*stride)
            : HeapReAlloc(GetProcessHeap(),0,stack.records,capacity*stride);
        if(records==address()){abort();return;}
        stack.records=records;
        stack.capacity=capacity;
    }
    unsafe_position<T>(stack_slot(stack.records,stack.length,stride))=value;
    stack.length+=1u64;
}

T stack_pop<T>(inout TraversalStack stack) on cpu {
    stack.length-=1u64;
    return unsafe_position<T>(stack_slot(stack.records,stack.length,size_of<T>()));
}

extern "C" void clause_postorder_start(inout TraversalStack stack,address context,cfn<address,address> next) on cpu
    requires nonzero(next) {
    address root=next(context);
    while(root!=address()){
        stack_push(stack,PostorderFrame(root,0));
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
        PostorderFrame frame=stack_pop<PostorderFrame>(stack);
        // Descendants finish before this frame and cannot visit their ancestor.
        if(frame.expanded!=0){return frame.source;}
        if(completed(context,frame.source)!=0){continue;}
        SourceNode source=clause_source(frame.source);
        if(source.kind<2){return frame.source;}
        address right=source.kind==4&&source.truth==0 ? source.no : source.right;
        stack_push(stack,PostorderFrame(frame.source,1));
        stack_push(stack,PostorderFrame(right,0));
        stack_push(stack,PostorderFrame(source.left,0));
    }
    return address();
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

extern "C" void traversal_stack_drop(inout TraversalStack stack) on cpu {
    address records=stack.records;
    if(records!=address()){HeapFree(GetProcessHeap(),0,records);}
}

usize word_at(Span span,usize index) on cpu {
 return unsafe_position<usize>(unsafe_address(address_bits(span.data)+u64(index)*8u64));
}
struct Graph { ConditionNodes nodes; address offsets; address parents; address values; };

address parent_address(address rows,usize index) on cpu {
 return stack_slot(rows,index,size_of<usize>());
}

address query_storage(u64 bytes) on cpu {
 address storage=HeapAlloc(GetProcessHeap(),8,bytes);
 if(storage==address()){abort();}
 return storage;
}

void write_parent(Graph graph,usize child,usize parent) on cpu {
 address offset=parent_address(graph.offsets,child);
 usize index=unsafe_position<usize>(offset)-1u64;
 unsafe_position<usize>(offset)=index;
 unsafe_position<usize>(parent_address(graph.parents,index))=parent;
}

Graph connect_parents(ConditionNodes nodes) on cpu {
 usize slots=nodes.count+1u64;
 u64 offsets_bytes=slots*size_of<usize>();
 address offsets=query_storage(offsets_bytes+nodes.count);
 usize index=0u64;
 while(index<nodes.count){
  NodeFields node=condition_fields(nodes,index);
  if(u32(node.kind)>=2){
   unsafe_position<usize>(parent_address(offsets,node.first))+=1u64;
   unsafe_position<usize>(parent_address(offsets,node.second))+=1u64;
  }
  index+=1u64;
 }
 usize end=0u64;
 index=0u64;
 while(index<nodes.count){
  address offset=parent_address(offsets,index);
  end+=unsafe_position<usize>(offset);
  unsafe_position<usize>(offset)=end;
  index+=1u64;
 }
 unsafe_position<usize>(parent_address(offsets,nodes.count))=end;
 address parents=end==0u64 ? address() : query_storage(end*size_of<usize>());
 address values=stack_slot(offsets,offsets_bytes,1u64);
 Graph graph=Graph(nodes,offsets,parents,values);
 // Fill backwards so each segment preserves the original parent order.
 while(index!=0u64){
  index-=1u64;
  NodeFields node=condition_fields(nodes,index);
  if(u32(node.kind)>=2){
   write_parent(graph,node.second,index);
   write_parent(graph,node.first,index);
  }
 }
 return graph;
}

void drop_query_graph(Graph graph) on cpu {
 if(graph.parents!=address()){HeapFree(GetProcessHeap(),0,graph.parents);}
 HeapFree(GetProcessHeap(),0,graph.offsets);
}

void seed_query(address context,ConditionNodes nodes,cfn<void,address,usize,u32> push) on cpu
 requires nonzero(push) {
 usize id=0u64;
 while(id<nodes.count){
  NodeFields node=condition_fields(nodes,id);
  if(node.kind==NodeKind::Impossible){push(context,id,0);}
  else if(node.kind==NodeKind::Facts&&unsafe_position<OrderedTree>(node.facts).count==0u64){
   push(context,id,1);
  }
  id+=1u64;
 }
}

u32 value_at(address values,usize index) on compute {
 return u32(unsafe_position<u8>(unsafe_address(address_bits(values)+u64(index))));
}
void set_value(address values,usize index,u32 value) on compute {
 unsafe_position<u8>(unsafe_address(address_bits(values)+u64(index)))=u8(value);
}

u32 propagate(address context,Graph graph,Host host) on cpu
 requires nonzero(host.pending_push) requires nonzero(host.pending_pop)
 requires nonzero(host.trail_push) {
 address values=graph.values;
 while(true){
  Assignment assignment=host.pending_pop(context);
  if(assignment.present==0){return 1;}
  usize id=assignment.node;u32 truth=assignment.truth+1;
  u32 old=value_at(values,id);
  if(old!=0){if(old!=truth){return 0;}continue;}
  set_value(values,id,truth);host.trail_push(context,id);
  NodeFields node=condition_fields(graph.nodes,id);
  usize start=unsafe_position<usize>(parent_address(graph.offsets,id));
  usize limit=unsafe_position<usize>(parent_address(graph.offsets,id+1u64));
  usize own=u32(node.kind)>=2 ? 1u64 : 0u64;
  usize at=0u64;
  while(at<own+limit-start){
   usize parent=at<own ? id : unsafe_position<usize>(parent_address(graph.parents,start+at-own));
   NodeFields gate=condition_fields(graph.nodes,parent);u32 either=gate.kind==NodeKind::Either ? 2 : 1;
   u32 left=value_at(values,gate.first);u32 right=value_at(values,gate.second);
   u32 result=0;
   if(left==either||right==either){result=either;}
   else if(left!=0&&right!=0){result=3-either;}
   u32 required=value_at(values,parent);
   if(required!=0&&result!=0){if(required!=result){return 0;}}
   else if(required==0&&result!=0){host.pending_push(context,parent,result-1);}
   else if(required!=0){
    if(left==0&&(required!=either||right!=0)){host.pending_push(context,gate.first,required-1);}
    if(right==0&&(required!=either||left!=0)){host.pending_push(context,gate.second,required-1);}
   }
   at+=1u64;
  }
 }
}

u32 query_search(usize first,usize second,u32 right_truth,address context,Graph graph,Host host) on cpu
 requires nonzero(host.pending_push) requires nonzero(host.pending_pop) requires nonzero(host.pending_clear)
 requires nonzero(host.trail_push) requires nonzero(host.trail_pop) requires nonzero(host.trail)
 requires nonzero(host.additions) requires nonzero(host.undo_addition) requires nonzero(host.add_leaf)
 requires nonzero(host.contradictory) requires nonzero(host.add_next) requires nonzero(host.begin_facts)
 requires nonzero(host.next_fact) requires nonzero(host.set_next_fact)
 requires nonzero(host.facts.compare) requires nonzero(host.remaining)
 requires nonzero(host.push_clause) requires nonzero(host.push_fact) requires nonzero(host.pop_alternative) {
 address values=graph.values;usize at=0u64;
 seed_query(context,graph.nodes,host.pending_push);
 host.pending_push(context,first,1);host.pending_push(context,second,right_truth);
 usize consumed=0u64;usize negative=0u64;usize choice=0u64;
 while(true){
  if(propagate(context,graph,host)!=0){
   usize before=host.additions(context);Span trail=host.trail(context);
   at=consumed;
   while(at<trail.count){
    usize id=word_at(trail,at);NodeFields node=condition_fields(graph.nodes,id);
    if(value_at(values,id)==2&&node.kind==NodeKind::Facts){host.add_leaf(context,node.facts);}
    at+=1u64;
   }
   u32 remaining=host.add_next(context);consumed=trail.count;
   if(host.additions(context)==before||host.contradictory(context)==0){
    u32 chosen=0;
    // A false leaf already constrains this path before any further gate choice.
    u32 found=remaining;
    if(found==0){
     while(negative<trail.count){
      usize id=word_at(trail,negative);negative+=1u64;
      NodeFields node=condition_fields(graph.nodes,id);
      if(node.kind==NodeKind::Facts&&value_at(values,id)==1){
       host.begin_facts(context,node.facts);found=1;break;
      }
     }
    }
    if(found!=0){
     while(true){
      address fact=host.next_fact(context);
      if(address_bits(fact)==0u64){break;}
      FactView negated=negated_fact(inspect_fact(fact),host.facts);
      if(negated.present!=0){
       host.set_next_fact(context,negated);
       if(host.remaining(context)!=0u64){
        host.push_fact(context,fact,Checkpoint(trail.count,host.additions(context),negative,choice));
       }
       chosen=1;break;
      }
     }
     if(chosen!=0){continue;}
    }else{
     // Assignments already scanned remain fixed until a rollback.
     at=choice;
     while(at<trail.count){
      usize id=word_at(trail,at);NodeFields node=condition_fields(graph.nodes,id);u32 either=node.kind==NodeKind::Either ? 1 : 0;
      if(u32(node.kind)>=2&&value_at(values,id)==either+1
         &&value_at(values,node.first)==0&&value_at(values,node.second)==0){
       Checkpoint checkpoint=Checkpoint(trail.count,host.additions(context),negative,at);
       host.push_clause(context,node.first,1-either,checkpoint);
       host.pending_push(context,node.first,either);chosen=1;break;
      }
      at+=1u64;
     }
     choice=at+u64(chosen);
     if(chosen==0){return 1;}
     continue;
    }
   }
  }
  Alternative alternative=host.pop_alternative(context);
  if(alternative.kind==0){return 0;}
  host.pending_clear(context);
  Span trail=host.trail(context);usize count=trail.count;
  while(count>alternative.checkpoint.nodes){
   usize id=host.trail_pop(context);set_value(values,id,0);count-=1u64;
  }
  count=host.additions(context);
  while(count>alternative.checkpoint.facts){host.undo_addition(context);count-=1u64;}
  consumed=alternative.checkpoint.nodes;negative=alternative.checkpoint.negative;choice=alternative.checkpoint.choice;
  if(alternative.kind==1){host.pending_push(context,alternative.node,alternative.truth);}
 }
}

extern "C" u32 overlap(usize first,usize second,u32 right_truth,address context,ConditionNodes nodes,Host host) on cpu
 requires nonzero(host.pending_push) requires nonzero(host.pending_pop) requires nonzero(host.pending_clear)
 requires nonzero(host.trail_push) requires nonzero(host.trail_pop) requires nonzero(host.trail)
 requires nonzero(host.additions) requires nonzero(host.undo_addition) requires nonzero(host.add_leaf)
 requires nonzero(host.contradictory) requires nonzero(host.add_next) requires nonzero(host.begin_facts)
 requires nonzero(host.next_fact) requires nonzero(host.set_next_fact)
 requires nonzero(host.facts.compare) requires nonzero(host.remaining)
 requires nonzero(host.push_clause) requires nonzero(host.push_fact) requires nonzero(host.pop_alternative) {
 Graph graph=connect_parents(nodes);
 u32 found=query_search(first,second,right_truth,context,graph,host);
 drop_query_graph(graph);
 return found;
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
    address graph;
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
    return address_of(unsafe_position<CanonicalGraph>(unsafe_position<QueryPlan>(plan).graph).nodes);
}

NodeFields query_node(address plan,usize id) on cpu {
    return condition_node_at(unsafe_position<QueryPlan>(plan).graph,id);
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

void query_terms(address plan,usize root,NodeKind kind,usize list) on cpu {
    address output=query_list_slot(plan,list);
    unsafe_position<TraversalStack>(output).length=0u64;
    address pending=address_of(unsafe_position<QueryPlan>(plan).pending);
    address seen=unsafe_position<QueryPlan>(plan).seen.records;
    query_enqueue(seen,pending,root);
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

struct QueryRoots {usize first;usize second;u32 directions;};

QueryRoots query_comparison(address plan,usize first,usize second,usize count) on cpu {
 query_terms(plan,first,NodeKind::Either,LEFT_TERMS);
 query_terms(plan,second,NodeKind::Either,RIGHT_TERMS);
 Span older=query_list(plan,LEFT_TERMS);Span newer=query_list(plan,RIGHT_TERMS);
 usize narrower=first;
 if(query_subset(older,newer)==0){
  if(query_subset(newer,older)==0){return QueryRoots(first,second,2);}
  Span swap=older;older=newer;newer=swap;narrower=second;
 }
 // All old disjuncts must be false in the only remaining direction.
 query_lists(plan,PATHS+older.count);
 usize old_at=0u64;
 while(old_at<older.count){
  usize i=old_at;old_at+=1u64;
  query_terms(plan,word_at(older,i),NodeKind::Both,PATHS+i);
 }
 usize new_at=0u64;
 while(new_at<newer.count){
  usize i=new_at;new_at+=1u64;
  usize id=word_at(newer,i);
  if(query_contains(older,id)!=0){continue;}
  query_terms(plan,id,NodeKind::Both,REQUIREMENTS);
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
 if(difference.count==0u64){return QueryRoots(0u64,0u64,0);}
 usize gate_at=0u64;
 while(gate_at<count){
  usize i=gate_at;gate_at+=1u64;
  NodeFields node=query_node(plan,i);
  if(u32(node.kind)>=2){
   address gates=address_of(unsafe_position<QueryPlan>(plan).gates);
   QueryGate key=query_gate_key(node,i);
   OrderedPlace place=ordered_tree_seek(gates,size_of<QueryGateRow>(),address_of(key),c_function(query_gate_order));
   query_store_gate(gates,place,key);
  }
 }
 usize delta=query_join_terms(plan,NodeKind::Either,difference);
 if(older.count==1u64){return QueryRoots(delta,narrower,1);}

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
 if(common.count==0u64){return QueryRoots(delta,narrower,1);}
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
  if(residual==NO_QUERY_NODE){return QueryRoots(delta,prefix,1);}
  query_list_push(plan,SUFFIX,residual);
 }
 usize suffix=query_join_terms(plan,NodeKind::Either,query_list(plan,SUFFIX));
 return QueryRoots(delta,query_join(plan,NodeKind::Both,prefix,suffix),1);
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
                query_terms(plan,node.first,split,LEFT_TERMS);
                query_terms(plan,node.second,split,RIGHT_TERMS);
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
            query_write(plan,source,node);
        }
        set_word(indices,source,source);
    }
    usize left=word_at(indices,first);
    usize right=word_at(indices,second);
    if(left==right){return QueryRoots(0u64,0u64,0);}
    return query_comparison(plan,left,right,count);
}

struct PackedQuery { usize first; usize second; };

PackedQuery query_pack(address plan,QueryRoots roots) on cpu {
    address nodes=query_nodes(plan);
    usize count=unsafe_position<OrderedTree>(nodes).count;
    Span indices=query_indices(plan,count);
    set_word(indices,roots.first,1u64);
    set_word(indices,roots.second,1u64);
    usize remaining=count;
    while(remaining!=0u64){
        remaining-=1u64;
        if(word_at(indices,remaining)==0u64){continue;}
        NodeFields node=query_node(plan,remaining);
        if(u32(node.kind)>=2){
            set_word(indices,node.first,1u64);
            set_word(indices,node.second,1u64);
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
    return PackedQuery(word_at(indices,roots.first),word_at(indices,roots.second));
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

extern "C" u32 equivalent(usize first,usize second,address nodes,address context,
    Host host,cfn<void,address> reset) on cpu
 requires nonzero(host.pending_push) requires nonzero(host.pending_pop) requires nonzero(host.pending_clear)
 requires nonzero(host.trail_push) requires nonzero(host.trail_pop) requires nonzero(host.trail)
 requires nonzero(host.additions) requires nonzero(host.undo_addition) requires nonzero(host.add_leaf)
 requires nonzero(host.contradictory) requires nonzero(host.add_next) requires nonzero(host.begin_facts)
 requires nonzero(host.next_fact) requires nonzero(host.set_next_fact)
 requires nonzero(host.facts.compare) requires nonzero(host.remaining)
 requires nonzero(host.push_clause) requires nonzero(host.push_fact) requires nonzero(host.pop_alternative)
 requires nonzero(reset) {
    usize count=condition_seal(nodes).count;
    TraversalStack empty=TraversalStack(address(),0u64,0u64);
    OrderedTree empty_tree=OrderedTree(address(),0u64,0u64,0u64);
    QueryPlan plan=QueryPlan(nodes,empty,empty,empty,empty,array<OrderedTree,2>(empty_tree,empty_tree),empty_tree);
    usize i=0u64;
    while(i<count){
        stack_push(plan.seen,u8(0));
        i+=1u64;
    }
    address local=address_of(plan);
    QueryRoots roots=query_normalize(local,first,second,count);
    if(roots.directions==0){
        query_drop(local);
        return 1;
    }
    PackedQuery packed=query_pack(local,roots);
    OrderedTree stored=unsafe_position<OrderedTree>(query_nodes(local));
    ConditionNodes packed_nodes=ConditionNodes(stored.records,stored.count);
    query_drop(local);
    Graph graph=connect_parents(packed_nodes);
    u32 different=query_search(packed.first,packed.second,0,context,graph,host);
    if(different!=0||roots.directions==1){
        drop_query_graph(graph);
        return u32(different==0);
    }
    Span assigned=host.trail(context);
    usize at=assigned.count;
    while(at>0u64){
        at-=1u64;
        set_value(graph.values,word_at(assigned,at),0);
    }
    reset(context);
    different=query_search(packed.second,packed.first,0,context,graph,host);
    drop_query_graph(graph);
    return u32(different==0);
}

NodeFields condition_fields(ConditionNodes nodes,usize index) on compute {
 return unsafe_position<NodeFields>(unsafe_address(address_bits(nodes.fields)+u64(index)*size_of<NodeFields>()));
}
extern "C" void missing_call_bounds(address source,address candidates,address missing) on cpu {
    TraversalStack pending=TraversalStack(address(),0u64,0u64);
    CanonicalGraph graph=CanonicalGraph(OrderedTree(address(),0u64,0u64,0u64),IdentityTable(address(),0u64,0u64));
    let owner=address_of(graph);
    let storage=address_of(pending);
    stack_push(pending,PostorderFrame(source,0));
    condition_node_ids(storage,owner,0);
    traversal_stack_drop(unsafe_position<TraversalStack>(storage));
    let root=condition_node_index(owner,numbered_clause_key(source));
    let nodes=condition_seal(owner);

    let heap=GetProcessHeap();
    let covered=HeapAlloc(heap,0,(root+1u64)*size_of<u64>());
    if(covered==address()){abort();return;}
    FactCursor cursor=fact_tree_cursor(candidates);
    u64 remaining=unsafe_position<OrderedTree>(candidates).count;
    while(remaining!=0u64){
        u64 count=min(remaining,64u64);
        usize index=0u64;
        while(index<=root){
            NodeFields node=condition_fields(nodes,index);
            u64 mask=0u64;
            if(node.kind==NodeKind::Impossible){
                mask=~0u64;
            }else if(node.kind==NodeKind::Facts){
                FactCursor leaf=cursor;
                u64 bit=0u64;
                while(bit<count){
                    address key=fact_tree_next(candidates,address_of(leaf),0);
                    if(fact_tree_contains(node.facts,key)!=0){mask|=1u64<<bit;}
                    bit+=1u64;
                }
            }else{
                u64 left=unsafe_position<u64>(stack_slot(covered,node.first,8u64));
                u64 right=unsafe_position<u64>(stack_slot(covered,node.second,8u64));
                mask=node.kind==NodeKind::Either ? left&right : left|right;
            }
            unsafe_position<u64>(stack_slot(covered,index,8u64))=mask;
            index+=1u64;
        }
        u64 known=unsafe_position<u64>(stack_slot(covered,root,8u64));
        u64 bit=0u64;
        while(bit<count){
            address key=fact_tree_next(candidates,address_of(cursor),0);
            if((known&(1u64<<bit))==0u64){fact_tree_insert(missing,key);}
            bit+=1u64;
        }
        remaining-=count;
    }
    HeapFree(heap,0,covered);
    condition_graph_drop(owner);
}

struct RequiredValue { address payload; u32 owned; };
struct RequiredInput {
 address environment;
 address roots;
 EqualityMembers members;
};
enum RequiredState:u32 { Pending=0; Impossible=1; Ready=2; };
struct RequiredSlot { usize users; usize remaining; RequiredState state; RequiredState additions; RequiredValue value; };
struct RequiredGraph { ConditionNodes nodes; address slots; };
struct RequiredQuery { RequiredGraph graph; TraversalStack pending; usize root; };

extern "C" address required_create(ConditionNodes nodes) on cpu {
 address query=query_storage(size_of<RequiredQuery>()+nodes.count*size_of<RequiredSlot>());
 address slots=stack_slot(query,1u64,size_of<RequiredQuery>());
 unsafe_position<RequiredQuery>(query).graph=RequiredGraph(nodes,slots);
 return query;
}

extern "C" void required_drop(address query) on cpu {
 traversal_stack_drop(unsafe_position<RequiredQuery>(query).pending);
 HeapFree(GetProcessHeap(),0,query);
}

address required_slot(RequiredGraph graph,usize index) on compute {
 return unsafe_address(address_bits(graph.slots)+u64(index)*size_of<RequiredSlot>());
}
u32 required_consume(address slot) on compute {
 usize remaining=unsafe_position<RequiredSlot>(slot).remaining-1u64;
 unsafe_position<RequiredSlot>(slot).remaining=remaining;
 return remaining==0u64 ? 1 : 0;
}
RequiredState required_state(u32 present) on compute {
 return present!=0 ? RequiredState::Ready : RequiredState::Impossible;
}
void required_add_user(RequiredGraph graph,inout TraversalStack pending,usize id) on cpu {
 address slot=required_slot(graph,id);
 usize users=unsafe_position<RequiredSlot>(slot).users;
 if(users==0u64){stack_push(pending,id);}
 unsafe_position<RequiredSlot>(slot).users=users+1u64;
}

void required_select(RequiredGraph graph,inout TraversalStack pending,usize root) on cpu {
 // The prefix is the previous root's reachable nodes. The solver has consumed their values.
 usize at=0u64;
 while(at<pending.length){
  usize id=word_at(Span(pending.records,pending.length),at);
  unsafe_position<RequiredSlot>(required_slot(graph,id)).users=0u64;
  at+=1u64;
 }
 pending.length=0u64;
 required_add_user(graph,pending,root);
 at=0u64;
 while(at<pending.length){
  usize id=word_at(Span(pending.records,pending.length),at);
  NodeFields node=condition_fields(graph.nodes,id);
  if(node.kind==NodeKind::Both||node.kind==NodeKind::Either){
   required_add_user(graph,pending,node.first);
   required_add_user(graph,pending,node.second);
  }
  at+=1u64;
 }
}

extern "C" void required_prepare(address query,usize root) on cpu {
 let graph=unsafe_position<RequiredQuery>(query).graph;
 unsafe_position<RequiredQuery>(query).root=root;
 required_select(graph,unsafe_position<RequiredQuery>(query).pending,root);
}

RequiredValue required_empty() on cpu { return RequiredValue(address(), 0); }

address required_facts(RequiredValue value) on cpu {
    return value.owned != 0 ? query_facts_read(value.payload) : value.payload;
}

void release_required(RequiredValue value) on cpu {
    if (value.owned != 0) { clause_release(value.payload); }
}

void discard_required(address slot) on cpu {
    release_required(unsafe_position<RequiredSlot>(slot).value);
    unsafe_position<RequiredSlot>(slot).value = required_empty();
}

RequiredValue take_required(address slot,u32 last) on cpu {
    let value = unsafe_position<RequiredSlot>(slot).value;
    if (last != 0) { unsafe_position<RequiredSlot>(slot).value = required_empty(); }
    else if (value.owned != 0) { clause_retain(value.payload); }
    return value;
}

void store_required(address slot,RequiredValue value) on cpu {
    unsafe_position<RequiredSlot>(slot).value = value;
    unsafe_position<RequiredSlot>(slot).state = required_state(u32(value.payload != address()));
}

void collect_required(address left,address right,u32 operation,address output) on cpu {
    array<FactCursor,2> cursors = array<FactCursor,2>(fact_tree_cursor(left), fact_tree_cursor(right));
    fact_tree_collect_merge(left, right, address_of(cursors[0]), operation, output);
}

RequiredValue required_leaf_value(address environment,address facts) on cpu {
    if (fact_tree_relation(facts, environment, 0) != 0) {
        return cross_conflict(environment, facts, 0) == 0 ? RequiredValue(facts, 0) : required_empty();
    }
    OrderedTree result = OrderedTree(address(), 0u64, 0u64, 0u64);
    let output = address_of(result);
    collect_required(facts, environment, 2, output);
    if (cross_conflict(environment, output, 0) != 0) {
        fact_tree_clear(output);
        return required_empty();
    }
    return RequiredValue(clause_facts(output), 1);
}

void append_required(address output,address source) on cpu {
    FactCursor cursor = fact_tree_cursor(source);
    while (true) {
        let key = fact_tree_next(source, address_of(cursor), 0);
        if (key == address()) { break; }
        fact_tree_insert(output, key);
    }
}

RequiredValue required_union_values(RequiredValue left,RequiredValue right) on cpu {
    let a = required_facts(left);
    let b = required_facts(right);
    if (fact_tree_relation(a, b, 1) != 0) { release_required(left); return right; }
    if (fact_tree_relation(b, a, 1) != 0) { release_required(right); return left; }
    if (cross_conflict(a, b, 1) != 0) {
        release_required(left);
        release_required(right);
        return required_empty();
    }
    let swap = unsafe_position<OrderedTree>(a).count < unsafe_position<OrderedTree>(b).count;
    let larger = swap ? right : left;
    let smaller = swap ? left : right;
    if (larger.owned != 0) {
        let unique = query_facts_make_unique(larger.payload);
        append_required(unique.facts, required_facts(smaller));
        release_required(smaller);
        return RequiredValue(unique.owner, 1);
    }
    OrderedTree result = OrderedTree(address(), 0u64, 0u64, 0u64);
    collect_required(a, b, 0, address_of(result));
    release_required(left);
    release_required(right);
    return RequiredValue(clause_facts(address_of(result)), 1);
}

CommonSide required_common_side(RequiredValue value) on cpu {
    let writable = value.owned != 0 ? query_facts_unique(value.payload) : address();
    return CommonSide(writable == address() ? required_facts(value) : writable, u32(writable != address()));
}

struct RequiredCommon { RequiredValue value; address shared; };

RequiredCommon required_common_values(RequiredInput input,address cache,RequiredValue left,RequiredValue right) on cpu {
    if (left.payload == address()) { return RequiredCommon(right, cache); }
    if (right.payload == address()) { return RequiredCommon(left, cache); }
    address shared = cache;
    let cached = shared == address() ? address() : query_facts_read(shared);
    OrderedTree created = OrderedTree(address(), 0u64, 0u64, 0u64);
    let new_cache = shared == address() && unsafe_position<OrderedTree>(input.roots).count != 0u64 ? address_of(created) : address();
    OrderedTree result = OrderedTree(address(), 0u64, 0u64, 0u64);
    let fold = fold_disjunction(DisjunctionInput(input.environment, input.roots, input.members,
        required_common_side(left), required_common_side(right), cached, new_cache), address_of(result));
    if (fold.cache_created != 0) { shared = clause_facts(address_of(created)); }
    if (fold.kind == CommonResultKind::Left) { release_required(right); return RequiredCommon(left, shared); }
    if (fold.kind == CommonResultKind::Right) { release_required(left); return RequiredCommon(right, shared); }
    release_required(left);
    release_required(right);
    if (fold.kind == CommonResultKind::Shared) {
        clause_retain(shared);
        return RequiredCommon(RequiredValue(shared, 1), shared);
    }
    return RequiredCommon(RequiredValue(clause_facts(address_of(result)), 1), shared);
}

RequiredState required_additions(address slot,RequiredInput input) on cpu {
    let facts = required_facts(unsafe_position<RequiredSlot>(slot).value);
    if (unsafe_position<RequiredSlot>(slot).users == 1u64) {
        return required_state(u32(contradictory_facts(facts) == 0 && cross_conflict(input.environment, facts, 0) == 0));
    }
    RequiredState additions = unsafe_position<RequiredSlot>(slot).additions;
    if (additions == RequiredState::Pending) {
        additions = required_state(u32(contradictory_facts(facts) == 0 && cross_conflict(input.environment, facts, 0) == 0));
        unsafe_position<RequiredSlot>(slot).additions = additions;
    }
    return additions;
}
void required_abandon(RequiredGraph graph,inout TraversalStack pending,usize index) on cpu {
 usize before=pending.length;
 stack_push(pending,index);
 while(pending.length>before){
  usize id=stack_pop<usize>(pending);
  address slot=required_slot(graph,id);
  if(required_consume(slot)==0){continue;}
  RequiredState state=unsafe_position<RequiredSlot>(slot).state;
  if(state==RequiredState::Ready){discard_required(slot);}
  if(state==RequiredState::Pending){
   NodeFields node=condition_fields(graph.nodes,id);
   if(node.kind==NodeKind::Both||node.kind==NodeKind::Either){stack_push(pending,node.first);stack_push(pending,node.second);}
  }
 }
}
address required_step(RequiredGraph graph,inout TraversalStack pending,RequiredInput input,address cache) on cpu {
 address shared=cache;
  usize id=stack_pop<usize>(pending);
  address slot=required_slot(graph,id);
  if(unsafe_position<RequiredSlot>(slot).state!=RequiredState::Pending){return shared;}
  NodeFields node=condition_fields(graph.nodes,id);
  if(node.kind==NodeKind::Impossible){unsafe_position<RequiredSlot>(slot).state=RequiredState::Impossible;return shared;}
  if(node.kind==NodeKind::Facts){
   store_required(slot, required_leaf_value(input.environment,node.facts));return shared;
  }
  address left=required_slot(graph,node.first);
  RequiredState a=unsafe_position<RequiredSlot>(left).state;
  if(a==RequiredState::Pending){stack_push(pending,id);stack_push(pending,node.first);return shared;}
  if(node.kind==NodeKind::Both&&a==RequiredState::Impossible){
   u32 last=required_consume(left);
   required_abandon(graph,pending,node.second);
   unsafe_position<RequiredSlot>(slot).state=RequiredState::Impossible;return shared;
  }
  address right=required_slot(graph,node.second);
  RequiredState b=unsafe_position<RequiredSlot>(right).state;
  if(b==RequiredState::Pending){stack_push(pending,id);stack_push(pending,node.second);return shared;}
  u32 valid=1;
  if(node.kind==NodeKind::Both){
   if(b!=RequiredState::Ready){valid=0;}
   else if(condition_fields(graph.nodes,node.first).kind==NodeKind::Either&&
       required_additions(left,input)==RequiredState::Impossible){valid=0;}
   else if(condition_fields(graph.nodes,node.second).kind==NodeKind::Either&&
       required_additions(right,input)==RequiredState::Impossible){valid=0;}
  }
  u32 left_last=required_consume(left);u32 right_last=required_consume(right);
  if(node.kind==NodeKind::Either){
   let first=take_required(left,left_last);
   let second=take_required(right,right_last);
   let result=required_common_values(input,shared,first,second);
   shared=result.shared;
   store_required(slot,result.value);
  }
  else if(valid!=0){
   let first=take_required(left,left_last);
   let second=take_required(right,right_last);
   store_required(slot, required_union_values(first,second));
  }
  else{
   if(left_last!=0){discard_required(left);}
   if(right_last!=0&&b==RequiredState::Ready){discard_required(right);}
   unsafe_position<RequiredSlot>(slot).state=RequiredState::Impossible;
  }
 return shared;
}

RequiredValue required_run(RequiredGraph graph,inout TraversalStack pending,usize index,RequiredInput input) on cpu {
 // Evaluation uses the suffix and leaves the reachable prefix for the next environment.
 usize prepared=pending.length;
 usize at=0u64;
 while(at<prepared){
  usize id=word_at(Span(pending.records,prepared),at);
  address slot=required_slot(graph,id);
  unsafe_position<RequiredSlot>(slot).remaining=unsafe_position<RequiredSlot>(slot).users;
  unsafe_position<RequiredSlot>(slot).state=RequiredState::Pending;
  unsafe_position<RequiredSlot>(slot).additions=RequiredState::Pending;
  at+=1u64;
 }
 address shared=address();
 stack_push(pending,index);
 while(pending.length>prepared){
  shared=required_step(graph,pending,input,shared);
 }
 let root=required_slot(graph,index);
 let result=take_required(root,required_consume(root));
 if(shared!=address()){clause_release(shared);}
 return result;
}

RequiredValue required_evaluate(address query,RequiredInput input) on cpu {
 let graph=unsafe_position<RequiredQuery>(query).graph;
 let root=unsafe_position<RequiredQuery>(query).root;
 return required_run(graph,unsafe_position<RequiredQuery>(query).pending,root,input);
}

address extend_required_environment(address environment,address output,address additions) on cpu {
    if (unsafe_position<OrderedTree>(additions).count == 0u64) { return environment; }
    if (environment != output) { fact_tree_copy(environment, output); }
    FactCursor cursor = fact_tree_cursor(additions);
    while (true) {
        let key = fact_tree_next(additions, address_of(cursor), 0);
        if (key == address()) { return output; }
        fact_tree_insert(output, key);
    }
}

bool required_has_computed(address facts) on cpu {
    FactCursor cursor = fact_tree_cursor(facts);
    while (true) {
        let fact = fact_tree_next(facts, address_of(cursor), 0);
        if (fact == address()) { return false; }
        if (unsafe_position<FactKind>(fact) == FactKind::Index) {
            let domain = read_fact_fields(fact).payload;
            if (unsafe_position<DomainKind>(domain) == DomainKind::Computed) { return true; }
        }
    }
}

address project_required_environment(address environment,address output,address roots,EqualityMembers members) on cpu {
    if (members.count == 0u64) { return environment; }
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    let empty_tree = address_of(empty);
    let projection = address_of(projected);
    project_alias_facts(environment, empty_tree, roots, members, empty_tree, projection);
    let result = extend_required_environment(environment, output, projection);
    fact_tree_clear(projection);
    return result;
}

extern "C" u32 required_fact_closure(address query,address input,address output,address roots,
    cfn<u32,address,address,address> numeric) on cpu requires nonzero(numeric) {
    address environment = input;
    while (true) {
        let members = build_equality_members(roots);
        environment = project_required_environment(environment, output, roots, members);
        let value = required_evaluate(query, RequiredInput(environment, roots, members));
        release_equality_members(members.records);
        let additions = required_facts(value);
        if (additions == address()) { return 0; }

        let added = unsafe_position<OrderedTree>(additions).count != 0u64;
        if (added) {
            let close_roots = extend_equality_roots(roots, additions) != 0 || required_has_computed(additions);
            if (unsafe_position<OrderedTree>(environment).count == 0u64) {
                if (value.owned != 0) {
                    OrderedTree adopted = OrderedTree(address(), 0u64, 0u64, 0u64);
                    query_facts_take(value.payload, address_of(adopted));
                    fact_tree_clear(output);
                    unsafe_position<OrderedTree>(output) = adopted;
                    environment = output;
                } else {
                    environment = additions;
                }
            } else {
                environment = extend_required_environment(environment, output, additions);
                release_required(value);
            }
            if (close_roots) { close_computed_facts(roots, environment, address()); }
        } else { release_required(value); }

        OrderedTree numeric_facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        let numeric_slot = address_of(numeric_facts);
        if (numeric(roots, environment, numeric_slot) == 0) { return 0; }
        let numeric_added = numeric_facts.count != 0u64;
        environment = extend_required_environment(environment, output, numeric_slot);
        fact_tree_clear(numeric_slot);
        if (!added && !numeric_added) {
            if (environment != output) { fact_tree_copy(environment, output); }
            return 1;
        }
        if (contradictory_with_roots(environment, roots) != 0) { return 0; }
    }
}

FactView fact_equal(FactView value,i32 order) on cpu {
 FactView key=value;key.kind=FactKind::Equal;
 if(order>i32(0)){address first=key.first;key.first=key.second;key.second=first;}
 return key;
}
u32 cross_contains(address tree,FactView view) on cpu {
 return fact_tree_contains_view(tree,address_of(view));
}
bool cross_range(address tree,FactView first,FactView last,u32 exclude_first,u32 exclude_last) on cpu {
 return fact_tree_range_contains_view(tree,FactBound(address_of(first),exclude_first),FactBound(address_of(last),exclude_last));
}
bool integer_limit_excludes_zero(FactView limit) on cpu {
 FactScalarView scalar=inspect_fact_scalar(limit.scalar);
 return scalar.kind<2&&(limit.kind==FactKind::Minimum ? limit.value>scalar.bias : limit.value<scalar.bias);
}

bool cross_zero_excluded(address tree,FactView zero,FactKind kind,u32 reverse) on cpu {
 // Bound keys are compared by their physical scalar byte after the identity.
 u8 first=u8(0);
 u8 last=u8(255);
 FactView lower=zero;lower.kind=kind;lower.scalar=address_of(first);
 FactView upper=lower;upper.scalar=address_of(last);upper.value=~0u64;
 FactKey low_key;
 FactKey high_key;
 address low=unsafe_address(address_bits(address_of(low_key)));
 address high=unsafe_address(address_bits(address_of(high_key)));
 materialize_fact(lower,low);
 materialize_fact(upper,high);
 FactCursor cursor=fact_tree_range(tree,FactBound(low,0),FactBound(high,0));
 while(true){
  address row=fact_tree_next(tree,address_of(cursor),reverse);
  if(row==address()){return false;}
  if(integer_limit_excludes_zero(read_fact_fields(row))){return true;}
 }
}
extern "C" u32 cross_conflict(address left,address right,u32 may_share) on cpu {
 bool left_smaller=unsafe_position<OrderedTree>(left).count<unsafe_position<OrderedTree>(right).count;
 address side=left_smaller ? left : right;
 address other=left_smaller ? right : left;
 FactCursor cursor=fact_tree_cursor(side);
 array<u8,4> integers=array<u8,4>(u8(u32(BuiltinScalar::U32)),u8(u32(BuiltinScalar::I32)),u8(u32(BuiltinScalar::U64)),u8(u32(BuiltinScalar::I64)));
 while(true){
  address original=fact_tree_next(side,address_of(cursor),0);
  if(original==address()){return 0;}
  if(may_share!=0&&fact_tree_contains(other,original)!=0){continue;}
  FactView fact=inspect_fact(original);
  FactView key=fact;
  if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Predicate){
   key.flag=1-fact.flag;if(cross_contains(other,key)!=0){return 1;}
  }else if(fact.kind==FactKind::NonZero||fact.kind==FactKind::Zero){
   key.kind=fact.kind==FactKind::NonZero ? FactKind::Zero : FactKind::NonZero;
   if(cross_contains(other,key)!=0){return 1;}
   if(fact.kind==FactKind::Zero&&(cross_zero_excluded(other,fact,FactKind::Minimum,1)||
       cross_zero_excluded(other,fact,FactKind::Maximum,0))){return 1;}
  }else if(fact.kind==FactKind::Index||fact.kind==FactKind::Outside){
   key.kind=fact.kind==FactKind::Index ? FactKind::Outside : FactKind::Index;
   if(cross_contains(other,key)!=0){return 1;}
  }else if(fact.kind==FactKind::Below){
   key.first=fact.second;key.second=fact.first;key.flag=1;
   if(cross_contains(other,key)!=0){return 1;}
   if(fact.flag!=0){
    key.flag=0;if(cross_contains(other,key)!=0){return 1;}
    if(cross_contains(other,fact_equal(fact,order_identity(fact.first,fact.second)))!=0){return 1;}
   }
  }else if(fact.kind==FactKind::Equal){
   key.kind=FactKind::NotEqual;if(cross_contains(other,key)!=0){return 1;}
   if(order_identity(fact.first,fact.second)<=i32(0)){
    for(i in 0..4){
     key=fact;key.kind=FactKind::Below;key.flag=1;key.scalar=address_of(integers[i]);
     if(cross_contains(other,key)!=0){return 1;}
     key.first=fact.second;key.second=fact.first;
     if(cross_contains(other,key)!=0){return 1;}
    }
   }
  }else if(fact.kind==FactKind::NotEqual){
   if(cross_contains(other,fact_equal(fact,order_identity(fact.first,fact.second)))!=0){return 1;}
  }else if(fact.kind==FactKind::Minimum){
   key.kind=FactKind::Zero;
   if(integer_limit_excludes_zero(fact)&&cross_contains(other,key)!=0){return 1;}
   key.kind=FactKind::Maximum;FactView lower=key;lower.value=0u64;
   if(cross_range(other,lower,key,0,1)){return 1;}
  }else if(fact.kind==FactKind::Maximum){
   key.kind=FactKind::Zero;
   if(integer_limit_excludes_zero(fact)&&cross_contains(other,key)!=0){return 1;}
   key.kind=FactKind::Minimum;FactView upper=key;upper.value=fact.mask;
   if(cross_range(other,key,upper,1,0)){return 1;}
  }
 }
}

extern "C" FactView negated_fact(FactView value,FactHost host) on cpu
 requires nonzero(host.compare) {
 FactView fact=value;
 if(fact.kind==FactKind::Minimum){
  if(fact.value==0u64){fact.present=0;}else{fact.kind=FactKind::Maximum;fact.value-=1u64;}
 }else if(fact.kind==FactKind::Maximum){
  if(fact.value==fact.mask){fact.present=0;}else{fact.kind=FactKind::Minimum;fact.value+=1u64;}
 }else if(fact.kind==FactKind::NonZero){fact.kind=FactKind::Zero;
 }else if(fact.kind==FactKind::Zero){fact.kind=FactKind::NonZero;
 }else if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Predicate){fact.flag=1-fact.flag;
 }else if(fact.kind==FactKind::Equal){fact.kind=FactKind::NotEqual;
 }else if(fact.kind==FactKind::NotEqual){fact=fact_equal(fact,host.compare(fact.first,fact.second));
 }else if(fact.kind==FactKind::Below){
  address first=fact.first;fact.first=fact.second;fact.second=first;fact.flag=1-fact.flag;
 }else if(fact.kind==FactKind::Index){
  if(fact.fixed!=0){fact.kind=FactKind::Minimum;fact.scalar=host.unsigned32;}else{fact.kind=FactKind::Outside;}
 }else if(fact.kind==FactKind::Outside){fact.kind=FactKind::Index;}
 return fact;
}


struct CallProjectionEntry {
    address source;
    CallProjected result;
    usize outputs;
};

extern "C" i32 order_call_projection(address source,address slot) on cpu {
    let first = numbered_clause_key(source);
    let second = numbered_clause_key(unsafe_position<CallProjectionEntry>(slot).source);
    if (first == second) { return i32(0); }
    return first < second ? -i32(1) : i32(1);
}

OrderedPlace call_projection_place(address results,address source) on cpu {
    return ordered_tree_seek(results,size_of<OrderedNode>() + size_of<CallProjectionEntry>(),source,c_function(order_call_projection));
}

extern "C" u32 call_projection_complete(address results,address source) on cpu {
    return u32(call_projection_place(results,source).entry != address());
}

address call_projection_root(Span roots,usize index) on cpu {
    return unsafe_position<address>(stack_slot(roots.data,index,size_of<address>()));
}

CallProjected project_call_node(address results,address context,SourceNode node,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) {
    if (node.kind == 0) { return CallProjected(clause_impossible(),0); }
    if (node.kind == 1) { return host.leaf(context,node.left); }
    let right = node.kind == 4 && node.truth == 0 ? node.no : node.right;
    let a = unsafe_position<CallProjectionEntry>(call_projection_place(results,node.left).entry).result;
    let b = unsafe_position<CallProjectionEntry>(call_projection_place(results,right).entry).result;
    let clause = node.kind == 3 ? combine_clause_either(a.clause,b.clause)
        : combine_clause_both(a.clause,b.clause);
    return CallProjected(clause,a.private_numeric | b.private_numeric);
}

bool call_projection_possible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Impossible;
}

void finish_call_projection(address results,Span roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.numeric) requires nonzero(host.supplement) requires nonzero(host.emit) {
    usize index = 0u64;
    bool possible = false;
    bool private_numeric = false;
    while (index < roots.count) {
        let root = call_projection_root(roots,index);
        let slot = call_projection_place(results,root).entry;
        unsafe_position<CallProjectionEntry>(slot).outputs += 1u64;
        let projected = unsafe_position<CallProjectionEntry>(slot).result;
        possible = possible || call_projection_possible(projected.clause);
        private_numeric = private_numeric || projected.private_numeric != 0;
        index += 1u64;
    }
    let shared_numeric = shared != 0 && possible && (private_numeric || host.numeric(context,address()) != 0);
    FactCursor entries = ordered_tree_cursor(results,size_of<OrderedNode>() + size_of<CallProjectionEntry>());
    while (true) {
        let slot = ordered_tree_step(results,size_of<OrderedNode>() + size_of<CallProjectionEntry>(),address_of(entries),0);
        if (slot == address()) { break; }
        let entry = unsafe_position<CallProjectionEntry>(slot);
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
        let slot = call_projection_place(results,call_projection_root(roots,index)).entry;
        let entry = unsafe_position<CallProjectionEntry>(slot);
        if (entry.outputs > 1u64) { clause_retain(entry.result.clause); }
        unsafe_position<CallProjectionEntry>(slot).outputs -= 1u64;
        host.emit(context,entry.result.clause);
        index += 1u64;
    }
}

extern "C" void project_call_graph(Span roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit) {
    TraversalStack stack = TraversalStack(address(),0u64,0u64);
    usize index = roots.count;
    while (index != 0u64) {
        index -= 1u64;
        stack_push(stack,PostorderFrame(call_projection_root(roots,index),0));
    }
    OrderedTree results = OrderedTree(address(),0u64,0u64,0u64);
    let table = address_of(results);
    while (true) {
        let source = clause_postorder_next(stack,table,c_function(call_projection_complete));
        if (source == address()) { break; }
        let result = project_call_node(table,context,clause_source(source),host);
        let place = call_projection_place(table,source);
        let slot = ordered_tree_insert_slot(table,size_of<OrderedNode>() + size_of<CallProjectionEntry>(),place.parent,place.order);
        unsafe_position<CallProjectionEntry>(slot) = CallProjectionEntry(source,result,0u64);
    }
    traversal_stack_drop(stack);
    finish_call_projection(table,roots,context,shared,host);
    fact_tree_clear(table);
}


extern "C" void negate_graph(address root,address context,NegateHost host) on cpu
 requires nonzero(host.push) requires nonzero(host.pop)
 requires nonzero(host.has_result) requires nonzero(host.unconstrained) requires nonzero(host.impossible)
 requires nonzero(host.begin_facts) requires nonzero(host.next_fact) requires nonzero(host.either_fact)
 requires nonzero(host.either) requires nonzero(host.both) requires nonzero(host.facts.compare) {
 host.push(context,root,0);
 while(true){
  NegatePending pending=host.pop(context);if(pending.present==0){return;}
  if(host.has_result(context,pending.source)!=0){continue;}
  SourceNode source=clause_source(pending.source);address right=source.right;
  if(source.kind==4&&source.truth==0){right=source.no;}
  if(pending.ready==0&&source.kind>=2){
   host.push(context,pending.source,1);host.push(context,right,0);host.push(context,source.left,0);continue;
  }
  if(source.kind==0){host.unconstrained(context,pending.source);
  }else if(source.kind==1){
   host.impossible(context,pending.source);host.begin_facts(context,pending.source);
   while(true){
    FactView fact=host.next_fact(context);if(fact.present==0){break;}
    FactView opposite=negated_fact(fact,host.facts);
    if(opposite.present!=0){host.either_fact(context,pending.source,opposite);}
   }
  }else if(source.kind==3){host.both(context,pending.source,source.left,right);
  }else{host.either(context,pending.source,source.left,right);}
 }
}

extern "C" void task_return_sources(address context,TaskSourceHost host) on cpu
 requires nonzero(host.count) requires nonzero(host.node) requires nonzero(host.begin)
 requires nonzero(host.next) requires nonzero(host.contains) requires nonzero(host.lookup)
 requires nonzero(host.unknown) requires nonzero(host.empty) requires nonzero(host.single)
 requires nonzero(host.copy) requires nonzero(host.intersection) requires nonzero(host.union)
 requires nonzero(host.same_scalar) requires nonzero(host.facts.compare) {
 usize count=host.count(context);
 usize at=0u64;
 while(at<count){
  usize index=at;at+=1u64;
  SourceNode node=clause_source(host.node(context,index));
  if(node.kind==0){host.empty(context,index);continue;}
  if(node.kind==1){
   host.begin(context,index);u32 found=0;u32 value=0;
   while(true){
    FactView fact=host.next(context);
    if(fact.present==0){break;}
    if(fact.kind!=FactKind::Minimum){continue;}
    if(host.facts.compare(fact.first,host.identity)!=0){continue;}
    if(host.same_scalar(fact.scalar,host.facts.unsigned32)==0){continue;}
    FactView maximum=fact;maximum.kind=FactKind::Maximum;
    if(host.contains(context,maximum)!=0){found=1;value=u32(fact.value);break;}
   }
   if(found!=0){host.single(context,index,value);}else{host.unknown(context,index);}
   continue;
  }
  address right=node.right;
  if(node.kind==4&&node.truth==0){right=node.no;}
  TaskSourceSet left=host.lookup(context,node.left);
  TaskSourceSet other=host.lookup(context,right);
  if(node.kind==3){
   if(left.known!=0&&other.known!=0){host.union(context,index,left.values,other.values);}
   else{host.unknown(context,index);}
  }else{
   if(left.known!=0&&other.known!=0){host.intersection(context,index,left.values,other.values);}
   else if(left.known!=0){host.copy(context,index,left.values);}
   else if(other.known!=0){host.copy(context,index,other.values);}
   else{host.unknown(context,index);}
  }
 }
}

extern "C" u32 canonical_term_overlap(address context,CanonicalTermHost host) on cpu
 requires nonzero(host.same) requires nonzero(host.conflict) requires nonzero(host.next)
 requires nonzero(host.insert) requires nonzero(host.remove) requires nonzero(host.remaining)
 requires nonzero(host.facts.compare) {
 if(host.same(context)!=0||host.conflict(context,0)!=0){return 0;}
 if(host.conflict(context,1)!=0){return 1;}
 while(true){
  FactView fact=host.next(context);if(fact.present==0){return 0;}
  FactView opposite=negated_fact(fact,host.facts);if(opposite.present==0){continue;}
  if(host.insert(context,opposite)==0||host.conflict(context,0)==0){return 1;}
  host.remove(context,opposite);
  // The search resumes with the rejected alternative's positive prefix.
  if(host.remaining(context)==0){return 0;}
  if(host.insert(context,fact)!=0&&host.conflict(context,0)!=0){return 0;}
 }
}

extern "C" CanonicalInsertion canonical_insert(address context,address candidate,u32 empty,CanonicalInsertHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.subset) requires nonzero(host.reset)
 requires nonzero(host.overlap) {
 while(true){
  CanonicalTerm old=host.next(context);if(old.present==0){break;}
  if(host.subset(old.value,candidate)!=0){return CanonicalInsertion::Reject;}
 }
 if(empty!=0){return CanonicalInsertion::Insert;}
 host.reset(context);
 while(true){
  CanonicalTerm old=host.next(context);if(old.present==0){break;}
  if(host.overlap(candidate,old.value)==0){return CanonicalInsertion::Reject;}
 }
 return CanonicalInsertion::RetainInsert;
}
extern "C" u32 canonical_keep(address old,address candidate,CanonicalKeepHost host) on cpu
 requires nonzero(host.subset) requires nonzero(host.overlap) {
 if(host.subset(candidate,old)!=0){return 0;}
 return host.overlap(old,candidate);
}
extern "C" void canonical_normalize(address source,address output) on cpu {
 OrderedTree folded=OrderedTree(address(),0u64,0u64,0u64);
 address bounds=address_of(folded);
 numeric_bounds(source,address(),bounds);
 FactCursor cursor=fact_tree_cursor(source);
 FactCursor minima=fact_tree_cursor(bounds);
 FactView lower=read_internal_fact(address());
 bool lower_started=false;
 while(true){
  address row=fact_tree_next(source,address_of(cursor),0);
  if(row==address()){break;}
  FactView fact=read_fact_fields(row);
  if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){continue;}
  if(fact.kind==FactKind::Below&&fact.flag==0&&order_identity(fact.first,fact.second)==0){
   if(inspect_fact_scalar(fact.scalar).kind<2){continue;}
  }
  if(fact.kind==FactKind::Index){
   InternalUpper upper=inspect_fact_upper(fact.payload);
   if(upper.present!=0&&upper.distance==0&&order_identity(fact.first,upper.identity)==0){continue;}
  }
  if(fact.kind==FactKind::NonZero){
   if(!lower_started){lower=read_internal_fact(fact_tree_next(bounds,address_of(minima),0));lower_started=true;}
   bool redundant=false;
   while(lower.present!=0&&lower.kind==FactKind::Minimum){
    i32 order=order_identity(lower.first,fact.first);
    if(order>0){break;}
    if(order==0&&lower.value>1u64&&inspect_fact_scalar(lower.scalar).kind==0){redundant=true;break;}
    lower=read_internal_fact(fact_tree_next(bounds,address_of(minima),0));
   }
   if(redundant){continue;}
  }
  fact_tree_insert(output,row);
 }
 FactCursor selected=fact_tree_cursor(bounds);
 FactKey key;
 address raw=unsafe_address(address_bits(address_of(key)));
 while(true){
  FactView bound=read_internal_fact(fact_tree_next(bounds,address_of(selected),0));
  if(bound.present==0){break;}
  if(bound.kind==FactKind::Minimum&&bound.value==0u64){continue;}
  if(bound.kind==FactKind::Maximum&&bound.value==bound.mask){continue;}
  FactScalarView scalar=inspect_fact_scalar(bound.scalar);
  FactView zero=bound;zero.kind=FactKind::Zero;
  if(scalar.kind<2){
   materialize_fact(zero,raw);
   if(fact_tree_contains(source,raw)!=0){continue;}
  }
  materialize_fact(fact_numeric_alias(bound,scalar.kind),raw);
  fact_tree_insert(output,raw);
 }
 fact_tree_clear(bounds);
}

extern "C" void canonical_accept(address source,address target,CanonicalAcceptHost host) on cpu
 requires nonzero(host.conflict) requires nonzero(host.normalize) {
 if(host.conflict(source)==0){host.normalize(source,target);}
}
extern "C" void canonical_either_terms(address context,CanonicalEitherHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.insert) {
 while(true){CanonicalTerm term=host.next(context);if(term.present==0){return;}host.insert(context,term.value);}
}
extern "C" void canonical_product(address context,CanonicalProductHost host) on cpu
 requires nonzero(host.left) requires nonzero(host.reset) requires nonzero(host.right) requires nonzero(host.union) {
 while(true){
  CanonicalTerm left=host.left(context);if(left.present==0){return;}
  host.reset(context);
  while(true){CanonicalTerm right=host.right(context);if(right.present==0){break;}host.union(context,left.value,right.value);}
 }
}
extern "C" void canonical_graph(address context,CanonicalGraphHost host) on cpu
 requires nonzero(host.count) requires nonzero(host.node) requires nonzero(host.lookup)
 requires nonzero(host.empty) requires nonzero(host.leaf) requires nonzero(host.either) requires nonzero(host.both) {
 usize count=host.count(context);
 usize at=0u64;
 while(at<count){
  usize index=at;at+=1u64;
  SourceNode node=clause_source(host.node(context,index));
  if(node.kind==0){host.empty(context,index);continue;}
  if(node.kind==1){host.leaf(context,index,node.left);continue;}
  address right=node.right;if(node.kind==4&&node.truth==0){right=node.no;}
  address left=host.lookup(context,node.left);address other=host.lookup(context,right);
  if(node.kind==3){host.either(context,index,left,other);}else{host.both(context,index,left,other);}
 }
}
extern "C" void canonical_consensus(address context,CanonicalConsensusHost host) on cpu
 requires nonzero(host.left) requires nonzero(host.right_begin) requires nonzero(host.right)
 requires nonzero(host.facts_begin) requires nonzero(host.fact) requires nonzero(host.contains)
 requires nonzero(host.resolve) requires nonzero(host.facts.compare) {
 while(true){
  CanonicalTerm left=host.left(context);if(left.present==0){return;}
  host.right_begin(context,left.value);
  while(true){
   CanonicalTerm right=host.right(context);if(right.present==0){break;}
   host.facts_begin(context,left.value);
   while(true){
    FactView fact=host.fact(context);if(fact.present==0){break;}
    FactView other=negated_fact(fact,host.facts);
    if(other.present!=0&&host.contains(right.value,other)!=0){host.resolve(context,left.value,right.value,fact,other);}
   }
  }
 }
}
extern "C" u32 canonical_merge_additions(address context,CanonicalMergeHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.insert) {
 u32 changed=0;while(host.next(context)!=0){changed|=host.insert(context);}return changed;
}
extern "C" void canonical_closure(address context,CanonicalClosureHost host) on cpu
 requires nonzero(host.round) {
 while(host.round(context)!=0){}
}
extern "C" void canonical_fold(address context,CanonicalFoldHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.append) {
 while(host.next(context)!=0){host.append(context);}
}

bool contract_end_equal(ContractEnd a,ContractEnd b) on cpu {return a.high==b.high&&a.low==b.low;}
// Semantic helpers share the original typed normalizer and actual scalar fields.
usize contract_cut(address context,address identity,address scalar,u64 upper,ContractSemanticHost host) on cpu requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 if(upper>=host.scalar(scalar).mask){return 1u64;}return host.range(context,identity,scalar,upper);
}
usize contract_minimum(address context,address identity,address scalar,u64 lower,ContractSemanticHost host) on cpu requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 if(lower==0u64){return 1u64;}return host.invert(context,contract_cut(context,identity,scalar,lower-1u64,host));
}
usize contract_zero(address context,address identity,address scalar,ContractSemanticHost host) on cpu requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 u64 zero=host.scalar(scalar).bias;usize upper=contract_cut(context,identity,scalar,zero,host);
 usize lower=contract_minimum(context,identity,scalar,zero,host);return host.operation(context,lower,upper,0);
}
usize contract_less(address context,address a,address b,address scalar,ContractSemanticHost host) on cpu requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 if(host.compare(a,b)==0){return 0u64;}
 FactView fact=FactView(1,FactKind::Below,a,b,address(),scalar,0u64,0u64,1,0);
 usize relation=host.atom(context,fact);usize before=contract_cut(context,a,scalar,host.scalar(scalar).mask-1u64,host);
 usize after=contract_minimum(context,b,scalar,1u64,host);relation=host.operation(context,relation,before,0);return host.operation(context,relation,after,0);
}
ContractIndex contract_comparison_less(address context,InternalOperand a,InternalOperand b,address scalar,ContractSemanticHost host) on cpu requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 ContractIndex result=ContractIndex(1,0u64);InternalScalar info=host.scalar(scalar);
 if(a.is_constant==0&&b.is_constant==0){result.value=contract_less(context,a.identity,b.identity,scalar,host);return result;}
 if(a.is_constant==0&&b.is_constant!=0&&host.same_scalar(b.scalar,scalar)!=0){u64 order=(b.bits&info.mask)^info.bias;
  if(order!=0u64){result.value=contract_cut(context,a.identity,scalar,order-1u64,host);}return result;
 }
 if(a.is_constant!=0&&b.is_constant==0&&host.same_scalar(a.scalar,scalar)!=0){u64 order=(a.bits&info.mask)^info.bias;
  if(order!=info.mask){result.value=contract_minimum(context,b.identity,scalar,order+1u64,host);}return result;
 }
 if(a.is_constant!=0&&b.is_constant!=0&&host.same_scalar(a.scalar,scalar)!=0&&host.same_scalar(b.scalar,scalar)!=0){
  result.value=((a.bits&info.mask)^info.bias)<((b.bits&info.mask)^info.bias) ? 1u64 : 0u64;return result;
 }result.present=0;return result;
}
ContractIndex contract_compare(address context,BinaryOperation operation,address scalar,InternalOperand a,InternalOperand b,ContractSemanticHost host) on cpu requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 ContractIndex result=ContractIndex(0,0u64);if(host.scalar(scalar).kind>=2){return result;}
 if(operation==BinaryOperation::Less){return contract_comparison_less(context,a,b,scalar,host);}
 if(operation==BinaryOperation::Greater){return contract_comparison_less(context,b,a,scalar,host);}
 if(operation==BinaryOperation::LessEqual||operation==BinaryOperation::GreaterEqual){
  result=operation==BinaryOperation::LessEqual ? contract_comparison_less(context,b,a,scalar,host) : contract_comparison_less(context,a,b,scalar,host);
  if(result.present!=0){result.value=host.invert(context,result.value);}return result;
 }
 result=contract_comparison_less(context,a,b,scalar,host);if(result.present==0){return result;}
 ContractIndex right=contract_comparison_less(context,b,a,scalar,host);if(right.present==0){return right;}
 result.value=host.operation(context,result.value,right.value,1);
 if(operation==BinaryOperation::Equal){result.value=host.invert(context,result.value);}return result;
}
InternalOperand contract_value(address identity) on cpu {return InternalOperand(identity,0u64,address(),0);}
extern "C" usize contract_fact(address context,FactView input,ContractSemanticHost host) on cpu
 requires nonzero(host.atom) requires nonzero(host.range) requires nonzero(host.operation) requires nonzero(host.invert) requires nonzero(host.integer) requires nonzero(host.boolean) requires nonzero(host.length) requires nonzero(host.compare) requires nonzero(host.same_scalar) requires nonzero(host.scalar) requires nonzero(host.predicate) requires nonzero(host.domain) {
 FactView fact=input;
 if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){fact=fact_numeric_alias(fact,host.scalar(fact.scalar).kind);}
 if(fact.kind==FactKind::Minimum){return contract_minimum(context,fact.first,fact.scalar,fact.value,host);}
 if(fact.kind==FactKind::Maximum){return contract_cut(context,fact.first,fact.scalar,fact.value,host);}
 if(fact.kind==FactKind::Zero||fact.kind==FactKind::NonZero){
  address scalar=host.integer(context,fact.first,0);
  if(scalar!=address()){usize zero=contract_zero(context,fact.first,scalar,host);return fact.kind==FactKind::Zero ? zero : host.invert(context,zero);}
  if(host.boolean(context,fact.first)!=0){FactView truth=fact;truth.kind=FactKind::Boolean;truth.flag=1;usize value=host.atom(context,truth);return fact.kind==FactKind::NonZero ? value : host.invert(context,value);}
 }
 if(fact.kind==FactKind::Equal||fact.kind==FactKind::NotEqual){
  if(host.compare(fact.first,fact.second)==0){return fact.kind==FactKind::Equal ? 1u64 : 0u64;}
 }
 if(fact.kind==FactKind::Below&&host.scalar(fact.scalar).kind<2){
  return contract_compare(context,fact.flag!=0 ? BinaryOperation::Less : BinaryOperation::LessEqual,fact.scalar,contract_value(fact.first),contract_value(fact.second),host).value;
 }
 if(fact.kind==FactKind::Predicate){
  InternalPredicate predicate=host.predicate(fact.payload);ContractIndex value=contract_compare(context,predicate.operation,predicate.scalar,predicate.left,predicate.right,host);
  if(value.present!=0){return fact.flag!=0 ? value.value : host.invert(context,value.value);}
 }
 if(fact.kind==FactKind::Index||fact.kind==FactKind::Outside){
  ContractDomain domain=host.domain(fact.payload);ContractIndex relation=ContractIndex(0,0u64);
  if(domain.kind==1){relation.present=1;if(domain.count!=0){relation.value=contract_cut(context,fact.first,host.unsigned32,u64(domain.count)-1u64,host);}}
  else if(domain.kind==2&&domain.distance<=1){
   address scalar=host.integer(context,fact.first,0);address other=host.integer(context,domain.identity,1);
   if(scalar!=address()&&other!=address()&&host.scalar(scalar).kind==0&&host.same_scalar(scalar,other)!=0){
    relation=contract_compare(context,domain.distance==0 ? BinaryOperation::LessEqual : BinaryOperation::Less,scalar,contract_value(fact.first),contract_value(domain.identity),host);
   }
  }else if(domain.kind==3||domain.kind==4){
   address length=host.length(context,domain.identity);
   if(length!=address()){
    address scalar=host.integer(context,fact.first,0);address other=host.integer(context,length,1);
    if(scalar!=address()&&other!=address()&&host.scalar(scalar).kind==0&&host.same_scalar(scalar,other)!=0){
     relation=contract_compare(context,domain.kind==3 ? BinaryOperation::Less : BinaryOperation::LessEqual,scalar,contract_value(fact.first),contract_value(length),host);
    }
   }
  }if(relation.present!=0){return fact.kind==FactKind::Index ? relation.value : host.invert(context,relation.value);}
 }
 u32 truth=1;
 if(fact.kind==FactKind::Boolean){truth=fact.flag;fact.flag=1;}
 else if(fact.kind==FactKind::NonZero){fact.kind=FactKind::Zero;truth=0;}
 else if(fact.kind==FactKind::Equal||fact.kind==FactKind::NotEqual){truth=fact.kind==FactKind::Equal ? 1 : 0;fact.kind=FactKind::Equal;
  if(host.compare(fact.first,fact.second)>0){address swap=fact.first;fact.first=fact.second;fact.second=swap;}
 }else if(fact.kind==FactKind::Outside){fact.kind=FactKind::Index;truth=0;}
 else if(fact.kind==FactKind::Predicate){truth=fact.flag;fact.flag=1;}
 usize value=host.atom(context,fact);return truth!=0 ? value : host.invert(context,value);
}

extern "C" u32 contract_unary(FactView fact,cfn<InternalPredicate,address> ensures memory(read) predicate,cfn<ContractDomain,address> ensures memory(read) domain) on cpu
 requires nonzero(predicate) requires nonzero(domain) {
 if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum||fact.kind==FactKind::Zero||fact.kind==FactKind::NonZero||fact.kind==FactKind::Boolean){return 1;}
 if(fact.kind==FactKind::Index||fact.kind==FactKind::Outside){return domain(fact.payload).kind==1 ? 1 : 0;}
 if(fact.kind==FactKind::Predicate){InternalPredicate p=predicate(fact.payload);return p.left.is_constant!=0||p.right.is_constant!=0 ? 1 : 0;}return 0;
}

extern "C" u32 contract_all_unary(address context,cfn<FactView,address> next,cfn<InternalPredicate,address> ensures memory(read) predicate,cfn<ContractDomain,address> ensures memory(read) domain) on cpu
 requires nonzero(next) requires nonzero(predicate) requires nonzero(domain) {
 while(true){FactView fact=next(context);if(fact.present==0){return 1;}if(contract_unary(fact,predicate,domain)==0){return 0;}}
}

extern "C" void contract_operands(address context,u32 either,ContractOperandsHost host) on cpu
 requires nonzero(host.pop) requires nonzero(host.push) requires nonzero(host.seen) requires nonzero(host.imported) requires nonzero(host.all_unary) requires nonzero(host.emit) {
 while(true){address clause=host.pop(context);if(clause==address()){return;}if(host.seen(context,clause)==0){continue;}
  SourceNode node=clause_source(clause);
  bool flatten=(either==0&&(node.kind==2||node.kind==4))||(either!=0&&node.kind==3);
  if(flatten&&host.imported(context,clause)==0){
   host.push(context,node.kind==4&&node.truth==0 ? node.no : node.right);
   host.push(context,node.left);
  }else{
   u32 priority=node.kind==0 ? 1 : 0;
   if(node.kind==1){priority=host.all_unary(node.left);}
   host.emit(context,clause,priority);
  }
 }
}

extern "C" usize contract_import(address context,address root,ContractImportHost host) on cpu
 requires nonzero(host.pop) requires nonzero(host.visit) requires nonzero(host.start) requires nonzero(host.resume) requires nonzero(host.lookup) requires nonzero(host.begin) requires nonzero(host.next) requires nonzero(host.predicate) requires nonzero(host.domain) requires nonzero(host.fact) requires nonzero(host.operation) requires nonzero(host.operand) requires nonzero(host.remember) {
 host.visit(context,root);
 while(true){ContractImport work=host.pop(context);if(work.present==0){break;}
  if(work.fold==0){
   if(host.lookup(context,work.clause).present!=0){continue;}SourceNode node=clause_source(work.clause);usize result=0u64;
   if(node.kind==1){result=1u64;u32 phase=0;while(phase<2){host.begin(context,node.left);
    while(true){FactView fact=host.next(context);if(fact.present==0){break;}
     if(contract_unary(fact,host.predicate,host.domain)==(phase==0 ? 1 : 0)){result=host.operation(context,result,host.fact(context,fact),0);}
    }phase+=1;
   }}else if(node.kind!=0){u32 either=node.kind==3 ? 1 : 0;host.start(context,work.clause,either,either!=0 ? 0u64 : 1u64);continue;}
   host.remember(context,work.clause,result);
  }else{
   usize next=work.next;usize result=work.result;
   while(next<work.count&&result!=usize(work.either)){
    address operand=host.operand(context,next);ContractIndex value=host.lookup(context,operand);if(value.present==0){break;}
    result=host.operation(context,result,value.value,work.either);next+=1u64;
   }
   if(next<work.count&&result!=usize(work.either)){address operand=host.operand(context,next);host.resume(context,work.clause,work.either,next,result);host.visit(context,operand);}
   else{host.remember(context,work.clause,result);}
  }
 }return host.lookup(context,root).value;
}

extern "C" void contract_emit(address context,usize root,ContractEmitHost host) on cpu
 requires nonzero(host.pop) requires nonzero(host.push) requires nonzero(host.known) requires nonzero(host.load) requires nonzero(host.variable) requires nonzero(host.count) requires nonzero(host.cell) requires nonzero(host.bound) requires nonzero(host.guard) requires nonzero(host.atom) requires nonzero(host.negate) requires nonzero(host.guard_clause) requires nonzero(host.child) requires nonzero(host.both) requires nonzero(host.first) requires nonzero(host.either) requires nonzero(host.remember) requires nonzero(host.release) {
 host.push(context,root,0);
 while(true){ContractPending work=host.pop(context);if(work.present==0){return;}if(host.known(context,work.index)!=0){continue;}
  host.load(context,work.index);usize count=host.count(context);
  if(work.ready==0){host.push(context,work.index,1);while(count!=0u64){count-=1u64;host.push(context,host.cell(context,count).value,0);}host.release(context);continue;}
  ContractVariable variable=host.variable(context);ContractEnd begin=ContractEnd(0u64,0u64);u32 found=0;usize at=0u64;
  while(at<count){ContractCell cell=host.cell(context,at);at+=1u64;
   if(cell.value!=0u64){
    if(variable.kind==0){
     if(begin.low!=0u64||begin.high!=0u64){FactView lower=variable.fact;lower.kind=FactKind::Minimum;lower.value=begin.low;host.bound(context,lower);}
     if(!contract_end_equal(cell.end,variable.end)){FactView upper=variable.fact;upper.kind=FactKind::Maximum;upper.value=cell.end.low-1u64;host.bound(context,upper);}
     host.guard(context,begin,cell.end);
    }else{host.atom(context,variable.fact);if(begin.low==0u64&&begin.high==0u64){host.negate(context);}}
    if(cell.value!=1u64){SourceNode guard=clause_source(host.guard_clause(context));
     if(guard.kind==1&&guard.empty!=0){host.child(context,cell.value);}else{host.both(context,cell.value);}
    }
    if(found==0){host.first(context);found=1;}else{host.either(context);}
   }begin=cell.end;
  }host.remember(context,work.index,found);host.release(context);
 }
}

extern "C" void contract_union(address context,ContractUnionHost host) on cpu
 requires nonzero(host.case) requires nonzero(host.import) requires nonzero(host.operation) requires nonzero(host.emit) {
 u32 truth=0;while(truth<2){usize a=host.import(context,host.case(context,0,truth));usize b=host.import(context,host.case(context,1,truth));host.emit(context,truth,host.operation(context,a,b,truth));truth+=1;}
}

bool relation_wide_equal(IntegerWide a,IntegerWide b) on cpu {return a.low==b.low&&a.high==b.high;}
bool relation_wide_nonzero(IntegerWide a) on cpu {return a.low!=0u64||a.high!=0u64;}
IntegerWide relation_zero() on cpu {return IntegerWide(0u64,0u64);}
IntegerWide relation_one() on cpu {return IntegerWide(1u64,0u64);}
IntegerWide relation_minus_one() on cpu {return IntegerWide(18446744073709551615u64,18446744073709551615u64);}
IntegerWide relation_number(InternalScalar scalar,u64 bits) on cpu {
 u64 low=bits&scalar.mask;u64 high=0u64;
 if(scalar.kind==1&&(low&scalar.bias)!=0u64){low|=~scalar.mask;high=18446744073709551615u64;}
 return IntegerWide(low,high);
}
RelationRange relation_scalar_bounds(InternalScalar scalar) on cpu {return RelationRange(1,relation_number(scalar,scalar.bias),relation_number(scalar,scalar.mask^scalar.bias));}
RelationAffine relation_none() on cpu {return RelationAffine(0,address(),relation_zero(),relation_zero());}
RelationAffine relation_constant(IntegerWide value) on cpu {return RelationAffine(1,address(),relation_zero(),value);}
RelationAffine relation_scaled(RelationAffine input,IntegerWide factor) on cpu {
 if(input.present==0){return relation_none();}IntegerWideChecked scale=integer_wide_checked_multiply(input.scale,factor);if(scale.present==0){return relation_none();}
 IntegerWideChecked offset=integer_wide_checked_multiply(input.offset,factor);if(offset.present==0){return relation_none();}
 return RelationAffine(1,relation_wide_nonzero(scale.value) ? input.source : address(),scale.value,offset.value);
}
RelationAffine relation_plus(RelationAffine a,RelationAffine b,cfn<i32,address,address> ensures memory(read) compare) on cpu requires nonzero(compare) {
 if(a.present==0||b.present==0){return relation_none();}
 if(a.source!=address()&&b.source!=address()&&compare(a.source,b.source)!=0){return relation_none();}
 address source=a.source!=address() ? a.source : b.source;
 IntegerWideChecked scale=integer_wide_checked_add(a.scale,b.scale);if(scale.present==0){return relation_none();}
 IntegerWideChecked offset=integer_wide_checked_add(a.offset,b.offset);if(offset.present==0){return relation_none();}
 return RelationAffine(1,relation_wide_nonzero(scale.value) ? source : address(),scale.value,offset.value);
}
bool relation_affine_equal(RelationAffine a,RelationAffine b) on cpu {
 if((a.source==address())!=(b.source==address())){return false;}
 if(a.source!=address()&&order_identity(a.source,b.source)!=0){return false;}
 return relation_wide_equal(a.scale,b.scale)&&relation_wide_equal(a.offset,b.offset);
}
InternalScalar relation_scalar_info(address scalar) on cpu {
 FactScalarView view=inspect_fact_scalar(scalar);
 return InternalScalar(view.kind,view.width,view.mask,view.bias);
}

address relation_root(RelationBoundStore store,address id) on cpu {
 address root=find_output_binding(store.roots,id);
 return root==address() ? id : root;
}

RelationRange relation_root_bounds(address limits,address root,address scalar,InternalScalar info) on cpu {
 BitRange ordered=numeric_limits(limits,root,scalar);
 return RelationRange(1,relation_number(info,ordered.lower^info.bias),relation_number(info,ordered.upper^info.bias));
}

RelationRange relation_bounds(RelationBoundStore store,address id,address scalar,InternalScalar info) on cpu {
 return relation_root_bounds(store.limits,relation_root(store,id),scalar,info);
}

extern "C" RelationRange relation_value_bounds(RelationBoundStore store,address id,address scalar) on cpu {
 return relation_bounds(store,id,scalar,relation_scalar_info(scalar));
}

RelationRange relation_operand_range(RelationBoundStore store,InternalOperand operand,address scalar,InternalScalar info) on cpu {
 if(operand.is_constant==0){return relation_bounds(store,operand.identity,scalar,info);}
 let value=relation_number(info,operand.bits);
 return RelationRange(1,value,value);
}

extern "C" RelationRange relation_interval(RelationBoundStore store,RelationAffine value,address scalar) on cpu {
 if(value.source==address()){return RelationRange(1,value.offset,value.offset);}
 RelationRange bounds=relation_bounds(store,value.source,scalar,relation_scalar_info(scalar));
 IntegerWideChecked a=integer_wide_checked_multiply(bounds.lower,value.scale);if(a.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 a=integer_wide_checked_add(a.value,value.offset);if(a.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 IntegerWideChecked b=integer_wide_checked_multiply(bounds.upper,value.scale);if(b.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 b=integer_wide_checked_add(b.value,value.offset);if(b.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 return RelationRange(1,range_min(a.value,b.value),range_max(a.value,b.value));
}

// These views borrow the existing physical Computed domain and its binary operands.
struct ComputedRelationBinary {
 u32 kind;
 u8 operation;
 u8 scalar;
 OperandKey left;
 OperandKey right;
};

address computed_relation_definition(address domain) on cpu {
 if(unsafe_position<DomainKind>(domain)!=DomainKind::Computed){return address();}
 return unsafe_address(address_bits(domain)+8u64);
}

InternalOperand borrow_relation_operand(address value) on cpu {
 if(unsafe_position<OperandKey>(value).kind==OperandKind::Constant){
  return InternalOperand(address(),unsafe_position<OperandKey>(value).first,
      address_of(unsafe_position<OperandKey>(value).scalar),1);
 }
 return InternalOperand(unsafe_address(address_bits(address_of(unsafe_position<OperandKey>(value).first))),
     0u64,address(),0);
}

RelationExpression read_relation_expression(address domain,address selection_scalar) on cpu {
 address definition=computed_relation_definition(domain);
 InternalOperand empty=InternalOperand(address(),0u64,address(),0);
 if(definition==address()){return RelationExpression(0,0,address(),empty,empty,address());}
 if(unsafe_position<ComputedRelationBinary>(definition).kind!=0){
  return RelationExpression(1,10,selection_scalar,empty,empty,definition);
 }
 let left=borrow_relation_operand(address_of(unsafe_position<ComputedRelationBinary>(definition).left));
 let right=borrow_relation_operand(address_of(unsafe_position<ComputedRelationBinary>(definition).right));
 return RelationExpression(1,u32(unsafe_position<ComputedRelationBinary>(definition).operation),
     address_of(unsafe_position<ComputedRelationBinary>(definition).scalar),left,right,definition);
}

struct RelationMemoEntry {
 IdentityKey subject;
 BuiltinScalar scalar;
 u32 complete;
 u32 has_source;
 IdentityKey source;
 IntegerWide scale;
 IntegerWide offset;
};

extern "C" i32 order_relation_memo(address left,address right) on cpu {
 let order=order_identity(left,right);
 if(order!=0){return order;}
 let a=u32(unsafe_position<RelationMemoEntry>(left).scalar);
 let b=u32(unsafe_position<RelationMemoEntry>(right).scalar);
 return a<b ? i32(-1) : (a==b ? i32(0) : i32(1));
}

RelationAffine relation_definition(address facts,address id,address context,RelationAffine symbol,
 cfn<RelationAffine,address,address> expression) on cpu requires nonzero(expression) {
 IndexDomainKey first=IndexDomainKey(array<u64,13>(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64));
 FactKey key;
 address start=unsafe_address(address_bits(address_of(key)));
 address domain=unsafe_address(address_bits(address_of(first)));
 materialize_fact(FactView(1,FactKind::Index,id,address(),domain,address(),0u64,0u64,0,0),start);
 FactCursor cursor=fact_tree_range(facts,FactBound(start,0),FactBound(address(),0));
 address position=unsafe_address(address_bits(address_of(cursor)));
 while(true){
  address entry=fact_tree_next(facts,position,0);
  if(entry==address()){break;}
  FactView fact=inspect_fact(entry);
  if(fact.kind!=FactKind::Index||order_identity(fact.first,id)!=0){break;}
  address definition=computed_relation_definition(fact.payload);
  if(definition==address()){continue;}
  RelationAffine candidate=expression(context,definition);
  if(candidate.present!=0&&!relation_affine_equal(candidate,symbol)){return candidate;}
 }
 return symbol;
}

extern "C" RelationAffine relation_operand(address context,RelationOperandInput input,InternalOperand operand,address scalar,
 cfn<RelationAffine,address,address> expression) on cpu requires nonzero(expression) {
 if(operand.is_constant!=0){return relation_constant(relation_number(relation_scalar_info(scalar),operand.bits));}
 address id=operand.identity;
 IdentityKey zero=IdentityKey(IdentityKind::Register,0,0u64,0u64,0u64);
 RelationMemoEntry key=RelationMemoEntry(make_key_identity(capture_key_identity(id)),fact_scalar_tag(scalar),0,0,zero,relation_zero(),relation_zero());
 address key_ref=unsafe_address(address_bits(address_of(key)));
 let stride=size_of<OrderedNode>()+size_of<RelationMemoEntry>();
 OrderedPlace location=ordered_tree_seek(input.memo,stride,key_ref,c_function(order_relation_memo));
 if(location.entry!=address()&&unsafe_position<RelationMemoEntry>(location.entry).complete!=0){
  let saved=unsafe_position<RelationMemoEntry>(location.entry);
  address source=address();
  if(saved.has_source!=0){
   unsafe_position<IdentityKey>(input.source_scratch)=saved.source;
   source=input.source_scratch;
  }
  return RelationAffine(1,source,saved.scale,saved.offset);
 }
 RelationAffine symbol=RelationAffine(1,relation_root(input.bounds,id),relation_one(),relation_zero());
 if(location.entry!=address()){return symbol;}
 address inserted=ordered_tree_insert_slot(input.memo,stride,location.parent,location.order);
 unsafe_position<RelationMemoEntry>(inserted)=key;
 RelationRange bounds=relation_root_bounds(input.bounds.limits,symbol.source,scalar,relation_scalar_info(scalar));
 RelationAffine value=symbol;
 if(relation_wide_equal(bounds.lower,bounds.upper)){value=relation_constant(bounds.lower);}
 else{value=relation_definition(input.facts,id,context,symbol,expression);}
 // Recursive expression queries may grow the memo and relocate its records.
 address entry=ordered_tree_seek(input.memo,stride,key_ref,c_function(order_relation_memo)).entry;
 unsafe_position<RelationMemoEntry>(entry).scale=value.scale;
 unsafe_position<RelationMemoEntry>(entry).offset=value.offset;
 if(value.source!=address()){
  unsafe_position<RelationMemoEntry>(entry).source=make_key_identity(capture_key_identity(value.source));
  unsafe_position<RelationMemoEntry>(entry).has_source=1;
 }
 unsafe_position<RelationMemoEntry>(entry).complete=1;
 return value;
}

extern "C" RelationAffine relation_expression(address context,RelationExpression expression,address scalar,InternalScalar info,RelationExpressionHost host) on cpu
 requires nonzero(host.operand) requires nonzero(host.interval) requires nonzero(host.same_scalar) requires nonzero(host.compare) {
 if(host.same_scalar(expression.scalar,scalar)==0||expression.operation>2){return relation_none();}
 RelationAffine a=host.operand(context,0);RelationAffine b=host.operand(context,1);RelationAffine value=relation_none();
 if(expression.operation==0){value=relation_plus(a,b,host.compare);}
 else if(expression.operation==1){value=relation_plus(a,relation_scaled(b,relation_minus_one()),host.compare);}
 else if(a.source==address()){value=relation_scaled(b,a.offset);}
 else if(b.source==address()){value=relation_scaled(a,b.offset);}
 if(value.present==0){return value;}RelationRange range=host.interval(context,value);if(range.present==0){return relation_none();}
 RelationRange bounds=relation_scalar_bounds(info);
 if(range_less(range.lower,bounds.lower)||range_less(range.upper,range.lower)||range_less(bounds.upper,range.upper)){return relation_none();}return value;
}

void emit_relation_bound(address output,address id,address scalar,u64 value,u32 minimum) on cpu {
 FactKey key;
 address raw=unsafe_address(address_bits(address_of(key)));
 materialize_fact(fact_bound(id,scalar,value,minimum),raw);
 fact_tree_insert(output,raw);
}

u32 relation_retain(RelationBoundStore store,address output,address id,address scalar,
 IntegerWide lower,IntegerWide upper,InternalScalar info) on cpu {
 address key=relation_root(store,id);
 RelationRange before=relation_bounds(store,key,scalar,info);
 if(range_less(before.upper,lower)||range_less(upper,before.lower)||range_less(upper,lower)){return 0;}
 if(range_less(before.lower,lower)){emit_relation_bound(output,key,scalar,(lower.low&info.mask)^info.bias,1);}
 if(range_less(upper,before.upper)){emit_relation_bound(output,key,scalar,(upper.low&info.mask)^info.bias,0);}
 return 1;
}

u32 relation_quotient(RelationBoundStore store,address output,address id,address scalar_ref,
 InternalOperand numerator,InternalOperand divisor,InternalScalar info) on cpu {
 if(numerator.is_constant!=0){return 1;}
 RelationRange q=relation_bounds(store,id,scalar_ref,info);
 RelationRange d=relation_operand_range(store,divisor,scalar_ref,info);
 RelationRange scalar=relation_scalar_bounds(info);
 if(info.kind!=1){
  IntegerWide dl=range_max(d.lower,relation_one());if(integer_wide_unsigned_less(d.upper,dl)){return 0;}
  IntegerWide lower=range_product(q.lower.low,dl.low);IntegerWide upper=range_subtract(range_add(range_product(q.upper.low,d.upper.low),d.upper),relation_one());
  if(integer_wide_unsigned_less(scalar.upper,lower)){return 0;}
  if(integer_wide_unsigned_less(scalar.upper,upper)){upper=scalar.upper;}
  return relation_retain(store,output,numerator.identity,scalar_ref,lower,upper,info);
 }
 RelationRange result=RelationRange(0,relation_zero(),relation_zero());u32 side=0;
 while(side<2){
  IntegerWide a=q.lower;IntegerWide b=q.upper;IntegerWide low=range_max(d.lower,relation_one());IntegerWide high=d.upper;
  if(side!=0){a=range_negate(q.upper);b=range_negate(q.lower);low=range_max(range_negate(d.upper),relation_one());high=range_negate(d.lower);}side+=1;
  if(range_less(high,low)){continue;}
  IntegerWide first=integer_wide_checked_multiply(a,low).value;IntegerWide last=integer_wide_checked_multiply(a,high).value;
  if(!range_less(relation_zero(),a)){first=range_subtract(first,range_subtract(low,relation_one()));last=range_subtract(last,range_subtract(high,relation_one()));}
  IntegerWide lower=range_max(range_min(first,last),scalar.lower);
  first=integer_wide_checked_multiply(b,low).value;last=integer_wide_checked_multiply(b,high).value;
  if(!range_less(b,relation_zero())){first=range_add(first,range_subtract(low,relation_one()));last=range_add(last,range_subtract(high,relation_one()));}
  IntegerWide upper=range_min(range_max(first,last),scalar.upper);
  if(!range_less(upper,lower)){
   if(result.present==0){result=RelationRange(1,lower,upper);}else{result.lower=range_min(result.lower,lower);result.upper=range_max(result.upper,upper);}
  }
 }
 IntegerWide minus_one=relation_minus_one();
 if(!range_less(scalar.lower,q.lower)&&!range_less(q.upper,scalar.lower)&&!range_less(minus_one,d.lower)&&!range_less(d.upper,minus_one)){
  if(result.present!=0){result.lower=scalar.lower;}else{result=RelationRange(1,scalar.lower,scalar.lower);}
 }
 if(result.present==0){return 0;}return relation_retain(store,output,numerator.identity,scalar_ref,result.lower,result.upper,info);
}

u32 relation_at_most_zero(RelationBoundStore store,address output,RelationAffine value,address scalar,InternalScalar info) on cpu {
 if(value.source==address()){return !range_less(relation_zero(),value.offset) ? 1 : 0;}
 RelationRange bounds=relation_scalar_bounds(info);IntegerWide magnitude=(value.offset.high>>63u64)!=0u64 ? range_negate(value.offset) : value.offset;
 IntegerWide divisor=(value.scale.high>>63u64)!=0u64 ? range_negate(value.scale) : value.scale;
 IntegerWideDivision divided=integer_wide_unsigned_divide(magnitude,divisor);IntegerWide quotient=divided.quotient;
 if(range_less(relation_zero(),value.scale)){
  IntegerWide upper;
  if(!range_less(relation_zero(),value.offset)){
   if(!integer_wide_unsigned_less(quotient,bounds.upper)){return 1;}upper=quotient;
  }else{
   if(relation_wide_nonzero(divided.remainder)){quotient=range_add(quotient,relation_one());}
   IntegerWide limit=range_negate(bounds.lower);if(integer_wide_unsigned_less(limit,quotient)){return 0;}upper=range_negate(quotient);
  }return relation_retain(store,output,value.source,scalar,bounds.lower,upper,info);
 }
 IntegerWide lower;
 if(!range_less(value.offset,relation_zero())){
  if(relation_wide_nonzero(divided.remainder)){quotient=range_add(quotient,relation_one());}
  if(integer_wide_unsigned_less(bounds.upper,quotient)){return 0;}lower=quotient;
 }else{
  IntegerWide limit=range_negate(bounds.lower);if(!integer_wide_unsigned_less(quotient,limit)){return 1;}lower=range_negate(quotient);
 }return relation_retain(store,output,value.source,scalar,lower,bounds.upper,info);
}

extern "C" u32 keep_inferred_relation(address facts,address key) on cpu {
 return u32(fact_tree_contains(facts,key)==0);
}

extern "C" u32 relation_facts(address context,RelationFactInput input,RelationFactsHost host) on cpu
 requires nonzero(host.operand) requires nonzero(host.expression) requires nonzero(host.compare) {
 u8 selection_scalar=u8(u32(BuiltinScalar::U32));
 FactCursor cursor=fact_tree_cursor(input.facts);
 while(true){
  address key=fact_tree_next(input.facts,address_of(cursor),0);
  if(key==address()){break;}
  FactView fact=inspect_fact(key);
  if(fact.kind==FactKind::Below){
   let info=relation_scalar_info(fact.scalar);
   if(info.kind>=2){continue;}
   RelationAffine a=host.operand(context,0,InternalOperand(fact.first,0u64,address(),0),fact.scalar);
   RelationAffine b=host.operand(context,1,InternalOperand(fact.second,0u64,address(),0),fact.scalar);
   RelationAffine difference=relation_plus(a,relation_scaled(b,relation_minus_one()),host.compare);
   if(difference.present!=0){IntegerWideChecked offset=integer_wide_checked_add(difference.offset,IntegerWide(u64(fact.flag),0u64));
    if(offset.present!=0){difference.offset=offset.value;if(relation_at_most_zero(input.bounds,input.output,difference,fact.scalar,info)==0){return 0;}}
   }
  }else if(fact.kind==FactKind::Index){
   RelationExpression expression=read_relation_expression(fact.payload,address_of(selection_scalar));
   if(expression.present==0){continue;}
   let info=relation_scalar_info(expression.scalar);
   if(info.kind>=2){continue;}
   if(expression.operation==3&&relation_quotient(input.bounds,input.output,fact.first,expression.scalar,expression.left,expression.right,info)==0){return 0;}
   RelationAffine value=host.expression(context,expression.definition,expression.scalar);if(value.present==0){continue;}
   address id=relation_root(input.bounds,fact.first);
   if(value.source!=address()&&host.compare(value.source,id)==0){
    RelationAffine difference=relation_plus(value,RelationAffine(1,id,relation_minus_one(),relation_zero()),host.compare);
    if(difference.present!=0){
     if(relation_at_most_zero(input.bounds,input.output,difference,expression.scalar,info)==0){return 0;}
     RelationAffine reverse=relation_scaled(difference,relation_minus_one());if(reverse.present!=0&&relation_at_most_zero(input.bounds,input.output,reverse,expression.scalar,info)==0){return 0;}
    }
   }else{
    RelationRange range=relation_interval(input.bounds,value,expression.scalar);if(range.present!=0&&relation_retain(input.bounds,input.output,id,expression.scalar,range.lower,range.upper,info)==0){return 0;}
   }
  }
 }
 fact_tree_retain(input.output,input.facts,c_function(keep_inferred_relation));
 return 1;
}


// One endpoint rule for the original source-path and public-contract consumers.
FactView fact_numeric_alias(FactView input,u32 scalar_kind) on cpu {
 FactView fact=input;
 if(scalar_kind==0){
  if(fact.kind==FactKind::Minimum&&fact.value==1u64){fact.kind=FactKind::NonZero;}
  else if(fact.kind==FactKind::Maximum&&fact.value==0u64){fact.kind=FactKind::Zero;}
 }return fact;
}

RelationExpression select_relation_source_expression(RelationSourceQuery input,address id) on cpu {
 address root=relation_root(input.bounds,id);
 let tag=fact_scalar_tag(input.scalar);
 FactCursor cursor=fact_tree_cursor(input.facts);
 while(true){
  address key=fact_tree_next(input.facts,address_of(cursor),0);
  if(key==address()){break;}
  FactView fact=inspect_fact(key);
  if(fact.kind!=FactKind::Index){continue;}
  address definition=computed_relation_definition(fact.payload);
  if(definition==address()||unsafe_position<ComputedRelationBinary>(definition).kind!=0){continue;}
  address actual=address_of(unsafe_position<ComputedRelationBinary>(definition).scalar);
  if(fact_scalar_tag(actual)!=tag||order_identity(relation_root(input.bounds,fact.first),root)!=0){continue;}
  return read_relation_expression(fact.payload,input.scalar);
 }
 InternalOperand empty=InternalOperand(address(),0u64,address(),0);
 return RelationExpression(0,0,address(),empty,empty,address());
}

struct RelationSourceWork { address identity; u32 ready; };

extern "C" RelationSourcePlan relation_source_plan(RelationSourceQuery input,address left,address right) on cpu {
 InternalScalar info=relation_scalar_info(input.scalar);
 RelationRange a=relation_bounds(input.bounds,left,input.scalar,info);
 RelationRange b=relation_bounds(input.bounds,right,input.scalar,info);
 IdentityKey zero=IdentityKey(IdentityKind::Register,0,0u64,0u64,0u64);
 RelationSourcePlan plan=RelationSourcePlan(RelationSourceState::Absent,zero,TraversalStack(address(),0u64,0u64));
 if(range_less(a.upper,b.lower)){plan.state=RelationSourceState::Proven;return plan;}
 TraversalStack work=TraversalStack(address(),0u64,0u64);
 OrderedTree seen=OrderedTree(address(),0u64,0u64,0u64);
 address seen_ref=unsafe_address(address_bits(address_of(seen)));
 let stride=size_of<OrderedNode>()+size_of<IdentityKey>();
 stack_push(work,RelationSourceWork(left,0));
 stack_push(work,RelationSourceWork(right,0));
 address source=address();
 bool resolved=true;
 while(work.length!=0u64){
  RelationSourceWork frame=stack_pop<RelationSourceWork>(work);
  address root=relation_root(input.bounds,frame.identity);
  RelationRange bounds=relation_root_bounds(input.bounds.limits,root,input.scalar,info);
  if(relation_wide_equal(bounds.lower,bounds.upper)){continue;}
  if(frame.ready!=0){stack_push(plan.order,make_key_identity(capture_key_identity(frame.identity)));continue;}
  OrderedPlace place=ordered_tree_seek(seen_ref,stride,root,c_function(order_identity));
  if(place.entry!=address()){continue;}
  address entry=ordered_tree_insert_slot(seen_ref,stride,place.parent,place.order);
  unsafe_position<IdentityKey>(entry)=make_key_identity(capture_key_identity(root));
  RelationExpression expression=select_relation_source_expression(input,frame.identity);
  if(expression.present!=0){
   stack_push(work,RelationSourceWork(frame.identity,1));
   if(expression.left.is_constant==0){stack_push(work,RelationSourceWork(expression.left.identity,0));}
   if(expression.right.is_constant==0){stack_push(work,RelationSourceWork(expression.right.identity,0));}
  }else{
   if(source!=address()&&order_identity(source,root)!=0){resolved=false;break;}
   source=root;
  }
 }
 fact_tree_clear(seen_ref);
 traversal_stack_drop(work);
 if(resolved&&source!=address()){
  plan.state=RelationSourceState::SingleSource;
  plan.source=make_key_identity(capture_key_identity(source));
 }
 return plan;
}

struct RelationPiece { IdentityKey key; BitRange ordered; };

void put_relation_piece(address pieces,address id,BitRange ordered) on cpu {
 let stride=size_of<OrderedNode>()+size_of<RelationPiece>();
 OrderedPlace place=ordered_tree_seek(pieces,stride,id,c_function(order_identity));
 address entry=place.entry;
 if(entry==address()){
  entry=ordered_tree_insert_slot(pieces,stride,place.parent,place.order);
  unsafe_position<RelationPiece>(entry).key=make_key_identity(capture_key_identity(id));
 }
 unsafe_position<RelationPiece>(entry).ordered=ordered;
}

RelationRange read_relation_piece(RelationSourceQuery input,address pieces,address id,InternalScalar info) on cpu {
 address root=relation_root(input.bounds,id);
 let stride=size_of<OrderedNode>()+size_of<RelationPiece>();
 address entry=ordered_tree_seek(pieces,stride,root,c_function(order_identity)).entry;
 if(entry==address()){return relation_root_bounds(input.bounds.limits,root,input.scalar,info);}
 BitRange ordered=unsafe_position<RelationPiece>(entry).ordered;
 return RelationRange(1,relation_number(info,ordered.lower^info.bias),relation_number(info,ordered.upper^info.bias));
}

RelationRange source_operand_range(RelationSourceQuery input,address pieces,InternalOperand operand,InternalScalar info) on cpu {
 if(operand.is_constant!=0){
  if(fact_scalar_tag(operand.scalar)!=fact_scalar_tag(input.scalar)){return RelationRange(0,relation_zero(),relation_zero());}
  IntegerWide at=IntegerWide(operand.bits^info.bias,0u64);return RelationRange(1,at,at);
 }
 RelationRange value=read_relation_piece(input,pieces,operand.identity,info);
 return RelationRange(1,IntegerWide((value.lower.low&info.mask)^info.bias,0u64),IntegerWide((value.upper.low&info.mask)^info.bias,0u64));
}

bool source_below_at(RelationSourceQuery input,address left,address right,Span order,address pieces,
    InternalScalar info,ComputedIntegerType encoding) on cpu {
 u64 index=0u64;
 while(index<order.count){
  address id=stack_slot(order.data,index,size_of<IdentityKey>());
  index+=1u64;
  RelationRange bounds=read_relation_piece(input,pieces,id,info);
  if(range_less(bounds.upper,bounds.lower)){return true;}
  if(relation_wide_equal(bounds.lower,bounds.upper)){continue;}
  RelationExpression expression=select_relation_source_expression(input,id);
  if(expression.present==0){return false;}
  RelationRange a=source_operand_range(input,pieces,expression.left,info);
  if(a.present==0){return false;}
  RelationRange b=source_operand_range(input,pieces,expression.right,info);
  if(b.present==0){return false;}
  if((expression.operation==3||expression.operation==4)&&b.lower.low<=info.bias&&info.bias<=b.upper.low){return false;}
  BitRange value=computed_range_hull(expression.operation,encoding,BitRange(a.lower.low,a.upper.low),
   BitRange(b.lower.low,b.upper.low),BitRange((bounds.lower.low&info.mask)^info.bias,(bounds.upper.low&info.mask)^info.bias));
  if(value.lower>value.upper){return true;}
  put_relation_piece(pieces,relation_root(input.bounds,id),value);
 }
 RelationRange a=read_relation_piece(input,pieces,left,info);
 RelationRange b=read_relation_piece(input,pieces,right,info);
 return range_less(a.upper,a.lower)||range_less(b.upper,b.lower)||range_less(a.upper,b.lower);
}

extern "C" u32 relation_source_below(RelationSourceQuery input,address left,address right,address plan_ref,RangeInput intervals) on cpu
 requires nonzero(intervals.get) {
 InternalScalar info=relation_scalar_info(input.scalar);
 ComputedIntegerType encoding=ComputedIntegerType(info.width,info.kind==1 ? 1 : 0,0,info.mask,info.bias);
 let plan=unsafe_position<RelationSourcePlan>(plan_ref);
 address source=unsafe_address(address_bits(address_of(unsafe_position<RelationSourcePlan>(plan_ref).source)));
 Span order=Span(plan.order.records,plan.order.length);
 BitRange base=numeric_limits(input.bounds.limits,source,input.scalar);
 u64 index=0u64;
 while(index<intervals.count){
  BitRange interval=intervals.get(intervals.values,index);
  OrderedTree pieces=OrderedTree(address(),0u64,0u64,0u64);
  address borrowed=unsafe_address(address_bits(address_of(pieces)));
  put_relation_piece(borrowed,source,BitRange(max(base.lower,interval.lower),min(base.upper,interval.upper)));
  bool below=source_below_at(input,left,right,order,borrowed,info,encoding);
  fact_tree_clear(borrowed);
  if(!below){return 0;}
  index+=1u64;
 }
 return 1;
}

struct IndexProjection {u32 present;IndexOutput output;IndexFields fields;};
IndexProjection index_projection(IndexFields input,u32 strict) on cpu {
 IndexFields fields=input;
 if(input.kind==1||input.kind==2||input.kind==3||input.kind==4||input.kind==10){return IndexProjection(1,IndexOutput::Original,fields);}
 if(input.kind>=5&&input.kind<=8){
  if(strict==0){return IndexProjection(0,IndexOutput::Original,fields);}
  if(input.kind==5){return IndexProjection(1,IndexOutput::Data,fields);}
  if(input.kind==6){return IndexProjection(1,IndexOutput::Tile,fields);}
  if(input.kind==7){return IndexProjection(1,IndexOutput::View,fields);}
  return IndexProjection(1,IndexOutput::ApplicationData,fields);
 }
 if(input.kind==9||input.kind==11){
  fields.distance+=u64(strict);
  if(fields.distance<=4294967295u64){return IndexProjection(1,input.kind==9 ? IndexOutput::Upper : IndexOutput::Shifted,fields);}
 }
 return IndexProjection(0,IndexOutput::Original,fields);
}
extern "C" void index_domains_below(address context,u32 strict,IndexBelowHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.emit) {
 while(true){IndexFields fields=host.next(context);if(fields.present==0){break;}
  IndexProjection projected=index_projection(fields,strict);if(projected.present!=0){host.emit(context,projected.output,projected.fields);}
 }
}
void arithmetic_index_project(address context,u32 side,u32 strict,
 cfn<void,address,u32> select,cfn<IndexFields,address> next,cfn<void,address,IndexOutput,IndexFields> emit) on cpu
 requires nonzero(select) requires nonzero(next) requires nonzero(emit) {
 select(context,side);index_domains_below(context,strict,IndexBelowHost(next,emit));
}
void arithmetic_index_copy(address context,u32 side,
 cfn<void,address,u32> select,cfn<IndexFields,address> next,cfn<void,address,IndexOutput,IndexFields> emit) on cpu
 requires nonzero(select) requires nonzero(next) requires nonzero(emit) {
 select(context,side);while(true){IndexFields fields=next(context);if(fields.present==0){break;}emit(context,IndexOutput::Original,fields);}
}
extern "C" void arithmetic_index_domains(address context,u32 operation,ArithmeticIndexHost host) on cpu
 requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.same) requires nonzero(host.bounds) requires nonzero(host.constant) requires nonzero(host.nonzero) requires nonzero(host.shift_zero) requires nonzero(host.identity) requires nonzero(host.room) requires nonzero(host.scratch) requires nonzero(host.contains) {
 if(operation==10||operation==11){
  if(operation==11){host.scratch(context,1);}
  arithmetic_index_project(context,0,0,host.select,host.next,host.emit);
  if(operation==10){arithmetic_index_project(context,1,0,host.select,host.next,host.emit);}
  else{
   host.scratch(context,0);host.select(context,1);
   while(true){IndexFields fields=host.next(context);if(fields.present==0){break;}IndexProjection p=index_projection(fields,0);
    if(p.present!=0&&host.contains(context,p.output,p.fields)!=0){host.emit(context,p.output,p.fields);}
   }
  }return;
 }
 if((operation==5||operation==6)&&host.same(context)!=0){
  arithmetic_index_copy(context,0,host.select,host.next,host.emit);arithmetic_index_copy(context,1,host.select,host.next,host.emit);return;
 }
 if(operation==5){
  arithmetic_index_project(context,0,0,host.select,host.next,host.emit);arithmetic_index_project(context,1,0,host.select,host.next,host.emit);return;
 }
 if(operation==4||operation==3){
  IndexBounds right=host.bounds(context,1);if(right.lower==0u64){return;}
  u32 strict=operation==3&&host.nonzero(context,0)!=0&&right.lower>1u64 ? 1 : 0;
  arithmetic_index_project(context,0,strict,host.select,host.next,host.emit);
  if(operation==4){arithmetic_index_project(context,1,1,host.select,host.next,host.emit);}return;
 }
 if(operation==9){
  u32 strict=host.nonzero(context,0)!=0&&host.shift_zero(context)==0 ? 1 : 0;
  arithmetic_index_project(context,0,strict,host.select,host.next,host.emit);return;
 }
 if(operation!=0&&operation!=1){return;}
 IndexBounds left=host.bounds(context,0);IndexBounds right=host.bounds(context,1);IndexConstant second=host.constant(context,1);
 if(operation==1){
  if(second.present!=0&&left.lower>=second.bits){arithmetic_index_project(context,0,second.bits!=0u64 ? 1 : 0,host.select,host.next,host.emit);}
  if(left.lower<right.upper){return;}
  address a=host.identity(context,0);address b=host.identity(context,1);
  host.emit(context,IndexOutput::Upper,IndexFields(1,0,address(),address(),a,address(),u64(u32(right.lower))));
  IndexConstant first=host.constant(context,0);
  if(first.present!=0&&first.bits==4294967295u64){host.emit(context,IndexOutput::Room,IndexFields(1,0,address(),address(),b,address(),0u64));}
  if(second.present!=0){
   u64 amount=u64(u32(second.bits));host.select(context,0);
   while(true){IndexFields input=host.next(context);if(input.present==0){break;}
    if(input.kind==9||input.kind==11){IndexFields fields=input;fields.distance+=amount;
     if(fields.distance<=4294967295u64){host.emit(context,input.kind==9 ? IndexOutput::Upper : IndexOutput::Shifted,fields);}
    }
   }
  }return;
 }
 address a=host.identity(context,0);address b=host.identity(context,1);IndexConstant first=host.constant(context,0);
 u32 side=0;
 while(side<2){address base=side==0 ? a : b;host.select(context,1-side);
  while(true){IndexFields input=host.next(context);if(input.present==0){break;}
   if(input.kind==9){IndexFields fields=input;fields.second=input.first;fields.first=base;host.emit(context,IndexOutput::Shifted,fields);}
  }side+=1;
 }
 if(left.upper+right.upper<=4294967295u64||host.room(context,0,b)!=0||host.room(context,1,a)!=0){
  host.emit(context,IndexOutput::Sum,IndexFields(1,0,address(),address(),a,b,0u64));side=0;
  while(side<2){IndexConstant constant=side==0 ? second : first;address base=side==0 ? a : b;
   if(constant.present!=0){u64 amount=u64(u32(constant.bits));if(amount!=0u64){
    host.emit(context,IndexOutput::Offset,IndexFields(1,0,address(),address(),base,address(),amount));host.select(context,side);
    while(true){IndexFields input=host.next(context);if(input.present==0){break;}
     if(input.kind==12){IndexFields fields=input;fields.distance+=amount;if(fields.distance<=4294967295u64){host.emit(context,IndexOutput::Offset,fields);}}
    }
   }}side+=1;
  }
 }
 side=0;
 while(side<2){IndexConstant constant=side==0 ? second : first;
  if(constant.present!=0){u64 amount=u64(u32(constant.bits));host.select(context,side);
   while(true){IndexFields input=host.next(context);if(input.present==0){break;}
    if((input.kind==9||input.kind==11)&&input.distance>=amount){IndexFields fields=input;fields.distance-=amount;host.emit(context,input.kind==9 ? IndexOutput::Upper : IndexOutput::Shifted,fields);}
   }
  }side+=1;
 }
}

void insert_comparison_fact(address facts,FactView value) on cpu {
    address key=fact_tree_prepare_key(facts);
    materialize_fact(value,key);
    fact_tree_insert(facts,key);
}

void insert_comparison_domain(address facts,address id,address domain) on cpu {
    insert_comparison_fact(facts,FactView(1,FactKind::Index,id,address(),domain,address(),0u64,0u64,0,0));
}

void comparison_domains(address facts,ComparisonSource target,address domains,bool common_only) on cpu {
    if(domains==address()){return;}
    FactCursor cursor=domain_tree_cursor(domains);
    while(true){
        address domain=domain_tree_next(domains,address_of(cursor),0);
        if(domain==address()){return;}
        if(!common_only||unsafe_position<DomainKind>(domain)==DomainKind::CommonRange){
            insert_comparison_domain(facts,target.identity,domain);
        }
    }
}

IndexFields comparison_domain_fields(address domain) on cpu {
    DomainKind kind=unsafe_position<DomainKind>(domain);
    IndexFields fields=IndexFields(1,0,domain,address(),address(),address(),0u64);
    if(kind==DomainKind::Data){fields.kind=1;}
    else if(kind==DomainKind::Tile){fields.kind=2;}
    else if(kind==DomainKind::View){fields.kind=3;}
    else if(kind==DomainKind::ApplicationData){fields.kind=4;}
    else if(kind==DomainKind::DataLength){fields.kind=5;}
    else if(kind==DomainKind::TileLength){fields.kind=6;}
    else if(kind==DomainKind::ViewLength){fields.kind=7;}
    else if(kind==DomainKind::ApplicationLength){fields.kind=8;}
    else if(kind==DomainKind::Upper){fields.kind=9;fields.distance=u64(unsafe_position<u32>(stack_slot(domain,5u64,8u64)));}
    else if(kind==DomainKind::Room){fields.kind=10;}
    else if(kind==DomainKind::Shifted){fields.kind=11;fields.distance=u64(unsafe_position<u32>(stack_slot(domain,9u64,8u64)));}
    return fields;
}

void comparison_project_domains(address facts,ComparisonSource target,address domains,u32 strict) on cpu {
    if(domains==address()){return;}
    FactCursor cursor=domain_tree_cursor(domains);
    while(true){
        address domain=domain_tree_next(domains,address_of(cursor),0);
        if(domain==address()){return;}
        IndexProjection projected=index_projection(comparison_domain_fields(domain),strict);
        if(projected.present==0){continue;}
        if(projected.output==IndexOutput::Original){
            insert_comparison_domain(facts,target.identity,domain);
            continue;
        }
        IndexDomainKey key=unsafe_position<IndexDomainKey>(domain);
        address output=unsafe_address(address_bits(address_of(key)));
        if(projected.output==IndexOutput::Data){unsafe_position<DomainKind>(output)=DomainKind::Data;}
        else if(projected.output==IndexOutput::Tile){unsafe_position<DomainKind>(output)=DomainKind::Tile;}
        else if(projected.output==IndexOutput::View){unsafe_position<DomainKind>(output)=DomainKind::View;}
        else if(projected.output==IndexOutput::ApplicationData){unsafe_position<DomainKind>(output)=DomainKind::ApplicationData;}
        else if(projected.output==IndexOutput::Upper){unsafe_position<u32>(stack_slot(output,5u64,8u64))=u32(projected.fields.distance);}
        else if(projected.output==IndexOutput::Shifted){unsafe_position<u32>(stack_slot(output,9u64,8u64))=u32(projected.fields.distance);}
        insert_comparison_domain(facts,target.identity,output);
    }
}

void comparison_constraint_ends(address facts,ComparisonSource left,ComparisonSource right,
    u32 strict,address scalar,FactScalarView info,u64 left_min,u64 right_max) on cpu {
    insert_comparison_fact(facts,FactView(1,FactKind::Below,left.identity,right.identity,address(),scalar,0u64,0u64,strict,0));
    if(right_max>=u64(strict)){
        u64 upper=right_max-u64(strict);
        if(upper!=info.mask){insert_comparison_fact(facts,fact_bound(left.identity,scalar,upper,0));}
    }
    if(info.kind!=1){
        IndexDomainKey key;
        address output=unsafe_address(address_bits(address_of(key)));
        write_domain_bound(output,DomainKind::Upper,right.identity,strict);
        insert_comparison_domain(facts,left.identity,output);
    }
    if(info.kind==0&&info.width==32){comparison_project_domains(facts,left,right.domains,strict);}
    u64 lower=left_min+u64(strict);
    if(lower>=left_min&&lower!=0u64&&lower<=info.mask){
        insert_comparison_fact(facts,fact_bound(right.identity,scalar,lower,1));
    }
}

extern "C" void comparison_constraint(address facts,ComparisonSource left,ComparisonSource right,
    u32 strict,address scalar,BitRange left_bounds,BitRange right_bounds) on cpu {
    comparison_constraint_ends(facts,left,right,strict,scalar,inspect_fact_scalar(scalar),left_bounds.lower,right_bounds.upper);
}

BitRange comparison_range_at(Span spans,u64 index) on cpu {
    return unsafe_position<BitRange>(stack_slot(spans.data,index,size_of<BitRange>()));
}

bool comparison_overlaps(Span left,Span right,u64 mask) on cpu {
    u64 a=0u64;
    u64 b=0u64;
    while(a<left.count&&b<right.count){
        BitRange low=comparison_range_at(left,a);
        BitRange high=comparison_range_at(right,b);
        u64 lower=max(low.lower,high.lower);
        if(lower>mask){return false;}
        if(lower<=min(low.upper,high.upper)){return true;}
        if(low.upper<high.upper){a+=1u64;}else{b+=1u64;}
    }
    return false;
}

u64 comparison_right_max(Span ranges,BitRange first,u64 mask) on cpu {
    u64 accepted=0u64;
    u64 end=ranges.count;
    u64 upper=first.upper;
    while(end-accepted>1u64){
        u64 middle=accepted+(end-accepted)/2u64;
        BitRange range=comparison_range_at(ranges,middle);
        if(range.lower<=mask){accepted=middle;upper=range.upper;}else{end=middle;}
    }
    return min(upper,mask);
}

extern "C" address comparison_call_below(ComparisonOperands input,u32 strict) on cpu {
    if((input.same!=0&&strict!=0)||input.left.ranges.count==0u64||input.right.ranges.count==0u64){
        return clause_impossible();
    }
    FactScalarView info=inspect_fact_scalar(input.scalar);
    BitRange left=comparison_range_at(input.left.ranges,0u64);
    BitRange right=comparison_range_at(input.right.ranges,0u64);
    if(left.lower>info.mask||right.lower>info.mask){return clause_impossible();}
    if(input.same!=0&&!comparison_overlaps(input.left.ranges,input.right.ranges,info.mask)){return clause_impossible();}
    u64 upper=comparison_right_max(input.right.ranges,right,info.mask);
    if(input.same==0&&(left.lower>upper||(strict!=0&&left.lower==upper))){return clause_impossible();}
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address owner=unsafe_address(address_bits(address_of(facts)));
    comparison_constraint_ends(owner,input.left.source,input.right.source,strict,input.scalar,info,left.lower,upper);
    return checked_clause_facts(owner);
}

ComparisonKind comparison_complement(ComparisonKind operation) on cpu {
    if(operation==ComparisonKind::Equal){return ComparisonKind::NotEqual;}
    if(operation==ComparisonKind::NotEqual){return ComparisonKind::Equal;}
    if(operation==ComparisonKind::Less){return ComparisonKind::GreaterEqual;}
    if(operation==ComparisonKind::Greater){return ComparisonKind::LessEqual;}
    return operation==ComparisonKind::LessEqual ? ComparisonKind::Greater : ComparisonKind::Less;
}

bool comparison_possible(ComparisonOperands input,ComparisonKind op,BitRange left,BitRange right,bool shared_value) on cpu {
    if(input.same!=0){
        return shared_value&&(op==ComparisonKind::Equal||op==ComparisonKind::LessEqual||op==ComparisonKind::GreaterEqual);
    }
    if(op==ComparisonKind::Less){return left.lower<right.upper;}
    if(op==ComparisonKind::Greater){return left.upper>right.lower;}
    if(op==ComparisonKind::LessEqual){return left.lower<=right.upper;}
    if(op==ComparisonKind::GreaterEqual){return left.upper>=right.lower;}
    if(op==ComparisonKind::Equal){return shared_value;}
    return left.lower!=right.upper||left.upper!=right.lower;
}

void comparison_equal_side(address facts,ComparisonSource target,ComparisonSource source,address scalar,
    BitRange bounds,FactScalarView info,u32 nonzero) on cpu {
    comparison_domains(facts,target,source.domains,false);
    if(bounds.lower!=0u64){insert_comparison_fact(facts,fact_bound(target.identity,scalar,bounds.lower,1));}
    if(bounds.upper!=info.mask){insert_comparison_fact(facts,fact_bound(target.identity,scalar,bounds.upper,0));}
    if(nonzero!=0){
        insert_comparison_fact(facts,FactView(1,FactKind::NonZero,target.identity,address(),address(),address(),0u64,0u64,0,0));
    }
}

void comparison_exclude_zero(address facts,address id,address scalar,BitRange other,FactScalarView info) on cpu {
    if(other.lower==info.bias&&other.upper==info.bias){
        FactView fact=info.kind==1
            ? FactView(1,FactKind::NonZero,id,address(),address(),address(),0u64,0u64,0,0)
            : fact_bound(id,scalar,1u64,1);
        insert_comparison_fact(facts,fact);
    }
}

address comparison_integer_case(ComparisonOperands input,ComparisonKind op,BitRange left,BitRange right,
    FactScalarView info,bool shared_value,u32 left_nonzero,u32 right_nonzero) on cpu {
    if(!comparison_possible(input,op,left,right,shared_value)){return clause_impossible();}
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address owner=unsafe_address(address_bits(address_of(facts)));
    if(op==ComparisonKind::Equal||op==ComparisonKind::NotEqual){
        address a=input.left.source.identity;
        address b=input.right.source.identity;
        bool ordered=order_identity(a,b)<=0;
        FactKind kind=op==ComparisonKind::Equal ? FactKind::Equal : FactKind::NotEqual;
        insert_comparison_fact(owner,FactView(1,kind,ordered ? a : b,ordered ? b : a,address(),address(),0u64,0u64,0,0));
        if(op==ComparisonKind::Equal){
            comparison_equal_side(owner,input.left.source,input.right.source,input.scalar,right,info,right_nonzero);
            comparison_equal_side(owner,input.right.source,input.left.source,input.scalar,left,info,left_nonzero);
        }else{
            comparison_exclude_zero(owner,a,input.scalar,right,info);
            comparison_exclude_zero(owner,b,input.scalar,left,info);
        }
    }else{
        u32 strict=u32(op==ComparisonKind::Less||op==ComparisonKind::Greater);
        if(op==ComparisonKind::Greater||op==ComparisonKind::GreaterEqual){
            comparison_constraint_ends(owner,input.right.source,input.left.source,strict,input.scalar,info,right.lower,left.upper);
        }else{
            comparison_constraint_ends(owner,input.left.source,input.right.source,strict,input.scalar,info,left.lower,right.upper);
        }
    }
    return checked_clause_facts(owner);
}

ComparisonCases comparison_case_order(address no,address yes,u32 operation) on cpu {
    return operation==u32(ComparisonKind::NotEqual) ? ComparisonCases(yes,no) : ComparisonCases(no,yes);
}

BitRange comparison_hull(Span ranges) on cpu {
    return BitRange(comparison_range_at(ranges,0u64).lower,comparison_range_at(ranges,ranges.count-1u64).upper);
}

extern "C" ComparisonCases comparison_integer(ComparisonOperands input,u32 operation,u32 left_nonzero,u32 right_nonzero) on cpu {
    if(input.left.ranges.count==0u64||input.right.ranges.count==0u64){
        return ComparisonCases(clause_impossible(),clause_impossible());
    }
    ComparisonKind op=ComparisonKind(operation==u32(ComparisonKind::NotEqual) ? u32(ComparisonKind::Equal) : operation);
    FactScalarView info=inspect_fact_scalar(input.scalar);
    BitRange left=comparison_hull(input.left.ranges);
    BitRange right=comparison_hull(input.right.ranges);
    bool relevant=input.same!=0||op==ComparisonKind::Equal;
    bool shared_value=relevant&&comparison_overlaps(input.left.ranges,input.right.ranges,18446744073709551615u64);
    address no=comparison_integer_case(input,comparison_complement(op),left,right,info,shared_value,left_nonzero,right_nonzero);
    address yes=comparison_integer_case(input,op,left,right,info,shared_value,left_nonzero,right_nonzero);
    if(op==ComparisonKind::Equal&&!(left.lower==info.bias&&left.upper==info.bias)&&!(right.lower==info.bias&&right.upper==info.bias)){
        address below=comparison_integer_case(input,ComparisonKind::Less,left,right,info,shared_value,left_nonzero,right_nonzero);
        address above=comparison_integer_case(input,ComparisonKind::Greater,left,right,info,shared_value,left_nonzero,right_nonzero);
        address ordered=combine_clause_either(below,above);
        clause_release(above);
        clause_release(below);
        address refined=combine_clause_both(no,ordered);
        clause_release(ordered);
        clause_release(no);
        no=refined;
    }
    return comparison_case_order(no,yes,operation);
}

void comparison_float_side(address facts,ComparisonSource source,address scalar,BitRange finite,u32 truth) on cpu {
    comparison_domains(facts,source,source.domains,true);
    if(truth!=0){
        insert_comparison_fact(facts,fact_bound(source.identity,scalar,finite.lower,1));
        insert_comparison_fact(facts,fact_bound(source.identity,scalar,finite.upper,0));
    }
}

address comparison_float_case(address scalar,ComparisonSource left,ComparisonSource right,
    address predicate,BitRange finite,u32 truth) on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address owner=unsafe_address(address_bits(address_of(facts)));
    insert_comparison_fact(owner,FactView(1,FactKind::Predicate,address(),address(),predicate,address(),0u64,0u64,truth,0));
    comparison_float_side(owner,left,scalar,finite,truth);
    comparison_float_side(owner,right,scalar,finite,truth);
    return checked_clause_facts(owner);
}

extern "C" ComparisonCases comparison_float(address scalar,ComparisonSource left,ComparisonSource right,
    address left_operand,address right_operand,u32 operation) on cpu {
    ComparisonKind op=ComparisonKind(operation==u32(ComparisonKind::NotEqual) ? u32(ComparisonKind::Equal) : operation);
    address a=left_operand;
    address b=right_operand;
    if(op==ComparisonKind::Greater||op==ComparisonKind::GreaterEqual
        ||(op==ComparisonKind::Equal&&order_operand(a,b)>0)){
        a=right_operand;
        b=left_operand;
    }
    if(op==ComparisonKind::Greater){op=ComparisonKind::Less;}
    if(op==ComparisonKind::GreaterEqual){op=ComparisonKind::LessEqual;}
    PredicateKey key=PredicateKey(u8(u32(op)),u8(u32(fact_scalar_tag(scalar))),
        unsafe_position<OperandKey>(a),unsafe_position<OperandKey>(b));
    address predicate=unsafe_address(address_bits(address_of(key)));
    u32 width=inspect_fact_scalar(scalar).width;
    u64 negative=width==32 ? 4286578688u64 : 18442240474082181120u64;
    u64 positive=width==32 ? 2139095040u64 : 9218868437227405312u64;
    BitRange finite=BitRange(float_order(width,negative),float_order(width,positive));
    address no=comparison_float_case(scalar,left,right,predicate,finite,0);
    address yes=comparison_float_case(scalar,left,right,predicate,finite,1);
    return comparison_case_order(no,yes,operation);
}

address comparison_boolean_case(address a,address b,address c,address d) on cpu {
    address first=combine_clause_both(a,b);
    address second=combine_clause_both(c,d);
    address result=combine_clause_either(first,second);
    clause_release(second);
    clause_release(first);
    return result;
}

extern "C" ComparisonCases comparison_boolean(ComparisonCases left,ComparisonCases right,u32 operation) on cpu {
    address no=comparison_boolean_case(left.no,right.yes,left.yes,right.no);
    address yes=comparison_boolean_case(left.no,right.no,left.yes,right.yes);
    return comparison_case_order(no,yes,operation);
}

extern "C" void value_condition(address context,ValueConditionInput input,ValueConditionHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.domain) requires nonzero(host.emit) requires nonzero(host.finish) {
 u32 live=input.base_cases;
 if(input.component.constant!=0){live=live&(input.component.bits==0u64 ? 1 : 2);}
 if(input.scalar.kind!=2&&live!=0){
  while(true){ComparisonDomain domain=host.next(context);if(domain.present==0){break;}
   if(domain.common!=0){host.domain(context,live,domain.original);}
  }
  if(input.scalar.kind==0||input.scalar.kind==1){
   ScalarKind kind = input.scalar.kind == 0 ? ScalarKind::Unsigned : ScalarKind::Signed;
   BitRange bounds = component_hull(ScalarEncoding(kind, input.scalar.width), input.component, input.nonzero != 0);
   if(bounds.lower!=0u64){host.emit(context,live,ValueConditionOutput::Minimum,bounds.lower);}
   if(bounds.upper!=input.scalar.mask){host.emit(context,live,ValueConditionOutput::Maximum,bounds.upper);}
  }
 }
 u32 truth=0;
 while(truth<2){u32 mask=1<<truth;
  if((live&mask)==0){host.finish(context,truth,ValueConditionFinish::Impossible);}
  else if(input.scalar.kind==2){host.finish(context,truth,ValueConditionFinish::Base);}
  else{
   ValueConditionOutput output=input.scalar.kind==3 ? (truth==0 ? ValueConditionOutput::BooleanFalse : ValueConditionOutput::BooleanTrue) : (truth==0 ? ValueConditionOutput::Zero : ValueConditionOutput::NonZero);
   host.emit(context,mask,output,0u64);host.finish(context,truth,ValueConditionFinish::Facts);
  }truth+=1;
 }
}

void index_condition_constant(address state,u32 value,cfn<void,address,u32,IndexConditionFinish> finish) on cpu
 requires nonzero(finish) {
 finish(state,0,value==0 ? IndexConditionFinish::Empty : IndexConditionFinish::Impossible);
 finish(state,1,value!=0 ? IndexConditionFinish::Empty : IndexConditionFinish::Impossible);
}
extern "C" void index_condition_equal(address state,IndexRelationOperand left,IndexRelationOperand right,IndexRelationEqualHost host) on cpu
 requires nonzero(host.cases.emit) requires nonzero(host.cases.finish) requires nonzero(host.predicate) requires nonzero(host.guard) {
 if(left.kind==2&&right.kind==2){index_condition_constant(state,left.bits==right.bits ? 1 : 0,host.cases.finish);return;}
 if(left.kind==1&&right.kind==1){
  host.predicate(state,left.identity,right.identity);
  host.cases.emit(state,0,IndexConditionOutput::NotEqual,left.identity,right.identity,0u64);
  host.cases.emit(state,1,IndexConditionOutput::Equal,left.identity,right.identity,0u64);
  host.cases.finish(state,0,IndexConditionFinish::Facts);host.cases.finish(state,1,IndexConditionFinish::Facts);return;
 }
 IndexRelationOperand value=left.kind==1 ? left : right;IndexRelationOperand constant=left.kind==2 ? left : right;
 host.cases.emit(state,1,IndexConditionOutput::Minimum,value.identity,address(),constant.bits);
 host.cases.emit(state,1,IndexConditionOutput::Maximum,value.identity,address(),constant.bits);host.guard(state);
}
extern "C" void index_condition_below(address state,address input,IndexRelationInput values,u32 original_strict,IndexRelationBelowHost host) on cpu
 requires nonzero(host.cases.emit) requires nonzero(host.cases.finish) requires nonzero(host.bounds) requires nonzero(host.constrain) requires nonzero(host.compare) {
 if(values.left.kind==2&&values.right.kind==2){
  u32 value=original_strict!=0 ? (values.left.bits<values.right.bits ? 1 : 0) : (values.left.bits<=values.right.bits ? 1 : 0);
  index_condition_constant(state,value,host.cases.finish);return;
 }
 u32 invert=(values.left.kind==0||values.left.kind==2)&&values.right.kind==1 ? 1 : 0;
 u32 first=invert;u32 second=1-first;u32 strict=invert!=0 ? 1-original_strict : original_strict;
 IndexRelationOperand a=invert==0 ? values.left : values.right;IndexRelationOperand b=invert==0 ? values.right : values.left;
 if(a.kind==1&&b.kind==1&&host.compare(a.identity,b.identity)==0){index_condition_constant(state,(1-strict)^invert,host.cases.finish);return;}
 IndexBounds raw_a=host.bounds(input,first);IndexBounds raw_b=host.bounds(input,second);
 u32 nonzero_a=invert==0 ? values.left_nonzero : values.right_nonzero;u32 nonzero_b=invert==0 ? values.right_nonzero : values.left_nonzero;
 IndexBounds a_range=IndexBounds(u64(u32(max(raw_a.lower,u64(nonzero_a)))),u64(u32(raw_a.upper)));
 IndexBounds b_range=IndexBounds(u64(u32(max(raw_b.lower,u64(nonzero_b)))),u64(u32(raw_b.upper)));
 u32 possible_false=strict!=0 ? (a_range.upper>=b_range.lower ? 1 : 0) : (a_range.upper>b_range.lower ? 1 : 0);
 u32 possible_true=strict!=0 ? (a_range.lower<b_range.upper ? 1 : 0) : (a_range.lower<=b_range.upper ? 1 : 0);
 if(a.kind==1&&(b.kind==0||b.kind==2)){
  u64 minimum=b.kind==2 ? u64(u32(b.bits)) : b_range.lower;u64 maximum=b.kind==2 ? u64(u32(b.bits)) : b_range.upper;
  u64 lower=minimum+u64(1-strict);
  if(lower>4294967295u64){possible_false=0;}else if(possible_false!=0){host.cases.emit(state,invert,IndexConditionOutput::Minimum,a.identity,address(),lower);}
  if(maximum<u64(strict)){possible_true=0;}else if(possible_true!=0){host.cases.emit(state,1-invert,IndexConditionOutput::Maximum,a.identity,address(),maximum-u64(strict));}
 }else if(a.kind==1&&b.kind==1){
  if(possible_false!=0){host.constrain(state,input,invert,first,b.identity,a.identity,raw_b,raw_a,1-strict);}
  if(possible_true!=0){host.constrain(state,input,1-invert,second,a.identity,b.identity,raw_a,raw_b,strict);}
 }
 host.cases.finish(state,invert,possible_false!=0 ? IndexConditionFinish::Facts : IndexConditionFinish::Impossible);
 host.cases.finish(state,1-invert,possible_true!=0 ? IndexConditionFinish::Facts : IndexConditionFinish::Impossible);
}

extern "C" void execution_condition(address root,address context,ExecutionHost host) on cpu
 requires nonzero(host.push) requires nonzero(host.pop)
 requires nonzero(host.has_result) requires nonzero(host.impossible) requires nonzero(host.guard) requires nonzero(host.compose) {
 host.push(context,root,0);
 while(true){
  NegatePending pending=host.pop(context);if(pending.present==0){return;}
  if(host.has_result(context,pending.source)!=0){continue;}
  SourceNode node=clause_source(pending.source);
  if(pending.ready==0&&node.kind>=2){
   host.push(context,pending.source,1);
   if(node.kind!=4){host.push(context,node.right,0);}
   host.push(context,node.left,0);continue;
  }
  if(node.kind==0){host.impossible(context,pending.source);
  }else if(node.kind==1){host.guard(context,pending.source);
  }else{
   ExecutionCase left_no=ExecutionCase(node.left,0,0);ExecutionCase left_yes=ExecutionCase(node.left,1,0);
   ExecutionCase right_no=ExecutionCase(node.right,0,0);ExecutionCase right_yes=ExecutionCase(node.right,1,0);
   u32 no_any=node.kind==3 ? 0 : 1;u32 yes_any=node.kind==3 ? 1 : 0;
   if(node.kind==4){right_no=ExecutionCase(node.condition,1-node.truth,1);right_yes=ExecutionCase(node.condition,node.truth,1);}
   host.compose(context,pending.source,ExecutionJoin(left_no,right_no,no_any),ExecutionJoin(left_yes,right_yes,yes_any));
  }
 }
}

extern "C" void proof_facts(address context,ProofFactsInput input,ProofFactsHost host) on cpu
 requires nonzero(host.origin) requires nonzero(host.range) requires nonzero(host.rewind) requires nonzero(host.next)
 requires nonzero(host.boolean_cases) requires nonzero(host.emit) requires nonzero(host.compare) {
 if(input.scalar.kind==2||(input.scalar.kind==3&&input.numeric_only!=0)){return;}
 usize extra=input.mode==2||input.mode==3||(input.mode==1&&input.origins==0u64) ? 1u64 : 0u64;
 if(input.origins+extra==0u64){return;}
 u64 lower=1u64;u64 upper=0u64;u32 have=0;u32 contains_zero=0;u32 nonzero=input.nonzero;u32 impossible=0;
 if(input.scalar.kind==3){impossible=host.boolean_cases(context);
 }else{
  usize index=0u64;
  while(index<input.ranges){IndexBounds interval=host.range(context,index);index+=1u64;
   u64 lo=interval.lower;u64 hi=min(interval.upper,input.scalar.mask);if(lo>hi){continue;}
   if(input.mode==1&&input.constant!=0){u64 value=input.bits^input.scalar.bias;lo=max(lo,value);hi=min(hi,value);if(lo>hi){continue;}}
   if(input.mode==1&&input.nonzero!=0){
    if(lo==input.scalar.bias){if(lo==hi){continue;}lo+=1u64;}
    if(hi==input.scalar.bias){hi-=1u64;}
   }
   if(have==0){lower=lo;have=1;}upper=hi;
   if(lo<=input.scalar.bias&&input.scalar.bias<=hi){contains_zero=1;}
  }
  if(input.mode==1){nonzero=nonzero!=0||contains_zero==0||(input.constant!=0&&input.bits!=0u64) ? 1 : 0;}
 }
 address previous=address();usize at=0u64;bool have_target=false;
 while(at<input.origins+extra){
  usize index=at;at+=1u64;
  address identity=address();
  if(input.mode==3){
   if(index==input.origins){
    if(have_target){break;}
    identity=input.primary;
   }else{
    identity=host.origin(context,index);
    i32 order=host.compare(identity,input.primary);
    if(order==i32(0)){have_target=true;}
    else{
     FactView fact=internal_key(FactKind::Equal,identity,address(),0u64);
     fact.second=input.primary;
     host.emit(context,fact_equal(fact,order));
    }
   }
  }else{
   identity=extra!=0u64&&index==0u64 ? input.primary : host.origin(context,index-extra);
   if(input.mode==2&&index!=0u64&&host.compare(identity,input.primary)==i32(0)){continue;}
   if(input.numeric_only==0&&address_bits(previous)!=0u64){
    FactView fact=internal_key(FactKind::Equal,previous,address(),0u64);
    fact.second=identity;
    host.emit(context,fact_equal(fact,host.compare(previous,identity)));
   }
   previous=identity;
  }
  if(input.scalar.kind==3){
   u32 truth=0;while(truth<2){if((impossible&(1<<(1-truth)))!=0){FactView fact=internal_key(FactKind::Boolean,identity,address(),0u64);fact.flag=truth;host.emit(context,fact);}truth+=1;}
   continue;
  }
  if(nonzero!=0){host.emit(context,internal_key(FactKind::NonZero,identity,address(),0u64));}
  if(lower==input.scalar.bias&&upper==input.scalar.bias){host.emit(context,internal_key(FactKind::Zero,identity,address(),0u64));}
  if(lower!=0u64){host.emit(context,internal_key(FactKind::Minimum,identity,input.scalar_ref,lower));}
  if(upper!=input.scalar.mask){host.emit(context,internal_key(FactKind::Maximum,identity,input.scalar_ref,upper));}
  if(input.scalar.kind==0){host.rewind(context);
   while(true){ProofFactDomain domain=host.next(context);IndexFields fields=domain.fields;if(fields.present==0){break;}
    if(upper==0u64&&fields.kind==9&&fields.distance==0u64){continue;}
    if(input.numeric_only!=0&&domain.known_bits==0){continue;}
    FactView fact=internal_key(FactKind::Index,identity,address(),0u64);fact.payload=fields.original;host.emit(context,fact);
    if(input.numeric_only==0&&(fields.kind==12||fields.kind==13||fields.kind==9)){
     FactView below=internal_key(FactKind::Below,fields.kind==9 ? identity : fields.first,input.scalar_ref,0u64);below.second=fields.kind==9 ? fields.first : identity;below.flag=fields.distance!=0u64 ? 1 : 0;host.emit(context,below);
    }
   }
  }
 }
}

extern "C" void output_aliases(address context,usize components,usize conditions,address primary,OutputAliasHost host,ProofFactsHost facts) on cpu
 requires nonzero(host.input) requires nonzero(host.finish_values)
 requires nonzero(host.case_identity) requires nonzero(host.join_cases)
 requires nonzero(facts.origin) requires nonzero(facts.range) requires nonzero(facts.rewind) requires nonzero(facts.next)
 requires nonzero(facts.boolean_cases) requires nonzero(facts.emit) requires nonzero(facts.compare) {
 usize component=0u64;
 while(component<components){
  ProofFactsInput input=host.input(context,component,primary);
  proof_facts(context,input,facts);
  component+=1u64;
 }
 host.finish_values(context);
 usize index=0u64;
 while(index<conditions){
  FactView no=internal_key(FactKind::Boolean,host.case_identity(context,index),address(),0u64);
  FactView yes=no;yes.flag=1;
  host.join_cases(context,index,no,yes);
  index+=1u64;
 }
}

bool has_call_input(CallFactInput input) on cpu {
 return input.original!=address()||input.identity!=address();
}

void call_fact_domains(address context,CallFactHost host,CallFactInput input,address target,FactView key,u32 mode,CallFactCommon common) on cpu
 requires nonzero(host.begin) requires nonzero(host.next) requires nonzero(host.cast_domain) requires nonzero(host.emit) {
 if(input.original==address()){return;}
 host.begin(context,input.original);ComparisonDomain domain=host.next(context);
 while(domain.present!=0){
  if(mode!=2||domain.common!=0){
   address value=domain.original;
   if(mode==1){value=host.cast_domain(context,value,common);}
   if(address_bits(value)!=0){FactView output=key;output.kind=FactKind::Index;output.first=target;output.payload=value;host.emit(context,output);}
  }
  domain=host.next(context);
 }
}
InternalOperand call_predicate_operand(InternalOperand operand,CallFactInput input,address scalar,CallFactHost host) on cpu
 requires nonzero(host.singleton) requires nonzero(host.scalar) {
 if(operand.is_constant!=0){return operand;}
 if(has_call_input(input)){
  CallFactRange point=host.singleton(input.original);
  if(point.lower==point.upper){
   InternalScalar encoding=host.scalar(scalar);
   u64 bits=encoding.kind==2 ? float_bits(encoding.width,point.lower) : point.lower^encoding.bias;
   return InternalOperand(address(),bits,scalar,1);
  }
 }
 return InternalOperand(input.identity,0u64,address(),0);
}

bool has_call_operand(InternalOperand operand) on cpu {
 return operand.is_constant!=0||address_bits(operand.identity)!=0;
}

extern "C" void call_fact(address context,FactView fact,CallFactHost host) on cpu
 requires nonzero(host.input) requires nonzero(host.range) requires nonzero(host.boolean)
 requires nonzero(host.select_case) requires nonzero(host.include) requires nonzero(host.include_cases)
 requires nonzero(host.impossible) requires nonzero(host.emit) requires nonzero(host.commit) requires nonzero(host.count)
 requires nonzero(host.below) requires nonzero(host.mapped_domain) requires nonzero(host.common) requires nonzero(host.converted)
 requires nonzero(host.begin) requires nonzero(host.next) requires nonzero(host.cast_domain) requires nonzero(host.origin)
 requires nonzero(host.emit_common) requires nonzero(host.singleton) requires nonzero(host.emit_predicate)
 requires nonzero(host.inspect_predicate) requires nonzero(host.scalar) requires nonzero(host.compare) {
 if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Zero||fact.kind==FactKind::NonZero){
  u32 truth=0;if(fact.kind==FactKind::Boolean){truth=fact.flag;}if(fact.kind==FactKind::NonZero){truth=1;}
  CallFactInput input=host.input(context,fact.first);if(!has_call_input(input)){return;}
  if(truth==0&&input.nonzero!=0){host.impossible(context);return;}
  CallFactCase selected=host.select_case(input.original,truth);
  if(address_bits(selected.original)!=0&&selected.empty==0){host.include(context,selected.original);}
  if(address_bits(input.identity)!=0){FactView output=fact;output.first=input.identity;host.emit(context,output);host.commit(context);}
  return;
 }
 if(fact.kind==FactKind::Below){
  CallFactInput left=host.input(context,fact.first);CallFactInput right=host.input(context,fact.second);
  if(!has_call_input(left)||!has_call_input(right)){return;}
  if(address_bits(left.identity)!=0&&address_bits(right.identity)!=0){host.below(context,left,right,fact.flag,fact.scalar);return;}
  InternalOperand a=call_predicate_operand(InternalOperand(fact.first,0u64,address(),0),left,fact.scalar,host);
  if(!has_call_operand(a)){return;}
  InternalOperand b=call_predicate_operand(InternalOperand(fact.second,0u64,address(),0),right,fact.scalar,host);
  if(!has_call_operand(b)){return;}
  BinaryOperation operation=fact.flag!=0 ? BinaryOperation::Less : BinaryOperation::LessEqual;
  host.emit_predicate(context,InternalPredicate(fact.scalar,operation,a,b),1);
  host.commit(context);
  return;
 }
 if(fact.kind==FactKind::Equal||fact.kind==FactKind::NotEqual){
  CallFactInput left=host.input(context,fact.first);CallFactInput right=host.input(context,fact.second);
  if(fact.kind==FactKind::Equal){
   if(!has_call_input(left)||!has_call_input(right)){return;}
   CallFactRange a=host.range(left.original,18446744073709551615u64,0);CallFactRange b=host.range(right.original,18446744073709551615u64,0);
   if(a.upper<b.lower||b.upper<a.lower){host.impossible(context);return;}
   if(address_bits(left.identity)==0||address_bits(right.identity)==0){return;}
   FactView output=fact;output.first=left.identity;output.second=right.identity;
   if(host.compare(output.first,output.second)>0){output.first=right.identity;output.second=left.identity;}
   host.emit(context,output);
   call_fact_domains(context,host,left,right.identity,fact,0,CallFactCommon(address(),address(),address(),address(),address()));
   call_fact_domains(context,host,right,left.identity,fact,0,CallFactCommon(address(),address(),address(),address(),address()));
   host.commit(context);host.include_cases(context,left.original);host.include_cases(context,right.original);return;
  }
  if(has_call_input(left)&&has_call_input(right)){
   u32 same=0;if(address_bits(left.identity)!=0&&address_bits(right.identity)!=0&&host.compare(left.identity,right.identity)==0){same=1;}
   u32 a_truth=host.boolean(left.original);u32 b_truth=host.boolean(right.original);
   CallFactRange a=host.range(left.original,18446744073709551615u64,0);CallFactRange b=host.range(right.original,18446744073709551615u64,0);
   if(same!=0||(a_truth==0&&b_truth==0)||(a.lower==a.upper&&b.lower==b.upper&&a.lower==b.lower)){host.impossible(context);return;}
   if((a_truth<2&&b_truth<2&&a_truth!=b_truth)||a.upper<b.lower||b.upper<a.lower){return;}
  }
  if(address_bits(left.identity)!=0&&address_bits(right.identity)!=0){
   FactView output=fact;output.first=left.identity;output.second=right.identity;
   if(host.compare(output.first,output.second)>0){output.first=right.identity;output.second=left.identity;}
   host.emit(context,output);host.commit(context);
  }
  return;
 }
 if(fact.kind==FactKind::Index||fact.kind==FactKind::Outside){
  CallFactInput target=host.input(context,fact.first);
  if(address_bits(target.identity)==0){return;}
  if(fact.kind==FactKind::Index){
   CallFactCommon common=host.common(fact.payload);
   if(address_bits(common.source)!=0){
    CallFactInput input=host.input(context,common.source);if(!has_call_input(input)){return;}
    CallFactConverted value=host.converted(input.original,common);InternalScalar scalar=host.scalar(common.to);
    if(scalar.kind==3){u32 truth=host.boolean(input.original);if(truth<2){FactView output=fact;output.kind=FactKind::Boolean;output.first=target.identity;output.flag=truth;host.emit(context,output);}}
    u32 nonzero=input.nonzero;
    if(scalar.kind==0||scalar.kind==1){nonzero=0;if(value.contains_zero==0||(value.known!=0&&value.value!=0u64)){nonzero=1;}}
    if(nonzero!=0){FactView output=fact;output.kind=FactKind::NonZero;output.first=target.identity;host.emit(context,output);}
    if(scalar.kind!=3){
     FactView output=fact;output.first=target.identity;output.scalar=common.to;
     if(value.lower!=0u64){output.kind=FactKind::Minimum;output.value=value.lower;host.emit(context,output);}
     if(value.upper!=scalar.mask){output.kind=FactKind::Maximum;output.value=value.upper;host.emit(context,output);}
    }
    call_fact_domains(context,host,input,target.identity,fact,1,common);
    usize at=0u64;CallFactOrigin source=host.origin(input,at);
    while(address_bits(source.original)!=0){if(source.element==0){host.emit_common(context,target.identity,source.original,common);}at+=1u64;source=host.origin(input,at);}
    if(host.count(context)!=0u64){host.commit(context);}return;
   }
  }
  address mapped=host.mapped_domain(context,fact.payload);
  if(address_bits(mapped)!=0){FactView output=fact;output.first=target.identity;output.payload=mapped;host.emit(context,output);host.commit(context);}return;
 }
 if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){
  CallFactInput input=host.input(context,fact.first);
  if(has_call_input(input)){
   CallFactRange value=host.range(input.original,fact.mask,1);
   if(fact.kind==FactKind::Minimum){if(value.lower>=fact.value){return;}if(value.upper<fact.value){host.impossible(context);return;}}
   else{if(value.upper<=fact.value){return;}if(value.lower>fact.value){host.impossible(context);return;}}
  }
  if(address_bits(input.identity)!=0){FactView output=fact;output.first=input.identity;host.emit(context,output);host.commit(context);}return;
 }
 if(fact.kind==FactKind::Predicate){
  InternalPredicate original=host.inspect_predicate(fact.payload);
  CallFactInput left=CallFactInput(address(),address(),0);
  if(original.left.is_constant==0){left=host.input(context,original.left.identity);}
  InternalOperand a=call_predicate_operand(original.left,left,original.scalar,host);
  if(!has_call_operand(a)){return;}
  CallFactInput right=CallFactInput(address(),address(),0);
  if(original.right.is_constant==0){right=host.input(context,original.right.identity);}
  InternalOperand b=call_predicate_operand(original.right,right,original.scalar,host);
  if(!has_call_operand(b)){return;}
  host.emit_predicate(context,InternalPredicate(original.scalar,original.operation,a,b),fact.flag);
  CallFactCommon common=CallFactCommon(address(),address(),address(),address(),address());
  if(address_bits(left.identity)!=0){call_fact_domains(context,host,left,left.identity,fact,2,common);}
  if(address_bits(right.identity)!=0){call_fact_domains(context,host,right,right.identity,fact,2,common);}
  host.commit(context);
 }
}

address output_result(address memo,address source) on cpu {
    return contract_memo_emitted(memo,numbered_clause_key(source),0);
}

address output_condition(address memo,SourceNode node,address no,address yes) on cpu {
    let key = numbered_clause_key(node.condition);
    let previous = contract_memo_emitted(memo,key,0);
    if (previous != address()) { return previous; }
    clause_retain(no);
    clause_retain(yes);
    let result = clause_pair(StoredClauseKind::Condition,0,no,yes);
    remember_contract_emission(memo,key,result);
    return result;
}

address rename_output_facts(address original,address facts,address bindings) on cpu {
    OrderedTree renamed = OrderedTree(address(),0u64,0u64,0u64);
    let output = address_of(renamed);
    FactCursor cursor = fact_tree_cursor(facts);
    FactKey key;
    let result = unsafe_address(address_bits(address_of(key)));
    while (true) {
        let fact = fact_tree_next(facts,address_of(cursor),0);
        if (fact == address()) { break; }
        rename_fact_key(fact,result,bindings,c_function(find_output_binding));
        fact_tree_insert(output,result);
    }
    if (fact_tree_compare(output,facts) == i32(0)) {
        fact_tree_clear(output);
        clause_retain(original);
        return original;
    }
    return checked_clause_facts(output);
}

address rename_output_node(address memo,address source,SourceNode node,address bindings) on cpu {
    let original = unsafe_position<address>(source);
    if (node.kind == 1 && node.empty == 0) {
        return rename_output_facts(original,node.left,bindings);
    }
    if (node.kind >= 2) {
        let left = output_result(memo,node.left);
        let right = output_result(memo,node.right);
        let left_same = left == unsafe_position<address>(node.left);
        let right_same = right == unsafe_position<address>(node.right);
        if (node.kind == 4) {
            let no = output_result(memo,node.no);
            let cases_same = right_same && no == unsafe_position<address>(node.no);
            if (!left_same || !cases_same) {
                let condition = cases_same ? unsafe_position<address>(node.condition)
                    : output_condition(memo,node,no,right);
                return combine_clause_branch(left,condition,node.truth);
            }
        } else if (!left_same || !right_same) {
            return node.kind == 2 ? combine_clause_both(left,right)
                : combine_clause_either(left,right);
        }
    }
    clause_retain(original);
    return original;
}

extern "C" void rename_output_graph(address context,address bindings,OutputRenameHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.emit) {
    let empty = IdentityTable(address(),0u64,0u64);
    ContractClauseMemo results = ContractClauseMemo(empty,empty,empty);
    let memo = address_of(results);
    TraversalStack stack = TraversalStack(address(),0u64,0u64);
    while (true) {
        let root = host.root(context);
        if (root == address()) { break; }
        stack_push(stack,PostorderFrame(root,0));
        while (stack.length != 0u64) {
            let frame = stack_pop<PostorderFrame>(stack);
            let key = numbered_clause_key(frame.source);
            if (contract_memo_emitted(memo,key,0) != address()) { continue; }
            let node = clause_source(frame.source);
            if (frame.expanded == 0 && node.kind >= 2) {
                stack_push(stack,PostorderFrame(frame.source,1));
                stack_push(stack,PostorderFrame(node.right,0));
                if (node.kind == 4) { stack_push(stack,PostorderFrame(node.no,0)); }
                stack_push(stack,PostorderFrame(node.left,0));
                continue;
            }
            let result = rename_output_node(memo,frame.source,node,bindings);
            remember_contract_emission(memo,key,result);
        }
        host.emit(context,contract_memo_emitted(memo,numbered_clause_key(root),1));
    }
    traversal_stack_drop(stack);
    drop_contract_clause_memo(memo);
}


extern "C" void select_aggregate_proof(address context,usize choices,usize components,u32 publish,AggregateProofHost host) on cpu
 requires nonzero(host.project) requires nonzero(host.relate) requires nonzero(host.required)
 requires nonzero(host.refine) requires nonzero(host.join) {
 usize choice=0u64;
 while(choice<choices) {
  host.project(context,choice);
  // The result registers refer to the complete aggregate alternative, even
  // where its clause is infeasible under the current incoming path.
  if(publish!=0){host.relate(context);}
  if(host.required(context)!=0) {
   usize component=0u64;
   while(component<components) {
    host.refine(context,component);
    component+=1u64;
   }
   host.join(context);
  }
  choice+=1u64;
 }
}


void apply_proof_domain(address context,address domain,ProofDomainView value,ProofDomainHost host) on cpu
 requires nonzero(host.nonzero) requires nonzero(host.bounded) requires nonzero(host.retain) {
 if(value.kind==ProofDomainKind::KnownBits&&value.value!=0u64){host.nonzero(context);}
 if(value.kind==ProofDomainKind::FixedLength){host.bounded(context,value.value);}
 else if(value.kind==ProofDomainKind::ResourceLength){host.bounded(context,4294967295u64);}
 host.retain(context,domain);
}

extern "C" void bind_proof_domain(address context,address domain,ProofDomainHost host) on cpu
 requires nonzero(host.describe) requires nonzero(host.nonzero) requires nonzero(host.bounded) requires nonzero(host.retain) {
 apply_proof_domain(context,domain,host.describe(domain),host);
}

extern "C" void refine_proof_fact(address context,u32 scalar_code,FactView fact,ProofRefinementHost host) on cpu
 requires nonzero(host.domains.describe) requires nonzero(host.domains.nonzero)
 requires nonzero(host.domains.bounded) requires nonzero(host.domains.retain)
 requires nonzero(host.deny) requires nonzero(host.range) {
 ScalarEncoding scalar=scalar_encoding(scalar_code);
 if(fact.kind==FactKind::Boolean&&scalar.kind==ScalarKind::Boolean) {
  host.deny(context,fact.flag==0?1:0);
 }else if(fact.kind==FactKind::Index&&scalar.kind==ScalarKind::Unsigned) {
  ProofDomainView value=host.domains.describe(fact.payload);
  if(scalar.width==32||value.kind==ProofDomainKind::Numeric||value.kind==ProofDomainKind::KnownBits) {
   apply_proof_domain(context,fact.payload,value,host.domains);
  }
 }else if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum) {
  if(scalar_code==u32(unsafe_position<u8>(fact.scalar))) {
   if(fact.kind==FactKind::Minimum) {
    host.range(context,fact.value,fact.mask);
    if(scalar.kind!=ScalarKind::Signed&&fact.value!=0u64){host.domains.nonzero(context);}
   }else{host.range(context,0u64,fact.value);}
  }
 }else if(scalar.kind==ScalarKind::Unsigned||scalar.kind==ScalarKind::Signed) {
  if(fact.kind==FactKind::Zero){
   u64 zero=scalar.kind==ScalarKind::Signed ? 1u64<<(u64(scalar.width)-1u64) : 0u64;
   host.range(context,zero,zero);
  }
  else if(fact.kind==FactKind::NonZero){host.domains.nonzero(context);}
 }
}


extern "C" u32 proof_length_relation(address context,u32 strict,LengthRelationHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.origin) requires nonzero(host.resource)
 requires nonzero(host.range) requires nonzero(host.sum) {
 u64 margin=u64(strict);
 IndexFields index=host.next(context,0);
 while(index.present!=0) {
  if((index.kind==1||index.kind==2||index.kind==3)&&host.resource(context,index)!=0){return 1;}
  if(index.distance>=margin) {
   if(index.kind==9&&host.origin(context,1,index.first)!=0){return 1;}
   if(index.kind==11&&(host.sum(context,index.first,index.second)!=0||host.sum(context,index.second,index.first)!=0)){return 1;}
  }
  index=host.next(context,0);
 }
 IndexFields length=host.next(context,1);
 while(length.present!=0) {
  if(length.kind==12) {
   if(length.distance>=margin&&(host.origin(context,0,length.first)!=0
    ||host.range(context,IndexOutput::Offset,length,0,u32(length.distance-margin))!=0)){return 1;}
   u32 minimum=length.distance>=margin?0:1;
   if(host.range(context,IndexOutput::Upper,length,minimum,4294967295)!=0){return 1;}
  }
  length=host.next(context,1);
 }
 return 0;
}


extern "C" void project_call_proof(address context,ProofCallWidths widths,ProofCallHost host) on cpu
 requires nonzero(host.begin) requires nonzero(host.input) requires nonzero(host.merge_input) requires nonzero(host.keep_origin)
 requires nonzero(host.domain) requires nonzero(host.direct) requires nonzero(host.common) requires nonzero(host.derived) {
 usize component=0u64;
 while(component<widths.origins||component<widths.domains) {
  bool has_origins=component<widths.origins;
  bool has_domains=component<widths.domains;
  host.begin(context,component,has_origins?1:0,(has_origins||has_domains)?1:0);
  if(has_origins) {
   CallFactInput input=host.input(context);
   while(has_call_input(input)) {
    if(input.original!=address()){host.merge_input(context,input.original);}
    else{host.keep_origin(context,input.identity);}
    input=host.input(context);
   }
  }
  if(has_domains) {
   ProofCallDomain next=host.domain(context);
   while(next.original!=address()) {
    if(next.kind==1){host.common(context,next.original);}
    else if(next.kind==2){host.derived(context,next.original);}
    else{host.direct(context,next.original);}
    next=host.domain(context);
   }
  }
  component+=1u64;
 }
}

extern "C" void capture_selected_proof(address context,address indices,usize count,
 usize width,usize registers,CaptureProofHost host) on cpu
 requires nonzero(host.all) requires nonzero(host.component) {
 Span selected=Span(indices,count);
 if(count==width) {
  usize index=0u64;
  while(index<count&&word_at(selected,index)==index) { index+=1u64; }
  if(index==count) { host.all(context); return; }
 }
 usize index=0u64;
 while(index<count) {
  usize component=word_at(selected,index);
  host.component(context,component,component<registers?1:0);
  index+=1u64;
 }
}

extern "C" void bind_output_proof(address context,ProofOutputShape shape,ProofOutputHost host) on cpu
 requires nonzero(host.bind_address) requires nonzero(host.bind_view)
 requires nonzero(host.origins) requires nonzero(host.domains) requires nonzero(host.conditions) {
 usize index=0u64;
 while(index<shape.addresses){host.bind_address(context,index);index+=1u64;}
 index=0u64;
 while(index<shape.views){host.bind_view(context,index);index+=1u64;}
 index=0u64;
 while(index<shape.origins){host.origins(context,index);index+=1u64;}
 index=0u64;
 while(index<shape.domains){host.domains(context,index);index+=1u64;}
 host.conditions(context);
}
