module bootstrap.branch_refinement;
import bootstrap.condition_graph;

enum BranchBindingKind:u32 { End=0; Skip=1; Typed=2; Eligible=3; };
struct BranchBinding { BranchBindingKind kind; address ty; usize count; };
struct BranchSolution { address facts; address roots; };
struct BranchInputs { address bindings; address path; address environment; address solution; };
struct BranchBindingHost {
    cfn<BranchBinding,address> next;
    cfn<u32,address,usize> scalar;
    cfn<BranchSolution,address,address,address> solve;
    cfn<void,address,address> publish;
    cfn<void,address,BranchSolution> apply;
};
extern "C" void refine_branch_bindings(BranchInputs input, BranchBindingHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.scalar) requires nonzero(host.solve)
    requires nonzero(host.publish) requires nonzero(host.apply);

enum BranchProofMode:u32 { Existing=0; Registers=1; Length=2; };
struct BranchProofInput {
    address context;
    address origins;
    address registers;
    usize width;
    BranchProofMode mode;
};
struct BranchProofComponent { address context; u32 scalar; };
extern "C" void refine_branch_proof(BranchProofInput input, BranchSolution solution,
    cfn<BranchProofComponent,address,usize> prepare, ProofRefinementHost host) on cpu
    requires nonzero(prepare) requires nonzero(host.domains.describe) requires nonzero(host.domains.nonzero)
    requires nonzero(host.domains.bounded) requires nonzero(host.domains.retain)
    requires nonzero(host.deny) requires nonzero(host.range);

struct BranchIndexRange { u32 lower; u32 upper; };
extern "C" BranchIndexRange refine_branch_position(BranchSolution solution, usize register,
    BranchIndexRange prior) on cpu;

struct ProofDomainColumns { address range; address nonzero; address domains; };
void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu;
extern "C" ProofDomainView describe_proof_domain(address domain) on cpu;
extern "C" void restrict_proof_range(address range,u64 lower,u64 upper) on cpu;
extern "C" void bound_proof_range(address range,u64 limit) on cpu;
extern "C" void extend_numeric_proof_domains(address destination,address source) on cpu;
