module bootstrap.call_proof;
import blink.windows.native_rows;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.condition_slots;
import bootstrap.call_domain;
import bootstrap.call_projection;
import bootstrap.call_fact_common;
import bootstrap.call_fact;
import bootstrap.condition_required_evaluate;
import bootstrap.proof_columns;
import bootstrap.proof_origins;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;

const u64 FULL_MAX = 18446744073709551615u64;

void intersect_range_slot(address dst_ranges, usize component, RangeRecords rhs) on cpu {
    ProofColumn col = unsafe_position<ProofColumn>(dst_ranges);
    if (col.count <= component) {
        proof_range_column_resize(dst_ranges, component + 1u64, true);
    }
    address slot = proof_range_column_row(dst_ranges, component);
    ProofRangeSpan sp = proof_range_span(slot);
    ProofRangeStorage out = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    range_set_intersection(RangeRecords(sp.rows, sp.count), rhs, address_of(out));
    proof_range_drop(slot);
    unsafe_position<ProofRangeStorage>(slot) = out;
}

void set_nonzero_flag(address dst_nonzero, usize component) on cpu {
    ProofColumn col = unsafe_position<ProofColumn>(dst_nonzero);
    if (col.count <= component) {
        proof_column_resize(dst_nonzero, ProofColumnKind::Nonzero, component + 1u64);
    }
    address row = unsafe_address(address_bits(unsafe_position<ProofColumn>(dst_nonzero).rows) + component);
    unsafe_position<u8>(row) = u8(1);
}

address domain_column_row(address dst_domains, usize component) on cpu {
    address rows = unsafe_position<ProofColumn>(dst_domains).rows;
    return unsafe_address(address_bits(rows) + component * size_of<OrderedTree>());
}

usize select_source_component(address components, usize index) on cpu {
    if (components == address()) { return index; }
    return unsafe_position<usize>(unsafe_address(address_bits(components) + index * size_of<usize>()));
}

void copy_domain_tree(address dst, address src) on cpu {
    FactCursor cursor = domain_tree_cursor(src);
    while (true) {
        address d = domain_tree_next(src, address_of(cursor), 0);
        if (d == address()) { return; }
        domain_tree_insert(dst, d);
    }
}

void apply_proof_origin_input(ProofRecordColumns dst, usize comp, address dst_row, address dst_dom, address id, BoundInput input) on cpu {
    if (input.binding.kind == CallInputKind::Proof) {
        address ip = input.binding.proof;
        ProofRecordColumns ic = proof_record_columns(ip);
        if (unsafe_position<OrderedTree>(ic.origins).count > 0u64) {
            OriginStorageView iv = origin_storage_view(origin_row(ic.origins, 0u64));
            origin_list_append(dst_row, iv.records, iv.count);
        }
        BitRange full = BitRange(0u64, FULL_MAX);
        intersect_range_slot(dst.ranges, comp, proof_first_intervals(ip, address_of(full)));
        if (input.nonzero != 0) { set_nonzero_flag(dst.nonzero, comp); }
        address idoms = proof_first_domains(ip);
        if (idoms != address()) { copy_domain_tree(dst_dom, idoms); }
        address icond = proof_first_condition(ip);
        if (icond != address()) {
            if (unsafe_position<OrderedTree>(dst.conditions).count <= comp) {
                condition_slots_resize(dst.conditions, comp + 1u64);
            }
            ProofConditionCases cases = borrowed_condition_cases(icond);
            condition_slots_conjoin(dst.conditions, comp, cases.no, cases.yes);
        }
    } else if (input.binding.kind == CallInputKind::Original) {
        origin_list_append(dst_row, id, 1u64);
    }
}

void project_component_origins(ProofRecordColumns src, ProofRecordColumns dst,
    usize comp, usize from_i, address dst_dom, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (from_i >= unsafe_position<OrderedTree>(src.origins).count) { return; }
    address src_row = origin_row(src.origins, from_i);
    OriginStorageView sv = origin_storage_view(src_row);
    address dst_row = origin_row(dst.origins, comp);
    usize oi = 0u64;
    while (oi < sv.count) {
        address id = unsafe_address(address_bits(sv.records) + oi * size_of<IdentityKey>());
        apply_proof_origin_input(dst, comp, dst_row, dst_dom, id, lookup_bound(state, id));
        oi += 1u64;
    }
}

void emit_cast_input_domains(address in_doms, address dst_dom, CommonRangeView cr) on cpu {
    if (in_doms == address()) { return; }
    array<u8,4> scalars = array<u8,4>(cr.from, cr.low, cr.extended, cr.to);
    FactCursor ic = domain_tree_cursor(in_doms);
    while (true) {
        address idom = domain_tree_next(in_doms, address_of(ic), 0);
        if (idom == address()) { break; }
        address slot = domain_tree_key_slot(dst_dom);
        copy_bytes(slot, idom, size_of<IndexDomainKey>());
        if (cast_index_domain(slot, address_of(scalars[0]), 4u64)) {
            domain_tree_insert(dst_dom, slot);
        }
    }
}

void emit_cast_origin_domains(OriginSpan origs, address dst_dom, CommonRangeView cr) on cpu {
    usize at = 0u64;
    while (at < origs.count) {
        address oid = unsafe_address(address_bits(origs.records) + at * size_of<IdentityKey>());
        if (!is_element_identity(oid)) {
            address cslot = domain_tree_key_slot(dst_dom);
            unsafe_position<IndexDomainKey>(cslot) = common_range_cast_key(oid, cr.from, cr.low, cr.extended, cr.to);
            domain_tree_insert(dst_dom, cslot);
        }
        at += 1u64;
    }
}

void project_proof_common_domain(ProofRecordColumns dst, usize comp, address dst_dom,
    address domain, CallLookupState state) on cpu requires nonzero(state.lookup) {
    CommonRangeView cr = inspect_common_range_view(domain);
    BoundInput incoming = lookup_bound(state, cr.identity);
    if (!has_bound(incoming)) { return; }
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(bound_proof(incoming), address_of(full));
    ProofRangeStorage cast_r = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    range_set_cast(iv, address_of(cast_r),
        RangeCastChain(u32(cr.from), u32(cr.low), u32(cr.extended), u32(cr.to), incoming.nonzero));
    BitPattern bits = call_common_bits(bound_proof(incoming), cr.from, cr.low, cr.extended, cr.to);
    if (bits.mask != 0u64) {
        address kb_slot = domain_tree_key_slot(dst_dom);
        write_scope_known_bits(kb_slot, cr.to, bits.mask, bits.value);
        domain_tree_insert(dst_dom, kb_slot);
    }
    ProofRangeSpan csp = proof_range_span(address_of(cast_r));
    RangeRecords cr_rec = RangeRecords(csp.rows, csp.count);
    intersect_range_slot(dst.ranges, comp, cr_rec);
    FactScalarView to_info = inspect_fact_scalar(address_of(cr.to));
    bool nz = to_info.kind < 2 ? !range_set_contains(cr_rec, to_info.bias) : (incoming.nonzero != 0);
    if (unsafe_position<ProofColumn>(dst.nonzero).count <= comp) {
        proof_column_resize(dst.nonzero, ProofColumnKind::Nonzero, comp + 1u64);
    }
    if (nz) { set_nonzero_flag(dst.nonzero, comp); }
    proof_range_drop(address_of(cast_r));
    emit_cast_input_domains(proof_first_domains(bound_proof(incoming)), dst_dom, cr);
    emit_cast_origin_domains(bound_origins(incoming), dst_dom, cr);
}

void project_one_domain(ProofRecordColumns dst, usize comp, address dst_dom, address d, CallLookupState state) on cpu requires nonzero(state.lookup) {
    DomainKind dk = unsafe_position<DomainKind>(d);
    if (dk == DomainKind::CommonRange) {
        project_proof_common_domain(dst, comp, dst_dom, d, state);
    } else if (dk == DomainKind::Floating || dk == DomainKind::Computed) {
        address mslot = domain_tree_key_slot(dst_dom);
        ProofRangeStorage mapped_r = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
        DomainProjectionOut res = project_call_domain(d, state, mslot, address_of(mapped_r), true);
        if (res.has_domain != 0) { domain_tree_insert(dst_dom, mslot); }
        if (res.has_ranges != 0) {
            ProofRangeSpan msp = proof_range_span(address_of(mapped_r));
            intersect_range_slot(dst.ranges, comp, RangeRecords(msp.rows, msp.count));
        }
        proof_range_drop(address_of(mapped_r));
    } else {
        address mslot = domain_tree_key_slot(dst_dom);
        if (map_simple_domain(d, mslot, address_of(state), c_function(map_identity_cb))) {
            domain_tree_insert(dst_dom, mslot);
        }
    }
}

void project_component_domains(ProofRecordColumns src, ProofRecordColumns dst,
    usize comp, usize from_i, address dst_dom, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (from_i >= unsafe_position<ProofColumn>(src.domains).count) { return; }
    address src_dom = domain_column_row(src.domains, from_i);
    FactCursor cursor = domain_tree_cursor(src_dom);
    while (true) {
        address d = domain_tree_next(src_dom, address_of(cursor), 0);
        if (d == address()) { break; }
        project_one_domain(dst, comp, dst_dom, d, state);
    }
}

void project_all_origins(ProofRecordColumns src, ProofRecordColumns dst,
    address components, usize orig_w, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (orig_w == 0u64) { return; }
    origin_rows_resize(dst.origins, orig_w);
    if (unsafe_position<ProofColumn>(dst.ranges).count < orig_w) {
        proof_range_column_resize(dst.ranges, orig_w, true);
    }
    if (unsafe_position<ProofColumn>(dst.nonzero).count < orig_w) {
        proof_column_resize(dst.nonzero, ProofColumnKind::Nonzero, orig_w);
    }
    usize comp = 0u64;
    while (comp < orig_w) {
        usize from_i = select_source_component(components, comp);
        project_component_origins(src, dst, comp, from_i, domain_column_row(dst.domains, comp), state);
        comp += 1u64;
    }
}

void project_all_domains(ProofRecordColumns src, ProofRecordColumns dst,
    address components, usize dom_w, CallLookupState state) on cpu requires nonzero(state.lookup) {
    usize comp = 0u64;
    while (comp < dom_w) {
        usize from_i = select_source_component(components, comp);
        project_component_domains(src, dst, comp, from_i, domain_column_row(dst.domains, comp), state);
        comp += 1u64;
    }
}

void copy_one_projected_range(address src_ranges, usize src_count, address dst_ranges, usize from_i) on cpu {
    ProofRangeStorage st = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    address st_addr = unsafe_address(address_bits(address_of(st)));
    if (from_i < src_count) {
        proof_range_clone(proof_range_column_row(src_ranges, from_i), st_addr);
    } else {
        range_set_full(st_addr);
    }
    proof_range_column_push(dst_ranges, st_addr);
}

void copy_one_projected_nonzero(ProofColumn src_nz, address dst_nz_rows, usize from_i, usize comp) on cpu {
    if (from_i >= src_nz.count) { return; }
    u8 flag = unsafe_position<u8>(unsafe_address(address_bits(src_nz.rows) + from_i));
    if (flag != u8(0)) {
        unsafe_position<u8>(unsafe_address(address_bits(dst_nz_rows) + comp)) = u8(1);
    }
}

void copy_projected_ranges_and_nonzero(ProofRecordColumns src, ProofRecordColumns dst,
    address components, usize component_count) on cpu {
    if (components == address()) {
        proof_range_column_copy(src.ranges, dst.ranges);
        proof_column_copy(src.nonzero, dst.nonzero, ProofColumnKind::Nonzero);
        return;
    }
    usize src_rcount = unsafe_position<ProofRangeColumn>(src.ranges).count;
    proof_range_column_reserve(dst.ranges, component_count);
    ProofColumn src_nz = unsafe_position<ProofColumn>(src.nonzero);
    address dst_nz_rows = proof_column_resize(dst.nonzero, ProofColumnKind::Nonzero, component_count);
    usize comp = 0u64;
    while (comp < component_count) {
        usize from_i = select_source_component(components, comp);
        copy_one_projected_range(src.ranges, src_rcount, dst.ranges, from_i);
        copy_one_projected_nonzero(src_nz, dst_nz_rows, from_i, comp);
        comp += 1u64;
    }
}

bool dst_is_nonzero(address dst_nonzero, usize comp) on cpu {
    ProofColumn col = unsafe_position<ProofColumn>(dst_nonzero);
    if (comp >= col.count) { return false; }
    return unsafe_position<u8>(unsafe_address(address_bits(col.rows) + comp)) != u8(0);
}

void complete_nonzero_slots(ProofRecordColumns dst, address cache) on cpu {
    usize cond_count = unsafe_position<OrderedTree>(dst.conditions).count;
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    usize comp = 0u64;
    while (comp < cond_count) {
        address payload = condition_field(dst.conditions, comp);
        if (payload != address() && !dst_is_nonzero(dst.nonzero, comp)) {
            SourceNode view = clause_source(address_of(payload));
            address zero = unsafe_position<address>(view.left);
            StoredClauseKind kind = unsafe_position<StoredClause>(zero).kind;
            if (kind == StoredClauseKind::Impossible) {
                set_nonzero_flag(dst.nonzero, comp);
            } else if (kind != StoredClauseKind::Facts
                && clause_required_result(cache, view.left, address_of(empty), address()) == RequiredAnswer::Impossible) {
                set_nonzero_flag(dst.nonzero, comp);
            }
        }
        comp += 1u64;
    }
}

struct CallClauseContext {
    CallLookupState state;
    address cache;
    u32 numeric_mode;
    address numeric_other;
    u32 precomputed_mode;
    address precomputed_facts;
    address outputs;
    usize emitted;
};

extern "C" bootstrap.call_projection::CallProjected call_leaf_b(address context, address facts) on cpu {
    CallLookupState state = unsafe_position<CallClauseContext>(context).state;
    if (state.lookup == cfn<CallInputBinding,address,address>()) {
        return bootstrap.call_projection::CallProjected(clause_impossible(), 0);
    }
    bootstrap.call_fact_common::CallProjected r = project_leaf_facts(facts, state);
    return bootstrap.call_projection::CallProjected(r.clause, r.private_numeric);
}

extern "C" u32 call_numeric_b(address context, address root) on cpu {
    CallClauseContext ctx = unsafe_position<CallClauseContext>(context);
    if (ctx.numeric_mode == 0 || ctx.state.lookup == cfn<CallInputBinding,address,address>()) { return 0; }
    if (ctx.numeric_mode == 1) {
        address target = root != address() ? root : ctx.numeric_other;
        return guard_clause_needs_numeric(target, ctx.state);
    }
    return clause_any_private(ctx.numeric_other, ctx.state, 0);
}

extern "C" void call_supplement_b(address context, address root, address output) on cpu {
    CallClauseContext ctx = unsafe_position<CallClauseContext>(context);
    if (ctx.state.lookup == cfn<CallInputBinding,address,address>()) { return; }
    if (ctx.precomputed_mode == 2) {
        supplement_bounds_clause(output, address(), ctx.state);
        return;
    }
    if (ctx.precomputed_mode == 1) {
        supplement_bounds_clause(output, ctx.precomputed_facts, ctx.state);
        return;
    }
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    RequiredResult req = RequiredResult(empty, empty);
    if (clause_required_result(ctx.cache, root, address_of(empty), address_of(req)) == RequiredAnswer::Possible) {
        supplement_bounds_clause(output, address_of(req.facts), ctx.state);
        fact_tree_clear(address_of(req.facts));
        fact_tree_clear(address_of(req.roots));
    } else {
        supplement_bounds_clause(output, address(), ctx.state);
    }
}

extern "C" void call_emit_b(address context, address clause) on cpu {
    CallClauseContext ctx = unsafe_position<CallClauseContext>(context);
    unsafe_position<address>(unsafe_address(address_bits(ctx.outputs) + ctx.emitted * size_of<address>())) = clause;
    unsafe_position<CallClauseContext>(context).emitted = ctx.emitted + 1u64;
}

void project_call_clauses_inner(
    address scope,
    address roots,
    usize root_count,
    u32 shared,
    CallLookupState state,
    address cache,
    u32 numeric_mode,
    address numeric_other,
    u32 precomputed_mode,
    address precomputed_facts,
    address out_clauses
) on cpu requires nonzero(state.lookup) {
    if (root_count == 0u64) { return; }
    CallClauseContext ctx = CallClauseContext(
        state, cache, numeric_mode, numeric_other, precomputed_mode, precomputed_facts, out_clauses, 0u64
    );
    CallProjectionHost host = CallProjectionHost(
        c_function(call_leaf_b),
        c_function(call_numeric_b),
        c_function(call_supplement_b),
        c_function(call_emit_b)
    );
    ProjectionRoots span = ProjectionRoots(roots, root_count);
    if (scope != address()) {
        project_call_in_scope(scope, span, address_of(ctx), shared, host);
    } else {
        project_call_graph(span, address_of(ctx), shared, host);
    }
}

extern "C" void project_call_clauses(
    address scope,
    address roots,
    usize root_count,
    u32 shared,
    CallLookupState state,
    address cache,
    u32 numeric_mode,
    address numeric_other,
    address out_clauses
) on cpu requires nonzero(state.lookup) {
    project_call_clauses_inner(
        scope, roots, root_count, shared, state, cache,
        numeric_mode, numeric_other, 0, address(), out_clauses
    );
}

struct PublicGuardEntry {
    address payload;
    OrderedTree facts;
    address projected;
    u32 has_possible;
    u32 possible;
    u32 has_facts;
    u32 pad;
};

struct PublicGuardTable {
    HashTable index;
    TraversalStack entries;
};

extern "C" address create_public_guard_table() on cpu {
    address table = alloc_bytes(size_of<PublicGuardTable>());
    unsafe_position<PublicGuardTable>(table) = PublicGuardTable(
        HashTable(address(), 0u64, 0u64),
        TraversalStack(address(), 0u64, 0u64)
    );
    return table;
}

extern "C" void drop_public_guard_table(address table_ptr) on cpu {
    if (table_ptr == address()) { return; }
    PublicGuardTable table = unsafe_position<PublicGuardTable>(table_ptr);
    usize i = 0u64;
    while (i < table.entries.length) {
        address ep = stack_slot(table.entries.records, i, size_of<PublicGuardEntry>());
        PublicGuardEntry entry = unsafe_position<PublicGuardEntry>(ep);
        if (entry.has_facts != 0) {
            OrderedTree f = entry.facts;
            fact_tree_clear(address_of(f));
        }
        if (entry.projected != address()) { clause_release(entry.projected); }
        clause_release_identity(entry.payload);
        i += 1u64;
    }
    traversal_stack_drop(table.entries);
    hash_table_drop(address_of(table.index));
    free_bytes(table_ptr);
}

u64 public_guard_slot(address table_ptr, address payload) on cpu {
    u64 key = address_bits(payload);
    PublicGuardTable table = unsafe_position<PublicGuardTable>(table_ptr);
    u64 slot_1 = hash_table_find(address_of(table.index), key);
    if (slot_1 == 0u64) {
        clause_retain_identity(payload);
        address ep = traversal_append(table.entries, size_of<PublicGuardEntry>());
        unsafe_position<PublicGuardEntry>(ep) = PublicGuardEntry(
            payload, OrderedTree(address(), 0u64, 0u64, 0u64), address(), 0, 0, 0, 0
        );
        slot_1 = table.entries.length;
        hash_table_bind(address_of(table.index), key, slot_1);
        unsafe_position<PublicGuardTable>(table_ptr) = table;
    }
    return slot_1;
}

address public_guard_at(address table_ptr, u64 slot_1) on cpu {
    return stack_slot(
        unsafe_position<PublicGuardTable>(table_ptr).entries.records,
        slot_1 - 1u64,
        size_of<PublicGuardEntry>()
    );
}

u32 compute_guard_facts(address cache, address source_slot, address out_facts) on cpu {
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    RequiredResult req = RequiredResult(empty, empty);
    if (clause_required_result(cache, source_slot, address_of(empty), address_of(req)) != RequiredAnswer::Possible) {
        return 0;
    }
    fact_tree_clear(address_of(req.roots));
    unsafe_position<OrderedTree>(out_facts) = req.facts;
    return 1;
}

extern "C" u32 public_guard_possible(address table_ptr, address source_slot, address cache) on cpu {
    address payload = unsafe_position<address>(source_slot);
    StoredClauseKind kind = unsafe_position<StoredClause>(payload).kind;
    if (kind == StoredClauseKind::Impossible) { return 0; }
    if (kind == StoredClauseKind::Facts) { return 1; }
    if (table_ptr == address()) {
        OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
        return u32(clause_required_result(cache, source_slot, address_of(empty), address()) == RequiredAnswer::Possible);
    }
    u64 slot_1 = public_guard_slot(table_ptr, payload);
    address ep = public_guard_at(table_ptr, slot_1);
    PublicGuardEntry entry = unsafe_position<PublicGuardEntry>(ep);
    if (entry.has_possible != 0) { return entry.possible; }
    OrderedTree computed = OrderedTree(address(), 0u64, 0u64, 0u64);
    u32 possible = compute_guard_facts(cache, source_slot, address_of(computed));
    ep = public_guard_at(table_ptr, slot_1);
    entry = unsafe_position<PublicGuardEntry>(ep);
    if (possible != 0) {
        entry.facts = computed;
        entry.has_facts = 1;
    }
    entry.possible = possible;
    entry.has_possible = 1;
    unsafe_position<PublicGuardEntry>(ep) = entry;
    return possible;
}

extern "C" address public_guard_project(
    address table_ptr, address source_slot, CallLookupState state, address cache
) on cpu requires nonzero(state.lookup) {
    address root_ref = source_slot;
    address projected = address();
    if (table_ptr == address()) {
        project_call_clauses_inner(
            address(), address_of(root_ref), 1u64, 1, state, cache,
            1, source_slot, 0, address(), address_of(projected)
        );
        return projected;
    }
    address payload = unsafe_position<address>(source_slot);
    u64 slot_1 = public_guard_slot(table_ptr, payload);
    address ep = public_guard_at(table_ptr, slot_1);
    PublicGuardEntry entry = unsafe_position<PublicGuardEntry>(ep);
    if (entry.projected != address()) {
        clause_retain(entry.projected);
        return entry.projected;
    }
    u32 pre_mode = 0;
    address pre_facts = address();
    OrderedTree local_facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    bool had_facts = entry.has_facts != 0;
    if (entry.has_possible != 0 && entry.possible == 0) {
        pre_mode = 2;
    } else if (had_facts) {
        local_facts = entry.facts;
        entry.facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        entry.has_facts = 0;
        unsafe_position<PublicGuardEntry>(ep) = entry;
        pre_mode = 1;
        pre_facts = address_of(local_facts);
    }
    project_call_clauses_inner(
        address(), address_of(root_ref), 1u64, 1, state, cache,
        1, source_slot, pre_mode, pre_facts, address_of(projected)
    );
    if (had_facts) { fact_tree_clear(address_of(local_facts)); }
    ep = public_guard_at(table_ptr, slot_1);
    entry = unsafe_position<PublicGuardEntry>(ep);
    clause_retain(projected);
    entry.projected = projected;
    unsafe_position<PublicGuardEntry>(ep) = entry;
    return projected;
}

void project_proof_conditions(
    address src_conds, address dst_conds, address components, usize component_count,
    CallLookupState state, address cache
) on cpu requires nonzero(state.lookup) {
    usize cond_w = components != address() ? component_count : unsafe_position<OrderedTree>(src_conds).count;
    if (cond_w == 0u64) { return; }
    usize present = 0u64;
    usize comp = 0u64;
    while (comp < cond_w) {
        if (condition_field(src_conds, select_source_component(components, comp)) != address()) {
            present += 1u64;
        }
        comp += 1u64;
    }
    condition_slots_resize(dst_conds, cond_w);
    if (present == 0u64) { return; }

    usize total_roots = present * 2u64;
    address roots = alloc_bytes(u64(total_roots) * u64(size_of<address>()));
    address outs = alloc_bytes(u64(total_roots) * u64(size_of<address>()));
    usize at = 0u64;
    comp = 0u64;
    while (comp < cond_w) {
        address payload = condition_field(src_conds, select_source_component(components, comp));
        if (payload != address()) {
            SourceNode view = clause_source(address_of(payload));
            unsafe_position<address>(unsafe_address(address_bits(roots) + at * size_of<address>())) = view.left;
            unsafe_position<address>(unsafe_address(address_bits(roots) + (at + 1u64) * size_of<address>())) = view.right;
            at += 2u64;
        }
        comp += 1u64;
    }
    project_call_clauses_inner(address(), roots, total_roots, 1, state, cache, 0, address(), 0, address(), outs);
    at = 0u64;
    comp = 0u64;
    while (comp < cond_w) {
        if (condition_field(src_conds, select_source_component(components, comp)) != address()) {
            address no = unsafe_position<address>(unsafe_address(address_bits(outs) + at * size_of<address>()));
            address yes = unsafe_position<address>(unsafe_address(address_bits(outs) + (at + 1u64) * size_of<address>()));
            condition_slots_set(dst_conds, comp, condition_payload(ProofConditionCases(no, yes)));
            at += 2u64;
        }
        comp += 1u64;
    }
    free_bytes(roots);
    free_bytes(outs);
}

extern "C" void project_call_proof(
    address source,
    address components,
    usize component_count,
    address output,
    CallLookupState state,
    address cache
) on cpu requires nonzero(state.lookup) {
    initialize_proof_record(output);
    ProofRecordColumns src = proof_record_columns(source);
    ProofRecordColumns dst = proof_record_columns(output);

    project_proof_conditions(src.conditions, dst.conditions, components, component_count, state, cache);
    copy_projected_ranges_and_nonzero(src, dst, components, component_count);

    usize orig_w = components != address() ? component_count : unsafe_position<OrderedTree>(src.origins).count;
    usize dom_w = components != address() ? component_count : unsafe_position<ProofColumn>(src.domains).count;
    usize total_w = max(orig_w, dom_w);
    if (total_w > 0u64) {
        proof_column_resize(dst.domains, ProofColumnKind::Domains, total_w);
        project_all_origins(src, dst, components, orig_w, state);
        project_all_domains(src, dst, components, dom_w, state);
    }

    complete_nonzero_slots(dst, cache);
}

address addr_slot_at(ProofColumn col, usize comp, usize stride) on cpu {
    if (comp >= col.count) { return address(); }
    return unsafe_address(address_bits(col.rows) + comp * stride);
}

address find_bound_address(
    address rows, usize origins, usize comp, CallLookupState state, usize stride,
    cfn<u32, address> has_addr
) on cpu requires nonzero(state.lookup) requires nonzero(has_addr) {
    if (comp >= origins) { return address(); }
    address row_addr = origin_row(rows, comp);
    OrderedTree row = unsafe_position<OrderedTree>(row_addr);
    usize index = row.count;
    while (index != 0u64) {
        index -= 1u64;
        address id = origin_list_get(row_addr, index);
        CallInputBinding b = state.lookup(state.context, id);
        if (b.kind == CallInputKind::Proof) {
            ProofColumn b_addrs = unsafe_position<ProofColumn>(proof_record_columns(b.proof).addresses);
            address slot = addr_slot_at(b_addrs, 0u64, stride);
            if (slot != address() && has_addr(slot) != 0) { return slot; }
        }
    }
    return address();
}

address ensure_addr_slot(address output_addresses, usize comp, ProofOwnedRows addr_rows) on cpu
    requires nonzero(addr_rows.stride) requires nonzero(addr_rows.empty) requires nonzero(addr_rows.drop) {
    if (unsafe_position<ProofColumn>(output_addresses).count <= comp) {
        proof_owned_column_resize(output_addresses, comp + 1u64, addr_rows);
    }
    return unsafe_address(address_bits(unsafe_position<ProofColumn>(output_addresses).rows) + comp * addr_rows.stride);
}

extern "C" void project_proof_addresses(
    address source,
    address output_addresses,
    u32 priority,
    CallLookupState state,
    ProofStorageRows host,
    address map_ctx,
    cfn<u32, address> has_addr,
    cfn<void, address, address, address> map_addr
) on cpu requires nonzero(state.lookup)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty)
    requires nonzero(host.addresses.copy) requires nonzero(host.addresses.drop)
    requires nonzero(has_addr) requires nonzero(map_addr) {
    ProofOwnedRows addr_rows = host.addresses;
    ProofRecordColumns src = proof_record_columns(source);
    ProofColumn src_addrs = unsafe_position<ProofColumn>(src.addresses);
    usize origins = unsafe_position<OrderedTree>(src.origins).count;
    usize count = max(origins, src_addrs.count);
    proof_owned_column_resize(output_addresses, src_addrs.count, addr_rows);
    usize comp = 0u64;
    while (comp < count) {
        address orig = addr_slot_at(src_addrs, comp, addr_rows.stride);
        bool has_orig = orig != address() && has_addr(orig) != 0;
        if (priority != 0 && has_orig) {
            map_addr(map_ctx, orig, ensure_addr_slot(output_addresses, comp, addr_rows));
        } else {
            address bound = find_bound_address(src.origins, origins, comp, state, addr_rows.stride, has_addr);
            if (bound != address()) {
                addr_rows.copy(bound, ensure_addr_slot(output_addresses, comp, addr_rows));
            } else if (priority == 0 && has_orig) {
                map_addr(map_ctx, orig, ensure_addr_slot(output_addresses, comp, addr_rows));
            }
        }
        comp += 1u64;
    }
}
