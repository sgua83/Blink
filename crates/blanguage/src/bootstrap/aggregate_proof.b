module bootstrap.aggregate_proof;
import blink.windows.native_rows;
import bootstrap.aggregate_positions;
import bootstrap.ownership_position;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_columns;
import bootstrap.proof_ranges;
import bootstrap.prefix_facts_types;
import bootstrap.prefix_facts_fields;
import bootstrap.proof_sources;
import bootstrap.condition_required_evaluate;
import bootstrap.branch_refinement;
import bootstrap.proof_combination;
import bootstrap.proof_domain_join;
import bootstrap.value_proof_capture;
import bootstrap.condition_slots;
import bootstrap.condition_slot_fields;
import bootstrap.sparse_proof_columns;

struct OwnedChoiceItem {
    address components;
    usize count;
    address clause;
};

struct OwnedChoiceList {
    address items;
    usize count;
    usize capacity;
};

address aggregate_word(address base, usize offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

usize aggregate_component(address data, usize index) on cpu {
    return unsafe_position<usize>(aggregate_word(data, index * size_of<usize>()));
}

OwnedChoiceItem read_owned_choice(address choices, usize index) on cpu {
    let list = unsafe_position<OwnedChoiceList>(choices);
    return unsafe_position<OwnedChoiceItem>(aggregate_word(list.items, index * size_of<OwnedChoiceItem>()));
}

extern "C" void push_owned_choice(address context, AggregateChoice candidate) on cpu {
    OwnedChoiceList list = unsafe_position<OwnedChoiceList>(context);
    if (list.count == list.capacity) {
        usize next_cap = list.capacity == 0u64 ? 4u64 : list.capacity * 2u64;
        address next_items = alloc_bytes(u64(next_cap) * u64(size_of<OwnedChoiceItem>()));
        if (list.count > 0u64) {
            copy_bytes(next_items, list.items, list.count * size_of<OwnedChoiceItem>());
            free_bytes(list.items);
        }
        list.items = next_items;
        list.capacity = next_cap;
    }
    address comps = address();
    if (candidate.components.count > 0u64) {
        usize bytes = candidate.components.count * size_of<usize>();
        comps = alloc_bytes(u64(bytes));
        copy_bytes(comps, candidate.components.data, bytes);
    }
    unsafe_position<OwnedChoiceItem>(aggregate_word(list.items, list.count * size_of<OwnedChoiceItem>()))
        = OwnedChoiceItem(comps, candidate.components.count, candidate.clause);
    list.count += 1u64;
    unsafe_position<OwnedChoiceList>(context) = list;
}

extern "C" void drop_owned_choices(address choices) on cpu {
    if (choices == address()) { return; }
    OwnedChoiceList list = unsafe_position<OwnedChoiceList>(choices);
    usize i = 0u64;
    while (i < list.count) {
        OwnedChoiceItem item = unsafe_position<OwnedChoiceItem>(aggregate_word(list.items, i * size_of<OwnedChoiceItem>()));
        if (item.components != address()) { free_bytes(item.components); }
        clause_release(item.clause);
        i += 1u64;
    }
    if (list.items != address()) { free_bytes(list.items); }
    free_bytes(choices);
}

extern "C" address collect_owned_choices(
    address targets, usize target_count,
    address owner, usize owner_count,
    PositionView positions,
    cfn<u32, address, address> equal
) on cpu requires nonzero(equal) {
    address scratch = target_count > 0u64 ? alloc_zeroed(u64(target_count) * u64(size_of<usize>())) : address();
    address list = alloc_zeroed(u64(size_of<OwnedChoiceList>()));
    OwnedSelection input = OwnedSelection(
        AggregateComponents(targets, target_count),
        AggregateComponents(owner, owner_count),
        scratch,
        positions
    );
    OwnedSelectionHost host = OwnedSelectionHost(list, equal, c_function(push_owned_choice));
    u32 ok = collect_owned_proof_choices(input, host);
    if (scratch != address()) { free_bytes(scratch); }
    if (ok == 0) {
        drop_owned_choices(list);
        return address();
    }
    return list;
}

extern "C" usize fill_owned_choice_origins(
    address origins, usize width, address choices, usize base_register, address out_components
) on cpu {
    origin_rows_resize(origins, width);
    usize count = unsafe_position<OwnedChoiceList>(choices).count;
    usize allocated = 0u64;
    usize candidate = 0u64;
    while (candidate < count) {
        OwnedChoiceItem item = read_owned_choice(choices, candidate);
        usize index = 0u64;
        while (index < item.count) {
            usize component = aggregate_component(item.components, index);
            address row = origin_row(origins, component);
            if (unsafe_position<OrderedTree>(row).count == 0u64) {
                usize reg = base_register + allocated;
                unsafe_position<usize>(aggregate_word(out_components, allocated * size_of<usize>())) = component;
                allocated += 1u64;
                IdentityKey key = make_key_identity(NumericIdentity(IdentityKind::Register, reg, 0u64, 0u64));
                origin_list_insert(row, 0u64, unsafe_address(address_bits(address_of(key))));
            }
            index += 1u64;
        }
        candidate += 1u64;
    }
    return allocated;
}

void drop_proof_record(address proof, ProofStorageRows field_host) on cpu
    requires nonzero(field_host.views.stride) requires nonzero(field_host.views.empty) requires nonzero(field_host.views.drop)
    requires nonzero(field_host.addresses.stride) requires nonzero(field_host.addresses.empty) requires nonzero(field_host.addresses.drop) {
    ProofRecordColumns cols = proof_record_columns(proof);
    origin_rows_clear(cols.origins);
    condition_slots_clear(cols.conditions);
    proof_range_column_clear(cols.ranges);
    proof_column_clear(cols.nonzero, ProofColumnKind::Nonzero);
    proof_column_clear(cols.domains, ProofColumnKind::Domains);
    proof_owned_column_clear(cols.views, field_host.views);
    proof_owned_column_clear(cols.addresses, field_host.addresses);
}

void join_selected_proof(address selected, address current, usize width,
    cfn<void, address, address, usize> join_extra) on cpu requires nonzero(join_extra) {
    OrderedTree next_conditions = OrderedTree(address(), 0u64, 0u64, 0u64);
    address next_cond_addr = unsafe_address(address_bits(address_of(next_conditions)));
    proof_join_conditions(next_cond_addr, selected, current, width, address(), address(), 0u64, 0u64);
    join_extra(selected, current, width);
    proof_join_numeric(selected, current, width);
    ProofRecordColumns cols = proof_record_columns(selected);
    condition_slots_clear(cols.conditions);
    unsafe_position<OrderedTree>(cols.conditions) = next_conditions;
}

AggregateChoice next_aggregate_choice(address choices, PositionIndex fixed_index,
    address scratch, usize width, usize index) on cpu {
    if (fixed_index.kind != 0) {
        usize component = 0u64;
        while (component < width) {
            unsafe_position<usize>(aggregate_word(scratch, component * size_of<usize>()))
                = index * width + component;
            component += 1u64;
        }
        return AggregateChoice(AggregateComponents(scratch, width), aggregate_index_clause(fixed_index, index));
    }
    OwnedChoiceItem item = read_owned_choice(choices, index);
    return AggregateChoice(AggregateComponents(item.components, item.count), item.clause);
}

struct AggregateWork {
    ProofRecord current;
    address scoped;
    address related;
    address path;
    address environment;
    address cache;
    address source_proof;
    usize source_width;
    ValueProofSource element;
    address choices;
    PositionIndex fixed_index;
    address scratch;
    address registers;
    usize register_count;
    address out_proof;
    address related_slot;
    bool fixed;
};

address build_candidate_scoped(address work, address cand_clause) on cpu {
    AggregateWork st = unsafe_position<AggregateWork>(work);
    usize width = st.element.registers_count;
    if (st.registers != address()) {
        origin_rows_bind_registers(proof_record_columns(work).origins,
            st.registers, width, st.register_count, RegisterOriginOrder::Primary);
    }
    ValueProofSource cur_source = ValueProofSource(work, address(), width, address(),
        st.element.scalar_fields, st.element.scalar_stride);
    OrderedTree cand_facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    proof_project_facts(address_of(cand_facts), cur_source, 0u64, width, address(), 0, 0);
    address facts_clause = checked_clause_facts(address_of(cand_facts));
    address condition = combine_clause_both(cand_clause, facts_clause);
    clause_release(facts_clause);
    if (st.fixed) { clause_release(cand_clause); }

    if (st.related_slot != address()) {
        address prev = unsafe_position<address>(st.related_slot);
        address next = combine_clause_either(prev, condition);
        clause_release(prev);
        unsafe_position<address>(st.related_slot) = next;
    }
    address scoped = combine_clause_both(st.path, condition);
    clause_release(condition);
    return scoped;
}

bool refine_candidate_required(address work, address scoped_slot) on cpu {
    AggregateWork st = unsafe_position<AggregateWork>(work);
    OrderedTree empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    RequiredResult required = RequiredResult(empty_tree, empty_tree);
    bool possible = clause_required_result(st.cache, scoped_slot, st.environment, address_of(required))
        == RequiredAnswer::Possible;
    if (possible) {
        usize width = st.element.registers_count;
        usize origin_len = unsafe_position<OrderedTree>(proof_record_columns(work).origins).count;
        usize refine_width = origin_len < width ? origin_len : width;
        refine_branch_proof(
            BranchProofInput(address(), refine_width, BranchProofMode::Existing,
                ProofScalarRows(st.element.scalar_fields, st.element.scalar_stride)),
            BranchSolution(address_of(required.facts), address_of(required.roots)),
            work
        );
        fact_tree_clear(address_of(required.facts));
        fact_tree_clear(address_of(required.roots));
    }
    return possible;
}

bool apply_aggregate_candidate(
    address work,
    usize index,
    bool has_selected,
    ProofStorageRows field_host,
    cfn<void, address, address, usize> join_extra,
    cfn<address, address> capture_env
) on cpu
    requires nonzero(field_host.views.stride) requires nonzero(field_host.views.drop)
    requires nonzero(field_host.views.empty) requires nonzero(field_host.views.copy)
    requires nonzero(field_host.addresses.stride) requires nonzero(field_host.addresses.drop)
    requires nonzero(field_host.addresses.empty) requires nonzero(field_host.addresses.copy)
    requires nonzero(join_extra) requires nonzero(capture_env) {
    AggregateWork st = unsafe_position<AggregateWork>(work);
    usize width = st.element.registers_count;
    AggregateChoice candidate = next_aggregate_choice(st.choices, st.fixed_index, st.scratch, width, index);

    initialize_proof_record(work);
    impl_select_proof_fields(work, st.source_proof, candidate.components.data,
        candidate.components.count, st.source_width, field_host);

    address scoped = build_candidate_scoped(work, candidate.clause);
    address scoped_slot = aggregate_word(work, size_of<ProofRecord>());
    unsafe_position<address>(scoped_slot) = scoped;
    if (!refine_candidate_required(work, scoped_slot)) {
        drop_proof_record(work, field_host);
        clause_release(scoped);
        return has_selected;
    }

    ValueProofSource cur_source = ValueProofSource(work, address(), width, address(),
        st.element.scalar_fields, st.element.scalar_stride);
    proof_bind_path(cur_source, scoped, address(), capture_env);
    clause_release(scoped);
    if (!has_selected) {
        unsafe_position<ProofRecord>(st.out_proof) = unsafe_position<ProofRecord>(work);
        return true;
    }
    join_selected_proof(st.out_proof, work, width, join_extra);
    drop_proof_record(work, field_host);
    return true;
}

void run_aggregate_loop(
    address work,
    usize count,
    ProofStorageRows field_host,
    cfn<void, address, address, usize> join_extra,
    cfn<address, address> capture_env
) on cpu
    requires nonzero(field_host.views.stride) requires nonzero(field_host.views.drop)
    requires nonzero(field_host.views.empty) requires nonzero(field_host.views.copy)
    requires nonzero(field_host.addresses.stride) requires nonzero(field_host.addresses.drop)
    requires nonzero(field_host.addresses.empty) requires nonzero(field_host.addresses.copy)
    requires nonzero(join_extra) requires nonzero(capture_env) {
    bool has_selected = false;
    usize index = 0u64;
    while (index < count) {
        has_selected = apply_aggregate_candidate(work, index, has_selected, field_host, join_extra, capture_env);
        index += 1u64;
    }
}

extern "C" address select_aggregate_facts(
    address path,
    address environment,
    address cache,
    ValueProofSource source,
    ValueProofSource element,
    address choices,
    usize fixed_count,
    PositionIndex fixed_index,
    address registers,
    usize register_count,
    ProofStorageRows field_host,
    cfn<void, address, address, usize> join_extra,
    cfn<address, address> capture_env,
    address out_proof
) on cpu
    requires nonzero(field_host.views.stride) requires nonzero(field_host.views.drop)
    requires nonzero(field_host.views.empty) requires nonzero(field_host.views.copy)
    requires nonzero(field_host.addresses.stride) requires nonzero(field_host.addresses.drop)
    requires nonzero(field_host.addresses.empty) requires nonzero(field_host.addresses.copy)
    requires nonzero(join_extra) requires nonzero(capture_env) {
    proof_project_facts(environment, source, 0u64, source.registers_count, address(), 0, 0);
    initialize_proof_record(out_proof);

    bool fixed = fixed_index.kind != 0;
    usize count = fixed ? fixed_count : unsafe_position<OwnedChoiceList>(choices).count;
    usize width = element.registers_count;
    bool publish = registers != address();
    address scratch = (fixed && width > 0u64) ? alloc_zeroed(u64(width) * u64(size_of<usize>())) : address();
    address work = alloc_zeroed(u64(size_of<AggregateWork>()));
    address related_slot = publish ? aggregate_word(work, size_of<ProofRecord>() + size_of<address>()) : address();
    OrderedTree empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProofColumn empty_col = ProofColumn(address(), 0u64, 0u64);
    unsafe_position<AggregateWork>(work) = AggregateWork(
        ProofRecord(empty_tree, empty_tree, empty_col, empty_col, empty_col, empty_col, empty_col),
        address(),
        publish ? clause_impossible() : address(),
        path, environment, cache, source.proof, source.registers_count, element,
        choices, fixed_index, scratch, registers, register_count, out_proof, related_slot,
        fixed
    );

    run_aggregate_loop(work, count, field_host, join_extra, capture_env);

    if (scratch != address()) { free_bytes(scratch); }
    if (choices != address()) { drop_owned_choices(choices); }

    if (!publish) {
        free_bytes(work);
        clause_retain(path);
        return path;
    }
    address final_related = unsafe_position<address>(related_slot);
    free_bytes(work);
    address result = combine_clause_both(path, final_related);
    clause_release(final_related);
    return result;
}
