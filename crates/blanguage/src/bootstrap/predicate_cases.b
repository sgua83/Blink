module bootstrap.predicate_cases;

import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;

IndexConditionInput index_input_from_proof(address operand, address proof, address full_range) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn dcol = unsafe_position<ProofColumn>(cols.domains);
    address domains = dcol.count != 0u64 ? dcol.rows : address();
    ProofRangeColumn rcol = unsafe_position<ProofRangeColumn>(cols.ranges);
    RangeRecords rr = RangeRecords(full_range, 1u64);
    if (rcol.count != 0u64) {
        address st = proof_range_column_row(cols.ranges, 0u64);
        rr = RangeRecords(proof_range_records(st), unsafe_position<ProofRangeStorage>(st).count);
    }
    ProofColumn ncol = unsafe_position<ProofColumn>(cols.nonzero);
    u32 nonzero = (ncol.count != 0u64 && unsafe_position<u8>(ncol.rows) != u8(0)) ? 1 : 0;
    return IndexConditionInput(operand, domains, rr, nonzero);
}

extern "C" ComparisonCases compare_scalar_proof(u32 operation, bool compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu {
    return impl_compare_scalar_proof(operation, compatible, left, left_numeric, right, right_numeric);
}

extern "C" void compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu {
    impl_compare_lane_proof(output, operation, scalar_compatible, left, left_numeric, right, right_numeric);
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

extern "C" ComparisonCases compare_index_below_proof(address left_operand, address left_proof,
    address right_operand, address right_proof, u32 original_strict) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    IndexConditionInput left = index_input_from_proof(left_operand, left_proof, full_addr);
    IndexConditionInput right = index_input_from_proof(right_operand, right_proof, full_addr);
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
