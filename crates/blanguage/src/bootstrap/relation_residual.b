module bootstrap.relation_residual;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.borrow_storage;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;
import bootstrap.relation_initial;

const u32 OP_INITIAL_TAG = 8;
const u32 VIS_PUBLIC = 1;
const u32 VIS_LOCAL = 2;

u32 read_u32(address base, usize offset) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(base) + offset));
}

address read_addr(address base, usize offset) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(base) + offset));
}

struct KeepTargetCtx {
    address plan_ptr;
    address host_ptr;
};

extern "C" u32 keep_residual_target_b(address ctx_ptr, usize target) on cpu {
    KeepTargetCtx ctx = unsafe_position<KeepTargetCtx>(ctx_ptr);
    RelationQueryHost h = unsafe_position<RelationQueryHost>(ctx.host_ptr);
    address tree = plan_value_slot(ctx.plan_ptr, target);
    if (unsafe_position<OrderedTree>(tree).count == 0u64) { return 0; }
    cfn<u32,address> q = h.condition_query;
    cfn<u32,address,address> vis = h.source_visibility;
    if (q == cfn<u32,address>() || vis == cfn<u32,address,address>()) { return 0; }
    FactCursor cursor = ordered_tree_cursor(tree, h.source_stride);
    while (true) {
        address entry = ordered_tree_step(tree, h.source_stride, address_of(cursor), 0);
        if (entry == address()) { return 0; }
        address when_ptr = unsafe_address(address_bits(entry) + u64(h.source_condition));
        if (clause_possible(when_ptr, q) != 0 && vis(h.graph, entry) != VIS_LOCAL) {
            return 1;
        }
    }
}

extern "C" u32 retain_non_private_b(address host_ptr, address entry) on cpu {
    RelationQueryHost h = unsafe_position<RelationQueryHost>(host_ptr);
    cfn<u32,address,address> vis = h.source_visibility;
    if (vis != cfn<u32,address,address>() && vis(h.graph, entry) == VIS_LOCAL) {
        release_borrow_edge_payload(entry, h.source_condition, h.drop_source);
        return 0;
    }
    return 1;
}

address ensure_residual_node(address res_ptr, address store, usize id) on cpu {
    ResidualStore res = unsafe_position<ResidualStore>(res_ptr);
    if (res.nodes == address()) {
        usize n = unsafe_position<RelationStore>(store).node_count;
        res.nodes = alloc_zeroed(u64(n) * size_of<ResidualNode>());
        res.node_count = n;
        unsafe_position<ResidualStore>(res_ptr) = res;
    }
    return relation_cell(res.nodes, id, size_of<ResidualNode>());
}

address ensure_residual_seed(address res_ptr, address store, usize id, address host_ptr) on cpu {
    RelationQueryHost h = unsafe_position<RelationQueryHost>(host_ptr);
    address rn_ptr = ensure_residual_node(res_ptr, store, id);
    ResidualNode rn = unsafe_position<ResidualNode>(rn_ptr);
    if (rn.seeds == address()) {
        rn.seeds = alloc_bytes(u64(h.layout.seed_stride));
        cfn<void,address,address> clone_fn = h.clone_seed;
        if (clone_fn != cfn<void,address,address>()) {
            clone_fn(rn.seeds, relation_store_seed_slot(store, id, h.layout.seed_stride));
        }
        unsafe_position<ResidualNode>(rn_ptr) = rn;
    }
    return rn.seeds;
}

bool seed_has_private(address seed_tree, address host_ptr) on cpu {
    if (unsafe_position<OrderedTree>(seed_tree).count == 0u64) { return false; }
    RelationQueryHost h = unsafe_position<RelationQueryHost>(host_ptr);
    cfn<u32,address,address> vis = h.source_visibility;
    if (vis == cfn<u32,address,address>()) { return false; }
    FactCursor cursor = ordered_tree_cursor(seed_tree, h.source_stride);
    while (true) {
        address entry = ordered_tree_step(seed_tree, h.source_stride, address_of(cursor), 0);
        if (entry == address()) { return false; }
        if (vis(h.graph, entry) == VIS_LOCAL) { return true; }
    }
}

void publish_residual_sources_b(address store, address plan_ptr, address res_ptr,
    usize id, u32 expected_vis, address host_ptr) on cpu
{
    address src_tree = plan_value_slot(plan_ptr, id);
    if (unsafe_position<OrderedTree>(src_tree).count == 0u64) { return; }
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;
    usize src_cond = unsafe_position<RelationQueryHost>(host_ptr).source_condition;
    BorrowEdgeMerge merge = unsafe_position<RelationQueryHost>(host_ptr).source_clone_merge;
    address graph = unsafe_position<RelationQueryHost>(host_ptr).graph;
    cfn<u32,address,address> vis = unsafe_position<RelationQueryHost>(host_ptr).source_visibility;
    cfn<i32,address,address> cmp = merge.compare;
    if (src_stride == 0u64 || vis == cfn<u32,address,address>()
        || cmp == cfn<i32,address,address>()
        || merge.key == cfn<void,address,address>()
        || merge.clauses.canonical == cfn<address,address>()
        || merge.clauses.normalized == cfn<address,address,address>())
    {
        return;
    }
    FactCursor cursor = ordered_tree_cursor(src_tree, src_stride);
    address dst_tree = address();
    u64 position = 0u64;
    while (true) {
        address entry = ordered_tree_step(src_tree, src_stride, address_of(cursor), 0);
        if (entry == address()) { return; }
        if (vis(graph, entry) != expected_vis) { continue; }
        if (dst_tree == address()) {
            dst_tree = ensure_residual_seed(res_ptr, store, id, host_ptr);
        }
        address incoming = read_addr(entry, src_cond);
        clause_retain(incoming);
        OrderedPlace place = ordered_tree_seek_next(dst_tree, src_stride, entry, position, cmp);
        BorrowEdgeGroup grp = BorrowEdgeGroup(dst_tree, src_stride, src_cond);
        write_borrow_edge(grp, place, entry, incoming, BorrowEdgeMode::Union, merge);
    }
}

void build_residual_local_def(address store, address plan_ptr, address res_ptr,
    usize id, WalkSlice orig_edges, usize first, address host_ptr) on cpu
{
    usize edge_stride = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_stride;
    usize edge_op = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_op;
    cfn<void,address,address> clone_edge = unsafe_position<RelationQueryHost>(host_ptr).clone_edge;
    address seeds = ensure_residual_seed(res_ptr, store, id, host_ptr);
    address rn_ptr = relation_cell(unsafe_position<ResidualStore>(res_ptr).nodes, id, size_of<ResidualNode>());
    reserve_residual_edges(rn_ptr, orig_edges.count, edge_stride);
    unsafe_position<ResidualNode>(rn_ptr).has_edges = 1;
    usize e = 0u64;
    while (e < first) {
        address slot = push_residual_edge_slot(rn_ptr, edge_stride);
        if (clone_edge != cfn<void,address,address>()) {
            clone_edge(slot, relation_cell(orig_edges.data, e, u64(edge_stride)));
        }
        e += 1u64;
    }
    while (e < orig_edges.count) {
        address ep = relation_cell(orig_edges.data, e, u64(edge_stride));
        if (read_u32(ep, edge_op) == OP_INITIAL_TAG) {
            relation_replay_initial_residual(store, plan_ptr, ep, seeds, rn_ptr, host_ptr);
        } else {
            address slot = push_residual_edge_slot(rn_ptr, edge_stride);
            if (clone_edge != cfn<void,address,address>()) { clone_edge(slot, ep); }
        }
        e += 1u64;
    }
}

extern "C" ResidualStore relation_residual_build(address store, address plan_ptr,
    address host_ptr) on cpu
{
    cfn<WalkEdge,address,usize> edge_walk = unsafe_position<RelationQueryHost>(host_ptr).edge_walk;
    if (edge_walk == cfn<WalkEdge,address,usize>()) {
        return ResidualStore(address(), 0u64, ResidualWrites(address(), 0u64));
    }
    usize edge_stride = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_stride;
    usize edge_op = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_op;
    usize seed_stride = unsafe_position<RelationQueryHost>(host_ptr).layout.seed_stride;
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;

    address res_ptr = alloc_bytes(size_of<ResidualStore>());
    unsafe_position<ResidualStore>(res_ptr) = ResidualStore(address(), 0u64, ResidualWrites(address(), 0u64));

    address keep_ctx_ptr = alloc_bytes(size_of<KeepTargetCtx>());
    unsafe_position<KeepTargetCtx>(keep_ctx_ptr) = KeepTargetCtx(plan_ptr, host_ptr);
    address schedule_flags = unsafe_position<EvaluationPlan>(plan_ptr).schedule_flags;
    ResidualPlan rplan = relation_store_plan_project_return(
        store, keep_ctx_ptr, schedule_flags, edge_walk, c_function(keep_residual_target_b));
    free_bytes(keep_ctx_ptr);

    usize id = 0u64;
    while (id < rplan.node_actions.count) {
        u8 action = unsafe_position<u8>(relation_cell(rplan.node_actions.data, id, 1u64));
        bool patched = false;
        if ((action & u8(1)) != u8(0)) {
            WalkSlice orig_edges = relation_store_edges_slice(store, id);
            usize first = find_first_initial_edge(orig_edges, edge_stride, edge_op);
            if (first != WALK_END) {
                build_residual_local_def(store, plan_ptr, res_ptr, id, orig_edges, first, host_ptr);
                patched = true;
            }
        }
        if (!patched && seed_has_private(relation_store_seed_slot(store, id, seed_stride), host_ptr)) {
            ensure_residual_seed(res_ptr, store, id, host_ptr);
            patched = true;
        }
        if (patched) {
            address rn_seeds = unsafe_position<ResidualNode>(
                relation_cell(unsafe_position<ResidualStore>(res_ptr).nodes, id, size_of<ResidualNode>())).seeds;
            ordered_tree_retain_owned(rn_seeds, src_stride, host_ptr, c_function(retain_non_private_b));
        }
        if ((action & u8(2)) != u8(0)) {
            publish_residual_sources_b(store, plan_ptr, res_ptr, id, VIS_PUBLIC, host_ptr);
        }
        id += 1u64;
    }

    unsafe_position<ResidualStore>(res_ptr).writes = relation_residual_writes_build(store, rplan.writes);
    usize fi = 0u64;
    while (fi < rplan.fields.count) {
        usize fid = unsafe_position<usize>(relation_cell(rplan.fields.data, fi, size_of<usize>()));
        publish_residual_sources_b(store, plan_ptr, res_ptr, fid, VIS_LOCAL, host_ptr);
        fi += 1u64;
    }
    drop_residual_plan(rplan);
    ResidualStore res = unsafe_position<ResidualStore>(res_ptr);
    free_bytes(res_ptr);
    return res;
}
