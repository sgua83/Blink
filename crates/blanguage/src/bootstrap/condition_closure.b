module bootstrap.condition_closure;
import bootstrap.condition_required_facts;
import bootstrap.condition_relation_bounds;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;

void append_required_facts(address environment,address source) on cpu {
    let count = fact_tree_union_count(environment, source);
    fact_tree_extend_ordered(environment, source, count);
}

bool required_has_computed(address facts) on cpu {
    FactCursor cursor = fact_tree_kind_range(facts, u32(FactKind::Index), u32(FactKind::Index));
    while (true) {
        let fact = fact_tree_next(facts, address_of(cursor), 0);
        if (fact == address()) { return false; }
        let domain = read_fact_fields(fact).payload;
        if (unsafe_position<DomainKind>(domain) == DomainKind::Computed) { return true; }
    }
}

void project_required_facts(address environment,address roots,address source,address numeric) on cpu {
    if (unsafe_position<OrderedTree>(roots).count == 0u64) { return; }
    let members = build_equality_members(roots);
    FactSlice projected = FactSlice(address(), 0u64, 0u64);
    let projection = address_of(projected);
    project_alias_facts_slice(environment, source, roots, members, address(), projection);
    if (numeric != address() && unsafe_position<OrderedTree>(numeric).count != 0u64) {
        project_alias_facts_slice(environment, numeric, roots, members, address(), projection);
    }
    release_equality_members(members.records);
    fact_slice_sort_unique(projection);
    fact_tree_merge_sorted_slice(environment, projection);
    fact_slice_clear(projection);
}

void start_required_closure(address input,address output,address roots) on cpu {
    fact_tree_copy(input,output);
    project_required_facts(output, roots, output, address());
}

RequiredClosureResult finish_required_round(address environment,address roots,RequiredEvaluation evaluation) on cpu {
    let value=evaluation.value;
    if (value.facts==address()) { return RequiredClosureResult::Impossible; }

    let records = evaluation.records;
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

    let conflicts=address_of(unsafe_position<RequiredRecords>(records).conflicts);
    RequiredClosureResult result=RequiredClosureResult::Impossible;
    match (relation_facts(roots, environment)) {
        RelationFactsResult::Impossible() {}
        RelationFactsResult::Facts(delta) {
            OrderedTree numeric = delta;
            let numeric_owner = address_of(numeric);
            let numeric_added = numeric.count != 0u64;
            if (numeric_added) { append_required_facts(environment, numeric_owner); }
            if (!added && !numeric_added) {
                result = RequiredClosureResult::Fixed;
            } else if (conflict_with_roots_in(conflicts, environment, roots) == 0) {
                if (changed != 0 || transferred) {
                    project_required_facts(environment, roots, environment, address());
                } else {
                    project_required_facts(environment, roots, additions, numeric_owner);
                }
                result = RequiredClosureResult::Continue;
            }
            fact_tree_clear(numeric_owner);
        }
    }
    release_required(records,value);
    return result;
}
