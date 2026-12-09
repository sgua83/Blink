module bootstrap.spirv_control;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import bootstrap.private_slots;
import bootstrap.spirv_memory;
import bootstrap.spirv_tile;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.type_layout;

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
        return scalar_unary(UnaryEmission(ShaderUnaryOperation(u32(instruction.c)), scalar, type_id, result, source), host);
    }
    if (instruction.tag == OP_CAST) {
        return scalar_cast(CastEmission(scalar, dest, type_id, result, source), host);
    }
    return scalar_binary(BinaryEmission(values.binary(instruction.right.data), scalar, type_id, result,
        source, block_register(registers, instruction.c)), host);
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
    u32 unit_width = scalar_definition(field.unit).width;
    u32 bytes = unit_width >= 8 ? unit_width / 8 : 1;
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
    address edges = spirv_word_at(scratch.storage.data, first);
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
