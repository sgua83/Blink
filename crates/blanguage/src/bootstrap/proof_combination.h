module bootstrap.proof_combination;

import bootstrap.condition_slot_fields;
import bootstrap.value_proof_capture;

extern "C" ProofConditionCases proof_read_condition(address proof, usize component) on cpu;
extern "C" ProofConditionCases proof_select_condition(address branch, address yes, address no) on cpu;
extern "C" u32 proof_common_condition_terms(address terms, usize count, address output) on cpu;
extern "C" void proof_bind_path(
    ValueProofSource source,
    address path,
    address backing,
    cfn<address, address> capture
) on cpu requires nonzero(capture);
extern "C" void proof_bind_common_value(
    ValueProofSource left,
    ValueProofSource right,
    address outputs
) on cpu;
extern "C" void proof_join_conditions(
    address output_slots,
    address left,
    address right,
    usize width,
    address branch,
    address model_scalars,
    usize model_width,
    usize model_stride
) on cpu;
