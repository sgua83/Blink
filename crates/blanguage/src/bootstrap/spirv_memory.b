module bootstrap.spirv_memory;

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
    PhysicalAddress from = physical_page_address(source, spirv_word_at(body, start), out.next);
    PhysicalAddress to = physical_page_address(target, spirv_word_at(body, start + from.words), from.next);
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
        address_of(shifts[0]), spirv_word_at(body, out.words));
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

PageInputs block_dataset_page(PageInputs paging, address streams, usize binding) on cpu {
    PageInputs input = paging;
    input.descriptor = block_register(unsafe_position<ShaderStreams>(streams).resources.data, binding);
    return input;
}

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
    PageAddressResult result = page_address(request, step, spirv_word_at(out.body, out.words));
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

void stage_barrier(inout StageCursor out, u32 scope, u32 semantics) on cpu {
    out.words = workgroup_barrier(out.body, out.words, scope, semantics);
}

void tree_node_address(inout StageCursor out, TreeComponent component, u32 uint_type,
    u32 node, address pointers) on cpu {
    SharedAddress request = SharedAddress(uint_type, component.pointer_type, component.shared,
        node, component.scale, component.count, out.next);
    SharedAddressWords result = shared_addresses(request, pointers, spirv_word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
}

u32 read_stage_payload(inout StageCursor out, PayloadEmission input, address pointers, address shifts) on cpu {
    PayloadEmission request = input;
    request.next = out.next;
    PayloadRead result = payload_read(request, pointers, shifts, spirv_word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
    return result.value;
}

void write_stage_payload(inout StageCursor out, PayloadEmission input, u32 value, address pointers, address shifts) on cpu {
    PayloadEmission request = input;
    request.next = out.next;
    PayloadWrite result = payload_write(request, value, pointers, shifts, address(), spirv_word_at(out.body, out.words));
    out.words += result.words;
    out.next = result.next;
}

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
