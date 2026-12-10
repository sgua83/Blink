module bootstrap.call_fact;

extern "C" u32 clause_any_private(address root_slot, CallLookupState state, u32 outside_computed) on cpu requires nonzero(state.lookup) {
    return impl_clause_any_private(root_slot, state, outside_computed);
}

extern "C" u32 guard_clause_needs_numeric(address root_slot, CallLookupState state) on cpu requires nonzero(state.lookup) {
    return impl_guard_clause_needs_numeric(root_slot, state);
}

extern "C" CallProjected project_leaf_facts(address facts_tree, CallLookupState state) on cpu requires nonzero(state.lookup) {
    return impl_project_leaf_facts(facts_tree, state);
}

extern "C" void supplement_bounds_clause(address mapped_slot, address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup) {
    impl_supplement_bounds_clause(mapped_slot, required_facts, state);
}
