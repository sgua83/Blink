module bootstrap.relation_read;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.borrow_storage;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;
import bootstrap.relation_initial;

const u32 OP_IDENTITY_TAG = 0;
const u32 OP_POSITION_TAG = 1;
const u32 OP_INITIAL_TAG = 8;
const u32 ORIGIN_EXTERNAL_TAG = 4;
const u32 ORIGIN_POSITION_TAG = 5;
const u32 COV_PARTIAL = 1;
const u32 COV_COMPLETE = 2;
const u32 COV_DELAYED = 3;
const u32 REPLAY_FINISH_FRAME = 1;
const u32 REPLAY_STOP = 2;

u32 read_u32(address base, usize offset) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(base) + offset));
}

usize read_usize(address base, usize offset) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(base) + offset));
}

address read_addr(address base, usize offset) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(base) + offset));
}

usize relation_binding(address store, address plan_ptr, usize root, address host_ptr) on cpu {
    RelationLayout layout = unsafe_position<RelationQueryHost>(host_ptr).layout;
    usize node = root;
    while (true) {
        RelationNode n = unsafe_position<RelationNode>(relation_store_node_slot(store, node));
        if (n.is_variable != 0 || n.edge_count != 1u64) { return node; }
        if (!relation_store_borrow_empty(relation_store_seed_slot(store, node, layout.seed_stride))) {
            return node;
        }
        u32 tag = read_u32(n.edges, layout.edge_op);
        if (tag == OP_IDENTITY_TAG) {
            node = read_usize(n.edges, layout.edge_from);
        } else if (tag == OP_INITIAL_TAG && relation_replay_initial_check(store, plan_ptr, n.edges, host_ptr)) {
            node = read_usize(n.edges, layout.edge_from);
        } else {
            return node;
        }
    }
}

struct BoundLocation {
    bool found;
    usize binding;
    address origin;
};

BoundLocation relation_location(address store, address plan_ptr, usize id, address host_ptr) on cpu {
    RelationQueryHost h = unsafe_position<RelationQueryHost>(host_ptr);
    cfn<address,address,address> orig_fn = h.edge_origin;
    if (orig_fn == cfn<address,address,address>()) { return BoundLocation(false, 0u64, address()); }
    usize b = relation_binding(store, plan_ptr, id, host_ptr);
    RelationNode n = unsafe_position<RelationNode>(relation_store_node_slot(store, b));
    if (n.edge_count != 1u64) { return BoundLocation(false, 0u64, address()); }
    if (!relation_store_borrow_empty(relation_store_seed_slot(store, b, h.layout.seed_stride))) {
        return BoundLocation(false, 0u64, address());
    }
    if (read_u32(n.edges, h.layout.edge_op) != OP_POSITION_TAG) { return BoundLocation(false, 0u64, address()); }
    usize unused_frame = WALK_END;
    address origin = orig_fn(n.edges, address_of(unused_frame));
    if (origin == address()) { return BoundLocation(false, 0u64, address()); }
    usize parent_b = relation_binding(store, plan_ptr, read_usize(n.edges, h.layout.edge_from), host_ptr);
    return BoundLocation(true, parent_b, origin);
}

bool relation_same_binding(address store, usize left_id, usize right_id, address host_ptr) on cpu {
    if (left_id == right_id) { return true; }
    if (relation_store_is_var(store, left_id) != 0 || relation_store_is_var(store, right_id) != 0) {
        return false;
    }
    RelationQueryHost h = unsafe_position<RelationQueryHost>(host_ptr);
    cfn<u32,address,address> same_seed = h.same_seed;
    cfn<u32,address,address> same_edge = h.same_edge;
    if (same_seed == cfn<u32,address,address>() || same_edge == cfn<u32,address,address>()) { return false; }
    WalkSlice le = relation_store_edges_slice(store, left_id);
    WalkSlice re = relation_store_edges_slice(store, right_id);
    if (le.count != re.count) { return false; }
    if (same_seed(relation_store_seed_slot(store, left_id, h.layout.seed_stride),
        relation_store_seed_slot(store, right_id, h.layout.seed_stride)) == 0)
    {
        return false;
    }
    usize e = 0u64;
    while (e < le.count) {
        if (same_edge(relation_cell(le.data, e, u64(h.layout.edge_stride)),
            relation_cell(re.data, e, u64(h.layout.edge_stride))) == 0)
        {
            return false;
        }
        e += 1u64;
    }
    return true;
}

void restrict_source_tree(BorrowEdgeGroup group, address condition) on cpu {
    if (unsafe_position<OrderedTree>(group.tree).count == 0u64 || clause_is_always(condition)) { return; }
    FactCursor cursor = ordered_tree_cursor(group.tree, group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree, group.stride, address_of(cursor), 0);
        if (edge == address()) { return; }
        address current = borrow_edge_condition(group, edge);
        address previous = unsafe_position<address>(current);
        if (previous != condition) {
            unsafe_position<address>(current) = combine_clause_both(previous, condition);
            clause_release(previous);
        }
    }
}

bool read_clause_is_impossible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind == StoredClauseKind::Impossible;
}

void merge_owned_sources(BorrowEdgeGroup output, address incoming_tree, address path_ptr,
    BorrowEdgeMerge move_merge, cfn<void,address> drop_source) on cpu
    requires nonzero(output.stride)
    requires nonzero(move_merge.compare) requires nonzero(move_merge.key)
    requires nonzero(drop_source)
{
    if (unsafe_position<OrderedTree>(incoming_tree).count == 0u64) {
        fact_tree_clear(incoming_tree);
        return;
    }
    address condition = address();
    if (path_ptr != address()) {
        address cand = unsafe_position<address>(path_ptr);
        if (read_clause_is_impossible(cand)) {
            release_borrow_edge_tree(BorrowEdgeGroup(incoming_tree, output.stride, output.condition), drop_source);
            return;
        }
        if (!clause_is_always(cand)) { condition = cand; }
    }
    if (unsafe_position<OrderedTree>(output.tree).count == 0u64) {
        if (condition != address()) {
            BorrowEdgeGroup inc = BorrowEdgeGroup(incoming_tree, output.stride, output.condition);
            restrict_source_tree(inc, condition);
        }
        fact_tree_clear(output.tree);
        unsafe_position<OrderedTree>(output.tree) = unsafe_position<OrderedTree>(incoming_tree);
        unsafe_position<OrderedTree>(incoming_tree) = OrderedTree(address(), 0u64, 0u64, 0u64);
        return;
    }
    FactCursor rows = ordered_tree_cursor(incoming_tree, output.stride);
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(incoming_tree, output.stride, address_of(rows), 0);
        if (edge == address()) { break; }
        address inc_clause = unsafe_position<address>(borrow_edge_condition(output, edge));
        if (read_clause_is_impossible(inc_clause)) {
            clause_release(inc_clause);
            drop_source(edge);
            continue;
        }
        if (condition != address() && inc_clause != condition) {
            address matched = combine_clause_both(inc_clause, condition);
            clause_release(inc_clause);
            inc_clause = matched;
            if (read_clause_is_impossible(inc_clause)) {
                clause_release(inc_clause);
                drop_source(edge);
                continue;
            }
        }
        OrderedPlace place = ordered_tree_seek_next(output.tree, output.stride, edge, position, move_merge.compare);
        if (write_borrow_edge(output, place, edge, inc_clause, BorrowEdgeMode::Union, move_merge) == 0) {
            drop_source(edge);
        }
    }
    fact_tree_clear(incoming_tree);
}

void record_read_write_b(address rem_ptr, address written, address unwritten,
    address out_sources, address incoming_tree, address host_ptr) on cpu
{
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;
    usize src_cond = unsafe_position<RelationQueryHost>(host_ptr).source_condition;
    BorrowEdgeMerge merge = unsafe_position<RelationQueryHost>(host_ptr).source_move_merge;
    cfn<void,address> drop_src = unsafe_position<RelationQueryHost>(host_ptr).drop_source;
    if (src_stride == 0u64 || drop_src == cfn<void,address>()
        || merge.compare == cfn<i32,address,address>()
        || merge.key == cfn<void,address,address>())
    {
        return;
    }
    address remaining = unsafe_position<address>(rem_ptr);
    address visible = written;
    if (remaining != address()) {
        visible = written == address() ? remaining : combine_clause_both(remaining, written);
    }
    if (visible != address() && read_clause_is_impossible(visible)) {
        release_borrow_edge_tree(BorrowEdgeGroup(incoming_tree, src_stride, src_cond), drop_src);
    } else {
        address path_ptr = visible == address() ? address() : address_of(visible);
        BorrowEdgeGroup out_grp = BorrowEdgeGroup(out_sources, src_stride, src_cond);
        merge_owned_sources(out_grp, incoming_tree, path_ptr, merge, drop_src);
    }
    if (remaining != address() && written != address()) {
        clause_release(visible);
    }
    if (unwritten != address()) {
        if (remaining == address()) {
            clause_retain(unwritten);
            unsafe_position<address>(rem_ptr) = unwritten;
        } else {
            address next = combine_clause_both(remaining, unwritten);
            clause_release(remaining);
            unsafe_position<address>(rem_ptr) = next;
        }
    }
}

u32 add_incoming_source(address plan_ptr, usize value, address path_ptr,
    address incoming_tree, address host_ptr) on cpu
{
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;
    usize src_cond = unsafe_position<RelationQueryHost>(host_ptr).source_condition;
    BorrowEdgeMerge merge = unsafe_position<RelationQueryHost>(host_ptr).source_clone_merge;
    address ext_origin = unsafe_position<RelationQueryHost>(host_ptr).external_origin;
    if (src_stride == 0u64
        || merge.compare == cfn<i32,address,address>()
        || merge.key == cfn<void,address,address>())
    {
        return 0;
    }
    BorrowEdgeGroup inc_grp = BorrowEdgeGroup(incoming_tree, src_stride, src_cond);
    if (value == WALK_END) {
        merge_borrow_edge(inc_grp, ext_origin, path_ptr, BorrowEdgeMode::Union, merge);
        return 1;
    }
    address val_borrow = plan_value_slot(plan_ptr, value);
    if (relation_store_borrow_empty(val_borrow)) { return 0; }
    BorrowEdgeGroup src_grp = BorrowEdgeGroup(val_borrow, src_stride, src_cond);
    union_borrow_edges(inc_grp, src_grp, path_ptr, merge);
    return 1;
}

struct UnwrittenCache {
    address clause;
    i32 possible;
    u32 pad;
};

address ensure_unwritten_clause(address path_clause, address no_clause, address unw_ptr) on cpu {
    address cur = unsafe_position<UnwrittenCache>(unw_ptr).clause;
    if (cur == address()) {
        cur = combine_clause_both(path_clause, no_clause);
        unsafe_position<UnwrittenCache>(unw_ptr).clause = cur;
    }
    return cur;
}

bool check_unwritten_possible(address path_clause, address no_clause, address unw_ptr,
    cfn<u32,address> query) on cpu requires nonzero(query)
{
    i32 poss = unsafe_position<UnwrittenCache>(unw_ptr).possible;
    if (poss < i32(0)) {
        ensure_unwritten_clause(path_clause, no_clause, unw_ptr);
        poss = clause_possible(unw_ptr, query) != 0 ? i32(1) : i32(0);
        unsafe_position<UnwrittenCache>(unw_ptr).possible = poss;
    }
    return poss != i32(0);
}

struct ReadStepInput {
    usize from_id;
    address read_origin;
    u32 read_word;
    u32 delayed;
    address read_position;
    address path_clause;
    address out_sources;
    address earlier_ptr;
    address cached_location;
};

// Returns 0 = not bound/unmatched, 1 = matched normal, 2 = matched finish-frame
u32 try_bound_content_write(address store, address plan_ptr, RelationWrite w, address cov_buf,
    address step_ptr, address emits_data, inout usize emit_count, address unw_ptr,
    address host_ptr, cfn<u32,address> q,
    cfn<u32,address,u32,address,address,usize,address> bound_fn) on cpu
    requires nonzero(q) requires nonzero(bound_fn)
{
    ReadStepInput st = unsafe_position<ReadStepInput>(step_ptr);
    CachedReadLocation loc = unsafe_position<CachedReadLocation>(st.cached_location);
    if (loc.resolved == 0) {
        BoundLocation rl = relation_location(store, plan_ptr, st.from_id, host_ptr);
        loc = CachedReadLocation(1, rl.found ? 1 : 0, rl.binding, rl.origin);
        unsafe_position<CachedReadLocation>(st.cached_location) = loc;
    }
    if (loc.found == 0) { return 0; }
    BoundLocation wl = relation_location(store, plan_ptr, w.target, host_ptr);
    if (!wl.found || !relation_same_binding(store, loc.binding, wl.binding, host_ptr)) { return 0; }
    if (bound_fn(loc.origin, st.read_word, wl.origin, w.fields, w.field_count, cov_buf) == 0) { return 0; }

    bool matched = false;
    usize fi = 0u64;
    while (fi < w.field_count) {
        u32 cov = unsafe_position<u32>(relation_cell(cov_buf, fi, size_of<u32>()));
        if (cov == COV_COMPLETE) {
            matched = true;
            usize fval = unsafe_position<RelationField>(
                relation_cell(w.fields, fi, size_of<RelationField>())).value;
            if (relation_store_borrow_empty(plan_value_slot(plan_ptr, fval))) {
                if (!check_unwritten_possible(st.path_clause, w.when_false, unw_ptr, q)) {
                    return 2;
                }
            } else {
                unsafe_position<InitialValue>(relation_cell(emits_data, emit_count, size_of<InitialValue>())) =
                    InitialValue(fval, address());
                emit_count += 1u64;
            }
        }
        fi += 1u64;
    }
    return matched ? 1 : 0;
}

u32 collect_content_entry(address plan_ptr, bool emit_ext, RelationWrite w, address cov_buf,
    address path_clause, address selected, address emits_data, inout usize emit_count,
    address unw_ptr, inout bool covered, inout bool delayed, cfn<u32,address> q) on cpu
    requires nonzero(q)
{
    if (emit_ext) {
        clause_retain(selected);
        unsafe_position<InitialValue>(relation_cell(emits_data, emit_count, size_of<InitialValue>())) =
            InitialValue(WALK_END, selected);
        emit_count += 1u64;
        return 0;
    }
    usize fi = 0u64;
    while (fi < w.field_count) {
        u32 cov = unsafe_position<u32>(relation_cell(cov_buf, fi, size_of<u32>()));
        if (cov == COV_PARTIAL || cov == COV_COMPLETE) {
            usize fval = unsafe_position<RelationField>(
                relation_cell(w.fields, fi, size_of<RelationField>())).value;
            usize val = cov == COV_COMPLETE ? fval : WALK_END;
            bool empty_src = val != WALK_END && relation_store_borrow_empty(plan_value_slot(plan_ptr, val));
            if (empty_src) {
                if (!check_unwritten_possible(path_clause, w.when_false, unw_ptr, q)) {
                    return REPLAY_FINISH_FRAME;
                }
            } else {
                clause_retain(selected);
                unsafe_position<InitialValue>(relation_cell(emits_data, emit_count, size_of<InitialValue>())) =
                    InitialValue(val, selected);
                emit_count += 1u64;
            }
            if (cov == COV_COMPLETE) { covered = true; }
        } else if (cov == COV_DELAYED) {
            delayed = true;
        }
        fi += 1u64;
    }
    return 0;
}

void merge_miss_slot(address miss_ptr, address selected) on cpu {
    address cur = unsafe_position<address>(miss_ptr);
    merge_replay_clause(cur, selected);
    unsafe_position<address>(miss_ptr) = cur;
}

usize scan_content_write(address plan_ptr, address target_borrow, address write_ptr,
    address yes, address step_ptr, address emits_data, address unw_ptr, address miss_ptr,
    inout u32 decision, inout bool delayed, usize source_stride, usize source_condition,
    cfn<u32,address> q,
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn) on cpu
    requires nonzero(q) requires nonzero(eval_fn)
{
    ReadStepInput st = unsafe_position<ReadStepInput>(step_ptr);
    RelationWrite w = unsafe_position<RelationWrite>(write_ptr);
    bool opaque = w.has_fields == 0;
    address cov_buf = (!opaque && w.field_count > 0u64)
        ? alloc_bytes(u64(w.field_count) * size_of<u32>()) : address();
    address sel_ptr = alloc_bytes(size_of<address>());
    usize emit_count = 0u64;
    FactCursor rows = ordered_tree_cursor(target_borrow, source_stride);
    while (true) {
        address entry = ordered_tree_step(target_borrow, source_stride, address_of(rows), 0);
        if (entry == address()) { break; }
        address entry_when = read_addr(entry, source_condition);
        address selected = select_read_path_query(yes, entry_when, 1, q);
        if (selected == address()) { continue; }
        unsafe_position<address>(sel_ptr) = selected;
        u32 tag = read_u32(entry, 0u64);
        bool covered = false;
        bool emit_ext = tag == ORIGIN_EXTERNAL_TAG;
        bool emit_fields = false;
        if (!emit_ext && tag == ORIGIN_POSITION_TAG
            && eval_fn(st.read_origin, st.read_word, st.read_position, entry, w.fields, w.field_count,
                sel_ptr, opaque ? 1 : 0, cov_buf) != 0)
        {
            if (opaque) { emit_ext = true; } else { emit_fields = true; }
        }
        if (emit_ext || emit_fields) {
            u32 fdec = collect_content_entry(plan_ptr, emit_ext, w, cov_buf, st.path_clause,
                selected, emits_data, emit_count, unw_ptr, covered, delayed, q);
            if (fdec != 0) { decision = fdec; }
        }
        if (!covered) { merge_miss_slot(miss_ptr, selected); }
        clause_release(selected);
    }
    free_bytes(sel_ptr);
    if (cov_buf != address()) { free_bytes(cov_buf); }
    return emit_count;
}

void flush_read_emits(address plan_ptr, address emits_data, usize emit_count,
    address inc_ptr, address host_ptr) on cpu
{
    usize i = 0u64;
    while (i < emit_count) {
        address item_ptr = relation_cell(emits_data, i, size_of<InitialValue>());
        InitialValue item = unsafe_position<InitialValue>(item_ptr);
        address path_slot = item.path == address() ? address()
            : relation_cell(item_ptr, 1u64, size_of<usize>());
        add_incoming_source(plan_ptr, item.from, path_slot, inc_ptr, host_ptr);
        if (item.path != address()) { clause_release(item.path); }
        i += 1u64;
    }
}

void drop_read_emits(address emits_data, usize emit_count) on cpu {
    usize i = 0u64;
    while (i < emit_count) {
        InitialValue item = unsafe_position<InitialValue>(
            relation_cell(emits_data, i, size_of<InitialValue>()));
        if (item.path != address()) { clause_release(item.path); }
        i += 1u64;
    }
}

struct ReadWriteResult {
    address written;
    address unwritten;
    address emits_data;
    usize emit_count;
};

void push_read_result(inout address data, inout usize count, inout usize cap,
    ReadWriteResult item) on cpu
{
    Rows rows = Rows(data, u64(count), u64(cap));
    if (!reserve_one(rows, size_of<ReadWriteResult>())) { return; }
    unsafe_position<ReadWriteResult>(relation_cell(rows.data, usize(rows.count), size_of<ReadWriteResult>())) = item;
    rows.count += 1u64;
    data = rows.data;
    count = usize(rows.count);
    cap = usize(rows.capacity);
}

u32 collect_bound_write(address store, address plan_ptr, RelationWrite w,
    address step_ptr, address out_item_ptr, address host_ptr, cfn<u32,address> q,
    cfn<u32,address,u32,address,address,usize,address> bound_fn) on cpu
    requires nonzero(q) requires nonzero(bound_fn)
{
    if (w.has_fields == 0 || w.field_count == 0u64) { return 0; }
    address emits_data = alloc_bytes(u64(w.field_count) * size_of<InitialValue>());
    usize emit_count = 0u64;
    address unw_ptr = alloc_bytes(size_of<UnwrittenCache>());
    unsafe_position<UnwrittenCache>(unw_ptr) = UnwrittenCache(address(), i32(-1), 0);
    address cov_buf = alloc_bytes(u64(w.field_count) * size_of<u32>());
    u32 bres = try_bound_content_write(store, plan_ptr, w, cov_buf, step_ptr,
        emits_data, emit_count, unw_ptr, host_ptr, q, bound_fn);
    free_bytes(cov_buf);
    address unw_c = unsafe_position<UnwrittenCache>(unw_ptr).clause;
    if (unw_c != address()) { clause_release(unw_c); }
    free_bytes(unw_ptr);
    if (bres != 0) {
        clause_retain(w.when_true);
        clause_retain(w.when_false);
        unsafe_position<ReadWriteResult>(out_item_ptr) =
            ReadWriteResult(w.when_true, w.when_false, emits_data, emit_count);
    } else {
        free_bytes(emits_data);
    }
    return bres;
}

u32 collect_scanned_write(address plan_ptr, address write_ptr, address yes,
    address step_ptr, address out_item_ptr, usize source_stride, usize source_condition,
    cfn<u32,address> q,
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn) on cpu
    requires nonzero(q) requires nonzero(eval_fn)
{
    ReadStepInput st = unsafe_position<ReadStepInput>(step_ptr);
    RelationWrite w = unsafe_position<RelationWrite>(write_ptr);
    address target_borrow = plan_value_slot(plan_ptr, w.target);
    usize tree_count = unsafe_position<OrderedTree>(target_borrow).count;
    if (tree_count == 0u64) { return REPLAY_STOP; }

    bool opaque = w.has_fields == 0;
    usize per_entry = (opaque || w.field_count == 0u64) ? 1u64 : w.field_count;
    address emits_data = alloc_bytes(u64(tree_count * per_entry) * size_of<InitialValue>());
    address unw_ptr = alloc_bytes(size_of<UnwrittenCache>());
    unsafe_position<UnwrittenCache>(unw_ptr) = UnwrittenCache(address(), i32(-1), 0);
    address miss_ptr = alloc_bytes(size_of<address>());
    unsafe_position<address>(miss_ptr) = clause_impossible();
    u32 decision = 0;
    bool delayed = false;
    usize emit_count = scan_content_write(plan_ptr, target_borrow, write_ptr, yes, step_ptr,
        emits_data, unw_ptr, miss_ptr, decision, delayed, source_stride, source_condition, q, eval_fn);

    if (delayed) { unsafe_position<ReadStepInput>(step_ptr).delayed = 1; }
    address u = ensure_unwritten_clause(st.path_clause, w.when_false, unw_ptr);
    address miss = unsafe_position<address>(miss_ptr);
    address miss_path = combine_clause_either(u, miss);
    clause_release(u);
    clause_release(miss);
    free_bytes(miss_ptr);
    free_bytes(unw_ptr);
    unsafe_position<ReadWriteResult>(out_item_ptr) =
        ReadWriteResult(address(), miss_path, emits_data, emit_count);
    return decision;
}

void apply_read_results(address plan_ptr, address res_data, usize res_count, bool complete,
    address rem_ptr, address out_sources, address host_ptr) on cpu
{
    address inc_ptr = alloc_bytes(size_of<OrderedTree>());
    usize i = 0u64;
    while (i < res_count) {
        ReadWriteResult item = unsafe_position<ReadWriteResult>(
            relation_cell(res_data, i, size_of<ReadWriteResult>()));
        if (complete) {
            unsafe_position<OrderedTree>(inc_ptr) = OrderedTree(address(), 0u64, 0u64, 0u64);
            flush_read_emits(plan_ptr, item.emits_data, item.emit_count, inc_ptr, host_ptr);
            record_read_write_b(rem_ptr, item.written, item.unwritten, out_sources, inc_ptr, host_ptr);
        } else {
            drop_read_emits(item.emits_data, item.emit_count);
        }
        if (item.emits_data != address()) { free_bytes(item.emits_data); }
        if (item.written != address()) { clause_release(item.written); }
        if (item.unwritten != address()) { clause_release(item.unwritten); }
        i += 1u64;
    }
    free_bytes(inc_ptr);
    if (res_data != address()) { free_bytes(res_data); }
}

extern "C" u32 relation_replay_read(address store, address plan_ptr, usize from_id,
    address read_origin, u32 read_word, address read_position, address path, usize frame,
    address out_sources, inout address earlier, address cached_location, address host_ptr) on cpu
{
    cfn<u32,address> q = unsafe_position<RelationQueryHost>(host_ptr).condition_query;
    cfn<u32,address,u32,address,address,address,usize,address,u32,address> eval_fn =
        unsafe_position<RelationQueryHost>(host_ptr).eval_target_fields;
    cfn<u32,address,u32,address,address,usize,address> bound_fn =
        unsafe_position<RelationQueryHost>(host_ptr).match_bound_fields;
    if (q == cfn<u32,address>()
        || eval_fn == cfn<u32,address,u32,address,address,address,usize,address,u32,address>()
        || bound_fn == cfn<u32,address,u32,address,address,usize,address>())
    {
        return 1;
    }
    usize src_stride = unsafe_position<RelationQueryHost>(host_ptr).source_stride;
    usize src_cond = unsafe_position<RelationQueryHost>(host_ptr).source_condition;
    address path_clause = read_addr(path, 0u64);
    address step_ptr = alloc_bytes(size_of<ReadStepInput>());
    unsafe_position<ReadStepInput>(step_ptr) = ReadStepInput(from_id, read_origin, read_word, 0,
        read_position, path_clause, address(), address(), cached_location);
    address item_ptr = alloc_bytes(size_of<ReadWriteResult>());
    address res_data = address();
    usize res_count = 0u64;
    usize res_cap = 0u64;
    bool complete = true;
    bool next_frame = true;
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
            next_frame = true;
        }
        remaining -= 1u64;
        address w_ptr = relation_cell(current.writes, remaining, size_of<RelationWrite>());
        RelationWrite w = unsafe_position<RelationWrite>(w_ptr);
        address yes = select_read_path_query(path_clause, w.when_true, 0, q);
        u32 step = 0;
        if (yes != address()) {
            u32 bres = collect_bound_write(store, plan_ptr, w, step_ptr, item_ptr, host_ptr, q, bound_fn);
            bool produced = false;
            if (bres != 0) {
                produced = true;
                step = bres == 2 ? REPLAY_FINISH_FRAME : 0;
            } else {
                step = collect_scanned_write(plan_ptr, w_ptr, yes, step_ptr, item_ptr,
                    src_stride, src_cond, q, eval_fn);
                if (step != REPLAY_STOP) { produced = true; }
            }
            if (produced) {
                push_read_result(res_data, res_count, res_cap, unsafe_position<ReadWriteResult>(item_ptr));
            }
            clause_release(yes);
        }
        if (step == REPLAY_STOP) {
            complete = false;
            break;
        }
        if (step == REPLAY_FINISH_FRAME) {
            next_frame = false;
        }
        if (remaining == 0u64) {
            if (!next_frame) {
                complete = false;
                break;
            }
            at = current.parent;
        }
    }

    u32 delayed = unsafe_position<ReadStepInput>(step_ptr).delayed;
    free_bytes(item_ptr);
    free_bytes(step_ptr);
    address rem_ptr = alloc_bytes(size_of<address>());
    unsafe_position<address>(rem_ptr) = earlier;
    apply_read_results(plan_ptr, res_data, res_count, complete, rem_ptr, out_sources, host_ptr);
    earlier = unsafe_position<address>(rem_ptr);
    free_bytes(rem_ptr);
    if (!complete) {
        cfn<void,address> drop_src = unsafe_position<RelationQueryHost>(host_ptr).drop_source;
        BorrowEdgeGroup grp = BorrowEdgeGroup(out_sources, src_stride, src_cond);
        release_borrow_edge_tree(grp, drop_src);
        if (earlier != address()) {
            clause_release(earlier);
            earlier = address();
        }
        return 0;
    }
    if (delayed != 0) {
        if (earlier != address()) {
            clause_release(earlier);
            earlier = address();
        }
        return 2;
    }
    return 1;
}
