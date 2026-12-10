module bootstrap.call_fact_relations;

import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.call_domain;
import bootstrap.predicate_cases_types;
import bootstrap.predicate_cases_core;
import bootstrap.call_fact_common;

const u64 FULL_MAX = 18446744073709551615u64;

address project_boolean_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    u32 truth = fact.kind == FactKind::Boolean ? fact.flag : (fact.kind == FactKind::NonZero ? 1 : 0);
    BoundInput input = lookup_bound(state, fact.first);
    if (!has_bound(input)) { return address(); }
    if (truth == 0 && input.nonzero != 0) { return clause_impossible(); }
    address clause = address();
    address cond = proof_first_condition(bound_proof(input));
    if (cond != address()) {
        ProofConditionCases cases = borrowed_condition_cases(cond);
        address selected = truth == 0 ? cases.no : cases.yes;
        bool empty = unsafe_position<StoredClause>(selected).kind == StoredClauseKind::Facts
            && unsafe_position<OrderedTree>(query_facts_read(selected)).count == 0u64;
        if (!empty) {
            clause_retain(selected);
            clause = selected;
        }
    }
    if (input.identity != address()) {
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        FactView out = fact;
        out.first = input.identity;
        insert_fact_view(address_of(facts), out);
        combine_into(clause, checked_facts_from_tree(facts));
    }
    return clause;
}

address project_below_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput left = lookup_bound(state, fact.first);
    BoundInput right = lookup_bound(state, fact.second);
    if (!has_bound(left) || !has_bound(right)) { return address(); }
    if (left.identity != address() && right.identity != address()) {
        BitRange full_a = BitRange(0u64, FULL_MAX);
        BitRange full_b = BitRange(0u64, FULL_MAX);
        CallComparisonInput a = CallComparisonInput(left.identity, IdentityRecords(bound_origins(left).records, bound_origins(left).count),
            proof_first_domains(bound_proof(left)), proof_first_intervals(bound_proof(left), address_of(full_a)));
        CallComparisonInput b = CallComparisonInput(right.identity, IdentityRecords(bound_origins(right).records, bound_origins(right).count),
            proof_first_domains(bound_proof(right)), proof_first_intervals(bound_proof(right), address_of(full_b)));
        return impl_compare_call_below(fact.scalar, fact.flag, a, b);
    }
    u8 sc = unsafe_position<u8>(fact.scalar);
    NumericOperand dummy = NumericOperand(OperandKind::Value, NumericIdentity(IdentityKind::Register, 0u64, 0u64, 0u64), BuiltinScalar::F32, 0u64);
    CallOperandOut a = call_predicate_operand(dummy, address(), left, sc);
    if (a.present == 0) { return address(); }
    CallOperandOut b = call_predicate_operand(dummy, address(), right, sc);
    if (b.present == 0) { return address(); }
    ComparisonKind op = fact.flag != 0 ? ComparisonKind::Less : ComparisonKind::LessEqual;
    PredicateKey pred = canonical_predicate_key(op, fact_scalar_tag(fact.scalar), a.key, b.key);
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    insert_fact_view(address_of(facts), FactView(1, FactKind::Predicate, address(), address(), address_of(pred), address(), 0u64, 0u64, 1, 0));
    return checked_facts_from_tree(facts);
}

FactView ordered_pair_fact(FactView fact, address left_id, address right_id) on cpu {
    FactView out = fact;
    if (order_identity(left_id, right_id) <= i32(0)) {
        out.first = left_id; out.second = right_id;
    } else {
        out.first = right_id; out.second = left_id;
    }
    return out;
}

address project_equal_only(FactView fact, BoundInput left, BoundInput right) on cpu {
    if (!has_bound(left) || !has_bound(right)) { return address(); }
    BitRange a = bound_range_hull(bound_proof(left), FULL_MAX, false);
    BitRange b = bound_range_hull(bound_proof(right), FULL_MAX, false);
    if (a.upper < b.lower || b.upper < a.lower) { return clause_impossible(); }
    if (left.identity == address() || right.identity == address()) { return address(); }
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address facts_ptr = address_of(facts);
    insert_fact_view(facts_ptr, ordered_pair_fact(fact, left.identity, right.identity));
    CommonRangeView empty_cr = CommonRangeView(address(), u8(0), u8(0), u8(0), u8(0));
    emit_bound_domains(facts_ptr, left, right.identity, 0, empty_cr);
    emit_bound_domains(facts_ptr, right, left.identity, 0, empty_cr);
    address clause = checked_facts_from_tree(facts);
    include_condition_cases(clause, bound_proof(left));
    include_condition_cases(clause, bound_proof(right));
    return clause;
}

address project_not_equal_only(FactView fact, BoundInput left, BoundInput right) on cpu {
    if (has_bound(left) && has_bound(right)) {
        bool same = left.identity != address() && right.identity != address()
            && order_identity(left.identity, right.identity) == i32(0);
        u32 a_truth = proof_boolean_constant(bound_proof(left));
        u32 b_truth = proof_boolean_constant(bound_proof(right));
        BitRange a = bound_range_hull(bound_proof(left), FULL_MAX, false);
        BitRange b = bound_range_hull(bound_proof(right), FULL_MAX, false);
        if (same || (a_truth == 0 && b_truth == 0) || (a.lower == a.upper && b.lower == b.upper && a.lower == b.lower)) {
            return clause_impossible();
        }
        if ((a_truth < 2 && b_truth < 2 && a_truth != b_truth) || a.upper < b.lower || b.upper < a.lower) {
            return address();
        }
    }
    if (left.identity != address() && right.identity != address()) {
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        insert_fact_view(address_of(facts), ordered_pair_fact(fact, left.identity, right.identity));
        return checked_facts_from_tree(facts);
    }
    return address();
}

address project_equal_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput left = lookup_bound(state, fact.first);
    BoundInput right = lookup_bound(state, fact.second);
    if (fact.kind == FactKind::Equal) { return project_equal_only(fact, left, right); }
    return project_not_equal_only(fact, left, right);
}

struct ResolvedPredicateSide {
    CallOperandOut operand;
    BoundInput input;
};

ResolvedPredicateSide resolve_predicate_side(NumericOperand orig, address orig_key, u8 sc, CallLookupState state) on cpu
    requires nonzero(state.lookup) {
    BoundInput input = BoundInput(CallInputBinding(address(), CallInputKind::Missing), address(), address(), 0);
    address id = operand_identity(orig_key);
    if (id != address()) {
        input = lookup_bound(state, id);
    }
    return ResolvedPredicateSide(call_predicate_operand(orig, orig_key, input, sc), input);
}

void emit_predicate_side_domains(address facts, BoundInput side) on cpu {
    if (side.identity == address()) { return; }
    CommonRangeView empty_cr = CommonRangeView(address(), u8(0), u8(0), u8(0), u8(0));
    emit_bound_domains(facts, side, side.identity, 2, empty_cr);
}

address project_predicate_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    NumericPredicate orig = capture_key_predicate(fact.payload);
    PredicateOperands ptrs = predicate_operands(fact.payload);
    u8 sc = u8(u32(orig.scalar));
    ResolvedPredicateSide left = resolve_predicate_side(orig.left, ptrs.left, sc, state);
    if (left.operand.present == 0) { return address(); }
    ResolvedPredicateSide right = resolve_predicate_side(orig.right, ptrs.right, sc, state);
    if (right.operand.present == 0) { return address(); }
    PredicateKey pred = canonical_predicate_key(orig.operation, orig.scalar, left.operand.key, right.operand.key);
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address facts_ptr = address_of(facts);
    insert_fact_view(facts_ptr, FactView(1, FactKind::Predicate, address(), address(), address_of(pred), address(), 0u64, 0u64, fact.flag, 0));
    emit_predicate_side_domains(facts_ptr, left.input);
    emit_predicate_side_domains(facts_ptr, right.input);
    return checked_facts_from_tree(facts);
}
