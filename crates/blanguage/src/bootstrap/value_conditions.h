module bootstrap.value_conditions;
import bootstrap.fact_key;
import bootstrap.scalar_fold;
struct ProjectionCases { address no; address yes; };
struct ValueConditionInput {
    address identity;
    address scalar;
    ProofComponentInput component;
    address domains;
    ProjectionCases base;
    u32 nonzero;
};
extern "C" ProjectionCases value_condition(ValueConditionInput input) on cpu;
