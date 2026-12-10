module bootstrap.predicate_cases_index;

import bootstrap.predicate_cases_core;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import codec.builtin_type;
import codec.scalar_ranges;

struct IndexOperand { u32 kind; address identity; u64 bits; };

IndexOperand index_operand(address value) on cpu {
    if (value == address()) { return IndexOperand(0, address(), 0u64); }
    NumericOperand operand = capture_key_operand(value);
    if (operand.kind == OperandKind::Constant) { return IndexOperand(2, address(), operand.bits); }
    return IndexOperand(1, domain_field(value, 8u64), 0u64);
}

ComparisonCases compare_index_equal_values(address left, address right, address left_id, address right_id) on cpu {
    OrderedTree no = empty_facts();
    OrderedTree yes = empty_facts();
    let failed = address_of(no);
    let passed = address_of(yes);
    PredicateKey key = comparison_predicate(ComparisonKind::Equal, BuiltinScalar::U32, left, right);
    let predicate = unsafe_address(address_bits(address_of(key)));
    insert_comparison_fact(failed, FactView(1, FactKind::Predicate, address(), address(), predicate, address(), 0u64, 0u64, 0, 0));
    insert_comparison_fact(passed, FactView(1, FactKind::Predicate, address(), address(), predicate, address(), 0u64, 0u64, 1, 0));
    put_equality(failed, left_id, right_id, FactKind::NotEqual);
    put_equality(passed, left_id, right_id, FactKind::Equal);
    return ComparisonCases(checked_clause_facts(failed), checked_clause_facts(passed));
}

ComparisonCases compare_index_equal_constant(address identity, u64 bits) on cpu {
    u8 scalar = u8(u32(BuiltinScalar::U32));
    OrderedTree yes = empty_facts();
    let passed = address_of(yes);
    put_bound(passed, identity, address_of(scalar), bits, 1);
    put_bound(passed, identity, address_of(scalar), bits, 0);
    address yes_root = checked_clause_facts(passed);
    if (unsafe_position<StoredClause>(yes_root).kind == StoredClauseKind::Impossible) {
        OrderedTree empty = empty_facts();
        return ComparisonCases(clause_facts(address_of(empty)), yes_root);
    }
    let no_root = bootstrap.condition_evaluation::negate_evaluation_facts(query_facts_read(yes_root));
    return ComparisonCases(no_root, yes_root);
}

ComparisonCases impl_compare_index_equal(address left, address right) on cpu {
    IndexOperand a = index_operand(left);
    IndexOperand b = index_operand(right);
    if (a.kind == 2 && b.kind == 2) { return constant_cases(a.bits == b.bits); }
    if (a.kind == 1 && b.kind == 1) { return compare_index_equal_values(left, right, a.identity, b.identity); }
    if (a.kind == 1) { return compare_index_equal_constant(a.identity, b.bits); }
    return compare_index_equal_constant(b.identity, a.bits);
}

ComparisonCases impl_apply_index_comparison(u32 equality, u32 reverse, u32 strict, u32 negate,
    read IndexConditionInput left, read IndexConditionInput right) on cpu {
    if (equality == 0) {
        return reverse == 0 ? impl_compare_index_below(left, right, strict) : impl_compare_index_below(right, left, strict);
    }
    if (left.operand == address() || right.operand == address()) { return empty_comparison_cases(); }
    let cases = impl_compare_index_equal(left.operand, right.operand);
    return negate == 0 ? cases : ComparisonCases(cases.yes, cases.no);
}

ComparisonCases compare_index_below_bound(address identity, u64 minimum, u64 maximum, u32 strict,
    bool possible_no, bool possible_yes) on cpu {
    OrderedTree no = empty_facts();
    OrderedTree yes = empty_facts();
    let failed = address_of(no);
    let passed = address_of(yes);
    u8 scalar = u8(u32(BuiltinScalar::U32));
    let scalar_key = address_of(scalar);
    bool keep_no = possible_no;
    bool keep_yes = possible_yes;
    u64 lower = minimum + u64(1 - strict);
    if (lower > 4294967295u64) { keep_no = false; }
    else if (keep_no) { put_bound(failed, identity, scalar_key, lower, 1); }
    if (maximum < u64(strict)) { keep_yes = false; }
    else if (keep_yes) { put_bound(passed, identity, scalar_key, maximum - u64(strict), 0); }
    return ComparisonCases(moved_case(failed, keep_no), moved_case(passed, keep_yes));
}

ComparisonCases compare_index_below_pair(ComparisonSource a, ComparisonSource b,
    BitRange raw_a, BitRange raw_b, u32 strict, bool possible_no, bool possible_yes) on cpu {
    OrderedTree no = empty_facts();
    OrderedTree yes = empty_facts();
    let failed = address_of(no);
    let passed = address_of(yes);
    u8 scalar = u8(u32(BuiltinScalar::U32));
    let scalar_key = address_of(scalar);
    FactScalarView info = inspect_fact_scalar(scalar_key);
    if (possible_no) {
        comparison_constraint_ends(failed, b, a, 1 - strict, scalar_key, info, raw_b.lower, raw_a.upper);
    }
    if (possible_yes) {
        comparison_constraint_ends(passed, a, b, strict, scalar_key, info, raw_a.lower, raw_b.upper);
    }
    return ComparisonCases(moved_case(failed, possible_no), moved_case(passed, possible_yes));
}

ComparisonCases compare_index_below_ordered(IndexConditionInput first, IndexConditionInput second,
    IndexOperand a, IndexOperand b, u32 strict) on cpu {
    if (a.kind == 1 && b.kind == 1 && order_identity(a.identity, b.identity) == 0) {
        return constant_cases(strict == 0);
    }
    RangeSetProjection clip = RangeSetProjection(0u64, 4294967295u64, 0u64, 0);
    BitRange raw_a = proof_range_projected_hull(first.ranges, clip);
    BitRange raw_b = proof_range_projected_hull(second.ranges, clip);
    u64 amin = max(raw_a.lower, u64(first.nonzero));
    u64 bmin = max(raw_b.lower, u64(second.nonzero));
    bool possible_no = strict != 0 ? raw_a.upper >= bmin : raw_a.upper > bmin;
    bool possible_yes = strict != 0 ? amin < raw_b.upper : amin <= raw_b.upper;
    if (a.kind == 1 && b.kind != 1) {
        u64 minimum = b.kind == 2 ? u64(u32(b.bits)) : bmin;
        u64 maximum = b.kind == 2 ? u64(u32(b.bits)) : raw_b.upper;
        return compare_index_below_bound(a.identity, minimum, maximum, strict, possible_no, possible_yes);
    }
    if (a.kind == 1 && b.kind == 1) {
        return compare_index_below_pair(
            ComparisonSource(a.identity, first.domains), ComparisonSource(b.identity, second.domains),
            raw_a, raw_b, strict, possible_no, possible_yes);
    }
    OrderedTree no = empty_facts();
    OrderedTree yes = empty_facts();
    return ComparisonCases(moved_case(address_of(no), possible_no), moved_case(address_of(yes), possible_yes));
}

ComparisonCases impl_compare_index_below(IndexConditionInput left, IndexConditionInput right, u32 original_strict) on cpu {
    IndexOperand a = index_operand(left.operand);
    IndexOperand b = index_operand(right.operand);
    if (a.kind == 2 && b.kind == 2) {
        return constant_cases(original_strict != 0 ? a.bits < b.bits : a.bits <= b.bits);
    }
    if (a.kind != 1 && b.kind == 1) {
        let flipped = compare_index_below_ordered(right, left, b, a, 1 - original_strict);
        return ComparisonCases(flipped.yes, flipped.no);
    }
    return compare_index_below_ordered(left, right, a, b, original_strict);
}
