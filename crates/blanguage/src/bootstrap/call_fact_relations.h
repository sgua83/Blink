module bootstrap.call_fact_relations;

import bootstrap.fact_key;
import bootstrap.call_domain;

address project_boolean_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup);
address project_below_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup);
address project_equal_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup);
address project_predicate_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup);
