module bootstrap.x64_step;
import bootstrap.ir_dataflow;
import bootstrap.scalar_values;
import bootstrap.x64_scalar;
import bootstrap.x64_storage;
import bootstrap.x64_tail;
import bootstrap.x64_texture;
import bootstrap.x64_tile;
import codec.builtin_type;

void body_scalar_value(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect) {
    NativeCodeBuffer buffer = code_reserve(host.code, 128u64);
    address output = unsafe_address(address_bits(buffer.image) + buffer.end);
    ScalarValueEncoding encoded = emit_scalar_value(value, host.addresses.values, output);
    code_commit(host.code, buffer.end + encoded.length);
    if (encoded.math.length != 0) {
        array<u8,12> dll = "ucrtbase.dll";
        Span library = Span(address_of(dll[0]), 12u64, 1u64);
        Span name = Span(address_of(encoded.math.name[0]), usize(encoded.math.length), 1u64);
        u64 field = buffer.end + encoded.math.field;
        code_push_external(host.code, field, library, name);
        code_push_direct_call(host.code, field);
    }
    if (encoded.first.field != 0u64) {
        register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + encoded.first.field, encoded.first.bits, encoded.first.wide != 0);
    }
    if (encoded.second.field != 0u64) {
        register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + encoded.second.field, encoded.second.bits, encoded.second.wide != 0);
    }
}

void emit_print_site(address emitter, View value, ScalarBodyHost host) on cpu {
    ScalarValueHost values = host.addresses.values;
    NativeCodeBuffer buffer = code_reserve(host.code, 84u64);
    SymbolEncoding code = print_call(scalar_position(values.positions, value.a),
        scalar_position(values.positions, value.b), register_encoding(values.registers, value.b),
        register_encoding(values.registers, value.a), unsafe_address(address_bits(buffer.image) + buffer.end));
    code_commit(host.code, buffer.end + code.length);
    u64 field = buffer.end + code.field;
    code_push_print(host.code, field, x64_register_scalar(values.registers, value.b));
    code_push_direct_call(host.code, field);
}

// Target tags come from the original call IR.
const u32 EXTERNAL_CALL_TARGET = 0;

void publish_direct_reference(address code, View target, u64 field) on cpu {
    if (target.tag == EXTERNAL_CALL_TARGET) {
        code_push_external(code, field, target.first, target.second);
    } else {
        code_push_defined(code, field, target.first);
    }
}

void emit_function_address(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect) {
    ScalarValueHost values = host.addresses.values;
    View target = values.ir.inspect(value.left);
    bool indirect = target.tag == INDIRECT_CALL_TARGET;
    NativeCodeBuffer buffer = code_reserve(host.code, 48u64);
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
    code_commit(host.code, buffer.end + code.length + store.length);
    if (!indirect) {
        publish_direct_reference(host.code, target, buffer.end + code.field);
    }
}

void emit_call(address context, View instruction, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect) {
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
        NativeCodeBuffer prefix = code_reserve(host.code, 48u64);
        u64 start = address_bits(prefix.image) + prefix.end;
        u64 cursor = start;
        if (indirect_target) {
            MoveEncoding saved = copy_scalar_move(abi_call_home(frame.target), scalar_position(values.positions, target.a),
                8, false, unsafe_address(cursor));
            cursor += saved.length;
        }
        if (hidden) { cursor += abi_stack_pointer(u32(frame.homes), 0, unsafe_address(cursor)); }
        code_commit(host.code, prefix.end + cursor - start);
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
            NativeCodeBuffer buffer = code_reserve(host.code, capacity);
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
            code_commit(host.code, buffer.end + cursor - start);
            if (slot < 4u64) { register_widths[u32(slot)] = abi_float_width(value.name); }
            slot += 1u64;
        }
        index += 1u64;
    }

    NativeCodeBuffer terminal = code_reserve(host.code, 192u64 + 48u64 * u64(results.count));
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
    code_commit(host.code, terminal.end + cursor - start);
    if (indirect_target) {
        code_push_indirect_call(host.code);
    } else {
        publish_direct_reference(host.code, target, relocation);
        code_push_direct_call(host.code, relocation);
    }
}

u32 emit_scalar_step(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe) {
    u32 kind = value.tag;
    if (kind == OP_INVOKE) {
        emit_call(emitter, value, host);
    } else if (kind == OP_PRINT) {
        emit_print_site(emitter, value, host);
    } else if (kind == OP_TEXTURE_SAMPLE || kind == OP_TEXTURE_STORE || kind == OP_CLEANUP) {
        return u32(ScalarBodyStatus::Unlowered);
    } else if (kind <= OP_TEXTURE_FETCH) {
        NativeCodeBuffer buffer = code_reserve(host.code, 248u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        code_commit(host.code, buffer.end + emit_texture_access(value, host, output));
    } else if (kind == OP_APPEND) {
        NativeCodeBuffer buffer = code_reserve(host.code, 148u64 + u64(value.first.count) * 24u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        code_commit(host.code, buffer.end + emit_append(value, host.addresses.values, host.addresses.buffer_bytes, host.addresses.stride_field, output));
    } else if (kind == OP_ATOMIC) {
        NativeCodeBuffer buffer = code_reserve(host.code, 312u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        code_commit(host.code, buffer.end + emit_atomic(value, host.addresses, output));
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
        NativeCodeBuffer buffer = code_reserve(host.code, 112u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        code_commit(host.code, buffer.end + emit_view_load(value, host.addresses.values, output));
    } else if (kind == OP_LOAD_INDEXED || kind == OP_STORE_INDEXED ||
        kind == OP_TILE_LOAD || kind == OP_POSITION_ADDRESS) {
        NativeCodeBuffer buffer = code_reserve(host.code, 208u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        code_commit(host.code, buffer.end + emit_indexed_storage(value, host.addresses, output));
    } else if (kind == OP_FUNCTION_ADDRESS) {
        emit_function_address(emitter, value, host);
    } else if (kind == OP_CONSTANT || (kind >= OP_BUFFER_STRIDE && kind <= OP_STORE)) {
        NativeCodeBuffer buffer = code_reserve(host.code, 68u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        ScalarStorageHost storage = ScalarStorageHost(host.addresses.values,
            host.addresses.buffer_bytes, host.addresses.stride_field);
        ScalarStorageEncoding encoded = emit_scalar_storage(value, storage, output);
        code_commit(host.code, buffer.end + encoded.length);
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
