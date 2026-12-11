module bootstrap.relation_minimize;
import bootstrap.compiled_relation;
import bootstrap.relation_graph;

struct RelationMinimizeHost {
    cfn<WalkEdge,address,usize> edge;
    cfn<i32,address,u32,usize,usize,usize,usize> compare;
    cfn<void,address,address> copy_seed;
    cfn<void,address,address,usize,usize,CaptureRemap> copy_edge;
    cfn<void,address,address,usize,usize> remap_inputs;
};

extern "C" usize minimize_relation(address src_store, address dst_store, address inputs_ctx,
    usize root, RelationLayout layout, RelationMinimizeHost host) on cpu
    requires nonzero(host.edge) requires nonzero(host.compare)
    requires nonzero(host.copy_seed) requires nonzero(host.copy_edge)
    requires nonzero(host.remap_inputs);
