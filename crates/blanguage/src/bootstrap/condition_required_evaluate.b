module bootstrap.condition_required_evaluate;
import bootstrap.condition_topology;
import bootstrap.clause_storage;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.condition_closure;
import bootstrap.condition_required;
import bootstrap.condition_required_facts;
import bootstrap.condition_index;

u32 required_consume(address slot) on compute {
 usize remaining=unsafe_position<RequiredSlot>(slot).remaining-1u64;
 unsafe_position<RequiredSlot>(slot).remaining=remaining;
 return remaining==0u64 ? 1 : 0;
}
RequiredState required_state(u32 present) on compute {
 return present!=0 ? RequiredState::Ready : RequiredState::Impossible;
}
void discard_required(address records,address slot) on cpu {
    release_required(records,unsafe_position<RequiredSlot>(slot).value);
    unsafe_position<RequiredSlot>(slot).value=RequiredValue(address(),address());
}

RequiredValue take_required(address slot,u32 last) on cpu {
    let value=unsafe_position<RequiredSlot>(slot).value;
    if(last!=0){unsafe_position<RequiredSlot>(slot).value=RequiredValue(address(),address());}
    else{retain_required(value);}
    return value;
}

void store_required(address slot,RequiredValue value) on cpu {
    unsafe_position<RequiredSlot>(slot).value=value;
    unsafe_position<RequiredSlot>(slot).state=required_state(u32(value.facts!=address()));
}

RequiredState required_additions(address records,address slot,RequiredInput input) on cpu {
    let facts=unsafe_position<RequiredSlot>(slot).value.facts;
    if (unsafe_position<RequiredSlot>(slot).users == 1u64) {
        return required_state(u32(required_facts_consistent(records,input.environment,facts)));
    }
    RequiredState additions = unsafe_position<RequiredSlot>(slot).additions;
    if (additions == RequiredState::Pending) {
        additions = required_state(u32(required_facts_consistent(records,input.environment,facts)));
        unsafe_position<RequiredSlot>(slot).additions = additions;
    }
    return additions;
}
usize required_push(RequiredWork work,usize tail,usize id) on cpu {
    unsafe_position<usize>(required_pending(work.pending,tail))=id;
    return tail+1u64;
}

void required_abandon(RequiredWork work,usize tail,usize id) on cpu {
    usize position=required_push(work,tail,id);
    while(position>tail){
        position-=1u64;
        let current=unsafe_position<usize>(required_pending(work.pending,position));
        let slot=required_slot(work.slots,current);
        if(required_consume(slot)==0){continue;}
        let state=unsafe_position<RequiredSlot>(slot).state;
        if(state==RequiredState::Ready){discard_required(work.records,slot);}
        if(state==RequiredState::Pending){
            let node=required_node(work.nodes,current);
            if(node.kind==NodeKind::Both||node.kind==NodeKind::Either){
                position=required_push(work,position,node.first);
                position=required_push(work,position,node.second);
            }
        }
    }
}

bool child_is_impossible(RequiredWork work,usize node,address slot,RequiredInput input) on cpu {
    return required_node(work.nodes,node).kind==NodeKind::Either&&
        required_additions(work.records,slot,input)==RequiredState::Impossible;
}

void required_combine(RequiredWork work,NodeFields node,address destination,RequiredInput input) on cpu {
    let left=required_slot(work.slots,node.first);
    let right=required_slot(work.slots,node.second);
    let conjunction=node.kind==NodeKind::Both;
    let impossible=conjunction&&(unsafe_position<RequiredSlot>(right).state!=RequiredState::Ready||
        child_is_impossible(work,node.first,left,input)||child_is_impossible(work,node.second,right,input));
    let left_last=required_consume(left);
    let right_last=required_consume(right);
    if(impossible){
        if(left_last!=0){discard_required(work.records,left);}
        if(right_last!=0&&unsafe_position<RequiredSlot>(right).state==RequiredState::Ready){discard_required(work.records,right);}
        unsafe_position<RequiredSlot>(destination).state=RequiredState::Impossible;
        return;
    }
    let first=take_required(left,left_last);
    let second=take_required(right,right_last);
    let result=conjunction ? required_union_values(work.records,first,second)
        : required_common_values(work.records,input,first,second);
    store_required(destination,result);
}

usize required_step(RequiredWork work,RequiredInput input,usize tail) on cpu {
    let id=unsafe_position<usize>(required_pending(work.pending,tail));
    let slot=required_slot(work.slots,id);
    if(unsafe_position<RequiredSlot>(slot).state!=RequiredState::Pending){return tail;}
    let node=required_node(work.nodes,id);
    if(node.kind==NodeKind::Impossible){
        unsafe_position<RequiredSlot>(slot).state=RequiredState::Impossible;
        return tail;
    }
    if(node.kind==NodeKind::Facts){
        store_required(slot,required_leaf_value(work.records,input.environment,node.facts));
        return tail;
    }
    let left=required_slot(work.slots,node.first);
    let first=unsafe_position<RequiredSlot>(left).state;
    if(first==RequiredState::Pending){
        return required_push(work,required_push(work,tail,id),node.first);
    }
    if(node.kind==NodeKind::Both&&first==RequiredState::Impossible){
        required_consume(left);
        required_abandon(work,tail,node.second);
        unsafe_position<RequiredSlot>(slot).state=RequiredState::Impossible;
        return tail;
    }
    let right=required_slot(work.slots,node.second);
    if(unsafe_position<RequiredSlot>(right).state==RequiredState::Pending){
        return required_push(work,required_push(work,tail,id),node.second);
    }
    required_combine(work,node,slot,input);
    return tail;
}

RequiredEvaluation required_evaluate(address query,RequiredInput input) on cpu {
    let work=required_start(query);
    usize tail=required_push(work,work.prepared,work.root);
    while(tail>work.prepared){
        tail=required_step(work,input,tail-1u64);
    }
    let root=required_slot(work.slots,work.root);
    let result=take_required(root,required_consume(root));
    release_required_shared(work.records);
    return RequiredEvaluation(result,work.records);
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct DeviceClause { CanonicalGraph graph; address query; RequiredInput input; };

bool prepare_required_environment(address environment,address roots) on cpu {
    extend_equality_roots(roots,environment);
    close_computed_facts(roots,environment,address());
    return contradictory_with_roots(environment,roots)==0;
}

address open_required_clause(address graph,address source) on cpu {
    let root=number_condition_root(graph,source,1);
    let query=required_create(condition_seal(graph));
    required_prepare(query,root);
    return query;
}

extern "C" address open_required_device_clause(address source,address environment,address output,address roots) on cpu {
    if (!prepare_required_environment(environment,roots)) { return address(); }
    let owner=HeapAlloc(GetProcessHeap(),8,size_of<DeviceClause>());
    if (owner==address()) { abort(); }
    let graph=address_of(unsafe_position<DeviceClause>(owner).graph);
    unsafe_position<DeviceClause>(owner).query=open_required_clause(graph,source);
    unsafe_position<DeviceClause>(owner).input=start_required_closure(environment,output,roots);
    return owner;
}

extern "C" bool required_device_clause_round(address owner,address output) on cpu {
    let state=unsafe_position<DeviceClause>(owner);
    let work=required_work(state.query);
    let node=required_node(work.nodes,work.root);
    if (node.kind!=NodeKind::Both && node.kind!=NodeKind::Either) { return false; }
    let input=state.input;
    unsafe_position<RequiredDeviceRound>(output)=RequiredDeviceRound(work.nodes,work.root,input.environment,input.roots,work.records);
    return true;
}

RequiredRound finish_required_query_round(address query,RequiredInput input,RequiredDeviceOutcome outcome,address facts) on cpu {
    if (outcome==RequiredDeviceOutcome::Host) {
        return finish_required_round(input,required_evaluate(query,input));
    }
    let records=required_work(query).records;
    RequiredValue value=RequiredValue(address(),address());
    if (outcome==RequiredDeviceOutcome::Facts) {
        value=create_required_value(records);
        fact_tree_clear(value.facts);
        unsafe_position<OrderedTree>(value.facts)=unsafe_position<OrderedTree>(facts);
        unsafe_position<OrderedTree>(facts)=OrderedTree(address(),0u64,0u64,0u64);
    }
    return finish_required_round(input,RequiredEvaluation(value,records));
}

extern "C" RequiredClosureResult advance_required_device_clause(address owner,RequiredDeviceOutcome outcome,address facts) on cpu {
    let state=unsafe_position<DeviceClause>(owner);
    let round=finish_required_query_round(state.query,state.input,outcome,facts);
    unsafe_position<DeviceClause>(owner).input.members=round.members;
    return round.result;
}

extern "C" void close_required_device_clause(address owner) on cpu {
    release_equality_members(unsafe_position<DeviceClause>(owner).input.members.records);
    required_drop(unsafe_position<DeviceClause>(owner).query);
    condition_graph_drop(address_of(unsafe_position<DeviceClause>(owner).graph));
    HeapFree(GetProcessHeap(),0,owner);
}

RequiredAnswer required_fact_closure(address query,address input,address output,address roots) on cpu {
    EqualityMembers members=start_required_closure(input,output,roots).members;
    RequiredClosureResult result=RequiredClosureResult::Continue;
    while (result==RequiredClosureResult::Continue) {
        let round=finish_required_query_round(query,RequiredInput(output,roots,members),RequiredDeviceOutcome::Host,address());
        members=round.members;
        result=round.result;
    }
    release_equality_members(members.records);
    return result==RequiredClosureResult::Fixed ? RequiredAnswer::Possible : RequiredAnswer::Impossible;
}

RequiredAnswer evaluate_required_clause(address source,address environment,address facts,address roots) on cpu {
    if (!prepare_required_environment(environment,roots)) { return RequiredAnswer::Impossible; }
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    CanonicalGraph graph=CanonicalGraph(empty,IdentityTable(address(),0u64,0u64));
    let owner=address_of(graph);
    let query=open_required_clause(owner,source);
    let answer=required_fact_closure(query,environment,facts,roots);
    required_drop(query);
    condition_graph_drop(owner);
    return answer;
}

RequiredAnswer required_result(address cache,address source_slot,address environment,address query,usize root,
    address output) on cpu {
    let payload=unsafe_position<address>(source_slot);
    if (cache!=address()) {
        let hit=required_cache_lookup(cache,payload,environment,output);
        if (hit!=RequiredCacheHit::Miss) {
            return hit==RequiredCacheHit::Possible ? RequiredAnswer::Possible : RequiredAnswer::Impossible;
        }
    }
    let empty=OrderedTree(address(),0u64,0u64,0u64);
    RequiredResult value=RequiredResult(empty,empty);
    let facts=address_of(value.facts);
    let roots=address_of(value.roots);
    RequiredAnswer answer=RequiredAnswer::Impossible;
    if (query==address()) {
        answer=evaluate_required_clause(source_slot,environment,facts,roots);
    } else {
        required_prepare(query,root);
        answer=required_fact_closure(query,environment,facts,roots);
    }
    if (cache!=address()) {
        let stored=answer==RequiredAnswer::Possible ? address_of(value) : address();
        required_cache_store(cache,payload,environment,stored,u32(output!=address()));
    }
    if (answer==RequiredAnswer::Possible && output!=address()) {
        unsafe_position<RequiredResult>(output)=value;
    } else {
        fact_tree_clear(facts);
        fact_tree_clear(roots);
    }
    return answer;
}

extern "C" RequiredAnswer clause_required_result(address cache,address source_slot,address environment,address output) on cpu {
    return required_result(cache,source_slot,environment,address(),0u64,output);
}

extern "C" u32 numbered_clause_possible(address cache,address source_slot,address query,usize root) on cpu {
    OrderedTree environment=OrderedTree(address(),0u64,0u64,0u64);
    return u32(required_result(cache,source_slot,address_of(environment),query,root,address())
        ==RequiredAnswer::Possible);
}
