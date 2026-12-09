module bootstrap.spirv_words;
import bootstrap.ir_tiles;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,usize bytes) on cpu from "KERNEL32.dll";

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

address spirv_word_at(address words, u64 index) on cpu {
    return unsafe_address(address_bits(words) + 4u64 * index);
}

address resource_accelerations(ShaderResourceTable resources) on cpu {
    return spirv_word_at(resources.data, resources.pages);
}

address resource_textures(ShaderResourceTable resources) on cpu {
    return spirv_word_at(resources.data, resources.pages + resources.accelerations);
}

void put(address output, u64 at, u32 word) on cpu {
    unsafe_position<u32>(spirv_word_at(output, at)) = word;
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
            u32 id = unsafe_position<u32>(spirv_word_at(part.data, item));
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
        RtlMoveMemory(spirv_word_at(words, at), spirv_word_at(words, main), entry_words * 4u64);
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

u32 definition_id(inout ResourceCursor out) on cpu {
    u32 id = out.next;
    out.next += 1;
    return id;
}

u32 define_type(inout ResourceCursor out, TypeShape shape, u32 first, u32 second) on cpu {
    u32 id = definition_id(out);
    out.words += type_declaration(shape, id, first, second, spirv_word_at(out.definitions, out.words));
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
                                          spirv_word_at(out.definitions, out.words));
    }
    return entry.id;
}

void define_scalar(inout ResourceCursor out, BuiltinScalar scalar, address types, address pointers) on cpu {
    u32 type_id = definition_id(out);
    u32 pointer_id = definition_id(out);
    u64 slot = u64(u32(scalar));
    put(types, slot, type_id);
    put(pointers, slot, pointer_id);
    out.words += scalar_declaration(scalar, type_id, pointer_id, spirv_word_at(out.definitions, out.words));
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
                                spirv_word_at(out.definitions, out.words), spirv_word_at(out.decorations, out.annotations));
    out.annotations += 12u64;
    return pointer;
}

u32 define_annotated(inout ResourceCursor out, VariableAnnotation annotation, u32 pointer, u32 operand) on cpu {
    u32 id = definition_id(out);
    out.annotations += annotated_variable(annotation, pointer, id, operand,
                                          spirv_word_at(out.definitions, out.words), spirv_word_at(out.decorations, out.annotations));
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
    variable_declaration(StorageClass::PushConstant, push_block, push, spirv_word_at(out.definitions, out.words));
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
    variable_declaration(StorageClass::Function, pointer, id, spirv_word_at(body, words));
    words += 4u64;
    return id;
}

struct FunctionArrayMarks { address locals; u64 count; };

extern "C" void mark_function_array(address context, usize begin, usize end) on cpu {
    address slot = spirv_word_at(unsafe_position<FunctionArrayMarks>(context).locals, end - 1u64);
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
        if (unsafe_position<u32>(spirv_word_at(locals, slot)) != 0) {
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
        if (unsafe_position<u32>(spirv_word_at(locals, last)) != 0) {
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

BuiltinScalar unsigned_scalar(u32 width) on cpu {
    if (width == 8) { return BuiltinScalar::U8; }
    if (width == 16) { return BuiltinScalar::U16; }
    return width == 64 ? BuiltinScalar::U64 : BuiltinScalar::U32;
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

u32 read_word(address words, u32 part) on cpu {
    return unsafe_position<u32>(spirv_word_at(words, u64(part)));
}

u32 scalar_id(address ids, BuiltinScalar scalar) on cpu {
    return read_word(ids, u32(scalar));
}

u32 shader_scalar_id(address streams, BuiltinScalar scalar) on cpu {
    return scalar_id(address_of(unsafe_position<ShaderStreams>(streams).scalar_types.types[0]), scalar);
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
    return spirv_word_at(stream.data, stream.used);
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

extern "C" u64 shader_module_capacity(Envelope input,read ShaderStreams streams) on cpu {
    ShaderResourceTable resources = streams.resources;
    // Every fixed input group consists of u32 IDs. The encoder skips zero IDs.
    // Global IDs and the push block are declared in this state.
    u64 interfaces = size_of<ShaderEntryIds>() / 4u64 + 3u64 + resources.pages + resources.accelerations + resources.textures;
    u64 entry_words = interfaces;
    if (input.prepare != 0) { entry_words += 5u64 + interfaces; }
    return envelope_capacity() + entry_words + streams.decorations.used + streams.definitions.used + streams.body.used;
}

u64 append_module_stream(address output,u64 offset,read ShaderWordStream stream) on cpu {
    if (stream.used != 0u64) {
        RtlMoveMemory(spirv_word_at(output, offset), stream.data, stream.used * 4u64);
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

u32 block_register(address registers, usize reg) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(registers) + u64(reg) * 4u64));
}

void reject_shader(address streams, ShaderFailure rejection) on cpu {
    unsafe_position<ShaderStreams>(streams).rejection = rejection;
}

u32 block_span_register(address registers, Span values, usize index) on cpu {
    address at = unsafe_address(address_bits(values.data) + index * values.stride);
    return block_register(registers, unsafe_position<usize>(at));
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

extern "C" u64 workgroup_barrier(address body, u64 at, u32 scope, u32 semantics) on cpu {
    return words_three(body, at, 224, scope, scope, semantics);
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

void release_emit_memory(address data) on cpu {
    if (address_bits(data) != 0u64) { HeapFree(GetProcessHeap(), 0, data); }
}
