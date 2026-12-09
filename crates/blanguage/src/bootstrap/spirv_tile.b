module bootstrap.spirv_tile;
import bootstrap.spirv_collective;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.type_layout;

u32 tile_storage_read(TileStorage storage, TileKey key, u32 index, u32 offset,
    BuiltinScalar scalar, ScalarHost memory) on cpu {
    ScalarHost stream = memory;
    TileCell cell = tile_storage_cell(storage, key);
    TileLocation at = tile_cell_address(cell, storage.planes, index, offset, storage.width, memory);
    u32 width = scalar_definition(scalar).width;
    u32 cell_width = scalar_definition(cell.unit).width;
    if (width < cell_width && cell_width >= 8) {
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
    array<u32,2> pointers = array<u32,2>(tile_storage_pointer(storage, key, index, offset, memory), 0);
    if (shape.count > 1) {
        TileKey high = TileKey(key.storage, key.owner, key.byte + 4);
        pointers[1] = tile_storage_pointer(storage, high, index, offset, memory);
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
