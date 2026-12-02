module bootstrap.instance_domain;
import bootstrap.ast_storage;

address at(address bytes, u64 offset) on cpu {
    return unsafe_address(address_bits(bytes) + offset);
}

Slice domain_at(InstanceDomains domains, u64 column) on cpu {
    if (column < domains.type_count) {
        u64 count = unsafe_position<u64>(at(domains.type_sizes, column * size_of<u64>()));
        return Slice(0u64, count);
    }
    u64 slot = domains.values.offset + (column - domains.type_count) * size_of<u64>();
    u64 offset = unsafe_position<u64>(at(domains.value_nodes, slot));
    Optional<Slice> choices = unsafe_position<ValueParameterNode>(at(domains.value_nodes, offset)).choices;
    if (choices.present == 0) { return Slice(0u64, 0u64); }
    return choices.value;
}

u32 domain_value(address nodes, Slice choices, u64 index) on cpu {
    return unsafe_position<u32>(at(nodes, choices.offset + index * size_of<u32>()));
}

extern "C" bool accepts_const(address nodes, Optional<Slice> choices, u32 value) on cpu {
    if (choices.present == 0) { return true; }

    u64 first = 0u64;
    u64 last = choices.value.count;
    while (first < last) {
        u64 middle = first + (last - first) / 2u64;
        u32 candidate = domain_value(nodes, choices.value, middle);
        if (candidate == value) { return true; }
        if (candidate < value) { first = middle + 1u64; }
        else { last = middle; }
    }
    return false;
}

void select_choice(InstanceDomains domains, InstanceRow row, Slice domain, u64 column, u64 index) on cpu {
    unsafe_position<u64>(at(row.indices, column * size_of<u64>())) = index;
    if (column >= domains.type_count) {
        u32 value = domain_value(domains.value_nodes, domain, index);
        unsafe_position<u32>(at(row.values, (column - domains.type_count) * size_of<u32>())) = value;
    }
}

u32 advance_row(InstanceDomains domains, InstanceRow row, u32 first) on cpu {
    u64 count = domains.type_count + domains.values.count;
    if (first != 0) {
        u64 column = 0u64;
        while (column < count) {
            Slice domain = domain_at(domains, column);
            if (domain.count == 0u64) { return 0; }
            select_choice(domains, row, domain, column, 0u64);
            column += 1u64;
        }
        return 1;
    }

    u64 column = count;
    while (column > 0u64) {
        column -= 1u64;
        Slice domain = domain_at(domains, column);
        u64 index = unsafe_position<u64>(at(row.indices, column * size_of<u64>())) + 1u64;
        if (index < domain.count) {
            select_choice(domains, row, domain, column, index);
            return 1;
        }
        select_choice(domains, row, domain, column, 0u64);
    }
    return 0;
}

extern "C" InstanceStep step(inout InstanceCursor cursor, InstanceDomains domains, InstanceRow row) on cpu {
    while (cursor.next_type < domains.types.count) {
        u64 slot = domains.types.offset + cursor.next_type * size_of<u64>();
        u64 offset = unsafe_position<u64>(at(domains.type_nodes, slot));
        let parameter = unsafe_position<TypeParameterNode>(at(domains.type_nodes, offset));
        cursor.next_type += 1u64;
        if (parameter.family.present == 0) { continue; }
        u64 family_offset = parameter.family.value.offset;
        if (cursor.open == 0) { return InstanceStep::Collect(family_offset); }
        let family = unsafe_position<TypeFamilyNode>(at(domains.type_nodes, family_offset));
        match (family) {
            TypeFamilyNode::Named(name) { return InstanceStep::Validate(name); }
            TypeFamilyNode::Numeric() {}
            TypeFamilyNode::Floating() {}
            TypeFamilyNode::Integer() {}
            TypeFamilyNode::ScalarNumeric() {}
            TypeFamilyNode::ScalarInteger() {}
        }
    }
    if (cursor.open != 0) { return InstanceStep::Open(); }
    u32 next = advance_row(domains, row, cursor.first_row);
    cursor.first_row = 0;
    return next != 0 ? InstanceStep::Row() : InstanceStep::Done();
}

bool key_mark(u8 value, address output, cfn<bool,address,NameBytes> append) on cpu
    requires nonzero(append) {
    return append(output, NameBytes(address_of(value), 1u64));
}

bool key_decimal(u32 value, address output, cfn<bool,address,NameBytes> append) on cpu
    requires nonzero(append) {
    array<u8,10> digits;
    u64 cursor = 10u64;
    u32 remaining = value;
    while (cursor == 10u64 || remaining != 0) {
        cursor -= 1u64;
        unsafe_position<u8>(at(address_of(digits[0]), cursor)) = u8(48 + remaining % 10);
        remaining /= 10;
    }
    return append(output, NameBytes(at(address_of(digits[0]), cursor), 10u64 - cursor));
}

extern "C" bool emit_key(InstanceName name, address output, cfn<bool,address,NameBytes> append) on cpu
    requires nonzero(name.type_name) requires nonzero(append) {
    if (!append(output, name.base) || !key_mark(u8(60), output, append)) { return false; }
    u64 index = 0u64;
    while (index < name.type_count) {
        if (index != 0u64 && !key_mark(u8(44), output, append)) { return false; }
        if (!append(output, name.type_name(name.type_context,index))) { return false; }
        index += 1u64;
    }
    index = 0u64;
    while (index < name.value_count) {
        if ((name.type_count != 0u64 || index != 0u64) && !key_mark(u8(44), output, append)) { return false; }
        u32 value = unsafe_position<u32>(at(name.values, index * size_of<u32>()));
        if (!key_decimal(value, output, append)) { return false; }
        index += 1u64;
    }
    return key_mark(u8(62), output, append);
}

struct KeyComparison { NameBytes actual; u64 cursor; };

extern "C" bool match_key_part(address output, NameBytes part) on cpu {
    let current = unsafe_position<KeyComparison>(output);
    if (part.length > current.actual.length - current.cursor) { return false; }
    address actual = at(current.actual.bytes, current.cursor);
    u64 index = 0u64;
    while (index < part.length) {
        if (unsafe_position<u8>(at(part.bytes, index)) != unsafe_position<u8>(at(actual, index))) {
            return false;
        }
        index += 1u64;
    }
    unsafe_position<KeyComparison>(output).cursor += part.length;
    return true;
}

extern "C" bool matches_key(InstanceName name, NameBytes actual) on cpu requires nonzero(name.type_name) {
    KeyComparison compared = KeyComparison(actual, 0u64);
    return emit_key(name, address_of(compared), c_function(match_key_part)) && compared.cursor == actual.length;
}
