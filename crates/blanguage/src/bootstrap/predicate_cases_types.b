module bootstrap.predicate_cases_types;

import bootstrap.fact_key;

address physical_key(address value) on cpu { return unsafe_address(address_bits(value)); }

address domain_field(address domain, u64 offset) on cpu {
    return unsafe_address(address_bits(domain) + offset);
}

address identity_at(IdentityRecords identities, usize at) on cpu {
    return unsafe_address(address_bits(identities.records) + at * size_of<IdentityKey>());
}

bool same_origin(IdentityRecords left, IdentityRecords right) on cpu {
    usize a = 0u64;
    while (a < left.count) {
        usize b = 0u64;
        while (b < right.count) {
            if (order_identity(identity_at(left, a), identity_at(right, b)) == 0) { return true; }
            b += 1u64;
        }
        a += 1u64;
    }
    return false;
}

bool origins_contain(IdentityRecords origins, address target) on cpu {
    u64 i = 0u64;
    while (i < u64(origins.count)) {
        address item = unsafe_address(address_bits(origins.records) + i * size_of<IdentityKey>());
        if (order_identity(item, target) == 0) { return true; }
        i += 1u64;
    }
    return false;
}

void write_domain_identity(address out, DomainKind kind, address id) on cpu {
    unsafe_position<DomainKind>(out) = kind;
    unsafe_position<IdentityKey>(domain_field(out, 8u64)) = unsafe_position<IdentityKey>(id);
}

void write_domain_pair(address out, DomainKind kind, address first, address second, u32 distance) on cpu {
    unsafe_position<DomainKind>(out) = kind;
    unsafe_position<IdentityKey>(domain_field(out, 8u64)) = unsafe_position<IdentityKey>(first);
    unsafe_position<IdentityKey>(domain_field(out, 40u64)) = unsafe_position<IdentityKey>(second);
    if (kind == DomainKind::Shifted) { unsafe_position<u32>(domain_field(out, 72u64)) = distance; }
}

bool project_domain_key(address domain, u32 strict, address out) on cpu {
    DomainKind kind = unsafe_position<DomainKind>(domain);
    if (kind == DomainKind::Data || kind == DomainKind::Tile || kind == DomainKind::View
        || kind == DomainKind::ApplicationData || kind == DomainKind::Room) {
        unsafe_position<IndexDomainKey>(out) = unsafe_position<IndexDomainKey>(domain);
        return true;
    }
    if (kind == DomainKind::DataLength || kind == DomainKind::TileLength
        || kind == DomainKind::ViewLength || kind == DomainKind::ApplicationLength) {
        if (strict == 0) { return false; }
        unsafe_position<IndexDomainKey>(out) = unsafe_position<IndexDomainKey>(domain);
        if (kind == DomainKind::DataLength) { unsafe_position<DomainKind>(out) = DomainKind::Data; }
        else if (kind == DomainKind::TileLength) { unsafe_position<DomainKind>(out) = DomainKind::Tile; }
        else if (kind == DomainKind::ViewLength) { unsafe_position<DomainKind>(out) = DomainKind::View; }
        else { unsafe_position<DomainKind>(out) = DomainKind::ApplicationData; }
        return true;
    }
    if (kind == DomainKind::Upper || kind == DomainKind::Shifted) {
        u64 offset = kind == DomainKind::Upper ? 40u64 : 72u64;
        u64 distance = u64(unsafe_position<u32>(domain_field(domain, offset))) + u64(strict);
        if (distance <= 4294967295u64) {
            unsafe_position<IndexDomainKey>(out) = unsafe_position<IndexDomainKey>(domain);
            unsafe_position<u32>(domain_field(out, offset)) = u32(distance);
            return true;
        }
    }
    return false;
}
