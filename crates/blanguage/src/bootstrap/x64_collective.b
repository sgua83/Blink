module bootstrap.x64_collective;
import bootstrap.unwind;
import codec.builtin_type;

u64 compact_disp32(u64 at, u32 instruction, u32 displacement) on cpu {
    put_byte(at, u8(instruction));
    put_byte(at + 1u64, u8(instruction >> 8));
    put_byte(at + 2u64, u8(instruction >> 16));
    write_word(at + 3u64, displacement);
    return at + 7u64;
}

u64 load_range_binding(u64 at, u8 target, u32 offset) on cpu {
    MoveLocation slot = MoveLocation(u64(offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    return encode_operand_instruction(at, u16(0x8b), u8(0), true, target, slot);
}

u64 compact_flag_test(u64 at, u32 word) on cpu {
    u64 immediate = compact_disp32(at, 0xba8341, word); // cmp dword [r10 + word], 0
    put_byte(immediate, u8(0));
    return immediate + 1u64;
}

u64 compact_advance(u64 at, u8 pointer, u8 stride, u32 bytes) on cpu {
    u64 cursor = register_instruction(at, u16(0x03), u8(0), true, pointer, stride);
    cursor = register_instruction(cursor, u16(0x81), u8(0), true, u8(5), pointer);
    write_word(cursor, bytes);
    return cursor + 4u64;
}

u64 copy_record_at(u64 at, u32 bytes) on cpu {
    u64 cursor = at;
    u32 vectors = bytes / 16;
    if (vectors != 0) {
        if (vectors != 1) {
            cursor = move_immediate(cursor, u8(1), u64(vectors), false);
        }
        u64 begin = cursor;
        // movups xmm0,[rsi]; movups [rdi],xmm0; advance both record cursors.
        write_word(cursor, 0x0f06100f);
        write_word(cursor + 4u64, 0x83480711);
        write_word(cursor + 8u64, 0x834810c6);
        put_byte(cursor + 12u64, u8(0xc7));
        put_byte(cursor + 13u64, u8(16));
        cursor += 14u64;
        if (vectors != 1) {
            cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(1), u8(1)); // dec ecx
            u64 again = condition_field(cursor, u8(0x85));
            patch_relative(unsafe_address(again), again - at, begin - at);
            cursor = again + 4u64;
        }
    }
    if ((bytes & 8) != 0) { put_byte(cursor, u8(0x48)); put_byte(cursor + 1u64, u8(0xa5)); cursor += 2u64; }
    if ((bytes & 4) != 0) { put_byte(cursor, u8(0xa5)); cursor += 1u64; }
    if ((bytes & 2) != 0) { put_byte(cursor, u8(0x66)); put_byte(cursor + 1u64, u8(0xa5)); cursor += 2u64; }
    if ((bytes & 1) != 0) { put_byte(cursor, u8(0xa4)); cursor += 1u64; }
    return cursor;
}

const u32 SAVE_R12 = 0x1000;

const u32 SAVE_R12_R13 = 0x3000;

LeafRange leaf_begin(LeafOutput output, u32 saved) on cpu {
    u64 start = address_bits(output.image);
    u64 cursor = start;
    Operation empty = Operation(u8(0), u8(0), u16(0), 0);
    array<Operation,8> operations = array<Operation,8>(empty, empty, empty, empty, empty, empty, empty, empty);
    u64 count = 0u64;
    for (register in 0..16) {
        if ((saved & (u32(1) << register)) != 0) {
            cursor += stack_register(u8(register), false, unsafe_address(cursor));
            address row = unsafe_address(address_bits(address_of(operations)) + count * size_of<Operation>());
            unsafe_position<Operation>(row) = Operation(u8(cursor - start), u8(register), u16(0), 0);
            count += 1u64;
        }
    }
    u64 prolog = cursor - start;
    u64 unwind_bytes = unwind_write(address_of(operations), count, u8(prolog), output.unwind);
    return LeafRange(prolog, unwind_bytes, u32(count * 8u64));
}

u64 leaf_return(u64 at, u32 saved) on cpu {
    put_byte(at, u8(0x31));
    put_byte(at + 1u64, u8(0xc0));
    u64 cursor = at + 2u64;
    u32 register = 16;
    while (register != 0) {
        register -= 1;
        if ((saved & (u32(1) << register)) != 0) {
            cursor += stack_register(u8(register), true, unsafe_address(cursor));
        }
    }
    put_byte(cursor, u8(0xc3));
    return cursor + 1u64;
}

CodeTail collective_leaf(LeafRange layout,u64 end,CollectiveLeafOutput output,u64 identity,Span fields,
    address context,TailReferenceHost references) on cpu
    requires nonzero(references.reserve) requires nonzero(references.publish) {
    u64 base=address_bits(output.range.image);
    u64 function_end=end-base;
    u64 image_end=function_end;
    u64 region_count=0u64;
    if(fields.count!=0u64){
        u64 target=literal_start(function_end);
        if(target!=function_end){
            literal_padding(base,function_end,target);
            tail_region(output.regions,region_count,target,TailRegionKind::Alignment);
            region_count+=1u64;
        }
        write_word(base+target,u32(identity));
        patch_branches(output.range.image,target,fields.data,fields.count);
        write_tail_reference(context,references,target,fields);
        image_end=target+4u64;
        tail_region(output.regions,region_count,image_end,TailRegionKind::Literal);
        region_count+=1u64;
    }
    return CodeTail(image_end,region_count,layout.unwind_bytes,function_end,layout.stack_bytes);
}

extern "C" LeafRange compact_count(u32 flags, u32 stride_offset, u32 flag_word, LeafOutput output) on cpu {
    u32 saved = SAVE_R12;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    u64 cursor = load_range_binding(start, u8(12), flags + stride_offset);
    cursor = compact_disp32(cursor, 0x918b4c, flags); // mov r10,[rcx + flags]
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(1));
    cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(0), u8(0));
    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(8), u8(1));
    u64 end = condition_field(cursor, u8(0x83));
    cursor = compact_flag_test(end + 4u64, flag_word);
    write_word(cursor, 0x0fc2950f); // setne dl; movzx edx,dl
    put_byte(cursor + 4u64, u8(0xb6));
    put_byte(cursor + 5u64, u8(0xd2));
    cursor = register_instruction(cursor + 6u64, u16(0x01), u8(0), false, u8(2), u8(0));
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(12));
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(0), u8(1));
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back - start, begin - start);
    patch_relative(unsafe_address(end), end - start, cursor - start);
    // The fifth argument receives the algorithm output; EAX reports success.
    write_word(cursor, 0x24548b4c);
    write_word(cursor + 4u64, 0x02894100 | (range.stack_bytes + 0x28));
    range.end = leaf_return(cursor + 8u64, saved) - image;
    return range;
}

extern "C" LeafRange compact_scatter(CompactScatter input, LeafOutput output) on cpu {
    u32 saved = (u32(1) << 3) | (u32(1) << 6) | (u32(1) << 7) | SAVE_R12_R13 | (u32(1) << 14) | (u32(1) << 15);
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    u64 cursor = load_range_binding(start, u8(13), input.source + input.stride_offset);
    cursor = load_range_binding(cursor, u8(14), input.target + input.stride_offset);
    cursor = load_range_binding(cursor, u8(15), input.flags + input.stride_offset);
    cursor = compact_disp32(cursor, 0xb18b48, input.source); // rsi = source
    cursor = compact_disp32(cursor, 0xb98b48, input.target); // rdi = destination
    cursor = compact_disp32(cursor, 0x918b4c, input.flags);  // r10 = flags
    cursor = compact_disp32(cursor, 0x918b48, input.prefix); // rdx = range prefix
    MoveLocation prefix = MoveLocation(0u64, MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(0), prefix);
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(14));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(7));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(13));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(6));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(15));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(3));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(8), u8(12));
    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(12), u8(3));
    u64 end = condition_field(cursor, u8(0x83));
    cursor = compact_flag_test(end + 4u64, input.flag_word);
    u64 skip = condition_field(cursor, u8(0x84));
    cursor = copy_record_at(skip + 4u64, input.record_bytes);
    cursor = compact_advance(cursor, u8(6), u8(13), input.record_bytes);
    cursor = compact_advance(cursor, u8(7), u8(14), input.record_bytes);
    u64 next = jump_field(cursor);
    cursor = next + 4u64;
    patch_relative(unsafe_address(skip), skip - start, cursor - start);
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(6), u8(13));
    patch_relative(unsafe_address(next), next - start, cursor - start);
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(15));
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(0), u8(3));
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back - start, begin - start);
    patch_relative(unsafe_address(end), end - start, cursor - start);
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

u64 sort_range_start(u64 at) on cpu {
    // The Win64 u32 argument supplies the low half of the address index.
    return register_instruction(at, u16(0x89), u8(0), false, u8(9), u8(9)); // mov r9d,r9d
}

u64 sort_range_end(u64 at) on cpu {
    u64 cursor = register_instruction(at, u16(0x39), u8(0), false, u8(8), u8(9)); // cmp r9d,r8d
    return condition_field(cursor, u8(0x83));
}

u64 sort_finish_range(u64 at, u64 start, u64 begin, u64 end) on cpu {
    u64 cursor = register_instruction(at, u16(0xff), u8(0), false, u8(0), u8(9)); // inc r9d
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back - start, begin - start);
    patch_relative(unsafe_address(end), end - start, cursor - start);
    return cursor;
}

extern "C" LeafRange sort_key(SortKeyEmission input, LeafOutput output) on cpu {
    u32 saved = SAVE_R12;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    u64 cursor = load_range_binding(start, u8(12), input.stride_offset);
    cursor = load_range_binding(cursor, u8(10), 0); // source record base
    cursor = load_range_binding(cursor, u8(11), 3 * input.buffer_bytes);
    if (input.first != 0) {
        cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
        cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
        cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    }
    u64 begin = sort_range_start(cursor);
    u64 end = sort_range_end(begin);
    cursor = end + 4u64;
    MoveLocation index = MoveLocation(4u64, MOVE_MEMORY, u8(11), u8(9), u8(3));
    MoveLocation key = MoveLocation(u64(input.word), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    if (input.first != 0) {
        cursor = encode_operand_instruction(cursor, u16(0x89), u8(0), false, u8(9), index);
    } else {
        cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(0), index);
        cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
        key.index = u8(0);
    }
    if (input.floating != 0 && input.bytes == 8) {
        MoveLocation high = key;
        high.value += 4u64;
        cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(1), high);
    }
    u16 load = input.bytes == 1 ? u16(0xb60f) : (input.bytes == 2 ? u16(0xb70f) : u16(0x8b));
    cursor = encode_operand_instruction(cursor, load, u8(0), false, u8(0), key);
    // Each radix pass consumes a 32-bit subkey and its original ordinal.
    if (input.bias != 0) {
        put_byte(cursor, u8(0x35)); // xor eax,imm32
        write_word(cursor + 1u64, input.bias);
        cursor += 5u64;
    } else if (input.floating != 0 && input.bytes == 4) {
        write_word(cursor, 0xfac1c289); // mov edx,eax; sar edx,31
        put_byte(cursor + 4u64, u8(31));
        put_byte(cursor + 5u64, u8(0x81)); // or edx,0x80000000
        put_byte(cursor + 6u64, u8(0xca));
        write_word(cursor + 7u64, 0x80000000);
        cursor = register_instruction(cursor + 11u64, u16(0x31), u8(0), false, u8(2), u8(0));
    } else if (input.floating != 0 && input.bytes == 8) {
        put_byte(cursor, u8(0xc1)); // sar ecx,31
        put_byte(cursor + 1u64, u8(0xf9));
        put_byte(cursor + 2u64, u8(31));
        cursor = register_instruction(cursor + 3u64, u16(0x31), u8(0), false, u8(1), u8(0));
    }
    if (input.descending != 0) {
        cursor = register_instruction(cursor, u16(0xf7), u8(0), false, u8(2), u8(0)); // not eax
    }
    MoveLocation row = MoveLocation(0u64, MOVE_MEMORY, u8(11), u8(9), u8(3));
    cursor = encode_operand_instruction(cursor, u16(0x89), u8(0), false, u8(0), row);
    if (input.first != 0) {
        cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(12));
    }
    cursor = sort_finish_range(cursor, start, begin, end);
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

u64 sort_digit(u64 at) on cpu {
    MoveLocation row = MoveLocation(0u64, MOVE_MEMORY, u8(10), u8(9), u8(3));
    u64 cursor = encode_operand_instruction(at, u16(0x8b), u8(0), false, u8(0), row);
    write_word(cursor, 0xe083e8d3); // shr eax,cl; and eax,15
    put_byte(cursor + 4u64, u8(15));
    return cursor + 5u64;
}

u64 sort_shift(u64 at, u32 buffer_bytes) on cpu {
    u64 cursor = load_range_binding(at, u8(2), 4 * buffer_bytes);
    MoveLocation params = MoveLocation(0u64, MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
    return encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(1), params);
}

extern "C" LeafRange sort_histogram(u32 buffer_bytes, LeafOutput output) on cpu {
    u32 saved = 0;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    u64 cursor = load_range_binding(start, u8(10), 2 * buffer_bytes);
    cursor = sort_shift(cursor, buffer_bytes);
    u64 begin = sort_range_start(cursor);
    u64 end = sort_range_end(begin);
    cursor = sort_digit(end + 4u64);
    // Parameter row: shift followed by the range's private counts.
    MoveLocation count = MoveLocation(4u64, MOVE_MEMORY, u8(2), u8(0), u8(2));
    cursor = encode_operand_instruction(cursor, u16(0xff), u8(0), false, u8(0), count);
    cursor = sort_finish_range(cursor, start, begin, end);
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

extern "C" LeafRange sort_scatter(u32 buffer_bytes, LeafOutput output) on cpu {
    u32 saved = u32(1) << 3;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    u64 cursor = load_range_binding(start, u8(10), 2 * buffer_bytes);
    cursor = load_range_binding(cursor, u8(11), 3 * buffer_bytes);
    cursor = sort_shift(cursor, buffer_bytes);
    u64 begin = sort_range_start(cursor);
    u64 end = sort_range_end(begin);
    cursor = sort_digit(end + 4u64);
    MoveLocation bucket = MoveLocation(4u64, MOVE_MEMORY, u8(2), u8(0), u8(2));
    cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(0), bucket);
    MoveLocation next = MoveLocation(0u64, MOVE_MEMORY, u8(0), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), false, u8(3), next);
    cursor = encode_operand_instruction(cursor, u16(0xff), u8(0), false, u8(0), next);
    MoveLocation source = MoveLocation(0u64, MOVE_MEMORY, u8(10), u8(9), u8(3));
    MoveLocation target = MoveLocation(0u64, MOVE_MEMORY, u8(11), u8(3), u8(3));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), true, u8(0), source);
    cursor = encode_operand_instruction(cursor, u16(0x89), u8(0), true, u8(0), target);
    cursor = sort_finish_range(cursor, start, begin, end);
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

extern "C" LeafRange sort_gather(u32 buffer_bytes, u32 stride_offset, u32 record_bytes, LeafOutput output) on cpu {
    u32 saved = (u32(1) << 3) | (u32(1) << 6) | (u32(1) << 7) | SAVE_R12_R13;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    u64 cursor = load_range_binding(start, u8(12), stride_offset);
    cursor = load_range_binding(cursor, u8(13), buffer_bytes + stride_offset);
    cursor = load_range_binding(cursor, u8(10), 0);
    cursor = load_range_binding(cursor, u8(11), buffer_bytes);
    cursor = load_range_binding(cursor, u8(2), 2 * buffer_bytes);
    u64 begin = sort_range_start(cursor);
    u64 end = sort_range_end(begin);
    MoveLocation index = MoveLocation(4u64, MOVE_MEMORY, u8(2), u8(9), u8(3));
    cursor = encode_operand_instruction(end + 4u64, u16(0x8b), u8(0), false, u8(0), index);
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
    MoveLocation source = MoveLocation(0u64, MOVE_MEMORY, u8(10), u8(0), u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(6), source);
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(13));
    MoveLocation target = MoveLocation(0u64, MOVE_MEMORY, u8(11), u8(0), u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(7), target);
    cursor = copy_record_at(cursor, record_bytes);
    cursor = sort_finish_range(cursor, start, begin, end);
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

extern "C" CodeTail reduce_range(ReductionRange input, CollectiveLeafOutput output,
    address context,TailReferenceHost references) on cpu
    requires nonzero(references.reserve) requires nonzero(references.publish) {
    u32 saved = SAVE_R12;
    LeafRange range = leaf_begin(output.range, saved);
    u64 image = address_bits(output.range.image);
    u64 start = image + range.end;
    MoveLocation stride = MoveLocation(u64(input.source + input.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    u64 cursor = encode_operand_instruction(start, u16(0x8b), u8(0), true, u8(12), stride);
    // Keep source address in R10, stride in R12, and range index in ECX.
    MoveLocation source = MoveLocation(u64(input.source), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), true, u8(10), source);
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(1));

    let integer_registers = array<u8,4>(u8(0), u8(2), u8(9), u8(11));
    array<u64,4> fields=array<u64,4>(0u64);
    u64 reference_count = 0u64;
    u32 size = input.scalar.width / 8;
    bool floating = input.scalar.kind == ScalarKind::Float;
    for (component in 0..4) {
        if (component == input.count) { break; }
        if (floating) {
            MoveLocation dst = MoveLocation(0u64, MOVE_XMM, u8(component), NO_INDEX, u8(0));
            MoveLocation src = MoveLocation(input.identity, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
            MoveEncoding value = copy_scalar_move(dst, src, size, false, unsafe_address(cursor));
            if (value.literal_field != 0u64) {
                address field = unsafe_address(address_bits(address_of(fields)) + reference_count * size_of<u64>());
                unsafe_position<u64>(field) = cursor - image + value.literal_field;
                reference_count += 1u64;
            }
            cursor += value.length;
        } else {
            cursor = move_immediate(cursor, integer_registers[component], input.identity, size == 8);
        }
    }

    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(8), u8(1));
    u64 end = condition_field(cursor, u8(0x83));
    cursor = end + 4u64;
    for (component in 0..4) {
        if (component == input.count) { break; }
        u8 register = floating ? u8(component) : integer_registers[component];
        MoveLocation operand = MoveLocation(u64(input.source_word + input.offsets[component]), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = collective_accumulate(cursor, input.operation, input.scalar, register, operand);
    }
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(12));
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(0), u8(1));
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back, begin);
    patch_relative(unsafe_address(end), end, cursor);

    // Return address, four shadow slots and saved R12 precede the result pointer.
    MoveLocation result = MoveLocation(0x28u64 + u64(range.stack_bytes), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(cursor, u16(0x8b), u8(0), true, u8(10), result);
    for (component in 0..4) {
        if (component == input.count) { break; }
        MoveLocation destination = MoveLocation(u64(input.offsets[component]), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        if (floating) {
            cursor = store_float(cursor, destination, u8(component), size == 8);
        } else {
            cursor = store_bits(cursor, destination, integer_registers[component], size);
        }
    }
    return collective_leaf(range,leaf_return(cursor,saved),output,input.identity,
        Span(address_of(fields),reference_count,size_of<u64>()),context,references);
}

u64 segmented_identity(u64 at, ReductionRange values) on cpu {
    bool wide = values.scalar.width == 64;
    u64 cursor = move_immediate(at, u8(0), values.identity, wide);
    for (component in 0..4) {
        if (component == values.count) { break; }
        cursor = register_instruction(cursor, u16(0x6e0f), u8(0x66), wide, u8(component), u8(0));
    }
    return cursor;
}

u64 segmented_store(u64 at, ReductionRange values, u8 base, u32 field) on cpu {
    u64 cursor = at;
    u32 size = values.scalar.width / 8;
    for (component in 0..4) {
        if (component == values.count) { break; }
        MoveLocation destination = MoveLocation(u64(field + values.offsets[component]), MOVE_MEMORY, base, NO_INDEX, u8(0));
        MoveLocation source = MoveLocation(0u64, MOVE_XMM, u8(component), NO_INDEX, u8(0));
        cursor += write_scalar_move(destination, source, size, unsafe_address(cursor));
    }
    return cursor;
}

u64 segmented_accumulate(u64 at, ReductionRange values) on cpu {
    u64 cursor = at;
    bool wide = values.scalar.width == 64;
    bool floating = values.scalar.kind == ScalarKind::Float;
    for (component in 0..4) {
        if (component == values.count) { break; }
        u8 lane = u8(component);
        u8 register = lane;
        if (!floating) {
            cursor = register_instruction(cursor, u16(0x7e0f), u8(0x66), wide, lane, u8(0));
            register = u8(0);
        }
        MoveLocation operand = MoveLocation(u64(values.source_word + values.offsets[component]), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = collective_accumulate(cursor, values.operation, values.scalar, register, operand);
        if (!floating) {
            cursor = register_instruction(cursor, u16(0x6e0f), u8(0x66), wide, lane, u8(0));
        }
    }
    return cursor;
}

extern "C" LeafRange segmented_reduce_range(SegmentedRange input, u32 finish, LeafOutput output) on cpu {
    u32 saved = SAVE_R12_R13;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    ReductionRange values = input.values;
    bool wide = values.scalar.width == 64;
    u32 summary_flag = input.value_words * 4;
    u32 summary_count = summary_flag + 4;
    MoveLocation source_stride = MoveLocation(u64(values.source + values.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    u64 cursor = load_bits(start, u8(12), source_stride, true);
    MoveLocation source = MoveLocation(u64(values.source), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(10), source, true);
    if (finish != 0) {
        MoveLocation target_stride = MoveLocation(u64(input.target + values.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(13), target_stride, true);
        MoveLocation target = MoveLocation(u64(input.target), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(11), target, true);
    }
    // R10 walks source records, R9D holds the logical index, R8D the remaining count.
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    cursor = register_instruction(cursor, u16(0x29), u8(0), false, u8(9), u8(8));
    if (finish != 0) {
        // The existing prefix row holds the incoming value, total length and earlier segment count.
        MoveLocation parameters = MoveLocation(u64(input.parameters), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(2), parameters, true);
        MoveLocation earlier = MoveLocation(u64(summary_count), MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(1), earlier, false);
        MoveLocation extent = MoveLocation(u64(summary_flag), MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x6e0f), u8(0x66), false, u8(4), extent);
        for (component in 0..4) {
            if (component == values.count) { break; }
            MoveLocation prefix = MoveLocation(u64(values.offsets[component]), MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
            cursor = load_float(cursor, u8(component), prefix, wide);
        }
    } else {
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(1), u8(1));
        cursor = register_instruction(cursor, u16(0xef0f), u8(0x66), false, u8(5), u8(5));
        cursor = segmented_identity(cursor, values);
    }

    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(8), u8(8));
    u64 end = condition_field(cursor, u8(0x84));
    cursor = register_instruction(end + 4u64, u16(0x85), u8(0), false, u8(9), u8(9));
    u64 first = condition_field(cursor, u8(0x84));
    MoveLocation head = MoveLocation(u64(input.head_word), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(first + 4u64, u16(0x83), u8(0), false, u8(7), head);
    put_byte(cursor, u8(0));
    u64 no_head = condition_field(cursor + 1u64, u8(0x84));
    cursor = no_head + 4u64;
    patch_relative(unsafe_address(first), first, cursor);
    cursor = segmented_identity(cursor, values);
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(0), u8(1));
    if (finish == 0) {
        cursor = register_instruction(cursor, u16(0x760f), u8(0x66), false, u8(5), u8(5));
    }
    patch_relative(unsafe_address(no_head), no_head, cursor);
    cursor = segmented_accumulate(cursor, values);
    if (finish != 0) {
        // A segment ends at the logical last record or before the next record's head.
        MoveLocation next_index = MoveLocation(1u64, MOVE_MEMORY, u8(9), NO_INDEX, u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), false, u8(0), next_index);
        cursor = register_instruction(cursor, u16(0x7e0f), u8(0x66), false, u8(4), u8(2));
        cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(2), u8(0));
        u64 last = condition_field(cursor, u8(0x84));
        MoveLocation next_head = MoveLocation(u64(input.head_word), MOVE_MEMORY, u8(10), u8(12), u8(0));
        cursor = encode_operand_instruction(last + 4u64, u16(0x83), u8(0), false, u8(7), next_head);
        put_byte(cursor, u8(0));
        u64 not_tail = condition_field(cursor + 1u64, u8(0x84));
        cursor = not_tail + 4u64;
        patch_relative(unsafe_address(last), last, cursor);
        cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(1), u8(0));
        cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(1), u8(0));
        cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(13));
        MoveLocation destination = MoveLocation(0u64, MOVE_MEMORY, u8(11), u8(0), u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(2), destination);
        cursor = segmented_store(cursor, values, u8(2), input.target_word);
        patch_relative(unsafe_address(not_tail), not_tail, cursor);
    }
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(12));
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(0), u8(9));
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(1), u8(8));
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back, begin);
    patch_relative(unsafe_address(end), end, cursor);
    if (finish == 0) {
        // The fifth RangeEntry argument follows the return address, shadow space and saved registers.
        MoveLocation result = MoveLocation(0x28u64 + u64(range.stack_bytes), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(10), result, true);
        cursor = segmented_store(cursor, values, u8(10), 0);
        MoveLocation reset = MoveLocation(u64(summary_flag), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = store_float(cursor, reset, u8(5), false);
        MoveLocation segments = MoveLocation(u64(summary_count), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = store_bits(cursor, segments, u8(1), 4);
    }
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

u64 scan_float_correction(u64 at, ReductionOperator operation, ScalarEncoding scalar, u8 lane, MoveLocation destination) on cpu {
    u64 cursor = register_instruction(at, u16(0x280f), u8(0), false, u8(4), lane);
    if (operation == ReductionOperator::Sum) {
        cursor = collective_accumulate(cursor, operation, scalar, u8(4), destination);
    } else {
        // The first local element has no previous value in this range.
        cursor = register_instruction(cursor, u16(0x39), u8(0), false, u8(9), u8(8));
        u64 first = condition_field(cursor, u8(0x84));
        cursor = collective_accumulate(first + 4u64, operation, scalar, u8(4), destination);
        patch_relative(unsafe_address(first), first, cursor);
    }
    return store_float(cursor, destination, u8(4), scalar.width == 64);
}

extern "C" CodeTail scan_range(ScanRange input, u32 add, CollectiveLeafOutput output,
    address context,TailReferenceHost references) on cpu
    requires nonzero(references.reserve) requires nonzero(references.publish) {
    u32 saved = add != 0 ? SAVE_R12 : SAVE_R12_R13;
    LeafRange range = leaf_begin(output.range, saved);
    u64 image = address_bits(output.range.image);
    u64 start = image + range.end;
    ReductionRange values = input.values;
    bool correction = add != 0;
    u32 size = values.scalar.width / 8;
    bool wide = size == 8;
    bool floating = values.scalar.kind == ScalarKind::Float;
    bool extrema = values.operation == ReductionOperator::Min || values.operation == ReductionOperator::Max;
    u32 binding = correction ? input.target : values.source;
    MoveLocation stride = MoveLocation(u64(binding + values.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    u64 cursor = load_bits(start, u8(12), stride, true);
    MoveLocation current = MoveLocation(u64(binding), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(10), current, true);
    if (correction) {
        MoveLocation parameters = MoveLocation(u64(input.parameters), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(2), parameters, true);
    } else {
        MoveLocation output_stride = MoveLocation(u64(input.target + values.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(13), output_stride, true);
        MoveLocation target = MoveLocation(u64(input.target), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(11), target, true);
    }
    // R8D holds the remaining count. R10 walks the current binding.
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    if (!correction) {
        cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
        cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(13));
        cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(11));
    }
    cursor = register_instruction(cursor, u16(0x29), u8(0), false, u8(9), u8(8));
    array<u8,4> registers = array<u8,4>(u8(0), u8(1), u8(2), u8(9));
    if (correction) { registers = array<u8,4>(u8(0), u8(1), u8(9), u8(11)); }
    array<u64,4> fields=array<u64,4>(0u64);
    u64 reference_count = 0u64;
    u8 prefix = size == 2 ? u8(0x66) : u8(0);
    u16 byte_form = size == 1 ? u16(1) : u16(0);
    for (component in 0..4) {
        if (component == values.count) { break; }
        u8 lane = u8(component);
        if (correction) {
            MoveLocation incoming = MoveLocation(u64(values.offsets[component]), MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
            if (floating) {
                cursor = load_float(cursor, lane, incoming, wide);
            } else {
                cursor = encode_operand_instruction(cursor, u16(0x8b) - byte_form, prefix, wide, registers[component], incoming);
            }
        } else if (!floating) {
            cursor = move_immediate(cursor, registers[component], values.identity, wide);
        } else if (values.operation == ReductionOperator::Sum) {
            cursor = register_instruction(cursor, u16(0x570f), u8(0), false, lane, lane);
        } else {
            MoveLocation dst = MoveLocation(0u64, MOVE_XMM, lane, NO_INDEX, u8(0));
            MoveLocation src = MoveLocation(values.identity, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
            MoveEncoding identity = copy_scalar_move(dst, src, size, false, unsafe_address(cursor));
            if (identity.literal_field != 0u64) {
                address field = unsafe_address(address_bits(address_of(fields)) + reference_count * size_of<u64>());
                unsafe_position<u64>(field) = cursor - image + identity.literal_field;
                reference_count += 1u64;
            }
            cursor += identity.length;
        }
    }
    if (correction && floating && extrema) {
        cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(8), u8(9));
    }
    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(8), u8(8));
    u64 end = condition_field(cursor, u8(0x84));
    cursor = end + 4u64;
    for (component in 0..4) {
        if (component == values.count) { break; }
        u8 lane = u8(component);
        u8 register = registers[component];
        u32 offset = values.offsets[component];
        u8 target_base = correction ? u8(10) : u8(11);
        MoveLocation destination = MoveLocation(u64(input.target_word + offset), MOVE_MEMORY, target_base, NO_INDEX, u8(0));
        if (!correction) {
            MoveLocation source = MoveLocation(u64(values.source_word + offset), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
            if (floating) {
                cursor = store_float(cursor, destination, lane, wide);
                register = lane;
            } else {
                cursor = store_bits(cursor, destination, register, size);
            }
            cursor = collective_accumulate(cursor, values.operation, values.scalar, register, source);
        } else if (floating) {
            cursor = scan_float_correction(cursor, values.operation, values.scalar, lane, destination);
        } else if (extrema) {
            cursor = encode_operand_instruction(cursor, u16(0x8b) - byte_form, prefix, wide, u8(2), destination);
            cursor = collective_accumulate(cursor, values.operation, values.scalar, u8(2), move_gpr(register));
            cursor = store_bits(cursor, destination, u8(2), size);
        } else {
            // Integer sum and bitwise operators update the target field directly.
            u16 opcode = u16(reduction_opcode(values.operation, false)) - u16(2) - byte_form;
            cursor = encode_operand_instruction(cursor, opcode, prefix, wide, register, destination);
        }
    }
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(12));
    if (!correction) { cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(11), u8(13)); }
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(1), u8(8));
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back, begin);
    patch_relative(unsafe_address(end), end, cursor);
    if (!correction) {
        MoveLocation result = MoveLocation(0x28u64 + u64(range.stack_bytes), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(10), result, true);
        for (component in 0..4) {
            if (component == values.count) { break; }
            MoveLocation destination = MoveLocation(u64(values.offsets[component]), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
            if (floating) {
                cursor = store_float(cursor, destination, u8(component), wide);
            } else {
                cursor = store_bits(cursor, destination, registers[component], size);
            }
        }
    }
    return collective_leaf(range,leaf_return(cursor,saved),output,values.identity,
        Span(address_of(fields),reference_count,size_of<u64>()),context,references);
}

extern "C" LeafRange segmented_scan_range(SegmentedScanRange input, u32 add, LeafOutput output) on cpu {
    u32 saved = SAVE_R12_R13;
    LeafRange range = leaf_begin(output, saved);
    u64 image = address_bits(output.image);
    u64 start = image + range.end;
    ScanRange scan = input.scan;
    ReductionRange values = scan.values;
    bool correction = add != 0;
    u32 size = values.scalar.width / 8;
    bool wide = size == 8;
    bool floating = values.scalar.kind == ScalarKind::Float;
    MoveLocation source_stride = MoveLocation(u64(values.source + values.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    u64 cursor = load_bits(start, u8(12), source_stride, true);
    MoveLocation target_stride = MoveLocation(u64(scan.target + values.stride_offset), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(13), target_stride, true);
    MoveLocation source = MoveLocation(u64(values.source), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(10), source, true);
    MoveLocation target = MoveLocation(u64(scan.target), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(11), target, true);
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(12));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(10));
    cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(9), u8(0));
    cursor = register_instruction(cursor, u16(0xaf0f), u8(0), true, u8(0), u8(13));
    cursor = register_instruction(cursor, u16(0x01), u8(0), true, u8(0), u8(11));
    cursor = register_instruction(cursor, u16(0x29), u8(0), false, u8(9), u8(8));
    if (correction) {
        MoveLocation parameters = MoveLocation(u64(scan.parameters), MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(2), parameters, true);
        for (component in 0..4) {
            if (component == values.count) { break; }
            MoveLocation incoming = MoveLocation(u64(values.offsets[component]), MOVE_MEMORY, u8(2), NO_INDEX, u8(0));
            cursor = load_float(cursor, u8(component), incoming, wide);
        }
        if (floating && values.operation != ReductionOperator::Sum) {
            cursor = register_instruction(cursor, u16(0x89), u8(0), false, u8(8), u8(9));
        }
    } else {
        cursor = segmented_identity(cursor, values);
        // R9D records whether the local range reset at a segment head.
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(9), u8(9));
    }

    u64 begin = cursor;
    cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(8), u8(8));
    u64 end = condition_field(cursor, u8(0x84));
    MoveLocation head = MoveLocation(u64(input.head_word), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
    cursor = encode_operand_instruction(end + 4u64, u16(0x83), u8(0), false, u8(7), head);
    put_byte(cursor, u8(0));
    cursor += 1u64;
    u64 head_end = 0u64;
    if (correction) {
        // At a head, the local scan already owns the rest of the range.
        head_end = condition_field(cursor, u8(0x85));
        cursor = head_end + 4u64;
        for (component in 0..4) {
            if (component == values.count) { break; }
            u8 lane = u8(component);
            MoveLocation destination = MoveLocation(u64(scan.target_word + values.offsets[component]), MOVE_MEMORY, u8(11), NO_INDEX, u8(0));
            if (floating) {
                cursor = scan_float_correction(cursor, values.operation, values.scalar, lane, destination);
            } else {
                cursor = register_instruction(cursor, u16(0x7e0f), u8(0x66), wide, lane, u8(0));
                cursor = collective_accumulate(cursor, values.operation, values.scalar, u8(0), destination);
                cursor = store_bits(cursor, destination, u8(0), size);
            }
        }
    } else {
        u64 no_head = condition_field(cursor, u8(0x84));
        cursor = segmented_identity(no_head + 4u64, values);
        cursor = move_immediate(cursor, u8(9), 1u64, false);
        patch_relative(unsafe_address(no_head), no_head, cursor);
        cursor = segmented_store(cursor, values, u8(11), scan.target_word);
        cursor = segmented_accumulate(cursor, values);
    }
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(10), u8(12));
    cursor = register_instruction(cursor, u16(0x03), u8(0), true, u8(11), u8(13));
    cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(1), u8(8));
    u64 back = jump_field(cursor);
    cursor = back + 4u64;
    patch_relative(unsafe_address(back), back, begin);
    patch_relative(unsafe_address(end), end, cursor);
    if (correction) {
        patch_relative(unsafe_address(head_end), head_end, cursor);
    } else {
        MoveLocation result = MoveLocation(0x28u64 + u64(range.stack_bytes), MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
        cursor = load_bits(cursor, u8(10), result, true);
        cursor = segmented_store(cursor, values, u8(10), 0);
        MoveLocation reset = MoveLocation(u64(input.value_words * 4), MOVE_MEMORY, u8(10), NO_INDEX, u8(0));
        cursor = store_bits(cursor, reset, u8(9), 4);
    }
    range.end = leaf_return(cursor, saved) - image;
    return range;
}

const u32 RANGE_BUFFER = 20;

const u32 RANGE_SORT_KEY = 42;

u32 range_record_stride(RangeSource source, usize binding) on cpu
    requires nonzero(source.ir.inspect) {
    Span buffers = source.buffers;
    address buffer = unsafe_address(address_bits(buffers.data) + binding * buffers.stride);
    return u32(source.ir.inspect(Node(buffer, RANGE_BUFFER)).a);
}

ScalarEncoding range_scalar(View scalar) on cpu {
    bool floating = scalar.tag == u32(BuiltinScalar::F32) || scalar.tag == u32(BuiltinScalar::F64);
    ScalarKind kind = floating ? ScalarKind::Float : (scalar.c != 0u64 ? ScalarKind::Signed : ScalarKind::Unsigned);
    if (scalar.tag == u32(BuiltinScalar::Bool)) { kind = ScalarKind::Boolean; }
    return ScalarEncoding(kind, u32(scalar.b));
}

u32 range_words(usize bytes) on cpu {
    return u32((bytes + 3u64) / 4u64);
}

ReductionRange reduction_range_input(View operation, View type, RangeSource source) on cpu
    requires nonzero(source.ir.inspect) {
    ScalarEncoding scalar = range_scalar(type);
    u32 operator = source.ir.inspect(operation.right).tag;
    u64 identity = collective_identity(CollectiveOperation(operator), scalar.width,
        u32(scalar.kind == ScalarKind::Signed), u32(scalar.kind == ScalarKind::Float));
    array<u32,4> offsets = array<u32,4>(0);
    u32 index = 0;
    while (index < 4 && u64(index) < operation.first.count) {
        address component = unsafe_address(address_bits(operation.first.data) + u64(index) * operation.first.stride);
        offsets[index] = u32(source.ir.inspect(Node(component, N_COMPONENT)).a);
        index += 1;
    }
    return ReductionRange(identity, scalar, u32(operation.a) * source.buffer_bytes,
        source.stride_field, u32(operation.c), ReductionOperator(operator), u32(operation.first.count), offsets);
}

CodeTail plain_range(LeafRange range) on cpu {
    return CodeTail(range.end,0u64,range.unwind_bytes,range.end,range.stack_bytes);
}

CollectiveLeafOutput reserve_range_leaf(RangeLeafStorage storage,u64 body,u64 regions) on cpu
    requires nonzero(storage.reserve) {
    return storage.reserve(storage.context,body+16u64,regions);
}

CodeTail builtin_range_body(View operation, RangeSource source, RangeEntry entry, usize key,
    RangeLeafStorage storage) on cpu requires nonzero(source.ir.inspect) requires nonzero(storage.reserve)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish) {
    if (entry == RangeEntry::Reduce) {
        ReductionRange input = reduction_range_input(operation, source.ir.inspect(operation.left), source);
        return reduce_range(input, reserve_range_leaf(storage,263u64,2u64),storage.context,storage.references);
    }
    if (entry == RangeEntry::Scan || entry == RangeEntry::ScanAdd ||
        entry == RangeEntry::SegmentedReduce || entry == RangeEntry::SegmentedFinish) {
        View type = source.ir.inspect(operation.left);
        ReductionRange values = reduction_range_input(operation, type, source);
        u32 target = u32(operation.b) * source.buffer_bytes;
        u32 target_word = u32(operation.d);
        u32 parameters = u32(source.buffers.count) * source.buffer_bytes;
        if (entry == RangeEntry::SegmentedReduce || entry == RangeEntry::SegmentedFinish) {
            u32 head = unsafe_position<u32>(operation.second.data);
            SegmentedRange input = SegmentedRange(values, target, target_word, parameters, head, range_words(type.a));
            return plain_range(segmented_reduce_range(input, u32(entry == RangeEntry::SegmentedFinish),
                reserve_range_leaf(storage,512u64,0u64).range));
        }
        ScanRange scan = ScanRange(values, target, target_word, parameters);
        u32 add = u32(entry == RangeEntry::ScanAdd);
        if (operation.second.count != 0u64) {
            SegmentedScanRange input = SegmentedScanRange(scan, unsafe_position<u32>(operation.second.data), range_words(type.a));
            return plain_range(segmented_scan_range(input, add, reserve_range_leaf(storage,512u64,0u64).range));
        }
        return scan_range(scan, add, reserve_range_leaf(storage,519u64,2u64),storage.context,storage.references);
    }
    if (entry == RangeEntry::Compact) {
        return plain_range(compact_count(u32(operation.c) * source.buffer_bytes, source.stride_field,
            u32(operation.d), reserve_range_leaf(storage,96u64,0u64).range));
    }
    if (entry == RangeEntry::CompactScatter) {
        CompactScatter input = CompactScatter(u32(operation.a) * source.buffer_bytes,
            u32(operation.b) * source.buffer_bytes, u32(operation.c) * source.buffer_bytes,
            u32(source.buffers.count) * source.buffer_bytes, source.stride_field, u32(operation.d),
            range_record_stride(source, operation.a));
        return plain_range(compact_scatter(input, reserve_range_leaf(storage,224u64,0u64).range));
    }
    if (entry == RangeEntry::SortHistogram) {
        return plain_range(sort_histogram(source.buffer_bytes, reserve_range_leaf(storage,96u64,0u64).range));
    }
    if (entry == RangeEntry::SortScatter) {
        return plain_range(sort_scatter(source.buffer_bytes, reserve_range_leaf(storage,128u64,0u64).range));
    }
    if (entry == RangeEntry::SortGather) {
        return plain_range(sort_gather(source.buffer_bytes, source.stride_field, range_record_stride(source, operation.a),
            reserve_range_leaf(storage,192u64,0u64).range));
    }
    Span keys = operation.second;
    address row = unsafe_address(address_bits(keys.data) + key * keys.stride);
    View field = source.ir.inspect(Node(row, RANGE_SORT_KEY));
    ScalarEncoding scalar = range_scalar(field);
    u32 bias = scalar.kind == ScalarKind::Signed ? u32(1u64 << u64(scalar.width - 1)) : 0;
    SortKeyEmission sort = SortKeyEmission(source.buffer_bytes, source.stride_field, u32(field.a), scalar.width / 8,
        bias, u32(scalar.kind == ScalarKind::Float), u32(field.d), u32(entry == RangeEntry::Sort));
    return plain_range(sort_key(sort, reserve_range_leaf(storage,160u64,0u64).range));
}

void emit_builtin_range_entry(RangeSource source, RangeEntry entry, usize key, RangeLeafStorage storage)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(storage.reserve) requires nonzero(storage.complete)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish) {
    if (entry == RangeEntry::SortHistogram) {
        storage.complete(storage.context,plain_range(sort_histogram(source.buffer_bytes,reserve_range_leaf(storage,96u64,0u64).range)));
    } else if (entry == RangeEntry::SortScatter) {
        storage.complete(storage.context,plain_range(sort_scatter(source.buffer_bytes,reserve_range_leaf(storage,128u64,0u64).range)));
    } else {
        storage.complete(storage.context,builtin_range_body(source.ir.inspect(source.operation),source,entry,key,storage));
    }
}

CustomSource custom_range_source(View operation,RangeEntry entry) on cpu {
    address head=operation.second.count!=0u64 ? operation.second.data : address();
    return CustomSource(operation.left.data,head,operation.c,u32(operation.d),u32(entry==RangeEntry::CustomSegmentedReduce));
}

CustomSource resolve_custom_range_source(RangeSource source,CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect) {
    View operation=source.ir.inspect(source.operation);
    RangeEntry entry=RangeEntry(operation.tag);
    bool supported=(entry==RangeEntry::CustomReduce && pass==CpuRangePass::ReduceTail)
        || (entry==RangeEntry::CustomScan && (pass==CpuRangePass::ScanPrefix || pass==CpuRangePass::ScanAdd))
        || (entry==RangeEntry::CustomSegmentedReduce && (pass==CpuRangePass::SegmentPrefix || pass==CpuRangePass::SegmentFinish));
    if(!supported){return CustomSource(address(),address(),0u64,0,0);}
    return custom_range_source(operation,entry);
}

void complete_builtin_range(View operation, RangeSource source, RangeEntry entry, usize key,
    RangeLeafStorage storage, address destination) on cpu
    requires nonzero(source.ir.inspect) requires nonzero(storage.reserve) requires nonzero(storage.complete)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish) {
    let output=RangeLeafStorage(destination,storage.reserve,storage.complete,storage.references);
    output.complete(destination,builtin_range_body(operation,source,entry,key,output));
}

void publish_builtin_range(View operation,RangeSource source,RangeEntry entry,usize key,address slot,RangeSink sink) on cpu
    requires nonzero(source.ir.inspect) requires nonzero(sink.leaf.reserve) requires nonzero(sink.leaf.complete)
    requires nonzero(sink.leaf.references.reserve) requires nonzero(sink.leaf.references.publish) requires nonzero(sink.entry) {
    complete_builtin_range(operation,source,entry,key,sink.leaf,sink.entry(slot));
}

void publish_cpu_stage(RangeSink sink,CpuStageKind kind,u32 result,usize words,usize source,usize target) on cpu
    requires nonzero(sink.stage.move_code) requires nonzero(sink.stage.move_initializers)
    requires nonzero(sink.stage.put_continuation) {
    write_cpu_stage(CpuStageFields(kind,result,words,source,target,sink.code),sink.stage);
}

void emit_range_entries(RangeSource source, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(sink.leaf.reserve) requires nonzero(sink.leaf.complete)
    requires nonzero(sink.leaf.references.reserve) requires nonzero(sink.leaf.references.publish)
    requires nonzero(sink.entry) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.move_code)
    requires nonzero(sink.stage.move_initializers) requires nonzero(sink.stage.put_continuation) {
    bool complete=sink.stage.output!=address();
    View operation = source.ir.inspect(source.operation);
    RangeEntry entry = RangeEntry(operation.tag);
    CpuCodeSlots slots = sink.code.entries;
    if (entry == RangeEntry::Map) {
        bool emitted = sink.map(sink.context,slots.first) != 0;
        if (emitted && complete) { publish_cpu_stage(sink,CpuStageKind::Element,0,0u64,0u64,0u64); }
        return;
    }
    if (entry == RangeEntry::Sort) {
        usize key = operation.second.count - 1u64;
        if (!complete) {
            publish_builtin_range(operation,source,entry,key,slots.first,sink);
            return;
        }
        complete_builtin_range(operation,source,entry,key,sink.leaf,sink.initialize(sink.code.initialize));
        while (key != 0u64) {
            key -= 1u64;
            complete_builtin_range(operation,source,RangeEntry::SortKey,key,sink.leaf,sink.initialize(sink.code.initialize));
        }
        publish_builtin_range(operation,source,RangeEntry::SortHistogram,0u64,slots.first,sink);
        publish_builtin_range(operation,source,RangeEntry::SortScatter,0u64,slots.second,sink);
        publish_builtin_range(operation,source,RangeEntry::SortGather,0u64,slots.third,sink);
        publish_cpu_stage(sink,CpuStageKind::Sort,0,0u64,operation.a,operation.b);
        return;
    }
    if (entry == RangeEntry::CustomReduce || entry == RangeEntry::CustomScan || entry == RangeEntry::CustomSegmentedReduce) {
        bool counted = entry == RangeEntry::CustomSegmentedReduce;
        CustomSource values = custom_range_source(operation,entry);
        CpuRangePass main = entry == RangeEntry::CustomReduce ? CpuRangePass::Reduce :
            (counted ? CpuRangePass::SegmentReduce : CpuRangePass::Scan);
        if (sink.custom(sink.context,values,main,slots.first) == 0 || !complete) { return; }
        usize words = usize(range_words(source.ir.inspect(operation.left).b));
        if (entry == RangeEntry::CustomReduce) {
            if (sink.custom(sink.context,values,CpuRangePass::ReduceTail,slots.second) != 0) {
                publish_cpu_stage(sink,CpuStageKind::ReductionTail,1,words,0u64,0u64);
            }
        } else {
            CpuRangePass prefix = counted ? CpuRangePass::SegmentPrefix : CpuRangePass::ScanPrefix;
            if (sink.custom(sink.context,values,prefix,slots.second) == 0) { return; }
            CpuRangePass apply = counted ? CpuRangePass::SegmentFinish : CpuRangePass::ScanAdd;
            if (sink.custom(sink.context,values,apply,slots.third) != 0) {
                words += counted ? 2u64 : operation.second.count;
                publish_cpu_stage(sink,CpuStageKind::Scan,1,words,operation.a,operation.b);
            }
        }
        return;
    }
    publish_builtin_range(operation,source,entry,0u64,slots.first,sink);
    if (!complete) { return; }
    if (entry == RangeEntry::Compact) {
        publish_builtin_range(operation,source,RangeEntry::CompactScatter,0u64,slots.second,sink);
        publish_cpu_stage(sink,CpuStageKind::CompactScatter,1,1u64,0u64,0u64);
        return;
    }
    usize words = usize(range_words(source.ir.inspect(operation.left).a));
    if (entry == RangeEntry::SegmentedReduce) {
        publish_builtin_range(operation,source,RangeEntry::SegmentedFinish,0u64,slots.second,sink);
        publish_cpu_stage(sink,CpuStageKind::SegmentedFinish,1,words+2u64,0u64,0u64);
    } else if (entry == RangeEntry::Scan) {
        publish_builtin_range(operation,source,RangeEntry::ScanAdd,0u64,slots.second,sink);
        publish_cpu_stage(sink,CpuStageKind::ScanAdd,1,words+operation.second.count,0u64,0u64);
    } else {
        publish_cpu_stage(sink,CpuStageKind::Element,1,words,0u64,0u64);
    }
}
