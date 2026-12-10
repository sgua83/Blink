module bootstrap.predicate_cases;

import bootstrap.scalar_fold;
import bootstrap.fact_key;
import bootstrap.value_conditions;
import bootstrap.value_proof_capture;
import bootstrap.predicate_cases_types;
import bootstrap.predicate_cases_domains;
import bootstrap.predicate_cases_core;
import bootstrap.predicate_cases_scalar;
import bootstrap.predicate_cases_index;

extern "C" ComparisonCases compare_scalar_proof(u32 operation, bool compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu;
extern "C" void compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu;
extern "C" ComparisonCases apply_index_comparison(u32 equality, u32 reverse, u32 strict, u32 negate,
    read IndexConditionInput left, read IndexConditionInput right) on cpu;
extern "C" ComparisonCases compare_index_equal(address left, address right) on cpu;
extern "C" ComparisonCases compare_index_below(IndexConditionInput left, IndexConditionInput right, u32 original_strict) on cpu;
extern "C" ComparisonCases compare_index_below_proof(address left_operand, address left_proof,
    address right_operand, address right_proof, u32 original_strict) on cpu;
extern "C" u32 proof_length_relation(IdentityRecords index_origins, address index_domains,
    IdentityRecords length_origins, address length_domains, u32 strict) on cpu;
extern "C" void index_domains_below(address domains, address output, u32 strict) on cpu;
extern "C" void arithmetic_index_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, u32 operation) on cpu;

address compare_call_below(address scalar, u32 strict, CallComparisonInput left, CallComparisonInput right) on cpu;
