module bootstrap.spirv_ops;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import codec.type_layout;

u32 comparison_opcode(BinaryOperation operation, ScalarDefinition scalar) on cpu {
    bool floating = scalar.opcode == 22;
    bool signed = scalar.signed != 0;
    if (operation == BinaryOperation::Equal) { return floating ? 180 : (scalar.opcode == 20 ? 164 : 170); }
    if (operation == BinaryOperation::NotEqual) { return floating ? 183 : (scalar.opcode == 20 ? 165 : 171); }
    if (operation == BinaryOperation::Less) { return floating ? 184 : (signed ? 177 : 176); }
    if (operation == BinaryOperation::Greater) { return floating ? 186 : (signed ? 173 : 172); }
    if (operation == BinaryOperation::LessEqual) { return floating ? 188 : (signed ? 179 : 178); }
    return floating ? 190 : (signed ? 175 : 174);
}

u32 binary_opcode(BinaryOperation operation, ScalarDefinition scalar) on cpu {
    bool floating = scalar.opcode == 22;
    if (operation == BinaryOperation::Add) { return floating ? 129 : 128; }
    if (operation == BinaryOperation::Subtract) { return floating ? 131 : 130; }
    if (operation == BinaryOperation::Multiply) { return floating ? 133 : 132; }
    if (operation == BinaryOperation::Divide) { return 136; }
    if (operation == BinaryOperation::And) { return 199; }
    if (operation == BinaryOperation::Or) { return 197; }
    if (operation == BinaryOperation::Xor) { return 198; }
    if (operation == BinaryOperation::ShiftLeft) { return 196; }
    if (operation == BinaryOperation::ShiftRight) { return 194; }
    if (operation == BinaryOperation::ShiftRightSigned) { return 195; }
    return comparison_opcode(operation, scalar);
}

ScalarWords scalar_binary(BinaryEmission input, ScalarHost host) on cpu {
    ScalarDefinition scalar = scalar_definition(input.scalar);
    u32 opcode = binary_opcode(input.operation, scalar);
    u32 mask = 0;
    u32 masked = 0;
    if (input.operation == BinaryOperation::ShiftLeft || input.operation == BinaryOperation::ShiftRight ||
        input.operation == BinaryOperation::ShiftRightSigned) {
        mask = shader_constant(host.streams, input.scalar, u64(scalar.width - 1));
        masked = shader_ids(host.streams, 1);
    }
    bool decorate = scalar.opcode == 22 && u32(input.operation) <= u32(BinaryOperation::Divide);
    ScalarStreams streams = reserve_scalar_words(host.streams, masked == 0 ? 5u64 : 10u64, decorate ? 3u64 : 0u64);
    u64 at = 0u64;
    u32 right = input.right;
    if (masked != 0) {
        at = words_four(streams.body, at, 199, input.result_type, masked, right, mask);
        right = masked;
    }
    at = words_four(streams.body, at, opcode, input.result_type, input.result, input.left, right);
    if (decorate) {
        return ScalarWords(at, flag_decoration(streams.decorations, 0u64, FlagDecoration::NoContraction, input.result));
    }
    return ScalarWords(at, 0u64);
}

CollectiveWords collective_pair(CollectivePair input, address body, address decorations) on cpu {
    CollectiveOperation operation = input.operation;
    ScalarDefinition scalar = scalar_definition(input.scalar);
    u32 next = input.next;
    if (operation == CollectiveOperation::Sum && scalar.opcode == 22) {
        u32 left = next;
        u32 right = next + 1;
        u32 value = next + 2;
        u32 sum = next + 3;
        u64 at = words_three(body, 0u64, 124, input.value_type, left, input.left);
        at = words_three(body, at, 124, input.value_type, right, input.right);
        at = words_four(body, at, binary_opcode(BinaryOperation::Add, scalar), input.value_type, sum, left, right);
        at = words_three(body, at, 124, input.raw_type, value, sum);
        u64 decorated = flag_decoration(decorations, 0u64, FlagDecoration::NoContraction, sum);
        return CollectiveWords(at, decorated, next + 4, value);
    }

    if (operation == CollectiveOperation::Min || operation == CollectiveOperation::Max) {
        u64 at = 0u64;
        u32 left = input.left;
        u32 right = input.right;
        if (input.value_type != input.raw_type) {
            left = next;
            right = next + 1;
            next += 2;
            at = words_three(body, at, 124, input.value_type, left, input.left);
            at = words_three(body, at, 124, input.value_type, right, input.right);
        }
        BinaryOperation comparison = operation == CollectiveOperation::Min
            ? BinaryOperation::Less : BinaryOperation::Greater;
        u32 value = next;
        u32 choose = next + 1;
        at = words_four(body, at, comparison_opcode(comparison, scalar), input.bool_type, choose, left, right);
        at = select_words(body, at, input.raw_type, value, choose, input.left, input.right);
        return CollectiveWords(at, 0u64, next + 2, value);
    }

    BinaryOperation binary = BinaryOperation::Add;
    if (operation == CollectiveOperation::BitAnd) { binary = BinaryOperation::And; }
    if (operation == CollectiveOperation::BitOr) { binary = BinaryOperation::Or; }
    if (operation == CollectiveOperation::BitXor) { binary = BinaryOperation::Xor; }
    u64 at = words_four(body, 0u64, binary_opcode(binary, scalar), input.raw_type, next, input.left, input.right);
    return CollectiveWords(at, 0u64, next + 1, next);
}

u32 cast_opcode(BuiltinScalar from, BuiltinScalar to, ScalarDefinition source, ScalarDefinition target) on cpu {
    if (source.opcode == 22) {
        if (target.opcode == 21) { return target.signed != 0 ? 110 : 109; }
        return from == to ? 83 : 115;
    }
    if (target.opcode == 22) { return source.signed != 0 ? 111 : 112; }
    if (source.width != target.width) { return source.signed != 0 ? 114 : 113; }
    return 124;
}

ScalarWords scalar_cast(CastEmission input, ScalarHost host) on cpu {
    if (input.from == BuiltinScalar::Bool) {
        u64 one_bits = input.to == BuiltinScalar::F32 ? 0x3f800000u64 :
            input.to == BuiltinScalar::F64 ? 0x3ff0000000000000u64 : 1u64;
        u32 one = shader_constant(host.streams, input.to, one_bits);
        u32 zero = shader_constant(host.streams, input.to, 0u64);
        address body = reserve_scalar_words(host.streams, 6u64, 0u64).body;
        u64 words = select_words(body, 0u64, input.result_type, input.result, input.value, one, zero);
        return ScalarWords(words, 0u64);
    }
    ScalarDefinition source = scalar_definition(input.from);
    if (input.to == BuiltinScalar::Bool) {
        u32 zero = shader_constant(host.streams, input.from, 0u64);
        address body = reserve_scalar_words(host.streams, 5u64, 0u64).body;
        u64 words = words_four(body, 0u64, source.opcode == 22 ? 183 : 171,
            input.result_type, input.result, input.value, zero);
        return ScalarWords(words, 0u64);
    }
    ScalarDefinition target = scalar_definition(input.to);
    address body = reserve_scalar_words(host.streams, 4u64, 0u64).body;
    u64 words = words_three(body, 0u64, cast_opcode(input.from, input.to, source, target),
        input.result_type, input.result, input.value);
    return ScalarWords(words, 0u64);
}

struct DivisionEmission {
    u32 integer_type; u32 magnitude_type; u32 numerator; u32 denominator;
    u32 quotient; u32 remainder; u32 sign_shift; u32 next;
};

struct DivisionWords { u32 body; u32 next; };

struct SignedMagnitude { u64 end; u32 value; u32 sign; u32 next; };

SignedMagnitude emit_magnitude(address body, u64 at, DivisionEmission input, u32 value, u32 next) on cpu {
    u32 sign = next;
    u32 flipped = next + 1;
    u32 magnitude = next + 2;
    u32 bits = next + 3;
    u32 type = input.integer_type;
    u64 end = words_four(body, at, 195, type, sign, value, input.sign_shift);
    end = words_four(body, end, 198, type, flipped, value, sign);
    end = words_four(body, end, 130, type, magnitude, flipped, sign);
    end = words_three(body, end, 124, input.magnitude_type, bits, magnitude);
    return SignedMagnitude(end, bits, sign, next + 4);
}

DivisionWords emit_signed_division_result(address body, DivisionWords cursor, DivisionEmission input,
    SignedMagnitude numerator, SignedMagnitude denominator, u32 result, bool quotient) on cpu {
    u32 raw = cursor.next;
    u32 signed = raw + 1;
    u32 next = signed + 1;
    u32 type = input.integer_type;
    u64 at = words_four(body, u64(cursor.body), quotient ? 134 : 137,
        input.magnitude_type, raw, numerator.value, denominator.value);
    at = words_three(body, at, 124, type, signed, raw);
    u32 sign = numerator.sign;
    if (quotient) {
        sign = next;
        next += 1;
        at = words_four(body, at, 198, type, sign, numerator.sign, denominator.sign);
    }
    u32 flipped = next;
    at = words_four(body, at, 198, type, flipped, signed, sign);
    at = words_four(body, at, 130, type, result, flipped, sign);
    return DivisionWords(u32(at), next + 1);
}

DivisionWords encode_integer_division(DivisionEmission input, address body) on cpu {
    if (input.sign_shift == 0) {
        u64 at = 0u64;
        if (input.quotient != 0) {
            at = words_four(body, at, 134, input.integer_type, input.quotient, input.numerator, input.denominator);
        }
        if (input.remainder != 0) {
            at = words_four(body, at, 137, input.integer_type, input.remainder, input.numerator, input.denominator);
        }
        return DivisionWords(u32(at), input.next);
    }

    // Unsigned magnitudes represent signed MIN exactly. Restore quotient and
    // remainder signs separately so the remainder follows the numerator.
    SignedMagnitude numerator = emit_magnitude(body, 0u64, input, input.numerator, input.next);
    SignedMagnitude denominator = emit_magnitude(body, numerator.end, input, input.denominator, numerator.next);
    DivisionWords cursor = DivisionWords(u32(denominator.end), denominator.next);
    if (input.quotient != 0) {
        cursor = emit_signed_division_result(body, cursor, input, numerator, denominator, input.quotient, true);
    }
    if (input.remainder != 0) {
        cursor = emit_signed_division_result(body, cursor, input, numerator, denominator, input.remainder, false);
    }
    return cursor;
}

// Zero operand ID selects an immediate divisor or an absent output.
ScalarWords scalar_division(ScalarDivision input, ScalarHost host) on cpu {
    ScalarDefinition type = scalar_definition(input.scalar);
    u32 denominator = input.denominator;
    if (denominator == 0) { denominator = shader_constant(host.streams, input.scalar, input.immediate); }
    u32 sign_shift = 0;
    if (type.signed != 0) { sign_shift = shader_constant(host.streams, input.scalar, u64(type.width - 1)); }
    u32 integer_type = shader_scalar_id(host.streams, input.scalar);
    u32 magnitude_type = shader_scalar_id(host.streams, unsigned_scalar(type.width));
    u32 next = shader_next_id(host.streams);
    address body = reserve_scalar_words(host.streams, sign_shift == 0 ? 10u64 : 81u64, 0u64).body;
    DivisionEmission lowered = DivisionEmission(integer_type, magnitude_type, input.numerator,
        denominator, input.quotient, input.remainder, sign_shift, next);
    DivisionWords words = encode_integer_division(lowered, body);
    shader_ids(host.streams, words.next - next);
    return ScalarWords(u64(words.body), 0u64);
}

ScalarWords float_sign(BuiltinScalar scalar, u32 type, u32 result, u32 value, bool negate, ScalarHost host) on cpu {
    u32 width = scalar_definition(scalar).width;
    u64 sign = 1u64 << u64(width - 1);
    BuiltinScalar raw = unsigned_scalar(width);
    u32 raw_type = shader_scalar_id(host.streams, raw);
    u32 mask = shader_constant(host.streams, raw, negate ? sign : sign - 1u64);
    u32 bits = shader_ids(host.streams, 2);
    u32 changed = bits + 1;
    address body = reserve_scalar_words(host.streams, 13u64, 0u64).body;
    u64 at = words_three(body, 0u64, 124, raw_type, bits, value);
    at = words_four(body, at, negate ? 198 : 199, raw_type, changed, bits, mask);
    return ScalarWords(words_three(body, at, 124, type, result, changed), 0u64);
}

ScalarWords scalar_unary(UnaryEmission input, ScalarHost host) on cpu {
    if (input.operation == ShaderUnaryOperation::FloatNegate) {
        return float_sign(input.scalar, input.result_type, input.result, input.value, true, host);
    }
    if (input.operation == ShaderUnaryOperation::UnsignedNegate) {
        u32 zero = shader_constant(host.streams, input.scalar, 0u64);
        address body = reserve_scalar_words(host.streams, 5u64, 0u64).body;
        return ScalarWords(words_four(body, 0u64, 130, input.result_type, input.result, zero, input.value), 0u64);
    }
    u32 opcode = input.operation == ShaderUnaryOperation::SignedNegate ? 126 :
        input.operation == ShaderUnaryOperation::LogicalNot ? 168 :
        input.operation == ShaderUnaryOperation::BitNot ? 200 : 124;
    address body = reserve_scalar_words(host.streams, 4u64, 0u64).body;
    return ScalarWords(words_three(body, 0u64, opcode, input.result_type, input.result, input.value), 0u64);
}

u32 math_opcode(MathOperation operation) on cpu {
    if (operation == MathOperation::Floor) { return 8; }
    if (operation == MathOperation::Ceil) { return 9; }
    if (operation == MathOperation::Sin) { return 13; }
    if (operation == MathOperation::Cos) { return 14; }
    if (operation == MathOperation::Pow) { return 26; }
    if (operation == MathOperation::Exp) { return 27; }
    if (operation == MathOperation::Log) { return 28; }
    if (operation == MathOperation::Exp2) { return 29; }
    if (operation == MathOperation::Log2) { return 30; }
    if (operation == MathOperation::Sqrt) { return 31; }
    if (operation == MathOperation::Min) { return 37; }
    return 40;
}

// A zero right operand denotes unary math. Zero body words report unsupported f64 math.
ScalarWords scalar_math(MathEmission input, ScalarHost host) on cpu {
    MathOperation op = input.operation;
    if (input.scalar == BuiltinScalar::F64 && (
        op == MathOperation::Sin || op == MathOperation::Cos || op == MathOperation::Pow ||
        op == MathOperation::Exp || op == MathOperation::Exp2 ||
        op == MathOperation::Log || op == MathOperation::Log2)) { return ScalarWords(0u64, 0u64); }
    if (input.operation == MathOperation::Abs) {
        return float_sign(input.scalar, input.result_type, input.result, input.left, false, host);
    }
    u32 length = input.right == 0 ? 6 : 7;
    address body = reserve_scalar_words(host.streams, u64(length), 0u64).body;
    put(body, 0u64, instruction(12, length));
    put(body, 1u64, input.result_type);
    put(body, 2u64, input.result);
    put(body, 3u64, input.extended_set);
    put(body, 4u64, math_opcode(input.operation));
    put(body, 5u64, input.left);
    if (length == 7) { put(body, 6u64, input.right); }
    return ScalarWords(u64(length), 0u64);
}

struct SubgroupArithmetic { u32 opcode; u32 group; };

SubgroupArithmetic subgroup_arithmetic(SubgroupOperation operation, BuiltinScalar scalar) on cpu {
    if (operation == SubgroupOperation::Sum || operation == SubgroupOperation::ExclusiveSum) {
        ScalarDefinition type = scalar_definition(scalar);
        return SubgroupArithmetic(type.opcode == 22 ? 350 : 349, operation == SubgroupOperation::ExclusiveSum ? 2 : 0);
    }
    if (operation == SubgroupOperation::Min || operation == SubgroupOperation::Max) {
        ScalarDefinition type = scalar_definition(scalar);
        u32 base = operation == SubgroupOperation::Min ? 353 : 356;
        u32 offset = type.signed != 0 ? 0 : (type.opcode == 21 ? 1 : 2);
        return SubgroupArithmetic(base + offset, 0);
    }
    if (operation == SubgroupOperation::BitAnd) { return SubgroupArithmetic(359, 0); }
    if (operation == SubgroupOperation::BitOr) { return SubgroupArithmetic(360, 0); }
    if (operation == SubgroupOperation::BitXor) { return SubgroupArithmetic(361, 0); }
    if (operation == SubgroupOperation::ExclusiveBitAnd) { return SubgroupArithmetic(359, 2); }
    if (operation == SubgroupOperation::ExclusiveBitOr) { return SubgroupArithmetic(360, 2); }
    return SubgroupArithmetic(361, 2);
}

void block_subgroup(View instruction, BlockValues values, BlockSubgroup group, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    ScalarHost stream = memory;
    address context = stream.context;
    BuiltinScalar scalar = values.scalar(context, instruction.a);
    u32 type = shader_scalar_id(stream.streams, scalar);
    u32 result = block_register(values.registers, instruction.a);
    u32 code = u32(instruction.c);
    if (code < 3) {
        u32 pointer = code == 0 ? group.lane : (code == 1 ? group.size : group.id);
        address body = reserve_scalar_words(stream.streams, 4u64, 0u64).body;
        finish_shader_body(memory.streams, words_three(body, 0u64, 61, type, result, pointer));
        return;
    }

    SubgroupOperation operation = SubgroupOperation(code);
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, 3u64);
    address body = reserve_scalar_words(stream.streams, 11u64, 0u64).body;
    if (operation == SubgroupOperation::Elect) {
        finish_shader_body(memory.streams, words_three(body, 0u64, 333, type, result, scope));
        return;
    }

    u32 value = block_register(values.registers, unsafe_position<usize>(instruction.first.data));
    u64 words;
    if (operation == SubgroupOperation::Any || operation == SubgroupOperation::All || operation == SubgroupOperation::BroadcastFirst) {
        u32 opcode = operation == SubgroupOperation::Any ? 335 : (operation == SubgroupOperation::All ? 334 : 338);
        words = words_four(body, 0u64, opcode, type, result, scope, value);
    } else if (operation == SubgroupOperation::Count || operation == SubgroupOperation::PrefixCount) {
        u32 ballot = shader_ids(stream.streams, 1);
        u32 mode = operation == SubgroupOperation::PrefixCount ? 2 : 0;
        u64 at = words_four(body, 0u64, 339, group.ballot_type, ballot, scope, value);
        words = words_five(body, at, 342, type, result, scope, mode, ballot);
    } else if (operation == SubgroupOperation::Shuffle || operation == SubgroupOperation::ShuffleXor ||
        operation == SubgroupOperation::ShuffleUp || operation == SubgroupOperation::ShuffleDown) {
        u32 opcode = 345 + code - u32(SubgroupOperation::Shuffle);
        u32 argument = block_register(values.registers, unsafe_position<usize>(instruction.second.data));
        words = words_five(body, 0u64, opcode, type, result, scope, value, argument);
    } else {
        SubgroupArithmetic arithmetic = subgroup_arithmetic(operation, scalar);
        words = words_five(body, 0u64, arithmetic.opcode, type, result, scope, arithmetic.group, value);
    }
    finish_shader_body(memory.streams, words);
}

TextureDeclaration use_texture(TextureSampling source, usize binding, address streams, u32 index_id) on cpu
    requires nonzero(source.declaration) {
    TextureDeclaration declaration = source.declaration(source.bindings, binding);
    if (source.used != address()) {
        usize first = unsafe_position<usize>(unsafe_address(address_bits(source.offsets) + binding * size_of<usize>()));
        usize count = declaration.arrayed == 0 ? 1u64 : usize(declaration.length);
        address index = shader_constant_by_id(unsafe_position<ShaderStreams>(streams).constants, index_id);
        if (index != address()) {
            first += usize(unsafe_position<ConstantSlot>(index).bits);
            count = 1u64;
        }
        usize end = first + count;
        while (first < end) {
            unsafe_position<u8>(unsafe_address(address_bits(source.used) + first)) = u8(1);
            first += 1u64;
        }
    }
    return declaration;
}

void block_texture_store(View store, View texture, BlockValues values, TextureSampling bindings) on cpu
    requires nonzero(bindings.declaration) {
    address streams = values.scalars.streams;
    ShaderResourceIds types = unsafe_position<ShaderStreams>(streams).resource_ids;
    ShaderResourceTable resources = unsafe_position<ShaderStreams>(streams).resources;
    let format = use_texture(bindings, texture.a, streams, 0).image_format;
    let image_type = format == TextureImageFormat::Rgba32f ? types.storage_rgba32f : types.storage_rgba8;
    let variable = block_register(resource_textures(resources), texture.a);
    let image = shader_ids(streams, 3);
    let coordinate = image + 1;
    let texel = image + 2;
    let body = shader_body_tail(streams, 20u64);
    u64 at = words_three(body, 0u64, 61, image_type, image, variable);
    at = words_four(body, at, 80, types.texel_coordinate, coordinate,
        block_span_register(values.registers, store.first, 0u64),
        block_span_register(values.registers, store.first, 1u64));
    put(body, at, instruction(80, 7));
    put(body, at + 1u64, types.vec4);
    put(body, at + 2u64, texel);
    for (component in 0..4) {
        put(body, at + 3u64 + u64(component),
            block_span_register(values.registers, store.second, u64(component)));
    }
    at = words_three(body, at + 7u64, 99, image, coordinate, texel);
    finish_shader_body(streams, at);
}

void block_texture_sample(View sample, View texture, BlockValues values, TextureSampling bindings) on cpu
    requires nonzero(bindings.declaration) {
    ScalarHost stream = values.scalars;
    address registers = values.registers;
    bool arrayed = texture.second.count != 0u64;
    u32 element = arrayed ? block_span_register(registers, texture.second, 0u64) : 0;
    bool volume = use_texture(bindings, texture.a, stream.streams, element).dimensions == 3;
    ShaderResourceIds types = unsafe_position<ShaderStreams>(stream.streams).resource_ids;
    ShaderResourceTable resources = unsafe_position<ShaderStreams>(stream.streams).resources;
    TextureObjectType type = volume ? types.sampled3 : types.sampled2;
    u32 coordinate_type = volume ? types.vec3 : types.vec2;
    u32 variable = block_register(resource_textures(resources), texture.a);
    u32 sampled = shader_ids(stream.streams, arrayed ? 5 : 3);
    u32 pointer = variable;
    u64 at = 0u64;
    u64 annotated = 0u64;
    ScalarStreams words = reserve_scalar_words(stream.streams, 46u64, arrayed ? 9u64 : 0u64);
    if (arrayed) {
        u32 index = sampled;
        pointer = sampled + 1;
        sampled += 2;
        u32 index_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
        at = words_three(words.body, at, 83, index_type, index, element);
        at = words_four(words.body, at, 65, type.pointer, pointer, variable, index);
        annotated = flag_decoration(words.decorations, annotated, FlagDecoration::NonUniform, index);
        annotated = flag_decoration(words.decorations, annotated, FlagDecoration::NonUniform, pointer);
        annotated = flag_decoration(words.decorations, annotated, FlagDecoration::NonUniform, sampled);
    }
    u32 coordinate = sampled + 1;
    u32 result = sampled + 2;
    at = words_three(words.body, at, 61, type.object, sampled, pointer);
    u32 x = block_span_register(registers, sample.second, 0u64);
    u32 y = block_span_register(registers, sample.second, 1u64);
    if (volume) {
        u32 z = block_span_register(registers, sample.second, 2u64);
        at = words_five(words.body, at, 80, coordinate_type, coordinate, x, y, z);
    } else {
        at = words_four(words.body, at, 80, coordinate_type, coordinate, x, y);
    }
    put(words.body, at, instruction(88, 7));
    put(words.body, at + 1u64, types.vec4);
    put(words.body, at + 2u64, result);
    put(words.body, at + 3u64, sampled);
    put(words.body, at + 4u64, coordinate);
    put(words.body, at + 5u64, 2);
    put(words.body, at + 6u64, block_register(registers, sample.a));
    at += 7u64;
    u32 component_type = shader_scalar_id(stream.streams, BuiltinScalar::F32);
    for (component in 0..4) {
        u32 dst = block_span_register(registers, sample.first, u64(component));
        at = words_four(words.body, at, 81, component_type, dst, result, component);
    }
    finish_scalar_words(values.scalars.streams, ScalarWords(at, annotated));
}


struct AtomicEmission {
    AtomicOperation operation;
    BuiltinScalar scalar;
    u32 result_type;
    u32 result;
    u32 pointer;
    u32 scope;
    u32 semantics;
    u32 value;
    u32 compare;
    u32 failure;
};

u32 atomic_update_opcode(AtomicOperation operation, BuiltinScalar scalar) on cpu {
    if (operation == AtomicOperation::Store || operation == AtomicOperation::Exchange) { return 229; }
    if (operation == AtomicOperation::Add || operation == AtomicOperation::Sub) {
        return 234 + u32(operation) - u32(AtomicOperation::Add);
    }
    if (operation == AtomicOperation::Min || operation == AtomicOperation::Max) {
        ScalarDefinition type = scalar_definition(scalar);
        return 237 + 2 * (u32(operation) - u32(AtomicOperation::Min)) - type.signed;
    }
    return 240 + u32(operation) - u32(AtomicOperation::And);
}

u64 atomic_instruction(AtomicEmission input, address body) on cpu {
    AtomicOperation operation = input.operation;
    if (operation == AtomicOperation::Load) {
        return words_five(body, 0u64, 227, input.result_type, input.result,
                          input.pointer, input.scope, input.semantics);
    }
    if (operation == AtomicOperation::Store && input.result == 0) {
        return words_four(body, 0u64, 228, input.pointer, input.scope, input.semantics, input.value);
    }
    bool compare_exchange = operation == AtomicOperation::CompareExchange;
    u32 length = compare_exchange ? 9 : 7;
    u32 opcode = compare_exchange ? 230 : atomic_update_opcode(operation, input.scalar);
    put(body, 0u64, instruction(opcode, length));
    put(body, 1u64, input.result_type);
    put(body, 2u64, input.result);
    put(body, 3u64, input.pointer);
    put(body, 4u64, input.scope);
    put(body, 5u64, input.semantics);
    if (compare_exchange) {
        put(body, 6u64, input.failure);
        put(body, 7u64, input.value);
        put(body, 8u64, input.compare);
    } else {
        put(body, 6u64, input.value);
    }
    return u64(length);
}

u32 atomic_memory_semantics(u32 order, u32 storage) on cpu {
    // Checked IR encodes Acquire in bit 0 and Release in bit 1.
    return order == 0 ? 0 : storage | (u32(1) << order);
}

u32 atomic_operand(BlockValues values, usize reg, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    BuiltinScalar scalar = values.scalar(memory.context, reg);
    return encode_raw_bits(scalar, block_register(values.registers, reg), memory);
}

u32 atomic_pointer(View instruction, View target, BlockHost emit, ScalarHost stream,
    BuiltinScalar unit, u32 index, u32 offset, bool workgroup) on cpu
    requires nonzero(emit.ir.inspect) {
    if (workgroup) {
        TileKey key = tile_key(emit.tile.tiles, target.a, u32(instruction.a), emit.ir);
        return tile_storage_pointer(emit.tile, key, index, offset, stream);
    }
    PageInputs page = block_dataset_page(emit.paging, stream.streams, target.a);
    page.index = index;
    page.word = u32(instruction.a);
    page.has_word = 1;
    page.extra = offset;
    PhysicalShape shape = PhysicalShape(unit, unit, u32(instruction.b), 1);
    return locate_scalar(page, shape, stream).pointer;
}

struct AtomicArguments { u32 result; u32 value; u32 compare; u32 failure; };

AtomicArguments atomic_arguments(AtomicOperation operation, View op, BlockValues values, ScalarHost stream,
    bool wide, u32 storage) on cpu
    requires nonzero(values.scalar) {
    u32 result = operation == AtomicOperation::Store && !wide ? 0 : shader_ids(stream.streams, 1);
    if (operation == AtomicOperation::Load) {
        return AtomicArguments(result, 0, 0, 0);
    }
    if (operation == AtomicOperation::CompareExchange) {
        u32 failure = shader_constant(stream.streams, BuiltinScalar::U32, u64(atomic_memory_semantics(u32(op.c), storage)));
        u32 value = atomic_operand(values, op.b, stream);
        u32 compare = atomic_operand(values, op.a, stream);
        return AtomicArguments(result, value, compare, failure);
    }
    return AtomicArguments(result, atomic_operand(values, op.a, stream), 0, 0);
}

void emit_atomic_words(AtomicEmission input, address streams) on cpu {
    address body = shader_body_tail(streams, 9u64);
    finish_shader_body(streams, atomic_instruction(input, body));
}

void block_atomic(View instruction, View target, View op, BlockHost emit, ScalarHost stream) on cpu
    requires nonzero(emit.values.scalar) requires nonzero(emit.ir.inspect) {
    address context = stream.context;
    address registers = emit.values.registers;
    u32 index = block_register(registers, target.b);
    u32 offset = instruction.second.count == 0u64 ? 0 :
        block_register(registers, unsafe_position<usize>(instruction.second.data));
    bool wide = instruction.b == 8u64;
    BuiltinScalar unit = wide ? BuiltinScalar::U64 : BuiltinScalar::U32;
    BuiltinScalar scalar = instruction.c == 0u64 ? unit : (wide ? BuiltinScalar::I64 : BuiltinScalar::I32);
    bool workgroup = target.tag == INDEXED_TILE;
    u32 pointer = atomic_pointer(instruction, target, emit, stream, unit, index, offset, workgroup);

    AtomicOperation operation = AtomicOperation(op.tag);
    u32 result_type = shader_scalar_id(stream.streams, unit);
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, workgroup ? 2u64 : 1u64);
    u32 storage = workgroup ? 0x100 : 0x40;
    u32 semantics = shader_constant(stream.streams, BuiltinScalar::U32, u64(atomic_memory_semantics(u32(instruction.d), storage)));
    AtomicArguments arguments = atomic_arguments(operation, op, emit.values, stream, wide, storage);
    emit_atomic_words(AtomicEmission(operation, scalar, result_type, arguments.result,
        pointer, scope, semantics, arguments.value, arguments.compare, arguments.failure), stream.streams);
    if (instruction.first.count != 0u64) {
        usize dst = unsafe_position<usize>(instruction.first.data);
        BuiltinScalar target_type = emit.values.scalar(context, dst);
        u32 result = arguments.result;
        emit_payload_load(PayloadShape(PayloadAccess::Words, target_type, unit, 1),
            address_of(result), block_register(registers, dst), stream);
    }
}

AppendWords encode_append_reservation(AppendEmission input, address body) on cpu {
    u32 uint_type = input.uint_type;
    u32 bool_type = input.bool_type;
    u32 subgroup_scope = input.subgroup_scope;
    u32 zero = input.relaxed;
    u32 ballot = input.next;
    u32 size = ballot + 1;
    u32 rank = size + 1;
    u32 leader = rank + 1;
    u32 reserve = leader + 1;
    u32 gather = reserve + 1;
    u64 at = words_four(body, 0u64, 339, input.ballot_type, ballot, subgroup_scope, input.active);
    at = words_five(body, at, 342, uint_type, size, subgroup_scope, 0, ballot);
    at = words_five(body, at, 342, uint_type, rank, subgroup_scope, 2, ballot);
    at = words_three(body, at, 333, bool_type, leader, subgroup_scope);
    at = open_conditional(body, at, gather, leader, reserve, gather);
    at = words_one(body, at, 248, reserve);

    u32 pointer = gather + 1;
    u32 capacity = pointer + 1;
    u32 initial = capacity + 1;
    at = words_five(body, at, 65, input.push_pointer_type, pointer, input.push, zero, input.capacity_word);
    at = words_five(body, at, 61, uint_type, capacity, pointer, 2, 4);
    at += atomic_instruction(AtomicEmission(AtomicOperation::Load, BuiltinScalar::U32,
                        uint_type, initial, input.counter, input.device_scope, zero, 0, 0, 0), spirv_word_at(body, at));

    u32 header = initial + 1;
    u32 attempt = header + 1;
    u32 retry = attempt + 1;
    u32 end = retry + 1;
    u32 old = end + 1;
    u32 observed = old + 1;
    u32 room = observed + 1;
    at = words_one(body, at, 249, header);
    at = words_one(body, at, 248, header);
    at = phi_two(body, at, uint_type, old, initial, reserve, observed, retry);
    at = words_four(body, at, 176, bool_type, room, old, capacity);
    at = words_three(body, at, 246, end, retry, 0);
    at = words_three(body, at, 250, room, attempt, end);
    at = words_one(body, at, 248, attempt);

    u32 available = room + 1;
    u32 partial = available + 1;
    u32 amount = partial + 1;
    u32 desired = amount + 1;
    u32 accepted = desired + 1;
    at = words_four(body, at, 130, uint_type, available, capacity, old);
    at = words_four(body, at, 176, bool_type, partial, available, size);
    at = select_words(body, at, uint_type, amount, partial, available, size);
    at = words_four(body, at, 128, uint_type, desired, old, amount);
    at += atomic_instruction(AtomicEmission(AtomicOperation::CompareExchange, BuiltinScalar::U32,
                        uint_type, observed, input.counter, input.device_scope, zero,
                        desired, old, zero), spirv_word_at(body, at));
    at = words_four(body, at, 170, bool_type, accepted, observed, old);
    at = words_three(body, at, 250, accepted, end, retry);
    at = words_one(body, at, 248, retry);
    at = words_one(body, at, 249, header);

    u32 leased = accepted + 1;
    u32 base = leased + 1;
    u32 length = base + 1;
    u32 shared_base = length + 1;
    u32 shared_length = shared_base + 1;
    at = words_one(body, at, 248, end);
    at = phi_two(body, at, uint_type, leased, zero, header, amount, attempt);
    at = words_one(body, at, 249, gather);
    at = words_one(body, at, 248, gather);
    at = phi_two(body, at, uint_type, base, zero, input.outer, old, end);
    at = phi_two(body, at, uint_type, length, zero, input.outer, leased, end);
    at = words_four(body, at, 338, uint_type, shared_base, subgroup_scope, base);
    at = words_four(body, at, 338, uint_type, shared_length, subgroup_scope, length);
    at = words_four(body, at, 176, bool_type, input.accepted, rank, shared_length);

    u32 write_label = shared_length + 1;
    u32 finish = write_label + 1;
    u32 ticket = finish + 1;
    at = open_conditional(body, at, finish, input.accepted, write_label, finish);
    at = words_one(body, at, 248, write_label);
    at = words_four(body, at, 128, uint_type, ticket, shared_base, rank);
    return AppendWords(at, ticket + 1, ticket, write_label, finish);
}

struct RayIntersection {
    u32 query;
    u32 u32_type;
    u32 f32_type;
    u32 vec2_type;
    u32 maximum;
    u32 committed;
    u32 zero;
    u32 float_zero;
    u32 position_type;
    u32 object_to_world;
    u32 world_to_object;
};

ControlWords ray_closest(RayIntersection input, Span results, BlockValues values, address body, u64 start) on cpu {
    u64 at = start;
    ScalarHost stream = values.scalars;
    address registers = values.registers;
    u32 first = shader_ids(stream.streams, 9);
    u32 yes = first;
    u32 no = first + 1;
    u32 merge = first + 2;
    u32 distance = first + 3;
    u32 barycentric = first + 4;
    u32 u = first + 5;
    u32 v = first + 6;
    u32 instance = first + 7;
    u32 primitive = first + 8;
    u32 f = input.f32_type;
    u32 q = input.query;
    u32 committed = input.committed;
    at += open_selection(merge, block_span_register(registers, results, 0u64), yes, no, spirv_word_at(body, at)).words;
    at = words_four(body, at, 6018, f, distance, q, committed);
    at = words_four(body, at, 6024, input.vec2_type, barycentric, q, committed);
    at = words_four(body, at, 81, f, u, barycentric, 0);
    at = words_four(body, at, 81, f, v, barycentric, 1);
    at = words_four(body, at, 6020, input.u32_type, instance, q, committed);
    at = words_four(body, at, 6023, input.u32_type, primitive, q, committed);

    u32 positions = 0;
    if (input.position_type != 0) {
        u32 points = shader_ids(stream.streams, 10);
        positions = points + 1;
        at = words_four(body, at, 5340, input.position_type, points, q, committed);
        for (part in 0..9) {
            at = words_five(body, at, 81, f, positions + part, points, part / 3, part % 3);
        }
    }

    array<u32,2> types = array<u32,2>(input.object_to_world, input.world_to_object);
    array<u32,2> matrices = array<u32,2>(0, 0);
    for (slot in 0..2) {
        if (types[slot] != 0) {
            u32 matrix = shader_ids(stream.streams, 13);
            matrices[slot] = matrix + 1;
            at = words_four(body, at, 6031 + slot, types[slot], matrix, q, committed);
            // SPIR-V uses columns, while the B value has rows.
            for (part in 0..12) {
                at = words_five(body, at, 81, f, matrices[slot] + part, matrix, part % 4, part / 4);
            }
        }
    }

    at += next_control_block(merge, no, 1, spirv_word_at(body, at)).words;
    at += close_selection(merge, 1, 1, spirv_word_at(body, at)).words;
    u32 z = input.float_zero;
    at = phi_two(body, at, f, block_span_register(registers, results, 1u64), distance, yes, input.maximum, no);
    at = phi_two(body, at, f, block_span_register(registers, results, 2u64), u, yes, z, no);
    at = phi_two(body, at, f, block_span_register(registers, results, 3u64), v, yes, z, no);
    at = phi_two(body, at, input.u32_type, block_span_register(registers, results, 4u64), instance, yes, input.zero, no);
    at = phi_two(body, at, input.u32_type, block_span_register(registers, results, 5u64), primitive, yes, input.zero, no);
    if (positions != 0) {
        for (part in 0..9) {
            u32 dst = block_span_register(registers, results, 6u64 + u64(part));
            at = phi_two(body, at, f, dst, positions + part, yes, z, no);
        }
    }
    for (slot in 0..2) {
        if (matrices[slot] != 0) {
            for (part in 0..12) {
                u32 dst = block_span_register(registers, results, 15u64 + 12u64 * u64(slot) + u64(part));
                at = phi_two(body, at, f, dst, matrices[slot] + part, yes, z, no);
            }
        }
    }
    return ControlWords(at, merge, 1);
}

RayQuery ray_at(Span queries, usize index) on cpu {
    return unsafe_position<RayQuery>(unsafe_address(address_bits(queries.data) + index * size_of<RayQuery>()));
}

RayQuery ray_declaration(Span queries, usize result) on cpu {
    usize low = 0u64;
    usize high = queries.count;
    while (low < high) {
        usize mid = low + (high - low) / 2u64;
        if (ray_at(queries, mid).result <= result) { low = mid + 1u64; }
        else { high = mid; }
    }
    return ray_at(queries, low - 1u64);
}

void block_ray_query(View source, Span direction_values, BlockValues values, Span queries, StructuredHost host) on cpu
    requires nonzero(values.scalar) {
    Span results = source.first;
    RayQuery declared = ray_declaration(queries, unsafe_position<usize>(results.data));
    u32 used = declared.used;
    ScalarHost stream = values.scalars;
    address registers = values.registers;
    bool closest = results.count == 39u64;
    ShaderResourceTable resources = unsafe_position<ShaderStreams>(stream.streams).resources;
    ShaderResourceIds types = unsafe_position<ShaderStreams>(stream.streams).resource_ids;

    u32 position_type = 0;
    if ((used & RAY_POSITIONS) != 0) {
        position_type = unsafe_position<ShaderStreams>(stream.streams).ray_types[0];
        if (position_type == 0) {
            u32 length = shader_constant(stream.streams, BuiltinScalar::U32, 3u64);
            position_type = declare_shader_type(stream.streams, TypeShape::Array, types.vec3, length);
            unsafe_position<ShaderStreams>(stream.streams).ray_types[0] = position_type;
        }
    }
    u32 transform_type = 0;
    if ((used & (RAY_OBJECT_TO_WORLD | RAY_WORLD_TO_OBJECT)) != 0) {
        transform_type = unsafe_position<ShaderStreams>(stream.streams).ray_types[1];
        if (transform_type == 0) {
            transform_type = declare_shader_type(stream.streams, TypeShape::Matrix, types.vec3, 4);
            unsafe_position<ShaderStreams>(stream.streams).ray_types[1] = transform_type;
        }
    }

    bool culling = source.right.data != address();
    usize cull_reg = culling ? unsafe_position<usize>(source.right.data) : 0u64;
    bool cull_mode = culling && values.scalar(stream.context, cull_reg) != BuiltinScalar::Bool;
    u64 base_flags = closest ? 1u64 : 5u64;
    u32 flags = shader_constant(stream.streams, BuiltinScalar::U32, base_flags);
    u32 cull_flags = 0;
    u32 front_flags = 0;
    u32 one = 0;
    u32 two = 0;
    u32 selected = 0;
    if (culling) {
        cull_flags = shader_constant(stream.streams, BuiltinScalar::U32, base_flags | 16u64);
        if (cull_mode) {
            front_flags = shader_constant(stream.streams, BuiltinScalar::U32, base_flags | 32u64);
            one = shader_constant(stream.streams, BuiltinScalar::U32, 1u64);
            two = shader_constant(stream.streams, BuiltinScalar::U32, 2u64);
            selected = shader_ids(stream.streams, 4);
        } else {
            selected = shader_ids(stream.streams, 1);
        }
    }
    u32 mask = shader_constant(stream.streams, BuiltinScalar::U32, 255u64);
    u32 committed = shader_constant(stream.streams, BuiltinScalar::U32, 1u64);
    u32 zero = shader_constant(stream.streams, BuiltinScalar::U32, 0u64);
    u32 float_zero = closest ? shader_constant(stream.streams, BuiltinScalar::F32, 0u64) : 0;
    u32 u32_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    u32 bool_type = shader_scalar_id(stream.streams, BuiltinScalar::Bool);
    u32 first = shader_ids(stream.streams, 9);
    address body = shader_body_tail(host.streams, (closest ? 587u64 : 61u64) + (culling ? (cull_mode ? 22u64 : 6u64) : 0u64));
    u64 at = 0u64;
    if (culling) {
        u32 condition = block_register(registers, cull_reg);
        if (cull_mode) {
            at = words_four(body, at, 170, bool_type, selected, condition, one);
            at = words_four(body, at, 170, bool_type, selected + 1, condition, two);
            at = select_words(body, at, u32_type, selected + 2, selected, cull_flags, flags);
            at = select_words(body, at, u32_type, selected + 3, selected + 1, front_flags, selected + 2);
            flags = selected + 3;
        } else {
            at = select_words(body, at, u32_type, selected, condition, cull_flags, flags);
            flags = selected;
        }
    }
    u32 acceleration = first;
    u32 origin = first + 1;
    u32 direction = first + 2;
    u32 header = first + 3;
    u32 test = first + 4;
    u32 again = first + 5;
    u32 end = first + 6;
    u32 more = first + 7;
    u32 kind = first + 8;
    u32 query = unsafe_position<ShaderStreams>(stream.streams).ray_base + declared.ordinal;
    at = words_three(body, at, 61, types.acceleration, acceleration,
                     block_register(resource_accelerations(resources), source.c));
    at = words_five(body, at, 80, types.vec3, origin,
        block_span_register(registers, source.second, 0u64), block_span_register(registers, source.second, 1u64),
        block_span_register(registers, source.second, 2u64));
    at = words_five(body, at, 80, types.vec3, direction,
        block_span_register(registers, direction_values, 0u64), block_span_register(registers, direction_values, 1u64),
        block_span_register(registers, direction_values, 2u64));
    u32 maximum = block_register(registers, source.b);
    put(body, at, instruction(4473, 9));
    put(body, at + 1u64, query);
    put(body, at + 2u64, acceleration);
    put(body, at + 3u64, flags);
    put(body, at + 4u64, mask);
    put(body, at + 5u64, origin);
    put(body, at + 6u64, block_register(registers, source.a));
    put(body, at + 7u64, direction);
    put(body, at + 8u64, maximum);
    at += 9u64;

    LoopLabels loop = LoopLabels(header, test, again, again, end);
    at += open_loop(loop, spirv_word_at(body, at)).words;
    at = words_three(body, at, 4477, bool_type, more, query);
    at += test_loop(loop, more, spirv_word_at(body, at)).words;
    at = words_one(body, at, 249, header);
    at = words_one(body, at, 248, end);
    at = words_four(body, at, 4479, u32_type, kind, query, committed);
    at = words_four(body, at, 171, bool_type, block_span_register(registers, results, 0u64), kind, zero);
    if (closest) {
        u32 f32_type = shader_scalar_id(stream.streams, BuiltinScalar::F32);
        RayIntersection intersection = RayIntersection(query, u32_type, f32_type, types.vec2, maximum, committed,
            zero, float_zero, position_type, (used & RAY_OBJECT_TO_WORLD) != 0 ? transform_type : 0,
            (used & RAY_WORLD_TO_OBJECT) != 0 ? transform_type : 0);
        finish_control_words(host.streams, ray_closest(intersection, results, values, body, at));
    } else {
        finish_control_words(host.streams, ControlWords(at, end, 1));
    }
}
