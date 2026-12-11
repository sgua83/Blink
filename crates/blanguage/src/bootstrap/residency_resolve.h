module bootstrap.residency_resolve;
import bootstrap.residency_bind;

extern "C" void residency_encode_canonical_output_key(address output_ptr, address outputs_ctx, address out_buf,
    address host_ptr, address env_ptr) on cpu;

extern "C" u32 residency_resolve_source_active_v2(address outputs_ctx, address value, address path,
    address result_slot, u32 check_root, address host_ptr, address env_ptr) on cpu;

extern "C" void residency_collect_inputs_set(address value, address set_tree, u32 family_only) on cpu;
extern "C" void residency_drop_input_set(address set_tree) on cpu;

extern "C" void residency_bind_arguments_v2(address declared, address actual, address bindings_map,
    address outputs_ctx, address result_tree, address host_ptr, address env_ptr) on cpu;
