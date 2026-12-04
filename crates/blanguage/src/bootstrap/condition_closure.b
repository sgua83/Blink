module bootstrap.condition_closure;
import bootstrap.condition_required_facts;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;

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

address project_required_facts(address environment,address output,address roots,EqualityMembers members,
    address first,address second) on cpu {
    if (members.count == 0u64) { return environment; }
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    let projection = address_of(projected);
    if (first != address()) { project_alias_facts(environment, first, roots, members, address(), projection); }
    if (second != address()) { project_alias_facts(environment, second, roots, members, address(), projection); }
    let result = extend_required_environment(environment, output, projection);
    fact_tree_clear(projection);
    return result;
}

extern "C" RequiredClosure start_required_closure(address input,address output,address roots) on cpu {
    let members=build_equality_members(roots);
    let environment=project_required_facts(input,output,roots,members,input,address());
    return RequiredClosure(RequiredInput(environment,roots,members),output);
}

extern "C" RequiredClosureResult finish_required_round(address closure,RequiredEvaluation evaluation,
    cfn<u32,address,address,address> numeric) on cpu requires nonzero(numeric) {
    RequiredValue value=evaluation.value;
    if(value.facts==address()){return RequiredClosureResult::Impossible;}

    let state=unsafe_position<RequiredClosure>(closure);
    let output=state.output;
    let roots=state.input.roots;
    address environment=state.input.environment;
    EqualityMembers members=state.input.members;
    let additions=value.facts;
    let added=unsafe_position<OrderedTree>(additions).count!=0u64;
    u32 changed=0;
    address condition_delta=address();
    if(added){
        changed=extend_equality_roots(roots,additions);
        let close_roots=changed!=0||required_has_computed(additions);
        condition_delta=additions;
        if(value.record!=address()&&unsafe_position<OrderedTree>(environment).count==0u64){
            let adopted=unsafe_position<OrderedTree>(additions);
            unsafe_position<OrderedTree>(additions)=OrderedTree(address(),0u64,0u64,0u64);
            release_required(evaluation.records,value);
            value=RequiredValue(address(),address());
            fact_tree_clear(output);
            unsafe_position<OrderedTree>(output)=adopted;
            environment=output;
            condition_delta=output;
        }else{
            // The round's facts can be released as soon as this continuation returns.
            environment=extend_required_environment(environment,output,additions);
        }
        if(close_roots){changed|=close_computed_facts(roots,environment,address());}
    }

    OrderedTree numeric_facts=OrderedTree(address(),0u64,0u64,0u64);
    let numeric_slot=address_of(numeric_facts);
    RequiredClosureResult result=RequiredClosureResult::Impossible;
    if(numeric(roots,environment,numeric_slot)!=0){
        let numeric_added=numeric_facts.count!=0u64;
        environment=extend_required_environment(environment,output,numeric_slot);
        if(!added&&!numeric_added){
            if(environment!=output){fact_tree_copy(environment,output);}
            result=RequiredClosureResult::Fixed;
        }else if(contradictory_with_roots(environment,roots)==0){
            if(changed!=0){
                release_equality_members(members.records);
                members=build_equality_members(roots);
                environment=project_required_facts(environment,output,roots,members,environment,address());
            }else{
                let numeric_delta=numeric_added&&condition_delta!=environment ? numeric_slot : address();
                environment=project_required_facts(environment,output,roots,members,condition_delta,numeric_delta);
            }
            result=RequiredClosureResult::Continue;
        }
    }
    fact_tree_clear(numeric_slot);
    release_required(evaluation.records,value);
    unsafe_position<RequiredClosure>(closure).input=RequiredInput(environment,roots,members);
    return result;
}

extern "C" void drop_required_closure(address closure) on cpu {
    release_equality_members(unsafe_position<RequiredClosure>(closure).input.members.records);
}
