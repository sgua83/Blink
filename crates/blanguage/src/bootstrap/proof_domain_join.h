module bootstrap.proof_domain_join;

struct ProofDomainOperand {
    address domains;
    address origins;
    usize origin_count;
    address ranges;
    usize range_count;
};

struct NumericProofOutput {
    address origins;
    address domains;
    address ranges;
    address nonzero;
};
struct NumericProofInput {
    address origins;
    address domains;
    usize domain_count;
    address ranges;
    usize range_count;
    address nonzero;
    usize nonzero_count;
};
extern "C" void join_numeric_proof(NumericProofOutput output,NumericProofInput input,usize width) on cpu;

struct LoopProofRetention { u32 lower; u32 upper; u32 nonzero; };

extern "C" u32 retain_loop_proof(address ranges,address domains,address entry_origins,
    address entry_domains,address entry_ranges,LoopProofRetention retention) on cpu;
extern "C" void proof_join_numeric(address left, address right, usize width) on cpu;
extern "C" void proof_retain_loop_bounds(address proof, address entry, usize component, u32 lower, u32 upper) on cpu;
