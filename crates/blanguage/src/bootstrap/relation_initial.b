module bootstrap.relation_initial;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.condition_slots;
import bootstrap.borrow_storage;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;

const u32 OP_INITIAL_TAG = 8;
const u32 ORIGIN_EXTERNAL_TAG = 4;
const u32 ORIGIN_POSITION_TAG = 5;
const u32 COV_DISJOINT = 0;
const u32 COV_COMPLETE = 2;

u32 read_u32(address base, usize offset) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(base) + offset));
}

usize read_usize(address base, usize offset) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(base) + offset));
}

address read_addr(address base, usize offset) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(base) + offset));
}

bool clause_is_always(address clause) on cpu {
    if (unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Facts) { return false; }
    return unsafe_position<OrderedTree>(query_facts_read(clause)).count == 0u64;
}

bool clause_is_impossible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind == StoredClauseKind::Impossible;
}

address clause_always_handle() on cpu {
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    return clause_facts(address_of(empty));
}

bool valid_merge(BorrowEdgeMerge m) on cpu {
    return m.compare != cfn<i32,address,address>()
        && m.key != cfn<void,address,address>();
}

address select_read_path_query(address left, address right, u32 left_proven,
    cfn<u32,address> query) on cpu requires nonzero(query)
{
    address selected = combine_clause_both(left, right);
    StoredClause condition = unsafe_position<StoredClause>(selected);
    if (condition.kind == StoredClauseKind::Facts || (left_proven != 0 && selected == left)) { return selected; }
    if (condition.kind != StoredClauseKind::Impossible && query(address_of(selected)) != 0) {
        return selected;
    }
    clause_release(selected);
    return address();
}

void merge_replay_clause(inout address total, address selected) on cpu {
    if (total == selected || clause_is_always(total)) { return; }
    if (clause_is_impossible(total) || clause_is_always(selected)) {
        clause_retain(selected);
        clause_release(total);
        total = selected;
        return;
    }
    address combined = combine_clause_either(total, selected);
    clause_release(total);
    total = combined;
}

void reserve_residual_edges(address rn_ptr, usize need, usize edge_stride) on cpu {
    ResidualNode rn = unsafe_position<ResidualNode>(rn_ptr);
    if (need <= rn.edge_cap) { return; }
    usize cap = rn.edge_cap == 0u64 ? 4u64 : rn.edge_cap * 2u64;
    while (cap < need) { cap *= 2u64; }
    u64 bytes = u64(cap) * u64(edge_stride);
    rn.edges = rn.edges == address() ? alloc_bytes(bytes) : realloc_bytes(rn.edges, bytes);
    rn.edge_cap = cap;
    unsafe_position<ResidualNode>(rn_ptr) = rn;
}

address push_residual_edge_slot(address rn_ptr, usize edge_stride) on cpu {
    ResidualNode rn = unsafe_position<ResidualNode>(rn_ptr);
    reserve_residual_edges(rn_ptr, rn.edge_count + 1u64, edge_stride);
    rn = unsafe_position<ResidualNode>(rn_ptr);
    usize idx = rn.edge_count;
    rn.edge_count = idx + 1u64;
    unsafe_position<ResidualNode>(rn_ptr) = rn;
    return relation_cell(rn.edges, idx, u64(edge_stride));
}

usize find_first_initial_edge(WalkSlice edges, usize edge_stride, usize edge_op) on cpu {
    usize i = 0u64;
    while (i < edges.count) {
        if (read_u32(relation_cell(edges.data, i, u64(edge_stride)), edge_op) == OP_INITIAL_TAG) {
            return i;
        }
        i += 1u64;
    }
    return WALK_END;
}

address relation_path_clause_handle(address edge_ptr, usize edge_when) on cpu {
    address path_ptr = unsafe_address(address_bits(edge_ptr) + u64(edge_when));
    u32 tag = read_u32(path_ptr, 0u64);
    return tag == 0 ? read_addr(path_ptr, 8u64) : read_addr(path_ptr, 16u64);
}

struct PathCondition {
    address no;
    address yes;
};

PathCondition relation_path_condition_handles(address edge_ptr, usize edge_when) on cpu {
    address path_ptr = unsafe_address(address_bits(edge_ptr) + u64(edge_when));
    u32 tag = read_u32(path_ptr, 0u64);
    if (tag == 0) {
        address yes = read_addr(path_ptr, 8u64);
        address no = negate_graph(unsafe_address(address_bits(path_ptr) + 8u64));
        clause_retain(yes);
        return PathCondition(no, yes);
    }
    address no = read_addr(path_ptr, 8u64);
    address yes = read_addr(path_ptr, 16u64);
    clause_retain(no);
    clause_retain(yes);
    return PathCondition(no, yes);
}

void push_initial_value(address buf_ptr, usize from, address path) on cpu {
    Rows rows = unsafe_position<Rows>(buf_ptr);
    if (!reserve_one(rows, size_of<InitialValue>())) { return; }
    unsafe_position<InitialValue>(relation_cell(rows.data, rows.count, size_of<InitialValue>())) =
        InitialValue(from, path);
    rows.count += 1u64;
    unsafe_position<Rows>(buf_ptr) = rows;
}

void push_initial_span_raw(inout address data, inout usize count, inout usize cap,
    usize edge, usize end) on cpu
{
    Rows rows = Rows(data, u64(count), u64(cap));
    if (!reserve_one(rows, size_of<InitialSpan>())) { return; }
    unsafe_position<InitialSpan>(relation_cell(rows.data, rows.count, size_of<InitialSpan>())) =
        InitialSpan(edge, end);
    rows.count += 1u64;
    data = rows.data;
    count = usize(rows.count);
    cap = usize(rows.capacity);
}

void flush_initial_emits(address emits_data, usize emit_count, u32 mode,
    address earlier_no, address earlier_yes, address exec_no, address exec_yes,
    address out_sources, address out_rn, address out_vals, address host_ptr) on cpu
{
    if (emit_count == 0u64) { return; }
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;
    usize src_cond = unsafe_position<RelationQueryHost>(host_ptr).source_condition;
    BorrowEdgeMerge clone_merge = unsafe_position<RelationQueryHost>(host_ptr).source_clone_merge;
    address ext_origin = unsafe_position<RelationQueryHost>(host_ptr).external_origin;
    RelationLayout layout = unsafe_position<RelationQueryHost>(host_ptr).layout;
    usize i = 0u64;
    while (i < emit_count) {
        address item_ptr = relation_cell(emits_data, i, size_of<InitialValue>());
        InitialValue item = unsafe_position<InitialValue>(item_ptr);
        if (item.from == WALK_END) {
            if (src_stride != 0u64 && valid_merge(clone_merge)) {
                address when = combine_clause_both(item.path, earlier_yes);
                BorrowEdgeGroup grp = BorrowEdgeGroup(out_sources, src_stride, src_cond);
                merge_borrow_edge(grp, ext_origin, address_of(when), BorrowEdgeMode::Union, clone_merge);
                clause_release(when);
            }
        } else if (mode == 1) {
            address path_slot = relation_cell(item_ptr, 1u64, size_of<usize>());
            address neg_sel = negate_graph(path_slot);
            address vis_no = combine_clause_either(earlier_no, neg_sel);
            clause_release(neg_sel);
            address vis_yes = combine_clause_both(earlier_yes, item.path);
            address final_no = combine_clause_either(vis_no, exec_no);
            clause_release(vis_no);
            address final_yes = combine_clause_both(vis_yes, exec_yes);
            clause_release(vis_yes);
            address slot = push_residual_edge_slot(out_rn, layout.edge_stride);
            relation_init_identity_edge(slot, layout, item.from, final_no, final_yes);
        } else {
            address when = combine_clause_both(earlier_yes, item.path);
            push_initial_value(out_vals, item.from, when);
        }
        clause_release(item.path);
        i += 1u64;
    }
}

bool any_field_overlaps(address cov_buf, usize field_count) on cpu {
    usize fi = 0u64;
    while (fi < field_count) {
        if (unsafe_position<u32>(relation_cell(cov_buf, fi, size_of<u32>())) != COV_DISJOINT) {
            return true;
        }
        fi += 1u64;
    }
    return false;
}

bool initial_write_blocks(address target_tree, address write_ptr, address origin, address path_clause,
    usize source_stride, usize source_condition, cfn<u32,address> q,
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn) on cpu
    requires nonzero(q) requires nonzero(eval_fn)
{
    if (unsafe_position<OrderedTree>(target_tree).count == 0u64) { return false; }
    RelationWrite w = unsafe_position<RelationWrite>(write_ptr);
    address base = combine_clause_both(path_clause, w.when_true);
    if (clause_possible(address_of(base), q) == 0) {
        clause_release(base);
        return false;
    }
    bool opaque = w.has_fields == 0;
    address cov_buf = (!opaque && w.field_count > 0u64)
        ? alloc_bytes(u64(w.field_count) * size_of<u32>()) : address();
    bool blocked = false;
    FactCursor rows = ordered_tree_cursor(target_tree, source_stride);
    while (true) {
        address entry = ordered_tree_step(target_tree, source_stride, address_of(rows), 0);
        if (entry == address()) { break; }
        u32 tag = read_u32(entry, 0u64);
        if (tag != ORIGIN_EXTERNAL_TAG && tag != ORIGIN_POSITION_TAG) { continue; }
        address entry_when = read_addr(entry, source_condition);
        address selected = combine_clause_both(base, entry_when);
        if (selected != base && clause_possible(address_of(selected), q) == 0) {
            clause_release(selected);
            continue;
        }
        if (tag == ORIGIN_EXTERNAL_TAG) {
            blocked = true;
        } else if (eval_fn(origin, 0, address(), entry, w.fields, w.field_count,
            address_of(selected), opaque ? 3 : 2, cov_buf) != 0)
        {
            blocked = opaque || any_field_overlaps(cov_buf, w.field_count);
        }
        clause_release(selected);
        if (blocked) { break; }
    }
    if (cov_buf != address()) { free_bytes(cov_buf); }
    clause_release(base);
    return blocked;
}

void merge_clause_slot(address slot_ptr, address selected) on cpu {
    address prev = unsafe_position<address>(slot_ptr);
    address next = combine_clause_either(prev, selected);
    clause_release(prev);
    unsafe_position<address>(slot_ptr) = next;
}

bool collect_initial_entry(bool emit_ext, address fields, usize field_count, address cov_buf,
    address selected, address emits_data, inout usize emit_count, address hit_ptr) on cpu
{
    bool covered = false;
    bool matched = false;
    usize count = emit_ext ? 1u64 : field_count;
    usize fi = 0u64;
    while (fi < count) {
        u32 cov = emit_ext ? 1 : unsafe_position<u32>(relation_cell(cov_buf, fi, size_of<u32>()));
        if (cov != COV_DISJOINT) {
            usize fval = (emit_ext || cov != COV_COMPLETE) ? WALK_END
                : unsafe_position<RelationField>(relation_cell(fields, fi, size_of<RelationField>())).value;
            clause_retain(selected);
            unsafe_position<InitialValue>(relation_cell(emits_data, emit_count, size_of<InitialValue>())) =
                InitialValue(fval, selected);
            emit_count += 1u64;
            if (!emit_ext) {
                matched = true;
                if (cov == COV_COMPLETE) { covered = true; }
            }
        }
        fi += 1u64;
    }
    if (matched) { merge_clause_slot(hit_ptr, selected); }
    return covered;
}

usize collect_initial_write(address target_tree, address write_ptr, address origin,
    address path_clause, address emits_data, address hit_ptr, address miss_ptr,
    usize source_stride, usize source_condition, cfn<u32,address> q,
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn) on cpu
    requires nonzero(q) requires nonzero(eval_fn)
{
    if (unsafe_position<OrderedTree>(target_tree).count == 0u64) { return 0u64; }
    RelationWrite w = unsafe_position<RelationWrite>(write_ptr);
    bool opaque = w.has_fields == 0;
    address base = combine_clause_both(path_clause, w.when_true);
    if (clause_possible(address_of(base), q) == 0) {
        clause_release(base);
        return 0u64;
    }
    usize emit_count = 0u64;
    address cov_buf = (!opaque && w.field_count > 0u64)
        ? alloc_bytes(u64(w.field_count) * size_of<u32>()) : address();
    FactCursor rows = ordered_tree_cursor(target_tree, source_stride);
    while (true) {
        address entry = ordered_tree_step(target_tree, source_stride, address_of(rows), 0);
        if (entry == address()) { break; }
        u32 tag = read_u32(entry, 0u64);
        if (opaque && tag != ORIGIN_EXTERNAL_TAG && tag != ORIGIN_POSITION_TAG) { continue; }
        address entry_when = read_addr(entry, source_condition);
        address selected = combine_clause_both(base, entry_when);
        if (selected != base && clause_possible(address_of(selected), q) == 0) {
            clause_release(selected);
            continue;
        }
        bool covered = false;
        bool emit_ext = tag == ORIGIN_EXTERNAL_TAG;
        bool emit_fields = false;
        if (!emit_ext && tag == ORIGIN_POSITION_TAG
            && eval_fn(origin, 0, address(), entry, w.fields, w.field_count,
                address_of(selected), opaque ? 3 : 2, cov_buf) != 0)
        {
            if (opaque) { emit_ext = true; } else { emit_fields = true; }
        }
        if (emit_ext || emit_fields) {
            covered = collect_initial_entry(emit_ext, w.fields, w.field_count, cov_buf,
                selected, emits_data, emit_count, hit_ptr);
        }
        if (!opaque && !covered) { merge_clause_slot(miss_ptr, selected); }
        clause_release(selected);
    }
    if (cov_buf != address()) { free_bytes(cov_buf); }
    clause_release(base);
    return emit_count;
}

bool relation_replay_initial_check(address store, address plan_ptr, address edge_ptr,
    address host_ptr) on cpu
{
    RelationQueryHost h = unsafe_position<RelationQueryHost>(host_ptr);
    cfn<WalkEdge,address,usize> walk_fn = h.edge_walk;
    cfn<u32,address> q = h.condition_query;
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn = h.eval_target_fields;
    if (walk_fn == cfn<WalkEdge,address,usize>() || q == cfn<u32,address>()
        || eval_fn == cfn<u32,address,u32,address,address,address,usize,address,u32,address>())
    {
        return true;
    }
    if (read_u32(edge_ptr, h.layout.edge_op) != OP_INITIAL_TAG) { return true; }
    usize frame = walk_fn(edge_ptr, 0u64).frame;
    address origin = unsafe_address(address_bits(edge_ptr) + u64(h.layout.edge_op) + u64(h.op_origin_offset));
    address path_clause = relation_path_clause_handle(edge_ptr, h.layout.edge_when);
    usize at = frame;
    while (at != WALK_END) {
        RelationFrame current = unsafe_position<RelationFrame>(relation_store_frame_slot(store, at));
        usize remaining = current.write_count;
        while (remaining != 0u64) {
            remaining -= 1u64;
            address w_ptr = relation_cell(current.writes, remaining, size_of<RelationWrite>());
            address target_tree = plan_value_slot(plan_ptr, unsafe_position<RelationWrite>(w_ptr).target);
            if (initial_write_blocks(target_tree, w_ptr, origin, path_clause,
                h.source_stride, h.source_condition, q, eval_fn))
            {
                return false;
            }
        }
        at = current.parent;
    }
    return true;
}

struct WriteEmits {
    address data;
    usize count;
    address earlier_no;
    address earlier_yes;
};

struct InitialBatches {
    address data;
    usize count;
    address earlier_no;
    address earlier_yes;
};

void push_write_emits(inout address data, inout usize count, inout usize cap,
    address emits_data, usize emit_count, address earlier_no, address earlier_yes) on cpu
{
    Rows rows = Rows(data, u64(count), u64(cap));
    if (!reserve_one(rows, size_of<WriteEmits>())) { return; }
    unsafe_position<WriteEmits>(relation_cell(rows.data, usize(rows.count), size_of<WriteEmits>())) =
        WriteEmits(emits_data, emit_count, earlier_no, earlier_yes);
    rows.count += 1u64;
    data = rows.data;
    count = usize(rows.count);
    cap = usize(rows.capacity);
}

InitialBatches collect_initial_batches(address store, address plan_ptr, usize frame,
    address origin, address path_clause, usize src_stride, usize src_cond,
    cfn<u32,address> q,
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn) on cpu
    requires nonzero(q) requires nonzero(eval_fn)
{
    address earlier_no = clause_impossible();
    address earlier_yes = clause_always_handle();
    address hit_ptr = alloc_bytes(size_of<address>());
    address miss_ptr = alloc_bytes(size_of<address>());
    address batch_data = address();
    usize batch_count = 0u64;
    usize batch_cap = 0u64;

    usize at = frame;
    usize remaining = 0u64;
    while (at != WALK_END) {
        RelationFrame current = unsafe_position<RelationFrame>(relation_store_frame_slot(store, at));
        if (remaining == 0u64) {
            if (current.write_count == 0u64) {
                at = current.parent;
                continue;
            }
            remaining = current.write_count;
        }
        remaining -= 1u64;
        address w_ptr = relation_cell(current.writes, remaining, size_of<RelationWrite>());
        RelationWrite w = unsafe_position<RelationWrite>(w_ptr);
        address target_tree = plan_value_slot(plan_ptr, w.target);
        usize tree_count = unsafe_position<OrderedTree>(target_tree).count;
        usize per_entry = (w.has_fields == 0 || w.field_count == 0u64) ? 1u64 : w.field_count;
        usize need = tree_count * per_entry;
        address emits_data = need != 0u64 ? alloc_bytes(u64(need) * size_of<InitialValue>()) : address();
        unsafe_position<address>(hit_ptr) = clause_impossible();
        unsafe_position<address>(miss_ptr) = clause_impossible();
        usize emit_count = collect_initial_write(target_tree, w_ptr, origin, path_clause,
            emits_data, hit_ptr, miss_ptr, src_stride, src_cond, q, eval_fn);
        if (emit_count != 0u64) {
            clause_retain(earlier_no);
            clause_retain(earlier_yes);
            push_write_emits(batch_data, batch_count, batch_cap,
                emits_data, emit_count, earlier_no, earlier_yes);
        } else if (emits_data != address()) {
            free_bytes(emits_data);
        }
        address hit = unsafe_position<address>(hit_ptr);
        address miss = unsafe_position<address>(miss_ptr);
        if (w.has_fields != 0) {
            address pw = combine_clause_both(path_clause, w.when_false);
            address no = combine_clause_either(pw, miss);
            clause_release(pw);
            address next_no = combine_clause_either(earlier_no, hit);
            address next_yes = combine_clause_both(earlier_yes, no);
            clause_release(no);
            clause_release(earlier_no);
            clause_release(earlier_yes);
            earlier_no = next_no;
            earlier_yes = next_yes;
        }
        clause_release(hit);
        clause_release(miss);
        if (remaining == 0u64) { at = current.parent; }
    }

    free_bytes(hit_ptr);
    free_bytes(miss_ptr);
    return InitialBatches(batch_data, batch_count, earlier_no, earlier_yes);
}

void flush_initial_batches(InitialBatches batches, usize edge_from, address path_clause, u32 mode,
    address exec_no, address exec_yes, address out_sources, address out_rn, address out_vals,
    address host_ptr) on cpu
{
    usize i = 0u64;
    while (i < batches.count) {
        WriteEmits item = unsafe_position<WriteEmits>(
            relation_cell(batches.data, i, size_of<WriteEmits>()));
        flush_initial_emits(item.data, item.count, mode, item.earlier_no, item.earlier_yes,
            exec_no, exec_yes, out_sources, out_rn, out_vals, host_ptr);
        free_bytes(item.data);
        clause_release(item.earlier_no);
        clause_release(item.earlier_yes);
        i += 1u64;
    }
    if (batches.data != address()) { free_bytes(batches.data); }

    if (mode == 1) {
        RelationLayout layout = unsafe_position<RelationQueryHost>(host_ptr).layout;
        address final_no = combine_clause_either(batches.earlier_no, exec_no);
        address final_yes = combine_clause_both(batches.earlier_yes, exec_yes);
        address slot = push_residual_edge_slot(out_rn, layout.edge_stride);
        relation_init_identity_edge(slot, layout, edge_from, final_no, final_yes);
        clause_release(exec_no);
        clause_release(exec_yes);
    } else {
        address final_path = combine_clause_both(batches.earlier_yes, path_clause);
        push_initial_value(out_vals, edge_from, final_path);
    }
    clause_release(batches.earlier_no);
    clause_release(batches.earlier_yes);
}

void replay_initial_publish(address store, address plan_ptr, address edge_ptr, u32 mode,
    address out_sources, address out_rn, address out_vals, address host_ptr) on cpu
{
    cfn<WalkEdge,address,usize> walk_fn = unsafe_position<RelationQueryHost>(host_ptr).edge_walk;
    cfn<u32,address> q = unsafe_position<RelationQueryHost>(host_ptr).condition_query;
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn =
        unsafe_position<RelationQueryHost>(host_ptr).eval_target_fields;
    if (walk_fn == cfn<WalkEdge,address,usize>() || q == cfn<u32,address>()
        || eval_fn == cfn<u32,address,u32,address,address,address,usize,address,u32,address>())
    {
        return;
    }
    usize edge_op = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_op;
    if (read_u32(edge_ptr, edge_op) != OP_INITIAL_TAG) { return; }
    usize frame = walk_fn(edge_ptr, 0u64).frame;
    address origin = unsafe_address(address_bits(edge_ptr) + u64(edge_op)
        + u64(unsafe_position<RelationQueryHost>(host_ptr).op_origin_offset));
    usize edge_when_off = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_when;
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;
    usize src_cond = unsafe_position<RelationQueryHost>(host_ptr).source_condition;
    address path_clause = relation_path_clause_handle(edge_ptr, edge_when_off);
    address exec_no = address();
    address exec_yes = address();
    if (mode == 1) {
        PathCondition cond = relation_path_condition_handles(edge_ptr, edge_when_off);
        exec_no = cond.no;
        exec_yes = cond.yes;
    }
    InitialBatches batches = collect_initial_batches(store, plan_ptr, frame, origin, path_clause,
        src_stride, src_cond, q, eval_fn);
    usize edge_from = read_usize(edge_ptr, unsafe_position<RelationQueryHost>(host_ptr).layout.edge_from);
    flush_initial_batches(batches, edge_from, path_clause, mode, exec_no, exec_yes,
        out_sources, out_rn, out_vals, host_ptr);
}

void relation_replay_initial_residual(address store, address plan_ptr, address edge_ptr,
    address out_sources, address out_rn, address host_ptr) on cpu
{
    replay_initial_publish(store, plan_ptr, edge_ptr, 1, out_sources, out_rn, address(), host_ptr);
}

extern "C" InitialExpansion relation_expand_initial_edges(address store, address plan_ptr,
    usize id, address out_sources, address host_ptr) on cpu
{
    usize edge_stride = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_stride;
    usize edge_op = unsafe_position<RelationQueryHost>(host_ptr).layout.edge_op;
    WalkSlice edges = relation_store_edges_slice(store, id);
    usize first = find_first_initial_edge(edges, edge_stride, edge_op);
    if (first == WALK_END) {
        return InitialExpansion(WalkSlice(address(), 0u64), WalkSlice(address(), 0u64));
    }
    address span_data = address();
    usize span_count = 0u64;
    usize span_cap = 0u64;
    address vals_ptr = alloc_bytes(size_of<Rows>());
    unsafe_position<Rows>(vals_ptr) = empty_rows();
    usize i = first;
    while (i < edges.count) {
        address ep = relation_cell(edges.data, i, u64(edge_stride));
        if (read_u32(ep, edge_op) == OP_INITIAL_TAG) {
            replay_initial_publish(store, plan_ptr, ep, 2, out_sources, address(), vals_ptr, host_ptr);
            push_initial_span_raw(span_data, span_count, span_cap, i,
                usize(unsafe_position<Rows>(vals_ptr).count));
        }
        i += 1u64;
    }
    Rows vals = unsafe_position<Rows>(vals_ptr);
    free_bytes(vals_ptr);
    return InitialExpansion(WalkSlice(span_data, span_count), WalkSlice(vals.data, usize(vals.count)));
}

extern "C" void relation_drop_initial_expansion(InitialExpansion expansion) on cpu {
    usize i = 0u64;
    while (i < expansion.values.count) {
        InitialValue v = unsafe_position<InitialValue>(
            relation_cell(expansion.values.data, i, size_of<InitialValue>()));
        clause_release(v.path);
        i += 1u64;
    }
    if (expansion.values.data != address()) { free_bytes(expansion.values.data); }
    if (expansion.spans.data != address()) { free_bytes(expansion.spans.data); }
}

extern "C" usize relation_store_apply_frame(address store, address path_clause,
    usize parent, usize source_frame, u32 restrict) on cpu
{
    usize frame = relation_store_clone_frame(store, parent, source_frame);
    if (restrict == 0) { return frame; }
    address path = unsafe_position<address>(path_clause);
    RelationFrame fr = unsafe_position<RelationFrame>(relation_store_frame_slot(store, frame));
    usize w = 0u64;
    while (w < fr.write_count) {
        address wp = relation_cell(fr.writes, w, size_of<RelationWrite>());
        RelationWrite sw = unsafe_position<RelationWrite>(wp);
        address nf = combine_clause_both(path, sw.when_false);
        address nt = combine_clause_both(path, sw.when_true);
        clause_release(sw.when_false);
        clause_release(sw.when_true);
        sw.when_false = nf;
        sw.when_true = nt;
        unsafe_position<RelationWrite>(wp) = sw;
        w += 1u64;
    }
    return frame;
}

void bind_frame_writes(address store, usize frame,
    address backedge, address use_clause, address names_ptr) on cpu
{
    RelationFrame fr = unsafe_position<RelationFrame>(relation_store_frame_slot(store, frame));
    if (fr.write_count == 0u64) { return; }
    bool has_names = unsafe_position<OrderedTree>(names_ptr).count != 0u64;
    if (backedge != address()) {
        address prior = address();
        if (has_names) {
            rename_output_clauses(address_of(prior),
                OutputClauseSpan(backedge, 1u64, OutputClauseLayout::Contiguous), names_ptr);
        } else {
            prior = unsafe_position<address>(backedge);
            clause_retain(prior);
        }
        usize w = 0u64;
        while (w < fr.write_count) {
            address wp = relation_cell(fr.writes, w, size_of<RelationWrite>());
            RelationWrite sw = unsafe_position<RelationWrite>(wp);
            address nt = combine_clause_both(prior, sw.when_true);
            address nf = clause_always_handle();
            clause_release(sw.when_false);
            clause_release(sw.when_true);
            sw.when_false = nf;
            sw.when_true = nt;
            unsafe_position<RelationWrite>(wp) = sw;
            w += 1u64;
        }
        clause_release(prior);
        return;
    }
    EvaluatedCondition exec = execution_condition(use_clause);
    if (has_names) {
        EvaluatedCondition bound = EvaluatedCondition(address(), address());
        rename_output_clauses(address_of(bound),
            OutputClauseSpan(address_of(exec), 2u64, OutputClauseLayout::Contiguous), names_ptr);
        clause_release(exec.no);
        clause_release(exec.yes);
        exec = bound;
    }
    usize w = 0u64;
    while (w < fr.write_count) {
        address wp = relation_cell(fr.writes, w, size_of<RelationWrite>());
        RelationWrite sw = unsafe_position<RelationWrite>(wp);
        address nf = combine_clause_either(sw.when_false, exec.no);
        address nt = combine_clause_both(sw.when_true, exec.yes);
        clause_release(sw.when_false);
        clause_release(sw.when_true);
        sw.when_false = nf;
        sw.when_true = nt;
        unsafe_position<RelationWrite>(wp) = sw;
        w += 1u64;
    }
    clause_release(exec.no);
    clause_release(exec.yes);
}

extern "C" usize relation_store_emit_frame(address store, address builder, address names_ptr,
    usize at, address use_clause, address backedge, usize parent,
    cfn<void,address,usize,usize,address> emit_writes) on cpu
    requires nonzero(emit_writes)
{
    usize frame = relation_store_push_frame(store, parent, 0u64);
    emit_writes(builder, frame, at, names_ptr);
    frame = relation_store_pop_empty_frame(store, frame);
    if (frame != WALK_END) {
        bind_frame_writes(store, frame, backedge, use_clause, names_ptr);
    }
    return frame;
}
