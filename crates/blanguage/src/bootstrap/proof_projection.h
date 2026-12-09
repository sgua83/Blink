module bootstrap.proof_projection;
import bootstrap.fact_key;
import bootstrap.proof_columns;

struct ProofFactSpan { address data; usize count; };
enum ProofFactsMode:u32 { Proof=0; Value=1; Identity=2; Output=3; };
struct ProofFactCases { address no; address yes; };
struct ProofFactsInput {
    address scalar;
    address primary;
    ProofFactSpan origins;
    ProofFactSpan ranges;
    address domains;
    address bindings;
    ProofFactCases cases;
    u64 bits;
    ProofFactsMode mode;
    u32 nonzero;
    u32 constant;
    u32 numeric_only;
};
void append_proof_fact(address facts,FactView value) on cpu;
extern "C" void proof_facts(address facts,ProofFactsInput input) on cpu;

struct ProofFactFields {
    ProofFactSpan origins;
    ProofFactSpan ranges;
    address domains;
    u32 nonzero;
};
ProofFactFields proof_fact_fields(ProofRecordColumns record,usize component) on cpu;
