module bootstrap.condition_graph;
import codec.scalar_ranges;
import bootstrap.scalar_fold;
import bootstrap.fact_key;
import bootstrap.condition_index;
import bootstrap.clause_storage;
import bootstrap.output_bindings;

// These descriptors borrow the original Clause query and its physical buffers.
// They are private native fields, not a stored condition or public graph format.
struct Span { address data; usize count; };
struct CallProjected { address clause; u32 private_numeric; };
struct CallProjectionHost {
    cfn<CallProjected,address,address> leaf;
    cfn<u32,address,address> numeric;
    cfn<void,address,address,address> supplement;
    cfn<void,address,address> emit;
};
extern "C" void project_call_graph(Span roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit);


struct Assignment { u32 present; usize node; u32 truth; };
struct Checkpoint { usize nodes; usize facts; usize negative; usize choice; };
struct Alternative { u32 kind; usize node; u32 truth; Checkpoint checkpoint; };
struct Host {
 cfn<void,address,usize,u32> pending_push;
 cfn<Assignment,address> pending_pop;
 cfn<void,address> pending_clear;
 cfn<void,address,usize> trail_push;
 cfn<usize,address> trail_pop;
 cfn<Span,address> ensures memory(read) trail;
 cfn<usize,address> ensures memory(read) additions;
 cfn<void,address> undo_addition;
 cfn<void,address,address> add_leaf;
 cfn<u32,address> contradictory;
 cfn<u32,address> add_next;
 cfn<void,address,address> begin_facts;
 cfn<address,address> next_fact;
 cfn<void,address,FactView> set_next_fact;
 FactHost facts;
 cfn<usize,address> ensures memory(read) remaining;
 cfn<void,address,usize,u32,Checkpoint> push_clause;
 cfn<void,address,address,Checkpoint> push_fact;
 cfn<Alternative,address> pop_alternative;
};
extern "C" u32 overlap(usize first,usize second,u32 right_truth,address context,ConditionNodes nodes,Host host) on cpu
 requires nonzero(host.pending_push) requires nonzero(host.pending_pop) requires nonzero(host.pending_clear)
 requires nonzero(host.trail_push) requires nonzero(host.trail_pop) requires nonzero(host.trail)
 requires nonzero(host.additions) requires nonzero(host.undo_addition) requires nonzero(host.add_leaf)
 requires nonzero(host.contradictory) requires nonzero(host.add_next) requires nonzero(host.begin_facts)
 requires nonzero(host.next_fact) requires nonzero(host.set_next_fact)
 requires nonzero(host.facts.compare) requires nonzero(host.remaining)
 requires nonzero(host.push_clause) requires nonzero(host.push_fact) requires nonzero(host.pop_alternative);
// The query uses the numbered topology and borrows facts from its original roots.
extern "C" u32 equivalent(usize first,usize second,address nodes,address context,
    Host host,cfn<void,address> reset) on cpu
 requires nonzero(host.pending_push) requires nonzero(host.pending_pop) requires nonzero(host.pending_clear)
 requires nonzero(host.trail_push) requires nonzero(host.trail_pop) requires nonzero(host.trail)
 requires nonzero(host.additions) requires nonzero(host.undo_addition) requires nonzero(host.add_leaf)
 requires nonzero(host.contradictory) requires nonzero(host.add_next) requires nonzero(host.begin_facts)
 requires nonzero(host.next_fact) requires nonzero(host.set_next_fact)
 requires nonzero(host.facts.compare) requires nonzero(host.remaining)
 requires nonzero(host.push_clause) requires nonzero(host.push_fact) requires nonzero(host.pop_alternative)
 requires nonzero(reset);

// The borrow of the original topology covers every borrowed leaf value.
extern "C" void missing_call_bounds(address source,address candidates,address missing) on cpu;
extern "C" address required_create(ConditionNodes nodes) on cpu;
extern "C" void required_drop(address query) on cpu;
extern "C" void required_prepare(address query,usize root) on cpu;
extern "C" u32 required_fact_closure(address query,address input,address output,address roots,
    cfn<u32,address,address,address> numeric) on cpu requires nonzero(numeric);

extern "C" u32 cross_conflict(address left,address right,u32 may_share) on cpu;

struct FactHost {
 address unsigned32;
 cfn<i32,address,address> ensures memory(read) compare;
};
struct RelationAffine {u32 present;address source;IntegerWide scale;IntegerWide offset;};
struct RelationRange {u32 present;IntegerWide lower;IntegerWide upper;};
struct RelationExpression {u32 present;u32 operation;address scalar;InternalOperand left;InternalOperand right;address definition;};
struct RelationExpressionHost {
 cfn<RelationAffine,address,u32> operand;
 cfn<RelationRange,address,RelationAffine> interval;
 cfn<u32,address,address> ensures memory(read) same_scalar;
 cfn<i32,address,address> ensures memory(read) compare;
};
struct RelationBoundStore { address limits; address roots; };
struct RelationOperandInput { address facts; RelationBoundStore bounds; address memo; address source_scratch; };
struct RelationFactInput { address facts; RelationBoundStore bounds; address output; };
struct RelationFactsHost {
 cfn<RelationAffine,address,u32,InternalOperand,address> operand;
 cfn<RelationAffine,address,address,address> expression;
 cfn<i32,address,address> ensures memory(read) compare;
};

extern "C" RelationRange relation_value_bounds(RelationBoundStore store,address id,address scalar) on cpu;

extern "C" RelationRange relation_interval(RelationBoundStore store,RelationAffine value,address scalar) on cpu;

extern "C" RelationAffine relation_operand(address context,RelationOperandInput input,InternalOperand operand,address scalar,
 cfn<RelationAffine,address,address> expression) on cpu requires nonzero(expression);

extern "C" RelationAffine relation_expression(address context,RelationExpression expression,address scalar,InternalScalar info,RelationExpressionHost host) on cpu
 requires nonzero(host.operand) requires nonzero(host.interval) requires nonzero(host.same_scalar) requires nonzero(host.compare);

extern "C" u32 relation_facts(address context,RelationFactInput input,RelationFactsHost host) on cpu
 requires nonzero(host.operand) requires nonzero(host.expression) requires nonzero(host.compare);

struct RelationSourceQuery { address facts; RelationBoundStore bounds; address scalar; };
enum RelationSourceState:u32 { Absent=0; SingleSource=1; Proven=2; };
struct RelationSourcePlan { RelationSourceState state; IdentityKey source; TraversalStack order; };
extern "C" RelationSourcePlan relation_source_plan(RelationSourceQuery input,address left,address right) on cpu;
extern "C" u32 relation_source_below(RelationSourceQuery input,address left,address right,address plan_ref,RangeInput intervals) on cpu
 requires nonzero(intervals.get);

struct ProofFactsInput {
 InternalScalar scalar;address scalar_ref;address primary;usize origins;usize ranges;
 u32 mode;u32 nonzero;u32 constant;u64 bits;u32 numeric_only;
};
struct ProofFactDomain {IndexFields fields;u32 known_bits;};
struct ProofFactsHost {
 cfn<address,address,usize> ensures memory(read) origin;
 cfn<BitRange,address,usize> ensures memory(read) range;
 cfn<void,address> rewind;cfn<ProofFactDomain,address> next;
 cfn<u32,address> boolean_cases;
 cfn<void,address,FactView> emit;
 cfn<i32,address,address> ensures memory(read) compare;
};
extern "C" void proof_facts(address context,ProofFactsInput input,ProofFactsHost host) on cpu
 requires nonzero(host.origin) requires nonzero(host.range) requires nonzero(host.rewind) requires nonzero(host.next)
 requires nonzero(host.boolean_cases) requires nonzero(host.emit) requires nonzero(host.compare);

struct OutputAliasHost {
 cfn<ProofFactsInput,address,usize,address> input;
 cfn<void,address> finish_values;
 cfn<address,address,usize> ensures memory(read) case_identity;
 cfn<void,address,usize,FactView,FactView> join_cases;
};
extern "C" void output_aliases(address context,usize components,usize conditions,address primary,OutputAliasHost host,ProofFactsHost facts) on cpu
 requires nonzero(host.input) requires nonzero(host.finish_values)
 requires nonzero(host.case_identity) requires nonzero(host.join_cases)
 requires nonzero(facts.origin) requires nonzero(facts.range) requires nonzero(facts.rewind) requires nonzero(facts.next)
 requires nonzero(facts.boolean_cases) requires nonzero(facts.emit) requires nonzero(facts.compare);

