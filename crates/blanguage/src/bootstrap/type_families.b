module bootstrap.type_families;
import bootstrap.active_types;

extern "C" address malloc(usize size) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

const u32 FLOATING = 1;
const u32 INTEGER = 2;
const u32 SCALAR = 4;


BuiltinName member<const N:u32 in {2,3,4,5,6}>(read array<u8,N> name) on cpu {
    array<u8,6> bytes = array<u8,6>(u8(0),u8(0),u8(0),u8(0),u8(0),u8(0));
    for (index in 0..N) { bytes[index] = name[index]; }
    return BuiltinName(bytes,N);
}

struct FamilyDescription { Optional<Text> name; u32 required; };

FamilyDescription describe_family(read TypeFamilyNode family) on cpu {
    let builtin = Optional<Text>(0, Text(0, Span(0u64, 0u64)));
    match (family) {
        TypeFamilyNode::Numeric() { return FamilyDescription(builtin, 0); }
        TypeFamilyNode::Floating() { return FamilyDescription(builtin, FLOATING); }
        TypeFamilyNode::Integer() { return FamilyDescription(builtin, INTEGER); }
        TypeFamilyNode::ScalarNumeric() { return FamilyDescription(builtin, SCALAR); }
        TypeFamilyNode::ScalarInteger() { return FamilyDescription(builtin, SCALAR | INTEGER); }
        TypeFamilyNode::Named(name) { return FamilyDescription(Optional<Text>(1, name), 0); }
    }
}

extern "C" Optional<Text> family_name(read TypeFamilyNode family) on cpu {
    return describe_family(family).name;
}

array<BuiltinName,19> ordered_members() on cpu {
    return array<BuiltinName,19>(
        member("f32"),
        member("float2"),member("float3"),member("float4"),
        member("u32"),
        member("uint2"),member("uint3"),member("uint4"),
        member("i32"),
        member("int2"),member("int3"),member("int4"),
        member("u64"),member("i64"),
        member("f64"),
        member("u8"),member("i8"),
        member("u16"),member("i16")
    );
}

bool matches_family(read BuiltinName name, u32 required) on cpu {
    BuiltinType builtin = recognize(address_of(name.bytes), u64(name.length));
    u32 traits = builtin.scalar == BuiltinScalar::F32 || builtin.scalar == BuiltinScalar::F64 ? FLOATING : INTEGER;
    if (builtin.rows == 1 && builtin.columns == 1) { traits |= SCALAR; }
    return (traits & required) == required;
}

extern "C" u32 builtin_members(read TypeFamilyNode family, address output) on cpu {
    let description = describe_family(family);
    if (description.name.present != 0) { return 0; }
    array<BuiltinName,19> members = ordered_members();
    u32 count = 0;
    for (index in 0..members.length) {
        BuiltinName name = members[index];
        if (matches_family(name, description.required)) {
            address slot = unsafe_address(address_bits(output) + u64(count) * size_of<BuiltinName>());
            unsafe_position<BuiltinName>(slot) = name;
            count += 1;
        }
    }
    return count;
}

bool matches_name(read BuiltinName member, address name, usize length) on cpu {
    if (length != usize(member.length)) { return false; }
    address spelling = address_of(member.bytes);
    for (index in 0..member.length) {
        if (name_byte(spelling, u64(index)) != name_byte(name, u64(index))) { return false; }
    }
    return true;
}

extern "C" bool builtin_has_member(read TypeFamilyNode family, address name, usize length) on cpu {
    let description = describe_family(family);
    if (description.name.present != 0) { return false; }
    array<BuiltinName,19> members = ordered_members();
    for (index in 0..members.length) {
        if (matches_name(members[index], name, length)) { return matches_family(members[index], description.required); }
    }
    return false;
}

extern "C" NamedSetStep named_set_next(address cursor, address active, NameBytes name) on cpu {
    NamedSetCursor set=unsafe_position<NamedSetCursor>(cursor);
    TypeRef none=TypeRef(0u64);
    if (set.phase==0) {
        if (set.members.count==0u64) { return NamedSetStep(NamedSetNeed::Empty,0,none); }
        if (!enter_type(active, TypeIdentity::NamedSet, name)) { return NamedSetStep(NamedSetNeed::Recursive,0,none); }
        unsafe_position<NamedSetCursor>(cursor).phase=1;
    }
    if (set.next==set.members.count) {
        leave_type(active, TypeIdentity::NamedSet, name);
        return NamedSetStep(NamedSetNeed::Done,set.matched,none);
    }
    u64 nodes=address_bits(set.storage.nodes);
    u64 member=unsafe_position<u64>(unsafe_address(nodes+set.members.offset+set.next*size_of<u64>()));
    TypeNode value=unsafe_position<TypeNode>(unsafe_address(nodes+member));
    if (value.dataset!=0 || value.view!=0 || value.tile!=0) {
        return NamedSetStep(NamedSetNeed::Wrapped,0,none);
    }
    unsafe_position<NamedSetCursor>(cursor).next=set.next+1u64;
    return NamedSetStep(NamedSetNeed::Bind,0,TypeRef(member));
}

extern "C" u32 named_set_member(address cursor, NameBytes expected, NameBytes actual) on cpu {
    NamedSetCursor set=unsafe_position<NamedSetCursor>(cursor);
    if (set.use==NamedSetUse::Enumerate) { return 1; }
    if (set.use==NamedSetUse::Match && set.matched==0 && compare_name(expected,actual)==i32(0)) {
        unsafe_position<NamedSetCursor>(cursor).matched=1;
    }
    return 0;
}

struct NamedMemberOrder { NameBytes name; u64 source; };

address named_member_at(address rows, u64 index) on cpu {
    return unsafe_address(address_bits(rows) + index * size_of<NamedMemberOrder>());
}

extern "C" bool named_member_before(address left, address right, address context) on cpu {
    let first = unsafe_position<NamedMemberOrder>(left);
    let second = unsafe_position<NamedMemberOrder>(right);
    i32 ordering = compare_name(first.name, second.name);
    return ordering == 0 ? first.source > second.source : ordering < 0;
}

extern "C" u64 finish_named_members(u64 count, address context,
    cfn<NameBytes,address,u64> name, cfn<void,address,u64,u64> swap) on cpu
    requires nonzero(name) requires nonzero(swap) {
    if (count == 0u64) { return 0u64; }
    let rows = malloc(count * size_of<NamedMemberOrder>());
    if (rows == address()) { abort(); return 0u64; }
    u64 member_index = 0u64;
    while (member_index < count) {
        unsafe_position<NamedMemberOrder>(named_member_at(rows, member_index)) = NamedMemberOrder(name(context, member_index), member_index);
        member_index += 1u64;
    }
    sort_rows<array<u64,3>>(rows, count, address(), c_function(named_member_before));
    u64 unique = 0u64;
    u64 index = 0u64;
    NameBytes previous = NameBytes(address(), 0u64);
    while (index < count) {
        address position = named_member_at(rows, index);
        let member = unsafe_position<NamedMemberOrder>(position);
        if (unique == 0u64 || compare_name(previous, member.name) != 0) {
            address destination = named_member_at(rows, unique);
            unsafe_position<NamedMemberOrder>(position) = unsafe_position<NamedMemberOrder>(destination);
            unsafe_position<NamedMemberOrder>(destination) = member;
            previous = member.name;
            unique += 1u64;
        }
        index += 1u64;
    }

    // Apply the permutation cycles that reach a retained row. Each completed
    // cycle leaves identity indices behind, while the discarded suffix stays owned.
    u64 target = 0u64;
    while (target < unique) {
        u64 position = target;
        while (true) {
            address slot = named_member_at(rows, position);
            u64 source = unsafe_position<NamedMemberOrder>(slot).source;
            unsafe_position<NamedMemberOrder>(slot).source = position;
            if (source == target) { break; }
            swap(context, position, source);
            position = source;
        }
        target += 1u64;
    }
    free(rows);
    return unique;
}
