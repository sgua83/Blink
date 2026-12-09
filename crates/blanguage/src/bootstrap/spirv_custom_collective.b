module bootstrap.spirv_custom_collective;
import bootstrap.ir_dataflow;
import bootstrap.spirv_control;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.type_layout;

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
        address operands = spirv_word_at(values, u64(component.offset / 4));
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
        emit_payload_load(PayloadShape(PayloadAccess::Words, scalar, unit, 1), spirv_word_at(values, index),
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
    SharedAddressWords located = write_shared_addresses(plane, offsets, workspace, spirv_word_at(body, out.words));
    out.words += located.words;
    out.next = located.next;

    address left = spirv_word_at(workspace, u64(count));
    address right = spirv_word_at(workspace, 2u64 * u64(count));
    read_segment_values(out, u, count, workspace, left);
    read_segment_values(out, u, count, own, right);
    if (input.down != 0) {
        out.words += write_summary_words(spirv_word_at(body, out.words), workspace, right, count);
    }
    StageBranch run = stage_open(out, valid);
    return CustomTreeOpen(out.words, out.next, run.run, layer.run, run.end, layer.end);
}

StageWords close_custom_tree(CustomTreeClose input, address own, address left,
    address values, u32 count, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.next);
    if (input.down != 0) {
        out.words += write_summary_words(spirv_word_at(body, out.words), own, values, count);
        stage_close(out, input.merged);
    } else {
        stage_close(out, input.merged);
        for (part in 0..count) {
            u32 value = stage_phi(out, input.uint_type, read_word(values, part), input.from,
                read_word(left, part), input.absent);
            put(values, u64(part), value);
        }
        out.words += write_summary_words(spirv_word_at(body, out.words), own, values, count);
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
    address neighbors = spirv_word_at(workspace, span);
    address left = spirv_word_at(neighbors, span);
    address right = spirv_word_at(left, span);
    address result = spirv_word_at(right, span);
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
        address target = spirv_word_at(workspace, span);
        address locations = spirv_word_at(workspace, 2u64 * span);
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
    out.words += write_summary_words(spirv_word_at(body, out.words), shared, values, count);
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

StageWords custom_scan_write(CustomScanWrite input, address own, address identity,
    u32 words, address fields, u32 field_count, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    u32 u = input.target.u32_type;
    StageBranch write = stage_open(out, input.active);
    if (input.tail != 0) {
        publish_summary_root(out, input.target, input.step, words, own,
            spirv_word_at(workspace, u64(words)), workspace);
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

SummaryRootWords custom_summary_root(CustomSummaryRoot input, address identity,
    u32 words, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.target.next);
    u32 u = input.target.u32_type;
    array<u32,2> writers = stage_collective_writer(out, input.bool_type, input.lane,
        input.active, input.length, input.zero);
    u32 group = input.target.descriptor != 0 ? stage_op(out, 134, u, input.target.index, input.width) : 0;
    StageBranch save = stage_open(out, writers[0]);
    SharedAddress root = SharedAddress(u, input.pointer, input.shared, input.last, 0, words, out.next);
    SharedAddressWords emitted = write_shared_addresses(root, workspace, workspace, spirv_word_at(body, out.words));
    out.words += emitted.words;
    out.next = emitted.next;
    if (input.mode == SummaryRootMode::EmptyCountReset) {
        write_empty_segment_count(out, input.target, writers[1]);
    } else if (input.target.descriptor != 0) {
        PageAddress summary = input.target;
        summary.index = group;
        u64 span = u64(words);
        publish_summary_root(out, summary, input.step, words, workspace,
            spirv_word_at(workspace, span), spirv_word_at(workspace, 2u64 * span));
    }
    if (input.mode == SummaryRootMode::Publish) {
        stage_close(out, save.end);
    } else {
        reset_summary_root(out, save.end, words, input.scope, input.semantics, workspace, identity);
    }
    return SummaryRootWords(out.words, out.next, save.end, group);
}

CollectiveBranch open_custom_segment_finish(CustomSegmentPrefix input, address own,
    address identity, u32 words, address workspace, address body) on cpu {
    StageCursor out = StageCursor(body, 0u64, input.parent.next);
    StageBranch write = stage_open(out, input.active);
    read_segment_values(out, input.parent.u32_type, words, own, workspace);
    address parent = spirv_word_at(workspace, u64(words));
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
    address prefix = spirv_word_at(fields, field_words);
    address target_words = spirv_word_at(prefix, span);
    address locations = spirv_word_at(target_words, span);
    address values = spirv_word_at(locations, location_words);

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
    address preceding = spirv_word_at(slots.work, span);
    address inclusive = spirv_word_at(preceding, span);
    address total = spirv_word_at(inclusive, span);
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
    address pointers = spirv_word_at(slots.work, span);
    segment_summary_addresses(out, target, step, words, pointers);
    out.words += write_summary_words(spirv_word_at(body, out.words), pointers, slots.work, words);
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
    address own = spirv_word_at(fields, field_words);
    address identity = spirv_word_at(own, span);
    address item = spirv_word_at(identity, span);
    address work = spirv_word_at(item, item_words);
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
