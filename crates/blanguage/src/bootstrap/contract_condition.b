module bootstrap.contract_condition;
import blink.windows.native_rows;
import bootstrap.scalar_values;
import codec.builtin_type;

address nil() on cpu { return unsafe_address(0u64); }
bool empty(address value) on cpu { return address_bits(value) == 0u64; }
address working_slot(address slots, u64 offset) on cpu {
    return unsafe_address(address_bits(slots) + offset);
}
u64 bit_at(address bits, u64 index) on cpu {
    return unsafe_position<u64>(working_slot(bits, index * size_of<u64>()));
}
void write_bit(address storage, u64 index, u64 value) on cpu {
    unsafe_position<u64>(working_slot(storage, index * size_of<u64>())) = value;
}
usize read_usize(address storage, usize index) on cpu {
    return unsafe_position<usize>(working_slot(storage, index * size_of<usize>()));
}
void write_usize(address storage, usize index, usize value) on cpu {
    unsafe_position<usize>(working_slot(storage, index * size_of<usize>())) = value;
}

bool text_is(Bytes text, u32 first, u32 second, u64 count) on cpu {
    if (text.count != count) { return false; }
    if (u32(unsafe_position<u8>(text.data)) != first) { return false; }
    return count == 1u64 || u32(unsafe_position<u8>(working_slot(text.data, 1u64))) == second;
}
bool returned_name(Bytes text) on cpu {
    if (text.count != 8u64) { return false; }
    return unsafe_position<u64>(text.data) == 7234309814316459378u64;
}
bool length_name(Bytes text) on cpu {
    if (text.count != 6u64) { return false; }
    return unsafe_position<u32>(text.data) == 1735288172
        && unsafe_position<u16>(working_slot(text.data, 4u64)) == u16(26740);
}
bool logical(Bytes op) on cpu { return text_is(op, 38, 38, 2u64) || text_is(op, 124, 124, 2u64); }
bool comparison(Bytes op) on cpu {
    return text_is(op, 61, 61, 2u64) || text_is(op, 33, 61, 2u64) || text_is(op, 60, 0, 1u64)
        || text_is(op, 62, 0, 1u64) || text_is(op, 60, 61, 2u64) || text_is(op, 62, 61, 2u64);
}

Term failed() on cpu { return Term(nil(), nil(), nil(), 0, 0); }
TypeResult failed_type() on cpu { return TypeResult(nil(), 0, 0); }

void drop_term(Term term, Host host) on cpu
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
{
    host.drop_node(term.value);
    if (!empty(term.ty)) { host.drop_type(term.ty); }
}

address alloc_words(u64 count) on cpu {
    if (count == 0u64) { return nil(); }
    if (count > 0xffffffffffffffffu64 / size_of<u64>()) { abort_memory(); }
    return alloc_bytes(count * size_of<u64>());
}

Term constant_term(address original, address ty, address bits, u64 count, u32 literal, Host host) on cpu
    requires nonzero(host.copy_type)
    requires nonzero(host.make_constant)
{
    address value = host.make_constant(host.copy_type(ty), bits, count, nil());
    return Term(value, original, ty, literal, 1);
}

Term scalar_term(address original, u32 scalar, u64 bits, u32 literal, Host host) on cpu
    requires nonzero(host.copy_type)
    requires nonzero(host.make_constant)
    requires nonzero(host.scalar_type)
{
    u64 word = bits;
    return constant_term(original, host.scalar_type(u8(scalar), 1u64), address_of(word), 1u64, literal, host);
}

Literal number_value(address context, Bytes text, bool negative, Host host) on cpu
    requires nonzero(host.fail)
{
    Literal decoded = decode(text.data, text.count, negative);
    u32 scalar = u32(decoded.kind);
    if (decoded.error != LiteralError::None) {
        host.fail(context, 100 + u32(decoded.error) * 16 + scalar, text);
    }
    return decoded;
}

TypeResult number_type(address context, Bytes text, bool negative, Host host) on cpu
    requires nonzero(host.fail)
    requires nonzero(host.scalar_type)
{
    Literal decoded = number_value(context, text, negative, host);
    if (decoded.error != LiteralError::None) { return failed_type(); }
    u32 scalar = u32(decoded.kind);
    return TypeResult(host.scalar_type(u8(scalar), 1u64), scalar_storage_bits(scalar) == 32 ? 1 : 0, 1);
}

Term number_term(address context, address original, Bytes text, bool negative, Host host) on cpu
    requires nonzero(host.copy_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_constant)
    requires nonzero(host.scalar_type)
{
    Literal decoded = number_value(context, text, negative, host);
    if (decoded.error != LiteralError::None) { return failed(); }
    u32 scalar = u32(decoded.kind);
    return scalar_term(original, scalar, decoded.bits, scalar_storage_bits(scalar) == 32 ? 1 : 0, host);
}

Term cast_term(Term term, u32 scalar, Host host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.make_constant)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
{
    Condition source_node = host.node(term.value);
    if (source_node.kind != 7) { return term; }
    Constant value = host.constant(source_node.constant);
    TypeInfo source = host.type_info(value.ty);
    address bits = alloc_words(value.count);
    bool present = true;
    u64 i = 0u64;
    while (i < value.count) {
        u64 current = bit_at(value.bits, i);
        if (source.scalar == scalar) {
            u32 width = scalar_storage_bits(scalar);
            if (width < 64) { current = current & ((1u64 << u64(width)) - 1u64); }
            write_bit(bits, i, current);
        } else {
            FoldedCast casted = cast(scalar_encoding(source.scalar), scalar_encoding(scalar), current);
            if (casted.present == 0) { present = false; break; }
            write_bit(bits, i, casted.bits);
        }
        i += 1u64;
    }
    address ty = host.scalar_type(u8(scalar), value.count);
    u64 empty_word = 0u64;
    address payload = empty(bits) ? address_of(empty_word) : bits;
    address result = present
        ? host.make_constant(host.copy_type(ty), payload, value.count, source_node.constant)
        : host.copy_node(term.original);
    if (!empty(bits)) { free_bytes(bits); }
    host.drop_node(term.value);
    if (!empty(term.ty)) { host.drop_type(term.ty); }
    return Term(result, term.original, ty, term.literal, 1);
}

// UnaryOp repr(u8): FloatNegate=0, SignedNegate=1, UnsignedNegate=2, LogicalNot=3, BitNot=4, Bitcast=5; None=6.
u64 unary_bits(u32 operation, u32 width, u64 bits) on cpu {
    if (operation >= 5) { return bits; }
    UnaryOperation op = UnaryOperation::Negate;
    if (operation == 0) { op = UnaryOperation::FloatNegate; }
    if (operation == 3) { op = UnaryOperation::LogicalNot; }
    if (operation == 4) { op = UnaryOperation::BitNot; }
    return unary(op, width, bits);
}

BinaryOperation binary_operation(u32 op) on cpu {
    if (op == 1 || op == 5) { return BinaryOperation::Add; }
    if (op == 2 || op == 6) { return BinaryOperation::Subtract; }
    if (op == 3 || op == 7) { return BinaryOperation::Multiply; }
    if (op == 4) { return BinaryOperation::Divide; }
    if (op == 8) { return BinaryOperation::Equal; }
    if (op == 9) { return BinaryOperation::NotEqual; }
    if (op == 10) { return BinaryOperation::Less; }
    if (op == 11) { return BinaryOperation::Greater; }
    if (op == 12) { return BinaryOperation::LessEqual; }
    if (op == 13) { return BinaryOperation::GreaterEqual; }
    if (op == 14) { return BinaryOperation::And; }
    if (op == 15) { return BinaryOperation::Or; }
    if (op == 16) { return BinaryOperation::Xor; }
    if (op == 17) { return BinaryOperation::ShiftLeft; }
    if (op == 18) { return BinaryOperation::ShiftRight; }
    return BinaryOperation::ShiftRightSigned;
}

Result bind_member(address context, address base, Bytes field, Host host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.drop_indices)
    requires nonzero(host.drop_node)
    requires nonzero(host.fail)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_member)
    requires nonzero(host.member)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.variant)
{
    Condition bound = host.node(base);
    if (bound.kind != 7) { return Result(host.make_member(base, field), 1); }
    Constant constant = host.constant(bound.constant);
    TypeInfo info = host.type_info(constant.ty);
    if (info.is_variant != 0) {
        Variant variant = host.variant(constant.ty, field);
        if (variant.found == 0) {
            host.drop_node(base);
            host.fail(context, 3, field);
            return Result(nil(), 0);
        }
        u64 word = bit_at(constant.bits, 0u64) == u64(variant.discriminant) ? 1u64 : 0u64;
        address selected = host.make_constant(host.scalar_type(u8(3), 1u64), address_of(word), 1u64, bound.constant);
        host.drop_node(base);
        return Result(selected, 1);
    }
    if (info.is_array != 0 && length_name(field)) {
        u64 word = info.length;
        address selected = host.make_constant(host.scalar_type(u8(1), 1u64), address_of(word), 1u64, bound.constant);
        host.drop_node(base);
        return Result(selected, 1);
    }
    Member member = host.member(context, constant.ty, field);
    if (member.ok == 0) {
        host.drop_node(base);
        return Result(nil(), 0);
    }
    address bits = alloc_words(member.count);
    u64 i = 0u64;
    while (i < member.count) {
        write_bit(bits, i, bit_at(constant.bits, bit_at(member.indices, i)));
        i += 1u64;
    }
    host.drop_indices(member.owner);
    u64 empty_word = 0u64;
    address selected = host.make_constant(member.ty, empty(bits) ? address_of(empty_word) : bits, member.count, bound.constant);
    if (!empty(bits)) { free_bytes(bits); }
    host.drop_node(base);
    return Result(selected, 1);
}

Term unary_identity(address context, address value, Condition node, Term operand_input, Host host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_unary)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.unary_type)
{
    Term operand = operand_input;
    if (operand.literal != 0) {
        Condition folded = host.node(operand.value);
        if (folded.kind == 7) {
            address typed = operand.ty;
            UnaryRule rule = host.unary_type(context, node.name, typed);
            if (rule.ok == 0) { drop_term(operand, host); return failed(); }
            Constant constant = host.constant(folded.constant);
            TypeInfo info = host.type_info(typed);
            u32 width = info.scalar == 0xffffffff ? 0 : scalar_storage_bits(info.scalar);
            address bits = alloc_words(constant.count);
            u64 i = 0u64;
            while (i < constant.count) {
                write_bit(bits, i, unary_bits(rule.operation, width, bit_at(constant.bits, i)));
                i += 1u64;
            }
            operand.ty = nil();
            drop_term(operand, host);
            u64 empty_word = 0u64;
            Term result = constant_term(value, typed, empty(bits) ? address_of(empty_word) : bits, constant.count, 1, host);
            if (!empty(bits)) { free_bytes(bits); }
            return result;
        }
    }
    if (!empty(operand.ty)) { host.drop_type(operand.ty); }
    address ty = text_is(node.name, 33, 0, 1u64) ? host.scalar_type(u8(3), 1u64) : nil();
    return Term(host.make_unary(node.name, operand.value), value, ty, 0, 1);
}

Term binary_identity(address context, address value, Condition node, Term left_input, Term right_input,
    address a, address b, Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
{
    Term left = left_input;
    Term right = right_input;
    address ty = nil();
    u32 literal = 0;
    bool typed = !logical(node.name) && (left.literal != 0 || right.literal != 0);
    if (!typed && (comparison(node.name) || logical(node.name))) { ty = host.scalar_type(u8(3), 1u64); }
    if (typed) {
        BinaryRule rule = host.binary_type(context, node.name, a, left.literal, b, right.literal);
        if (rule.ok == 0) {
            drop_term(left, host);
            drop_term(right, host);
            return failed();
        }
        ty = rule.ty;
        if (rule.kind == 0) {
            literal = left.literal != 0 && right.literal != 0 && rule.scalar != 0 && rule.scalar != 6 && rule.comparison == 0 ? 1 : 0;
            if (rule.cast_left != 0) { left = cast_term(left, rule.scalar, host); }
            if (rule.cast_right != 0) { right = cast_term(right, rule.scalar, host); }
            if (literal != 0) {
                Condition a_value = host.node(left.value);
                Condition b_value = host.node(right.value);
                if (a_value.kind == 7 && b_value.kind == 7) {
                    TypeInfo info = host.type_info(ty);
                    Constant a_const = host.constant(a_value.constant);
                    Constant b_const = host.constant(b_value.constant);
                    u64 a_count = a_const.count;
                    u64 b_count = b_const.count;
                    if (a_count != 0u64 && b_count != 0u64) {
                        address bits = alloc_words(info.components);
                        ScalarEncoding scalar = scalar_encoding(rule.scalar);
                        u64 i = 0u64;
                        while (i < info.components) {
                            u64 x = bit_at(a_const.bits, i % a_count);
                            u64 y = bit_at(b_const.bits, i % b_count);
                            u64 folded = 0u64;
                            if (rule.operation != 0) {
                                folded = binary(binary_operation(rule.operation), scalar.width,
                                    scalar.kind == ScalarKind::Signed ? 1 : 0, x, y);
                            } else {
                                FoldedCast division = divide_integer(scalar.width, scalar.kind == ScalarKind::Signed, x, y,
                                    text_is(node.name, 37, 0, 1u64) ? 1 : 0);
                                if (division.present == 0) {
                                    host.fail(context, 4, node.name);
                                    if (!empty(bits)) { free_bytes(bits); }
                                    host.drop_type(ty);
                                    drop_term(left, host);
                                    drop_term(right, host);
                                    return failed();
                                }
                                folded = division.bits;
                            }
                            write_bit(bits, i, folded);
                            i += 1u64;
                        }
                        drop_term(left, host);
                        drop_term(right, host);
                        u64 empty_word = 0u64;
                        Term result = constant_term(value, ty, empty(bits) ? address_of(empty_word) : bits, info.components, 1, host);
                        if (!empty(bits)) { free_bytes(bits); }
                        return result;
                    }
                }
            }
        } else if (rule.kind == 5 && rule.cast_right != 0) {
            right = cast_term(right, 0, host);
        } else if (rule.kind == 6 && rule.cast_left != 0) {
            left = cast_term(left, 0, host);
        }
    }
    if (!empty(left.ty)) { host.drop_type(left.ty); }
    if (!empty(right.ty)) { host.drop_type(right.ty); }
    return Term(host.make_binary(node.name, left.value, right.value), value, ty, literal, 1);
}

TypeResult binary_condition(address context, Condition node, TypeResult a, TypeResult b, Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.drop_type)
    requires nonzero(host.same_type)
    requires nonzero(host.scalar_type)
{
    if (logical(node.name)) {
        address boolean = host.scalar_type(u8(3), 1u64);
        u32 ok = host.same_type(context, boolean, a.ty);
        if (ok != 0) { ok = host.same_type(context, boolean, b.ty); }
        if (ok == 0) { host.drop_type(boolean); return failed_type(); }
        return TypeResult(boolean, 0, 1);
    }
    BinaryRule rule = host.binary_type(context, node.name, a.ty, a.literal, b.ty, b.literal);
    if (rule.ok == 0) { return failed_type(); }
    u32 literal = rule.kind == 0 && rule.comparison == 0 && a.literal != 0 && b.literal != 0
        && rule.scalar != 0 && rule.scalar != 6 ? 1 : 0;
    return TypeResult(rule.ty, literal, 1);
}

address take_bound(address slots, u32 index) on cpu {
    let slot = working_slot(slots, u64(index) * size_of<address>());
    let value = unsafe_position<address>(slot);
    unsafe_position<address>(slot) = nil();
    return value;
}

void put_bound(address slots, u32 index, address value, cfn<void,address> drop_node) on cpu
    requires nonzero(drop_node)
{
    let slot = working_slot(slots, u64(index) * size_of<address>());
    let previous = unsafe_position<address>(slot);
    if (!empty(previous)) { drop_node(previous); }
    unsafe_position<address>(slot) = value;
}

extern "C" void drop_bound_slots(address slots, cfn<void,address> drop_node) on cpu requires nonzero(drop_node) {
    put_bound(slots, 0, nil(), drop_node);
    put_bound(slots, 1, nil(), drop_node);
}

address term_slot(address slots, u32 index) on cpu { return working_slot(slots, u64(index) * size_of<Term>()); }
address type_slot(address slots, u32 index) on cpu {
    return working_slot(slots, 2u64 * size_of<Term>() + u64(index) * size_of<TypeSlot>());
}
Term read_term(address slots, u32 index) on cpu { return unsafe_position<Term>(term_slot(slots, index)); }
TypeResult read_type(address slots, u32 index) on cpu { return unsafe_position<TypeSlot>(type_slot(slots, index)).value; }
address term_type(address slots, u32 index) on cpu {
    let ty = read_term(slots, index).ty;
    return empty(ty) ? read_type(slots, index).ty : ty;
}

Term take_term(address slots, u32 index) on cpu {
    let slot = term_slot(slots, index);
    let value = unsafe_position<Term>(slot);
    unsafe_position<Term>(slot) = failed();
    return value;
}

TypeSlot take_type(address slots, u32 index) on cpu {
    let slot = type_slot(slots, index);
    let value = unsafe_position<TypeSlot>(slot);
    unsafe_position<TypeSlot>(slot) = TypeSlot(failed_type(), 0);
    return value;
}

void put_term(address slots, u32 index, Term value, cfn<void,address> drop_node, cfn<void,address> drop_type) on cpu
    requires nonzero(drop_node) requires nonzero(drop_type)
{
    let previous = take_term(slots, index);
    if (!empty(previous.value)) { drop_node(previous.value); }
    if (!empty(previous.ty)) { drop_type(previous.ty); }
    unsafe_position<Term>(term_slot(slots, index)) = value;
}

void put_type(address slots, u32 index, TypeSlot value, cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type)
{
    let previous = take_type(slots, index);
    if (previous.owned != 0) { drop_type(previous.value.ty); }
    unsafe_position<TypeSlot>(type_slot(slots, index)) = value;
}

extern "C" void drop_query_slots(address slots, cfn<void,address> drop_node, cfn<void,address> drop_type) on cpu
    requires nonzero(drop_node) requires nonzero(drop_type)
{
    put_term(slots, 0, failed(), drop_node, drop_type);
    put_term(slots, 1, failed(), drop_node, drop_type);
    put_type(slots, 0, TypeSlot(failed_type(), 0), drop_type);
    put_type(slots, 1, TypeSlot(failed_type(), 0), drop_type);
}

BindingNeed give_binding(address state, BindingCursor cursor, BindingNeed need) on cpu {
    unsafe_position<BindingCursor>(state) = cursor;
    return need;
}

BindingNeed finish_binding(address state, address slots, BindingCursor cursor, address value, Host host) on cpu
    requires nonzero(host.drop_node)
{
    BindingCursor done = cursor;
    done.request = value;
    drop_bound_slots(slots, host.drop_node);
    return give_binding(state, done, BindingNeed::Done);
}

extern "C" BindingNeed bind_step(address state, address slots, address received, address context, Host host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_indices)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.lookup)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_member)
    requires nonzero(host.make_unary)
    requires nonzero(host.member)
    requires nonzero(host.node)
    requires nonzero(host.parameter)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.variant)
{
    BindingCursor cursor = unsafe_position<BindingCursor>(state);
    if (!empty(received)) { put_bound(slots, 0, received, host.drop_node); }
    Condition node = host.node(cursor.source);
    if (cursor.stage == 0) {
        if (node.kind == 0 && !returned_name(node.name) && host.parameter(context, node.name) == 0) {
            Lookup found = host.lookup(context, node.name);
            if (found.found == 0 || found.constant == 0) {
                host.fail(context, 1, node.name);
                return finish_binding(state, slots, cursor, nil(), host);
            }
            if (cursor.is_public != 0 && found.is_public == 0) {
                host.fail(context, 2, node.name);
                return finish_binding(state, slots, cursor, nil(), host);
            }
            cursor.constant_name = found.key;
            cursor.stage = 3;
            return give_binding(state, cursor, BindingNeed::Constant);
        }
        if (node.kind == 6) {
            Term term = scalar_term(cursor.source, 1, u64(node.literal), 0, host);
            host.drop_type(term.ty);
            return finish_binding(state, slots, cursor, term.value, host);
        }
        if (node.kind == 3 || node.kind == 4 || node.kind == 5) {
            cursor.request = node.a;
            cursor.stage = 1;
            return give_binding(state, cursor, BindingNeed::Child);
        }
        return finish_binding(state, slots, cursor, host.copy_node(cursor.source), host);
    }
    if (cursor.stage == 1) {
        if (node.kind == 3) {
            Result result = bind_member(context, take_bound(slots, 0), node.name, host);
            return finish_binding(state, slots, cursor, result.ok != 0 ? result.value : nil(), host);
        }
        if (node.kind == 4) {
            return finish_binding(state, slots, cursor, host.make_unary(node.name, take_bound(slots, 0)), host);
        }
        put_bound(slots, 1, take_bound(slots, 0), host.drop_node);
        cursor.request = node.b;
        cursor.stage = 2;
        return give_binding(state, cursor, BindingNeed::Child);
    }
    if (cursor.stage == 2) {
        return finish_binding(state, slots, cursor,
            host.make_binary(node.name, take_bound(slots, 1), take_bound(slots, 0)), host);
    }
    return finish_binding(state, slots, cursor, take_bound(slots, 0), host);
}

IdentityNeed give_identity(address state, QueryCursor cursor, IdentityNeed need) on cpu {
    unsafe_position<QueryCursor>(state) = cursor;
    return need;
}

IdentityNeed finish_identity(address state, address slots, address out, QueryCursor cursor, Term value, Host host) on cpu
    requires nonzero(host.drop_node) requires nonzero(host.drop_type)
{
    if (value.ok != 0) { unsafe_position<Term>(out) = value; }
    drop_query_slots(slots, host.drop_node, host.drop_type);
    return give_identity(state, cursor, IdentityNeed::Done);
}

extern "C" IdentityNeed identity_step(address state, address slots, Term received_term, TypeSlot received_type,
    address out, address context, Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_unary)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.unary_type)
{
    QueryCursor cursor = unsafe_position<QueryCursor>(state);
    if (!empty(received_term.value)) {
        put_term(slots, cursor.slot, received_term, host.drop_node, host.drop_type);
    }
    if (!empty(received_type.value.ty)) {
        put_type(slots, cursor.slot, received_type, host.drop_type);
    }
    Condition node = host.node(cursor.source);
    if (cursor.stage == 0) {
        if (node.kind == 1) {
            return finish_identity(state, slots, out, cursor, number_term(context, cursor.source, node.name, false, host), host);
        }
        if (node.kind == 2 || node.kind == 6) {
            return finish_identity(state, slots, out, cursor,
                scalar_term(cursor.source, node.kind == 2 ? 3 : 1, u64(node.literal), 0, host), host);
        }
        if (node.kind == 7) {
            return finish_identity(state, slots, out, cursor,
                Term(host.copy_node(cursor.source), cursor.source, host.copy_type(host.constant(node.constant).ty), 0, 1), host);
        }
        if (node.kind == 0 || node.kind == 3) {
            return finish_identity(state, slots, out, cursor,
                Term(host.copy_node(cursor.source), cursor.source, nil(), 0, 1), host);
        }
        if (node.kind == 4) {
            Condition operand = host.node(node.a);
            if (text_is(node.name, 45, 0, 1u64) && operand.kind == 1) {
                return finish_identity(state, slots, out, cursor,
                    number_term(context, cursor.source, operand.name, true, host), host);
            }
        }
        cursor.request = node.a;
        cursor.slot = 0;
        cursor.stage = node.kind == 4 ? 1 : 2;
        return give_identity(state, cursor, IdentityNeed::Child);
    }
    if (cursor.stage == 1) {
        return finish_identity(state, slots, out, cursor,
            unary_identity(context, cursor.source, node, take_term(slots, 0), host), host);
    }
    if (cursor.stage == 2) {
        cursor.request = node.b;
        cursor.slot = 1;
        cursor.stage = 3;
        return give_identity(state, cursor, IdentityNeed::Child);
    }
    if (cursor.stage == 3) {
        Term left = read_term(slots, 0);
        Term right = read_term(slots, 1);
        if (logical(node.name) || (left.literal == 0 && right.literal == 0)) {
            return finish_identity(state, slots, out, cursor,
                binary_identity(context, cursor.source, node, take_term(slots, 0), take_term(slots, 1), nil(), nil(), host), host);
        }
        cursor.stage = 4;
        if (empty(left.ty)) {
            cursor.request = left.value;
            cursor.slot = 0;
            return give_identity(state, cursor, IdentityNeed::Type);
        }
    }
    if (cursor.stage == 4) {
        cursor.stage = 5;
        Term right = read_term(slots, 1);
        if (empty(right.ty)) {
            cursor.request = right.value;
            cursor.slot = 1;
            return give_identity(state, cursor, IdentityNeed::Type);
        }
    }
    address a = term_type(slots, 0);
    address b = term_type(slots, 1);
    return finish_identity(state, slots, out, cursor,
        binary_identity(context, cursor.source, node, take_term(slots, 0), take_term(slots, 1), a, b, host), host);
}

TypeNeed give_type(address state, QueryCursor cursor, TypeNeed need) on cpu {
    unsafe_position<QueryCursor>(state) = cursor;
    return need;
}

TypeNeed finish_type(address state, address slots, address out, QueryCursor cursor, TypeSlot value, Host host) on cpu
    requires nonzero(host.drop_type)
{
    if (value.value.ok != 0) { unsafe_position<TypeSlot>(out) = value; }
    put_type(slots, 0, TypeSlot(failed_type(), 0), host.drop_type);
    put_type(slots, 1, TypeSlot(failed_type(), 0), host.drop_type);
    return give_type(state, cursor, TypeNeed::Done);
}

extern "C" TypeNeed type_step(address state, address slots, TypeSlot received, address out,
    address context, Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.constant)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.node)
    requires nonzero(host.same_type)
    requires nonzero(host.scalar_type)
    requires nonzero(host.unary_type)
{
    QueryCursor cursor = unsafe_position<QueryCursor>(state);
    if (!empty(received.value.ty)) { put_type(slots, cursor.slot, received, host.drop_type); }
    Condition node = host.node(cursor.source);
    if (cursor.stage == 0) {
        if (node.kind == 0 || node.kind == 3) {
            cursor.request = cursor.source;
            cursor.slot = 0;
            cursor.stage = 1;
            return give_type(state, cursor, TypeNeed::Path);
        }
        if (node.kind == 1) {
            return finish_type(state, slots, out, cursor, TypeSlot(number_type(context, node.name, false, host), 1), host);
        }
        if (node.kind == 2 || node.kind == 6) {
            return finish_type(state, slots, out, cursor,
                TypeSlot(TypeResult(host.scalar_type(u8(node.kind == 2 ? 3 : 1), 1u64), 0, 1), 1), host);
        }
        if (node.kind == 7) {
            return finish_type(state, slots, out, cursor,
                TypeSlot(TypeResult(host.copy_type(host.constant(node.constant).ty), 0, 1), 1), host);
        }
        if (node.kind == 4) {
            Condition operand = host.node(node.a);
            if (text_is(node.name, 45, 0, 1u64) && operand.kind == 1) {
                return finish_type(state, slots, out, cursor,
                    TypeSlot(number_type(context, operand.name, true, host), 1), host);
            }
        }
        cursor.request = node.a;
        cursor.slot = 0;
        cursor.stage = node.kind == 4 ? 2 : 3;
        return give_type(state, cursor, TypeNeed::Child);
    }
    if (cursor.stage == 1) {
        return finish_type(state, slots, out, cursor, take_type(slots, 0), host);
    }
    if (cursor.stage == 2) {
        UnaryRule rule = host.unary_type(context, node.name, read_type(slots, 0).ty);
        return finish_type(state, slots, out, cursor,
            rule.ok != 0 ? take_type(slots, 0) : TypeSlot(failed_type(), 0), host);
    }
    if (cursor.stage == 3) {
        cursor.request = node.b;
        cursor.slot = 1;
        cursor.stage = 4;
        return give_type(state, cursor, TypeNeed::Child);
    }
    TypeResult result = binary_condition(context, node, read_type(slots, 0), read_type(slots, 1), host);
    return finish_type(state, slots, out, cursor, TypeSlot(result, result.ok), host);
}

extern "C" void input_names(address condition, address context, cfn<Condition,address> inspect,
    cfn<void,address,Bytes> emit) on cpu requires nonzero(inspect) requires nonzero(emit)
{
    address current = condition;
    while (true) {
        Condition value = inspect(current);
        if (value.kind == 0) {
            if (!returned_name(value.name)) { emit(context, value.name); }
            return;
        }
        if (value.kind == 3 || value.kind == 4) {
            current = value.a;
        } else if (value.kind == 5) {
            input_names(value.a, context, inspect, emit);
            current = value.b;
        } else {
            return;
        }
    }
}

extern "C" PathStart path_start(address value, cfn<Condition,address> inspect) on cpu requires nonzero(inspect) {
    address current = value;
    Condition child = inspect(current);
    address length = nil();
    while (child.kind == 3) {
        Condition base = inspect(child.a);
        if (base.kind == 0 && length_name(child.name)) { length = current; }
        current = child.a;
        child = base;
    }
    if (child.kind != 0) { return PathStart(Bytes(nil(), 0u64), nil(), nil(), 0); }
    return PathStart(child.name, current, length, returned_name(child.name) ? 2 : 1);
}

extern "C" PathValueRoot path_value_root(PathStart path, address returned, u32 is_public, address context,
    cfn<address,address,Bytes,u32> input, cfn<u32,address,Bytes> parameter, cfn<Lookup,address,Bytes> lookup) on cpu
    requires nonzero(input) requires nonzero(parameter) requires nonzero(lookup)
{
    Bytes no_key = Bytes(nil(), 0u64);
    if (!empty(path.length)) {
        address length = input(context, path.name, 1);
        if (!empty(length)) { return PathValueRoot(length, no_key, PathValueKind::CapturedLength); }
    }
    if (path.kind == 2) {
        if (!empty(returned)) { return PathValueRoot(returned, no_key, PathValueKind::Snapshot); }
        return PathValueRoot(nil(), no_key, PathValueKind::MissingInput);
    }
    address snapshot = input(context, path.name, 0);
    if (!empty(snapshot)) { return PathValueRoot(snapshot, no_key, PathValueKind::Snapshot); }
    if (parameter(context, path.name) != 0) { return PathValueRoot(nil(), no_key, PathValueKind::MissingInput); }
    Lookup found = lookup(context, path.name);
    if (found.found == 0 || found.constant == 0) { return PathValueRoot(nil(), no_key, PathValueKind::UnknownName); }
    if (is_public != 0 && found.is_public == 0) { return PathValueRoot(nil(), no_key, PathValueKind::PrivateConstant); }
    return PathValueRoot(nil(), found.key, PathValueKind::Constant);
}

u32 visit_path(address value, address stop, PathMode mode, address context, cfn<Condition,address> inspect,
    cfn<u32,address> layout, cfn<u32,address,PathField,Bytes> field, bool terminal) on cpu
    requires nonzero(inspect) requires nonzero(layout) requires nonzero(field)
{
    if (address_bits(value) == address_bits(stop)) { return 1; }
    Condition member = inspect(value);
    if (visit_path(member.a, stop, mode, context, inspect, layout, field, false) == 0) { return 0; }
    PathField action = PathField::Member;
    if (mode != PathMode::Declaration) {
        u32 facts = layout(context);
        bool array = (facts & 1) != 0;
        bool dataset = (facts & 2) != 0;
        bool variant = (facts & 4) != 0;
        if (mode == PathMode::Type) {
            if ((array || dataset) && length_name(member.name)) { action = PathField::Length; }
            else if (variant) { action = PathField::Variant; }
        } else {
            if (terminal && variant) { action = PathField::Variant; }
            else if (dataset && length_name(member.name)) { action = PathField::Length; }
        }
    }
    return field(context, action, member.name);
}

extern "C" u32 path_fields(address value, address stop, PathMode mode, address context, cfn<Condition,address> inspect,
    cfn<u32,address> layout, cfn<u32,address,PathField,Bytes> field) on cpu
    requires nonzero(inspect) requires nonzero(layout) requires nonzero(field)
{
    return visit_path(value, stop, mode, context, inspect, layout, field, true);
}

extern "C" u32 output_root(Bytes value, Bytes name) on cpu {
    if (value.count < name.count) { return 0; }
    u64 i = 0u64;
    while (i < name.count) {
        if (unsafe_position<u8>(working_slot(value.data, i)) != unsafe_position<u8>(working_slot(name.data, i))) { return 0; }
        i += 1u64;
    }
    return u32(i == value.count || u32(unsafe_position<u8>(working_slot(value.data, i))) == 46);
}

void lower_push(address stack, address value, address storage, u64 stride, cfn<address,address,u64> reserve) on cpu
    requires nonzero(reserve)
{
    let frames = unsafe_position<LowerStack>(stack);
    if (frames.count == frames.capacity) {
        u64 capacity = frames.capacity == 0u64 ? 1u64 : frames.capacity * 2u64;
        unsafe_position<LowerStack>(stack).frames = reserve(storage, capacity);
        unsafe_position<LowerStack>(stack).capacity = capacity;
    }
    let slot = working_slot(unsafe_position<LowerStack>(stack).frames, frames.count * stride);
    unsafe_position<LowerFrame>(slot) = LowerFrame(value, LowerPhase::Enter);
    unsafe_position<LowerStack>(stack).count = frames.count + 1u64;
}

extern "C" void lower_drop(address stack, u64 stride, cfn<void,address> drop_left) on cpu
    requires nonzero(drop_left)
{
    let frames = unsafe_position<LowerStack>(stack);
    u64 index = 0u64;
    while (index < frames.count) {
        let slot = working_slot(frames.frames, index * stride);
        if (unsafe_position<LowerFrame>(slot).phase == LowerPhase::Right) { drop_left(slot); }
        index += 1u64;
    }
    unsafe_position<LowerStack>(stack).count = 0u64;
}

extern "C" LowerRequest lower_advance(address stack, address context, address root, u32 value, address storage, u64 stride,
    cfn<Condition,address> inspect, cfn<address,address,u64> reserve, cfn<void,address> drop_left,
    cfn<u32,address,address,LowerOperation,Condition> emit) on cpu
    requires nonzero(inspect) requires nonzero(reserve) requires nonzero(drop_left)
    requires nonzero(emit)
{
    LowerRequest end = LowerRequest(LowerNeed::End, nil(), Bytes(nil(), 0u64));
    u32 result = value;
    if (unsafe_position<LowerStack>(stack).count == 0u64) { lower_push(stack, root, storage, stride, reserve); }
    while (true) {
        let frames = unsafe_position<LowerStack>(stack);
        let slot = working_slot(frames.frames, (frames.count - 1u64) * stride);
        LowerFrame frame = unsafe_position<LowerFrame>(slot);
        Condition node = inspect(frame.value);
        if (frame.phase == LowerPhase::Enter) {
            if (node.kind == 0 || node.kind == 3) {
                unsafe_position<LowerFrame>(slot).phase = LowerPhase::Resume;
                return LowerRequest(LowerNeed::Path, frame.value, Bytes(nil(), 0u64));
            }
            if (node.kind == 4) {
                Condition child = inspect(node.a);
                if (text_is(node.name, 45, 0, 1u64) && child.kind == 1) {
                    result = emit(context, slot, LowerOperation::Negative, child);
                } else {
                    unsafe_position<LowerFrame>(slot).phase = LowerPhase::Unary;
                    lower_push(stack, node.a, storage, stride, reserve);
                    continue;
                }
            } else if (node.kind == 5) {
                unsafe_position<LowerFrame>(slot).phase = LowerPhase::Left;
                lower_push(stack, node.a, storage, stride, reserve);
                continue;
            } else if (node.kind == 1) { result = emit(context, slot, LowerOperation::Number, node); }
            else if (node.kind == 2) { result = emit(context, slot, LowerOperation::Boolean, node); }
            else if (node.kind == 6) { result = emit(context, slot, LowerOperation::U32, node); }
            else { result = emit(context, slot, LowerOperation::Constant, node); }
        } else if (frame.phase == LowerPhase::Unary && result == 2) {
            result = emit(context, slot, LowerOperation::Unary, node);
        } else if (frame.phase == LowerPhase::Left && result == 2) {
            if (logical(node.name)) {
                unsafe_position<LowerFrame>(slot).phase = LowerPhase::Resume;
                return LowerRequest(LowerNeed::Logical, node.b, node.name);
            }
            emit(context, slot, LowerOperation::SaveLeft, node);
            unsafe_position<LowerFrame>(slot).phase = LowerPhase::Right;
            lower_push(stack, node.b, storage, stride, reserve);
            continue;
        } else if (frame.phase == LowerPhase::Right) {
            unsafe_position<LowerFrame>(slot).phase = LowerPhase::Resume;
            if (result == 2) { result = emit(context, slot, LowerOperation::Binary, node); }
            else { drop_left(slot); }
        }

        if (result == 0) { return end; }
        if (result == 2) { emit(context, slot, LowerOperation::Bound, node); }
        unsafe_position<LowerStack>(stack).count = frames.count - 1u64;
        if (frames.count == 1u64) { return end; }
    }
}

void ensure_usize_rows(inout Rows rows, usize needed) on cpu {
    if (needed <= rows.capacity) { return; }
    if (needed > 0xffffffffffffffffu64 / size_of<usize>()) { abort_memory(); }
    address next = alloc_bytes(needed * size_of<usize>());
    if (!empty(rows.data)) { free_bytes(rows.data); }
    rows.data = next;
    rows.capacity = needed;
}

extern "C" u32 select_guard_clauses(Bytes root, usize width, address context,
    cfn<GuardDeclaration,address> next, cfn<GuardProjection,address,Bytes> member,
    cfn<void,address,address,usize> finish) on cpu
    requires nonzero(next) requires nonzero(member) requires nonzero(finish)
{
    Rows current = empty_rows();
    Rows scratch = empty_rows();
    u32 ok = 1;
    while (true) {
        let clause = next(context);
        if (clause.present == 0) { break; }
        let target = clause.target;
        if (output_root(target, root) == 0) { continue; }
        usize count = 0u64;
        if (target.count == root.count) {
            ensure_usize_rows(current, width);
            usize component = 0u64;
            while (component < width) {
                write_usize(current.data, component, component);
                component += 1u64;
            }
            count = width;
        } else {
            bool first = true;
            usize delimiter = root.count;
            while (delimiter < target.count) {
                let begin = delimiter + 1u64;
                usize end = begin;
                while (end < target.count) {
                    if (unsafe_position<u8>(working_slot(target.data, end)) == u8(46)) { break; }
                    end += 1u64;
                }
                let field = Bytes(working_slot(target.data, begin), end - begin);
                let projection = member(context, field);
                if (projection.ok == 0) { ok = 0; break; }
                if (first) {
                    ensure_usize_rows(current, projection.count);
                    usize part = 0u64;
                    while (part < projection.count) {
                        write_usize(current.data, part, read_usize(projection.selected, part));
                        part += 1u64;
                    }
                    count = projection.count;
                    first = false;
                } else {
                    ensure_usize_rows(scratch, projection.count);
                    usize part = 0u64;
                    while (part < projection.count) {
                        let index = read_usize(projection.selected, part);
                        write_usize(scratch.data, part, read_usize(current.data, index));
                        part += 1u64;
                    }
                    let swapped = current;
                    current = scratch;
                    scratch = swapped;
                    count = projection.count;
                }
                delimiter = end;
            }
            if (ok == 0) { break; }
        }
        usize empty_index = 0u64;
        finish(context, empty(current.data) ? address_of(empty_index) : current.data, count);
    }
    if (!empty(current.data)) { free_bytes(current.data); }
    if (!empty(scratch.data)) { free_bytes(scratch.data); }
    return ok;
}
