module bootstrap.residency_query;
import bootstrap.residency_bind;
import bootstrap.residency_resolve;
import bootstrap.names;

struct ResidencyTfFns {
    cfn<void,address,u64,address,address> scoped_indices;
    cfn<void,address,u64,address,address> path_selection;
    cfn<address,address,address,address> at_call;
    cfn<void,address,address,address> loop_input_bindings;
    cfn<void,address,address,address,address,address,address> encode_value_key;
    cfn<void,address,address,address,address,address,address,address> encode_call_key;
    cfn<u32,address,address,address,address,address,address,address,address,address,address> consume_frame;
    cfn<address,address,address,address,address,address,address> build_child;
    cfn<u32,address,address,address,address,address,address,address,address,address,address> run_query;
    cfn<void,address,address,address,address,address> project_loop_reqs;
};

extern "C" void residency_encode_query_value_key(address value, address wanted, address outputs_ctx,
    address out_buf, address host_ptr, address env_ptr) on cpu;

extern "C" void residency_encode_query_call_key(address call_ptr, address wanted, address outputs_ctx,
    address out_buf, address host_ptr, address env_ptr, address tfs_ptr) on cpu;

extern "C" u32 residency_consume_frame_reqs(address cur_call, address req_tree, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, address host_ptr, address env_ptr,
    address tfs_ptr) on cpu;

extern "C" address residency_build_child_call(address parent_call, address declared_child, address child_path,
    address outputs_ctx, address host_ptr, address env_ptr) on cpu;

extern "C" void residency_project_loop_reqs_v2(address local_req_tree, address req_tree, address inverse_map,
    address host_ptr, address tfs_ptr) on cpu;

extern "C" u32 residency_canonical_requirements_v2(address req_tree, address params_map,
    address out_req_tree, address host_ptr, address tfs_ptr) on cpu;

extern "C" void residency_project_call_v2(address src_call, address params_map, address dst_call,
    address host_ptr, address env_ptr, address tfs_ptr) on cpu;

extern "C" u32 residency_run_query_v2(address root_call, address known_ctx, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, address host_ptr, address env_ptr,
    address tfs_ptr) on cpu;

extern "C" u32 residency_check_loops_v2(NameBytes fn_name, address uses, usize count, usize stride,
    usize payload_offset, usize before_offset, usize after_offset, usize path_offset,
    address req_tree, address params_map, address outputs_ctx, address known_ctx, u64 param_count,
    address host_ptr, address env_ptr, address diag_ctx, address out_failed_edge, address tfs_ptr) on cpu;
