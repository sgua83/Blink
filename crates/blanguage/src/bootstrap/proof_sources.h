module bootstrap.proof_sources;
import bootstrap.proof_projection;
import bootstrap.value_proof_capture;

struct ProofFactSource {
    ValueProofSource value;
    usize first;
    usize count;
    address primary;
    ProofFactsMode mode;
    u32 numeric_only;
};

extern "C" void project_fact_source(address facts,ProofFactSource source) on cpu;
extern "C" void proof_project_facts(
    address facts,
    ValueProofSource source,
    usize first,
    usize count,
    address primary,
    u32 mode,
    u32 numeric_only
) on cpu;
