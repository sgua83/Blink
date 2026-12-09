module bootstrap.numeric_bounds;
import bootstrap.ordered_tree;
import codec.scalar_ranges;
import bootstrap.fact_key;
import bootstrap.proof_facts;

extern "C" void numeric_bounds(address source,address roots,address output) on cpu;
extern "C" BitRange numeric_limits(address owner,address identity,address scalar) on cpu;

FactView read_internal_fact(address key) on cpu;
FactView internal_key(FactKind kind,address identity,address scalar,u64 value) on cpu;
extern "C" u32 contradictory_facts(address facts) on cpu;
extern "C" u32 contradictory_with_roots(address facts,address roots) on cpu;
struct PreparedConflicts { OrderedTree roots; OrderedTree aliases; OrderedTree changed; };
u32 conflict_with_roots_in(address owner,address facts,address roots) on cpu;
u32 conflict_delta_with_roots_in(address owner,address environment,address additions,address numeric,address roots) on cpu;
void conflict_append_slice_in(address owner,address slice_owner,address roots) on cpu;
extern "C" void prepare_conflicts(address owner,address facts) on cpu;
extern "C" u32 prepared_conflict(address owner,address facts) on cpu;
extern "C" u32 prepared_insert_conflict_fact(address owner,address fact) on cpu;
extern "C" void prepared_remove_conflict_fact(address owner,address fact) on cpu;
extern "C" void release_prepared_conflicts(address owner) on cpu;
