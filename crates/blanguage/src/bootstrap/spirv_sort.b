module bootstrap.spirv_sort;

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

u32 sort_ballot(inout StageCursor out, u32 ty, u32 vector, u32 scope, u32 predicate) on cpu {
    u32 vote = stage_op(out, 339, vector, scope, predicate);
    return stage_op(out, 81, ty, vote, 0);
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
            DispatchValue written = encode_dispatch_grid(indices.grid, count, out.next, spirv_word_at(out.body, out.words));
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
