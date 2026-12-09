module bootstrap.spirv_collective;
import bootstrap.ir_dataflow;
import bootstrap.spirv_ops;
import codec.type_layout;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";

u32 stage_group_remaining(inout StageCursor out, u32 uint_type, u32 index, u32 lane, u32 count) on cpu {
    u32 begin = stage_op(out, 130, uint_type, index, lane);
    return stage_op(out, 130, uint_type, count, begin);
}

void group_remaining(address body, u32 uint_type, u32 index, u32 lane, u32 count, u32 first) on cpu {
    StageCursor out = StageCursor(body, 0u64, first);
    stage_group_remaining(out, uint_type, index, lane, count);
}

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
            left = spirv_word_at(own, 2u64 * u64(index));
        } else {
            tree_node_address(out, component, input.uint_type, other, left);
        }
        u32 a = read_stage_payload(out, payload, left, shifts);
        if (!reduction && local_slots) {
            right = spirv_word_at(own, 2u64 * u64(index));
        } else {
            tree_node_address(out, component, input.uint_type, reduction ? other : node, right);
        }
        u32 b = read_stage_payload(out, payload, right, shifts);
        bool reverse = input.down != 0 && component.operation != CollectiveOperation::Sum;
        CollectivePair pair = CollectivePair(component.operation, component.scalar, component.raw_type,
            component.value_type, input.bool_type, reverse ? b : a, reverse ? a : b, out.next);
        CollectiveWords combined = collective_pair(pair, spirv_word_at(out.body, out.words), spirv_word_at(decorations, decorated));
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
    PhysicalAddress record = physical_page_address(page, spirv_word_at(out.body, out.words), out.next);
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
    address values = spirv_word_at(workspace, 2u64 * u64(count));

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
        address own = spirv_word_at(workspace, u64(slot));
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
            spirv_word_at(decorations, decorated));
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
        TreeWords words = stage_tree_layer(out, layer, 0, components, count, pointers, spirv_word_at(decorations, decorated));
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
        spirv_word_at(decorations, decorated));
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
    PhysicalAddress prefix = physical_page_address(parent, spirv_word_at(body, out.words), out.next);
    out.words += prefix.words;
    PhysicalAddress target = physical_page_address(input.target, spirv_word_at(body, out.words), prefix.next);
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
        CollectiveWords merged = collective_pair(pair, spirv_word_at(body, out.words), spirv_word_at(decorations, decorated));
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
        u32 a = read_stage_payload(out, payload, spirv_word_at(left, u64(field.word)), shift_slots);
        u32 b = read_stage_payload(out, payload, spirv_word_at(right, u64(field.word)), shift_slots);
        CollectivePair pair = CollectivePair(input.operation, field.scalar, field.raw_type, field.value_type,
            input.bool_type, a, b, out.next);
        CollectiveWords merged = collective_pair(pair, spirv_word_at(body, out.words), spirv_word_at(decorations, decorated));
        out.words += merged.body;
        out.next = merged.next;
        decorated += merged.decorations;
        u32 tail = stage_select(out, field.raw_type, starts, b, merged.value);
        payload.next = out.next;
        PayloadWrite words = payload_write(payload, tail, address(), shift_slots,
            spirv_word_at(values, u64(field.word)), spirv_word_at(body, out.words));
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
    SharedAddressWords emitted = write_shared_addresses(plane, offsets, pointers, spirv_word_at(out.body, out.words));
    out.words += emitted.words;
    out.next = emitted.next;
}

void read_segment_values(inout StageCursor out, u32 type_id, u32 words, address pointers, address values) on cpu {
    out.words += read_summary_words(spirv_word_at(out.body, out.words), type_id, out.next, pointers, words);
    for (part in 0..words) {
        put(values, u64(part), out.next + part);
    }
    out.next += words;
}

u64 segment_tree(inout StageCursor out, SegmentGroup input, u32 remaining, bool down,
    address levels, address fields, u32 count, address workspace, address decorations) on cpu {
    u32 words = input.merge.value_words + 1 + input.merge.counted;
    u64 span = u64(words);
    address a_ptr = spirv_word_at(workspace, span);
    address b_ptr = spirv_word_at(workspace, 2u64 * span);
    address a = spirv_word_at(workspace, 3u64 * span);
    address b = spirv_word_at(workspace, 4u64 * span);
    address merged = spirv_word_at(workspace, 5u64 * span);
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
            merged, spirv_word_at(decorations, decorated));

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
            out.words += write_summary_words(spirv_word_at(out.body, out.words), a_ptr, b, words);
        }
        out.words += write_summary_words(spirv_word_at(out.body, out.words), b_ptr, merged, words);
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
    PayloadWrite located = summary_addresses(request, step, pointers, words, spirv_word_at(out.body, out.words));
    out.words += located.words;
    out.next = located.next;
}

void read_segment_summary(inout StageCursor out, PageAddress source, u32 step, u32 words,
    address pointers, address values) on cpu {
    segment_summary_addresses(out, source, step, words, pointers);
    read_segment_values(out, source.u32_type, words, pointers, values);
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
    address target_ptrs = spirv_word_at(workspace, span);
    address prefix = spirv_word_at(workspace, 2u64 * span);
    address target = spirv_word_at(workspace, 3u64 * span);
    address merged = spirv_word_at(workspace, 4u64 * span);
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

    out.words += write_summary_words(spirv_word_at(body, out.words), target_ptrs, merged, words);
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

void segment_source(inout StageCursor out, SegmentGroup input, address fields, u32 count,
    address words) on cpu {
    address body = out.body;
    PhysicalAddress record = physical_page_address(input.source, spirv_word_at(body, out.words), out.next);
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
    PhysicalAddress record = physical_page_address(row, spirv_word_at(out.body, out.words), out.next);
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
    out.words += write_summary_words(spirv_word_at(out.body, out.words), pointers, values, words);
}

void write_empty_segment_count(inout StageCursor out, PageAddress counter, u32 empty) on cpu {
    StageBranch zero = stage_open(out, empty);
    write_segment_count(out, counter, counter.zero);
    stage_close(out, zero.end);
}

void reset_summary_root(inout StageCursor out, u32 end, u32 words, u32 scope, u32 semantics,
    address root, address identity) on cpu {
    out.words += write_summary_words(spirv_word_at(out.body, out.words), root, identity, words);
    stage_close(out, end);
    stage_barrier(out, scope, semantics);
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

TreeWords segment_finish(inout StageCursor out, SegmentGroup input, u32 group, address fields,
    address storage, u32 field_count, address exclusive, address item, address identity,
    address workspace, address decorations) on cpu {
    StageBranch write = stage_open(out, input.active);
    u32 words = input.merge.value_words + 1 + input.merge.counted;
    address prefix = spirv_word_at(workspace, u64(words));
    address total = spirv_word_at(workspace, 2u64 * u64(words));
    u64 decorated = merge_segment(out, input.merge, fields, field_count, exclusive, item, workspace, decorations);

    PageAddress parent = segment_page(input.source, input.summary, group, 0);
    u32 joined = segment_prefix(out, parent, input.merge.bool_type, write.run, input.step, words, identity, prefix);
    decorated += merge_segment(out, input.merge, fields, field_count, prefix, workspace, total,
        spirv_word_at(decorations, decorated));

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
    address pointers = spirv_word_at(workspace, span);
    address values = spirv_word_at(workspace, 4u64 * span);
    address item = spirv_word_at(workspace, 6u64 * span);
    address own = spirv_word_at(workspace, 7u64 * span);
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
    out.words += write_summary_words(spirv_word_at(body, out.words), own, item, words);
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
        root = spirv_word_at(workspace, 2u64 * span);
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
        spirv_word_at(decorations, decorated));
    read_segment_values(out, u, words, own, values);

    if (tail) {
        StageBranch write = stage_open(out, input.active);
        PageAddress target = segment_page(input.source, input.target, input.source.index, 0);
        segment_summary_addresses(out, target, input.step, words, pointers);
        out.words += write_summary_words(spirv_word_at(body, out.words), pointers, values, words);
        stage_close(out, write.end);
        return TreeWords(out.words, decorated, out.next, write.end);
    }
    if (finish) {
        TreeWords result = segment_finish(out, input, group, fields, target_fields, field_count, values,
            item, identity, workspace, spirv_word_at(decorations, decorated));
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
    return unsafe_position<u32>(spirv_word_at(bindings.descriptors, index));
}

SegmentMerge segment_merge(SegmentLayout layout, u32 value_words, ScalarHost host) on cpu {
    u32 zero = shader_constant(host.streams, BuiltinScalar::U32, 0u64);
    return SegmentMerge(layout.operation, shader_scalar_id(host.streams, BuiltinScalar::U32),
        shader_scalar_id(host.streams, BuiltinScalar::Bool), zero, value_words, layout.counted);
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
    address workspace = spirv_word_at(fields, field_words);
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
    address source_fields = spirv_word_at(fields, field_words);
    address target_fields = spirv_word_at(source_fields, source_words);
    address identity = spirv_word_at(target_fields, target_words);
    address workspace = spirv_word_at(identity, span);
    address levels = spirv_word_at(workspace, 8u64 * span);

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
    address fields = spirv_word_at(components, tree_words);
    address values = spirv_word_at(fields, field_words);
    address levels = spirv_word_at(values, 4u64 * count);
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
    return unsafe_position<u32>(spirv_word_at(bindings.descriptors, index));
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
