module bootstrap.predicate_cases;

import bootstrap.scalar_fold;
import bootstrap.fact_key;
import bootstrap.value_conditions;

struct ComparisonSource { address identity; address domains; };
struct ComparisonRanges { ComparisonSource source; RangeRecords ranges; };
struct ComparisonOperands { ComparisonRanges left; ComparisonRanges right; address scalar; u32 same; };
struct ComparisonCases { address no; address yes; };
struct IdentityRecords { address records; usize count; };
struct CallComparisonInput {
    address identity;
    IdentityRecords origins;
    address domains;
    RangeRecords ranges;
};

struct ComparisonLane { bootstrap.value_conditions::ValueConditionInput value; IdentityRecords origins; address operand; };
struct ComparisonLaneSource {
    address context; usize width; u32 numeric;
    cfn<ComparisonLane,address,usize> input;
};
extern "C" ComparisonCases compare_scalar_proof(u32 operation,bool compatible,
    ComparisonLaneSource left,ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input);
extern "C" void compare_lane_proof(address output,u32 operation,bool scalar_compatible,
    ComparisonLaneSource left,ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input);
extern "C" ComparisonCases apply_index_comparison(u32 equality,u32 reverse,u32 strict,u32 negate,
    read IndexConditionInput left,read IndexConditionInput right) on cpu;
extern "C" ComparisonCases compare_index_equal(address left,address right) on cpu;
struct IndexConditionInput { address operand; address domains; RangeRecords ranges; u32 nonzero; };
extern "C" ComparisonCases compare_index_below(IndexConditionInput left,IndexConditionInput right,u32 original_strict) on cpu;

struct IndexBelowHost {cfn<IndexFields,address> next;cfn<void,address,IndexOutput,IndexFields> emit;};
struct LengthRelationHost {
 cfn<IndexFields,address,u32> next;
 cfn<u32,address,u32,address> ensures memory(read) origin;
 cfn<u32,address,IndexFields> ensures memory(read) resource;
 cfn<u32,address,IndexOutput,IndexFields,u32,u32> ensures memory(read) range;
 cfn<u32,address,address,address> ensures memory(read) sum;
};
extern "C" u32 proof_length_relation(address context,u32 strict,LengthRelationHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.origin) requires nonzero(host.resource)
 requires nonzero(host.range) requires nonzero(host.sum);


struct IndexConstant {u32 present;u64 bits;};
struct ArithmeticIndexHost {
 cfn<void,address,u32> select;
 cfn<IndexFields,address> next;
 cfn<void,address,IndexOutput,IndexFields> emit;
 cfn<u32,address> ensures memory(read) same;
 cfn<BitRange,address,u32> ensures memory(read) bounds;
 cfn<IndexConstant,address,u32> ensures memory(read) constant;
 cfn<u32,address,u32> ensures memory(read) nonzero;
 cfn<u32,address> ensures memory(read) shift_zero;
 cfn<address,address,u32> identity;
 cfn<u32,address,u32,address> ensures memory(read) room;
 cfn<void,address,u32> scratch;
 cfn<u32,address,IndexOutput,IndexFields> ensures memory(read) contains;
};
struct ComparisonDomain {u32 present;u32 common;address original;};

extern "C" void index_domains_below(address context,u32 strict,IndexBelowHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.emit);
extern "C" void arithmetic_index_domains(address context,u32 operation,ArithmeticIndexHost host) on cpu
 requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.same) requires nonzero(host.bounds) requires nonzero(host.constant) requires nonzero(host.nonzero) requires nonzero(host.shift_zero) requires nonzero(host.identity) requires nonzero(host.room) requires nonzero(host.scratch) requires nonzero(host.contains);

// The original fact and input proofs stay borrowed for this synchronous call.
struct CallFactInput {address original;address identity;u32 nonzero;};
struct CallFactRange {u64 lower;u64 upper;};
struct CallFactCase {address original;u32 empty;};
struct CallFactCommon {address source;address from;address low;address extended;address to;};
struct CallFactConverted {u64 lower;u64 upper;u32 contains_zero;u32 known;u64 value;};
struct CallFactOrigin {address original;u32 element;};
struct FactProjectionHost {
 cfn<CallFactInput,address,address> input;
 cfn<CallFactRange,address,u64,u32> range;
 cfn<u32,address> boolean;
 cfn<CallFactCase,address,u32> select_case;
 cfn<void,address,address> include;
 cfn<void,address,address> include_cases;
 cfn<void,address> impossible;
 cfn<void,address,FactView> emit;
 cfn<void,address> commit;cfn<usize,address> count;
 cfn<CallComparisonInput,CallFactInput> comparison;
 cfn<void,address,address> take_clause;
 cfn<address,address,address> mapped_domain;
 cfn<CallFactCommon,address> ensures memory(read) common;
 cfn<CallFactConverted,address,CallFactCommon> converted;
 cfn<void,address,address> begin;
 cfn<ComparisonDomain,address> next;
 cfn<address,address,address,CallFactCommon> cast_domain;
 cfn<CallFactOrigin,CallFactInput,usize> ensures memory(read) origin;
 cfn<void,address,address,address,CallFactCommon> emit_common;
 cfn<CallFactRange,address> ensures memory(read) singleton;
 cfn<void,address,InternalPredicate,u32> emit_predicate;
 cfn<InternalPredicate,address> ensures memory(read) inspect_predicate;
 cfn<InternalScalar,address> ensures memory(read) scalar;
 cfn<i32,address,address> ensures memory(read) compare;
};
extern "C" void call_fact(address context,FactView fact,FactProjectionHost host) on cpu
 requires nonzero(host.input) requires nonzero(host.range) requires nonzero(host.boolean)
 requires nonzero(host.select_case) requires nonzero(host.include) requires nonzero(host.include_cases)
 requires nonzero(host.impossible) requires nonzero(host.emit) requires nonzero(host.commit) requires nonzero(host.count)
 requires nonzero(host.comparison) requires nonzero(host.take_clause) requires nonzero(host.mapped_domain) requires nonzero(host.common) requires nonzero(host.converted)
 requires nonzero(host.begin) requires nonzero(host.next) requires nonzero(host.cast_domain) requires nonzero(host.origin)
 requires nonzero(host.emit_common) requires nonzero(host.singleton) requires nonzero(host.emit_predicate)
 requires nonzero(host.inspect_predicate) requires nonzero(host.scalar) requires nonzero(host.compare);

struct ProofCallWidths { usize origins; usize domains; };
struct ProofCallDomain { address original; u32 kind; };
struct ProofCallHost {
 cfn<void,address,usize,u32,u32> begin;
 cfn<CallFactInput,address> input;
 cfn<void,address,address> merge_input;
 cfn<void,address,address> keep_origin;
 cfn<ProofCallDomain,address> domain;
 cfn<void,address,address> direct;
 cfn<void,address,address> common;
 cfn<void,address,address> derived;
};
extern "C" void project_call_proof(address context,ProofCallWidths widths,ProofCallHost host) on cpu
 requires nonzero(host.begin) requires nonzero(host.input) requires nonzero(host.merge_input) requires nonzero(host.keep_origin)
 requires nonzero(host.domain) requires nonzero(host.direct) requires nonzero(host.common) requires nonzero(host.derived);

