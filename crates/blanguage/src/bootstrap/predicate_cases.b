module bootstrap.predicate_cases;

extern "C" ComparisonCases compare_scalar_proof(u32 operation, bool compatible,
    ComparisonLaneSource left, ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input) {
    return impl_compare_scalar_proof(operation, compatible, left, right);
}

extern "C" void compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ComparisonLaneSource left, ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input) {
    impl_compare_lane_proof(output, operation, scalar_compatible, left, right);
}

extern "C" ComparisonCases apply_index_comparison(u32 equality, u32 reverse, u32 strict, u32 negate,
    read IndexConditionInput left, read IndexConditionInput right) on cpu {
    return impl_apply_index_comparison(equality, reverse, strict, negate, left, right);
}

extern "C" ComparisonCases compare_index_equal(address left, address right) on cpu {
    return impl_compare_index_equal(left, right);
}

extern "C" ComparisonCases compare_index_below(IndexConditionInput left, IndexConditionInput right, u32 original_strict) on cpu {
    return impl_compare_index_below(left, right, original_strict);
}

extern "C" u32 proof_length_relation(IdentityRecords index_origins, address index_domains,
    IdentityRecords length_origins, address length_domains, u32 strict) on cpu {
    return impl_proof_length_relation(index_origins, index_domains, length_origins, length_domains, strict);
}

extern "C" void index_domains_below(address domains, address output, u32 strict) on cpu {
    impl_index_domains_below(domains, output, strict);
}

extern "C" void arithmetic_index_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, u32 operation) on cpu {
    impl_arithmetic_index_domains(left, right, output, operation);
}

address compare_call_below(address scalar, u32 strict, CallComparisonInput left, CallComparisonInput right) on cpu {
    return impl_compare_call_below(scalar, strict, left, right);
}
