module bootstrap.residency_analysis;
import bootstrap.residency_input_store;
import bootstrap.residency_requirements;
import bootstrap.residency_store;

extern "C" address residency_under(address value, address path,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible);

extern "C" address resolve_path_residency(address context, address value,
    ResidencyOutputOps ops,
    cfn<u32,address,address> truth,
    cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(truth) requires nonzero(possible);

extern "C" u32 residency_known(address value, ResidencyTarget target, address path,
    cfn<u32,address> possible) on cpu requires nonzero(possible);

extern "C" u32 residency_known_at(address value, ResidencyTarget target, address path,
    address uses, usize count, usize stride,
    usize at_value_offset, usize at_path_offset, usize at_target_offset,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.compare) requires nonzero(possible);

extern "C" void visit_residency_inputs(address value, address context,
    cfn<void,address,address> emit) on cpu requires nonzero(emit);

extern "C" address find_model_location(address model, address parts, usize count,
    usize elements_offset, cfn<address,address,u64> field) on cpu requires nonzero(field);

extern "C" address infer_residency_uses(address outputs, address required_tree,
    address uses, usize count, usize stride,
    usize at_value_offset, usize at_path_offset, usize at_target_offset,
    usize same_before_offset, usize same_after_offset, usize same_path_offset,
    ResidencyOutputOps ops,
    cfn<u32,address,address,address,address> evaluate,
    cfn<u32,address> possible,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(evaluate) requires nonzero(possible) requires nonzero(overlaps);

enum EmptyElements:u32 { Skip=0; Record=1; };
enum AvailabilityKind:u32 { Aggregate=0; Variant=1; };
struct AvailabilityNode { AvailabilityKind kind; u64 fields; };
enum DependencyItemKind:u32 { End=0; Model=1; Residency=2; };
struct DependencyItem { DependencyItemKind kind; address value; };

extern "C" void collect_residency_dependencies(address names, address cursor,
    address calls, usize call_count, usize call_stride, usize call_fn_offset, usize call_args_offset,
    usize residency_offset, usize elements_offset, usize output_fn_offset, usize output_args_offset,
    cfn<DependencyItem,address> next,
    cfn<void,address,address> insert,
    cfn<void,address,address> insert_output,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    cfn<address,address> arguments_tree) on cpu
    requires nonzero(next) requires nonzero(insert) requires nonzero(insert_output) requires nonzero(maximum)
    requires nonzero(owned) requires nonzero(field) requires nonzero(arguments_tree);

extern "C" void walk_resource_paths(address context, address value, u32 is_owned,
    usize residency_offset, usize elements_offset,
    EmptyElements empty,
    cfn<void,address,address,address,usize> dataset,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field) on cpu
    requires nonzero(dataset) requires nonzero(maximum) requires nonzero(owned) requires nonzero(field);

extern "C" u32 resolve_output_availability(address source, address value, usize elements_offset,
    cfn<AvailabilityNode,address> owned,
    cfn<u32,address,address> present,
    cfn<u32,address> maximum,
    cfn<address,address,u64> field,
    cfn<void,address,u64> discard) on cpu
    requires nonzero(owned) requires nonzero(present) requires nonzero(maximum)
    requires nonzero(field) requires nonzero(discard);

extern "C" u32 residency_check_loop_edge(address local_req_tree, address eval_a, address eval_b, address path,
    ResidencyOutputOps ops, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare)
    requires nonzero(possible) requires nonzero(overlaps);

extern "C" u32 check_residency_query_value(address required_tree, address value, address path, address wanted,
    ResidencyTarget target, address deferred_slot,
    cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(overlaps);
