module bootstrap.residency_query;
import bootstrap.residency_input_store;
import bootstrap.residency_store;
import bootstrap.residency_analysis;
import bootstrap.names;

struct ContractView {
    address required;
    address calls;
    u64 call_count;
};

struct ResidencyQueryHost {
    ResidencyOutputOps output;
    usize call_stride;
    cfn<u32,address> possible;
    cfn<u32,address> overlaps;
    cfn<ContractView,address,address> lookup_contract;
    cfn<NameBytes,address> call_function_name;
    cfn<address,address,address,address> argument_for_input;
    cfn<address,address,address,address> project_guard;
    cfn<void,address,address,cfn<void,address,address,u64>> encode_output_raw;
    cfn<address,address,address> resolve_output_source;
    cfn<void,address,address,cfn<void,address,address,u64>> format_part_path;
    cfn<void,address,u32,NameBytes> emit_diagnostic;
    cfn<address,address,address> project_child_call_path;
    cfn<address,address,address,address,address,address,address,cfn<void,address,address,u64>> build_child_call;
    cfn<void,address> drop_owned_call;
    cfn<void,address,address,address,address,cfn<void,address,address,u64>> encode_root_key;
    cfn<void,address,address,u64> buf_append;
};

extern "C" void residency_buf_append(address buf_ptr, address data, u64 len) on cpu;

extern "C" void residency_output_paths_drop(address tree_ptr, cfn<void,address> drop_output) on cpu
    requires nonzero(drop_output);

extern "C" ResidencyPrefix residency_output_paths_find_prefix(address tree_ptr, address parts, u64 count) on cpu;

extern "C" void residency_collect_output_paths(address model, usize residency_offset, usize elements_offset,
    ResidencyOutputOps ops,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    address out_tree) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field);

extern "C" void residency_query_value_key(address value, address wanted, address outputs_ctx, address out_writer,
    cfn<void,address,address,u64> append,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,address,cfn<void,address,address,u64>> encode_output_canonical) on cpu
    requires nonzero(append) requires nonzero(buf_append_fn) requires nonzero(encode_output_canonical);

extern "C" void residency_canonical_output_key(address output, address outputs_ctx, address out_writer,
    ResidencyOutputOps ops,
    cfn<void,address,address,u64> append,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,cfn<void,address,address,u64>> encode_output_raw,
    cfn<address,address,address> resolve_output_source) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop)
    requires nonzero(append) requires nonzero(buf_append_fn)
    requires nonzero(encode_output_raw) requires nonzero(resolve_output_source);

extern "C" u32 residency_resolve_source_active(address outputs_ctx, address value, address path, address result_slot,
    u32 check_root, ResidencyOutputOps ops,
    cfn<u32,address> possible,
    cfn<void,address,address,u64> buf_append_fn,
    cfn<void,address,address,cfn<void,address,address,u64>> encode_output_raw,
    cfn<address,address,address> resolve_output_source) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(buf_append_fn)
    requires nonzero(encode_output_raw) requires nonzero(resolve_output_source);

extern "C" u32 residency_canonical_requirements(address req_tree, address params_ctx, address out_req_tree,
    cfn<address,address,u64> scope_bindings,
    cfn<void,address> drop_bindings,
    cfn<void,address,address,address> map_part,
    cfn<address,address,address> project_guard_true,
    cfn<u32,address> possible,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(scope_bindings) requires nonzero(drop_bindings) requires nonzero(map_part)
    requires nonzero(project_guard_true) requires nonzero(possible) requires nonzero(overlaps);

extern "C" void residency_project_loop_requirements(address local_req_tree, address req_tree, address inverse_ctx,
    cfn<address,address,u64> scope_bindings,
    cfn<void,address> drop_bindings,
    cfn<void,address,address,address> map_part,
    cfn<void,address,address,address> project_guard_cond) on cpu
    requires nonzero(scope_bindings) requires nonzero(drop_bindings)
    requires nonzero(map_part) requires nonzero(project_guard_cond);

extern "C" u32 residency_run_query(address root_call, address known_ctx, address outputs_ctx, address wanted,
    address required_out, address deferred_slot, address diag_ctx, ResidencyQueryHost host) on cpu
    requires nonzero(host.output.clone) requires nonzero(host.output.drop) requires nonzero(host.output.compare)
    requires nonzero(host.possible) requires nonzero(host.overlaps) requires nonzero(host.lookup_contract)
    requires nonzero(host.call_function_name) requires nonzero(host.argument_for_input)
    requires nonzero(host.project_guard) requires nonzero(host.encode_output_raw)
    requires nonzero(host.resolve_output_source) requires nonzero(host.format_part_path)
    requires nonzero(host.emit_diagnostic) requires nonzero(host.project_child_call_path)
    requires nonzero(host.build_child_call) requires nonzero(host.drop_owned_call)
    requires nonzero(host.encode_root_key) requires nonzero(host.buf_append);
