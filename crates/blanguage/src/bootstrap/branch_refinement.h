module bootstrap.branch_refinement;
import bootstrap.sparse_proof_columns;

struct BranchSolution { address facts; address roots; };

enum BranchProofMode:u32 { Existing=0; Registers=1; Length=2; };
struct BranchProofInput {
    address registers;
    usize width;
    BranchProofMode mode;
    ProofScalarRows scalars;
};
extern "C" void refine_branch_proof(BranchProofInput input,BranchSolution solution,address proof) on cpu;

struct BranchIndexRange { u32 lower; u32 upper; };
struct BranchTarget {
    address proof;
    address scalars;
    usize scalar_stride;
    address registers;
    usize width;
    BranchProofMode mode;
    u32 eligible;
    usize position_register;
    address position_range;
};
extern "C" void refine_branch_targets(
    address path, address environment, address cache,
    address targets, usize target_count
) on cpu;

struct AliasCondition { address no; address yes; };
extern "C" void condition_with_aliases(address cache, address condition, address aliases, address output) on cpu;
