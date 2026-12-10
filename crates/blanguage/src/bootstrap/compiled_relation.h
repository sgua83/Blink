module bootstrap.compiled_relation;

struct GraphOrderOperand {
    address graph;
    usize nodes;
    usize frames;
};

enum GraphOrderPart : u32 { Node = 0; Variables = 1; Frame = 2; Inputs = 3; };
enum GraphOrderMode : u32 { Full = 0; Prefix = 1; };

extern "C" i32 compare_graph(GraphOrderOperand left, GraphOrderOperand right, GraphOrderMode mode,
    cfn<i32,address,address,GraphOrderPart,usize> item) on cpu requires nonzero(item);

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

const usize WALK_END = 18446744073709551615u64;

address relation_cell(address data, usize index, u64 stride) on cpu;

struct WalkSlice { address data; usize count; };
struct WalkVisit { usize node; u32 read; };
struct ReadCapture { usize position; usize value; };
struct CaptureRemap { address nodes; usize offset; };
struct WalkEdge { usize source; usize frame; u32 read; WalkSlice captures; };
struct WalkFrame { usize parent; WalkSlice writes; };
struct WalkWrite { usize target; WalkSlice fields; };

struct RelationSource {
    cfn<WalkSlice,address,usize> edges;
    cfn<WalkEdge,address,usize> edge;
    cfn<WalkFrame,address,usize> frame;
    cfn<WalkWrite,address,usize> write;
    cfn<usize,address,usize> field;
};

struct WalkEdges {
    RelationSource source;
    cfn<u32,address,WalkVisit> mark_frame;
    cfn<void,address,WalkVisit> publish;
};

struct WalkLimits { usize nodes; usize frames; };

extern "C" u32 match_relation(address graph,address context,WalkLimits limits,usize root,u32 feedback,
    RelationSource source,cfn<u32,address,address,usize> accept) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(accept);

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

extern "C" EvaluationPlan prepare_relation_plan(address graph,WalkLimits limits,usize root,usize stride,
    RelationSource source,cfn<u32,address,usize> variable) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(variable);

extern "C" void release_relation_plan(EvaluationPlan plan,cfn<void,address> release) on cpu
    requires nonzero(release);

extern "C" usize count_acyclic(Input input, Workspace work) on cpu;

extern "C" usize prune_identity_feedback(address graph, address edges, usize count, usize edge_stride,
    usize from_offset, usize op_offset, usize variable, cfn<usize,address,usize> next) on cpu
    requires nonzero(next);
extern "C" usize resolve_identity_binding(address context, usize root, cfn<usize,address,usize> next) on cpu
    requires nonzero(next);

struct RoundEdges { address before; address after; usize stride; usize condition; };
enum PathEquivalence : u32 { Different=0; Equivalent=1; ResourceError=2; };
extern "C" PathEquivalence compare_relation_paths(address context,
    cfn<RoundEdges,address> next, cfn<u32,address,address> same_source,
    cfn<PathEquivalence,address,WalkSlice> prove) on cpu
    requires nonzero(next) requires nonzero(same_source) requires nonzero(prove);

extern "C" void solve_relation(address context, EvaluationPlan plan, usize source_stride, usize source_condition,
    cfn<void,address,usize,u32,address> evaluate, cfn<void,address,usize,usize,usize> observe,
    cfn<u32,address,address> same_source, cfn<u32,address,address> equivalent_path,
    cfn<void,address> release) on cpu
    requires nonzero(evaluate) requires nonzero(observe) requires nonzero(same_source)
    requires nonzero(equivalent_path) requires nonzero(release);

struct RelationSelection {
    WalkSlice nodes;
    WalkSlice frames;
    usize root;
    WalkSlice node_indices;
    address frame_indices;
};

struct RelationOutput {
    cfn<address,address,usize,usize,usize> node;
    cfn<void,address,address,usize,usize,usize,address,CaptureRemap> edge;
    cfn<address,address,usize,usize> frame;
    cfn<address,address,address,usize,usize,address> write;
    cfn<void,address,address,usize,usize> field;
};

extern "C" RelationSelection reachable_relation(address graph,WalkLimits limits,usize root,RelationSource source,u32 with_frames) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field);
extern "C" void release_reachable(RelationSelection selection) on cpu;

extern "C" usize compact_index(RelationSelection selection, usize id) on cpu;

extern "C" void compact(address graph, address destination, RelationSelection selection, address bindings, RelationSource source, RelationOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge)
    requires nonzero(output.frame) requires nonzero(output.write) requires nonzero(output.field);

extern "C" void project_return(address graph, address context, WalkLimits limits,
    address schedule_flags, RelationSource source,
    cfn<void,address,usize,u32,u32> node, cfn<u32,address,usize> keep,
    cfn<void,address,usize,usize,usize> writes, cfn<void,address,usize> field) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(node) requires nonzero(keep) requires nonzero(writes) requires nonzero(field);

struct RelationOffsets {
    usize nodes;
    usize frames;
    usize prefix;
};

extern "C" usize import_relation(address graph, address destination, usize root, WalkLimits limits,
    RelationOffsets offsets, address entry, RelationSource source, RelationOutput output,
    cfn<void,address,usize> reserve, cfn<void,address,RelationSelection,usize> bind_inputs) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge)
    requires nonzero(output.frame) requires nonzero(output.write) requires nonzero(output.field)
    requires nonzero(reserve) requires nonzero(bind_inputs);

struct RelationValueOps {
    cfn<usize,address,usize> node;
    cfn<void,address,usize,usize> edge;
    cfn<usize,address,usize> frame;
    cfn<void,address,usize,usize> write;
};

extern "C" void normalize_relation_values(address context, usize nodes, usize frames, RelationValueOps ops) on cpu
    requires nonzero(ops.node) requires nonzero(ops.edge)
    requires nonzero(ops.frame) requires nonzero(ops.write);
