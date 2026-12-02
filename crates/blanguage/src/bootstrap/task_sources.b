module bootstrap.task_sources;
import bootstrap.condition_graph;
import bootstrap.proof_facts;
import bootstrap.fact_key;
import bootstrap.scalar_fold;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.condition_index;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address records) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

extern "C" address take_root(address pending) on cpu {
    let root=unsafe_position<address>(pending);
    unsafe_position<address>(pending)=address();
    return root;
}

struct TaskSourceSet {
    u32 known;
    ProofRangeStorage ranges;
};

struct TaskSourceRow {
    TaskSourceSet set;
    usize consumers;
};

address source_row(address table, usize index) on cpu {
    return unsafe_address(address_bits(table)+index*size_of<TaskSourceRow>());
}

TaskSourceSet leaf_task_sources(address facts,address identity) on cpu {
    FactCursor cursor=fact_tree_cursor(facts);
    while(true) {
        let record=fact_tree_next(facts,address_of(cursor),0);
        if(record==address()) {
            return TaskSourceSet(0,ProofRangeStorage(0u64,BitRange(0u64,0u64)));
        }
        FactView fact=inspect_fact(record);
        if(fact.kind!=FactKind::Minimum || fact_scalar_tag(fact.scalar)!=BuiltinScalar::U32 ||
            order_identity(fact.first,identity)!=0) {
            continue;
        }
        fact.kind=FactKind::Maximum;
        FactKey key;
        let maximum=unsafe_address(address_bits(address_of(key)));
        materialize_fact(fact,maximum);
        if(fact_tree_contains(facts,maximum)!=0) {
            return TaskSourceSet(1,ProofRangeStorage(1u64,BitRange(fact.value,fact.value)));
        }
    }
}

void finish_source_use(address row) on cpu {
    unsafe_position<TaskSourceRow>(row).consumers-=1u64;
    if(unsafe_position<TaskSourceRow>(row).consumers==0u64) {
        proof_range_drop(address_of(unsafe_position<TaskSourceRow>(row).set.ranges));
    }
}

TaskSourceSet combine_task_sources(address left,address right,bool either) on cpu {
    let left_known=unsafe_position<TaskSourceRow>(left).set.known!=0;
    let right_known=unsafe_position<TaskSourceRow>(right).set.known!=0;
    TaskSourceSet output=TaskSourceSet(u32(either ? left_known&&right_known : left_known||right_known),
        ProofRangeStorage(0u64,BitRange(0u64,0u64)));
    if(output.known==0) { return output; }

    let lhs=address_of(unsafe_position<TaskSourceRow>(left).set.ranges);
    let rhs=address_of(unsafe_position<TaskSourceRow>(right).set.ranges);
    let ranges=address_of(output.ranges);
    if(!left_known || !right_known) {
        proof_range_clone(left_known ? lhs : rhs,ranges);
        return output;
    }
    let a=RangeRecords(proof_range_records(lhs),unsafe_position<ProofRangeStorage>(lhs).count);
    let b=RangeRecords(proof_range_records(rhs),unsafe_position<ProofRangeStorage>(rhs).count);
    if(either) {
        array<address,2> sides=array<address,2>(a.records,b.records);
        range_set_union(address_of(sides),a.count,b.count,c_function(proof_range_side),ranges,c_function(proof_range_push));
    } else {
        range_set_intersection(a,b,ranges);
    }
    return output;
}

extern "C" u32 task_return_sources(address root,address identity,address output) on cpu {
    TraversalStack stack=TraversalStack(address(),0u64,0u64);
    address pending=root;
    clause_postorder_start(stack,address_of(pending),c_function(take_root));
    CanonicalGraph graph=CanonicalGraph(OrderedTree(address(),0u64,0u64,0u64),IdentityTable(address(),0u64,0u64));
    let owner=address_of(graph);
    condition_node_ids(address_of(stack),owner,0);
    traversal_stack_drop(stack);
    let root_index=condition_node_index(owner,address_bits(unsafe_position<address>(root)));
    let count=graph.nodes.count;
    let results=HeapAlloc(GetProcessHeap(),8,count*size_of<TaskSourceRow>());
    if(results==address()){abort();}
    usize index=0u64;
    while(index<count) {
        let node=condition_node_at(owner,index);
        if(node.kind==NodeKind::Both || node.kind==NodeKind::Either) {
            unsafe_position<TaskSourceRow>(source_row(results,node.first)).consumers+=1u64;
            unsafe_position<TaskSourceRow>(source_row(results,node.second)).consumers+=1u64;
        }
        index+=1u64;
    }

    index=0u64;
    while(index<count) {
        let node=condition_node_at(owner,index);
        let row=source_row(results,index);
        if(node.kind==NodeKind::Impossible) {
            unsafe_position<TaskSourceRow>(row).set.known=1;
        } else if(node.kind==NodeKind::Facts) {
            unsafe_position<TaskSourceRow>(row).set=leaf_task_sources(node.facts,identity);
        } else {
            let left=source_row(results,node.first);
            let right=source_row(results,node.second);
            unsafe_position<TaskSourceRow>(row).set=combine_task_sources(left,right,node.kind==NodeKind::Either);
            finish_source_use(left);
            finish_source_use(right);
        }
        index+=1u64;
    }
    let result=unsafe_position<TaskSourceRow>(source_row(results,root_index)).set;
    unsafe_position<ProofRangeStorage>(output)=result.ranges;
    HeapFree(GetProcessHeap(),0,results);
    condition_graph_drop(owner);
    return result.known;
}
