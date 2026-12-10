module bootstrap.predicate_cases_scalar;

import bootstrap.predicate_cases_core;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import bootstrap.value_conditions;
import bootstrap.proof_columns;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;
import bootstrap.condition_slot_fields;
import bootstrap.value_proof_capture;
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

address cmp_slot_ptr(address base, usize index, usize stride) on cpu {
    return unsafe_address(address_bits(base) + index * stride);
}

ComparisonLane build_comparison_lane(
    ValueProofSource src,
    usize component,
    address fallback_id,
    address operand_slot,
    address full_range
) on cpu {
    ProofRecordColumns cols = proof_record_columns(src.proof);
    OriginStorageView rows = origin_storage_view(cols.origins);
    IdentityRecords origins = IdentityRecords(fallback_id, 1u64);
    if (component < rows.count) {
        OriginStorageView row_view = origin_storage_view(origin_row(cols.origins, component));
        if (row_view.count != 0u64) {
            origins = IdentityRecords(row_view.records, row_view.count);
        }
    }
    if (origins.records == fallback_id) {
        usize reg = unsafe_position<usize>(cmp_slot_ptr(src.registers, component, size_of<usize>()));
        unsafe_position<IdentityKey>(fallback_id) = make_key_identity(NumericIdentity(IdentityKind::Register, u64(reg), 0u64, 0u64));
    }
    address identity = origins.records;
    address scalar_ptr = cmp_slot_ptr(src.scalar_fields, component, src.scalar_stride);
    u8 scalar_u8 = unsafe_position<u8>(scalar_ptr);
    u32 is_const = src.constants != address() ? 1 : 0;
    u64 bits = is_const != 0 ? unsafe_position<u64>(cmp_slot_ptr(src.constants, component, size_of<u64>())) : 0u64;
    unsafe_position<OperandKey>(operand_slot) = is_const != 0
        ? constant_operand_key(scalar_u8, bits)
        : value_operand_key(identity);

    ProofRangeColumn rcol = unsafe_position<ProofRangeColumn>(cols.ranges);
    RangeRecords rr = RangeRecords(full_range, 1u64);
    if (component < rcol.count) {
        address st = proof_range_column_row(cols.ranges, component);
        rr = RangeRecords(proof_range_records(st), unsafe_position<ProofRangeStorage>(st).count);
    }

    ProofColumn dcol = unsafe_position<ProofColumn>(cols.domains);
    address domains = component < dcol.count ? cmp_slot_ptr(dcol.rows, component, size_of<OrderedTree>()) : address();

    address cond_payload = condition_field(cols.conditions, component);
    ProjectionCases base = ProjectionCases(address(), address());
    if (cond_payload != address()) {
        ProofConditionCases cases = borrowed_condition_cases(cond_payload);
        base = ProjectionCases(cases.no, cases.yes);
    }

    ProofColumn ncol = unsafe_position<ProofColumn>(cols.nonzero);
    u32 nonzero = (component < ncol.count && unsafe_position<u8>(cmp_slot_ptr(ncol.rows, component, size_of<u8>())) != u8(0)) ? 1 : 0;

    return ComparisonLane(
        bootstrap.value_conditions::ValueConditionInput(
            identity, scalar_ptr, ProofComponentInput(rr.records, rr.count, bits, is_const),
            domains, base, nonzero
        ),
        origins,
        operand_slot
    );
}

ComparisonCases compare_value_pair(u32 operation, ValueProofSource left, usize li, u32 left_numeric,
    ValueProofSource right, usize ri, u32 right_numeric, bool projected) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    IdentityKey lid;
    IdentityKey rid;
    OperandKey lop;
    OperandKey rop;
    ComparisonLane a = build_comparison_lane(left, li,
        unsafe_address(address_bits(address_of(lid))), unsafe_address(address_bits(address_of(lop))), full_addr);
    ComparisonLane b = build_comparison_lane(right, ri,
        unsafe_address(address_bits(address_of(rid))), unsafe_address(address_bits(address_of(rop))), full_addr);
    return compare_lanes(operation, a, b, left_numeric, right_numeric, projected);
}

ComparisonCases impl_compare_scalar_proof(u32 operation, bool compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu {
    if (!compatible) { return empty_comparison_cases(); }
    return compare_value_pair(operation, left, 0u64, left_numeric, right, 0u64, right_numeric, false);
}

void impl_compare_lane_proof(address output, u32 operation, bool scalar_compatible,
    ValueProofSource left, u32 left_numeric, ValueProofSource right, u32 right_numeric) on cpu {
    let width = max(left.registers_count, right.registers_count);
    if (width == 1u64) {
        let cases = impl_compare_scalar_proof(operation, scalar_compatible, left, left_numeric, right, right_numeric);
        condition_slots_push(output, clause_pair(StoredClauseKind::Condition, 0, cases.no, cases.yes));
        return;
    }
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    usize at = 0u64;
    while (at < width) {
        let cases = compare_value_pair(operation, left, at % left.registers_count, 1,
            right, at % right.registers_count, 1, true);
        condition_slots_push(output, clause_pair(StoredClauseKind::Condition, 0, cases.no, cases.yes));
        at += 1u64;
    }
}
