module bootstrap.call_fact_clauses;

import bootstrap.call_domain;
import bootstrap.call_fact_common;

u32 impl_clause_any_private(address root_slot, CallLookupState state, u32 outside_computed) on cpu requires nonzero(state.lookup);
u32 impl_guard_clause_needs_numeric(address root_slot, CallLookupState state) on cpu requires nonzero(state.lookup);
CallProjected impl_project_leaf_facts(address facts_tree, CallLookupState state) on cpu requires nonzero(state.lookup);
void impl_supplement_bounds_clause(address mapped_slot, address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup);
