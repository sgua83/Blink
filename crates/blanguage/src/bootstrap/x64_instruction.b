module bootstrap.x64_instruction;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import bootstrap.scalar_values;
import bootstrap.x64_packet;
import codec.builtin_type;

struct ControlTargets { address function; address block; address loop_exit; u64 loop_begin; };

enum AbiMemoryMode:u32 {
    StackLoad=0;
    StackStore=1;
    IndirectParameter=2;
    IndirectResult=3;
    FallibleResult=4;
    PackIntegerResult=5;
    UnpackIntegerResult=6;
    RangeSummary=7;
};

enum ControlJump:u32 { Always=0; Zero=1; Nonzero=2; };

void load_control_value<const Packet:u32 in {0,1}>(address emitter, usize register,
    ScalarBodyHost host, ColorPositions positions) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit) {
    if (Packet == 1) {
        NativeCodeBuffer buffer = host.reserve(emitter, 16u64);
        u64 start = address_bits(buffer.image) + buffer.end;
        MoveLocation source = packet_location(positions, register);
        host.commit(emitter, packet_lane_at(start, source, u8(0), u8(0)) - address_bits(buffer.image));
    } else {
        ScalarValueHost values = host.addresses.values;
        MoveLocation source = scalar_position(values.positions, register);
        ScalarEncoding scalar = register_encoding(values.registers, register);
        NativeCodeBuffer buffer = host.reserve(emitter, 24u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        MoveEncoding copy = copy_scalar_move(move_gpr(u8(0)), source, scalar.width / 8,
            scalar.kind == ScalarKind::Signed, output);
        host.commit(emitter, buffer.end + copy.length);
        if (copy.literal_field != 0u64) {
            register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + copy.literal_field, source.value, false);
        }
    }
}

void defer_control_branch(address emitter, address target, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit) {
    NativeCodeBuffer buffer = host.reserve(emitter, 5u64);
    u64 field = buffer.end + 1u64;
    u64 previous = unsafe_position<u64>(target);
    u64 output = jump_field(address_bits(buffer.image) + buffer.end);
    write_word(output, previous == 0u64 ? 0 : u32(field - previous));
    host.commit(emitter, field + 4u64);
    unsafe_position<u64>(target) = field;
}

u64 append_control_jump(address emitter, ControlJump branch, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit) {
    NativeCodeBuffer buffer = host.reserve(emitter, 9u64);
    u8 condition = branch == ControlJump::Always ? u8(0) :
        (branch == ControlJump::Zero ? u8(0x84) : u8(0x85));
    u32 test_bits = branch == ControlJump::Always ? 0 : 32;
    u64 bytes = encode_branch(condition, test_bits, unsafe_address(address_bits(buffer.image) + buffer.end));
    u64 end = buffer.end + bytes;
    host.commit(emitter, end);
    return end - 4u64;
}

void append_control_back_edge(address emitter, u64 target, ScalarBodyHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.commit) {
    NativeCodeBuffer buffer = host.reserve(emitter, 5u64);
    u64 bytes = jump_to(buffer.end, target, unsafe_address(address_bits(buffer.image) + buffer.end));
    host.commit(emitter, buffer.end + bytes);
}

void patch_control_here(NativeCodeBuffer buffer, u64 field) on cpu {
    patch_relative(unsafe_address(address_bits(buffer.image) + field), field, buffer.end);
}

// A body can publish a zero-byte operation. Code length alone cannot establish nesting.
struct NativeBodyResult { u32 status; bool has_operations; };

NativeBodyResult emit_control<const Packet:u32 in {0,1}>(address emitter, View instruction,
    ControlTargets targets, ScalarBodyHost host, PacketOperands packet) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
 requires nonzero(host.reserve) requires nonzero(host.commit)
    requires nonzero(host.references.external) requires nonzero(host.references.defined)
    requires nonzero(host.references.print) requires nonzero(host.references.direct_call)
    requires nonzero(host.references.indirect_call)
    requires nonzero(host.tile.observe)
    requires nonzero(host.position) requires nonzero(host.publish) {
    u32 kind = instruction.tag;
    bool has_operations = false;
    if (kind == OP_BRANCH) {
        load_control_value<Packet>(emitter, instruction.a, host, packet.positions);
        Span first = instruction.first;
        Span other = instruction.second;
        ControlJump branch = ControlJump::Zero;
        if (first.count == 0u64) {
            first = instruction.second;
            other = instruction.first;
            branch = ControlJump::Nonzero;
        }
        u64 alternate = append_control_jump(emitter, branch, host);
        NativeBodyResult first_result = emit_native_body<Packet>(emitter, first, targets, host, packet);
        if (first_result.status != 0) { return first_result; }
        has_operations = first_result.has_operations;
        if (other.count != 0u64) {
            u64 end = append_control_jump(emitter, ControlJump::Always, host);
            patch_control_here(host.reserve(emitter, 0u64), alternate);
            NativeBodyResult other_result = emit_native_body<Packet>(emitter, other, targets, host, packet);
            has_operations = has_operations || other_result.has_operations;
            if (other_result.status != 0) { return NativeBodyResult(other_result.status, has_operations); }
            patch_control_here(host.reserve(emitter, 0u64), end);
        } else {
            patch_control_here(host.reserve(emitter, 0u64), alternate);
        }
    } else if (kind == OP_LOOP_VALUE) {
        u64 begin = host.reserve(emitter, 0u64).end;
        NativeBodyResult test_result = emit_native_body<Packet>(emitter, instruction.first, targets, host, packet);
        if (test_result.status != 0) { return test_result; }
        load_control_value<Packet>(emitter, instruction.a, host, packet.positions);
        u64 end = append_control_jump(emitter, ControlJump::Zero, host);
        u64 breaks = 0u64;
        ControlTargets nested = ControlTargets(targets.function, targets.block, address_of(breaks), begin);
        NativeBodyResult body_result = emit_native_body<Packet>(emitter, instruction.second, nested, host, packet);
        has_operations = test_result.has_operations || body_result.has_operations;
        if (body_result.status != 0) { return NativeBodyResult(body_result.status, has_operations); }
        append_control_back_edge(emitter, begin, host);
        NativeCodeBuffer buffer = host.reserve(emitter, 0u64);
        patch_control_here(buffer, end);
        patch_control_branches(buffer.image, buffer.end, breaks);
    } else if (kind == OP_SCOPE) {
        u64 exits = 0u64;
        ControlTargets nested = ControlTargets(targets.function, address_of(exits), targets.loop_exit, targets.loop_begin);
        NativeBodyResult body_result = emit_native_body<Packet>(emitter, instruction.first, nested, host, packet);
        if (body_result.status != 0) { return body_result; }
        has_operations = body_result.has_operations;
        NativeCodeBuffer buffer = host.reserve(emitter, 0u64);
        patch_control_branches(buffer.image, buffer.end, exits);
    } else if (kind == OP_CONTINUE_VALUE) {
        append_control_back_edge(emitter, targets.loop_begin, host);
    } else {
        address target = targets.block;
        if (kind == OP_BREAK_VALUE) { target = targets.loop_exit; }
        if (kind == OP_RAISE) {
            load_control_value<Packet>(emitter, instruction.a, host, packet.positions);
            target = targets.function;
        }
        defer_control_branch(emitter, target, host);
    }
    return NativeBodyResult(0, has_operations);
}

void body_scalar_value(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.reserve)
    requires nonzero(host.commit) requires nonzero(host.references.external) requires nonzero(host.references.direct_call) {
    NativeCodeBuffer buffer = host.reserve(emitter, 128u64);
    address output = unsafe_address(address_bits(buffer.image) + buffer.end);
    ScalarValueEncoding encoded = emit_scalar_value(value, host.addresses.values, output);
    host.commit(emitter, buffer.end + encoded.length);
    if (encoded.math.length != 0) {
        array<u8,12> dll = "ucrtbase.dll";
        Span library = Span(address_of(dll[0]), 12u64, 1u64);
        Span name = Span(address_of(encoded.math.name[0]), usize(encoded.math.length), 1u64);
        u64 field = buffer.end + encoded.math.field;
        host.references.external(emitter, field, library, name);
        host.references.direct_call(emitter, field);
    }
    if (encoded.first.field != 0u64) {
        register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + encoded.first.field, encoded.first.bits, encoded.first.wide != 0);
    }
    if (encoded.second.field != 0u64) {
        register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + encoded.second.field, encoded.second.bits, encoded.second.wide != 0);
    }
}

void emit_print_site(address emitter, View value, ScalarBodyHost host) on cpu

    requires nonzero(host.reserve) requires nonzero(host.commit) requires nonzero(host.references.print) requires nonzero(host.references.direct_call) {
    ScalarValueHost values = host.addresses.values;
    NativeCodeBuffer buffer = host.reserve(emitter, 84u64);
    SymbolEncoding code = print_call(scalar_position(values.positions, value.a),
        scalar_position(values.positions, value.b), register_encoding(values.registers, value.b),
        register_encoding(values.registers, value.a), unsafe_address(address_bits(buffer.image) + buffer.end));
    host.commit(emitter, buffer.end + code.length);
    u64 field = buffer.end + code.field;
    host.references.print(emitter, field, x64_register_scalar(values.registers, value.b));
    host.references.direct_call(emitter, field);
}

// Target tags come from the original call IR.
const u32 EXTERNAL_CALL_TARGET = 0;

void publish_direct_reference(address context,View target,u64 field,NativeReferenceHost host) on cpu
    requires nonzero(host.external) requires nonzero(host.defined) {
    if (target.tag == EXTERNAL_CALL_TARGET) {
        host.external(context,field,target.first,target.second);
    } else {
        host.defined(context,field,target.first);
    }
}

void emit_function_address(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.reserve) requires nonzero(host.commit)
    requires nonzero(host.references.external) requires nonzero(host.references.defined) {
    ScalarValueHost values = host.addresses.values;
    View target = values.ir.inspect(value.left);
    bool indirect = target.tag == INDIRECT_CALL_TARGET;
    NativeCodeBuffer buffer = host.reserve(emitter, 48u64);
    u64 start = address_bits(buffer.image) + buffer.end;
    MoveLocation accumulator = move_gpr(u8(0));
    SymbolEncoding code;
    if (indirect) {
        ScalarEncoding source = register_encoding(values.registers, target.a);
        MoveEncoding load = copy_scalar_move(accumulator, scalar_position(values.positions, target.a),
            source.width / 8, source.kind == ScalarKind::Signed, unsafe_address(start));
        code = SymbolEncoding(load.length, 0u64);
    } else {
        code = symbol_target(false, unsafe_address(start));
    }
    ScalarEncoding result = register_encoding(values.registers, value.a);
    MoveEncoding store = copy_scalar_move(scalar_position(values.positions, value.a), accumulator,
        result.width / 8, result.kind == ScalarKind::Signed, unsafe_address(start + code.length));
    host.commit(emitter, buffer.end + code.length + store.length);
    if (!indirect) {
        publish_direct_reference(emitter, target, buffer.end + code.field, host.references);
    }
}

struct AbiOperands { ColorPositions positions; address registers; u32 scalar_offset; u32 field_offset; };

struct AbiValue { Span components; Span values; u64 first_slot; u64 payload_words; };

struct AbiValueComponent { MoveLocation location; u32 scalar; u32 field_scalar; u32 offset; };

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

void emit_call(address context, View instruction, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)

    requires nonzero(host.reserve) requires nonzero(host.commit)
    requires nonzero(host.references.external) requires nonzero(host.references.defined)
    requires nonzero(host.references.direct_call) requires nonzero(host.references.indirect_call) {
    ScalarValueHost values = host.addresses.values;
    AbiOperands operands = abi_operands(host);
    Span results = instruction.first;
    View call = values.ir.inspect(instruction.left);
    u64 count = u64(call.first.count);
    AbiType result = abi_type(call.right, values.ir);
    View target = values.ir.inspect(call.left);
    bool fallible = call.b != 0;
    ResultLocation location = abi_result_location(result, fallible);
    bool hidden = location == ResultLocation::Indirect;
    bool indirect_target = target.tag == INDIRECT_CALL_TARGET;
    u64 first_slot = hidden ? 1u64 : 0u64;
    CallStack frame = CallStack(32u64, 0u64, 32u64);
    if (indirect_target || first_slot + count > 4u64) {
        frame = call_stack(call.first, result, first_slot, indirect_target, indirect_target, values.ir);
    }

    MoveLocation rax = MoveLocation(0u64, u8(0), u8(0), u8(255), u8(0));
    if (indirect_target || hidden) {
        NativeCodeBuffer prefix = host.reserve(context, 48u64);
        u64 start = address_bits(prefix.image) + prefix.end;
        u64 cursor = start;
        if (indirect_target) {
            MoveEncoding saved = copy_scalar_move(abi_call_home(frame.target), scalar_position(values.positions, target.a),
                8, false, unsafe_address(cursor));
            cursor += saved.length;
        }
        if (hidden) { cursor += abi_stack_pointer(u32(frame.homes), 0, unsafe_address(cursor)); }
        host.commit(context, prefix.end + cursor - start);
    }

    array<u32,4> register_widths = array<u32,4>(0, 0, 0, 0);
    u64 slot = first_slot;
    u64 end = frame.homes + (hidden ? u64(abi_padded(result.size, result.alignment)) : 0u64);
    u64 index = 0u64;
    while (index < count) {
        View argument = values.ir.inspect(call_argument(call.first, index));
        AbiType value = abi_type(argument.right, values.ir);
        if (abi_has_slot(value)) {
            u64 home = abi_slot_home(0u64, slot);
            // A reference uses at most 168 address bytes and a 24-byte move.
            // A value needs at most two prefixes and 24 bytes per component.
            u64 capacity = value.value ? 32u64 + 24u64 * u64(argument.first.count) : 192u64;
            NativeCodeBuffer buffer = host.reserve(context, capacity);
            u64 start = address_bits(buffer.image) + buffer.end;
            u64 cursor = start;
            if (!value.value) {
                cursor += emit_reference_address(argument.left, host.addresses, unsafe_address(cursor));
                MoveEncoding stored = copy_scalar_move(abi_call_home(home), rax, 8, false, unsafe_address(cursor));
                cursor += stored.length;
            } else {
                AbiValue loan = AbiValue(value.components, argument.first, 0u64, 0u64);
                if (abi_indirect(value.size, value.alignment)) {
                    u64 payload = copy_start(end);
                    end = payload + u64(abi_padded(value.size, value.alignment));
                    cursor = abi_call_value_at(cursor, u32(payload), loan, AbiMemoryMode::StackStore, operands);
                    cursor += abi_stack_pointer(u32(payload), u32(home), unsafe_address(cursor));
                } else {
                    cursor = abi_call_value_at(cursor, u32(home), loan, AbiMemoryMode::StackStore, operands);
                }
            }
            host.commit(context, buffer.end + cursor - start);
            if (slot < 4u64) { register_widths[u32(slot)] = abi_float_width(value.name); }
            slot += 1u64;
        }
        index += 1u64;
    }

    NativeCodeBuffer terminal = host.reserve(context, 192u64 + 48u64 * u64(results.count));
    u64 start = address_bits(terminal.image) + terminal.end;
    u64 cursor = start;
    for (reg in 0..4) {
        if (u64(reg) == slot) { break; }
        cursor += argument_register(u8(reg), register_widths[reg], false, unsafe_address(cursor));
    }

    u64 relocation = 0u64;
    if (indirect_target) {
        cursor += call_slot(u32(frame.target), unsafe_address(cursor));
    } else {
        SymbolEncoding symbol = symbol_target(true, unsafe_address(cursor));
        relocation = terminal.end + (cursor - start) + symbol.field;
        cursor += symbol.length;
    }

    u64 failed = 0u64;
    if (fallible) {
        ScalarEncoding scalar = register_encoding(values.registers, call.a);
        MoveEncoding stored = copy_scalar_move(scalar_position(values.positions, call.a), rax,
            scalar.width / 8, scalar.kind == ScalarKind::Signed, unsafe_address(cursor));
        cursor += stored.length;
        cursor += encode_branch(u8(0x85), 64, unsafe_address(cursor));
        failed = cursor - 4u64;
    }
    AbiValue returned_values = AbiValue(result.components, results, 0u64, 0u64);
    if (location == ResultLocation::Indirect) {
        cursor = abi_call_value_at(cursor, u32(frame.homes), returned_values, AbiMemoryMode::StackLoad, operands);
    } else if (location == ResultLocation::Float) {
        usize reg = unsafe_position<usize>(results.data);
        ScalarEncoding scalar = register_encoding(values.registers, reg);
        MoveLocation xmm0 = MoveLocation(0u64, u8(1), u8(0), u8(255), u8(0));
        MoveEncoding returned = copy_scalar_move(scalar_position(values.positions, reg), xmm0,
            scalar.width / 8, scalar.kind == ScalarKind::Signed, unsafe_address(cursor));
        cursor += returned.length;
    } else if (location == ResultLocation::Integer) {
        cursor = abi_call_value_at(cursor, u32(frame.homes), returned_values, AbiMemoryMode::UnpackIntegerResult, operands);
    }
    if (fallible) { patch_relative(unsafe_address(failed), failed - start, cursor - start); }
    host.commit(context, terminal.end + cursor - start);
    if (indirect_target) {
        host.references.indirect_call(context);
    } else {
        publish_direct_reference(context, target, relocation, host.references);
        host.references.direct_call(context, relocation);
    }
}

u32 emit_scalar_step(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
 requires nonzero(host.reserve) requires nonzero(host.commit)
    requires nonzero(host.references.external) requires nonzero(host.references.defined)
    requires nonzero(host.references.print) requires nonzero(host.references.direct_call)
    requires nonzero(host.references.indirect_call)
    requires nonzero(host.tile.observe) {
    u32 kind = value.tag;
    if (kind == OP_INVOKE) {
        emit_call(emitter, value, host);
    } else if (kind == OP_PRINT) {
        emit_print_site(emitter, value, host);
    } else if (kind == OP_TEXTURE_SAMPLE || kind == OP_TEXTURE_STORE || kind == OP_CLEANUP) {
        return u32(ScalarBodyStatus::Unlowered);
    } else if (kind <= OP_TEXTURE_FETCH) {
        NativeCodeBuffer buffer = host.reserve(emitter, 248u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        host.commit(emitter, buffer.end + emit_texture_access(value, host, output));
    } else if (kind == OP_APPEND) {
        NativeCodeBuffer buffer = host.reserve(emitter, 148u64 + u64(value.first.count) * 24u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        host.commit(emitter, buffer.end + emit_append(value, host.addresses.values, host.addresses.buffer_bytes, host.addresses.stride_field, output));
    } else if (kind == OP_ATOMIC) {
        NativeCodeBuffer buffer = host.reserve(emitter, 312u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        host.commit(emitter, buffer.end + emit_atomic(value, host.addresses, output));
    } else if (kind == OP_TILE_PUBLISH) {
        emit_tile_publish(emitter, value, host);
    } else if (kind == OP_TILE_COLLECTIVE) {
        emit_x64_tile_collective(emitter, value, host);
    } else if (kind == OP_TILE_LENGTH || kind == OP_TILE_LANE) {
        emit_tile_query(emitter, value, host);
    } else if (kind == OP_SUBGROUP) {
        return u32(ScalarBodyStatus::Subgroup);
    } else if (kind == OP_RAY_QUERY) {
        return u32(ScalarBodyStatus::RayQuery);
    } else if (kind == OP_VIEW_LOAD) {
        NativeCodeBuffer buffer = host.reserve(emitter, 112u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        host.commit(emitter, buffer.end + emit_view_load(value, host.addresses.values, output));
    } else if (kind == OP_LOAD_INDEXED || kind == OP_STORE_INDEXED ||
        kind == OP_TILE_LOAD || kind == OP_POSITION_ADDRESS) {
        NativeCodeBuffer buffer = host.reserve(emitter, 208u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        host.commit(emitter, buffer.end + emit_indexed_storage(value, host.addresses, output));
    } else if (kind == OP_FUNCTION_ADDRESS) {
        emit_function_address(emitter, value, host);
    } else if (kind == OP_CONSTANT || (kind >= OP_BUFFER_STRIDE && kind <= OP_STORE)) {
        NativeCodeBuffer buffer = host.reserve(emitter, 68u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        ScalarStorageHost storage = ScalarStorageHost(host.addresses.values,
            host.addresses.buffer_bytes, host.addresses.stride_field);
        ScalarStorageEncoding encoded = emit_scalar_storage(value, storage, output);
        host.commit(emitter, buffer.end + encoded.length);
        if (encoded.field != 0u64) {
            register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + encoded.field, encoded.literal, false);
        }
    } else if (kind >= OP_UNARY && kind <= OP_SELECT_VALUE) {
        body_scalar_value(emitter, value, host);
    } else if (kind != OP_TILE_BARRIER) {
        return u32(ScalarBodyStatus::Unlowered);
    }
    return u32(ScalarBodyStatus::Done);
}

u64 publish_operation(address emitter,address instruction,u64 start,bool nested,ScalarBodyHost host) on cpu
    requires nonzero(host.position) requires nonzero(host.publish) {
    u64 end=host.position(emitter);
    host.publish(emitter,instruction,NativeOperationRange(start,end,u32(nested)));
    return end;
}

// Each specialization walks its actual instruction storage, with the same
// nested control targets, code buffer and source observations.
NativeBodyResult emit_native_body<const Packet:u32 in {0,1}>(address emitter, Span code, ControlTargets targets,
    ScalarBodyHost host, PacketOperands packet) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
 requires nonzero(host.reserve) requires nonzero(host.commit)
    requires nonzero(host.references.external) requires nonzero(host.references.defined)
    requires nonzero(host.references.print) requires nonzero(host.references.direct_call)
    requires nonzero(host.references.indirect_call)
    requires nonzero(host.tile.observe)
    requires nonzero(host.position) requires nonzero(host.publish) {
    if (code.count == 0u64) { return NativeBodyResult(0, false); }
    u64 start = host.position(emitter);
    u64 index = 0u64;
    while (index < code.count) {
        address entry = unsafe_address(address_bits(code.data) + index * u64(code.stride));
        address instruction = entry;
        bool nested = false;
        if (Packet == 1) {
            PacketBodyStep step = unsafe_position<PacketBodyStep>(entry);
            instruction = step.instruction;
            View value = host.addresses.values.ir.inspect(Node(instruction, N_INSTRUCTION));
            PacketPlanOperation operation = step.decision.operation;
            if (u32(operation) >= u32(PacketPlanOperation::If)) {
                address first = unsafe_address(address_bits(entry) + u64(code.stride));
                address second = unsafe_address(address_bits(first) + step.first_count * u64(code.stride));
                value.first = Span(first, step.first_count, code.stride);
                value.second = Span(second, step.second_count, code.stride);
                NativeBodyResult children = emit_control<Packet>(emitter, value, targets, host, packet);
                nested = children.has_operations;
            } else {
                u64 capacity = 256u64;
                if (operation == PacketPlanOperation::ViewLoad) { capacity = 1024u64; }
                if (operation == PacketPlanOperation::Load || operation == PacketPlanOperation::Store) { capacity = 512u64; }
                NativeCodeBuffer buffer = host.reserve(emitter, capacity);
                address output = unsafe_address(address_bits(buffer.image) + buffer.end);
                u64 count = emit_packet_step(value, step.decision, packet, host.addresses.values, output);
                host.commit(emitter, buffer.end + count);
            }
            index += 1u64 + step.first_count + step.second_count;
        } else {
            View value = host.addresses.values.ir.inspect(Node(instruction, N_INSTRUCTION));
            u32 status = 0;
            if (value.tag >= OP_BRANCH && value.tag <= OP_RAISE) {
                NativeBodyResult children = emit_control<Packet>(emitter, value, targets, host, packet);
                status = children.status;
                nested = children.has_operations;
            } else {
                status = emit_scalar_step(emitter, value, host);
            }
            if (status != 0) { return NativeBodyResult(status, index != 0u64 || nested); }
            index += 1u64;
        }
        start = publish_operation(emitter, instruction, start, nested, host);
    }
    return NativeBodyResult(u32(ScalarBodyStatus::Done), true);
}

u32 emit_scalar_body(address emitter, Span code, ControlTargets targets, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
 requires nonzero(host.reserve) requires nonzero(host.commit)
    requires nonzero(host.references.external) requires nonzero(host.references.defined)
    requires nonzero(host.references.print) requires nonzero(host.references.direct_call)
    requires nonzero(host.references.indirect_call)
    requires nonzero(host.tile.observe)
    requires nonzero(host.position) requires nonzero(host.publish) {
    PacketOperands unused = PacketOperands(ColorPositions(Span(address(), 0u64, 0u64), 0u64),
        PacketLayout(0, 0, 0, 0));
    NativeBodyResult body = emit_native_body<0>(emitter, code, targets, host, unused);
    return body.status;
}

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

struct NativeFunctionRange { FunctionRangeKind kind; u64 position; u64 index; };

void publish_function_range(address context, FunctionHost host, u64 start, u64 end, u64 index, u64 position, FunctionRangeKind kind) on cpu
    requires nonzero(host.parameter_origin) requires nonzero(host.publish) {
    unsafe_position<NativeFunctionRange>(host.range)=NativeFunctionRange(kind,position,index);
    if(kind==FunctionRangeKind::Home||kind==FunctionRangeKind::Input){
        host.parameter_origin(context,index,unsafe_address(address_bits(host.range)+size_of<NativeFunctionRange>()));
    }
    host.publish(context,start,end,host.range);
}

u64 move_function_parameter(address context, u64 index, u64 slot, u64 home, inout u64 first,
    AbiType abi, Span inputs, AbiOperands operands, FunctionHost host,
    u64 image, u64 start) on cpu requires nonzero(host.parameter_origin) requires nonzero(host.publish) {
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
    publish_function_range(context, host, start, cursor, index, slot, FunctionRangeKind::Input);
    first += u64(count);
    return cursor;
}

FrameEntry function_prologue(address context, u64 count, FunctionFrame frame,
    u32 flags, FrameOutput output, FrameSaveLayout storage, Span inputs, AbiOperands operands, FunctionHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.parameter) requires nonzero(host.parameter_origin) requires nonzero(host.publish) {
    u64 image = address_bits(output.code);
    u64 cursor = 0u64;
    bool hidden = frame.result_location == ResultLocation::Indirect;
    if (hidden) {
        cursor = argument_register(u8(0), 0, true, output.code);
        publish_function_range(context, host, 0u64, cursor, 0u64, 0u64, FunctionRangeKind::HiddenHome);
    }
    u64 first_slot = hidden ? 1u64 : 0u64;
    HomeParameter empty = HomeParameter(0u64, abi_type(Node(address(), 0), host.ir));
    array<HomeParameter,4> homes = array<HomeParameter,4>(empty,empty,empty,empty);
    u64 slot = first_slot;
    u64 index = 0u64;
    while (index < count && slot < 4u64) {
        AbiType abi = abi_type(host.parameter(context,index), host.ir);
        if (abi_has_slot(abi)) {
            homes[u32(slot)] = HomeParameter(index, abi);
            u64 end = cursor + argument_register(u8(slot), abi_float_width(abi.name), true, unsafe_address(image + cursor));
            publish_function_range(context, host, cursor, end, index, slot, FunctionRangeKind::Home);
            cursor = end;
            slot += 1u64;
        }
        index += 1u64;
    }
    FramePrologue saved = function_frame_prologue(u32(frame.bytes), (flags & 2) != 0, cursor, output, storage);
    if (saved.push_end != cursor) {
        publish_function_range(context, host, cursor, saved.push_end, 0u64, 0u64, FunctionRangeKind::ScratchSave);
    }
    publish_function_range(context, host, saved.push_end, saved.allocate_end, 0u64, frame.bytes, FunctionRangeKind::FrameAllocate);
    publish_function_range(context, host, saved.allocate_end, saved.end, 0u64, 0u64, FunctionRangeKind::NonvolatileSave);
    cursor = saved.end;
    if (hidden) {
        MoveEncoding address_save = copy_scalar_move(abi_call_home(frame.result), abi_call_home(frame.home),
            8, false, unsafe_address(image + cursor));
        u64 end = cursor + address_save.length;
        publish_function_range(context, host, cursor, end, 0u64, frame.result, FunctionRangeKind::ResultAddress);
        cursor = end;
    }
    u64 value = 0u64;
    for (home_slot in u32(first_slot)..4) {
        if (u64(home_slot) == slot) { break; }
        HomeParameter row = homes[home_slot];
        cursor = move_function_parameter(context,row.index,u64(home_slot),frame.home, value, row.abi, inputs, operands, host, image, cursor);
    }
    while (index < count) {
        AbiType abi = abi_type(host.parameter(context,index), host.ir);
        if (abi_has_slot(abi)) {
            cursor = move_function_parameter(context,index,slot,frame.home, value, abi, inputs, operands, host, image, cursor);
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

extern "C" FunctionCode emit_function_code(address context, FunctionCodeInput input, FunctionHost abi, RangeFrameHost storage, ScalarBodyHost scalar) on cpu
    requires nonzero(abi.ir.inspect) requires nonzero(abi.parameter)
    requires nonzero(abi.parameter_origin) requires nonzero(abi.publish)
    requires nonzero(storage.reserve) requires nonzero(storage.publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
 requires nonzero(scalar.reserve) requires nonzero(scalar.commit)
    requires nonzero(scalar.references.external) requires nonzero(scalar.references.defined)
    requires nonzero(scalar.references.print) requires nonzero(scalar.references.direct_call)
    requires nonzero(scalar.references.indirect_call)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.position) requires nonzero(scalar.publish) {
    AbiType result_type = abi_type(input.result, abi.ir);
    FunctionFrame frame = function_frame(input.storage.end, result_type, input.flags);
    if (frame.bytes > 2147483647u64) { return FunctionCode(0u64, 1, 0); }

    u64 entry_bytes = 2u64 + 17u64 + 9u64 * input.storage.count + 4u64 * 9u64 + 24u64
        + 16u64 * input.parameters + 24u64 * u64(input.inputs.count);
    FrameOutput entry = storage.reserve(input.emitter, entry_bytes, 2u64 + input.storage.count);
    AbiOperands operands = abi_operands(scalar);
    FrameEntry prologue = function_prologue(context, input.parameters, frame, input.flags, entry, input.storage, input.inputs, operands, abi);
    u64 exits = 0u64;
    ControlTargets targets = ControlTargets(address_of(exits), address_of(exits), address(), 0u64);
    storage.publish(input.emitter, prologue);
    u32 status = emit_scalar_body(input.emitter, input.code, targets, scalar);
    if (status != 0) { return FunctionCode(0u64, 0, status); }

    u64 result_fields = min(u64(result_type.components.count), u64(input.outputs.count));
    NativeCodeBuffer buffer = scalar.reserve(input.emitter, 26u64 + 48u64 * result_fields);
    AbiValue returned = AbiValue(result_type.components, input.outputs, 0u64, 0u64);
    FunctionReturn result = function_result(frame, input.flags, returned, operands,
        unsafe_address(address_bits(buffer.image) + buffer.end));
    u64 value_end = buffer.end + result.value_length;
    u64 result_end = buffer.end + result.length;
    scalar.commit(input.emitter, result_end);
    if (frame.result_location == ResultLocation::Integer) {
        publish_function_range(context, abi, buffer.end, value_end, 0u64, 0u64, FunctionRangeKind::IntegerResult);
    } else if (frame.result_location == ResultLocation::Float) {
        publish_function_range(context, abi, buffer.end, value_end, 0u64, 0u64, FunctionRangeKind::FloatResult);
    } else if (frame.result_location == ResultLocation::Indirect) {
        publish_function_range(context, abi, buffer.end, value_end, 0u64, frame.result, FunctionRangeKind::IndirectResult);
    }
    if (result.literal_field != 0u64) {
        register_literal(unsafe_position<LiteralUses>(scalar.literals), buffer.end + result.literal_field, result.literal, false);
    }
    if ((input.flags & 1) != 0) {
        publish_function_range(context, abi, value_end, result_end, 0u64, 0u64, FunctionRangeKind::SuccessStatus);
    }

    NativeCodeBuffer exiting = scalar.reserve(input.emitter, 10u64 + 9u64 * input.storage.count);
    FunctionEpilogue tail = function_epilogue(u32(frame.bytes), (input.flags & 2) >> 1,
        input.storage.saved, exiting.image, exiting.end, exits);
    scalar.commit(input.emitter, tail.end);
    publish_function_range(context, abi, exiting.end, tail.saved_end, 0u64, 0u64, FunctionRangeKind::NonvolatileRestore);
    if (tail.frame_end != tail.saved_end) {
        publish_function_range(context, abi, tail.saved_end, tail.frame_end, 0u64, frame.bytes, FunctionRangeKind::FrameRelease);
    }
    if (tail.scratch_end != tail.frame_end) {
        publish_function_range(context, abi, tail.frame_end, tail.scratch_end, 0u64, 0u64, FunctionRangeKind::ScratchRestore);
    }
    publish_function_range(context, abi, tail.scratch_end, tail.end, 0u64, 0u64, FunctionRangeKind::FunctionReturn);
    return FunctionCode(frame.stack, 0, 0);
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

u64 close_map_loop(MapRangeHost host, u64 begin, u64 exit_field, u64 skip_field, u8 step,
    ParallelRangeKind advance, ParallelRangeKind back_edge) on cpu
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit) requires nonzero(host.scalar.tile.observe) {
    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, 8u64);
    RangeEnd range = finish_range(buffer.image, buffer.end, begin, exit_field, skip_field, step);
    host.scalar.commit(host.emitter, range.end);
    if (range.back_edge != buffer.end) {
        map_range_part(host, advance, buffer.end, range.back_edge);
    }
    map_range_part(host, back_edge, range.back_edge, range.end);
    return range.end;
}

void emit_map_packet(MapRangeInput input, MapRangeHost host, ControlTargets targets, u32 data, u32 stride,
    PacketPlanView plan) on cpu
    requires nonzero(host.scalar.addresses.values.ir.inspect)

    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call)
    requires nonzero(host.scalar.tile.observe)
 {
    bool sparse = input.selected != 0;
    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, sparse ? 96u64 : 16u64);
    u64 begin = buffer.end;
    address output = unsafe_address(address_bits(buffer.image) + begin);
    u64 tail = 0u64;
    if (sparse) {
        SparseRangeEncoding encoded = sparse_collect(data, stride, input.word, host.scalar.tile.stack_end, output);
        u64 end = begin + encoded.length;
        host.scalar.commit(host.emitter, end);
        map_range_detail(host, begin, end, input.binding, input.word, ParallelRangeKind::PacketCollect);
        tail = begin + encoded.tail_field;
    } else {
        u64 end = begin + range_bounds(true, output);
        host.scalar.commit(host.emitter, end);
        map_range_part(host, ParallelRangeKind::PacketBounds, begin, end);
        tail = end - 4u64;
    }
    PacketLayout layout = PacketLayout(input.selected, host.scalar.tile.stack_end,
        host.scalar.addresses.buffer_bytes, host.scalar.addresses.stride_field);
    emit_native_body<1>(host.emitter, plan.code, targets, host.scalar, PacketOperands(plan.positions, layout));
    close_map_loop(host, begin, tail, 0u64, sparse ? u8(0) : u8(4),
        ParallelRangeKind::PacketAdvance, ParallelRangeKind::PacketBackEdge);
    if (sparse) {
        NativeCodeBuffer tail_buffer = host.scalar.reserve(host.emitter, 16u64);
        address tail_output = unsafe_address(address_bits(tail_buffer.image) + tail_buffer.end);
        u64 end = tail_buffer.end + sparse_tail(host.scalar.tile.stack_end, tail_output);
        host.scalar.commit(host.emitter, end);
        map_range_part(host, ParallelRangeKind::PacketTail, tail_buffer.end, end);
    }
}

u64 finish_range_frame(u32 frame, FrameSaveLayout storage, u64 exits, address context,
    cfn<NativeCodeBuffer,address,u64> reserve, cfn<void,address,u64> commit) on cpu
    requires nonzero(reserve) requires nonzero(commit) {
    NativeCodeBuffer buffer = reserve(context, 20u64 + 9u64 * storage.count);
    u64 end = range_epilogue(frame, storage, buffer.image, buffer.end, exits);
    commit(context, end);
    return end;
}

RangeBodyProduct emit_map_range(MapRangeInput input, MapRangeHost host, address packet) on cpu
    requires nonzero(host.frame.reserve) requires nonzero(host.frame.publish)

    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)

    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call)
    requires nonzero(host.scalar.tile.observe) {
    bool has_packet = packet != address();
    u64 bytes = range_frame_bytes(input.data_end, has_packet && input.selected != 0);
    if (bytes > 2147483647u64) { return RangeBodyProduct(0, 0, 1); }
    u32 frame = u32(bytes);
    u64 exits = 0u64;
    ControlTargets targets = ControlTargets(address_of(exits), address_of(exits), address(), 0u64);
    RangePrologue entry = range_prologue(frame, input.storage, host.emitter, host.frame);
    map_range_detail(host, 0u64, entry.end, usize(0), frame, ParallelRangeKind::Enter);
    u32 data = u32(input.binding) * host.scalar.addresses.buffer_bytes;
    u32 stride = data + host.scalar.addresses.stride_field;
    if (has_packet) { emit_map_packet(input, host, targets, data, stride, unsafe_position<PacketPlanView>(packet)); }

    NativeCodeBuffer buffer = host.scalar.reserve(host.emitter, 64u64);
    ScalarRangePrefix prefix = scalar_range_prefix(buffer.image, buffer.end, input.selected, data, stride, input.word);
    host.scalar.commit(host.emitter, prefix.end);
    u64 bounds_end = prefix.exit_field + 4u64;
    map_range_part(host, ParallelRangeKind::ScalarBounds, buffer.end, bounds_end);
    if (input.selected != 0) {
        map_range_detail(host, bounds_end, prefix.end, input.binding, input.word,
            ParallelRangeKind::ScalarSelection);
    }
    u8 step = u8(0);
    if (input.phase_count != 0u64) {
        u32 base = host.scalar.tile.stack_end + 4;
        move_tile_base(host, base, 0u64, false);
        emit_map_tile_input(input, host);
        u64 phase = 0u64;
        while (phase < input.phase_count) {
            TilePhaseView row = host.phase(host.plan, phase);
            u64 begin = move_tile_base(host, base, phase, true);
            emit_tile_private_values(host, row.live_in, phase, true);
            u32 status = emit_scalar_body(host.emitter, row.code, targets, host.scalar);
            if (status != 0) { return RangeBodyProduct(entry.stack_bytes, status, 0); }
            if (address_bits(row.step.data) == 0u64) {
                advance_tile_phase(host, row.saved, phase, base, begin);
            } else {
                View value = host.scalar.addresses.values.ir.inspect(row.step);
                if (value.tag == OP_TILE_PUBLISH) {
                    u64 start = host.scalar.position(host.emitter);
                    emit_tile_publish(host.emitter, value, host.scalar);
                    publish_operation(host.emitter, row.step.data, start, false, host.scalar);
                }
                advance_tile_phase(host, row.saved, phase, base, begin);
                if (value.tag == OP_TILE_COLLECTIVE) {
                    u64 start = host.scalar.position(host.emitter);
                    emit_x64_tile_collective(host.emitter, value, host.scalar);
                    publish_operation(host.emitter, row.step.data, start, false, host.scalar);
                }
            }
            phase += 1u64;
        }
    } else {
        if (input.tile_scope != 0) { emit_map_tile_input(input, host); }
        u32 status = emit_scalar_body(host.emitter, input.code, targets, host.scalar);
        if (status != 0) { return RangeBodyProduct(entry.stack_bytes, status, 0); }
        step = u8(1);
    }
    u64 exit = close_map_loop(host, buffer.end, prefix.exit_field, prefix.skip_field, step,
        ParallelRangeKind::ScalarAdvance, ParallelRangeKind::ScalarBackEdge);
    u64 end = finish_range_frame(frame, input.storage, exits, host.emitter, host.scalar.reserve, host.scalar.commit);
    map_range_detail(host, exit, end, usize(0), frame, ParallelRangeKind::Exit);
    return RangeBodyProduct(entry.stack_bytes, 0, 0);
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
    address output) on cpu

 {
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
    requires nonzero(host.values.ir.inspect)
    {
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
    requires nonzero(host.values.ir.inspect)
    {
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
    requires nonzero(host.values.ir.inspect)
    {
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

Span range_code_slice(Span code,usize start,usize end) on cpu {
    return Span(unsafe_address(address_bits(code.data)+start*code.stride),end-start,code.stride);
}

extern "C" RangeBodyProduct emit_custom_range(address emitter, CustomRangeInput input,
    ScalarBodyHost scalar, RangeFrameHost frame) on cpu
    requires nonzero(frame.reserve) requires nonzero(frame.publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
 requires nonzero(scalar.reserve) requires nonzero(scalar.commit)
    requires nonzero(scalar.references.external) requires nonzero(scalar.references.defined)
    requires nonzero(scalar.references.print) requires nonzero(scalar.references.direct_call)
    requires nonzero(scalar.references.indirect_call)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.position) requires nonzero(scalar.publish) {
    u64 frame_bytes = range_frame_bytes(input.storage.end, false);
    if (frame_bytes > 2147483647u64) { return RangeBodyProduct(0, 0, 1); }
    u32 frame_size = u32(frame_bytes);
    RangePrologue entry = range_prologue(frame_size, input.storage, emitter, frame);
    u32 stack_bytes = entry.stack_bytes;
    u64 exits = 0u64;
    ControlTargets targets = ControlTargets(address_of(exits), address_of(exits), address(), 0u64);
    u32 status = emit_scalar_body(emitter, range_code_slice(input.code,0u64,input.body.ends[0]), targets, scalar);
    if (status != 0) { return RangeBodyProduct(stack_bytes, status, 0); }

    NativeCodeBuffer buffer = scalar.reserve(emitter, 16u64);
    u64 begin = buffer.end;
    address output = unsafe_address(address_bits(buffer.image) + begin);
    u64 bounds_end = begin + range_bounds(false, output);
    scalar.commit(emitter, bounds_end);

    u64 breaks = 0u64;
    ControlTargets body_targets = targets;
    if (input.body.break_on_head != 0) {
        body_targets = ControlTargets(targets.function, targets.block, address_of(breaks), begin);
    }
    status = emit_scalar_body(emitter, range_code_slice(input.code,input.body.ends[0],input.body.ends[1]), body_targets, scalar);
    if (status != 0) { return RangeBodyProduct(stack_bytes, status, 0); }
    buffer = scalar.reserve(emitter, 8u64);
    RangeEnd range = finish_range(buffer.image, buffer.end, begin, bounds_end - 4u64, 0u64, u8(1));
    scalar.commit(emitter, range.end);
    patch_control_branches(buffer.image, range.end, breaks);

    status = emit_scalar_body(emitter, range_code_slice(input.code,input.body.ends[1],input.code.count), targets, scalar);
    if (status != 0) { return RangeBodyProduct(stack_bytes, status, 0); }
    if (input.plan.publish != 0) {
        usize summary_count=input.summary.count+input.plan.summary_extra;
        buffer = scalar.reserve(emitter, 16u64 + 24u64 * summary_count);
        output = unsafe_address(address_bits(buffer.image) + buffer.end);
        Span empty = Span(address(), 0u64, 0u64);
        AbiValue summary = AbiValue(input.summary, empty, input.body.carry, input.plan.summary_words);
        u64 bytes = abi_value(stack_bytes, summary_count, AbiMemoryMode::RangeSummary,
            summary, abi_operands(scalar), output);
        scalar.commit(emitter, buffer.end + bytes);
    }
    finish_range_frame(frame_size, input.storage, exits, emitter, scalar.reserve, scalar.commit);
    return RangeBodyProduct(stack_bytes, 0, 0);
}

extern "C" void release_literal_uses(read LiteralUses uses) on cpu {
    drop_literal_uses(uses);
}

extern "C" void finish_tail(u64 end,u32 stack_bytes,u64 probe,read LiteralUses literals,Span operations,u8 prolog,
    address context,TailHost host) on cpu requires nonzero(host.reserve) requires nonzero(host.complete)
    requires nonzero(host.references.reserve) requires nonzero(host.references.publish) {
    write_code_tail(end, stack_bytes, probe, literals, operations, prolog, context, host);
}

extern "C" u64 scalar_math_outgoing(ScalarMathOperation operation) on cpu {
    return scalar_math_outgoing_bytes(operation);
}

extern "C" u64 texture_sample_ir(Span coordinate, u64 lod, Span result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.register) requires nonzero(storage.emit) requires nonzero(storage.texture)
    requires nonzero(storage.copy_registers) requires nonzero(storage.append) requires nonzero(storage.take) {
    return lower_texture_sample_ir(coordinate, lod, result, first_register, storage);
}

extern "C" void emit_builtin_range(RangeSource source, RangeEntry entry, usize key, RangeLeafStorage storage)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(storage.reserve) requires nonzero(storage.complete)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish) {
    emit_builtin_range_entry(source, entry, key, storage);
}

extern "C" CustomSource resolve_custom_range(RangeSource source,CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect) {
    return resolve_custom_range_source(source, pass);
}

extern "C" void emit_ranges(RangeSource source, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(sink.leaf.reserve) requires nonzero(sink.leaf.complete)
    requires nonzero(sink.leaf.references.reserve) requires nonzero(sink.leaf.references.publish)
    requires nonzero(sink.entry) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.move_code)
    requires nonzero(sink.stage.move_initializers) requires nonzero(sink.stage.put_continuation) {
    emit_range_entries(source, sink);
}
