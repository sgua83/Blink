module bootstrap.residency_analysis;

enum ResidencyInputPart:u32 { Field=0; Family=1; Selected=2; };
enum ResidencyInputMode:u32 { Family=0; Model=1; FamilyModel=2; ScopedModel=3; };
struct ResidencyInputPath {
    address parts;
    usize count;
    usize stride;
};
extern "C" usize residency_input_depth(ResidencyInputPath path) on cpu;
extern "C" usize project_residency_input(ResidencyInputPath path, ResidencyInputMode mode, usize base,
    address output, cfn<void,address,usize,usize> emit_model) on cpu
    requires nonzero(emit_model);
extern "C" void select_residency_input(ResidencyInputPath path, address output,
    cfn<void,address,address,usize> emit) on cpu requires nonzero(emit);

struct ResidencyBranch { address condition; address yes; address no; };

extern "C" u32 compare_residency(address context, address left, address right, address path,
    cfn<u32,address> possible,
    cfn<u32,address,address> equal,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<u32,address,address,address,address> leaf) on cpu
    requires nonzero(possible) requires nonzero(equal)
    requires nonzero(visit_origins) requires nonzero(next_origin) requires nonzero(leaf);

enum ResidencyTarget:u32 { Compute=0; Cpu=1; Gpu=2; };
enum ResidencyCheckMode:u32 { Known=0; Require=1; Query=2; };
struct ResidencyVisit {
    address value;
    address path;
    address wanted;
    ResidencyTarget target;
    ResidencyCheckMode mode;
    u32 deferred;
};
struct ResidencyVisitResult { u32 accepted; u32 deferred; };
extern "C" ResidencyVisitResult check_residency(address context, ResidencyVisit visit,
    cfn<u32,address> possible,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(possible) requires nonzero(visit_origins) requires nonzero(next)
    requires nonzero(overlaps) requires nonzero(same_input) requires nonzero(insert);

struct ArgumentDescendant { u64 fields; u32 bound; };
extern "C" void bind_argument(address context, u64 prefix,
    cfn<void,address> bind_root,
    cfn<ArgumentDescendant,address> next_descendant,
    cfn<u32,address,u64> declared_at,
    cfn<void,address> bind_child) on cpu
    requires nonzero(bind_root) requires nonzero(next_descendant)
    requires nonzero(declared_at) requires nonzero(bind_child);

extern "C" void traverse_residency_query(address context,
    cfn<u32,address> consume,
    cfn<address,address> next_child,
    cfn<u32,address> leave,
    cfn<address,address,address> project,
    cfn<u32,address> possible,
    cfn<u32,address,address,address> enter) on cpu
    requires nonzero(consume) requires nonzero(next_child) requires nonzero(leave)
    requires nonzero(project) requires nonzero(possible) requires nonzero(enter);

extern "C" address infer_residency_uses(address outputs, address required, address evaluated0, address evaluated1,
    address uses, usize count, usize stride,
    usize at_value_offset, usize at_path_offset, usize at_target_offset,
    usize same_before_offset, usize same_after_offset, usize same_path_offset,
    cfn<u32,address,address,address,address> evaluate,
    cfn<u32,address> possible,
    cfn<u32,address,address> equal,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(evaluate) requires nonzero(possible) requires nonzero(equal)
    requires nonzero(visit_origins) requires nonzero(next_origin)
    requires nonzero(overlaps) requires nonzero(same_input) requires nonzero(insert);

extern "C" u32 resolve_residency_source(address context, address value, address path, address result, u32 check_root,
    cfn<u32,address> possible,
    cfn<void,address,address,address,ResidencyBranch> both,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<void,address> unknown,
    cfn<void,address,address> append,
    cfn<u32,address,address,address,address> output) on cpu
    requires nonzero(possible) requires nonzero(both) requires nonzero(visit_origins)
    requires nonzero(next) requires nonzero(unknown) requires nonzero(append) requires nonzero(output);

enum AvailabilityKind:u32 { Aggregate=0; Variant=1; };
struct AvailabilityNode { AvailabilityKind kind; u64 fields; };

enum DependencyItemKind:u32 { End=0; Model=1; Residency=2; };
struct DependencyItem { DependencyItemKind kind; address value; };
extern "C" void collect_residency_dependencies(address names, address cursor,
    address calls, usize call_count, usize call_stride, usize call_fn_offset, usize call_args_offset,
    usize residency_offset, usize elements_offset, usize output_fn_offset, usize output_args_offset,
    cfn<DependencyItem,address> next,
    cfn<void,address,address> insert,
    cfn<u32,address> maximum,
    cfn<AvailabilityNode,address> owned,
    cfn<address,address,u64> field,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address,address> walk_arguments) on cpu
    requires nonzero(next) requires nonzero(insert) requires nonzero(maximum)
    requires nonzero(owned) requires nonzero(field) requires nonzero(visit_origins)
    requires nonzero(next_origin) requires nonzero(walk_arguments);

enum ChoiceAction:u32 { Absent=0; Yes=1; No=2; Join=3; Select=4; };
enum JoinAction:u32 { Keep=0; Copy=1; Clear=2; Extend=3; Select=4; };
struct ChoicePlan { ChoiceAction action; u64 yes_depth; u64 no_depth; u32 split_yes; u32 split_no; };
struct JoinPlan { JoinAction action; u32 split_left; address condition; address right_yes; address right_no; };
extern "C" ChoicePlan choose_residency(address when, address yes, address no,
    cfn<ResidencyBranch,address> selected, cfn<u32,address,address> equal, cfn<u32,address> possible) on cpu
    requires nonzero(selected) requires nonzero(equal) requires nonzero(possible);
extern "C" JoinPlan join_residency(address left, address right,
    cfn<u32,address,address> equal, cfn<u32,address> possible, cfn<u32,address> empty) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty);

extern "C" void collect_query_value_key(address context, address value, address path,
    cfn<void,address,address,address> collect) on cpu
    requires nonzero(collect);

enum KeyOriginProjection:u32 { Concrete=0; Output=1; Input=2; };
extern "C" void collect_query_origin_keys(address context, address cursor, address wanted,
    cfn<address,address> next, cfn<u32,address,address> matches,
    cfn<void,address,KeyOriginProjection,address> append) on cpu
    requires nonzero(next) requires nonzero(matches) requires nonzero(append);

struct ResidencyPrefix { address residency; u64 fields; };
extern "C" ResidencyPrefix find_residency_prefix(address context, u64 fields,
    cfn<address,address,u64> lookup) on cpu
    requires nonzero(lookup);

enum EmptyElements:u32 { Skip=0; Record=1; };
extern "C" void walk_resource_paths(address context, address value, u32 is_owned,
    usize residency_offset, usize elements_offset, usize part_stride, usize part_payload_offset,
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

struct ResidencyBinding { address arguments; address result; u32 materialize; };
extern "C" u32 bind_residency(ResidencyBinding visit, address value,
    cfn<u32,ResidencyBinding,ResidencyBranch> choice,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next,
    cfn<void,address> unknown,
    cfn<u32,ResidencyBinding,address> input,
    cfn<void,ResidencyBinding,address> output,
    cfn<void,address,address> concrete) on cpu
    requires nonzero(choice) requires nonzero(visit_origins) requires nonzero(next)
    requires nonzero(unknown) requires nonzero(input) requires nonzero(output) requires nonzero(concrete);

enum RequirementAdmission:u32 { Inactive=0; Accept=1; Conflict=2; };
struct ResidencyGuard { address condition; ResidencyTarget target; };
extern "C" RequirementAdmission admit_residency_requirement(address path, ResidencyTarget target, address cursor,
    cfn<u32,address> possible,
    cfn<ResidencyGuard,address> next_guard,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(next_guard) requires nonzero(overlaps);

extern "C" void check_loop_residency(address context, address uses, usize count, usize stride, usize payload_offset,
    cfn<void,address> begin,
    cfn<u32,address,address> collect,
    cfn<u32,address,address> compare) on cpu
    requires nonzero(begin) requires nonzero(collect) requires nonzero(compare);

extern "C" u32 check_residency_query_guards(address context, address cursor, ResidencyGuard first,
    cfn<ResidencyGuard,address> next, cfn<u32,address,ResidencyGuard> check) on cpu
    requires nonzero(next) requires nonzero(check);
extern "C" void refine_loop_residency(address required, address value, address result,
    cfn<void,address,address,ResidencyBranch> branch,
    cfn<u64,address,address,cfn<u64,address,address,usize>> visit_origins,
    cfn<address,address> next_origin,
    cfn<void,address> unknown,
    cfn<void,address,address,address> apply_input,
    cfn<void,address,address> concrete) on cpu
    requires nonzero(branch) requires nonzero(visit_origins) requires nonzero(next_origin)
    requires nonzero(unknown) requires nonzero(apply_input) requires nonzero(concrete);
extern "C" void refine_loop_guards(address value, address cursor,
    cfn<ResidencyGuard,address> next, cfn<void,address,ResidencyGuard> select) on cpu
    requires nonzero(next) requires nonzero(select);
