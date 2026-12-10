module bootstrap.predicate_cases_scalar;

import bootstrap.predicate_cases_types;
import bootstrap.value_conditions;
import bootstrap.value_proof_capture;

struct ComparisonLane { bootstrap.value_conditions::ValueConditionInput value; IdentityRecords origins; address operand; };

ComparisonCases impl_compare_scalar_proof(u32 operation, bool compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu;
void impl_compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu;
