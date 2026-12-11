module bootstrap.residency_bind;
import bootstrap.residency_input_store;
import bootstrap.residency_store;
import bootstrap.residency_analysis;
import bootstrap.residency_transform;
import bootstrap.names;

struct ContractView {
    address required;
    address calls;
    u64 call_count;
};

struct ResidencyQueryEnv {
    usize call_size;
    cfn<address,address,NameBytes,address> lookup_outputs;
    cfn<ContractView,address,NameBytes> lookup_contract;
    cfn<NameBytes,address> string_bytes;
    cfn<void,address,address> string_clone;
    cfn<void,NameBytes,address> string_from_bytes;
    cfn<void,address> string_drop;
    cfn<void,address,address,cfn<void,address,address,u64>> format_part_path;
    cfn<void,address,u32,NameBytes> emit_diagnostic;
    cfn<address,address,address,address,address> output_source;
    cfn<void,address,address,address> encode_output_raw;
    cfn<void,address,address,address> encode_query_bindings;
    cfn<void,address,address,address,address,address> encode_canonical_output_key;
    cfn<u32,address,address,address,address,u32,address,address> resolve_source_active;
    cfn<address,address,address,address,address,address> argument_value;
    cfn<void,address,address,address,address,address,address,address> bind_arguments;
    cfn<u32,address,address,address,address,address,address,address,address,address> run_query;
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

extern "C" address residency_argument_value(address arguments, address input_ptr, address selection_map,
    address host_ptr, address has_out) on cpu;

extern "C" u32 residency_bind_v2(address arguments, address value, u32 materialize, inout address result,
    address host_ptr) on cpu;

extern "C" address residency_output_source_v2(address output_ptr, address outputs_ctx,
    address host_ptr, address env_ptr) on cpu;

extern "C" void residency_encode_query_bindings(address map_ptr, address out_buf, address host_ptr) on cpu;

extern "C" void residency_encode_output_raw(address output_ptr, address out_buf, address host_ptr) on cpu;
