module bootstrap.ownership_path;
import bootstrap.names;
import bootstrap.ownership_position;
import codec.type_layout;

extern "C" u32 ownership_kind(address value) on cpu;
extern "C" u32 ownership(u32 kind,u32 truth) on cpu;
extern "C" u32 possible(u32 truth) on cpu;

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
