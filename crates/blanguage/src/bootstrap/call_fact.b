module bootstrap.call_fact;
import blink.windows.native_rows;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.condition_evaluation;
import bootstrap.condition_topology;
import bootstrap.call_domain;
import bootstrap.proof_range_storage;
import bootstrap.scalar_values;
import bootstrap.float_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.predicate_cases;

const u64 FULL_MAX = 18446744073709551615u64;

struct CallOperandOut {
    u32 present;
    OperandKey key;
    address identity;
};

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
        return compare_call_below(fact.scalar, fact.flag, a, b);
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

address project_equal_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput left = lookup_bound(state, fact.first);
    BoundInput right = lookup_bound(state, fact.second);
    if (fact.kind == FactKind::Equal) {
        if (!has_bound(left) || !has_bound(right)) { return address(); }
        BitRange a = bound_range_hull(bound_proof(left), FULL_MAX, false);
        BitRange b = bound_range_hull(bound_proof(right), FULL_MAX, false);
        if (a.upper < b.lower || b.upper < a.lower) { return clause_impossible(); }
        if (left.identity == address() || right.identity == address()) { return address(); }
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        FactView out = fact;
        if (order_identity(left.identity, right.identity) <= i32(0)) {
            out.first = left.identity; out.second = right.identity;
        } else {
            out.first = right.identity; out.second = left.identity;
        }
        insert_fact_view(address_of(facts), out);
        CommonRangeView empty_cr = CommonRangeView(address(), u8(0), u8(0), u8(0), u8(0));
        emit_bound_domains(address_of(facts), left, right.identity, 0, empty_cr);
        emit_bound_domains(address_of(facts), right, left.identity, 0, empty_cr);
        address clause = checked_facts_from_tree(facts);
        include_condition_cases(clause, bound_proof(left));
        include_condition_cases(clause, bound_proof(right));
        return clause;
    }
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
        FactView out = fact;
        if (order_identity(left.identity, right.identity) <= i32(0)) {
            out.first = left.identity; out.second = right.identity;
        } else {
            out.first = right.identity; out.second = left.identity;
        }
        insert_fact_view(address_of(facts), out);
        return checked_facts_from_tree(facts);
    }
    return address();
}

address project_common_range_fact(CommonRangeView cr, address target_identity, CallLookupState state) on cpu requires nonzero(state.lookup) {
    BoundInput input = lookup_bound(state, cr.identity);
    if (!has_bound(input)) { return address(); }
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(bound_proof(input), address_of(full));
    RangeSetCastSummary summary = range_set_cast_summary(iv,
        RangeCastChain(u32(cr.from), u32(cr.low), u32(cr.extended), u32(cr.to), input.nonzero));
    BitPattern bits = call_common_bits(bound_proof(input), cr.from, cr.low, cr.extended, cr.to);
    FactScalarView scalar = inspect_fact_scalar(address_of(cr.to));
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    if (scalar.kind == 3) {
        u32 truth = proof_boolean_constant(bound_proof(input));
        if (truth < 2) {
            insert_fact_view(address_of(facts), FactView(1, FactKind::Boolean, target_identity, address(), address(), address(), 0u64, 0u64, truth, 0));
        }
    }
    u32 nz = input.nonzero;
    if (scalar.kind == 0 || scalar.kind == 1) {
        nz = (summary.contains == 0 || (bits.mask != 0u64 && bits.value != 0u64)) ? 1 : 0;
    }
    if (nz != 0) {
        insert_fact_view(address_of(facts), FactView(1, FactKind::NonZero, target_identity, address(), address(), address(), 0u64, 0u64, 0, 0));
    }
    if (scalar.kind != 3) {
        if (summary.hull.lower != 0u64) {
            insert_fact_view(address_of(facts), FactView(1, FactKind::Minimum, target_identity, address(), address(), address_of(cr.to), summary.hull.lower, scalar.mask, 0, 0));
        }
        if (summary.hull.upper != scalar.mask) {
            insert_fact_view(address_of(facts), FactView(1, FactKind::Maximum, target_identity, address(), address(), address_of(cr.to), summary.hull.upper, scalar.mask, 0, 0));
        }
    }
    emit_bound_domains(address_of(facts), input, target_identity, 1, cr);
    OriginSpan origs = bound_origins(input);
    usize at = 0u64;
    while (at < origs.count) {
        address oid = unsafe_address(address_bits(origs.records) + at * size_of<IdentityKey>());
        if (!is_element_identity(oid)) {
            IndexDomainKey ckey = common_range_cast_key(oid, cr.from, cr.low, cr.extended, cr.to);
            insert_fact_view(address_of(facts), FactView(1, FactKind::Index, target_identity, address(), address_of(ckey), address(), 0u64, 0u64, 0, 0));
        }
        at += 1u64;
    }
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

address project_predicate_fact(FactView fact, CallLookupState state) on cpu requires nonzero(state.lookup) {
    NumericPredicate orig = capture_key_predicate(fact.payload);
    PredicateOperands ptrs = predicate_operands(fact.payload);
    BoundInput left = BoundInput(CallInputBinding(address(), CallInputKind::Missing), address(), address(), 0);
    address left_id = operand_identity(ptrs.left);
    if (left_id != address()) {
        left = lookup_bound(state, left_id);
    }
    u8 sc = u8(u32(orig.scalar));
    CallOperandOut a = call_predicate_operand(orig.left, ptrs.left, left, sc);
    if (a.present == 0) { return address(); }
    BoundInput right = BoundInput(CallInputBinding(address(), CallInputKind::Missing), address(), address(), 0);
    address right_id = operand_identity(ptrs.right);
    if (right_id != address()) {
        right = lookup_bound(state, right_id);
    }
    CallOperandOut b = call_predicate_operand(orig.right, ptrs.right, right, sc);
    if (b.present == 0) { return address(); }
    PredicateKey pred = canonical_predicate_key(orig.operation, orig.scalar, a.key, b.key);
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    insert_fact_view(address_of(facts), FactView(1, FactKind::Predicate, address(), address(), address_of(pred), address(), 0u64, 0u64, fact.flag, 0));
    CommonRangeView empty_cr = CommonRangeView(address(), u8(0), u8(0), u8(0), u8(0));
    if (left.identity != address()) { emit_bound_domains(address_of(facts), left, left.identity, 2, empty_cr); }
    if (right.identity != address()) { emit_bound_domains(address_of(facts), right, right.identity, 2, empty_cr); }
    return checked_facts_from_tree(facts);
}

address project_call_fact(address fact_key, CallLookupState state) on cpu requires nonzero(state.lookup) {
    FactView fact = inspect_fact(fact_key);
    if (fact.kind == FactKind::Boolean || fact.kind == FactKind::Zero || fact.kind == FactKind::NonZero) {
        return project_boolean_fact(fact, state);
    }
    if (fact.kind == FactKind::Below) { return project_below_fact(fact, state); }
    if (fact.kind == FactKind::Equal || fact.kind == FactKind::NotEqual) { return project_equal_fact(fact, state); }
    if (fact.kind == FactKind::Index || fact.kind == FactKind::Outside) { return project_index_fact(fact, state); }
    if (fact.kind == FactKind::Minimum || fact.kind == FactKind::Maximum) { return project_bound_fact(fact, state); }
    if (fact.kind == FactKind::Predicate) { return project_predicate_fact(fact, state); }
    return address();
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

extern "C" u32 visit_table_contains(address visited, address source) on cpu {
    return u32(hash_table_find(visited, address_bits(unsafe_position<address>(source))) != 0u64);
}

extern "C" u32 clause_any_private(address root_slot, CallLookupState state, u32 outside_computed) on cpu requires nonzero(state.lookup) {
    TraversalStack stack = TraversalStack(address(), 0u64, 0u64);
    address visited = alloc_zeroed(size_of<HashTable>());
    clause_postorder_push(stack, root_slot);
    bool found = false;
    while (!found) {
        address source = clause_postorder_next(stack, visited, c_function(visit_table_contains));
        if (source == address()) { break; }
        address payload = unsafe_position<address>(source);
        hash_table_bind(visited, address_bits(payload), 1u64);
        if (unsafe_position<StoredClause>(payload).kind == StoredClauseKind::Facts) {
            address facts = query_facts_read(payload);
            FactCursor cursor = fact_tree_cursor(facts);
            while (true) {
                address f = fact_tree_next(facts, address_of(cursor), 0);
                if (f == address()) { break; }
                if (outside_computed != 0 ? fact_is_negated_private_computed(f, state) : fact_is_private_numeric(f, state)) {
                    found = true;
                    break;
                }
            }
        }
    }
    hash_table_drop(visited);
    free_bytes(visited);
    traversal_stack_drop(stack);
    return u32(found);
}

extern "C" u32 guard_clause_needs_numeric(address root_slot, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (clause_any_private(root_slot, state, 1) == 0) { return 0; }
    address negated = negate_graph(root_slot);
    address neg_slot = alloc_bytes(size_of<address>());
    unsafe_position<address>(neg_slot) = negated;
    u32 needs = clause_any_private(neg_slot, state, 0);
    free_bytes(neg_slot);
    clause_release(negated);
    return needs;
}

void extend_fact_tree(address dest, address src) on cpu {
    FactCursor cursor = fact_tree_cursor(src);
    while (true) {
        address f = fact_tree_next(src, address_of(cursor), 0);
        if (f == address()) { return; }
        fact_tree_insert(dest, f);
    }
}

extern "C" CallProjected project_leaf_facts(address facts_tree, CallLookupState state) on cpu requires nonzero(state.lookup) {
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    address complex = address();
    bool impossible = false;
    bool priv = false;
    FactCursor cursor = fact_tree_cursor(facts_tree);
    while (true) {
        address f = fact_tree_next(facts_tree, address_of(cursor), 0);
        if (f == address()) { break; }
        if (impossible) {
            if (!priv && fact_is_private_numeric(f, state)) { priv = true; break; }
            continue;
        }
        address mapped = project_call_fact(f, state);
        if (mapped == address()) {
            if (!priv) {
                FactKind kind = unsafe_position<FactKind>(f);
                if (kind == FactKind::Below
                    || (kind == FactKind::Index && unsafe_position<DomainKind>(read_fact_fields(f).payload) == DomainKind::Computed)) {
                    priv = true;
                }
            }
            continue;
        }
        if (complex == address()) {
            StoredClauseKind mk = unsafe_position<StoredClause>(mapped).kind;
            if (mk == StoredClauseKind::Impossible) {
                fact_tree_clear(address_of(projected));
                complex = mapped;
                impossible = true;
                if (priv) { break; }
                continue;
            }
            if (mk == StoredClauseKind::Facts) {
                extend_fact_tree(address_of(projected), query_facts_read(mapped));
                clause_release(mapped);
                continue;
            }
            address base = checked_facts_from_tree(projected);
            complex = combine_clause_both(base, mapped);
            clause_release(base);
            clause_release(mapped);
        } else {
            address next = combine_clause_both(complex, mapped);
            clause_release(complex);
            clause_release(mapped);
            complex = next;
        }
        if (unsafe_position<StoredClause>(complex).kind == StoredClauseKind::Impossible) {
            impossible = true;
            if (priv) { break; }
        }
    }
    if (complex != address()) {
        return CallProjected(complex, u32(priv));
    }
    return CallProjected(checked_facts_from_tree(projected), u32(priv));
}

address project_bound_facts_clause(address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup) {
    if (required_facts == address()) { return clause_impossible(); }
    OrderedTree projected = OrderedTree(address(), 0u64, 0u64, 0u64);
    address complex = address();
    FactCursor cursor = fact_tree_cursor(required_facts);
    while (true) {
        address f = fact_tree_next(required_facts, address_of(cursor), 0);
        if (f == address()) { break; }
        FactKind k = unsafe_position<FactKind>(f);
        if (k != FactKind::Minimum && k != FactKind::Maximum) { continue; }
        address mapped = project_call_fact(f, state);
        if (mapped == address()) { continue; }
        if (complex == address()) {
            StoredClauseKind mk = unsafe_position<StoredClause>(mapped).kind;
            if (mk == StoredClauseKind::Impossible) {
                fact_tree_clear(address_of(projected));
                complex = mapped;
                break;
            }
            if (mk == StoredClauseKind::Facts) {
                extend_fact_tree(address_of(projected), query_facts_read(mapped));
                clause_release(mapped);
                continue;
            }
            address base = checked_facts_from_tree(projected);
            complex = combine_clause_both(base, mapped);
            clause_release(base);
            clause_release(mapped);
        } else {
            address next = combine_clause_both(complex, mapped);
            clause_release(complex);
            clause_release(mapped);
            complex = next;
        }
        if (unsafe_position<StoredClause>(complex).kind == StoredClauseKind::Impossible) { break; }
    }
    return complex != address() ? complex : checked_facts_from_tree(projected);
}

extern "C" void supplement_bounds_clause(address mapped_slot, address required_facts, CallLookupState state) on cpu requires nonzero(state.lookup) {
    address current = unsafe_position<address>(mapped_slot);
    address numeric = project_bound_facts_clause(required_facts, state);
    if (unsafe_position<StoredClause>(numeric).kind == StoredClauseKind::Facts) {
        address bounds = alloc_zeroed(size_of<OrderedTree>());
        query_facts_take(numeric, bounds);
        if (unsafe_position<OrderedTree>(bounds).count == 0u64) {
            free_bytes(bounds);
            return;
        }
        address missing = alloc_zeroed(size_of<OrderedTree>());
        missing_call_bounds(mapped_slot, bounds, missing);
        fact_tree_clear(bounds);
        free_bytes(bounds);
        if (unsafe_position<OrderedTree>(missing).count == 0u64) {
            free_bytes(missing);
            return;
        }
        numeric = clause_facts(missing);
        free_bytes(missing);
    }
    address combined = combine_clause_both(current, numeric);
    clause_release(current);
    clause_release(numeric);
    unsafe_position<address>(mapped_slot) = combined;
}

