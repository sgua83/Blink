module bootstrap.x64_storage;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import bootstrap.scalar_values;
import bootstrap.x64_packet;
import codec.builtin_type;

AbiOperands abi_operands(ScalarBodyHost host) on cpu {
    return AbiOperands(host.addresses.values.positions, host.addresses.values.registers,
        host.abi_scalar_offset, host.abi_field_offset);
}

AbiValueComponent abi_component(AbiValue source, AbiOperands operands, u64 index, bool summary) on cpu {
    u32 field_scalar = u32(BuiltinScalar::U32);
    u32 offset;
    if (summary && index >= u64(source.components.count)) {
        // The summary appends its additional 32-bit words after the original payload.
        offset = u32(source.payload_words + index - u64(source.components.count)) * 4;
    } else {
        u64 field = address_bits(source.components.data) + index * u64(source.components.stride);
        field_scalar = u32(unsafe_position<u8>(unsafe_address(field + u64(operands.scalar_offset))));
        offset = unsafe_position<u32>(unsafe_address(field + u64(operands.field_offset)));
    }
    if (summary) {
        return AbiValueComponent(scalar_local_position(operands.positions, source.first_slot + index),
            field_scalar, field_scalar, offset);
    }
    usize reg = indexed_pair_word(source.values, index);
    u32 scalar = u32(x64_register_scalar(operands.registers, reg));
    return AbiValueComponent(scalar_position(operands.positions, reg), scalar, field_scalar, offset);
}

u64 abi_call_value_at(u64 cursor, u32 home, AbiValue value, AbiMemoryMode mode, AbiOperands operands) on cpu {
    u64 count = min(u64(value.components.count), u64(value.values.count));
    return cursor + abi_value(home, count, mode, value, operands, unsafe_address(cursor));
}

u64 abi_value(u32 slot, u64 count, AbiMemoryMode mode, AbiValue source,
    AbiOperands operands, address output) on cpu {
    if (mode == AbiMemoryMode::PackIntegerResult || mode == AbiMemoryMode::UnpackIntegerResult) {
        return abi_integer_result(count, mode == AbiMemoryMode::PackIntegerResult, source, operands, output);
    }
    u64 start = address_bits(output);
    u64 cursor = start;
    u8 base = u8(4);
    u32 offset = slot;
    bool range = mode == AbiMemoryMode::RangeSummary;
    if (mode != AbiMemoryMode::StackLoad && mode != AbiMemoryMode::StackStore) {
        // The return address and four shadow slots precede the range's output pointer.
        u32 pointer_slot = slot + (range ? 40 : 0);
        base = range ? u8(15) : u8(1);
        MoveLocation pointer = MoveLocation(u64(pointer_slot), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor = load_bits(cursor, base, pointer, true);
        offset = 0;
    }
    bool writing = mode == AbiMemoryMode::StackStore || mode == AbiMemoryMode::IndirectResult
        || mode == AbiMemoryMode::FallibleResult || range;
    u64 index = 0u64;
    while (index < count) {
        AbiValueComponent value = abi_component(source, operands, index, range);
        MoveLocation field = MoveLocation(u64(offset + value.offset), MOVE_MEMORY, base, NO_INDEX, u8(0));
        ScalarEncoding scalar = scalar_encoding(value.scalar);
        u32 size = scalar.width / 8;
        if (writing) {
            cursor += write_scalar_move(field, value.location, size, unsafe_address(cursor));
        } else {
            cursor += read_scalar_move(value.location, field, size, scalar.kind == ScalarKind::Signed,
                scalar.kind == ScalarKind::Boolean, unsafe_address(cursor));
        }
        index += 1u64;
    }
    if (mode == AbiMemoryMode::IndirectResult) {
        cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(1), u8(0));
    }
    return cursor - start;
}

u64 abi_integer_result(u64 count, bool pack, AbiValue source, AbiOperands operands, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    MoveLocation rax = move_gpr(u8(0));
    MoveLocation rcx = move_gpr(u8(1));
    bool multiple = count > 1u64;
    if (pack) {
        if (count == 0u64) {
            return move_immediate(cursor, u8(0), 0u64, false) - start;
        }
        u64 index = 0u64;
        while (index < count) {
            AbiValueComponent value = abi_component(source, operands, index, false);
            ScalarEncoding scalar = scalar_encoding(value.scalar);
            MoveEncoding moved = copy_scalar_move(rax, value.location, scalar.width / 8,
                scalar.kind == ScalarKind::Signed, unsafe_address(cursor));
            cursor = pack_integer_component(cursor + moved.length, scalar_encoding(value.field_scalar),
                value.offset, index != 0u64);
            if (index == 0u64 && multiple) {
                cursor = load_bits(cursor, u8(1), rax, true);
            }
            index += 1u64;
        }
        if (multiple) { cursor = load_bits(cursor, u8(0), rcx, true); }
    } else {
        if (multiple) { cursor = load_bits(cursor, u8(1), rax, true); }
        u64 index = 0u64;
        while (index < count) {
            AbiValueComponent value = abi_component(source, operands, index, false);
            if (multiple) { cursor = load_bits(cursor, u8(0), rcx, true); }
            cursor = unpack_integer_component(cursor, scalar_encoding(value.field_scalar), value.offset);
            ScalarEncoding scalar = scalar_encoding(value.scalar);
            MoveEncoding moved = copy_scalar_move(value.location, rax, scalar.width / 8,
                scalar.kind == ScalarKind::Signed, unsafe_address(cursor));
            cursor += moved.length;
            index += 1u64;
        }
    }
    return cursor - start;
}

u64 scalar_storage_read(MoveLocation dst, MoveLocation memory, ScalarEncoding scalar, address output) on cpu {
    return read_scalar_move(dst, memory, scalar.width / 8, scalar.kind == ScalarKind::Signed,
        scalar.kind == ScalarKind::Boolean, output);
}

ScalarStorageEncoding scalar_storage_copy(MoveLocation dst, MoveLocation src, ScalarEncoding scalar,
    address output) on cpu {
    MoveEncoding move = copy_scalar_move(dst, src, scalar.width / 8, scalar.kind == ScalarKind::Signed, output);
    return ScalarStorageEncoding(move.length, src.value, move.literal_field);
}

ScalarStorageEncoding emit_scalar_storage(View value, ScalarStorageHost host,
    address output) on cpu {
    ScalarValueHost values = host.values;
    u32 kind = value.tag;
    if (kind == OP_CONSTANT) {
        MoveLocation immediate = MoveLocation(u64(value.b), MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        return scalar_storage_copy(scalar_position(values.positions, value.a), immediate, register_encoding(values.registers, value.a), output);
    }
    if (kind == OP_INDEX_VALUE) {
        MoveEncoding move = copy_scalar_move(scalar_position(values.positions, value.a), move_gpr(u8(3)), 4, false, output);
        return ScalarStorageEncoding(move.length, 0u64, 0u64);
    }
    if (kind == OP_UNIFORM) {
        MoveLocation memory = MoveLocation(u64(value.b), MOVE_MEMORY, u8(13), NO_INDEX, u8(0));
        u64 length = scalar_storage_read(scalar_position(values.positions, value.a), memory, register_encoding(values.registers, value.a), output);
        return ScalarStorageEncoding(length, 0u64, 0u64);
    }
    if (kind == OP_LOAD_LOCAL) {
        MoveLocation src = scalar_local_position(values.positions, value.b);
        MoveLocation dst = scalar_position(values.positions, value.a);
        ScalarEncoding scalar = register_encoding(values.registers, value.a);
        if (src.kind == MOVE_MEMORY && scalar.kind == ScalarKind::Boolean) {
            u64 length = scalar_storage_read(dst, src, scalar, output);
            return ScalarStorageEncoding(length, 0u64, 0u64);
        }
        return scalar_storage_copy(dst, src, scalar, output);
    }
    if (kind == OP_STORE_LOCAL) {
        return scalar_storage_copy(scalar_local_position(values.positions, value.a), scalar_position(values.positions, value.b),
            register_encoding(values.registers, value.b), output);
    }
    u64 start = address_bits(output);
    if (kind == OP_BUFFER_STRIDE) {
        u32 offset = u32(value.b) * host.buffer_bytes + host.stride_field;
        u64 cursor = buffer_field_at(start, offset, u16(0x8b), u8(0));
        ScalarStorageEncoding stored = scalar_storage_copy(scalar_position(values.positions, value.a),
            move_gpr(u8(0)), register_encoding(values.registers, value.a), unsafe_address(cursor));
        return ScalarStorageEncoding(cursor - start + stored.length, 0u64, 0u64);
    }

    bool local = kind == OP_LOAD_LOCAL_INDEXED || kind == OP_STORE_LOCAL_INDEXED;
    bool read = kind == OP_LOAD_LOCAL_INDEXED || kind == OP_LOAD;
    MoveLocation memory;
    u64 prefix;
    if (local) {
        // Addressable local spans are placed in the original stack frame before emission.
        MoveLocation stack = scalar_local_position(values.positions, read ? value.b : value.a);
        u32 word = unsafe_position<u32>(value.first.data);
        MoveLocation index = scalar_position(values.positions, read ? value.d : value.c);
        AddressEncoding indexed = value_memory(u8(4), index, 1, u32(stack.value) + word, output);
        memory = MoveLocation(u64(indexed.offset), MOVE_MEMORY, indexed.base, indexed.index, indexed.shift);
        prefix = indexed.length;
    } else {
        usize binding = read ? value.b : value.a;
        usize index = read ? value.c : value.b;
        u32 data = u32(binding) * host.buffer_bytes;
        prefix = dataset_index(data, data + host.stride_field, scalar_position(values.positions, index),
            register_encoding(values.registers, index), false, output);
        memory = buffer_element_operand(u32(read ? value.d : value.c));
    }
    usize reg = read ? value.a : value.d;
    MoveLocation location = scalar_position(values.positions, reg);
    ScalarEncoding scalar = register_encoding(values.registers, reg);
    address cursor = unsafe_address(start + prefix);
    u64 length = read ? scalar_storage_read(location, memory, scalar, cursor)
        : write_scalar_move(memory, location, scalar.width / 8, cursor);
    return ScalarStorageEncoding(prefix + length, 0u64, 0u64);
}

ViewElement indexed_view_element(Span pair, usize index, View stride, ScalarValueHost values) on cpu {
    MoveLocation low = scalar_position(values.positions, indexed_pair_word(pair, 0u64));
    MoveLocation high = scalar_position(values.positions, indexed_pair_word(pair, 1u64));
    MoveLocation bound_index = scalar_position(values.positions, index);
    if (stride.tag == 0) {
        return ViewElement(low, high, bound_index, move_gpr(u8(0)), move_gpr(u8(0)), u64(stride.a), 0);
    }
    MoveLocation step_low = scalar_position(values.positions, indexed_pair_word(stride.first, 0u64));
    MoveLocation step_high = scalar_position(values.positions, indexed_pair_word(stride.first, 1u64));
    return ViewElement(low, high, bound_index, step_low, step_high, 0u64, 1);
}

struct IndexedTileWord { u32 offset; u32 byte_offset; };

IndexedTileWord indexed_tile_word(IndexedAddressHost host, usize tile, u32 word) on cpu
    requires nonzero(host.values.ir.inspect) {
    TileKey key = tile_key(host.tiles.tiles, tile, word, host.values.ir);
    return IndexedTileWord(tile_slot(host.tiles, key), key.byte % 4);
}

enum IndexedAddressMode:u32 { Base=0; Memory=1; Address=2; };

AddressEncoding indexed_operand(View base, usize offset, u32 word,
    IndexedAddressMode mode, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect) {
    ScalarValueHost values = host.values;
    u64 prefix;
    u32 scale = 1;
    if (base.tag == INDEXED_DATA) {
        u32 data = u32(base.a) * host.buffer_bytes;
        prefix = dataset_index(data, data + host.stride_field, scalar_position(values.positions, base.b),
            register_encoding(values.registers, base.b), true, output);
    } else if (base.tag == INDEXED_POINTER) {
        MoveLocation low = scalar_position(values.positions, indexed_pair_word(base.first, 0u64));
        MoveLocation high = scalar_position(values.positions, indexed_pair_word(base.first, 1u64));
        prefix = pointer_element_base(low, high, scalar_position(values.positions, base.a),
            register_encoding(values.registers, base.a), u32(base.b), output);
    } else if (base.tag == INDEXED_TILE) {
        prefix = tile_index_base(scalar_position(values.positions, base.b), register_encoding(values.registers, base.b),
            indexed_tile_word(host, base.a, 0).offset, output);
        scale = host.workgroup;
    } else {
        ViewElement view = indexed_view_element(base.first, base.a, values.ir.inspect(base.left), values);
        prefix = view_element_base(view, output);
    }

    if (mode == IndexedAddressMode::Base) {
        return AddressEncoding(prefix, 0, u8(15), NO_INDEX, u8(0));
    }
    address cursor = unsafe_address(address_bits(output) + prefix);
    MoveLocation index = scalar_position(values.positions, offset);
    ScalarEncoding scalar = register_encoding(values.registers, offset);
    if (mode == IndexedAddressMode::Address) {
        u64 length = indexed_address(index, scalar, scale, word, cursor);
        return AddressEncoding(prefix + length, 0, u8(15), NO_INDEX, u8(0));
    }
    AddressEncoding memory = indexed_memory(index, scalar, scale, word, cursor);
    memory.length += prefix;
    return memory;
}

u64 emit_reference_address(Node reference, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect) {
    ScalarValueHost values = host.values;
    View address_view = values.ir.inspect(reference);
    View storage = values.ir.inspect(address_view.left);
    bool indexed = address_view.first.count != 0u64;
    usize index = 0u64;
    if (indexed) { index = unsafe_position<usize>(address_view.first.data); }
    u32 word = u32(address_view.a);
    AddressEncoding place;
    if (storage.tag == 0) {
        // Addressable locals were assigned their real stack position during layout.
        if (storage.b != 0u64) { word += u32(scalar_local_position(values.positions, storage.a).value); }
        if (indexed) {
            place = value_memory(u8(4), scalar_position(values.positions, index), 1, word, output);
        } else {
            place = AddressEncoding(0u64, word, u8(4), u8(255), u8(0));
        }
    } else if (indexed) {
        place = indexed_operand(values.ir.inspect(storage.left), index, word, IndexedAddressMode::Memory, host, output);
    } else {
        place = indexed_operand(values.ir.inspect(storage.left), 0u64, 0, IndexedAddressMode::Base, host, output);
        place.offset = word;
    }
    // MoveLocation kind 2 is the memory operand of the shared x64 ABI.
    MoveLocation memory = MoveLocation(u64(place.offset), u8(2), place.base, place.index, place.shift);
    address cursor = unsafe_address(address_bits(output) + place.length);
    return place.length + effective_address(u8(0), memory, cursor);
}

MoveLocation indexed_move_location(AddressEncoding memory) on cpu {
    return MoveLocation(u64(memory.offset), MOVE_MEMORY, memory.base, memory.index, memory.shift);
}

u64 indexed_tile_read(View inst, View source, bool dynamic, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect) {
    ScalarValueHost values = host.values;
    ScalarEncoding scalar = register_encoding(values.registers, inst.a);
    MoveLocation dst = scalar_position(values.positions, inst.a);
    u64 start = address_bits(output);
    u64 prefix;
    MoveLocation low;
    if (dynamic) {
        if (scalar.width < 32) {
            IndexedTileWord row = indexed_tile_word(host, source.a, 0);
            prefix = tile_index_base(scalar_position(values.positions, source.b), register_encoding(values.registers, source.b), row.offset, output);
            ScalarEncoding offset = register_encoding(values.registers, inst.b);
            MoveEncoding moved = copy_scalar_move(move_gpr(u8(0)), scalar_position(values.positions, inst.b),
                offset.width / 8, offset.kind == ScalarKind::Signed, unsafe_address(start + prefix));
            prefix += moved.length;
            prefix += tile_field_address(host.workgroup, u32(inst.c) + row.byte_offset, unsafe_address(start + prefix));
            low = MoveLocation(0u64, MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
        } else {
            AddressEncoding memory = indexed_operand(source, inst.b, u32(inst.c), IndexedAddressMode::Memory, host, output);
            prefix = memory.length;
            low = indexed_move_location(memory);
        }
    } else {
        prefix = tile_index_base(scalar_position(values.positions, inst.c), register_encoding(values.registers, inst.c), 0, output);
        IndexedTileWord word = indexed_tile_word(host, inst.b, u32(inst.d));
        low = MoveLocation(u64(word.offset + word.byte_offset), MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    }
    address cursor = unsafe_address(start + prefix);
    if (scalar.width == 64) {
        MoveLocation high = low;
        high.value = dynamic ? u64(u32(low.value) + host.workgroup * 4)
            : u64(indexed_tile_word(host, inst.b, u32(inst.d) + 4).offset);
        return prefix + tile_read_split(dst, low, high, cursor);
    }
    return prefix + scalar_storage_read(dst, low, scalar, cursor);
}

u64 emit_indexed_storage(View inst, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect) {
    ScalarValueHost values = host.values;
    if (inst.tag == OP_POSITION_ADDRESS) {
        u64 prefix = emit_reference_address(inst.left, host, output);
        ScalarEncoding scalar = register_encoding(values.registers, inst.a);
        MoveEncoding moved = copy_scalar_move(scalar_position(values.positions, inst.a), move_gpr(u8(0)),
            scalar.width / 8, scalar.kind == ScalarKind::Signed, unsafe_address(address_bits(output) + prefix));
        return prefix + moved.length;
    }
    if (inst.tag == OP_TILE_LOAD) { return indexed_tile_read(inst, inst, false, host, output); }
    View source = values.ir.inspect(inst.left);
    if (inst.tag == OP_LOAD_INDEXED && source.tag == INDEXED_TILE) {
        return indexed_tile_read(inst, source, true, host, output);
    }
    bool read = inst.tag == OP_LOAD_INDEXED;
    usize offset = read ? inst.b : inst.a;
    usize reg = read ? inst.a : inst.b;
    AddressEncoding memory = indexed_operand(source, offset, u32(inst.c), IndexedAddressMode::Memory, host, output);
    MoveLocation operand = indexed_move_location(memory);
    MoveLocation location = scalar_position(values.positions, reg);
    ScalarEncoding scalar = register_encoding(values.registers, reg);
    address cursor = unsafe_address(address_bits(output) + memory.length);
    u64 length = read ? scalar_storage_read(location, operand, scalar, cursor)
        : write_scalar_move(operand, location, scalar.width / 8, cursor);
    return memory.length + length;
}

u64 emit_view_load(View load, ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect) {
    ViewElement view = indexed_view_element(load.first, load.b, host.ir.inspect(load.left), host);
    AddressEncoding memory = view_element_memory(view, u32(load.c), output);
    MoveLocation operand = MoveLocation(u64(memory.offset), MOVE_MEMORY, memory.base, memory.index, memory.shift);
    address cursor = unsafe_address(address_bits(output) + memory.length);
    return memory.length + scalar_storage_read(scalar_position(host.positions, load.a), operand,
        register_encoding(host.registers, load.a), cursor);
}

u64 emit_atomic(View value, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect) {
    ScalarValueHost values = host.values;
    View target = values.ir.inspect(value.left);
    View op = values.ir.inspect(value.right);
    AtomicOperation operation = AtomicOperation(op.tag);
    u32 word = u32(value.a);
    bool tile = target.tag == INDEXED_TILE;
    u64 prefix;
    u32 low_word = 0;
    bool indexed = value.second.count != 0u64;
    if (indexed) {
        usize offset = indexed_pair_word(value.second, 0u64);
        prefix = indexed_operand(target, offset, word, IndexedAddressMode::Address, host, output).length;
    } else if (tile) {
        prefix = tile_index_base(scalar_position(values.positions, target.b), register_encoding(values.registers, target.b), 0, output);
        low_word = indexed_tile_word(host, target.a, word).offset;
    } else {
        prefix = indexed_operand(target, 0u64, 0, IndexedAddressMode::Base, host, output).length;
        low_word = word;
    }

    MoveLocation low = MoveLocation(u64(low_word), MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
    MoveLocation high = low;
    AtomicStorage storage = AtomicStorage::Shared;
    if (tile) {
        storage = AtomicStorage::Private;
        if (value.b == 8u64) {
            storage = AtomicStorage::Split;
            u32 high_stream = indexed_tile_word(host, target.a, word + 4).offset;
            if (indexed) { high_stream -= indexed_tile_word(host, target.a, word).offset; }
            high.value = u64(high_stream);
        }
    }

    MoveLocation first = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    MoveLocation second = first;
    if (operation != AtomicOperation::Load) { first = scalar_position(values.positions, op.a); }
    if (operation == AtomicOperation::CompareExchange) { second = scalar_position(values.positions, op.b); }
    ScalarEncoding scalar = ScalarEncoding(value.c != 0u64 ? ScalarKind::Signed : ScalarKind::Unsigned, u32(value.b) * 8);
    u64 start = address_bits(output);
    u64 cursor = start + prefix;
    AtomicSequence input = AtomicSequence(low, high, first, second, scalar, operation, storage);
    cursor = storage == AtomicStorage::Split ? atomic_split_at(cursor, input) : atomic_contiguous_at(cursor, input);
    if (value.first.count != 0u64) {
        usize reg = indexed_pair_word(value.first, 0u64);
        ScalarEncoding result = register_encoding(values.registers, reg);
        MoveEncoding stored = copy_scalar_move(scalar_position(values.positions, reg), move_gpr(u8(0)),
            result.width / 8, result.kind == ScalarKind::Signed, unsafe_address(cursor));
        cursor += stored.length;
    }
    return cursor - start;
}

u64 emit_append(View value, ScalarValueHost host, u32 buffer_bytes,
    u32 stride_field, address output) on cpu {
    u32 target = u32(value.c) * buffer_bytes;
    // R13 contains the runtime's two header words, then one length per binding.
    u32 capacity = (2 + u32(value.c)) * 4;
    AppendBranch reservation = reserve_append(u32(value.b) * buffer_bytes, u32(value.d), capacity, target, output);
    u64 start = address_bits(output);
    u64 cursor = buffer_index_at(start + reservation.length, target + stride_field, u8(0), u8(15));
    u64 index = 0u64;
    while (index < u64(value.first.count)) {
        usize reg = indexed_pair_word(value.first, index);
        u32 word = unsafe_position<u32>(unsafe_address(address_bits(value.second.data) + index * u64(value.second.stride)));
        MoveLocation memory = MoveLocation(u64(word), MOVE_MEMORY, u8(15), NO_INDEX, u8(0));
        cursor += write_scalar_move(memory, scalar_position(host.positions, reg),
            register_encoding(host.registers, reg).width / 8, unsafe_address(cursor));
        index += 1u64;
    }
    AppendBranch result = append_result(unsafe_address(cursor));
    patch_relative(unsafe_address(start + reservation.full), reservation.full, cursor - start + result.full);
    cursor += result.length;
    ScalarEncoding flag = register_encoding(host.registers, value.a);
    MoveEncoding stored = copy_scalar_move(scalar_position(host.positions, value.a), move_gpr(u8(0)),
        flag.width / 8, flag.kind == ScalarKind::Signed, unsafe_address(cursor));
    return cursor + stored.length - start;
}
