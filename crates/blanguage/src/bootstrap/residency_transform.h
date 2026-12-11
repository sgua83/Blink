module bootstrap.residency_transform;
import bootstrap.residency_input_store;
import bootstrap.residency_store;
import bootstrap.residency_proof_map;
import bootstrap.residency_analysis;

struct ResidencyCoreOps {
    cfn<u32,address> possible;
    cfn<u32,address> overlaps;
    cfn<address,address> shared_args_tree;
    cfn<void,address,address> wrap_shared_args;
    cfn<void,address,address> clone_shared_args;
    cfn<void,address> drop_shared_args;
};

struct ResidencyProofOps {
    cfn<void,address,address> identity_of;
    cfn<void,address,u64,address> scope_indices;
    cfn<void,address,address,address> at_call;
    cfn<void,address,address,address> substitute;
    cfn<void,address,address,address> output_bound;
    cfn<void,address,address> numeric_facts;
    cfn<void,address,address> element_from_part;
    cfn<void,address,address,u32,address> part_bind;
    cfn<u32,address,address> known_id;
    cfn<u32,address> unnamed_affine;
    cfn<void,address,address> with_identity;
    cfn<void,address,address,cfn<void,address,address>> scalar_ids;
    cfn<void,address,address,cfn<void,address,address,u64>> write_bytes;
};

struct ResidencyCondOps {
    cfn<void,address,address,cfn<void,address,address>> scalar_ids;
    cfn<void,address,address,address> at_call;
    cfn<void,address,address,address> substitute_indices;
    cfn<void,address,address,address> with_aliases;
    cfn<address,address,address> projected_true;
    cfn<void,address,address,address> guard_at_call;
    cfn<void,address,address> record_id;
    cfn<void,address,address,u64> buf_append;
};

struct ResidencyHost {
    ResidencyOutputOps output;
    ProofMapOps proof;
    ResidencyCoreOps core;
    ResidencyProofOps proofs;
    ResidencyCondOps conds;
};

extern "C" void residency_record_element_id(address ctx_ptr, address id_ptr) on cpu;
extern "C" void residency_part_output_bound(address part, address bindings, address out_part) on cpu;
extern "C" void residency_scoped_names(address bindings, u64 depth, address out_bindings) on cpu;

extern "C" void residency_input_parameters(address ob_tree, u64 width, address host_ptr, address out_map) on cpu;
extern "C" void residency_loop_input_bindings(address params_map, address host_ptr, address out_map) on cpu;
extern "C" void residency_path_selection(address parts, u64 count, address host_ptr, address out_map) on cpu;
extern "C" void residency_scoped_indices(address proof_map, u64 depth, address host_ptr, address out_map) on cpu;

extern "C" address residency_model_families_v2(address value, u64 depth, address host_ptr) on cpu;
extern "C" address residency_with_aliases_v2(address value, address aliases, address host_ptr) on cpu;
extern "C" address residency_project_v2(address value, address fields, u64 count, address selection_map, address host_ptr) on cpu;
extern "C" address residency_output_bound_v2(address value, address ob_tree, address host_ptr) on cpu;
extern "C" u64 residency_max_element_index_v2(address value, address host_ptr) on cpu;
extern "C" address residency_element_indices_v2(address value, address indices_map, address host_ptr) on cpu;
extern "C" address residency_scope_indices_v2(address value, u64 depth, u64 bound, address host_ptr) on cpu;
extern "C" address residency_at_call_v2(address value, address bindings_map, address host_ptr) on cpu;

extern "C" void residency_select_elements(address target, address incoming, address previous,
    address choice, u64 indices, usize residency_offset, usize elements_offset,
    address host_ptr, cfn<u32,address> maximum, cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field);

extern "C" void residency_assign_output(address model, address fn_data, u64 fn_len, address kind_ptr,
    address shared_args_slot, address bindings_map, usize residency_offset, usize elements_offset,
    address host_ptr, cfn<u32,address> maximum, cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(maximum) requires nonzero(owned) requires nonzero(field);
