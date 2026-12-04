module bootstrap.aggregate_proof;
import bootstrap.aggregate_positions;
import bootstrap.ownership_position;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_origins;

address aggregate_word(address base, usize offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

usize aggregate_component(AggregateComponents components, usize index) on cpu {
    return unsafe_position<usize>(aggregate_word(components.data, index * size_of<usize>()));
}

extern "C" void fill_choice_origins(ChoiceOriginInput input, address context,
    cfn<AggregateChoice,address,usize> choice, cfn<usize,address,usize> allocate) on cpu
    requires nonzero(choice) requires nonzero(allocate) {
    origin_rows_resize(input.origins, input.width);
    usize candidate = 0u64;
    while (candidate < input.count) {
        let components = choice(input.choices, candidate).components;
        usize index = 0u64;
        while (index < components.count) {
            let component = aggregate_component(components, index);
            let row = origin_row(input.origins, component);
            if (unsafe_position<OrderedTree>(row).count == 0u64) {
                let register = allocate(context, component);
                let key = make_key_identity(NumericIdentity(IdentityKind::Register, register, 0u64, 0u64));
                origin_list_insert(row, 0u64, unsafe_address(address_bits(address_of(key))));
            }
            index += 1u64;
        }
        candidate += 1u64;
    }
}

AggregateChoice fixed_aggregate_choice(AggregateProofInput input, usize index) on cpu {
    usize component = 0u64;
    while (component < input.width) {
        unsafe_position<usize>(aggregate_word(input.scratch, component * size_of<usize>()))
            = index * input.width + component;
        component += 1u64;
    }
    return AggregateChoice(AggregateComponents(input.scratch, input.width),
        aggregate_index_clause(input.fixed, index));
}

extern "C" address select_aggregate_facts(address context, AggregateProofInput input, AggregateProofHost host) on cpu
    requires nonzero(host.choice) requires nonzero(host.project) requires nonzero(host.facts)
    requires nonzero(host.refine) requires nonzero(host.join) {
    bool publish = input.registers.data != address();
    address related = publish ? clause_impossible() : address();
    usize index = 0u64;
    while (index < input.count) {
        bool fixed = input.fixed.kind != 0;
        let candidate = fixed ? fixed_aggregate_choice(input, index) : host.choice(input.choices, index);
        let origins = host.project(context, candidate.components);
        if (publish) {
            origin_rows_bind_registers(origins, input.registers.data, input.width,
                input.registers.count, RegisterOriginOrder::Primary);
        }
        let facts = host.facts(context);
        let condition = combine_clause_both(candidate.clause, facts);
        clause_release(facts);
        if (fixed) { clause_release(candidate.clause); }
        // Result registers describe the complete alternative before incoming feasibility is known.
        if (publish) {
            let next = combine_clause_either(related, condition);
            clause_release(related);
            related = next;
        }
        let scoped = combine_clause_both(input.path, condition);
        clause_release(condition);
        if (host.refine(context, scoped) != 0) { host.join(context, scoped); }
        clause_release(scoped);
        index += 1u64;
    }
    if (!publish) {
        clause_retain(input.path);
        return input.path;
    }
    let result = combine_clause_both(input.path, related);
    clause_release(related);
    return result;
}
