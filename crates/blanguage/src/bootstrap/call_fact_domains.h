module bootstrap.call_fact_domains;

import bootstrap.fact_key;
import bootstrap.call_domain;

address project_index_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup);
address project_bound_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup);
