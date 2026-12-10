module bootstrap.condition_relation_source;
import codec.scalar_ranges;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.condition_relation_expression;

struct RelationSourceQuery { address facts; RelationBoundStore bounds; address scalar; };
enum RelationSourceState:u32 { Absent=0; SingleSource=1; Proven=2; };
struct RelationSourcePlan { RelationSourceState state; IdentityKey source; TraversalStack order; };
extern "C" u32 relation_source_plan(address facts,address roots,address scalar,address left,address right,address out_source) on cpu;
extern "C" u32 relation_source_below(address facts,address roots,address scalar,address left,address right,RangeInput intervals) on cpu
 requires nonzero(intervals.get);

