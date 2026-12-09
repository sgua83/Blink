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

extern "C" u32 proof_length_relation(IdentityRecords index_origins,address index_domains,
    IdentityRecords length_origins,address length_domains,u32 strict) on cpu;


struct ArithmeticIndexSide {
    address domains;
    address identity;
    IdentityRecords origins;
    ProofComponentInput component;
    u32 scalar;
    u32 nonzero;
};
struct ComparisonDomain {u32 present;u32 common;address original;};

extern "C" void index_domains_below(address domains,address output,u32 strict) on cpu;
extern "C" void arithmetic_index_domains(ArithmeticIndexSide left,ArithmeticIndexSide right,
    address output,u32 operation) on cpu;

address compare_call_below(address scalar,u32 strict,CallComparisonInput left,CallComparisonInput right) on cpu;
