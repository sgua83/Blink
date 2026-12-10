module bootstrap.call_fact;
import bootstrap.call_domain;
import bootstrap.call_fact_common;
import bootstrap.call_fact_clauses;

extern "C" u32 clause_any_private(address root_slot, CallLookupState state, u32 outside_computed) on cpu requires nonzero(state.lookup);
extern "C" u32 guard_clause_needs_numeric(address root_slot, CallLookupState state) on cpu requires nonzero(state.lookup);
extern "C" CallProjected project_leaf_facts(address facts_tree, CallLookupState state) on cpu requires nonzero(state.lookup);
extern "C" void supplement_bounds_clause(address mapped_slot, address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup);
