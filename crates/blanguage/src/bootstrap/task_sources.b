module bootstrap.task_sources;
import bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.fact_key;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.condition_index;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address records) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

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
    clause_postorder_push(stack,root);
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

struct TaskReturnGroup { RangeRecords values; usize control; u32 selected; };
struct TaskReturnGroupCell { OrderedNode node; TaskReturnGroup group; };

extern "C" i32 order_task_return_groups(address left,address right) on cpu {
    let a=unsafe_position<TaskReturnGroup>(left).values;
    let b=unsafe_position<TaskReturnGroup>(right).values;
    usize index=0u64;
    while(index<a.count && index<b.count) {
        let x=proof_range_record(a.records,index);
        let y=proof_range_record(b.records,index);
        if(x.lower!=y.lower) { return x.lower<y.lower ? i32(-1) : i32(1); }
        if(x.upper!=y.upper) {
            // A shorter run sorts first only when it ends the entire set.
            if(x.upper<y.upper) { return index+1u64==a.count ? i32(-1) : i32(1); }
            return index+1u64==b.count ? i32(1) : i32(-1);
        }
        index+=1u64;
    }
    return a.count==b.count ? i32(0) : a.count<b.count ? i32(-1) : i32(1);
}

bool task_return_groups_disjoint(RangeRecords a,RangeRecords b) on cpu {
    usize left=0u64;
    usize right=0u64;
    while(left<a.count && right<b.count) {
        let x=proof_range_record(a.records,left);
        let y=proof_range_record(b.records,right);
        if(x.upper<y.lower) { left+=1u64; }
        else if(y.upper<x.lower) { right+=1u64; }
        else { return false; }
    }
    return true;
}

struct TaskReturnMembership { u64 next; u32 present; };

TaskReturnMembership task_return_membership(RangeRecords ranges,u64 value) on cpu {
    usize index=0u64;
    while(index<ranges.count) {
        let range=proof_range_record(ranges.records,index);
        if(value<range.lower) { return TaskReturnMembership(range.lower,0); }
        if(value<=range.upper) { return TaskReturnMembership(range.upper+1u64,1); }
        index+=1u64;
    }
    return TaskReturnMembership(0x100000000u64,0);
}

void emit_task_return_cases(address groups,usize stride,usize index,RangeRecords values,address context,TaskReturnHost host) on cpu
    requires nonzero(host.begin) requires nonzero(host.restrict) requires nonzero(host.publish) {
    usize interval=0u64;
    while(interval<values.count) {
        let range=proof_range_record(values.records,interval);
        u64 value=range.lower;
        let end=range.upper+1u64;
        while(value<end) {
            host.begin(context,index);
            u64 next=end;
            FactCursor controls=ordered_tree_cursor(groups,stride);
            address entry=ordered_tree_step(groups,stride,address_of(controls),0);
            while(entry!=address()) {
                let group=unsafe_position<TaskReturnGroup>(entry);
                if(group.selected!=0) {
                    let member=task_return_membership(group.values,value);
                    next=min(next,member.next);
                    host.restrict(context,group.control,member.present);
                }
                entry=ordered_tree_step(groups,stride,address_of(controls),0);
            }
            host.publish(context);
            value=next;
        }
        interval+=1u64;
    }
}

usize compare_task_return_word(NativeEmitter code,usize origin,u8 comparison,u64 boundary) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let word=emit_constant(code,NATIVE_U32,u64(u32(boundary)));
    return emit_comparison(code,comparison,origin,word);
}

usize task_return_logic(NativeEmitter code,u32 operation,usize left,usize right) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let output=code.reg(code.context,NATIVE_BOOL);
    write_binary(code.output,output,operation,u8(0),left,right);
    code.emit(code.context,code.output);
    return output;
}

usize compare_task_return_range(NativeEmitter code,usize origin,BitRange range) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    if(range.lower==range.upper) {
        return compare_task_return_word(code,origin,u8(u32(ComparisonKind::Equal)),range.lower);
    }
    if(range.lower==0u64) {
        return compare_task_return_word(code,origin,u8(u32(ComparisonKind::LessEqual)),range.upper);
    }
    if(range.upper==0xffffffffu64) {
        return compare_task_return_word(code,origin,u8(u32(ComparisonKind::GreaterEqual)),range.lower);
    }
    let left=compare_task_return_word(code,origin,u8(u32(ComparisonKind::GreaterEqual)),range.lower);
    let right=compare_task_return_word(code,origin,u8(u32(ComparisonKind::LessEqual)),range.upper);
    return task_return_logic(code,NATIVE_AND,left,right);
}

extern "C" u32 select_task_return_groups(usize count,address context,usize origin,TaskReturnHost host,NativeEmitter code) on cpu
    requires nonzero(host.ranges) requires nonzero(host.active) requires nonzero(code.reg) requires nonzero(code.emit)
    requires nonzero(host.begin) requires nonzero(host.restrict) requires nonzero(host.publish) {
    OrderedTree groups=OrderedTree(address(),0u64,0u64,0u64);
    let owner=address_of(groups);
    let stride=size_of<TaskReturnGroupCell>();
    usize index=0u64;
    while(index<count) {
        let ranges=host.ranges(context,index);
        if(ranges.count!=0u64 && host.active(context,index)!=0) {
            let group=TaskReturnGroup(ranges,0u64,0);
            let found=ordered_tree_seek(owner,stride,address_of(group),c_function(order_task_return_groups));
            if(found.entry==address()) {
                let slot=ordered_tree_insert_slot(owner,stride,found.parent,found.order);
                unsafe_position<TaskReturnGroup>(slot)=group;
            }
        }
        index+=1u64;
    }
    if(groups.count<2u64) {
        fact_tree_clear(owner);
        return 0;
    }
    FactCursor cursor=ordered_tree_cursor(owner,stride);
    address entry=ordered_tree_step(owner,stride,address_of(cursor),0);
    u64 comparisons=groups.count;
    if(comparisons==2u64) {
        FactCursor following=cursor;
        let other=ordered_tree_step(owner,stride,address_of(following),0);
        if(task_return_groups_disjoint(unsafe_position<TaskReturnGroup>(entry).values,
            unsafe_position<TaskReturnGroup>(other).values)) { comparisons=1u64; }
    }
    while(comparisons!=0u64) {
        let values=unsafe_position<TaskReturnGroup>(entry).values;
        usize control=compare_task_return_range(code,origin,proof_range_record(values.records,0u64));
        usize range=1u64;
        while(range<values.count) {
            let right=compare_task_return_range(code,origin,proof_range_record(values.records,range));
            control=task_return_logic(code,NATIVE_OR,control,right);
            range+=1u64;
        }
        unsafe_position<TaskReturnGroup>(entry).control=control;
        unsafe_position<TaskReturnGroup>(entry).selected=1;
        entry=ordered_tree_step(owner,stride,address_of(cursor),0);
        comparisons-=1u64;
    }
    index=0u64;
    while(index<count) {
        emit_task_return_cases(owner,stride,index,host.ranges(context,index),context,host);
        index+=1u64;
    }
    fact_tree_clear(owner);
    return 1;
}

extern "C" void replay_nested_task(address output,address context,NestedTaskHost host) on cpu
    requires nonzero(host.parent) requires nonzero(host.root) requires nonzero(host.project) {
    TraversalStack chain=TraversalStack(address(),0u64,0u64);
    let stride=size_of<TaskCompletionParent>();
    address current=output;
    TaskCompletionParent parent=host.parent(current);
    while(parent.output!=address()) {
        if(chain.length==chain.capacity) { grow_traversal_stack(chain,stride); }
        let slot=unsafe_address(address_bits(chain.records)+chain.length*stride);
        unsafe_position<TaskCompletionParent>(slot)=parent;
        chain.length+=1u64;
        current=parent.output;
        parent=host.parent(current);
    }
    host.root(context,current);
    while(chain.length!=0u64) {
        chain.length-=1u64;
        let slot=unsafe_address(address_bits(chain.records)+chain.length*stride);
        host.project(context,unsafe_position<TaskCompletionParent>(slot));
    }
    traversal_stack_drop(chain);
}
