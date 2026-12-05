module bootstrap.condition_search;
import bootstrap.ordered_tree;

const usize NO_QUERY_NODE=0xffffffffffffffffu64;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.proof_facts;
import bootstrap.numeric_bounds;
import bootstrap.clause_storage;
import bootstrap.fact_key;
struct Span { address data; usize count; };

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

address stack_slot(address records,u64 index,u64 stride) on cpu {
    return unsafe_address(address_bits(records)+index*stride);
}

address stack_append<T>(inout TraversalStack stack) on cpu {
    u64 stride=size_of<T>();
    if(stack.length==stack.capacity){grow_traversal_stack(stack,stride);}
    let slot=stack_slot(stack.records,stack.length,stride);
    stack.length+=1u64;
    return slot;
}

void stack_push<T>(inout TraversalStack stack,T value) on cpu {
    unsafe_position<T>(stack_append<T>(stack))=value;
}

T stack_pop<T>(inout TraversalStack stack) on cpu {
    stack.length-=1u64;
    return unsafe_position<T>(stack_slot(stack.records,stack.length,size_of<T>()));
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

struct QueryAssignment { usize node; u32 truth; };
struct QueryFactsCursor { address source; FactCursor position; };
struct QueryCheckpoint { usize nodes; usize facts; usize negative; usize choice; };
struct QueryAlternative {
 QueryAssignment gate;
 address key;
 QueryFactsCursor remaining;
 QueryCheckpoint checkpoint;
};
struct QuerySearch {
 TraversalStack pending;
 TraversalStack trail;
 TraversalStack alternatives;
 TraversalStack additions;
 OrderedTree facts;
 PreparedConflicts conflicts;
 bool prepared;
};

QuerySearch query_create() on cpu {
 TraversalStack stack=TraversalStack(address(),0u64,0u64);
 OrderedTree tree=OrderedTree(address(),0u64,0u64,0u64);
 return QuerySearch(stack,stack,stack,stack,tree,PreparedConflicts(tree,tree),false);
}

void query_release_conflicts(inout QuerySearch search) on cpu {
 if(search.prepared){
  release_prepared_conflicts(address_of(search.conflicts));
  search.prepared=false;
 }
}

void query_drop_search(inout QuerySearch search) on cpu {
 query_release_conflicts(search);
 fact_tree_clear(address_of(search.facts));
 traversal_stack_drop(search.pending);
 traversal_stack_drop(search.trail);
 traversal_stack_drop(search.alternatives);
 traversal_stack_drop(search.additions);
}

bool query_changes_aliases(address key) on cpu {
 FactView fact=read_fact_fields(key);
 return fact.kind==FactKind::Equal ||
     (fact.kind==FactKind::Index&&unsafe_position<DomainKind>(fact.payload)==DomainKind::Computed);
}

void query_add(inout QuerySearch search,address key) on cpu {
 bool aliases=query_changes_aliases(key);
 if(!aliases&&search.prepared&&prepared_insert_conflict_fact(address_of(search.conflicts),key)==0){return;}
 if(fact_tree_insert(address_of(search.facts),key)==0){return;}
 RtlMoveMemory(stack_append<FactKey>(search.additions),key,size_of<FactKey>());
 if(aliases){query_release_conflicts(search);}
}

void query_undo(inout QuerySearch search) on cpu {
 search.additions.length-=1u64;
 let key=stack_slot(search.additions.records,search.additions.length,size_of<FactKey>());
 fact_tree_remove(address_of(search.facts),key);
 if(query_changes_aliases(key)){query_release_conflicts(search);}
 else if(search.prepared){prepared_remove_conflict_fact(address_of(search.conflicts),key);}
}

void query_add_leaf(inout QuerySearch search,address facts) on cpu {
 FactCursor cursor=fact_tree_cursor(facts);
 address key=fact_tree_next(facts,address_of(cursor),0);
 while(key!=address()){
  query_add(search,key);
  key=fact_tree_next(facts,address_of(cursor),0);
 }
}

bool query_has_conflict(inout QuerySearch search) on cpu {
 if(!search.prepared){
  prepare_conflicts(address_of(search.conflicts),address_of(search.facts));
  search.prepared=true;
 }
 return prepared_conflict(address_of(search.conflicts),address_of(search.facts))!=0;
}

void seed_query(inout TraversalStack pending,ConditionNodes nodes) on cpu {
 usize id=0u64;
 while(id<nodes.count){
  NodeFields node=condition_fields(nodes,id);
  if(node.kind==NodeKind::Impossible){stack_push(pending,QueryAssignment(id,0));}
  else if(node.kind==NodeKind::Facts&&unsafe_position<OrderedTree>(node.facts).count==0u64){
   stack_push(pending,QueryAssignment(id,1));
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

void query_rewind(inout TraversalStack trail,address values,usize length) on cpu {
 while(trail.length>length){set_value(values,stack_pop<usize>(trail),0);}
}

void query_clear_search(inout QuerySearch search,address values) on cpu {
 query_rewind(search.trail,values,0u64);
 search.pending.length=0u64;
 search.alternatives.length=0u64;
 search.additions.length=0u64;
 query_release_conflicts(search);
 fact_tree_clear(address_of(search.facts));
}

bool propagate(inout QuerySearch search,Graph graph) on cpu {
 address values=graph.values;
 while(search.pending.length!=0u64){
  QueryAssignment assignment=stack_pop<QueryAssignment>(search.pending);
  usize id=assignment.node;
  u32 truth=assignment.truth+1;
  u32 old=value_at(values,id);
  if(old!=0){if(old!=truth){return false;}continue;}
  set_value(values,id,truth);
  stack_push(search.trail,id);
  NodeFields node=condition_fields(graph.nodes,id);
  usize start=unsafe_position<usize>(parent_address(graph.offsets,id));
  usize limit=unsafe_position<usize>(parent_address(graph.offsets,id+1u64));
  usize own=u32(node.kind)>=2 ? 1u64 : 0u64;
  usize at=0u64;
  while(at<own+limit-start){
   usize parent=at<own ? id : unsafe_position<usize>(parent_address(graph.parents,start+at-own));
   NodeFields gate=condition_fields(graph.nodes,parent);
   u32 either=gate.kind==NodeKind::Either ? 2 : 1;
   u32 left=value_at(values,gate.first);
   u32 right=value_at(values,gate.second);
   u32 result=0;
   if(left==either||right==either){result=either;}
   else if(left!=0&&right!=0){result=3-either;}
   u32 required=value_at(values,parent);
   if(required!=0&&result!=0){if(required!=result){return false;}}
   else if(required==0&&result!=0){stack_push(search.pending,QueryAssignment(parent,result-1));}
   else if(required!=0){
    if(left==0&&(required!=either||right!=0)){stack_push(search.pending,QueryAssignment(gate.first,required-1));}
    if(right==0&&(required!=either||left!=0)){stack_push(search.pending,QueryAssignment(gate.second,required-1));}
   }
   at+=1u64;
  }
 }
 return true;
}

bool query_accept_facts(inout QuerySearch search,Graph graph,Span trail,usize from,address next) on cpu {
    usize before=search.additions.length;
    usize at=from;
    while(at<trail.count){
        usize id=word_at(trail,at);
        NodeFields node=condition_fields(graph.nodes,id);
        if(value_at(graph.values,id)==2&&node.kind==NodeKind::Facts){query_add_leaf(search,node.facts);}
        at+=1u64;
    }
    if(next!=address()){query_add(search,next);}
    return search.additions.length==before||!query_has_conflict(search);
}

QueryFactsCursor query_next_negative(Graph graph,Span trail,inout usize at) on cpu {
    while(at<trail.count){
        usize id=word_at(trail,at);
        at+=1u64;
        NodeFields node=condition_fields(graph.nodes,id);
        if(node.kind==NodeKind::Facts&&value_at(graph.values,id)==1){
            return QueryFactsCursor(node.facts,fact_tree_cursor(node.facts));
        }
    }
    return QueryFactsCursor(address(),FactCursor(0u64,0u64));
}

address query_invert_next(inout QueryFactsCursor cursor,address inverse) on cpu {
    u8 unsigned32=u8(u32(BuiltinScalar::U32));
    while(true){
        address key=fact_tree_next(cursor.source,address_of(cursor.position),0);
        if(key==address()){return address();}
        FactView fact=inspect_fact(key);
        let order=fact.kind==FactKind::NotEqual ? order_identity(fact.first,fact.second) : i32(0);
        FactView opposite=complement_fact(fact,address_of(unsigned32),order);
        if(opposite.present!=0){
            materialize_fact(opposite,inverse);
            return key;
        }
    }
}

QueryAssignment query_unassigned_gate(Graph graph,Span trail,inout usize choice) on cpu {
    while(choice<trail.count){
        usize id=word_at(trail,choice);
        NodeFields node=condition_fields(graph.nodes,id);
        u32 either=node.kind==NodeKind::Either ? 1 : 0;
        if(u32(node.kind)>=2&&value_at(graph.values,id)==either+1
            &&value_at(graph.values,node.first)==0&&value_at(graph.values,node.second)==0){
            return QueryAssignment(node.first,either);
        }
        choice+=1u64;
    }
    return QueryAssignment(NO_QUERY_NODE,0);
}

QueryAlternative query_restore(inout QuerySearch search,address values) on cpu {
    QueryAlternative alternative=stack_pop<QueryAlternative>(search.alternatives);
    search.pending.length=0u64;
    query_rewind(search.trail,values,alternative.checkpoint.nodes);
    while(search.additions.length>alternative.checkpoint.facts){query_undo(search);}
    return alternative;
}

struct SearchPosition {
    QueryCheckpoint checkpoint;
    QueryFactsCursor negative;
    address next;
};

enum PathResult : u32 { Closed=0; Pending=1; Satisfiable=2; };

PathResult query_negation(inout QuerySearch search,inout SearchPosition position,address inverse) on cpu {
    address key=query_invert_next(position.negative,inverse);
    if(key==address()){return PathResult::Closed;}
    if(position.negative.position.front!=0u64){
        stack_push(search.alternatives,QueryAlternative(QueryAssignment(0u64,0),key,position.negative,position.checkpoint));
    }
    position.negative=QueryFactsCursor(address(),FactCursor(0u64,0u64));
    position.next=inverse;
    return PathResult::Pending;
}

PathResult query_gate_choice(inout QuerySearch search,Graph graph,Span trail,inout SearchPosition position) on cpu {
    QueryAssignment gate=query_unassigned_gate(graph,trail,position.checkpoint.choice);
    if(gate.node==NO_QUERY_NODE){return PathResult::Satisfiable;}
    QueryAssignment other=QueryAssignment(gate.node,1-gate.truth);
    stack_push(search.alternatives,QueryAlternative(other,address(),position.negative,position.checkpoint));
    stack_push(search.pending,gate);
    position.checkpoint.choice+=1u64;
    position.next=address();
    return PathResult::Pending;
}

PathResult query_path(inout QuerySearch search,Graph graph,inout SearchPosition position,address inverse) on cpu {
    if(!propagate(search,graph)){return PathResult::Closed;}
    Span trail=Span(search.trail.records,search.trail.length);
    if(!query_accept_facts(search,graph,trail,position.checkpoint.nodes,position.next)){return PathResult::Closed;}
    position.checkpoint.nodes=trail.count;
    position.checkpoint.facts=search.additions.length;
    // A false leaf constrains this path before any further gate choice.
    if(position.negative.source==address()){
        position.negative=query_next_negative(graph,trail,position.checkpoint.negative);
    }
    if(position.negative.source!=address()){return query_negation(search,position,inverse);}
    return query_gate_choice(search,graph,trail,position);
}

u32 query_search(usize first,usize second,u32 right_truth,inout QuerySearch search,Graph graph) on cpu {
    seed_query(search.pending,graph.nodes);
    stack_push(search.pending,QueryAssignment(first,1));
    stack_push(search.pending,QueryAssignment(second,right_truth));
    SearchPosition position=SearchPosition(QueryCheckpoint(0u64,0u64,0u64,0u64),
        QueryFactsCursor(address(),FactCursor(0u64,0u64)),address());
    FactKey inverted;
    let inverse=unsafe_address(address_bits(address_of(inverted)));
    while(true){
        PathResult result=query_path(search,graph,position,inverse);
        if(result==PathResult::Pending){continue;}
        if(result==PathResult::Satisfiable){return 1;}
        if(search.alternatives.length==0u64){return 0;}
        QueryAlternative alternative=query_restore(search,graph.values);
        position=SearchPosition(alternative.checkpoint,alternative.remaining,alternative.key);
        if(alternative.key==address()){stack_push(search.pending,alternative.gate);}
    }
}

extern "C" u32 search_numbered_conditions(ConditionNodes nodes,usize first,usize second,u32 right_truth,u32 directions) on cpu {
    Graph graph=connect_parents(nodes);
    QuerySearch search=query_create();
    u32 found=query_search(first,second,right_truth,search,graph);
    if(found==0&&directions==2){
        query_clear_search(search,graph.values);
        found=query_search(second,first,0,search,graph);
    }
    query_drop_search(search);
    drop_query_graph(graph);
    return found;
}
