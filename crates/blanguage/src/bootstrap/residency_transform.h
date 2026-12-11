module bootstrap.residency_transform;
import bootstrap.residency_input_store;
import bootstrap.residency_store;
import bootstrap.residency_analysis;

struct ResidencyBindOps {
    ResidencyOutputOps output;
    usize output_args_offset;
    cfn<u32,address> possible;
    cfn<address,address> shared_args_tree;
    cfn<void,address,address,address> map_cond;
    cfn<void,address,address,address> map_part;
    cfn<address,address,u64> scope_bindings;
    cfn<void,address> drop_bindings;
    cfn<void,address,address,address,address> map_output_with_args;
};

extern "C" void residency_part_output_bound(address part, address bindings, address out_part) on cpu;
extern "C" void residency_scoped_names(address bindings, u64 depth, address out_bindings) on cpu;
extern "C" void residency_record_element_id(address ctx_ptr, address id_ptr) on cpu;

extern "C" address residency_model_families(address value, u64 depth,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible);

extern "C" address residency_with_aliases(address value, address aliases,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,address> map_aliases) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(map_aliases);

extern "C" address residency_project(address value, address fields, u64 count, address selection_ctx,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<void,address,address,u64,address,address> project_output) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(project_output);

extern "C" address residency_output_bound(address value, address bindings, usize output_args_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,address,address> map_output_with_args) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(shared_args_tree) requires nonzero(map_output_with_args);

extern "C" u64 residency_max_element_index(address value, usize output_args_offset,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,cfn<void,address,address>> visit_cond_ids,
    cfn<void,address,address,cfn<void,address,address>> visit_output_ids,
    cfn<void,address,address> record_id) on cpu
    requires nonzero(shared_args_tree) requires nonzero(visit_cond_ids)
    requires nonzero(visit_output_ids) requires nonzero(record_id);

extern "C" address residency_scope_indices(address value, u64 depth, u64 bound, usize output_args_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<address,address> shared_args_tree,
    cfn<void,address,address,cfn<void,address,address>> visit_cond_ids,
    cfn<void,address,address,cfn<void,address,address>> visit_output_ids,
    cfn<void,address,address> record_id,
    cfn<void,address,address,address,address> map_output_with_args) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(shared_args_tree)
    requires nonzero(visit_cond_ids) requires nonzero(visit_output_ids)
    requires nonzero(record_id) requires nonzero(map_output_with_args);

extern "C" address residency_transform_bindings(address value, address bindings_ctx,
    ResidencyBindOps ops) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_cond) requires nonzero(ops.map_part)
    requires nonzero(ops.scope_bindings) requires nonzero(ops.drop_bindings)
    requires nonzero(ops.map_output_with_args);

extern "C" void residency_select_elements(address target, address incoming, address previous,
    address choice, u64 indices, usize residency_offset, usize elements_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible,
    cfn<u32,address> maximum, cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(maximum) requires nonzero(owned) requires nonzero(field);

extern "C" void residency_bind_arguments(address declared, address actual, address bindings_ctx,
    address outputs_ctx, address result_tree, ResidencyBindOps ops,
    cfn<address,address,address,address,address> resolve_bound,
    cfn<address,address,address,address,u64,u64,u64> project_child_value) on cpu
    requires nonzero(ops.output.clone) requires nonzero(ops.output.drop) requires nonzero(ops.output.compare)
    requires nonzero(ops.possible) requires nonzero(ops.shared_args_tree)
    requires nonzero(ops.map_cond) requires nonzero(ops.map_part)
    requires nonzero(ops.scope_bindings) requires nonzero(ops.drop_bindings)
    requires nonzero(ops.map_output_with_args)
    requires nonzero(resolve_bound) requires nonzero(project_child_value);
