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
    cfn<ResidencyInputPart,address> kind;
};
extern "C" usize residency_input_depth(ResidencyInputPath path) on cpu requires nonzero(path.kind);
extern "C" usize project_residency_input(ResidencyInputPath path, ResidencyInputMode mode, usize base,
    address output, cfn<void,address,usize,address,ResidencyInputWrite,usize> emit) on cpu
    requires nonzero(path.kind) requires nonzero(emit);
extern "C" void select_residency_input(ResidencyInputPath path, address output,
    cfn<void,address,address,usize> emit) on cpu requires nonzero(path.kind) requires nonzero(emit);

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
    cfn<ResidencyBranch,address> selected;
    cfn<u32,address,ResidencyPair> project;
    cfn<u32,address,ResidencyPair,address,u32> branch;
    cfn<u32,address,ResidencyPair> leaf;
};
extern "C" u32 compare_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.selected)
    requires nonzero(host.project)
    requires nonzero(host.leaf);
extern "C" u32 compare_projected_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.equivalent)
    requires nonzero(host.selected)
    requires nonzero(host.branch)
    requires nonzero(host.leaf);

enum ResidencyCheckMode:u32 { Known=0; Require=1; Query=2; };
struct ResidencyVisit {
    address value;
    address path;
    address wanted;
    u32 target;
    ResidencyCheckMode mode;
    u32 deferred;
};
struct ResidencyVisitResult { u32 accepted; u32 deferred; };
struct ResidencyCheckNode { ResidencyBranch branch; address origins; };
enum ResidencyOriginKind:u32 { End=0; Cpu=1; Gpu=2; Input=3; Output=4; };
struct ResidencyOriginItem { ResidencyOriginKind kind; address value; };
struct ResidencyCheckHost {
    cfn<u32,address> possible;
    cfn<ResidencyCheckNode,address> inspect;
    cfn<ResidencyVisitResult,address,ResidencyVisit,address,u32> branch;
    cfn<ResidencyVisitResult,address,ResidencyVisit,address> origins;
};
struct ResidencyOriginsHost {
    cfn<ResidencyOriginItem,address> next;
    cfn<u32,address> overlaps;
    cfn<u32,address,address> same_input;
    cfn<u32,address,address,u32,address> insert;
};
extern "C" ResidencyVisitResult check_residency(address context,ResidencyVisit visit,ResidencyCheckHost host) on cpu
    requires nonzero(host.possible) requires nonzero(host.inspect)
    requires nonzero(host.branch) requires nonzero(host.origins);
extern "C" ResidencyVisitResult check_residency_origins(address context,ResidencyVisit visit,address iterator,ResidencyOriginsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.overlaps)
    requires nonzero(host.same_input) requires nonzero(host.insert);

struct ArgumentDescendant { u64 fields; u32 bound; };
struct ArgumentBindingHost {
    cfn<void,address> bind_root;
    cfn<ArgumentDescendant,address> next_descendant;
    cfn<u32,address,u64> declared_at;
    cfn<void,address> bind_child;
};
extern "C" void bind_argument(address context,u64 prefix,ArgumentBindingHost host) on cpu
    requires nonzero(host.bind_root)
    requires nonzero(host.next_descendant)
    requires nonzero(host.declared_at)
    requires nonzero(host.bind_child);

struct ResidencyQueryHost {
    cfn<u32,address> consume;
    cfn<address,address> next_child;
    cfn<u32,address> leave;
    cfn<u32,address,address> project;
};
struct ResidencyQueryChildHost {
    cfn<u32,address> possible;
    cfn<u32,address,address,address> enter;
    cfn<void,address> release;
};
extern "C" void traverse_residency_query(address context,ResidencyQueryHost host) on cpu
    requires nonzero(host.consume) requires nonzero(host.next_child)
    requires nonzero(host.leave) requires nonzero(host.project);
extern "C" u32 enter_residency_query_child(address context,address child,address path,ResidencyQueryChildHost host) on cpu
    requires nonzero(host.possible) requires nonzero(host.enter) requires nonzero(host.release);

enum ResidencyUseKind:u32 { End=0; At=1; Same=2; };
struct ResidencyUseRow { ResidencyUseKind kind; address original; address first; address second; address path; address target; };
struct ResidencyInferenceHost {
    cfn<ResidencyUseRow,address> next;
    cfn<u32,address,address,address,u32> evaluate;
    cfn<u32,address,address,address> require_at;
    cfn<u32,address,address> require_same;
};
extern "C" address infer_residency_uses(address context,ResidencyInferenceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.evaluate)
    requires nonzero(host.require_at) requires nonzero(host.require_same);

struct SourceVisit { address value; address path; address result; };
struct ResidencySourceHost {
    cfn<u32,address> possible;
    cfn<ResidencyBranch,address> selected;
    cfn<u32,address,address> truth;
    cfn<u32,address,SourceVisit,address,u32> under;
    cfn<void,address,SourceVisit,ResidencyBranch> both;
    cfn<u32,address,SourceVisit> origins;
};
extern "C" u32 resolve_residency_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.selected)
    requires nonzero(host.truth)
    requires nonzero(host.under)
    requires nonzero(host.both)
    requires nonzero(host.origins);
extern "C" u32 resolve_viable_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.selected)
    requires nonzero(host.truth)
    requires nonzero(host.under)
    requires nonzero(host.both)
    requires nonzero(host.origins);

enum ResourceOriginKind:u32 { End=0; Concrete=1; Output=2; };
struct ResourceOrigin { ResourceOriginKind kind; address value; };
struct ResourceOriginHost {
    cfn<ResourceOrigin,address> next;
    cfn<void,address,address> append;
    cfn<u32,address,address> output;
};
extern "C" u32 resolve_resource_origins(address cursor,u32 collect,ResourceOriginHost host) on cpu
    requires nonzero(host.next)
    requires nonzero(host.append)
    requires nonzero(host.output);

enum DependencyItemKind:u32 { End=0; Reference=1; Model=2; Residency=3; Concrete=4; };
enum DependencyList:u32 { Arguments=0; Origins=1; Payloads=2; };
struct DependencyItem { DependencyItemKind kind; address value; address arguments; };
struct ReturnedResidency { address residency; address elements; address payloads; u64 maximum; };
struct DependencyHost {
    cfn<DependencyItem,address> next;
    cfn<void,address,address> insert;
    cfn<ReturnedResidency,address> model;
    cfn<ResidencyCheckNode,address> residency;
    cfn<void,address,DependencyList,address> walk;
};
extern "C" void collect_residency_dependencies(address names,address cursor,DependencyHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.insert)
    requires nonzero(host.model) requires nonzero(host.residency)
    requires nonzero(host.walk);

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
struct ChoiceFacts { u32 impossible; u32 literal; u32 unconstrained; };
struct ResidencyAlgebraHost {
    cfn<ResidencyCheckNode,address> inspect;
    cfn<u32,address,address> equal;
    cfn<u32,address,address> condition_equal;
    cfn<i32,address,address> order;
    cfn<ChoiceFacts,address> facts;
    cfn<u32,address> exclusive;
    cfn<u32,address> empty;
};
extern "C" ChoicePlan choose_residency(address when,address yes,address no,ResidencyAlgebraHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal)
    requires nonzero(host.condition_equal) requires nonzero(host.order) requires nonzero(host.facts) requires nonzero(host.exclusive);
extern "C" JoinPlan join_residency(address left,address right,ResidencyAlgebraHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal)
    requires nonzero(host.condition_equal) requires nonzero(host.order) requires nonzero(host.exclusive) requires nonzero(host.empty);

struct QueryValuePath { address value; address path; };
struct QueryValueKeyHost {
    cfn<ResidencyCheckNode,address> inspect;
    cfn<void,address,QueryValuePath,address,u32> branch;
    cfn<void,address,address,address> collect;
};
extern "C" void collect_query_value_key(address context,QueryValuePath visit,QueryValueKeyHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.branch) requires nonzero(host.collect);

enum KeyOriginProjection:u32 { Concrete=0; Output=1; Input=2; };
struct QueryOriginKeyHost {
    cfn<ResidencyOriginItem,address> next;
    cfn<u32,address,address> matches;
    cfn<void,address,KeyOriginProjection,address> append;
};
extern "C" void collect_query_origin_keys(address context,address cursor,address wanted,QueryOriginKeyHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.matches) requires nonzero(host.append);

struct ResidencyPrefix { address residency; u64 fields; };
extern "C" ResidencyPrefix find_residency_prefix(address context,u64 fields,cfn<address,address,u64> lookup) on cpu
    requires nonzero(lookup);

enum AvailabilityKind:u32 { Value=0; Dataset=1; Aggregate=2; Variant=3; };
struct AvailabilityNode { AvailabilityKind kind; address model; u64 fields; };

enum PathPart:u32 { Elements=0; Field=1; };
enum EmptyElements:u32 { Skip=0; Record=1; };
struct ResourcePathHost {
    cfn<void,address,address> dataset;
    cfn<u32,address> maximum;
    cfn<address,address> element;
    cfn<address,address,u64> field;
    cfn<void,address,PathPart,u64,address> edge;
};
extern "C" void walk_resource_paths(address context,AvailabilityNode node,EmptyElements empty,ResourcePathHost host) on cpu
    requires nonzero(host.dataset) requires nonzero(host.maximum)
    requires nonzero(host.element) requires nonzero(host.field) requires nonzero(host.edge);

struct OutputAvailabilityHost {
    cfn<AvailabilityNode,address> inspect;
    cfn<u32,address,address> present;
    cfn<u32,address> maximum;
    cfn<address,address> element;
    cfn<address,address,u64> field;
    cfn<void,address,u64> discard;
};
extern "C" u32 resolve_output_availability(address source,address value,OutputAvailabilityHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.present)
    requires nonzero(host.maximum) requires nonzero(host.element)
    requires nonzero(host.field) requires nonzero(host.discard);

struct ResidencyBinding { address arguments; address result; u32 materialize; };
struct ResidencyBindingHost {
    cfn<ResidencyCheckNode,address> inspect;
    cfn<u32,ResidencyBinding,ResidencyBranch> choice;
    cfn<u32,ResidencyBinding,address> origins;
};
struct ResidencyBindingOriginsHost {
    cfn<ResidencyOriginItem,address> next;
    cfn<u32,address> bound;
    cfn<void,address> unknown;
    cfn<u32,ResidencyBinding,address> input;
    cfn<void,ResidencyBinding,address> output;
    cfn<void,address,address> concrete;
};
extern "C" u32 bind_residency(ResidencyBinding visit,address value,ResidencyBindingHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.choice) requires nonzero(host.origins);
extern "C" u32 bind_residency_origins(ResidencyBinding visit,address iterator,u64 count,ResidencyBindingOriginsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.bound) requires nonzero(host.unknown)
    requires nonzero(host.input) requires nonzero(host.output) requires nonzero(host.concrete);

enum RequirementAdmission:u32 { Inactive=0; Accept=1; Conflict=2; };
struct RequirementGroup { u32 present; u32 target; };
struct RequirementAdmissionHost {
    cfn<u32,address> possible;
    cfn<RequirementGroup,address> next_group;
    cfn<address,address> next_condition;
    cfn<u32,address,address> overlaps;
};
extern "C" RequirementAdmission admit_residency_requirement(address path, u32 target, address cursor,
    RequirementAdmissionHost host) on cpu requires nonzero(host.possible) requires nonzero(host.next_group)
    requires nonzero(host.next_condition) requires nonzero(host.overlaps);

struct LoopCheckHost {
    cfn<address,address> next;
    cfn<void,address> begin;
    cfn<u32,address,address> collect;
    cfn<void,address> rewind;
    cfn<u32,address,address> compare;
};
extern "C" void check_loop_residency(address context, LoopCheckHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.begin) requires nonzero(host.collect)
    requires nonzero(host.rewind) requires nonzero(host.compare);

struct LoopRefineNode { address condition; address yes; address no; address origins; };
struct LoopRefineHost {
    cfn<LoopRefineNode,address> inspect;
    cfn<void,address,address,LoopRefineNode> branch;
    cfn<void,address,address,address> origins;
};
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

struct LoopRefineOriginsHost {
    cfn<LoopRefineOrigin,address> next;
    cfn<void,address> empty;
    cfn<void,address,address> apply;
    cfn<void,address> merge;
};
struct ResidencyGuard { address condition; address target; };
struct LoopRefineGuardsHost {
    cfn<ResidencyGuard,address> next;
    cfn<void,address,ResidencyGuard> select;
};
struct ResidencyQueryGuardsHost {
    cfn<ResidencyGuard,address> next;
    cfn<u32,address,ResidencyGuard> check;
};
extern "C" u32 check_residency_query_guards(address context,address cursor,ResidencyGuard first,ResidencyQueryGuardsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.check);
extern "C" void refine_loop_residency(address required,address value,LoopRefineHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.branch) requires nonzero(host.origins);
extern "C" void refine_loop_origins(address context,LoopRefineOriginsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.empty) requires nonzero(host.apply) requires nonzero(host.merge);
extern "C" void refine_loop_guards(address value,address cursor,LoopRefineGuardsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.select);
