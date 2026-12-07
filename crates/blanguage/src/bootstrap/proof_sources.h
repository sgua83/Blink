module bootstrap.proof_sources;
import bootstrap.proof_projection;
import bootstrap.proof_columns;
import bootstrap.value_proof_capture;

struct ProofFactFields {
    ProofFactSpan origins;
    ProofFactSpan ranges;
    address domains;
    u32 nonzero;
};
ProofFactFields proof_fact_fields(ProofRecordColumns record,usize component) on cpu;

struct ProofFactSource {
    ValueProofSource value;
    usize first;
    usize count;
    address primary;
    ProofFactsMode mode;
    u32 numeric_only;
};

extern "C" void project_fact_source(address facts,ProofFactSource source) on cpu;
