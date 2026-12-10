module bootstrap.call_proof;
import blink.windows.native_rows;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.call_domain;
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

usize classify_nonzero_slot(ProofRecordColumns dst, usize comp, address pending_comps, address pending_roots, usize pending_count) on cpu {
    address payload = condition_field(dst.conditions, comp);
    if (payload == address() || dst_is_nonzero(dst.nonzero, comp)) { return pending_count; }
    address zero = borrowed_condition_cases(payload).no;
    StoredClauseKind kind = unsafe_position<StoredClause>(zero).kind;
    if (kind == StoredClauseKind::Impossible) {
        set_nonzero_flag(dst.nonzero, comp);
        return pending_count;
    }
    if (kind == StoredClauseKind::Facts) { return pending_count; }
    unsafe_position<usize>(unsafe_address(address_bits(pending_comps) + pending_count * size_of<usize>())) = comp;
    unsafe_position<address>(unsafe_address(address_bits(pending_roots) + pending_count * size_of<address>())) = zero;
    return pending_count + 1u64;
}

void complete_nonzero_slots(ProofRecordColumns dst,
    cfn<void,address,usize,address> check_zero_cases) on cpu requires nonzero(check_zero_cases) {
    usize cond_count = unsafe_position<OrderedTree>(dst.conditions).count;
    if (cond_count == 0u64) { return; }
    address pending_comps = alloc_bytes(u64(cond_count) * u64(size_of<usize>()));
    address pending_roots = alloc_bytes(u64(cond_count) * u64(size_of<address>()));
    usize pending_count = 0u64;
    usize comp = 0u64;
    while (comp < cond_count) {
        pending_count = classify_nonzero_slot(dst, comp, pending_comps, pending_roots, pending_count);
        comp += 1u64;
    }
    if (pending_count > 0u64) {
        address possible_flags = alloc_zeroed(u64(pending_count));
        check_zero_cases(pending_roots, pending_count, possible_flags);
        usize i = 0u64;
        while (i < pending_count) {
            if (unsafe_position<u8>(unsafe_address(address_bits(possible_flags) + i)) == u8(0)) {
                usize target = unsafe_position<usize>(unsafe_address(address_bits(pending_comps) + i * size_of<usize>()));
                set_nonzero_flag(dst.nonzero, target);
            }
            i += 1u64;
        }
        free_bytes(possible_flags);
    }
    free_bytes(pending_comps);
    free_bytes(pending_roots);
}

extern "C" void project_proof_body(
    address source,
    address components,
    usize component_count,
    address output,
    address context,
    cfn<CallInputBinding,address,address> lookup,
    cfn<void,address,usize,address> check_zero_cases
) on cpu requires nonzero(lookup) requires nonzero(check_zero_cases) {
    ProofRecordColumns src = proof_record_columns(source);
    ProofRecordColumns dst = proof_record_columns(output);
    CallLookupState state = CallLookupState(context, lookup);

    copy_projected_ranges_and_nonzero(src, dst, components, component_count);

    usize orig_w = components != address() ? component_count : unsafe_position<OrderedTree>(src.origins).count;
    usize dom_w = components != address() ? component_count : unsafe_position<ProofColumn>(src.domains).count;
    usize total_w = max(orig_w, dom_w);
    if (total_w > 0u64) {
        proof_column_resize(dst.domains, ProofColumnKind::Domains, total_w);
        project_all_origins(src, dst, components, orig_w, state);
        project_all_domains(src, dst, components, dom_w, state);
    }

    complete_nonzero_slots(dst, check_zero_cases);
}
