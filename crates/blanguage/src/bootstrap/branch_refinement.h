module bootstrap.branch_refinement;
import bootstrap.sparse_proof_columns;

enum BranchBindingKind:u32 { End=0; Skip=1; Typed=2; Eligible=3; };
struct BranchBinding { BranchBindingKind kind; address ty; usize count; };
struct BranchSolution { address facts; address roots; };
struct BranchInputs { address bindings; address path; address environment; address cache; };
struct BranchBindingHost {
    cfn<BranchBinding,address> next;
    cfn<u32,address,usize> scalar;
    cfn<void,address,BranchSolution> apply;
};
extern "C" void refine_branch_bindings(BranchInputs input, BranchBindingHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.scalar) requires nonzero(host.apply);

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
