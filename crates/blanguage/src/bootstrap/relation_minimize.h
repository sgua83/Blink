module bootstrap.relation_minimize;
import bootstrap.compiled_relation;

struct MinLayout {
    WalkSlice nodes;
    usize node_stride;
    usize node_seeds;
    usize edge_stride;
    usize edge_op;
    usize edge_when;
    usize write_stride;
    usize write_when;
};

struct RelationMinimizeHost {
    cfn<u32,address,usize> variable;
    cfn<i32,address,u32,usize,usize,usize,usize> compare;
    cfn<void,address,address,usize> remap_inputs;
};

extern "C" usize minimize_relation(address graph, address destination, WalkLimits limits, usize root,
    address bindings, MinLayout layout, RelationSource source, RelationOutput output, RelationMinimizeHost host) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge) requires nonzero(output.frame)
    requires nonzero(output.write) requires nonzero(output.field)
    requires nonzero(host.variable) requires nonzero(host.compare) requires nonzero(host.remap_inputs);
