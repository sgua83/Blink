module bootstrap.relation_initial;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;
import bootstrap.borrow_storage;

struct RelationQueryHost {
    address graph;
    RelationLayout layout;
    usize source_stride;
    usize source_condition;
    BorrowEdgeMerge source_clone_merge;
    BorrowEdgeMerge source_move_merge;
    cfn<void,address> drop_source;
    address external_origin;
    cfn<WalkEdge,address,usize> edge_walk;
    cfn<void,address,address> clone_seed;
    cfn<void,address,address> clone_edge;
    cfn<void,address> drop_edge;
    usize op_origin_offset;
    cfn<u32,address,address> same_seed;
    cfn<u32,address,address> same_edge;
    cfn<u32,address,address> source_visibility;
    cfn<u32,address> condition_query;
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_target_fields;
    cfn<u32,address,u32,address,address,usize,address> match_bound_fields;
};

struct InitialValue {
    usize from;
    address path;
};

struct InitialSpan {
    usize edge;
    usize end;
};

struct InitialExpansion {
    WalkSlice spans;
    WalkSlice values;
};

struct CachedReadLocation {
    u32 resolved;
    u32 found;
    usize binding;
    address origin;
};

bool clause_is_always(address clause) on cpu;
bool clause_is_impossible(address clause) on cpu;
bool valid_merge(BorrowEdgeMerge m) on cpu;
address select_read_path_query(address left, address right, u32 left_proven,
    cfn<u32,address> query) on cpu requires nonzero(query);
void merge_replay_clause(inout address total, address selected) on cpu;
void reserve_residual_edges(address rn_ptr, usize need, usize edge_stride) on cpu;
address push_residual_edge_slot(address rn_ptr, usize edge_stride) on cpu;
usize find_first_initial_edge(WalkSlice edges, usize edge_stride, usize edge_op) on cpu;

bool relation_replay_initial_check(address store, address plan_ptr, address edge_ptr,
    address host_ptr) on cpu;
void relation_replay_initial_residual(address store, address plan_ptr, address edge_ptr,
    address out_sources, address out_rn, address host_ptr) on cpu;

extern "C" InitialExpansion relation_expand_initial_edges(address store, address plan_ptr,
    usize id, address out_sources, address host_ptr) on cpu;

extern "C" void relation_drop_initial_expansion(InitialExpansion expansion) on cpu;
extern "C" usize relation_store_apply_frame(address store, address path_clause,
    usize parent, usize source_frame, u32 restrict) on cpu;
extern "C" usize relation_store_emit_frame(address store, address builder, address names_ptr,
    usize at, address use_clause, address backedge, usize parent,
    cfn<void,address,usize,usize,address> emit_writes) on cpu
    requires nonzero(emit_writes);
