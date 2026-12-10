module bootstrap.predicate_cases_core;

import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_range_storage;
import bootstrap.float_ranges;
import bootstrap.scalar_fold;
import codec.builtin_type;
import codec.scalar_ranges;

void insert_comparison_fact(address facts, FactView value) on cpu {
    address key = fact_tree_prepare_key(facts);
    materialize_fact(value, key);
    fact_tree_insert(facts, key);
}

void insert_comparison_domain(address facts, address id, address domain) on cpu {
    insert_comparison_fact(facts, FactView(1, FactKind::Index, id, address(), domain, address(), 0u64, 0u64, 0, 0));
}

void comparison_domains(address facts, ComparisonSource target, address domains, bool common_only) on cpu {
    if (domains == address()) { return; }
    FactCursor cursor = domain_tree_cursor(domains);
    while (true) {
        address domain = domain_tree_next(domains, address_of(cursor), 0);
        if (domain == address()) { return; }
        if (!common_only || unsafe_position<DomainKind>(domain) == DomainKind::CommonRange) {
            insert_comparison_domain(facts, target.identity, domain);
        }
    }
}

void comparison_project_domains(address facts, ComparisonSource target, address domains, u32 strict) on cpu {
    if (domains == address()) { return; }
    FactCursor cursor = domain_tree_cursor(domains);
    IndexDomainKey key;
    address out = physical_key(address_of(key));
    while (true) {
        address domain = domain_tree_next(domains, address_of(cursor), 0);
        if (domain == address()) { return; }
        if (project_domain_key(domain, strict, out)) {
            insert_comparison_domain(facts, target.identity, out);
        }
    }
}

void comparison_constraint_ends(address facts, ComparisonSource left, ComparisonSource right,
    u32 strict, address scalar, FactScalarView info, u64 left_min, u64 right_max) on cpu {
    insert_comparison_fact(facts, FactView(1, FactKind::Below, left.identity, right.identity, address(), scalar, 0u64, 0u64, strict, 0));
    if (right_max >= u64(strict)) {
        u64 upper = right_max - u64(strict);
        if (upper != info.mask) { insert_comparison_fact(facts, fact_bound(left.identity, scalar, upper, 0)); }
    }
    if (info.kind != 1) {
        IndexDomainKey key;
        address output = unsafe_address(address_bits(address_of(key)));
        write_domain_bound(output, DomainKind::Upper, right.identity, strict);
        insert_comparison_domain(facts, left.identity, output);
    }
    if (info.kind == 0 && info.width == 32) { comparison_project_domains(facts, left, right.domains, strict); }
    u64 lower = left_min + u64(strict);
    if (lower >= left_min && lower != 0u64 && lower <= info.mask) {
        insert_comparison_fact(facts, fact_bound(right.identity, scalar, lower, 1));
    }
}

BitRange comparison_range_at(RangeRecords spans, u64 index) on cpu {
    return proof_range_record(spans.records, index);
}

bool comparison_overlaps(RangeRecords left, RangeRecords right, u64 mask) on cpu {
    u64 a = 0u64;
    u64 b = 0u64;
    while (a < left.count && b < right.count) {
        BitRange low = comparison_range_at(left, a);
        BitRange high = comparison_range_at(right, b);
        u64 lower = max(low.lower, high.lower);
        if (lower > mask) { return false; }
        if (lower <= min(low.upper, high.upper)) { return true; }
        if (low.upper < high.upper) { a += 1u64; } else { b += 1u64; }
    }
    return false;
}

u64 comparison_right_max(RangeRecords ranges, BitRange first, u64 mask) on cpu {
    u64 accepted = 0u64;
    u64 end = ranges.count;
    u64 upper = first.upper;
    while (end - accepted > 1u64) {
        u64 middle = accepted + (end - accepted) / 2u64;
        BitRange range = comparison_range_at(ranges, middle);
        if (range.lower <= mask) { accepted = middle; upper = range.upper; } else { end = middle; }
    }
    return min(upper, mask);
}

address comparison_call_below(ComparisonOperands input, u32 strict) on cpu {
    if ((input.same != 0 && strict != 0) || input.left.ranges.count == 0u64 || input.right.ranges.count == 0u64) {
        return clause_impossible();
    }
    FactScalarView info = inspect_fact_scalar(input.scalar);
    BitRange left = comparison_range_at(input.left.ranges, 0u64);
    BitRange right = comparison_range_at(input.right.ranges, 0u64);
    if (left.lower > info.mask || right.lower > info.mask) { return clause_impossible(); }
    if (input.same != 0 && !comparison_overlaps(input.left.ranges, input.right.ranges, info.mask)) { return clause_impossible(); }
    u64 upper = comparison_right_max(input.right.ranges, right, info.mask);
    if (input.same == 0 && (left.lower > upper || (strict != 0 && left.lower == upper))) { return clause_impossible(); }
    // A right operand already bounded by the left can contradict this projected ordering.
    if (info.kind == 0 && input.right.source.domains != address()) {
        FactCursor cursor = domain_tree_cursor(input.right.source.domains);
        while (true) {
            let domain = domain_tree_next(input.right.source.domains, address_of(cursor), 0);
            if (domain == address()) { break; }
            if (unsafe_position<DomainKind>(domain) == DomainKind::Upper
                && order_identity(input.left.source.identity, domain_field(domain, 8u64)) == 0
                && (strict != 0 || unsafe_position<u32>(domain_field(domain, 40u64)) != 0)) {
                return clause_impossible();
            }
        }
    }
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address owner = unsafe_address(address_bits(address_of(facts)));
    comparison_constraint_ends(owner, input.left.source, input.right.source, strict, input.scalar, info, left.lower, upper);
    return checked_clause_facts(owner);
}

ComparisonKind comparison_complement(ComparisonKind operation) on cpu {
    if (operation == ComparisonKind::Equal) { return ComparisonKind::NotEqual; }
    if (operation == ComparisonKind::NotEqual) { return ComparisonKind::Equal; }
    if (operation == ComparisonKind::Less) { return ComparisonKind::GreaterEqual; }
    if (operation == ComparisonKind::Greater) { return ComparisonKind::LessEqual; }
    return operation == ComparisonKind::LessEqual ? ComparisonKind::Greater : ComparisonKind::Less;
}

bool comparison_possible(ComparisonOperands input, ComparisonKind op, BitRange left, BitRange right, bool shared_value) on cpu {
    if (input.same != 0) {
        return shared_value && (op == ComparisonKind::Equal || op == ComparisonKind::LessEqual || op == ComparisonKind::GreaterEqual);
    }
    if (op == ComparisonKind::Less) { return left.lower < right.upper; }
    if (op == ComparisonKind::Greater) { return left.upper > right.lower; }
    if (op == ComparisonKind::LessEqual) { return left.lower <= right.upper; }
    if (op == ComparisonKind::GreaterEqual) { return left.upper >= right.lower; }
    if (op == ComparisonKind::Equal) { return shared_value; }
    return left.lower != right.upper || left.upper != right.lower;
}

void comparison_equal_side(address facts, ComparisonSource target, ComparisonSource source, address scalar,
    BitRange bounds, FactScalarView info, u32 nonzero) on cpu {
    comparison_domains(facts, target, source.domains, false);
    if (bounds.lower != 0u64) { insert_comparison_fact(facts, fact_bound(target.identity, scalar, bounds.lower, 1)); }
    if (bounds.upper != info.mask) { insert_comparison_fact(facts, fact_bound(target.identity, scalar, bounds.upper, 0)); }
    if (nonzero != 0) {
        insert_comparison_fact(facts, FactView(1, FactKind::NonZero, target.identity, address(), address(), address(), 0u64, 0u64, 0, 0));
    }
}

void comparison_exclude_zero(address facts, address id, address scalar, BitRange other, FactScalarView info) on cpu {
    if (other.lower == info.bias && other.upper == info.bias) {
        FactView fact = info.kind == 1
            ? FactView(1, FactKind::NonZero, id, address(), address(), address(), 0u64, 0u64, 0, 0)
            : fact_bound(id, scalar, 1u64, 1);
        insert_comparison_fact(facts, fact);
    }
}

address comparison_integer_case(ComparisonOperands input, ComparisonKind op, BitRange left, BitRange right,
    FactScalarView info, bool shared_value, u32 left_nonzero, u32 right_nonzero) on cpu {
    if (!comparison_possible(input, op, left, right, shared_value)) { return clause_impossible(); }
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address owner = unsafe_address(address_bits(address_of(facts)));
    if (op == ComparisonKind::Equal || op == ComparisonKind::NotEqual) {
        address a = input.left.source.identity;
        address b = input.right.source.identity;
        bool ordered = order_identity(a, b) <= 0;
        FactKind kind = op == ComparisonKind::Equal ? FactKind::Equal : FactKind::NotEqual;
        insert_comparison_fact(owner, FactView(1, kind, ordered ? a : b, ordered ? b : a, address(), address(), 0u64, 0u64, 0, 0));
        if (op == ComparisonKind::Equal) {
            comparison_equal_side(owner, input.left.source, input.right.source, input.scalar, right, info, right_nonzero);
            comparison_equal_side(owner, input.right.source, input.left.source, input.scalar, left, info, left_nonzero);
        } else {
            comparison_exclude_zero(owner, a, input.scalar, right, info);
            comparison_exclude_zero(owner, b, input.scalar, left, info);
        }
    } else {
        u32 strict = u32(op == ComparisonKind::Less || op == ComparisonKind::Greater);
        if (op == ComparisonKind::Greater || op == ComparisonKind::GreaterEqual) {
            comparison_constraint_ends(owner, input.right.source, input.left.source, strict, input.scalar, info, right.lower, left.upper);
        } else {
            comparison_constraint_ends(owner, input.left.source, input.right.source, strict, input.scalar, info, left.lower, right.upper);
        }
    }
    return checked_clause_facts(owner);
}

ComparisonCases comparison_case_order(address no, address yes, u32 operation) on cpu {
    return operation == u32(ComparisonKind::NotEqual) ? ComparisonCases(yes, no) : ComparisonCases(no, yes);
}

BitRange comparison_hull(RangeRecords ranges) on cpu {
    return BitRange(comparison_range_at(ranges, 0u64).lower, comparison_range_at(ranges, ranges.count - 1u64).upper);
}

ComparisonCases comparison_integer(ComparisonOperands input, u32 operation, u32 left_nonzero, u32 right_nonzero) on cpu {
    if (input.left.ranges.count == 0u64 || input.right.ranges.count == 0u64) {
        return ComparisonCases(clause_impossible(), clause_impossible());
    }
    ComparisonKind op = ComparisonKind(operation == u32(ComparisonKind::NotEqual) ? u32(ComparisonKind::Equal) : operation);
    FactScalarView info = inspect_fact_scalar(input.scalar);
    BitRange left = comparison_hull(input.left.ranges);
    BitRange right = comparison_hull(input.right.ranges);
    bool relevant = input.same != 0 || op == ComparisonKind::Equal;
    bool shared_value = relevant && comparison_overlaps(input.left.ranges, input.right.ranges, 18446744073709551615u64);
    address no = comparison_integer_case(input, comparison_complement(op), left, right, info, shared_value, left_nonzero, right_nonzero);
    address yes = comparison_integer_case(input, op, left, right, info, shared_value, left_nonzero, right_nonzero);
    if (op == ComparisonKind::Equal && !(left.lower == info.bias && left.upper == info.bias) && !(right.lower == info.bias && right.upper == info.bias)) {
        address below = comparison_integer_case(input, ComparisonKind::Less, left, right, info, shared_value, left_nonzero, right_nonzero);
        address above = comparison_integer_case(input, ComparisonKind::Greater, left, right, info, shared_value, left_nonzero, right_nonzero);
        address ordered = combine_clause_either(below, above);
        clause_release(above);
        clause_release(below);
        address refined = combine_clause_both(no, ordered);
        clause_release(ordered);
        clause_release(no);
        no = refined;
    }
    return comparison_case_order(no, yes, operation);
}

void comparison_float_side(address facts, ComparisonSource source, address scalar, BitRange finite, u32 truth) on cpu {
    comparison_domains(facts, source, source.domains, true);
    if (truth != 0) {
        insert_comparison_fact(facts, fact_bound(source.identity, scalar, finite.lower, 1));
        insert_comparison_fact(facts, fact_bound(source.identity, scalar, finite.upper, 0));
    }
}

address comparison_float_case(address scalar, ComparisonSource left, ComparisonSource right,
    address predicate, BitRange finite, u32 truth) on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    address owner = unsafe_address(address_bits(address_of(facts)));
    insert_comparison_fact(owner, FactView(1, FactKind::Predicate, address(), address(), predicate, address(), 0u64, 0u64, truth, 0));
    comparison_float_side(owner, left, scalar, finite, truth);
    comparison_float_side(owner, right, scalar, finite, truth);
    return checked_clause_facts(owner);
}

PredicateKey comparison_predicate(ComparisonKind op, BuiltinScalar scalar, address left_operand, address right_operand) on cpu {
    address a = left_operand;
    address b = right_operand;
    if (op == ComparisonKind::Greater || op == ComparisonKind::GreaterEqual
        || (op == ComparisonKind::Equal && order_operand(a, b) > 0)) {
        a = right_operand;
        b = left_operand;
    }
    ComparisonKind canonical = op == ComparisonKind::Greater ? ComparisonKind::Less :
        (op == ComparisonKind::GreaterEqual ? ComparisonKind::LessEqual : op);
    return PredicateKey(u8(u32(canonical)), u8(u32(scalar)),
        unsafe_position<OperandKey>(a), unsafe_position<OperandKey>(b));
}

ComparisonCases comparison_float(address scalar, ComparisonSource left, ComparisonSource right,
    address left_operand, address right_operand, u32 operation) on cpu {
    ComparisonKind op = ComparisonKind(operation == u32(ComparisonKind::NotEqual) ? u32(ComparisonKind::Equal) : operation);
    PredicateKey key = comparison_predicate(op, fact_scalar_tag(scalar), left_operand, right_operand);
    address predicate = unsafe_address(address_bits(address_of(key)));
    u32 width = inspect_fact_scalar(scalar).width;
    u64 negative = width == 32 ? 4286578688u64 : 18442240474082181120u64;
    u64 positive = width == 32 ? 2139095040u64 : 9218868437227405312u64;
    BitRange finite = BitRange(float_order(width, negative), float_order(width, positive));
    address no = comparison_float_case(scalar, left, right, predicate, finite, 0);
    address yes = comparison_float_case(scalar, left, right, predicate, finite, 1);
    return comparison_case_order(no, yes, operation);
}

address comparison_boolean_case(address a, address b, address c, address d) on cpu {
    address first = combine_clause_both(a, b);
    address second = combine_clause_both(c, d);
    address result = combine_clause_either(first, second);
    clause_release(second);
    clause_release(first);
    return result;
}

ComparisonCases comparison_boolean(ComparisonCases left, ComparisonCases right, u32 operation) on cpu {
    address no = comparison_boolean_case(left.no, right.yes, left.yes, right.no);
    address yes = comparison_boolean_case(left.no, right.no, left.yes, right.yes);
    return comparison_case_order(no, yes, operation);
}

OrderedTree empty_facts() on cpu {
    return OrderedTree(address(), 0u64, 0u64, 0u64);
}

address moved_case(address facts, bool possible) on cpu {
    if (possible) { return checked_clause_facts(facts); }
    fact_tree_clear(facts);
    return clause_impossible();
}

ComparisonCases constant_cases(bool value) on cpu {
    OrderedTree facts = empty_facts();
    address live = clause_facts(address_of(facts));
    address blocked = clause_impossible();
    return value ? ComparisonCases(blocked, live) : ComparisonCases(live, blocked);
}

void put_bound(address facts, address identity, address scalar, u64 value, u32 minimum) on cpu {
    insert_comparison_fact(facts, fact_bound(identity, scalar, value, minimum));
}

void put_equality(address facts, address a, address b, FactKind kind) on cpu {
    bool ordered = order_identity(a, b) <= 0;
    insert_comparison_fact(facts, FactView(1, kind, ordered ? a : b, ordered ? b : a, address(), address(), 0u64, 0u64, 0, 0));
}

ComparisonRanges comparison_ranges(address id, address domains, address records, usize count) on cpu {
    return ComparisonRanges(ComparisonSource(id, domains), RangeRecords(records, count));
}

address empty_comparison_clause() on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    return clause_facts(address_of(facts));
}

ComparisonCases empty_comparison_cases() on cpu {
    return ComparisonCases(empty_comparison_clause(), empty_comparison_clause());
}

address impl_compare_call_below(address scalar, u32 strict, CallComparisonInput left, CallComparisonInput right) on cpu {
    let a = comparison_ranges(left.identity, left.domains, left.ranges.records, left.ranges.count);
    let b = comparison_ranges(right.identity, right.domains, right.ranges.records, right.ranges.count);
    return comparison_call_below(ComparisonOperands(a, b, scalar, u32(same_origin(left.origins, right.origins))), strict);
}
