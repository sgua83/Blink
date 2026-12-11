module bootstrap.x64_instruction;
import bootstrap.ir_dataflow;
import bootstrap.scalar_values;
import bootstrap.unwind;
import bootstrap.x64_body;
import bootstrap.x64_packet;
import bootstrap.x64_storage;
import codec.builtin_type;

// Offsets are relative to RSP after the prologue. Indirect results use the saved address slot.
struct FunctionFrame { u64 bytes; u64 home; u64 result; u64 stack; ResultLocation result_location; };

struct FunctionReturn { u64 length; u64 value_length; u64 literal; u64 literal_field; };

FunctionFrame function_frame(u64 data_end, AbiType result, u32 flags) on cpu {
    ResultLocation location = abi_result_location(result, (flags & 1) != 0);
    bool hidden = location == ResultLocation::Indirect;
    bool scratch = (flags & 2) != 0;
    u64 result_at = 0u64;
    if (hidden) { result_at = (data_end + 7u64) & ~7u64; }
    u64 data_bytes = data_end + (hidden ? 8u64 : 0u64);
    u64 bytes = align_frame_bytes(data_bytes);
    if (!scratch && bytes != 0u64) { bytes += 8u64; }
    u64 home = bytes + (scratch ? 16u64 : 8u64);
    return FunctionFrame(bytes, home, result_at, bytes + (scratch ? 8u64 : 0u64), location);
}

// The register prefix survives frame setup as part of this one prologue.
struct HomeParameter { u64 index; AbiType abi; };

u64 move_reference_parameter(u64 start, u32 home, Span registers, AbiOperands operands) on cpu {
    u64 cursor = start;
    // The ABI passes one address. The function IR holds its low and high words.
    for (word in 0..2) {
        usize reg = indexed_pair_word(registers, u64(word));
        ScalarEncoding scalar = scalar_encoding(u32(x64_register_scalar(operands.registers, reg)));
        MoveLocation field = abi_call_home(u64(home + word * 4));
        cursor += read_scalar_move(scalar_position(operands.positions, reg), field,
            scalar.width / 8, scalar.kind == ScalarKind::Signed, scalar.kind == ScalarKind::Boolean,
            unsafe_address(cursor));
    }
    return cursor;
}

Node parameter_at(Span parameters, u64 index) on cpu {
    return unsafe_position<Node>(unsafe_address(address_bits(parameters.data) + index * parameters.stride));
}

void publish_function_range(address context, cfn<void,address,address,u32> publish, u64 start, u64 end, u64 index, u64 position, FunctionRangeKind kind) on cpu
    requires nonzero(publish) {
    AbiRecord row = AbiRecord(start, end, array<u64,9>(position, index, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64), u32(kind), 0, 0);
    u32 has_parameter = u32(kind == FunctionRangeKind::Home || kind == FunctionRangeKind::Input);
    publish(context, address_of(row), has_parameter);
}

u64 move_function_parameter(address context, u64 index, u64 slot, u64 home, inout u64 first,
    AbiType abi, Span inputs, AbiOperands operands, cfn<void,address,address,u32> publish,
    u64 image, u64 start) on cpu requires nonzero(publish) {
    usize count = abi.value ? abi.components.count : usize(2);
    Span registers = Span(unsafe_address(address_bits(inputs.data) + first * u64(inputs.stride)), count, inputs.stride);
    u32 argument_home = u32(home + abi_slot_home(0u64, slot));
    u64 cursor;
    if (abi.value) {
        AbiValue value = AbiValue(abi.components, registers, 0u64, 0u64);
        AbiMemoryMode mode = abi_indirect(abi.size, abi.alignment)
            ? AbiMemoryMode::IndirectParameter : AbiMemoryMode::StackLoad;
        cursor = abi_call_value_at(image + start, argument_home, value, mode, operands) - image;
    } else {
        cursor = move_reference_parameter(image + start, argument_home, registers, operands) - image;
    }
    publish_function_range(context, publish, start, cursor, index, slot, FunctionRangeKind::Input);
    first += u64(count);
    return cursor;
}

FrameEntry function_prologue(address context, Span parameters, FunctionFrame frame,
    u32 flags, FrameOutput output, FrameSaveLayout storage, Span inputs, AbiOperands operands,
    Host ir, cfn<void,address,address,u32> publish) on cpu
    requires nonzero(ir.inspect) requires nonzero(publish) {
    u64 count = parameters.count;
    u64 image = address_bits(output.code);
    u64 cursor = 0u64;
    bool hidden = frame.result_location == ResultLocation::Indirect;
    if (hidden) {
        cursor = argument_register(u8(0), 0, true, output.code);
        publish_function_range(context, publish, 0u64, cursor, 0u64, 0u64, FunctionRangeKind::HiddenHome);
    }
    u64 first_slot = hidden ? 1u64 : 0u64;
    HomeParameter empty = HomeParameter(0u64, abi_type(Node(address(), 0), ir));
    array<HomeParameter,4> homes = array<HomeParameter,4>(empty, empty, empty, empty);
    u64 slot = first_slot;
    u64 index = 0u64;
    while (index < count && slot < 4u64) {
        AbiType abi = abi_type(parameter_at(parameters, index), ir);
        if (abi_has_slot(abi)) {
            homes[u32(slot)] = HomeParameter(index, abi);
            u64 end = cursor + argument_register(u8(slot), abi_float_width(abi.name), true, unsafe_address(image + cursor));
            publish_function_range(context, publish, cursor, end, index, slot, FunctionRangeKind::Home);
            cursor = end;
            slot += 1u64;
        }
        index += 1u64;
    }
    FramePrologue saved = function_frame_prologue(u32(frame.bytes), (flags & 2) != 0, cursor, output, storage);
    if (saved.push_end != cursor) {
        publish_function_range(context, publish, cursor, saved.push_end, 0u64, 0u64, FunctionRangeKind::ScratchSave);
    }
    publish_function_range(context, publish, saved.push_end, saved.allocate_end, 0u64, frame.bytes, FunctionRangeKind::FrameAllocate);
    publish_function_range(context, publish, saved.allocate_end, saved.end, 0u64, 0u64, FunctionRangeKind::NonvolatileSave);
    cursor = saved.end;
    if (hidden) {
        MoveEncoding address_save = copy_scalar_move(abi_call_home(frame.result), abi_call_home(frame.home),
            8, false, unsafe_address(image + cursor));
        u64 end = cursor + address_save.length;
        publish_function_range(context, publish, cursor, end, 0u64, frame.result, FunctionRangeKind::ResultAddress);
        cursor = end;
    }
    u64 value = 0u64;
    for (home_slot in u32(first_slot)..4) {
        if (u64(home_slot) == slot) { break; }
        HomeParameter row = homes[home_slot];
        cursor = move_function_parameter(context, row.index, u64(home_slot), frame.home, value, row.abi, inputs, operands, publish, image, cursor);
    }
    while (index < count) {
        AbiType abi = abi_type(parameter_at(parameters, index), ir);
        if (abi_has_slot(abi)) {
            cursor = move_function_parameter(context, index, slot, frame.home, value, abi, inputs, operands, publish, image, cursor);
            slot += 1u64;
        }
        index += 1u64;
    }
    u8 prolog = saved.operations != 0u64 ? u8(saved.end) : u8(0);
    return FrameEntry(cursor, saved.probe_field, saved.operations, prolog);
}

FunctionReturn function_result(FunctionFrame frame, u32 flags, AbiValue value,
    AbiOperands operands, address output) on cpu {
    u64 start = address_bits(output);
    u64 cursor = start;
    u64 literal = 0u64;
    u64 field = 0u64;
    bool fallible = (flags & 1) != 0;
    if (frame.result_location == ResultLocation::Indirect) {
        AbiMemoryMode mode = fallible ? AbiMemoryMode::FallibleResult : AbiMemoryMode::IndirectResult;
        cursor = abi_call_value_at(start, u32(frame.result), value, mode, operands);
    } else if (frame.result_location == ResultLocation::Float) {
        AbiValueComponent scalar = abi_component(value, operands, 0u64, false);
        MoveLocation xmm0 = MoveLocation(0u64, u8(1), u8(0), u8(255), u8(0));
        MoveEncoding copy = copy_scalar_move(xmm0, scalar.location, scalar_storage_bits(scalar.scalar) / 8, false, output);
        cursor += copy.length;
        literal = scalar.location.value;
        field = copy.literal_field;
    } else if (frame.result_location == ResultLocation::Integer) {
        cursor = abi_call_value_at(start, 0, value, AbiMemoryMode::PackIntegerResult, operands);
    }
    u64 value_length = cursor - start;
    if (fallible) {
        unsafe_position<u8>(unsafe_address(cursor)) = u8(0x31);
        unsafe_position<u8>(unsafe_address(cursor + 1u64)) = u8(0xc0);
        cursor += 2u64;
    }
    return FunctionReturn(cursor - start, value_length, literal, field);
}

void finish_emitted_tail(address code, u32 stack_bytes, u64 probe, read LiteralUses literals,
    address unwind_ops, u64 unwind_count, u8 prolog) on cpu {
    u64 end = code_position(code);
    write_code_tail(end, stack_bytes, probe, literals,
        Span(unwind_ops, unwind_count, size_of<Operation>()), prolog, code);
}

extern "C" FunctionCode emit_function_code(address context, FunctionCodeInput input,
    cfn<void,address,address,u32> publish, ScalarBodyHost scalar) on cpu
    requires nonzero(publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.publish) {
    Host ir = scalar.addresses.values.ir;
    AbiType result_type = abi_type(input.result, ir);
    FunctionFrame frame = function_frame(input.storage.end, result_type, input.flags);
    if (frame.bytes > 2147483647u64) { return FunctionCode(1, 0); }

    LiteralUses literals = LiteralUses(address(), 0u64, 0u64);
    ScalarBodyHost body_scalar = ScalarBodyHost(scalar.code, scalar.publish, scalar.addresses, address_of(literals), scalar.tile, scalar.abi_scalar_offset, scalar.abi_field_offset, scalar.textures, scalar.buffer_count);
    array<Operation,32> unwind;
    u64 entry_bytes = 2u64 + 17u64 + 9u64 * input.storage.count + 4u64 * 9u64 + 24u64
        + 16u64 * input.parameters.count + 24u64 * u64(input.inputs.count);
    NativeCodeBuffer entry_buf = code_reserve(body_scalar.code, entry_bytes);
    FrameOutput entry = FrameOutput(entry_buf.image, address_of(unwind[0]));
    AbiOperands operands = abi_operands(body_scalar);
    FrameEntry prologue = function_prologue(context, input.parameters, frame, input.flags, entry, input.storage, input.inputs, operands, ir, publish);
    ControlTargets targets = ControlTargets(0u64, 0u64, 0u64);
    code_commit(body_scalar.code, prologue.length);
    u32 status = emit_scalar_body(input.emitter, input.code, targets, body_scalar);
    if (status != 0) {
        drop_literal_uses(literals);
        return FunctionCode(0, status);
    }

    u64 result_fields = min(u64(result_type.components.count), u64(input.outputs.count));
    NativeCodeBuffer buffer = code_reserve(scalar.code, 26u64 + 48u64 * result_fields);
    AbiValue returned = AbiValue(result_type.components, input.outputs, 0u64, 0u64);
    FunctionReturn result = function_result(frame, input.flags, returned, operands,
        unsafe_address(address_bits(buffer.image) + buffer.end));
    u64 value_end = buffer.end + result.value_length;
    u64 result_end = buffer.end + result.length;
    code_commit(scalar.code, result_end);
    if (frame.result_location == ResultLocation::Integer) {
        publish_function_range(context, publish, buffer.end, value_end, 0u64, 0u64, FunctionRangeKind::IntegerResult);
    } else if (frame.result_location == ResultLocation::Float) {
        publish_function_range(context, publish, buffer.end, value_end, 0u64, 0u64, FunctionRangeKind::FloatResult);
    } else if (frame.result_location == ResultLocation::Indirect) {
        publish_function_range(context, publish, buffer.end, value_end, 0u64, frame.result, FunctionRangeKind::IndirectResult);
    }
    if (result.literal_field != 0u64) {
        register_literal(literals, buffer.end + result.literal_field, result.literal, false);
    }
    if ((input.flags & 1) != 0) {
        publish_function_range(context, publish, value_end, result_end, 0u64, 0u64, FunctionRangeKind::SuccessStatus);
    }

    NativeCodeBuffer exiting = code_reserve(scalar.code, 10u64 + 9u64 * input.storage.count);
    FunctionEpilogue tail = function_epilogue(u32(frame.bytes), (input.flags & 2) >> 1,
        input.storage.saved, exiting.image, exiting.end, targets.exits);
    code_commit(scalar.code, tail.end);
    publish_function_range(context, publish, exiting.end, tail.saved_end, 0u64, 0u64, FunctionRangeKind::NonvolatileRestore);
    if (tail.frame_end != tail.saved_end) {
        publish_function_range(context, publish, tail.saved_end, tail.frame_end, 0u64, frame.bytes, FunctionRangeKind::FrameRelease);
    }
    if (tail.scratch_end != tail.frame_end) {
        publish_function_range(context, publish, tail.frame_end, tail.scratch_end, 0u64, 0u64, FunctionRangeKind::ScratchRestore);
    }
    publish_function_range(context, publish, tail.scratch_end, tail.end, 0u64, 0u64, FunctionRangeKind::FunctionReturn);
    finish_emitted_tail(scalar.code, u32(frame.stack), prologue.probe_field, literals,
        address_of(unwind[0]), prologue.operations, prologue.prolog);
    drop_literal_uses(literals);
    return FunctionCode(0, 0);
}

u64 close_map_loop(MapRangeHost host, u64 begin, u64 exit_field, u64 skip_field, u8 step,
    ParallelRangeKind advance, ParallelRangeKind back_edge) on cpu
    requires nonzero(host.scalar.tile.observe) {
    NativeCodeBuffer buffer = code_reserve(host.scalar.code, 8u64);
    RangeEnd range = finish_range(buffer.image, buffer.end, begin, exit_field, skip_field, step);
    code_commit(host.scalar.code, range.end);
    if (range.back_edge != buffer.end) {
        map_range_part(host, advance, buffer.end, range.back_edge);
    }
    map_range_part(host, back_edge, range.back_edge, range.end);
    return range.end;
}

void emit_map_packet(MapRangeInput input, MapRangeHost host, inout ControlTargets targets, u32 data, u32 stride,
    PacketPlanView plan) on cpu
    requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.tile.observe) {
    bool sparse = input.selected != 0;
    NativeCodeBuffer buffer = code_reserve(host.scalar.code, sparse ? 96u64 : 16u64);
    u64 begin = buffer.end;
    address output = unsafe_address(address_bits(buffer.image) + begin);
    u64 tail = 0u64;
    if (sparse) {
        SparseRangeEncoding encoded = sparse_collect(data, stride, input.word, host.scalar.tile.stack_end, output);
        u64 end = begin + encoded.length;
        code_commit(host.scalar.code, end);
        map_range_detail(host, begin, end, input.binding, input.word, ParallelRangeKind::PacketCollect);
        tail = begin + encoded.tail_field;
    } else {
        u64 end = begin + range_bounds(true, output);
        code_commit(host.scalar.code, end);
        map_range_part(host, ParallelRangeKind::PacketBounds, begin, end);
        tail = end - 4u64;
    }
    PacketLayout layout = PacketLayout(input.selected, host.scalar.tile.stack_end,
        host.scalar.addresses.buffer_bytes, host.scalar.addresses.stride_field);
    emit_packet_body(host.emitter, plan.code, targets, host.scalar, PacketOperands(plan.positions, layout));
    close_map_loop(host, begin, tail, 0u64, sparse ? u8(0) : u8(4),
        ParallelRangeKind::PacketAdvance, ParallelRangeKind::PacketBackEdge);
    if (sparse) {
        NativeCodeBuffer tail_buffer = code_reserve(host.scalar.code, 16u64);
        address tail_output = unsafe_address(address_bits(tail_buffer.image) + tail_buffer.end);
        u64 end = tail_buffer.end + sparse_tail(host.scalar.tile.stack_end, tail_output);
        code_commit(host.scalar.code, end);
        map_range_part(host, ParallelRangeKind::PacketTail, tail_buffer.end, end);
    }
}

u64 finish_range_frame(u32 frame, FrameSaveLayout storage, u64 exits, address code) on cpu {
    NativeCodeBuffer buffer = code_reserve(code, 20u64 + 9u64 * storage.count);
    u64 end = range_epilogue(frame, storage, buffer.image, buffer.end, exits);
    code_commit(code, end);
    return end;
}

RangeBodyProduct emit_map_range(MapRangeInput input, MapRangeHost host, address packet) on cpu
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.tile.observe) {
    bool has_packet = packet != address();
    u64 bytes = range_frame_bytes(input.data_end, has_packet && input.selected != 0);
    if (bytes > 2147483647u64) { return RangeBodyProduct(0, 1); }
    u32 frame = u32(bytes);
    LiteralUses literals = LiteralUses(address(), 0u64, 0u64);
    MapRangeHost body_host = MapRangeHost(host.emitter, host.plan, ScalarBodyHost(host.scalar.code, host.scalar.publish, host.scalar.addresses, address_of(literals), host.scalar.tile, host.scalar.abi_scalar_offset, host.scalar.abi_field_offset, host.scalar.textures, host.scalar.buffer_count), host.phase);
    array<Operation,32> unwind;
    ControlTargets targets = ControlTargets(0u64, 0u64, 0u64);
    RangePrologue entry = range_prologue(frame, input.storage, body_host.scalar.code, address_of(unwind[0]));
    map_range_detail(body_host, 0u64, entry.end, usize(0), frame, ParallelRangeKind::Enter);
    u32 data = u32(input.binding) * body_host.scalar.addresses.buffer_bytes;
    u32 stride = data + body_host.scalar.addresses.stride_field;
    if (has_packet) { emit_map_packet(input, body_host, targets, data, stride, unsafe_position<PacketPlanView>(packet)); }

    NativeCodeBuffer buffer = code_reserve(body_host.scalar.code, 64u64);
    ScalarRangePrefix prefix = scalar_range_prefix(buffer.image, buffer.end, input.selected, data, stride, input.word);
    code_commit(body_host.scalar.code, prefix.end);
    u64 bounds_end = prefix.exit_field + 4u64;
    map_range_part(body_host, ParallelRangeKind::ScalarBounds, buffer.end, bounds_end);
    if (input.selected != 0) {
        map_range_detail(body_host, bounds_end, prefix.end, input.binding, input.word,
            ParallelRangeKind::ScalarSelection);
    }
    u8 step = u8(0);
    if (input.phase_count != 0u64) {
        u32 base = body_host.scalar.tile.stack_end + 4;
        move_tile_base(body_host, base, 0u64, false);
        emit_map_tile_input(input, body_host);
        u32 status = emit_map_tile_phases(input.phase_count, body_host, targets, base);
        if (status != 0) {
            drop_literal_uses(literals);
            return RangeBodyProduct(status, 0);
        }
    } else {
        if (input.tile_scope != 0) { emit_map_tile_input(input, body_host); }
        u32 status = emit_scalar_body(body_host.emitter, input.code, targets, body_host.scalar);
        if (status != 0) {
            drop_literal_uses(literals);
            return RangeBodyProduct(status, 0);
        }
        step = u8(1);
    }
    u64 exit = close_map_loop(body_host, buffer.end, prefix.exit_field, prefix.skip_field, step,
        ParallelRangeKind::ScalarAdvance, ParallelRangeKind::ScalarBackEdge);
    u64 end = finish_range_frame(frame, input.storage, targets.exits, body_host.scalar.code);
    map_range_detail(body_host, exit, end, usize(0), frame, ParallelRangeKind::Exit);
    finish_emitted_tail(body_host.scalar.code, entry.stack_bytes, entry.probe_field, literals,
        address_of(unwind[0]), entry.operations, entry.prolog);
    drop_literal_uses(literals);
    return RangeBodyProduct(0, 0);
}

Span range_code_slice(Span code, usize start, usize end) on cpu {
    return Span(unsafe_address(address_bits(code.data) + start * code.stride), end - start, code.stride);
}

extern "C" RangeBodyProduct emit_custom_range(address emitter, CustomRangeInput input,
    ScalarBodyHost scalar) on cpu
    requires nonzero(scalar.addresses.values.ir.inspect)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.publish) {
    u64 frame_bytes = range_frame_bytes(input.storage.end, false);
    if (frame_bytes > 2147483647u64) { return RangeBodyProduct(0, 1); }
    u32 frame_size = u32(frame_bytes);
    LiteralUses literals = LiteralUses(address(), 0u64, 0u64);
    ScalarBodyHost body_scalar = ScalarBodyHost(scalar.code, scalar.publish, scalar.addresses, address_of(literals), scalar.tile, scalar.abi_scalar_offset, scalar.abi_field_offset, scalar.textures, scalar.buffer_count);
    array<Operation,32> unwind;
    RangePrologue entry = range_prologue(frame_size, input.storage, body_scalar.code, address_of(unwind[0]));
    u32 stack_bytes = entry.stack_bytes;
    ControlTargets targets = ControlTargets(0u64, 0u64, 0u64);
    u32 status = emit_scalar_body(emitter, range_code_slice(input.code, 0u64, input.body.ends[0]), targets, body_scalar);
    if (status != 0) {
        drop_literal_uses(literals);
        return RangeBodyProduct(status, 0);
    }

    NativeCodeBuffer buffer = code_reserve(body_scalar.code, 16u64);
    u64 begin = buffer.end;
    address output = unsafe_address(address_bits(buffer.image) + begin);
    u64 bounds_end = begin + range_bounds(false, output);
    code_commit(body_scalar.code, bounds_end);

    ControlTargets body_targets = targets;
    if (input.body.break_on_head != 0) {
        body_targets = ControlTargets(targets.exits, 0u64, begin);
    }
    status = emit_scalar_body(emitter, range_code_slice(input.code, input.body.ends[0], input.body.ends[1]), body_targets, body_scalar);
    targets.exits = body_targets.exits;
    u64 breaks = input.body.break_on_head != 0 ? body_targets.breaks : 0u64;
    if (input.body.break_on_head == 0) { targets.breaks = body_targets.breaks; }
    if (status != 0) {
        drop_literal_uses(literals);
        return RangeBodyProduct(status, 0);
    }
    buffer = code_reserve(body_scalar.code, 8u64);
    RangeEnd range = finish_range(buffer.image, buffer.end, begin, bounds_end - 4u64, 0u64, u8(1));
    code_commit(body_scalar.code, range.end);
    patch_control_branches(buffer.image, range.end, breaks);

    status = emit_scalar_body(emitter, range_code_slice(input.code, input.body.ends[1], input.code.count), targets, body_scalar);
    if (status != 0) {
        drop_literal_uses(literals);
        return RangeBodyProduct(status, 0);
    }
    if (input.plan.publish != 0) {
        usize summary_count = input.summary.count + input.plan.summary_extra;
        buffer = code_reserve(body_scalar.code, 16u64 + 24u64 * summary_count);
        output = unsafe_address(address_bits(buffer.image) + buffer.end);
        Span empty = Span(address(), 0u64, 0u64);
        AbiValue summary = AbiValue(input.summary, empty, input.body.carry, input.plan.summary_words);
        u64 bytes = abi_value(stack_bytes, summary_count, AbiMemoryMode::RangeSummary,
            summary, abi_operands(body_scalar), output);
        code_commit(body_scalar.code, buffer.end + bytes);
    }
    finish_range_frame(frame_size, input.storage, targets.exits, body_scalar.code);
    finish_emitted_tail(body_scalar.code, stack_bytes, entry.probe_field, literals,
        address_of(unwind[0]), entry.operations, entry.prolog);
    drop_literal_uses(literals);
    return RangeBodyProduct(0, 0);
}

extern "C" u64 scalar_math_outgoing(ScalarMathOperation operation) on cpu {
    return scalar_math_outgoing_bytes(operation);
}

extern "C" u64 texture_sample_ir(Span coordinate, u64 lod, Span result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.register) requires nonzero(storage.emit) requires nonzero(storage.texture)
    requires nonzero(storage.copy_registers) requires nonzero(storage.append) requires nonzero(storage.take) {
    return lower_texture_sample_ir(coordinate, lod, result, first_register, storage);
}

extern "C" void emit_builtin_range(RangeSource source, RangeEntry entry, usize key, address code)
    on cpu requires nonzero(source.ir.inspect) {
    emit_builtin_range_entry(source, entry, key, code);
}

extern "C" CustomSource resolve_custom_range(RangeSource source, CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect) {
    return resolve_custom_range_source(source, pass);
}

extern "C" void emit_ranges(RangeSource source, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect)
    requires nonzero(sink.entry) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.move_code)
    requires nonzero(sink.stage.move_initializers) requires nonzero(sink.stage.put_continuation) {
    emit_range_entries(source, sink);
}
