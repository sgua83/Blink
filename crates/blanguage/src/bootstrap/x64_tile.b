module bootstrap.x64_tile;
import bootstrap.private_slots;
import codec.builtin_type;

extern "C" never abort() on cpu from "ucrtbase.dll";

u64 tile_lane_index(u64 at, u32 base_offset) on cpu {
    u64 cursor = register_instruction(at, u16(0x89), u8(0), false, u8(3), u8(0));
    MoveLocation base = MoveLocation(u64(base_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    return encode_operand_instruction(cursor, u16(0x2b), u8(0), false, u8(0), base);
}

u64 tile_lane_pointer(u32 base_offset, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = tile_lane_index(start, base_offset);
    MoveLocation lane = MoveLocation(0u64, MOVE_MEMORY, u8(4), u8(0), u8(2));
    return encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(10), lane) - start;
}

u64 tile_phase_advance(u32 base_offset, u32 length_offset, u64 bytes_back, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = range_step_at(start, u8(3), u8(1));
    cursor = tile_lane_index(cursor, base_offset);
    MoveLocation length = MoveLocation(u64(length_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x3b), u8(0), false, u8(0), length);
    u64 back = condition_field(cursor, u8(0x82));
    patch_relative(unsafe_address(back), back, start - bytes_back);
    return back + 4u64 - start;
}

struct TilePrivateCopy {
    MoveLocation location;
    ScalarEncoding scalar;
    u32 storage_offset;
    u32 plane_stride;
    bool restore;
};

u64 tile_private_copy(TilePrivateCopy input, address output) on cpu {
    u64 start = address_bits(output);
    u32 size = input.scalar.width / 8;
    bool signed = input.scalar.kind == ScalarKind::Signed;
    MoveLocation low = MoveLocation(u64(input.storage_offset), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    MoveLocation high = MoveLocation(u64(input.storage_offset + input.plane_stride), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    MoveLocation accumulator = move_gpr(u8(0));
    if (input.restore) {
        u64 cursor = size == 8 ? load_split_words(start, low, high) : load_bits(start, u8(0), low, false);
        MoveEncoding copied = copy_scalar_move(input.location, accumulator, size, signed, unsafe_address(cursor));
        return cursor + copied.length - start;
    }
    MoveEncoding copied = copy_scalar_move(accumulator, input.location, size, signed, output);
    u64 cursor = start + copied.length;
    if (size == 8) { return store_split_words(cursor, low, high, u8(0)) - start; }
    // Narrow values use a complete 32-bit word in the private lane stream.
    return store_bits(cursor, low, u8(0), 4) - start;
}

extern "C" u64 tile_index_base(MoveLocation index, ScalarEncoding scalar, u32 storage_offset, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = load_index_at(start, index, scalar);
    MoveLocation lane = MoveLocation(u64(storage_offset), MOVE_MEMORY, u8(4), u8(0), u8(2));
    return encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(15), lane) - start;
}

extern "C" u64 tile_field_address(u32 width, u32 byte_offset, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    if (byte_offset != 0) {
        put_byte(cursor, u8(0x05));
        write_word(cursor + 1u64, byte_offset);
        cursor += 5u64;
    }
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(0), u8(1));
    cursor = register_instruction(cursor, u16(0x83), u8(0), false, u8(4), u8(1));
    put_byte(cursor, u8(3));
    cursor = register_instruction(cursor + 1u64, u16(0x83), u8(0), false, u8(4), u8(0));
    put_byte(cursor, u8(0xfc));
    // Keep the byte within its 32-bit word; scale only the word-plane displacement.
    cursor = address_scale_at(cursor + 1u64, u8(0), width);
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(1), u8(0));
    return register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(15)) - start;
}

extern "C" u64 tile_read_split(MoveLocation dst, MoveLocation low, MoveLocation high, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = load_split_words(start, low, high);
    MoveEncoding copied = copy_scalar_move(dst, move_gpr(u8(0)), 8, false, unsafe_address(cursor));
    return cursor + copied.length - start;
}

TilePublishCode tile_publish_value(TilePublishInput input, address output) on cpu {
    u64 start = address_bits(output);
    u32 size = input.scalar.width / 8;
    MoveEncoding loaded = copy_scalar_move(move_gpr(u8(0)), input.location, size,
        input.scalar.kind == ScalarKind::Signed, output);
    u64 value_end = start + loaded.length;
    u64 cursor = value_end;
    if (input.low_offset != 0xffffffff) {
        MoveLocation low = MoveLocation(u64(input.low_offset), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = store_bits(cursor, low, u8(0), size == 8 ? 4 : size);
    }
    u64 high_start = cursor;
    u64 high_store = cursor;
    if (input.high_offset != 0xffffffff) {
        high_store = shift_high_word(cursor, u8(0));
        MoveLocation high = MoveLocation(u64(input.high_offset), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = store_bits(high_store, high, u8(0), 4);
    }
    return TilePublishCode(cursor - start, value_end - start, high_start - start, high_store - start);
}

u32 tile_frame_offset(Span placed, TileKey key) on cpu {
    address row = tile_key_row(placed, key);
    if (row == address()) { abort(); }
    return u32(unsafe_position<TilePlacedWord>(row).position);
}

u32 tile_publication_offset(usize tile, u32 word, Span reads, Span placed) on cpu {
    if (!tile_word_read(reads, TileKey(1u64, tile, word))) { return 0xffffffff; }
    u32 slot = tile_frame_offset(placed, TileKey(1u64, tile, word & 0xfffffffc));
    return slot + word % 4;
}

// The x64 ABI uses a u32 tag followed by the eight-byte-aligned variant payload.
struct ParallelMachineRange { ParallelRangeKind kind; array<u64,7> payload; };

ParallelMachineRange parallel_machine_range(ParallelRangeKind kind) on cpu {
    return ParallelMachineRange(kind,array<u64,7>(0u64,0u64,0u64,0u64,0u64,0u64,0u64));
}

void observe_tile_publish(address context,TileBodyHost host,usize tile,u64 start,u64 value_start,
    TilePublishCode code,u32 word,usize value,u8 scalar,u32 size,u32 low,u32 high) on cpu
    requires nonzero(host.observe) {
    ParallelMachineRange row=parallel_machine_range(ParallelRangeKind::TilePublishPointer);
    address range=address_of(row);
    row.payload[0]=tile;
    row.payload[1]=u64(word);
    row.payload[2]=value;
    row.payload[3]=u64(scalar);
    if(start!=value_start){host.observe(context,start,value_start,range);}
    row.kind=ParallelRangeKind::TilePublishLoad;
    let value_end=value_start+code.value_end;
    let high_start=value_start+code.high_start;
    let high_store=value_start+code.high_store;
    let end=value_start+code.length;
    host.observe(context,value_start,value_end,range);
    if(value_end!=high_start){
        row.kind=ParallelRangeKind::TilePublishStore;
        row.payload[4]=u64(low)|(u64(min(4,size))<<32);
        host.observe(context,value_end,high_start,range);
    }
    if(high_store!=end){
        row.kind=ParallelRangeKind::TilePublishShift;
        row.payload[3]=u64(scalar)|(1u64<<32);
        host.observe(context,high_start,high_store,range);
        row.kind=ParallelRangeKind::TilePublishStore;
        row.payload[4]=u64(high)|(4u64<<32);
        host.observe(context,high_store,end,range);
    }
}

u64 tile_abi_operation(ReductionOperator operation,bool exclusive) on cpu {
    if(operation==ReductionOperator::Sum){return exclusive ? 1u64 : 0u64;}
    if(operation==ReductionOperator::Min){return exclusive ? 4u64 : 2u64;}
    if(operation==ReductionOperator::Max){return exclusive ? 5u64 : 3u64;}
    if(operation==ReductionOperator::BitAnd){return exclusive ? 9u64 : 6u64;}
    if(operation==ReductionOperator::BitOr){return exclusive ? 10u64 : 7u64;}
    return exclusive ? 11u64 : 8u64;
}

void observe_tile_collective(address context,TileBodyHost host,usize tile,u64 start,TileCollectiveLayout layout,
    TileCollectiveCode code,TileCollectiveField field,TileCollectiveInput input,u8 scalar,
    ReductionOperator operation,bool exclusive) on cpu requires nonzero(host.observe) {
    ParallelMachineRange row=parallel_machine_range(ParallelRangeKind::TileCollective);
    row.payload[0]=tile;
    row.payload[1]=u64(field.word);
    row.payload[2]=field.result;
    row.payload[3]=u64(scalar)|(tile_abi_operation(operation,exclusive)<<8);
    row.payload[5]=u64(input.offset)|(u64(field.output_offset)<<32);
    row.payload[6]=u64(layout.length_offset)|(u64(layout.plane_stride)<<32);
    address range=address_of(row);
    let identity=start+code.identity_start;
    let loop_start=start+code.loop_start;
    let accumulate=start+code.accumulate_start;
    let fill=start+code.fill_start;
    let end=start+code.length;
    host.observe(context,start,identity,range);
    row.payload[4]=1u64;row.payload[5]=field.identity;
    host.observe(context,identity,loop_start,range);
    if(loop_start!=accumulate){
        row.payload[4]=2u64;
        host.observe(context,loop_start,accumulate,range);
    }
    row.payload[4]=3u64;row.payload[5]=u64(input.high_delta);row.payload[6]=loop_start;
    host.observe(context,accumulate,fill,range);
    if(fill!=end){
        row.payload[4]=4u64;row.payload[5]=u64(layout.length_offset);row.payload[6]=start+code.fill_loop_start;
        host.observe(context,fill,end,range);
    }
}

void emit_tile_publish(address context, View publication, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit)

    requires nonzero(host.tile.observe) {
    ScalarValueHost values = host.addresses.values;
    Span placed = host.addresses.tiles.placed;
    u32 base_offset = host.tile.stack_end + 4;
    bool first = true;
    Span words = publication.second;
    usize index = 0u64;
    while (index < publication.first.count) {
        u32 word = unsafe_position<u32>(unsafe_address(address_bits(words.data) + u64(index) * u64(words.stride)));
        usize value = indexed_pair_word(publication.first, index);
        index += 1u64;
        ScalarEncoding scalar = register_encoding(values.registers, value);
        u32 low = tile_publication_offset(publication.a, word, host.tile.reads, placed);
        u32 high = scalar.width == 64
            ? tile_publication_offset(publication.a, word + 4, host.tile.reads, placed) : 0xffffffff;
        if (low == 0xffffffff && high == 0xffffffff) { continue; }

        NativeCodeBuffer buffer = host.reserve(context, first ? 64u64 : 48u64);
        u64 start = buffer.end;
        u64 value_start = start;
        if (first) {
            value_start += tile_lane_pointer(base_offset, unsafe_address(address_bits(buffer.image) + start));
            first = false;
        }
        TilePublishInput input = TilePublishInput(scalar_position(values.positions, value), scalar, low, high);
        TilePublishCode encoding = tile_publish_value(input, unsafe_address(address_bits(buffer.image) + value_start));
        host.commit(context, value_start + encoding.length);
        observe_tile_publish(context,host.tile,publication.a,start,value_start,encoding,
            word,value,x64_register_scalar(values.registers,value),scalar.width/8,low,high);
    }
}

u64 tile_collective_store(u64 at, ScalarEncoding scalar, u32 plane_stride) on cpu {
    MoveLocation low = MoveLocation(0u64, MOVE_MEMORY, u8(11), NO_INDEX, u8(0));
    bool wide = scalar.width == 64;
    bool floating = scalar.kind == ScalarKind::Float;
    u64 cursor = at;
    if (floating && !wide) {
        cursor = store_float(cursor, low, u8(0), false);
    } else {
        if (floating) {
            cursor = register_instruction(cursor, u16(0x7e0f), u8(0x66), true, u8(0), u8(0));
        }
        // Every lane occupies one 32-bit word in each result plane.
        cursor = store_bits(cursor, low, u8(0), 4);
        if (wide) {
            cursor = register_instruction(cursor, u16(0x89), u8(0), true, u8(0), u8(2));
            cursor = register_instruction(cursor, u16(0xc1), u8(0), true, u8(5), u8(2));
            put_byte(cursor, u8(32));
            MoveLocation high = MoveLocation(u64(plane_stride), MOVE_MEMORY, u8(11), NO_INDEX, u8(0));
            cursor = store_bits(cursor + 1u64, high, u8(2), 4);
        }
    }
    return cursor;
}

u64 tile_stream_advance(u64 at, u8 pointer) on cpu {
    u64 immediate = register_instruction(at, u16(0x83), u8(0), true, u8(0), pointer);
    put_byte(immediate, u8(4));
    return immediate + 1u64;
}

u64 tile_counted_back_edge(u64 at, u64 begin) on cpu {
    u64 cursor = register_instruction(at, u16(0xff), u8(0), false, u8(1), u8(1));
    u64 back = condition_field(cursor, u8(0x85));
    patch_relative(unsafe_address(back), back, begin);
    return back + 4u64;
}

u64 tile_lane_remainder(u64 at, u32 width) on cpu {
    u64 cursor = register_instruction(at, u16(0x89), u8(0), false, u8(3), u8(0));
    cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(2), u8(2));
    cursor = move_immediate(cursor, u8(1), u64(width), false);
    return register_instruction(cursor, u16(0xf7), u8(0), false, u8(6), u8(1));
}

u64 tile_lane(u32 width, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = tile_lane_remainder(start, width);
    return register_instruction(cursor, u16(0x89), u8(0), false, u8(2), u8(0)) - start;
}

void emit_tile_query(address context, View query, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit) {
    ScalarValueHost values = host.addresses.values;
    MoveLocation dst = scalar_position(values.positions, query.a);
    NativeCodeBuffer buffer = host.reserve(context, 40u64);
    u64 start = address_bits(buffer.image) + buffer.end;
    u64 cursor = start;
    if (query.tag == OP_TILE_LENGTH) {
        MoveLocation length = MoveLocation(u64(host.tile.stack_end), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor += copy_scalar_move(dst, length, 4, false, unsafe_address(cursor)).length;
    } else {
        cursor += tile_lane(host.addresses.workgroup, unsafe_address(cursor));
        ScalarEncoding scalar = register_encoding(values.registers, query.a);
        cursor += copy_scalar_move(dst, move_gpr(u8(0)), scalar.width / 8,
            scalar.kind == ScalarKind::Signed, unsafe_address(cursor)).length;
    }
    host.commit(context, buffer.end + cursor - start);
}

struct TileInputBoundaryCode {
    u64 length;
    u64 skip_field;
};

struct TileInputCopy {
    u32 data_offset;
    u32 stride_offset;
    u32 source_offset;
    u32 storage_offset;
    u32 length_offset;
    u32 unit_bytes;
};

TileInputBoundaryCode tile_input_boundary(u32 width, u32 length_offset, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = tile_lane_remainder(start, width);
    cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(2), u8(2));
    u64 skip = condition_field(cursor, u8(0x85));
    write_word(skip, 0);
    // R14D is the aligned range's exclusive end. Its last tile can be partial.
    cursor = register_instruction(skip + 4u64, u16(0x89), u8(0), false, u8(14), u8(0));
    cursor = register_instruction(cursor, u16(0x29), u8(0), false, u8(3), u8(0));
    cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(1), u8(0));
    cursor = register_instruction(cursor, u16(0x470f), u8(0), false, u8(0), u8(1));
    MoveLocation length = MoveLocation(u64(length_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    cursor = store_bits(cursor, length, u8(0), 4);
    return TileInputBoundaryCode(cursor - start, skip - start);
}

u64 tile_input_copy(TileInputCopy input, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = buffer_field_at(start, input.data_offset, u16(0x8b), u8(10));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(3), u8(0));
    cursor = buffer_index_at(cursor, input.stride_offset, u8(0), u8(10));
    MoveLocation storage = MoveLocation(u64(input.storage_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(11), storage);
    MoveLocation length = MoveLocation(u64(input.length_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    u64 begin = load_bits(cursor, u8(1), length, false);
    MoveLocation source = MoveLocation(u64(input.source_offset), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    if (input.unit_bytes == 4) {
        cursor = load_bits(begin, u8(0), source, false);
    } else {
        cursor = load_extended(begin, u8(0), source, input.unit_bytes, false);
    }
    MoveLocation target = MoveLocation(0u64, MOVE_MEMORY, u8(11), NO_INDEX, u8(0));
    cursor = store_bits(cursor, target, u8(0), input.unit_bytes);
    cursor = buffer_field_at(cursor, input.stride_offset, u16(0x03), u8(10));
    cursor = tile_stream_advance(cursor, u8(11));
    return tile_counted_back_edge(cursor, begin) - start;
}

u32 tile_slot(TileSlots slots, TileKey key) on cpu {
    return tile_frame_offset(slots.placed, TileKey(key.storage, key.owner, key.byte & 0xfffffffc));
}

TileCollectiveCode tile_collective(ReductionOperator operation, bool exclusive,
    TileCollectiveLayout layout, TileCollectiveField field, ScalarEncoding scalar,
    TileCollectiveInput input, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation source = MoveLocation(u64(input.offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    MoveLocation target = MoveLocation(u64(field.output_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    MoveLocation length = MoveLocation(u64(layout.length_offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    u64 cursor = encode_operand_instruction(start, u16(0x8d), u8(0), true, u8(10), source);
    cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(11), target);
    u64 identity = load_bits(cursor, u8(1), length, false);

    bool wide = scalar.width == 64;
    bool floating = scalar.kind == ScalarKind::Float;
    if (field.identity == 0u64) {
        u16 opcode = floating ? u16(0x570f) : u16(0x31);
        cursor = register_instruction(identity, opcode, u8(0), false, u8(0), u8(0));
    } else {
        cursor = move_immediate(identity, u8(0), field.identity, wide);
        if (floating) {
            cursor = register_instruction(cursor, u16(0x6e0f), u8(0x66), wide, u8(0), u8(0));
        }
    }

    u64 begin = cursor;
    if (exclusive) {
        cursor = tile_collective_store(cursor, scalar, layout.plane_stride);
        cursor = tile_stream_advance(cursor, u8(11));
    }
    u64 accumulate = cursor;
    MoveLocation operand = MoveLocation(0u64, MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    if (wide) {
        MoveLocation high = MoveLocation(u64(input.high_delta), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(2), operand, false);
        cursor = load_bits(cursor, u8(8), high, false);
        cursor = register_instruction(cursor, u16(0xc1), u8(0), true, u8(4), u8(8));
        put_byte(cursor, u8(32));
        cursor = register_instruction(cursor + 1u64, u16(0x09), u8(0), true, u8(8), u8(2));
        operand = move_gpr(u8(2));
        if (floating) {
            cursor = register_instruction(cursor, u16(0x6e0f), u8(0x66), true, u8(1), u8(2));
            operand = packet_register(u8(1));
        }
    }
    cursor = collective_accumulate(cursor, operation, scalar, u8(0), operand);
    cursor = tile_stream_advance(cursor, u8(10));
    u64 fill = tile_counted_back_edge(cursor, begin);
    u64 fill_loop = fill;
    cursor = fill;
    if (!exclusive) {
        fill_loop = load_bits(cursor, u8(1), length, false);
        cursor = tile_collective_store(fill_loop, scalar, layout.plane_stride);
        cursor = tile_stream_advance(cursor, u8(11));
        cursor = tile_counted_back_edge(cursor, fill_loop);
    }
    return TileCollectiveCode(cursor - start, identity - start, begin - start,
        accumulate - start, fill - start, fill_loop - start);
}

void emit_x64_tile_collective(address context, View collective, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.reserve) requires nonzero(host.commit) requires nonzero(host.tile.observe) {
    ScalarValueHost values = host.addresses.values;
    TileSlots slots = host.addresses.tiles;
    TileCollectiveLayout layout = TileCollectiveLayout(host.tile.stack_end, host.addresses.workgroup * 4);
    ReductionOperator operation = ReductionOperator(u32(collective.b));
    bool exclusive = collective.c != 0u64;
    Span words = collective.second;
    usize index = 0u64;
    while (index < collective.first.count) {
        u32 word = unsafe_position<u32>(unsafe_address(address_bits(words.data) + index * words.stride));
        usize result = indexed_pair_word(collective.first, index);
        index += 1u64;

        ScalarEncoding scalar = register_encoding(values.registers, result);
        u64 identity = collective_identity(CollectiveOperation(u32(operation)), scalar.width,
            u32(scalar.kind == ScalarKind::Signed), u32(scalar.kind == ScalarKind::Float));
        u32 offset = tile_private_slot(host.tile.private_slots, TilePrivateKey(TilePrivateSpace::Register, result)).offset;
        TileCollectiveField field = TileCollectiveField(identity, offset, word, result);
        TileKey key = tile_key(slots.tiles, collective.a, word, values.ir);
        u32 low = tile_slot(slots, key);
        u32 high_delta = scalar.width == 64
            ? tile_slot(slots, TileKey(key.storage, key.owner, key.byte + 4)) - low : 0;
        TileCollectiveInput input = TileCollectiveInput(low + key.byte % 4, high_delta);

        NativeCodeBuffer buffer = host.reserve(context, 128u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        TileCollectiveCode encoding = tile_collective(operation, exclusive, layout, field, scalar, input, output);
        host.commit(context, buffer.end + encoding.length);
        observe_tile_collective(context,host.tile,collective.a,buffer.end,layout,encoding,field,input,
            x64_register_scalar(values.registers,result),operation,exclusive);
    }
}

void map_range_detail(MapRangeHost host, u64 start, u64 end, usize index, u32 value,
    ParallelRangeKind kind) on cpu requires nonzero(host.scalar.tile.observe) {
    ParallelMachineRange row=parallel_machine_range(kind);
    if(kind==ParallelRangeKind::Enter || kind==ParallelRangeKind::Exit || kind==ParallelRangeKind::TileBase ||
        kind==ParallelRangeKind::TileInputBoundary){
        row.payload[0]=u64(value);
    }else{
        row.payload[0]=index;row.payload[1]=u64(value);
    }
    host.scalar.tile.observe(host.emitter,start,end,address_of(row));
}

void map_range_part(MapRangeHost host, ParallelRangeKind part, u64 start, u64 end) on cpu
    requires nonzero(host.scalar.tile.observe) {
    ParallelMachineRange row=parallel_machine_range(part);
    host.scalar.tile.observe(host.emitter,start,end,address_of(row));
}

u64 move_tile_base(MapRangeHost host, u32 offset, u64 phase, bool restore) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.tile.observe) {
    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, 24u64);
    MoveLocation memory = MoveLocation(u64(offset), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    MoveLocation index = move_gpr(u8(3));
    address output = unsafe_address(address_bits(buffer.image) + buffer.end);
    MoveEncoding move = copy_scalar_move(restore ? index : memory, restore ? memory : index, 4, false, output);
    u64 end = buffer.end + move.length;
    host.scalar.commit(host.emitter, end);
    ParallelRangeKind part = restore ? ParallelRangeKind::TilePhaseEnter : ParallelRangeKind::TileBase;
    map_range_detail(host, buffer.end, end, usize(phase), offset, part);
    return end;
}

void emit_map_tile_input(MapRangeInput input, MapRangeHost host) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.tile.observe) {
    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, 48u64);
    address output = unsafe_address(address_bits(buffer.image) + buffer.end);
    TileInputBoundaryCode boundary = tile_input_boundary(host.scalar.addresses.workgroup, host.scalar.tile.stack_end, output);
    u64 end = buffer.end + boundary.length;
    u64 skip = buffer.end + boundary.skip_field;
    host.scalar.commit(host.emitter, end);
    map_range_detail(host, buffer.end, end, usize(0), host.scalar.addresses.workgroup, ParallelRangeKind::TileInputBoundary);
    usize index = 0u64;
    usize binding = 0u64;
    u32 word = 0;
    u32 storage_base = 0;
    while (index < input.inputs.count) {
        TileInputFragment item = tile_input_fragment(input.inputs, index);
        u32 aligned = item.byte & 0xfffffffc;
        if (index == 0u64 || item.binding != binding || aligned != word) {
            binding = item.binding;
            word = aligned;
            storage_base = tile_frame_offset(host.scalar.addresses.tiles.placed, TileKey(0u64, binding, word));
        }
        u32 data = u32(binding) * host.scalar.addresses.buffer_bytes;
        u32 storage = storage_base + item.byte % 4;
        u32 bytes = item.unit == BuiltinScalar::U8 ? 1 : (item.unit == BuiltinScalar::U16 ? 2 : 4);
        TileInputCopy copy = TileInputCopy(data, data + host.scalar.addresses.stride_field, item.byte, storage, host.scalar.tile.stack_end, bytes);
        buffer = host.scalar.reserve(host.emitter, 80u64);
        output = unsafe_address(address_bits(buffer.image) + buffer.end);
        end = buffer.end + tile_input_copy(copy, output);
        host.scalar.commit(host.emitter, end);
        ParallelMachineRange row=parallel_machine_range(ParallelRangeKind::TileInputCopy);
        row.payload[0]=binding;
        row.payload[1]=u64(item.byte)|(u64(storage)<<32);
        row.payload[2]=u64(bytes);
        host.scalar.tile.observe(host.emitter,buffer.end,end,address_of(row));
        index += 1u64;
    }
    buffer = host.scalar.reserve(host.emitter, 0u64);
    patch_relative(unsafe_address(address_bits(buffer.image) + skip), skip, buffer.end);
}

void emit_tile_private_values(MapRangeHost host, Span slots, u64 phase, bool restore) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.tile.observe) {
    if (slots.count == 0u64) { return; }
    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, 16u64);
    address output = unsafe_address(address_bits(buffer.image) + buffer.end);
    u64 end = buffer.end + tile_lane_pointer(host.scalar.tile.stack_end + 4, output);
    host.scalar.commit(host.emitter, end);
    map_range_detail(host, buffer.end, end, usize(phase), u32(restore), ParallelRangeKind::TilePrivatePointer);
    u32 stride = host.scalar.addresses.workgroup * 4;
    usize index = 0u64;
    while (index < slots.count) {
        TilePrivateKey slot = tile_private_at(slots, index);
        TileFramePrivateSlot placed = tile_private_slot(host.scalar.tile.private_slots, slot);
        ColorPositions positions = host.scalar.addresses.values.positions;
        MoveLocation location = slot.space == TilePrivateSpace::Register
            ? scalar_position(positions, slot.index) : scalar_local_position(positions, slot.index);
        buffer = host.scalar.reserve(host.emitter, 64u64);
        output = unsafe_address(address_bits(buffer.image) + buffer.end);
        ScalarEncoding scalar = scalar_encoding(u32(placed.scalar));
        TilePrivateCopy copy = TilePrivateCopy(location, scalar, placed.offset, stride, restore);
        end = buffer.end + tile_private_copy(copy, output);
        host.scalar.commit(host.emitter, end);
        ParallelMachineRange row=parallel_machine_range(ParallelRangeKind::TilePrivate);
        row.payload[0]=phase;
        row.payload[1]=u64(restore)|(u64(slot.space==TilePrivateSpace::Local)<<8);
        row.payload[2]=slot.index;
        row.payload[3]=u64(placed.offset)|(u64(placed.scalar)<<32);
        host.scalar.tile.observe(host.emitter,buffer.end,end,address_of(row));
        index += 1u64;
    }
}

void advance_tile_phase(MapRangeHost host, Span saved, u64 phase, u32 base, u64 begin) on cpu
 requires nonzero(host.scalar.reserve)
    requires nonzero(host.scalar.commit) requires nonzero(host.scalar.tile.observe) {
    emit_tile_private_values(host, saved, phase, false);
    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, 32u64);
    address output = unsafe_address(address_bits(buffer.image) + buffer.end);
    u64 end = buffer.end + tile_phase_advance(base, host.scalar.tile.stack_end, buffer.end - begin, output);
    host.scalar.commit(host.emitter, end);
    map_range_detail(host, buffer.end, end, usize(phase), 0, ParallelRangeKind::TilePhaseAdvance);
}
