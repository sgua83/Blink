module bootstrap.ownership_path;
import bootstrap.names;
import bootstrap.ownership_position;
import codec.type_layout;
enum ResidencyInputPart:u32 { Field=0; Family=1; Selected=2; };
enum ResidencyInputMode:u32 { Family=0; Model=1; FamilyModel=2; ScopedModel=3; };
enum ResidencyInputWrite:u32 { Original=0; Family=1; Model=2; };
struct ResidencyInputPath {
    address parts;
    usize count;
    usize stride;
};
extern "C" usize residency_input_depth(ResidencyInputPath path) on cpu;
extern "C" usize project_residency_input(ResidencyInputPath path, ResidencyInputMode mode, usize base,
    address output, cfn<void,address,usize,address,ResidencyInputWrite,usize> emit) on cpu
    requires nonzero(emit);
extern "C" void select_residency_input(ResidencyInputPath path, address output,
    cfn<void,address,address,usize> emit) on cpu requires nonzero(emit);

extern "C" u32 ownership_kind(address value) on cpu;
extern "C" u32 ownership(u32 kind,u32 truth) on cpu;
extern "C" u32 possible(u32 truth) on cpu;

struct ResidencyPair { address left; address right; address path; };
struct ResidencyBranch { address condition; address yes; address no; };
struct PathResidencyHost {
    cfn<ResidencyBranch,address> branch;
    cfn<u32,address,address> truth;
    cfn<void,address,address> copy;
    cfn<void,address,address,ResidencyBranch> join;
};
extern "C" void resolve_path_residency(address context,address value,address output,PathResidencyHost host) on cpu
    requires nonzero(host.branch) requires nonzero(host.truth)
    requires nonzero(host.copy) requires nonzero(host.join);

struct PathModelHost {
    cfn<usize,address,address> refine;
    cfn<address,address,usize> child;
};
extern "C" void resolve_path_model(address context,address value,PathModelHost host) on cpu
    requires nonzero(host.refine) requires nonzero(host.child);

enum PathModelKind:u32 { Other=0; Dataset=2; Aggregate=3; };
struct PathMetadata { address node; address ty; address place; address ownership; PathModelKind kind; };
struct PathMetadataField { address ty; u32 offset; };
struct PathMetadataHost {
    TypeHost types;
    cfn<PathMetadataField,address,usize> field;
    cfn<PathMetadata,address,usize> child;
    cfn<u32,address,address> resolved_kind;
    cfn<void,address,address,u32> apply;
    cfn<void,address,address,address,PathMetadataField,PathMetadata,u32,u32> project;
};
// A projected Place is lent by the existing slot owner through its nested visit.
extern "C" void update_path_metadata(address context,PathMetadata value,address declared,address inherited,
    u32 is_field,u32 forget,u32 resolved,PathMetadataHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.field) requires nonzero(host.child) requires nonzero(host.resolved_kind) requires nonzero(host.apply) requires nonzero(host.project);

extern "C" u32 path_overlaps(address changed,address value,PositionView positions,cfn<u32,address,address> contains) on cpu
    requires nonzero(contains);

struct ResidencyCompareHost {
    cfn<u32,address> possible;
    cfn<u32,address,address> equivalent;
    cfn<u32,address,ResidencyPair> project;
    cfn<u32,address,ResidencyPair> leaf;
};
extern "C" u32 compare_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.project)
    requires nonzero(host.leaf);
extern "C" u32 compare_projected_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.project)
    requires nonzero(host.leaf);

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
extern "C" ResidencyVisitResult check_residency(address context,ResidencyVisit visit,
    cfn<u32,address> possible,
    cfn<ResidencyVisitResult,address,ResidencyVisit,address> origins) on cpu
    requires nonzero(possible) requires nonzero(origins);
extern "C" ResidencyVisitResult check_residency_origins(address context,ResidencyVisit visit,address iterator,
    cfn<address,address> next,cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(next) requires nonzero(overlaps)
    requires nonzero(same_input) requires nonzero(insert);

struct ArgumentDescendant { u64 fields; u32 bound; };
extern "C" void bind_argument(address context,u64 prefix,
    cfn<void,address> bind_root,
    cfn<ArgumentDescendant,address> next_descendant,
    cfn<u32,address,u64> declared_at,
    cfn<void,address> bind_child) on cpu
    requires nonzero(bind_root)
    requires nonzero(next_descendant)
    requires nonzero(declared_at)
    requires nonzero(bind_child);

extern "C" void traverse_residency_query(address context,
    cfn<u32,address> consume,
    cfn<address,address> next_child,
    cfn<u32,address> leave,
    cfn<u32,address,address> project) on cpu
    requires nonzero(consume) requires nonzero(next_child)
    requires nonzero(leave) requires nonzero(project);
extern "C" u32 enter_residency_query_child(address context,address child,address path,
    cfn<u32,address> possible,
    cfn<u32,address,address,address> enter,
    cfn<void,address> release) on cpu
    requires nonzero(possible) requires nonzero(enter) requires nonzero(release);

enum ResidencyUseKind:u32 { End=0; At=1; Same=2; };
struct ResidencyUseRow { ResidencyUseKind kind; address original; address first; address second; address path; address target; };
extern "C" address infer_residency_uses(address context,
    cfn<ResidencyUseRow,address> next,
    cfn<u32,address,address,address,u32> evaluate,
    cfn<u32,address,address,address> require_at,
    cfn<u32,address,address> require_same) on cpu
    requires nonzero(next) requires nonzero(evaluate)
    requires nonzero(require_at) requires nonzero(require_same);

struct SourceVisit { address value; address path; address result; };
struct ResidencySourceHost {
    cfn<u32,address> possible;
    cfn<void,address,SourceVisit,ResidencyBranch> both;
    cfn<u32,address,SourceVisit> origins;
};
extern "C" u32 resolve_residency_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.both)
    requires nonzero(host.origins);
extern "C" u32 resolve_viable_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.both)
    requires nonzero(host.origins);

extern "C" u32 resolve_resource_origins(address cursor,address iterator,address result,u32 collect,
    cfn<address,address> next,
    cfn<void,address,address> append,
    cfn<u32,address,address> output) on cpu
    requires nonzero(next)
    requires nonzero(append)
    requires nonzero(output);

enum DependencyItemKind:u32 { End=0; Reference=1; Model=2; Residency=3; Concrete=4; };
enum DependencyList:u32 { Arguments=0; Origins=1; Payloads=2; };
struct DependencyItem { DependencyItemKind kind; address value; address arguments; };
extern "C" void collect_residency_dependencies(address names,address cursor,
    usize residency_offset,usize elements_offset,
    cfn<DependencyItem,address> next,
    cfn<void,address,address> insert,
    cfn<u32,address> maximum,
    cfn<void,address,DependencyList,address> walk) on cpu
    requires nonzero(next) requires nonzero(insert)
    requires nonzero(maximum) requires nonzero(walk);

struct ResidencyContractWork { NameBytes name; address provider; };
enum ResidencyContractState:u32 { End=0; Known=1; Loaded=2; Failed=3; };
struct ResidencyContractStep { ResidencyContractState state; ResidencyContractWork work; };
struct ResidencyContractHost {
    cfn<ResidencyContractWork,address> root;
    cfn<void,address,ResidencyContractWork> begin;
    cfn<ResidencyContractStep,address,address> next;
    cfn<address,address,u64> reserve;
};
extern "C" void walk_residency_contracts(address context,ResidencyContractHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.begin)
    requires nonzero(host.next);

enum ChoiceAction:u32 { Absent=0; Yes=1; No=2; Join=3; Select=4; };
enum JoinAction:u32 { Keep=0; Copy=1; Clear=2; Extend=3; Select=4; };
struct ChoicePlan { ChoiceAction action; u64 yes_depth; u64 no_depth; u32 split_yes; u32 split_no; };
struct JoinPlan { JoinAction action; u32 split_left; address condition; address right_yes; address right_no; };
extern "C" ChoicePlan choose_residency(address when,address yes,address no,
    cfn<ResidencyBranch,address> selected,cfn<u32,address,address> equal,cfn<u32,address> possible) on cpu
    requires nonzero(selected) requires nonzero(equal) requires nonzero(possible);
extern "C" JoinPlan join_residency(address left,address right,
    cfn<u32,address,address> equal,cfn<u32,address> possible,cfn<u32,address> empty) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty);

struct QueryValuePath { address value; address path; };
extern "C" void collect_query_value_key(address context,QueryValuePath visit,
    cfn<void,address,address,address> collect) on cpu
    requires nonzero(collect);

enum KeyOriginProjection:u32 { Concrete=0; Output=1; Input=2; };
extern "C" void collect_query_origin_keys(address context,address cursor,address wanted,
    cfn<address,address> next,cfn<u32,address,address> matches,
    cfn<void,address,KeyOriginProjection,address> append) on cpu
    requires nonzero(next) requires nonzero(matches) requires nonzero(append);

struct ResidencyPrefix { address residency; u64 fields; };
extern "C" ResidencyPrefix find_residency_prefix(address context,u64 fields,cfn<address,address,u64> lookup) on cpu
    requires nonzero(lookup);

enum AvailabilityKind:u32 { Aggregate=0; Variant=1; };
struct AvailabilityNode { AvailabilityKind kind; u64 fields; };

enum PathPart:u32 { Elements=0; Field=1; };
enum EmptyElements:u32 { Skip=0; Record=1; };
struct ResourcePathHost {
    cfn<void,address,address> dataset;
    cfn<u32,address> maximum;
    cfn<AvailabilityNode,address> owned;
    cfn<address,address,u64> field;
    cfn<void,address,PathPart,u64,address> edge;
};
extern "C" void walk_resource_paths(address context,address value,u32 is_owned,usize elements_offset,
    EmptyElements empty,ResourcePathHost host) on cpu
    requires nonzero(host.dataset) requires nonzero(host.maximum)
    requires nonzero(host.owned) requires nonzero(host.field) requires nonzero(host.edge);

struct OutputAvailabilityHost {
    cfn<AvailabilityNode,address> owned;
    cfn<u32,address,address> present;
    cfn<u32,address> maximum;
    cfn<address,address,u64> field;
    cfn<void,address,u64> discard;
};
extern "C" u32 resolve_output_availability(address source,address value,usize elements_offset,
    OutputAvailabilityHost host) on cpu
    requires nonzero(host.owned) requires nonzero(host.present)
    requires nonzero(host.maximum) requires nonzero(host.field) requires nonzero(host.discard);

struct ResidencyBinding { address arguments; address result; u32 materialize; };
extern "C" u32 bind_residency(ResidencyBinding visit,address value,
    cfn<u32,ResidencyBinding,ResidencyBranch> choice,
    cfn<u32,ResidencyBinding,address> origins) on cpu
    requires nonzero(choice) requires nonzero(origins);
extern "C" u32 bind_residency_origins(ResidencyBinding visit,address iterator,u64 count,
    cfn<address,address> next,cfn<void,address> unknown,
    cfn<u32,ResidencyBinding,address> input,
    cfn<void,ResidencyBinding,address> output,
    cfn<void,address,address> concrete) on cpu
    requires nonzero(next) requires nonzero(unknown)
    requires nonzero(input) requires nonzero(output) requires nonzero(concrete);

enum RequirementAdmission:u32 { Inactive=0; Accept=1; Conflict=2; };
struct RequirementGroup { u32 present; ResidencyTarget target; };
extern "C" RequirementAdmission admit_residency_requirement(address path, ResidencyTarget target, address cursor,
    cfn<u32,address> possible,
    cfn<RequirementGroup,address> next_group,
    cfn<address,address> next_condition,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(next_group)
    requires nonzero(next_condition) requires nonzero(overlaps);

extern "C" void check_loop_residency(address context, address uses, usize count, usize stride, usize payload_offset,
    cfn<void,address> begin,
    cfn<u32,address,address> collect,
    cfn<u32,address,address> compare) on cpu
    requires nonzero(begin) requires nonzero(collect) requires nonzero(compare);
struct LoopRefineOrigin { u32 present; address requirements; };
struct ResourceOutputSource { address model; address ty; };
struct ResourceOutputElement { address model; address ty; };
struct BorrowResourceKey { usize root; address path; };
struct BorrowResourceFields { address fields; usize count; };
enum BorrowModelOutputKind:u32 { Value=0; Resource=1; Element=2; };
enum BorrowOutputKind:u32 { Returned=0; Written=1; };
struct BorrowModelValueKey { BorrowModelOutputKind kind; usize component; };
struct BorrowModelResourceKey { BorrowModelOutputKind kind; BorrowResourceKey resource; };
struct BorrowModelElementKey { BorrowModelOutputKind kind; BorrowResourceKey resource; usize component; };
struct BorrowReturnedOutputStorage { BorrowOutputKind kind; BorrowModelElementKey model; };
struct BorrowWrittenOutputStorage { BorrowOutputKind kind; usize parameter; BorrowModelElementKey model; };
struct BorrowCallOutputStorage { usize call; BorrowWrittenOutputStorage output; };

extern "C" address own_resource_output_path(address tail,usize depth) on cpu;
extern "C" void retain_resource_output_path(address path) on cpu;
extern "C" void release_resource_output_path(address path) on cpu;
extern "C" usize resource_output_depth(address path) on cpu;
extern "C" BorrowResourceFields resource_output_fields(address path,usize index) on cpu;
extern "C" i32 compare_resource_output_key(address left,address right) on cpu;
extern "C" i32 compare_borrow_model_output(address left,address right) on cpu;
extern "C" i32 compare_borrow_output(address left,address right) on cpu;
extern "C" i32 compare_borrow_call_result(address left,address right) on cpu;
extern "C" void clone_borrow_call_result(address source,address output) on cpu;
extern "C" void move_borrow_call_result(address source,address output) on cpu;
extern "C" void release_borrow_call_result(address owner) on cpu;

struct ResourceOutputHost {
    TypeHost types;
    cfn<address,address,address,usize> select;
    cfn<ResourceOutputElement,address> element;
    cfn<u32,address> nonempty;
    cfn<void,address,usize,address,usize,address,address> emit;
};
// The last path segment and its parents are borrowed only during emit.
// With borrow=0, exclusive callers can update metadata in the selected slot in place.
// Types and slots remain at their original addresses throughout the traversal.
extern "C" void visit_return_resources(ResourceOutputSource source, u32 borrow, address context,
    ResourceOutputHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.select) requires nonzero(host.element)
    requires nonzero(host.nonempty) requires nonzero(host.emit);

struct ResidencyGuard { address condition; address target; };
extern "C" u32 check_residency_query_guards(address context,address cursor,ResidencyGuard first,
    cfn<ResidencyGuard,address> next,cfn<u32,address,ResidencyGuard> check) on cpu
    requires nonzero(next) requires nonzero(check);
extern "C" void refine_loop_residency(address required,address value,
    cfn<void,address,address,ResidencyBranch> branch,
    cfn<void,address,address,address> origins) on cpu
    requires nonzero(branch) requires nonzero(origins);
extern "C" void refine_loop_origins(address context,address result,
    cfn<LoopRefineOrigin,address> next,
    cfn<void,address> empty,
    cfn<void,address,address> apply,
    cfn<void,address> merge) on cpu
    requires nonzero(next) requires nonzero(empty) requires nonzero(apply) requires nonzero(merge);
extern "C" void refine_loop_guards(address value,address cursor,
    cfn<ResidencyGuard,address> next,
    cfn<void,address,ResidencyGuard> select) on cpu
    requires nonzero(next) requires nonzero(select);
