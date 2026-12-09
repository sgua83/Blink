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

bool facts_affect_relations(address facts) on cpu {
    if (facts == address() || unsafe_position<OrderedTree>(facts).count == 0u64) { return false; }
    if (fact_tree_kind_range(facts, u32(FactKind::Index), u32(FactKind::Index)).front != 0u64) { return true; }
    if (fact_tree_kind_range(facts, u32(FactKind::Below), u32(FactKind::Below)).front != 0u64) { return true; }
    return fact_tree_kind_range(facts, u32(FactKind::Minimum), u32(FactKind::Maximum)).front != 0u64;
}

bool slice_affects_relations(address slice_owner) on cpu {
    FactSlice slice = unsafe_position<FactSlice>(slice_owner);
    let stride = size_of<FactKey>();
    u64 i = 0u64;
    while (i < slice.count) {
        let kind = unsafe_position<FactKind>(unsafe_address(address_bits(slice.keys) + i * stride));
        if (kind == FactKind::Index || kind == FactKind::Below || kind == FactKind::Minimum || kind == FactKind::Maximum) {
            return true;
        }
        i += 1u64;
    }
    return false;
}

u32 project_required_facts(address environment,address roots,address source,address numeric,
    EqualityMembers cached_members,address conflicts) on cpu {
    let root_count = unsafe_position<OrderedTree>(roots).count;
    if (root_count == 0u64) { return 0; }
    let own_members = cached_members.count != root_count;
    let members = own_members ? build_equality_members(roots) : cached_members;
    FactSlice projected = FactSlice(address(), 0u64, 0u64);
    let projection = address_of(projected);
    project_alias_facts_slice(environment, source, roots, members, address(), projection);
    if (numeric != address() && unsafe_position<OrderedTree>(numeric).count != 0u64) {
        project_alias_facts_slice(environment, numeric, roots, members, address(), projection);
    }
    if (own_members) { release_equality_members(members.records); }
    fact_slice_sort_unique(projection);
    let rel_dirty = u32(slice_affects_relations(projection));
    if (conflicts != address()) {
        conflict_append_slice_in(conflicts, projection, roots);
    }
    fact_tree_merge_sorted_slice(environment, projection);
    fact_slice_clear(projection);
    return rel_dirty;
}

void start_required_closure(address input,address output,address roots,EqualityMembers members) on cpu {
    fact_tree_copy(input,output);
    project_required_facts(output, roots, output, address(), members, address());
}

ClosureOutcome finish_required_round(address environment,address roots,RequiredEvaluation evaluation,
    address conflicts,EqualityMembers members,u32 relations_dirty,u32 conflicts_valid) on cpu {
    let value=evaluation.value;
    if (value.facts==address()) { return ClosureOutcome(RequiredClosureResult::Impossible, 0, 1, 0); }

    let records = evaluation.records;
    let additions=value.facts;
    let added=unsafe_position<OrderedTree>(additions).count!=0u64;
    let added_rel = added && facts_affect_relations(additions);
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

    let need_relations = relations_dirty != 0 || changed != 0 || added_rel;
    OrderedTree numeric = OrderedTree(address(), 0u64, 0u64, 0u64);
    bool possible = true;
    if (need_relations) {
        match (relation_facts(roots, environment)) {
            RelationFactsResult::Impossible() { possible = false; }
            RelationFactsResult::Facts(delta) { numeric = delta; }
        }
    }
    let numeric_added = numeric.count != 0u64;
    let numeric_owner = address_of(numeric);

    RequiredClosureResult result=RequiredClosureResult::Impossible;
    u32 next_rel_dirty = 0;
    u32 next_conf_valid = conflicts_valid;
    if (possible) {
        if (numeric_added) { append_required_facts(environment, numeric_owner); }
        if (!added && !numeric_added) {
            result = RequiredClosureResult::Fixed;
        } else {
            let incremental = changed == 0 && !transferred && conflicts_valid != 0;
            let conflict = incremental
                ? conflict_delta_with_roots_in(conflicts, environment, additions, numeric_owner, roots)
                : conflict_with_roots_in(conflicts, environment, roots);
            if (conflict == 0) {
                next_conf_valid = 1;
                let reuse_members = changed != 0 ? EqualityMembers(address(), 0u64) : members;
                u32 proj_rel = 0;
                if (changed != 0 || transferred) {
                    proj_rel = project_required_facts(environment, roots, environment, address(), reuse_members, conflicts);
                } else {
                    proj_rel = project_required_facts(environment, roots, additions, numeric_owner, reuse_members, conflicts);
                }
                next_rel_dirty = u32(numeric_added || proj_rel != 0);
                result = RequiredClosureResult::Continue;
            }
        }
    }
    fact_tree_clear(numeric_owner);
    release_required(records,value);
    return ClosureOutcome(result, u32(changed != 0), next_rel_dirty, next_conf_valid);
}
