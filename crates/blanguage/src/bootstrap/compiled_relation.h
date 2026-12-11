module bootstrap.compiled_relation;
import bootstrap.relation_graph;

struct Input {
    address rows;
    address dependencies;
    usize count;
};

struct Workspace {
    address states;
    address users;
    address ready;
};

struct EvaluationPlan {
    Input graph;
    Workspace work;
    address schedule_flags;
    address inputs;
    usize ordinary;
    address values;
    usize stride;
    usize value_count;
};

struct RelationSelection {
    WalkSlice nodes;
    WalkSlice frames;
    usize root;
    WalkSlice node_indices;
    address frame_indices;
};

struct ResidualPlan {
    WalkSlice node_actions;
    WalkSlice writes;
    WalkSlice fields;
};

extern "C" u32 relation_store_has_read_feedback(address store, usize root,
    cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn);
extern "C" RelationSelection relation_store_reachable(address store, usize root,
    cfn<WalkEdge,address,usize> edge_fn, u32 with_frames) on cpu requires nonzero(edge_fn);
extern "C" void release_reachable(RelationSelection selection) on cpu;
extern "C" usize compact_index(RelationSelection selection, usize id) on cpu;

extern "C" EvaluationPlan relation_store_prepare_plan(address store, usize root, usize stride,
    cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn);
extern "C" void release_relation_plan(EvaluationPlan plan, cfn<void,address> release) on cpu
    requires nonzero(release);
extern "C" usize count_acyclic(Input input, Workspace work) on cpu;
extern "C" u32 relation_store_validate(address store, usize stride, u32 invalid_variable,
    cfn<WalkEdge,address,usize> edge_fn, cfn<void,address> release) on cpu
    requires nonzero(edge_fn) requires nonzero(release);

extern "C" void relation_store_prune_identity_feedback(address store, RelationLayout layout,
    cfn<void,address> drop_edge) on cpu requires nonzero(drop_edge);
address plan_value_slot(address plan_ptr, usize id) on cpu;

struct RoundEdges { address before; address after; usize stride; usize condition; };
struct PathCollection { WalkSlice pairs; u32 matched; };
extern "C" PathCollection collect_relation_paths(WalkSlice edges,
    cfn<u32,address,address> same_source) on cpu requires nonzero(same_source);
extern "C" void drop_relation_paths(WalkSlice pairs) on cpu;

extern "C" void solve_relation(address context, EvaluationPlan plan, usize source_stride, usize source_condition,
    cfn<void,address,usize,u32,address> evaluate, cfn<void,address,usize,usize,usize> observe,
    cfn<u32,address,address> same_source, cfn<u32,address,address> equivalent_path,
    cfn<void,address> release) on cpu
    requires nonzero(evaluate) requires nonzero(observe) requires nonzero(same_source)
    requires nonzero(equivalent_path) requires nonzero(release);

ResidualPlan relation_store_plan_project_return(address store, address context,
    address schedule_flags, cfn<WalkEdge,address,usize> edge_fn, cfn<u32,address,usize> keep) on cpu
    requires nonzero(edge_fn) requires nonzero(keep);
void drop_residual_plan(ResidualPlan plan) on cpu;

extern "C" usize relation_store_select(address view, address dst_store, usize root,
    RelationLayout layout, address bindings, u32 transform_when,
    u32 copy_inputs, RelationSelectOps ops) on cpu
    requires nonzero(ops.edge) requires nonzero(ops.copy_seed) requires nonzero(ops.copy_edge)
    requires nonzero(ops.map_when);
extern "C" usize relation_store_project(address src_store, address dst_store, usize root,
    u32 op_tag, address edge_ptr, RelationLayout layout, address bindings,
    cfn<u32,address,address> same_edge, RelationSelectOps ops, inout u32 reused) on cpu
    requires nonzero(same_edge) requires nonzero(ops.edge) requires nonzero(ops.copy_seed)
    requires nonzero(ops.copy_edge) requires nonzero(ops.map_when);
extern "C" usize relation_store_import(address src_store, address dst_store, usize root,
    usize prefix, RelationLayout layout, address builder, address entry,
    RelationImportOps ops) on cpu
    requires nonzero(ops.edge) requires nonzero(ops.init_seed) requires nonzero(ops.fill_seed)
    requires nonzero(ops.copy_edge);
