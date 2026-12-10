module bootstrap.predicate_cases_scalar;

import bootstrap.predicate_cases_core;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import bootstrap.value_conditions;
import codec.scalar_ranges;

struct ComparisonInput {
    address identity;
    IdentityRecords origins;
    address domains;
    address operand;
    ProofComponentInput ranges;
    u32 nonzero;
    u32 numeric;
    address condition;
};

u32 compare_nonzero(ComparisonInput input, FactScalarView info) on cpu {
    return u32(input.numeric != 0 && (input.nonzero != 0 ||
        (input.ranges.constant != 0 && input.ranges.bits != 0u64) ||
        !range_set_contains(RangeRecords(input.ranges.records, input.ranges.count), info.bias)));
}

address add_comparison_terms(address root, address left, address right) on cpu {
    address first = combine_clause_both(root, left);
    address result = combine_clause_both(first, right);
    clause_release(root);
    clause_release(first);
    return result;
}

ComparisonCases attach_comparison_terms(ComparisonCases roots, address first, address second) on cpu {
    ComparisonCases left = unsafe_position<ComparisonCases>(first);
    ComparisonCases right = unsafe_position<ComparisonCases>(second);
    address a = combine_clause_either(left.no, left.yes);
    address b = combine_clause_either(right.no, right.yes);
    address no = add_comparison_terms(roots.no, a, b);
    address yes = add_comparison_terms(roots.yes, a, b);
    clause_release(b);
    clause_release(a);
    return ComparisonCases(no, yes);
}

ComparisonCases compare_value_cases(u32 operation, address scalar, ComparisonInput left, ComparisonInput right) on cpu {
    FactScalarView info = inspect_fact_scalar(scalar);
    if (info.kind == 2) {
        return comparison_float(scalar, ComparisonSource(left.identity, left.domains),
            ComparisonSource(right.identity, right.domains), left.operand, right.operand, operation);
    }
    ProofRangeStorage left_ranges = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    ProofRangeStorage right_ranges = left_ranges;
    let lp = unsafe_address(address_bits(address_of(left_ranges)));
    let rp = unsafe_address(address_bits(address_of(right_ranges)));
    u32 code = u32(fact_scalar_tag(scalar));
    proof_component_ranges(code, left.ranges, left.nonzero != 0, false, lp);
    proof_component_ranges(code, right.ranges, right.nonzero != 0, false, rp);
    let a = comparison_ranges(left.identity, left.domains, proof_range_records(lp), left_ranges.count);
    let b = comparison_ranges(right.identity, right.domains, proof_range_records(rp), right_ranges.count);
    let operands = ComparisonOperands(a, b, scalar, u32(same_origin(left.origins, right.origins)));
    let cases = comparison_integer(operands, operation, compare_nonzero(left, info), compare_nonzero(right, info));
    proof_range_drop(lp);
    proof_range_drop(rp);
    return attach_comparison_terms(cases, left.condition, right.condition);
}

void project_comparison_ranges(inout ComparisonLane lane, inout ProofRangeStorage ranges) on cpu {
    let input = lane.value.component;
    let code = u32(fact_scalar_tag(lane.value.scalar));
    let output = address_of(ranges);
    lane.value.nonzero = u32(proof_component_ranges(code, input, lane.value.nonzero != 0, true, output));
    lane.value.component = ProofComponentInput(proof_range_records(output), ranges.count, input.bits, input.constant);
}

ComparisonInput comparison_operand(ComparisonLane lane, u32 numeric, address condition) on cpu {
    let value = lane.value;
    return ComparisonInput(value.identity, lane.origins, value.domains, lane.operand,
        value.component, value.nonzero, numeric, condition);
}

ComparisonCases compare_lanes(u32 operation, ComparisonLane left, ComparisonLane right,
    u32 left_numeric, u32 right_numeric, bool projected) on cpu {
    let scalar = left.value.scalar;
    if (fact_scalar_tag(scalar) != fact_scalar_tag(right.value.scalar)) { return empty_comparison_cases(); }
    let kind = inspect_fact_scalar(scalar).kind;
    if (kind == 2) {
        return compare_value_cases(operation, scalar, comparison_operand(left, left_numeric, address()),
            comparison_operand(right, right_numeric, address()));
    }
    ComparisonLane a = left;
    ComparisonLane b = right;
    ProofRangeStorage a_ranges = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    ProofRangeStorage b_ranges = a_ranges;
    if (projected) {
        project_comparison_ranges(a, a_ranges);
        project_comparison_ranges(b, b_ranges);
    }
    let a_cases = bootstrap.value_conditions::value_condition(a.value);
    let b_cases = bootstrap.value_conditions::value_condition(b.value);
    ComparisonCases result;
    if (kind == 3) {
        result = comparison_boolean(ComparisonCases(a_cases.no, a_cases.yes),
            ComparisonCases(b_cases.no, b_cases.yes), operation);
    } else {
        result = compare_value_cases(operation, scalar, comparison_operand(a, left_numeric, address_of(a_cases)),
            comparison_operand(b, right_numeric, address_of(b_cases)));
    }
    clause_release(a_cases.no);
    clause_release(a_cases.yes);
    clause_release(b_cases.no);
    clause_release(b_cases.yes);
    if (projected) {
        proof_range_drop(address_of(a_ranges));
        proof_range_drop(address_of(b_ranges));
    }
    return result;
}

ComparisonCases impl_compare_scalar_proof(u32 operation, bool compatible,
    ComparisonLaneSource left, ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input) {
    if (!compatible) { return empty_comparison_cases(); }
    return compare_lanes(operation, left.input(left.context, 0u64), right.input(right.context, 0u64),
        left.numeric, right.numeric, false);
}

void impl_compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ComparisonLaneSource left, ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input) {
    let width = max(left.width, right.width);
    if (width == 1u64) {
        let cases = impl_compare_scalar_proof(operation, scalar_compatible, left, right);
        condition_slots_push(output, clause_pair(StoredClauseKind::Condition, 0, cases.no, cases.yes));
        return;
    }
    if (left.width == 0u64 || right.width == 0u64) { return; }
    usize at = 0u64;
    while (at < width) {
        let a = left.input(left.context, at % left.width);
        let b = right.input(right.context, at % right.width);
        let cases = compare_lanes(operation, a, b, 1, 1, true);
        condition_slots_push(output, clause_pair(StoredClauseKind::Condition, 0, cases.no, cases.yes));
        at += 1u64;
    }
}
