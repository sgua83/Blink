module bootstrap.relation_minimize;
import bootstrap.compiled_relation;

struct MinPartKey {
    u64 tag;
    address first_clause;
    address second_clause;
};

struct RelationMinimizeHost {
    cfn<u32,address,usize> variable;
    cfn<MinPartKey,address,u32,usize,usize> part_key;
    cfn<i32,address,u32,usize,usize,usize,usize> compare;
    cfn<void,address,address,usize> remap_inputs;
};

extern "C" usize minimize_relation(address graph, address destination, WalkLimits limits, usize root,
    address bindings, RelationSource source, RelationOutput output, RelationMinimizeHost host) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge) requires nonzero(output.frame)
    requires nonzero(output.write) requires nonzero(output.field)
    requires nonzero(host.variable) requires nonzero(host.part_key)
    requires nonzero(host.compare) requires nonzero(host.remap_inputs);
