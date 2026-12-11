module bootstrap.relation_residual;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;

extern "C" ResidualStore relation_residual_build(address store, address plan_ptr,
    address host_ptr) on cpu;
