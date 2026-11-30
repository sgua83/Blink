module bootstrap.proof_domain_join;

struct ProofDomainOperand {
    address domains;
    address origins;
    usize origin_count;
    address ranges;
    usize range_count;
};

extern "C" u32 join_proof_domain_sets(address output,ProofDomainOperand left,ProofDomainOperand right) on cpu;

struct LoopProofRetention { u32 lower; u32 upper; u32 nonzero; };

extern "C" u32 retain_loop_proof(address ranges,address domains,ProofDomainOperand entry,
    address current,usize count,LoopProofRetention retention) on cpu;
