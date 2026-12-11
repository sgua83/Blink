module bootstrap.relation_graph;
import blink.windows.native_rows;
import codec.value_wire;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_order;
import bootstrap.condition_codec;

const u64 WRITE_WHEN_OFFSET = 40u64;
const u64 WRITE_TRUE_OFFSET = 48u64;

address relation_cell(address data, usize index, u64 stride) on cpu {
    return unsafe_address(address_bits(data) + u64(index) * stride);
}

address store_grow_bytes(address data, usize old_cap, usize need, u64 stride, inout usize new_cap) on cpu {
    usize cap = old_cap == 0u64 ? 4u64 : old_cap * 2u64;
    while (cap < need) { cap *= 2u64; }
    u64 bytes = u64(cap) * stride;
    new_cap = cap;
    return data == address() ? alloc_bytes(bytes) : realloc_bytes(data, bytes);
}

address relation_store_node_slot(address store, usize id) on cpu {
    return relation_cell(unsafe_position<RelationStore>(store).nodes, id, size_of<RelationNode>());
}

address relation_store_seed_slot(address store, usize id, usize seed_stride) on cpu {
    return relation_cell(unsafe_position<RelationStore>(store).seeds, id, u64(seed_stride));
}

address relation_store_frame_slot(address store, usize id) on cpu {
    return relation_cell(unsafe_position<RelationStore>(store).frames, id, size_of<RelationFrame>());
}

WalkSlice relation_store_edges_slice(address store, usize id) on cpu {
    RelationNode node = unsafe_position<RelationNode>(relation_store_node_slot(store, id));
    return WalkSlice(node.edges, node.edge_count);
}

WalkFrame relation_store_frame_walk(address store, usize id) on cpu {
    RelationFrame frame = unsafe_position<RelationFrame>(relation_store_frame_slot(store, id));
    return WalkFrame(frame.parent, WalkSlice(frame.writes, frame.write_count));
}

WalkWrite relation_store_write_walk(address writes, usize index) on cpu {
    RelationWrite w = unsafe_position<RelationWrite>(relation_cell(writes, index, size_of<RelationWrite>()));
    return WalkWrite(w.target, WalkSlice(w.fields, w.has_fields != 0 ? w.field_count : 0u64));
}

usize relation_store_field_walk(address fields, usize index) on cpu {
    return unsafe_position<RelationField>(relation_cell(fields, index, size_of<RelationField>())).value;
}

u32 relation_store_is_var(address store, usize id) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    if (id >= s.node_count) { return 0; }
    return unsafe_position<RelationNode>(relation_cell(s.nodes, id, size_of<RelationNode>())).is_variable;
}

WalkLimits relation_store_limits(address store) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    return WalkLimits(s.node_count, s.frame_count);
}

void relation_store_reserve_nodes(address store, usize need, usize seed_stride) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    if (need <= s.node_cap) { return; }
    usize cap = 0u64;
    s.nodes = store_grow_bytes(s.nodes, s.node_cap, need, size_of<RelationNode>(), cap);
    u64 seed_bytes = u64(cap) * u64(seed_stride);
    if (seed_bytes != 0u64) {
        s.seeds = s.seeds == address() ? alloc_bytes(seed_bytes) : realloc_bytes(s.seeds, seed_bytes);
    }
    s.node_cap = cap;
    unsafe_position<RelationStore>(store) = s;
}

void relation_store_reserve_frames(address store, usize need) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    if (need <= s.frame_cap) { return; }
    usize cap = 0u64;
    s.frames = store_grow_bytes(s.frames, s.frame_cap, need, size_of<RelationFrame>(), cap);
    s.frame_cap = cap;
    unsafe_position<RelationStore>(store) = s;
}

void relation_store_reserve_edges(address node_ptr, usize need, usize edge_stride) on cpu {
    RelationNode n = unsafe_position<RelationNode>(node_ptr);
    if (need <= n.edge_cap) { return; }
    usize cap = 0u64;
    n.edges = store_grow_bytes(n.edges, n.edge_cap, need, u64(edge_stride), cap);
    n.edge_cap = cap;
    unsafe_position<RelationNode>(node_ptr) = n;
}

void relation_frame_reserve_writes(address frame_ptr, usize need) on cpu {
    RelationFrame f = unsafe_position<RelationFrame>(frame_ptr);
    if (need <= f.write_cap) { return; }
    usize cap = 0u64;
    f.writes = store_grow_bytes(f.writes, f.write_cap, need, size_of<RelationWrite>(), cap);
    f.write_cap = cap;
    unsafe_position<RelationFrame>(frame_ptr) = f;
}

void drop_relation_write_full(address w_ptr) on cpu {
    RelationWrite w = unsafe_position<RelationWrite>(w_ptr);
    if (w.fields != address()) { free_bytes(w.fields); }
    clause_release(w.when_false);
    clause_release(w.when_true);
}

extern "C" void relation_store_drop(address store, usize seed_stride, cfn<void,address> drop_seed,
    usize edge_stride, cfn<void,address> drop_edge) on cpu
    requires nonzero(drop_seed) requires nonzero(drop_edge)
{
    RelationStore s = unsafe_position<RelationStore>(store);
    usize i = 0u64;
    while (i < s.node_count) {
        if (seed_stride != 0u64) {
            drop_seed(relation_cell(s.seeds, i, u64(seed_stride)));
        }
        RelationNode n = unsafe_position<RelationNode>(relation_cell(s.nodes, i, size_of<RelationNode>()));
        usize e = 0u64;
        while (e < n.edge_count) {
            drop_edge(relation_cell(n.edges, e, u64(edge_stride)));
            e += 1u64;
        }
        if (n.edges != address()) { free_bytes(n.edges); }
        i += 1u64;
    }
    if (s.nodes != address()) { free_bytes(s.nodes); }
    if (s.seeds != address()) { free_bytes(s.seeds); }

    usize f = 0u64;
    while (f < s.frame_count) {
        RelationFrame fr = unsafe_position<RelationFrame>(relation_cell(s.frames, f, size_of<RelationFrame>()));
        usize w = 0u64;
        while (w < fr.write_count) {
            drop_relation_write_full(relation_cell(fr.writes, w, size_of<RelationWrite>()));
            w += 1u64;
        }
        if (fr.writes != address()) { free_bytes(fr.writes); }
        f += 1u64;
    }
    if (s.frames != address()) { free_bytes(s.frames); }
    unsafe_position<RelationStore>(store) = RelationStore(address(), address(), 0u64, 0u64, 0u64, address(), 0u64, 0u64);
}

address relation_store_alloc_write_copy(address dst_store, usize dst_frame, address src_write,
    usize new_target, address node_map, usize node_offset, u32 remap_mode) on cpu
{
    address frame_ptr = relation_store_frame_slot(dst_store, dst_frame);
    RelationFrame fr = unsafe_position<RelationFrame>(frame_ptr);
    relation_frame_reserve_writes(frame_ptr, fr.write_count + 1u64);
    fr = unsafe_position<RelationFrame>(frame_ptr);
    usize wi = fr.write_count;
    fr.write_count = wi + 1u64;
    unsafe_position<RelationFrame>(frame_ptr) = fr;

    RelationWrite sw = unsafe_position<RelationWrite>(src_write);
    address dst_fields = address();
    usize fcount = sw.has_fields != 0 ? sw.field_count : 0u64;
    if (fcount != 0u64) {
        dst_fields = alloc_bytes(u64(fcount) * size_of<RelationField>());
        usize k = 0u64;
        while (k < fcount) {
            RelationField sf = unsafe_position<RelationField>(relation_cell(sw.fields, k, size_of<RelationField>()));
            usize nv = sf.value;
            if (remap_mode == 0) {
                nv = node_offset + unsafe_position<usize>(relation_cell(node_map, sf.value, size_of<usize>())) - 1u64;
            } else if (remap_mode == 1) {
                nv = unsafe_position<usize>(relation_cell(node_map, sf.value, size_of<usize>()));
            }
            unsafe_position<RelationField>(relation_cell(dst_fields, k, size_of<RelationField>())) =
                RelationField(sf.word, 0, nv);
            k += 1u64;
        }
    }
    address w_ptr = relation_cell(fr.writes, wi, size_of<RelationWrite>());
    unsafe_position<RelationWrite>(w_ptr) = RelationWrite(
        new_target, dst_fields, fcount, fcount, sw.has_fields, 0, sw.when_false, sw.when_true);
    return w_ptr;
}

extern "C" void relation_store_clone(address src, address dst, usize seed_stride,
    cfn<void,address,address> clone_seed, usize edge_stride, cfn<void,address,address> clone_edge) on cpu
    requires nonzero(clone_seed) requires nonzero(clone_edge)
{
    RelationStore s = unsafe_position<RelationStore>(src);
    unsafe_position<RelationStore>(dst) = RelationStore(address(), address(), 0u64, 0u64, 0u64, address(), 0u64, 0u64);
    if (s.node_count > 0u64) {
        relation_store_reserve_nodes(dst, s.node_count, seed_stride);
        RelationStore d = unsafe_position<RelationStore>(dst);
        usize i = 0u64;
        while (i < s.node_count) {
            if (seed_stride != 0u64) {
                clone_seed(relation_cell(d.seeds, i, u64(seed_stride)), relation_cell(s.seeds, i, u64(seed_stride)));
            }
            RelationNode sn = unsafe_position<RelationNode>(relation_cell(s.nodes, i, size_of<RelationNode>()));
            address dn_edges = address();
            if (sn.edge_count > 0u64) {
                dn_edges = alloc_bytes(u64(sn.edge_count) * u64(edge_stride));
                usize e = 0u64;
                while (e < sn.edge_count) {
                    clone_edge(relation_cell(dn_edges, e, u64(edge_stride)),
                        relation_cell(sn.edges, e, u64(edge_stride)));
                    e += 1u64;
                }
            }
            unsafe_position<RelationNode>(relation_cell(d.nodes, i, size_of<RelationNode>())) =
                RelationNode(dn_edges, sn.edge_count, sn.edge_count, sn.is_variable, 0);
            i += 1u64;
        }
        d.node_count = s.node_count;
        d.var_count = s.var_count;
        unsafe_position<RelationStore>(dst) = d;
    }
    if (s.frame_count > 0u64) {
        relation_store_reserve_frames(dst, s.frame_count);
        usize f = 0u64;
        while (f < s.frame_count) {
            RelationFrame sf = unsafe_position<RelationFrame>(relation_cell(s.frames, f, size_of<RelationFrame>()));
            usize df = relation_store_push_frame(dst, sf.parent, sf.write_count);
            usize w = 0u64;
            while (w < sf.write_count) {
                address sw_ptr = relation_cell(sf.writes, w, size_of<RelationWrite>());
                RelationWrite sw = unsafe_position<RelationWrite>(sw_ptr);
                relation_store_alloc_write_copy(dst, df, sw_ptr, sw.target, address(), 0u64, 2);
                clause_retain(sw.when_false);
                clause_retain(sw.when_true);
                w += 1u64;
            }
            f += 1u64;
        }
    }
}

extern "C" void relation_store_normalize(address store, address normal, usize seed_stride, usize edge_stride,
    cfn<void,address,address> norm_seed, cfn<void,address,address> norm_edge,
    cfn<void,address,address> norm_when) on cpu
    requires nonzero(norm_seed) requires nonzero(norm_edge) requires nonzero(norm_when)
{
    RelationStore s = unsafe_position<RelationStore>(store);
    usize i = 0u64;
    while (i < s.node_count) {
        if (seed_stride != 0u64) {
            norm_seed(normal, relation_cell(s.seeds, i, u64(seed_stride)));
        }
        RelationNode n = unsafe_position<RelationNode>(relation_cell(s.nodes, i, size_of<RelationNode>()));
        usize e = 0u64;
        while (e < n.edge_count) {
            norm_edge(normal, relation_cell(n.edges, e, u64(edge_stride)));
            e += 1u64;
        }
        i += 1u64;
    }
    usize f = 0u64;
    while (f < s.frame_count) {
        RelationFrame fr = unsafe_position<RelationFrame>(relation_cell(s.frames, f, size_of<RelationFrame>()));
        usize w = 0u64;
        while (w < fr.write_count) {
            address w_ptr = relation_cell(fr.writes, w, size_of<RelationWrite>());
            norm_when(normal, unsafe_address(address_bits(w_ptr) + WRITE_WHEN_OFFSET));
            w += 1u64;
        }
        f += 1u64;
    }
}

extern "C" usize relation_store_alloc_nodes(address store, usize count, usize seed_stride,
    cfn<void,address> init_seed) on cpu requires nonzero(init_seed)
{
    RelationStore s = unsafe_position<RelationStore>(store);
    usize start = s.node_count;
    if (count == 0u64) { return start; }
    relation_store_reserve_nodes(store, start + count, seed_stride);
    s = unsafe_position<RelationStore>(store);
    usize i = 0u64;
    while (i < count) {
        usize id = start + i;
        if (seed_stride != 0u64) {
            init_seed(relation_cell(s.seeds, id, u64(seed_stride)));
        }
        unsafe_position<RelationNode>(relation_cell(s.nodes, id, size_of<RelationNode>())) =
            RelationNode(address(), 0u64, 0u64, 0, 0);
        i += 1u64;
    }
    s.node_count = start + count;
    unsafe_position<RelationStore>(store) = s;
    return start;
}

extern "C" void relation_store_set_variable(address store, usize id) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    if (id >= s.node_count) { return; }
    address slot = relation_cell(s.nodes, id, size_of<RelationNode>());
    if (unsafe_position<RelationNode>(slot).is_variable == 0) {
        unsafe_position<RelationNode>(slot).is_variable = 1;
        s.var_count += 1u64;
        unsafe_position<RelationStore>(store) = s;
    }
}

extern "C" address relation_store_push_edge(address store, usize node, usize edge_stride) on cpu {
    address slot = relation_store_node_slot(store, node);
    RelationNode n = unsafe_position<RelationNode>(slot);
    relation_store_reserve_edges(slot, n.edge_count + 1u64, edge_stride);
    n = unsafe_position<RelationNode>(slot);
    usize idx = n.edge_count;
    n.edge_count = idx + 1u64;
    unsafe_position<RelationNode>(slot) = n;
    return relation_cell(n.edges, idx, u64(edge_stride));
}

extern "C" usize relation_store_push_frame(address store, usize parent, usize reserve_writes) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    usize id = s.frame_count;
    relation_store_reserve_frames(store, id + 1u64);
    s = unsafe_position<RelationStore>(store);
    address writes = address();
    if (reserve_writes > 0u64) {
        writes = alloc_bytes(u64(reserve_writes) * size_of<RelationWrite>());
    }
    unsafe_position<RelationFrame>(relation_cell(s.frames, id, size_of<RelationFrame>())) =
        RelationFrame(parent, writes, 0u64, reserve_writes);
    s.frame_count = id + 1u64;
    unsafe_position<RelationStore>(store) = s;
    return id;
}

extern "C" usize relation_store_pop_empty_frame(address store, usize frame) on cpu {
    RelationStore s = unsafe_position<RelationStore>(store);
    if (frame + 1u64 == s.frame_count) {
        RelationFrame fr = unsafe_position<RelationFrame>(relation_cell(s.frames, frame, size_of<RelationFrame>()));
        if (fr.write_count == 0u64) {
            if (fr.writes != address()) { free_bytes(fr.writes); }
            s.frame_count = frame;
            unsafe_position<RelationStore>(store) = s;
            return WALK_END;
        }
    }
    return frame;
}

extern "C" void relation_store_push_write_fields(address store, usize frame, usize target,
    u32 has_fields, address fields_ptr, usize field_count, address when_false, address when_true) on cpu
{
    address frame_ptr = relation_store_frame_slot(store, frame);
    RelationFrame fr = unsafe_position<RelationFrame>(frame_ptr);
    relation_frame_reserve_writes(frame_ptr, fr.write_count + 1u64);
    fr = unsafe_position<RelationFrame>(frame_ptr);
    usize wi = fr.write_count;
    fr.write_count = wi + 1u64;
    unsafe_position<RelationFrame>(frame_ptr) = fr;
    address dst_fields = address();
    usize fcount = has_fields != 0 ? field_count : 0u64;
    if (fcount > 0u64) {
        u64 bytes = u64(fcount) * size_of<RelationField>();
        dst_fields = alloc_bytes(bytes);
        copy_bytes(dst_fields, fields_ptr, bytes);
    }
    unsafe_position<RelationWrite>(relation_cell(fr.writes, wi, size_of<RelationWrite>())) =
        RelationWrite(target, dst_fields, fcount, fcount, has_fields, 0, when_false, when_true);
}

ResidualWrites relation_residual_writes_build(address src_store, WalkSlice spans) on cpu {
    if (spans.count == 0u64) { return ResidualWrites(address(), 0u64); }
    RelationStore s = unsafe_position<RelationStore>(src_store);
    if (s.frame_count == 0u64) { return ResidualWrites(address(), 0u64); }
    address frames = alloc_zeroed(u64(s.frame_count) * size_of<RelationFrame>());
    usize i = 0u64;
    while (i < spans.count) {
        ResidualWriteSpan sp = unsafe_position<ResidualWriteSpan>(
            relation_cell(spans.data, i, size_of<ResidualWriteSpan>()));
        address dst_fp = relation_cell(frames, sp.frame, size_of<RelationFrame>());
        unsafe_position<RelationFrame>(dst_fp).parent = 1u64;
        usize add_count = sp.end - sp.first;
        if (add_count > 0u64) {
            RelationFrame df = unsafe_position<RelationFrame>(dst_fp);
            relation_frame_reserve_writes(dst_fp, df.write_count + add_count);
            df = unsafe_position<RelationFrame>(dst_fp);
            RelationFrame sf = unsafe_position<RelationFrame>(relation_cell(s.frames, sp.frame, size_of<RelationFrame>()));
            usize k = sp.first;
            while (k < sp.end) {
                address sw_ptr = relation_cell(sf.writes, k, size_of<RelationWrite>());
                RelationWrite sw = unsafe_position<RelationWrite>(sw_ptr);
                address dst_fields = address();
                usize fcount = sw.has_fields != 0 ? sw.field_count : 0u64;
                if (fcount > 0u64) {
                    u64 bytes = u64(fcount) * size_of<RelationField>();
                    dst_fields = alloc_bytes(bytes);
                    copy_bytes(dst_fields, sw.fields, bytes);
                }
                clause_retain(sw.when_false);
                clause_retain(sw.when_true);
                unsafe_position<RelationWrite>(relation_cell(df.writes, df.write_count, size_of<RelationWrite>())) =
                    RelationWrite(sw.target, dst_fields, fcount, fcount, sw.has_fields, 0, sw.when_false, sw.when_true);
                df.write_count += 1u64;
                k += 1u64;
            }
            unsafe_position<RelationFrame>(dst_fp) = df;
        }
        i += 1u64;
    }
    return ResidualWrites(frames, s.frame_count);
}

void relation_residual_writes_drop(address rw_ptr) on cpu {
    ResidualWrites rw = unsafe_position<ResidualWrites>(rw_ptr);
    if (rw.frames == address()) { return; }
    usize f = 0u64;
    while (f < rw.frame_count) {
        RelationFrame fr = unsafe_position<RelationFrame>(relation_cell(rw.frames, f, size_of<RelationFrame>()));
        usize w = 0u64;
        while (w < fr.write_count) {
            drop_relation_write_full(relation_cell(fr.writes, w, size_of<RelationWrite>()));
            w += 1u64;
        }
        if (fr.writes != address()) { free_bytes(fr.writes); }
        f += 1u64;
    }
    free_bytes(rw.frames);
    unsafe_position<ResidualWrites>(rw_ptr) = ResidualWrites(address(), 0u64);
}

extern "C" void relation_residual_drop(address res_ptr, usize edge_stride,
    cfn<void,address> drop_seed, cfn<void,address> drop_edge) on cpu
    requires nonzero(drop_seed) requires nonzero(drop_edge)
{
    ResidualStore rs = unsafe_position<ResidualStore>(res_ptr);
    if (rs.nodes != address()) {
        usize i = 0u64;
        while (i < rs.node_count) {
            ResidualNode rn = unsafe_position<ResidualNode>(relation_cell(rs.nodes, i, size_of<ResidualNode>()));
            if (rn.seeds != address()) {
                drop_seed(rn.seeds);
                free_bytes(rn.seeds);
            }
            if (rn.edges != address()) {
                usize e = 0u64;
                while (e < rn.edge_count) {
                    drop_edge(relation_cell(rn.edges, e, u64(edge_stride)));
                    e += 1u64;
                }
                free_bytes(rn.edges);
            }
            i += 1u64;
        }
        free_bytes(rs.nodes);
    }
    relation_residual_writes_drop(address_of(rs.writes));
    unsafe_position<ResidualStore>(res_ptr) = ResidualStore(address(), 0u64, ResidualWrites(address(), 0u64));
}

extern "C" usize relation_store_clone_frame(address store, usize parent, usize source_frame) on cpu {
    RelationFrame sf = unsafe_position<RelationFrame>(relation_store_frame_slot(store, source_frame));
    usize dst_frame = relation_store_push_frame(store, parent, sf.write_count);
    usize w = 0u64;
    while (w < sf.write_count) {
        // Re-fetch source frame pointer in case frames array reallocated.
        RelationFrame cur_sf = unsafe_position<RelationFrame>(relation_store_frame_slot(store, source_frame));
        address sw_ptr = relation_cell(cur_sf.writes, w, size_of<RelationWrite>());
        RelationWrite sw = unsafe_position<RelationWrite>(sw_ptr);
        relation_store_alloc_write_copy(store, dst_frame, sw_ptr, sw.target, address(), 0u64, 2);
        clause_retain(sw.when_false);
        clause_retain(sw.when_true);
        w += 1u64;
    }
    return dst_frame;
}

ConditionOrderRoots write_condition_roots(address w_ptr) on cpu {
    u64 base = address_bits(w_ptr);
    return ConditionOrderRoots(unsafe_address(base + WRITE_WHEN_OFFSET), unsafe_address(base + WRITE_TRUE_OFFSET));
}

i32 compare_relation_write_shape(address left_write, address right_write) on cpu {
    RelationWrite a = unsafe_position<RelationWrite>(left_write);
    RelationWrite b = unsafe_position<RelationWrite>(right_write);
    if (a.has_fields != b.has_fields) { return a.has_fields < b.has_fields ? i32(-1) : i32(1); }
    if (a.has_fields != 0) {
        if (a.field_count != b.field_count) { return a.field_count < b.field_count ? i32(-1) : i32(1); }
        usize i = 0u64;
        while (i < a.field_count) {
            u32 wa = unsafe_position<RelationField>(relation_cell(a.fields, i, size_of<RelationField>())).word;
            u32 wb = unsafe_position<RelationField>(relation_cell(b.fields, i, size_of<RelationField>())).word;
            if (wa != wb) { return wa < wb ? i32(-1) : i32(1); }
            i += 1u64;
        }
    }
    return compare_proof_condition(write_condition_roots(left_write), write_condition_roots(right_write));
}

i32 compare_relation_write(address left_write, address right_write, bool ordered) on cpu {
    RelationWrite a = unsafe_position<RelationWrite>(left_write);
    RelationWrite b = unsafe_position<RelationWrite>(right_write);
    if (a.target != b.target) { return a.target < b.target ? i32(-1) : i32(1); }
    if (a.has_fields != b.has_fields) { return a.has_fields < b.has_fields ? i32(-1) : i32(1); }
    if (a.has_fields != 0) {
        if (!ordered && a.field_count != b.field_count) { return i32(1); }
        usize limit = a.field_count < b.field_count ? a.field_count : b.field_count;
        usize i = 0u64;
        while (i < limit) {
            RelationField fa = unsafe_position<RelationField>(relation_cell(a.fields, i, size_of<RelationField>()));
            RelationField fb = unsafe_position<RelationField>(relation_cell(b.fields, i, size_of<RelationField>()));
            if (fa.word != fb.word) { return fa.word < fb.word ? i32(-1) : i32(1); }
            if (fa.value != fb.value) { return fa.value < fb.value ? i32(-1) : i32(1); }
            i += 1u64;
        }
        if (a.field_count != b.field_count) { return a.field_count < b.field_count ? i32(-1) : i32(1); }
    }
    if (!ordered) {
        return equal_condition_structure(write_condition_roots(left_write), write_condition_roots(right_write))
            ? i32(0) : i32(1);
    }
    return compare_proof_condition(write_condition_roots(left_write), write_condition_roots(right_write));
}

i32 compare_relation_frame(address left_frame, address right_frame, bool ordered) on cpu {
    RelationFrame a = unsafe_position<RelationFrame>(left_frame);
    RelationFrame b = unsafe_position<RelationFrame>(right_frame);
    if (a.parent != b.parent) {
        if (a.parent == WALK_END) { return i32(-1); }
        if (b.parent == WALK_END) { return i32(1); }
        return a.parent < b.parent ? i32(-1) : i32(1);
    }
    if (!ordered && a.write_count != b.write_count) { return i32(1); }
    usize limit = a.write_count < b.write_count ? a.write_count : b.write_count;
    usize i = 0u64;
    while (i < limit) {
        i32 ord = compare_relation_write(
            relation_cell(a.writes, i, size_of<RelationWrite>()),
            relation_cell(b.writes, i, size_of<RelationWrite>()), ordered);
        if (ord != i32(0)) { return ord; }
        i += 1u64;
    }
    if (a.write_count != b.write_count) { return a.write_count < b.write_count ? i32(-1) : i32(1); }
    return i32(0);
}

i32 compare_relation_variables(RelationStore a, RelationStore b, bool ordered) on cpu {
    if (!ordered) {
        if (a.var_count != b.var_count) { return i32(1); }
        if (a.var_count == 0u64) { return i32(0); }
        usize limit = a.node_count < b.node_count ? a.node_count : b.node_count;
        usize i = 0u64;
        usize seen = 0u64;
        while (i < limit) {
            u32 va = unsafe_position<RelationNode>(relation_cell(a.nodes, i, size_of<RelationNode>())).is_variable;
            u32 vb = unsafe_position<RelationNode>(relation_cell(b.nodes, i, size_of<RelationNode>())).is_variable;
            if (va != vb) { return i32(1); }
            if (va != 0) { seen += 1u64; }
            i += 1u64;
        }
        return seen == a.var_count ? i32(0) : i32(1);
    }
    if (a.var_count == 0u64 && b.var_count == 0u64) { return i32(0); }
    usize rem_a = a.var_count;
    usize rem_b = b.var_count;
    usize i = 0u64;
    while (rem_a > 0u64 || rem_b > 0u64) {
        u32 va = i < a.node_count
            ? unsafe_position<RelationNode>(relation_cell(a.nodes, i, size_of<RelationNode>())).is_variable : 0;
        u32 vb = i < b.node_count
            ? unsafe_position<RelationNode>(relation_cell(b.nodes, i, size_of<RelationNode>())).is_variable : 0;
        if (va != vb) {
            if (va != 0) { return rem_b == 0u64 ? i32(1) : i32(-1); }
            return rem_a == 0u64 ? i32(-1) : i32(1);
        }
        if (va != 0) { rem_a -= 1u64; rem_b -= 1u64; }
        i += 1u64;
    }
    return i32(0);
}

i32 compare_relation_node(RelationStore a, RelationStore b, usize id, bool ordered, RelationCompareOps ops) on cpu
    requires nonzero(ops.seed) requires nonzero(ops.edge)
{
    if (ops.seed_stride != 0u64) {
        i32 ord = ops.seed(relation_cell(a.seeds, id, u64(ops.seed_stride)),
            relation_cell(b.seeds, id, u64(ops.seed_stride)));
        if (ord != i32(0)) { return ord; }
    }
    RelationNode na = unsafe_position<RelationNode>(relation_cell(a.nodes, id, size_of<RelationNode>()));
    RelationNode nb = unsafe_position<RelationNode>(relation_cell(b.nodes, id, size_of<RelationNode>()));
    if (!ordered && na.edge_count != nb.edge_count) { return i32(1); }
    usize limit = na.edge_count < nb.edge_count ? na.edge_count : nb.edge_count;
    usize e = 0u64;
    while (e < limit) {
        i32 ord = ops.edge(relation_cell(na.edges, e, u64(ops.edge_stride)),
            relation_cell(nb.edges, e, u64(ops.edge_stride)));
        if (ord != i32(0)) { return ord; }
        e += 1u64;
    }
    if (na.edge_count != nb.edge_count) { return na.edge_count < nb.edge_count ? i32(-1) : i32(1); }
    return i32(0);
}

extern "C" i32 relation_store_compare(address left, address right, u32 mode,
    RelationCompareOps ops) on cpu
    requires nonzero(ops.seed) requires nonzero(ops.edge) requires nonzero(ops.inputs)
{
    if (left == right) { return i32(0); }
    RelationStore a = unsafe_position<RelationStore>(left);
    RelationStore b = unsafe_position<RelationStore>(right);
    bool ordered = mode == 1;
    bool prefix = mode == 2;
    if (prefix) {
        if (a.node_count > b.node_count || a.frame_count != b.frame_count) { return i32(1); }
    } else {
        if (a.node_count != b.node_count) { return a.node_count < b.node_count ? i32(-1) : i32(1); }
        if (a.frame_count != b.frame_count) { return a.frame_count < b.frame_count ? i32(-1) : i32(1); }
    }
    i32 ord = compare_relation_variables(a, b, ordered);
    if (ord != i32(0)) { return ord; }

    ord = ops.inputs(ops.left_inputs, ops.right_inputs);
    if (ord != i32(0)) { return ord; }

    usize fi = a.frame_count;
    while (fi != 0u64) {
        fi -= 1u64;
        ord = compare_relation_frame(
            relation_cell(a.frames, fi, size_of<RelationFrame>()),
            relation_cell(b.frames, fi, size_of<RelationFrame>()), ordered);
        if (ord != i32(0)) { return ord; }
    }

    usize ni = a.node_count;
    while (ni != 0u64) {
        ni -= 1u64;
        ord = compare_relation_node(a, b, ni, ordered, ops);
        if (ord != i32(0)) { return ord; }
    }
    return i32(0);
}

extern "C" void relation_store_write(address store, address output, RelationWriteOps ops) on cpu
    requires nonzero(ops.write_seed) requires nonzero(ops.write_edge) requires nonzero(ops.append)
{
    RelationStore s = unsafe_position<RelationStore>(store);
    wide(u64(s.node_count), output, ops.append);
    usize i = 0u64;
    while (i < s.node_count) {
        ops.write_seed(relation_cell(s.seeds, i, u64(ops.seed_stride)), output);
        RelationNode n = unsafe_position<RelationNode>(relation_cell(s.nodes, i, size_of<RelationNode>()));
        wide(u64(n.edge_count), output, ops.append);
        usize e = 0u64;
        while (e < n.edge_count) {
            ops.write_edge(relation_cell(n.edges, e, u64(ops.edge_stride)), output);
            e += 1u64;
        }
        i += 1u64;
    }

    wide(u64(s.var_count), output, ops.append);
    i = 0u64;
    while (i < s.node_count) {
        if (unsafe_position<RelationNode>(relation_cell(s.nodes, i, size_of<RelationNode>())).is_variable != 0) {
            wide(u64(i), output, ops.append);
        }
        i += 1u64;
    }

    wide(u64(s.frame_count), output, ops.append);
    usize f = 0u64;
    while (f < s.frame_count) {
        RelationFrame fr = unsafe_position<RelationFrame>(relation_cell(s.frames, f, size_of<RelationFrame>()));
        if (fr.parent == WALK_END) {
            byte(u8(0), output, ops.append);
        } else {
            byte(u8(1), output, ops.append);
            wide(u64(fr.parent), output, ops.append);
        }
        wide(u64(fr.write_count), output, ops.append);
        usize w = 0u64;
        while (w < fr.write_count) {
            address w_ptr = relation_cell(fr.writes, w, size_of<RelationWrite>());
            RelationWrite wr = unsafe_position<RelationWrite>(w_ptr);
            wide(u64(wr.target), output, ops.append);
            if (wr.has_fields == 0) {
                byte(u8(0), output, ops.append);
            } else {
                byte(u8(1), output, ops.append);
                wide(u64(wr.field_count), output, ops.append);
                usize k = 0u64;
                while (k < wr.field_count) {
                    RelationField rf = unsafe_position<RelationField>(relation_cell(wr.fields, k, size_of<RelationField>()));
                    word(rf.word, output, ops.append);
                    wide(u64(rf.value), output, ops.append);
                    k += 1u64;
                }
            }
            write_proof_condition(unsafe_address(address_bits(w_ptr) + WRITE_WHEN_OFFSET), output, ops.append);
            w += 1u64;
        }
        f += 1u64;
    }
}

extern "C" ReadStatus relation_store_read(Bytes input, inout u64 position, address context,
    address store, inout u32 invalid_variable, RelationReadOps ops) on cpu
    requires nonzero(ops.init_seed) requires nonzero(ops.read_seed) requires nonzero(ops.drop_seed)
    requires nonzero(ops.init_edge) requires nonzero(ops.read_edge) requires nonzero(ops.drop_edge)
    requires nonzero(ops.read_condition)
{
    invalid_variable = 0;
    ReadValue ncount = fixed_value(input, position, 8);
    if (ncount.status != ReadStatus::Success) { return ncount.status; }
    if (ncount.value > 0u64) {
        relation_store_reserve_nodes(store, usize(ncount.value), ops.seed_stride);
    }
    usize i = 0u64;
    while (i < usize(ncount.value)) {
        address seed_slot = relation_store_seed_slot(store, i, ops.seed_stride);
        ops.init_seed(seed_slot);
        ReadStatus st = ops.read_seed(context, seed_slot);
        if (st != ReadStatus::Success) {
            ops.drop_seed(seed_slot);
            return st;
        }
        address node_slot = relation_store_node_slot(store, i);
        unsafe_position<RelationNode>(node_slot) = RelationNode(address(), 0u64, 0u64, 0, 0);
        unsafe_position<RelationStore>(store).node_count = i + 1u64;

        ReadValue ecount = fixed_value(input, position, 8);
        if (ecount.status != ReadStatus::Success) { return ecount.status; }
        if (ecount.value > 0u64) {
            relation_store_reserve_edges(node_slot, usize(ecount.value), ops.edge_stride);
            usize e = 0u64;
            while (e < usize(ecount.value)) {
                address e_slot = relation_cell(unsafe_position<RelationNode>(node_slot).edges, e, u64(ops.edge_stride));
                ops.init_edge(e_slot);
                ReadStatus est = ops.read_edge(context, e_slot);
                if (est != ReadStatus::Success) {
                    ops.drop_edge(e_slot);
                    return est;
                }
                unsafe_position<RelationNode>(node_slot).edge_count = e + 1u64;
                e += 1u64;
            }
        }
        i += 1u64;
    }

    ReadValue vcount = fixed_value(input, position, 8);
    if (vcount.status != ReadStatus::Success) { return vcount.status; }
    usize vi = 0u64;
    while (vi < usize(vcount.value)) {
        ReadValue vid = fixed_value(input, position, 8);
        if (vid.status != ReadStatus::Success) { return vid.status; }
        if (usize(vid.value) >= unsafe_position<RelationStore>(store).node_count) {
            invalid_variable = 1;
        } else {
            relation_store_set_variable(store, usize(vid.value));
        }
        vi += 1u64;
    }

    ReadValue fcount = fixed_value(input, position, 8);
    if (fcount.status != ReadStatus::Success) { return fcount.status; }
    if (fcount.value > 0u64) {
        relation_store_reserve_frames(store, usize(fcount.value));
    }
    usize fi = 0u64;
    while (fi < usize(fcount.value)) {
        ReadValue has_parent = read_boolean(input, position);
        if (has_parent.status != ReadStatus::Success) { return has_parent.status; }
        usize parent = WALK_END;
        if (has_parent.value != 0u64) {
            ReadValue pval = fixed_value(input, position, 8);
            if (pval.status != ReadStatus::Success) { return pval.status; }
            parent = usize(pval.value);
        }
        ReadValue wcount = fixed_value(input, position, 8);
        if (wcount.status != ReadStatus::Success) { return wcount.status; }
        usize fid = relation_store_push_frame(store, parent, usize(wcount.value));
        usize wi = 0u64;
        while (wi < usize(wcount.value)) {
            ReadValue target = fixed_value(input, position, 8);
            if (target.status != ReadStatus::Success) { return target.status; }
            ReadValue has_fields = read_boolean(input, position);
            if (has_fields.status != ReadStatus::Success) { return has_fields.status; }
            address fields = address();
            usize flen = 0u64;
            if (has_fields.value != 0u64) {
                ReadValue fc = fixed_value(input, position, 8);
                if (fc.status != ReadStatus::Success) { return fc.status; }
                flen = usize(fc.value);
                if (flen > 0u64) {
                    fields = alloc_bytes(u64(flen) * size_of<RelationField>());
                    usize ki = 0u64;
                    while (ki < flen) {
                        ReadValue fw = fixed_value(input, position, 4);
                        if (fw.status != ReadStatus::Success) { free_bytes(fields); return fw.status; }
                        ReadValue fv = fixed_value(input, position, 8);
                        if (fv.status != ReadStatus::Success) { free_bytes(fields); return fv.status; }
                        unsafe_position<RelationField>(relation_cell(fields, ki, size_of<RelationField>())) =
                            RelationField(u32(fw.value), 0, usize(fv.value));
                        ki += 1u64;
                    }
                }
            }
            address frame_ptr = relation_store_frame_slot(store, fid);
            RelationFrame fr = unsafe_position<RelationFrame>(frame_ptr);
            address w_ptr = relation_cell(fr.writes, wi, size_of<RelationWrite>());
            unsafe_position<RelationWrite>(w_ptr) = RelationWrite(
                usize(target.value), fields, flen, flen, u32(has_fields.value), 0, address(), address());
            ReadStatus cst = ops.read_condition(context, unsafe_address(address_bits(w_ptr) + WRITE_WHEN_OFFSET));
            if (cst != ReadStatus::Success) {
                if (fields != address()) { free_bytes(fields); }
                return cst;
            }
            unsafe_position<RelationFrame>(frame_ptr).write_count = wi + 1u64;
            wi += 1u64;
        }
        fi += 1u64;
    }
    return ReadStatus::Success;
}

WalkSlice relation_view_edges_slice(address view_ptr, usize id) on cpu {
    RelationStoreView v = unsafe_position<RelationStoreView>(view_ptr);
    RelationStore base = unsafe_position<RelationStore>(v.base);
    if (id >= base.node_count) {
        RelationNode tn = unsafe_position<RelationNode>(
            relation_cell(v.tail_nodes, id - base.node_count, size_of<RelationNode>()));
        return WalkSlice(tn.edges, tn.edge_count);
    }
    if (v.residual != address()) {
        ResidualStore rs = unsafe_position<ResidualStore>(v.residual);
        if (rs.nodes != address() && id < rs.node_count) {
            ResidualNode rn = unsafe_position<ResidualNode>(relation_cell(rs.nodes, id, size_of<ResidualNode>()));
            if (rn.has_edges != 0) { return WalkSlice(rn.edges, rn.edge_count); }
        }
    }
    return relation_store_edges_slice(v.base, id);
}

address relation_view_seed_slot(address view_ptr, usize id, usize seed_stride) on cpu {
    RelationStoreView v = unsafe_position<RelationStoreView>(view_ptr);
    RelationStore base = unsafe_position<RelationStore>(v.base);
    if (id >= base.node_count) {
        return relation_cell(v.tail_seeds, id - base.node_count, u64(seed_stride));
    }
    if (v.residual != address()) {
        ResidualStore rs = unsafe_position<ResidualStore>(v.residual);
        if (rs.nodes != address() && id < rs.node_count) {
            ResidualNode rn = unsafe_position<ResidualNode>(relation_cell(rs.nodes, id, size_of<ResidualNode>()));
            if (rn.seeds != address()) { return rn.seeds; }
        }
    }
    return relation_store_seed_slot(v.base, id, seed_stride);
}

WalkFrame relation_view_frame_walk(address view_ptr, usize id) on cpu {
    RelationStoreView v = unsafe_position<RelationStoreView>(view_ptr);
    RelationFrame orig = unsafe_position<RelationFrame>(relation_store_frame_slot(v.base, id));
    if (v.residual != address()) {
        ResidualWrites rw = unsafe_position<ResidualStore>(v.residual).writes;
        if (rw.frames != address() && id < rw.frame_count) {
            RelationFrame ov = unsafe_position<RelationFrame>(relation_cell(rw.frames, id, size_of<RelationFrame>()));
            if (ov.parent != 0u64) {
                return WalkFrame(orig.parent, WalkSlice(ov.writes, ov.write_count));
            }
        }
    }
    return WalkFrame(orig.parent, WalkSlice(orig.writes, orig.write_count));
}

bool relation_store_borrow_empty(address borrow) on cpu {
    OrderedTree t0 = unsafe_position<OrderedTree>(borrow);
    OrderedTree t1 = unsafe_position<OrderedTree>(unsafe_address(address_bits(borrow) + size_of<OrderedTree>()));
    OrderedTree t2 = unsafe_position<OrderedTree>(unsafe_address(address_bits(borrow) + size_of<OrderedTree>() * 2u64));
    OrderedTree t3 = unsafe_position<OrderedTree>(unsafe_address(address_bits(borrow) + size_of<OrderedTree>() * 3u64));
    return t0.count == 0u64 && t1.count == 0u64 && t2.count == 0u64 && t3.count == 0u64;
}
