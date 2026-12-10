module bootstrap.predicate_cases_domains;

import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import codec.builtin_type;
import codec.scalar_ranges;

void impl_index_domains_below(address domains, address output, u32 strict) on cpu {
    if (domains == address()) { return; }
    FactCursor cursor = domain_tree_cursor(domains);
    IndexDomainKey key;
    address out = physical_key(address_of(key));
    while (true) {
        address domain = domain_tree_next(domains, address_of(cursor), 0);
        if (domain == address()) { return; }
        if (project_domain_key(domain, strict, out)) {
            domain_tree_insert(output, out);
        }
    }
}

void copy_domains(address source, address output) on cpu {
    if (source == address()) { return; }
    FactCursor cursor = domain_tree_cursor(source);
    while (true) {
        address domain = domain_tree_next(source, address_of(cursor), 0);
        if (domain == address()) { return; }
        domain_tree_insert(output, domain);
    }
}

void arithmetic_max_domains(address left_domains, address right_domains, address output) on cpu {
    OrderedTree scratch = OrderedTree(address(), 0u64, 0u64, 0u64);
    impl_index_domains_below(left_domains, address_of(scratch), 0);
    if (right_domains != address()) {
        IndexDomainKey key;
        address slot = physical_key(address_of(key));
        FactCursor cursor = domain_tree_cursor(right_domains);
        while (true) {
            address domain = domain_tree_next(right_domains, address_of(cursor), 0);
            if (domain == address()) { break; }
            if (project_domain_key(domain, 0, slot)
                && domain_tree_contains(address_of(scratch), slot) != 0) {
                domain_tree_insert(output, slot);
            }
        }
    }
    fact_tree_clear(address_of(scratch));
}

void arithmetic_shift_upper(address source, address output, u64 amount, bool add) on cpu {
    if (source == address()) { return; }
    IndexDomainKey key;
    address slot = physical_key(address_of(key));
    FactCursor cursor = domain_tree_cursor(source);
    while (true) {
        address domain = domain_tree_next(source, address_of(cursor), 0);
        if (domain == address()) { break; }
        DomainKind kind = unsafe_position<DomainKind>(domain);
        if (kind == DomainKind::Upper || kind == DomainKind::Shifted) {
            u64 offset = kind == DomainKind::Upper ? 40u64 : 72u64;
            u64 current = u64(unsafe_position<u32>(domain_field(domain, offset)));
            if (add) {
                u64 distance = current + amount;
                if (distance <= 4294967295u64) {
                    unsafe_position<IndexDomainKey>(slot) = unsafe_position<IndexDomainKey>(domain);
                    unsafe_position<u32>(domain_field(slot, offset)) = u32(distance);
                    domain_tree_insert(output, slot);
                }
            } else if (current >= amount) {
                unsafe_position<IndexDomainKey>(slot) = unsafe_position<IndexDomainKey>(domain);
                unsafe_position<u32>(domain_field(slot, offset)) = u32(current - amount);
                domain_tree_insert(output, slot);
            }
        }
    }
}

void arithmetic_add_shifted(address other, address base, address output) on cpu {
    if (other == address()) { return; }
    IndexDomainKey key;
    address slot = physical_key(address_of(key));
    FactCursor cursor = domain_tree_cursor(other);
    while (true) {
        address domain = domain_tree_next(other, address_of(cursor), 0);
        if (domain == address()) { break; }
        if (unsafe_position<DomainKind>(domain) == DomainKind::Upper) {
            write_domain_pair(slot, DomainKind::Shifted, base, domain_field(domain, 8u64),
                unsafe_position<u32>(domain_field(domain, 40u64)));
            domain_tree_insert(output, slot);
        }
    }
}

void arithmetic_add_offsets(address source, address base, address output, u64 amount) on cpu {
    IndexDomainKey key;
    address slot = physical_key(address_of(key));
    write_domain_bound(slot, DomainKind::Offset, base, u32(amount));
    domain_tree_insert(output, slot);
    if (source == address()) { return; }
    FactCursor cursor = domain_tree_cursor(source);
    while (true) {
        address domain = domain_tree_next(source, address_of(cursor), 0);
        if (domain == address()) { break; }
        if (unsafe_position<DomainKind>(domain) == DomainKind::Offset) {
            u64 distance = u64(unsafe_position<u32>(domain_field(domain, 40u64))) + amount;
            if (distance <= 4294967295u64) {
                unsafe_position<IndexDomainKey>(slot) = unsafe_position<IndexDomainKey>(domain);
                unsafe_position<u32>(domain_field(slot, 40u64)) = u32(distance);
                domain_tree_insert(output, slot);
            }
        }
    }
}

bool domains_have_room(address domains, address id) on cpu {
    if (domains == address()) { return false; }
    IndexDomainKey key;
    address slot = physical_key(address_of(key));
    write_domain_identity(slot, DomainKind::Room, id);
    return domain_tree_contains(domains, slot) != 0;
}

BitRange arithmetic_side_bounds(ArithmeticIndexSide side) on cpu {
    ProofRangeStorage storage = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    address slot = address_of(storage);
    proof_component_ranges(side.scalar, side.component, side.nonzero != 0, false, slot);
    BitRange hull = proof_range_hull(RangeRecords(proof_range_records(slot), storage.count));
    proof_range_drop(slot);
    return hull;
}

bool arithmetic_side_nonzero(ArithmeticIndexSide side) on cpu {
    u8 tag = u8(side.scalar);
    FactScalarView info = inspect_fact_scalar(address_of(tag));
    if (info.kind >= 2) { return false; }
    return side.nonzero != 0
        || (side.component.constant != 0 && side.component.bits != 0u64)
        || !range_set_contains(RangeRecords(side.component.records, side.component.count), info.bias);
}

bool arithmetic_shift_contains_zero(ArithmeticIndexSide right) on cpu {
    ProofRangeStorage ranges = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    address range_slot = address_of(ranges);
    proof_component_ranges(right.scalar, right.component, right.nonzero != 0, false, range_slot);
    ProofRangeStorage counts = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    address count_slot = address_of(counts);
    range_set_counts(RangeRecords(proof_range_records(range_slot), ranges.count), count_slot, u32(BuiltinScalar::U32));
    bool contains = range_set_contains(RangeRecords(proof_range_records(count_slot), counts.count), 0u64);
    proof_range_drop(count_slot);
    proof_range_drop(range_slot);
    return contains;
}

void arithmetic_div_rem_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, u32 operation) on cpu {
    BitRange rb = arithmetic_side_bounds(right);
    if (rb.lower == 0u64) { return; }
    u32 strict = operation == 3 && arithmetic_side_nonzero(left) && rb.lower > 1u64 ? 1 : 0;
    impl_index_domains_below(left.domains, output, strict);
    if (operation == 4) { impl_index_domains_below(right.domains, output, 1); }
}

void arithmetic_sub_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, BitRange lb, BitRange rb) on cpu {
    if (right.component.constant != 0 && lb.lower >= right.component.bits) {
        impl_index_domains_below(left.domains, output, right.component.bits != 0u64 ? 1 : 0);
    }
    if (lb.lower < rb.upper) { return; }
    IndexDomainKey key;
    address slot = physical_key(address_of(key));
    write_domain_bound(slot, DomainKind::Upper, left.identity, u32(rb.lower));
    domain_tree_insert(output, slot);
    if (left.component.constant != 0 && left.component.bits == 4294967295u64) {
        write_domain_identity(slot, DomainKind::Room, right.identity);
        domain_tree_insert(output, slot);
    }
    if (right.component.constant != 0) {
        arithmetic_shift_upper(left.domains, output, u64(u32(right.component.bits)), true);
    }
}

void arithmetic_add_sum_domains(ArithmeticIndexSide left, ArithmeticIndexSide right, address output) on cpu {
    IndexDomainKey sum_key;
    address sum_slot = physical_key(address_of(sum_key));
    write_domain_pair(sum_slot, DomainKind::Sum, left.identity, right.identity, 0);
    domain_tree_insert(output, sum_slot);
    if (right.component.constant != 0 && u64(u32(right.component.bits)) != 0u64) {
        arithmetic_add_offsets(left.domains, left.identity, output, u64(u32(right.component.bits)));
    }
    if (left.component.constant != 0 && u64(u32(left.component.bits)) != 0u64) {
        arithmetic_add_offsets(right.domains, right.identity, output, u64(u32(left.component.bits)));
    }
}

void arithmetic_add_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, BitRange lb, BitRange rb) on cpu {
    arithmetic_add_shifted(right.domains, left.identity, output);
    arithmetic_add_shifted(left.domains, right.identity, output);
    if (lb.upper + rb.upper <= 4294967295u64
        || domains_have_room(left.domains, right.identity)
        || domains_have_room(right.domains, left.identity)) {
        arithmetic_add_sum_domains(left, right, output);
    }
    if (right.component.constant != 0) {
        arithmetic_shift_upper(left.domains, output, u64(u32(right.component.bits)), false);
    }
    if (left.component.constant != 0) {
        arithmetic_shift_upper(right.domains, output, u64(u32(left.component.bits)), false);
    }
}

void impl_arithmetic_index_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, u32 operation) on cpu {
    if (operation == 10) {
        impl_index_domains_below(left.domains, output, 0);
        impl_index_domains_below(right.domains, output, 0);
        return;
    }
    if (operation == 11) { arithmetic_max_domains(left.domains, right.domains, output); return; }
    if ((operation == 5 || operation == 6) && same_origin(left.origins, right.origins)) {
        copy_domains(left.domains, output);
        copy_domains(right.domains, output);
        return;
    }
    if (operation == 5) {
        impl_index_domains_below(left.domains, output, 0);
        impl_index_domains_below(right.domains, output, 0);
        return;
    }
    if (operation == 4 || operation == 3) {
        arithmetic_div_rem_domains(left, right, output, operation);
        return;
    }
    if (operation == 9) {
        u32 strict = arithmetic_side_nonzero(left) && !arithmetic_shift_contains_zero(right) ? 1 : 0;
        impl_index_domains_below(left.domains, output, strict);
        return;
    }
    if (operation != 0 && operation != 1) { return; }
    BitRange lb = arithmetic_side_bounds(left);
    BitRange rb = arithmetic_side_bounds(right);
    if (operation == 1) { arithmetic_sub_domains(left, right, output, lb, rb); }
    else { arithmetic_add_domains(left, right, output, lb, rb); }
}

u32 length_relation_index(address index_domains, IdentityRecords length_origins,
    address length_domains, u64 margin) on cpu {
    if (index_domains == address()) { return 0; }
    IndexDomainKey sum_key;
    address sum_slot = physical_key(address_of(sum_key));
    FactCursor cursor = domain_tree_cursor(index_domains);
    while (true) {
        address domain = domain_tree_next(index_domains, address_of(cursor), 0);
        if (domain == address()) { return 0; }
        DomainKind kind = unsafe_position<DomainKind>(domain);
        if (kind == DomainKind::Data) {
            IdentityKey id = IdentityKey(IdentityKind::DataLength, 0, unsafe_position<u64>(domain_field(domain, 8u64)), 0u64, 0u64);
            if (origins_contain(length_origins, physical_key(address_of(id)))) { return 1; }
        } else if (kind == DomainKind::Tile) {
            IdentityKey id = IdentityKey(IdentityKind::TileLength, 0, 0u64, 0u64, 0u64);
            if (origins_contain(length_origins, physical_key(address_of(id)))) { return 1; }
        } else if (kind == DomainKind::View) {
            if (origins_contain(length_origins, domain_field(domain, 72u64))) { return 1; }
        } else if (kind == DomainKind::Upper) {
            if (u64(unsafe_position<u32>(domain_field(domain, 40u64))) >= margin
                && origins_contain(length_origins, domain_field(domain, 8u64))) { return 1; }
        } else if (kind == DomainKind::Shifted) {
            if (u64(unsafe_position<u32>(domain_field(domain, 72u64))) >= margin && length_domains != address()) {
                write_domain_pair(sum_slot, DomainKind::Sum, domain_field(domain, 8u64), domain_field(domain, 40u64), 0);
                if (domain_tree_contains(length_domains, sum_slot) != 0) { return 1; }
                write_domain_pair(sum_slot, DomainKind::Sum, domain_field(domain, 40u64), domain_field(domain, 8u64), 0);
                if (domain_tree_contains(length_domains, sum_slot) != 0) { return 1; }
            }
        }
    }
}

u32 length_relation_length(IdentityRecords index_origins, address index_domains,
    address length_domains, u64 margin) on cpu {
    if (length_domains == address()) { return 0; }
    IndexDomainKey lo_key;
    IndexDomainKey hi_key;
    address lo = physical_key(address_of(lo_key));
    address hi = physical_key(address_of(hi_key));
    FactCursor cursor = domain_tree_cursor(length_domains);
    while (true) {
        address domain = domain_tree_next(length_domains, address_of(cursor), 0);
        if (domain == address()) { return 0; }
        if (unsafe_position<DomainKind>(domain) == DomainKind::Offset) {
            u64 dist = u64(unsafe_position<u32>(domain_field(domain, 40u64)));
            address base = domain_field(domain, 8u64);
            if (dist >= margin) {
                if (origins_contain(index_origins, base)) { return 1; }
                if (index_domains != address()) {
                    write_domain_bound(lo, DomainKind::Offset, base, 0);
                    write_domain_bound(hi, DomainKind::Offset, base, u32(dist - margin));
                    if (domain_tree_contains_range(index_domains, lo, hi) != 0) { return 1; }
                }
            }
            if (index_domains != address()) {
                u32 minimum = dist >= margin ? 0 : 1;
                write_domain_bound(lo, DomainKind::Upper, base, minimum);
                write_domain_bound(hi, DomainKind::Upper, base, 4294967295);
                if (domain_tree_contains_range(index_domains, lo, hi) != 0) { return 1; }
            }
        }
    }
}

u32 impl_proof_length_relation(IdentityRecords index_origins, address index_domains,
    IdentityRecords length_origins, address length_domains, u32 strict) on cpu {
    u64 margin = u64(strict);
    if (length_relation_index(index_domains, length_origins, length_domains, margin) != 0) { return 1; }
    return length_relation_length(index_origins, index_domains, length_domains, margin);
}
