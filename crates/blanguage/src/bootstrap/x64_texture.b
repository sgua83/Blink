module bootstrap.x64_texture;
import bootstrap.scalar_values;
import codec.builtin_type;

u64 texture_table_at(u64 cursor, u64 offset) on cpu {
    if (offset <= 0x7fffffffu64) {
        MoveLocation binding = MoveLocation(offset, MOVE_MEMORY, u8(12), NO_INDEX, u8(0));
        return encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(15), binding);
    }
    return register_instruction(move_immediate(cursor, u8(15), offset, true),
        u16(0x01), u8(0), true, u8(12), u8(15));
}

u64 texture_descriptor_at(u64 at) on cpu {
    MoveLocation binding = MoveLocation(0u64, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    return load_bits(at, u8(15), binding, true);
}

u64 texture_level_at(u64 at, MoveLocation level) on cpu {
    // The CPU descriptor has its mip table pointer at byte 8. Each level is 24 bytes.
    u64 cursor = texture_descriptor_at(at);
    MoveLocation mips = MoveLocation(8u64, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(15), mips, true);
    MoveEncoding loaded = copy_scalar_move(move_gpr(u8(0)), level, 4, false, unsafe_address(cursor));
    cursor = register_instruction(cursor + loaded.length, u16(0x6b), u8(0), true, u8(0), u8(0));
    put_byte(cursor, u8(24));
    return register_instruction(cursor + 1u64, u16(0x01), u8(0), true, u8(0), u8(15));
}

u64 texture_axis_at(u64 at, u32 extent_offset, MoveLocation coordinate) on cpu {
    MoveLocation extent = MoveLocation(u64(extent_offset), MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    u64 cursor = load_bits(at, u8(1), extent, false);
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(1));
    cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(0), u8(2));
    MoveEncoding component = copy_scalar_move(move_gpr(u8(0)), coordinate, 8, false, unsafe_address(cursor));
    return register_instruction(cursor + component.length, u16(0x01), u8(0), true, u8(2), u8(0));
}

u64 texture_texel_at(u64 at, Span coordinates, ScalarValueHost values, u32 texel_bytes) on cpu {
    u64 cursor = at;
    bool volume = coordinates.count == 3u64;
    MoveLocation outer = scalar_position(values.positions, indexed_pair_word(coordinates, volume ? 2u64 : 1u64));
    MoveEncoding loaded = copy_scalar_move(move_gpr(u8(0)), outer, 8, false, unsafe_address(cursor));
    cursor += loaded.length;
    if (volume) {
        cursor = texture_axis_at(cursor, 4, scalar_position(values.positions, indexed_pair_word(coordinates, 1u64)));
    }
    cursor = texture_axis_at(cursor, 0, scalar_position(values.positions, indexed_pair_word(coordinates, 0u64)));
    cursor = address_scale_at(cursor, u8(0), texel_bytes);
    MoveLocation pixels = MoveLocation(16u64, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(15), pixels, true);
    return register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(15));
}

struct SampleCursor { u64 next; SampleBlock block; };

struct SampleBuilder { SampleHost storage; address cursor; };

address sample_target(SampleBuilder host, SampleBlock block) on cpu {
    return node_at(host.storage.blocks, u64(u32(block)), N_INSTRUCTION).data;
}

u64 sample_register(SampleBuilder host, BuiltinScalar scalar) on cpu requires nonzero(host.storage.register) {
    u64 dst = unsafe_position<SampleCursor>(host.cursor).next;
    unsafe_position<SampleCursor>(host.cursor).next = dst + 1u64;
    host.storage.register(host.storage.context, u8(u32(scalar)));
    return dst;
}

void sample_instruction(SampleHost host, address output, SampleOpcode opcode, u8 scalar, u64 dst, u64 a, u64 b, u64 c) on cpu
    requires nonzero(host.emit) requires nonzero(host.texture) requires nonzero(host.copy_registers) {
    address raw = host.scratch;
    if (opcode.tag == OP_CONSTANT) {
        write_constant(raw, dst, scalar, a);
    } else if (opcode.tag == OP_UNARY) {
        write_unary(raw, dst, u8(opcode.operation), a);
    } else if (opcode.tag == OP_BINARY) {
        u32 op = opcode.operation;
        if (op < 7) { write_binary(raw, dst, op, u8(0), a, b); }
        else if (op <= 12) { write_binary(raw, dst, NATIVE_COMPARE, u8(op - 7), a, b); }
        else { write_binary(raw, dst, op - 5, u8(0), a, b); }
    } else if (opcode.tag == OP_CAST) {
        write_local(raw, OP_CAST, dst, a);
    } else if (opcode.tag == OP_SELECT_VALUE) {
        write_select(raw, dst, a, b, c);
    } else {
        write_register(raw, opcode.tag, dst);
        u64 data = address_bits(raw) + 16u64;
        if (opcode.tag == OP_MATH) {
            unsafe_position<u8>(unsafe_address(data)) = u8(opcode.operation);
            array<u64,2> args = array<u64,2>(a,b);
            host.copy_registers(unsafe_address(data + 8u64), address_of(args), 2u64);
        } else {
            host.texture(host.context, unsafe_address(data));
        }
    }
    host.emit(host.context, output, raw);
}

u64 color_emit(SampleBuilder host, SampleOpcode opcode, BuiltinScalar scalar, u64 a, u64 b, u64 c) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    u64 dst = sample_register(host, scalar);
    address output = sample_target(host, unsafe_position<SampleCursor>(host.cursor).block);
    sample_instruction(host.storage, output, opcode, u8(u32(scalar)), dst, a, b, c);
    return dst;
}

u64 color_op(SampleBuilder host, SampleOpcode opcode, BuiltinScalar scalar, u64 a, u64 b) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    return color_emit(host, opcode, scalar, a, b, 0u64);
}

void color_write(SampleBuilder host, SampleOpcode opcode, BuiltinScalar scalar, u64 dst, u64 source) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) {
    address output = sample_target(host, unsafe_position<SampleCursor>(host.cursor).block);
    sample_instruction(host.storage, output, opcode, u8(u32(scalar)), dst, source, 0u64, 0u64);
}

u64 color_word(SampleBuilder host, u32 bits) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    return color_op(host, SampleOpcode(OP_CONSTANT, 0), BuiltinScalar::U32, u64(bits), 0u64);
}

u64 color_float(SampleBuilder host, f32 value) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    return color_op(host, SampleOpcode(OP_CONSTANT, 0), BuiltinScalar::F32, u64(bitcast_u32(value)), 0u64);
}

u64 color_select(SampleBuilder host, u64 condition, u64 yes, u64 no, BuiltinScalar scalar) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    return color_emit(host, SampleOpcode(OP_SELECT_VALUE, 0), scalar, condition, yes, no);
}

u64 color_srgb(SampleBuilder host, u64 value) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    u64 threshold = color_float(host, 0.04045);
    u64 low = color_op(host, SampleOpcode(OP_BINARY, 11), BuiltinScalar::Bool, value, threshold);
    u64 divisor = color_float(host, 12.92);
    u64 linear = color_op(host, SampleOpcode(OP_BINARY, 3), BuiltinScalar::F32, value, divisor);
    u64 offset = color_float(host, 0.055);
    u64 scale = color_float(host, 1.055);
    u64 exponent = color_float(host, 2.4);
    u64 shifted = color_op(host, SampleOpcode(OP_BINARY, 0), BuiltinScalar::F32, value, offset);
    u64 unit = color_op(host, SampleOpcode(OP_BINARY, 3), BuiltinScalar::F32, shifted, scale);
    u64 curve = color_op(host, SampleOpcode(OP_MATH, 4), BuiltinScalar::F32, unit, exponent);
    return color_select(host, low, linear, curve, BuiltinScalar::F32);
}

u64 color_unsigned_float(SampleBuilder host, u64 value, u32 mantissa_bits, u32 mask) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    u64 shift = color_word(host, mantissa_bits);
    u64 exponent = color_op(host, SampleOpcode(OP_BINARY, 17), BuiltinScalar::U32, value, shift);
    u64 fraction = color_op(host, SampleOpcode(OP_BINARY, 13), BuiltinScalar::U32, value, color_word(host, mask));
    shift = color_word(host, 23 - mantissa_bits);
    u64 payload = color_op(host, SampleOpcode(OP_BINARY, 16), BuiltinScalar::U32, fraction, shift);
    u64 biased = color_op(host, SampleOpcode(OP_BINARY, 4), BuiltinScalar::U32, exponent, color_word(host, 112));
    shift = color_word(host, 23);
    biased = color_op(host, SampleOpcode(OP_BINARY, 16), BuiltinScalar::U32, biased, shift);
    u64 normal = color_op(host, SampleOpcode(OP_BINARY, 14), BuiltinScalar::U32, biased, payload);
    u64 special = color_op(host, SampleOpcode(OP_BINARY, 7), BuiltinScalar::Bool, exponent, color_word(host, 31));
    u64 exceptional = color_op(host, SampleOpcode(OP_BINARY, 14), BuiltinScalar::U32, color_word(host, 0x7f800000), payload);
    u64 bits = color_select(host, special, exceptional, normal, BuiltinScalar::U32);
    u64 converted = color_op(host, SampleOpcode(OP_UNARY, 5), BuiltinScalar::F32, bits, 0u64);
    u64 integer = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, fraction, 0u64);
    f32 scale = bitcast_f32((127 - 14 - mantissa_bits) << 23);
    u64 subnormal = color_op(host, SampleOpcode(OP_BINARY, 2), BuiltinScalar::F32, integer, color_float(host, scale));
    u64 tiny = color_op(host, SampleOpcode(OP_BINARY, 7), BuiltinScalar::Bool, exponent, color_word(host, 0));
    return color_select(host, tiny, subnormal, converted, BuiltinScalar::F32);
}

u64 color_binary16(SampleBuilder host, u64 raw) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    u64 fraction = color_op(host, SampleOpcode(OP_BINARY, 13), BuiltinScalar::U32, raw, color_word(host, 0x7fff));
    u64 magnitude = color_unsigned_float(host, fraction, 10, 0x3ff);
    u64 bits = color_op(host, SampleOpcode(OP_UNARY, 5), BuiltinScalar::U32, magnitude, 0u64);
    u64 sign = color_op(host, SampleOpcode(OP_BINARY, 13), BuiltinScalar::U32, raw, color_word(host, 0x8000));
    sign = color_op(host, SampleOpcode(OP_BINARY, 16), BuiltinScalar::U32, sign, color_word(host, 16));
    bits = color_op(host, SampleOpcode(OP_BINARY, 14), BuiltinScalar::U32, bits, sign);
    return color_op(host, SampleOpcode(OP_UNARY, 5), BuiltinScalar::F32, bits, 0u64);
}

u64 color_result(address result, u32 channel) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(result) + u64(channel) * 8u64));
}

void texture_color(TextureColor format, u64 raw, address result, SampleBuilder host) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    if (format == TextureColor::Srgb) {
        for (channel in 0..3) {
            u64 dst = color_result(result, channel);
            u64 value = color_srgb(host, dst);
            color_write(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, dst, value);
        }
        return;
    }
    if (format == TextureColor::R8 || format == TextureColor::R16) {
        u64 red;
        if (format == TextureColor::R16) {
            red = color_binary16(host, raw);
        } else {
            u64 value = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, raw, 0u64);
            red = color_op(host, SampleOpcode(OP_BINARY, 3), BuiltinScalar::F32, value, color_float(host, 255.0));
        }
        color_write(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, color_result(result, 0), red);
        for (channel in 1..4) {
            u64 bits = channel == 3 ? 0x3f800000u64 : 0u64;
            color_write(host, SampleOpcode(OP_CONSTANT, 0), BuiltinScalar::F32, color_result(result, channel), bits);
        }
        return;
    }

    u32 channels = format == TextureColor::Rg16 ? 2 : (format == TextureColor::Rg11B10 ? 3 : 4);
    u32 offset = 0;
    for (channel in 0..4) {
        u64 dst = color_result(result, channel);
        if (channel < channels) {
            u32 width = 8;
            if (format == TextureColor::Rg16) { width = 16; }
            if (format == TextureColor::Rgb10A2) { width = channel == 3 ? 2 : 10; }
            if (format == TextureColor::Rg11B10) { width = channel == 2 ? 10 : 11; }
            u64 shift = color_word(host, offset);
            offset += width;
            u64 shifted = color_op(host, SampleOpcode(OP_BINARY, 17), BuiltinScalar::U32, raw, shift);
            u32 mask = (1 << width) - 1;
            u64 component = color_op(host, SampleOpcode(OP_BINARY, 13), BuiltinScalar::U32, shifted, color_word(host, mask));
            u64 value;
            if (format == TextureColor::Rg11B10) {
                u32 mantissa = width - 5;
                value = color_unsigned_float(host, component, mantissa, (1 << mantissa) - 1);
            } else {
                value = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, component, 0u64);
                value = color_op(host, SampleOpcode(OP_BINARY, 3), BuiltinScalar::F32, value, color_float(host, f32(mask)));
            }
            color_write(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, dst, value);
        } else {
            u64 bits = channel == 3 ? 0x3f800000u64 : 0u64;
            color_write(host, SampleOpcode(OP_CONSTANT, 0), BuiltinScalar::F32, dst, bits);
        }
    }
}

SampleRegisters sample_values(u64 r, u64 g, u64 b, u64 a) on cpu {
    return SampleRegisters(array<u64,4>(r, g, b, a));
}

void sample_block(SampleBuilder host, SampleBlock block) on cpu {
    unsafe_position<SampleCursor>(host.cursor).block = block;
}

void sample_append(SampleBuilder host, SampleBlock source) on cpu requires nonzero(host.storage.append) {
    address output = sample_target(host, unsafe_position<SampleCursor>(host.cursor).block);
    host.storage.append(output, sample_target(host, source));
}

void sample_branch(SampleBuilder host, u64 test, SampleBlock yes, SampleBlock no) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.take) {
    address output = sample_target(host, unsafe_position<SampleCursor>(host.cursor).block);
    SampleHost storage = host.storage;
    write_branch(storage.scratch,test,NativeBlocks(sample_target(host,yes),sample_target(host,no),storage.block_bytes,storage.take));
    storage.emit(storage.context,output,storage.scratch);
}

u64 sample_read_at(SampleBuilder host, SampleOpcode opcode, u32 dimensions, u64 level,
    SampleRegisters coordinate, SampleRegisters result) on cpu
    requires nonzero(host.storage.register) requires nonzero(host.storage.emit)
    requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) {
    SampleHost storage = host.storage;
    address raw = storage.scratch;
    u64 data = address_bits(raw) + 8u64;
    u64 dst = 0u64;
    unsafe_position<u32>(raw) = opcode.tag;
    if (opcode.tag == OP_TEXTURE_SIZE) {
        storage.copy_registers(unsafe_address(data),address_of(result),u64(dimensions));
        data += storage.register_bytes;
        storage.texture(storage.context,unsafe_address(data));
        unsafe_position<u64>(unsafe_address(data + storage.texture_bytes)) = level;
    } else {
        if (opcode.tag == OP_TEXTURE_READ) {
            dst = sample_register(host,BuiltinScalar::U32);
            unsafe_position<u64>(unsafe_address(data)) = dst;
            data += 8u64;
        } else {
            unsafe_position<SampleRegisters>(unsafe_address(data)) = result;
            data += size_of<SampleRegisters>();
        }
        storage.texture(storage.context,unsafe_address(data));
        data += storage.texture_bytes;
        storage.copy_registers(unsafe_address(data),address_of(coordinate),u64(dimensions));
        data += storage.register_bytes;
        unsafe_position<u64>(unsafe_address(data)) = level;
        if (opcode.tag == OP_TEXTURE_READ) {
            unsafe_position<u8>(unsafe_address(data + 8u64)) = u8(opcode.operation);
        }
    }
    storage.emit(storage.context,sample_target(host,unsafe_position<SampleCursor>(host.cursor).block),raw);
    return dst;
}

u64 sample_equal(SampleBuilder host, u64 value, u32 tag) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    return color_op(host, SampleOpcode(OP_BINARY, 7), BuiltinScalar::Bool, value, color_word(host, tag));
}

SampleRegisters sample_texel(SampleBuilder host, SampleRegisters coordinate, u32 dimensions, u64 level, u64 format) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) requires nonzero(host.storage.append) requires nonzero(host.storage.take) {
    u64 r = sample_register(host, BuiltinScalar::F32);
    u64 g = sample_register(host, BuiltinScalar::F32);
    u64 b = sample_register(host, BuiltinScalar::F32);
    u64 a = sample_register(host, BuiltinScalar::F32);
    SampleRegisters result = sample_values(r, g, b, a);
    u64 floating = sample_equal(host, format, 0);
    sample_block(host, SampleBlock::FloatArm);
    sample_read_at(host, SampleOpcode(OP_TEXTURE_FETCH, 0), dimensions, level, coordinate, result);

    sample_block(host, SampleBlock::FormatTest);
    u64 single = sample_equal(host, format, 3);
    sample_block(host, SampleBlock::ByteArm);
    u64 raw = sample_read_at(host, SampleOpcode(OP_TEXTURE_READ, 1), dimensions, level, coordinate, result);
    texture_color(TextureColor::R8, raw, address_of(result), host);

    sample_block(host, SampleBlock::PackedArm);
    raw = sample_read_at(host, SampleOpcode(OP_TEXTURE_READ, 4), dimensions, level, coordinate, result);
    sample_block(host, SampleBlock::PreviousArm);
    texture_color(TextureColor::Rgba8, raw, address_of(result), host);
    array<TextureColor,3> packed = array<TextureColor,3>(TextureColor::Rg16, TextureColor::Rgb10A2, TextureColor::Rg11B10);
    for (index in 0..3) {
        TextureColor kind = packed[index];
        sample_block(host, SampleBlock::FormatArm);
        texture_color(kind, raw, address_of(result), host);
        sample_block(host, SampleBlock::FormatChoice);
        u64 test = sample_equal(host, format, u32(kind));
        sample_branch(host, test, SampleBlock::FormatArm, SampleBlock::PreviousArm);
        sample_block(host, SampleBlock::PreviousArm);
        sample_append(host, SampleBlock::FormatChoice);
    }

    sample_block(host, SampleBlock::PackedArm);
    sample_append(host, SampleBlock::PreviousArm);
    u64 encoded = sample_equal(host, format, 2);
    sample_block(host, SampleBlock::SrgbArm);
    texture_color(TextureColor::Srgb, 0u64, address_of(result), host);
    sample_block(host, SampleBlock::PackedArm);
    sample_branch(host, encoded, SampleBlock::SrgbArm, SampleBlock::Empty);

    sample_block(host, SampleBlock::FormatArm);
    raw = sample_read_at(host, SampleOpcode(OP_TEXTURE_READ, 2), dimensions, level, coordinate, result);
    texture_color(TextureColor::R16, raw, address_of(result), host);
    sample_block(host, SampleBlock::FormatChoice);
    u64 half = sample_equal(host, format, u32(TextureColor::R16));
    sample_branch(host, half, SampleBlock::FormatArm, SampleBlock::PackedArm);
    sample_block(host, SampleBlock::FormatTest);
    sample_branch(host, single, SampleBlock::ByteArm, SampleBlock::FormatChoice);
    sample_block(host, SampleBlock::Output);
    sample_branch(host, floating, SampleBlock::FloatArm, SampleBlock::FormatTest);
    return result;
}

struct SampleAxis { u64 first; u64 next; u64 weight; };

struct SampleConstants { u64 one; u64 zero_i; u64 zero_u; u64 zero; u64 half; };

u64 sample_min_index(SampleBuilder host, BuiltinScalar scalar, u64 a, u64 b) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    u64 test = color_op(host, SampleOpcode(OP_BINARY, 9), BuiltinScalar::Bool, a, b);
    return color_select(host, test, a, b, scalar);
}

SampleAxis sample_axis(SampleBuilder host, SampleConstants k, u64 coordinate, u64 dimension, u64 address_mode, u32 bit) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    // Integer texel addressing stays in 64 bits even when the normalized
    // coordinate or the converted dimension rounds at an edge.
    u64 size = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::I64, dimension, 0u64);
    u64 last = color_op(host, SampleOpcode(OP_BINARY, 5), BuiltinScalar::I64, size, k.one);
    u64 size_float = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, dimension, 0u64);
    u64 scaled = color_op(host, SampleOpcode(OP_BINARY, 2), BuiltinScalar::F32, coordinate, size_float);
    u64 centered = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, scaled, k.half);
    u64 positive = color_op(host, SampleOpcode(OP_MATH, 11), BuiltinScalar::F32, centered, k.zero);
    u64 at = color_op(host, SampleOpcode(OP_MATH, 10), BuiltinScalar::F32, positive, size_float);
    u64 raw = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::I64, at, 0u64);
    u64 clamped = sample_min_index(host, BuiltinScalar::I64, raw, last);
    u64 base = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, raw, 0u64);
    u64 weight_clamped = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, at, base);
    u64 adjacent = color_op(host, SampleOpcode(OP_BINARY, 4), BuiltinScalar::I64, raw, k.one);
    u64 clamped_next = sample_min_index(host, BuiltinScalar::I64, adjacent, last);

    u64 floor = color_op(host, SampleOpcode(OP_MATH, 1), BuiltinScalar::F32, coordinate, coordinate);
    u64 unit = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, coordinate, floor);
    scaled = color_op(host, SampleOpcode(OP_BINARY, 2), BuiltinScalar::F32, unit, size_float);
    centered = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, scaled, k.half);
    base = color_op(host, SampleOpcode(OP_MATH, 1), BuiltinScalar::F32, centered, centered);
    u64 index = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::I64, base, 0u64);
    u64 negative = color_op(host, SampleOpcode(OP_BINARY, 9), BuiltinScalar::Bool, index, k.zero_i);
    u64 at_limit = color_op(host, SampleOpcode(OP_BINARY, 12), BuiltinScalar::Bool, index, size);
    u64 reduced = color_op(host, SampleOpcode(OP_BINARY, 5), BuiltinScalar::I64, index, size);
    u64 wrapped = color_select(host, at_limit, reduced, index, BuiltinScalar::I64);
    wrapped = color_select(host, negative, last, wrapped, BuiltinScalar::I64);
    u64 next_index = color_op(host, SampleOpcode(OP_BINARY, 4), BuiltinScalar::I64, wrapped, k.one);
    u64 at_end = color_op(host, SampleOpcode(OP_BINARY, 7), BuiltinScalar::Bool, wrapped, last);
    u64 wrapped_next = color_select(host, at_end, k.zero_i, next_index, BuiltinScalar::I64);
    u64 weight = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, centered, base);
    u64 flag = color_op(host, SampleOpcode(OP_BINARY, 13), BuiltinScalar::U32, address_mode, color_word(host, bit));
    u64 repeat = color_op(host, SampleOpcode(OP_BINARY, 8), BuiltinScalar::Bool, flag, k.zero_u);
    u64 first = color_select(host, repeat, wrapped, clamped, BuiltinScalar::I64);
    u64 next = color_select(host, repeat, wrapped_next, clamped_next, BuiltinScalar::I64);
    u64 amount = color_select(host, repeat, weight, weight_clamped, BuiltinScalar::F32);
    return SampleAxis(first, next, amount);
}

u64 sample_lerp(SampleBuilder host, u64 a, u64 b, u64 weight) on cpu requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    u64 difference = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, b, a);
    u64 scaled = color_op(host, SampleOpcode(OP_BINARY, 2), BuiltinScalar::F32, difference, weight);
    return color_op(host, SampleOpcode(OP_BINARY, 0), BuiltinScalar::F32, a, scaled);
}

SampleRegisters sample_blend(SampleBuilder host, read SampleRegisters a, read SampleRegisters b, u64 weight) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) {
    SampleRegisters result = sample_values(0u64, 0u64, 0u64, 0u64);
    for (channel in 0..4) {
        result.values[channel] = sample_lerp(host, a.values[channel], b.values[channel], weight);
    }
    return result;
}

SampleRegisters sample_level(SampleBuilder host, read SampleRegisters coordinate, u32 dimensions, u64 level, u64 address_mode, u64 format) on cpu
    requires nonzero(host.storage.emit) requires nonzero(host.storage.texture) requires nonzero(host.storage.copy_registers) requires nonzero(host.storage.register) requires nonzero(host.storage.append) requires nonzero(host.storage.take) {
    bool volume = dimensions == 3;
    u64 width = sample_register(host, BuiltinScalar::U32);
    u64 height = sample_register(host, BuiltinScalar::U32);
    u64 depth = volume ? sample_register(host, BuiltinScalar::U32) : 0u64;
    SampleRegisters sizes = sample_values(width, height, depth, 0u64);
    sample_read_at(host, SampleOpcode(OP_TEXTURE_SIZE, 0), dimensions, level, coordinate, sizes);
    u64 one = color_op(host, SampleOpcode(OP_CONSTANT, 0), BuiltinScalar::I64, 1u64, 0u64);
    u64 zero_i = color_op(host, SampleOpcode(OP_CONSTANT, 0), BuiltinScalar::I64, 0u64, 0u64);
    u64 zero_u = color_word(host, 0);
    u64 zero = color_float(host, 0.0);
    u64 half = color_float(host, 0.5);
    SampleConstants constants = SampleConstants(one, zero_i, zero_u, zero, half);
    SampleAxis x = sample_axis(host, constants, coordinate.values[0], width, address_mode, 1);
    SampleAxis y = sample_axis(host, constants, coordinate.values[1], height, address_mode, 2);
    SampleAxis z = SampleAxis(0u64, 0u64, 0u64);
    if (volume) {
        z = sample_axis(host, constants, coordinate.values[2], depth, address_mode, 4);
    }

    SampleRegisters a = sample_texel(host, sample_values(x.first, y.first, z.first, 0u64), dimensions, level, format);
    SampleRegisters b = sample_texel(host, sample_values(x.next, y.first, z.first, 0u64), dimensions, level, format);
    SampleRegisters c = sample_texel(host, sample_values(x.first, y.next, z.first, 0u64), dimensions, level, format);
    SampleRegisters d = sample_texel(host, sample_values(x.next, y.next, z.first, 0u64), dimensions, level, format);
    if (volume) {
        SampleRegisters e = sample_texel(host, sample_values(x.first, y.first, z.next, 0u64), dimensions, level, format);
        SampleRegisters f = sample_texel(host, sample_values(x.next, y.first, z.next, 0u64), dimensions, level, format);
        SampleRegisters g = sample_texel(host, sample_values(x.first, y.next, z.next, 0u64), dimensions, level, format);
        SampleRegisters h = sample_texel(host, sample_values(x.next, y.next, z.next, 0u64), dimensions, level, format);
        SampleRegisters ab = sample_blend(host, a, b, x.weight);
        SampleRegisters cd = sample_blend(host, c, d, x.weight);
        SampleRegisters ef = sample_blend(host, e, f, x.weight);
        SampleRegisters gh = sample_blend(host, g, h, x.weight);
        SampleRegisters lower = sample_blend(host, ab, cd, y.weight);
        SampleRegisters upper = sample_blend(host, ef, gh, y.weight);
        return sample_blend(host, lower, upper, z.weight);
    }
    SampleRegisters ab = sample_blend(host, a, b, x.weight);
    SampleRegisters cd = sample_blend(host, c, d, x.weight);
    return sample_blend(host, ab, cd, y.weight);
}

u64 lower_texture_sample_ir(Span coordinate, u64 lod, Span result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.register) requires nonzero(storage.emit) requires nonzero(storage.texture) requires nonzero(storage.copy_registers)
    requires nonzero(storage.append) requires nonzero(storage.take) {
    u32 dimensions = u32(coordinate.count);
    SampleCursor cursor = SampleCursor(first_register, SampleBlock::Output);
    SampleBuilder host = SampleBuilder(storage, address_of(cursor));
    u64 x = word_at(coordinate, 0u64);
    u64 y = word_at(coordinate, 1u64);
    u64 z = dimensions == 3 ? word_at(coordinate, 2u64) : 0u64;
    SampleRegisters point = sample_values(x, y, z, 0u64);

    u64 zero = color_float(host, 0.0);
    u64 one = color_word(host, 1);
    u64 levels = sample_register(host, BuiltinScalar::U32);
    u64 address_mode = sample_register(host, BuiltinScalar::U32);
    u64 format = sample_register(host, BuiltinScalar::U32);
    color_write(host, SampleOpcode(OP_TEXTURE_FORMAT, 0), BuiltinScalar::U32, format, 0u64);
    color_write(host, SampleOpcode(OP_TEXTURE_ADDRESS, 0), BuiltinScalar::U32, address_mode, 0u64);
    color_write(host, SampleOpcode(OP_TEXTURE_LEVELS, 0), BuiltinScalar::U32, levels, 0u64);

    u64 last = color_op(host, SampleOpcode(OP_BINARY, 5), BuiltinScalar::U32, levels, one);
    u64 last_float = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, last, 0u64);
    u64 positive = color_op(host, SampleOpcode(OP_MATH, 11), BuiltinScalar::F32, lod, zero);
    u64 clamped = color_op(host, SampleOpcode(OP_MATH, 10), BuiltinScalar::F32, positive, last_float);
    u64 first = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::U32, clamped, 0u64);
    u64 first_float = color_op(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, first, 0u64);
    u64 fraction = color_op(host, SampleOpcode(OP_BINARY, 1), BuiltinScalar::F32, clamped, first_float);
    u64 adjacent = color_op(host, SampleOpcode(OP_BINARY, 4), BuiltinScalar::U32, first, one);
    u64 next = sample_min_index(host, BuiltinScalar::U32, adjacent, last);
    SampleRegisters a = sample_level(host, point, dimensions, first, address_mode, format);
    SampleRegisters b = sample_level(host, point, dimensions, next, address_mode, format);
    for (channel in 0..4) {
        u64 value = sample_lerp(host, a.values[channel], b.values[channel], fraction);
        color_write(host, SampleOpcode(OP_CAST, 0), BuiltinScalar::F32, word_at(result, u64(channel)), value);
    }
    return cursor.next;
}

// Borrows the assigned locations and 248 writable bytes from the scalar body.
u64 emit_texture_access(View access, ScalarBodyHost host, address output) on cpu
    requires nonzero(host.addresses.values.ir.inspect) {
    ScalarValueHost values = host.addresses.values;
    View texture = values.ir.inspect(access.left);
    u64 start = address_bits(output);
    u64 cursor = start;
    if (texture.first.count == 0u64) {
        usize slot = host.buffer_count + texture_slot_count(host.textures, texture.a, values.ir);
        cursor = texture_table_at(cursor, slot * u64(host.addresses.buffer_bytes));
    } else {
        usize parameter = indexed_pair_word(texture.first, 0u64);
        MoveEncoding binding = copy_scalar_move(move_gpr(u8(15)), scalar_position(values.positions, parameter), 8, false, output);
        cursor += binding.length;
    }
    if (texture.second.count != 0u64) {
        usize index = indexed_pair_word(texture.second, 0u64);
        ScalarEncoding scalar = register_encoding(values.registers, index);
        MoveEncoding moved = copy_scalar_move(move_gpr(u8(0)), scalar_position(values.positions, index),
            scalar.width / 8, scalar.kind == ScalarKind::Signed, unsafe_address(cursor));
        cursor += moved.length;
        cursor += offset_address(host.addresses.buffer_bytes, unsafe_address(cursor));
    }
    u32 tag = access.tag;
    if (tag == OP_TEXTURE_BINDING_ADDRESS) {
        MoveEncoding binding = copy_scalar_move(scalar_position(values.positions, access.a), move_gpr(u8(15)), 8, false,
            unsafe_address(cursor));
        return cursor + binding.length - start;
    }
    bool raw = tag == OP_TEXTURE_READ;
    bool fetch = tag == OP_TEXTURE_FETCH;
    bool size = tag == OP_TEXTURE_SIZE;
    if (raw || fetch) {
        usize level = raw ? access.b : access.a;
        Span coordinates = raw ? access.first : access.second;
        u32 bytes = raw ? u32(access.c) : 16;
        cursor = texture_level_at(cursor, scalar_position(values.positions, level));
        cursor = texture_texel_at(cursor, coordinates, values, bytes);
        if (bytes < 4) {
            MoveLocation pixel = MoveLocation(0u64, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
            cursor = load_extended(cursor, u8(0), pixel, bytes, false);
            MoveEncoding value = copy_scalar_move(scalar_position(values.positions, access.a), move_gpr(u8(0)), 4, false,
                unsafe_address(cursor));
            return cursor + value.length - start;
        }
    } else if (size) {
        cursor = texture_level_at(cursor, scalar_position(values.positions, access.a));
    } else {
        cursor = texture_descriptor_at(cursor);
    }
    if (size || fetch) {
        u64 i = 0u64;
        while (i < u64(access.first.count)) {
            MoveLocation dst = scalar_position(values.positions, indexed_pair_word(access.first, i));
            MoveLocation field = MoveLocation(i * 4u64, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
            cursor += read_scalar_move(dst, field, 4, false, false, unsafe_address(cursor));
            i += 1u64;
        }
    } else {
        u64 offset = tag == OP_TEXTURE_ADDRESS ? 4u64 : (tag == OP_TEXTURE_FORMAT ? 16u64 : 0u64);
        MoveLocation field = MoveLocation(offset, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
        cursor += read_scalar_move(scalar_position(values.positions, access.a), field, 4, false, false, unsafe_address(cursor));
    }
    return cursor - start;
}
