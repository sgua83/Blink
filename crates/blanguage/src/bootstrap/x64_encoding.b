module bootstrap.x64_encoding;
import blink.windows.native_rows;
import codec.builtin_type;
import codec.native_code_store;

u64 code_position(address code) on cpu {
    return native_code_reserve_bytes(code, 0u64).end;
}

NativeCodeBuffer code_reserve(address code, u64 extra) on cpu {
    NcCodeBuf buffer = native_code_reserve_bytes(code, extra);
    return NativeCodeBuffer(buffer.image, buffer.end);
}

void code_commit(address code, u64 end) on cpu {
    native_code_commit_bytes(code, end);
}

void code_push_external(address code, u64 offset, Span library, Span symbol) on cpu {
    native_code_push_reloc(code, offset, 1, 0, library.data, library.count, symbol.data, symbol.count);
}

void code_push_defined(address code, u64 offset, Span name) on cpu {
    native_code_push_reloc(code, offset, 2, 0, name.data, name.count, address(), 0u64);
}

void code_push_print(address code, u64 offset, u8 scalar) on cpu {
    native_code_push_reloc(code, offset, 0, u32(scalar), address(), 0u64, address(), 0u64);
}

void code_push_direct_call(address code, u64 offset) on cpu {
    native_code_push_call(code, offset, 1);
}

void code_push_indirect_call(address code) on cpu {
    native_code_push_call(code, 0u64, 0);
}

u8 x64_register_scalar(address registers, usize register) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(registers) + register));
}

ScalarEncoding register_encoding(address registers, usize register) on cpu {
    return scalar_encoding(u32(x64_register_scalar(registers, register)));
}

const u8 OPCODE_REGISTER = u8(0);

const u8 DIRECT_REGISTER = u8(1);

const u8 MEMORY = u8(2);

u64 instruction_prefix(Encoding input, bool byte_register, u64 at) on cpu {
    u64 cursor = at;
    if (input.prefix != u8(0)) {
        unsafe_position<u8>(unsafe_address(cursor)) = input.prefix;
        cursor += 1u64;
    }
    u32 rex = 0x40 | (u32(input.wide) << 3) | ((u32(input.reg) >> 3) << 2) | (u32(input.base) >> 3);
    bool has_index = input.index != NO_INDEX;
    if (has_index) {
        rex |= (u32(input.index) >> 3) << 1;
    }
    if (rex != 0x40 || byte_register) {
        unsafe_position<u8>(unsafe_address(cursor)) = u8(rex);
        cursor += 1u64;
    }
    return cursor;
}

u64 instruction_operand(Encoding input, u64 at) on cpu {
    u64 cursor = at;
    if (input.form == OPCODE_REGISTER) {
        return cursor;
    }
    bool has_index = input.index != NO_INDEX;

    u32 reg_field = (u32(input.reg) & 7) << 3;
    u32 base_field = u32(input.base) & 7;
    // RIP-relative literal reads use 00/r/101 and a zero disp32 for later patching.
    u32 modrm = reg_field | 5;
    u32 displacement = 0;
    u32 remaining = 4;
    bool has_sib = false;
    u32 sib = 0x24;
    if (input.form == DIRECT_REGISTER) {
        modrm = 0xc0 | reg_field | base_field;
        remaining = 0;
    }
    if (input.form == MEMORY) {
        displacement = input.displacement;
        u32 mode = 2;
        if (displacement == 0 && base_field != 5) {
            mode = 0;
            remaining = 0;
        } else if (displacement <= 127) {
            mode = 1;
            remaining = 1;
        }
        has_sib = has_index || base_field == 4;
        u32 rm = base_field;
        if (has_sib) {
            rm = 4;
        }
        modrm = (mode << 6) | reg_field | rm;
        if (has_index) {
            sib = (u32(input.shift) << 6) | ((u32(input.index) & 7) << 3) | base_field;
        }
    }
    unsafe_position<u8>(unsafe_address(cursor)) = u8(modrm);
    cursor += 1u64;
    if (has_sib) {
        unsafe_position<u8>(unsafe_address(cursor)) = u8(sib);
        cursor += 1u64;
    }
    while (remaining != 0) {
        unsafe_position<u8>(unsafe_address(cursor)) = u8(displacement);
        cursor += 1u64;
        displacement >>= 8;
        remaining -= 1;
    }
    return cursor;
}

bool uses_byte_register(u8 first, u8 second) on cpu {
    return first == u8(0x88) || first == u8(0x8a) ||
        (first == u8(0x0f) && (second == u8(0xb6) || second == u8(0xbe)));
}

extern "C" u64 encode(Encoding input, address opcode, u64 opcode_length, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    bool byte_register = false;
    if (opcode_length == 1u64) {
        byte_register = uses_byte_register(unsafe_position<u8>(opcode), u8(0));
    }
    if (opcode_length == 2u64) {
        u8 first = unsafe_position<u8>(opcode);
        u8 second = unsafe_position<u8>(unsafe_address(address_bits(opcode) + 1u64));
        if (first == u8(0x0f)) { byte_register = uses_byte_register(first, second); }
    }
    cursor = instruction_prefix(input, byte_register, cursor);
    u64 index = 0u64;
    while (index < opcode_length) {
        u8 byte = unsafe_position<u8>(unsafe_address(address_bits(opcode) + index));
        unsafe_position<u8>(unsafe_address(cursor)) = byte;
        cursor += 1u64;
        index += 1u64;
    }
    return instruction_operand(input, cursor) - start;
}

void write_word(u64 at, u32 word) on cpu {
    unsafe_position<u8>(unsafe_address(at)) = u8(word);
    unsafe_position<u8>(unsafe_address(at + 1u64)) = u8(word >> 8);
    unsafe_position<u8>(unsafe_address(at + 2u64)) = u8(word >> 16);
    unsafe_position<u8>(unsafe_address(at + 3u64)) = u8(word >> 24);
}

extern "C" void patch_relative(address field, u64 offset, u64 target) on cpu {
    write_word(address_bits(field), u32(target) - u32(offset + 4u64));
}

u64 adjust_frame(u64 at, u8 modrm, u32 frame) on cpu {
    put_byte(at, u8(0x48));
    put_byte(at + 1u64, u8(0x81));
    put_byte(at + 2u64, modrm);
    write_word(at + 3u64, frame);
    return at + 7u64;
}

extern "C" u64 release_frame(u32 frame, address output) on cpu {
    u64 start = address_bits(output);
    return adjust_frame(start, u8(0xc4), frame) - start;
}

extern "C" u64 stack_register(u8 register, bool restore, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    if (register >= u8(8)) {
        put_byte(cursor, u8(0x41));
        cursor += 1u64;
    }
    u32 opcode = restore ? 0x58 : 0x50;
    put_byte(cursor, u8(opcode + (u32(register) & 7)));
    return cursor + 1u64 - start;
}

extern "C" FrameEncoding allocate_frame(u32 frame, address output) on cpu {
    u64 cursor = address_bits(output);
    u64 probe_field = 0u64;
    if (frame >= 4096) {
        // The leaf helper takes the byte count in EAX.
        unsafe_position<u8>(unsafe_address(cursor)) = u8(0xb8);
        write_word(cursor + 1u64, frame);
        unsafe_position<u8>(unsafe_address(cursor + 5u64)) = u8(0xe8);
        probe_field = 6u64;
        write_word(cursor + probe_field, 0);
        cursor += 10u64;
    }
    cursor = adjust_frame(cursor, u8(0xec), frame);
    return FrameEncoding(cursor - address_bits(output), probe_field);
}

u64 register_instruction(u64 at, u16 opcode, u8 prefix, bool wide, u8 reg, u8 operand) on cpu {
    return encode_operand_instruction(at, opcode, prefix, wide, reg, move_gpr(operand));
}

void put_byte(u64 at, u8 value) on cpu {
    unsafe_position<u8>(unsafe_address(at)) = value;
}

u64 condition_field(u64 at, u8 condition) on cpu {
    put_byte(at, u8(0x0f));
    put_byte(at + 1u64, condition);
    return at + 2u64;
}

u64 jump_field(u64 at) on cpu {
    put_byte(at, u8(0xe9));
    return at + 1u64;
}

extern "C" u64 jump_to(u64 offset, u64 target, address output) on cpu {
    u64 start = address_bits(output);
    u64 field = jump_field(start);
    patch_relative(unsafe_address(field), offset + 1u64, target);
    return 5u64;
}

extern "C" void patch_branches(address image, u64 target, address fields, u64 count) on cpu {
    u64 base = address_bits(image);
    u64 cursor = address_bits(fields);
    u64 index = 0u64;
    while (index < count) {
        u64 offset = unsafe_position<u64>(unsafe_address(cursor));
        patch_relative(unsafe_address(base + offset), offset, target);
        cursor += 8u64;
        index += 1u64;
    }
}

// Deferred branches all reach the same forward rel32 target. Their fields can
// hold a backwards distance to the previous pending field until that target is known.
void patch_control_branches(address image, u64 target, u64 pending) on cpu {
    u64 base = address_bits(image);
    u64 cursor = pending;
    while (cursor != 0u64) {
        address field = unsafe_address(base + cursor);
        u32 previous = unsafe_position<u32>(field);
        patch_relative(field, cursor, target);
        cursor = previous == 0 ? 0u64 : cursor - u64(previous);
    }
}

AbiType abi_type(Node source, Host ir) on cpu requires nonzero(ir.inspect) {
    if (address_bits(source.data) == 0u64) {
        Span empty = Span(address(), 0u64, 0u64);
        return AbiType(0, 1, false, empty, empty);
    }
    View ty = ir.inspect(source);
    return AbiType(u32(ty.a), u32(ty.b), true, ty.first, ty.second);
}

u32 abi_float_width(Span name) on cpu {
    // Intrinsic floating types in the checked IR have the canonical names f32 and f64.
    if (name.count != 3) { return 0; }
    BuiltinType builtin = recognize(name.data, u64(name.count));
    if (builtin.kind != BuiltinKind::Numeric) { return 0; }
    if (builtin.scalar == BuiltinScalar::F32) { return 4; }
    if (builtin.scalar == BuiltinScalar::F64) { return 8; }
    return 0;
}

u32 abi_padded(u32 size, u32 alignment) on cpu {
    return (size + alignment - 1) & ~(alignment - 1);
}

bool abi_indirect(u32 size, u32 alignment) on cpu {
    u32 bytes = abi_padded(size, alignment);
    return bytes != 0 && bytes != 1 && bytes != 2 && bytes != 4 && bytes != 8;
}

bool abi_has_slot(AbiType value) on cpu {
    return !value.value || value.size != 0;
}

u64 abi_slot_home(u64 first_slot, u64 position) on cpu {
    return (first_slot + position) * 8u64;
}

ResultLocation abi_result_location(AbiType result, bool fallible) on cpu {
    if (result.size == 0) { return ResultLocation::None; }
    if (fallible || abi_indirect(result.size, result.alignment)) {
        return ResultLocation::Indirect;
    }
    return abi_float_width(result.name) != 0 ? ResultLocation::Float : ResultLocation::Integer;
}

u64 copy_start(u64 end) on cpu { return (end + 15u64) & ~15u64; }

CallStack call_stack(Span arguments, AbiType result, u64 first_slot, bool indirect_target,
    bool count_payloads, Host ir) on cpu requires nonzero(ir.inspect) {
    u64 slot = first_slot;
    u64 end = first_slot != 0u64 ? u64(abi_padded(result.size, result.alignment)) : 0u64;
    u64 index = 0u64;
    while (index < u64(arguments.count)) {
        View argument = ir.inspect(call_argument(arguments, index));
        AbiType value = abi_type(argument.right, ir);
        if (abi_has_slot(value)) {
            slot += 1u64;
            if (count_payloads && value.value && abi_indirect(value.size, value.alignment)) {
                end = copy_start(end) + u64(abi_padded(value.size, value.alignment));
            }
        }
        index += 1u64;
    }
    // Windows x64 always provides four home slots.
    u64 homes = copy_start(max(4u64, slot) * 8u64);
    end += homes;
    u64 target = 0u64;
    if (indirect_target) {
        target = (end + 7u64) & ~7u64;
        end = target + 8u64;
    }
    return CallStack(homes, target, copy_start(end));
}

u64 outgoing_bytes(View call, Host ir) on cpu requires nonzero(ir.inspect) {
    AbiType result = abi_type(call.right, ir);
    View target = ir.inspect(call.left);
    u64 first_slot = abi_result_location(result, call.b != 0) == ResultLocation::Indirect ? 1u64 : 0u64;
    return call_stack(call.first, result, first_slot, target.tag == INDIRECT_CALL_TARGET, true, ir).bytes;
}

Node call_argument(Span arguments, u64 index) on cpu {
    address value = unsafe_address(address_bits(arguments.data) + index * u64(arguments.stride));
    return Node(value, N_ARGUMENT);
}

MoveLocation abi_call_home(u64 offset) on cpu {
    // MoveLocation kind 2 is the shared x64 memory operand, without an index.
    return MoveLocation(offset, u8(2), u8(4), u8(255), u8(0));
}

extern "C" u64 encode_branch(u8 condition, u32 test_bits, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    if (test_bits != 0) {
        cursor = register_instruction(cursor, u16(0x85), u8(0), test_bits == 64, u8(0), u8(0));
    }
    u64 field = condition == u8(0) ? jump_field(cursor) : condition_field(cursor, condition);
    write_word(field, 0);
    return field + 4u64 - start;
}

const u8 RIP_RELATIVE = u8(3);

MoveLocation move_gpr(u8 register) on cpu {
    return MoveLocation(0u64, MOVE_GPR, register, NO_INDEX, u8(0));
}

u8 move_temporary(MoveLocation memory) on cpu {
    if (memory.base != u8(0) && memory.index != u8(0)) { return u8(0); }
    if (memory.base != u8(1) && memory.index != u8(1)) { return u8(1); }
    return u8(2);
}

u64 encode_operand_instruction(u64 at, u16 opcode, u8 prefix, bool wide, u8 reg, MoveLocation operand) on cpu {
    u8 form = DIRECT_REGISTER;
    if (operand.kind == MOVE_MEMORY) { form = MEMORY; }
    if (operand.kind == MOVE_IMMEDIATE) { form = RIP_RELATIVE; }
    Encoding input = Encoding(u32(operand.value), reg, operand.base, operand.index, operand.shift, form, prefix, u16(wide));
    u8 first = u8(opcode);
    u8 second = u8(opcode >> 8);
    u64 cursor = instruction_prefix(input, uses_byte_register(first, second), at);
    put_byte(cursor, first);
    cursor += 1u64;
    if (second != u8(0)) {
        put_byte(cursor, second);
        cursor += 1u64;
    }
    return instruction_operand(input, cursor);
}

u64 immediate_register_field(u64 at, u8 register, bool full) on cpu {
    Encoding input = Encoding(0, u8(0), register, NO_INDEX, u8(0), OPCODE_REGISTER, u8(0), u16(full));
    u64 opcode = instruction_prefix(input, false, at);
    put_byte(opcode, u8(0xb8) | (register & u8(7)));
    return opcode + 1u64;
}

u64 move_immediate(u64 at, u8 register, u64 value, bool wide) on cpu {
    bool full = wide && value > 0xffffffffu64;
    u64 cursor = immediate_register_field(at, register, full);
    write_word(cursor, u32(value));
    cursor += 4u64;
    if (full) {
        write_word(cursor, u32(value >> 32));
        cursor += 4u64;
    }
    return cursor;
}

u64 load_extended(u64 at, u8 dst, MoveLocation src, u32 size, bool signed) on cpu {
    u16 opcode = u16(0xb60f);
    if (signed) { opcode = u16(0xbe0f); }
    if (size == 2) { opcode += u16(0x100); }
    return encode_operand_instruction(at, opcode, u8(0), false, dst, src);
}

u64 load_bits(u64 at, u8 dst, MoveLocation src, bool wide) on cpu {
    return encode_operand_instruction(at, u16(0x8b), u8(0), wide, dst, src);
}

u64 load_float(u64 at, u8 dst, MoveLocation src, bool wide) on cpu {
    u16 opcode = u16(0x100f);
    if (wide) { opcode = u16(0x7e0f); }
    return encode_operand_instruction(at, opcode, u8(0xf3), false, dst, src);
}

u64 store_bits(u64 at, MoveLocation dst, u8 src, u32 size) on cpu {
    u16 opcode = u16(0x89);
    u8 prefix = u8(0);
    if (size == 1) { opcode = u16(0x88); }
    if (size == 2) { prefix = u8(0x66); }
    return encode_operand_instruction(at, opcode, prefix, size == 8, src, dst);
}

u64 store_float(u64 at, MoveLocation dst, u8 src, bool wide) on cpu {
    if (wide) { return encode_operand_instruction(at, u16(0xd60f), u8(0x66), false, src, dst); }
    return encode_operand_instruction(at, u16(0x110f), u8(0xf3), false, src, dst);
}

u64 call_operand(u64 at, MoveLocation target) on cpu {
    return encode_operand_instruction(at, u16(0xff), u8(0), false, u8(2), target);
}

extern "C" SymbolEncoding symbol_target(bool invoke, address output) on cpu {
    u64 start = address_bits(output);
    u64 field = immediate_register_field(start, u8(0), true);
    write_word(field, 0);
    write_word(field + 4u64, 0);
    u64 end = field + 8u64;
    if (invoke) {
        end = call_operand(end, move_gpr(u8(0)));
    }
    return SymbolEncoding(end - start, field - start);
}

extern "C" SymbolEncoding import_transfer(bool tail, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation slot = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    u64 end = encode_operand_instruction(start, u16(0xff), u8(0), false, tail ? u8(4) : u8(2), slot);
    return SymbolEncoding(end - start, end - start - 4u64);
}

MoveLocation resource_stack(u64 offset) on cpu {
    return MoveLocation(offset, MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
}

extern "C" u64 call_slot(u32 offset, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation target = MoveLocation(u64(offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    return call_operand(start, target) - start;
}

// Positions zero through three are RCX, RDX, R8, and R9.
u8 argument_gpr(u8 slot) on cpu {
    return slot + (slot < u8(2) ? u8(1) : u8(6));
}

extern "C" u64 argument_register(u8 slot, u32 float_size, bool to_home, address output) on cpu {
    u64 start = address_bits(output);
    u64 offset = u64(slot) * 8u64 + (to_home ? 8u64 : 0u64);
    MoveLocation home = MoveLocation(offset, MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    if (float_size != 0) {
        u8 prefix = float_size == 8 ? u8(0xf2) : u8(0xf3);
        u16 opcode = to_home ? u16(0x110f) : u16(0x100f);
        return encode_operand_instruction(start, opcode, prefix, false, slot, home) - start;
    }
    u8 register = argument_gpr(slot);
    if (to_home) {
        return store_bits(start, home, register, 8) - start;
    }
    return load_bits(start, register, home, true) - start;
}

u64 store_immediate(u64 at, MoveLocation dst, u64 value, u32 size) on cpu {
    u16 opcode = u16(0xc7);
    u8 prefix = u8(0);
    if (size == 1) { opcode = u16(0xc6); }
    if (size == 2) { prefix = u8(0x66); }
    u64 cursor = encode_operand_instruction(at, opcode, prefix, false, u8(0), dst);
    for (byte in 0..size) {
        put_byte(cursor + u64(byte), u8(value >> u64(byte * 8)));
    }
    return cursor + u64(size);
}

u64 copy_small(u64 at, MoveLocation dst, MoveLocation src, u32 size, bool signed) on cpu {
    if (dst.kind == MOVE_MEMORY) {
        return at + write_scalar_move(dst, src, size, unsafe_address(at));
    }
    u8 target = dst.kind == MOVE_GPR ? dst.base : u8(0);
    if (src.kind == MOVE_IMMEDIATE) {
        u32 sign = size == 2 ? 0x8000 : 0x80;
        u32 bits = u32(src.value) & (2 * sign - 1);
        if (signed) { bits = (bits ^ sign) - sign; }
        return move_immediate(at, target, u64(bits), false);
    }
    return load_extended(at, target, src, size, signed);
}

u64 copy_bits(u64 at, MoveLocation dst, MoveLocation src, u32 size) on cpu {
    bool wide = size == 8;
    if (src.kind == MOVE_IMMEDIATE) {
        if (dst.kind == MOVE_GPR) { return move_immediate(at, dst.base, src.value, wide); }
        if (dst.kind == MOVE_XMM) {
            if (!wide) { return load_float(at, dst.base, src, false); }
            u64 cursor = move_immediate(at, u8(0), src.value, true);
            return encode_operand_instruction(cursor, u16(0x6e0f), u8(0x66), true, dst.base, move_gpr(u8(0)));
        }
        if (!wide) { return store_immediate(at, dst, src.value, 4); }
        u64 cursor = move_immediate(at, u8(0), src.value, true);
        return store_bits(cursor, dst, u8(0), size);
    }
    if (dst.kind == MOVE_GPR) {
        if (src.kind == MOVE_XMM) {
            return encode_operand_instruction(at, u16(0x7e0f), u8(0x66), wide, src.base, dst);
        }
        return load_bits(at, dst.base, src, wide);
    }
    if (dst.kind == MOVE_XMM) {
        if (src.kind == MOVE_GPR) {
            return encode_operand_instruction(at, u16(0x6e0f), u8(0x66), wide, dst.base, src);
        }
        if (src.kind == MOVE_XMM) {
            return encode_operand_instruction(at, u16(0x280f), u8(0), false, dst.base, src);
        }
        return load_float(at, dst.base, src, wide);
    }
    if (src.kind == MOVE_XMM) { return store_float(at, dst, src.base, wide); }
    if (src.kind == MOVE_GPR) { return store_bits(at, dst, src.base, size); }
    u64 cursor = load_bits(at, u8(0), src, wide);
    return store_bits(cursor, dst, u8(0), size);
}

extern "C" MoveEncoding copy_scalar_move(MoveLocation dst, MoveLocation src, u32 size, bool signed, address output) on cpu {
    u64 start = address_bits(output);
    if (dst.kind == MOVE_IMMEDIATE) { return MoveEncoding(0u64, 0u64); }
    if (size < 4) { return MoveEncoding(copy_small(start, dst, src, size, signed) - start, 0u64); }
    if (dst.kind == src.kind && dst.value == src.value && dst.base == src.base) {
        return MoveEncoding(0u64, 0u64);
    }
    u64 length = copy_bits(start, dst, src, size) - start;
    u64 literal = 0u64;
    if (dst.kind == MOVE_XMM && src.kind == MOVE_IMMEDIATE && size == 4) { literal = length - 4u64; }
    return MoveEncoding(length, literal);
}

SymbolEncoding print_call(MoveLocation dst, MoveLocation src, ScalarEncoding value,
    ScalarEncoding result, address output) on cpu {
    u64 start = address_bits(output);
    MoveEncoding argument = copy_scalar_move(move_gpr(u8(1)), src, value.width / 8,
        value.kind == ScalarKind::Signed, output);
    u64 cursor = start + argument.length;
    if (value.kind == ScalarKind::Float) {
        cursor = move_immediate(cursor, u8(2), u64(value.width), false);
    }
    SymbolEncoding call = symbol_target(true, unsafe_address(cursor));
    MoveEncoding status = copy_scalar_move(dst, move_gpr(u8(0)), result.width / 8,
        result.kind == ScalarKind::Signed, unsafe_address(cursor + call.length));
    return SymbolEncoding(cursor + call.length + status.length - start, cursor + call.field - start);
}

extern "C" u64 read_scalar_move(MoveLocation dst, MoveLocation memory, u32 size, bool signed, bool boolean, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    if (size < 4) {
        u8 target = dst.base;
        if (dst.kind != MOVE_GPR) { target = move_temporary(memory); }
        cursor = load_extended(cursor, target, memory, size, signed);
        if (dst.kind == MOVE_MEMORY) { cursor = store_bits(cursor, dst, target, size); }
    } else if (boolean) {
        u8 temporary = move_temporary(memory);
        cursor = encode_operand_instruction(cursor, u16(0x83), u8(0), false, u8(7), memory);
        put_byte(cursor, u8(0));
        put_byte(cursor + 1u64, u8(0x0f));
        put_byte(cursor + 2u64, u8(0x95));
        put_byte(cursor + 3u64, u8(0xc0) | temporary);
        MoveLocation value = move_gpr(temporary);
        cursor = load_extended(cursor + 4u64, temporary, value, 1, false);
        if (dst.kind != MOVE_IMMEDIATE && (dst.kind != MOVE_GPR || dst.base != temporary)) {
            cursor = copy_bits(cursor, dst, value, 4);
        }
    } else if (dst.kind == MOVE_GPR) {
        cursor = load_bits(cursor, dst.base, memory, size == 8);
    } else if (dst.kind == MOVE_XMM) {
        cursor = load_float(cursor, dst.base, memory, size == 8);
    } else {
        u8 temporary = move_temporary(memory);
        cursor = load_bits(cursor, temporary, memory, size == 8);
        if (dst.kind == MOVE_MEMORY) { cursor = store_bits(cursor, dst, temporary, size); }
    }
    return cursor - start;
}

extern "C" u64 write_scalar_move(MoveLocation memory, MoveLocation src, u32 size, address output) on cpu {
    u64 start = address_bits(output);
    if (src.kind == MOVE_IMMEDIATE && size != 8) {
        return store_immediate(start, memory, src.value, size) - start;
    }
    if (src.kind == MOVE_XMM && size >= 4) {
        return store_float(start, memory, src.base, size == 8) - start;
    }
    u8 register = src.base;
    u64 cursor = start;
    if (src.kind != MOVE_GPR) {
        register = move_temporary(memory);
        if (src.kind == MOVE_IMMEDIATE) {
            cursor = move_immediate(cursor, register, src.value, true);
        } else if (src.kind == MOVE_XMM) {
            cursor = encode_operand_instruction(cursor, u16(0x7e0f), u8(0x66), false, src.base, move_gpr(register));
        } else if (size < 4) {
            cursor = load_extended(cursor, register, src, size, false);
        } else {
            cursor = load_bits(cursor, register, src, size == 8);
        }
    }
    return store_bits(cursor, memory, register, size) - start;
}

u64 integer_immediate(u64 at, u8 extension, u8 left, u64 bits, bool wide) on cpu {
    i64 value = i64(bits);
    if (!wide) { value = i64(i32(u32(bits))); }
    u16 opcode = u16(0x81);
    if (value >= -i64(128) && value <= i64(127)) { opcode = u16(0x83); }
    u64 cursor = register_instruction(at, opcode, u8(0), wide, extension, left);
    if (opcode == u16(0x83)) {
        put_byte(cursor, u8(bits));
        return cursor + 1u64;
    }
    write_word(cursor, u32(bits));
    return cursor + 4u64;
}

bool same_move_location(MoveLocation left, MoveLocation right) on cpu {
    return left.kind == right.kind && left.value == right.value && left.base == right.base;
}

MoveLocation packet_register(u8 reg) on cpu {
    return MoveLocation(0u64, MOVE_XMM, reg, NO_INDEX, u8(0));
}

ColorPlace color_place_at(ColorPositions positions, usize slot) on cpu {
    Span rows = positions.rows;
    return unsafe_position<ColorPlace>(unsafe_address(address_bits(rows.data) + slot * u64(rows.stride)));
}

MoveLocation scalar_position(ColorPositions positions, usize slot) on cpu {
    ColorPlace place = color_place_at(positions, slot);
    if (place.kind == ColorPlaceKind::Gpr) { return move_gpr(u8(place.value)); }
    if (place.kind == ColorPlaceKind::Xmm) {
        return MoveLocation(0u64, MOVE_XMM, u8(place.value), NO_INDEX, u8(0));
    }
    if (place.kind == ColorPlaceKind::Stack) { return resource_stack(u64(u32(place.value))); }
    if (place.kind == ColorPlaceKind::Immediate) {
        return MoveLocation(place.value, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    }
    abort_memory();
}

MoveLocation scalar_local_position(ColorPositions positions, usize slot) on cpu {
    return scalar_position(positions, positions.registers + slot);
}

// A scalar input index is zero extended before the existing address arithmetic.
u8 address_shift(u32 stride) on cpu {
    u8 shift = u8(0);
    while (shift < u8(3) && (stride & (1 << u32(shift))) == 0) { shift += u8(1); }
    return shift;
}

u64 address_scale_at(u64 at, u8 index, u32 stride) on cpu {
    if (stride == 1) { return at; }
    u32 remaining = stride;
    u8 shift = u8(0);
    while (remaining > 1 && (remaining & 1) == 0) { remaining >>= 1; shift += u8(1); }
    u64 cursor = at;
    if (remaining == 1) {
        cursor = encode_operand_instruction(cursor, u16(0xc1), u8(0), true, u8(4), move_gpr(index));
        put_byte(cursor, shift);
        return cursor + 1u64;
    }
    cursor = encode_operand_instruction(cursor, u16(0x69), u8(0), true, index, move_gpr(index));
    write_word(cursor, stride);
    return cursor + 4u64;
}

extern "C" AddressEncoding scaled_memory(u8 base, u8 index, u32 stride, u32 offset, address output) on cpu {
    u64 start = address_bits(output);
    u8 shift = address_shift(stride);
    u64 cursor = address_scale_at(start, index, stride >> u32(shift));
    return AddressEncoding(cursor - start, offset, base, index, shift);
}

extern "C" AddressEncoding value_memory(u8 base, MoveLocation index, u32 stride, u32 offset, address output) on cpu {
    u8 shift = address_shift(stride);
    if ((stride >> u32(shift)) == 1 && index.kind == MOVE_GPR) {
        return AddressEncoding(0u64, offset, base, index.base, shift);
    }
    u64 start = address_bits(output);
    MoveEncoding loaded = copy_scalar_move(move_gpr(u8(0)), index, 4, false, output);
    u64 cursor = address_scale_at(start + loaded.length, u8(0), stride >> u32(shift));
    return AddressEncoding(cursor - start, offset, base, u8(0), shift);
}

extern "C" u64 effective_address(u8 target, MoveLocation memory, address output) on cpu {
    u64 start = address_bits(output);
    return encode_operand_instruction(start, u16(0x8d), u8(0), true, target, memory) - start;
}

u64 offset_address(u32 stride, address output) on cpu {
    u64 start = address_bits(output);
    u8 shift = address_shift(stride);
    if ((stride >> u32(shift)) == 1 && stride <= 8) {
        MoveLocation memory = MoveLocation(0u64, MOVE_MEMORY, u8(15), u8(0), shift);
        return effective_address(u8(15), memory, output);
    }
    u64 cursor = address_scale_at(start, u8(0), stride);
    put_byte(cursor, u8(0x49)); put_byte(cursor + 1u64, u8(0x01)); put_byte(cursor + 2u64, u8(0xc7));
    return cursor + 3u64 - start;
}

u64 load_index_at(u64 at, MoveLocation index, ScalarEncoding scalar) on cpu {
    return at + copy_scalar_move(move_gpr(u8(0)), index, scalar.width / 8,
        scalar.kind == ScalarKind::Signed, unsafe_address(at)).length;
}

u64 indexed_word_at(u64 at, MoveLocation index, ScalarEncoding scalar, u32 word) on cpu {
    u64 cursor = load_index_at(at, index, scalar);
    put_byte(cursor, u8(0x05));
    write_word(cursor + 1u64, word);
    return cursor + 5u64;
}

u64 indexed_address(MoveLocation index, ScalarEncoding scalar, u32 stride,
    u32 word, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    if (word == 0) {
        cursor += copy_scalar_move(move_gpr(u8(0)), index, 4, false, output).length;
    } else {
        cursor = indexed_word_at(start, index, scalar, word);
    }
    return cursor - start + offset_address(stride, unsafe_address(cursor));
}

AddressEncoding indexed_memory(MoveLocation index, ScalarEncoding scalar, u32 stride,
    u32 word, address output) on cpu {
    if (word == 0) { return value_memory(u8(15), index, stride, 0, output); }
    u64 start = address_bits(output);
    u64 cursor = indexed_word_at(start, index, scalar, word);
    AddressEncoding result = value_memory(u8(15), move_gpr(u8(0)), stride, 0, unsafe_address(cursor));
    result.length += cursor - start;
    return result;
}

// The caller supplies the actual descriptor field offsets in the table held by R12.
u64 buffer_field_at(u64 at, u32 offset, u16 opcode, u8 reg) on cpu {
    MoveLocation field = MoveLocation(u64(offset), MOVE_MEMORY, u8(12), NO_INDEX, u8(0));
    return encode_operand_instruction(at, opcode, u8(0), true, reg, field);
}

u64 buffer_index_at(u64 at, u32 stride_offset, u8 index, u8 base) on cpu {
    u64 cursor = buffer_field_at(at, stride_offset, u16(0xaf0f), index);
    if (base != NO_INDEX) {
        cursor = register_instruction(cursor, u16(0x01), u8(0), true, index, base);
    }
    return cursor;
}

u64 dataset_index(u32 data, u32 stride, MoveLocation index, ScalarEncoding scalar,
    bool materialize, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = buffer_field_at(start, data, u16(0x8b), u8(15));
    cursor = load_index_at(cursor, index, scalar);
    return buffer_index_at(cursor, stride, u8(0), materialize ? u8(15) : NO_INDEX) - start;
}

MoveLocation buffer_element_operand(u32 offset) on cpu {
    return MoveLocation(u64(offset), MOVE_MEMORY, u8(15), u8(0), u8(0));
}

u64 buffer_selection_at(u64 at, u32 data_offset, u32 stride_offset, u32 word) on cpu {
    u64 cursor = buffer_field_at(at, data_offset, u16(0x8b), u8(15));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(3), u8(0));
    cursor = buffer_index_at(cursor, stride_offset, u8(0), NO_INDEX);
    cursor = encode_operand_instruction(cursor, u16(0x83), u8(0), false, u8(7), buffer_element_operand(word));
    put_byte(cursor, u8(0));
    return cursor + 1u64;
}

extern "C" u64 range_arguments(address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = register_instruction(start, u16(0x89), u8(0), true, u8(1), u8(12));
    cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(2), u8(13));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(8), u8(14));
    return register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(3)) - start;
}

u64 range_exit_field(u64 at, bool packet) on cpu {
    if (packet) {
        // EBX and R14D are assigned as 32-bit values by the range ABI.
        // Compute the packet end in 64 bits before comparing.
        MoveLocation end = MoveLocation(4u64, MOVE_MEMORY, u8(3), NO_INDEX, u8(0));
        u64 cursor = encode_operand_instruction(at, u16(0x8d), u8(0), true, u8(0), end);
        cursor = register_instruction(cursor, u16(0x39), u8(0), true, u8(14), u8(0));
        return condition_field(cursor, u8(0x87));
    }
    u64 cursor = register_instruction(at, u16(0x39), u8(0), false, u8(14), u8(3));
    return condition_field(cursor, u8(0x83));
}

extern "C" u64 range_bounds(bool packet, address output) on cpu {
    u64 start = address_bits(output);
    u64 field = range_exit_field(start, packet);
    write_word(field, 0);
    return field + 4u64 - start;
}

u64 range_step_at(u64 at, u8 reg, u8 count) on cpu {
    if (count == u8(1)) { return register_instruction(at, u16(0xff), u8(0), false, u8(0), reg); }
    u64 immediate = register_instruction(at, u16(0x83), u8(0), false, u8(0), reg);
    put_byte(immediate, count);
    return immediate + 1u64;
}

ScalarRangePrefix scalar_range_prefix(address image, u64 begin, u32 selected,
    u32 data_offset, u32 stride_offset, u32 word) on cpu {
    u64 base = address_bits(image);
    u64 exit_field = range_exit_field(base + begin, false);
    write_word(exit_field, 0);
    u64 end = exit_field + 4u64;
    if (selected == 0) {
        return ScalarRangePrefix(end - base, exit_field - base, 0u64);
    }

    u64 compare_end = buffer_selection_at(end, data_offset, stride_offset, word);
    u64 skip_field = condition_field(compare_end, u8(0x84));
    write_word(skip_field, 0);
    return ScalarRangePrefix(skip_field + 4u64 - base, exit_field - base, skip_field - base);
}

extern "C" RangeEnd finish_range(address image, u64 at, u64 begin, u64 exit_field,
    u64 skip_field, u8 step) on cpu {
    u64 base = address_bits(image);
    if (skip_field != 0u64) {
        patch_relative(unsafe_address(base + skip_field), skip_field, at);
    }

    u64 back_edge = at;
    if (step != u8(0)) {
        back_edge = range_step_at(base + at, u8(3), step) - base;
    }
    u64 end = back_edge + jump_to(back_edge, begin, unsafe_address(base + back_edge));
    patch_relative(unsafe_address(base + exit_field), exit_field, end);
    return RangeEnd(back_edge, end);
}

u64 load_split_words(u64 at, MoveLocation low, MoveLocation high) on cpu {
    // Indexed tile loads can use EAX in both addresses. Read the high word first.
    u64 cursor = load_bits(at, u8(1), high, false);
    cursor = load_bits(cursor, u8(0), low, false);
    cursor = register_instruction(cursor, u16(0xc1), u8(0), true, u8(4), u8(1));
    put_byte(cursor, u8(32));
    return register_instruction(cursor + 1u64, u16(0x09), u8(0), true, u8(1), u8(0));
}

u64 shift_high_word(u64 at, u8 source) on cpu {
    u64 immediate = register_instruction(at, u16(0xc1), u8(0), true, u8(5), source);
    put_byte(immediate, u8(32));
    return immediate + 1u64;
}

u64 store_split_words(u64 at, MoveLocation low, MoveLocation high, u8 source) on cpu {
    u64 cursor = store_bits(at, low, source, 4);
    cursor = shift_high_word(cursor, source);
    return store_bits(cursor, high, source, 4);
}

u8 reduction_opcode(ReductionOperator operation, bool floating) on cpu {
    if (operation == ReductionOperator::Sum) { return floating ? u8(0x58) : u8(0x03); }
    if (operation == ReductionOperator::Min) { return u8(0x5d); }
    if (operation == ReductionOperator::Max) { return u8(0x5f); }
    if (operation == ReductionOperator::BitAnd) { return u8(0x23); }
    if (operation == ReductionOperator::BitOr) { return u8(0x0b); }
    return u8(0x33);
}

u64 collective_accumulate(u64 at, ReductionOperator operation, ScalarEncoding scalar, u8 register, MoveLocation operand) on cpu {
    u32 size = scalar.width / 8;
    bool wide = size == 8;
    bool floating = scalar.kind == ScalarKind::Float;
    u8 opcode = reduction_opcode(operation, floating);
    if (floating) {
        u16 instruction = (u16(opcode) << 8) | u16(0x0f);
        u8 prefix = wide ? u8(0xf2) : u8(0xf3);
        return encode_operand_instruction(at, instruction, prefix, false, register, operand);
    }
    u8 prefix = size == 2 ? u8(0x66) : u8(0);
    u16 byte_form = size == 1 ? u16(1) : u16(0);
    bool minimum = operation == ReductionOperator::Min;
    if (!minimum && operation != ReductionOperator::Max) {
        return encode_operand_instruction(at, u16(opcode) - byte_form, prefix, wide, register, operand);
    }
    bool signed = scalar.kind == ScalarKind::Signed;
    u8 condition = minimum ? (signed ? u8(0x4f) : u8(0x47)) : (signed ? u8(0x4c) : u8(0x42));
    u64 cursor = encode_operand_instruction(at, u16(0x3b) - byte_form, prefix, wide, register, operand);
    if (size != 1) {
        return encode_operand_instruction(cursor, (u16(condition) << 8) | u16(0x0f), prefix, wide, register, operand);
    }
    // There is no byte CMOV. Read the selected byte only when it wins.
    u64 skip = condition_field(cursor, (condition + u8(0x40)) ^ u8(1));
    cursor = encode_operand_instruction(skip + 4u64, u16(0x8a), u8(0), false, register, operand);
    patch_relative(unsafe_address(skip), skip, cursor);
    return cursor;
}

extern "C" u64 abi_stack_pointer(u32 offset, u32 slot, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation object = MoveLocation(u64(offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    MoveLocation home = MoveLocation(u64(slot), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    u64 cursor = encode_operand_instruction(start, u16(0x8d), u8(0), true, u8(0), object);
    return store_bits(cursor, home, u8(0), 8) - start;
}

usize indexed_pair_word(Span pair, u64 index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(pair.data) + index * u64(pair.stride)));
}
