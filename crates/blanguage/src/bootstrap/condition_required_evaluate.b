module bootstrap.condition_required_evaluate;
import blink.windows.native_rows;
import bootstrap.condition_topology;
import bootstrap.clause_storage;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.condition_closure;
import bootstrap.condition_required;
import bootstrap.condition_required_facts;
import bootstrap.condition_required_step;
import bootstrap.condition_index;

struct DeviceClause { CanonicalGraph graph; address query; address environment; address roots; };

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
    let owner=alloc_zeroed(size_of<DeviceClause>());
    let graph=address_of(unsafe_position<DeviceClause>(owner).graph);
    let query=open_required_clause(graph,source);
    unsafe_position<DeviceClause>(owner).query=query;
    required_begin_closure(query);
    start_required_closure(environment,output,roots,required_sync_members(query,roots));
    unsafe_position<DeviceClause>(owner).environment=output;
    unsafe_position<DeviceClause>(owner).roots=roots;
    return owner;
}

extern "C" bool required_device_clause_round(address owner,address output) on cpu {
    let state=unsafe_position<DeviceClause>(owner);
    let work=required_work(state.query);
    let node=required_node(work.nodes,work.root);
    if (node.kind!=NodeKind::Both && node.kind!=NodeKind::Either) { return false; }
    unsafe_position<RequiredDeviceRound>(output)=RequiredDeviceRound(work.nodes,work.root,state.environment,state.roots,work.records);
    return true;
}

RequiredClosureResult finish_required_query_round(address query,address environment,address roots,RequiredDeviceOutcome outcome,address facts) on cpu {
    let records=required_work(query).records;
    let members=required_sync_members(query,roots);
    let conflicts=required_closure_conflicts(query);
    let rel_dirty=required_relations_dirty(query);
    let conf_valid=required_conflicts_valid(query);
    if (outcome==RequiredDeviceOutcome::Host) {
        let evaluation=required_evaluate(query,RequiredInput(environment,roots,members));
        let done=finish_required_round(environment,roots,evaluation,conflicts,members,rel_dirty,conf_valid);
        required_apply_closure_state(query,done.roots_changed,done.relations_dirty,done.conflicts_valid);
        return done.result;
    }
    RequiredValue value=RequiredValue(address(),address());
    if (outcome==RequiredDeviceOutcome::Facts) {
        value=create_required_value(records);
        fact_tree_clear(value.facts);
        unsafe_position<OrderedTree>(value.facts)=unsafe_position<OrderedTree>(facts);
        unsafe_position<OrderedTree>(facts)=OrderedTree(address(),0u64,0u64,0u64);
    }
    let done=finish_required_round(environment,roots,RequiredEvaluation(value,records),conflicts,members,rel_dirty,conf_valid);
    required_apply_closure_state(query,done.roots_changed,done.relations_dirty,done.conflicts_valid);
    return done.result;
}

extern "C" RequiredClosureResult advance_required_device_clause(address owner,RequiredDeviceOutcome outcome,address facts) on cpu {
    let state=unsafe_position<DeviceClause>(owner);
    return finish_required_query_round(state.query,state.environment,state.roots,outcome,facts);
}

extern "C" void close_required_device_clause(address owner) on cpu {
    required_drop(unsafe_position<DeviceClause>(owner).query);
    condition_graph_drop(address_of(unsafe_position<DeviceClause>(owner).graph));
    free_bytes(owner);
}

RequiredAnswer required_fact_closure(address query,address input,address output,address roots) on cpu {
    required_begin_closure(query);
    start_required_closure(input,output,roots,required_sync_members(query,roots));
    RequiredClosureResult result=RequiredClosureResult::Continue;
    while (result==RequiredClosureResult::Continue) {
        result=finish_required_query_round(query,output,roots,RequiredDeviceOutcome::Host,address());
    }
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
