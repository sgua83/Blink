module bootstrap.proof_sources;
import bootstrap.proof_projection;

struct FactProjectionSource {
    cfn<usize,address> next;
    cfn<ProofFactsInput,address,usize> component;
};
extern "C" void project_fact_sources(address context,address facts,FactProjectionSource source) on cpu
    requires nonzero(source.next) requires nonzero(source.component);
