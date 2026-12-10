module bootstrap.call_fact_common;

import blink.windows.native_rows;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.call_domain;
import bootstrap.proof_range_storage;
import bootstrap.float_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;

const u64 FULL_MAX = 18446744073709551615u64;

void insert_fact_view(address facts, FactView view) on cpu {
    address key = fact_tree_prepare_key(facts);
    materialize_fact(view, key);
    fact_tree_insert(facts, key);
}

address checked_facts_from_tree(inout OrderedTree tree) on cpu {
    address box = alloc_zeroed(size_of<OrderedTree>());
    unsafe_position<OrderedTree>(box) = tree;
    tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    address clause = checked_clause_facts(box);
    free_bytes(box);
    return clause;
}

void combine_into(inout address current, address addition) on cpu {
    if (current == address()) {
        current = addition;
        return;
    }
    address combined = combine_clause_both(current, addition);
    clause_release(current);
    clause_release(addition);
    current = combined;
}

void include_condition_cases(inout address current, address proof) on cpu {
    address cond = proof_first_condition(proof);
    if (cond == address()) { return; }
    ProofConditionCases cases = borrowed_condition_cases(cond);
    address either = combine_clause_either(cases.no, cases.yes);
    combine_into(current, either);
}

void emit_bound_domains(address facts, BoundInput input, address target, u32 mode, CommonRangeView cr) on cpu {
    address doms = proof_first_domains(bound_proof(input));
    if (doms == address()) { return; }
    array<u8,4> scalars = array<u8,4>(cr.from, cr.low, cr.extended, cr.to);
    FactCursor cursor = domain_tree_cursor(doms);
    while (true) {
        address d = domain_tree_next(doms, address_of(cursor), 0);
        if (d == address()) { return; }
        if (mode == 2 && unsafe_position<DomainKind>(d) != DomainKind::CommonRange) { continue; }
        if (mode == 1) {
            IndexDomainKey copy = unsafe_position<IndexDomainKey>(d);
            address copy_ptr = unsafe_address(address_bits(address_of(copy)));
            if (!cast_index_domain(copy_ptr, address_of(scalars[0]), 4u64)) { continue; }
            insert_fact_view(facts, FactView(1, FactKind::Index, target, address(), copy_ptr, address(), 0u64, 0u64, 0, 0));
        } else {
            insert_fact_view(facts, FactView(1, FactKind::Index, target, address(), d, address(), 0u64, 0u64, 0, 0));
        }
    }
}

void extend_fact_tree(address dest, address src) on cpu {
    FactCursor cursor = fact_tree_cursor(src);
    while (true) {
        address f = fact_tree_next(src, address_of(cursor), 0);
        if (f == address()) { return; }
        fact_tree_insert(dest, f);
    }
}

CallOperandOut call_predicate_operand(NumericOperand orig, address orig_key, BoundInput input, u8 scalar) on cpu {
    if (orig.kind == OperandKind::Constant) {
        return CallOperandOut(1, unsafe_position<OperandKey>(orig_key), address());
    }
    if (input.binding.kind == CallInputKind::Proof) {
        BitRange full = BitRange(0u64, FULL_MAX);
        RangeRecords iv = proof_first_intervals(input.binding.proof, address_of(full));
        if (iv.count == 1u64) {
            BitRange pt = proof_range_record(iv.records, 0u64);
            if (pt.lower == pt.upper) {
                FactScalarView enc = inspect_fact_scalar(address_of(scalar));
                u64 bits = enc.kind == 2 ? float_bits(enc.width, pt.lower) : (pt.lower ^ enc.bias);
                return CallOperandOut(1, constant_operand_key(scalar, bits), address());
            }
        }
    }
    if (input.identity != address()) {
        return CallOperandOut(1, value_operand_key(input.identity), input.identity);
    }
    return CallOperandOut(0, constant_operand_key(scalar, 0u64), address());
}

bool fact_is_private_numeric(address fact_key, CallLookupState state) on cpu requires nonzero(state.lookup) {
    FactView fact = read_fact_fields(fact_key);
    if (fact.kind == FactKind::Below) {
        return lookup_bound(state, fact.first).identity == address()
            || lookup_bound(state, fact.second).identity == address();
    }
    if (fact.kind == FactKind::Index && unsafe_position<DomainKind>(fact.payload) == DomainKind::Computed) {
        if (lookup_bound(state, fact.first).identity == address()) { return true; }
        IndexDomainKey tmp;
        address tmp_ptr = unsafe_address(address_bits(address_of(tmp)));
        return project_computed_domain(fact.payload, state, tmp_ptr, address(), false).has_domain == 0;
    }
    return false;
}

bool fact_is_negated_private_computed(address fact_key, CallLookupState state) on cpu requires nonzero(state.lookup) {
    FactView fact = read_fact_fields(fact_key);
    if (fact.kind != FactKind::Outside || unsafe_position<DomainKind>(fact.payload) != DomainKind::Computed) {
        return false;
    }
    if (lookup_bound(state, fact.first).identity == address()) { return true; }
    IndexDomainKey tmp;
    address tmp_ptr = unsafe_address(address_bits(address_of(tmp)));
    return project_computed_domain(fact.payload, state, tmp_ptr, address(), false).has_domain == 0;
}
