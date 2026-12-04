module bootstrap.proof_sources;
import bootstrap.proof_projection;

extern "C" void project_fact_sources(address context,address facts,FactProjectionSource source) on cpu
    requires nonzero(source.next) requires nonzero(source.component) {
    usize width = source.next(context);
    while (width != 0u64) {
        usize component = 0u64;
        while (component < width) {
            proof_facts(facts,source.component(context,component));
            component += 1u64;
        }
        width = source.next(context);
    }
}
