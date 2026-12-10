module bootstrap.x64_body;
import blink.windows.native_rows;
import bootstrap.ir_dataflow;
import bootstrap.scalar_values;
import bootstrap.x64_step;
import bootstrap.x64_tail;

enum ControlJump:u32 { Always=0; Zero=1; Nonzero=2; };

const u64 NO_CONTROL_FRAME = 0xffffffffffffffffu64;

enum BodyFrameKind:u32 {
    Body = 0;
    BranchFirst = 1;
    BranchOther = 2;
    LoopTest = 3;
    LoopBody = 4;
    ScopeBody = 5;
};

struct BodyFrame {
    BodyFrameKind kind;
    u32 has_operations;
    Span code;
    u64 index;
    u64 start;
    address instruction;
    u64 cond_register;
    u64 patch_slot;
    u64 patch_head;
    u64 loop_begin;
    u64 block_frame;
    u64 loop_exit_frame;
};

void load_control_value<const Packet:u32 in {0,1}>(address emitter, usize register,
    ScalarBodyHost host, ColorPositions positions) on cpu {
    if (Packet == 1) {
        NativeCodeBuffer buffer = code_reserve(host.code, 16u64);
        u64 start = address_bits(buffer.image) + buffer.end;
        MoveLocation source = packet_location(positions, register);
        code_commit(host.code, packet_lane_at(start, source, u8(0), u8(0)) - address_bits(buffer.image));
    } else {
        ScalarValueHost values = host.addresses.values;
        MoveLocation source = scalar_position(values.positions, register);
        ScalarEncoding scalar = register_encoding(values.registers, register);
        NativeCodeBuffer buffer = code_reserve(host.code, 24u64);
        address output = unsafe_address(address_bits(buffer.image) + buffer.end);
        MoveEncoding copy = copy_scalar_move(move_gpr(u8(0)), source, scalar.width / 8,
            scalar.kind == ScalarKind::Signed, output);
        code_commit(host.code, buffer.end + copy.length);
        if (copy.literal_field != 0u64) {
            register_literal(unsafe_position<LiteralUses>(host.literals), buffer.end + copy.literal_field, source.value, false);
        }
    }
}

BodyFrame load_body_frame(Rows stack, u64 index) on cpu {
    return unsafe_position<BodyFrame>(unsafe_address(address_bits(stack.data) + index * size_of<BodyFrame>()));
}

void store_body_frame(Rows stack, u64 index, BodyFrame frame) on cpu {
    unsafe_position<BodyFrame>(unsafe_address(address_bits(stack.data) + index * size_of<BodyFrame>())) = frame;
}

void push_body_frame(inout Rows stack, BodyFrame frame) on cpu {
    if (stack.count == stack.capacity) {
        u64 capacity = stack.capacity == 0u64 ? 16u64 : stack.capacity * 2u64;
        address data = realloc_bytes(stack.data, capacity * size_of<BodyFrame>());
        if (data == address()) { abort_memory(); }
        stack.data = data;
        stack.capacity = capacity;
    }
    store_body_frame(stack, stack.count, frame);
    stack.count += 1u64;
}

void push_span_frame(inout Rows stack, Span span, address code_store, u64 loop_begin,
    u64 block_frame, u64 loop_exit_frame) on cpu {
    u64 start = span.count != 0u64 ? code_position(code_store) : 0u64;
    push_body_frame(stack, BodyFrame(BodyFrameKind::Body, 0, span, 0u64, start, address(),
        0u64, 0u64, 0u64, loop_begin, block_frame, loop_exit_frame));
}

u64 emit_deferred_branch(address code, u64 previous) on cpu {
    NativeCodeBuffer buffer = code_reserve(code, 5u64);
    u64 field = buffer.end + 1u64;
    u64 output = jump_field(address_bits(buffer.image) + buffer.end);
    write_word(output, previous == 0u64 ? 0 : u32(field - previous));
    code_commit(code, field + 4u64);
    return field;
}

void defer_frame_branch(inout Rows stack, u64 target_frame, inout u64 fallback_head, address code) on cpu {
    if (target_frame != NO_CONTROL_FRAME) {
        BodyFrame target = load_body_frame(stack, target_frame);
        target.patch_head = emit_deferred_branch(code, target.patch_head);
        store_body_frame(stack, target_frame, target);
    } else {
        fallback_head = emit_deferred_branch(code, fallback_head);
    }
}

u64 append_control_jump(ControlJump branch, address code) on cpu {
    NativeCodeBuffer buffer = code_reserve(code, 9u64);
    u8 condition = branch == ControlJump::Always ? u8(0) :
        (branch == ControlJump::Zero ? u8(0x84) : u8(0x85));
    u32 test_bits = branch == ControlJump::Always ? 0 : 32;
    u64 bytes = encode_branch(condition, test_bits, unsafe_address(address_bits(buffer.image) + buffer.end));
    u64 end = buffer.end + bytes;
    code_commit(code, end);
    return end - 4u64;
}

void append_control_back_edge(u64 target, address code) on cpu {
    NativeCodeBuffer buffer = code_reserve(code, 5u64);
    u64 bytes = jump_to(buffer.end, target, unsafe_address(address_bits(buffer.image) + buffer.end));
    code_commit(code, buffer.end + bytes);
}

void patch_control_here(NativeCodeBuffer buffer, u64 field) on cpu {
    patch_relative(unsafe_address(address_bits(buffer.image) + field), field, buffer.end);
}

u64 publish_operation(address emitter, address instruction, u64 start, bool nested, ScalarBodyHost host) on cpu
    requires nonzero(host.publish) {
    u64 end = code_position(host.code);
    host.publish(emitter, instruction, NativeOperationRange(start, end, u32(nested)));
    return end;
}

void finish_control_frame(inout Rows stack, address emitter, address instruction,
    bool nested, ScalarBodyHost host) on cpu
    requires nonzero(host.publish) {
    stack.count -= 1u64;
    u64 parent_index = stack.count - 1u64;
    BodyFrame parent = load_body_frame(stack, parent_index);
    parent.start = publish_operation(emitter, instruction, parent.start, nested, host);
    store_body_frame(stack, parent_index, parent);
}

// Single-step state transition for the iterative structured body emitter.
u32 step_native_body<const Packet:u32 in {0,1}>(inout Rows stack, inout bool last_has_ops,
    address emitter, inout ControlTargets targets, ScalarBodyHost host, PacketOperands packet) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe)
    requires nonzero(host.publish) {
    u64 top = stack.count - 1u64;
    BodyFrame frame = load_body_frame(stack, top);
    if (frame.kind == BodyFrameKind::Body) {
        if (frame.index >= frame.code.count) {
            last_has_ops = frame.code.count != 0u64;
            stack.count -= 1u64;
            return u32(ScalarBodyStatus::Done);
        }
        address entry = unsafe_address(address_bits(frame.code.data) + frame.index * u64(frame.code.stride));
        address instruction = Packet == 1 ? unsafe_position<PacketBodyStep>(entry).instruction : entry;
        View value = host.addresses.values.ir.inspect(Node(instruction, N_INSTRUCTION));
        u64 next_index = frame.index + 1u64;
        if (Packet == 1) {
            PacketBodyStep step = unsafe_position<PacketBodyStep>(entry);
            next_index = frame.index + 1u64 + step.first_count + step.second_count;
            PacketPlanOperation operation = step.decision.operation;
            if (u32(operation) < u32(PacketPlanOperation::If)) {
                u64 capacity = 256u64;
                if (operation == PacketPlanOperation::ViewLoad) { capacity = 1024u64; }
                if (operation == PacketPlanOperation::Load || operation == PacketPlanOperation::Store) { capacity = 512u64; }
                NativeCodeBuffer buffer = code_reserve(host.code, capacity);
                address output = unsafe_address(address_bits(buffer.image) + buffer.end);
                u64 count = emit_packet_step(value, step.decision, packet, host.addresses.values, output);
                code_commit(host.code, buffer.end + count);
                frame.index = next_index;
                frame.start = publish_operation(emitter, instruction, frame.start, false, host);
                store_body_frame(stack, top, frame);
                return u32(ScalarBodyStatus::Done);
            }
            address first = unsafe_address(address_bits(entry) + u64(frame.code.stride));
            address second = unsafe_address(address_bits(first) + step.first_count * u64(frame.code.stride));
            value.first = Span(first, step.first_count, frame.code.stride);
            value.second = Span(second, step.second_count, frame.code.stride);
        } else {
            if (value.tag < OP_BRANCH || value.tag > OP_RAISE) {
                u32 status = emit_scalar_step(emitter, value, host);
                if (status != 0) { return status; }
                frame.index = next_index;
                frame.start = publish_operation(emitter, instruction, frame.start, false, host);
                store_body_frame(stack, top, frame);
                return u32(ScalarBodyStatus::Done);
            }
        }
        frame.index = next_index;
        store_body_frame(stack, top, frame);
        u32 kind = value.tag;
        if (kind == OP_BRANCH) {
            load_control_value<Packet>(emitter, value.a, host, packet.positions);
            Span first = value.first;
            Span other = value.second;
            ControlJump branch = ControlJump::Zero;
            if (first.count == 0u64) {
                first = value.second;
                other = value.first;
                branch = ControlJump::Nonzero;
            }
            u64 alternate = append_control_jump(branch, host.code);
            push_body_frame(stack, BodyFrame(BodyFrameKind::BranchFirst, 0, other, 0u64, 0u64,
                instruction, 0u64, alternate, 0u64, frame.loop_begin, frame.block_frame, frame.loop_exit_frame));
            push_span_frame(stack, first, host.code, frame.loop_begin, frame.block_frame, frame.loop_exit_frame);
        } else if (kind == OP_LOOP_VALUE) {
            u64 begin = code_position(host.code);
            push_body_frame(stack, BodyFrame(BodyFrameKind::LoopTest, 0, value.second, 0u64, 0u64,
                instruction, value.a, begin, 0u64, frame.loop_begin, frame.block_frame, frame.loop_exit_frame));
            push_span_frame(stack, value.first, host.code, frame.loop_begin, frame.block_frame, frame.loop_exit_frame);
        } else if (kind == OP_SCOPE) {
            u64 scope_index = stack.count;
            push_body_frame(stack, BodyFrame(BodyFrameKind::ScopeBody, 0, Span(address(), 0u64, 0u64), 0u64, 0u64,
                instruction, 0u64, 0u64, 0u64, frame.loop_begin, frame.block_frame, frame.loop_exit_frame));
            push_span_frame(stack, value.first, host.code, frame.loop_begin, scope_index, frame.loop_exit_frame);
        } else if (kind == OP_CONTINUE_VALUE) {
            append_control_back_edge(frame.loop_begin, host.code);
            frame.start = publish_operation(emitter, instruction, frame.start, false, host);
            store_body_frame(stack, top, frame);
        } else {
            if (kind == OP_RAISE) {
                load_control_value<Packet>(emitter, value.a, host, packet.positions);
                targets.exits = emit_deferred_branch(host.code, targets.exits);
            } else if (kind == OP_BREAK_VALUE) {
                defer_frame_branch(stack, frame.loop_exit_frame, targets.breaks, host.code);
            } else {
                defer_frame_branch(stack, frame.block_frame, targets.exits, host.code);
            }
            frame.start = publish_operation(emitter, instruction, frame.start, false, host);
            store_body_frame(stack, top, frame);
        }
    } else if (frame.kind == BodyFrameKind::BranchFirst) {
        frame.has_operations = u32(last_has_ops);
        if (frame.code.count != 0u64) {
            u64 end = append_control_jump(ControlJump::Always, host.code);
            patch_control_here(code_reserve(host.code, 0u64), frame.patch_slot);
            frame.kind = BodyFrameKind::BranchOther;
            frame.patch_slot = end;
            store_body_frame(stack, top, frame);
            push_span_frame(stack, frame.code, host.code, frame.loop_begin, frame.block_frame, frame.loop_exit_frame);
        } else {
            patch_control_here(code_reserve(host.code, 0u64), frame.patch_slot);
            finish_control_frame(stack, emitter, frame.instruction, frame.has_operations != 0, host);
        }
    } else if (frame.kind == BodyFrameKind::BranchOther) {
        bool nested = frame.has_operations != 0 || last_has_ops;
        patch_control_here(code_reserve(host.code, 0u64), frame.patch_slot);
        finish_control_frame(stack, emitter, frame.instruction, nested, host);
    } else if (frame.kind == BodyFrameKind::LoopTest) {
        frame.has_operations = u32(last_has_ops);
        load_control_value<Packet>(emitter, frame.cond_register, host, packet.positions);
        u64 end = append_control_jump(ControlJump::Zero, host.code);
        u64 begin = frame.patch_slot;
        frame.kind = BodyFrameKind::LoopBody;
        frame.patch_slot = end;
        frame.patch_head = 0u64;
        frame.loop_begin = begin;
        store_body_frame(stack, top, frame);
        push_span_frame(stack, frame.code, host.code, begin, frame.block_frame, top);
    } else if (frame.kind == BodyFrameKind::LoopBody) {
        bool nested = frame.has_operations != 0 || last_has_ops;
        append_control_back_edge(frame.loop_begin, host.code);
        NativeCodeBuffer buffer = code_reserve(host.code, 0u64);
        patch_control_here(buffer, frame.patch_slot);
        patch_control_branches(buffer.image, buffer.end, frame.patch_head);
        finish_control_frame(stack, emitter, frame.instruction, nested, host);
    } else {
        NativeCodeBuffer buffer = code_reserve(host.code, 0u64);
        patch_control_branches(buffer.image, buffer.end, frame.patch_head);
        finish_control_frame(stack, emitter, frame.instruction, last_has_ops, host);
    }
    return u32(ScalarBodyStatus::Done);
}

// Iterative structured body emitter: walks nested control frames on an explicit stack
// with the same control targets, code buffer, and source observations for both scalar and packet paths.
u32 emit_native_body<const Packet:u32 in {0,1}>(address emitter, Span code, inout ControlTargets targets,
    ScalarBodyHost host, PacketOperands packet) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe)
    requires nonzero(host.publish) {
    if (code.count == 0u64) { return u32(ScalarBodyStatus::Done); }
    Rows stack = empty_rows();
    push_span_frame(stack, code, host.code, targets.loop_begin, NO_CONTROL_FRAME, NO_CONTROL_FRAME);
    bool last_has_ops = false;
    while (stack.count != 0u64) {
        u32 status = step_native_body<Packet>(stack, last_has_ops, emitter, targets, host, packet);
        if (status != 0) {
            free_bytes(stack.data);
            return status;
        }
    }
    free_bytes(stack.data);
    return u32(ScalarBodyStatus::Done);
}

u32 emit_scalar_body(address emitter, Span code, inout ControlTargets targets, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe)
    requires nonzero(host.publish) {
    PacketOperands unused = PacketOperands(ColorPositions(Span(address(), 0u64, 0u64), 0u64),
        PacketLayout(0, 0, 0, 0));
    return emit_native_body<0>(emitter, code, targets, host, unused);
}

void emit_packet_body(address emitter, Span code, inout ControlTargets targets, ScalarBodyHost host, PacketOperands packet) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe)
    requires nonzero(host.publish) {
    emit_native_body<1>(emitter, code, targets, host, packet);
}

u32 emit_map_tile_phase(MapRangeHost host, inout ControlTargets targets, u32 base, u64 phase) on cpu
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.tile.observe) {
    TilePhaseView row = host.phase(host.plan, phase);
    u64 begin = move_tile_base(host, base, phase, true);
    emit_tile_private_values(host, row.live_in, phase, true);
    u32 status = emit_scalar_body(host.emitter, row.code, targets, host.scalar);
    if (status != 0) { return status; }
    if (address_bits(row.step.data) == 0u64) {
        advance_tile_phase(host, row.saved, phase, base, begin);
        return 0;
    }
    View value = host.scalar.addresses.values.ir.inspect(row.step);
    if (value.tag == OP_TILE_PUBLISH) {
        u64 start = code_position(host.scalar.code);
        emit_tile_publish(host.emitter, value, host.scalar);
        publish_operation(host.emitter, row.step.data, start, false, host.scalar);
    }
    advance_tile_phase(host, row.saved, phase, base, begin);
    if (value.tag == OP_TILE_COLLECTIVE) {
        u64 start = code_position(host.scalar.code);
        emit_x64_tile_collective(host.emitter, value, host.scalar);
        publish_operation(host.emitter, row.step.data, start, false, host.scalar);
    }
    return 0;
}

u32 emit_map_tile_phases(u64 phase_count, MapRangeHost host, inout ControlTargets targets, u32 base) on cpu
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.tile.observe) {
    u64 phase = 0u64;
    while (phase < phase_count) {
        u32 status = emit_map_tile_phase(host, targets, base, phase);
        if (status != 0) { return status; }
        phase += 1u64;
    }
    return 0;
}
