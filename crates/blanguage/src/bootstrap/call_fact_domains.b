module bootstrap.call_fact_domains;

import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.call_domain;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import bootstrap.call_fact_common;

const u64 FULL_MAX = 18446744073709551615u64;

void emit_common_range_scalar_facts(address facts, CommonRangeView cr, address target_identity,
    BoundInput input, RangeSetCastSummary summary, BitPattern bits) on cpu {
    FactScalarView scalar = inspect_fact_scalar(address_of(cr.to));
    if (scalar.kind == 3) {
        u32 truth = proof_boolean_constant(bound_proof(input));
        if (truth < 2) {
            insert_fact_view(facts, FactView(1, FactKind::Boolean, target_identity, address(), address(), address(), 0u64, 0u64, truth, 0));
        }
    }
    u32 nz = input.nonzero;
    if (scalar.kind == 0 || scalar.kind == 1) {
        nz = (summary.contains == 0 || (bits.mask != 0u64 && bits.value != 0u64)) ? 1 : 0;
    }
    if (nz != 0) {
        insert_fact_view(facts, FactView(1, FactKind::NonZero, target_identity, address(), address(), address(), 0u64, 0u64, 0, 0));
    }
    if (scalar.kind != 3) {
        if (summary.hull.lower != 0u64) {
            insert_fact_view(facts, FactView(1, FactKind::Minimum, target_identity, address(), address(), address_of(cr.to), summary.hull.lower, scalar.mask, 0, 0));
        }
        if (summary.hull.upper != scalar.mask) {
            insert_fact_view(facts, FactView(1, FactKind::Maximum, target_identity, address(), address(), address_of(cr.to), summary.hull.upper, scalar.mask, 0, 0));
        }
    }
}

void emit_common_range_origins(address facts, CommonRangeView cr, address target_identity, OriginSpan origs) on cpu {
    usize at = 0u64;
    while (at < origs.count) {
        address oid = unsafe_address(address_bits(origs.records) + at * size_of<IdentityKey>());
        if (!is_element_identity(oid)) {
            IndexDomainKey ckey = common_range_cast_key(oid, cr.from, cr.low, cr.extended, cr.to);
            insert_fact_view(facts, FactView(1, FactKind::Index, target_identity, address(), address_of(ckey), address(), 0u64, 0u64, 0, 0));
        }
        at += 1u64;
    }
}

address project_common_range_fact(CommonRangeView cr, address target_identity, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput input = lookup_bound(state, cr.identity);
    if (!has_bound(input)) { return address(); }
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(bound_proof(input), address_of(full));
    RangeSetCastSummary summary = range_set_cast_summary(iv,
        RangeCastChain(u32(cr.from), u32(cr.low), u32(cr.extended), u32(cr.to), input.nonzero));
    BitPattern bits = call_common_bits(bound_proof(input), cr.from, cr.low, cr.extended, cr.to);
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address facts_ptr = address_of(facts);
    emit_common_range_scalar_facts(facts_ptr, cr, target_identity, input, summary, bits);
    emit_bound_domains(facts_ptr, input, target_identity, 1, cr);
    emit_common_range_origins(facts_ptr, cr, target_identity, bound_origins(input));
    if (facts.count != 0u64) { return checked_facts_from_tree(facts); }
    return address();
}

address project_index_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput target = lookup_bound(state, fact.first);
    if (target.identity == address()) { return address(); }
    if (fact.kind == FactKind::Index) {
        CommonRangeView cr = inspect_common_range_view(fact.payload);
        if (cr.identity != address()) {
            return project_common_range_fact(cr, target.identity, state);
        }
    }
    IndexDomainKey mapped;
    address mapped_ptr = unsafe_address(address_bits(address_of(mapped)));
    DomainProjectionOut dom = project_call_domain(fact.payload, state, mapped_ptr, address(), false);
    if (dom.has_domain != 0) {
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        FactView out = fact;
        out.first = target.identity;
        out.payload = mapped_ptr;
        insert_fact_view(address_of(facts), out);
        return checked_facts_from_tree(facts);
    }
    return address();
}

address project_bound_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput input = lookup_bound(state, fact.first);
    if (has_bound(input)) {
        BitRange val = bound_range_hull(bound_proof(input), fact.mask, true);
        if (fact.kind == FactKind::Minimum) {
            if (val.lower >= fact.value) { return address(); }
            if (val.upper < fact.value) { return clause_impossible(); }
        } else {
            if (val.upper <= fact.value) { return address(); }
            if (val.lower > fact.value) { return clause_impossible(); }
        }
    }
    if (input.identity != address()) {
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        FactView out = fact;
        out.first = input.identity;
        insert_fact_view(address_of(facts), out);
        return checked_facts_from_tree(facts);
    }
    return address();
}
