module bootstrap.predicate_cases_scalar;

import bootstrap.predicate_cases_types;
import bootstrap.value_conditions;

struct ComparisonLane { bootstrap.value_conditions::ValueConditionInput value; IdentityRecords origins; address operand; };
struct ComparisonLaneSource {
    address context; usize width; u32 numeric;
    cfn<ComparisonLane, address, usize> input;
};

ComparisonCases impl_compare_scalar_proof(u32 operation, bool compatible,
    ComparisonLaneSource left, ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input);
void impl_compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ComparisonLaneSource left, ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input);
