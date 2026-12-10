module bootstrap.predicate_cases_index;

import bootstrap.predicate_cases_types;

ComparisonCases impl_compare_index_equal(address left, address right) on cpu;
ComparisonCases impl_apply_index_comparison(u32 equality, u32 reverse, u32 strict, u32 negate,
    read IndexConditionInput left, read IndexConditionInput right) on cpu;
ComparisonCases impl_compare_index_below(IndexConditionInput left, IndexConditionInput right, u32 original_strict) on cpu;
