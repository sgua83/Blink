module bootstrap.relation_graph;
import codec.value_wire;

const usize WALK_END = 18446744073709551615u64;

address relation_cell(address data, usize index, u64 stride) on cpu;

struct WalkSlice { address data; usize count; };
struct WalkVisit { usize node; u32 read; };
struct ReadCapture { usize position; usize value; };
struct CaptureRemap { address nodes; usize offset; };
struct WalkEdge { usize source; usize frame; u32 read; WalkSlice captures; };
struct WalkFrame { usize parent; WalkSlice writes; };
struct WalkWrite { usize target; WalkSlice fields; };
struct WalkLimits { usize nodes; usize frames; };
struct ResidualWriteSpan { usize frame; usize first; usize end; };

struct RelationField {
    u32 word;
    u32 pad;
    usize value;
};

struct RelationWrite {
    usize target;
    address fields;
    usize field_count;
    usize field_cap;
    u32 has_fields;
    u32 pad;
    address when_false;
    address when_true;
};

struct RelationFrame {
    usize parent;
    address writes;
    usize write_count;
    usize write_cap;
};

struct RelationNode {
    address edges;
    usize edge_count;
    usize edge_cap;
    u32 is_variable;
    u32 pad;
};

struct RelationInput {
    usize level;
    usize index;
    usize node;
};

struct RelationStore {
    address seeds;
    address nodes;
    usize node_count;
    usize node_cap;
    usize var_count;
    address frames;
    usize frame_count;
    usize frame_cap;
    address inputs;
    usize input_count;
    usize input_cap;
};

struct RelationLayout {
    usize seed_stride;
    usize edge_stride;
    usize edge_from;
    usize edge_op;
    usize edge_when;
};

struct ResidualNode {
    address seeds;
    address edges;
    usize edge_count;
    usize edge_cap;
    u32 has_edges;
    u32 pad;
};

struct ResidualWrites {
    address frames;
    usize frame_count;
};

struct ResidualStore {
    address nodes;
    usize node_count;
    ResidualWrites writes;
};

struct RelationStoreView {
    address base;
    address tail_seeds;
    address tail_nodes;
    usize tail_count;
    address residual;
};

struct RelationCompareOps {
    usize seed_stride;
    usize edge_stride;
    cfn<i32,address,address> seed;
    cfn<i32,address,address> edge;
};

struct RelationWriteOps {
    RelationLayout layout;
    cfn<void,address,address> write_seed;
    cfn<void,address,address> write_op;
    cfn<void,address,address,u64> append;
};

struct RelationReadOps {
    RelationLayout layout;
    cfn<void,address> init_seed;
    cfn<ReadStatus,address,address> read_seed;
    cfn<void,address> drop_seed;
    cfn<ReadStatus,address,address> read_op;
    cfn<void,address> drop_op;
};

struct RelationSelectOps {
    cfn<WalkEdge,address,usize> edge;
    cfn<void,address,address,address> copy_seed;
    cfn<void,address,address,usize,usize,address,CaptureRemap> copy_edge;
    cfn<void,address,address,address> map_when;
};

struct RelationImportOps {
    cfn<WalkEdge,address,usize> edge;
    cfn<void,address> init_seed;
    cfn<void,address,usize,address> fill_seed;
    cfn<void,address,address,usize,usize,address,CaptureRemap> copy_edge;
};

RelationStore relation_store_empty() on cpu;
i32 compare_relation_write_shape(address left_write, address right_write) on cpu;
address relation_store_node_slot(address store, usize id) on cpu;
address relation_store_seed_slot(address store, usize id, usize seed_stride) on cpu;
address relation_store_frame_slot(address store, usize id) on cpu;
WalkSlice relation_store_edges_slice(address store, usize id) on cpu;
WalkFrame relation_store_frame_walk(address store, usize id) on cpu;
WalkWrite relation_store_write_walk(address writes, usize index) on cpu;
usize relation_store_field_walk(address fields, usize index) on cpu;
u32 relation_store_is_var(address store, usize id) on cpu;
WalkLimits relation_store_limits(address store) on cpu;
WalkSlice relation_view_edges_slice(address view_ptr, usize id) on cpu;
address relation_view_seed_slot(address view_ptr, usize id, usize seed_stride) on cpu;
WalkFrame relation_view_frame_walk(address view_ptr, usize id) on cpu;
bool relation_store_borrow_empty(address borrow) on cpu;
bool relation_path_is_constant_true(address edge_ptr, usize edge_when) on cpu;
void relation_init_identity_edge(address dst, RelationLayout layout, usize from,
    address when_false, address when_true) on cpu;
void relation_store_remap_inputs(address src_store, address dst_store, address node_indices,
    usize count, usize offset) on cpu;
void relation_store_reserve_nodes(address store, usize need, usize seed_stride) on cpu;
void relation_store_reserve_frames(address store, usize need) on cpu;
void relation_store_reserve_edges(address node_ptr, usize need, usize edge_stride) on cpu;
address relation_store_alloc_write_copy(address dst_store, usize dst_frame, address src_write,
    usize new_target, address node_map, usize node_offset, u32 remap_mode) on cpu;
usize relation_store_clone_frame(address store, usize parent, usize source_frame) on cpu;

extern "C" void relation_store_drop(address store, usize seed_stride, cfn<void,address> drop_seed,
    usize edge_stride, cfn<void,address> drop_edge) on cpu
    requires nonzero(drop_seed) requires nonzero(drop_edge);
extern "C" void relation_store_clone(address src, address dst, usize seed_stride,
    cfn<void,address,address> clone_seed, usize edge_stride, cfn<void,address,address> clone_edge) on cpu
    requires nonzero(clone_seed) requires nonzero(clone_edge);
extern "C" void relation_store_normalize(address store, address normal, RelationLayout layout,
    cfn<void,address,address> norm_seed, cfn<void,address,address> norm_edge) on cpu
    requires nonzero(norm_seed) requires nonzero(norm_edge);
extern "C" usize relation_store_alloc_nodes(address store, usize count, usize seed_stride,
    cfn<void,address> init_seed) on cpu requires nonzero(init_seed);
extern "C" void relation_store_set_variable(address store, usize id) on cpu;
extern "C" void relation_store_insert_input(address store, usize level, usize index, usize node) on cpu;
extern "C" usize relation_store_find_input(address store, usize level, usize index) on cpu;
extern "C" address relation_store_push_edge(address store, usize node, usize edge_stride) on cpu;
extern "C" usize relation_store_push_frame(address store, usize parent, usize reserve_writes) on cpu;
extern "C" usize relation_store_pop_empty_frame(address store, usize frame) on cpu;
extern "C" void relation_store_push_write_fields(address store, usize frame, usize target,
    u32 has_fields, address fields_ptr, usize field_count, address when_false, address when_true) on cpu;
ResidualWrites relation_residual_writes_build(address src_store, WalkSlice spans) on cpu;
void relation_residual_writes_drop(address rw_ptr) on cpu;
extern "C" void relation_residual_drop(address res_ptr, usize edge_stride,
    cfn<void,address> drop_seed, cfn<void,address> drop_edge) on cpu
    requires nonzero(drop_seed) requires nonzero(drop_edge);

extern "C" i32 relation_store_compare(address left, address right, u32 mode,
    RelationCompareOps ops) on cpu
    requires nonzero(ops.seed) requires nonzero(ops.edge);

extern "C" void relation_store_write(address store, address output, RelationWriteOps ops) on cpu
    requires nonzero(ops.write_seed) requires nonzero(ops.write_op) requires nonzero(ops.append);
extern "C" ReadStatus relation_store_read(Bytes input, inout u64 position, address context,
    address store, inout u32 invalid_variable, RelationReadOps ops) on cpu
    requires nonzero(ops.init_seed) requires nonzero(ops.read_seed) requires nonzero(ops.drop_seed)
    requires nonzero(ops.read_op) requires nonzero(ops.drop_op);
