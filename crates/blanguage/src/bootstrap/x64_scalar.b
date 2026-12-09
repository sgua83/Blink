module bootstrap.x64_scalar;

const u32 ODD_HALF_LENGTH = 12;

const array<u8,ODD_HALF_LENGTH> ODD_HALF = array<u8,ODD_HALF_LENGTH>(
    u8(0x48), u8(0x89), u8(0xc1), // mov rcx, rax
    u8(0x83), u8(0xe1), u8(1),    // and ecx, 1
    u8(0x48), u8(0xd1), u8(0xe8), // shr rax, 1
    u8(0x48), u8(0x09), u8(0xc8)  // or rax, rcx
);

u64 unsigned_to_float(u8 target, u8 prefix, address output) on cpu {
    u64 start = address_bits(output);
    put_byte(start, u8(0x48));
    put_byte(start + 1u64, u8(0x85));
    put_byte(start + 2u64, u8(0xc0)); // test rax, rax
    u64 low = condition_field(start + 3u64, u8(0x89)); // jns
    u64 cursor = low + 4u64;
    // Preserve the sticky bit before conversion so doubling rounds correctly.
    for (index in 0..ODD_HALF_LENGTH) {
        put_byte(cursor + u64(index), ODD_HALF[index]);
    }
    cursor += u64(ODD_HALF_LENGTH);
    cursor = register_instruction(cursor, u16(0x570f), u8(0), false, target, target);
    cursor = register_instruction(cursor, u16(0x2a0f), prefix, true, target, u8(0));
    cursor = register_instruction(cursor, u16(0x580f), prefix, false, target, target);
    u64 done = jump_field(cursor);
    cursor = done + 4u64;
    patch_relative(unsafe_address(low), low, cursor);
    cursor = register_instruction(cursor, u16(0x570f), u8(0), false, target, target);
    cursor = register_instruction(cursor, u16(0x2a0f), prefix, true, target, u8(0));
    patch_relative(unsafe_address(done), done, cursor);
    return cursor - start;
}

u64 float_to_unsigned(u8 target, u8 prefix, address output) on cpu {
    u64 start = address_bits(output);
    u8 compare_prefix = u8(0);
    if (prefix == u8(0xf2)) {
        compare_prefix = u8(0x66);
    }
    u64 cursor = register_instruction(start, u16(0x2e0f), compare_prefix, false, u8(0), u8(1));
    u64 low = condition_field(cursor, u8(0x82)); // jb
    cursor = low + 4u64;
    // Subtract 2^63 for the signed conversion and restore the high bit.
    cursor = register_instruction(cursor, u16(0x5c0f), prefix, false, u8(0), u8(1));
    cursor = register_instruction(cursor, u16(0x2c0f), prefix, true, target, u8(0));
    cursor = register_instruction(cursor, u16(0xba0f), u8(0), true, u8(5), target);
    put_byte(cursor, u8(63));
    u64 done = jump_field(cursor + 1u64);
    cursor = done + 4u64;
    patch_relative(unsafe_address(low), low, cursor);
    cursor = register_instruction(cursor, u16(0x2c0f), prefix, true, target, u8(0));
    patch_relative(unsafe_address(done), done, cursor);
    return cursor - start;
}

const u8 DIVISION_MULTIPLY = u8(1);

DivisionPlan division_plan(u32 divisor, bool signed) on cpu requires nonzero(divisor) {
    u32 magnitude = divisor;
    if (signed && i32(divisor) < i32(0)) { magnitude = u32(-i64(i32(divisor))); }
    u32 high = magnitude;
    u32 shift = 0;
    if (high >= 0x10000) { high >>= 16; shift += 16; }
    if (high >= 0x100) { high >>= 8; shift += 8; }
    if (high >= 0x10) { high >>= 4; shift += 4; }
    if (high >= 4) { high >>= 2; shift += 2; }
    if (high >= 2) { shift += 1; }
    if ((magnitude & (magnitude - 1)) == 0) {
        return DivisionPlan(0, u8(shift), DIVISION_SHIFT);
    }

    u64 d = u64(magnitude);
    u64 power = 1u64 << u64(shift);
    u64 numerator = 0x100000000u64 * power;
    u64 quotient = numerator / d;
    u64 remainder = numerator % d;
    // A non-power-of-two magnitude cannot divide the power-of-two numerator.
    if (d - remainder < power) {
        return DivisionPlan(u32(quotient + 1u64), u8(shift), DIVISION_MULTIPLY);
    }

    // Compute ceil(2 * numerator / d) from the quotient and remainder.
    // The multiplier takes the low 32 bits after dropping the implicit high bit.
    u64 ceil_twice = 2u64 * quotient + 1u64;
    if (2u64 * remainder > d) {
        ceil_twice += 1u64;
    }
    return DivisionPlan(u32(ceil_twice), u8(shift), DIVISION_MULTIPLY_ADD);
}

u64 comparison_result(u64 at, MoveLocation dst, BinaryOperation operation, bool signed, bool floating) on cpu {
    u8 condition = u8(0x94);
    if (operation == BinaryOperation::NotEqual) { condition = u8(0x95); }
    if (operation == BinaryOperation::Less) { condition = u8(0x92); }
    if (operation == BinaryOperation::Greater) { condition = u8(0x97); }
    if (operation == BinaryOperation::LessEqual) { condition = u8(0x96); }
    if (operation == BinaryOperation::GreaterEqual) { condition = u8(0x93); }
    if (signed && !floating) {
        if (operation == BinaryOperation::Less) { condition = u8(0x9c); }
        if (operation == BinaryOperation::Greater) { condition = u8(0x9f); }
        if (operation == BinaryOperation::LessEqual) { condition = u8(0x9e); }
        if (operation == BinaryOperation::GreaterEqual) { condition = u8(0x9d); }
    }
    put_byte(at, u8(0x0f));
    put_byte(at + 1u64, condition);
    put_byte(at + 2u64, u8(0xc0));
    u64 cursor = at + 3u64;
    if (floating) {
        u8 parity = u8(0x9b);
        u8 combine = u8(0x20);
        if (operation == BinaryOperation::NotEqual) {
            parity = u8(0x9a);
            combine = u8(0x08);
        }
        put_byte(cursor, u8(0x0f));
        put_byte(cursor + 1u64, parity);
        put_byte(cursor + 2u64, u8(0xc2));
        put_byte(cursor + 3u64, combine);
        put_byte(cursor + 4u64, u8(0xd0));
        cursor += 5u64;
    }
    u8 target = u8(0);
    if (dst.kind == MOVE_GPR) { target = dst.base; }
    cursor = load_extended(cursor, target, move_gpr(u8(0)), 1, false);
    MoveEncoding result = copy_scalar_move(dst, move_gpr(target), 4, false, unsafe_address(cursor));
    return cursor + result.length;
}

u64 shift_result_component(u64 at, u32 offset, u8 operation) on cpu {
    if (offset == 0) { return at; }
    u64 immediate = register_instruction(at, u16(0xc1), u8(0), true, operation, u8(0));
    put_byte(immediate, u8(offset * 8));
    return immediate + 1u64;
}

u64 pack_integer_component(u64 at, ScalarEncoding scalar, u32 offset, bool merge) on cpu {
    u64 cursor = at;
    if (scalar.kind == ScalarKind::Signed && scalar.width < 32) {
        put_byte(cursor, u8(0x25));
        write_word(cursor + 1u64, (1 << scalar.width) - 1);
        cursor += 5u64;
    }
    cursor = shift_result_component(cursor, offset, u8(4));
    if (merge) {
        cursor = register_instruction(cursor, u16(0x09), u8(0), true, u8(0), u8(1));
    }
    return cursor;
}

u64 unpack_integer_component(u64 at, ScalarEncoding scalar, u32 offset) on cpu {
    u64 cursor = shift_result_component(at, offset, u8(5));
    if (scalar.kind == ScalarKind::Boolean) {
        cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(0), u8(0));
        cursor = comparison_result(cursor, move_gpr(u8(0)), BinaryOperation::NotEqual, false, false);
    }
    return cursor;
}

BinaryEncoding scalar_compare(MoveLocation dst, MoveLocation left, MoveLocation right,
    u32 size, bool signed, bool floating, BinaryOperation operation, address output) on cpu {
    u64 start = address_bits(output);
    u8 target = u8(0);
    MoveLocation loaded = move_gpr(target);
    if (floating) {
        if (left.kind == MOVE_XMM) { target = left.base; }
        loaded = MoveLocation(0u64, MOVE_XMM, target, NO_INDEX, u8(0));
    } else if (left.kind == MOVE_GPR) {
        target = left.base;
        loaded = move_gpr(target);
    }
    MoveEncoding load = copy_scalar_move(loaded, left, size, signed, output);
    u64 cursor = start + load.length;
    u64 right_literal = 0u64;
    bool wide = size == 8;
    if (floating) {
        u8 prefix = u8(0);
        if (wide) { prefix = u8(0x66); }
        cursor = encode_operand_instruction(cursor, u16(0x2e0f), prefix,
            wide && right.kind == MOVE_IMMEDIATE, target, right);
        if (right.kind == MOVE_IMMEDIATE) { right_literal = cursor - start - 4u64; }
    } else if (size < 4) {
        MoveEncoding source = copy_scalar_move(move_gpr(u8(1)), right, size, signed, unsafe_address(cursor));
        cursor = register_instruction(cursor + source.length, u16(0x3b), u8(0), false, target, u8(1));
    } else if (right.kind == MOVE_IMMEDIATE && (!wide || i64(right.value) == i64(i32(u32(right.value))))) {
        cursor = integer_immediate(cursor, u8(7), target, right.value, wide);
    } else {
        MoveLocation source = right;
        if (right.kind == MOVE_IMMEDIATE) {
            cursor = move_immediate(cursor, u8(1), right.value, right.value > 0xffffffffu64);
            source = move_gpr(u8(1));
        }
        cursor = encode_operand_instruction(cursor, u16(0x3b), u8(0), wide, target, source);
    }
    cursor = comparison_result(cursor, dst, operation, signed, floating);
    return BinaryEncoding(cursor - start, load.literal_field, right_literal);
}

MoveEncoding cast_boolean(MoveLocation dst, MoveLocation src,
    u32 size, bool signed, bool floating, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    u64 literal = 0u64;
    if (floating) {
        u8 left = u8(0);
        if (src.kind == MOVE_XMM) { left = src.base; }
        MoveLocation target = MoveLocation(0u64, MOVE_XMM, left, NO_INDEX, u8(0));
        MoveEncoding load = copy_scalar_move(target, src, size, signed, output);
        cursor += load.length;
        literal = load.literal_field;
        cursor = register_instruction(cursor, u16(0x570f), u8(0), false, u8(1), u8(1));
        u8 prefix = u8(0);
        if (size == 8) { prefix = u8(0x66); }
        cursor = register_instruction(cursor, u16(0x2e0f), prefix, false, left, u8(1));
    } else {
        MoveLocation source = src;
        if (size < 4) {
            MoveEncoding load = copy_scalar_move(move_gpr(u8(0)), src, size, signed, output);
            cursor += load.length;
            source = move_gpr(u8(0));
        } else if (src.kind == MOVE_IMMEDIATE) {
            cursor = move_immediate(cursor, u8(1), src.value, src.value > 0xffffffffu64);
            source = move_gpr(u8(1));
        }
        cursor = encode_operand_instruction(cursor, u16(0x83), u8(0), size == 8, u8(7), source);
        put_byte(cursor, u8(0));
        cursor += 1u64;
    }
    cursor = comparison_result(cursor, dst, BinaryOperation::NotEqual, signed, floating);
    return MoveEncoding(cursor - start, literal);
}

u8 binary_target(MoveLocation dst, MoveLocation left, MoveLocation right, u8 kind) on cpu {
    if (dst.kind == kind && (!same_move_location(dst, right) || same_move_location(left, right))) {
        return dst.base;
    }
    return u8(0);
}

BinaryEncoding float_binary(MoveLocation dst, MoveLocation left, MoveLocation right,
    u32 size, u8 opcode, address output) on cpu {
    u64 start = address_bits(output);
    u8 target = binary_target(dst, left, right, MOVE_XMM);
    MoveLocation loaded = MoveLocation(0u64, MOVE_XMM, target, NO_INDEX, u8(0));
    MoveEncoding load = copy_scalar_move(loaded, left, size, false, output);
    bool wide = size == 8;
    u8 prefix = u8(0xf3);
    if (wide) { prefix = u8(0xf2); }
    u64 cursor = encode_operand_instruction(start + load.length, u16(0x0f) | (u16(opcode) << 8),
        prefix, wide && right.kind == MOVE_IMMEDIATE, target, right);
    u64 right_literal = 0u64;
    if (right.kind == MOVE_IMMEDIATE) { right_literal = cursor - start - 4u64; }
    MoveEncoding store = copy_scalar_move(dst, loaded, size, false, unsafe_address(cursor));
    return BinaryEncoding(cursor + store.length - start, load.literal_field, right_literal);
}

BinaryEncoding scalar_binary(MoveLocation dst, MoveLocation left, MoveLocation right,
    u32 size, bool signed, bool floating, u32 count_size, bool count_signed,
    BinaryOperation operation, address output) on cpu {
    if (floating) {
        u8 opcode = u8(0x58);
        if (operation == BinaryOperation::Subtract) { opcode = u8(0x5c); }
        if (operation == BinaryOperation::Multiply) { opcode = u8(0x59); }
        if (operation == BinaryOperation::Divide) { opcode = u8(0x5e); }
        return float_binary(dst, left, right, size, opcode, output);
    }
    u64 start = address_bits(output);
    u64 cursor = start;
    bool wide = size == 8;
    u8 target = u8(0);
    if (operation == BinaryOperation::ShiftLeft || operation == BinaryOperation::ShiftRight || operation == BinaryOperation::ShiftRightSigned) {
        if (right.kind != MOVE_IMMEDIATE) {
            MoveEncoding count = copy_scalar_move(move_gpr(u8(1)), right, count_size, count_signed, output);
            cursor += count.length;
            if (size < 4) { cursor = integer_immediate(cursor, u8(4), u8(1), u64(size * 8 - 1), false); }
        }
        target = u8(0);
        if (dst.kind == MOVE_GPR) { target = dst.base; }
        MoveEncoding load = copy_scalar_move(move_gpr(target), left, size, signed, unsafe_address(cursor));
        cursor += load.length;
        u8 extension = u8(4);
        if (operation == BinaryOperation::ShiftRight) { extension = u8(5); }
        if (operation == BinaryOperation::ShiftRightSigned) { extension = u8(7); }
        u16 opcode = u16(0xd3);
        if (right.kind == MOVE_IMMEDIATE) { opcode = u16(0xc1); }
        cursor = register_instruction(cursor, opcode, u8(0), wide, extension, target);
        if (right.kind == MOVE_IMMEDIATE) {
            put_byte(cursor, u8(right.value & u64(size * 8 - 1)));
            cursor += 1u64;
        }
    } else {
        target = binary_target(dst, left, right, MOVE_GPR);
        MoveEncoding load = copy_scalar_move(move_gpr(target), left, size, signed, output);
        cursor += load.length;
        u16 opcode = u16(0x03);
        u8 extension = u8(0);
        if (operation == BinaryOperation::Subtract) { opcode = u16(0x2b); extension = u8(5); }
        if (operation == BinaryOperation::Multiply) { opcode = u16(0xaf0f); }
        if (operation == BinaryOperation::And) { opcode = u16(0x23); extension = u8(4); }
        if (operation == BinaryOperation::Or) { opcode = u16(0x0b); extension = u8(1); }
        if (operation == BinaryOperation::Xor) { opcode = u16(0x33); extension = u8(6); }
        if (size < 4) {
            MoveEncoding source = copy_scalar_move(move_gpr(u8(1)), right, size, signed, unsafe_address(cursor));
            cursor = register_instruction(cursor + source.length, opcode, u8(0), false, target, u8(1));
        } else if (right.kind == MOVE_IMMEDIATE) {
            if (wide && i64(right.value) != i64(i32(u32(right.value)))) {
                cursor = move_immediate(cursor, u8(1), right.value, true);
                cursor = register_instruction(cursor, opcode, u8(0), true, target, u8(1));
            } else if (operation == BinaryOperation::Multiply) {
                cursor = register_instruction(cursor, u16(0x69), u8(0), wide, target, target);
                write_word(cursor, u32(right.value));
                cursor += 4u64;
            } else {
                cursor = integer_immediate(cursor, extension, target, right.value, wide);
            }
        } else {
            cursor = encode_operand_instruction(cursor, opcode, u8(0), wide, target, right);
        }
    }
    MoveEncoding store = copy_scalar_move(dst, move_gpr(target), size, signed, unsafe_address(cursor));
    return BinaryEncoding(cursor + store.length - start, 0u64, 0u64);
}

extern "C" bool bit_copy(ScalarEncoding from, ScalarEncoding into) on cpu {
    if (from.kind == into.kind && from.width == into.width) { return true; }
    bool source_integer = from.kind == ScalarKind::Unsigned || from.kind == ScalarKind::Signed;
    bool target_integer = into.kind == ScalarKind::Unsigned || into.kind == ScalarKind::Signed;
    return target_integer && ((source_integer && from.width == into.width) ||
        (from.kind == ScalarKind::Boolean && into.width == 32));
}

MoveEncoding float_sign(MoveLocation dst, MoveLocation src, u32 size, bool negate, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation bits = move_gpr(u8(0));
    MoveEncoding load = copy_scalar_move(bits, src, size, false, output);
    u8 extension = u8(6);
    if (negate) { extension = u8(7); }
    u64 cursor = register_instruction(start + load.length, u16(0xba0f), u8(0), size == 8, extension, u8(0));
    put_byte(cursor, u8(size * 8 - 1));
    MoveEncoding store = copy_scalar_move(dst, bits, size, false, unsafe_address(cursor + 1u64));
    return MoveEncoding(cursor + 1u64 + store.length - start, 0u64);
}

MoveEncoding value_unary(MoveLocation dst, MoveLocation src, ScalarEncoding scalar,
    ValueUnaryOperation operation, address output) on cpu {
    u32 size = scalar.width / 8;
    bool signed = scalar.kind == ScalarKind::Signed;
    if (operation == ValueUnaryOperation::Bitcast) { return copy_scalar_move(dst, src, size, signed, output); }
    if (operation == ValueUnaryOperation::FloatNegate) { return float_sign(dst, src, size, true, output); }
    MoveLocation target = move_gpr(u8(0));
    if (dst.kind == MOVE_GPR || (dst.kind == MOVE_MEMORY && same_move_location(dst, src) && size >= 4)) { target = dst; }
    u64 start = address_bits(output);
    MoveEncoding load = copy_scalar_move(target, src, size, signed, output);
    u16 opcode = u16(0xf7);
    u8 extension = u8(3);
    if (operation == ValueUnaryOperation::BitNot) { extension = u8(2); }
    if (operation == ValueUnaryOperation::LogicalNot) { opcode = u16(0x83); extension = u8(6); }
    u64 cursor = encode_operand_instruction(start + load.length, opcode, u8(0), size == 8, extension, target);
    if (operation == ValueUnaryOperation::LogicalNot) { put_byte(cursor, u8(1)); cursor += 1u64; }
    MoveEncoding store = copy_scalar_move(dst, target, size, signed, unsafe_address(cursor));
    return MoveEncoding(cursor + store.length - start, 0u64);
}

MoveEncoding unary_math(MoveLocation dst, MoveLocation src, u32 size, bool sqrt, address output) on cpu {
    if (!sqrt) { return float_sign(dst, src, size, false, output); }
    u64 start = address_bits(output);
    u8 target = u8(0);
    if (dst.kind == MOVE_XMM) { target = dst.base; }
    u8 prefix = u8(0xf3);
    if (size == 8) { prefix = u8(0xf2); }
    u64 cursor = encode_operand_instruction(start, u16(0x510f), prefix,
        size == 8 && src.kind == MOVE_IMMEDIATE, target, src);
    u64 literal = 0u64;
    if (src.kind == MOVE_IMMEDIATE) { literal = cursor - start - 4u64; }
    MoveLocation value = MoveLocation(0u64, MOVE_XMM, target, NO_INDEX, u8(0));
    MoveEncoding store = copy_scalar_move(dst, value, size, false, unsafe_address(cursor));
    return MoveEncoding(cursor + store.length - start, literal);
}

enum CrtMath:u32 {
    Floor=0; Sin=1; Cos=2; Pow=3; Exp=4; Log=5; Exp2=6; Log2=7; Ceil=8;
};

enum ScalarMathRoute:u32 { Unary(bool)=0; Binary(u8)=1; Crt(CrtMath)=2; };

ScalarMathRoute scalar_math_route(ScalarMathOperation operation) on cpu {
    if (operation == ScalarMathOperation::Abs) { return ScalarMathRoute::Unary(false); }
    if (operation == ScalarMathOperation::Sqrt) { return ScalarMathRoute::Unary(true); }
    if (operation == ScalarMathOperation::Min) { return ScalarMathRoute::Binary(u8(0x5d)); }
    if (operation == ScalarMathOperation::Max) { return ScalarMathRoute::Binary(u8(0x5f)); }
    if (operation == ScalarMathOperation::Floor) { return ScalarMathRoute::Crt(CrtMath::Floor); }
    if (operation == ScalarMathOperation::Sin) { return ScalarMathRoute::Crt(CrtMath::Sin); }
    if (operation == ScalarMathOperation::Cos) { return ScalarMathRoute::Crt(CrtMath::Cos); }
    if (operation == ScalarMathOperation::Pow) { return ScalarMathRoute::Crt(CrtMath::Pow); }
    if (operation == ScalarMathOperation::Exp) { return ScalarMathRoute::Crt(CrtMath::Exp); }
    if (operation == ScalarMathOperation::Log) { return ScalarMathRoute::Crt(CrtMath::Log); }
    if (operation == ScalarMathOperation::Exp2) { return ScalarMathRoute::Crt(CrtMath::Exp2); }
    if (operation == ScalarMathOperation::Log2) { return ScalarMathRoute::Crt(CrtMath::Log2); }
    return ScalarMathRoute::Crt(CrtMath::Ceil);
}

u64 scalar_math_outgoing_bytes(ScalarMathOperation operation) on cpu {
    match (scalar_math_route(operation)) {
        ScalarMathRoute::Unary(_) { return 0u64; }
        ScalarMathRoute::Binary(_) { return 0u64; }
        ScalarMathRoute::Crt(_) { return 32u64; }
    }
}

struct CrtMathName {
    array<u8,6> bytes;
    u32 length;
};

CrtMathName crt_math_name(CrtMath operation) on cpu {
    if (operation == CrtMath::Floor) { return CrtMathName("floorf", 5); }
    if (operation == CrtMath::Sin) { return CrtMathName("sinf  ", 3); }
    if (operation == CrtMath::Cos) { return CrtMathName("cosf  ", 3); }
    if (operation == CrtMath::Pow) { return CrtMathName("powf  ", 3); }
    if (operation == CrtMath::Exp) { return CrtMathName("expf  ", 3); }
    if (operation == CrtMath::Log) { return CrtMathName("logf  ", 3); }
    if (operation == CrtMath::Exp2) { return CrtMathName("exp2f ", 4); }
    if (operation == CrtMath::Log2) { return CrtMathName("log2f ", 4); }
    return CrtMathName("ceilf ", 4);
}

ScalarValueEncoding crt_math(CrtMath operation, MoveLocation dst, MoveLocation left,
    MoveLocation right, u32 size, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    u64 right_literal = 0u64;
    if (operation == CrtMath::Pow) {
        MoveLocation xmm1 = MoveLocation(0u64, MOVE_XMM, u8(1), NO_INDEX, u8(0));
        MoveEncoding argument = copy_scalar_move(xmm1, right, size, false, output);
        right_literal = argument.literal_field;
        cursor += argument.length;
    }

    MoveLocation xmm0 = MoveLocation(0u64, MOVE_XMM, u8(0), NO_INDEX, u8(0));
    MoveEncoding argument = copy_scalar_move(xmm0, left, size, false, unsafe_address(cursor));
    u64 left_literal = argument.literal_field;
    if (left_literal != 0u64) { left_literal += cursor - start; }
    cursor += argument.length;
    SymbolEncoding call = symbol_target(true, unsafe_address(cursor));
    u64 call_field = cursor - start + call.field;
    cursor += call.length;
    MoveEncoding result = copy_scalar_move(dst, xmm0, size, false, unsafe_address(cursor));
    CrtMathName name = crt_math_name(operation);
    u32 wide = u32(size == 8);
    return ScalarValueEncoding(cursor + result.length - start,
        ScalarLiteral(right.value, right_literal, wide), ScalarLiteral(left.value, left_literal, wide),
        ScalarMathReference(call_field, name.length + u32(size == 4), name.bytes));
}

ScalarValueEncoding scalar_math(ScalarMathOperation operation, MoveLocation dst,
    MoveLocation left, MoveLocation right, u32 size, address output) on cpu {
    match (scalar_math_route(operation)) {
        ScalarMathRoute::Unary(sqrt) {
            MoveEncoding value = unary_math(dst, left, size, sqrt, output);
            return value_encoding(BinaryEncoding(value.length, value.literal_field, 0u64),
                left.value, size == 8, 0u64, false);
        }
        ScalarMathRoute::Binary(opcode) {
            BinaryEncoding value = float_binary(dst, left, right, size, opcode, output);
            return value_encoding(value, left.value, size == 8, right.value, size == 8);
        }
        ScalarMathRoute::Crt(imported) { return crt_math(imported, dst, left, right, size, output); }
    }
}

BinaryEncoding value_cast(MoveLocation dst, MoveLocation src, ScalarEncoding from,
    ScalarEncoding into, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    u32 source_size = from.width / 8;
    u32 target_size = into.width / 8;
    bool signed = from.kind == ScalarKind::Signed;
    bool target_signed = into.kind == ScalarKind::Signed;
    bool source_float = from.kind == ScalarKind::Float;
    bool target_float = into.kind == ScalarKind::Float;
    u64 source_literal = 0u64;
    u64 constant_literal = 0u64;
    if (from.kind == ScalarKind::Unsigned && source_size == 8 && target_float) {
        MoveEncoding load = copy_scalar_move(move_gpr(u8(0)), src, 8, false, output);
        cursor += load.length;
        u8 target = u8(0);
        if (dst.kind == MOVE_XMM) { target = dst.base; }
        u8 prefix = u8(0xf3);
        if (target_size == 8) { prefix = u8(0xf2); }
        cursor += unsigned_to_float(target, prefix, unsafe_address(cursor));
        MoveLocation value = MoveLocation(0u64, MOVE_XMM, target, NO_INDEX, u8(0));
        MoveEncoding store = copy_scalar_move(dst, value, target_size, false, unsafe_address(cursor));
        cursor += store.length;
    } else if (source_float && into.kind == ScalarKind::Unsigned && target_size == 8) {
        MoveLocation input = MoveLocation(0u64, MOVE_XMM, u8(0), NO_INDEX, u8(0));
        MoveEncoding load = copy_scalar_move(input, src, source_size, false, output);
        cursor += load.length;
        source_literal = load.literal_field;
        u64 bits = 0x5f000000u64;
        if (source_size == 8) { bits = 0x43e0000000000000u64; }
        MoveLocation constant = MoveLocation(bits, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        MoveLocation high = MoveLocation(0u64, MOVE_XMM, u8(1), NO_INDEX, u8(0));
        MoveEncoding bound = copy_scalar_move(high, constant, source_size, false, unsafe_address(cursor));
        if (bound.literal_field != 0u64) { constant_literal = cursor - start + bound.literal_field; }
        cursor += bound.length;
        u8 target = u8(0);
        if (dst.kind == MOVE_GPR) { target = dst.base; }
        u8 prefix = u8(0xf3);
        if (source_size == 8) { prefix = u8(0xf2); }
        cursor += float_to_unsigned(target, prefix, unsafe_address(cursor));
        MoveEncoding store = copy_scalar_move(dst, move_gpr(target), 8, false, unsafe_address(cursor));
        cursor += store.length;
    } else if (source_float && target_float && source_size != target_size) {
        u8 target = u8(0);
        if (dst.kind == MOVE_XMM) { target = dst.base; }
        u8 prefix = u8(0xf3);
        if (source_size == 8) { prefix = u8(0xf2); }
        cursor = encode_operand_instruction(cursor, u16(0x5a0f), prefix,
            source_size == 8 && src.kind == MOVE_IMMEDIATE, target, src);
        if (src.kind == MOVE_IMMEDIATE) { source_literal = cursor - start - 4u64; }
        MoveLocation value = MoveLocation(0u64, MOVE_XMM, target, NO_INDEX, u8(0));
        MoveEncoding store = copy_scalar_move(dst, value, target_size, false, unsafe_address(cursor));
        cursor += store.length;
    } else if (bit_copy(from, into)) {
        MoveEncoding move = copy_scalar_move(dst, src, target_size, target_signed, output);
        return BinaryEncoding(move.length, move.literal_field, 0u64);
    } else if (into.kind == ScalarKind::Boolean) {
        MoveEncoding value = cast_boolean(dst, src, source_size, signed, source_float, output);
        return BinaryEncoding(value.length, value.literal_field, 0u64);
    } else if (!source_float && !target_float) {
        u8 target = u8(0);
        if (dst.kind == MOVE_GPR) { target = dst.base; }
        MoveLocation value = move_gpr(target);
        u32 load_size = source_size;
        bool load_signed = signed;
        if (target_size <= 4 && source_size >= 4) { load_size = target_size; load_signed = target_signed; }
        MoveEncoding load = copy_scalar_move(value, src, load_size, load_signed, output);
        cursor += load.length;
        if (target_size <= 4) {
            if (target_size == 4 && source_size >= 4 && same_move_location(src, value)) {
                cursor = register_instruction(cursor, u16(0x8b), u8(0), false, target, target);
            }
        } else if (signed && source_size < 8) {
            cursor = register_instruction(cursor, u16(0x63), u8(0), true, target, target);
        }
        MoveEncoding store = copy_scalar_move(dst, value, target_size, target_signed, unsafe_address(cursor));
        cursor += store.length;
    } else if (source_float) {
        u8 target = u8(0);
        if (dst.kind == MOVE_GPR) { target = dst.base; }
        u8 prefix = u8(0xf3);
        if (source_size == 8) { prefix = u8(0xf2); }
        bool wide = (into.kind == ScalarKind::Unsigned && target_size == 4) || target_size == 8;
        if (src.kind == MOVE_IMMEDIATE) { wide = source_size == 8; }
        cursor = encode_operand_instruction(cursor, u16(0x2c0f), prefix, wide, target, src);
        if (src.kind == MOVE_IMMEDIATE) { source_literal = cursor - start - 4u64; }
        if (into.kind == ScalarKind::Unsigned && target_size == 4) {
            cursor = register_instruction(cursor, u16(0x8b), u8(0), false, target, target);
        }
        MoveEncoding store = copy_scalar_move(dst, move_gpr(target), target_size, target_signed, unsafe_address(cursor));
        cursor += store.length;
    } else {
        u8 target = u8(0);
        if (dst.kind == MOVE_XMM) { target = dst.base; }
        bool unsigned32 = from.kind == ScalarKind::Unsigned && source_size == 4;
        MoveLocation input = src;
        if (source_size < 4 || (unsigned32 && src.kind == MOVE_MEMORY)) {
            input = move_gpr(u8(0));
            MoveEncoding load = copy_scalar_move(input, src, source_size, signed, output);
            cursor += load.length;
        } else if (src.kind == MOVE_IMMEDIATE) {
            cursor = move_immediate(cursor, u8(1), src.value, src.value > 0xffffffffu64);
            input = move_gpr(u8(1));
        }
        cursor = register_instruction(cursor, u16(0x570f), u8(0), false, target, target);
        u8 prefix = u8(0xf3);
        if (target_size == 8) { prefix = u8(0xf2); }
        cursor = encode_operand_instruction(cursor, u16(0x2a0f), prefix, unsigned32 || source_size == 8, target, input);
        MoveLocation value = MoveLocation(0u64, MOVE_XMM, target, NO_INDEX, u8(0));
        MoveEncoding store = copy_scalar_move(dst, value, target_size, false, unsafe_address(cursor));
        cursor += store.length;
    }
    return BinaryEncoding(cursor - start, source_literal, constant_literal);
}

BinaryEncoding value_select(MoveLocation dst, MoveLocation condition, MoveLocation left,
    MoveLocation right, u32 size, bool signed, address output) on cpu {
    if (condition.kind == MOVE_IMMEDIATE) {
        if (condition.value != 0u64) {
            MoveEncoding move = copy_scalar_move(dst, left, size, signed, output);
            return BinaryEncoding(move.length, move.literal_field, 0u64);
        }
        MoveEncoding move = copy_scalar_move(dst, right, size, signed, output);
        return BinaryEncoding(move.length, 0u64, move.literal_field);
    }
    u64 start = address_bits(output);
    u64 cursor = encode_operand_instruction(start, u16(0x83), u8(0), false, u8(7), condition);
    put_byte(cursor, u8(0));
    cursor += 1u64;
    u8 target = u8(0);
    if (dst.kind == MOVE_GPR) { target = dst.base; }
    MoveLocation initial = right;
    MoveLocation source = left;
    u16 opcode = u16(0x450f);
    if (same_move_location(dst, left)) { initial = left; source = right; opcode = u16(0x440f); }
    MoveEncoding load = copy_scalar_move(move_gpr(target), initial, size, signed, unsafe_address(cursor));
    cursor += load.length;
    if (size < 4 || source.kind == MOVE_XMM || source.kind == MOVE_IMMEDIATE) {
        MoveEncoding selected = copy_scalar_move(move_gpr(u8(1)), source, size, signed, unsafe_address(cursor));
        cursor += selected.length;
        source = move_gpr(u8(1));
    }
    cursor = encode_operand_instruction(cursor, opcode, u8(0), size == 8, target, source);
    MoveEncoding store = copy_scalar_move(dst, move_gpr(target), size, signed, unsafe_address(cursor));
    return BinaryEncoding(cursor + store.length - start, 0u64, 0u64);
}

u64 division_shift(u64 at, u8 target, u8 kind, bool wide, u8 count) on cpu {
    u64 cursor = register_instruction(at, u16(0xc1), u8(0), wide, kind, target);
    put_byte(cursor, count);
    return cursor + 1u64;
}

u64 integer_magnitude(u64 at, u8 value, u8 mask, bool wide) on cpu {
    u64 cursor = register_instruction(at, u16(0x89), u8(0), wide, value, mask);
    u8 count = u8(31);
    if (wide) { count = u8(63); }
    cursor = division_shift(cursor, mask, u8(7), wide, count);
    cursor = register_instruction(cursor, u16(0x31), u8(0), wide, mask, value);
    return register_instruction(cursor, u16(0x29), u8(0), wide, mask, value);
}

u64 divide_unsigned_instruction(u64 at, bool wide) on cpu {
    u64 cursor = register_instruction(at, u16(0x31), u8(0), false, u8(2), u8(2));
    return register_instruction(cursor, u16(0xf7), u8(0), wide, u8(6), u8(1));
}

u64 divide_value_at(u64 at, bool signed) on cpu {
    if (!signed) { return divide_unsigned_instruction(at, false); }
    u64 cursor = register_instruction(at, u16(0x63), u8(0), true, u8(0), u8(0));
    cursor = register_instruction(cursor, u16(0x63), u8(0), true, u8(1), u8(1));
    put_byte(cursor, u8(0x48));
    put_byte(cursor + 1u64, u8(0x99));
    return register_instruction(cursor + 2u64, u16(0xf7), u8(0), true, u8(7), u8(1));
}

u64 load_magnitude32(u64 at, MoveLocation src, ScalarEncoding scalar) on cpu {
    bool signed = scalar.kind == ScalarKind::Signed;
    MoveEncoding load = copy_scalar_move(move_gpr(u8(0)), src, scalar.width / 8, signed, unsafe_address(at));
    u64 cursor = at + load.length;
    if (signed) { cursor = integer_magnitude(cursor, u8(0), u8(1), false); }
    return cursor;
}

u64 store_division(u64 at, MoveLocation dst, u8 register, ScalarEncoding scalar) on cpu {
    MoveEncoding store = copy_scalar_move(dst, move_gpr(register), scalar.width / 8,
        scalar.kind == ScalarKind::Signed, unsafe_address(at));
    return at + store.length;
}

MoveLocation division_remainder(DivisionOutputs result) on cpu {
    if (result.kind == 3) { return result.second; }
    return result.first;
}

u64 divide_constant32(DivisionOutputs result, MoveLocation src, u32 divisor,
    ScalarEncoding scalar, address output) on cpu requires nonzero(divisor) {
    u64 start = address_bits(output);
    bool signed = scalar.kind == ScalarKind::Signed;
    DivisionPlan plan = division_plan(divisor, signed);
    u64 cursor = load_magnitude32(start, src, scalar);
    if (plan.mode == DIVISION_SHIFT) {
        if (plan.shift != u8(0)) { cursor = division_shift(cursor, u8(0), u8(5), false, plan.shift); }
    } else {
        cursor = move_immediate(cursor, u8(1), u64(plan.magic), false);
        cursor = register_instruction(cursor, u16(0xf7), u8(0), false, u8(4), u8(1));
        if (plan.mode == DIVISION_MULTIPLY_ADD) {
            cursor = load_magnitude32(cursor, src, scalar);
            cursor = register_instruction(cursor, u16(0x29), u8(0), false, u8(2), u8(0));
            cursor = register_instruction(cursor, u16(0xd1), u8(0), false, u8(5), u8(0));
            cursor = register_instruction(cursor, u16(0x01), u8(0), false, u8(2), u8(0));
        } else {
            cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(2), u8(0));
        }
        cursor = division_shift(cursor, u8(0), u8(5), false, plan.shift);
    }
    if (signed) {
        MoveEncoding sign = copy_scalar_move(move_gpr(u8(2)), src, scalar.width / 8, true, unsafe_address(cursor));
        cursor = division_shift(cursor + sign.length, u8(2), u8(7), false, u8(31));
        if (i32(divisor) < i32(0)) { cursor = register_instruction(cursor, u16(0xf7), u8(0), false, u8(2), u8(2)); }
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(2), u8(0));
        cursor = register_instruction(cursor, u16(0x29), u8(0), false, u8(2), u8(0));
    }
    if (result.kind != 1) {
        if (result.kind == 3) { cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(0), u8(1)); }
        cursor = register_instruction(cursor, u16(0x69), u8(0), false, u8(0), u8(0));
        write_word(cursor, divisor);
        cursor += 4u64;
        MoveEncoding source = copy_scalar_move(move_gpr(u8(2)), src, scalar.width / 8, signed, unsafe_address(cursor));
        cursor = register_instruction(cursor + source.length, u16(0x29), u8(0), false, u8(0), u8(2));
        if (result.kind == 3) { cursor = store_division(cursor, result.first, u8(1), scalar); }
        cursor = store_division(cursor, division_remainder(result), u8(2), scalar);
    } else {
        cursor = store_division(cursor, result.first, u8(0), scalar);
    }
    return cursor - start;
}

u64 divide_value(DivisionOutputs result, MoveLocation src, MoveLocation divisor,
    ScalarEncoding scalar, ScalarEncoding divisor_scalar, address output) on cpu {
    u64 start = address_bits(output);
    u32 size = scalar.width / 8;
    bool signed = scalar.kind == ScalarKind::Signed;
    u32 divisor_size = divisor_scalar.width / 8;
    bool divisor_signed = divisor_scalar.kind == ScalarKind::Signed;
    if (size == 8) { divisor_size = size; divisor_signed = signed; }
    MoveEncoding right = copy_scalar_move(move_gpr(u8(1)), divisor, divisor_size, divisor_signed, output);
    u64 cursor = start + right.length;
    MoveEncoding left = copy_scalar_move(move_gpr(u8(0)), src, size, signed, unsafe_address(cursor));
    cursor += left.length;
    if (size == 8) {
        if (signed) {
            cursor = integer_magnitude(cursor, u8(0), u8(2), true);
            cursor = integer_magnitude(cursor, u8(1), u8(2), true);
        }
        cursor = divide_unsigned_instruction(cursor, true);
        if (signed) {
            if (result.kind != 2) {
                MoveEncoding sign = copy_scalar_move(move_gpr(u8(1)), src, size, true, unsafe_address(cursor));
                cursor += sign.length;
                if (divisor.kind == MOVE_IMMEDIATE) {
                    if (i64(divisor.value) < i64(0)) { cursor = register_instruction(cursor, u16(0xf7), u8(0), true, u8(2), u8(1)); }
                } else {
                    cursor = encode_operand_instruction(cursor, u16(0x33), u8(0), true, u8(1), divisor);
                }
                cursor = division_shift(cursor, u8(1), u8(7), true, u8(63));
                cursor = register_instruction(cursor, u16(0x31), u8(0), true, u8(1), u8(0));
                cursor = register_instruction(cursor, u16(0x29), u8(0), true, u8(1), u8(0));
            }
            if (result.kind != 1) {
                MoveEncoding sign = copy_scalar_move(move_gpr(u8(1)), src, size, true, unsafe_address(cursor));
                cursor = division_shift(cursor + sign.length, u8(1), u8(7), true, u8(63));
                cursor = register_instruction(cursor, u16(0x31), u8(0), true, u8(1), u8(2));
                cursor = register_instruction(cursor, u16(0x29), u8(0), true, u8(1), u8(2));
            }
        }
    } else {
        cursor = divide_value_at(cursor, signed);
    }
    if (result.kind != 2) { cursor = store_division(cursor, result.first, u8(0), scalar); }
    if (result.kind != 1) { cursor = store_division(cursor, division_remainder(result), u8(2), scalar); }
    return cursor - start;
}

u64 atomic_input(u64 at, MoveLocation source, u32 size) on cpu {
    MoveEncoding load = copy_scalar_move(move_gpr(u8(0)), source, size, false, unsafe_address(at));
    return at + load.length;
}

u64 atomic_update(u64 at, AtomicOperation operation, bool wide, bool signed) on cpu {
    u16 opcode = u16(0x39);
    if (operation == AtomicOperation::Add) { opcode = u16(0x01); }
    if (operation == AtomicOperation::Sub) { opcode = u16(0x29); }
    if (operation == AtomicOperation::And) { opcode = u16(0x21); }
    if (operation == AtomicOperation::Or) { opcode = u16(0x09); }
    if (operation == AtomicOperation::Xor) { opcode = u16(0x31); }
    u64 cursor = register_instruction(at, opcode, u8(0), wide, u8(2), u8(1));
    if (operation == AtomicOperation::Min || operation == AtomicOperation::Max) {
        bool minimum = operation == AtomicOperation::Min;
        u8 condition = signed ? (minimum ? u8(0x4f) : u8(0x4c)) : (minimum ? u8(0x47) : u8(0x42));
        cursor = register_instruction(cursor, u16(0x0f) | (u16(condition) << 8), u8(0), wide, u8(1), u8(2));
    }
    return cursor;
}

u64 atomic_split_at(u64 at, AtomicSequence input) on cpu {
    AtomicOperation operation = input.operation;
    if (operation == AtomicOperation::Load) {
        return load_split_words(at, input.low, input.high);
    }
    u64 cursor = atomic_input(at, input.first, 8);
    if (operation == AtomicOperation::Store) {
        return store_split_words(cursor, input.low, input.high, u8(0));
    }
    cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(0), u8(2));
    cursor = load_split_words(cursor, input.low, input.high);
    if (operation == AtomicOperation::Exchange) {
        return store_split_words(cursor, input.low, input.high, u8(2));
    }
    if (operation == AtomicOperation::CompareExchange) {
        cursor = register_instruction(cursor, u16(0x39), u8(0), true, u8(2), u8(0));
        u64 different = condition_field(cursor, u8(0x85));
        cursor = register_instruction(different + 4u64, u16(0x89), u8(0), true, u8(0), u8(1));
        cursor = atomic_input(cursor, input.second, 8);
        cursor = store_split_words(cursor, input.low, input.high, u8(0));
        cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(1), u8(0));
        patch_relative(unsafe_address(different), different - at, cursor - at);
        return cursor;
    }
    cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(0), u8(1));
    cursor = atomic_update(cursor, operation, true, input.scalar.kind == ScalarKind::Signed);
    return store_split_words(cursor, input.low, input.high, u8(1));
}

u64 atomic_contiguous_at(u64 at, AtomicSequence input) on cpu {
    AtomicOperation operation = input.operation;
    u32 size = input.scalar.width / 8;
    bool wide = size == 8;
    bool shared = input.storage == AtomicStorage::Shared;
    u8 lock = shared ? u8(0xf0) : u8(0);
    if (operation == AtomicOperation::Load) {
        return encode_operand_instruction(at, u16(0x8b), u8(0), wide, u8(0), input.low);
    }
    if (operation == AtomicOperation::CompareExchange) {
        u64 cursor = atomic_input(at, input.second, size);
        cursor = register_instruction(cursor, u16(0x89), u8(0), wide, u8(0), u8(2));
        cursor = atomic_input(cursor, input.first, size);
        return encode_operand_instruction(cursor, u16(0xb10f), lock, wide, u8(2), input.low);
    }
    u64 cursor = atomic_input(at, input.first, size);
    if (operation == AtomicOperation::Store) {
        return encode_operand_instruction(cursor, u16(0x89), u8(0), wide, u8(0), input.low);
    }
    if (operation == AtomicOperation::Add || operation == AtomicOperation::Sub) {
        if (operation == AtomicOperation::Sub) {
            cursor = register_instruction(cursor, u16(0xf7), u8(0), wide, u8(3), u8(0));
        }
        return encode_operand_instruction(cursor, u16(0xc10f), lock, wide, u8(0), input.low);
    }
    if (operation == AtomicOperation::Exchange && shared) {
        // Memory XCHG is implicitly locked.
        return encode_operand_instruction(cursor, u16(0x87), u8(0), wide, u8(0), input.low);
    }
    cursor = register_instruction(cursor, u16(0x89), u8(0), wide, u8(0), u8(2));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), wide, u8(0), input.low);
    if (operation == AtomicOperation::Exchange) {
        return encode_operand_instruction(cursor, u16(0x89), u8(0), wide, u8(2), input.low);
    }
    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x89), u8(0), wide, u8(0), u8(1));
    cursor = atomic_update(cursor, operation, wide, input.scalar.kind == ScalarKind::Signed);
    if (shared) {
        // CMPXCHG supplies the new observed value in RAX after a failed exchange.
        cursor = encode_operand_instruction(cursor, u16(0xb10f), u8(0xf0), wide, u8(1), input.low);
        u64 again = condition_field(cursor, u8(0x85));
        patch_relative(unsafe_address(again), again - at, begin - at);
        return again + 4u64;
    }
    return encode_operand_instruction(cursor, u16(0x89), u8(0), wide, u8(1), input.low);
}

AppendBranch reserve_append(u32 counter_slot, u32 counter_word,
    u32 capacity_slot, u32 target_slot, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = buffer_field_at(start, counter_slot, u16(0x8b), u8(15));
    MoveLocation counter = MoveLocation(u64(counter_word), MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    MoveLocation capacity = MoveLocation(u64(capacity_slot), MOVE_MEMORY, u8(13), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(1), capacity);
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(0), counter);
    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(1), u8(0));
    u64 full = condition_field(cursor, u8(0x83));
    MoveLocation successor = MoveLocation(1u64, MOVE_MEMORY, u8(0), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(full + 4u64, u16(0x8d), u8(0), false, u8(2), successor);
    cursor = encode_operand_instruction(cursor, u16(0xb10f), u8(0xf0), false, u8(2), counter);
    u64 again = condition_field(cursor, u8(0x85));
    patch_relative(unsafe_address(again), again - start, begin - start);
    // EAX still holds the successful old count; R15 receives the target base.
    cursor = buffer_field_at(again + 4u64, target_slot, u16(0x8b), u8(15));
    return AppendBranch(cursor - start, full - start);
}

AppendBranch append_result(address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = move_immediate(start, u8(0), 1u64, false);
    u64 done = jump_field(cursor);
    u64 full = done + 4u64;
    cursor = register_instruction(full, u16(0x31), u8(0), false, u8(0), u8(0));
    patch_relative(unsafe_address(done), done - start, cursor - start);
    return AppendBranch(cursor - start, full - start);
}

ScalarValueEncoding value_encoding(BinaryEncoding body, u64 left, bool left_wide,
    u64 right, bool right_wide) on cpu {
    return ScalarValueEncoding(body.length, ScalarLiteral(left, body.left_literal, u32(left_wide)),
        ScalarLiteral(right, body.right_literal, u32(right_wide)), ScalarMathReference(0u64, 0, array<u8,6>(u8(0))));
}

BinaryOperation value_binary_operation(u32 operation) on cpu {
    // The original IR distinguishes integer and floating arithmetic. The same
    // x64 operation uses the actual scalar kind to pick the instruction.
    if (operation < 4) { return BinaryOperation(operation); }
    if (operation < 7) { return BinaryOperation(operation - 4); }
    if (operation < 13) { return BinaryOperation(operation + 3); }
    return BinaryOperation(operation - 9);
}

ScalarValueEncoding emit_scalar_math_value(View value, ScalarValueHost host,
    MoveLocation dst, address output) on cpu {
    usize operand = unsafe_position<usize>(value.first.data);
    MoveLocation left = scalar_position(host.positions, operand);
    u32 size = register_encoding(host.registers, operand).width / 8;
    MoveLocation right = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    if (value.first.count > usize(1)) {
        usize other = unsafe_position<usize>(unsafe_address(address_bits(value.first.data) + u64(value.first.stride)));
        right = scalar_position(host.positions, other);
    }
    return scalar_math(ScalarMathOperation(u32(value.b)), dst, left, right, size, output);
}

u32 division_literal32(View divisor, ScalarEncoding scalar) on cpu {
    // The original IR supplies nonzero scalar-width constant bits, or a register.
    if (divisor.tag != 0) { return 0; }
    u32 bits = u32(divisor.a);
    if (scalar.kind == ScalarKind::Signed) {
        if (scalar.width == 8) { return u32(i32(i8(u8(bits)))); }
        if (scalar.width == 16) { return u32(i32(i16(u16(bits)))); }
    }
    return bits;
}

u64 emit_scalar_integer_division(View value, ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect) {
    View result = host.ir.inspect(value.right);
    MoveLocation first = scalar_position(host.positions, result.a);
    MoveLocation second = first;
    if (result.tag == 2) { second = scalar_position(host.positions, result.b); }
    DivisionOutputs outputs = DivisionOutputs(first, second, result.tag + 1);
    MoveLocation numerator = scalar_position(host.positions, value.a);
    ScalarEncoding scalar = register_encoding(host.registers, value.a);
    View divisor = host.ir.inspect(value.left);
    if (scalar.width != 64) {
        u32 constant = division_literal32(divisor, scalar);
        if (constant != 0) {
            return divide_constant32(outputs, numerator, constant, scalar, output);
        }
    } else if (divisor.tag == 0) {
        MoveLocation literal = MoveLocation(u64(divisor.a), MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        return divide_value(outputs, numerator, literal, scalar, scalar, output);
    }

    MoveLocation right = scalar_position(host.positions, divisor.a);
    return divide_value(outputs, numerator, right, scalar, register_encoding(host.registers, divisor.a), output);
}

ScalarValueEncoding emit_scalar_value(View value,
    ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect) {
    if (value.tag == OP_INTEGER_DIVIDE) {
        u64 length = emit_scalar_integer_division(value, host, output);
        return value_encoding(BinaryEncoding(length, 0u64, 0u64), 0u64, false, 0u64, false);
    }
    MoveLocation dst = scalar_position(host.positions, value.a);
    if (value.tag == OP_MATH) {
        return emit_scalar_math_value(value, host, dst, output);
    }
    bool comparison = value.tag == OP_BINARY && value.left.kind == N_COMPARISON;
    usize scalar_reg = comparison ? value.b : value.a;
    ScalarEncoding scalar = register_encoding(host.registers, scalar_reg);
    MoveLocation first = scalar_position(host.positions, value.b);
    if (value.tag == OP_UNARY) {
        MoveEncoding emitted = value_unary(dst, first, scalar, ValueUnaryOperation(u32(value.c)), output);
        BinaryEncoding body = BinaryEncoding(emitted.length, emitted.literal_field, 0u64);
        return value_encoding(body, first.value, false, 0u64, false);
    }
    if (value.tag == OP_CAST) {
        ScalarEncoding from = register_encoding(host.registers, value.b);
        BinaryEncoding emitted = value_cast(dst, first, from, scalar, output);
        return value_encoding(emitted, first.value, from.width == 64, 0x5f000000u64, false);
    }
    MoveLocation second = scalar_position(host.positions, value.c);
    if (value.tag == OP_BINARY) {
        BinaryOperation operation = value_binary_operation(host.ir.inspect(value.right).tag);
        if (comparison) {
            BinaryEncoding emitted = scalar_compare(dst, first, second, scalar.width / 8,
                scalar.kind == ScalarKind::Signed, scalar.kind == ScalarKind::Float, operation, output);
            return value_encoding(emitted, first.value, false, second.value, scalar.width == 64);
        }
        ScalarEncoding count = register_encoding(host.registers, value.c);
        BinaryEncoding emitted = scalar_binary(dst, first, second, scalar.width / 8,
            scalar.kind == ScalarKind::Signed, scalar.kind == ScalarKind::Float, count.width / 8,
            count.kind == ScalarKind::Signed, operation, output);
        return value_encoding(emitted, first.value, false, second.value, scalar.width == 64);
    }
    MoveLocation right = scalar_position(host.positions, value.d);
    BinaryEncoding emitted = value_select(dst, first, second, right, scalar.width / 8,
        scalar.kind == ScalarKind::Signed, output);
    return value_encoding(emitted, second.value, false, right.value, scalar.width == 64);
}
