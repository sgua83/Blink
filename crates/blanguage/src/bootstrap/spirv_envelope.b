module bootstrap.spirv_envelope;
import bootstrap.private_slots;
import bootstrap.scalar_values;
import codec.builtin_type;
import bootstrap.ir_dataflow;
import bootstrap.ir_reduction;
import bootstrap.ir_tiles;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.stage_fusion;
import spirv.scan_roles;

struct Words { address data; u64 count; };

const u32 CAPABILITIES = 21;
const array<u32,CAPABILITIES> CAPABILITY_CODES = array<u32,CAPABILITIES>(
    1, 11, 12, 5347, 10, 39, 4448, 22, 4433, 4464, 4466,
    61, 62, 63, 64, 65, 66, 4472, 5391, 5301, 5307);
const u32 EXTENSIONS = 8;
const u32 EXTENSION_WIDTH = 10;

// These fixed OpExtension instructions include the required NUL and
// word padding. Each row's instruction header gives the emitted length.
const array<array<u32,EXTENSION_WIDTH>,EXTENSIONS> EXTENSION_WORDS =
    array<array<u32,EXTENSION_WIDTH>,EXTENSIONS>(
    // SPV_KHR_8bit_storage
    array<u32,EXTENSION_WIDTH>(0x0007000a, 0x5f565053, 0x5f52484b, 0x74696238, 0x6f74735f, 0x65676172, 0, 0, 0, 0),
    // SPV_KHR_16bit_storage
    array<u32,EXTENSION_WIDTH>(0x0007000a, 0x5f565053, 0x5f52484b, 0x69623631, 0x74735f74, 0x6761726f, 0x00000065, 0, 0, 0),
    // SPV_EXT_descriptor_indexing
    array<u32,EXTENSION_WIDTH>(0x0008000a, 0x5f565053, 0x5f545845, 0x63736564, 0x74706972, 0x695f726f, 0x7865646e, 0x00676e69, 0, 0),
    // SPV_KHR_float_controls
    array<u32,EXTENSION_WIDTH>(0x0007000a, 0x5f565053, 0x5f52484b, 0x616f6c66, 0x6f635f74, 0x6f72746e, 0x0000736c, 0, 0, 0),
    // SPV_KHR_maximal_reconvergence
    array<u32,EXTENSION_WIDTH>(0x0009000a, 0x5f565053, 0x5f52484b, 0x6978616d, 0x5f6c616d, 0x6f636572, 0x7265766e, 0x636e6567, 0x00000065, 0),
    // SPV_KHR_ray_query
    array<u32,EXTENSION_WIDTH>(0x0006000a, 0x5f565053, 0x5f52484b, 0x5f796172, 0x72657571, 0x00000079, 0, 0, 0, 0),
    // SPV_KHR_ray_tracing_position_fetch
    array<u32,EXTENSION_WIDTH>(0x000a000a, 0x5f565053, 0x5f52484b, 0x5f796172, 0x63617274, 0x5f676e69, 0x69736f70, 0x6e6f6974, 0x7465665f, 0x00006863),
    // SPV_KHR_physical_storage_buffer
    array<u32,EXTENSION_WIDTH>(0x0009000a, 0x5f565053, 0x5f52484b, 0x73796870, 0x6c616369, 0x6f74735f, 0x65676172, 0x6675625f, 0x00726566, 0)
);

u64 envelope_capacity() on cpu {
    // Header, capabilities, extension rows, import, memory model, entry and modes.
    return u64(5 + 2 * CAPABILITIES + EXTENSIONS * EXTENSION_WIDTH + 6 + 3 + 5 + 6 + 3 + 16);
}

address word_at(address words, u64 index) on cpu {
    return unsafe_address(address_bits(words) + 4u64 * index);
}

address resource_accelerations(ShaderResourceTable resources) on cpu {
    return word_at(resources.data, resources.pages);
}

address resource_textures(ShaderResourceTable resources) on cpu {
    return word_at(resources.data, resources.pages + resources.accelerations);
}

void put(address output, u64 at, u32 word) on cpu {
    unsafe_position<u32>(word_at(output, at)) = word;
}

u32 instruction(u32 opcode, u32 words) on cpu {
    return (words << 16) | opcode;
}

u64 capabilities(address output, u64 start, Features f) on cpu {
    u64 at = start;
    u32 preserve = f.preserve32 | f.preserve64;
    array<u32,CAPABILITIES> needed = array<u32,CAPABILITIES>(
        1, 1, f.atomic64, 1, f.float64,
        f.integer8, f.integer8, f.integer16, f.integer16, preserve, preserve,
        f.subgroup_basic, f.subgroup_vote, f.subgroup_arithmetic, f.subgroup_ballot,
        f.subgroup_shuffle, f.subgroup_shuffle_relative, f.acceleration,
        f.position_fetch, f.descriptor_indexing, f.descriptor_indexing);
    for (index in 0..CAPABILITIES) {
        if (needed[index] != 0) {
            put(output, at, instruction(17, 2));
            put(output, at + 1u64, CAPABILITY_CODES[index]);
            at += 2u64;
        }
    }
    return at;
}

u64 extensions(address output, u64 start, Features f) on cpu {
    u64 at = start;
    array<u32,EXTENSIONS> needed = array<u32,EXTENSIONS>(
        f.integer8, f.integer16, f.descriptor_indexing, f.preserve32 | f.preserve64,
        f.maximal_reconvergence, f.acceleration, f.position_fetch, 1);
    for (index in 0..EXTENSIONS) {
        if (needed[index] != 0) {
            array<u32,EXTENSION_WIDTH> row = EXTENSION_WORDS[index];
            u32 length = row[0] >> 16;
            for (word in 0..EXTENSION_WIDTH) {
                if (word < length) {
                    put(output, at + u64(word), row[word]);
                }
            }
            at += u64(length);
        }
    }
    return at;
}

u64 entry_point(address output, u64 start, u32 entry, address interfaces, u64 count) on cpu {
    put(output, start + 1u64, 5);
    put(output, start + 2u64, entry);
    put(output, start + 3u64, 0x6e69616d);
    put(output, start + 4u64, 0);
    u64 at = start + 5u64;
    u64 index = 0u64;
    while (index < count) {
        address row = unsafe_address(address_bits(interfaces) + index * size_of<Words>());
        Words part = unsafe_position<Words>(row);
        u64 item = 0u64;
        while (item < part.count) {
            u32 id = unsafe_position<u32>(word_at(part.data, item));
            if (id != 0) {
                put(output, at, id);
                at += 1u64;
            }
            item += 1u64;
        }
        index += 1u64;
    }
    put(output, start, instruction(15, u32(at - start)));
    return at;
}

void float_modes(address output, u64 at, u32 entry, u32 width) on cpu {
    put(output, at, instruction(16, 4));
    put(output, at + 1u64, entry);
    put(output, at + 2u64, 4459);
    put(output, at + 3u64, width);
    put(output, at + 4u64, instruction(16, 4));
    put(output, at + 5u64, entry);
    put(output, at + 6u64, 4461);
    put(output, at + 7u64, width);
}

u64 encode(Envelope input, address interfaces, u64 count, address words) on cpu {
    put(words, 0u64, 0x07230203);
    put(words, 1u64, 0x00010400);
    put(words, 2u64, 0);
    put(words, 3u64, input.bound);
    put(words, 4u64, 0);
    u64 at = capabilities(words, 5u64, input.features);
    at = extensions(words, at, input.features);

    put(words, at, instruction(11, 6));
    put(words, at + 1u64, input.ext);
    // "GLSL.std.450"
    put(words, at + 2u64, 0x4c534c47);
    put(words, at + 3u64, 0x6474732e);
    put(words, at + 4u64, 0x3035342e);
    put(words, at + 5u64, 0);
    at += 6u64;

    put(words, at, instruction(14, 3));
    put(words, at + 1u64, 5348);
    put(words, at + 2u64, 1);

    let main = at + 3u64;
    at = entry_point(words, main, input.entry, interfaces, count);
    if (input.prepare != 0) {
        let entry_words = at - main;
        RtlMoveMemory(word_at(words, at), word_at(words, main), entry_words * 4u64);
        // "prepare" and its NUL occupy the same two words as "main".
        put(words, at + 3u64, 0x70657270);
        put(words, at + 4u64, 0x00657261);
        at += entry_words;
    }
    put(words, at, instruction(16, 6));
    put(words, at + 1u64, input.entry);
    put(words, at + 2u64, 17);
    put(words, at + 3u64, input.workgroup_width);
    put(words, at + 4u64, 1);
    put(words, at + 5u64, 1);
    at += 6u64;
    if (input.features.maximal_reconvergence != 0) {
        put(words, at, instruction(16, 3));
        put(words, at + 1u64, input.entry);
        put(words, at + 2u64, 6023);
        at += 3u64;
    }
    if (input.features.preserve32 != 0) {
        float_modes(words, at, input.entry, 32);
        at += 8u64;
    }
    if (input.features.preserve64 != 0) {
        float_modes(words, at, input.entry, 64);
        at += 8u64;
    }
    return at;
}

struct ScalarDefinition { u32 opcode; u32 width; u32 signed; };

ScalarDefinition scalar_definition(BuiltinScalar scalar) on cpu {
    u32 width = scalar_storage_bits(u32(scalar));
    u32 signed = u32(scalar == BuiltinScalar::I8 || scalar == BuiltinScalar::I16 || scalar == BuiltinScalar::I32 || scalar == BuiltinScalar::I64);
    u32 opcode = 21;
    if (scalar == BuiltinScalar::F32 || scalar == BuiltinScalar::F64) { opcode = 22; }
    if (scalar == BuiltinScalar::Bool) { opcode = 20; }
    return ScalarDefinition(opcode, width, signed);
}

u64 scalar_declaration(BuiltinScalar scalar, u32 type_id, u32 pointer_id, address words) on cpu {
    ScalarDefinition type = scalar_definition(scalar);
    u64 at = 2u64;
    if (type.opcode != 20) { put(words, at, type.width); at += 1u64; }
    if (type.opcode == 21) { put(words, at, type.signed); at += 1u64; }
    put(words, 0u64, instruction(type.opcode, u32(at)));
    put(words, 1u64, type_id);
    return words_three(words, at, 32, pointer_id, u32(StorageClass::Function), type_id);
}

u64 constant_declaration(ScalarDefinition type, u32 type_id, u32 id, u64 bits, address words) on cpu {
    put(words, 1u64, type_id);
    put(words, 2u64, id);
    if (type.opcode == 20) {
        put(words, 0u64, instruction(bits == 0u64 ? 42 : 41, 3));
        return 3u64;
    }
    put(words, 3u64, u32(bits));
    if (type.width == 64) {
        put(words, 0u64, instruction(43, 5));
        put(words, 4u64, u32(bits >> 32u64));
        return 5u64;
    }
    put(words, 0u64, instruction(43, 4));
    return 4u64;
}

u64 words_one(address words, u64 at, u32 opcode, u32 id) on cpu {
    put(words, at, instruction(opcode, 2));
    put(words, at + 1u64, id);
    return at + 2u64;
}

u64 words_two(address words, u64 at, u32 opcode, u32 id, u32 first) on cpu {
    put(words, at, instruction(opcode, 3));
    put(words, at + 1u64, id);
    put(words, at + 2u64, first);
    return at + 3u64;
}

u64 words_three(address words, u64 at, u32 opcode, u32 id, u32 first, u32 second) on cpu {
    put(words, at, instruction(opcode, 4));
    put(words, at + 1u64, id);
    put(words, at + 2u64, first);
    put(words, at + 3u64, second);
    return at + 4u64;
}

u64 type_declaration(TypeShape shape, u32 id, u32 first, u32 second, address words) on cpu {
    if (shape == TypeShape::Void) { return words_one(words, 0u64, 19, id); }
    if (shape == TypeShape::Vector) { return words_three(words, 0u64, 23, id, first, second); }
    if (shape == TypeShape::Matrix) { return words_three(words, 0u64, 24, id, first, second); }
    if (shape == TypeShape::SampledImage) { return words_two(words, 0u64, 27, id, first); }
    if (shape == TypeShape::Array) { return words_three(words, 0u64, 28, id, first, second); }
    if (shape == TypeShape::Function) { return words_two(words, 0u64, 33, id, first); }
    if (shape == TypeShape::Acceleration) { return words_one(words, 0u64, 5341, id); }
    if (shape == TypeShape::RayQuery) { return words_one(words, 0u64, 4472, id); }
    if (shape == TypeShape::Pointer) { return words_three(words, 0u64, 32, id, first, second); }

    bool storage = shape == TypeShape::StorageImage2D;
    put(words, 0u64, instruction(25, 9));
    put(words, 1u64, id);
    put(words, 2u64, first);
    put(words, 3u64, storage ? 1 : second - 1);
    put(words, 4u64, 0); // Not a depth image.
    put(words, 5u64, 0); // Descriptor arrays wrap the sampled image type.
    put(words, 6u64, 0); // Single sample.
    put(words, 7u64, storage ? 2 : 1);
    put(words, 8u64, storage ? second : 0);
    return 9u64;
}

struct ResourceBlock { u32 element; u32 length; u32 array; u32 block; u32 pointer; };

u64 resource_block(ResourceBlock input, address definitions, address decorations) on cpu {
    u64 at = 0u64;
    StorageClass storage = StorageClass::StorageBuffer;
    u32 stride = 8;
    if (input.length == 0) {
        at = words_two(definitions, at, 29, input.array, input.element);
    } else {
        at = words_three(definitions, at, 28, input.array, input.element, input.length);
        storage = StorageClass::PushConstant;
        stride = 4;
    }
    at = words_two(definitions, at, 30, input.block, input.array);
    at = words_three(definitions, at, 32, input.pointer, u32(storage), input.block);

    // ArrayStride, Block, and Offset of the single array member.
    u64 next = words_three(decorations, 0u64, 71, input.array, 6, stride);
    words_two(decorations, next, 71, input.block, 2);
    put(decorations, 7u64, instruction(72, 5));
    put(decorations, 8u64, input.block);
    put(decorations, 9u64, 0);
    put(decorations, 10u64, 35);
    put(decorations, 11u64, 0);
    return at;
}

void variable_declaration(StorageClass storage, u32 pointer, u32 id, address words) on cpu {
    words_three(words, 0u64, 59, pointer, id, u32(storage));
}

u64 annotated_variable(VariableAnnotation annotation, u32 pointer, u32 id, u32 operand, address definitions, address decorations) on cpu {
    if (annotation == VariableAnnotation::BuiltIn) {
        variable_declaration(StorageClass::Input, pointer, id, definitions);
        return words_three(decorations, 0u64, 71, id, 11, operand);
    }
    StorageClass storage = StorageClass::UniformConstant;
    if (annotation == VariableAnnotation::PageTable) {
        storage = StorageClass::StorageBuffer;
    }
    variable_declaration(storage, pointer, id, definitions);
    u64 at = words_three(decorations, 0u64, 71, id, 34, 0);
    at = words_three(decorations, at, 71, id, 33, operand);
    if (annotation == VariableAnnotation::PageTable) {
        // Page-table access is read-only even when referenced elements can be written.
        at = words_two(decorations, at, 71, id, 24);
    }
    return at;
}

struct ResourceCursor {
    address definitions;
    address decorations;
    u64 words;
    u64 annotations;
    u32 next;
};

u32 definition_id(inout ResourceCursor out) on cpu {
    u32 id = out.next;
    out.next += 1;
    return id;
}

u32 define_type(inout ResourceCursor out, TypeShape shape, u32 first, u32 second) on cpu {
    u32 id = definition_id(out);
    out.words += type_declaration(shape, id, first, second, word_at(out.definitions, out.words));
    return id;
}

u32 define_pointer(inout ResourceCursor out, StorageClass storage, u32 pointee) on cpu {
    return define_type(out, TypeShape::Pointer, u32(storage), pointee);
}

struct ConstantEntry { ScalarDefinition type; u64 bits; u32 id; };

ConstantEntry constant_entry(BuiltinScalar scalar, u64 value, u32 next, inout ShaderConstantPool constants) on cpu {
    u64 bits = value;
    ScalarDefinition type = scalar_definition(scalar);
    if (type.width == 8) { bits = bits & 255u64; }
    if (type.width == 16) { bits = bits & 65535u64; }
    if (type.width == 32) { bits = u64(u32(bits)); }
    u32 id = intern_shader_constant(constants, scalar, bits, next);
    return ConstantEntry(type, bits, id);
}

extern "C" u32 shader_constant(address streams, BuiltinScalar scalar, u64 bits) on cpu {
    u32 next = shader_next_id(streams);
    ConstantEntry entry = constant_entry(scalar, bits, next, unsafe_position<ShaderStreams>(streams).constants);
    if (entry.id == next) {
        u32 type_id = shader_scalar_id(streams, scalar);
        address output = shader_stream_tail(unsafe_position<ShaderStreams>(streams).definitions, 5u64);
        unsafe_position<ShaderStreams>(streams).definitions.used += constant_declaration(entry.type, type_id, entry.id, entry.bits, output);
        unsafe_position<ShaderStreams>(streams).next_id = next + 1;
    }
    return entry.id;
}

u32 define_word(inout ResourceCursor out, inout ShaderConstantPool constants, u32 word_type, u32 bits) on cpu {
    ConstantEntry entry = constant_entry(BuiltinScalar::U32, u64(bits), out.next, constants);
    if (entry.id == out.next) {
        out.next += 1;
        out.words += constant_declaration(entry.type, word_type, entry.id, entry.bits,
                                          word_at(out.definitions, out.words));
    }
    return entry.id;
}

void define_scalar(inout ResourceCursor out, BuiltinScalar scalar, address types, address pointers) on cpu {
    u32 type_id = definition_id(out);
    u32 pointer_id = definition_id(out);
    u64 slot = u64(u32(scalar));
    put(types, slot, type_id);
    put(pointers, slot, pointer_id);
    out.words += scalar_declaration(scalar, type_id, pointer_id, word_at(out.definitions, out.words));
}

extern "C" u32 shader_scalars(u32 float64, u32 integer8, u32 integer16, inout ShaderStreams streams) on cpu {
    address types = address_of(streams.scalar_types.types[0]);
    address pointers = address_of(streams.scalar_types.pointers[0]);
    u64 capacity = 2u64 + 8u64 * (u64(u32(BuiltinScalar::I16)) + 1u64);
    address output = shader_stream_tail(streams.definitions, capacity);
    ResourceCursor out = ResourceCursor(output, address(), 0u64, 0u64, streams.next_id);
    u32 void_id = define_type(out, TypeShape::Void, 0, 0);
    define_scalar(out, BuiltinScalar::F32, types, pointers);
    define_scalar(out, BuiltinScalar::U32, types, pointers);
    define_scalar(out, BuiltinScalar::I32, types, pointers);
    define_scalar(out, BuiltinScalar::Bool, types, pointers);
    define_scalar(out, BuiltinScalar::U64, types, pointers);
    define_scalar(out, BuiltinScalar::I64, types, pointers);
    if (float64 != 0) { define_scalar(out, BuiltinScalar::F64, types, pointers); }
    if (integer8 != 0) {
        define_scalar(out, BuiltinScalar::U8, types, pointers);
        define_scalar(out, BuiltinScalar::I8, types, pointers);
    }
    if (integer16 != 0) {
        define_scalar(out, BuiltinScalar::U16, types, pointers);
        define_scalar(out, BuiltinScalar::I16, types, pointers);
    }
    streams.definitions.used += out.words;
    streams.next_id = out.next;
    return void_id;
}

u32 define_resource_block(inout ResourceCursor out, u32 element, u32 length) on cpu {
    u32 array = definition_id(out);
    u32 record = definition_id(out);
    u32 pointer = definition_id(out);
    out.words += resource_block(ResourceBlock(element, length, array, record, pointer),
                                word_at(out.definitions, out.words), word_at(out.decorations, out.annotations));
    out.annotations += 12u64;
    return pointer;
}

u32 define_annotated(inout ResourceCursor out, VariableAnnotation annotation, u32 pointer, u32 operand) on cpu {
    u32 id = definition_id(out);
    out.annotations += annotated_variable(annotation, pointer, id, operand,
                                          word_at(out.definitions, out.words), word_at(out.decorations, out.annotations));
    out.words += 4u64;
    return id;
}

TextureObjectType texture_type(inout ResourceCursor out, u32 float_type, TextureDeclaration binding) on cpu {
    u32 object = 0;
    if (binding.image_format == TextureImageFormat::Sampled) {
        u32 image = define_type(out, TypeShape::Image, float_type, binding.dimensions);
        object = define_type(out, TypeShape::SampledImage, image, 0);
    } else {
        object = define_type(out, TypeShape::StorageImage2D, float_type, u32(binding.image_format));
    }
    return TextureObjectType(object, define_pointer(out, StorageClass::UniformConstant, object));
}

extern "C" bool shader_resources(ShaderResourceInput input, ShaderResourceHost host, inout ShaderStreams streams) on cpu
    requires nonzero(host.texture) {
    address types = address_of(streams.scalar_types.types[0]);
    u32 float_type = scalar_id(types, BuiltinScalar::F32);
    u32 word_type = scalar_id(types, BuiltinScalar::U32);
    u32 wide_type = scalar_id(types, BuiltinScalar::U64);
    u32 byte_type = scalar_id(types, BuiltinScalar::U8);
    u32 short_type = scalar_id(types, BuiltinScalar::U16);
    usize slots = input.slots + input.accelerations + input.textures;
    address table = slots == 0u64 ? address() :
        HeapAlloc(GetProcessHeap(), EMIT_HEAP_EXCEPTIONS, slots * 4u64);
    ShaderResourceTable resources = ShaderResourceTable(table, input.slots, input.accelerations, input.textures);
    streams.resources = resources;
    address texture_ids = resource_textures(resources);
    address acceleration_ids = resource_accelerations(resources);
    u64 capacity = 96u64 + 32u64 * input.textures + 4u64 * (input.accelerations + input.slots);
    address output = shader_stream_tail(streams.definitions, capacity);
    u64 annotation_capacity = 32u64 + 8u64 * (input.textures + input.accelerations) + 11u64 * input.slots;
    address decorations = shader_stream_tail(streams.decorations, annotation_capacity);
    ResourceCursor out = ResourceCursor(output, decorations, 0u64, 0u64, streams.next_id);
    u32 vec3 = define_type(out, TypeShape::Vector, float_type, 3);
    u32 vec2 = define_type(out, TypeShape::Vector, float_type, 2);
    u32 vec4 = 0;
    let empty = TextureObjectType(0, 0);
    array<TextureObjectType,4> texture_types = array<TextureObjectType,4>(empty, empty, empty, empty);
    if (input.textures != 0u64) {
        vec4 = define_type(out, TypeShape::Vector, float_type, 4);
        usize i = 0u64;
        while (i < input.textures) {
            TextureDeclaration texture = host.texture(host.textures, i);
            if (texture.image_format == TextureImageFormat::UnsupportedStorage) { return false; }
            let slot = texture.image_format == TextureImageFormat::Sampled
                ? (texture.dimensions == 2 ? 0 : 1)
                : (texture.image_format == TextureImageFormat::Rgba32f ? 2 : 3);
            TextureObjectType type = texture_types[slot];
            if (type.object == 0) {
                type = texture_type(out, float_type, texture);
                texture_types[slot] = type;
            }
            u32 pointer = type.pointer;
            if (texture.arrayed != 0) {
                u32 length = define_word(out, streams.constants, word_type, texture.length);
                u32 array = define_type(out, TypeShape::Array, type.object, length);
                pointer = define_pointer(out, StorageClass::UniformConstant, array);
            }
            u32 binding = u32(input.buffers + input.accelerations + i);
            u32 variable = define_annotated(out, VariableAnnotation::Descriptor, pointer, binding);
            put(texture_ids, i, variable);
            i += 1u64;
        }
    }

    let rgba32f = texture_types[2].object;
    let rgba8 = texture_types[3].object;
    let texel_coordinate = rgba32f != 0 || rgba8 != 0
        ? define_type(out, TypeShape::Vector, word_type, 2) : 0;
    u32 acceleration = 0;
    u32 ray_pointer = 0;
    if (input.accelerations != 0u64) {
        acceleration = define_type(out, TypeShape::Acceleration, 0, 0);
        u32 pointer = define_pointer(out, StorageClass::UniformConstant, acceleration);
        usize i = 0u64;
        while (i < input.accelerations) {
            u32 variable = define_annotated(out, VariableAnnotation::Descriptor, pointer, u32(input.buffers + i));
            put(acceleration_ids, i, variable);
            i += 1u64;
        }
        u32 query = define_type(out, TypeShape::RayQuery, 0, 0);
        ray_pointer = define_pointer(out, StorageClass::Function, query);
    }

    u32 index_type = define_type(out, TypeShape::Vector, word_type, 3);
    u32 index_pointer = define_pointer(out, StorageClass::Input, index_type);
    u32 global = define_annotated(out, VariableAnnotation::BuiltIn, index_pointer, 28);
    u32 num_groups = 0;
    if (input.grid != 0 && input.argument_pass == 0) {
        num_groups = define_annotated(out, VariableAnnotation::BuiltIn, index_pointer, 24);
    }

    u32 page = define_resource_block(out, wide_type, 0);
    u32 words32 = define_pointer(out, StorageClass::PhysicalStorageBuffer, word_type);
    u32 words64 = define_pointer(out, StorageClass::PhysicalStorageBuffer, wide_type);
    u32 bytes = byte_type == 0 ? 0 : define_pointer(out, StorageClass::PhysicalStorageBuffer, byte_type);
    u32 shorts = short_type == 0 ? 0 : define_pointer(out, StorageClass::PhysicalStorageBuffer, short_type);
    u32 table_pointer = define_pointer(out, StorageClass::StorageBuffer, wide_type);
    bool omit_summary = input.publishes_summary == 0 || input.single_group != 0
        || (input.argument_pass != 0 && input.indirect != input.buffers);
    usize i = 0u64;
    while (i < input.slots) {
        u32 variable = 0;
        if (i != input.buffers || !omit_summary) {
            usize binding = i < input.buffers ? i : i + input.accelerations + input.textures;
            variable = define_annotated(out, VariableAnnotation::PageTable, page, u32(binding));
        }
        put(table, i, variable);
        i += 1u64;
    }

    u32 length = define_word(out, streams.constants, word_type, input.uniform_bytes / 4);
    u32 push_block = define_resource_block(out, word_type, length);
    u32 push = definition_id(out);
    variable_declaration(StorageClass::PushConstant, push_block, push, word_at(out.definitions, out.words));
    out.words += 4u64;
    u32 push_pointer = define_pointer(out, StorageClass::PushConstant, word_type);
    streams.definitions.used += out.words;
    streams.decorations.used += out.annotations;
    streams.next_id = out.next;
    streams.resource_ids = ShaderResourceIds(vec3, vec2, vec4, acceleration,
        ray_pointer, index_type, global, num_groups, words32, words64, bytes, shorts,
        table_pointer, push, push_pointer, texture_types[0], texture_types[1], texel_coordinate, rgba32f, rgba8);
    return true;
}

u32 function_variable(inout ResourceCursor out, address body, inout u64 words, u32 pointer) on cpu {
    u32 id = definition_id(out);
    variable_declaration(StorageClass::Function, pointer, id, word_at(body, words));
    words += 4u64;
    return id;
}

struct FunctionArrayMarks { address locals; u64 count; };

extern "C" void mark_function_array(address context, usize begin, usize end) on cpu {
    address slot = word_at(unsafe_position<FunctionArrayMarks>(context).locals, end - 1u64);
    if (unsafe_position<u32>(slot) == 0) {
        unsafe_position<u32>(slot) = 1;
        unsafe_position<FunctionArrayMarks>(context).count += 1u64;
    }
}

View function_component(Span components, usize index, Host ir) on cpu requires nonzero(ir.inspect) {
    address value = unsafe_address(address_bits(components.data) + index * u64(components.stride));
    return ir.inspect(Node(value, N_COMPONENT));
}

address private_array_at(address arrays, usize index) on cpu {
    return unsafe_address(address_bits(arrays) + index * size_of<PrivateArray>());
}

extern "C" void function_storage(FunctionStorageInput input, FunctionStorageHost host,
    inout ShaderStreams streams) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.local_type)
    requires nonzero(host.next_local) {
    address types = address_of(streams.scalar_types.types[0]);
    u32 word_type = scalar_id(types, BuiltinScalar::U32);
    u32 byte_type = scalar_id(types, BuiltinScalar::U8);
    u32 short_type = scalar_id(types, BuiltinScalar::U16);
    handle heap = GetProcessHeap();
    address locals = input.slots == 0u64 ? address() :
        HeapAlloc(heap, EMIT_HEAP_EXCEPTIONS | HEAP_ZERO_MEMORY, input.slots * 4u64);
    FunctionArrayMarks marks = FunctionArrayMarks(locals, 0u64);
    // Each complete declaration marks its final local slot. Duplicate uses share that slot.
    for (part in 0..4) {
        private_spans(input.code.parts[part], host.ir, address_of(marks), c_function(mark_function_array));
    }
    address arrays = marks.count == 0u64 ? address() :
        HeapAlloc(heap, EMIT_HEAP_EXCEPTIONS, marks.count * size_of<PrivateArray>());
    address body = shader_stream_tail(streams.body, 4u64 * (input.rays + input.slots));
    address output = shader_stream_tail(streams.definitions, 12u64 * marks.count);
    ResourceCursor out = ResourceCursor(output, address(), 0u64, 0u64, streams.next_id);
    u64 words = 0u64;
    usize ray = 0u64;
    while (ray < input.rays) {
        function_variable(out, body, words, input.ray_pointer);
        ray += 1u64;
    }

    // Array declarations precede scalar variables, both in original local order.
    usize count = 0u64;
    usize slot = 0u64;
    while (slot < input.slots) {
        if (unsafe_position<u32>(word_at(locals, slot)) != 0) {
            usize end = slot + 1u64;
            Node shape = host.local_type(host.context, end);
            View ty = host.ir.inspect(shape);
            Span components = ty.second;
            u32 unit = 4;
            usize field = 0u64;
            while (field < components.count) {
                unit = min(unit, u32(function_component(components, field, host.ir).b));
                field += 1u64;
            }
            u32 element = unit == 1 ? byte_type : (unit == 2 ? short_type : word_type);
            u32 shift = unit == 1 ? 0 : (unit == 2 ? 1 : 2);
            u32 length = define_word(out, streams.constants, word_type, u32(ty.a) >> shift);
            u32 array_type = define_type(out, TypeShape::Array, element, length);
            u32 pointer = define_pointer(out, StorageClass::Function, array_type);
            u32 variable = function_variable(out, body, words, pointer);
            BuiltinScalar storage = unit == 1 ? BuiltinScalar::U8 :
                (unit == 2 ? BuiltinScalar::U16 : BuiltinScalar::U32);
            unsafe_position<PrivateArray>(private_array_at(arrays, count)) =
                PrivateArray(end, components, variable, storage);
            count += 1u64;
        }
        slot += 1u64;
    }

    FunctionLocal group = host.next_local(host.context);
    while (group.ty.data != address()) {
        usize last = group.end - 1u64;
        if (unsafe_position<u32>(word_at(locals, last)) != 0) {
            put(locals, last, 0);
        } else {
            Span components = host.ir.inspect(group.ty).second;
            usize start = group.end - components.count;
            usize field = 0u64;
            while (field < components.count) {
                View component = function_component(components, field, host.ir);
                u32 pointer = read_word(address_of(streams.scalar_types.pointers[0]), u32(component.c));
                u32 variable = function_variable(out, body, words, pointer);
                put(locals, start + field, variable);
                field += 1u64;
            }
        }
        group = host.next_local(host.context);
    }

    streams.definitions.used += out.words;
    streams.body.used += words;
    streams.locals = ShaderLocals(locals, arrays, count);
    streams.ray_base = streams.next_id;
    streams.next_id = out.next;
}

u64 flag_decoration(address decorations, u64 at, FlagDecoration decoration, u32 id) on cpu {
    return words_two(decorations, at, 71, id, u32(decoration));
}

u64 words_four(address words, u64 at, u32 opcode, u32 id, u32 first, u32 second, u32 third) on cpu {
    put(words, at, instruction(opcode, 5));
    put(words, at + 1u64, id);
    put(words, at + 2u64, first);
    put(words, at + 3u64, second);
    put(words, at + 4u64, third);
    return at + 5u64;
}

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

struct CollectiveWords { u64 body; u64 decorations; u32 next; u32 value; };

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

BuiltinScalar unsigned_scalar(u32 width) on cpu {
    if (width == 8) { return BuiltinScalar::U8; }
    if (width == 16) { return BuiltinScalar::U16; }
    return width == 64 ? BuiltinScalar::U64 : BuiltinScalar::U32;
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
    if (input.operation == UnaryOperation::FloatNegate) {
        return float_sign(input.scalar, input.result_type, input.result, input.value, true, host);
    }
    if (input.operation == UnaryOperation::UnsignedNegate) {
        u32 zero = shader_constant(host.streams, input.scalar, 0u64);
        address body = reserve_scalar_words(host.streams, 5u64, 0u64).body;
        return ScalarWords(words_four(body, 0u64, 130, input.result_type, input.result, zero, input.value), 0u64);
    }
    u32 opcode = input.operation == UnaryOperation::SignedNegate ? 126 :
        input.operation == UnaryOperation::LogicalNot ? 168 :
        input.operation == UnaryOperation::BitNot ? 200 : 124;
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

u64 words_five(address body, u64 at, u32 opcode, u32 a, u32 b, u32 c, u32 d, u32 e) on cpu {
    put(body, at, instruction(opcode, 6));
    put(body, at + 1u64, a);
    put(body, at + 2u64, b);
    put(body, at + 3u64, c);
    put(body, at + 4u64, d);
    put(body, at + 5u64, e);
    return at + 6u64;
}

u64 select_words(address body, u64 at, u32 result_type, u32 result,
                            u32 condition, u32 yes, u32 no) on cpu {
    return words_five(body, at, 169, result_type, result, condition, yes, no);
}

extern "C" PageAddress prepare_page(PageInputs input, u32 result_pointer, ScalarHost host) on cpu {
    u32 zero = 0;
    u32 one = 0;
    if (input.descriptor != 0) {
        zero = shader_constant(host.streams, BuiltinScalar::U32, 0u64);
        one = shader_constant(host.streams, BuiltinScalar::U32, 1u64);
    }
    u32 high_shift = shader_constant(host.streams, BuiltinScalar::U32, 32u64);
    u32 page_shift = shader_constant(host.streams, BuiltinScalar::U32, 3u64);
    u32 page_bytes = shader_constant(host.streams, BuiltinScalar::U32, u64(input.page_bytes));
    u32 word = input.has_word == 0 ? 0 : shader_constant(host.streams, BuiltinScalar::U32, u64(input.word));
    return PageAddress(shader_scalar_id(host.streams, BuiltinScalar::U32), shader_scalar_id(host.streams, BuiltinScalar::U64),
        input.descriptor_pointer, input.page_pointer, result_pointer, input.descriptor, input.low,
        input.high, input.stride, input.index, word, input.extra, zero, one, high_shift, page_shift,
        page_bytes, shader_next_id(host.streams));
}

struct PageOrigin { u64 words; u32 next; u32 table; u32 stride; u32 field; };

u64 dataset_header_word(address body, u64 at, PageAddress input, u32 field, u32 pointer, u32 value) on cpu {
    u64 end = words_five(body, at, 65, input.descriptor_pointer, pointer, input.descriptor, input.zero, field);
    return words_three(body, end, 61, input.u64_type, value, pointer);
}

PageOrigin page_origin(PageAddress input, address body, u32 first) on cpu {
    if (input.descriptor != 0) {
        u32 table = first + 1;
        u32 layout = first + 3;
        u64 at = dataset_header_word(body, 0u64, input, input.zero, first, table);
        at = dataset_header_word(body, at, input, input.one, first + 2, layout);
        u32 stride = first + 4;
        u32 high = first + 5;
        u32 field = first + 6;
        at = words_three(body, at, 113, input.u32_type, stride, layout);
        at = words_four(body, at, 194, input.u64_type, high, layout, input.high_shift);
        at = words_three(body, at, 113, input.u32_type, field, high);
        return PageOrigin(at, first + 7, table, stride, field);
    }
    u32 low = first;
    u32 high = first + 1;
    u32 shifted = first + 2;
    u32 table = first + 3;
    u64 at = words_three(body, 0u64, 113, input.u64_type, low, input.low);
    at = words_three(body, at, 113, input.u64_type, high, input.high);
    at = words_four(body, at, 196, input.u64_type, shifted, high, input.high_shift);
    at = words_four(body, at, 197, input.u64_type, table, low, shifted);
    return PageOrigin(at, first + 4, table, input.stride, 0);
}

struct PhysicalAddress { u64 words; u32 next; u32 value; };

PhysicalAddress physical_page_address(PageAddress input, address body, u32 start) on cpu {
    PageOrigin origin = page_origin(input, body, start);
    u32 first = origin.next;
    u32 capacity = first;
    u32 page = first + 1;
    u32 local = first + 2;
    u32 scaled = first + 3;
    u32 byte_offset = scaled;
    u32 next = first + 4;
    u32 t32 = input.u32_type;
    u32 t64 = input.u64_type;
    u64 at = words_four(body, origin.words, 134, t32, capacity, input.page_bytes, origin.stride);
    at = words_four(body, at, 134, t32, page, input.index, capacity);
    at = words_four(body, at, 137, t32, local, input.index, capacity);
    at = words_four(body, at, 132, t32, scaled, local, origin.stride);
    if (input.word != 0) {
        at = words_four(body, at, 128, t32, next, scaled, input.word);
        byte_offset = next;
        next += 1;
    }
    if (origin.field != 0) {
        at = words_four(body, at, 128, t32, next, byte_offset, origin.field);
        byte_offset = next;
        next += 1;
    }

    u32 page64 = next;
    u32 page_bytes = next + 1;
    u32 entry = next + 2;
    u32 page_pointer = next + 3;
    u32 base = next + 4;
    u32 offset64 = next + 5;
    u32 physical = next + 6;
    next += 7;
    at = words_three(body, at, 113, t64, page64, page);
    at = words_four(body, at, 196, t64, page_bytes, page64, input.page_shift);
    at = words_four(body, at, 128, t64, entry, origin.table, page_bytes);
    at = words_three(body, at, 120, input.page_pointer, page_pointer, entry);
    at = words_five(body, at, 61, t64, base, page_pointer, 2, 8);
    at = words_three(body, at, 113, t64, offset64, byte_offset);
    at = words_four(body, at, 128, t64, physical, base, offset64);
    if (input.extra != 0) {
        at = words_three(body, at, 113, t64, next, input.extra);
        at = words_four(body, at, 128, t64, next + 1, physical, next);
        physical = next + 1;
        next += 2;
    }
    return PhysicalAddress(at, next, physical);
}

extern "C" PageAddressResult page_address(PageAddress input, u32 step, address body) on cpu {
    PhysicalAddress address_value = physical_page_address(input, body, input.next);
    u32 next = address_value.next;
    u64 at = words_three(body, address_value.words, 120, input.result_pointer, next, address_value.value);
    if (step == 0) {
        return PageAddressResult(at, next + 1, next, 0);
    }
    u32 high = next + 1;
    at = words_four(body, at, 128, input.u64_type, high, address_value.value, step);
    at = words_three(body, at, 120, input.result_pointer, next + 2, high);
    return PageAddressResult(at, next + 3, next, next + 2);
}


struct StageCursor { address body; u64 words; u32 next; };

struct RecordCopy {
    PageAddress source;
    u32 target_descriptor;
    u32 unit_type;
    u32 unit_bytes;
    u32 count;
    u32 step;
};

enum RecordCopyPlan:u32 { Empty()=0; Copy(RecordCopy)=1; };

u64 record_copy_capacity(read RecordCopyPlan plan) on cpu {
    match (plan) {
        RecordCopyPlan::Empty() { return 0u64; }
        RecordCopyPlan::Copy(input) { return 182u64 + 29u64 * u64(input.count); }
    }
}

void copy_record_data(inout StageCursor out, read RecordCopy input, u32 source_index, u32 target_index) on cpu {
    PageAddress source = input.source;
    source.index = source_index;
    PageAddress target = source;
    target.descriptor = input.target_descriptor;
    target.index = target_index;
    address body = out.body;
    u64 start = out.words;
    PhysicalAddress from = physical_page_address(source, word_at(body, start), out.next);
    PhysicalAddress to = physical_page_address(target, word_at(body, start + from.words), from.next);
    u32 from_address = from.value;
    u32 to_address = to.value;
    u64 at = start + from.words + to.words;
    u32 next = to.next;
    for (unit in 0..input.count) {
        if (unit != 0) {
            at = words_four(body, at, 128, source.u64_type, next, from_address, input.step);
            at = words_four(body, at, 128, source.u64_type, next + 1, to_address, input.step);
            from_address = next;
            to_address = next + 1;
            next += 2;
        }
        u32 from_pointer = next;
        u32 to_pointer = next + 1;
        u32 value = next + 2;
        at = words_three(body, at, 120, source.result_pointer, from_pointer, from_address);
        at = words_three(body, at, 120, source.result_pointer, to_pointer, to_address);
        at = words_five(body, at, 61, input.unit_type, value, from_pointer, 2, input.unit_bytes);
        at = words_four(body, at, 62, to_pointer, value, 2, input.unit_bytes);
        next += 3;
    }
    out.words = at;
    out.next = next;
}

void copy_record(inout StageCursor out, read RecordCopyPlan plan, u32 source_index, u32 target_index) on cpu {
    match (plan) {
        RecordCopyPlan::Empty() { return; }
        RecordCopyPlan::Copy(input) { copy_record_data(out, input, source_index, target_index); }
    }
}

u32 read_word(address words, u32 part) on cpu {
    return unsafe_position<u32>(word_at(words, u64(part)));
}

u32 scalar_id(address ids, BuiltinScalar scalar) on cpu {
    return read_word(ids, u32(scalar));
}

u32 shader_scalar_id(address streams, BuiltinScalar scalar) on cpu {
    return scalar_id(address_of(unsafe_position<ShaderStreams>(streams).scalar_types.types[0]), scalar);
}

u64 copy_shader_value(address body, u64 at, u32 type_id, u32 result, u32 value) on cpu {
    return words_three(body, at, 83, type_id, result, value);
}

extern "C" u64 plain_load(address body, u64 at, u32 type_id, u32 result, u32 pointer) on cpu {
    return words_three(body, at, 61, type_id, result, pointer);
}

extern "C" u64 plain_store(address body, u64 at, u32 pointer, u32 value) on cpu {
    return words_two(body, at, 62, pointer, value);
}

extern "C" u64 aligned_load(address body, u64 at, u32 type_id, u32 result, u32 pointer, u32 alignment) on cpu {
    return words_five(body, at, 61, type_id, result, pointer, 2, alignment);
}

u64 aligned_store(address body, u64 at, u32 pointer, u32 value, u32 alignment) on cpu {
    return words_four(body, at, 62, pointer, value, 2, alignment);
}

extern "C" u64 read_shader_index(u32 vector_type, u32 uint_type, u32 input, u32 global, u32 x, address body) on cpu {
    u64 at = plain_load(body, 0u64, vector_type, global, input);
    return words_four(body, at, 81, uint_type, x, global, 0);
}

u64 read_summary_words(address body, u32 type_id, u32 first, address pointers, u32 count) on cpu {
    u64 at = 0u64;
    for (part in 0..count) {
        at = aligned_load(body, at, type_id, first + part, read_word(pointers, part), 4);
    }
    return at;
}

u64 write_summary_words(address body, address pointers, address values, u32 count) on cpu {
    u64 at = 0u64;
    for (part in 0..count) {
        at = aligned_store(body, at, read_word(pointers, part), read_word(values, part), 4);
    }
    return at;
}

PayloadRead payload_read(PayloadEmission input, address operands, address shifts, address body) on cpu {
    u64 at = 0u64;
    u32 next = input.next;
    if (input.access != PayloadAccess::Words) {
        for (part in 0..input.count) {
            u32 pointer = read_word(operands, part);
            if (input.access == PayloadAccess::Physical) {
                at = aligned_load(body, at, input.unit_type, next, pointer, input.unit_bytes);
            } else {
                at = plain_load(body, at, input.unit_type, next, pointer);
            }
            next += 1;
        }
    }
    u32 value = 0;
    for (part in 0..input.count) {
        u32 word = input.access == PayloadAccess::Words ? read_word(operands, part) : input.next + part;
        if (input.raw_type != input.unit_type) {
            at = words_three(body, at, 113, input.raw_type, next, word);
            word = next;
            next += 1;
        }
        if (part == 0) {
            value = word;
        } else {
            at = words_four(body, at, 196, input.raw_type, next, word, read_word(shifts, part));
            at = words_four(body, at, 197, input.raw_type, next + 1, value, next);
            value = next + 1;
            next += 2;
        }
    }
    return PayloadRead(at, next, value);
}

PayloadWrite typed_payload_read(PayloadEmission input, PayloadResult result, address operands, address shifts, address body) on cpu {
    PayloadRead read = payload_read(input, operands, shifts, body);
    if (result.compare_zero != 0) {
        return PayloadWrite(words_four(body, read.words, 171, result.type_id,
            result.id, read.value, result.compare_zero), read.next);
    }
    u32 opcode = result.type_id == input.raw_type ? 83 : 124;
    return PayloadWrite(words_three(body, read.words, opcode, result.type_id,
        result.id, read.value), read.next);
}

u32 uniform_word(inout StageCursor out, UniformRead input, u32 word) on cpu {
    u32 pointer = out.next;
    u32 value = pointer + 1;
    out.words = words_five(out.body, out.words, 65, input.push_pointer, pointer,
        input.push_block, input.zero, word);
    out.words = aligned_load(out.body, out.words, input.uint_type, value, pointer, 4);
    out.next = value + 1;
    if (input.byte_shift != 0) {
        u32 shifted = out.next;
        out.next += 1;
        out.words = words_four(out.body, out.words, 194, input.uint_type,
            shifted, value, input.byte_shift);
        return shifted;
    }
    return value;
}

PayloadWrite read_uniform(UniformRead input, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    u32 low = uniform_word(out, input, input.low_word);
    u32 high = 0;
    u32 count = 1;
    if (input.high_word != 0) {
        high = uniform_word(out, input, input.high_word);
        count = 2;
    }
    array<u32,2> words = array<u32,2>(low, high);
    array<u32,2> shifts = array<u32,2>(0, input.high_shift);
    PayloadEmission payload = PayloadEmission(PayloadAccess::Words, input.raw_type,
        input.uint_type, 4, count, out.next);
    PayloadWrite read = typed_payload_read(payload, input.result, address_of(words[0]),
        address_of(shifts[0]), word_at(body, out.words));
    return PayloadWrite(out.words + read.words, read.next);
}

u32 payload_word(inout StageCursor out, PayloadEmission input, u32 value, u32 shift) on cpu {
    u32 word = value;
    if (shift != 0) {
        word = stage_op(out, 194, input.raw_type, value, shift);
    }
    if (input.raw_type != input.unit_type) {
        u32 converted = out.next;
        out.words = words_three(out.body, out.words, 113, input.unit_type, converted, word);
        out.next += 1;
        word = converted;
    }
    return word;
}

PayloadWrite payload_write(PayloadEmission input, u32 value, address pointers, address shifts, address output, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    for (part in 0..input.count) {
        u32 word = payload_word(out, input, value, part == 0 ? 0 : read_word(shifts, part));
        if (input.access == PayloadAccess::Words) {
            put(output, u64(part), word);
        } else if (input.access == PayloadAccess::Physical) {
            out.words = aligned_store(body, out.words, read_word(pointers, part), word, input.unit_bytes);
        } else {
            out.words = plain_store(body, out.words, read_word(pointers, part), word);
        }
    }
    return PayloadWrite(out.words, out.next);
}

PayloadEmission prepare_payload(PayloadShape shape, inout array<u32,8> shifts, ScalarHost host) on cpu {
    u32 width = scalar_definition(shape.unit).width;
    for (part in 1..shape.count) {
        put(address_of(shifts[0]), u64(part), shader_constant(host.streams, BuiltinScalar::U32, u64(part * width)));
    }
    BuiltinScalar raw = unsigned_scalar(scalar_definition(shape.scalar).width);
    return PayloadEmission(shape.access, shader_scalar_id(host.streams, raw), shader_scalar_id(host.streams, shape.unit),
        width / 8, shape.count, shader_next_id(host.streams));
}

u32 emit_payload_load(PayloadShape shape, address operands, u32 result, ScalarHost host) on cpu {
    ScalarHost scalars = host;
    array<u32,8> shifts = array<u32,8>(0);
    PayloadEmission input = prepare_payload(shape, shifts, scalars);
    u64 capacity = 20u64 * u64(shape.count);
    if (result != 0) {
        u32 zero = shape.scalar == BuiltinScalar::Bool ? shader_constant(scalars.streams, BuiltinScalar::U32, 0u64) : 0;
        input.next = shader_next_id(scalars.streams);
        PayloadResult target = PayloadResult(shader_scalar_id(scalars.streams, shape.scalar), result, zero);
        address body = reserve_scalar_words(scalars.streams, capacity + 5u64, 0u64).body;
        PayloadWrite read = typed_payload_read(input, target, operands, address_of(shifts[0]), body);
        finish_shader_body(host.streams, read.words);
        shader_ids(scalars.streams, read.next - input.next);
        return result;
    }
    address body = reserve_scalar_words(scalars.streams, capacity, 0u64).body;
    PayloadRead read = payload_read(input, operands, address_of(shifts[0]), body);
    finish_shader_body(host.streams, read.words);
    shader_ids(scalars.streams, read.next - input.next);
    return read.value;
}

extern "C" void emit_payload_store(PayloadShape shape, u32 value, address pointers, address output, ScalarHost host) on cpu {
    ScalarHost scalars = host;
    array<u32,8> shifts = array<u32,8>(0);
    PayloadEmission input = prepare_payload(shape, shifts, scalars);
    address body = reserve_scalar_words(scalars.streams, 14u64 * u64(shape.count), 0u64).body;
    PayloadWrite emitted = payload_write(input, value, pointers, address_of(shifts[0]), output, body);
    finish_shader_body(host.streams, emitted.words);
    shader_ids(scalars.streams, emitted.next - input.next);
}

u32 encode_raw_bits(BuiltinScalar scalar, u32 value, ScalarHost host) on cpu {
    BuiltinScalar raw = unsigned_scalar(scalar_definition(scalar).width);
    if (scalar == raw) { return value; }
    u32 bits = shader_ids(host.streams, 1);
    u32 type_id = shader_scalar_id(host.streams, raw);
    u64 words = 0u64;
    if (scalar == BuiltinScalar::Bool) {
        u32 one = shader_constant(host.streams, BuiltinScalar::U32, 1u64);
        u32 zero = shader_constant(host.streams, BuiltinScalar::U32, 0u64);
        address body = reserve_scalar_words(host.streams, 6u64, 0u64).body;
        words = select_words(body, 0u64, type_id, bits, value, one, zero);
    } else {
        address body = reserve_scalar_words(host.streams, 4u64, 0u64).body;
        words = words_three(body, 0u64, 124, type_id, bits, value);
    }
    finish_shader_body(host.streams, words);
    return bits;
}

struct PhysicalShape { BuiltinScalar raw; BuiltinScalar unit; u32 bytes; u32 count; };

PhysicalShape physical_shape(BuiltinScalar scalar) on cpu {
    u32 width = scalar_definition(scalar).width;
    u32 unit = width > 32 ? 32 : width;
    return PhysicalShape(unsigned_scalar(width), unsigned_scalar(unit), unit / 8, width == 64 ? 2 : 1);
}

PageAddressResult locate_scalar(PageInputs input, PhysicalShape shape, ScalarHost host) on cpu {
    u32 step = shape.count == 2 ? shader_constant(host.streams, BuiltinScalar::U64, u64(shape.bytes)) : 0;
    PageAddress page = prepare_page(input, shader_physical_pointer(host.streams, shape.unit), host);
    address body = reserve_scalar_words(host.streams, shape.count == 2 ? 118u64 : 109u64, 0u64).body;
    PageAddressResult range = page_address(page, step, body);
    finish_shader_body(host.streams, range.words);
    shader_ids(host.streams, range.next - page.next);
    return range;
}

PayloadEmission scalar_payload(PhysicalShape shape, ScalarHost host) on cpu {
    return PayloadEmission(PayloadAccess::Physical, shader_scalar_id(host.streams, shape.raw),
        shader_scalar_id(host.streams, shape.unit), shape.bytes, shape.count, shader_next_id(host.streams));
}

extern "C" u32 physical_scalar_read(PhysicalAccess input, ScalarHost host) on cpu {
    PhysicalShape shape = physical_shape(input.scalar);
    PageAddressResult range = locate_scalar(input.page, shape, host);
    u32 high = shape.count == 2 ? shader_constant(host.streams, BuiltinScalar::U32, 32u64) : 0;
    array<u32,2> pointers = array<u32,2>(range.pointer, range.second);
    array<u32,2> shifts = array<u32,2>(0, high);
    PayloadEmission access = scalar_payload(shape, host);
    address body = reserve_scalar_words(host.streams, 20u64 * u64(shape.count), 0u64).body;
    PayloadRead raw = payload_read(access, address_of(pointers[0]), address_of(shifts[0]), body);
    finish_shader_body(host.streams, raw.words);
    shader_ids(host.streams, raw.next - access.next);
    if (input.value != 0) {
        u32 zero = input.scalar == BuiltinScalar::Bool ? shader_constant(host.streams, BuiltinScalar::U32, 0u64) : 0;
        u32 next = shader_next_id(host.streams);
        u32 value = raw.value;
        PayloadEmission materialize = PayloadEmission(PayloadAccess::Words, access.raw_type, access.raw_type,
            shape.count * shape.bytes, 1, next);
        PayloadResult result = PayloadResult(input.value_type, input.value, zero);
        address output = reserve_scalar_words(host.streams, 5u64, 0u64).body;
        PayloadWrite written = typed_payload_read(materialize, result, address_of(value), address_of(shifts[0]), output);
        finish_shader_body(host.streams, written.words);
        shader_ids(host.streams, written.next - next);
    }
    return raw.value;
}

extern "C" void physical_scalar_write(PhysicalAccess input, ScalarHost host) on cpu {
    PhysicalShape shape = physical_shape(input.scalar);
    // Keep the existing value and address emission order for direct and indexed stores.
    u32 value = input.value;
    if (input.page.extra == 0) { value = encode_raw_bits(input.scalar, value, host); }
    PageAddressResult range = locate_scalar(input.page, shape, host);
    if (input.page.extra != 0) { value = encode_raw_bits(input.scalar, value, host); }
    u32 high = shape.count == 2 ? shader_constant(host.streams, BuiltinScalar::U32, 32u64) : 0;
    array<u32,2> pointers = array<u32,2>(range.pointer, range.second);
    array<u32,2> shifts = array<u32,2>(0, high);
    PayloadEmission access = scalar_payload(shape, host);
    address body = reserve_scalar_words(host.streams, 14u64 * u64(shape.count), 0u64).body;
    PayloadWrite written = payload_write(access, value, address_of(pointers[0]), address_of(shifts[0]), unsafe_address(0u64), body);
    finish_shader_body(host.streams, written.words);
    shader_ids(host.streams, written.next - access.next);
}

void pack_field(inout StageCursor out, PackedField field, u32 word_type, u32 zero,
    u32 byte_shift, u32 high_shift, address packed) on cpu {
    u32 first = field.offset / 4;
    u32 parts = (field.bytes + 3) / 4;
    PayloadEmission input = PayloadEmission(PayloadAccess::Words, field.raw_type, word_type, 4, parts, out.next);
    for (part in 0..parts) {
        u32 word = payload_word(out, input, field.value, part == 0 ? 0 : high_shift);
        if (byte_shift != 0) {
            word = stage_op(out, 196, word_type, word, byte_shift);
        }
        u32 slot = first + part;
        u32 previous = read_word(packed, slot);
        if (previous != zero) {
            word = stage_op(out, 197, word_type, previous, word);
        }
        put(packed, u64(slot), word);
    }
}

u64 open_conditional(address body, u64 at, u32 merge, u32 condition, u32 yes, u32 no) on cpu {
    u64 end = words_two(body, at, 247, merge, 0);
    return words_three(body, end, 250, condition, yes, no);
}

extern "C" ControlWords begin_shader_body(u32 result_type, u32 function, u32 signature, u32 entry, address body) on cpu {
    u64 at = words_four(body, 0u64, 54, result_type, function, 0, signature);
    return ControlWords(words_one(body, at, 248, entry), entry, 1);
}

extern "C" ControlWords end_shader_body(address body) on cpu {
    put(body, 0u64, instruction(253, 1));
    put(body, 1u64, instruction(56, 1));
    return ControlWords(2u64, 0, 0);
}

ControlWords selection_entry(address body, u64 at, u32 merge, u32 condition, u32 yes, u32 no) on cpu {
    u64 branch = open_conditional(body, at, merge, condition, yes, no);
    return ControlWords(words_one(body, branch, 248, yes), yes, 1);
}

extern "C" ControlWords open_selection(u32 merge, u32 condition, u32 yes, u32 no, address body) on cpu {
    return selection_entry(body, 0u64, merge, condition, yes, no);
}

ControlWords index_selection(address body, u64 at, u32 bool_type, u32 test,
    u32 index, u32 bound, bool less, u32 run, u32 end) on cpu {
    u64 compared = words_four(body, at, less ? 176 : 170, bool_type, test, index, bound);
    return selection_entry(body, compared, end, test, run, end);
}

ControlWords open_index_selection(u32 bool_type, u32 test, u32 index, u32 bound,
    bool less, u32 run, u32 end, address body) on cpu {
    return index_selection(body, 0u64, bool_type, test, index, bound, less, run, end);
}

ControlWords open_tile_padding(u32 uint_type, u32 bool_type, u32 lane, u32 width,
    u32 capacity, u32 index, u32 test, u32 run, u32 end, address body) on cpu {
    u64 at = words_four(body, 0u64, 128, uint_type, index, lane, width);
    return index_selection(body, at, bool_type, test, index, capacity, true, run, end);
}

u64 branch_if_reached(address body, u64 at, u32 target, u32 reaches) on cpu {
    return reaches != 0 ? words_one(body, at, 249, target) : at;
}

extern "C" ControlWords next_control_block(u32 target, u32 label, u32 reaches, address body) on cpu {
    u64 at = branch_if_reached(body, 0u64, target, reaches);
    return ControlWords(words_one(body, at, 248, label), label, 1);
}

ControlWords close_selection(u32 merge, u32 yes_reaches, u32 no_reaches, address body) on cpu {
    u64 at = branch_if_reached(body, 0u64, merge, no_reaches);
    at = words_one(body, at, 248, merge);
    u32 reaches = yes_reaches | no_reaches;
    if (reaches == 0) {
        put(body, at, instruction(255, 1));
        at += 1u64;
    }
    return ControlWords(at, merge, reaches);
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";

const u32 EMIT_HEAP_EXCEPTIONS = 4;
const u32 HEAP_ZERO_MEMORY = 8;

void reserve_emit_storage(inout EmitStorage storage, usize needed, usize stride) on cpu {
    if (needed > storage.capacity) {
        usize capacity = max(needed, max(8u64, storage.capacity * 2u64));
        handle heap = GetProcessHeap();
        storage.data = storage.capacity == 0u64
            ? HeapAlloc(heap, EMIT_HEAP_EXCEPTIONS, capacity * stride)
            : HeapReAlloc(heap, EMIT_HEAP_EXCEPTIONS, storage.data, capacity * stride);
        storage.capacity = capacity;
    }
}

void release_emit_storage(EmitStorage storage) on cpu {
    if (storage.capacity != 0u64) { HeapFree(GetProcessHeap(), 0, storage.data); }
}

address shader_stream_tail(inout ShaderWordStream stream,usize count) on cpu {
    EmitStorage storage = EmitStorage(stream.data, stream.capacity);
    reserve_emit_storage(storage, stream.used + count, 4u64);
    stream.data = storage.data;
    stream.capacity = storage.capacity;
    return word_at(stream.data, stream.used);
}

void clear_shader_stream(inout ShaderWordStream stream) on cpu {
    release_emit_storage(EmitStorage(stream.data, stream.capacity));
    stream = ShaderWordStream(address(), 0u64, 0u64);
}

extern "C" void release_shader_streams(inout ShaderStreams streams) on cpu {
    clear_shader_stream(streams.definitions);
    clear_shader_stream(streams.decorations);
    clear_shader_stream(streams.body);
    release_emit_storage(streams.tile.components);
    streams.tile = ShaderTileState(EmitStorage(address(), 0u64), 0, 0);
    release_emit_memory(streams.locals.arrays);
    release_emit_memory(streams.locals.slots);
    streams.locals = ShaderLocals(address(), address(), 0u64);
    release_emit_memory(streams.resources.data);
    streams.resources = ShaderResourceTable(address(), 0u64, 0u64, 0u64);
    clear_shader_constants(streams.constants);
}

extern "C" address shader_body_tail(address streams,usize count) on cpu {
    return shader_stream_tail(unsafe_position<ShaderStreams>(streams).body, count);
}

extern "C" void finish_shader_body(address streams,u64 count) on cpu {
    unsafe_position<ShaderStreams>(streams).body.used += count;
}

ScalarStreams reserve_scalar_words(address streams,usize body,usize decorations) on cpu {
    address instructions = shader_body_tail(streams, body);
    address annotations = shader_stream_tail(unsafe_position<ShaderStreams>(streams).decorations, decorations);
    return ScalarStreams(instructions, annotations);
}

void finish_scalar_words(address streams,ScalarWords words) on cpu {
    finish_shader_body(streams, words.body);
    unsafe_position<ShaderStreams>(streams).decorations.used += words.decorations;
}

u32 shader_next_id(address streams) on cpu {
    return unsafe_position<ShaderStreams>(streams).next_id;
}

extern "C" u32 shader_ids(address streams,u32 count) on cpu {
    u32 first = shader_next_id(streams);
    unsafe_position<ShaderStreams>(streams).next_id = first + count;
    return first;
}

u32 shader_label(address streams) on cpu {
    return unsafe_position<ShaderStreams>(streams).current_label;
}

extern "C" void finish_control_words(address streams,ControlWords words) on cpu {
    finish_shader_body(streams, words.words);
    if (words.label != 0) { unsafe_position<ShaderStreams>(streams).current_label = words.label; }
}

void shader_type(TypeShape shape,u32 id,u32 first,u32 second,inout ShaderStreams streams) on cpu {
    address output = shader_stream_tail(streams.definitions, 9u64);
    streams.definitions.used += type_declaration(shape, id, first, second, output);
}

extern "C" u32 declare_shader_type(address streams,TypeShape shape,u32 first,u32 second) on cpu {
    u32 id = shader_ids(streams, 1);
    shader_type(shape, id, first, second, unsafe_position<ShaderStreams>(streams));
    return id;
}

extern "C" u32 shader_physical_pointer(address streams,BuiltinScalar scalar) on cpu {
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    if (scalar == BuiltinScalar::U32) { return ids.words32; }
    if (scalar == BuiltinScalar::U64) { return ids.words64; }
    if (scalar == BuiltinScalar::U8) { return ids.bytes; }
    if (scalar == BuiltinScalar::U16) { return ids.shorts; }
    return 0;
}

extern "C" void shader_decoration(inout ShaderStreams streams,FlagDecoration decoration,u32 id) on cpu {
    address output = shader_stream_tail(streams.decorations, 3u64);
    streams.decorations.used += flag_decoration(output, 0u64, decoration, id);
}

extern "C" u64 shader_module_capacity(Envelope input,read ShaderStreams streams) on cpu {
    ShaderResourceTable resources = streams.resources;
    // Every fixed input group consists of u32 IDs. The encoder skips zero IDs.
    // Global IDs and the push block are declared in this state.
    u64 interfaces = size_of<ShaderEntryIds>() / 4u64 + 3u64 + resources.pages + resources.accelerations + resources.textures;
    u64 entry_words = interfaces;
    if (input.prepare != 0) { entry_words += 5u64 + interfaces; }
    return envelope_capacity() + entry_words + streams.decorations.used + streams.definitions.used + streams.body.used;
}

extern "C" void RtlMoveMemory(address output,address input,usize bytes) on cpu from "KERNEL32.dll";

u64 append_module_stream(address output,u64 offset,read ShaderWordStream stream) on cpu {
    if (stream.used != 0u64) {
        RtlMoveMemory(word_at(output, offset), stream.data, stream.used * 4u64);
    }
    return offset + stream.used;
}

extern "C" u64 assemble_shader(Envelope input,read ShaderEntryIds builtins,read ShaderStreams streams,address output) on cpu {
    ShaderResourceTable resources = streams.resources;
    ShaderResourceIds ids = streams.resource_ids;
    array<u32,2> global_inputs = array<u32,2>(ids.global, ids.num_groups);
    array<u32,3> workgroup_inputs = array<u32,3>(ids.push, builtins.workgroup_inputs[0], builtins.workgroup_inputs[1]);
    array<Words,8> parts = array<Words,8>(
        Words(address_of(global_inputs[0]), 2u64),
        Words(resources.data, resources.pages),
        Words(resource_accelerations(resources), resources.accelerations),
        Words(resource_textures(resources), resources.textures),
        Words(address_of(workgroup_inputs[0]), 3u64),
        Words(address_of(builtins.subgroup_inputs[0]), 2u64),
        Words(address_of(builtins.subgroup_builtins[0]), 3u64),
        Words(address_of(builtins.tile_inputs[0]), 2u64));
    u64 at = encode(input, address_of(parts[0]), 8u64, output);
    at = append_module_stream(output, at, streams.decorations);
    at = append_module_stream(output, at, streams.definitions);
    return append_module_stream(output, at, streams.body);
}

struct ConstantSlot { u64 bits; BuiltinScalar scalar; u32 id; };

address constant_slot_at(address rows,usize slot) on cpu {
    return unsafe_address(address_bits(rows) + slot * size_of<ConstantSlot>());
}

address constant_slot(address rows,usize slots,BuiltinScalar scalar,u64 bits) on cpu {
    // The scalar type participates in the same key as the normalized value bits.
    u64 hash = bits ^ (u64(u32(scalar)) << 56u64);
    hash = (hash ^ (hash >> 33u64)) * 0xff51afd7ed558ccdu64;
    hash ^= hash >> 33u64;
    usize mask = slots - 1u64;
    usize slot = usize(hash) & mask;
    while (true) {
        address at = constant_slot_at(rows, slot);
        ConstantSlot value = unsafe_position<ConstantSlot>(at);
        if (value.id == 0 || (value.scalar == scalar && value.bits == bits)) { return at; }
        slot = (slot + 1u64) & mask;
    }
}

void grow_shader_constants(inout ShaderConstantPool pool) on cpu {
    usize slots = max(8u64, pool.slots * 2u64);
    // Free slots have ID zero, which SPIR-V never allocates.
    address rows = HeapAlloc(GetProcessHeap(), EMIT_HEAP_EXCEPTIONS | 8, slots * size_of<ConstantSlot>());
    usize index = 0u64;
    while (index < pool.slots) {
        ConstantSlot value = unsafe_position<ConstantSlot>(constant_slot_at(pool.rows, index));
        if (value.id != 0) {
            address at = constant_slot(rows, slots, value.scalar, value.bits);
            unsafe_position<ConstantSlot>(at) = value;
        }
        index += 1u64;
    }
    if (pool.slots != 0u64) { HeapFree(GetProcessHeap(), 0, pool.rows); }
    pool.rows = rows;
    pool.slots = slots;
}

u32 intern_shader_constant(inout ShaderConstantPool pool,BuiltinScalar scalar,u64 bits,u32 next) on cpu {
    address at = address();
    if (pool.slots != 0u64) {
        at = constant_slot(pool.rows, pool.slots, scalar, bits);
        u32 existing = unsafe_position<ConstantSlot>(at).id;
        if (existing != 0) { return existing; }
    }
    if (pool.used == pool.slots / 2u64) {
        grow_shader_constants(pool);
        at = constant_slot(pool.rows, pool.slots, scalar, bits);
    }
    unsafe_position<ConstantSlot>(at) = ConstantSlot(bits, scalar, next);
    pool.used += 1u64;
    return next;
}

void clear_shader_constants(inout ShaderConstantPool pool) on cpu {
    release_emit_memory(pool.rows);
    pool = ShaderConstantPool(address(), 0u64, 0u64);
}

address shader_constant_by_id(read ShaderConstantPool pool, u32 id) on cpu {
    if (id == 0) { return address(); }
    usize index = 0u64;
    while (index < pool.slots) {
        address row = constant_slot_at(pool.rows, index);
        if (unsafe_position<ConstantSlot>(row).id == id) { return row; }
        index += 1u64;
    }
    return address();
}

struct ReturnEdges { EmitStorage storage; usize used; };
struct ControlTargets {
    u32 end; u32 next;
    u32 function_merge; u32 return_loop;
};

void record_return_edge(inout ReturnEdges edges, u32 label, u32 returned) on cpu {
    usize at = edges.used;
    usize needed = at + 2u64;
    reserve_emit_storage(edges.storage, needed, size_of<u32>());
    put(edges.storage.data, at, label);
    put(edges.storage.data, at + 1u64, returned);
    edges.used = needed;
}

struct LoopLabels { u32 header; u32 check; u32 run; u32 next; u32 end; };

ControlWords open_loop(LoopLabels labels, address body) on cpu {
    u64 at = words_one(body, 0u64, 249, labels.header);
    at = words_one(body, at, 248, labels.header);
    at = words_three(body, at, 246, labels.end, labels.next, 0);
    at = words_one(body, at, 249, labels.check);
    return ControlWords(words_one(body, at, 248, labels.check), labels.check, 1);
}

ControlWords test_loop(LoopLabels labels, u32 test, address body) on cpu {
    u64 at = words_three(body, 0u64, 250, test, labels.run, labels.end);
    return ControlWords(words_one(body, at, 248, labels.run), labels.run, 1);
}

ControlWords close_loop(LoopLabels labels, u32 reaches, address body) on cpu {
    u64 at = branch_if_reached(body, 0u64, labels.next, reaches);
    at = words_one(body, at, 248, labels.next);
    at = words_one(body, at, 249, labels.header);
    return ControlWords(words_one(body, at, 248, labels.end), labels.end, 1);
}

ControlWords open_function_scope(u32 merge, u32 selector, u32 begin, address body) on cpu {
    u64 at = words_two(body, 0u64, 247, merge, 0);
    at = words_two(body, at, 251, selector, begin);
    return ControlWords(words_one(body, at, 248, begin), begin, 1);
}

ControlWords leave_control(u32 target, address body) on cpu {
    return ControlWords(words_one(body, 0u64, 249, target), 0, 0);
}

struct LoopReturn {
    u32 bool_type;
    u32 result;
    u32 target;
    u32 merge;
    u32 not_returned;
    u32 returned;
    u32 edge_count;
};

ControlWords dispatch_loop_return(LoopReturn input, address edges, address body) on cpu {
    put(body, 0u64, instruction(245, 3 + 2 * input.edge_count));
    put(body, 1u64, input.bool_type);
    put(body, 2u64, input.result);
    u64 at = 3u64;
    for (edge in 0..input.edge_count) {
        u32 label = read_word(edges, edge * 2);
        u32 returned = read_word(edges, edge * 2 + 1);
        put(body, at, returned != 0 ? input.returned : input.not_returned);
        put(body, at + 1u64, label);
        at += 2u64;
    }
    at = open_conditional(body, at, input.merge, input.result, input.target, input.merge);
    return ControlWords(words_one(body, at, 248, input.merge), input.merge, 1);
}

u32 block_register(address registers, usize reg) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(registers) + u64(reg) * 4u64));
}

void block_float_constant(View instruction, BlockValues values, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    ScalarHost host = memory;
    address context = host.context;
    BuiltinScalar scalar = values.scalar(context, instruction.a);
    u32 count = BuiltinScalar(u32(instruction.c)) == BuiltinScalar::F64 ? 2 : 1;
    array<u32,2> words = array<u32,2>(shader_constant(host.streams, BuiltinScalar::U32, u64(u32(instruction.b))), 0);
    if (count == 2) { words[1] = shader_constant(host.streams, BuiltinScalar::U32, u64(instruction.b) >> 32u64); }
    PayloadShape shape = PayloadShape(PayloadAccess::Words, scalar, BuiltinScalar::U32, count);
    emit_payload_load(shape, address_of(words[0]), block_register(values.registers, instruction.a), memory);
}

void block_uniform(View instruction, BlockValues values) on cpu
    requires nonzero(values.scalar) {
    ScalarHost host = values.scalars;
    address context = host.context;
    BuiltinScalar scalar = values.scalar(context, instruction.a);
    u32 width = scalar_definition(scalar).width;
    u32 offset = u32(instruction.b);
    u32 zero = shader_constant(host.streams, BuiltinScalar::U32, 0u64);
    u32 word = offset / 4;
    u32 low_word = shader_constant(host.streams, BuiltinScalar::U32, u64(word));
    u32 shift = offset % 4 * 8;
    u32 byte_shift = shift == 0 ? 0 : shader_constant(host.streams, BuiltinScalar::U32, u64(shift));
    u32 high_word = 0;
    u32 high_shift = 0;
    if (width == 64) {
        high_word = shader_constant(host.streams, BuiltinScalar::U32, u64(word + 1));
        high_shift = shader_constant(host.streams, BuiltinScalar::U32, 32u64);
    }
    u32 next = shader_next_id(host.streams);
    PayloadResult result = PayloadResult(shader_scalar_id(host.streams, scalar), block_register(values.registers, instruction.a),
        scalar == BuiltinScalar::Bool ? zero : 0);
    ShaderResourceIds resources = unsafe_position<ShaderStreams>(host.streams).resource_ids;
    UniformRead input = UniformRead(next, resources.push_pointer, resources.push,
        shader_scalar_id(host.streams, BuiltinScalar::U32), shader_scalar_id(host.streams, unsigned_scalar(width)),
        result, zero, low_word, high_word, byte_shift, high_shift);
    PayloadWrite emitted = read_uniform(input, reserve_scalar_words(host.streams, 57u64, 0u64).body);
    finish_scalar_words(values.scalars.streams, ScalarWords(emitted.words, 0u64));
    shader_ids(host.streams, emitted.next - next);
}

ScalarWords block_calculation(View instruction, BlockValues values, Host ir) on cpu
    requires nonzero(ir.inspect) requires nonzero(values.scalar) requires nonzero(values.binary) {
    ScalarHost host = values.scalars;
    address context = host.context;
    address registers = values.registers;
    if (instruction.tag == OP_INTEGER_DIVIDE) {
        View result = ir.inspect(instruction.right);
        View divisor = ir.inspect(instruction.left);
        u32 quotient = result.tag == 1 ? 0 : block_register(registers, result.a);
        u32 remainder = result.tag == 0 ? 0 : block_register(registers, result.tag == 1 ? result.a : result.b);
        u32 denominator = divisor.tag == 0 ? 0 : block_register(registers, divisor.a);
        u64 immediate = divisor.tag == 0 ? u64(divisor.a) : 0u64;
        ScalarDivision input = ScalarDivision(values.scalar(context, instruction.a), block_register(registers, instruction.a),
            denominator, quotient, remainder, immediate);
        return scalar_division(input, host);
    }
    BuiltinScalar dest = values.scalar(context, instruction.a);
    u32 type_id = shader_scalar_id(host.streams, dest);
    u32 result = block_register(registers, instruction.a);
    if (instruction.tag == OP_MATH) {
        usize first = unsafe_position<usize>(instruction.first.data);
        u32 left = block_register(registers, first);
        u32 right = 0;
        if (instruction.first.count > 1u64) {
            usize second = unsafe_position<usize>(unsafe_address(address_bits(instruction.first.data) + instruction.first.stride));
            right = block_register(registers, second);
        }
        return scalar_math(MathEmission(MathOperation(u32(instruction.b)), dest, type_id, result,
            left, right, values.extended_set), host);
    }
    u32 source = block_register(registers, instruction.b);
    if (instruction.tag == OP_SELECT_VALUE) {
        address body = reserve_scalar_words(host.streams, 6u64, 0u64).body;
        return ScalarWords(select_words(body, 0u64, type_id, result, source,
            block_register(registers, instruction.c), block_register(registers, instruction.d)), 0u64);
    }
    BuiltinScalar scalar = values.scalar(context, instruction.b);
    if (instruction.tag == OP_UNARY) {
        return scalar_unary(UnaryEmission(UnaryOperation(u32(instruction.c)), scalar, type_id, result, source), host);
    }
    if (instruction.tag == OP_CAST) {
        return scalar_cast(CastEmission(scalar, dest, type_id, result, source), host);
    }
    return scalar_binary(BinaryEmission(values.binary(instruction.right.data), scalar, type_id, result,
        source, block_register(registers, instruction.c)), host);
}

PageInputs block_dataset_page(PageInputs paging, address streams, usize binding) on cpu {
    PageInputs input = paging;
    input.descriptor = block_register(unsafe_position<ShaderStreams>(streams).resources.data, binding);
    return input;
}

PageInputs block_view_page(PageInputs base, address registers, Span table, View stride, ScalarHost scalars) on cpu {
    PageInputs input = base;
    usize low = unsafe_position<usize>(table.data);
    usize high = unsafe_position<usize>(unsafe_address(address_bits(table.data) + u64(table.stride)));
    input.low = block_register(registers, low);
    input.high = block_register(registers, high);
    input.stride = stride.tag == 0 ? shader_constant(scalars.streams, BuiltinScalar::U32, u64(u32(stride.a))) :
        block_register(registers, unsafe_position<usize>(stride.first.data));
    return input;
}

void block_physical_access(PageInputs page, usize reg, bool write, BlockValues values, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    BuiltinScalar scalar = values.scalar(memory.context, reg);
    u32 type_id = write ? 0 : shader_scalar_id(memory.streams, scalar);
    PhysicalAccess access = PhysicalAccess(page, scalar, block_register(values.registers, reg), type_id);
    if (write) {
        physical_scalar_write(access, memory);
    } else {
        physical_scalar_read(access, memory);
    }
}

void block_append(View instruction, BlockValues values, PageInputs paging, u32 ballot_type,
    ScalarHost memory, StructuredHost control) on cpu
    requires nonzero(values.scalar) {
    ScalarHost scalars = memory;
    u32 relaxed = shader_constant(scalars.streams, BuiltinScalar::U32, 0u64);
    PageInputs count = block_dataset_page(paging, memory.streams, instruction.b);
    count.index = relaxed;
    count.word = u32(instruction.d);
    count.has_word = 1;
    u32 counter = locate_scalar(count, physical_shape(BuiltinScalar::U32), memory).pointer;
    u32 device = shader_constant(scalars.streams, BuiltinScalar::U32, 1u64);
    u32 subgroup = shader_constant(scalars.streams, BuiltinScalar::U32, 3u64);
    u32 active = shader_constant(scalars.streams, BuiltinScalar::Bool, 1u64);
    u32 capacity = shader_constant(scalars.streams, BuiltinScalar::U32, u64(2 + u32(instruction.c)));
    u32 outer = shader_label(scalars.streams);
    u32 next = shader_next_id(scalars.streams);
    ShaderResourceIds resources = unsafe_position<ShaderStreams>(memory.streams).resource_ids;
    AppendEmission input = AppendEmission(shader_scalar_id(scalars.streams, BuiltinScalar::U32),
        shader_scalar_id(scalars.streams, BuiltinScalar::Bool), ballot_type,
        device, relaxed, subgroup, active, counter, resources.push_pointer, resources.push,
        capacity, outer, block_register(values.registers, instruction.a), next);
    AppendWords result = encode_append_reservation(input, reserve_scalar_words(scalars.streams, 173u64, 0u64).body);
    finish_control_words(control.streams, ControlWords(result.words, result.write_label, 1));
    shader_ids(scalars.streams, result.next - next);

    PageInputs page = block_dataset_page(paging, memory.streams, instruction.c);
    page.index = result.ticket;
    page.has_word = 1;
    usize field = 0u64;
    while (field < instruction.first.count) {
        address reg = unsafe_address(address_bits(instruction.first.data) + u64(field) * u64(instruction.first.stride));
        address byte = unsafe_address(address_bits(instruction.second.data) + u64(field) * u64(instruction.second.stride));
        page.word = unsafe_position<u32>(byte);
        block_physical_access(page, unsafe_position<usize>(reg), true, values, memory);
        field += 1u64;
    }
    finish_control_words(control.streams, next_control_block(result.finish, result.finish, 1,
        shader_body_tail(control.streams, 4u64)));
}

struct PrivateField { u32 variable; u32 pointer_type; BuiltinScalar unit; u32 offset; };

PrivateField private_array_field(ShaderLocals locals, address streams, usize base, Host ir) on cpu requires nonzero(ir.inspect) {
    usize low = 0u64;
    usize high = locals.array_count;
    while (low < high) {
        usize mid = low + (high - low) / 2u64;
        PrivateArray array = unsafe_position<PrivateArray>(private_array_at(locals.arrays, mid));
        if (array.end <= base) { low = mid + 1u64; }
        else { high = mid; }
    }
    PrivateArray array = unsafe_position<PrivateArray>(private_array_at(locals.arrays, low));
    usize start = array.end - array.components.count;
    View component = function_component(array.components, base - start, ir);
    u32 pointer = scalar_id(address_of(unsafe_position<ShaderStreams>(streams).scalar_types.pointers[0]), array.unit);
    return PrivateField(array.variable, pointer, array.unit, u32(component.a));
}

void block_private_storage(View instruction, BlockValues values, ScalarHost memory, Host ir) on cpu
    requires nonzero(values.scalar) requires nonzero(ir.inspect) {
    ScalarHost scalars = memory;
    address context = scalars.context;
    bool indexed = instruction.tag == OP_LOAD_LOCAL_INDEXED || instruction.tag == OP_STORE_LOCAL_INDEXED;
    bool write = instruction.tag == OP_STORE_LOCAL || instruction.tag == OP_STORE_LOCAL_INDEXED;
    usize base = write ? instruction.a : instruction.b;
    usize reg = write ? (indexed ? instruction.d : instruction.b) : instruction.a;
    BuiltinScalar scalar = values.scalar(context, reg);
    u32 value = block_register(values.registers, reg);
    ShaderLocals locals = unsafe_position<ShaderStreams>(memory.streams).locals;
    if (!indexed) {
        u32 pointer = block_register(locals.slots, base);
        if (pointer != 0) {
            address body = reserve_scalar_words(scalars.streams, 4u64, 0u64).body;
            u64 words = write ? plain_store(body, 0u64, pointer, value) :
                plain_load(body, 0u64, shader_scalar_id(scalars.streams, scalar), value, pointer);
            finish_shader_body(memory.streams, words);
            return;
        }
    }

    PrivateField field = private_array_field(locals, scalars.streams, base, ir);
    u32 bytes = scalar_definition(field.unit).width / 8;
    u32 scalar_bytes = scalar_definition(scalar).width / 8;
    u32 count = (scalar_bytes + bytes - 1) / bytes;
    u32 byte_offset = field.offset + (indexed ? read_word(instruction.first.data, 0) : 0);
    array<u32,8> parts = array<u32,8>(0);
    address slots = address_of(parts[0]);
    u32 index = 0;
    u32 offset = 0;
    u32 width = 0;
    if (indexed) {
        offset = byte_offset == 0 ? 0 : shader_constant(scalars.streams, BuiltinScalar::U32, u64(byte_offset));
        width = bytes == 1 ? 0 : shader_constant(scalars.streams, BuiltinScalar::U32, u64(bytes));
        for (part in 1..count) {
            put(slots, u64(part), shader_constant(scalars.streams, BuiltinScalar::U32, u64(part)));
        }
        index = block_register(values.registers, write ? instruction.c : instruction.d);
    } else {
        u32 first = byte_offset / bytes;
        for (part in 0..count) {
            put(slots, u64(part), shader_constant(scalars.streams, BuiltinScalar::U32, u64(first + part)));
        }
    }
    u32 next = shader_next_id(scalars.streams);
    PrivateAddress input = PrivateAddress(shader_scalar_id(scalars.streams, BuiltinScalar::U32), field.pointer_type,
        field.variable, index, offset, width, count, next);
    address body = reserve_scalar_words(scalars.streams, 10u64 * u64(count) + 5u64, 0u64).body;
    // Each address replaces its part index after that index has been consumed.
    PrivateAddressWords emitted = private_address(input, slots, slots, body);
    finish_shader_body(memory.streams, emitted.words);
    shader_ids(scalars.streams, emitted.next - next);

    PayloadShape storage = PayloadShape(PayloadAccess::Local, scalar, field.unit, count);
    if (write) {
        u32 raw = encode_raw_bits(scalar, value, memory);
        emit_payload_store(storage, raw, slots, address(), memory);
    } else {
        u32 raw = emit_payload_load(storage, slots, 0, memory);
        BuiltinScalar unit = unsigned_scalar(scalar_definition(scalar).width);
        PayloadShape result = PayloadShape(PayloadAccess::Words, scalar, unit, 1);
        emit_payload_load(result, address_of(raw), value, memory);
    }
}

void finish_return_loop(ControlTargets targets, usize first, u32 predecessor, inout ReturnEdges scratch,
    StructuredHost host, ScalarHost scalars) on cpu {
    address edges = word_at(scratch.storage.data, first);
    u32 count = u32((scratch.used - first) / 2u64);
    u32 result = shader_ids(host.streams, 1);
    u32 not_returned = 0;
    u32 returned = 0;
    for (edge in 0..count) {
        if (read_word(edges, edge * 2 + 1) == 0) {
            if (not_returned == 0) { not_returned = shader_constant(scalars.streams, BuiltinScalar::Bool, 0u64); }
        } else {
            if (returned == 0) { returned = shader_constant(scalars.streams, BuiltinScalar::Bool, 1u64); }
        }
        if (not_returned != 0 && returned != 0) { break; }
    }
    u32 target = targets.return_loop != 0 ? targets.return_loop : targets.function_merge;
    u32 bool_type = shader_scalar_id(scalars.streams, BuiltinScalar::Bool);
    u32 merge = shader_ids(host.streams, 1);
    LoopReturn input = LoopReturn(bool_type, result, target, merge, not_returned, returned, count);
    finish_control_words(host.streams, dispatch_loop_return(input, edges, shader_body_tail(host.streams, 12u64 + 2u64 * u64(count))));
    // The child Phi consumed these pairs. Reuse that space for its parent predecessor.
    scratch.used = first;
    if (targets.return_loop != 0) {
        record_return_edge(scratch, predecessor, 1);
    }
}

void reject_shader(address streams, ShaderFailure rejection) on cpu {
    unsafe_position<ShaderStreams>(streams).rejection = rejection;
}

BlockFlow reject_shader_block(address streams, ShaderFailure rejection) on cpu {
    reject_shader(streams, rejection);
    return BlockFlow::Error;
}

BlockFlow emit_leaf(View value, StructuredHost host, BlockHost emit) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.textures.declaration)
    requires nonzero(emit.values.scalar) requires nonzero(emit.values.binary) {
    ScalarHost memory = emit.values.scalars;
    u32 kind = value.tag;
    if (kind == OP_PRINT) {
        return reject_shader_block(host.streams, ShaderFailure::Print);
    } else if (kind == OP_INVOKE || kind == OP_RAISE || kind == OP_CLEANUP) {
        return reject_shader_block(host.streams, ShaderFailure::CpuCall);
    } else if (kind == OP_TEXTURE_SAMPLE) {
        block_texture_sample(value, emit.ir.inspect(value.left), emit.values, emit.textures);
    } else if (kind == OP_TEXTURE_STORE) {
        block_texture_store(value, emit.ir.inspect(value.left), emit.values, emit.textures);
    } else if (kind <= OP_TEXTURE_FETCH) {
        return reject_shader_block(host.streams, ShaderFailure::CpuTexture);
    } else if (kind == OP_APPEND) {
        block_append(value, emit.values, emit.paging, emit.subgroup.ballot_type, memory, host);
    } else if (kind == OP_ATOMIC) {
        View target = emit.ir.inspect(value.left);
        if (target.tag != INDEXED_DATA && target.tag != INDEXED_TILE) {
            return reject_shader_block(host.streams, ShaderFailure::AtomicAddress);
        }
        block_atomic(value, target, emit.ir.inspect(value.right), emit, memory);
    } else if (kind == OP_TILE_BARRIER) {
        tile_workgroup_sync(0x148, memory);
    } else if (kind == OP_TILE_PUBLISH) {
        block_tile_publish(value, emit.values, emit.tile, memory);
    } else if (kind == OP_TILE_COLLECTIVE) {
        block_tile_collective(value, emit, memory, host);
    } else if (kind == OP_TILE_LENGTH || kind == OP_TILE_LANE) {
        ScalarHost stream = memory;
        u32 type_id = shader_scalar_id(stream.streams, emit.values.scalar(stream.context, value.a));
        u32 result = block_register(emit.values.registers, value.a);
        ShaderTileState tile = unsafe_position<ShaderStreams>(stream.streams).tile;
        u32 id = kind == OP_TILE_LANE ? tile.lane : tile.length;
        address body = reserve_scalar_words(stream.streams, 4u64, 0u64).body;
        finish_shader_body(memory.streams, copy_shader_value(body, 0u64, type_id, result, id));
    } else if (kind == OP_TILE_LOAD) {
        TileKey key = tile_key(emit.tile.tiles, value.b, u32(value.d), emit.ir);
        u32 index = block_register(emit.values.registers, value.c);
        block_tile_read(emit.values, emit.tile, key, index, 0, value.a, memory);
    } else if (kind == OP_SUBGROUP) {
        block_subgroup(value, emit.values, emit.subgroup, memory);
    } else if (kind == OP_VIEW_LOAD) {
        PageInputs page = block_view_page(emit.paging, emit.values.registers, value.first,
            emit.ir.inspect(value.left), emit.values.scalars);
        page.index = block_register(emit.values.registers, value.b);
        page.word = u32(value.c);
        page.has_word = 1;
        block_physical_access(page, value.a, false, emit.values, memory);
    } else if (kind == OP_RAY_QUERY) {
        block_ray_query(value, emit.ir.inspect(value.left).first, emit.values, emit.rays, host);
    } else if (kind == OP_POSITION_ADDRESS || kind == OP_BUFFER_STRIDE) {
        return reject_shader_block(host.streams, ShaderFailure::CpuAddress);
    } else if (kind == OP_LOAD_INDEXED || kind == OP_STORE_INDEXED) {
        View source = emit.ir.inspect(value.left);
        if (source.tag == INDEXED_POINTER) {
            return reject_shader_block(host.streams, ShaderFailure::CpuAddress);
        }
        bool write = kind == OP_STORE_INDEXED;
        if (source.tag == INDEXED_TILE) {
            TileKey key = tile_key(emit.tile.tiles, source.a, u32(value.c), emit.ir);
            u32 index = block_register(emit.values.registers, source.b);
            u32 offset = block_register(emit.values.registers, write ? value.a : value.b);
            if (write) {
                block_tile_write(emit.values, emit.tile, key, index, offset, value.b, memory);
            } else {
                block_tile_read(emit.values, emit.tile, key, index, offset, value.a, memory);
            }
        } else {
            address registers = emit.values.registers;
            PageInputs page = emit.paging;
            if (source.tag == INDEXED_DATA) {
                page = block_dataset_page(emit.paging, memory.streams, source.a);
                page.index = block_register(registers, source.b);
            } else {
                page = block_view_page(page, registers, source.first, emit.ir.inspect(source.left), emit.values.scalars);
                page.index = block_register(registers, source.a);
            }
            page.word = u32(value.c);
            page.has_word = 1;
            page.extra = block_register(registers, write ? value.a : value.b);
            block_physical_access(page, write ? value.b : value.a, write, emit.values, memory);
        }
    } else if (kind == OP_FUNCTION_ADDRESS) {
        return reject_shader_block(host.streams, ShaderFailure::CpuFunction);
    } else if (kind == OP_CONSTANT) {
        BuiltinScalar scalar = BuiltinScalar(u32(value.c));
        if (scalar == BuiltinScalar::F32 || scalar == BuiltinScalar::F64) {
            block_float_constant(value, emit.values, memory);
        } else {
            ScalarHost stream = emit.values.scalars;
            put(emit.values.registers, u64(value.a), shader_constant(stream.streams, scalar, u64(value.b)));
        }
    } else if (kind == OP_INDEX_VALUE) {
        ScalarHost stream = emit.values.scalars;
        u32 type_id = shader_scalar_id(stream.streams, emit.values.scalar(stream.context, value.a));
        u32 result = block_register(emit.values.registers, value.a);
        address body = reserve_scalar_words(stream.streams, 4u64, 0u64).body;
        u64 length = copy_shader_value(body, 0u64, type_id, result, unsafe_position<ShaderStreams>(host.streams).index);
        finish_scalar_words(emit.values.scalars.streams, ScalarWords(length, 0u64));
    } else if (kind == OP_UNIFORM) {
        block_uniform(value, emit.values);
    } else if (kind >= OP_LOAD_LOCAL && kind <= OP_STORE_LOCAL_INDEXED) {
        block_private_storage(value, emit.values, memory, emit.ir);
    } else if (kind == OP_LOAD || kind == OP_STORE) {
        bool write = kind == OP_STORE;
        PageInputs page = block_dataset_page(emit.paging, memory.streams, write ? value.a : value.b);
        page.index = block_register(emit.values.registers, write ? value.b : value.c);
        page.word = u32(write ? value.c : value.d);
        page.has_word = 1;
        block_physical_access(page, write ? value.d : value.a, write, emit.values, memory);
    } else if (kind >= OP_UNARY && kind <= OP_SELECT_VALUE) {
        ScalarWords written = block_calculation(value, emit.values, emit.ir);
        if (kind == OP_MATH && written.body == 0u64) {
            return reject_shader_block(host.streams, ShaderFailure::FloatMath);
        }
        finish_scalar_words(emit.values.scalars.streams, written);
    }
    return BlockFlow::Next;
}

enum BlockResume : u32 { Scope=0; Then=1; Else=2; LoopTest=3; LoopBody=4; };
struct BlockFrame {
    Span parent;
    usize next;
    ControlTargets outer;
    Span second;
    usize test;
    usize first_edge;
    u32 label;
    bool returning;
    u32 yes_reaches;
    BlockResume resume;
};
struct BlockScratch { EmitStorage frames; ReturnEdges returns; };

address block_frame(address frames, usize index) on cpu {
    return unsafe_address(address_bits(frames) + index * size_of<BlockFrame>());
}

BlockScratch block_scratch() on cpu {
    EmitStorage empty = EmitStorage(address(), 0u64);
    return BlockScratch(empty, ReturnEdges(empty, 0u64));
}

void release_block_scratch(BlockScratch scratch) on cpu {
    release_emit_storage(scratch.frames);
    release_emit_storage(scratch.returns.storage);
}

LoopLabels block_loop_labels(u32 head) on cpu {
    return LoopLabels(head, head + 1, head + 2, head + 3, head + 4);
}

BlockFlow emit_block(Span input, inout BlockScratch scratch, StructuredHost host, BlockHost emit) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.textures.declaration)
    requires nonzero(emit.values.scalar) requires nonzero(emit.values.binary) {
    ScalarHost scalars = emit.values.scalars;
    Span code = input;
    ControlTargets targets = ControlTargets(0, 0, 0, 0);
    BlockFlow flow = BlockFlow::Next;
    usize index = 0u64;
    usize depth = 0u64;
    while (flow != BlockFlow::Error) {
        if (flow == BlockFlow::Next && index < code.count) {
            address instruction = unsafe_address(address_bits(code.data) + index * code.stride);
            View value = emit.ir.inspect(Node(instruction, N_INSTRUCTION));
            index += 1u64;
            u32 kind = value.tag;
            if (kind == OP_SCOPE || kind == OP_BRANCH || kind == OP_LOOP_VALUE) {
                BlockFrame frame = BlockFrame(code, index, targets, value.second, value.a, 0u64, 0, false, 0, BlockResume::Scope);
                if (kind == OP_SCOPE) {
                    u32 merge = shader_ids(host.streams, 2);
                    u32 selector = shader_constant(scalars.streams, BuiltinScalar::U32, 0u64);
                    finish_control_words(host.streams, open_function_scope(merge, selector, merge + 1,
                        shader_body_tail(host.streams, 8u64)));
                    frame.label = merge;
                    targets = ControlTargets(0, 0, merge, 0);
                } else if (kind == OP_BRANCH) {
                    u32 yes = shader_ids(host.streams, 3);
                    u32 condition = block_register(emit.values.registers, value.a);
                    finish_control_words(host.streams, open_selection(yes + 2, condition, yes, yes + 1,
                        shader_body_tail(host.streams, 9u64)));
                    frame.label = yes;
                    frame.resume = BlockResume::Then;
                } else {
                    u32 head = shader_ids(host.streams, 5);
                    LoopLabels labels = block_loop_labels(head);
                    bool returning = targets.function_merge != 0 && has_function_exit(value.second, emit.ir) != 0;
                    frame.label = head;
                    frame.resume = BlockResume::LoopTest;
                    frame.returning = returning;
                    frame.first_edge = scratch.returns.used;
                    targets = ControlTargets(labels.end, labels.next, targets.function_merge,
                        returning ? labels.end : targets.return_loop);
                    finish_control_words(host.streams, open_loop(labels, shader_body_tail(host.streams, 12u64)));
                }
                reserve_emit_storage(scratch.frames, depth + 1u64, size_of<BlockFrame>());
                unsafe_position<BlockFrame>(block_frame(scratch.frames.data, depth)) = frame;
                depth += 1u64;
                code = value.first;
                index = 0u64;
            } else if (kind == OP_EXIT_VALUE) {
                u32 destination = targets.function_merge;
                if (targets.return_loop != 0) {
                    record_return_edge(scratch.returns, shader_label(scalars.streams), 1);
                    destination = targets.return_loop;
                }
                finish_control_words(host.streams, leave_control(destination, shader_body_tail(host.streams, 2u64)));
                flow = BlockFlow::Stop;
            } else if (kind == OP_BREAK_VALUE) {
                if (targets.return_loop == targets.end && targets.end != 0) {
                    record_return_edge(scratch.returns, shader_label(scalars.streams), 0);
                }
                finish_control_words(host.streams, leave_control(targets.end, shader_body_tail(host.streams, 2u64)));
                flow = BlockFlow::Stop;
            } else if (kind == OP_CONTINUE_VALUE) {
                finish_control_words(host.streams, leave_control(targets.next, shader_body_tail(host.streams, 2u64)));
                flow = BlockFlow::Stop;
            } else {
                flow = emit_leaf(value, host, emit);
            }
            continue;
        }

        if (depth == 0u64) { break; }
        address top = block_frame(scratch.frames.data, depth - 1u64);
        BlockFrame frame = unsafe_position<BlockFrame>(top);
        u32 reaches = u32(flow == BlockFlow::Next);
        flow = BlockFlow::Next;
        if (frame.resume == BlockResume::Then) {
            finish_control_words(host.streams, next_control_block(frame.label + 2, frame.label + 1, reaches,
                shader_body_tail(host.streams, 4u64)));
            unsafe_position<BlockFrame>(top).yes_reaches = reaches;
            unsafe_position<BlockFrame>(top).resume = BlockResume::Else;
            code = frame.second;
            index = 0u64;
            continue;
        }
        if (frame.resume == BlockResume::LoopTest) {
            if (frame.returning) {
                record_return_edge(scratch.returns, shader_label(scalars.streams), 0);
            }
            u32 test = block_register(emit.values.registers, frame.test);
            finish_control_words(host.streams, test_loop(block_loop_labels(frame.label), test,
                shader_body_tail(host.streams, 6u64)));
            unsafe_position<BlockFrame>(top).resume = BlockResume::LoopBody;
            code = frame.second;
            index = 0u64;
            continue;
        }

        depth -= 1u64;
        code = frame.parent;
        index = frame.next;
        targets = frame.outer;
        if (frame.resume == BlockResume::Scope) {
            finish_control_words(host.streams, next_control_block(frame.label, frame.label, reaches,
                shader_body_tail(host.streams, 4u64)));
        } else if (frame.resume == BlockResume::Else) {
            ControlWords close = close_selection(frame.label + 2, frame.yes_reaches, reaches,
                shader_body_tail(host.streams, 4u64));
            finish_control_words(host.streams, close);
            flow = close.reaches_next == 0 ? BlockFlow::Stop : BlockFlow::Next;
        } else {
            LoopLabels labels = block_loop_labels(frame.label);
            finish_control_words(host.streams, close_loop(labels, reaches, shader_body_tail(host.streams, 8u64)));
            if (frame.returning) {
                finish_return_loop(targets, frame.first_edge, labels.end, scratch.returns, host, scalars);
            }
        }
    }
    return flow;
}

BlockFlow emit_instruction_block(Span code, StructuredHost host, BlockHost emit) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.textures.declaration)
    requires nonzero(emit.values.scalar) requires nonzero(emit.values.binary) {
    BlockScratch scratch = block_scratch();
    BlockFlow flow = emit_block(code, scratch, host, emit);
    release_block_scratch(scratch);
    return flow;
}

void emit_tile_phases(u32 active, StructuredHost control, TilePhaseHost host, BlockHost emit) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.textures.declaration)
    requires nonzero(emit.values.scalar) requires nonzero(emit.values.binary)
    requires nonzero(host.phase) {
    ScalarHost stream = emit.values.scalars;
    ScalarHost memory = stream;
    BlockScratch scratch = block_scratch();
    usize index = 0u64;
    while (index < host.phases.count) {
        TilePhaseView phase = host.phase(host.phases.data, index);
        index += 1u64;
        u32 before = shader_label(stream.streams);
        u32 execute = shader_ids(control.streams, 2);
        u32 end = execute + 1;
        finish_control_words(control.streams, open_selection(end, active, execute, end, shader_body_tail(control.streams, 9u64)));
        if (emit_block(phase.code, scratch, control, emit) == BlockFlow::Error) { break; }
        Span empty = Span(address(), 0u64, 0u64);
        View step = address_bits(phase.step.data) == 0u64
            ? View(0, 0u64, 0u64, 0u64, 0u64, empty, empty, phase.step, phase.step)
            : emit.ir.inspect(phase.step);
        if (step.tag == OP_TILE_PUBLISH) { block_tile_publish(step, emit.values, emit.tile, memory); }
        u32 producer = shader_label(stream.streams);
        finish_control_words(control.streams, next_control_block(end, end, 1, shader_body_tail(control.streams, 4u64)));
        usize saved_index = 0u64;
        while (saved_index < phase.saved.count) {
            TilePrivateKey slot = tile_private_at(phase.saved, saved_index);
            saved_index += 1u64;
            if (slot.space == TilePrivateSpace::Local) { continue; }
            u32 value = block_register(emit.values.registers, slot.index);
            // Module constants dominate both paths. Only live SSA registers need a Phi for the inactive tail.
            if (shader_constant_by_id(unsafe_position<ShaderStreams>(stream.streams).constants, value) == address()) {
                u32 result = shader_ids(control.streams, 1);
                BuiltinScalar scalar = emit.values.scalar(stream.context, slot.index);
                u32 type_id = shader_scalar_id(stream.streams, scalar);
                u32 zero = shader_constant(stream.streams, scalar, 0u64);
                address body = shader_body_tail(control.streams, 7u64);
                u64 words = phi_two(body, 0u64, type_id, result, value, producer, zero, before);
                finish_control_words(control.streams, ControlWords(words, 0, 1));
                put(emit.values.registers, slot.index, result);
            }
        }
        if (step.tag == OP_TILE_PUBLISH || step.tag == OP_TILE_BARRIER) {
            tile_workgroup_sync(0x148, memory);
        } else if (step.tag == OP_TILE_COLLECTIVE) {
            block_tile_collective(step, emit, memory, control);
        }
    }
    release_block_scratch(scratch);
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

u32 block_span_register(address registers, Span values, usize index) on cpu {
    address at = unsafe_address(address_bits(values.data) + index * values.stride);
    return block_register(registers, unsafe_position<usize>(at));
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

enum AtomicOperation:u32 {
    Load=0; Store=1; Add=2; Sub=3; Exchange=4; CompareExchange=5;
    Min=6; Max=7; And=8; Or=9; Xor=10;
};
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


u64 phi_two(address body, u64 at, u32 type, u32 result,
            u32 first_value, u32 first_block, u32 second_value, u32 second_block) on cpu {
    put(body, at, instruction(245, 7));
    put(body, at + 1u64, type);
    put(body, at + 2u64, result);
    put(body, at + 3u64, first_value);
    put(body, at + 4u64, first_block);
    put(body, at + 5u64, second_value);
    put(body, at + 6u64, second_block);
    return at + 7u64;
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
                        uint_type, initial, input.counter, input.device_scope, zero, 0, 0, 0), word_at(body, at));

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
                        desired, old, zero), word_at(body, at));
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

DispatchValue dispatch_ceil(address body, DispatchValue cursor, DispatchScalars types,
                            u32 value, u32 divisor) on cpu {
    u32 quotient = cursor.next;
    u32 remainder = quotient + 1;
    u32 partial = remainder + 1;
    u32 carry = partial + 1;
    u32 result = carry + 1;
    u32 uint_type = types.uint_type;
    u64 at = words_four(body, cursor.words, 134, uint_type, quotient, value, divisor);
    at = words_four(body, at, 137, uint_type, remainder, value, divisor);
    at = words_four(body, at, 171, types.bool_type, partial, remainder, types.zero);
    at = select_words(body, at, uint_type, carry, partial, types.one, types.zero);
    at = words_four(body, at, 128, uint_type, result, quotient, carry);
    return DispatchValue(at, result + 1, result);
}

DispatchValue dispatch_groups(address body, DispatchValue cursor, DispatchScalars types,
                              u32 count, u32 width, bool collective) on cpu {
    DispatchValue groups = dispatch_ceil(body, cursor, types, count, width);
    if (!collective) { return groups; }
    u32 empty = groups.next;
    u32 nonzero = empty + 1;
    u64 at = words_four(body, groups.words, 170, types.bool_type, empty, groups.value, types.zero);
    at = select_words(body, at, types.uint_type, nonzero, empty, types.one, groups.value);
    return DispatchValue(at, nonzero + 1, nonzero);
}

struct StageBranch { u32 run; u32 end; };

u32 stage_op(inout StageCursor out, u32 op, u32 ty, u32 a, u32 b) on cpu {
    u32 result = out.next;
    out.words = words_four(out.body, out.words, op, ty, result, a, b);
    out.next = result + 1;
    return result;
}

u32 stage_aligned_load(inout StageCursor out, u32 ty, u32 pointer, u32 alignment) on cpu {
    u32 result = out.next;
    out.words = aligned_load(out.body, out.words, ty, result, pointer, alignment);
    out.next = result + 1;
    return result;
}

u32 stage_load(inout StageCursor out, u32 ty, u32 pointer, bool physical) on cpu {
    if (physical) {
        return stage_aligned_load(out, ty, pointer, 4);
    }
    u32 result = out.next;
    out.words = words_three(out.body, out.words, 61, ty, result, pointer);
    out.next = result + 1;
    return result;
}

PageAddressResult stage_address(inout StageCursor out, PageAddress input, u32 index, u32 step) on cpu {
    PageAddress request = input;
    request.index = index;
    request.next = out.next;
    PageAddressResult result = page_address(request, step, word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
    return result;
}

StageBranch stage_branch(inout StageCursor out, u32 condition, bool skip_selected) on cpu {
    u32 run = out.next;
    u32 end = run + 1;
    out.words = open_conditional(out.body, out.words, end, condition,
        skip_selected ? end : run, skip_selected ? run : end);
    out.words = words_one(out.body, out.words, 248, run);
    out.next = end + 1;
    return StageBranch(run, end);
}

StageBranch stage_open(inout StageCursor out, u32 condition) on cpu {
    return stage_branch(out, condition, false);
}

void stage_close(inout StageCursor out, u32 end) on cpu {
    out.words = words_one(out.body, out.words, 249, end);
    out.words = words_one(out.body, out.words, 248, end);
}

u32 stage_phi(inout StageCursor out, u32 ty, u32 a, u32 edge_a, u32 b, u32 edge_b) on cpu {
    u32 result = out.next;
    out.words = phi_two(out.body, out.words, ty, result, a, edge_a, b, edge_b);
    out.next = result + 1;
    return result;
}

u32 sort_ballot(inout StageCursor out, u32 ty, u32 vector, u32 scope, u32 predicate) on cpu {
    u32 vote = stage_op(out, 339, vector, scope, predicate);
    return stage_op(out, 81, ty, vote, 0);
}

u32 stage_select(inout StageCursor out, u32 ty, u32 condition, u32 yes, u32 no) on cpu {
    u32 result = out.next;
    out.words = select_words(out.body, out.words, ty, result, condition, yes, no);
    out.next = result + 1;
    return result;
}

u32 stage_unary(inout StageCursor out, u32 op, u32 ty, u32 value) on cpu {
    u32 result = out.next;
    out.words = words_three(out.body, out.words, op, ty, result, value);
    out.next = result + 1;
    return result;
}

extern "C" u64 workgroup_barrier(address body, u64 at, u32 scope, u32 semantics) on cpu {
    return words_three(body, at, 224, scope, scope, semantics);
}

void stage_barrier(inout StageCursor out, u32 scope, u32 semantics) on cpu {
    out.words = workgroup_barrier(out.body, out.words, scope, semantics);
}

StageWords encode_sort_rank(SortRankEmission input, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    DispatchScalars types = input.scalars;
    u32 u = types.uint_type;
    u32 b = types.bool_type;
    u32 zero = types.zero;
    bool histogram = input.histogram != 0;

    u32 wave = stage_load(out, u, input.wave_input, false);
    u32 lane = stage_load(out, u, input.lane_input, false);
    u32 group = stage_op(out, 134, u, input.index, input.width);
    u32 wave_base = stage_op(out, 132, u, wave, input.wave_width);
    u32 local = stage_op(out, 128, u, wave_base, lane);
    u32 base = stage_op(out, 132, u, group, input.width);
    u32 index = stage_op(out, 128, u, base, local);
    u32 active = stage_op(out, 176, b, index, input.count);

    // Both values stay in SSA. Histogram needs only the key.
    StageBranch read = stage_open(out, active);
    PageAddressResult source = stage_address(out, input.source, index, histogram ? 0 : input.pair_step);
    u32 loaded = stage_load(out, u, source.pointer, true);
    u32 ordinal = zero;
    if (!histogram) { ordinal = stage_load(out, u, source.second, true); }
    stage_close(out, read.end);
    u32 key = stage_phi(out, u, zero, input.label, loaded, read.run);
    if (!histogram) { ordinal = stage_phi(out, u, zero, input.label, ordinal, read.run); }

    u32 shifted = stage_op(out, 194, u, key, input.shift);
    u32 digit = stage_op(out, 199, u, shifted, input.mask);
    u32 equal = sort_ballot(out, u, input.ballot_type, input.subgroup_scope, active);
    for (bit in 0..4) {
        u32 masked = stage_op(out, 199, u, digit, input.bit_masks[bit]);
        u32 set = stage_op(out, 171, b, masked, zero);
        u32 selected = sort_ballot(out, u, input.ballot_type, input.subgroup_scope, set);
        u32 inverted = stage_unary(out, 200, u, selected);
        u32 matching = stage_select(out, u, set, selected, inverted);
        equal = stage_op(out, 199, u, equal, matching);
    }
    u32 bit = stage_op(out, 196, u, types.one, lane);
    u32 lower = stage_op(out, 130, u, bit, types.one);
    u32 prior = stage_op(out, 199, u, equal, lower);
    u32 rank = stage_unary(out, 205, u, prior);
    u32 total = stage_unary(out, 205, u, equal);

    // Each of the two waves owns its sixteen bins.
    u32 init = stage_op(out, 176, b, local, input.wave_width);
    StageBranch clear = stage_open(out, init);
    u32 cell = stage_op(out, 65, input.shared_pointer, input.shared, local);
    out.words = words_two(body, out.words, 62, cell, zero);
    stage_close(out, clear.end);
    stage_barrier(out, input.workgroup_scope, input.shared_semantics);

    u32 first = stage_op(out, 170, b, rank, zero);
    u32 leader = stage_op(out, 167, b, first, active);
    u32 wave_bin = stage_op(out, 132, u, wave, input.bins);
    u32 own_bin = stage_op(out, 128, u, wave_bin, digit);
    StageBranch write = stage_open(out, leader);
    u32 cell_out = stage_op(out, 65, input.shared_pointer, input.shared, own_bin);
    out.words = words_two(body, out.words, 62, cell_out, total);
    stage_close(out, write.end);
    stage_barrier(out, input.workgroup_scope, input.shared_semantics);

    DispatchValue groups = dispatch_groups(body, DispatchValue(out.words, out.next, 0), types, input.count, input.width, true);
    out.words = groups.words;
    out.next = groups.next;
    if (histogram) {
        u32 writes_bin = stage_op(out, 176, b, local, input.bins);
        StageBranch sum = stage_open(out, writes_bin);
        u32 a = stage_op(out, 65, input.shared_pointer, input.shared, local);
        u32 next_bin = stage_op(out, 128, u, local, input.bins);
        u32 c = stage_op(out, 65, input.shared_pointer, input.shared, next_bin);
        u32 x = stage_load(out, u, a, false);
        u32 y = stage_load(out, u, c, false);
        u32 sum_bin = stage_op(out, 128, u, x, y);
        u32 row = stage_op(out, 132, u, local, groups.value);
        u32 slot = stage_op(out, 128, u, row, group);
        PageAddressResult target = stage_address(out, input.totals, slot, 0);
        out.words = words_four(body, out.words, 62, target.pointer, sum_bin, 2, 4);
        stage_close(out, sum.end);
        return StageWords(out.words, out.next, sum.end);
    }

    StageBranch scatter = stage_open(out, active);
    u32 prior_bin = stage_op(out, 65, input.shared_pointer, input.shared, digit);
    u32 prior_wave = stage_load(out, u, prior_bin, false);
    u32 is_first_wave = stage_op(out, 170, b, wave, zero);
    u32 previous = stage_select(out, u, is_first_wave, zero, prior_wave);
    u32 own_rank = stage_op(out, 128, u, rank, previous);
    u32 row = stage_op(out, 132, u, digit, groups.value);
    u32 slot = stage_op(out, 128, u, row, group);
    PageAddressResult offsets = stage_address(out, input.totals, slot, 0);
    u32 offset = stage_load(out, u, offsets.pointer, true);
    u32 index_out = stage_op(out, 128, u, offset, own_rank);
    PageAddressResult target = stage_address(out, input.target, index_out, input.pair_step);
    out.words = words_four(body, out.words, 62, target.pointer, key, 2, 4);
    out.words = words_four(body, out.words, 62, target.second, ordinal, 2, 4);
    stage_close(out, scatter.end);
    return StageWords(out.words, out.next, scatter.end);
}

DispatchValue dispatch_min(address body, DispatchValue cursor, DispatchScalars types, u32 a, u32 b) on cpu {
    u32 less = cursor.next;
    u32 result = less + 1;
    u64 at = words_four(body, cursor.words, 176, types.bool_type, less, a, b);
    at = select_words(body, at, types.uint_type, result, less, a, b);
    return DispatchValue(at, result + 1, result);
}

struct DispatchValue { u64 words; u32 next; u32 value; };
struct DispatchGrid {
    DispatchScalars scalars;
    u32 wide_type;
    u32 table_pointer;
    u32 page_pointer;
    u32 word_pointer;
    u32 descriptor;
    u32 width;
    u32 max_x;
    u32 max_y;
    u32 capacity;
    u32 collective;
    u32 bins;
    u32 first_byte;
    u32 histogram_byte;
    u32 width_shift;
    u32 record_bytes;
    array<u32,3> field_bytes;
};

DispatchGrid prepare_dispatch_grid(DispatchLayout layout, u32 max_x, u32 max_y,
    u32 capacity, bool collective, u32 first_byte, u32 histogram_byte, ScalarHost host) on cpu {
    DispatchScalars types = DispatchScalars(shader_scalar_id(host.streams, BuiltinScalar::U32),
        shader_scalar_id(host.streams, BuiltinScalar::Bool), shader_constant(host.streams, BuiltinScalar::U32, 0u64),
        shader_constant(host.streams, BuiltinScalar::U32, 1u64));
    u32 width = shader_constant(host.streams, BuiltinScalar::U32, u64(layout.width));
    u32 bins = histogram_byte == 0 ? 0 : shader_constant(host.streams, BuiltinScalar::U32, 16u64);
    u32 shift = shader_constant(host.streams, BuiltinScalar::U32, u64(layout.width_shift));
    u32 stride = shader_constant(host.streams, BuiltinScalar::U64, u64(layout.record_bytes));
    array<u32,3> fields = array<u32,3>(shader_constant(host.streams, BuiltinScalar::U64, 4u64),
        shader_constant(host.streams, BuiltinScalar::U64, 8u64), shader_constant(host.streams, BuiltinScalar::U64, 12u64));
    return DispatchGrid(types, shader_scalar_id(host.streams, BuiltinScalar::U64),
        layout.table_pointer, layout.page_pointer, layout.word_pointer, layout.descriptor,
        width, max_x, max_y, capacity, u32(collective), bins, first_byte, histogram_byte, shift, stride, fields);
}

u64 dispatch_grid_capacity(read DispatchGrid input) on cpu {
    // First record, optional histogram setup and one loop body for the hierarchy.
    return 25u64 + 167u64 + (input.bins != 0 ? 56u64 + 167u64 : 0u64)
        + (input.capacity != 0 ? 96u64 + 167u64 : 0u64);
}

DispatchValue dispatch_pointer(address body, DispatchValue cursor, DispatchGrid input,
                               u32 base, u32 offset) on cpu {
    u32 physical = base;
    u32 next = cursor.next;
    u64 at = cursor.words;
    if (offset != 0) {
        physical = next;
        at = words_four(body, at, 128, input.wide_type, physical, base, offset);
        next += 1;
    }
    at = words_three(body, at, 120, input.word_pointer, next, physical);
    return DispatchValue(at, next + 1, next);
}

DispatchValue dispatch_record(address body, DispatchValue cursor, DispatchGrid input,
                              u32 base, u32 count) on cpu {
    DispatchScalars types = input.scalars;
    u32 zero = types.zero;
    DispatchValue output = cursor;
    DispatchValue groups = DispatchValue(cursor.words, cursor.next, zero);
    u32 x = zero;
    u32 y = zero;
    u32 z = zero;
    if (count != zero || input.collective != 0) {
        groups = dispatch_groups(body, cursor, types, count, input.width, input.collective != 0);
        DispatchValue columns = dispatch_min(body, groups, types, groups.value, input.max_x);
        DispatchValue rows = dispatch_ceil(body, columns, types, groups.value, input.max_x);
        DispatchValue height = dispatch_min(body, rows, types, rows.value, input.max_y);
        DispatchValue depth = dispatch_ceil(body, height, types, rows.value, input.max_y);
        x = columns.value;
        y = height.value;
        z = depth.value;
        output = depth;
    }
    array<u32,4> values = array<u32,4>(x, y, z, count);
    for (i in 0..4) {
        u32 offset = i == 0 ? 0 : input.field_bytes[i - 1];
        DispatchValue pointer = dispatch_pointer(body, output, input, base, offset);
        u64 at = words_four(body, pointer.words, 62, pointer.value, values[i], 2, 4);
        output = DispatchValue(at, pointer.next, 0);
    }
    return DispatchValue(output.words, output.next, groups.value);
}

DispatchValue dispatch_levels(address body, DispatchValue cursor, DispatchGrid input,
                              u32 base, u32 count, u32 capacity) on cpu {
    DispatchValue first = dispatch_record(body, cursor, input, base, count);
    if (capacity == 0) { return first; }

    StageCursor out = StageCursor(body, first.words, first.next);
    DispatchScalars types = input.scalars;
    u32 u = types.uint_type;
    u32 first_next = stage_op(out, 128, input.wide_type, base, input.record_bytes);
    u32 before = out.next;
    u32 header = before + 1;
    u32 run = header + 1;
    u32 repeat = run + 1;
    u32 end = repeat + 1;
    u32 next_count = end + 1;
    u32 next_capacity = next_count + 1;
    u32 next_base = next_capacity + 1;
    out.next = next_base + 1;
    stage_close(out, before);
    stage_close(out, header);

    u32 current = stage_phi(out, u, first.value, before, next_count, repeat);
    u32 remaining = stage_phi(out, u, capacity, before, next_capacity, repeat);
    u32 record = stage_phi(out, input.wide_type, first_next, before, next_base, repeat);
    u32 more = stage_op(out, 172, types.bool_type, remaining, input.width);
    out.words = words_three(body, out.words, 246, end, repeat, 0);
    out.words = words_three(body, out.words, 250, more, run, end);
    out.words = words_one(body, out.words, 248, run);

    DispatchValue emitted = dispatch_record(body, DispatchValue(out.words, out.next, 0), input, record, current);
    out.words = emitted.words;
    out.next = emitted.next;
    stage_close(out, repeat);
    u32 last = stage_op(out, 130, u, remaining, types.one);
    u32 groups_minus_one = stage_op(out, 194, u, last, input.width_shift);
    out.words = words_three(body, out.words, 83, u, next_count, emitted.value);
    out.words = words_four(body, out.words, 128, u, next_capacity, groups_minus_one, types.one);
    out.words = words_four(body, out.words, 128, input.wide_type, next_base, record, input.record_bytes);
    out.words = words_one(body, out.words, 249, header);
    out.words = words_one(body, out.words, 248, end);
    return DispatchValue(out.words, out.next, first.value);
}

DispatchValue encode_dispatch_grid(DispatchGrid input, u32 count, u32 next, address body) on cpu {
    // The command and the shader consume the same first page of indirect records.
    u32 header = next;
    u32 table = header + 1;
    u32 page = table + 1;
    u32 base = page + 1;
    u32 zero = input.scalars.zero;
    u64 at = words_five(body, 0u64, 65, input.table_pointer, header, input.descriptor, zero, zero);
    at = words_three(body, at, 61, input.wide_type, table, header);
    at = words_three(body, at, 120, input.page_pointer, page, table);
    at = words_five(body, at, 61, input.wide_type, base, page, 2, 8);
    StageCursor out = StageCursor(body, at, base + 1);
    u32 first = input.first_byte == 0 ? base : stage_op(out, 128, input.wide_type, base, input.first_byte);
    DispatchValue cursor = DispatchValue(out.words, out.next, 0);
    if (input.bins == 0) {
        return dispatch_levels(body, cursor, input, first, count, input.capacity);
    }

    DispatchValue root = dispatch_record(body, cursor, input, first, count);
    out.words = root.words;
    out.next = root.next;
    u32 histogram = stage_op(out, 132, input.scalars.uint_type, root.value, input.bins);
    u32 slots = 0;
    if (input.capacity != 0) {
        DispatchValue groups = dispatch_groups(body, DispatchValue(out.words, out.next, 0),
            input.scalars, input.capacity, input.width, true);
        out.words = groups.words;
        out.next = groups.next;
        slots = stage_op(out, 132, input.scalars.uint_type, groups.value, input.bins);
    }
    u32 histogram_base = stage_op(out, 128, input.wide_type, base, input.histogram_byte);
    return dispatch_levels(body, DispatchValue(out.words, out.next, 0), input, histogram_base, histogram, slots);
}

struct SortKeyWords {
    PageAddress source; PageAddress target;
    u32 step; u32 unit_type; u32 bytes;
    bool wide_float; bool floating;
    u32 shift; u32 bias; u32 inverted;
};

StageWords encode_sort_key(SortKeyWords key_input, u32 active, u32 first, u32 next, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, next);
    StageBranch run = stage_open(out, active);
    u32 word_type = key_input.target.u32_type;
    PageAddressResult work = stage_address(out, key_input.target, key_input.target.index, key_input.step);
    u32 original = first != 0 ? key_input.target.index : stage_load(out, word_type, work.second, true);
    PageAddressResult field = stage_address(out, key_input.source, original, key_input.wide_float ? key_input.step : 0);
    u32 key = stage_aligned_load(out, key_input.unit_type, field.pointer, key_input.bytes);
    if (key_input.unit_type != word_type) { key = stage_unary(out, 113, word_type, key); }
    if (key_input.floating) {
        u32 sign = key_input.wide_float ? stage_load(out, word_type, field.second, true) : key;
        u32 negative = stage_op(out, 194, word_type, sign, key_input.shift);
        u32 mask = stage_op(out, 130, word_type, key_input.target.zero, negative);
        if (key_input.bias != 0) { mask = stage_op(out, 197, word_type, mask, key_input.bias); }
        key = stage_op(out, 198, word_type, key, mask);
    } else if (key_input.bias != 0) {
        key = stage_op(out, 198, word_type, key, key_input.bias);
    }
    if (key_input.inverted != 0) { key = stage_op(out, 198, word_type, key, key_input.inverted); }
    out.words = aligned_store(body, out.words, work.pointer, key, 4);
    out.words = aligned_store(body, out.words, work.second, original, 4);
    stage_close(out, run.end);
    return StageWords(out.words, out.next, run.end);
}

struct SortKeyInput {
    PageInputs target;
    PageInputs source;
    BuiltinScalar scalar;
    u32 descending;
    u32 first;
    u32 active;
};

u32 sort_initialize(SortKeyInput input, ScalarHost host) on cpu {
    ScalarDefinition definition = scalar_definition(input.scalar);
    PhysicalShape shape = physical_shape(input.scalar);
    bool wide_float = input.scalar == BuiltinScalar::F64;
    bool floating = input.scalar == BuiltinScalar::F32 || wide_float;
    u32 step = shader_constant(host.streams, BuiltinScalar::U64, 4u64);
    PageAddress target = prepare_page(input.target, shader_physical_pointer(host.streams, BuiltinScalar::U32), host);
    PageAddress source = prepare_page(input.source, shader_physical_pointer(host.streams, shape.unit), host);
    u32 unit_type = shader_scalar_id(host.streams, shape.unit);
    u32 shift = floating ? shader_constant(host.streams, BuiltinScalar::U32, 31u64) : 0;
    u32 bias_bits = input.scalar == BuiltinScalar::F32 ? 0x80000000
        : definition.signed == 0 ? 0 : u32(1u64 << u64(definition.width - 1));
    u32 bias = bias_bits == 0 ? 0 : shader_constant(host.streams, BuiltinScalar::U32, u64(bias_bits));
    u32 inverted = input.descending == 0 ? 0 : shader_constant(host.streams, BuiltinScalar::U32, 4294967295u64);

    // One active branch, at most two paired page addresses, key loads and stores.
    SortKeyWords key = SortKeyWords(source, target, step, unit_type, shape.bytes, wide_float, floating, shift, bias, inverted);
    u32 next = shader_next_id(host.streams);
    address body = shader_body_tail(host.streams, 306u64);
    StageWords out = encode_sort_key(key, input.active, input.first, next, body);
    finish_shader_body(host.streams, out.words);
    shader_ids(host.streams, out.next - next);
    return out.label;
}

StageWords encode_sort_gather(PageAddress indices, read RecordCopyPlan layout, u32 active, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, indices.next);
    StageBranch run = stage_open(out, active);
    PageAddressResult at = stage_address(out, indices, indices.index, 0);
    u32 original = stage_load(out, indices.u32_type, at.pointer, true);
    copy_record(out, layout, original, indices.index);
    stage_close(out, run.end);
    return StageWords(out.words, out.next, run.end);
}

struct ScatterInput {
    PageAddress flag;
    u32 count;
    u32 active;
    u32 bool_type;
    u32 prefix_descriptor;
};

struct ScatterRecords { address copy; u32 count_descriptor; u32 count_word; };
struct ScatterIndices { u32 descriptor; DispatchGrid grid; };
enum ScatterTarget:u32 { Records(ScatterRecords)=0; Indices(ScatterIndices)=1; };

void scatter_count(inout StageCursor out, PageAddress flag, read ScatterTarget target, u32 count) on cpu {
    match (target) {
        ScatterTarget::Records(records) {
            PageAddress field = flag;
            field.descriptor = records.count_descriptor;
            field.word = records.count_word;
            PageAddressResult at = stage_address(out, field, field.zero, 0);
            out.words = words_four(out.body, out.words, 62, at.pointer, count, 2, 4);
        }
        ScatterTarget::Indices(indices) {
            DispatchValue written = encode_dispatch_grid(indices.grid, count, out.next, word_at(out.body, out.words));
            out.words += written.words;
            out.next = written.next;
        }
    }
}

void scatter_selected(inout StageCursor out, PageAddress flag, read ScatterTarget target, u32 prefix) on cpu {
    match (target) {
        ScatterTarget::Records(records) {
            copy_record(out, unsafe_position<RecordCopyPlan>(records.copy), flag.index, prefix);
        }
        ScatterTarget::Indices(indices) {
            PageAddress field = flag;
            field.descriptor = indices.descriptor;
            field.word = flag.zero;
            PageAddressResult at = stage_address(out, field, prefix, 0);
            out.words = words_four(out.body, out.words, 62, at.pointer, flag.index, 2, 4);
        }
    }
}

StageWords emit_scatter(ScatterInput input, read ScatterTarget target, u32 next, address body) on cpu {
    PageAddress flag = input.flag;
    StageCursor out = StageCursor(body, 0u64, next);
    u32 first = stage_op(out, 170, input.bool_type, flag.index, flag.zero);
    StageBranch first_branch = stage_open(out, first);
    u32 empty = stage_op(out, 170, input.bool_type, input.count, flag.zero);
    StageBranch empty_branch = stage_open(out, empty);
    scatter_count(out, flag, target, flag.zero);
    stage_close(out, empty_branch.end);
    stage_close(out, first_branch.end);

    StageBranch active_branch = stage_open(out, input.active);
    PageAddressResult flag_at = stage_address(out, flag, flag.index, 0);
    u32 flag_value = stage_load(out, flag.u32_type, flag_at.pointer, true);
    u32 keep = stage_op(out, 171, input.bool_type, flag_value, flag.zero);

    PageAddress prefix_field = flag;
    prefix_field.descriptor = input.prefix_descriptor;
    prefix_field.word = flag.zero;
    PageAddressResult prefix_at = stage_address(out, prefix_field, flag.index, 0);
    u32 prefix = stage_load(out, flag.u32_type, prefix_at.pointer, true);
    StageBranch keep_branch = stage_open(out, keep);
    scatter_selected(out, flag, target, prefix);
    stage_close(out, keep_branch.end);

    u32 after_index = stage_op(out, 128, flag.u32_type, flag.index, flag.one);
    u32 last = stage_op(out, 170, input.bool_type, after_index, input.count);
    StageBranch last_branch = stage_open(out, last);
    u32 chosen = out.next;
    out.next += 1;
    out.words = select_words(body, out.words, flag.u32_type, chosen, keep, flag.one, flag.zero);
    u32 total = stage_op(out, 128, flag.u32_type, prefix, chosen);
    scatter_count(out, flag, target, total);
    stage_close(out, last_branch.end);
    stage_close(out, active_branch.end);
    return StageWords(out.words, out.next, active_branch.end);
}

StageWords encode_record_scatter(ScatterInput input, address record_copy,
    u32 count_descriptor, u32 count_word, address body) on cpu {
    let target = ScatterTarget::Records(ScatterRecords(record_copy, count_descriptor, count_word));
    return emit_scatter(input, target, input.flag.next, body);
}

u32 encode_index_scatter(ScatterInput input, u32 target_descriptor,
    DispatchLayout layout, u32 max_x, u32 max_y, u32 first_byte, ScalarHost host) on cpu {
    DispatchGrid grid = prepare_dispatch_grid(layout, max_x, max_y, 0, false, first_byte, 0, host);
    u32 next = shader_next_id(host.streams);
    // Fixed scatter and one paged index store.
    u64 scatter_words = 326u64 + 109u64 + 5u64;
    address body = reserve_scalar_words(host.streams, scatter_words + 2u64 * dispatch_grid_capacity(grid), 0u64).body;
    let target = ScatterTarget::Indices(ScatterIndices(target_descriptor, grid));
    StageWords emitted = emit_scatter(input, target, next, body);
    finish_shader_body(host.streams, emitted.words);
    shader_ids(host.streams, emitted.next - next);
    return emitted.label;
}

u64 widen_component(address body, u64 at, PrefixIndexEmission input,
                    u32 vector, u32 component, u32 result) on cpu {
    u32 narrow = result - 1;
    u64 end = words_four(body, at, 81, input.uint_type, narrow, vector, component);
    return words_three(body, end, 113, input.wide_type, result, narrow);
}

u32 dispatch_push_word(inout StageCursor out, DispatchPush push, u32 word) on cpu {
    u32 pointer = out.next;
    out.words = words_five(out.body, out.words, 65, push.pointer_type, pointer, push.block, push.zero, word);
    out.next = pointer + 1;
    return stage_load(out, push.uint_type, pointer, false);
}

void declare_dispatch_continuation(u32 type_id, u32 result, u32 spec_id, u32 bytes,
    inout ShaderStreams streams) on cpu {
    address decorations = shader_stream_tail(streams.decorations, 4u64);
    streams.decorations.used += words_three(decorations, 0u64, 71, result, 1, spec_id);
    address output = shader_stream_tail(streams.definitions, 5u64);
    streams.definitions.used += words_four(output, 0u64, 50, type_id, result, bytes, 0);
}

PayloadRead dispatch_count_index(DispatchPush push, u32 word, u32 field, u32 first, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, first);
    u32 base = dispatch_push_word(out, push, word);
    u32 index = stage_op(out, 128, push.uint_type, base, field);
    return PayloadRead(out.words, out.next, index);
}

struct DispatchArguments { u32 count; u32 max_x; u32 max_y; u32 capacity; };

DispatchArguments read_dispatch_arguments(PageInputs prefix, DispatchPush push, u32 fixed,
    u32 has_fixed, u32 domain_word, bool levels, ScalarHost host) on cpu {
    bool prefixed = prefix.descriptor != 0;
    bool read_domain = levels && has_fixed == 0 && prefixed;
    u32 zero = push.zero;
    u32 count = prefixed ? physical_scalar_read(PhysicalAccess(prefix, BuiltinScalar::U32, 0, 0), host) : 0;
    u32 count_word = !prefixed || read_domain
        ? shader_constant(host.streams, BuiltinScalar::U32, u64(domain_word)) : 0;
    u32 one = shader_constant(host.streams, BuiltinScalar::U32, 1u64);
    u32 next = shader_next_id(host.streams);
    u64 read_words = prefixed && !read_domain ? 20u64 : 30u64;
    address reads = reserve_scalar_words(host.streams, read_words, 0u64).body;
    StageCursor out = StageCursor(reads, 0u64, next);
    if (!prefixed) { count = dispatch_push_word(out, push, count_word); }
    u32 max_x = dispatch_push_word(out, push, zero);
    u32 max_y = dispatch_push_word(out, push, one);
    u32 capacity = read_domain ? dispatch_push_word(out, push, count_word)
        : levels && has_fixed == 0 ? count : 0;
    finish_shader_body(host.streams, out.words);
    shader_ids(host.streams, out.next - next);
    if (levels && has_fixed != 0) {
        capacity = shader_constant(host.streams, BuiltinScalar::U32, u64(fixed));
    }

    return DispatchArguments(count, max_x, max_y, capacity);
}

PrefixIndexWords encode_linear_index(DispatchPush push, u32 wide_type, u32 bool_type,
    u32 local, u32 one, u32 first, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, first);
    u32 base = dispatch_push_word(out, push, one);
    u32 local_wide = stage_unary(out, 113, wide_type, local);
    u32 base_wide = stage_unary(out, 113, wide_type, base);
    u32 linear = stage_op(out, 128, wide_type, local_wide, base_wide);
    u32 count = dispatch_push_word(out, push, push.zero);
    u32 count_wide = stage_unary(out, 113, wide_type, count);
    u32 active = stage_op(out, 176, bool_type, linear, count_wide);
    u32 index = stage_unary(out, 113, push.uint_type, linear);
    return PrefixIndexWords(out.words, out.next, index, count, active, 0, 0, 0);
}

PrefixIndexWords encode_prefix_index(PrefixIndexEmission input, address body) on cpu {
    u32 groups = input.next;
    u32 x = groups + 1;
    u32 y = x + 2;
    u32 z = y + 2;
    u32 groups_x = z + 1;
    u32 groups_x_wide = groups_x + 1;
    u32 groups_y = groups_x_wide + 1;
    u32 groups_y_wide = groups_y + 1;
    u32 wide_type = input.wide_type;
    u64 at = words_three(body, 0u64, 61, input.vector_type, groups, input.num_groups);
    at = words_three(body, at, 113, wide_type, x, input.global_x);
    at = widen_component(body, at, input, input.global, 1, y);
    at = widen_component(body, at, input, input.global, 2, z);
    at = widen_component(body, at, input, groups, 0, groups_x_wide);
    at = widen_component(body, at, input, groups, 1, groups_y_wide);

    u32 zrows = groups_y_wide + 1;
    u32 row = zrows + 1;
    u32 pitch = row + 1;
    u32 offset = pitch + 1;
    u32 linear = offset + 1;
    at = words_four(body, at, 132, wide_type, zrows, z, groups_y_wide);
    at = words_four(body, at, 128, wide_type, row, y, zrows);
    at = words_four(body, at, 132, wide_type, pitch, groups_x_wide, input.wide_width);
    at = words_four(body, at, 132, wide_type, offset, row, pitch);
    at = words_four(body, at, 128, wide_type, linear, x, offset);

    u32 uint_type = input.uint_type;
    u32 bool_type = input.bool_type;
    u32 count = linear + 1;
    u32 count_wide = count + 1;
    u32 active = count_wide + 1;
    at = words_five(body, at, 61, uint_type, count, input.count_pointer, 2, 4);
    at = words_three(body, at, 113, wide_type, count_wide, count);
    at = words_four(body, at, 176, bool_type, active, linear, count_wide);
    u32 index = active + 1;
    u32 label = 0;

    if (input.collective != 0) {
        // Each row begins on a workgroup boundary, so X alone gives the lane.
        u32 lane = index;
        u32 lane_wide = lane + 1;
        u32 group_first = lane_wide + 1;
        at = words_four(body, at, 137, uint_type, lane, input.global_x, input.width);
        at = words_three(body, at, 113, wide_type, lane_wide, lane);
        at = words_four(body, at, 130, wide_type, group_first, linear, lane_wide);

        // An empty collective still runs its first group to publish its identity.
        u32 empty = group_first + 1;
        u32 nonzero_count = empty + 1;
        u32 group_limit = nonzero_count + 1;
        u32 present = group_limit + 1;
        at = words_four(body, at, 170, bool_type, empty, count, input.zero);
        at = select_words(body, at, uint_type, nonzero_count, empty, input.one, count);
        at = words_three(body, at, 113, wide_type, group_limit, nonzero_count);
        at = words_four(body, at, 176, bool_type, present, group_first, group_limit);

        u32 proceed = present + 1;
        u32 stop = proceed + 1;
        at = open_conditional(body, at, proceed, present, proceed, stop);
        at = words_one(body, at, 248, stop);
        put(body, at, instruction(253, 1));
        at = words_one(body, at + 1u64, 248, proceed);
        index = stop + 1;
        label = proceed;
    }

    at = words_three(body, at, 113, uint_type, index, linear);
    return PrefixIndexWords(at, index + 1, index, count, active, label, groups_x, groups_y);
}

SharedAddressWords write_shared_addresses(SharedAddress input, address offsets, address pointers, address body) on cpu {
    u64 at = 0u64;
    u32 node = input.node;
    u32 next = input.next;
    if (input.scale != 0) {
        at = words_four(body, at, 132, input.index_type, next, node, input.scale);
        node = next;
        next += 1;
    }
    for (part in 0..input.count) {
        u32 offset = read_word(offsets, part);
        u32 index = node;
        if (offset != 0) {
            at = words_four(body, at, 128, input.index_type, next, node, offset);
            index = next;
            next += 1;
        }
        at = words_four(body, at, 65, input.pointer_type, next, input.variable, index);
        put(pointers, u64(part), next);
        next += 1;
    }
    return SharedAddressWords(at, next);
}

SharedAddressWords shared_addresses(SharedAddress input, address offsets, address body) on cpu {
    return write_shared_addresses(input, offsets, offsets, body);
}

void tree_node_address(inout StageCursor out, TreeComponent component, u32 uint_type,
    u32 node, address pointers) on cpu {
    SharedAddress request = SharedAddress(uint_type, component.pointer_type, component.shared,
        node, component.scale, component.count, out.next);
    SharedAddressWords result = shared_addresses(request, pointers, word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
}

u32 read_stage_payload(inout StageCursor out, PayloadEmission input, address pointers, address shifts) on cpu {
    PayloadEmission request = input;
    request.next = out.next;
    PayloadRead result = payload_read(request, pointers, shifts, word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
    return result.value;
}

void write_stage_payload(inout StageCursor out, PayloadEmission input, u32 value, address pointers, address shifts) on cpu {
    PayloadEmission request = input;
    request.next = out.next;
    PayloadWrite result = payload_write(request, value, pointers, shifts, address(), word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
}


u32 stage_group_remaining(inout StageCursor out, u32 uint_type, u32 index, u32 lane, u32 count) on cpu {
    u32 begin = stage_op(out, 130, uint_type, index, lane);
    return stage_op(out, 130, uint_type, count, begin);
}

void group_remaining(address body, u32 uint_type, u32 index, u32 lane, u32 count, u32 first) on cpu {
    StageCursor out = StageCursor(body, 0u64, first);
    stage_group_remaining(out, uint_type, index, lane, count);
}

struct TileRangeWords { u64 words; u32 next; u32 lane; u32 length; };

TileRangeWords tile_range(address body, u32 uint_type, u32 bool_type, u32 index, u32 count, u32 width, u32 first) on cpu {
    StageCursor out = StageCursor(body, 0u64, first);
    u32 lane = stage_op(out, 137, uint_type, index, width);
    u32 remaining = stage_group_remaining(out, uint_type, index, lane, count);
    u32 tail = stage_op(out, 176, bool_type, remaining, width);
    u32 length = stage_select(out, uint_type, tail, remaining, width);
    return TileRangeWords(out.words, out.next, lane, length);
}

array<u32,2> stage_collective_writer(inout StageCursor out, u32 bool_type, u32 lane,
    u32 active, u32 count, u32 zero) on cpu {
    u32 first_lane = stage_op(out, 170, bool_type, lane, zero);
    u32 empty = stage_op(out, 170, bool_type, count, zero);
    u32 needed = stage_op(out, 166, bool_type, active, empty);
    u32 writer = stage_op(out, 167, bool_type, first_lane, needed);
    return array<u32,2>(writer, empty);
}

StageBranch scan_tree_branch(inout StageCursor out, u32 uint_type, u32 bool_type, u32 lane, u32 mask) on cpu {
    u32 bits = stage_op(out, 199, uint_type, lane, mask);
    u32 selected = stage_op(out, 170, bool_type, bits, mask);
    return stage_open(out, selected);
}

struct TreeWords { u64 body; u64 decorations; u32 next; u32 label; };

TreeExit finish_tree_words(address streams,TreeWords words) on cpu {
    finish_scalar_words(streams, ScalarWords(words.body, words.decorations));
    return TreeExit(words.next, words.label);
}

TreeWords stage_tree_layer(inout StageCursor out, TreeLayer input, u32 global_index,
    address components, u32 count, address own, address decorations) on cpu {
    u32 node = input.lane;
    bool reduction = global_index != 0;
    bool local_slots = address_bits(own) != 0u64;
    StageBranch branch;
    if (reduction) {
        u32 selected = stage_op(out, 176, input.bool_type, node, input.stride);
        branch = stage_open(out, selected);
    } else if (input.tile_capacity == 0) {
        branch = scan_tree_branch(out, input.uint_type, input.bool_type, node, input.selector);
    } else {
        u32 one_based = stage_op(out, 128, input.uint_type, node, input.one);
        u32 scaled = stage_op(out, 132, input.uint_type, one_based, input.selector);
        node = stage_op(out, 130, input.uint_type, scaled, input.one);
        u32 selected = stage_op(out, 176, input.bool_type, node, input.tile_capacity);
        branch = stage_open(out, selected);
    }
    u32 other = stage_op(out, reduction ? 128 : 130, input.uint_type, node, input.stride);
    u32 has_right = 0;
    u64 decorated = 0u64;
    for (index in 0..count) {
        TreeComponent component = unsafe_position<TreeComponent>(
            unsafe_address(address_bits(components) + u64(index) * size_of<TreeComponent>()));
        array<u32,2> left_slots = array<u32,2>(component.low, component.high);
        array<u32,2> right_slots = left_slots;
        array<u32,2> shift_slots = array<u32,2>(0, component.shift);
        address left = address_of(left_slots[0]);
        address right = address_of(right_slots[0]);
        address shifts = address_of(shift_slots[0]);
        PayloadEmission payload = PayloadEmission(PayloadAccess::Local, component.raw_type, input.uint_type,
            4, component.count, out.next);

        if (reduction) {
            left = word_at(own, 2u64 * u64(index));
        } else {
            tree_node_address(out, component, input.uint_type, other, left);
        }
        u32 a = read_stage_payload(out, payload, left, shifts);
        if (!reduction && local_slots) {
            right = word_at(own, 2u64 * u64(index));
        } else {
            tree_node_address(out, component, input.uint_type, reduction ? other : node, right);
        }
        u32 b = read_stage_payload(out, payload, right, shifts);
        bool reverse = input.down != 0 && component.operation != CollectiveOperation::Sum;
        CollectivePair pair = CollectivePair(component.operation, component.scalar, component.raw_type,
            component.value_type, input.bool_type, reverse ? b : a, reverse ? a : b, out.next);
        CollectiveWords combined = collective_pair(pair, word_at(out.body, out.words), word_at(decorations, decorated));
        out.words += combined.body;
        decorated += combined.decorations;
        out.next = combined.next;

        u32 value = combined.value;
        bool floating = component.scalar == BuiltinScalar::F32 || component.scalar == BuiltinScalar::F64;
        if (input.down == 0 && floating && component.operation != CollectiveOperation::Sum) {
            if (has_right == 0) {
                u32 right_begin = reduction
                    ? stage_op(out, 128, input.uint_type, global_index, input.stride)
                    : stage_op(out, 128, input.uint_type, other, input.one);
                has_right = stage_op(out, 176, input.bool_type, right_begin, input.remaining);
            }
            value = stage_select(out, component.raw_type, has_right, value, a);
        }
        if (input.down != 0) {
            write_stage_payload(out, payload, b, left, shifts);
        }
        write_stage_payload(out, payload, value, reduction ? left : right, shifts);
    }
    stage_close(out, branch.end);
    stage_barrier(out, input.scope, input.semantics);
    return TreeWords(out.words, decorated, out.next, branch.end);
}

PrivateAddressWords private_address(PrivateAddress input, address parts, address pointers, address body) on cpu {
    u64 at = 0u64;
    u32 next = input.next;
    u32 position = input.index;
    if (input.offset != 0) {
        at = words_four(body, at, 128, input.index_type, next, position, input.offset);
        position = next;
        next += 1;
    }
    if (input.width != 0) {
        at = words_four(body, at, 134, input.index_type, next, position, input.width);
        position = next;
        next += 1;
    }
    for (part in 0..input.count) {
        u32 index = read_word(parts, part);
        if (position != 0) {
            if (part == 0) {
                index = position;
            } else {
                at = words_four(body, at, 128, input.index_type, next, position, index);
                index = next;
                next += 1;
            }
        }
        at = words_four(body, at, 65, input.pointer_type, next, input.variable, index);
        put(pointers, u64(part), next);
        next += 1;
    }
    return PrivateAddressWords(at, next);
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
    at += open_selection(merge, block_span_register(registers, results, 0u64), yes, no, word_at(body, at)).words;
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

    at += next_control_block(merge, no, 1, word_at(body, at)).words;
    at += close_selection(merge, 1, 1, word_at(body, at)).words;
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

void block_ray_query(View source, Span direction_values, BlockValues values, Span queries, StructuredHost host) on cpu {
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
    u64 base_flags = closest ? 1u64 : 5u64;
    u32 flags = shader_constant(stream.streams, BuiltinScalar::U32, base_flags);
    u32 cull_flags = 0;
    u32 selected = 0;
    if (culling) {
        cull_flags = shader_constant(stream.streams, BuiltinScalar::U32, base_flags | 16u64);
        selected = shader_ids(stream.streams, 1);
    }
    u32 mask = shader_constant(stream.streams, BuiltinScalar::U32, 255u64);
    u32 committed = shader_constant(stream.streams, BuiltinScalar::U32, 1u64);
    u32 zero = shader_constant(stream.streams, BuiltinScalar::U32, 0u64);
    u32 float_zero = closest ? shader_constant(stream.streams, BuiltinScalar::F32, 0u64) : 0;
    u32 u32_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    u32 bool_type = shader_scalar_id(stream.streams, BuiltinScalar::Bool);
    u32 first = shader_ids(stream.streams, 9);
    address body = shader_body_tail(host.streams, (closest ? 587u64 : 61u64) + (culling ? 6u64 : 0u64));
    u64 at = 0u64;
    if (culling) {
        u32 condition = block_register(registers, unsafe_position<usize>(source.right.data));
        at = select_words(body, at, u32_type, selected, condition, cull_flags, flags);
        flags = selected;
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
    at += open_loop(loop, word_at(body, at)).words;
    at = words_three(body, at, 4477, bool_type, more, query);
    at += test_loop(loop, more, word_at(body, at)).words;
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

struct TileCell { BuiltinScalar unit; u32 slot; u32 byte; u32 present; };
struct TileLocation { u32 pointer; u32 byte; };

TileCell tile_storage_cell(TileStorage storage, TileKey key) on cpu {
    TileKey aligned = TileKey(key.storage, key.owner, key.byte & 0xfffffffc);
    address row = tile_key_row(storage.placed, aligned);
    u32 byte = key.byte % 4;
    if (row == address()) { return TileCell(BuiltinScalar::U32, 0, byte, 0); }
    TilePlacedWord placed = unsafe_position<TilePlacedWord>(row);
    return TileCell(placed.unit, u32(placed.position), placed.part + byte, 1);
}

TileLocation tile_cell_address(TileCell cell, TilePlanes planes, u32 index, u32 offset, u32 width, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    u32 bias = 0;
    u32 bytes = 0;
    u32 lanes = 0;
    if (offset != 0) {
        if (cell.byte != 0) { bias = shader_constant(stream.streams, BuiltinScalar::U32, u64(cell.byte)); }
        bytes = shader_constant(stream.streams, BuiltinScalar::U32, u64(scalar_definition(cell.unit).width / 8));
        lanes = shader_constant(stream.streams, BuiltinScalar::U32, u64(width));
    }
    u32 base = cell.slot == 0 ? 0 : shader_constant(stream.streams, BuiltinScalar::U32, u64(cell.slot * width));
    u32 next = shader_next_id(stream.streams);
    StageCursor out = StageCursor(reserve_scalar_words(stream.streams, 30u64, 0u64).body, 0u64, next);
    u32 ty = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    u32 at = index;
    u32 byte = cell.byte;
    if (offset != 0) {
        byte = bias == 0 ? offset : stage_op(out, 128, ty, offset, bias);
        u32 cell_index = stage_op(out, 134, ty, byte, bytes);
        u32 lane_offset = stage_op(out, 132, ty, cell_index, lanes);
        at = stage_op(out, 128, ty, index, lane_offset);
    }
    if (base != 0) { at = stage_op(out, 128, ty, at, base); }
    bool wide = cell.unit == BuiltinScalar::U64;
    u32 pointer_type = wide ? planes.wide_pointer : planes.narrow_pointer;
    u32 variable = wide ? planes.wide : planes.narrow;
    u32 pointer = stage_op(out, 65, pointer_type, variable, at);
    finish_shader_body(memory.streams, out.words);
    shader_ids(stream.streams, out.next - next);
    return TileLocation(pointer, byte);
}

u32 tile_storage_pointer(TileStorage storage, TileKey key, u32 index, u32 offset, ScalarHost memory) on cpu {
    TileCell cell = tile_storage_cell(storage, key);
    return tile_cell_address(cell, storage.planes, index, offset, storage.width, memory).pointer;
}

u32 tile_storage_read(TileStorage storage, TileKey key, u32 index, u32 offset,
    BuiltinScalar scalar, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    TileCell cell = tile_storage_cell(storage, key);
    TileLocation at = tile_cell_address(cell, storage.planes, index, offset, storage.width, memory);
    u32 width = scalar_definition(scalar).width;
    u32 cell_width = scalar_definition(cell.unit).width;
    if (width < cell_width) {
        u32 bytes = cell_width / 8;
        u32 ty = shader_scalar_id(stream.streams, BuiltinScalar::U32);
        u32 cell_type = shader_scalar_id(stream.streams, cell.unit);
        u32 shift = 0;
        u32 cell_bytes = 0;
        u32 bits_per_byte = 0;
        if (offset == 0) {
            u32 bits = at.byte % bytes * 8;
            if (bits != 0) { shift = shader_constant(stream.streams, BuiltinScalar::U32, u64(bits)); }
        } else {
            cell_bytes = shader_constant(stream.streams, BuiltinScalar::U32, u64(bytes));
            bits_per_byte = shader_constant(stream.streams, BuiltinScalar::U32, 8u64);
        }
        u32 next = shader_next_id(stream.streams);
        StageCursor out = StageCursor(reserve_scalar_words(stream.streams, 19u64, 0u64).body, 0u64, next);
        u32 raw = stage_load(out, cell_type, at.pointer, false);
        if (offset != 0) {
            u32 byte = stage_op(out, 137, ty, at.byte, cell_bytes);
            shift = stage_op(out, 132, ty, byte, bits_per_byte);
        }
        if (shift != 0) { raw = stage_op(out, 194, cell_type, raw, shift); }
        finish_shader_body(memory.streams, out.words);
        shader_ids(stream.streams, out.next - next);
        return emit_payload_load(PayloadShape(PayloadAccess::Words, scalar, cell.unit, 1), address_of(raw), 0, memory);
    }
    array<u32,2> pointers = array<u32,2>(at.pointer, 0);
    u32 count = 1;
    if (width > cell_width) {
        TileKey high = TileKey(key.storage, key.owner, key.byte + 4);
        pointers[1] = tile_storage_pointer(storage, high, index, offset, memory);
        count = 2;
    }
    return emit_payload_load(PayloadShape(PayloadAccess::Local, scalar, cell.unit, count), address_of(pointers[0]), 0, memory);
}

void block_tile_read(BlockValues values, TileStorage storage, TileKey key, u32 index, u32 offset,
    usize dst, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    BuiltinScalar scalar = values.scalar(memory.context, dst);
    u32 raw = tile_storage_read(storage, key, index, offset, scalar, memory);
    PayloadShape shape = PayloadShape(PayloadAccess::Words, scalar, unsigned_scalar(scalar_definition(scalar).width), 1);
    emit_payload_load(shape, address_of(raw), block_register(values.registers, dst), memory);
}

void block_tile_write(BlockValues values, TileStorage storage, TileKey key, u32 index, u32 offset,
    usize src, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    BuiltinScalar scalar = values.scalar(memory.context, src);
    PhysicalShape shape = physical_shape(scalar);
    array<u32,2> pointers = array<u32,2>(0);
    for (part in 0..shape.count) {
        TileKey word = TileKey(key.storage, key.owner, key.byte + part * 4);
        pointers[part] = tile_storage_pointer(storage, word, index, offset, memory);
    }
    u32 raw = encode_raw_bits(scalar, block_register(values.registers, src), memory);
    emit_payload_store(PayloadShape(PayloadAccess::Physical, scalar, shape.unit, shape.count),
        raw, address_of(pointers[0]), address(), memory);
}

void emit_shared_store(TileCell cell, TilePlanes planes, u32 index, u32 width, u32 value, ScalarHost memory) on cpu {
    u32 pointer = tile_cell_address(cell, planes, index, 0, width, memory).pointer;
    ScalarHost stream = memory;
    address body = reserve_scalar_words(stream.streams, 3u64, 0u64).body;
    finish_shader_body(memory.streams, plain_store(body, 0u64, pointer, value));
}

void pack_record_field(PackedField field, u32 word_type, u32 zero, address packed, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    u32 bits = field.offset % 4 * 8;
    u32 shift = bits == 0 ? 0 : shader_constant(stream.streams, BuiltinScalar::U32, u64(bits));
    u32 high = field.bytes > 4 ? shader_constant(stream.streams, BuiltinScalar::U32, 32u64) : 0;
    u32 next = shader_next_id(stream.streams);
    u64 capacity = field.bytes > 4 ? 33u64 : 14u64;
    StageCursor out = StageCursor(reserve_scalar_words(stream.streams, capacity, 0u64).body, 0u64, next);
    pack_field(out, field, word_type, zero, shift, high, packed);
    finish_shader_body(memory.streams, out.words);
    shader_ids(stream.streams, out.next - next);
}

void emit_tile_input(TileInputLayout input, TileInputSource source, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, u64(input.width));
    u32 uint_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    u32 bool_type = shader_scalar_id(stream.streams, BuiltinScalar::Bool);
    u32 next = shader_next_id(stream.streams);
    address range_body = reserve_scalar_words(stream.streams, 26u64, 0u64).body;
    TileRangeWords range = tile_range(range_body, uint_type, bool_type, input.page.index, input.count, width, next);
    finish_shader_body(memory.streams, range.words);
    shader_ids(stream.streams, range.next - next);

    bool loading = false;
    u32 end = input.label;
    // Each aligned word has four positions and three fragment widths (1, 2, 4 bytes).
    // The ordered input set has unique (position, width) pairs.
    array<PackedField,12> fields = array<PackedField,12>(PackedField(0, 0, 0, 0));
    address scratch = address_of(fields[0]);
    usize cell_index = 0u64;
    usize fragment_index = 0u64;
    while (cell_index < source.cells.count) {
        address row_address = unsafe_address(address_bits(source.cells.data) + cell_index * source.cells.stride);
        TilePlacedWord row = unsafe_position<TilePlacedWord>(row_address);
        cell_index += 1u64;
        if (row.key.storage != 0u64) { break; }

        bool wide = row.unit == BuiltinScalar::U64;
        if (wide && row.part != 0) { continue; }
        usize first = fragment_index;
        if (!wide) {
            while (fragment_index < source.fragments.count) {
                TileInputFragment fragment = tile_input_fragment(source.fragments, fragment_index);
                if (fragment.binding > row.key.owner ||
                    (fragment.binding == row.key.owner && fragment.byte >= row.key.byte)) { break; }
                fragment_index += 1u64;
            }
            first = fragment_index;
            while (fragment_index < source.fragments.count) {
                TileInputFragment fragment = tile_input_fragment(source.fragments, fragment_index);
                if (fragment.binding != row.key.owner || (fragment.byte & 0xfffffffc) != row.key.byte) { break; }
                fragment_index += 1u64;
            }
            if (first == fragment_index) { continue; }
        }
        if (!loading) {
            u32 load = shader_ids(stream.streams, 2);
            end = load + 1;
            address selection = reserve_scalar_words(stream.streams, 9u64, 0u64).body;
            finish_shader_body(memory.streams, open_selection(end, input.active, load, end, selection).words);
            loading = true;
        }

        PageInputs page = input.page;
        page.descriptor = block_register(input.descriptors, row.key.owner);
        page.word = row.key.byte;
        u32 value;
        if (wide) {
            value = physical_scalar_read(PhysicalAccess(page, BuiltinScalar::U64, 0, 0), memory);
        } else {
            usize part = first;
            while (part < fragment_index) {
                TileInputFragment fragment = tile_input_fragment(source.fragments, part);
                page.word = fragment.byte;
                u32 raw = physical_scalar_read(PhysicalAccess(page, fragment.unit, 0, 0), memory);
                u32 ty = shader_scalar_id(stream.streams, fragment.unit);
                u32 bytes = scalar_definition(fragment.unit).width / 8;
                address slot = unsafe_address(address_bits(scratch) + (part - first) * size_of<PackedField>());
                unsafe_position<PackedField>(slot) = PackedField(raw, fragment.byte % 4, ty, bytes);
                part += 1u64;
            }
            u32 zero = shader_constant(stream.streams, BuiltinScalar::U32, 0u64);
            value = zero;
            usize count = fragment_index - first;
            part = 0u64;
            while (part < count) {
                address slot = unsafe_address(address_bits(scratch) + part * size_of<PackedField>());
                pack_record_field(unsafe_position<PackedField>(slot), uint_type, zero, address_of(value), memory);
                part += 1u64;
            }
        }
        TileCell cell = TileCell(row.unit, u32(row.position), row.part, 1);
        emit_shared_store(cell, input.planes, range.lane, input.width, value, memory);
    }
    if (loading) {
        address merge = reserve_scalar_words(stream.streams, 4u64, 0u64).body;
        finish_shader_body(memory.streams, next_control_block(end, end, 1, merge).words);
        tile_workgroup_sync(0x148, memory);
    }
    unsafe_position<ShaderStreams>(stream.streams).tile.lane = range.lane;
    unsafe_position<ShaderStreams>(stream.streams).tile.length = range.length;
    unsafe_position<ShaderStreams>(stream.streams).current_label = end;
}

void tile_workgroup_sync(u32 semantics_value, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(stream.streams, BuiltinScalar::U32, u64(semantics_value));
    address barrier = reserve_scalar_words(stream.streams, 4u64, 0u64).body;
    finish_shader_body(memory.streams, workgroup_barrier(barrier, 0u64, scope, semantics));
}

void block_tile_publish(View publication, BlockValues values, TileStorage storage, ScalarHost memory) on cpu
    requires nonzero(values.scalar) {
    ScalarHost stream = memory;
    u32 lane = unsafe_position<ShaderStreams>(stream.streams).tile.lane;
    address context = stream.context;
    Span registers = publication.first;
    Span offsets = publication.second;
    u32 word_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    u32 packed_word = 0;
    u32 packed = 0;
    // Publication fields follow the value layout. Pruning keeps their relative order.
    usize i = 0u64;
    while (i < registers.count) {
        address field = unsafe_address(address_bits(offsets.data) + i * offsets.stride);
        u32 offset = unsafe_position<u32>(field);
        u32 word = offset - offset % 4;
        if (packed != 0 && word != packed_word) {
            TileKey key = TileKey(1u64, publication.a, packed_word);
            emit_shared_store(tile_storage_cell(storage, key), storage.planes, lane, storage.width, packed, memory);
            packed = 0;
        }
        address reg = unsafe_address(address_bits(registers.data) + i * registers.stride);
        usize source = unsafe_position<usize>(reg);
        BuiltinScalar type = values.scalar(context, source);
        u32 raw = encode_raw_bits(type, block_register(values.registers, source), memory);
        u32 width = scalar_definition(type).width;
        if (width == 64) {
            TileKey key = TileKey(1u64, publication.a, offset);
            TileCell cell = tile_storage_cell(storage, key);
            if (cell.present != 0) { emit_shared_store(cell, storage.planes, lane, storage.width, raw, memory); }
        } else {
            u32 raw_type = shader_scalar_id(stream.streams, unsigned_scalar(width));
            packed_word = word;
            pack_record_field(PackedField(raw, offset % 4, raw_type, width / 8), word_type, 0, address_of(packed), memory);
        }
        i += 1u64;
    }
    if (packed != 0) {
        TileKey key = TileKey(1u64, publication.a, packed_word);
        emit_shared_store(tile_storage_cell(storage, key), storage.planes, lane, storage.width, packed, memory);
    }
}

array<u32,2> tile_tree_pointers(TreeComponent component, u32 node, u32 uint_type, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    array<u32,2> pointers = array<u32,2>(component.low, component.high);
    u32 next = shader_next_id(stream.streams);
    StageCursor out = StageCursor(reserve_scalar_words(stream.streams, 25u64, 0u64).body, 0u64, next);
    tree_node_address(out, component, uint_type, node, address_of(pointers[0]));
    finish_shader_body(memory.streams, out.words);
    shader_ids(stream.streams, out.next - next);
    return pointers;
}

void tile_tree_store(TreeComponent component, u32 node, u32 value, u32 uint_type, ScalarHost memory) on cpu {
    array<u32,2> pointers = tile_tree_pointers(component, node, uint_type, memory);
    emit_payload_store(PayloadShape(PayloadAccess::Local, component.scalar, BuiltinScalar::U32, component.count),
        value, address_of(pointers[0]), address(), memory);
}

void collective_tree(CollectiveLayout layout, CollectiveTree tree, ScalarHost host,
    address components) on cpu
    requires nonzero(layout.component) {
    usize index = 0u64;
    while (index < layout.count) {
        CollectiveComponent field = layout.component(layout.source, index);
        u32 width = scalar_definition(field.scalar).width;
        u32 base = (field.offset / 4) * 64;
        u32 low = base != 0 ? shader_constant(host.streams, BuiltinScalar::U32, u64(base)) : 0;
        u32 high = 0;
        u32 scale = 0;
        u32 shift = 0;
        if (width == 64) {
            high = shader_constant(host.streams, BuiltinScalar::U32, u64(base + 1));
            scale = shader_constant(host.streams, BuiltinScalar::U32, 2u64);
            shift = shader_constant(host.streams, BuiltinScalar::U32, 32u64);
        }
        address at = unsafe_address(address_bits(components) + index * size_of<TreeComponent>());
        unsafe_position<TreeComponent>(at) = TreeComponent(tree.shared, tree.pointer, low, high,
            scale, shift, (width + 31) / 32, tree.operation, field.scalar,
            shader_scalar_id(host.streams, unsigned_scalar(width)), shader_scalar_id(host.streams, field.scalar));
        index += 1u64;
    }
}

void collective_fields(CollectiveLayout layout, u32 source_word, u32 has_source,
    ScalarHost host, address fields) on cpu
    requires nonzero(layout.component) {
    ScalarHost stream = host;
    usize index = 0u64;
    while (index < layout.count) {
        CollectiveComponent field = layout.component(layout.source, index);
        PhysicalShape shape = physical_shape(field.scalar);
        u32 source = 0;
        u32 slot = field.offset / 4;
        if (has_source != 0) {
            source = field_byte_id(stream, source_word + field.offset);
            slot = 2 * u32(index);
        }
        u32 target = field_byte_id(stream, field.offset);
        u32 step = high_word_step(stream, shape);
        u32 byte = field.offset % 4;
        u32 shift = shape.bytes < 4 && byte != 0 ? shader_constant(stream.streams, BuiltinScalar::U32, u64(byte * 8)) : 0;
        address at = unsafe_address(address_bits(fields) + index * size_of<CollectiveField>());
        unsafe_position<CollectiveField>(at) = CollectiveField(source, target, shader_scalar_id(stream.streams, shape.unit),
            shape.bytes, shader_physical_pointer(host.streams, shape.unit), step, shift, slot);
        index += 1u64;
    }
}

u32 field_byte_id(ScalarHost host, u32 byte_offset) on cpu {
    return byte_offset == 0 ? 0 : shader_constant(host.streams, BuiltinScalar::U64, u64(byte_offset));
}

u32 high_word_step(ScalarHost host, PhysicalShape shape) on cpu {
    return shape.count == 2 ? shader_constant(host.streams, BuiltinScalar::U64, u64(shape.bytes)) : 0;
}

u32 high_word_shift(ScalarHost host, PhysicalShape shape) on cpu {
    return shape.count == 2 ? shader_constant(host.streams, BuiltinScalar::U32, 32u64) : 0;
}

void physical_fields(CollectiveLayout layout, u32 first, ScalarHost host, address output) on cpu
    requires nonzero(layout.component) {
    ScalarHost stream = host;
    usize index = 0u64;
    while (index < layout.count) {
        CollectiveComponent component = layout.component(layout.source, index);
        PhysicalShape shape = physical_shape(component.scalar);
        u32 step = high_word_step(stream, shape);
        u32 shift = high_word_shift(stream, shape);
        u32 offset = field_byte_id(stream, first + component.offset);
        address at = unsafe_address(address_bits(output) + index * size_of<PhysicalField>());
        unsafe_position<PhysicalField>(at) = PhysicalField(component.scalar, shader_scalar_id(stream.streams, shape.raw),
            shader_scalar_id(stream.streams, component.scalar), shader_scalar_id(stream.streams, shape.unit), shape.bytes,
            shader_physical_pointer(host.streams, shape.unit), offset, step, shift);
        index += 1u64;
    }
}

void tile_collective_layer(u32 stride, u32 padded, u32 down, address components, u32 count,
    ScalarHost memory, StructuredHost control) on cpu {
    ScalarHost stream = memory;
    u32 selector = shader_constant(stream.streams, BuiltinScalar::U32, u64(stride * 2));
    u32 capacity = shader_constant(stream.streams, BuiltinScalar::U32, u64(padded));
    u32 distance = shader_constant(stream.streams, BuiltinScalar::U32, u64(stride));
    u32 one = shader_constant(stream.streams, BuiltinScalar::U32, 1u64);
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(stream.streams, BuiltinScalar::U32, 0x108u64);
    u32 start = shader_next_id(stream.streams);
    ShaderTileState tile = unsafe_position<ShaderStreams>(stream.streams).tile;
    TreeLayer input = TreeLayer(shader_scalar_id(stream.streams, BuiltinScalar::U32), shader_scalar_id(stream.streams, BuiltinScalar::Bool),
        tile.lane, distance, selector, capacity, tile.length, one, scope, semantics, down, start);
    ScalarStreams words = reserve_scalar_words(stream.streams, 42u64 + 176u64 * u64(count), 3u64 * u64(count));
    StageCursor out = StageCursor(words.body, 0u64, start);
    TreeWords result = stage_tree_layer(out, input, 0, components, count, address(), words.decorations);
    finish_control_words(control.streams, ControlWords(result.body, result.label, 1));
    finish_scalar_words(stream.streams, ScalarWords(0u64, result.decorations));
    shader_ids(stream.streams, result.next - start);
}

void block_tile_collective(View operation, BlockHost emit, ScalarHost memory, StructuredHost control) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.values.scalar) {
    if (operation.first.count == 0u64) {
        tile_workgroup_sync(0x148, memory);
        return;
    }
    TileStorage storage = emit.tile;
    ScalarHost stream = memory;
    address context = stream.context;
    CollectiveOperation opcode = CollectiveOperation(u32(operation.b));
    u32 uint_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    u32 bool_type = shader_scalar_id(stream.streams, BuiltinScalar::Bool);
    u32 zero = shader_constant(stream.streams, BuiltinScalar::U32, 0u64);
    u64 padded_width = 1u64;
    while (padded_width < u64(storage.width)) { padded_width *= 2u64; }
    u32 padded = u32(padded_width);
    u32 batch = opcode == CollectiveOperation::Sum ? 1 : u32(operation.first.count);
    u32 lane = unsafe_position<ShaderStreams>(stream.streams).tile.lane;
    u32 length = unsafe_position<ShaderStreams>(stream.streams).tile.length;
    reserve_emit_storage(unsafe_position<ShaderStreams>(stream.streams).tile.components,
        u64(batch), size_of<TreeComponent>());
    address components = unsafe_position<ShaderStreams>(stream.streams).tile.components.data;
    usize first = 0u64;
    while (first < operation.first.count) {
        u32 word = storage.data_words;
        for (slot in 0..batch) {
            usize row = first + u64(slot);
            usize register = unsafe_position<usize>(unsafe_address(address_bits(operation.first.data) + row * operation.first.stride));
            u32 offset = unsafe_position<u32>(unsafe_address(address_bits(operation.second.data) + row * operation.second.stride));
            BuiltinScalar scalar = emit.values.scalar(context, register);
            ScalarDefinition type = scalar_definition(scalar);
            BuiltinScalar raw = unsigned_scalar(type.width);
            u32 parts = (type.width + 31) / 32;
            u64 bits = collective_identity(opcode, type.width, type.signed, u32(type.opcode == 22));
            u32 identity = shader_constant(stream.streams, raw, bits);
            u32 scale = parts == 2 ? shader_constant(stream.streams, BuiltinScalar::U32, 2u64) : 0;
            u32 low = word != 0 ? shader_constant(stream.streams, BuiltinScalar::U32, u64(word)) : 0;
            u32 high = parts == 2 ? shader_constant(stream.streams, BuiltinScalar::U32, u64(word + 1)) : 0;
            u32 shift = parts == 2 ? shader_constant(stream.streams, BuiltinScalar::U32, 32u64) : 0;
            TreeComponent component = TreeComponent(storage.planes.narrow, storage.planes.narrow_pointer, low, high, scale, shift, parts,
                opcode, scalar, shader_scalar_id(stream.streams, raw), shader_scalar_id(stream.streams, scalar));
            address component_at = unsafe_address(address_bits(components) + u64(slot) * size_of<TreeComponent>());
            unsafe_position<TreeComponent>(component_at) = component;
            word += padded * parts;

            u32 before = shader_label(stream.streams);
            u32 test = shader_ids(control.streams, 3);
            u32 read = test + 1;
            u32 end = test + 2;
            address branch = shader_body_tail(control.streams, 14u64);
            finish_control_words(control.streams, open_index_selection(bool_type, test, lane, length, true, read, end, branch));
            TileKey key = tile_key(storage.tiles, operation.a, offset, emit.ir);
            u32 input = tile_storage_read(storage, key, lane, 0, scalar, memory);
            finish_control_words(control.streams, next_control_block(end, end, 1, shader_body_tail(control.streams, 4u64)));
            u32 value = shader_ids(stream.streams, 1);
            address merge = shader_body_tail(control.streams, 7u64);
            finish_control_words(control.streams, ControlWords(phi_two(merge, 0u64, component.raw_type,
                value, input, read, identity, before), 0, 1));
            tile_tree_store(component, lane, value, uint_type, memory);

            if (padded > storage.width) {
                u32 capacity = shader_constant(stream.streams, BuiltinScalar::U32, u64(padded));
                u32 width = shader_constant(stream.streams, BuiltinScalar::U32, u64(storage.width));
                u32 index = shader_ids(control.streams, 4);
                u32 pad_end = index + 3;
                address body = shader_body_tail(control.streams, 19u64);
                finish_control_words(control.streams, open_tile_padding(uint_type, bool_type, lane, width, capacity,
                    index, index + 1, index + 2, pad_end, body));
                tile_tree_store(component, index, identity, uint_type, memory);
                finish_control_words(control.streams, next_control_block(pad_end, pad_end, 1, shader_body_tail(control.streams, 4u64)));
            }
        }
        tile_workgroup_sync(0x148, memory);
        u32 stride = 1;
        while (stride < padded) {
            tile_collective_layer(stride, padded, 0, components, batch, memory, control);
            stride *= 2;
        }
        u32 index = lane;
        if (operation.c != 0u64) {
            u32 test = shader_ids(control.streams, 3);
            u32 end = test + 2;
            address branch = shader_body_tail(control.streams, 14u64);
            finish_control_words(control.streams, open_index_selection(bool_type, test, lane, zero, false, test + 1, end, branch));
            u32 root = shader_constant(stream.streams, BuiltinScalar::U32, u64(padded - 1));
            for (slot in 0..batch) {
                TreeComponent component = unsafe_position<TreeComponent>(
                    unsafe_address(address_bits(components) + u64(slot) * size_of<TreeComponent>()));
                ScalarDefinition type = scalar_definition(component.scalar);
                BuiltinScalar raw = unsigned_scalar(type.width);
                u64 bits = collective_identity(opcode, type.width, type.signed, u32(type.opcode == 22));
                u32 identity = shader_constant(stream.streams, raw, bits);
                tile_tree_store(component, root, identity, uint_type, memory);
            }
            finish_control_words(control.streams, next_control_block(end, end, 1, shader_body_tail(control.streams, 4u64)));
            tile_workgroup_sync(0x108, memory);
            stride = padded / 2;
            while (stride != 0) {
                tile_collective_layer(stride, padded, 1, components, batch, memory, control);
                stride /= 2;
            }
        } else {
            index = shader_constant(stream.streams, BuiltinScalar::U32, u64(padded - 1));
        }
        for (slot in 0..batch) {
            TreeComponent component = unsafe_position<TreeComponent>(
                unsafe_address(address_bits(components) + u64(slot) * size_of<TreeComponent>()));
            array<u32,2> pointers = tile_tree_pointers(component, index, uint_type, memory);
            u32 result = block_span_register(emit.values.registers, operation.first, first + u64(slot));
            emit_payload_load(PayloadShape(PayloadAccess::Local, component.scalar, BuiltinScalar::U32, component.count),
                address_of(pointers[0]), result, memory);
        }
        // All lanes take the result before another batch can reuse the shared words.
        tile_workgroup_sync(0x148, memory);
        first += u64(batch);
    }
}

array<u32,2> stage_field_pointers(inout StageCursor out, u32 record, u32 offset, u32 pointer, u32 wide_type, u32 step) on cpu {
    u32 physical = offset == 0 ? record : stage_op(out, 128, wide_type, record, offset);
    u32 low = out.next;
    out.words = words_three(out.body, out.words, 120, pointer, low, physical);
    out.next += 1;
    u32 high = 0;
    if (step != 0) {
        u32 second = stage_op(out, 128, wide_type, physical, step);
        high = out.next;
        out.words = words_three(out.body, out.words, 120, pointer, high, second);
        out.next += 1;
    }
    return array<u32,2>(low, high);
}

u32 collective_record(inout StageCursor out, PageAddress page) on cpu {
    PhysicalAddress record = physical_page_address(page, word_at(out.body, out.words), out.next);
    out.words += record.words;
    out.next = record.next;
    return record.value;
}

PageAddress reduction_target(inout StageCursor out, ReductionWriteback input) on cpu {
    PageAddress target = input.target;
    u32 u = target.u32_type;
    u32 group = stage_op(out, 134, u, target.index, input.width);
    u32 pointer = out.next;
    out.words = words_five(out.body, out.words, 65, input.push_pointer, pointer, input.push,
        target.zero, input.length_word);
    out.next += 1;
    u32 length = stage_load(out, u, pointer, false);
    u32 final_pass = stage_op(out, 170, input.bool_type, length, target.one);
    target.index = stage_select(out, u, final_pass, target.zero, group);
    if (input.bias != 0) {
        target.extra = stage_select(out, u, final_pass, input.bias, target.zero);
    }
    return target;
}


void write_collective_record(inout StageCursor out, PageAddress target, address fields,
    u32 count, address values, bool shared, address locations) on cpu {
    bool located = address_bits(locations) != 0u64;
    u32 record = located ? 0 : collective_record(out, target);
    u32 u = target.u32_type;
    for (index in 0..count) {
        let field = unsafe_position<CollectiveField>(
            unsafe_address(address_bits(fields) + u64(index) * size_of<CollectiveField>()));
        array<u32,2> to;
        if (located) {
            to = array<u32,2>(read_word(locations, 2 * index), read_word(locations, 2 * index + 1));
        } else {
            to = stage_field_pointers(out, record, field.target_offset, field.pointer_type, target.u64_type, field.step);
        }
        u32 low = read_word(values, field.slot);
        if (shared) { low = stage_load(out, u, low, false); }
        if (field.shift != 0) {
            low = stage_op(out, 194, u, low, field.shift);
        }
        PayloadEmission narrowed = PayloadEmission(PayloadAccess::Words, u, field.unit_type,
            field.unit_bytes, 1, out.next);
        low = payload_word(out, narrowed, low, 0);
        out.words = aligned_store(out.body, out.words, to[0], low, field.unit_bytes);
        if (field.step != 0) {
            u32 high = read_word(values, field.slot + 1);
            if (shared) { high = stage_load(out, u, high, false); }
            out.words = aligned_store(out.body, out.words, to[1], high, 4);
        }
    }

}

void read_collective_record(inout StageCursor out, read PageAddress target, address fields,
    u32 count, address values, address locations) on cpu {
    u32 record = collective_record(out, target);
    u32 u = target.u32_type;
    for (index in 0..count) {
        let field = unsafe_position<CollectiveField>(
            unsafe_address(address_bits(fields) + u64(index) * size_of<CollectiveField>()));
        array<u32,2> at = stage_field_pointers(out, record, field.target_offset, field.pointer_type,
            target.u64_type, field.step);
        put(locations, 2u64 * u64(index), at[0]);
        put(locations, 2u64 * u64(index) + 1u64, at[1]);
        u32 low = stage_aligned_load(out, field.unit_type, at[0], field.unit_bytes);
        if (field.unit_bytes < 4) {
            PayloadEmission widened = PayloadEmission(PayloadAccess::Words, field.unit_type, u, 4, 1, out.next);
            low = payload_word(out, widened, low, 0);
            if (field.shift != 0) { low = stage_op(out, 196, u, low, field.shift); }
            u32 prior = read_word(values, field.slot);
            if (prior != target.zero) { low = stage_op(out, 197, u, prior, low); }
        }
        put(values, u64(field.slot), low);
        if (field.step != 0) {
            put(values, u64(field.slot + 1), stage_aligned_load(out, u, at[1], 4));
        }
    }
}

u32 write_reduction(inout StageCursor out, ReductionWriteback input, u32 lane, u32 root,
    address fields, u32 count, address pointers) on cpu {
    u32 owner = stage_op(out, 170, input.bool_type, lane, root);
    StageBranch write = stage_open(out, owner);
    PageAddress target = reduction_target(out, input);
    write_collective_record(out, target, fields, count, pointers, true, address());
    stage_close(out, write.end);
    return write.end;
}

StageWords reduction_writeback(ReductionWriteback input, u32 lane, u32 root,
    address fields, u32 count, address pointers, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    u32 label = write_reduction(out, input, lane, root, fields, count, pointers);
    return StageWords(out.words, out.next, label);
}


void initialize_collective(inout StageCursor out, PageAddress source, CollectiveInput input,
    u32 bool_type, bool normalize, address components, address fields, u32 count, address workspace) on cpu {
    u32 u = source.u32_type;
    address values = word_at(workspace, 2u64 * u64(count));

    StageBranch read = stage_open(out, input.active);
    u32 record = collective_record(out, source);
    for (index in 0..count) {
        let field = unsafe_position<CollectiveField>(
            unsafe_address(address_bits(fields) + u64(index) * size_of<CollectiveField>()));
        array<u32,2> from = stage_field_pointers(out, record, field.source_offset, field.pointer_type,
            source.u64_type, field.step);
        u32 low = stage_aligned_load(out, field.unit_type, from[0], field.unit_bytes);
        PayloadEmission widened = PayloadEmission(PayloadAccess::Words, field.unit_type, u, 4, 1, out.next);
        low = payload_word(out, widened, low, 0);
        if (normalize) {
            u32 keep = stage_op(out, 171, bool_type, low, source.zero);
            low = stage_select(out, u, keep, source.one, source.zero);
        }
        put(values, 2u64 * u64(index), low);
        if (field.step != 0) {
            put(values, 2u64 * u64(index) + 1u64, stage_aligned_load(out, u, from[1], 4));
        }
    }
    stage_close(out, read.end);

    for (index in 0..count) {
        let component = unsafe_position<TreeComponent>(
            unsafe_address(address_bits(components) + u64(index) * size_of<TreeComponent>()));
        u32 slot = 2 * index;
        u32 low = stage_phi(out, u, read_word(values, slot), read.run, input.identity[0], input.before);
        put(values, u64(slot), low);
        if (component.count == 2) {
            u32 high = stage_phi(out, u, read_word(values, slot + 1), read.run, input.identity[1], input.before);
            put(values, u64(slot + 1), high);
        }
    }
    for (index in 0..count) {
        let component = unsafe_position<TreeComponent>(
            unsafe_address(address_bits(components) + u64(index) * size_of<TreeComponent>()));
        u32 slot = 2 * index;
        address own = word_at(workspace, u64(slot));
        put(own, 0u64, component.low);
        put(own, 1u64, component.high);
        tree_node_address(out, component, u, input.lane, own);
        for (part in 0..component.count) {
            out.words = words_two(out.body, out.words, 62, read_word(own, part), read_word(values, slot + part));
        }
    }
    stage_barrier(out, input.scope, input.semantics);
}

TreeWords reduction_group(ReductionGroup input, address strides, address components,
    address fields, u32 count, address workspace, address body, address decorations) on cpu {
    PageAddress source = input.output.target;
    source.descriptor = input.lanes.source;
    StageCursor out = StageCursor(body, 0u64, source.next);
    u32 u = source.u32_type;
    u32 b = input.output.bool_type;
    initialize_collective(out, source, input.lanes, b, false, components, fields, count, workspace);

    u64 decorated = 0u64;
    for (level in 0..6) {
        TreeLayer layer = TreeLayer(u, b, input.lanes.lane, read_word(strides, level), 0, 0,
            input.lanes.count, 0, input.lanes.scope, input.lanes.semantics, 0, out.next);
        TreeWords part = stage_tree_layer(out, layer, source.index, components, count, workspace,
            word_at(decorations, decorated));
        decorated += part.decorations;
    }
    u32 label = write_reduction(out, input.output, input.lanes.lane, source.zero, fields, count, workspace);
    return TreeWords(out.words, decorated, out.next, label);
}


u64 scan_tree_levels(inout StageCursor out, ScanGroup input, u32 remaining, bool down,
    address levels, address components, u32 count, address pointers, address decorations) on cpu {
    u64 decorated = 0u64;
    for (index in 0..6) {
        u32 ordinal = down ? 5 - index : index;
        let level = unsafe_position<ScanLevel>(unsafe_address(address_bits(levels) + u64(ordinal) * size_of<ScanLevel>()));
        TreeLayer layer = TreeLayer(input.target.u32_type, input.bool_type, input.lanes.lane, level.stride,
            level.mask, 0, remaining, input.target.one, input.lanes.scope, input.lanes.semantics, down ? 1 : 0, out.next);
        TreeWords words = stage_tree_layer(out, layer, 0, components, count, pointers, word_at(decorations, decorated));
        decorated += words.decorations;
    }
    return decorated;
}

TreeWords scan_group(ScanGroup input, address levels, address components,
    address fields, u32 count, address workspace, address body, address decorations) on cpu {
    PageAddress target = input.target;
    PageAddress source = target;
    source.descriptor = input.lanes.source;
    source.word = 0;
    StageCursor out = StageCursor(body, 0u64, target.next);
    u32 u = target.u32_type;
    u32 b = input.bool_type;
    initialize_collective(out, source, input.lanes, b, input.normalize != 0, components, fields, count, workspace);

    let first = unsafe_position<TreeComponent>(components);
    bool extreme = (first.scalar == BuiltinScalar::F32 || first.scalar == BuiltinScalar::F64)
        && first.operation != CollectiveOperation::Sum;
    u32 remaining = extreme ? stage_group_remaining(out, u, target.index, input.lanes.lane, input.lanes.count) : 0;
    u64 decorated = scan_tree_levels(out, input, remaining, false, levels, components, count, workspace, decorations);

    u32 last = stage_op(out, 170, b, input.lanes.lane, input.last);
    StageBranch save = stage_open(out, last);
    if (input.summary != 0) {
        PageAddress summary = target;
        summary.descriptor = input.summary;
        summary.index = stage_op(out, 134, u, target.index, input.width);
        summary.word = 0;
        write_collective_record(out, summary, fields, count, workspace, true, address());
    }

    for (index in 0..count) {
        let component = unsafe_position<TreeComponent>(
            unsafe_address(address_bits(components) + u64(index) * size_of<TreeComponent>()));
        u32 slot = 2 * index;
        out.words = words_two(body, out.words, 62, read_word(workspace, slot), input.lanes.identity[0]);
        if (component.count == 2) {
            out.words = words_two(body, out.words, 62, read_word(workspace, slot + 1), input.lanes.identity[1]);
        }
    }
    stage_close(out, save.end);
    stage_barrier(out, input.lanes.scope, input.lanes.semantics);

    decorated += scan_tree_levels(out, input, remaining, true, levels, components, count, workspace,
        word_at(decorations, decorated));
    StageBranch write = stage_open(out, input.lanes.active);
    write_collective_record(out, target, fields, count, workspace, true, address());
    stage_close(out, write.end);
    return TreeWords(out.words, decorated, out.next, write.end);
}


u64 write_scan_prefix(inout StageCursor out, ScanPrefix input, u32 group, u32 first,
    address fields, u32 count, address decorations) on cpu {
    address body = out.body;

    PageAddress parent = input.target;
    parent.descriptor = input.prefix_descriptor;
    parent.index = group;
    parent.word = 0;
    PhysicalAddress prefix = physical_page_address(parent, word_at(body, out.words), out.next);
    out.words += prefix.words;
    PhysicalAddress target = physical_page_address(input.target, word_at(body, out.words), prefix.next);
    out.words += target.words;
    out.next = target.next;

    u64 decorated = 0u64;

    for (index in 0..count) {
        let field = unsafe_position<PhysicalField>(unsafe_address(address_bits(fields) + u64(index) * size_of<PhysicalField>()));
        array<u32,2> from = stage_field_pointers(out, prefix.value, field.offset, field.pointer_type,
            input.target.u64_type, field.step);
        array<u32,2> to = stage_field_pointers(out, target.value, field.offset, field.pointer_type,
            input.target.u64_type, field.step);
        array<u32,2> shifts = array<u32,2>(0, field.shift);
        address from_slots = address_of(from[0]);
        address to_slots = address_of(to[0]);
        address shift_slots = address_of(shifts[0]);
        u32 parts = field.step == 0 ? 1 : 2;
        PayloadEmission payload = PayloadEmission(PayloadAccess::Physical, field.raw_type, field.unit_type,
            field.unit_bytes, parts, out.next);
        u32 left = read_stage_payload(out, payload, from_slots, shift_slots);
        u32 right = read_stage_payload(out, payload, to_slots, shift_slots);
        CollectivePair pair = CollectivePair(input.operation, field.scalar, field.raw_type, field.value_type,
            input.bool_type, left, right, out.next);
        CollectiveWords merged = collective_pair(pair, word_at(body, out.words), word_at(decorations, decorated));
        out.words += merged.body;
        out.next = merged.next;
        decorated += merged.decorations;
        u32 value = merged.value;
        if (first != 0) { value = stage_select(out, field.raw_type, first, left, value); }
        write_stage_payload(out, payload, value, to_slots, shift_slots);
    }
    return decorated;
}

StageBranch open_marked_scan_prefix(inout StageCursor out, PageAddress head, u32 group, u32 lane,
    u32 bool_type) on cpu {
    u32 u = head.u32_type;
    PageAddressResult pointer = stage_address(out, head, group, 0);
    u32 head_lane = stage_load(out, u, pointer.pointer, true);
    u32 lane_number = stage_op(out, 128, u, lane, head.one);
    u32 before = stage_op(out, 176, bool_type, lane_number, head_lane);
    u32 absent = stage_op(out, 170, bool_type, head_lane, head.zero);
    u32 apply = stage_op(out, 166, bool_type, before, absent);
    return stage_open(out, apply);
}

TreeWords add_scan_prefix(ScanPrefix input, address fields, u32 count,
    address body, address decorations) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    u32 uint_type = input.target.u32_type;
    u32 group = stage_op(out, 134, uint_type, input.target.index, input.width);
    let scalar = unsafe_position<PhysicalField>(fields).scalar;
    bool extreme = (scalar == BuiltinScalar::F32 || scalar == BuiltinScalar::F64) && input.operation != CollectiveOperation::Sum;
    bool segmented = input.head_descriptor != 0;
    u32 lane = segmented || extreme ? stage_op(out, 137, uint_type, input.target.index, input.width) : 0;
    u32 first = extreme ? stage_op(out, 170, input.bool_type, lane, input.target.zero) : 0;
    if (segmented) {
        PageAddress head = input.target;
        head.descriptor = input.head_descriptor;
        head.word = input.head_word;
        StageBranch branch = open_marked_scan_prefix(out, head, group, lane, input.bool_type);
        u64 decorated = write_scan_prefix(out, input, group, first, fields, count, decorations);
        stage_close(out, branch.end);
        return TreeWords(out.words, decorated, out.next, branch.end);
    }
    u64 decorated = write_scan_prefix(out, input, group, first, fields, count, decorations);
    return TreeWords(out.words, decorated, out.next, input.label);
}

void write_segment_tags(inout StageCursor out, u32 uint_type, u32 k, u32 counted,
    address left, address right, address values) on cpu {
    u32 left_head = read_word(left, k);
    u32 right_head = read_word(right, k);
    put(values, u64(k), stage_op(out, 197, uint_type, left_head, right_head));
    if (counted != 0) {
        u32 segments = stage_op(out, 128, uint_type, read_word(left, k + 1), read_word(right, k + 1));
        put(values, u64(k + 1), segments);
    }
}

usize collective_register(Span registers, usize index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(registers.data) + index * registers.stride));
}

void custom_pack_values(CustomCollectiveHost host, Span registers, address output, u32 count, ScalarHost memory) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar) {
    ScalarHost stream = memory;
    u32 zero = shader_constant(stream.streams, BuiltinScalar::U32, 0u64);
    u32 word_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    for (word in 0..count) { put(output, u64(word), zero); }
    usize index = 0u64;
    while (index < registers.count && index < host.layout.count) {
        CollectiveComponent component = host.layout.component(host.layout.source, index);
        usize reg = collective_register(registers, index);
        BuiltinScalar scalar = host.block.values.scalar(host.block.values.scalars.context, reg);
        u32 raw = encode_raw_bits(scalar, block_register(host.block.values.registers, reg), memory);
        u32 width = scalar_definition(component.scalar).width;
        u32 raw_type = shader_scalar_id(stream.streams, unsigned_scalar(width));
        pack_record_field(PackedField(raw, component.offset, raw_type, width / 8), word_type, zero, output, memory);
        index += 1u64;
    }
}

void custom_read_arguments(CustomCollectiveHost host, Span registers, address values, ScalarHost memory) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar) {
    ScalarHost stream = memory;
    u32 word_type = shader_scalar_id(stream.streams, BuiltinScalar::U32);
    usize index = 0u64;
    while (index < registers.count && index < host.layout.count) {
        CollectiveComponent component = host.layout.component(host.layout.source, index);
        usize reg = collective_register(registers, index);
        BuiltinScalar scalar = host.block.values.scalar(host.block.values.scalars.context, reg);
        u32 bits = component.offset % 4 * 8;
        address operands = word_at(values, u64(component.offset / 4));
        u32 count = scalar_definition(component.scalar).width > 32 ? 2 : 1;
        u32 raw = 0;
        if (bits != 0) {
            u32 shift = shader_constant(stream.streams, BuiltinScalar::U32, u64(bits));
            raw = shader_ids(stream.streams, 1);
            address body = reserve_scalar_words(stream.streams, 5u64, 0u64).body;
            finish_shader_body(memory.streams, words_four(body, 0u64, 194, word_type, raw, read_word(operands, 0), shift));
            count = 1;
            operands = address_of(raw);
        }
        emit_payload_load(PayloadShape(PayloadAccess::Words, scalar, BuiltinScalar::U32, count), operands,
            block_register(host.block.values.registers, reg), memory);
        index += 1u64;
    }
}

u32 emit_collective_value(CustomCollectiveHost host, Span code, u32 label, address streams) on cpu
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.scalar) requires nonzero(host.block.values.binary) {
    unsafe_position<ShaderStreams>(streams).current_label = label;
    if (emit_instruction_block(code, StructuredHost(streams), host.block) == BlockFlow::Error) { return 0; }
    return shader_label(streams);
}

u32 emit_checked_combine(CustomCollectiveHost host, address left, address right, address result,
    u32 count, u32 label, ScalarHost memory) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    usize reg = host.combine_first;
    while (reg < host.combine_end) {
        u8 defined = unsafe_position<u8>(unsafe_address(address_bits(host.definitions) + reg));
        if (defined == 0) { put(host.block.values.registers, reg, shader_ids(memory.streams, 1)); }
        reg += 1u64;
    }
    custom_read_arguments(host, host.left, left, memory);
    custom_read_arguments(host, host.right, right, memory);
    u32 from = emit_collective_value(host, host.combine_code, label, memory.streams);
    if (from == 0) { return 0; }
    custom_pack_values(host, host.result, result, count, memory);
    return from;
}

u32 emit_checked_projection(CustomCollectiveHost host, address values, u32 fields, u32 count, u32 label, ScalarHost memory) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    usize index = 0u64;
    while (index < host.source.count && index < u64(fields)) {
        usize reg = collective_register(host.source, index);
        BuiltinScalar scalar = host.block.values.scalar(host.block.values.scalars.context, reg);
        BuiltinScalar unit = unsigned_scalar(scalar_definition(scalar).width);
        emit_payload_load(PayloadShape(PayloadAccess::Words, scalar, unit, 1), word_at(values, index),
            block_register(host.block.values.registers, reg), memory);
        index += 1u64;
    }
    u32 from = emit_collective_value(host, host.project_code, label, memory.streams);
    if (from == 0) { return 0; }
    custom_pack_values(host, host.projected, values, count, memory);
    return from;
}

struct CustomSegmentJoin {
    u32 uint_type;
    u32 bool_type;
    u32 zero;
    u32 skipped;
    u32 combined;
    u32 end;
    u32 value_words;
    u32 counted;
    u32 next;
};

CollectiveBranch open_custom_segment(u32 bool_type, u32 right_head, u32 zero,
    u32 next, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, next);
    u32 starts = stage_op(out, 171, bool_type, right_head, zero);
    StageBranch branch = stage_branch(out, starts, true);
    return CollectiveBranch(out.words, out.next, branch.run, branch.end);
}

StageWords close_custom_segment(CustomSegmentJoin input, address left, address right,
    address values, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    stage_close(out, input.end);
    for (part in 0..input.value_words) {
        u32 value = stage_phi(out, input.uint_type, read_word(right, part), input.skipped,
            read_word(values, part), input.combined);
        put(values, u64(part), value);
    }
    u32 k = input.value_words;
    if (input.counted != 0) {
        write_segment_tags(out, input.uint_type, k, input.counted, left, right, values);
    } else {
        u32 first = read_word(left, k);
        u32 has_head = stage_op(out, 171, input.bool_type, first, input.zero);
        put(values, u64(k), stage_select(out, input.uint_type, has_head, first, read_word(right, k)));
    }
    return StageWords(out.words, out.next, input.end);
}

u32 emit_custom_merge(CustomMerge input, address left, address right, address result,
    ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    u32 count = input.value_words;
    if (input.tag_words == 0) {
        return emit_checked_combine(host, left, right, result, count, input.label, memory);
    }
    u32 uint_type = shader_scalar_id(memory.streams, BuiltinScalar::U32);
    u32 bool_type = shader_scalar_id(memory.streams, BuiltinScalar::Bool);
    u32 zero = shader_constant(memory.streams, BuiltinScalar::U32, 0u64);
    u32 next = shader_next_id(memory.streams);
    address body = reserve_scalar_words(memory.streams, 14u64, 0u64).body;
    CollectiveBranch opened = open_custom_segment(bool_type, read_word(right, count), zero, next, body);
    finish_shader_body(memory.streams, opened.words);
    shader_ids(memory.streams, opened.next - next);
    u32 combined = emit_checked_combine(host, left, right, result, count, opened.run, memory);
    if (combined == 0) { return 0; }

    next = shader_next_id(memory.streams);
    body = reserve_scalar_words(memory.streams, 15u64 + 7u64 * u64(count), 0u64).body;
    CustomSegmentJoin join = CustomSegmentJoin(uint_type, bool_type, zero, input.label,
        combined, opened.end, count, u32(input.tag_words == 2), next);
    StageWords emitted = close_custom_segment(join, left, right, result, body);
    finish_shader_body(memory.streams, emitted.words);
    shader_ids(memory.streams, emitted.next - next);
    return emitted.label;
}

u64 merge_segment(inout StageCursor out, SegmentMerge input, address fields, u32 count,
    address left, address right, address values, address decorations) on cpu {
    address body = out.body;
    u32 k = input.value_words;
    u32 right_head = read_word(right, k);
    u32 starts = stage_op(out, 171, input.bool_type, right_head, input.zero);
    u64 decorated = 0u64;
    for (index in 0..count) {
        let field = unsafe_position<SegmentField>(unsafe_address(address_bits(fields) + u64(index) * size_of<SegmentField>()));
        array<u32,2> shifts = array<u32,2>(0, field.shift);
        address shift_slots = address_of(shifts[0]);
        u32 parts = field.shift == 0 ? 1 : 2;
        PayloadEmission payload = PayloadEmission(PayloadAccess::Words, field.raw_type, input.uint_type, 4, parts, out.next);
        u32 a = read_stage_payload(out, payload, word_at(left, u64(field.word)), shift_slots);
        u32 b = read_stage_payload(out, payload, word_at(right, u64(field.word)), shift_slots);
        CollectivePair pair = CollectivePair(input.operation, field.scalar, field.raw_type, field.value_type,
            input.bool_type, a, b, out.next);
        CollectiveWords merged = collective_pair(pair, word_at(body, out.words), word_at(decorations, decorated));
        out.words += merged.body;
        out.next = merged.next;
        decorated += merged.decorations;
        u32 tail = stage_select(out, field.raw_type, starts, b, merged.value);
        payload.next = out.next;
        PayloadWrite words = payload_write(payload, tail, address(), shift_slots,
            word_at(values, u64(field.word)), word_at(body, out.words));
        out.words += words.words;
        out.next = words.next;
    }
    write_segment_tags(out, input.uint_type, k, input.counted, left, right, values);
    return decorated;
}

struct SegmentField {
    BuiltinScalar scalar;
    u32 word; u32 raw_type; u32 value_type; u32 shift;
};
struct SegmentMerge {
    CollectiveOperation operation;
    u32 uint_type; u32 bool_type; u32 zero; u32 value_words; u32 counted;
};
struct SegmentAdd {
    SegmentMerge merge;
    PageAddress target;
    u32 prefix_descriptor; u32 width; u32 step; u32 active; u32 run; u32 end;
};
struct SegmentStorageField {
    u32 word; u32 offset; u32 unit_type; u32 unit_bytes; u32 pointer_type; u32 step;
};
enum SegmentPass : u32 { Main = 0; Tail = 1; Finish = 2; };
struct SegmentGroup {
    SegmentMerge merge;
    PageAddress source;
    SegmentPass pass;
    u32 target; u32 summary; u32 head_offset; u32 head_word; u32 marker_word;
    u32 count_target; u32 count_word; u32 active; u32 count; u32 lane;
    u32 shared; u32 pointer; u32 width; u32 last; u32 scope; u32 semantics;
    u32 step; u32 before;
};

void segment_plane_addresses(inout StageCursor out, SegmentGroup input, u32 lane, u32 words,
    address offsets, address pointers) on cpu {
    SharedAddress plane = SharedAddress(input.merge.uint_type, input.pointer, input.shared, lane, 0, words, out.next);
    SharedAddressWords emitted = write_shared_addresses(plane, offsets, pointers, word_at(out.body, out.words));
    out.words += emitted.words;
    out.next = emitted.next;
}

void read_segment_values(inout StageCursor out, u32 type_id, u32 words, address pointers, address values) on cpu {
    out.words += read_summary_words(word_at(out.body, out.words), type_id, out.next, pointers, words);
    for (part in 0..words) {
        put(values, u64(part), out.next + part);
    }
    out.next += words;
}

struct CustomTreeInput {
    u32 uint_type;
    u32 bool_type;
    u32 lane;
    u32 shared;
    u32 pointer;
    u32 mask;
    u32 stride;
    u32 remaining;
    u32 one;
    u32 down;
    u32 next;
};

struct CustomTreeOpen { u64 words; u32 next; u32 run; u32 absent; u32 merged; u32 end; };
struct CustomTreeClose {
    u32 uint_type;
    u32 from;
    u32 absent;
    u32 merged;
    u32 end;
    u32 scope;
    u32 semantics;
    u32 down;
    u32 next;
};

CustomTreeOpen open_custom_tree(CustomTreeInput input, address offsets, address own,
    u32 count, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    u32 u = input.uint_type;
    StageBranch layer = scan_tree_branch(out, u, input.bool_type, input.lane, input.mask);
    u32 other = stage_op(out, 130, u, input.lane, input.stride);
    u32 right_start = stage_op(out, 128, u, other, input.one);
    u32 valid = stage_op(out, 176, input.bool_type, right_start, input.remaining);
    SharedAddress plane = SharedAddress(u, input.pointer, input.shared, other, 0, count, out.next);
    SharedAddressWords located = write_shared_addresses(plane, offsets, workspace, word_at(body, out.words));
    out.words += located.words;
    out.next = located.next;

    address left = word_at(workspace, u64(count));
    address right = word_at(workspace, 2u64 * u64(count));
    read_segment_values(out, u, count, workspace, left);
    read_segment_values(out, u, count, own, right);
    if (input.down != 0) {
        out.words += write_summary_words(word_at(body, out.words), workspace, right, count);
    }
    StageBranch run = stage_open(out, valid);
    return CustomTreeOpen(out.words, out.next, run.run, layer.run, run.end, layer.end);
}


StageWords close_custom_tree(CustomTreeClose input, address own, address left,
    address values, u32 count, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    if (input.down != 0) {
        out.words += write_summary_words(word_at(body, out.words), own, values, count);
        stage_close(out, input.merged);
    } else {
        stage_close(out, input.merged);
        for (part in 0..count) {
            u32 value = stage_phi(out, input.uint_type, read_word(values, part), input.from,
                read_word(left, part), input.absent);
            put(values, u64(part), value);
        }
        out.words += write_summary_words(word_at(body, out.words), own, values, count);
    }
    stage_close(out, input.end);
    stage_barrier(out, input.scope, input.semantics);
    return StageWords(out.words, out.next, input.end);
}

void custom_plane_offsets(u32 words, address offsets, ScalarHost stream) on cpu {
    for (part in 0..words) {
        u32 offset = part == 0 ? 0 : shader_constant(stream.streams, BuiltinScalar::U32, 64u64 * u64(part));
        put(offsets, u64(part), offset);
    }
}

u32 emit_custom_tree(CustomTree tree, address own, address workspace,
    ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    u32 uint_type = shader_scalar_id(memory.streams, BuiltinScalar::U32);
    u32 bool_type = shader_scalar_id(memory.streams, BuiltinScalar::Bool);
    u32 one = shader_constant(memory.streams, BuiltinScalar::U32, 1u64);
    u32 scope = shader_constant(memory.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(memory.streams, BuiltinScalar::U32, 0x108u64);
    u32 count = tree.value_words + tree.tag_words;
    u64 span = u64(count);
    address neighbors = word_at(workspace, span);
    address left = word_at(neighbors, span);
    address right = word_at(left, span);
    address result = word_at(right, span);
    custom_plane_offsets(count, workspace, memory);

    bool down = tree.down != 0;
    address before = down ? right : left;
    address after = down ? left : right;
    u32 label = 0;
    for (depth in 0..6) {
        u32 width = down ? 32 >> depth : 1 << depth;
        u32 mask = shader_constant(memory.streams, BuiltinScalar::U32, u64(2 * width - 1));
        u32 stride = shader_constant(memory.streams, BuiltinScalar::U32, u64(width));
        u32 next = shader_next_id(memory.streams);
        address body = reserve_scalar_words(memory.streams, 48u64 + 25u64 * span, 0u64).body;
        CustomTreeInput input = CustomTreeInput(uint_type, bool_type, tree.lane, tree.shared, tree.pointer,
            mask, stride, tree.remaining, one, tree.down, next);
        CustomTreeOpen opened = open_custom_tree(input, workspace, own, count, neighbors, body);
        finish_shader_body(memory.streams, opened.words);
        shader_ids(memory.streams, opened.next - next);

        u32 combined = emit_custom_merge(CustomMerge(tree.value_words, tree.tag_words, opened.run),
            before, after, result, memory, host);
        if (combined == 0) { return 0; }
        next = shader_next_id(memory.streams);
        body = reserve_scalar_words(memory.streams, 12u64 + 12u64 * span, 0u64).body;
        CustomTreeClose close = CustomTreeClose(uint_type, combined, opened.absent, opened.merged,
            opened.end, scope, semantics, tree.down, next);
        StageWords emitted = close_custom_tree(close, own, left, result, count, body);
        finish_shader_body(memory.streams, emitted.words);
        shader_ids(memory.streams, emitted.next - next);
        label = emitted.label;
    }
    return label;
}


u64 segment_tree(inout StageCursor out, SegmentGroup input, u32 remaining, bool down,
    address levels, address fields, u32 count, address workspace, address decorations) on cpu {
    u32 words = input.merge.value_words + 1 + input.merge.counted;
    u64 span = u64(words);
    address a_ptr = word_at(workspace, span);
    address b_ptr = word_at(workspace, 2u64 * span);
    address a = word_at(workspace, 3u64 * span);
    address b = word_at(workspace, 4u64 * span);
    address merged = word_at(workspace, 5u64 * span);
    u32 type_id = input.merge.uint_type;
    u32 bool_type = input.merge.bool_type;
    u64 decorated = 0u64;
    for (index in 0..6) {
        u32 ordinal = down ? 5 - index : index;
        let level = unsafe_position<ScanLevel>(unsafe_address(address_bits(levels) + u64(ordinal) * size_of<ScanLevel>()));
        StageBranch branch = scan_tree_branch(out, type_id, bool_type, input.lane, level.mask);
        u32 other = stage_op(out, 130, type_id, input.lane, level.stride);
        segment_plane_addresses(out, input, other, words, workspace, a_ptr);
        segment_plane_addresses(out, input, input.lane, words, workspace, b_ptr);
        read_segment_values(out, type_id, words, a_ptr, a);
        read_segment_values(out, type_id, words, b_ptr, b);

        for (part in 0..words) {
            put(merged, u64(part), input.merge.zero);
        }
        decorated += merge_segment(out, input.merge, fields, count, down ? b : a, down ? a : b,
            merged, word_at(decorations, decorated));

        if (remaining != 0) {
            // Padding is not the right subtree: selecting it can change NaN or negative zero.
            u32 right_start = stage_op(out, 128, type_id, other, input.source.one);
            u32 has_right = stage_op(out, 176, bool_type, right_start, remaining);
            for (part in 0..words) {
                u32 value = stage_select(out, type_id, has_right, read_word(merged, part), read_word(a, part));
                put(merged, u64(part), value);
            }
        }
        if (down) {
            out.words += write_summary_words(word_at(out.body, out.words), a_ptr, b, words);
        }
        out.words += write_summary_words(word_at(out.body, out.words), b_ptr, merged, words);
        stage_close(out, branch.end);
        stage_barrier(out, input.scope, input.semantics);
    }
    return decorated;
}

PayloadWrite summary_addresses(PageAddress input, u32 step, address pointers, u32 count, address body) on cpu {
    PhysicalAddress start = physical_page_address(input, body, input.next);
    u64 at = start.words;
    u32 next = start.next;
    u32 physical = start.value;
    for (part in 0..count) {
        if (part != 0) {
            at = words_four(body, at, 128, input.u64_type, next, physical, step);
            physical = next;
            next += 1;
        }
        at = words_three(body, at, 120, input.result_pointer, next, physical);
        put(pointers, u64(part), next);
        next += 1;
    }
    return PayloadWrite(at, next);
}

void segment_summary_addresses(inout StageCursor out, PageAddress source, u32 step, u32 words,
    address pointers) on cpu {
    PageAddress request = source;
    request.next = out.next;
    PayloadWrite located = summary_addresses(request, step, pointers, words, word_at(out.body, out.words));
    out.words += located.words;
    out.next = located.next;
}

void read_segment_summary(inout StageCursor out, PageAddress source, u32 step, u32 words,
    address pointers, address values) on cpu {
    segment_summary_addresses(out, source, step, words, pointers);
    read_segment_values(out, source.u32_type, words, pointers, values);
}

CustomPrefixOpen open_custom_prefix(read CustomPrefix input, address fields,
    address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    StageBranch write = stage_open(out, input.active);
    u32 u = input.target.u32_type;
    u32 group = stage_op(out, 134, u, input.target.index, input.width);
    u32 label = write.run;
    u32 head_end = 0;
    if (input.head_descriptor != 0) {
        PageAddress head = input.target;
        head.descriptor = input.head_descriptor;
        head.word = input.head_word;
        u32 lane = stage_op(out, 137, u, input.target.index, input.width);
        StageBranch apply = open_marked_scan_prefix(out, head, group, lane, input.bool_type);
        label = apply.run;
        head_end = apply.end;
    }
    if (input.words != 0) {
        PageAddress parent = input.target;
        parent.descriptor = input.prefix_descriptor;
        parent.index = group;
        parent.word = parent.zero;
        u64 span = u64(input.words);
        address target = word_at(workspace, span);
        address locations = word_at(workspace, 2u64 * span);
        read_segment_summary(out, parent, input.step, input.words, workspace, workspace);
        if (input.packed != 0) {
            read_segment_summary(out, input.target, input.step, input.words, locations, target);
        } else if (input.field_count != 0) {
            read_collective_record(out, input.target, fields, input.field_count, target, locations);
        }
    }
    return CustomPrefixOpen(out.words, out.next, label, write.end, head_end);
}

StageWords close_custom_prefix(read CustomPrefix input, CustomPrefixOpen opened,
    address fields, address locations, address values, u32 next, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, next);
    if (input.packed != 0) {
        out.words += write_summary_words(body, locations, values, input.words);
    } else if (input.field_count != 0) {
        write_collective_record(out, input.target, fields, input.field_count, values, false, locations);
    }
    if (opened.head_end != 0) { stage_close(out, opened.head_end); }
    stage_close(out, opened.end);
    return StageWords(out.words, out.next, opened.end);
}

void segment_fields(CollectiveLayout layout, ScalarHost host, address output) on cpu
    requires nonzero(layout.component) {
    usize index = 0u64;
    while (index < layout.count) {
        CollectiveComponent component = layout.component(layout.source, index);
        PhysicalShape shape = physical_shape(component.scalar);
        u32 shift = high_word_shift(host, shape);
        address at = unsafe_address(address_bits(output) + index * size_of<SegmentField>());
        unsafe_position<SegmentField>(at) = SegmentField(component.scalar, component.offset / 4,
            shader_scalar_id(host.streams, shape.raw), shader_scalar_id(host.streams, component.scalar), shift);
        index += 1u64;
    }
}

void segment_storage_fields(CollectiveLayout layout, u32 first, ScalarHost host, address output) on cpu
    requires nonzero(layout.component) {
    ScalarHost stream = host;
    usize index = 0u64;
    while (index < layout.count) {
        CollectiveComponent component = layout.component(layout.source, index);
        PhysicalShape shape = physical_shape(component.scalar);
        u32 offset = field_byte_id(stream, first + component.offset);
        u32 step = high_word_step(stream, shape);
        address at = unsafe_address(address_bits(output) + index * size_of<SegmentStorageField>());
        unsafe_position<SegmentStorageField>(at) = SegmentStorageField(component.offset / 4, offset,
            shader_scalar_id(stream.streams, shape.unit), shape.bytes, shader_physical_pointer(host.streams, shape.unit), step);
        index += 1u64;
    }
}

void segment_identity(ScalarHost host, SegmentMerge merge, address fields, u32 count, address output) on cpu {
    for (word in 0..(merge.value_words + 1 + merge.counted)) {
        put(output, u64(word), merge.zero);
    }
    for (index in 0..count) {
        address at = unsafe_address(address_bits(fields) + u64(index) * size_of<SegmentField>());
        SegmentField component = unsafe_position<SegmentField>(at);
        ScalarDefinition type = scalar_definition(component.scalar);
        u64 bits = collective_identity(merge.operation, type.width, type.signed, u32(type.opcode == 22));
        u64 word = u64(component.word);
        put(output, word, shader_constant(host.streams, BuiltinScalar::U32, u64(u32(bits))));
        if (type.width == 64) {
            put(output, word + 1u64, shader_constant(host.streams, BuiltinScalar::U32, bits >> 32u64));
        }
    }
}

TreeWords segment_add(SegmentAdd input, address fields, u32 count,
    address workspace, address body, address decorations) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    StageBranch branch = StageBranch(input.run, input.end);
    out.words = open_conditional(body, out.words, branch.end, input.active, branch.run, branch.end);
    out.words = words_one(body, out.words, 248, branch.run);

    u32 words = input.merge.value_words + 1 + input.merge.counted;
    u64 span = u64(words);
    address target_ptrs = word_at(workspace, span);
    address prefix = word_at(workspace, 2u64 * span);
    address target = word_at(workspace, 3u64 * span);
    address merged = word_at(workspace, 4u64 * span);
    u32 type_id = input.merge.uint_type;
    u32 group = stage_op(out, 134, type_id, input.target.index, input.width);
    PageAddress parent = input.target;
    parent.descriptor = input.prefix_descriptor;
    parent.index = group;

    read_segment_summary(out, parent, input.step, words, workspace, prefix);
    read_segment_summary(out, input.target, input.step, words, target_ptrs, target);
    for (part in 0..words) {
        put(merged, u64(part), input.merge.zero);
    }
    u64 decorated = merge_segment(out, input.merge, fields, count, prefix, target, merged, decorations);

    let scalar = unsafe_position<SegmentField>(fields).scalar;
    bool extreme = (scalar == BuiltinScalar::F32 || scalar == BuiltinScalar::F64)
        && input.merge.operation != CollectiveOperation::Sum;
    if (input.merge.counted == 0 && extreme) {
        u32 lane = stage_op(out, 137, type_id, input.target.index, input.width);
        u32 first = stage_op(out, 170, input.merge.bool_type, lane, input.merge.zero);
        for (part in 0..words) {
            u32 value = stage_select(out, type_id, first, read_word(prefix, part), read_word(merged, part));
            put(merged, u64(part), value);
        }
    }

    out.words += write_summary_words(word_at(body, out.words), target_ptrs, merged, words);
    stage_close(out, branch.end);
    return TreeWords(out.words, decorated, out.next, branch.end);
}

u32 segment_indicator(inout StageCursor out, PageAddress source, u32 bool_type, u32 head, bool implicit_first) on cpu {
    u32 flag = stage_op(out, 171, bool_type, head, source.zero);
    if (implicit_first) {
        u32 first = stage_op(out, 170, bool_type, source.index, source.zero);
        flag = stage_op(out, 166, bool_type, flag, first);
    }
    return stage_select(out, source.u32_type, flag, source.one, source.zero);
}

struct CustomCollectiveSource {
    PageAddress source;
    u32 active;
    u32 lane;
    u32 bool_type;
    u32 value_words;
    u32 tag_words;
    u32 head_offset;
    u32 step;
    u32 tail;
};

CollectiveBranch custom_collective_read(CustomCollectiveSource input,
    address fields, u32 count, address values, address body) on cpu {
    PageAddress source = input.source;
    StageCursor out = StageCursor(body, 0u64, source.next);
    StageBranch read = stage_open(out, input.active);
    if (input.tail != 0) {
        u32 words = input.value_words + input.tag_words;
        if (words != 0) {
            read_segment_summary(out, source, input.step, words, values, values);
        }
    } else if (count + input.tag_words != 0) {
        u32 record = collective_record(out, source);
        for (index in 0..count) {
            let field = unsafe_position<PhysicalField>(
                unsafe_address(address_bits(fields) + u64(index) * size_of<PhysicalField>()));
            array<u32,2> pointers = stage_field_pointers(out, record, field.offset, field.pointer_type,
                source.u64_type, field.step);
            array<u32,2> shifts = array<u32,2>(0, field.shift);
            PayloadEmission payload = PayloadEmission(PayloadAccess::Physical, field.raw_type, field.unit_type,
                field.unit_bytes, field.step == 0 ? 1 : 2, out.next);
            u32 value = read_stage_payload(out, payload, address_of(pointers[0]), address_of(shifts[0]));
            put(values, u64(index), value);
        }
        if (input.tag_words != 0) {
            u32 tag_at = count > input.value_words ? count : input.value_words;
            array<u32,2> pointer = stage_field_pointers(out, record, input.head_offset, source.result_pointer,
                source.u64_type, 0);
            u32 head = stage_aligned_load(out, source.u32_type, pointer[0], 4);
            if (input.tag_words == 2) {
                u32 tag = segment_indicator(out, source, input.bool_type, head, true);
                put(values, u64(tag_at), tag);
                put(values, u64(tag_at + 1), tag);
            } else {
                u32 starts = stage_op(out, 171, input.bool_type, head, source.zero);
                u32 position = stage_op(out, 128, source.u32_type, input.lane, source.one);
                put(values, u64(tag_at), stage_select(out, source.u32_type, starts, position, source.zero));
            }
        }
    }
    return CollectiveBranch(out.words, out.next, read.run, read.end);
}


struct CustomCollectiveJoin {
    u32 uint_type;
    u32 from;
    u32 inactive;
    u32 end;
    u32 next;
    u32 scope;
    u32 semantics;
};

StageWords custom_collective_join(CustomCollectiveJoin input, address values,
    address identity, address shared, u32 count, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    out.words = words_one(body, out.words, 249, input.end);
    out.words = words_one(body, out.words, 248, input.end);
    for (part in 0..count) {
        u32 value = stage_phi(out, input.uint_type, read_word(values, part), input.from,
            read_word(identity, part), input.inactive);
        put(values, u64(part), value);
    }
    out.words += write_summary_words(word_at(body, out.words), shared, values, count);
    stage_barrier(out, input.scope, input.semantics);
    return StageWords(out.words, out.next, input.end);
}

CollectiveBranch read_custom_page(CustomInput input, PageInputs raw, u64 count, u32 head_offset,
    u32 step, u32 words, address fields, address values, ScalarHost memory) on cpu {
    PageAddress source = prepare_page(raw, shader_physical_pointer(memory.streams, BuiltinScalar::U32), memory);
    u32 bool_type = shader_scalar_id(memory.streams, BuiltinScalar::Bool);
    CustomCollectiveSource read = CustomCollectiveSource(source, input.active, input.lane, bool_type,
        input.value_words, input.tag_words, head_offset, step, input.tail);
    address body = reserve_scalar_words(memory.streams, 155u64 + 74u64 * count + 14u64 * u64(words), 0u64).body;
    CollectiveBranch opened = custom_collective_read(read, fields, u32(count), values, body);
    finish_shader_body(memory.streams, opened.words);
    shader_ids(memory.streams, opened.next - source.next);
    return opened;
}

CollectiveBranch read_custom_summary(CustomInput input, u32 words, address fields, address values,
    ScalarHost memory) on cpu {
    u32 step = words > 1 ? shader_constant(memory.streams, BuiltinScalar::U64, 4u64) : 0;
    PageInputs raw = input.source;
    raw.descriptor = input.summary_descriptor;
    return read_custom_page(input, raw, 0u64, 0, step, words, fields, values, memory);
}

CollectiveBranch read_custom_source(CustomInput input, u32 words, address fields, address values,
    ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(input.layout.component) requires nonzero(host.layout.component)
    requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    u64 count = input.layout.count;
    physical_fields(input.layout, input.source_word, memory, fields);
    u32 head_offset = input.head_word != 0
        ? shader_constant(memory.streams, BuiltinScalar::U64, u64(input.head_word)) : 0;
    CollectiveBranch opened = read_custom_page(input, input.source, count, head_offset, 0, words, fields, values, memory);
    opened.run = emit_checked_projection(host, values, u32(count), input.value_words, opened.run, memory);
    if (opened.run != 0 && count > u64(input.value_words)) {
        for (part in 0..input.tag_words) {
            put(values, u64(input.value_words + part), read_word(values, u32(count) + part));
        }
    }
    return opened;
}

u32 emit_custom_input(CustomInput input, address own, address identity,
    address values, address fields, ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(input.layout.component) requires nonzero(host.layout.component)
    requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    u32 inactive = emit_collective_value(host, host.identity_code, input.before, memory.streams);
    if (inactive == 0) { return 0; }
    custom_pack_values(host, host.initial, identity, input.value_words, memory);
    u32 zero = shader_constant(memory.streams, BuiltinScalar::U32, 0u64);
    u32 words = input.value_words + input.tag_words;
    for (part in input.value_words..words) { put(identity, u64(part), zero); }
    custom_plane_offsets(words, own, memory);
    u32 uint_type = shader_scalar_id(memory.streams, BuiltinScalar::U32);
    u32 next = shader_next_id(memory.streams);
    address body = reserve_scalar_words(memory.streams, 5u64 + 10u64 * u64(words), 0u64).body;
    SharedAddress shared = SharedAddress(uint_type, input.pointer, input.shared, input.lane, 0, words, next);
    SharedAddressWords located = shared_addresses(shared, own, body);
    finish_shader_body(memory.streams, located.words);
    shader_ids(memory.streams, located.next - next);

    CollectiveBranch opened = input.tail != 0
        ? read_custom_summary(input, words, fields, values, memory)
        : read_custom_source(input, words, fields, values, memory, host);
    if (input.tail == 0 && opened.run == 0) { return 0; }

    u32 scope = shader_constant(memory.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(memory.streams, BuiltinScalar::U32, 0x108u64);
    next = shader_next_id(memory.streams);
    body = reserve_scalar_words(memory.streams, 8u64 + 12u64 * u64(words), 0u64).body;
    CustomCollectiveJoin join = CustomCollectiveJoin(uint_type, opened.run, inactive, opened.end, next, scope, semantics);
    StageWords emitted = custom_collective_join(join, values, identity, own, words, body);
    finish_shader_body(memory.streams, emitted.words);
    shader_ids(memory.streams, emitted.next - next);
    return emitted.label;
}


void segment_source(inout StageCursor out, SegmentGroup input, address fields, u32 count,
    address words) on cpu {
    address body = out.body;
    PhysicalAddress record = physical_page_address(input.source, word_at(body, out.words), out.next);
    out.words += record.words;
    out.next = record.next;
    for (part in 0..input.merge.value_words) {
        put(words, u64(part), input.merge.zero);
    }
    u32 uint_type = input.source.u32_type;
    u32 wide_type = input.source.u64_type;
    for (index in 0..count) {
        let field = unsafe_position<SegmentStorageField>(
            unsafe_address(address_bits(fields) + u64(index) * size_of<SegmentStorageField>()));
        array<u32,2> pointers = stage_field_pointers(out, record.value, field.offset, field.pointer_type,
            wide_type, field.step);
        u32 value = stage_aligned_load(out, field.unit_type, pointers[0], field.unit_bytes);
        if (field.unit_type != uint_type) {
            out.words = words_three(body, out.words, 113, uint_type, out.next, value);
            value = out.next;
            out.next += 1;
        }
        put(words, u64(field.word), value);
        if (field.step != 0) {
            u32 high = stage_aligned_load(out, uint_type, pointers[1], 4);
            put(words, u64(field.word + 1), high);
        }
    }

    array<u32,2> head_ptr = stage_field_pointers(out, record.value, input.head_offset, input.source.result_pointer, wide_type, 0);
    u32 head = stage_aligned_load(out, uint_type, head_ptr[0], 4);
    u32 indicator = segment_indicator(out, input.source, input.merge.bool_type, head, input.merge.counted != 0);
    put(words, u64(input.merge.value_words), indicator);
    if (input.merge.counted != 0) { put(words, u64(input.merge.value_words + 1), indicator); }
}

void write_segment_result(inout StageCursor out, PageAddress target, u32 index,
    address storage, u32 count, address values, u32 replace, address identity) on cpu {
    PageAddress row = target;
    row.index = index;
    PhysicalAddress record = physical_page_address(row, word_at(out.body, out.words), out.next);
    out.words += record.words;
    out.next = record.next;
    for (component in 0..count) {
        let field = unsafe_position<SegmentStorageField>(
            unsafe_address(address_bits(storage) + u64(component) * size_of<SegmentStorageField>()));
        array<u32,2> pointers = stage_field_pointers(out, record.value, field.offset, field.pointer_type,
            row.u64_type, field.step);
        u32 value = read_word(values, field.word);
        if (replace != 0) {
            value = stage_select(out, row.u32_type, replace, read_word(identity, field.word), value);
        }
        if (field.unit_type != row.u32_type) {
            out.words = words_three(out.body, out.words, 113, field.unit_type, out.next, value);
            value = out.next;
            out.next += 1;
        }
        out.words = aligned_store(out.body, out.words, pointers[0], value, field.unit_bytes);
        if (field.step != 0) {
            u32 high = read_word(values, field.word + 1);
            if (replace != 0) {
                high = stage_select(out, row.u32_type, replace, read_word(identity, field.word + 1), high);
            }
            out.words = aligned_store(out.body, out.words, pointers[1], high, 4);
        }
    }
}

PageAddress segment_page(PageAddress layout, u32 descriptor, u32 index, u32 word) on cpu {
    PageAddress page = layout;
    page.descriptor = descriptor;
    page.index = index;
    page.word = word;
    return page;
}

u32 segment_scan_write(inout StageCursor out, SegmentGroup input, u32 group, u32 is_last,
    address storage, u32 field_count, address exclusive, address item, address identity) on cpu {
    u32 u = input.merge.uint_type;
    u32 b = input.merge.bool_type;
    u32 zero = input.merge.zero;
    u32 current = read_word(item, input.merge.value_words);
    u32 is_head = stage_op(out, 171, b, current, zero);

    StageBranch write = stage_open(out, input.active);
    PageAddress target = segment_page(input.source, input.target, input.source.index, 0);
    write_segment_result(out, target, target.index, storage, field_count,
        exclusive, is_head, identity);
    stage_close(out, write.end);
    if (input.summary == 0) { return write.end; }

    u32 previous = read_word(exclusive, input.merge.value_words);
    u32 no_previous = stage_op(out, 170, b, previous, zero);
    u32 last_or_head = stage_op(out, 166, b, is_last, is_head);
    u32 owner = stage_op(out, 167, b, no_previous, last_or_head);
    StageBranch save = stage_open(out, owner);
    u32 lane = stage_op(out, 128, u, input.lane, input.source.one);
    u32 marker = stage_select(out, u, is_head, lane, zero);
    PageAddress summary = segment_page(input.source, input.summary, group, input.marker_word);
    PageAddressResult pointer = stage_address(out, summary, group, 0);
    out.words = aligned_store(out.body, out.words, pointer.pointer, marker, 4);
    stage_close(out, save.end);
    return save.end;
}

void write_segment_count(inout StageCursor out, PageAddress target, u32 count) on cpu {
    PageAddressResult pointer = stage_address(out, target, target.zero, 0);
    out.words = aligned_store(out.body, out.words, pointer.pointer, count, 4);
}

void publish_summary_root(inout StageCursor out, PageAddress target, u32 step, u32 words,
    address root, address pointers, address values) on cpu {
    if (words == 0) { return; }
    read_segment_values(out, target.u32_type, words, root, values);
    segment_summary_addresses(out, target, step, words, pointers);
    out.words += write_summary_words(word_at(out.body, out.words), pointers, values, words);
}

StageWords custom_scan_write(CustomScanWrite input, address own, address identity,
    u32 words, address fields, u32 field_count, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    u32 u = input.target.u32_type;
    StageBranch write = stage_open(out, input.active);
    if (input.tail != 0) {
        publish_summary_root(out, input.target, input.step, words, own,
            word_at(workspace, u64(words)), workspace);
    } else if (field_count != 0) {
        u32 value_words = input.head != 0 ? words - 1 : words;
        read_segment_values(out, u, value_words, own, workspace);
        if (input.head != 0) {
            u32 starts = stage_op(out, 171, input.bool_type, input.head, input.target.zero);
            for (part in 0..value_words) {
                u32 value = stage_select(out, u, starts, read_word(identity, part), read_word(workspace, part));
                put(workspace, u64(part), value);
            }
        }
        write_collective_record(out, input.target, fields, field_count, workspace, false, address());
    }
    stage_close(out, write.end);
    return StageWords(out.words, out.next, write.end);
}

void write_empty_segment_count(inout StageCursor out, PageAddress counter, u32 empty) on cpu {
    StageBranch zero = stage_open(out, empty);
    write_segment_count(out, counter, counter.zero);
    stage_close(out, zero.end);
}

void reset_summary_root(inout StageCursor out, u32 end, u32 words, u32 scope, u32 semantics,
    address root, address identity) on cpu {
    out.words += write_summary_words(word_at(out.body, out.words), root, identity, words);
    stage_close(out, end);
    stage_barrier(out, scope, semantics);
}

SummaryRootWords custom_summary_root(CustomSummaryRoot input, address identity,
    u32 words, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    u32 u = input.target.u32_type;
    array<u32,2> writers = stage_collective_writer(out, input.bool_type, input.lane,
        input.active, input.length, input.zero);
    u32 group = input.target.descriptor != 0 ? stage_op(out, 134, u, input.target.index, input.width) : 0;
    StageBranch save = stage_open(out, writers[0]);
    SharedAddress root = SharedAddress(u, input.pointer, input.shared, input.last, 0, words, out.next);
    SharedAddressWords emitted = write_shared_addresses(root, workspace, workspace, word_at(body, out.words));
    out.words += emitted.words;
    out.next = emitted.next;
    if (input.mode == SummaryRootMode::EmptyCountReset) {
        write_empty_segment_count(out, input.target, writers[1]);
    } else if (input.target.descriptor != 0) {
        PageAddress summary = input.target;
        summary.index = group;
        u64 span = u64(words);
        publish_summary_root(out, summary, input.step, words, workspace,
            word_at(workspace, span), word_at(workspace, 2u64 * span));
    }
    if (input.mode == SummaryRootMode::Publish) {
        stage_close(out, save.end);
    } else {
        reset_summary_root(out, save.end, words, input.scope, input.semantics, workspace, identity);
    }
    return SummaryRootWords(out.words, out.next, save.end, group);
}

u32 segment_prefix(inout StageCursor out, PageAddress parent, u32 bool_type, u32 from, u32 step,
    u32 words, address identity, address values) on cpu {
    if (parent.descriptor == 0) {
        for (part in 0..words) {
            put(values, u64(part), read_word(identity, part));
        }
        return from;
    }
    u32 first_group = stage_op(out, 170, bool_type, parent.index, parent.zero);
    StageBranch load = stage_branch(out, first_group, true);
    read_segment_summary(out, parent, step, words, values, values);
    stage_close(out, load.end);
    for (part in 0..words) {
        u32 value = stage_phi(out, parent.u32_type, read_word(values, part), load.run,
            read_word(identity, part), from);
        put(values, u64(part), value);
    }
    return load.end;
}

struct SegmentOutput { u32 last; u32 end; u32 index; };

SegmentOutput open_segment_output(inout StageCursor out, PageAddress source, u32 bool_type,
    u32 length, u32 from, u32 segments) on cpu {
    u32 u = source.u32_type;
    u32 next = stage_op(out, 128, u, source.index, source.one);
    u32 last = stage_op(out, 170, bool_type, next, length);
    StageBranch look = stage_branch(out, last, true);
    PageAddressResult pointer = stage_address(out, source, next, 0);
    u32 head = stage_aligned_load(out, u, pointer.pointer, 4);
    u32 starts = stage_op(out, 171, bool_type, head, source.zero);
    stage_close(out, look.end);
    u32 tail = stage_phi(out, bool_type, last, from, starts, look.run);

    StageBranch store = stage_open(out, tail);
    u32 index = stage_op(out, 130, u, segments, source.one);
    return SegmentOutput(last, store.end, index);
}

void close_segment_output(inout StageCursor out, SegmentOutput output, PageAddress counter, u32 segments) on cpu {
    stage_close(out, output.end);
    StageBranch counted = stage_open(out, output.last);
    write_segment_count(out, counter, segments);
    stage_close(out, counted.end);
}

CollectiveBranch open_custom_segment_finish(CustomSegmentPrefix input, address own,
    address identity, u32 words, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.parent.next);
    StageBranch write = stage_open(out, input.active);
    read_segment_values(out, input.parent.u32_type, words, own, workspace);
    address parent = word_at(workspace, u64(words));
    u32 run = segment_prefix(out, input.parent, input.bool_type, write.run, input.step, words, identity, parent);
    return CollectiveBranch(out.words, out.next, run, write.end);
}

StageWords close_custom_segment_finish(CustomSegmentOutput input, address fields,
    u32 field_count, address total, u32 segments, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.source.next);
    SegmentOutput output = open_segment_output(out, input.source, input.bool_type, input.length, input.from, segments);
    if (field_count != 0) {
        PageAddress row = segment_page(input.source, input.target, output.index, input.target_word);
        write_collective_record(out, row, fields, field_count, total, false, address());
    }
    PageAddress counter = segment_page(input.source, input.count_target, input.source.zero, input.count_word);
    close_segment_output(out, output, counter, segments);
    stage_close(out, input.end);
    return StageWords(out.words, out.next, input.end);
}

TreeWords segment_finish(inout StageCursor out, SegmentGroup input, u32 group, address fields,
    address storage, u32 field_count, address exclusive, address item, address identity,
    address workspace, address decorations) on cpu {
    StageBranch write = stage_open(out, input.active);
    u32 words = input.merge.value_words + 1 + input.merge.counted;
    address prefix = word_at(workspace, u64(words));
    address total = word_at(workspace, 2u64 * u64(words));
    u64 decorated = merge_segment(out, input.merge, fields, field_count, exclusive, item, workspace, decorations);

    PageAddress parent = segment_page(input.source, input.summary, group, 0);
    u32 joined = segment_prefix(out, parent, input.merge.bool_type, write.run, input.step, words, identity, prefix);
    decorated += merge_segment(out, input.merge, fields, field_count, prefix, workspace, total,
        word_at(decorations, decorated));

    u32 segments = read_word(total, input.merge.value_words + 1);
    PageAddress source = segment_page(input.source, input.source.descriptor, input.source.index, input.head_word);
    SegmentOutput output = open_segment_output(out, source, input.merge.bool_type, input.count, joined, segments);
    PageAddress row = segment_page(input.source, input.target, output.index, 0);
    write_segment_result(out, row, output.index, storage, field_count, total, 0, identity);
    PageAddress counter = segment_page(input.source, input.count_target, input.merge.zero, input.count_word);
    close_segment_output(out, output, counter, segments);
    stage_close(out, write.end);
    return TreeWords(out.words, decorated, out.next, write.end);
}

TreeWords segment_group(SegmentGroup input, address levels, address fields,
    address source_fields, address target_fields, u32 field_count, address identity,
    address workspace, address body, address decorations) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.source.next);
    u32 u = input.merge.uint_type;
    u32 b = input.merge.bool_type;
    u32 words = input.merge.value_words + 1 + input.merge.counted;
    u64 span = u64(words);
    address pointers = word_at(workspace, span);
    address values = word_at(workspace, 4u64 * span);
    address item = word_at(workspace, 6u64 * span);
    address own = word_at(workspace, 7u64 * span);
    bool tail = input.pass == SegmentPass::Tail;
    bool finish = input.pass == SegmentPass::Finish;
    bool counted = input.merge.counted != 0;
    bool down = !counted || tail || finish;

    StageBranch read = stage_open(out, input.active);
    if (tail) {
        read_segment_summary(out, input.source, input.step, words, pointers, item);
    } else {
        segment_source(out, input, source_fields, field_count, item);
    }
    stage_close(out, read.end);
    for (part in 0..words) {
        u32 value = stage_phi(out, u, read_word(item, part), read.run, read_word(identity, part), input.before);
        put(item, u64(part), value);
    }
    segment_plane_addresses(out, input, input.lane, words, workspace, own);
    out.words += write_summary_words(word_at(body, out.words), own, item, words);
    stage_barrier(out, input.scope, input.semantics);

    let scalar = unsafe_position<SegmentField>(fields).scalar;
    bool extreme = (scalar == BuiltinScalar::F32 || scalar == BuiltinScalar::F64)
        && input.merge.operation != CollectiveOperation::Sum;
    u32 remaining = counted || extreme
        ? stage_group_remaining(out, u, input.source.index, input.lane, input.count) : 0;
    u64 decorated = segment_tree(out, input, remaining, false, levels, fields, field_count, workspace, decorations);

    u32 group = finish || input.summary != 0 ? stage_op(out, 134, u, input.source.index, input.width) : 0;
    u32 is_last = 0;
    u32 owner = 0;
    u32 empty = 0;
    if (counted) {
        array<u32,2> writers = stage_collective_writer(out, b, input.lane, input.active, input.count, input.merge.zero);
        owner = writers[0];
        empty = writers[1];
    } else {
        is_last = stage_op(out, 170, b, input.lane, input.last);
        owner = is_last;
    }
    StageBranch save = stage_open(out, owner);
    address root = own;
    if (counted) {
        root = word_at(workspace, 2u64 * span);
        segment_plane_addresses(out, input, input.last, words, workspace, root);
    }
    if (finish) {
        PageAddress counter = segment_page(input.source, input.count_target, input.merge.zero, input.count_word);
        write_empty_segment_count(out, counter, empty);
    } else if (input.summary != 0) {
        u32 published = counted || tail ? words : input.merge.value_words;
        PageAddress target = segment_page(input.source, input.summary, group, 0);
        publish_summary_root(out, target, input.step, published, root, pointers, values);
    }
    if (!down) {
        stage_close(out, save.end);
        return TreeWords(out.words, decorated, out.next, save.end);
    }
    reset_summary_root(out, save.end, words, input.scope, input.semantics, root, identity);
    decorated += segment_tree(out, input, 0, true, levels, fields, field_count, workspace,
        word_at(decorations, decorated));
    read_segment_values(out, u, words, own, values);

    if (tail) {
        StageBranch write = stage_open(out, input.active);
        PageAddress target = segment_page(input.source, input.target, input.source.index, 0);
        segment_summary_addresses(out, target, input.step, words, pointers);
        out.words += write_summary_words(word_at(body, out.words), pointers, values, words);
        stage_close(out, write.end);
        return TreeWords(out.words, decorated, out.next, write.end);
    }
    if (finish) {
        TreeWords result = segment_finish(out, input, group, fields, target_fields, field_count, values,
            item, identity, workspace, word_at(decorations, decorated));
        result.decorations += decorated;
        return result;
    }
    u32 label = segment_scan_write(out, input, group, is_last, target_fields, field_count, values, item, identity);
    return TreeWords(out.words, decorated, out.next, label);
}


void scan_levels(ScalarHost host, address output) on cpu {
    for (index in 0..6) {
        u32 width = 1 << index;
        u32 mask = shader_constant(host.streams, BuiltinScalar::U32, u64(width * 2 - 1));
        u32 stride = shader_constant(host.streams, BuiltinScalar::U32, u64(width));
        address at = unsafe_address(address_bits(output) + u64(index) * size_of<ScanLevel>());
        unsafe_position<ScanLevel>(at) = ScanLevel(mask, stride);
    }
}

u32 segment_descriptor(SegmentBindings bindings, usize index) on cpu {
    return unsafe_position<u32>(word_at(bindings.descriptors, index));
}

SegmentMerge segment_merge(SegmentLayout layout, u32 value_words, ScalarHost host) on cpu {
    u32 zero = shader_constant(host.streams, BuiltinScalar::U32, 0u64);
    return SegmentMerge(layout.operation, shader_scalar_id(host.streams, BuiltinScalar::U32),
        shader_scalar_id(host.streams, BuiltinScalar::Bool), zero, value_words, layout.counted);
}

void release_emit_memory(address data) on cpu {
    if (address_bits(data) != 0u64) { HeapFree(GetProcessHeap(), 0, data); }
}

owned<address,release_emit_memory> allocate_collective_words(usize words) on cpu {
    address data = words == 0u64 ? address() : HeapAlloc(GetProcessHeap(), EMIT_HEAP_EXCEPTIONS, words * 4u64);
    return own(data,release_emit_memory);
}

void clear_workspace(address workspace, u64 words) on cpu {
    u64 index = 0u64;
    while (index < words) {
        put(workspace, index, 0);
        index += 1u64;
    }
}

CollectiveBindings collective_bindings(address streams, CollectiveSource slots, bool separate_in_place) on cpu {
    usize prefix = separate_in_place && slots.source == slots.target ? slots.scan_source : slots.source;
    address descriptors = unsafe_position<ShaderStreams>(streams).resources.data;
    return CollectiveBindings(descriptors, slots.source, prefix, slots.target, slots.summary);
}

TreeWords emit_segment_add(SegmentLayout layout, SegmentBindings bindings, SegmentDispatch dispatch,
    PageInputs raw_page, ScalarHost host, u32 value_words, u64 field_words, u64 span) on cpu
    requires nonzero(layout.fields.component) {
    ScalarHost stream = host;
    u64 count = layout.fields.count;
    let storage = allocate_collective_words(field_words + 5u64 * span);
    address fields = storage.value;
    address workspace = word_at(fields, field_words);
    segment_fields(layout.fields, stream, fields);
    clear_workspace(workspace, 5u64 * span);
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    u32 step = shader_constant(stream.streams, BuiltinScalar::U64, 4u64);
    SegmentMerge merge = segment_merge(layout, value_words, stream);
    PageInputs page = raw_page;
    page.descriptor = segment_descriptor(bindings, bindings.target);
    page.has_word = 1;
    PageAddress target = prepare_page(page, shader_physical_pointer(host.streams, BuiltinScalar::U32), stream);
    SegmentAdd input = SegmentAdd(merge, target, segment_descriptor(bindings, bindings.prefix), width, step,
        dispatch.active, dispatch.run, dispatch.end);
    ScalarStreams output = reserve_scalar_words(stream.streams, 243u64 + 41u64 * span + 74u64 * count, 3u64 * count);
    return segment_add(input, fields, u32(count), workspace, output.body, output.decorations);
}

TreeExit emit_segmented(EntryPass pass, u32 single_group, SegmentLayout layout,
    CollectiveSource slots, usize counter, SegmentDispatch dispatch, PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(layout.fields.component) {
    CollectiveBindings shared = collective_bindings(host.streams, slots, true);
    SegmentBindings bindings = SegmentBindings(shared.descriptors, shared.source, shared.prefix, shared.target, shared.summary, counter);
    u32 value_words = layout.value_bytes / 4 + u32(layout.value_bytes % 4 != 0);
    u64 span = u64(value_words + 1 + layout.counted);
    u64 count = layout.fields.count;
    u64 field_words = count * size_of<SegmentField>() / 4u64;
    if (pass == EntryPass::ScanAdd) {
        return finish_tree_words(host.streams, emit_segment_add(layout, bindings, dispatch, raw_page, host, value_words, field_words, span));
    }

    ScalarHost stream = host;
    bool tail = pass == EntryPass::ScanTail;
    bool finish = pass == EntryPass::ScanRootAdd;
    bool counted = layout.counted != 0;
    bool writes = finish || (!tail && !counted);
    u64 field_storage = count * size_of<SegmentStorageField>() / 4u64;
    u64 source_words = tail ? 0u64 : field_storage;
    u64 target_words = writes ? field_storage : 0u64;
    let storage = allocate_collective_words(field_words + source_words + target_words + 9u64 * span + 6u64 * size_of<ScanLevel>() / 4u64);
    address fields = storage.value;
    address source_fields = word_at(fields, field_words);
    address target_fields = word_at(source_fields, source_words);
    address identity = word_at(target_fields, target_words);
    address workspace = word_at(identity, span);
    address levels = word_at(workspace, 8u64 * span);

    segment_fields(layout.fields, stream, fields);
    SegmentMerge merge = segment_merge(layout, value_words, stream);
    segment_identity(stream, merge, fields, u32(count), identity);
    scan_levels(stream, levels);
    clear_workspace(workspace, 8u64 * span);
    for (index in 1..u32(span)) {
        put(workspace, u64(index), shader_constant(stream.streams, BuiltinScalar::U32, u64(index * 64)));
    }
    u32 head_offset = 0;
    if (!tail) {
        head_offset = field_byte_id(stream, layout.head_byte);
        segment_storage_fields(layout.fields, layout.source_byte, host, source_fields);
    }
    if (writes) {
        segment_storage_fields(layout.fields, layout.target_byte, host, target_fields);
    }
    u32 count_target = 0;
    u32 count_word = 0;
    u32 head_word = 0;
    if (finish) {
        count_target = segment_descriptor(bindings, bindings.counter);
        count_word = shader_constant(stream.streams, BuiltinScalar::U32, u64(layout.count_byte));
        head_word = shader_constant(stream.streams, BuiltinScalar::U32, u64(layout.head_byte));
    }
    u32 summary = single_group != 0 ? 0 : segment_descriptor(bindings, bindings.summary);
    u32 marker_word = writes && !counted && summary != 0
        ? shader_constant(stream.streams, BuiltinScalar::U32, u64(value_words * 4)) : 0;
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    u32 last = shader_constant(stream.streams, BuiltinScalar::U32, 63u64);
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(stream.streams, BuiltinScalar::U32, 0x108u64);
    u32 step = shader_constant(stream.streams, BuiltinScalar::U64, 4u64);
    PageInputs page = raw_page;
    page.descriptor = segment_descriptor(bindings, tail ? bindings.prefix : bindings.source);
    PageAddress source = prepare_page(page, shader_physical_pointer(host.streams, BuiltinScalar::U32), stream);
    SegmentPass phase = tail ? SegmentPass::Tail : (finish ? SegmentPass::Finish : SegmentPass::Main);
    SegmentGroup input = SegmentGroup(merge, source, phase, segment_descriptor(bindings, bindings.target),
        summary, head_offset, head_word, marker_word, count_target, count_word, dispatch.active, dispatch.count,
        dispatch.lane, dispatch.shared, dispatch.pointer, width, last, scope, semantics, step, dispatch.before);
    u64 layers = counted && !tail && !finish ? 6u64 : 12u64;
    u64 final_merges = finish ? 2u64 : 0u64;
    ScalarStreams output = reserve_scalar_words(stream.streams, layers * (57u64 + 48u64 * span + 74u64 * count)
        + 1050u64 + 80u64 * span + 214u64 * count, 3u64 * count * (layers + final_merges));
    return finish_tree_words(host.streams, segment_group(input, levels, fields, source_fields, target_fields, u32(count), identity,
        workspace, output.body, output.decorations));
}

struct NumericWorkspace {
    array<u32,2> identity;
    owned<address,release_emit_memory> storage;
    address fields; address values; address levels;
};

NumericWorkspace numeric_workspace(NumericGroupInput input, u64 level_words,
    ScalarHost host) on cpu
    requires nonzero(input.fields.component) {
    ScalarHost stream = host;
    u64 count = input.fields.count;
    u64 tree_words = count * size_of<TreeComponent>() / 4u64;
    u64 field_words = count * size_of<CollectiveField>() / 4u64;
    let storage = allocate_collective_words(tree_words + field_words + 4u64 * count + level_words);
    address components = storage.value;
    address fields = word_at(components, tree_words);
    address values = word_at(fields, field_words);
    address levels = word_at(values, 4u64 * count);
    BuiltinScalar scalar = input.fields.component(input.fields.source, 0u64).scalar;
    ScalarDefinition type = scalar_definition(scalar);
    u64 identity = collective_identity(input.operation, type.width, type.signed, u32(type.opcode == 22));
    u32 low = shader_constant(stream.streams, BuiltinScalar::U32, u64(u32(identity)));
    u32 high = type.width == 64
        ? shader_constant(stream.streams, BuiltinScalar::U32, identity >> 32u64) : 0;
    CollectiveTree tree = CollectiveTree(input.dispatch.shared, input.dispatch.pointer, input.operation);
    collective_tree(input.fields, tree, stream, components);
    collective_fields(input.fields, input.tail == 0 ? input.source_word : 0, 1, host, fields);
    clear_workspace(values, 4u64 * count);
    return NumericWorkspace(array<u32,2>(low, high), storage, fields, values, levels);
}

CollectiveInput numeric_lanes(NumericDispatch dispatch, array<u32,2> identity, u32 source, ScalarHost stream) on cpu {
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(stream.streams, BuiltinScalar::U32, 0x108u64);
    return CollectiveInput(identity, source, dispatch.lane, dispatch.active, dispatch.count,
        dispatch.before, scope, semantics);
}

u32 collective_descriptor(CollectiveBindings bindings, usize index) on cpu {
    return unsafe_position<u32>(word_at(bindings.descriptors, index));
}

TreeExit emit_numeric_scan(NumericGroupInput input, CollectiveBindings bindings, NumericScanOptions options,
    PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(input.fields.component) {
    ScalarHost stream = host;
    u64 count = input.fields.count;
    NumericWorkspace work = numeric_workspace(input, 6u64 * size_of<ScanLevel>() / 4u64, host);
    scan_levels(stream, work.levels);
    u32 last = shader_constant(stream.streams, BuiltinScalar::U32, 63u64);
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    bool tail = input.tail != 0;
    CollectiveInput lanes = numeric_lanes(input.dispatch, work.identity,
        collective_descriptor(bindings, tail ? bindings.prefix : bindings.source), stream);
    PageInputs page = raw_page;
    page.descriptor = collective_descriptor(bindings, bindings.target);
    page.word = options.target_word;
    page.has_word = u32(!tail && options.root_operation != 0 && options.target_word != 0);
    PageAddress target = prepare_page(page, shader_physical_pointer(host.streams, BuiltinScalar::U32), stream);
    ScanGroup group = ScanGroup(target, lanes, collective_descriptor(bindings, bindings.summary), width,
        last, shader_scalar_id(stream.streams, BuiltinScalar::Bool), u32(!tail && options.normalized_input != 0));
    ScalarStreams words = reserve_scalar_words(stream.streams, 12u64 * (42u64 + 176u64 * count) + 430u64 + 128u64 * count,
        36u64 * count);
    return finish_tree_words(host.streams, scan_group(group, work.levels, work.storage.value, work.fields, u32(count), work.values, words.body, words.decorations));
}

ReductionWriteback numeric_writeback(NumericOutput output, PageInputs page, ScalarHost host) on cpu {
    ScalarHost stream = host;
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    u32 length_word = shader_constant(stream.streams, BuiltinScalar::U32, u64(2 + u32(output.binding)));
    u32 bias = output.word == 0 ? 0 : shader_constant(stream.streams, BuiltinScalar::U32, u64(output.word));
    PageAddress target = prepare_page(page, shader_physical_pointer(host.streams, BuiltinScalar::U32), stream);
    return ReductionWriteback(target, shader_scalar_id(stream.streams, BuiltinScalar::Bool), output.push_pointer,
        output.push, width, length_word, bias);
}

TreeExit emit_numeric_reduction(NumericGroupInput input, u32 source, NumericOutput output,
    PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(input.fields.component) {
    ScalarHost stream = host;
    u64 count = input.fields.count;
    NumericWorkspace work = numeric_workspace(input, 6u64, host);
    for (index in 0..6) {
        put(work.levels, u64(index), shader_constant(stream.streams, BuiltinScalar::U32, u64(32 >> index)));
    }
    CollectiveInput lanes = numeric_lanes(input.dispatch, work.identity, source, stream);
    ReductionGroup group = ReductionGroup(numeric_writeback(output, raw_page, host), lanes);
    ScalarStreams words = reserve_scalar_words(stream.streams, 6u64 * (42u64 + 176u64 * count) + 350u64 + 108u64 * count,
        18u64 * count);
    return finish_tree_words(host.streams, reduction_group(group, work.levels, work.storage.value, work.fields, u32(count), work.values,
        words.body, words.decorations));
}


TreeExit emit_numeric_prefix(NumericPrefix input, CollectiveBindings bindings,
    PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(input.fields.component) {
    ScalarHost stream = host;
    u64 count = input.fields.count;
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    let storage = allocate_collective_words(count * size_of<PhysicalField>() / 4u64);
    address fields = storage.value;
    physical_fields(input.fields, 0, host, fields);
    u32 head_descriptor = 0;
    u32 head_word = 0;
    if (input.segmented != 0) {
        head_descriptor = collective_descriptor(bindings, bindings.summary);
        u32 value_words = input.value_bytes / 4 + u32(input.value_bytes % 4 != 0);
        head_word = shader_constant(stream.streams, BuiltinScalar::U32, u64(value_words * 4));
    }
    PageInputs page = raw_page;
    page.descriptor = collective_descriptor(bindings, bindings.target);
    page.word = input.target_word;
    page.has_word = u32(input.root != 0 && input.target_word != 0);
    PageAddress target = prepare_page(page, shader_physical_pointer(host.streams, BuiltinScalar::U32), stream);
    ScanPrefix prefix = ScanPrefix(target, collective_descriptor(bindings, bindings.prefix), head_descriptor,
        head_word, width, shader_scalar_id(stream.streams, BuiltinScalar::Bool), input.operation, input.label);
    ScalarStreams words = reserve_scalar_words(stream.streams, 233u64 + 148u64 * u64(input.segmented) + 144u64 * count, 3u64 * count);
    return finish_tree_words(host.streams, add_scan_prefix(prefix, fields, u32(count), words.body, words.decorations));
}


struct CustomWorkspace { address fields; address own; address identity; address item; address work; };

PageAddress custom_page(PageInputs raw, u32 descriptor, u32 index, u32 word, u32 has_word, ScalarHost memory) on cpu {
    PageInputs page = raw;
    page.descriptor = descriptor;
    page.index = index;
    page.word = word;
    page.has_word = has_word;
    u32 pointer = shader_physical_pointer(memory.streams, BuiltinScalar::U32);
    return prepare_page(page, pointer, memory);
}

void custom_finish(ScalarHost memory, u64 words, u32 first, u32 next) on cpu {
    finish_shader_body(memory.streams, words);
    shader_ids(memory.streams, next - first);
}

u32 custom_group_remaining(NumericDispatch dispatch, u32 index, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    u32 first = shader_next_id(stream.streams);
    address body = reserve_scalar_words(stream.streams, 10u64, 0u64).body;
    group_remaining(body, shader_scalar_id(stream.streams, BuiltinScalar::U32), index, dispatch.lane, dispatch.count, first);
    custom_finish(memory, 10u64, first, first + 2);
    return first + 1;
}

SummaryRootWords emit_custom_root(PageInputs page, u32 descriptor, u32 word, SummaryRootMode mode,
    NumericDispatch dispatch, u32 words, CustomWorkspace slots, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    custom_plane_offsets(words, slots.work, stream);
    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    u32 last = shader_constant(stream.streams, BuiltinScalar::U32, 63u64);
    u32 step = shader_constant(stream.streams, BuiltinScalar::U64, 4u64);
    u32 scope = shader_constant(stream.streams, BuiltinScalar::U32, 2u64);
    u32 semantics = shader_constant(stream.streams, BuiltinScalar::U32, 0x108u64);
    u32 zero = shader_constant(stream.streams, BuiltinScalar::U32, 0u64);
    PageAddress target = custom_page(page, descriptor, page.index, word, 1, memory);
    u32 bool_type = shader_scalar_id(stream.streams, BuiltinScalar::Bool);
    CustomSummaryRoot input = CustomSummaryRoot(target, mode, bool_type, zero, dispatch.lane,
        dispatch.active, dispatch.count, width, last, dispatch.shared, dispatch.pointer, step, scope, semantics);
    address body = reserve_scalar_words(stream.streams, 169u64 + 36u64 * u64(words), 0u64).body;
    SummaryRootWords result = custom_summary_root(input, slots.identity, words, slots.work, body);
    custom_finish(memory, result.words, target.next, result.next);
    return result;
}

u32 emit_custom_prefix_stage(CustomCollective input, CollectiveBindings bindings, NumericDispatch dispatch,
    PageInputs page, u32 value_words, ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    ScalarHost stream = memory;
    bool root = input.pass == EntryPass::ScanRootAdd;
    u32 tags = root ? 0 : input.tags;
    u32 words = value_words + tags;
    u64 span = u64(words);
    u64 field_count = root ? host.layout.count : 0u64;
    u64 field_words = field_count * size_of<CollectiveField>() / 4u64;
    u64 location_words = root ? 2u64 * field_count : span;
    let storage = allocate_collective_words(field_words + 3u64 * span + location_words);
    address fields = storage.value;
    address prefix = word_at(fields, field_words);
    address target_words = word_at(prefix, span);
    address locations = word_at(target_words, span);
    address values = word_at(locations, location_words);

    u32 width = shader_constant(stream.streams, BuiltinScalar::U32, 64u64);
    u32 step = words > 1 ? shader_constant(stream.streams, BuiltinScalar::U64, 4u64) : 0;
    bool has_head = root && input.tags != 0;
    u32 head_descriptor = has_head ? collective_descriptor(bindings, bindings.summary) : 0;
    u32 head_word = has_head ? shader_constant(stream.streams, BuiltinScalar::U32, u64(value_words) * 4u64) : 0;
    if (root) { collective_fields(host.layout, 0, 0, memory, fields); }
    u32 target_word = root ? input.target_word : 0;
    PageAddress target = custom_page(page, collective_descriptor(bindings, bindings.target),
        page.index, target_word, u32(!root || target_word != 0), memory);
    u64 part = 0u64;
    while (part < 2u64 * span + location_words) {
        put(prefix, part, target.zero);
        part += 1u64;
    }

    CustomPrefix request = CustomPrefix(target, collective_descriptor(bindings, bindings.prefix),
        head_descriptor, head_word, width, shader_scalar_id(stream.streams, BuiltinScalar::Bool),
        dispatch.active, step, u32(!root), words, u32(field_count));
    address body = reserve_scalar_words(stream.streams, 375u64 + 30u64 * span + 60u64 * field_count, 0u64).body;
    CustomPrefixOpen opened = open_custom_prefix(request, fields, prefix, body);
    custom_finish(memory, opened.words, target.next, opened.next);
    u32 label = emit_custom_merge(CustomMerge(value_words, tags, opened.label), prefix, target_words, values, memory, host);
    if (label == 0) { return 0; }
    u32 first = shader_next_id(stream.streams);
    body = reserve_scalar_words(stream.streams, 8u64 + 5u64 * span + 44u64 * field_count, 0u64).body;
    StageWords emitted = close_custom_prefix(request, opened, fields, locations, values, first, body);
    custom_finish(memory, emitted.words, first, emitted.next);
    return emitted.label;
}

u32 emit_custom_finish_stage(CustomCollective input, CollectiveBindings bindings, NumericDispatch dispatch,
    PageInputs page, u32 group, u32 value_words, CustomWorkspace slots, ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component) requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    ScalarHost stream = memory;
    u32 words = value_words + input.tags;
    u64 span = u64(words);
    u32 bool_type = shader_scalar_id(stream.streams, BuiltinScalar::Bool);
    u32 step = shader_constant(stream.streams, BuiltinScalar::U64, 4u64);
    u32 summary = input.single_group != 0 ? 0 : collective_descriptor(bindings, bindings.summary);
    PageAddress parent = custom_page(page, summary, group, 0, 1, memory);
    CustomSegmentPrefix prefix = CustomSegmentPrefix(parent, bool_type, dispatch.active, step);
    address body = reserve_scalar_words(stream.streams, 136u64 + 28u64 * span, 0u64).body;
    CollectiveBranch opened = open_custom_segment_finish(prefix, slots.own, slots.identity, words, slots.work, body);
    custom_finish(memory, opened.words, parent.next, opened.next);
    address preceding = word_at(slots.work, span);
    address inclusive = word_at(preceding, span);
    address total = word_at(inclusive, span);
    u32 label = emit_custom_merge(CustomMerge(value_words, input.tags, opened.run), slots.work, slots.item, inclusive, memory, host);
    if (label == 0) { return 0; }
    label = emit_custom_merge(CustomMerge(value_words, input.tags, label), preceding, inclusive, total, memory, host);
    if (label == 0) { return 0; }

    collective_fields(host.layout, 0, 0, memory, slots.fields);
    u64 field_count = host.layout.count;
    u32 target_word = input.target_word == 0 ? 0 : shader_constant(stream.streams, BuiltinScalar::U32, u64(input.target_word));
    u32 counter_word = shader_constant(stream.streams, BuiltinScalar::U32, u64(input.counter_word));
    PageAddress source = custom_page(page, collective_descriptor(bindings, bindings.source), page.index, input.head_word, 1, memory);
    CustomSegmentOutput output = CustomSegmentOutput(source, bool_type, dispatch.count, label, opened.end,
        collective_descriptor(bindings, bindings.target), target_word,
        collective_descriptor(bindings, input.counter_binding), counter_word);
    body = reserve_scalar_words(stream.streams, 420u64 + 44u64 * field_count, 0u64).body;
    StageWords emitted = close_custom_segment_finish(output, slots.fields, u32(field_count), total, read_word(total, words - 1), body);
    custom_finish(memory, emitted.words, source.next, emitted.next);
    return emitted.label;
}

u32 emit_custom_counted_tail(PageInputs page, u32 descriptor, u32 active, u32 words, CustomWorkspace slots,
    ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    u64 span = u64(words);
    u32 first = shader_next_id(stream.streams);
    address body = reserve_scalar_words(stream.streams, 6u64 * span + 9u64, 0u64).body;
    StageCursor out = StageCursor(body, 0u64, first);
    read_segment_values(out, shader_scalar_id(stream.streams, BuiltinScalar::U32), words, slots.own, slots.work);
    StageBranch run = stage_open(out, active);
    custom_finish(memory, out.words, first, out.next);

    u32 step = words > 1 ? shader_constant(stream.streams, BuiltinScalar::U64, 4u64) : 0;
    PageAddress target = custom_page(page, descriptor, page.index, 0, 1, memory);
    body = reserve_scalar_words(stream.streams, 113u64 + 14u64 * span, 0u64).body;
    out = StageCursor(body, 0u64, target.next);
    address pointers = word_at(slots.work, span);
    segment_summary_addresses(out, target, step, words, pointers);
    out.words += write_summary_words(word_at(body, out.words), pointers, slots.work, words);
    stage_close(out, run.end);
    custom_finish(memory, out.words, target.next, out.next);
    return run.end;
}

struct CustomPass {
    bool counted; bool tail; bool publish_only;
    u32 value_words; u32 words; usize target_count;
};

u32 emit_custom_reduction_result(CustomCollective input, CollectiveBindings bindings, NumericDispatch dispatch,
    PageInputs page, u32 descriptor, u32 label, usize target_count, CustomWorkspace slots,
    ScalarHost stream, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component) {
    ScalarHost memory = stream;
    if (target_count == 0u64) { return label; }
    collective_fields(host.layout, 0, 0, memory, slots.fields);
    u32 root = shader_constant(stream.streams, BuiltinScalar::U32, 63u64);
    PageInputs raw_target = page;
    raw_target.descriptor = descriptor;
    NumericOutput output = NumericOutput(bindings.target, input.target_word, input.push_pointer, input.push);
    ReductionWriteback write = numeric_writeback(output, raw_target, memory);
    address body = reserve_scalar_words(stream.streams, 180u64 + 44u64 * target_count, 0u64).body;
    StageWords emitted = reduction_writeback(write, dispatch.lane, root, slots.fields, u32(target_count), slots.own, body);
    custom_finish(memory, emitted.words, write.target.next, emitted.next);
    return emitted.label;
}

u32 emit_custom_scan_result(CustomCollective input, NumericDispatch dispatch, PageInputs page, u32 descriptor,
    bool tail, u32 value_words, u32 words, usize target_count, CustomWorkspace slots,
    ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component) {
    u32 step = tail && words > 1 ? shader_constant(memory.streams, BuiltinScalar::U64, 4u64) : 0;
    if (!tail) { collective_fields(host.layout, 0, 0, memory, slots.fields); }
    u32 target_word = tail ? 0 : input.target_word;
    PageAddress target = custom_page(page, descriptor, page.index, target_word, u32(tail || target_word != 0), memory);
    u32 head = !tail && input.tags != 0 ? read_word(slots.item, value_words) : 0;
    CustomScanWrite write = CustomScanWrite(target, dispatch.active, shader_scalar_id(memory.streams, BuiltinScalar::Bool), head, step, u32(tail));
    address body = reserve_scalar_words(memory.streams, 128u64 + 20u64 * u64(words) + 44u64 * target_count, 0u64).body;
    StageWords emitted = custom_scan_write(write, slots.own, slots.identity, words, slots.fields, u32(target_count), slots.work, body);
    custom_finish(memory, emitted.words, target.next, emitted.next);
    return emitted.label;
}

u32 emit_custom_scan_pass(CustomCollective input, CollectiveBindings bindings, NumericDispatch dispatch,
    PageInputs page, u32 descriptor, CustomPass pass, CustomTree tree, CustomWorkspace slots,
    ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(host.layout.component)
    requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    bool counted_end = pass.counted && !pass.tail && !pass.publish_only;
    usize binding = counted_end ? input.counter_binding : bindings.summary;
    u32 word = counted_end ? input.counter_word : 0;
    SummaryRootMode mode = pass.publish_only ? SummaryRootMode::Publish
        : (counted_end ? SummaryRootMode::EmptyCountReset : SummaryRootMode::PublishReset);
    SummaryRootWords root = emit_custom_root(page, collective_descriptor(bindings, binding), word, mode, dispatch, pass.words, slots, memory);
    if (pass.publish_only) { return root.label; }
    CustomTree down_tree = tree;
    down_tree.down = 1;
    u32 label = emit_custom_tree(down_tree, slots.own, slots.work, memory, host);
    if (label == 0) { return 0; }
    if (pass.counted) {
        if (pass.tail) { return emit_custom_counted_tail(page, descriptor, dispatch.active, pass.words, slots, memory); }
        return emit_custom_finish_stage(input, bindings, dispatch, page, root.group, pass.value_words, slots, memory, host);
    }

    return emit_custom_scan_result(input, dispatch, page, descriptor, pass.tail, pass.value_words,
        pass.words, pass.target_count, slots, memory, host);
}

u32 emit_custom_collective(CustomCollective input, CollectiveSource source_slots,
    NumericDispatch dispatch, PageInputs page, ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(input.source_layout.component) requires nonzero(host.layout.component)
    requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary) {
    CollectiveBindings bindings = collective_bindings(memory.streams, source_slots, input.phase != CustomCollectivePhase::Reduce);
    u32 value_words = input.value_bytes / 4 + u32(input.value_bytes % 4 != 0);
    bool counted = input.phase == CustomCollectivePhase::Segmented;
    if (input.phase == CustomCollectivePhase::ScanAdd || (counted && input.pass == EntryPass::ScanAdd)) {
        return emit_custom_prefix_stage(input, bindings, dispatch, page, value_words, memory, host);
    }

    bool tail = input.pass == EntryPass::ScanTail || input.pass == EntryPass::ReductionTail;
    bool reduce = input.phase == CustomCollectivePhase::Reduce;
    bool publish_only = counted && input.pass == EntryPass::Main;
    u32 words = value_words + input.tags;
    u64 span = u64(words);
    u64 source_count = tail ? 0u64 : input.source_layout.count;
    u64 source_words = source_count * size_of<PhysicalField>() / 4u64;
    u64 target_count = reduce || (!tail && !publish_only) ? host.layout.count : 0u64;
    u64 target_words = target_count * size_of<CollectiveField>() / 4u64;
    u64 field_words = source_words > target_words ? source_words : target_words;
    u64 item_words = (source_count > u64(value_words) ? source_count : u64(value_words)) + u64(input.tags);
    let storage = allocate_collective_words(field_words + 7u64 * span + item_words);
    address fields = storage.value;
    address own = word_at(fields, field_words);
    address identity = word_at(own, span);
    address item = word_at(identity, span);
    address work = word_at(item, item_words);
    clear_workspace(own, 7u64 * span + item_words);
    CustomWorkspace slots = CustomWorkspace(fields, own, identity, item, work);

    PageInputs source = page;
    source.descriptor = collective_descriptor(bindings, bindings.source);
    u32 summary = tail ? collective_descriptor(bindings, bindings.prefix) : 0;
    CustomInput read = CustomInput(source, input.source_layout, input.source_word, summary, dispatch.active,
        dispatch.lane, dispatch.shared, dispatch.pointer, value_words, input.tags, input.head_word, u32(tail), dispatch.before);
    u32 label = emit_custom_input(read, own, identity, item, fields, memory, host);
    if (label == 0) { return 0; }
    u32 remaining = custom_group_remaining(dispatch, page.index, memory);
    CustomTree tree = CustomTree(dispatch.lane, dispatch.shared, dispatch.pointer, remaining, value_words, input.tags, 0);
    label = emit_custom_tree(tree, own, work, memory, host);
    if (label == 0) { return 0; }
    u32 descriptor = collective_descriptor(bindings, bindings.target);
    if (reduce) {
        return emit_custom_reduction_result(input, bindings, dispatch, page, descriptor, label,
            target_count, slots, memory, host);
    }
    CustomPass pass = CustomPass(counted, tail, publish_only, value_words, words, target_count);
    return emit_custom_scan_pass(input, bindings, dispatch, page, descriptor, pass, tree, slots, memory, host);
}

const u32 ENTRY_MAP=0;
const u32 ENTRY_REDUCE=1;
const u32 ENTRY_SCAN=2;
const u32 ENTRY_SEGMENTED=3;
const u32 ENTRY_COMPACT=4;
const u32 ENTRY_SORT=5;
const u32 ENTRY_CUSTOM_SCAN=6;
const u32 ENTRY_CUSTOM_SEGMENTED=7;
const u32 ENTRY_CUSTOM_REDUCE=8;

struct StageEntries {
    u32 tail; u32 finish; u32 dispatch; u32 scan_add;
    u32 finish_kernel; u32 original_main; usize sort_passes;
};

StageEntries stage_entries(u32 operation,u32 selected,u32 prefix,u32 root_add,usize keys) on cpu {
 u32 original_main=u32(operation!=ENTRY_CUSTOM_REDUCE &&
     operation!=ENTRY_CUSTOM_SCAN && operation!=ENTRY_CUSTOM_SEGMENTED);
 StageEntries entries=StageEntries(0,0,selected!=0 ? 2 : prefix,selected,0,original_main,0u64);
 if(operation==ENTRY_MAP) {
  if(selected!=0) {
   entries.tail=2;
   entries.finish=1;
  }
 }else if(operation==ENTRY_REDUCE || operation==ENTRY_CUSTOM_REDUCE) {
  entries.tail=1;
 }else if(operation==ENTRY_SORT) {
  entries.sort_passes=19u64+keys;
 }else {
  entries.tail=2;
  entries.scan_add=1;
  if(operation==ENTRY_COMPACT) {
   entries.finish=2;
  }else if(operation==ENTRY_SEGMENTED || operation==ENTRY_CUSTOM_SEGMENTED) {
   entries.finish=3;
   if(operation==ENTRY_CUSTOM_SEGMENTED){entries.finish_kernel=1;}
  }else if(root_add!=0) {
   entries.finish=4;
   if(operation==ENTRY_CUSTOM_SCAN){entries.finish_kernel=2;}
  }
 }
 return entries;
}

const u32 ENTRY_SUMMARY = 1;
const u32 ENTRY_RANKS = 2;
const u32 ENTRY_SHARED_FACTS = 4;

bool argument_pass(EntryPass pass) on cpu {
    return pass == EntryPass::DispatchArguments || pass == EntryPass::SelectionArguments;
}

bool rank_pass(EntryPass pass) on cpu {
    return pass == EntryPass::SortHistogram || pass == EntryPass::SortScatter;
}

extern "C" ShaderPass shader_pass(EntryPass kind, usize parameter, u32 word) on cpu {
    bool numeric = kind == EntryPass::Main || kind == EntryPass::ReductionTail || kind == EntryPass::ScanTail
        || kind == EntryPass::ScanAdd || kind == EntryPass::ScanRootAdd || kind == EntryPass::SegmentedSingleGroup;
    return ShaderPass(kind, u32(numeric), parameter, word, u32(argument_pass(kind)));
}

enum EntryOutput:u32 {
    Main=0; Tail=1; ScanAdd=2; Scatter=3; SegmentedFinish=4; RootAdd=5;
    Dispatch=6; Selector=7; Additional=8;
};

bool record_stage_shader(inout ShaderStageProduct product, StageEntrySink sink,
    StageEntryRequest request, EntryOutput output) on cpu requires nonzero(sink.emit) {
    StageShaderResult shader = sink.emit(sink.context, request);
    if (shader.emitted == 0) { return false; }

    product.shared_bytes = max(product.shared_bytes, shader.shared_bytes);
    if (output == EntryOutput::Main) { product.main = shader.words; }
    else if (output == EntryOutput::Tail) { product.tail = shader.words; }
    else if (output == EntryOutput::ScanAdd) { product.scan_add = shader.words; }
    else if (output == EntryOutput::Dispatch) { product.dispatch = shader.words; }
    else if (output == EntryOutput::Selector) { product.selector = shader.words; }
    else if (output == EntryOutput::Additional) {
        let row = unsafe_address(address_bits(product.additional) +
            product.additional_count * size_of<AdditionalStageShader>());
        unsafe_position<AdditionalStageShader>(row) = AdditionalStageShader(
            shader.words, u32((request.flags & ENTRY_RANKS) != 0));
        product.additional_count += 1u64;
    } else {
        product.finish = shader.words;
        product.finish_role = output == EntryOutput::Scatter ? StageFinish::Scatter :
            (output == EntryOutput::SegmentedFinish ? StageFinish::Segmented : StageFinish::RootAdd);
    }
    return true;
}

bool emit_stage_entry(inout ShaderStageProduct product, StageEntrySink sink, EntryPass pass,
    EntryOutput output, EntryKernel kernel, u32 flags, usize parameter, u32 word) on cpu
    requires nonzero(sink.emit) {
    let request = StageEntryRequest(shader_pass(pass, parameter, word), kernel, flags);
    return record_stage_shader(product, sink, request, output);
}

StageEntryRequest sort_stage_entry(usize index, ScanRoles roles, u32 shared) on cpu {
    EntryPass pass = EntryPass::SortGather;
    u32 flags = shared | ENTRY_SUMMARY;
    usize parameter = 0u64;
    if (index < 8u64) {
        pass = EntryPass::SortHistogram;
        parameter = index * 4u64;
    } else if (index < 16u64) {
        pass = EntryPass::SortScatter;
        parameter = (index - 8u64) * 4u64;
    } else if (index == 16u64) {
        pass = EntryPass::SortScan;
        if (roles.root == ScanShader::Terminal) { flags = shared; }
    } else if (index == 17u64) {
        pass = EntryPass::ScanTail;
        if (roles.tail == ScanShader::Terminal) { flags = shared; }
    } else if (index == 18u64) {
        pass = EntryPass::ScanAdd;
    } else if (index >= 20u64) {
        pass = EntryPass::SortKey;
        parameter = index - 20u64;
    }
    if (rank_pass(pass)) { flags |= ENTRY_RANKS; }
    return StageEntryRequest(shader_pass(pass, parameter, 0), EntryKernel::None, flags);
}

bool emit_planned_stage(inout ShaderStageProduct product, StageEntryInput input, StageEntries entries,
    ScanRoles roles, bool single_group, StageEntrySink sink) on cpu requires nonzero(sink.emit) {
    bool custom = entries.original_main == 0;
    u32 shared = custom ? 0 : ENTRY_SHARED_FACTS;
    u32 summary = shared | ENTRY_SUMMARY;
    bool sorting = entries.sort_passes != 0u64;
    bool selected = entries.dispatch == 2;
    usize index = 0u64;
    while (index < entries.sort_passes) {
        StageEntryRequest request = sort_stage_entry(index, roles, shared);
        if (!record_stage_shader(product, sink, request, EntryOutput::Additional)) { return false; }
        index += 1u64;
    }

    u32 main_flags = selected || sorting || roles.root != ScanShader::Terminal ? summary : shared;
    if (!emit_stage_entry(product, sink, EntryPass::Main, EntryOutput::Main,
        custom ? EntryKernel::PrepareMain : EntryKernel::None, main_flags, 0u64, 0)) { return false; }

    if (entries.tail != 0) {
        EntryPass pass = entries.tail == 1 ? EntryPass::ReductionTail : EntryPass::ScanTail;
        u32 flags = roles.tail != ScanShader::Terminal ? summary : shared;
        if (!emit_stage_entry(product, sink, pass, EntryOutput::Tail,
            custom ? EntryKernel::PrepareTail : EntryKernel::None, flags, 0u64, 0)) { return false; }
    }

    if (entries.scan_add != 0) {
        EntryKernel kernel = EntryKernel::None;
        if (custom) { kernel = entries.finish_kernel == 2 ? EntryKernel::PrepareAdd : EntryKernel::Temporary; }
        if (!emit_stage_entry(product, sink, EntryPass::ScanAdd, EntryOutput::ScanAdd, kernel, summary, 0u64, 0)) { return false; }
    }

    if (entries.finish != 0) {
        EntryKernel kernel = EntryKernel::None;
        EntryPass pass = EntryPass::ScanRootAdd;
        EntryOutput output = EntryOutput::RootAdd;
        if (entries.finish_kernel == 1) { kernel = EntryKernel::Main; }
        if (entries.finish_kernel == 2) { kernel = EntryKernel::Add; }
        if (entries.finish == 1) {
            pass = EntryPass::SelectionScatter;
            output = EntryOutput::Scatter;
        } else if (entries.finish == 2) {
            pass = EntryPass::CompactScatter;
            output = EntryOutput::Scatter;
        } else if (entries.finish == 3) {
            output = EntryOutput::SegmentedFinish;
            if (single_group && !emit_stage_entry(product, sink, EntryPass::SegmentedSingleGroup,
                EntryOutput::Additional, kernel, summary, 0u64, 0)) { return false; }
        }
        if (!emit_stage_entry(product, sink, pass, output, kernel, summary, 0u64, 0)) { return false; }
    }

    if (roles.root == ScanShader::Both) {
        EntryPass pass = sorting ? EntryPass::SortScan : (selected ? EntryPass::SelectionScan : EntryPass::Main);
        if (!emit_stage_entry(product, sink, pass, EntryOutput::Additional,
            custom ? EntryKernel::Main : EntryKernel::None, shared, 0u64, 0)) { return false; }
    }
    if (roles.tail == ScanShader::Both && !emit_stage_entry(product, sink, EntryPass::ScanTail, EntryOutput::Additional,
        custom ? EntryKernel::Tail : EntryKernel::None, shared, 0u64, 0)) { return false; }

    if (selected) {
        if (!emit_stage_entry(product, sink, EntryPass::SelectionArguments, EntryOutput::Dispatch,
            EntryKernel::None, summary, 0u64, 0)) { return false; }
        u32 flags = roles.root != ScanShader::Terminal ? summary : shared;
        return emit_stage_entry(product, sink, EntryPass::SelectionScan, EntryOutput::Selector, EntryKernel::None, flags, 0u64, 0);
    } else if (entries.dispatch == 1) {
        return emit_stage_entry(product, sink, EntryPass::DispatchArguments, EntryOutput::Dispatch,
            EntryKernel::None, summary, input.prefix_binding, input.prefix_word);
    }
    return true;
}

extern "C" void emit_stage_product(StageEntryInput input, StageEntrySink sink) on cpu
    requires nonzero(sink.emit) requires nonzero(sink.complete) requires nonzero(input.shape.width) {
    StageEntries entries = stage_entries(u32(input.shape.operation), input.shape.selected,
        input.prefix, input.root_add, input.keys);
    ScanRoles roles = scan_roles(input.shape);
    bool single_group = entries.finish == 3 &&
        (input.shape.fixed == 0 || input.shape.count <= input.workgroup_width);
    usize additional_count = entries.sort_passes + usize(single_group) +
        usize(roles.root == ScanShader::Both) + usize(roles.tail == ScanShader::Both);
    let additional = allocate_collective_words(additional_count * (size_of<AdditionalStageShader>() / 4u64));
    StageWordBuffer absent = StageWordBuffer(address(), 0u64, 0u64);
    ShaderStageProduct product = ShaderStageProduct(absent, absent, absent, absent, absent, absent,
        additional.value, 0u64, 0u64, StageFinish::Absent);
    bool complete = emit_planned_stage(product, input, entries, roles, single_group, sink);
    sink.complete(sink.context, address_of(product), u32(complete));
}

u32 shader_entry_descriptor(address streams, usize binding) on cpu {
    return block_register(unsafe_position<ShaderStreams>(streams).resources.data, binding);
}

PageInputs shader_entry_page(address streams, u32 page_bytes, u32 descriptor,
    u32 index, u32 word, u32 has_word) on cpu {
    u32 table = unsafe_position<ShaderStreams>(streams).resource_ids.table_pointer;
    return PageInputs(table, shader_physical_pointer(streams, BuiltinScalar::U64),
        descriptor, 0, 0, 0, index, word, has_word, 0, page_bytes);
}

DispatchPush shader_entry_push(address streams, u32 zero) on cpu {
    u32 pointer = unsafe_position<ShaderStreams>(streams).resource_ids.push_pointer;
    u32 block = unsafe_position<ShaderStreams>(streams).resource_ids.push;
    return DispatchPush(shader_scalar_id(streams, BuiltinScalar::U32), pointer, block, zero);
}

u32 shader_invocation_ids(address streams) on cpu {
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    u32 first = shader_ids(streams, 2);
    address body = shader_body_tail(streams, 9u64);
    u64 words = read_shader_index(ids.index_type, shader_scalar_id(streams, BuiltinScalar::U32),
        ids.global, first, first + 1, body);
    finish_shader_body(streams, words);
    return first;
}

u32 shader_entry_continuation(address streams, u32 descriptor, u32 bytes) on cpu {
    u32 id = shader_ids(streams, 1);
    declare_dispatch_continuation(shader_scalar_id(streams, BuiltinScalar::U64), id,
        descriptor, bytes, unsafe_position<ShaderStreams>(streams));
    return id;
}

DispatchLayout shader_entry_layout(address streams, ShaderBodyDomain domain) on cpu {
    u32 table = unsafe_position<ShaderStreams>(streams).resource_ids.table_pointer;
    u32 descriptor = shader_entry_descriptor(streams, domain.indirect);
    return DispatchLayout(table, shader_physical_pointer(streams, BuiltinScalar::U64),
        shader_physical_pointer(streams, BuiltinScalar::U32), descriptor,
        domain.width, domain.width_shift, domain.record_bytes);
}

u32 open_shader_dispatch(address streams, u32 invocation, u32 zero) on cpu {
    u32 bool_type = shader_scalar_id(streams, BuiltinScalar::Bool);
    u32 first = shader_ids(streams, 3);
    u32 end = first + 2;
    address head = shader_body_tail(streams, 14u64);
    ControlWords opened = open_index_selection(bool_type, first, invocation, zero, false, first + 1, end, head);
    finish_shader_body(streams, opened.words);
    return end;
}

void write_shader_dispatch(address streams, DispatchGrid grid, u32 count, u32 end) on cpu {
    u32 next = shader_next_id(streams);
    address body = shader_body_tail(streams, dispatch_grid_capacity(grid) + 4u64);
    DispatchValue emitted = encode_dispatch_grid(grid, count, next, body);
    StageCursor out = StageCursor(body, emitted.words, emitted.next);
    stage_close(out, end);
    finish_shader_body(streams, out.words);
    shader_ids(streams, out.next - next);
    unsafe_position<ShaderStreams>(streams).current_label = end;
}

u32 shader_dispatch_histogram(address streams, u32 id, u32 bytes, bool sort) on cpu {
    if (!sort) { return 0; }
    return shader_entry_continuation(streams, id, bytes);
}

PageInputs shader_dispatch_prefix(address streams, u32 zero, ShaderBodyDomain domain) on cpu {
    if (domain.has_prefix == 0) {
        return shader_entry_page(streams, domain.page_bytes, 0, zero, domain.prefix_word, domain.has_prefix);
    }
    u32 descriptor = shader_entry_descriptor(streams, domain.prefix_binding);
    return shader_entry_page(streams, domain.page_bytes, descriptor, zero, domain.prefix_word, domain.has_prefix);
}

bool shader_dispatch_levels(ShaderBodyDomain domain, bool collective) on cpu {
    return collective && (domain.has_fixed == 0 || domain.scan_count > domain.scan_width);
}

void shader_entry_arguments(address streams, ShaderBodyDomain domain, bool sort, bool collective,
    u32 invocation) on cpu {
    u32 histogram = shader_dispatch_histogram(streams, domain.continuation_id, domain.continuation_bytes, sort);
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    PageInputs prefix = shader_dispatch_prefix(streams, zero, domain);
    DispatchLayout layout = shader_entry_layout(streams, domain);
    DispatchPush push = shader_entry_push(streams, zero);

    u32 end = open_shader_dispatch(streams, invocation, zero);
    bool levels = shader_dispatch_levels(domain, collective);
    ScalarHost host = ScalarHost(address(), streams);
    DispatchArguments arguments = read_dispatch_arguments(prefix, push, domain.fixed,
        domain.has_fixed, domain.count_word, levels, host);
    DispatchGrid grid = prepare_dispatch_grid(layout, arguments.max_x, arguments.max_y, arguments.capacity,
        collective, 0, histogram, host);
    write_shader_dispatch(streams, grid, arguments.count, end);
}

PrefixIndexWords shader_entry_linear(address streams, u32 invocation) on cpu {
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    u32 one = shader_constant(streams, BuiltinScalar::U32, 1u64);
    u32 next = shader_next_id(streams);
    return encode_linear_index(shader_entry_push(streams, zero), shader_scalar_id(streams, BuiltinScalar::U64),
        shader_scalar_id(streams, BuiltinScalar::Bool), invocation, one, next, shader_body_tail(streams, 46u64));
}

PrefixIndexWords shader_entry_prefix(read ShaderBodyInput input, u32 gid, bool collective) on cpu {
    address streams = input.streams;
    u32 three = shader_constant(streams, BuiltinScalar::U32, 3u64);
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    u32 one = shader_constant(streams, BuiltinScalar::U32, 1u64);
    DispatchPush push = shader_entry_push(streams, zero);
    u32 next = shader_next_id(streams);
    PayloadRead count = dispatch_count_index(push, one, three, next, shader_body_tail(streams, 15u64));
    finish_shader_body(streams, count.words);
    shader_ids(streams, count.next - next);
    u32 descriptor = shader_entry_descriptor(streams, input.domain.indirect);
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, descriptor, count.value, 0, 1);
    ScalarHost host = ScalarHost(address(), streams);
    u32 count_pointer = locate_scalar(page, physical_shape(BuiltinScalar::U32), host).pointer;
    u32 width = collective ? shader_constant(streams, BuiltinScalar::U32, u64(input.domain.width)) : 0;
    u32 wide = shader_constant(streams, BuiltinScalar::U64, u64(input.domain.width));
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    PrefixIndexEmission index = PrefixIndexEmission(push.uint_type, shader_scalar_id(streams, BuiltinScalar::U64),
        shader_scalar_id(streams, BuiltinScalar::Bool), ids.index_type, gid, gid + 1, ids.num_groups, count_pointer,
        width, wide, zero, one, u32(collective), shader_next_id(streams));
    return encode_prefix_index(index, shader_body_tail(streams, collective ? 134u64 : 88u64));
}

ShaderInvocation shader_entry_invocation(read ShaderBodyInput input, u32 gid) on cpu {
    address streams = input.streams;
    bool prefixed = unsafe_position<ShaderStreams>(streams).resource_ids.num_groups != 0;
    bool collective = input.operation != ENTRY_MAP || (input.selection != 0 && input.pass != EntryPass::Main);
    PrefixIndexWords index = prefixed ? shader_entry_prefix(input, gid, collective) : shader_entry_linear(streams, gid + 1);
    finish_shader_body(streams, index.words);
    unsafe_position<ShaderStreams>(streams).next_id = index.next;
    unsafe_position<ShaderStreams>(streams).index = index.index;
    if (index.label != 0) { unsafe_position<ShaderStreams>(streams).current_label = index.label; }
    return ShaderInvocation(index.count, index.active, array<u32,2>(index.groups_x, index.groups_y),
        0, input.run, input.end, input.shared, input.shared_pointer);
}

u32 shader_workgroup_lane(read ShaderBodyInput input) on cpu {
    address streams = input.streams;
    u32 lane = shader_ids(streams, 1);
    address body = shader_body_tail(streams, 4u64);
    finish_shader_body(streams, plain_load(body, 0u64, shader_scalar_id(streams, BuiltinScalar::U32), lane, input.local_input));
    return lane;
}

void open_shader_invocation(address streams, ShaderInvocation invocation) on cpu {
    address body = shader_body_tail(streams, 9u64);
    finish_control_words(streams, open_selection(invocation.end, invocation.active, invocation.run, invocation.end, body));
}

void close_shader_invocation(address streams, ShaderInvocation invocation, u32 reaches) on cpu {
    address body = shader_body_tail(streams, 4u64);
    finish_control_words(streams, next_control_block(invocation.end, invocation.end, reaches, body));
}

void shader_selection_index(read ShaderBodyInput input) on cpu {
    address streams = input.streams;
    u32 descriptor = shader_entry_descriptor(streams, input.domain.selection_binding);
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, descriptor, unsafe_position<ShaderStreams>(streams).index, 0, 1);
    u32 pointer = locate_scalar(page, physical_shape(BuiltinScalar::U32), ScalarHost(address(), streams)).pointer;
    u32 value = shader_ids(streams, 1);
    address body = shader_body_tail(streams, 6u64);
    finish_shader_body(streams, aligned_load(body, 0u64, shader_scalar_id(streams, BuiltinScalar::U32), value, pointer, 4));
    unsafe_position<ShaderStreams>(streams).index = value;
}

void shader_entry_scatter(read ShaderBodyInput input, ShaderInvocation invocation) on cpu {
    address streams = input.streams;
    u32 first = shader_entry_continuation(streams, input.domain.continuation_id, input.domain.continuation_bytes);
    DispatchLayout layout = shader_entry_layout(streams, input.domain);
    u32 target = shader_entry_descriptor(streams, input.domain.selection_binding);
    u32 source = shader_entry_descriptor(streams, input.selection_source);
    PageInputs flag = shader_entry_page(streams, input.domain.page_bytes, source, unsafe_position<ShaderStreams>(streams).index, input.selection_word, 1);
    ScalarHost host = ScalarHost(address(), streams);
    PageAddress prepared = prepare_page(flag, shader_physical_pointer(streams, BuiltinScalar::U32), host);
    ScatterInput scatter = ScatterInput(prepared, invocation.count, invocation.active,
        shader_scalar_id(streams, BuiltinScalar::Bool), shader_entry_descriptor(streams, input.selection_target));
    u32 label = encode_index_scatter(scatter, target, layout, invocation.groups[0], invocation.groups[1], first, host);
    unsafe_position<ShaderStreams>(streams).current_label = label;
}

// These node tags identify the original Buffer and (word, scalar, order) IR rows.
const u32 TRANSFER_BUFFER = 20;
const u32 TRANSFER_SORT_KEY = 42;

Node transfer_row(Span rows, usize index, u32 kind) on cpu {
    return Node(unsafe_address(address_bits(rows.data) + index * rows.stride), kind);
}

RecordCopyPlan shader_record_copy(read ShaderBodyInput input, Host ir, usize source, usize target) on cpu
    requires nonzero(ir.inspect) {
    View layout = ir.inspect(transfer_row(input.buffers, source, TRANSFER_BUFFER));
    if (layout.a == 0u64) { return RecordCopyPlan::Empty(); }
    address streams = input.streams;
    BuiltinScalar scalar = layout.b == 1u64 ? BuiltinScalar::U8 :
        (layout.b == 2u64 ? BuiltinScalar::U16 : BuiltinScalar::U32);
    u32 bytes = physical_shape(scalar).bytes;
    u32 count = u32(layout.a) / bytes;
    u32 step = count > 1 ? shader_constant(streams, BuiltinScalar::U64, u64(bytes)) : 0;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, source), index, 0, 0);
    PageAddress from = prepare_page(page, shader_physical_pointer(streams, scalar), ScalarHost(address(), streams));
    return RecordCopyPlan::Copy(RecordCopy(from, shader_entry_descriptor(streams, target),
        shader_scalar_id(streams, scalar), bytes, count, step));
}

void finish_record_stage(address streams, StageWords emitted) on cpu {
    finish_shader_body(streams, emitted.words);
    unsafe_position<ShaderStreams>(streams).next_id = emitted.next;
    unsafe_position<ShaderStreams>(streams).current_label = emitted.label;
}

void shader_sort_key(read ShaderBodyInput input, Host ir, View sort, u32 active, bool first) on cpu
    requires nonzero(ir.inspect) {
    usize key_index = first ? sort.second.count - 1u64 : input.sort_parameter;
    View key = ir.inspect(transfer_row(sort.second, key_index, TRANSFER_SORT_KEY));
    address streams = input.streams;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    PageInputs target = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, sort.b), index, 0, 1);
    PageInputs source = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, sort.a), index, u32(key.a), 1);
    u32 label = sort_initialize(SortKeyInput(target, source, BuiltinScalar(key.tag), u32(key.d), u32(first), active),
        ScalarHost(address(), streams));
    unsafe_position<ShaderStreams>(streams).current_label = label;
}

void shader_sort_gather(read ShaderBodyInput input, Host ir, View sort, u32 active) on cpu
    requires nonzero(ir.inspect) {
    RecordCopyPlan layout = shader_record_copy(input, ir, sort.a, sort.b);
    address streams = input.streams;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    u32 descriptor = shader_entry_descriptor(streams, input.domain.selection_binding);
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, descriptor, index, 4, 1);
    PageAddress indices = prepare_page(page, shader_physical_pointer(streams, BuiltinScalar::U32), ScalarHost(address(), streams));
    // The active branch, index load, and complete physical record.
    address body = shader_body_tail(streams, 128u64 + record_copy_capacity(layout));
    finish_record_stage(streams, encode_sort_gather(indices, layout, active, body));
}

void shader_compact_scatter(read ShaderBodyInput input, Host ir, View compact, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) {
    address streams = input.streams;
    u32 count_word = shader_constant(streams, BuiltinScalar::U32, u64(unsafe_position<u32>(compact.second.data)));
    u32 counter = shader_entry_descriptor(streams, unsafe_position<usize>(compact.first.data));
    RecordCopyPlan layout = shader_record_copy(input, ir, compact.a, compact.b);
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    u32 source = shader_entry_descriptor(streams, compact.c);
    PageInputs flag = shader_entry_page(streams, input.domain.page_bytes, source, index, u32(compact.d), 1);
    PageAddress prepared = prepare_page(flag, shader_physical_pointer(streams, BuiltinScalar::U32), ScalarHost(address(), streams));
    ScatterInput scatter = ScatterInput(prepared, invocation.count, invocation.active,
        shader_scalar_id(streams, BuiltinScalar::Bool), shader_entry_descriptor(streams, input.domain.selection_binding));
    // The fixed scatter control, both stores, and the complete physical record.
    address body = shader_body_tail(streams, 554u64 + record_copy_capacity(layout));
    finish_record_stage(streams, encode_record_scatter(scatter, address_of(layout), counter, count_word, body));
}

void shader_entry_sort_rank(read ShaderBodyInput input, ShaderInvocation invocation, View sort, bool histogram) on cpu {
    address streams = input.streams;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, sort.a), index, 0, 0);
    PageAddress source = prepare_page(page, shader_physical_pointer(streams, BuiltinScalar::U32), ScalarHost(address(), streams));
    PageAddress totals = source;
    totals.descriptor = shader_entry_descriptor(streams, input.domain.selection_binding);
    PageAddress target = source;
    target.descriptor = shader_entry_descriptor(streams, sort.b);
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    u32 one = shader_constant(streams, BuiltinScalar::U32, 1u64);
    DispatchScalars scalars = DispatchScalars(shader_scalar_id(streams, BuiltinScalar::U32),
        shader_scalar_id(streams, BuiltinScalar::Bool), zero, one);
    u32 shift = shader_constant(streams, BuiltinScalar::U32, u64(u32(input.sort_parameter)));
    u32 width = shader_constant(streams, BuiltinScalar::U32, 64u64);
    u32 wave_width = shader_constant(streams, BuiltinScalar::U32, 32u64);
    u32 bins = shader_constant(streams, BuiltinScalar::U32, 16u64);
    u32 mask = shader_constant(streams, BuiltinScalar::U32, 15u64);
    array<u32,4> bits = array<u32,4>(one, shader_constant(streams, BuiltinScalar::U32, 2u64),
        shader_constant(streams, BuiltinScalar::U32, 4u64), shader_constant(streams, BuiltinScalar::U32, 8u64));
    u32 subgroup_scope = shader_constant(streams, BuiltinScalar::U32, 3u64);
    u32 workgroup_scope = bits[1];
    u32 semantics = shader_constant(streams, BuiltinScalar::U32, 0x108u64);
    u32 step = shader_constant(streams, BuiltinScalar::U64, 4u64);
    SortRankEmission rank = SortRankEmission(source, totals, target, scalars, u32(histogram), invocation.count,
        index, shader_label(streams), input.rank_inputs[0], input.rank_inputs[1], input.ballot_type,
        invocation.shared, invocation.shared_pointer, shift, width, wave_width, bins, mask, bits,
        subgroup_scope, workgroup_scope, semantics, step, shader_next_id(streams));
    StageWords emitted = encode_sort_rank(rank, shader_body_tail(streams, 1024u64));
    finish_shader_body(streams, emitted.words);
    unsafe_position<ShaderStreams>(streams).next_id = emitted.next;
    unsafe_position<ShaderStreams>(streams).current_label = emitted.label;
}

extern "C" CollectiveComponent count_component(address source, usize index) on cpu {
    return CollectiveComponent(BuiltinScalar::U32, 0);
}

struct ScanParameters {
    Span components;
    usize source;
    usize target;
    u32 source_word;
    u32 target_word;
    CollectiveOperation operation;
};

ScanParameters count_scan(usize source, usize target, u32 source_word) on cpu {
    return ScanParameters(Span(address(), 1u64, 0u64), source, target, source_word, 0, CollectiveOperation::Sum);
}

ScanParameters scan_parameters(View source, Host ir) on cpu requires nonzero(ir.inspect) {
    return ScanParameters(source.first, source.a, source.b, u32(source.c), u32(source.d),
        CollectiveOperation(ir.inspect(source.right).tag));
}

CollectiveBindings shader_scan_bindings(read ShaderBodyInput input, usize source, usize target) on cpu {
    u32 operation = input.operation;
    bool separate = operation == ENTRY_SCAN || operation == ENTRY_CUSTOM_SCAN ||
        operation == ENTRY_SEGMENTED || operation == ENTRY_CUSTOM_SEGMENTED;
    CollectiveSource slots = CollectiveSource(source, target, input.domain.selection_binding, input.scan_source);
    return collective_bindings(input.streams, slots, separate);
}

PageInputs shader_numeric_page(read ShaderBodyInput input, u32 descriptor) on cpu {
    address streams = input.streams;
    return shader_entry_page(streams, input.domain.page_bytes, descriptor,
        unsafe_position<ShaderStreams>(streams).index, 0, 0);
}

NumericDispatch shader_numeric_dispatch(address streams, ShaderInvocation invocation) on cpu {
    return NumericDispatch(invocation.local, invocation.shared, invocation.shared_pointer,
        invocation.active, invocation.count, shader_label(streams));
}

void commit_shader_tree(address streams, TreeExit result) on cpu {
    unsafe_position<ShaderStreams>(streams).next_id = result.next;
    unsafe_position<ShaderStreams>(streams).current_label = result.label;
}

void shader_numeric_scan(read ShaderBodyInput input, ShaderInvocation invocation, ScanParameters scan,
    cfn<CollectiveComponent,address,usize> component, u32 tail) on cpu requires nonzero(component) {
    ShaderInvocation indexed = invocation;
    indexed.local = shader_workgroup_lane(input);
    CollectiveLayout layout = CollectiveLayout(scan.components.data, scan.components.count, component);
    CollectiveBindings bindings = shader_scan_bindings(input, scan.source, scan.target);
    NumericDispatch dispatch = shader_numeric_dispatch(input.streams, indexed);
    NumericGroupInput group = NumericGroupInput(layout, scan.operation, scan.source_word, tail, dispatch);
    NumericScanOptions options = NumericScanOptions(scan.target_word, u32(input.operation == ENTRY_SCAN),
        u32(input.operation == ENTRY_COMPACT || input.selection != 0));
    TreeExit result = emit_numeric_scan(group, bindings, options, shader_numeric_page(input, 0),
        ScalarHost(address(), input.streams));
    commit_shader_tree(input.streams, result);
}

void shader_numeric_prefix(read ShaderBodyInput input, ScanParameters scan,
    cfn<CollectiveComponent,address,usize> component, u32 root, u32 segmented, u32 bytes) on cpu
    requires nonzero(component) {
    CollectiveLayout layout = CollectiveLayout(scan.components.data, scan.components.count, component);
    CollectiveBindings bindings = shader_scan_bindings(input, scan.source, scan.target);
    NumericPrefix prefix = NumericPrefix(layout, scan.operation, scan.target_word, bytes, root, segmented,
        shader_label(input.streams));
    TreeExit result = emit_numeric_prefix(prefix, bindings, shader_numeric_page(input, 0),
        ScalarHost(address(), input.streams));
    commit_shader_tree(input.streams, result);
}

void shader_segmented(read ShaderBodyInput input, View source, Host ir, ShaderInvocation invocation,
    cfn<CollectiveComponent,address,usize> component, bool counted) on cpu
    requires nonzero(ir.inspect) requires nonzero(component) {
    address streams = input.streams;
    CollectiveLayout fields = CollectiveLayout(source.first.data, source.first.count, component);
    SegmentLayout layout = SegmentLayout(fields, CollectiveOperation(ir.inspect(source.right).tag),
        u32(ir.inspect(source.left).a), u32(counted), u32(source.c), u32(source.d),
        unsafe_position<u32>(source.second.data), input.segment_count_word);
    CollectiveSource slots = CollectiveSource(source.a, source.b, input.domain.selection_binding, input.scan_source);
    SegmentDispatch dispatch = SegmentDispatch(invocation.local, invocation.shared, invocation.shared_pointer,
        invocation.active, invocation.count, invocation.run, invocation.end, shader_label(streams));
    TreeExit result = emit_segmented(input.pass, input.single_group, layout, slots, input.segment_counter,
        dispatch, shader_numeric_page(input, 0), ScalarHost(address(), streams));
    commit_shader_tree(streams, result);
}

void shader_numeric_reduce(read ShaderBodyInput input, ShaderInvocation invocation, Host ir,
    cfn<CollectiveComponent,address,usize> component) on cpu requires nonzero(ir.inspect) requires nonzero(component) {
    View reduction = ir.inspect(input.source_operation);
    CollectiveLayout layout = CollectiveLayout(reduction.first.data, reduction.first.count, component);
    NumericDispatch dispatch = shader_numeric_dispatch(input.streams, invocation);
    NumericGroupInput group = NumericGroupInput(layout, CollectiveOperation(ir.inspect(reduction.right).tag),
        u32(reduction.c), u32(input.pass == EntryPass::ReductionTail), dispatch);
    address streams = input.streams;
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    NumericOutput output = NumericOutput(reduction.b, u32(reduction.d), ids.push_pointer, ids.push);
    PageInputs page = shader_numeric_page(input, shader_entry_descriptor(streams, reduction.b));
    TreeExit result = emit_numeric_reduction(group, shader_entry_descriptor(streams, reduction.a),
        output, page, ScalarHost(address(), streams));
    commit_shader_tree(streams, result);
}

void body_scan(read ShaderBodyInput input, ShaderInvocation invocation, ScanParameters parameters,
    cfn<CollectiveComponent,address,usize> component, u32 local, u32 tail, u32 root) on cpu
    requires nonzero(component) {
    if (local != 0) {
        shader_numeric_scan(input, invocation, parameters, component, tail);
    } else {
        open_shader_invocation(input.streams, invocation);
        shader_numeric_prefix(input, parameters, component, root, 0, 0);
        close_shader_invocation(input.streams, invocation, 1);
    }
}

void shader_argument_entry(read ShaderBodyInput input, u32 gid, bool collective) on cpu {
    shader_entry_arguments(input.streams, input.domain, input.operation == ENTRY_SORT, collective, gid + 1);
}

void shader_selected_entry(read ShaderBodyInput input, ShaderInvocation invocation) on cpu {
    if (input.pass == EntryPass::SelectionScatter) {
        shader_entry_scatter(input, invocation);
    } else {
        ScanParameters parameters = count_scan(input.selection_source, input.selection_target, input.selection_word);
        body_scan(input, invocation, parameters, c_function(count_component), input.scan_local, u32(input.pass == EntryPass::ScanTail), 0);
    }
}

void shader_sort_entry(read ShaderBodyInput input, Host ir, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) {
    EntryPass pass = input.pass;
    if (pass == EntryPass::Main || pass == EntryPass::SortKey) {
        shader_sort_key(input, ir, ir.inspect(input.source_operation), invocation.active, pass == EntryPass::Main);
    } else if (pass == EntryPass::SortGather) {
        shader_sort_gather(input, ir, ir.inspect(input.source_operation), invocation.active);
    } else if (pass == EntryPass::SortHistogram || pass == EntryPass::SortScatter) {
        shader_entry_sort_rank(input, invocation, ir.inspect(input.source_operation), pass == EntryPass::SortHistogram);
    } else if (pass == EntryPass::SortScan || pass == EntryPass::ScanTail || pass == EntryPass::ScanAdd) {
        View source = ir.inspect(input.source_operation);
        u32 local = u32(pass != EntryPass::ScanAdd);
        body_scan(input, invocation, count_scan(source.a, source.b, 0), c_function(count_component), local, local, 0);
    } else {
        reject_shader(input.streams, ShaderFailure::SortPass);
    }
}

void shader_custom_body(read ShaderBodyInput input, Host ir, ShaderBodySource sources, ShaderInvocation invocation,
    CustomCollectivePhase phase) on cpu
    requires nonzero(ir.inspect) requires nonzero(sources.component)
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary) {
    CustomKernel kernel = unsafe_position<CustomKernel>(input.custom_kernel);
    View source = ir.inspect(input.source_operation);
    View value = ir.inspect(source.left);
    bool counted = phase == CustomCollectivePhase::Segmented;
    bool has_head = source.second.count != 0u64;
    u32 head_word = has_head ? unsafe_position<u32>(source.second.data) : 0;
    address streams = input.streams;
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    CollectiveLayout fields = CollectiveLayout(kernel.source_fields.data, kernel.source_fields.count, sources.component);
    CustomCollective collective = CustomCollective(fields, u32(value.b), input.pass, phase,
        u32(has_head) + u32(counted), input.single_group, kernel.source_word, kernel.target_word,
        head_word, u32(source.d), source.c, ids.push_pointer, ids.push);
    CollectiveSource slots = CollectiveSource(source.a, source.b, input.domain.selection_binding, input.scan_source);
    usize register_count = sources.block.values.count;
    usize definition_words = register_count / 4u64 + u64(register_count % 4u64 != 0u64);
    let definitions = allocate_collective_words(definition_words);
    address mask = definitions.value;
    clear_workspace(mask, definition_words);
    reduction_prefix_definitions(input.code.parts[0], ir, mask);
    CustomCollectiveHost host = CustomCollectiveHost(sources.block, mask,
        register_count - kernel.combine_registers, register_count,
        CollectiveLayout(kernel.value_fields.data, kernel.value_fields.count, sources.component),
        input.code.parts[1], input.code.parts[2], input.code.parts[3],
        kernel.initial, kernel.source, kernel.projected, kernel.left, kernel.right, kernel.result);
    NumericDispatch dispatch = shader_numeric_dispatch(streams, invocation);
    u32 label = emit_custom_collective(collective, slots, dispatch, shader_numeric_page(input, 0),
        ScalarHost(address(), streams), host);
    if (label != 0) { unsafe_position<ShaderStreams>(streams).current_label = label; }
}

void shader_reduction_entry(read ShaderBodyInput input, Host ir, ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) requires nonzero(sources.component)
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary) {
    ShaderInvocation indexed = invocation;
    if (input.operation == ENTRY_CUSTOM_SEGMENTED) {
        if (input.scan_local != 0) { indexed.local = shader_workgroup_lane(input); }
        shader_custom_body(input, ir, sources, indexed, CustomCollectivePhase::Segmented);
    } else if (input.operation == ENTRY_SEGMENTED) {
        if (input.pass != EntryPass::ScanAdd && input.scan_local != 0) {
            indexed.local = shader_workgroup_lane(input);
        }
        shader_segmented(input, ir.inspect(input.source_operation), ir, indexed, sources.component, true);
    } else {
        indexed.local = shader_workgroup_lane(input);
        if (input.operation == ENTRY_CUSTOM_REDUCE) {
            shader_custom_body(input, ir, sources, indexed, CustomCollectivePhase::Reduce);
        } else {
            shader_numeric_reduce(input, indexed, ir, sources.component);
        }
    }
}

void shader_compact_entry(read ShaderBodyInput input, Host ir, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) {
    if (input.pass == EntryPass::CompactScatter) {
        shader_compact_scatter(input, ir, ir.inspect(input.source_operation), invocation);
    } else {
        View source = ir.inspect(input.source_operation);
        body_scan(input, invocation, count_scan(source.c, source.b, u32(source.d)),
            c_function(count_component), input.scan_local, u32(input.pass == EntryPass::ScanTail), 0);
    }
}

void shader_scan_entry(read ShaderBodyInput input, Host ir, ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) requires nonzero(sources.component)
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary) {
    EntryPass pass = input.pass;
    u32 tail = u32(pass == EntryPass::ScanTail);
    u32 root = u32(pass == EntryPass::ScanRootAdd);
    if (input.operation == ENTRY_CUSTOM_SCAN) {
        if (input.scan_local != 0) {
            ShaderInvocation indexed = invocation;
            indexed.local = shader_workgroup_lane(input);
            shader_custom_body(input, ir, sources, indexed, CustomCollectivePhase::Scan);
        } else {
            shader_custom_body(input, ir, sources, invocation, CustomCollectivePhase::ScanAdd);
        }
        return;
    }
    View source = ir.inspect(input.source_operation);
    if (source.second.count == 0u64) {
        body_scan(input, invocation, scan_parameters(source, ir), sources.component, input.scan_local, tail, root);
    } else if (input.scan_local != 0) {
        ShaderInvocation indexed = invocation;
        indexed.local = shader_workgroup_lane(input);
        shader_segmented(input, source, ir, indexed, sources.component, false);
    } else if (pass == EntryPass::ScanAdd) {
        shader_segmented(input, source, ir, invocation, sources.component, false);
    } else if (pass == EntryPass::ScanRootAdd) {
        open_shader_invocation(input.streams, invocation);
        shader_numeric_prefix(input, scan_parameters(source, ir), sources.component, 1, 1, u32(ir.inspect(source.left).a));
        close_shader_invocation(input.streams, invocation, 1);
    } else {
        reject_shader(input.streams, ShaderFailure::SegmentedPass);
    }
}

void shader_map_entry(read ShaderBodyInput input, ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) {
    address streams = input.streams;
    StructuredHost control = StructuredHost(streams);
    if (input.tile_scope != 0) {
        u32 index = unsafe_position<ShaderStreams>(streams).index;
        PageInputs page = shader_entry_page(streams, input.domain.page_bytes, 0, index, 0, 1);
        address descriptors = unsafe_position<ShaderStreams>(streams).resources.data;
        TileStorage tile = sources.block.tile;
        TileInputLayout layout = TileInputLayout(page, descriptors, tile.planes, invocation.count,
            invocation.active, tile.width, shader_label(streams));
        emit_tile_input(layout, TileInputSource(tile.placed, input.tile_fragments), ScalarHost(address(), streams));
    }
    Span phases = sources.phases.load(sources.phases.context);
    if (phases.count != 0u64) {
        emit_tile_phases(invocation.active, control, TilePhaseHost(phases, sources.phases.phase), sources.block);
        return;
    }
    open_shader_invocation(streams, invocation);
    if (input.selection != 0) { shader_selection_index(input); }
    BlockFlow flow = emit_instruction_block(input.code.parts[0], control, sources.block);
    if (flow != BlockFlow::Error) {
        close_shader_invocation(streams, invocation, u32(flow == BlockFlow::Next));
    }
}

enum ShaderBodyKind:u32 {
    Arguments=0; Selection=1; Sort=2; Scan=3; Reduction=4; Compact=5; Map=6;
};

ShaderBodyKind shader_body_kind(EntryPass pass, u32 selection, u32 operation) on cpu {
    if (pass == EntryPass::DispatchArguments || pass == EntryPass::SelectionArguments) {
        return ShaderBodyKind::Arguments;
    }
    if (selection != 0 && pass != EntryPass::Main) { return ShaderBodyKind::Selection; }
    if (operation == ENTRY_SORT) { return ShaderBodyKind::Sort; }
    if (operation == ENTRY_SCAN || operation == ENTRY_CUSTOM_SCAN) { return ShaderBodyKind::Scan; }
    if (operation == ENTRY_REDUCE || operation == ENTRY_CUSTOM_REDUCE ||
        operation == ENTRY_SEGMENTED || operation == ENTRY_CUSTOM_SEGMENTED) {
        return ShaderBodyKind::Reduction;
    }
    if (operation == ENTRY_COMPACT) { return ShaderBodyKind::Compact; }
    return ShaderBodyKind::Map;
}

void emit_shader_invariants(Span invariants, address streams, BlockHost block) on cpu
    requires nonzero(block.ir.inspect) requires nonzero(block.textures.declaration)
    requires nonzero(block.values.scalar) requires nonzero(block.values.binary) {
    emit_instruction_block(invariants, StructuredHost(streams), block);
}

struct ShaderBodyPlan { ShaderBodyKind kind; bool argument_records; };

ShaderBodyPlan plan_shader_body(EntryPass pass, u32 selection, u32 operation) on cpu {
    ShaderBodyKind kind = shader_body_kind(pass, selection, operation);
    bool argument_records = kind == ShaderBodyKind::Arguments && (operation != ENTRY_MAP || selection != 0);
    return ShaderBodyPlan(kind, argument_records);
}

void emit_shader_operation(ShaderBodyKind kind, ShaderBodyInput input,
    ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) requires nonzero(sources.component) {
    if (kind == ShaderBodyKind::Sort) {
        shader_sort_entry(input, sources.block.ir, invocation);
    } else if (kind == ShaderBodyKind::Scan) {
        shader_scan_entry(input, sources.block.ir, sources, invocation);
    } else if (kind == ShaderBodyKind::Selection) {
        shader_selected_entry(input, invocation);
    } else if (kind == ShaderBodyKind::Reduction) {
        shader_reduction_entry(input, sources.block.ir, sources, invocation);
    } else if (kind == ShaderBodyKind::Compact) {
        shader_compact_entry(input, sources.block.ir, invocation);
    } else {
        shader_map_entry(input, sources, invocation);
    }
}

void emit_shader_invoked_body(ShaderBodyKind kind, ShaderBodyInput input,
    ShaderBodySource sources, u32 gid) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) requires nonzero(sources.component) {
    ShaderInvocation invocation = shader_entry_invocation(input, gid);
    if (address_bits(input.custom_kernel) != 0u64) {
        emit_shader_invariants(input.code.parts[0], input.streams, sources.block);
    }
    if (unsafe_position<ShaderStreams>(input.streams).rejection != ShaderFailure::None) { return; }
    emit_shader_operation(kind, input, sources, invocation);
}

void emit_shader_body(ShaderBodyPlan plan, ShaderBodyInput input, ShaderBodySource sources) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) requires nonzero(sources.component) {
    u32 gid = shader_invocation_ids(input.streams);
    if (plan.kind == ShaderBodyKind::Arguments) {
        shader_argument_entry(input, gid, plan.argument_records);
    } else {
        emit_shader_invoked_body(plan.kind, input, sources, gid);
    }
}

WorkgroupLayout workgroup_layout(
    u32 operation, EntryPass pass, u32 selected, u32 summary_words, u32 scan_width
) on cpu {
    bool main = pass == EntryPass::Main;
    bool tail = pass == EntryPass::ScanTail;
    bool scan = ((operation == ENTRY_SCAN || operation == ENTRY_CUSTOM_SCAN || operation == ENTRY_COMPACT) && (main || tail))
        || (selected != 0 && (pass == EntryPass::SelectionScan || tail))
        || (operation == ENTRY_SORT && (pass == EntryPass::SortScan || tail))
        || ((operation == ENTRY_SEGMENTED || operation == ENTRY_CUSTOM_SEGMENTED)
            && (main || tail || pass == EntryPass::ScanRootAdd || pass == EntryPass::SegmentedSingleGroup));
    bool local_index = scan || ((operation == ENTRY_REDUCE || operation == ENTRY_CUSTOM_REDUCE)
        && (main || pass == EntryPass::ReductionTail));
    bool ranks = rank_pass(pass);
    u32 words = ranks ? 32 : (local_index ? scan_width * summary_words : 0);
    return WorkgroupLayout(u32(scan), u32(local_index), u32(ranks), words);
}

extern "C" ShaderModulePlan plan_shader_module(ShaderModuleRequest input,read ShaderCodeRequirements code) on cpu {
    let layout=workgroup_layout(input.operation,input.pass,input.selected,input.summary_words,input.scan_width);
    let main=input.pass==EntryPass::Main;
    let ranks=layout.ranks!=0;
    let subgroups=code.subgroups;
    let caps=subgroups.capabilities;
    let preserve=input.numeric!=0 ? code.float_preserve : 0;
    let preserve32=(preserve & (1 << u32(BuiltinScalar::F32)))!=0;
    let preserve64=(preserve & (1 << u32(BuiltinScalar::F64)))!=0;
    let features=Features(
        u32(code.atomic64!=0),input.float64,input.integer8,input.integer16,u32(preserve32),u32(preserve64),
        u32((main && caps.basic!=0) || ranks),u32(main && caps.vote!=0),u32(main && caps.arithmetic!=0),
        u32((main && caps.ballot!=0) || ranks),u32(main && caps.shuffle!=0),u32(main && caps.shuffle_relative!=0),
        input.acceleration,input.position_fetch,input.descriptor_indexing,main ? subgroups.maximal_reconvergence : 0);
    let builtins=(1 << u32(SubgroupOperation::Lane)) | (1 << u32(SubgroupOperation::Size)) | (1 << u32(SubgroupOperation::Id));
    return ShaderModulePlan(layout,features,main ? subgroups.builtins & builtins : 0);
}

u32 define_scalar_input(inout ResourceCursor out, u32 type_id, u32 builtin) on cpu {
    u32 pointer = define_pointer(out, StorageClass::Input, type_id);
    return define_annotated(out, VariableAnnotation::BuiltIn, pointer, builtin);
}

SharedArray define_shared(inout ResourceCursor out, inout ShaderConstantPool constants, u32 word_type, u32 element, u32 words)
    on cpu {
    u32 length = define_word(out, constants, word_type, words);
    u32 array = define_type(out, TypeShape::Array, element, length);
    u32 array_pointer = define_pointer(out, StorageClass::Workgroup, array);
    u32 variable = definition_id(out);
    variable_declaration(StorageClass::Workgroup, array_pointer, variable, word_at(out.definitions, out.words));
    out.words += 4u64;
    u32 pointer = define_pointer(out, StorageClass::Workgroup, element);
    return SharedArray(variable, pointer);
}

u32 define_workgroup_input(inout ResourceCursor out, u32 word_type, u32 builtin, bool present) on cpu {
    if (!present) { return 0; }
    return define_scalar_input(out, word_type, builtin);
}

array<u32,2> define_rank_inputs(inout ResourceCursor out, u32 word_type, bool present) on cpu {
    if (!present) { return array<u32,2>(0, 0); }
    u32 pointer = define_pointer(out, StorageClass::Input, word_type);
    u32 id = define_annotated(out, VariableAnnotation::BuiltIn, pointer, 40);
    u32 lane = define_annotated(out, VariableAnnotation::BuiltIn, pointer, 41);
    return array<u32,2>(id, lane);
}

struct WorkgroupBuiltins {
    u32 local;
    u32 rank_id;
    u32 rank_lane;
    u32 ballot;
    u32 lane;
    u32 size;
    u32 id;
};

WorkgroupBuiltins workgroup_builtins(inout ResourceCursor out, u32 word_type, WorkgroupDeclaration input) on cpu {
    u32 local = define_workgroup_input(out, word_type, 29, input.layout.local_index != 0);
    array<u32,2> ranks = define_rank_inputs(out, word_type, input.layout.ranks != 0);
    u32 ballot = input.ballot != 0 ? define_type(out, TypeShape::Vector, word_type, 4) : 0;
    u32 lane = define_workgroup_input(out, word_type, 41, (input.subgroup_mask & 1) != 0);
    u32 size = define_workgroup_input(out, word_type, 36, (input.subgroup_mask & 2) != 0);
    u32 id = define_workgroup_input(out, word_type, 40, (input.subgroup_mask & 4) != 0);
    return WorkgroupBuiltins(local, ranks[0], ranks[1], ballot, lane, size, id);
}

SharedArray define_workgroup_array(inout ResourceCursor out, inout ShaderConstantPool constants,
    u32 word_type, u32 element, u32 words, bool present) on cpu {
    if (!present) { return SharedArray(0, 0); }
    return define_shared(out, constants, word_type, element, words);
}

extern "C" u32 workgroup_declarations(WorkgroupDeclaration input, inout ShaderStreams streams,
    address output) on cpu {
    address types = address_of(streams.scalar_types.types[0]);
    u32 word_type = scalar_id(types, BuiltinScalar::U32);
    u32 wide_type = scalar_id(types, BuiltinScalar::U64);
    u64 tile_words = input.narrow_cells * u64(input.width);
    u64 narrow_words = tile_words + input.scratch_words;
    u64 wide_words = input.wide_cells * u64(input.width);
    if (narrow_words > 4294967295u64 || wide_words > 4294967295u64) { return 0; }

    address tail = shader_stream_tail(streams.definitions, 108u64);
    address decorations = shader_stream_tail(streams.decorations, 24u64);
    ResourceCursor out = ResourceCursor(tail, decorations, 0u64, 0u64, streams.next_id);
    WorkgroupBuiltins builtins = workgroup_builtins(out, word_type, input);
    bool has_reduction = input.layout.local_index != 0 || input.layout.ranks != 0;
    SharedArray reduction = define_workgroup_array(out, streams.constants, word_type, word_type,
        input.layout.words, has_reduction);
    SharedArray tile = define_workgroup_array(out, streams.constants, word_type, word_type,
        u32(narrow_words), narrow_words != 0u64);
    SharedArray tile_wide = define_workgroup_array(out, streams.constants, word_type, wide_type,
        u32(wide_words), wide_words != 0u64);
    u64 bytes = narrow_words * 4u64 + wide_words * 8u64 + (has_reduction ? u64(input.layout.words) * 4u64 : 0u64);
    streams.definitions.used += out.words;
    streams.decorations.used += out.annotations;
    streams.next_id = out.next;
    unsafe_position<WorkgroupVariables>(output) = WorkgroupVariables(bytes, builtins.local,
        builtins.rank_id, builtins.rank_lane, builtins.ballot, builtins.lane, builtins.size, builtins.id,
        u32(tile_words), reduction, tile, tile_wide);
    return 1;
}

extern "C" KernelPreparation custom_kernel_preparation(EntryPass pass, u32 segmented) on cpu {
    if (argument_pass(pass)) { return KernelPreparation::Original; }
    bool root = pass == EntryPass::ScanRootAdd || pass == EntryPass::SegmentedSingleGroup;
    if (pass == EntryPass::Main || (root && segmented != 0)) { return KernelPreparation::ProjectIdentity; }
    if (pass == EntryPass::ScanAdd || root) { return KernelPreparation::Combine; }
    return KernelPreparation::Identity;
}

ShaderStreams begin_shader_emission() on cpu {
    ShaderWordStream empty = ShaderWordStream(address(), 0u64, 0u64);
    TextureObjectType sampled = TextureObjectType(0, 0);
    ShaderResourceIds ids = ShaderResourceIds(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, sampled, sampled, 0, 0, 0);
    array<u32,SHADER_SCALAR_COUNT> types = array<u32,SHADER_SCALAR_COUNT>(0);
    return ShaderStreams(empty, empty, empty, ShaderLocals(address(), address(), 0u64), 1, 0,
        ShaderResourceTable(address(), 0u64, 0u64, 0u64), ids, array<u32,2>(0), 0,
        ShaderScalarTypes(types, types), ShaderConstantPool(address(), 0u64, 0u64),
        ShaderTileState(EmitStorage(address(), 0u64), 0, 0), ShaderFailure::None, 0);
}

ShaderBodyDomain shader_assembly_domain(read ShaderAssemblyInput input, EntryPass pass, bool arguments, u32 scan_width) on cpu
    requires nonzero(scan_width) {
    ShaderDomainSource domain = input.domain;
    ShaderCount prefix = ShaderCount(0u64, 0, 0);
    if (pass == EntryPass::DispatchArguments) {
        prefix = ShaderCount(input.pass.parameter, input.pass.word, 1);
    } else if (pass == EntryPass::SelectionArguments) {
        prefix = domain.prefix;
    }
    u32 fixed = arguments ? domain.fixed_capacity : 0;
    u32 count = fixed != 0 ? domain.capacity : 0;
    u32 scan_count = fixed != 0 && input.module_request.operation == ENTRY_SORT ? histogram_count(count, scan_width) : count;
    ShaderPageShape paging = input.paging;
    return ShaderBodyDomain(domain.indirect, input.buffers.count, prefix.binding, prefix.word, prefix.present,
        count, fixed, scan_count, 2 + u32(domain.domain), input.tile.width, scan_width, paging.scan_width_shift,
        paging.record_bytes, paging.page_bytes, paging.continuation_id, paging.continuation_bytes);
}

struct ShaderStageDeclarations {
    ShaderModulePlan plan;
    WorkgroupVariables groups;
    u32 ext;
    u32 main;
};

ShaderStageDeclarations declare_shader_stage(read ShaderAssemblyInput input, read ShaderCodeRequirements code,
    TextureSampling textures, address streams) on cpu requires nonzero(textures.declaration) {
    ShaderModuleRequest request = input.module_request;
    ShaderModulePlan plan = plan_shader_module(request, code);
    ShaderPass entry = input.pass;
    bool single_group = entry.kind == EntryPass::SegmentedSingleGroup;
    bool arguments = entry.arguments != 0;
    u32 ext = shader_ids(streams, 1);
    u32 empty_type = shader_scalars(request.float64, request.integer8, request.integer16, unsafe_position<ShaderStreams>(streams));
    ShaderDomainSource domain = input.domain;
    usize buffers = input.buffers.count;
    ShaderResourceInput resources = ShaderResourceInput(buffers, buffers + domain.auxiliary, domain.indirect,
        input.textures, input.accelerations, input.uniform_bytes, input.publishes_summary, u32(single_group),
        u32(arguments), u32(domain.prefix.present != 0 || domain.selection.present != 0));
    ShaderTileLayout tile = input.tile;
    bool main_pass = entry.kind == EntryPass::Main;
    WorkgroupDeclaration layout = WorkgroupDeclaration(plan.workgroup, plan.subgroup_mask, plan.features.subgroup_ballot,
        tile.width, main_pass ? tile.narrow_cells : 0u64, main_pass ? tile.wide_cells : 0u64,
        main_pass ? tile.scratch_words : 0u64);
    SharedArray absent = SharedArray(0, 0);
    WorkgroupVariables groups = WorkgroupVariables(0u64, 0, 0, 0, 0, 0, 0, 0, 0, absent, absent, absent);
    if (!shader_resources(resources, ShaderResourceHost(textures.bindings, textures.declaration),
        unsafe_position<ShaderStreams>(streams))) {
        reject_shader(streams, ShaderFailure::StorageImageFormat);
        return ShaderStageDeclarations(plan, groups, ext, 0);
    }
    if (workgroup_declarations(layout, unsafe_position<ShaderStreams>(streams), address_of(groups)) == 0) {
        reject_shader(streams, ShaderFailure::SharedLength);
        return ShaderStageDeclarations(plan, groups, ext, 0);
    }
    u32 signature = declare_shader_type(streams, TypeShape::Function, empty_type, 0);
    u32 main = shader_ids(streams, 4);
    finish_control_words(streams, begin_shader_body(empty_type, main, signature, main + 1, shader_body_tail(streams, 7u64)));
    return ShaderStageDeclarations(plan, groups, ext, main);
}

void declare_shader_registers(ShaderStorageSource storage, FunctionStorageHost locals,
    address streams, address ids, usize count, bool arguments) on cpu
    requires nonzero(locals.ir.inspect) requires nonzero(locals.local_type) requires nonzero(locals.next_local) {
    if (arguments) { return; }
    u32 first = shader_ids(streams, u32(count));
    usize reg = 0u64;
    while (reg < count) {
        put(ids, reg, first + u32(reg));
        reg += 1u64;
    }
    u32 ray_pointer = unsafe_position<ShaderStreams>(streams).resource_ids.ray_pointer;
    function_storage(FunctionStorageInput(storage.code, storage.local_slots, storage.rays.count, ray_pointer),
        locals, unsafe_position<ShaderStreams>(streams));
}

void emit_declared_shader_stage(read ShaderAssemblyInput input, ShaderAssemblySource source,
    read ShaderStageDeclarations declared, ShaderBodyPlan body_plan, EntryPass pass, address streams, u32 scan_width) on cpu
    requires nonzero(scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) {
    ShaderPass entry = input.pass;
    bool arguments = entry.arguments != 0;
    bool single_group = entry.kind == EntryPass::SegmentedSingleGroup;
    ShaderDomainSource domain = input.domain;
    ShaderTileLayout tile = input.tile;
    TextureSampling textures = source.textures;
    WorkgroupVariables groups = declared.groups;
    u32 ext = declared.ext;
    u32 main = declared.main;
    ShaderStorageSource storage = input.storage;
    usize count = arguments ? 0u64 : storage.register_types.count;
    let registers = allocate_collective_words(count);
    address ids = registers.value;
    declare_shader_registers(storage, source.locals, streams, ids, count, arguments);
    PageInputs paging = shader_entry_page(streams, input.paging.page_bytes, 0, 0, 0, 0);
    BlockValues values = BlockValues(ids, count, ScalarHost(storage.register_types.data, streams),
        source.scalar, source.binary, ext);
    TilePlanes planes = TilePlanes(groups.tile.variable, groups.tile.pointer, groups.tile_wide.variable, groups.tile_wide.pointer);
    TileStorage placed = TileStorage(storage.placed, storage.tiles, planes, tile.width, groups.tile_words);
    BlockHost block = BlockHost(source.locals.ir, values, paging, placed,
        BlockSubgroup(groups.lane, groups.size, groups.id, groups.ballot), textures, storage.rays);
    array<u32,2> ranks = array<u32,2>(groups.rank_id, groups.rank_lane);
    ShaderBodyInput body = ShaderBodyInput(input.module_request.operation, pass, domain.selection.present, declared.plan.workgroup.scan, tile.present,
        storage.fragments, input.operation, storage.code, input.custom_kernel, input.buffers, domain.scan_source,
        domain.segment_counter, domain.segment_count_word, u32(single_group), domain.selection.binding, domain.selection_target,
        domain.selection.word, streams, shader_assembly_domain(input, pass, arguments, scan_width), groups.local,
        main + 2, main + 3, groups.reduction.variable, groups.reduction.pointer, ranks, groups.ballot, entry.parameter);
    emit_shader_body(body_plan, body, ShaderBodySource(block, source.phases, source.component));
}

ShaderAssemblyResult finish_shader_stage(read ShaderStageDeclarations declared, u32 width,
    bool argument_records, address streams, ShaderOutput output) on cpu requires nonzero(output.reserve) {
    ShaderFailure failure = unsafe_position<ShaderStreams>(streams).rejection;
    if (failure != ShaderFailure::None) { return ShaderAssemblyResult(failure, 0u64, 0u64); }
    WorkgroupVariables groups = declared.groups;
    array<u32,2> ranks = array<u32,2>(groups.rank_id, groups.rank_lane);
    finish_control_words(streams, end_shader_body(shader_body_tail(streams, 2u64)));
    ShaderEntryIds interfaces = ShaderEntryIds(array<u32,2>(groups.reduction.variable, groups.local), ranks,
        array<u32,3>(groups.lane, groups.size, groups.id), array<u32,2>(groups.tile.variable, groups.tile_wide.variable));
    Envelope envelope = Envelope(shader_next_id(streams), declared.ext, declared.main, width, u32(argument_records), declared.plan.features);
    u64 capacity = shader_module_capacity(envelope, unsafe_position<ShaderStreams>(streams));
    address words = output.reserve(output.context, capacity);
    u64 written = assemble_shader(envelope, interfaces, unsafe_position<ShaderStreams>(streams), words);
    return ShaderAssemblyResult(ShaderFailure::None, written, groups.shared_bytes);
}

ShaderAssemblyResult generate_shader_stage(read ShaderAssemblyInput input, read ShaderCodeRequirements code,
    ShaderAssemblySource source, ShaderOutput output, address streams, u32 scan_width) on cpu
    requires nonzero(scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve) {
    ShaderStageDeclarations declared = declare_shader_stage(input, code, source.textures, streams);
    EntryPass pass = input.pass.kind == EntryPass::SegmentedSingleGroup ? EntryPass::ScanRootAdd : input.pass.kind;
    ShaderBodyPlan plan = plan_shader_body(pass, input.domain.selection.present, input.module_request.operation);
    if (unsafe_position<ShaderStreams>(streams).rejection == ShaderFailure::None) {
        emit_declared_shader_stage(input, source, declared, plan, pass, streams, scan_width);
    }
    return finish_shader_stage(declared, input.tile.width, plan.argument_records, streams, output);
}

extern "C" ShaderAssemblyResult assemble_shader_stage(ShaderAssemblyInput input, read ShaderCodeRequirements code,
    ShaderAssemblySource source, ShaderOutput output) on cpu
    requires nonzero(input.module_request.scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve) {
    ShaderStreams streams = begin_shader_emission();
    ShaderAssemblyResult result = generate_shader_stage(input, code, source, output, address_of(streams),
        input.module_request.scan_width);
    release_shader_streams(streams);
    return result;
}
