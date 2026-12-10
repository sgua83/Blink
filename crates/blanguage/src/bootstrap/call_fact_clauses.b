module bootstrap.call_fact_clauses;

import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_topology;
import bootstrap.call_domain;
import bootstrap.call_fact_common;
import bootstrap.call_fact_domains;
import bootstrap.call_fact_relations;

address project_call_fact(address fact_key, CallLookupState state) on cpu requires nonzero(state.lookup) {
    FactView fact = inspect_fact(fact_key);
    if (fact.kind == FactKind::Boolean || fact.kind == FactKind::Zero || fact.kind == FactKind::NonZero) {
        return project_boolean_fact(fact, state);
    }
    if (fact.kind == FactKind::Below) { return project_below_fact(fact, state); }
    if (fact.kind == FactKind::Equal || fact.kind == FactKind::NotEqual) { return project_equal_fact(fact, state); }
    if (fact.kind == FactKind::Index || fact.kind == FactKind::Outside) { return project_index_fact(fact, state); }
    if (fact.kind == FactKind::Minimum || fact.kind == FactKind::Maximum) { return project_bound_fact(fact, state); }
    if (fact.kind == FactKind::Predicate) { return project_predicate_fact(fact, state); }
    return address();
}

extern "C" u32 visit_table_contains(address visited, address source) on cpu {
    return u32(hash_table_find(visited, address_bits(unsafe_position<address>(source))) != 0u64);
}

u32 impl_clause_any_private(address root_slot, CallLookupState state, u32 outside_computed) on cpu requires nonzero(state.lookup) {
    TraversalStack stack = TraversalStack(address(), 0u64, 0u64);
    address visited = alloc_zeroed(size_of<HashTable>());
    clause_postorder_push(stack, root_slot);
    bool found = false;
    while (!found) {
        address source = clause_postorder_next(stack, visited, c_function(visit_table_contains));
        if (source == address()) { break; }
        address payload = unsafe_position<address>(source);
        hash_table_bind(visited, address_bits(payload), 1u64);
        if (unsafe_position<StoredClause>(payload).kind == StoredClauseKind::Facts) {
            address facts = query_facts_read(payload);
            FactCursor cursor = fact_tree_cursor(facts);
            while (true) {
                address f = fact_tree_next(facts, address_of(cursor), 0);
                if (f == address()) { break; }
                if (outside_computed != 0 ? fact_is_negated_private_computed(f, state) : fact_is_private_numeric(f, state)) {
                    found = true;
                    break;
                }
            }
        }
    }
    hash_table_drop(visited);
    free_bytes(visited);
    traversal_stack_drop(stack);
    return u32(found);
}

u32 impl_guard_clause_needs_numeric(address root_slot, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (impl_clause_any_private(root_slot, state, 1) == 0) { return 0; }
    address negated = negate_graph(root_slot);
    address neg_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(neg_slot) = negated;
    u32 needs = impl_clause_any_private(neg_slot, state, 0);
    free_bytes(neg_slot);
    clause_release(negated);
    return needs;
}

bool merge_projected_fact(inout OrderedTree projected, inout address complex, address mapped) on cpu {
    if (complex == address()) {
        StoredClauseKind mk = unsafe_position<StoredClause>(mapped).kind;
        if (mk == StoredClauseKind::Impossible) {
            fact_tree_clear(address_of(projected));
            complex = mapped;
            return true;
        }
        if (mk == StoredClauseKind::Facts) {
            extend_fact_tree(address_of(projected), query_facts_read(mapped));
            clause_release(mapped);
            return false;
        }
        address base = checked_facts_from_tree(projected);
        complex = combine_clause_both(base, mapped);
        clause_release(base);
        clause_release(mapped);
    } else {
        address next = combine_clause_both(complex, mapped);
        clause_release(complex);
        clause_release(mapped);
        complex = next;
    }
    return unsafe_position<StoredClause>(complex).kind == StoredClauseKind::Impossible;
}

CallProjected impl_project_leaf_facts(address facts_tree, CallLookupState state) on cpu requires nonzero(state.lookup) {
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    address complex = address();
    bool impossible = false;
    bool priv = false;
    FactCursor cursor = fact_tree_cursor(facts_tree);
    while (true) {
        address f = fact_tree_next(facts_tree, address_of(cursor), 0);
        if (f == address()) { break; }
        if (impossible) {
            if (!priv && fact_is_private_numeric(f, state)) { priv = true; break; }
            continue;
        }
        address mapped = project_call_fact(f, state);
        if (mapped == address()) {
            if (!priv) {
                FactKind kind = unsafe_position<FactKind>(f);
                if (kind == FactKind::Below
                    || (kind == FactKind::Index && unsafe_position<DomainKind>(read_fact_fields(f).payload) == DomainKind::Computed)) {
                    priv = true;
                }
            }
            continue;
        }
        if (merge_projected_fact(projected, complex, mapped)) {
            impossible = true;
            if (priv) { break; }
        }
    }
    if (complex != address()) {
        return CallProjected(complex, u32(priv));
    }
    return CallProjected(checked_facts_from_tree(projected), u32(priv));
}

address project_bound_facts_clause(address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (required_facts == address()) { return clause_impossible(); }
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    address complex = address();
    FactCursor cursor = fact_tree_cursor(required_facts);
    while (true) {
        address f = fact_tree_next(required_facts, address_of(cursor), 0);
        if (f == address()) { break; }
        FactKind k = unsafe_position<FactKind>(f);
        if (k != FactKind::Minimum && k != FactKind::Maximum) { continue; }
        address mapped = project_bound_fact(inspect_fact(f), state);
        if (mapped == address()) { continue; }
        if (merge_projected_fact(projected, complex, mapped)) { break; }
    }
    return complex != address() ? complex : checked_facts_from_tree(projected);
}

void impl_supplement_bounds_clause(address mapped_slot, address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup) {
    address current = unsafe_position<address>(mapped_slot);
    address numeric = project_bound_facts_clause(required_facts, state);
    if (unsafe_position<StoredClause>(numeric).kind == StoredClauseKind::Facts) {
        address bounds = alloc_zeroed(size_of<OrderedTree>());
        query_facts_take(numeric, bounds);
        if (unsafe_position<OrderedTree>(bounds).count == 0u64) {
            free_bytes(bounds);
            return;
        }
        address missing = alloc_zeroed(size_of<OrderedTree>());
        missing_call_bounds(mapped_slot, bounds, missing);
        fact_tree_clear(bounds);
        free_bytes(bounds);
        if (unsafe_position<OrderedTree>(missing).count == 0u64) {
            free_bytes(missing);
            return;
        }
        numeric = clause_facts(missing);
        free_bytes(missing);
    }
    address combined = combine_clause_both(current, numeric);
    clause_release(current);
    clause_release(numeric);
    unsafe_position<address>(mapped_slot) = combined;
}
