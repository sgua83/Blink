module bootstrap.predicate_cases_core;

import bootstrap.predicate_cases_types;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import codec.builtin_type;

void insert_comparison_fact(address facts, FactView value) on cpu;
void insert_comparison_domain(address facts, address id, address domain) on cpu;
void comparison_domains(address facts, ComparisonSource target, address domains, bool common_only) on cpu;
void comparison_project_domains(address facts, ComparisonSource target, address domains, u32 strict) on cpu;
void comparison_constraint_ends(address facts, ComparisonSource left, ComparisonSource right,
    u32 strict, address scalar, FactScalarView info, u64 left_min, u64 right_max) on cpu;
ComparisonCases comparison_integer(ComparisonOperands input, u32 operation, u32 left_nonzero, u32 right_nonzero) on cpu;
PredicateKey comparison_predicate(ComparisonKind op, BuiltinScalar scalar, address left_operand, address right_operand) on cpu;
ComparisonCases comparison_float(address scalar, ComparisonSource left, ComparisonSource right,
    address left_operand, address right_operand, u32 operation) on cpu;
ComparisonCases comparison_boolean(ComparisonCases left, ComparisonCases right, u32 operation) on cpu;
OrderedTree empty_facts() on cpu;
address moved_case(address facts, bool possible) on cpu;
ComparisonCases constant_cases(bool value) on cpu;
void put_bound(address facts, address identity, address scalar, u64 value, u32 minimum) on cpu;
void put_equality(address facts, address a, address b, FactKind kind) on cpu;
ComparisonRanges comparison_ranges(address id, address domains, address records, usize count) on cpu;
address empty_comparison_clause() on cpu;
ComparisonCases empty_comparison_cases() on cpu;
address impl_compare_call_below(address scalar, u32 strict, CallComparisonInput left, CallComparisonInput right) on cpu;
