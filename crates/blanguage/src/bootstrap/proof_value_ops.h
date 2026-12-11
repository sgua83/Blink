module bootstrap.proof_value_ops;
import codec.scalar_ranges;
import bootstrap.value_proof_capture;
import bootstrap.prefix_facts_fields;
import bootstrap.integer_ranges;
import bootstrap.scalar_fold;
import bootstrap.proof_columns;
import bootstrap.condition_slot_fields;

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
extern "C" void proof_unsigned_interval(u32 minimum, u32 maximum, address output) on cpu;
extern "C" void proof_unsigned_shifted(address proof, IntegerWide lower, IntegerWide upper, address output) on cpu;
extern "C" void proof_unsigned_reflected(address proof, u32 amount, address output) on cpu;
extern "C" bool proof_value_component_ranges(ValueProofSource value, usize component, bool check_zero,
    address output) on cpu;
extern "C" void proof_value_component_observation(ValueProofSource value, usize component, address output,
    cfn<void, address, BitRange> append) on cpu requires nonzero(append);
extern "C" KnownProofValue proof_known_component(address proof, u32 scalar, usize component,
    cfn<bool, address, u32> possible) on cpu requires nonzero(possible);
extern "C" KnownProofValue proof_known_boolean(address condition,
    cfn<bool, address, u32> possible) on cpu requires nonzero(possible);
extern "C" void proof_apply_inherited_origins(address output, ValueProofSource left, ValueProofSource right,
    usize count, address origins, ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
struct ApplicationWriteTarget {
    address sources;
    usize source_count;
    address words;
    usize word_count;
    usize width;
    address proof;
    address uniform;
};
extern "C" void proof_forget_application_writes(address sources, usize source_count,
    address changed, usize changed_count, address targets, usize target_count,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" ProofConditionCases proof_nonzero_value_condition(ValueProofSource value, u32 is_numeric_or_cfn) on cpu;
extern "C" ProofConditionCases proof_condition_logical(address left, address right, u32 any) on cpu;
extern "C" void proof_bind_output(address source_proof, u32 has_value, ValueProofSource value,
    address bindings, address output_proof) on cpu;
extern "C" u32 proof_resource_length_lower(address target, u32 initial, address sources, usize source_count) on cpu;
extern "C" u32 proof_resource_length_upper(address target, u32 initial, address sources, usize source_count,
    address scope_facts, address scope_roots) on cpu;
extern "C" u32 proof_known_index_single(ValueProofSource value, usize component, address target, u32 limit,
    u32 has_upper, u64 upper, ValueProofSource length_value) on cpu;
extern "C" u32 proof_index_in_fast(ValueProofSource value, address target, u32 minimum, address selected_length,
    address sources, usize source_count, address same_ctx, cfn<u32, address, usize, usize> same_length,
    address out_limit) on cpu requires nonzero(same_length);
extern "C" u32 proof_index_in_scoped(address path, address environment, address identity, address target,
    u32 limit, address value_proof, address selected_length, address sources, usize source_count) on cpu;
