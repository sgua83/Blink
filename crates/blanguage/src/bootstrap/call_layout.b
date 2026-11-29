module bootstrap.call_layout;
import bootstrap.x64_instruction;
import bootstrap.ir_dataflow;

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
    u64 bytes = (data_bytes + 15u64) & ~15u64;
    if (!scratch && bytes != 0u64) { bytes += 8u64; }
    u64 home = bytes + (scratch ? 16u64 : 8u64);
    return FunctionFrame(bytes, home, result_at, bytes + (scratch ? 8u64 : 0u64), location);
}

struct HomeParameter { u64 index; u64 values; AbiMemoryMode mode; };

AbiMemoryMode parameter_mode(AbiType abi) on cpu {
    return abi.value && abi_indirect(abi.size, abi.alignment)
        ? AbiMemoryMode::IndirectParameter : AbiMemoryMode::StackLoad;
}

u64 move_function_parameter(address context, u64 index, u64 slot, u64 home, inout u64 first,
    u64 count, AbiMemoryMode mode, FunctionHost host, u64 image, u64 start) on cpu
    requires nonzero(host.loan) requires nonzero(host.component) requires nonzero(host.publish) {
    CallValueLoan value = host.loan(context, index, first, count);
    u64 cursor = abi_call_value_at(image + start, u32(home + abi_slot_home(0u64, slot)), value, mode, host.component) - image;
    host.publish(context, FunctionRange(start, cursor, index, slot, FunctionRangeKind::Input));
    first += count;
    return cursor;
}

FrameEntry function_prologue(address context, u64 count, FunctionFrame frame,
    u32 flags, FrameOutput output, FunctionHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.parameter) requires nonzero(host.loan)
    requires nonzero(host.component) requires nonzero(host.publish) {
    u64 image = address_bits(output.code);
    u64 cursor = 0u64;
    bool hidden = frame.result_location == ResultLocation::Indirect;
    if (hidden) {
        cursor = argument_register(u8(0), 0, true, output.code);
        host.publish(context, FunctionRange(0u64, cursor, 0u64, 0u64, FunctionRangeKind::HiddenHome));
    }
    u64 first_slot = hidden ? 1u64 : 0u64;
    HomeParameter empty = HomeParameter(0u64, 0u64, AbiMemoryMode::StackLoad);
    array<HomeParameter,4> homes = array<HomeParameter,4>(empty,empty,empty,empty);
    u64 slot = first_slot;
    u64 index = 0u64;
    while (index < count && slot < 4u64) {
        FunctionParameter parameter = host.parameter(context,index);
        AbiType abi = abi_type(parameter.ty, host.ir);
        if (abi_has_slot(abi)) {
            homes[u32(slot)] = HomeParameter(index,parameter.values,parameter_mode(abi));
            u64 end = cursor + argument_register(u8(slot), abi_float_width(abi.name), true, unsafe_address(image + cursor));
            host.publish(context, FunctionRange(cursor, end, index, slot, FunctionRangeKind::Home));
            cursor = end;
            slot += 1u64;
        }
        index += 1u64;
    }
    FramePrologue saved = function_frame_prologue(u32(frame.bytes), (flags & 2) != 0, cursor, output);
    if (saved.push_end != cursor) {
        host.publish(context, FunctionRange(cursor, saved.push_end, 0u64, 0u64, FunctionRangeKind::ScratchSave));
    }
    host.publish(context, FunctionRange(saved.push_end, saved.allocate_end, 0u64, frame.bytes, FunctionRangeKind::FrameAllocate));
    host.publish(context, FunctionRange(saved.allocate_end, saved.end, 0u64, 0u64, FunctionRangeKind::NonvolatileSave));
    cursor = saved.end;
    if (hidden) {
        MoveEncoding address_save = copy_scalar_move(abi_call_home(frame.result), abi_call_home(frame.home),
            8, false, unsafe_address(image + cursor));
        u64 end = cursor + address_save.length;
        host.publish(context, FunctionRange(cursor, end, 0u64, frame.result, FunctionRangeKind::ResultAddress));
        cursor = end;
    }
    u64 value = 0u64;
    for (home_slot in u32(first_slot)..4) {
        if (u64(home_slot) == slot) { break; }
        HomeParameter row = homes[home_slot];
        cursor = move_function_parameter(context,row.index,u64(home_slot),frame.home,value,row.values,row.mode,host,image,cursor);
    }
    while (index < count) {
        FunctionParameter parameter = host.parameter(context,index);
        AbiType abi = abi_type(parameter.ty, host.ir);
        if (abi_has_slot(abi)) {
            cursor = move_function_parameter(context,index,slot,frame.home,value,parameter.values,parameter_mode(abi),host,image,cursor);
            slot += 1u64;
        }
        index += 1u64;
    }
    u8 prolog = saved.operations != 0u64 ? u8(saved.end) : u8(0);
    return FrameEntry(cursor, saved.probe_field, saved.operations, prolog);
}

FunctionReturn function_result(FunctionFrame frame, u32 flags, CallValueLoan value,
    cfn<AbiValueComponent,address,u64> component, address output)
    on cpu requires nonzero(component) {
    u64 start = address_bits(output);
    u64 cursor = start;
    u64 literal = 0u64;
    u64 field = 0u64;
    bool fallible = (flags & 1) != 0;
    if (frame.result_location == ResultLocation::Indirect) {
        AbiMemoryMode mode = fallible ? AbiMemoryMode::FallibleResult : AbiMemoryMode::IndirectResult;
        cursor = abi_call_value_at(start, u32(frame.result), value, mode, component);
    } else if (frame.result_location == ResultLocation::Float) {
        AbiValueComponent scalar = component(address_of(value), 0u64);
        MoveLocation xmm0 = MoveLocation(0u64, u8(1), u8(0), u8(255), u8(0));
        MoveEncoding copy = copy_scalar_move(xmm0, scalar.location, scalar.scalar.width / 8, false, output);
        cursor += copy.length;
        literal = scalar.location.value;
        field = copy.literal_field;
    } else if (frame.result_location == ResultLocation::Integer) {
        cursor = abi_call_value_at(start, 0, value, AbiMemoryMode::PackIntegerResult, component);
    }
    u64 value_length = cursor - start;
    if (fallible) {
        unsafe_position<u8>(unsafe_address(cursor)) = u8(0x31);
        unsafe_position<u8>(unsafe_address(cursor + 1u64)) = u8(0xc0);
        cursor += 2u64;
    }
    return FunctionReturn(cursor - start, value_length, literal, field);
}

extern "C" FunctionCode emit_function_code(address context, FunctionCodeInput input, FunctionCodeHost host) on cpu
    requires nonzero(host.abi.ir.inspect) requires nonzero(host.abi.parameter) requires nonzero(host.abi.loan)
    requires nonzero(host.abi.component) requires nonzero(host.abi.publish)
    requires nonzero(host.entry) requires nonzero(host.body) requires nonzero(host.reserve)
    requires nonzero(host.result) requires nonzero(host.commit) requires nonzero(host.literal)
    requires nonzero(host.exit_buffer) {
    AbiType result_type = abi_type(input.result, host.abi.ir);
    FunctionFrame frame = function_frame(input.data_end, result_type, input.flags);
    if (frame.bytes > 2147483647u64) { return FunctionCode(0u64, 1); }

    u64 entry_bytes = 2u64 + 17u64 + 9u64 * input.saved + 4u64 * 9u64 + 24u64
        + 16u64 * input.parameters + 24u64 * input.inputs;
    FrameOutput entry = host.entry(context, entry_bytes, 2u64 + input.saved);
    FrameEntry prologue = function_prologue(context, input.parameters, frame, input.flags, entry, host.abi);
    u64 exits = 0u64;
    ControlTargets targets = ControlTargets(address_of(exits), address_of(exits), address(), 0u64);
    if (host.body(context, prologue, targets) == 0) { return FunctionCode(0u64, 0); }

    u64 result_fields = min(u64(result_type.components.count), input.outputs);
    NativeCodeBuffer buffer = host.reserve(context, 26u64 + 48u64 * result_fields);
    FunctionReturn result = function_result(frame, input.flags, host.result(context), host.abi.component,
        unsafe_address(address_bits(buffer.image) + buffer.end));
    u64 value_end = buffer.end + result.value_length;
    u64 result_end = buffer.end + result.length;
    host.commit(context, result_end);
    if (frame.result_location == ResultLocation::Integer) {
        host.abi.publish(context, FunctionRange(buffer.end, value_end, 0u64, 0u64, FunctionRangeKind::IntegerResult));
    } else if (frame.result_location == ResultLocation::Float) {
        host.abi.publish(context, FunctionRange(buffer.end, value_end, 0u64, 0u64, FunctionRangeKind::FloatResult));
    } else if (frame.result_location == ResultLocation::Indirect) {
        host.abi.publish(context, FunctionRange(buffer.end, value_end, 0u64, frame.result, FunctionRangeKind::IndirectResult));
    }
    host.literal(context, buffer.end, result.literal, result.literal_field);
    if ((input.flags & 1) != 0) {
        host.abi.publish(context, FunctionRange(value_end, result_end, 0u64, 0u64, FunctionRangeKind::SuccessStatus));
    }

    FunctionExitBuffer exiting = host.exit_buffer(context, 10u64 + 9u64 * input.saved);
    FunctionEpilogue tail = function_epilogue(u32(frame.bytes), (input.flags & 2) >> 1,
        exiting.saved, exiting.code.image, exiting.code.end, exits);
    host.commit(context, tail.end);
    host.abi.publish(context, FunctionRange(exiting.code.end, tail.saved_end, 0u64, 0u64, FunctionRangeKind::NonvolatileRestore));
    if (tail.frame_end != tail.saved_end) {
        host.abi.publish(context, FunctionRange(tail.saved_end, tail.frame_end, 0u64, frame.bytes, FunctionRangeKind::FrameRelease));
    }
    if (tail.scratch_end != tail.frame_end) {
        host.abi.publish(context, FunctionRange(tail.frame_end, tail.scratch_end, 0u64, 0u64, FunctionRangeKind::ScratchRestore));
    }
    host.abi.publish(context, FunctionRange(tail.scratch_end, tail.end, 0u64, 0u64, FunctionRangeKind::FunctionReturn));
    return FunctionCode(frame.stack, 0);
}
