module bootstrap.proof_combination;

import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.condition_slots;
import bootstrap.proof_projection;
import bootstrap.value_proof_capture;
import bootstrap.proof_sources;

address slot_ptr(address base, usize index, usize stride) on cpu {
    return unsafe_address(address_bits(base) + u64(index) * u64(stride));
}

address build_model_path(address proof, address model_scalars, usize model_width, usize model_stride) on cpu {
    if (model_scalars == address() || model_width == 0u64) {
        return address();
    }
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address facts_addr = unsafe_address(address_bits(address_of(facts)));
    ValueProofSource vps = ValueProofSource(proof, address(), model_width, address(), model_scalars, model_stride);
    project_fact_source(facts_addr, ProofFactSource(vps, 0u64, model_width, address(), ProofFactsMode::Proof, 0));
    if (unsafe_position<OrderedTree>(facts_addr).count == 0u64) {
        fact_tree_clear(facts_addr);
        return address();
    }
    return checked_clause_facts(facts_addr);
}

address build_aliases_clause(ValueProofSource source) on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address facts_addr = unsafe_address(address_bits(address_of(facts)));
    project_fact_source(facts_addr, ProofFactSource(source, 0u64, source.registers_count, address(), ProofFactsMode::Proof, 0));
    return checked_clause_facts(facts_addr);
}

extern "C" ProofConditionCases proof_read_condition(address proof, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn nz = unsafe_position<ProofColumn>(cols.nonzero);
    return read_condition_cases(ProofConditionOperand(cols.conditions, nz.rows, nz.count), component);
}

extern "C" ProofConditionCases proof_select_condition(address branch, address yes, address no) on cpu {
    return select_condition_cases(
        unsafe_position<ProofConditionCases>(branch),
        unsafe_position<ProofConditionCases>(yes),
        unsafe_position<ProofConditionCases>(no)
    );
}

extern "C" u32 proof_common_condition_terms(address terms, usize count, address output) on cpu {
    if (count == 0u64) {
        return 0;
    }
    ProofConditionCases first = unsafe_position<ProofConditionCases>(terms);
    address rest = count > 1u64 ? slot_ptr(terms, 1u64, size_of<ProofConditionCases>()) : address();
    unsafe_position<ProofConditionCases>(output) = common_condition_terms(first, rest, count - 1u64);
    return 1;
}

extern "C" void proof_bind_path(
    ValueProofSource source,
    address path,
    address backing,
    cfn<address, address> capture
) on cpu requires nonzero(capture) {
    ProofRecordColumns cols = proof_record_columns(source.proof);
    condition_slots_bind_path(
        cols.conditions,
        path,
        PathConditionSource(ProofConditionType(source.scalar_fields, source.registers_count, source.scalar_stride), cols.origins),
        backing,
        capture
    );
}

extern "C" void proof_bind_common_value(
    ValueProofSource left,
    ValueProofSource right,
    address outputs
) on cpu {
    address left_aliases = build_aliases_clause(left);
    address right_aliases = build_aliases_clause(right);
    ProofRecordColumns lc = proof_record_columns(left.proof);
    ProofRecordColumns rc = proof_record_columns(right.proof);
    bind_common_value_conditions(
        ProofConditionType(left.scalar_fields, left.registers_count, left.scalar_stride),
        CommonConditionOperand(lc.conditions, lc.origins, left_aliases),
        CommonConditionOperand(rc.conditions, rc.origins, right_aliases),
        outputs
    );
    clause_release(left_aliases);
    clause_release(right_aliases);
}

extern "C" void proof_join_conditions(
    address output_slots,
    address left,
    address right,
    usize width,
    address branch,
    address model_scalars,
    usize model_width,
    usize model_stride
) on cpu {
    address left_path = build_model_path(left, model_scalars, model_width, model_stride);
    address right_path = build_model_path(right, model_scalars, model_width, model_stride);
    ProofRecordColumns lc = proof_record_columns(left);
    ProofRecordColumns rc = proof_record_columns(right);
    ProofColumn l_nz = unsafe_position<ProofColumn>(lc.nonzero);
    ProofColumn r_nz = unsafe_position<ProofColumn>(rc.nonzero);
    ProofConditionType shape = ProofConditionType(model_scalars, model_width, model_stride);
    ModeledConditionOperand l_op = ModeledConditionOperand(
        ProofConditionOperand(lc.conditions, l_nz.rows, l_nz.count),
        PathConditionSource(shape, lc.origins),
        left_path
    );
    ModeledConditionOperand r_op = ModeledConditionOperand(
        ProofConditionOperand(rc.conditions, r_nz.rows, r_nz.count),
        PathConditionSource(shape, rc.origins),
        right_path
    );
    ProofConditionCases br = branch != address() ? unsafe_position<ProofConditionCases>(branch) : ProofConditionCases(address(), address());
    join_condition_slots(output_slots, width, l_op, r_op, br);
    if (left_path != address()) { clause_release(left_path); }
    if (right_path != address()) { clause_release(right_path); }
}
