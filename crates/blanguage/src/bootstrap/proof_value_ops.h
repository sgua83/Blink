module bootstrap.proof_value_ops;
import bootstrap.value_proof_capture;
import bootstrap.prefix_facts_fields;

extern "C" bool proof_is_nonzero(ValueProofSource value, u32 is_numeric_or_cfn) on cpu;
extern "C" bool proof_nonzero_bytes(ValueProofSource value, address offsets, u32 offset, u32 size,
    address path, cfn<u32, address> query) on cpu requires nonzero(query);
extern "C" void proof_retain_payload_nonzero(ValueProofSource target, address target_offsets,
    ValueProofSource payload, address payload_offsets, u32 offset) on cpu;
extern "C" void proof_unsigned_bounds(address proof, usize component, address out_min, address out_max) on cpu;
extern "C" u32 proof_value_u32_bound(ValueProofSource value, u32 is_u32, u32 upper) on cpu;
extern "C" void proof_merge_missing_origins(address dest_proof, address src_proof, usize width) on cpu;
extern "C" void proof_bound_value(ValueProofSource target, address env_sources, usize env_count,
    u32 has_global, address global_proof, usize global_reg) on cpu;
extern "C" bool proof_integer_below_ranges(address roots, address source_id, u32 scalar,
    address env_sources, usize env_count, address out_ranges) on cpu;
extern "C" void proof_element_operand(u32 is_constant, address id, u64 bits, u32 lower, u32 upper,
    address output) on cpu;
extern "C" void proof_common_tile_published(ValueProofSource value, address comp_indices, usize count,
    ElementProjectionHost host, address output) on cpu requires nonzero(host.target);
