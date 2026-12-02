module bootstrap.branch_refinement;
import bootstrap.condition_graph;
import bootstrap.fact_key;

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

struct ProofColumnSpan { address records; usize width; };
struct ProofScalarRows { address records; usize stride; };
enum SparseProofColumn:u32 { Ranges=0; Nonzero=1; Domains=2; };
struct SparseProofColumns {
    address owner;
    ProofColumnSpan ranges;
    ProofColumnSpan nonzero;
    ProofColumnSpan domains;
    address conditions;
};
address sparse_proof_domain(address columns,usize component) on cpu;
u32 sparse_proof_scalar(ProofScalarRows rows,usize component) on cpu;
extern "C" void bind_sparse_proof_domain(address columns,usize component,address domain,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow);
extern "C" void refine_sparse_proof_fact(address columns,usize component,u32 scalar,FactView fact,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow);

enum BranchProofMode:u32 { Existing=0; Registers=1; Length=2; };
struct BranchProofInput {
    address origins;
    address registers;
    usize width;
    BranchProofMode mode;
    ProofScalarRows scalars;
};
extern "C" void refine_branch_proof(BranchProofInput input,BranchSolution solution,address columns,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow);

struct BranchIndexRange { u32 lower; u32 upper; };
extern "C" BranchIndexRange refine_branch_position(BranchSolution solution, usize register,
    BranchIndexRange prior) on cpu;

struct ProofDomainColumns { address range; address nonzero; address domains; };
void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu;
extern "C" ProofDomainView describe_proof_domain(address domain) on cpu;
extern "C" void restrict_proof_range(address range,u64 lower,u64 upper) on cpu;
extern "C" void bound_proof_range(address range,u64 limit) on cpu;
extern "C" void extend_numeric_proof_domains(address destination,address source) on cpu;
