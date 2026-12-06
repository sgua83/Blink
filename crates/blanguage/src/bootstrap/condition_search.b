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

// The query borrows fact keys until the original numbered graph is released.
struct QueryAtom { address key; usize node; };

extern "C" i32 compare_query_atom(address key,address row) on cpu {
    return order_fact<0>(key,unsafe_position<QueryAtom>(row).key);
}

usize query_fact_node(address nodes,address table,address key) on cpu {
    u64 stride=size_of<OrderedNode>()+size_of<QueryAtom>();
    OrderedPlace place=ordered_tree_seek(table,stride,key,c_function(compare_query_atom));
    if(place.entry!=address()){return unsafe_position<QueryAtom>(place.entry).node;}
    usize node=unsafe_position<TraversalStack>(nodes).length;
    stack_push(unsafe_position<TraversalStack>(nodes),NodeFields(NodeKind::Facts,key,0u64,0u64));
    address row=ordered_tree_insert_slot(table,stride,place.parent,place.order);
    unsafe_position<QueryAtom>(row)=QueryAtom(key,node);
    return node;
}

usize query_fact_group(address nodes,address atoms,address facts) on cpu {
    FactCursor cursor=fact_tree_cursor(facts);
    address key=fact_tree_next(facts,address_of(cursor),0);
    if(key==address()){return 0u64;}
    usize root=query_fact_node(nodes,atoms,key);
    while(true){
        key=fact_tree_next(facts,address_of(cursor),0);
        if(key==address()){return root;}
        usize child=query_fact_node(nodes,atoms,key);
        usize both=unsafe_position<TraversalStack>(nodes).length;
        stack_push(unsafe_position<TraversalStack>(nodes),NodeFields(NodeKind::Both,address(),root,child));
        root=both;
    }
}

TraversalStack read_query_graph(ConditionNodes original,address mapped) on cpu {
    TraversalStack nodes=TraversalStack(address(),0u64,0u64);
    OrderedTree atoms=OrderedTree(address(),0u64,0u64,0u64);
    // Share the unconditional and impossible nodes across the whole query.
    stack_push(nodes,NodeFields(NodeKind::Facts,address(),0u64,0u64));
    stack_push(nodes,NodeFields(NodeKind::Impossible,address(),0u64,0u64));
    usize id=0u64;
    while(id<original.count){
        NodeFields node=condition_fields(original,id);
        usize root=1u64;
        if(node.kind==NodeKind::Facts){
            root=query_fact_group(address_of(nodes),address_of(atoms),node.facts);
        }else if(u32(node.kind)>=2){
            usize left=unsafe_position<usize>(parent_address(mapped,node.first));
            usize right=unsafe_position<usize>(parent_address(mapped,node.second));
            root=left;
            if(left!=right){
                root=nodes.length;
                stack_push(nodes,NodeFields(node.kind,address(),left,right));
            }
        }
        unsafe_position<usize>(parent_address(mapped,id))=root;
        id+=1u64;
    }
    fact_tree_clear(address_of(atoms));
    return nodes;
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
struct QueryCheckpoint { usize nodes; usize facts; usize choice; };
struct QueryAlternative { QueryAssignment gate; QueryCheckpoint checkpoint; };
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
 return QuerySearch(stack,stack,stack,stack,tree,PreparedConflicts(tree,tree,tree),false);
}

void query_drop_search(inout QuerySearch search) on cpu {
 release_prepared_conflicts(address_of(search.conflicts));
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
 if(aliases){search.prepared=false;}
}

void query_undo(inout QuerySearch search) on cpu {
 search.additions.length-=1u64;
 let key=stack_slot(search.additions.records,search.additions.length,size_of<FactKey>());
 fact_tree_remove(address_of(search.facts),key);
 if(query_changes_aliases(key)){search.prepared=false;}
 else if(search.prepared){prepared_remove_conflict_fact(address_of(search.conflicts),key);}
}

bool query_has_conflict(inout QuerySearch search) on cpu {
 if(!search.prepared){
  prepare_conflicts(address_of(search.conflicts),address_of(search.facts));
  search.prepared=true;
 }
 return prepared_conflict(address_of(search.conflicts),address_of(search.facts))!=0;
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

void query_rewind_to(inout QuerySearch search,address values,QueryCheckpoint checkpoint) on cpu {
 search.pending.length=0u64;
 query_rewind(search.trail,values,checkpoint.nodes);
 while(search.additions.length>checkpoint.facts){query_undo(search);}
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

bool query_accept_facts(inout QuerySearch search,Graph graph,Span trail,usize from) on cpu {
    usize before=search.additions.length;
    FactKey inverse;
    let key_buffer=unsafe_address(address_bits(address_of(inverse)));
    u8 unsigned32=u8(u32(BuiltinScalar::U32));
    usize at=from;
    while(at<trail.count){
        usize id=word_at(trail,at);
        NodeFields node=condition_fields(graph.nodes,id);
        if(node.kind==NodeKind::Facts&&node.facts!=address()){
            if(value_at(graph.values,id)==2){
                query_add(search,node.facts);
            }else{
                FactView fact=inspect_fact(node.facts);
                let order=fact.kind==FactKind::NotEqual ? order_identity(fact.first,fact.second) : i32(0);
                FactView opposite=complement_fact(fact,address_of(unsigned32),order);
                if(opposite.present==0){return false;}
                materialize_fact(opposite,key_buffer);
                query_add(search,key_buffer);
            }
        }
        at+=1u64;
    }
    return search.additions.length==before||!query_has_conflict(search);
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

u32 query_search(usize first,usize second,u32 right_truth,inout QuerySearch search,Graph graph,
    QueryCheckpoint base) on cpu {
    QueryCheckpoint position=base;
    stack_push(search.pending,QueryAssignment(second,right_truth));
    stack_push(search.pending,QueryAssignment(first,1));
    while(true){
        if(propagate(search,graph)){
            Span trail=Span(search.trail.records,search.trail.length);
            if(query_accept_facts(search,graph,trail,position.nodes)){
                position.nodes=trail.count;
                position.facts=search.additions.length;
                QueryAssignment gate=query_unassigned_gate(graph,trail,position.choice);
                if(gate.node==NO_QUERY_NODE){return 1;}
                QueryAssignment other=QueryAssignment(gate.node,1-gate.truth);
                stack_push(search.alternatives,QueryAlternative(other,position));
                stack_push(search.pending,gate);
                position.choice+=1u64;
                continue;
            }
        }
        if(search.alternatives.length==0u64){return 0;}
        QueryAlternative alternate=stack_pop<QueryAlternative>(search.alternatives);
        query_rewind_to(search,graph.values,alternate.checkpoint);
        position=alternate.checkpoint;
        stack_push(search.pending,alternate.gate);
    }
}

extern "C" u32 search_numbered_conditions(ConditionNodes nodes,usize first,usize second,u32 right_truth,
    u32 directions,usize shared) on cpu {
    address mapped=query_storage(nodes.count*size_of<usize>());
    TraversalStack data=read_query_graph(nodes,mapped);
    usize left=unsafe_position<usize>(parent_address(mapped,first));
    usize right=unsafe_position<usize>(parent_address(mapped,second));
    usize common=shared==NO_SHARED_CONDITION ? shared : unsafe_position<usize>(parent_address(mapped,shared));
    HeapFree(GetProcessHeap(),0,mapped);
    Graph graph=connect_parents(ConditionNodes(data.records,data.length));
    QuerySearch search=query_create();
    stack_push(search.pending,QueryAssignment(0u64,1));
    stack_push(search.pending,QueryAssignment(1u64,0));
    if(common!=NO_SHARED_CONDITION){stack_push(search.pending,QueryAssignment(common,1));}
    u32 found=0;
    if(propagate(search,graph)){
        Span trail=Span(search.trail.records,search.trail.length);
        if(query_accept_facts(search,graph,trail,0u64)){
            let base=QueryCheckpoint(trail.count,search.additions.length,0u64);
            found=query_search(left,right,right_truth,search,graph,base);
            if(found==0&&directions==2){
                query_rewind_to(search,graph.values,base);
                found=query_search(right,left,0,search,graph,base);
            }
        }
    }
    query_drop_search(search);
    drop_query_graph(graph);
    traversal_stack_drop(data);
    return found;
}
