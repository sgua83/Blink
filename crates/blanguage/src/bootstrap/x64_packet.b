module bootstrap.x64_packet;
import bootstrap.ir_dataflow;
import bootstrap.x64_scalar;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address bytes) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address target, address source, usize bytes) on cpu from "KERNEL32.dll";

u64 packet_instruction(u64 at, u8 prefix, u8 opcode, u8 dst, u8 src) on cpu {
    return register_instruction(at, u16(0x0f) | (u16(opcode) << 8), prefix, false, dst, src);
}

u64 packet_shuffle_at(u64 at, u8 dst, u8 src, u8 pattern) on cpu {
    u64 cursor = packet_instruction(at, u8(0x66), u8(0x70), dst, src);
    put_byte(cursor, pattern);
    return cursor + 1u64;
}

u64 packet_constant_at(u64 at, u8 dst, u32 bits) on cpu {
    if (bits == 0) { return packet_instruction(at, u8(0x66), u8(0xef), dst, dst); }
    if (bits == 0xffffffff) { return packet_instruction(at, u8(0x66), u8(0x76), dst, dst); }
    u64 cursor = move_immediate(at, u8(0), u64(bits), false);
    cursor = packet_instruction(cursor, u8(0x66), u8(0x6e), dst, u8(0));
    return packet_shuffle_at(cursor, dst, dst, u8(0));
}

u64 packet_load_at(u64 at, MoveLocation src, u8 dst) on cpu {
    if (src.kind == MOVE_XMM && src.base == dst) { return at; }
    return encode_operand_instruction(at, u16(0x280f), u8(0), false, dst, src);
}

u64 packet_store_at(u64 at, MoveLocation dst, u8 src) on cpu {
    if (dst.kind == MOVE_XMM) {
        if (dst.base == src) { return at; }
        return packet_instruction(at, u8(0), u8(0x28), dst.base, src);
    }
    return encode_operand_instruction(at, u16(0x290f), u8(0), false, src, dst);
}

u8 packet_destination(MoveLocation dst) on cpu {
    if (dst.kind == MOVE_XMM) { return dst.base; }
    return u8(0);
}

u64 packet_bool_at(u64 at, u8 dst) on cpu {
    u64 cursor = packet_constant_at(at, u8(3), 1);
    return packet_instruction(cursor, u8(0x66), u8(0xdb), dst, u8(3));
}

extern "C" u64 packet_constant(MoveLocation dst, u32 bits, address output) on cpu {
    u64 start = address_bits(output);
    u8 target = packet_destination(dst);
    u64 cursor = packet_constant_at(start, target, bits);
    return packet_store_at(cursor, dst, target) - start;
}

extern "C" u64 packet_index(MoveLocation dst, bool sparse, u32 slots, address output) on cpu {
    u64 start = address_bits(output);
    u8 target = packet_destination(dst);
    u64 cursor = start;
    if (sparse) {
        MoveLocation indices = MoveLocation(u64(slots), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor = packet_load_at(start, indices, target);
    } else {
        // Expand four packed bytes to dwords, then add the broadcast range index.
        cursor = move_immediate(start, u8(0), 0x03020100u64, false);
        cursor = packet_instruction(cursor, u8(0x66), u8(0x6e), target, u8(0));
        cursor = packet_constant_at(cursor, u8(1), 0);
        cursor = packet_instruction(cursor, u8(0x66), u8(0x60), target, u8(1));
        cursor = packet_instruction(cursor, u8(0x66), u8(0x61), target, u8(1));
        cursor = packet_instruction(cursor, u8(0x66), u8(0x6e), u8(1), u8(3));
        cursor = packet_shuffle_at(cursor, u8(1), u8(1), u8(0));
        cursor = packet_instruction(cursor, u8(0x66), u8(0xfe), target, u8(1));
    }
    return packet_store_at(cursor, dst, target) - start;
}

extern "C" u64 packet_copy(MoveLocation dst, MoveLocation src, address output) on cpu {
    u64 start = address_bits(output);
    if (same_move_location(dst, src)) { return 0u64; }
    u8 temporary = u8(0);
    if (dst.kind == MOVE_XMM) { temporary = dst.base; }
    if (src.kind == MOVE_XMM) { temporary = src.base; }
    u64 cursor = packet_load_at(start, src, temporary);
    return packet_store_at(cursor, dst, temporary) - start;
}

u64 packet_from_word_at(u64 at, bool boolean, u8 dst) on cpu {
    if (!boolean) { return at; }
    u64 cursor = packet_constant_at(at, u8(1), 0);
    cursor = packet_instruction(cursor, u8(0x66), u8(0x76), dst, u8(1));
    cursor = packet_constant_at(cursor, u8(1), 1);
    return packet_instruction(cursor, u8(0x66), u8(0xfe), dst, u8(1));
}

extern "C" u64 packet_uniform(MoveLocation dst, u32 offset, bool boolean, address output) on cpu {
    u64 start = address_bits(output);
    u8 target = packet_destination(dst);
    MoveLocation word = MoveLocation(u64(offset), MOVE_MEMORY, u8(13), NO_INDEX, u8(0));
    u64 cursor = encode_operand_instruction(start, u16(0x6e0f), u8(0x66), false, target, word);
    cursor = packet_shuffle_at(cursor, target, target, u8(0));
    cursor = packet_from_word_at(cursor, boolean, target);
    return packet_store_at(cursor, dst, target) - start;
}

u64 packet_shift_immediate_at(u64 at, u8 opcode, u8 operation, u8 xmm, u8 count) on cpu {
    u64 cursor = packet_instruction(at, u8(0x66), opcode, operation, xmm);
    put_byte(cursor, count);
    return cursor + 1u64;
}

u64 packet_product_at(u64 at, bool broadcast, u8 words) on cpu {
    u64 cursor = packet_instruction(at, u8(0), u8(0x28), u8(2), u8(0));
    if (!broadcast) { cursor = packet_instruction(cursor, u8(0), u8(0x28), u8(3), u8(1)); }
    cursor = packet_shift_immediate_at(cursor, u8(0x73), u8(3), u8(2), u8(4));
    if (!broadcast) {
        cursor = packet_shift_immediate_at(cursor, u8(0x73), u8(3), u8(3), u8(4));
    }
    cursor = packet_instruction(cursor, u8(0x66), u8(0xf4), u8(0), u8(1));
    u8 right = u8(3);
    if (broadcast) { right = u8(1); }
    cursor = packet_instruction(cursor, u8(0x66), u8(0xf4), u8(2), right);
    cursor = packet_shuffle_at(cursor, u8(0), u8(0), words);
    cursor = packet_shuffle_at(cursor, u8(2), u8(2), words);
    return packet_instruction(cursor, u8(0x66), u8(0x62), u8(0), u8(2));
}

u64 packet_lane_at(u64 at, MoveLocation src, u8 lane, u8 gpr) on cpu {
    if (src.kind == MOVE_XMM) {
        u8 source = src.base;
        u64 cursor = at;
        if (lane != u8(0)) {
            cursor = packet_shuffle_at(cursor, u8(3), source, lane * u8(0x55));
            source = u8(3);
        }
        return packet_instruction(cursor, u8(0x66), u8(0x7e), source, gpr);
    }
    MoveLocation field = src;
    field.value += u64(lane) * 4u64;
    return encode_operand_instruction(at, u16(0x8b), u8(0), false, gpr, field);
}

u64 packet_division_lane_at(u64 at, u8 accumulator, u8 gpr, u8 lane) on cpu {
    // MOVD already zeros the upper three lanes of the first result.
    if (lane == u8(0)) {
        return packet_instruction(at, u8(0x66), u8(0x6e), accumulator, gpr);
    }
    u64 cursor = packet_instruction(at, u8(0x66), u8(0x6e), u8(2), gpr);
    cursor = packet_shift_immediate_at(cursor, u8(0x73), u8(7), u8(2), lane * u8(4));
    return packet_instruction(cursor, u8(0x66), u8(0xeb), accumulator, u8(2));
}

u64 packet_divide_value(DivisionOutputs result, MoveLocation src,
    MoveLocation divisor, bool signed, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    u8 remainder = result.kind == 3 ? u8(1) : u8(0);
    for (ordinal in 0..4) {
        u8 lane = u8(ordinal);
        cursor = packet_lane_at(cursor, divisor, lane, u8(1));
        cursor = packet_lane_at(cursor, src, lane, u8(0));
        cursor = divide_value_at(cursor, signed);
        if (result.kind != 2) { cursor = packet_division_lane_at(cursor, u8(0), u8(0), lane); }
        if (result.kind != 1) { cursor = packet_division_lane_at(cursor, remainder, u8(2), lane); }
    }
    cursor = packet_store_at(cursor, result.first, u8(0));
    if (result.kind == 3) { cursor = packet_store_at(cursor, result.second, u8(1)); }
    return cursor - start;
}

u64 packet_magnitude_at(u64 at, MoveLocation src, u8 dst, bool signed) on cpu {
    u64 cursor = packet_load_at(at, src, dst);
    if (signed) {
        cursor = packet_instruction(cursor, u8(0), u8(0x28), u8(3), dst);
        cursor = packet_shift_immediate_at(cursor, u8(0x72), u8(4), u8(3), u8(31));
        cursor = packet_instruction(cursor, u8(0x66), u8(0xef), dst, u8(3));
        cursor = packet_instruction(cursor, u8(0x66), u8(0xfa), dst, u8(3));
    }
    return cursor;
}

u64 packet_divide_constant(DivisionOutputs result, MoveLocation src,
    u32 divisor, bool signed, address output) on cpu requires nonzero(divisor) {
    u64 start = address_bits(output);
    DivisionPlan plan = division_plan(divisor, signed);
    u64 cursor = packet_magnitude_at(start, src, u8(0), signed);
    if (plan.mode != DIVISION_SHIFT) {
        cursor = packet_constant_at(cursor, u8(1), plan.magic);
        cursor = packet_product_at(cursor, true, u8(0xdd));
        if (plan.mode == DIVISION_MULTIPLY_ADD) {
            cursor = packet_magnitude_at(cursor, src, u8(1), signed);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xfa), u8(1), u8(0));
            cursor = packet_shift_immediate_at(cursor, u8(0x72), u8(2), u8(1), u8(1));
            cursor = packet_instruction(cursor, u8(0x66), u8(0xfe), u8(0), u8(1));
        }
    }
    if (plan.shift != u8(0)) {
        cursor = packet_shift_immediate_at(cursor, u8(0x72), u8(2), u8(0), plan.shift);
    }
    if (signed) {
        cursor = packet_load_at(cursor, src, u8(1));
        cursor = packet_shift_immediate_at(cursor, u8(0x72), u8(4), u8(1), u8(31));
        if (i32(divisor) < i32(0)) {
            cursor = packet_constant_at(cursor, u8(2), 0xffffffff);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xef), u8(1), u8(2));
        }
        cursor = packet_instruction(cursor, u8(0x66), u8(0xef), u8(0), u8(1));
        cursor = packet_instruction(cursor, u8(0x66), u8(0xfa), u8(0), u8(1));
    }
    if (result.kind != 1) {
        if (result.kind == 3) { cursor = packet_instruction(cursor, u8(0), u8(0x28), u8(3), u8(0)); }
        cursor = packet_constant_at(cursor, u8(1), divisor);
        cursor = packet_product_at(cursor, true, u8(0x88));
        cursor = packet_load_at(cursor, src, u8(1));
        cursor = packet_instruction(cursor, u8(0x66), u8(0xfa), u8(1), u8(0));
        if (result.kind == 3) { cursor = packet_store_at(cursor, result.first, u8(3)); }
        cursor = packet_store_at(cursor, division_remainder(result), u8(1));
    } else {
        cursor = packet_store_at(cursor, result.first, u8(0));
    }
    return cursor - start;
}

u64 packet_compare_at(u64 at, MoveLocation dst, MoveLocation left, MoveLocation right,
    ScalarEncoding scalar, BinaryOperation operation) on cpu {
    bool floating = scalar.kind == ScalarKind::Float;
    bool swap = floating && (operation == BinaryOperation::Greater || operation == BinaryOperation::GreaterEqual)
        || !floating && (operation == BinaryOperation::Less || operation == BinaryOperation::GreaterEqual);
    MoveLocation a = left; MoveLocation b = right;
    if (swap) { a = right; b = left; }
    bool equality = operation == BinaryOperation::Equal || operation == BinaryOperation::NotEqual;
    bool bias = !equality && (scalar.kind == ScalarKind::Unsigned || scalar.kind == ScalarKind::Boolean);
    u8 target = binary_target(dst, a, b, MOVE_XMM);
    if (bias && dst.kind == MOVE_XMM) { target = dst.base; }
    u64 cursor = at;
    if (bias) { cursor = packet_load_at(cursor, b, u8(1)); }
    cursor = packet_load_at(cursor, a, target);
    if (floating) {
        cursor = encode_operand_instruction(cursor, u16(0xc20f), u8(0), false, target, b);
        u8 predicate = u8(0);
        if (operation == BinaryOperation::NotEqual) { predicate = u8(4); }
        if (operation == BinaryOperation::Less || operation == BinaryOperation::Greater) { predicate = u8(1); }
        if (operation == BinaryOperation::LessEqual || operation == BinaryOperation::GreaterEqual) { predicate = u8(2); }
        put_byte(cursor, predicate); cursor += 1u64;
    } else {
        MoveLocation source = b;
        if (bias) {
            cursor = packet_constant_at(cursor, u8(2), 0x80000000);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xef), target, u8(2));
            cursor = packet_instruction(cursor, u8(0x66), u8(0xef), u8(1), u8(2));
            source = packet_register(u8(1));
        }
        u8 opcode = u8(0x66);
        if (equality) { opcode = u8(0x76); }
        cursor = encode_operand_instruction(cursor, u16(0x0f) | (u16(opcode) << 8), u8(0x66), false, target, source);
        if (operation == BinaryOperation::NotEqual || operation == BinaryOperation::LessEqual || operation == BinaryOperation::GreaterEqual) {
            cursor = packet_constant_at(cursor, u8(2), 0xffffffff);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xef), target, u8(2));
        }
    }
    cursor = packet_bool_at(cursor, target);
    return packet_store_at(cursor, dst, target);
}

extern "C" u64 packet_binary(MoveLocation dst, MoveLocation left, MoveLocation right,
    ScalarEncoding scalar, BinaryOperation operation, bool uniform_count, address output) on cpu {
    u64 start = address_bits(output);
    if (u32(operation) >= u32(BinaryOperation::Equal)) {
        return packet_compare_at(start, dst, left, right, scalar, operation) - start;
    }
    u64 cursor = start;
    bool shift = operation == BinaryOperation::ShiftLeft || operation == BinaryOperation::ShiftRight || operation == BinaryOperation::ShiftRightSigned;
    if (shift) {
        if (uniform_count) {
            u8 target = packet_destination(dst);
            cursor = packet_load_at(cursor, right, u8(1));
            cursor = packet_instruction(cursor, u8(0x66), u8(0x7e), u8(1), u8(0));
            put_byte(cursor, u8(0x83)); put_byte(cursor + 1u64, u8(0xe0)); put_byte(cursor + 2u64, u8(0x1f)); cursor += 3u64;
            cursor = packet_instruction(cursor, u8(0x66), u8(0x6e), u8(1), u8(0));
            cursor = packet_load_at(cursor, left, target);
            u8 opcode = u8(0xd2);
            if (operation == BinaryOperation::ShiftLeft) { opcode = u8(0xf2); }
            if (operation == BinaryOperation::ShiftRightSigned) { opcode = u8(0xe2); }
            cursor = packet_instruction(cursor, u8(0x66), opcode, target, u8(1));
            return packet_store_at(cursor, dst, target) - start;
        }
        cursor = packet_constant_at(cursor, u8(0), 0);
        u8 kind = u8(5);
        if (operation == BinaryOperation::ShiftLeft) { kind = u8(4); }
        if (operation == BinaryOperation::ShiftRightSigned) { kind = u8(7); }
        for (lane in 0..4) {
            cursor = packet_lane_at(cursor, right, u8(lane), u8(1));
            cursor = packet_lane_at(cursor, left, u8(lane), u8(0));
            put_byte(cursor, u8(0xd3)); put_byte(cursor + 1u64, u8(0xc0) | (kind << u8(3))); cursor += 2u64;
            cursor = packet_instruction(cursor, u8(0x66), u8(0x6e), u8(1), u8(0));
            if (lane != 0) {
                cursor = packet_instruction(cursor, u8(0x66), u8(0x73), u8(7), u8(1));
                put_byte(cursor, u8(lane * 4)); cursor += 1u64;
            }
            cursor = packet_instruction(cursor, u8(0x66), u8(0xeb), u8(0), u8(1));
        }
        return packet_store_at(cursor, dst, u8(0)) - start;
    }
    bool floating = scalar.kind == ScalarKind::Float;
    if (operation == BinaryOperation::Multiply && !floating) {
        cursor = packet_load_at(cursor, left, u8(0));
        cursor = packet_load_at(cursor, right, u8(1));
        cursor = packet_product_at(cursor, false, u8(0x88));
        return packet_store_at(cursor, dst, u8(0)) - start;
    }
    u8 target = binary_target(dst, left, right, MOVE_XMM);
    cursor = packet_load_at(cursor, left, target);
    u8 prefix = u8(0x66); u8 opcode = u8(0xfe);
    if (operation == BinaryOperation::And) { opcode = u8(0xdb); }
    else if (operation == BinaryOperation::Or) { opcode = u8(0xeb); }
    else if (operation == BinaryOperation::Xor) { opcode = u8(0xef); }
    else if (floating) {
        prefix = u8(0); opcode = u8(0x58);
        if (operation == BinaryOperation::Subtract) { opcode = u8(0x5c); }
        if (operation == BinaryOperation::Multiply) { opcode = u8(0x59); }
        if (operation == BinaryOperation::Divide) { opcode = u8(0x5e); }
    } else if (operation == BinaryOperation::Subtract) { opcode = u8(0xfa); }
    cursor = encode_operand_instruction(cursor, u16(0x0f) | (u16(opcode) << 8), prefix, false, target, right);
    return packet_store_at(cursor, dst, target) - start;
}

extern "C" u64 packet_unary(MoveLocation dst, MoveLocation src, ValueUnaryOperation operation, address output) on cpu {
    u64 start = address_bits(output); u64 cursor = start; u8 target = packet_destination(dst);
    if (operation == ValueUnaryOperation::SignedNegate || operation == ValueUnaryOperation::UnsignedNegate) {
        cursor = packet_load_at(cursor, src, u8(1));
        cursor = packet_constant_at(cursor, target, 0);
        cursor = packet_instruction(cursor, u8(0x66), u8(0xfa), target, u8(1));
    } else {
        cursor = packet_load_at(cursor, src, target);
        if (operation != ValueUnaryOperation::Bitcast) {
            u32 bits = 0xffffffff;
            if (operation == ValueUnaryOperation::FloatNegate) { bits = 0x80000000; }
            if (operation == ValueUnaryOperation::LogicalNot) { bits = 1; }
            cursor = packet_constant_at(cursor, u8(1), bits);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xef), target, u8(1));
        }
    }
    return packet_store_at(cursor, dst, target) - start;
}

extern "C" u64 packet_cast(MoveLocation dst, MoveLocation src, ScalarEncoding from,
    ScalarEncoding into, address output) on cpu {
    u64 start = address_bits(output); u64 cursor = start; u8 target = packet_destination(dst);
    bool floating = from.kind == ScalarKind::Float;
    if (into.kind == ScalarKind::Float && (from.kind == ScalarKind::Signed || from.kind == ScalarKind::Boolean)
        || floating && into.kind == ScalarKind::Signed) {
        u8 prefix = u8(0);
        if (floating) { prefix = u8(0xf3); }
        cursor = encode_operand_instruction(cursor, u16(0x5b0f), prefix, false, target, src);
    } else {
        cursor = packet_load_at(cursor, src, target);
        if (into.kind == ScalarKind::Boolean) {
            cursor = packet_constant_at(cursor, u8(1), 0);
            if (floating) {
                cursor = packet_instruction(cursor, u8(0), u8(0xc2), target, u8(1));
                put_byte(cursor, u8(4)); cursor += 1u64;
            } else {
                cursor = packet_instruction(cursor, u8(0x66), u8(0x76), target, u8(1));
                cursor = packet_constant_at(cursor, u8(1), 0xffffffff);
                cursor = packet_instruction(cursor, u8(0x66), u8(0xef), target, u8(1));
            }
            cursor = packet_bool_at(cursor, target);
        } else if (into.kind == ScalarKind::Float) {
            cursor = packet_instruction(cursor, u8(0), u8(0x28), u8(1), target);
            cursor = packet_constant_at(cursor, u8(2), 0xffff);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xdb), target, u8(2));
            cursor = packet_instruction(cursor, u8(0x66), u8(0x72), u8(2), u8(1));
            put_byte(cursor, u8(16)); cursor += 1u64;
            cursor = packet_instruction(cursor, u8(0), u8(0x5b), target, target);
            cursor = packet_instruction(cursor, u8(0), u8(0x5b), u8(1), u8(1));
            cursor = packet_constant_at(cursor, u8(2), 0x47800000);
            cursor = packet_instruction(cursor, u8(0), u8(0x59), u8(1), u8(2));
            cursor = packet_instruction(cursor, u8(0), u8(0x58), target, u8(1));
        } else {
            cursor = packet_constant_at(cursor, u8(1), 0x4f000000);
            cursor = packet_instruction(cursor, u8(0), u8(0x28), u8(3), u8(1));
            cursor = packet_instruction(cursor, u8(0), u8(0xc2), u8(1), target);
            put_byte(cursor, u8(2)); cursor += 1u64;
            cursor = packet_instruction(cursor, u8(0x66), u8(0xdb), u8(3), u8(1));
            cursor = packet_instruction(cursor, u8(0), u8(0x5c), target, u8(3));
            cursor = packet_instruction(cursor, u8(0xf3), u8(0x5b), target, target);
            cursor = packet_constant_at(cursor, u8(2), 0x80000000);
            cursor = packet_instruction(cursor, u8(0x66), u8(0xdb), u8(1), u8(2));
            cursor = packet_instruction(cursor, u8(0x66), u8(0xef), target, u8(1));
        }
    }
    return packet_store_at(cursor, dst, target) - start;
}

extern "C" u64 packet_math(MoveLocation dst, MoveLocation left, MoveLocation right,
    PacketMathOperation operation, address output) on cpu {
    u64 start = address_bits(output); u64 cursor = start; u8 target = packet_destination(dst);
    if (operation == PacketMathOperation::Sqrt) {
        cursor = encode_operand_instruction(cursor, u16(0x510f), u8(0), false, target, left);
    } else if (operation == PacketMathOperation::Abs) {
        cursor = packet_load_at(cursor, left, target);
        cursor = packet_constant_at(cursor, u8(1), 0x7fffffff);
        cursor = packet_instruction(cursor, u8(0x66), u8(0xdb), target, u8(1));
    } else {
        target = binary_target(dst, left, right, MOVE_XMM);
        cursor = packet_load_at(cursor, left, target);
        u16 opcode = u16(0x5d0f);
        if (operation == PacketMathOperation::Max) { opcode = u16(0x5f0f); }
        cursor = encode_operand_instruction(cursor, opcode, u8(0), false, target, right);
    }
    return packet_store_at(cursor, dst, target) - start;
}

extern "C" u64 packet_select(MoveLocation dst, MoveLocation condition, MoveLocation left,
    MoveLocation right, address output) on cpu {
    u64 start = address_bits(output); u8 target = packet_destination(dst);
    u64 cursor = packet_load_at(start, right, u8(1));
    MoveLocation source = left;
    if (left.kind == MOVE_XMM && left.base == target) {
        cursor = packet_load_at(cursor, left, u8(2)); source = packet_register(u8(2));
    }
    cursor = packet_load_at(cursor, condition, target);
    cursor = packet_constant_at(cursor, u8(3), 0);
    cursor = packet_instruction(cursor, u8(0x66), u8(0x76), target, u8(3));
    cursor = packet_instruction(cursor, u8(0x66), u8(0xdb), u8(1), target);
    cursor = encode_operand_instruction(cursor, u16(0xdf0f), u8(0x66), false, target, source);
    cursor = packet_instruction(cursor, u8(0x66), u8(0xeb), target, u8(1));
    return packet_store_at(cursor, dst, target) - start;
}

struct PacketMemory {
    MoveLocation index;
    u32 data_offset; u32 stride_offset; u32 frame_offset; u32 offset;
    PacketAddress mode;
};

struct PacketView {
    MoveLocation index; MoveLocation base_low; MoveLocation base_high;
    MoveLocation stride_low; MoveLocation stride_high;
    u64 stride; u32 offset; bool dynamic_stride; PacketViewAddress mode;
};

MoveLocation packet_location(ColorPositions positions, usize slot) on cpu {
    ColorPlace place = color_place_at(positions, slot);
    if (place.kind == ColorPlaceKind::Xmm) { return packet_register(u8(place.value)); }
    return resource_stack(u64(u32(place.value)));
}

u64 emit_packet_step(View value, PacketPlanDecision decision, PacketOperands packet,
    ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect) {
    ColorPositions positions = packet.positions;
    PacketLayout layout = packet.layout;
    PacketPlanOperation operation = decision.operation;
    if (operation == PacketPlanOperation::Divide) {
        View result = host.ir.inspect(value.right);
        MoveLocation first = packet_location(positions, result.a);
        MoveLocation second = result.tag == 2 ? packet_location(positions, result.b) : first;
        DivisionOutputs outputs = DivisionOutputs(first, second, result.tag + 1);
        MoveLocation numerator = packet_location(positions, value.a);
        ScalarEncoding scalar = register_encoding(host.registers, value.a);
        bool signed = scalar.kind == ScalarKind::Signed;
        View divisor = host.ir.inspect(value.left);
        u32 constant = division_literal32(divisor, scalar);
        if (constant != 0) { return packet_divide_constant(outputs, numerator, constant, signed, output); }
        return packet_divide_value(outputs, numerator, packet_location(positions, divisor.a), signed, output);
    }
    if (operation == PacketPlanOperation::LocalStore) {
        return packet_copy(packet_location(positions, positions.registers + value.a), packet_location(positions, value.b), output);
    }
    if (operation == PacketPlanOperation::Store) {
        u32 data = u32(value.a) * layout.buffer_bytes;
        MoveLocation unused = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        PacketMemory memory = PacketMemory(unused, data, data + layout.stride_field, layout.slots, u32(value.c), decision.dataset);
        return packet_write(packet_location(positions, value.d), memory, output);
    }
    MoveLocation target = packet_location(positions, value.a);
    if (operation == PacketPlanOperation::Constant) {
        return packet_constant(target, u32(value.b), output);
    }
    if (operation == PacketPlanOperation::Index) {
        return packet_index(target, layout.sparse != 0, layout.slots, output);
    }
    if (operation == PacketPlanOperation::Uniform) {
        return packet_uniform(target, u32(value.b), register_encoding(host.registers, value.a).kind == ScalarKind::Boolean, output);
    }
    if (operation == PacketPlanOperation::LocalLoad) {
        return packet_copy(target, packet_location(positions, positions.registers + value.b), output);
    }
    if (operation == PacketPlanOperation::ViewLoad) {
        View stride = host.ir.inspect(value.left);
        MoveLocation unused = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        PacketView input = PacketView(packet_location(positions, value.b),
            packet_location(positions, indexed_pair_word(value.first, 0u64)),
            packet_location(positions, indexed_pair_word(value.first, 1u64)),
            unused, unused, u64(stride.a), u32(value.c), stride.tag != 0, decision.view);
        if (input.dynamic_stride) {
            input.stride_low = packet_location(positions, indexed_pair_word(stride.first, 0u64));
            input.stride_high = packet_location(positions, indexed_pair_word(stride.first, 1u64));
        }
        return packet_view(target, input, register_encoding(host.registers, value.a).kind == ScalarKind::Boolean, output);
    }
    if (operation == PacketPlanOperation::Load) {
        MoveLocation index = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        if (decision.dataset == PacketAddress::Uniform || decision.dataset == PacketAddress::Gather) {
            index = packet_location(positions, value.c);
        }
        u32 data = u32(value.b) * layout.buffer_bytes;
        PacketMemory memory = PacketMemory(index, data, data + layout.stride_field, layout.slots, u32(value.d), decision.dataset);
        return packet_read(target, memory, register_encoding(host.registers, value.a).kind == ScalarKind::Boolean, output);
    }
    if (operation == PacketPlanOperation::Math) {
        MoveLocation first = packet_location(positions, indexed_pair_word(value.first, 0u64));
        MoveLocation last = packet_location(positions, indexed_pair_word(value.first, value.first.count - 1u64));
        return packet_math(target, first, last, decision.math, output);
    }
    MoveLocation first = packet_location(positions, value.b);
    if (operation == PacketPlanOperation::Copy) {
        return packet_copy(target, first, output);
    }
    if (operation == PacketPlanOperation::Unary) {
        return packet_unary(target, first, ValueUnaryOperation(u32(value.c)), output);
    }
    if (operation == PacketPlanOperation::Cast) {
        return packet_cast(target, first, register_encoding(host.registers, value.b), register_encoding(host.registers, value.a), output);
    }
    MoveLocation second = packet_location(positions, value.c);
    if (operation == PacketPlanOperation::Binary) {
        BinaryOperation binary = value_binary_operation(host.ir.inspect(value.right).tag);
        return packet_binary(target, first, second, register_encoding(host.registers, value.b), binary, decision.uniform_count != 0, output);
    }
    return packet_select(target, first, second, packet_location(positions, value.d), output);
}

// The allocation chooses scalar or packet input; both use the same stride arithmetic.
u64 address_word_at(u64 at, MoveLocation src, bool packet, u8 lane, u8 gpr) on cpu {
    if (packet) { return packet_lane_at(at, src, lane, gpr); }
    return at + copy_scalar_move(move_gpr(gpr), src, 4, false, unsafe_address(at)).length;
}

AddressEncoding view_memory_at(u8 base, MoveLocation index, u64 stride, u32 offset,
    bool packet, u8 lane, address output) on cpu {
    u64 start = address_bits(output);
    if (stride <= 0xffffffffu64) {
        if (!packet) { return value_memory(base, index, u32(stride), offset, output); }
        u64 cursor = packet_lane_at(start, index, lane, u8(0));
        AddressEncoding result = scaled_memory(base, u8(0), u32(stride), offset, unsafe_address(cursor));
        result.length += cursor - start;
        return result;
    }
    u64 cursor = start + copy_scalar_move(move_gpr(u8(1)), MoveLocation(stride, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0)), 8, false, output).length;
    cursor = address_word_at(cursor, index, packet, lane, u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(1));
    return AddressEncoding(cursor - start, offset, base, u8(0), u8(0));
}

u64 address_pair_at(u64 at, MoveLocation low, MoveLocation high, bool packet, u8 lane, u8 target) on cpu {
    u64 cursor = address_word_at(at, high, packet, lane, target);
    cursor = register_instruction(cursor, u16(0xc1), u8(0), true, u8(4), target);
    put_byte(cursor, u8(32));
    cursor = address_word_at(cursor + 1u64, low, packet, lane, u8(0));
    return register_instruction(cursor, u16(0x09), u8(0), true, u8(0), target);
}

AddressEncoding view_memory_dynamic_at(u8 base, MoveLocation index, MoveLocation low,
    MoveLocation high, u32 offset, bool packet, u8 lane, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = address_pair_at(start, low, high, packet, lane, u8(1));
    cursor = address_word_at(cursor, index, packet, lane, u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(1));
    return AddressEncoding(cursor - start, offset, base, u8(0), u8(0));
}

AddressEncoding view_element_memory(ViewElement source, u32 offset, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = address_pair_at(start, source.low, source.high, false, u8(0), u8(15));
    address memory_output = unsafe_address(cursor);
    AddressEncoding memory;
    if (source.dynamic != 0) {
        memory = view_memory_dynamic_at(u8(15), source.index, source.stride_low, source.stride_high,
            offset, false, u8(0), memory_output);
    } else {
        memory = view_memory_at(u8(15), source.index, source.stride, offset, false, u8(0), memory_output);
    }
    memory.length += cursor - start;
    return memory;
}

u64 view_element_base(ViewElement source, address output) on cpu {
    AddressEncoding memory = view_element_memory(source, 0, output);
    u64 start = address_bits(output);
    MoveLocation operand = MoveLocation(u64(memory.offset), MOVE_MEMORY, memory.base, memory.index, memory.shift);
    return memory.length + effective_address(u8(15), operand, unsafe_address(start + memory.length));
}

u64 pointer_element_base(MoveLocation low, MoveLocation high, MoveLocation index,
    ScalarEncoding scalar, u32 stride, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = address_pair_at(start, low, high, false, u8(0), u8(15));
    cursor = load_index_at(cursor, index, scalar);
    return cursor - start + offset_address(stride, unsafe_address(cursor));
}

SparseRangeEncoding sparse_collect(u32 data_offset, u32 stride_offset,
    u32 word, u32 slots, address output) on cpu {
    u64 start = address_bits(output);
    u64 collect = register_instruction(start, u16(0x31), u8(0), false, u8(1), u8(1));
    u64 tail = range_exit_field(collect, false);
    write_word(tail, 0);
    u64 cursor = buffer_selection_at(tail + 4u64, data_offset, stride_offset, word);
    u64 skip = condition_field(cursor, u8(0x84));
    MoveLocation slot = MoveLocation(u64(slots), MOVE_MEMORY, u8(4), u8(1), u8(2));
    cursor = store_bits(skip + 4u64, slot, u8(3), 4);
    cursor = range_step_at(cursor, u8(1), u8(1));
    patch_relative(unsafe_address(skip), skip - start, cursor - start);
    cursor = range_step_at(cursor, u8(3), u8(1));
    cursor = register_instruction(cursor, u16(0x83), u8(0), false, u8(7), u8(1));
    put_byte(cursor, u8(4));
    u64 back = condition_field(cursor + 1u64, u8(0x85));
    patch_relative(unsafe_address(back), back - start, collect - start);
    return SparseRangeEncoding(back + 4u64 - start, tail - start);
}

// Restore the first pending index when the final group was incomplete.
u64 sparse_tail(u32 slots, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = register_instruction(start, u16(0x85), u8(0), false, u8(1), u8(1));
    u64 empty = condition_field(cursor, u8(0x84));
    MoveLocation first = MoveLocation(u64(slots), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    cursor = load_bits(empty + 4u64, u8(3), first, false);
    patch_relative(unsafe_address(empty), empty - start, cursor - start);
    return cursor - start;
}

extern "C" PacketAddress packet_dataset_address(u32 stride, u32 word, bool selected,
    bool writes_binding, bool element, bool uniform) on cpu {
    if (stride > 0x7fffffff) { return PacketAddress::Unsupported; }
    if (!element && writes_binding) { return PacketAddress::Unsupported; }
    bool broadcast = uniform && !writes_binding;
    u64 last = u64(word) * 4u64;
    if (element && !broadcast) { last += u64(stride) * 3u64; }
    if (last > 0x7fffffffu64) { return PacketAddress::Unsupported; }
    if (broadcast) { return PacketAddress::Uniform; }
    if (!element) { return PacketAddress::Gather; }
    if (selected) { return PacketAddress::Selected; }
    if (stride == 4) { return PacketAddress::Contiguous; }
    return PacketAddress::Dense;
}

extern "C" PacketViewAddress packet_view_address(u32 word, bool uniform_base,
    bool uniform_index, bool uniform_stride) on cpu {
    if (u64(word) * 4u64 > 0x7fffffffu64) { return PacketViewAddress::Unsupported; }
    if (!uniform_base) { return PacketViewAddress::Varying; }
    if (uniform_index && uniform_stride) { return PacketViewAddress::Broadcast; }
    return PacketViewAddress::Shared;
}

u64 packet_memory_at(u64 at, PacketMemory memory, u8 lane) on cpu {
    u64 cursor = at;
    if (memory.mode == PacketAddress::Selected) {
        MoveLocation index = MoveLocation(u64(memory.frame_offset + u32(lane) * 4), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(0), index);
    } else if (memory.mode == PacketAddress::Uniform) {
        cursor = packet_lane_at(cursor, memory.index, u8(0), u8(0));
    } else {
        put_byte(cursor, u8(0x89)); put_byte(cursor + 1u64, u8(0xd8)); cursor += 2u64;
        if (lane != u8(0)) {
            cursor = register_instruction(cursor, u16(0x83), u8(0), true, u8(0), u8(0));
            put_byte(cursor, lane); cursor += 1u64;
        }
    }
    cursor = buffer_field_at(cursor, memory.data_offset, u16(0x8b), u8(15));
    return buffer_index_at(cursor, memory.stride_offset, u8(0), NO_INDEX);
}

u64 packet_contiguous_field(u64 at, u32 stride_offset) on cpu {
    u64 cursor = buffer_field_at(at, stride_offset, u16(0x83), u8(7));
    put_byte(cursor, u8(4));
    return condition_field(cursor + 1u64, u8(0x85));
}

u64 packet_combine_at(u64 at, u8 target, bool broadcast) on cpu {
    if (broadcast) { return packet_shuffle_at(at, target, target, u8(0)); }
    u64 cursor = packet_instruction(at, u8(0x66), u8(0x62), target, u8(1));
    cursor = packet_instruction(cursor, u8(0x66), u8(0x62), u8(2), u8(3));
    return packet_instruction(cursor, u8(0x66), u8(0x6c), target, u8(2));
}

u64 packet_dataset_gather_at(u64 at, MoveLocation dst, PacketMemory memory, bool boolean) on cpu {
    u64 cursor = buffer_field_at(at, memory.data_offset, u16(0x8b), u8(15));
    MoveLocation operand = buffer_element_operand(memory.offset);
    for (ordinal in 0..4) {
        u8 lane = u8(ordinal);
        cursor = packet_lane_at(cursor, memory.index, lane, u8(0));
        cursor = buffer_index_at(cursor, memory.stride_offset, u8(0), NO_INDEX);
        cursor = encode_operand_instruction(cursor, u16(0x6e0f), u8(0x66), false, lane, operand);
    }
    cursor = packet_combine_at(cursor, u8(0), false);
    cursor = packet_from_word_at(cursor, boolean, u8(0));
    return packet_store_at(cursor, dst, u8(0));
}

u64 packet_read(MoveLocation dst, PacketMemory memory, bool boolean, address output) on cpu {
    u64 start = address_bits(output); u64 cursor = start; u64 done = 0u64;
    if (memory.mode == PacketAddress::Gather) {
        return packet_dataset_gather_at(start, dst, memory, boolean) - start;
    }
    u8 target = packet_destination(dst);
    MoveLocation operand = buffer_element_operand(memory.offset);
    if (memory.mode == PacketAddress::Contiguous) {
        u64 strided = packet_contiguous_field(cursor, memory.stride_offset);
        cursor = packet_memory_at(strided + 4u64, memory, u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x100f), u8(0), false, target, operand);
        done = jump_field(cursor); cursor = done + 4u64;
        patch_relative(unsafe_address(strided), strided, cursor);
    }
    bool broadcast = memory.mode == PacketAddress::Uniform;
    u8 count = u8(4); if (broadcast) { count = u8(1); }
    for (ordinal in 0..u32(count)) {
        u8 lane = u8(ordinal);
        cursor = packet_memory_at(cursor, memory, lane);
        u8 to = lane; if (lane == u8(0)) { to = target; }
        cursor = encode_operand_instruction(cursor, u16(0x6e0f), u8(0x66), false, to, operand);
    }
    cursor = packet_combine_at(cursor, target, broadcast);
    if (done != 0u64) { patch_relative(unsafe_address(done), done, cursor); }
    cursor = packet_from_word_at(cursor, boolean, target);
    return packet_store_at(cursor, dst, target) - start;
}

u64 packet_write(MoveLocation src, PacketMemory memory, address output) on cpu {
    u64 start = address_bits(output); u64 cursor = start; u64 done = 0u64;
    u8 source = u8(1);
    if (src.kind == MOVE_XMM) { source = src.base; }
    else { cursor = packet_load_at(cursor, src, source); }
    MoveLocation operand = buffer_element_operand(memory.offset);
    if (memory.mode == PacketAddress::Contiguous) {
        u64 strided = packet_contiguous_field(cursor, memory.stride_offset);
        cursor = packet_memory_at(strided + 4u64, memory, u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x110f), u8(0), false, source, operand);
        done = jump_field(cursor); cursor = done + 4u64;
        patch_relative(unsafe_address(strided), strided, cursor);
    }
    for (ordinal in 0..4) {
        u8 lane = u8(ordinal);
        cursor = packet_memory_at(cursor, memory, lane);
        u8 from = source;
        if (lane != u8(0)) {
            cursor = packet_shuffle_at(cursor, u8(0), source, lane * u8(0x55)); from = u8(0);
        }
        cursor = encode_operand_instruction(cursor, u16(0x7e0f), u8(0x66), false, from, operand);
    }
    if (done != 0u64) { patch_relative(unsafe_address(done), done, cursor); }
    return cursor - start;
}

u64 packet_view(MoveLocation dst, PacketView input, bool boolean, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    bool shared = input.mode != PacketViewAddress::Varying;
    bool broadcast = input.mode == PacketViewAddress::Broadcast;
    if (shared) {
        cursor = address_pair_at(cursor, input.base_low, input.base_high, true, u8(0), u8(15));
    }
    u8 count = u8(4);
    if (broadcast) { count = u8(1); }
    for (ordinal in 0..u32(count)) {
        u8 lane = u8(ordinal);
        if (!shared) {
            cursor = address_pair_at(cursor, input.base_low, input.base_high, true, lane, u8(15));
        }
        AddressEncoding memory;
        if (input.dynamic_stride) {
            memory = view_memory_dynamic_at(u8(15), input.index, input.stride_low, input.stride_high,
                input.offset, true, lane, unsafe_address(cursor));
        } else {
            memory = view_memory_at(u8(15), input.index, input.stride, input.offset, true, lane, unsafe_address(cursor));
        }
        cursor += memory.length;
        MoveLocation operand = MoveLocation(u64(memory.offset), MOVE_MEMORY, memory.base, memory.index, memory.shift);
        // Extract all original lanes before the allocated destination is overwritten.
        cursor = encode_operand_instruction(cursor, u16(0x6e0f), u8(0x66), false, lane, operand);
    }
    cursor = packet_combine_at(cursor, u8(0), broadcast);
    cursor = packet_from_word_at(cursor, boolean, u8(0));
    return packet_store_at(cursor, dst, u8(0)) - start;
}

const u32 HEAP_GENERATE_EXCEPTIONS = 4;

const u32 HEAP_ZERO_MEMORY = 8;

PacketPlanState packet_plan_empty() on cpu {
    return PacketPlanState(unsafe_address(0u64), 0u64);
}

PacketPlanFlow packet_plan_no_flow() on cpu {
    PacketPlanState empty=packet_plan_empty();return PacketPlanFlow(empty,empty,empty,empty);
}

u8 packet_plan_byte(address bytes,u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(bytes)+index));
}

void packet_plan_set_byte(address bytes,u64 index,u8 value) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(bytes)+index))=value;
}

PacketPlanState packet_plan_state(u64 count, u32 flags) on cpu {
    // A reachable state may have no slots. Its storage still marks a live path.
    return PacketPlanState(HeapAlloc(GetProcessHeap(), HEAP_GENERATE_EXCEPTIONS | flags, max(count, 1u64)), count);
}

void packet_plan_release(PacketPlanState state) on cpu {
    if (address_bits(state.bytes) != 0u64) { HeapFree(GetProcessHeap(), 0, state.bytes); }
}

void packet_plan_release_flow(PacketPlanFlow flow) on cpu {
    packet_plan_release(flow.next);
    packet_plan_release(flow.breaks);
    packet_plan_release(flow.continues);
    packet_plan_release(flow.exits);
}

PacketPlanState packet_plan_clone(PacketPlanState state) on cpu {
    PacketPlanState result = packet_plan_state(state.count, 0);
    RtlMoveMemory(result.bytes, state.bytes, state.count);
    return result;
}

void packet_plan_intersect(PacketPlanState left,PacketPlanState right) on cpu {
    u64 index=0u64;while(index<left.count){
        packet_plan_set_byte(left.bytes,index,packet_plan_byte(left.bytes,index)&packet_plan_byte(right.bytes,index));index+=1u64;
    }
}

bool packet_plan_update(PacketPlanState fixed, PacketPlanState entry, PacketPlanState back) on cpu {
    bool constrained = address_bits(back.bytes) != 0u64;
    bool changed = false;
    u64 index = 0u64;
    while (index < fixed.count) {
        u8 next = packet_plan_byte(entry.bytes, index);
        if (constrained) { next = next & packet_plan_byte(back.bytes, index); }
        if (next != packet_plan_byte(fixed.bytes, index)) {
            packet_plan_set_byte(fixed.bytes, index, next);
            changed = true;
        }
        index += 1u64;
    }
    return changed;
}

PacketPlanState packet_plan_merge(PacketPlanState target, PacketPlanState other) on cpu {
    if (address_bits(other.bytes) == 0u64) { return target; }
    if (address_bits(target.bytes) == 0u64) { return other; }
    packet_plan_intersect(target, other);
    packet_plan_release(other);
    return target;
}

PacketPlanFlow packet_plan_join(PacketPlanFlow left, PacketPlanFlow right) on cpu {
    return PacketPlanFlow(packet_plan_merge(left.next, right.next), packet_plan_merge(left.breaks, right.breaks),
        packet_plan_merge(left.continues, right.continues), packet_plan_merge(left.exits, right.exits));
}

extern "C" u32 packet_plan_uniform_operand(address bytes,u64 reg) on cpu {
    return packet_plan_byte(bytes,reg)!=u8(0)?1:0;
}

extern "C" u32 packet_plan_mark_operand(address bytes,u64 reg) on cpu {
    packet_plan_set_byte(bytes,reg,packet_plan_byte(bytes,reg)|u8(2));return 1;
}

address packet_span_at(Span code, u64 index) on cpu {
    return unsafe_address(address_bits(code.data) + index * u64(code.stride));
}

bool packet_writes_binding(Span written, usize binding) on cpu {
    usize index = 0u64;
    while (index < written.count) {
        if (unsafe_position<usize>(packet_span_at(written, index)) == binding) { return true; }
        index += 1u64;
    }
    return false;
}

PacketPlanFlow packet_plan_uniform_block(Span code, PacketPlanHeader header,
    PacketPlanState state, address definitions, bool record, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect) {
    PacketPlanFlow flow = packet_plan_no_flow();
    flow.next = state;
    u64 index = 0u64;
    while (index < code.count && address_bits(flow.next.bytes) != 0u64) {
        PacketPlanState current = flow.next;
        View value = host.ir.inspect(Node(packet_span_at(code, index), N_INSTRUCTION));
        index += 1u64;
        PacketPlanFlow step;
        if (value.tag == OP_BRANCH) {
            PacketPlanFlow yes = packet_plan_uniform_block(value.first, header, packet_plan_clone(current), definitions, record, host);
            PacketPlanFlow no = packet_plan_uniform_block(value.second, header, current, definitions, record, host);
            step = packet_plan_join(yes, no);
        } else if (value.tag == OP_LOOP_VALUE) {
            step = packet_plan_loop(value.first, value.second, header, current, definitions, record, host);
        } else if (value.tag == OP_SCOPE) {
            step = packet_plan_uniform_block(value.first, header, current, definitions, record, host);
            step.next = packet_plan_merge(step.next, step.exits);
            step.exits = packet_plan_empty();
        } else if (value.tag == OP_BREAK_VALUE) {
            flow.breaks = packet_plan_merge(flow.breaks, current);
            flow.next = packet_plan_empty();
            break;
        } else if (value.tag == OP_CONTINUE_VALUE) {
            flow.continues = packet_plan_merge(flow.continues, current);
            flow.next = packet_plan_empty();
            break;
        } else if (value.tag == OP_EXIT_VALUE) {
            flow.exits = packet_plan_merge(flow.exits, current);
            flow.next = packet_plan_empty();
            break;
        } else {
            u32 uniform = 0;
            if (value.tag == OP_LOAD) {
                uniform = !packet_writes_binding(host.written, value.b) && packet_plan_byte(current.bytes, value.c) != u8(0) ? 1 : 0;
            } else if (value.tag == OP_LOAD_LOCAL) {
                uniform = u32(packet_plan_byte(current.bytes, header.registers + value.b));
            } else if (value.tag != OP_INDEX_VALUE) {
                uniform = visit_instruction(value, host.ir, current.bytes, c_function(packet_plan_uniform_operand));
            }
            Results outputs = view_results(value, host.ir);
            Word output = next_result(outputs);
            while (output.present != 0) {
                packet_plan_set_byte(current.bytes, output.value, u8(uniform));
                if (record) {
                    u8 previous = packet_plan_byte(definitions, output.value);
                    packet_plan_set_byte(definitions, output.value, previous != u8(1) && uniform != 0 ? u8(2) : u8(1));
                }
                output = next_result(outputs);
            }
            if (value.tag == OP_STORE_LOCAL) {
                packet_plan_set_byte(current.bytes, header.registers + value.a, packet_plan_byte(current.bytes, value.b));
            }
            continue;
        }
        flow.next = step.next;
        flow.breaks = packet_plan_merge(flow.breaks, step.breaks);
        flow.continues = packet_plan_merge(flow.continues, step.continues);
        flow.exits = packet_plan_merge(flow.exits, step.exits);
    }
    return flow;
}

PacketPlanFlow packet_plan_loop(Span condition,Span body,PacketPlanHeader header,
    PacketPlanState entry,address definitions,bool record,PacketPlanHost host) on cpu 
    requires nonzero(host.ir.inspect) {
    PacketPlanState fixed=packet_plan_clone(entry);
    while(true){
        PacketPlanFlow condition_flow=packet_plan_uniform_block(condition,header,packet_plan_clone(fixed),definitions,false,host);
        PacketPlanFlow body_flow=packet_plan_no_flow();
        if(address_bits(condition_flow.next.bytes)!=0u64){
            body_flow=packet_plan_uniform_block(body,header,packet_plan_clone(condition_flow.next),definitions,false,host);
        }
        PacketPlanState back=packet_plan_merge(body_flow.next,body_flow.continues);
        body_flow.next=packet_plan_empty();body_flow.continues=packet_plan_empty();
        bool changed = packet_plan_update(fixed, entry, back);
        packet_plan_release(back);
        if (!changed) {
            if(!record){
                packet_plan_release(fixed);packet_plan_release(entry);
                condition_flow.next=packet_plan_merge(condition_flow.next,body_flow.breaks);body_flow.breaks=packet_plan_empty();
                condition_flow.exits=packet_plan_merge(condition_flow.exits,body_flow.exits);body_flow.exits=packet_plan_empty();
                packet_plan_release_flow(body_flow);return condition_flow;
            }
            packet_plan_release_flow(condition_flow);packet_plan_release_flow(body_flow);break;
        }
        packet_plan_release_flow(condition_flow);
        packet_plan_release_flow(body_flow);
    }
    packet_plan_release(entry);
    PacketPlanFlow condition_flow=packet_plan_uniform_block(condition,header,fixed,definitions,record,host);
    PacketPlanFlow body_flow=packet_plan_no_flow();
    if(address_bits(condition_flow.next.bytes)!=0u64){
        body_flow=packet_plan_uniform_block(body,header,packet_plan_clone(condition_flow.next),definitions,record,host);
    }
    condition_flow.next=packet_plan_merge(condition_flow.next,body_flow.breaks);body_flow.breaks=packet_plan_empty();
    condition_flow.exits=packet_plan_merge(condition_flow.exits,body_flow.exits);body_flow.exits=packet_plan_empty();
    packet_plan_release_flow(body_flow);return condition_flow;
}

void packet_plan_uses(Span code, address uses, Host ir) on cpu requires nonzero(ir.inspect) {
    u64 index = 0u64;
    while (index < code.count) {
        View value = ir.inspect(Node(packet_span_at(code, index), N_INSTRUCTION));
        if (value.tag == OP_INDEX_VALUE) {
            packet_plan_set_byte(uses, value.a, packet_plan_byte(uses, value.a) | u8(1));
        } else if (value.tag == OP_STORE) {
            packet_plan_mark_operand(uses, value.d);
        } else if (value.tag != OP_LOAD) {
            visit_instruction(value, ir, uses, c_function(packet_plan_mark_operand));
        }
        if (value.tag == OP_BRANCH || value.tag == OP_LOOP_VALUE) {
            packet_plan_uses(value.first, uses, ir);
            packet_plan_uses(value.second, uses, ir);
        } else if (value.tag == OP_SCOPE) {
            packet_plan_uses(value.first, uses, ir);
        }
        index += 1u64;
    }
}

struct PacketPlanRecords { address data; usize count; usize capacity; };

usize packet_plan_slot(inout PacketPlanRecords records) on cpu {
    if (records.count == records.capacity) {
        handle heap = GetProcessHeap();
        if (records.capacity == 0u64) {
            records.capacity = 8u64;
            records.data = HeapAlloc(heap, HEAP_GENERATE_EXCEPTIONS, records.capacity * size_of<PacketBodyStep>());
        } else {
            records.capacity *= 2u64;
            records.data = HeapReAlloc(heap, HEAP_GENERATE_EXCEPTIONS, records.data, records.capacity * size_of<PacketBodyStep>());
        }
    }
    usize index = records.count;
    records.count += 1u64;
    return index;
}

bool packet_plan_build(Span code, PacketPlanHeader header, address uniform, address uses,
    inout PacketPlanRecords records, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect) {
    u64 index = 0u64;
    while(index<code.count){
        address instruction = packet_span_at(code, index);
        View value = host.ir.inspect(Node(instruction, N_INSTRUCTION));
        PacketPlanDecision decision=PacketPlanDecision(PacketPlanOperation::Constant,0,PacketAddress::Unsupported,PacketViewAddress::Unsupported,PacketMathOperation::Sqrt);
        bool children = value.tag == OP_BRANCH || value.tag == OP_LOOP_VALUE || value.tag == OP_SCOPE;
        if(value.tag==OP_CONSTANT){decision.operation=PacketPlanOperation::Constant;
        }else if(value.tag==OP_INDEX_VALUE){
            if(packet_plan_byte(uses,value.a)==u8(1)){index+=1u64;continue;}decision.operation=PacketPlanOperation::Index;
        }else if(value.tag==OP_UNIFORM){decision.operation=PacketPlanOperation::Uniform;
        }else if(value.tag==OP_LOAD_LOCAL){decision.operation=PacketPlanOperation::LocalLoad;
        }else if(value.tag==OP_STORE_LOCAL){decision.operation=PacketPlanOperation::LocalStore;
        }else if(value.tag==OP_LOAD){
            decision.operation=PacketPlanOperation::Load;
            u32 stride = unsafe_position<u32>(packet_span_at(host.strides, value.b));
            decision.dataset = packet_dataset_address(stride, u32(value.d), header.selected != 0,
                packet_writes_binding(host.written, value.b), (packet_plan_byte(uses, value.c) & u8(1)) != u8(0),
                packet_plan_byte(uniform, value.c) != u8(0));
            if(decision.dataset==PacketAddress::Unsupported){return false;}
        }else if(value.tag==OP_VIEW_LOAD){
            decision.operation=PacketPlanOperation::ViewLoad;
            bool stride_uniform=operands(value.left,host.ir,uniform,c_function(packet_plan_uniform_operand))!=0;
            decision.view=packet_view_address(u32(value.c),packet_plan_byte(uniform,indexed_pair_word(value.first,0u64))!=u8(0)&&packet_plan_byte(uniform,indexed_pair_word(value.first,1u64))!=u8(0),packet_plan_byte(uniform,value.b)!=u8(0),stride_uniform);
            if(decision.view==PacketViewAddress::Unsupported){return false;}
        }else if(value.tag==OP_STORE){
            decision.operation=PacketPlanOperation::Store;
            u32 stride = unsafe_position<u32>(packet_span_at(host.strides, value.a));
            decision.dataset = packet_dataset_address(stride, u32(value.c), header.selected != 0, true,
                (packet_plan_byte(uses, value.b) & u8(1)) != u8(0), false);
            if(decision.dataset==PacketAddress::Unsupported){return false;}
        }else if(value.tag==OP_UNARY){decision.operation=PacketPlanOperation::Unary;
        }else if(value.tag==OP_BINARY){decision.operation=PacketPlanOperation::Binary;decision.uniform_count=packet_plan_byte(uniform,value.c)!=u8(0)?1:0;
        }else if(value.tag==OP_INTEGER_DIVIDE){decision.operation=PacketPlanOperation::Divide;
        }else if(value.tag==OP_CAST){decision.operation=bit_copy(register_encoding(host.registers, value.b),register_encoding(host.registers, value.a))?PacketPlanOperation::Copy:PacketPlanOperation::Cast;
        }else if(value.tag==OP_MATH){
            decision.operation=PacketPlanOperation::Math;
            if(value.b==9){decision.math=PacketMathOperation::Sqrt;
            }else if(value.b==0){decision.math=PacketMathOperation::Abs;
            }else if(value.b==10){decision.math=PacketMathOperation::Min;
            }else if(value.b==11){decision.math=PacketMathOperation::Max;
            }else{return false;}
        }else if(value.tag==OP_SELECT_VALUE){decision.operation=PacketPlanOperation::Select;
        }else if(children){
            if(value.tag!=OP_SCOPE&&packet_plan_byte(uniform,value.a)==u8(0)){return false;}
            decision.operation=value.tag==OP_BRANCH?PacketPlanOperation::If:(value.tag==OP_LOOP_VALUE?PacketPlanOperation::Loop:PacketPlanOperation::Scope);
        }else if(value.tag==OP_EXIT_VALUE){decision.operation=PacketPlanOperation::Exit;
        }else if(value.tag==OP_BREAK_VALUE){decision.operation=PacketPlanOperation::Break;
        }else if(value.tag==OP_CONTINUE_VALUE){decision.operation=PacketPlanOperation::Continue;
        }else{return false;}
        usize slot = packet_plan_slot(records);
        usize first_count = 0u64;
        usize second_count = 0u64;
        if (children) {
            usize first_start = records.count;
            if (!packet_plan_build(value.first, header, uniform, uses, records, host)) { return false; }
            first_count = records.count - first_start;
            if (value.tag != OP_SCOPE) {
                usize second_start = records.count;
                if (!packet_plan_build(value.second, header, uniform, uses, records, host)) { return false; }
                second_count = records.count - second_start;
            }
        }
        address destination = unsafe_address(address_bits(records.data) + slot * size_of<PacketBodyStep>());
        unsafe_position<PacketBodyStep>(destination) = PacketBodyStep(instruction, first_count, second_count, decision);
        index += 1u64;
    }
    return true;
}

extern "C" void packet_plan_drop(Span plan) on cpu {
    if (address_bits(plan.data) != 0u64) { HeapFree(GetProcessHeap(), 0, plan.data); }
}

bool packet_plan(Span code, PacketPlanHeader header, address output, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect) {
    PacketPlanState definitions = packet_plan_state(header.registers, HEAP_ZERO_MEMORY);
    PacketPlanState state = packet_plan_state(header.slots, HEAP_ZERO_MEMORY);
    PacketPlanFlow flow = packet_plan_uniform_block(code, header, state, definitions.bytes, true, host);
    packet_plan_release_flow(flow);
    u64 index = 0u64;
    while (index < header.registers) {
        packet_plan_set_byte(definitions.bytes, index, packet_plan_byte(definitions.bytes, index) == u8(2) ? u8(1) : u8(0));
        index += 1u64;
    }
    PacketPlanState uses = packet_plan_state(header.registers, HEAP_ZERO_MEMORY);
    packet_plan_uses(code, uses.bytes, host.ir);
    PacketPlanRecords records = PacketPlanRecords(unsafe_address(0u64), 0u64, 0u64);
    bool valid = packet_plan_build(code, header, definitions.bytes, uses.bytes, records, host);
    packet_plan_release(definitions);
    Span plan = Span(records.data, records.count, size_of<PacketBodyStep>());
    if (!valid) {
        packet_plan_release(uses);
        packet_plan_drop(plan);
        return false;
    }
    unsafe_position<PacketPlanProduct>(output) = PacketPlanProduct(plan, Span(uses.bytes, uses.count, 1u64));
    return true;
}
