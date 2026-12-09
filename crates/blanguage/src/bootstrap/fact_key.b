module bootstrap.fact_key;
import blink.windows.native_rows;

// Tagged Rust keys have a u32 tag followed by their C-layout fields.
// Only the selected fields are read; padding does not participate in the order.

address field(address key, u64 at) on cpu {
    return unsafe_address(address_bits(key) + at);
}

i32 unsigned_order(u64 left, u64 right) on cpu {
    return i32(left > right) - i32(left < right);
}

i32 tag_order(u32 left, u32 right) on cpu {
    return i32(left > right) - i32(left < right);
}

i32 words(address left, address right, u64 count) on cpu {
    u64 i = 0u64;
    while (i < count) {
        u64 offset = i * size_of<u64>();
        i32 order = unsigned_order(unsafe_position<u64>(field(left,offset)),
            unsafe_position<u64>(field(right,offset)));
        if (order != 0) { return order; }
        i += 1u64;
    }
    return i32(0);
}

i32 bytes(address left, address right, u64 count) on cpu {
    u64 i = 0u64;
    while (i < count) {
        u8 a = unsafe_position<u8>(field(left,i));
        u8 b = unsafe_position<u8>(field(right,i));
        if (a != b) { return i32(a > b) - i32(a < b); }
        i += 1u64;
    }
    return i32(0);
}

i32 word32(address left, address right, u64 at) on cpu {
    return tag_order(unsafe_position<u32>(field(left,at)),unsafe_position<u32>(field(right,at)));
}

i32 signed_wide(address left, address right) on cpu {
    i64 a = unsafe_position<i64>(field(left,8u64));
    i64 b = unsafe_position<i64>(field(right,8u64));
    if (a != b) { return i32(a > b) - i32(a < b); }
    return words(left,right,1u64);
}

u64 identity_words(u32 tag) on cpu {
    return tag <= 16 ? ((0x159AD9685u64 >> (u64(tag) * 2u64)) & 3u64) : 1u64;
}

extern "C" i32 order_identity(address left, address right) on cpu {
    if (left == right) { return i32(0); }
    u32 a = unsafe_position<u32>(left);
    u32 b = unsafe_position<u32>(right);
    if (a != b) { return a < b ? -i32(1) : i32(1); }
    u64 lb = address_bits(left);
    u64 rb = address_bits(right);
    if (a == 0) {
        u64 x1 = unsafe_position<u64>(unsafe_address(lb + 8u64));
        u64 y1 = unsafe_position<u64>(unsafe_address(rb + 8u64));
        return x1 == y1 ? i32(0) : (x1 < y1 ? -i32(1) : i32(1));
    }
    if (a == u32(IdentityKind::TileLength)) { return i32(0); }
    if (a == u32(IdentityKind::TaskWorkCompletion)) {
        u32 x0 = unsafe_position<u32>(unsafe_address(lb + 4u64));
        u32 y0 = unsafe_position<u32>(unsafe_address(rb + 4u64));
        if (x0 != y0) { return x0 < y0 ? -i32(1) : i32(1); }
        u32 x1 = unsafe_position<u32>(unsafe_address(lb + 8u64));
        u32 y1 = unsafe_position<u32>(unsafe_address(rb + 8u64));
        return x1 == y1 ? i32(0) : (x1 < y1 ? -i32(1) : i32(1));
    }
    u64 x1 = unsafe_position<u64>(unsafe_address(lb + 8u64));
    u64 y1 = unsafe_position<u64>(unsafe_address(rb + 8u64));
    if (x1 != y1) { return x1 < y1 ? -i32(1) : i32(1); }
    u64 count = a <= 16 ? ((0x159AD9685u64 >> (u64(a) * 2u64)) & 3u64) : 1u64;
    if (count < 2u64) { return i32(0); }
    u64 x2 = unsafe_position<u64>(unsafe_address(lb + 16u64));
    u64 y2 = unsafe_position<u64>(unsafe_address(rb + 16u64));
    if (x2 != y2) { return x2 < y2 ? -i32(1) : i32(1); }
    if (count < 3u64) { return i32(0); }
    u64 x3 = unsafe_position<u64>(unsafe_address(lb + 24u64));
    u64 y3 = unsafe_position<u64>(unsafe_address(rb + 24u64));
    return x3 == y3 ? i32(0) : (x3 < y3 ? -i32(1) : i32(1));
}

i32 identities(address left, address right, u64 count) on cpu {
    u64 i = 0u64;
    while (i < count) {
        u64 offset = i * 32u64;
        i32 order = order_identity(field(left,offset),field(right,offset));
        if (order != 0) { return order; }
        i += 1u64;
    }
    return i32(0);
}

extern "C" i32 order_operand(address left, address right) on cpu {
    u32 a = unsafe_position<u32>(left);
    u32 b = unsafe_position<u32>(right);
    if (a != b) { return tag_order(a,b); }
    if (a == 0) { return order_identity(field(left,8u64),field(right,8u64)); }
    i32 scalar = bytes(field(left,4u64),field(right,4u64),1u64);
    return scalar != 0 ? scalar : words(field(left,8u64),field(right,8u64),1u64);
}

extern "C" i32 order_selector(address left, address right) on cpu {
    u32 a = unsafe_position<u32>(left);
    u32 b = unsafe_position<u32>(right);
    if (a != b) { return tag_order(a,b); }
    // Direct or Prefix contains one Operand, and Affine begins with its base.
    if (a != 1) { return order_operand(field(left,8u64),field(right,8u64)); }
    i32 base = order_identity(field(left,8u64),field(right,8u64));
    if (base != 0) { return base; }
    i32 scale = signed_wide(field(left,48u64),field(right,48u64));
    return scale != 0 ? scale : signed_wide(field(left,64u64),field(right,64u64));
}

i32 operands(address left, address right) on cpu {
    i32 first = order_operand(left,right);
    return first != 0 ? first : order_operand(field(left,40u64),field(right,40u64));
}

extern "C" i32 order_predicate(address left, address right) on cpu {
    i32 operation_scalar = bytes(left,right,2u64);
    return operation_scalar != 0 ? operation_scalar : operands(field(left,8u64),field(right,8u64));
}

extern "C" i32 order_expression(address left, address right) on cpu {
    u32 a = unsafe_position<u32>(left);
    u32 b = unsafe_position<u32>(right);
    if (a != b) { return tag_order(a,b); }
    if (a != 0) { return order_selector(field(left,8u64),field(right,8u64)); }
    i32 operation_scalar = bytes(field(left,4u64),field(right,4u64),2u64);
    return operation_scalar != 0 ? operation_scalar : operands(field(left,8u64),field(right,8u64));
}

extern "C" i32 order_floating(address left, address right) on cpu {
    i32 source = order_identity(left,right);
    if (source != 0) { return source; }
    i32 bounds = words(field(left,32u64),field(right,32u64),5u64);
    return bounds != 0 ? bounds : bytes(field(left,72u64),field(right,72u64),2u64);
}

CommonRangeFields inspect_common_range(address domain) on cpu {
    if (unsafe_position<DomainKind>(domain) == DomainKind::CommonRange) {
        return CommonRangeFields(field(domain,8u64), field(domain,40u64), field(domain,41u64));
    }
    return CommonRangeFields(address(), address(), address());
}

void write_scope_known_bits(address domain,u8 scalar,u64 mask,u64 value) on cpu {
    let kind=u64(u32(DomainKind::KnownBits)) | (u64(scalar)<<32);
    unsafe_position<IndexDomainKey>(domain)=IndexDomainKey(array<u64,13>(
        kind,mask,value,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64));
}

// The original native key owns the scalar bytes and both fixed-bit words.
extern "C" DomainCastView inspect_domain_cast(address domain) on cpu {
    DomainKind kind = unsafe_position<DomainKind>(domain);
    if (kind == DomainKind::CommonRange) {
        return DomainCastView(kind, field(domain,41u64), field(domain,42u64), 0u64, 0u64);
    }
    if (kind == DomainKind::KnownBits) {
        return DomainCastView(kind, field(domain,4u64), address(),
            unsafe_position<u64>(field(domain,8u64)), unsafe_position<u64>(field(domain,16u64)));
    }
    return DomainCastView(kind, address(), address(), 0u64, 0u64);
}

extern "C" void write_common_range_cast(address domain, u8 low, u8 extended, u8 target) on cpu {
    unsafe_position<u8>(field(domain,41u64)) = low;
    unsafe_position<u8>(field(domain,42u64)) = extended;
    unsafe_position<u8>(field(domain,43u64)) = target;
}

extern "C" void write_known_bits_cast(address domain, u8 target, u64 mask, u64 value) on cpu {
    unsafe_position<u8>(field(domain,4u64)) = target;
    unsafe_position<u64>(field(domain,8u64)) = mask;
    unsafe_position<u64>(field(domain,16u64)) = value;
}

extern "C" i32 order_domain(address left, address right) on cpu {
    if (left == right) { return i32(0); }
    u32 a = unsafe_position<u32>(left);
    u32 b = unsafe_position<u32>(right);
    if (a != b) { return a < b ? -i32(1) : i32(1); }
    u64 lb = address_bits(left);
    u64 rb = address_bits(right);
    address first = unsafe_address(lb + 8u64);
    address second = unsafe_address(rb + 8u64);
    if (a == u32(DomainKind::Data) || a == u32(DomainKind::DataLength)) {
        u64 x = unsafe_position<u64>(first);
        u64 y = unsafe_position<u64>(second);
        return x == y ? i32(0) : (x < y ? -i32(1) : i32(1));
    }
    if (a == u32(DomainKind::Fixed)) {
        u32 x = unsafe_position<u32>(unsafe_address(lb + 4u64));
        u32 y = unsafe_position<u32>(unsafe_address(rb + 4u64));
        return x == y ? i32(0) : (x < y ? -i32(1) : i32(1));
    }
    if (a == u32(DomainKind::Tile) || a == u32(DomainKind::TileLength)) { return i32(0); }
    if (a == u32(DomainKind::Computed)) { return order_expression(first,second); }
    if (a == u32(DomainKind::KnownBits)) {
        u8 ka = unsafe_position<u8>(unsafe_address(lb + 4u64));
        u8 kb = unsafe_position<u8>(unsafe_address(rb + 4u64));
        if (ka != kb) { return ka < kb ? -i32(1) : i32(1); }
        u64 x0 = unsafe_position<u64>(first);
        u64 y0 = unsafe_position<u64>(second);
        if (x0 != y0) { return x0 < y0 ? -i32(1) : i32(1); }
        u64 x1 = unsafe_position<u64>(unsafe_address(lb + 16u64));
        u64 y1 = unsafe_position<u64>(unsafe_address(rb + 16u64));
        return x1 == y1 ? i32(0) : (x1 < y1 ? -i32(1) : i32(1));
    }
    if (a == u32(DomainKind::Floating)) { return order_floating(first,second); }
    if (a == u32(DomainKind::View) || a == u32(DomainKind::ViewLength)) {
        return identities(first,second,3u64);
    }
    if (a == u32(DomainKind::Sum) || a == u32(DomainKind::Shifted)) {
        i32 pair = identities(first,second,2u64);
        if (pair != 0 || a == u32(DomainKind::Sum)) { return pair; }
        return word32(left,right,72u64);
    }
    i32 key = order_identity(first,second);
    if (key != 0) { return key; }
    if (a == u32(DomainKind::Upper) || a == u32(DomainKind::Lower) || a == u32(DomainKind::Offset)) {
        u32 x = unsafe_position<u32>(unsafe_address(lb + 40u64));
        u32 y = unsafe_position<u32>(unsafe_address(rb + 40u64));
        return x == y ? i32(0) : (x < y ? -i32(1) : i32(1));
    }
    if (a == u32(DomainKind::CommonRange)) {
        return bytes(unsafe_address(lb + 40u64),unsafe_address(rb + 40u64),4u64);
    }
    return i32(0);
}

extern "C" i32 order_fact<const VIEW:u32>(address left,address right) on cpu {
    if (VIEW == 0 && left == right) { return i32(0); }
    u32 a = VIEW == 0 ? unsafe_position<u32>(left) : u32(unsafe_position<FactView>(left).kind);
    u32 b = unsafe_position<u32>(right);
    if (a != b) { return a < b ? -i32(1) : i32(1); }
    u64 rb = address_bits(right);
    address other = unsafe_address(rb + 8u64);
    if (a == u32(FactKind::Predicate)) {
        address first = VIEW == 0 ? unsafe_address(address_bits(left) + 8u64) : unsafe_position<FactView>(left).payload;
        i32 predicate = order_predicate(first,other);
        if (predicate != 0) { return predicate; }
        u32 fl = VIEW == 0 ? u32(unsafe_position<u8>(unsafe_address(address_bits(left) + 96u64))) : unsafe_position<FactView>(left).flag;
        u32 fr = u32(unsafe_position<u8>(unsafe_address(rb + 96u64)));
        return fl == fr ? i32(0) : (fl < fr ? -i32(1) : i32(1));
    }
    address first = VIEW == 0 ? unsafe_address(address_bits(left) + 8u64) : unsafe_position<FactView>(left).first;
    if (first != other) {
        u32 ta = unsafe_position<u32>(first);
        u32 tb = unsafe_position<u32>(other);
        if (ta != tb) { return ta < tb ? -i32(1) : i32(1); }
        if (ta == 0) {
            u64 x1 = unsafe_position<u64>(unsafe_address(address_bits(first) + 8u64));
            u64 y1 = unsafe_position<u64>(unsafe_address(rb + 16u64));
            if (x1 != y1) { return x1 < y1 ? -i32(1) : i32(1); }
        } else {
            i32 identity = order_identity(first,other);
            if (identity != 0) { return identity; }
        }
    }
    if (a == u32(FactKind::NonZero) || a == u32(FactKind::Zero)) { return i32(0); }
    address payload_other = unsafe_address(rb + 40u64);
    if (a == u32(FactKind::Index) || a == u32(FactKind::Outside)) {
        address payload = VIEW == 0 ? unsafe_address(address_bits(left) + 40u64) : unsafe_position<FactView>(left).payload;
        return order_domain(payload,payload_other);
    }
    if (a == u32(FactKind::Minimum) || a == u32(FactKind::Maximum)) {
        address scalar_key = VIEW == 0 ? unsafe_address(address_bits(left) + 40u64) : unsafe_position<FactView>(left).scalar;
        u8 sa = unsafe_position<u8>(scalar_key);
        u8 sb = unsafe_position<u8>(payload_other);
        if (sa != sb) { return sa < sb ? -i32(1) : i32(1); }
        u64 va = VIEW == 0 ? unsafe_position<u64>(unsafe_address(address_bits(left) + 48u64)) : unsafe_position<FactView>(left).value;
        u64 vb = unsafe_position<u64>(unsafe_address(rb + 48u64));
        return va == vb ? i32(0) : (va < vb ? -i32(1) : i32(1));
    }
    if (a == u32(FactKind::Boolean)) {
        u32 fl = VIEW == 0 ? u32(unsafe_position<u8>(unsafe_address(address_bits(left) + 40u64))) : unsafe_position<FactView>(left).flag;
        u32 fr = u32(unsafe_position<u8>(payload_other));
        return fl == fr ? i32(0) : (fl < fr ? -i32(1) : i32(1));
    }
    address payload = VIEW == 0 ? unsafe_address(address_bits(left) + 40u64) : unsafe_position<FactView>(left).second;
    if (payload != payload_other) {
        u32 ta = unsafe_position<u32>(payload);
        u32 tb = unsafe_position<u32>(payload_other);
        if (ta != tb) { return ta < tb ? -i32(1) : i32(1); }
        if (ta == 0) {
            u64 x1 = unsafe_position<u64>(unsafe_address(address_bits(payload) + 8u64));
            u64 y1 = unsafe_position<u64>(unsafe_address(rb + 48u64));
            if (x1 != y1) { return x1 < y1 ? -i32(1) : i32(1); }
        } else {
            i32 value = order_identity(payload,payload_other);
            if (value != 0) { return value; }
        }
    }
    if (a != u32(FactKind::Below)) { return i32(0); }
    u32 fl = VIEW == 0 ? u32(unsafe_position<u8>(unsafe_address(address_bits(left) + 72u64))) : unsafe_position<FactView>(left).flag;
    u32 fr = u32(unsafe_position<u8>(unsafe_address(rb + 72u64)));
    if (fl != fr) { return fl < fr ? -i32(1) : i32(1); }
    address scalar = VIEW == 0 ? unsafe_address(address_bits(left) + 73u64) : unsafe_position<FactView>(left).scalar;
    u8 sa = unsafe_position<u8>(scalar);
    u8 sb = unsafe_position<u8>(unsafe_address(rb + 73u64));
    return sa == sb ? i32(0) : (sa < sb ? -i32(1) : i32(1));
}

extern "C" BuiltinScalar fact_scalar_tag(address scalar) on cpu {
    u32 code = u32(unsafe_position<u8>(scalar));
    return unsafe_position<BuiltinScalar>(address_of(code));
}

extern "C" FactScalarView inspect_fact_scalar(address scalar) on cpu {
    BuiltinScalar tag = fact_scalar_tag(scalar);
    bool signed = tag == BuiltinScalar::I8 || tag == BuiltinScalar::I16 || tag == BuiltinScalar::I32 || tag == BuiltinScalar::I64;
    bool floating = tag == BuiltinScalar::F32 || tag == BuiltinScalar::F64;
    u32 kind = floating ? 2 : signed ? 1 : tag == BuiltinScalar::Bool ? 3 : 0;
    u32 width = scalar_storage_bits(u32(tag));
    u64 mask = 18446744073709551615u64 >> u64(64 - width);
    u64 bias = signed ? 1u64 << u64(width - 1) : 0u64;
    return FactScalarView(kind,width,mask,bias);
}

extern "C" FactView read_fact_fields(address source) on cpu {
    u64 sb = address_bits(source);
    FactKind kind = unsafe_position<FactKind>(source);
    FactView view = FactView(1,kind,address(),address(),address(),address(),0u64,0u64,0,0);
    address first = unsafe_address(sb + 8u64);
    address tail = unsafe_address(sb + 40u64);
    if (kind == FactKind::Predicate) {
        view.payload = first;
        view.flag = u32(unsafe_position<u8>(unsafe_address(sb + 96u64)));
        return view;
    }

    view.first = first;
    if (kind == FactKind::Equal || kind == FactKind::NotEqual || kind == FactKind::Below) {
        view.second = tail;
        if (kind == FactKind::Below) {
            view.flag = u32(unsafe_position<u8>(unsafe_address(sb + 72u64)));
            view.scalar = unsafe_address(sb + 73u64);
        }
    } else if (kind == FactKind::Index || kind == FactKind::Outside) {
        view.payload = tail;
    } else if (kind == FactKind::Minimum || kind == FactKind::Maximum) {
        view.scalar = tail;
        view.value = unsafe_position<u64>(unsafe_address(sb + 48u64));
    } else if (kind == FactKind::Boolean) {
        view.flag = u32(unsafe_position<u8>(tail));
    }
    return view;
}

extern "C" FactView inspect_fact(address source) on cpu {
    FactView view = read_fact_fields(source);
    if (view.kind == FactKind::Minimum || view.kind == FactKind::Maximum) {
        view.mask = inspect_fact_scalar(view.scalar).mask;
    } else if (view.kind == FactKind::Index && unsafe_position<DomainKind>(view.payload) == DomainKind::Fixed) {
        view.fixed = 1;
        view.value = u64(unsafe_position<u32>(field(view.payload,4u64)));
    }
    return view;
}

extern "C" FactView fact_bound(address identity, address scalar, u64 value, u32 minimum) on cpu {
    FactKind kind = minimum != 0 ? FactKind::Minimum : FactKind::Maximum;
    return FactView(1,kind,identity,address(),address(),scalar,value,inspect_fact_scalar(scalar).mask,0,0);
}

// Canonical unsigned endpoints share the same fact label in every consumer.
extern "C" FactView fact_numeric_alias(FactView input,u32 scalar_kind) on cpu {
 FactView fact=input;
 if(scalar_kind==0){
  if(fact.kind==FactKind::Minimum&&fact.value==1u64){fact.kind=FactKind::NonZero;}
  else if(fact.kind==FactKind::Maximum&&fact.value==0u64){fact.kind=FactKind::Zero;}
 }return fact;
}

extern "C" void materialize_fact(FactView source, address output) on cpu {
    u64 ob = address_bits(output);
    address first = unsafe_address(ob + 8u64);
    address tail = unsafe_address(ob + 40u64);
    u8 truth = u8(source.flag != 0);
    if (source.kind == FactKind::Predicate) {
        copy_bytes(first,source.payload,88u64);
        unsafe_position<u8>(unsafe_address(ob + 96u64)) = truth;
    } else {
        unsafe_position<IdentityKey>(first) = unsafe_position<IdentityKey>(source.first);
        if (source.kind == FactKind::Equal || source.kind == FactKind::NotEqual || source.kind == FactKind::Below) {
            unsafe_position<IdentityKey>(tail) = unsafe_position<IdentityKey>(source.second);
            if (source.kind == FactKind::Below) {
                unsafe_position<u8>(unsafe_address(ob + 72u64)) = truth;
                unsafe_position<u8>(unsafe_address(ob + 73u64)) = unsafe_position<u8>(source.scalar);
            }
        } else if (source.kind == FactKind::Index || source.kind == FactKind::Outside) {
            copy_bytes(tail,source.payload,104u64);
        } else if (source.kind == FactKind::Minimum || source.kind == FactKind::Maximum) {
            unsafe_position<u8>(tail) = unsafe_position<u8>(source.scalar);
            unsafe_position<u64>(unsafe_address(ob + 48u64)) = source.value;
        } else if (source.kind == FactKind::Boolean) {
            unsafe_position<u8>(tail) = truth;
        }
    }
    unsafe_position<FactKind>(output) = source.kind;
}

extern "C" NumericIdentity capture_key_identity(address source) on cpu {
    IdentityKind kind = unsafe_position<IdentityKind>(source);
    if (kind == IdentityKind::TaskWorkCompletion) {
        return NumericIdentity(kind,u64(unsafe_position<u32>(field(source,4u64))),
            u64(unsafe_position<u32>(field(source,8u64))),0u64);
    }

    NumericIdentity value = NumericIdentity(kind,0u64,0u64,0u64);
    u64 count = identity_words(u32(kind));
    if (count >= 1u64) { value.first = unsafe_position<u64>(field(source,8u64)); }
    if (count >= 2u64) { value.second = unsafe_position<u64>(field(source,16u64)); }
    if (count >= 3u64) { value.third = unsafe_position<u64>(field(source,24u64)); }
    return value;
}

IdentityKey make_key_identity(NumericIdentity source) on cpu {
    if (source.kind == IdentityKind::TaskWorkCompletion) {
        return IdentityKey(source.kind,u32(source.first),u64(u32(source.second)),0u64,0u64);
    }
    return IdentityKey(source.kind,0,source.first,source.second,source.third);
}

extern "C" NumericOperand capture_key_operand(address source) on cpu {
    OperandKind kind = unsafe_position<OperandKind>(source);
    if (kind == OperandKind::Value) {
        return NumericOperand(kind,capture_key_identity(field(source,8u64)),BuiltinScalar::F32,0u64);
    }
    return NumericOperand(kind,NumericIdentity(IdentityKind::Register,0u64,0u64,0u64),
        fact_scalar_tag(field(source,4u64)),unsafe_position<u64>(field(source,8u64)));
}

OperandKey make_key_operand(NumericOperand source) on cpu {
    if (source.kind == OperandKind::Value) {
        IdentityKey identity = make_key_identity(source.identity);
        u64 header = u64(u32(identity.kind)) | (u64(identity.packed) << 32u64);
        return OperandKey(source.kind,u8(0),header,identity.first,identity.second,identity.third);
    }
    return OperandKey(source.kind,u8(u32(source.scalar)),source.bits,0u64,0u64,0u64);
}

extern "C" NumericPredicate capture_key_predicate(address source) on cpu {
    u32 code = u32(unsafe_position<u8>(source));
    return NumericPredicate(unsafe_position<ComparisonKind>(address_of(code)),fact_scalar_tag(field(source,1u64)),
        capture_key_operand(field(source,8u64)),capture_key_operand(field(source,48u64)));
}

PredicateKey make_key_predicate(NumericPredicate source) on cpu {
    return PredicateKey(u8(u32(source.operation)),u8(u32(source.scalar)),
        make_key_operand(source.left),make_key_operand(source.right));
}

InternalUpper inspect_fact_upper(address source) on cpu {
    if(unsafe_position<DomainKind>(source)!=DomainKind::Upper){return InternalUpper(address(),0,0);}
    return InternalUpper(field(source,8u64),unsafe_position<u32>(field(source,40u64)),1);
}

void write_domain_bound(address output,DomainKind kind,address identity,u32 distance) on cpu {
    unsafe_position<DomainKind>(output)=kind;
    unsafe_position<IdentityKey>(field(output,8u64))=unsafe_position<IdentityKey>(identity);
    unsafe_position<u32>(field(output,40u64))=distance;
}

void project_domain_lower(address output,address source) on cpu {
    write_domain_bound(output,DomainKind::Lower,field(source,8u64),unsafe_position<u32>(field(source,40u64)));
}

address operand_identity(address operand) on cpu {
    return unsafe_position<OperandKind>(operand)==OperandKind::Value ? field(operand,8u64) : address();
}

const u8 COMPUTED_REMAINDER = u8(4);

InternalUpper inspect_cast_upper(address key, u8 scalar) on cpu {
    DomainKind kind = unsafe_position<DomainKind>(key);
    if (kind == DomainKind::Upper) { return inspect_fact_upper(key); }
    if (kind == DomainKind::Computed) {
        address expression = field(key,8u64);
        if (unsafe_position<u32>(expression) == 0
            && unsafe_position<u8>(field(expression,4u64)) == COMPUTED_REMAINDER
            && unsafe_position<u8>(field(expression,5u64)) == scalar) {
            address origin = operand_identity(field(expression,48u64));
            return InternalUpper(origin,1,u32(origin != address()));
        }
    }
    return InternalUpper(address(),0,0);
}

IndexDomainKey common_range_key(address origin,u8 scalar) on cpu {
    let tags=u64(scalar)*16843009u64;
    IndexDomainKey key=IndexDomainKey(array<u64,13>(u64(u32(DomainKind::CommonRange)),
        0u64,0u64,0u64,0u64,tags,0u64,0u64,0u64,0u64,0u64,0u64,0u64));
    copy_bytes(address_of(key.words[1]),origin,size_of<IdentityKey>());
    return key;
}

IndexDomainKey floating_bound_key(address origin, u8 scalar, u64 lower, u64 upper,
    u64 scale, u64 offset, u64 reciprocal, bool upper_form) on cpu {
    u64 flags = u64(scalar) | (u64(upper_form) << 8u64);
    IndexDomainKey key = IndexDomainKey(array<u64,13>(u64(u32(DomainKind::Floating)),
        0u64, 0u64, 0u64, 0u64, lower, upper, scale, offset, reciprocal, flags, 0u64, 0u64));
    copy_bytes(address_of(key.words[1]), origin, size_of<IdentityKey>());
    return key;
}

FloatingBoundView inspect_floating_bound(address key) on cpu {
    if (unsafe_position<DomainKind>(key) != DomainKind::Floating) {
        return FloatingBoundView(address(),address(),0u64,0u64,0u64,0u64,0u64,0);
    }
    return FloatingBoundView(field(key,8u64), field(key,80u64),
        unsafe_position<u64>(field(key,40u64)), unsafe_position<u64>(field(key,48u64)),
        unsafe_position<u64>(field(key,56u64)), unsafe_position<u64>(field(key,64u64)),
        unsafe_position<u64>(field(key,72u64)), u32(unsafe_position<u8>(field(key,81u64))));
}

array<address,3> expression_identities(address expression) on cpu {
    address first=field(expression,8u64);
    if(unsafe_position<u32>(expression)==0){
        return array<address,3>(operand_identity(first),operand_identity(field(expression,48u64)),address());
    }
    address operand=field(first,8u64);
    address identity=unsafe_position<u32>(first)==1 ? operand : operand_identity(operand);
    return array<address,3>(identity,address(),address());
}

array<address,3> domain_identities(address domain) on cpu {
    DomainKind kind=unsafe_position<DomainKind>(domain);
    address first=field(domain,8u64);
    if(kind==DomainKind::View||kind==DomainKind::ViewLength){
        return array<address,3>(first,field(domain,40u64),field(domain,72u64));
    }
    if(kind==DomainKind::Sum||kind==DomainKind::Shifted){
        return array<address,3>(first,field(domain,40u64),address());
    }
    if(kind==DomainKind::Computed){return expression_identities(first);}
    if(kind==DomainKind::ApplicationData||kind==DomainKind::ApplicationLength
        ||kind==DomainKind::Upper||kind==DomainKind::Lower||kind==DomainKind::Room
        ||kind==DomainKind::Offset||kind==DomainKind::CommonRange||kind==DomainKind::Floating){
        return array<address,3>(first,address(),address());
    }
    return array<address,3>(address(),address(),address());
}

extern "C" address rename_index_domain(address source,address output,address context,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup) {
    array<address,3> slots=domain_identities(source);
    bool copied=false;
    for(i in 0..3){
        address identity=slots[i];
        if(identity==address()){continue;}
        address mapped=lookup(context,identity);
        if(mapped==address()){continue;}
        if(!copied){
            copy_bytes(output,source,size_of<IndexDomainKey>());
            copied=true;
        }
        address slot=field(output,address_bits(identity)-address_bits(source));
        unsafe_position<IdentityKey>(slot)=make_key_identity(capture_key_identity(mapped));
    }
    return copied ? output : source;
}

array<address,4> fact_identity_slots(FactView fact,bool domains) on cpu {
    if(fact.kind==FactKind::Predicate){
        return array<address,4>(operand_identity(field(fact.payload,8u64)),
            operand_identity(field(fact.payload,48u64)),address(),address());
    }
    if(fact.kind==FactKind::Equal||fact.kind==FactKind::NotEqual||fact.kind==FactKind::Below){
        return array<address,4>(fact.first,fact.second,address(),address());
    }
    if(domains&&(fact.kind==FactKind::Index||fact.kind==FactKind::Outside)){
        array<address,3> domain=domain_identities(fact.payload);
        return array<address,4>(fact.first,domain[0],domain[1],domain[2]);
    }
    return array<address,4>(fact.first,address(),address(),address());
}

void normalize_renamed_predicate(address predicate) on cpu {
    u8 tag=unsafe_position<u8>(predicate);
    address left=field(predicate,8u64);
    address right=field(predicate,48u64);
    bool reverse=tag==u8(u32(ComparisonKind::Greater))||tag==u8(u32(ComparisonKind::GreaterEqual));
    if(reverse){
        unsafe_position<u8>(predicate)=tag==u8(u32(ComparisonKind::Greater))
            ? u8(u32(ComparisonKind::Less)) : u8(u32(ComparisonKind::LessEqual));
    }
    if(reverse||((tag==u8(u32(ComparisonKind::Equal))||tag==u8(u32(ComparisonKind::NotEqual)))&&order_operand(left,right)>0)){
        OperandKey first=unsafe_position<OperandKey>(left);
        unsafe_position<OperandKey>(left)=unsafe_position<OperandKey>(right);
        unsafe_position<OperandKey>(right)=first;
    }
}

extern "C" void rename_fact_key(address source,address output,address context,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup) {
    copy_bytes(output,source,size_of<FactKey>());
    FactView fact=read_fact_fields(output);
    array<address,4> slots=fact_identity_slots(fact,true);
    for(i in 0..4){
        address identity=slots[i];
        if(identity==address()){continue;}
        address renamed=lookup(context,identity);
        if(renamed!=address()){
            unsafe_position<IdentityKey>(identity)=make_key_identity(capture_key_identity(renamed));
        }
    }
    if(fact.kind==FactKind::Predicate){
        normalize_renamed_predicate(fact.payload);
    }else if((fact.kind==FactKind::Equal||fact.kind==FactKind::NotEqual)&&order_identity(fact.first,fact.second)>0){
        IdentityKey first=unsafe_position<IdentityKey>(fact.first);
        unsafe_position<IdentityKey>(fact.first)=unsafe_position<IdentityKey>(fact.second);
        unsafe_position<IdentityKey>(fact.second)=first;
    }
}

u32 visit_fact_identities(address source,address context,u32 nested_domains,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept) {
    array<address,4> slots=fact_identity_slots(read_fact_fields(source),nested_domains!=0);
    for(index in 0..4){
        address identity=slots[index];
        if(identity!=address()&&accept(context,identity)!=0){return 1;}
    }
    return 0;
}

extern "C" u32 visit_domain_identities(address source,address context,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept) {
    array<address,3> slots=domain_identities(source);
    for(index in 0..3){
        address identity=slots[index];
        if(identity!=address()&&accept(context,identity)!=0){return 1;}
    }
    return 0;
}

extern "C" FactView ordered_fact_equal(FactView value,i32 order) on cpu {
 FactView key=value;key.kind=FactKind::Equal;
 if(order>i32(0)){address first=key.first;key.first=key.second;key.second=first;}
 return key;
}
extern "C" FactView complement_fact(FactView value,address unsigned32,i32 order) on cpu {
 FactView fact=value;
 if(fact.kind==FactKind::Minimum){
  if(fact.value==0u64){fact.present=0;}else{fact.kind=FactKind::Maximum;fact.value-=1u64;}
 }else if(fact.kind==FactKind::Maximum){
  if(fact.value==fact.mask){fact.present=0;}else{fact.kind=FactKind::Minimum;fact.value+=1u64;}
 }else if(fact.kind==FactKind::NonZero){fact.kind=FactKind::Zero;
 }else if(fact.kind==FactKind::Zero){fact.kind=FactKind::NonZero;
 }else if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Predicate){fact.flag=1-fact.flag;
 }else if(fact.kind==FactKind::Equal){fact.kind=FactKind::NotEqual;
 }else if(fact.kind==FactKind::NotEqual){fact=ordered_fact_equal(fact,order);
 }else if(fact.kind==FactKind::Below){
  address first=fact.first;fact.first=fact.second;fact.second=first;fact.flag=1-fact.flag;
 }else if(fact.kind==FactKind::Index){
  if(fact.fixed!=0){fact.kind=FactKind::Minimum;fact.scalar=unsigned32;}else{fact.kind=FactKind::Outside;}
 }else if(fact.kind==FactKind::Outside){fact.kind=FactKind::Index;}
 return fact;
}
bool is_element_identity(address identity) on cpu {
    IdentityKind kind = unsafe_position<IdentityKind>(identity);
    return kind == IdentityKind::ElementComponent
        || kind == IdentityKind::ElementParent
        || kind == IdentityKind::ElementIndex;
}

PredicateOperands predicate_operands(address predicate) on cpu {
    return PredicateOperands(field(predicate, 8u64), field(predicate, 48u64));
}

CommonRangeView inspect_common_range_view(address domain) on cpu {
    if (unsafe_position<DomainKind>(domain) != DomainKind::CommonRange) {
        return CommonRangeView(address(), u8(0), u8(0), u8(0), u8(0));
    }
    return CommonRangeView(field(domain, 8u64),
        unsafe_position<u8>(field(domain, 40u64)),
        unsafe_position<u8>(field(domain, 41u64)),
        unsafe_position<u8>(field(domain, 42u64)),
        unsafe_position<u8>(field(domain, 43u64)));
}

IndexDomainKey common_range_cast_key(address origin, u8 from, u8 low, u8 extended, u8 to) on cpu {
    u64 tags = u64(from) | (u64(low) << 8u64) | (u64(extended) << 16u64) | (u64(to) << 24u64);
    IndexDomainKey key = IndexDomainKey(array<u64,13>(u64(u32(DomainKind::CommonRange)),
        0u64, 0u64, 0u64, 0u64, tags, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    copy_bytes(address_of(key.words[1]), origin, size_of<IdentityKey>());
    return key;
}

ComputedDomainView inspect_computed_domain(address domain) on cpu {
    address expr = field(domain, 8u64);
    u32 tag = unsafe_position<u32>(expr);
    if (tag == 0) {
        return ComputedDomainView(0,
            unsafe_position<u8>(field(expr, 4u64)),
            unsafe_position<u8>(field(expr, 5u64)),
            field(expr, 8u64), field(expr, 48u64), address());
    }
    return ComputedDomainView(1, u8(0), u8(0), address(), address(), field(expr, 8u64));
}

SelectorKeyView inspect_selector_key(address selector) on cpu {
    u32 kind = unsafe_position<u32>(selector);
    if (kind == 1) {
        return SelectorKeyView(1, address(), field(selector, 8u64),
            unsafe_position<u64>(field(selector, 48u64)),
            unsafe_position<u64>(field(selector, 56u64)),
            unsafe_position<u64>(field(selector, 64u64)),
            unsafe_position<u64>(field(selector, 72u64)));
    }
    return SelectorKeyView(kind, field(selector, 8u64), address(), 0u64, 0u64, 0u64, 0u64);
}

IndexDomainKey computed_binary_domain_key(u8 operation, u8 scalar, OperandKey left, OperandKey right) on cpu {
    u64 expr_header = (u64(operation) << 32u64) | (u64(scalar) << 40u64);
    IndexDomainKey key = IndexDomainKey(array<u64,13>(u64(u32(DomainKind::Computed)),
        expr_header, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    copy_bytes(address_of(key.words[2]), address_of(left), size_of<OperandKey>());
    copy_bytes(address_of(key.words[7]), address_of(right), size_of<OperandKey>());
    return key;
}

IndexDomainKey computed_selection_domain_key(u32 kind, OperandKey operand, address base,
    u64 scale_low, u64 scale_high, u64 offset_low, u64 offset_high) on cpu {
    IndexDomainKey key = IndexDomainKey(array<u64,13>(u64(u32(DomainKind::Computed)),
        1u64, u64(kind), 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    if (kind == 1) {
        IdentityKey id = make_key_identity(capture_key_identity(base));
        copy_bytes(address_of(key.words[3]), address_of(id), size_of<IdentityKey>());
        key.words[8] = scale_low;
        key.words[9] = scale_high;
        key.words[10] = offset_low;
        key.words[11] = offset_high;
    } else {
        copy_bytes(address_of(key.words[3]), address_of(operand), size_of<OperandKey>());
    }
    return key;
}

OperandKey value_operand_key(address identity) on cpu {
    return make_key_operand(NumericOperand(OperandKind::Value, capture_key_identity(identity), BuiltinScalar::F32, 0u64));
}

OperandKey constant_operand_key(u8 scalar, u64 bits) on cpu {
    return OperandKey(OperandKind::Constant, scalar, bits, 0u64, 0u64, 0u64);
}

i32 compare_operand_keys(OperandKey a, OperandKey b) on cpu {
    if (a.kind != b.kind) { return tag_order(u32(a.kind), u32(b.kind)); }
    if (a.kind == OperandKind::Constant) {
        if (a.scalar != b.scalar) { return i32(a.scalar > b.scalar) - i32(a.scalar < b.scalar); }
        return unsigned_order(a.first, b.first);
    }
    u32 ka = u32(a.first);
    u32 kb = u32(b.first);
    if (ka != kb) { return tag_order(ka, kb); }
    if (ka == u32(IdentityKind::TileLength)) { return i32(0); }
    if (ka == u32(IdentityKind::TaskWorkCompletion)) {
        u32 p0 = u32(a.first >> 32u64);
        u32 p1 = u32(b.first >> 32u64);
        if (p0 != p1) { return tag_order(p0, p1); }
        return tag_order(u32(a.second), u32(b.second));
    }
    u64 cnt = identity_words(ka);
    i32 o1 = unsigned_order(a.second, b.second);
    if (o1 != i32(0) || cnt < 2u64) { return o1; }
    i32 o2 = unsigned_order(a.third, b.third);
    if (o2 != i32(0) || cnt < 3u64) { return o2; }
    return unsigned_order(a.fourth, b.fourth);
}

PredicateKey canonical_predicate_key(ComparisonKind op, BuiltinScalar scalar, OperandKey left, OperandKey right) on cpu {
    bool reverse = op == ComparisonKind::Greater || op == ComparisonKind::GreaterEqual;
    ComparisonKind canonical = op == ComparisonKind::Greater ? ComparisonKind::Less
        : (op == ComparisonKind::GreaterEqual ? ComparisonKind::LessEqual : op);
    bool swap = reverse || ((canonical == ComparisonKind::Equal || canonical == ComparisonKind::NotEqual)
        && compare_operand_keys(left, right) > i32(0));
    return PredicateKey(u8(u32(canonical)), u8(u32(scalar)), swap ? right : left, swap ? left : right);
}

bool map_simple_domain(address source, address output, address context, cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup) {
    DomainKind kind = unsafe_position<DomainKind>(source);
    if (kind == DomainKind::Fixed || kind == DomainKind::KnownBits) {
        copy_bytes(output, source, size_of<IndexDomainKey>());
        return true;
    }
    if (kind == DomainKind::Data || kind == DomainKind::Tile || kind == DomainKind::DataLength
        || kind == DomainKind::TileLength || kind == DomainKind::CommonRange
        || kind == DomainKind::Computed || kind == DomainKind::Floating) {
        return false;
    }
    array<address,3> slots = domain_identities(source);
    copy_bytes(output, source, size_of<IndexDomainKey>());
    for (i in 0..3) {
        address identity = slots[i];
        if (identity == address()) { continue; }
        address mapped = lookup(context, identity);
        if (mapped == address()) { return false; }
        address slot = field(output, address_bits(identity) - address_bits(source));
        unsafe_position<IdentityKey>(slot) = make_key_identity(capture_key_identity(mapped));
    }
    return true;
}
