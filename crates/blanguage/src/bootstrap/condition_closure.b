module bootstrap.condition_closure;
import bootstrap.condition_required_facts;
import bootstrap.condition_relation_bounds;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;

void append_required_facts(address environment,address source) on cpu {
    FactCursor cursor=fact_tree_cursor(source);
    let scan=address_of(cursor);
    address key=fact_tree_next(source,scan,0);
    while (key!=address()) {
        fact_tree_insert(environment,key);
        key=fact_tree_next(source,scan,0);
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

void project_required_facts(address environment,address roots,EqualityMembers members,address source,address numeric) on cpu {
    if (members.count == 0u64) { return; }
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    let projection=address_of(projected);
    project_alias_facts(environment,source,roots,members,address(),projection);
    if (source!=numeric) { project_alias_facts(environment,numeric,roots,members,address(),projection); }
    append_required_facts(environment,projection);
    fact_tree_clear(projection);
}

RequiredInput start_required_closure(address input,address output,address roots) on cpu {
    fact_tree_copy(input,output);
    let members=build_equality_members(roots);
    project_required_facts(output,roots,members,output,output);
    return RequiredInput(output,roots,members);
}

RequiredRound finish_required_round(RequiredInput input,RequiredEvaluation evaluation) on cpu {
    let value=evaluation.value;
    if (value.facts==address()) { return RequiredRound(input.members,RequiredClosureResult::Impossible); }

    let environment=input.environment;
    let roots=input.roots;
    EqualityMembers members=input.members;
    let additions=value.facts;
    let added=unsafe_position<OrderedTree>(additions).count!=0u64;
    u32 changed=0;
    let transferred=added&&value.record!=address()&&unsafe_position<OrderedTree>(environment).count==0u64;
    if(added){
        changed=extend_equality_roots(roots,additions);
        let close_roots=changed!=0||required_has_computed(additions);
        if(transferred){
            let adopted=unsafe_position<OrderedTree>(additions);
            unsafe_position<OrderedTree>(additions)=OrderedTree(address(),0u64,0u64,0u64);
            fact_tree_clear(environment);
            unsafe_position<OrderedTree>(environment)=adopted;
        }else{
            // The round's facts can be released as soon as this continuation returns.
            append_required_facts(environment,additions);
        }
        if(close_roots){changed|=close_computed_facts(roots,environment,address());}
    }

    let conflicts=address_of(unsafe_position<RequiredRecords>(evaluation.records).conflicts);
    RequiredClosureResult result=RequiredClosureResult::Impossible;
    match (relation_facts(roots,environment)) {
        RelationFactsResult::Impossible() {}
        RelationFactsResult::Facts(delta) {
            OrderedTree numeric=delta;
            let numeric_slot=address_of(numeric);
            let numeric_added=numeric.count!=0u64;
            if (numeric_added) {
                append_required_facts(environment,numeric_slot);
            }
            if(!added&&!numeric_added){
                result=RequiredClosureResult::Fixed;
            }else if(conflict_with_roots_in(conflicts,environment,roots)==0){
                if(changed!=0){
                    release_equality_members(members.records);
                    members=build_equality_members(roots);
                }
                if(changed!=0||transferred){
                    project_required_facts(environment,roots,members,environment,environment);
                }else{
                    project_required_facts(environment,roots,members,additions,numeric_slot);
                }
                result=RequiredClosureResult::Continue;
            }
            fact_tree_clear(numeric_slot);
        }
    }
    release_required(evaluation.records,value);
    return RequiredRound(members,result);
}
