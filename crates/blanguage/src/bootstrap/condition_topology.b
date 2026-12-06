module bootstrap.condition_topology;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.numeric_bounds;
import bootstrap.names;
import bootstrap.condition_search;
import bootstrap.condition_query_plan;
import bootstrap.condition_index;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.scalar_fold;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

u64 numbered_clause_key(address clause) on cpu {
    return address_bits(unsafe_position<address>(clause));
}

struct NumberedPair { usize left; usize right; };

NumberedPair number_condition_pair(address owner,address left,address right) on cpu {
    TraversalStack pending=TraversalStack(address(),0u64,0u64);
    clause_postorder_push(pending,right);
    clause_postorder_push(pending,left);
    condition_node_ids(address_of(pending),owner,0);
    traversal_stack_drop(pending);
    return NumberedPair(condition_node_index(owner,numbered_clause_key(left)),
        condition_node_index(owner,numbered_clause_key(right)));
}

extern "C" u32 overlap(address left,address right,u32 right_truth) on cpu {
    CanonicalGraph numbered=CanonicalGraph(OrderedTree(address(),0u64,0u64,0u64),IdentityTable(address(),0u64,0u64));
    let owner=address_of(numbered);
    let roots=number_condition_pair(owner,left,right);
    let found=search_numbered_conditions(condition_seal(owner),roots.left,roots.right,right_truth,1,NO_SHARED_CONDITION);
    condition_graph_drop(owner);
    return found;
}

extern "C" u32 equivalent(address left,address right) on cpu {
    if(numbered_clause_key(left)==numbered_clause_key(right)){return 1;}
    CanonicalGraph numbered=CanonicalGraph(OrderedTree(address(),0u64,0u64,0u64),IdentityTable(address(),0u64,0u64));
    let owner=address_of(numbered);
    let roots=number_condition_pair(owner,left,right);
    u32 equal=1;
    if (roots.left!=roots.right) {
        condition_seal(owner);
        let query=prepare_equivalence_query(numbered.nodes,roots.left,roots.right);
        if (query.directions!=0) {
            equal=u32(search_numbered_conditions(query.nodes,query.first,query.second,0,query.directions,query.shared)==0);
        }
    }
    condition_graph_drop(owner);
    return equal;
}

extern "C" usize number_condition_root(address graph,address source,u32 keep_pairs) on cpu {
    TraversalStack pending=TraversalStack(address(),0u64,0u64);
    clause_postorder_push(pending,source);
    condition_node_ids(address_of(pending),graph,keep_pairs);
    traversal_stack_drop(pending);
    return condition_node_index(graph,numbered_clause_key(source));
}

extern "C" void missing_call_bounds(address source,address candidates,address missing) on cpu {
    CanonicalGraph graph=CanonicalGraph(OrderedTree(address(),0u64,0u64,0u64),IdentityTable(address(),0u64,0u64));
    let owner=address_of(graph);
    let root=number_condition_root(owner,source,0);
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

