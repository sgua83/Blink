module bootstrap.application_writes;
import bootstrap.application_snapshot;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import codec.builtin_type;
import blink.windows.native_rows;

const u32 INDEXED_VIEW = 1;

address item_at(Span span, usize index) on cpu {
    return unsafe_address(address_bits(span.data) + index * span.stride);
}

usize register_at(Span words, usize index) on cpu {
    return unsafe_position<usize>(item_at(words, index));
}

u8 register_scalar_byte(Span registers, usize reg) on cpu {
    return unsafe_position<u8>(item_at(registers, reg));
}

View instruction(address item, Host ir) on cpu requires nonzero(ir.inspect) {
    return ir.inspect(Node(item, N_INSTRUCTION));
}

bool writes_slot(address item, usize slot, Host ir) on cpu requires nonzero(ir.inspect) {
    Locals written = locals(Node(item, N_INSTRUCTION), 1, ir);
    Word current = next_local(written, ir);
    while (current.present != 0) {
        if (current.value == slot) { return true; }
        current = next_local(written, ir);
    }
    return false;
}

bool register_is_zero(SnapshotSource source, RegisterHost host, usize reg) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects) {
    Word constant = application_register_constant(source, host, reg);
    return constant.present != 0 && constant.value == 0u64;
}

struct CodeFrame { Span code; usize index; };

void push_frame(inout Rows stack, Span code) on cpu {
    if (code.count == 0u64) { return; }
    if (!reserve_one(stack, size_of<CodeFrame>())) { return; }
    unsafe_position<CodeFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<CodeFrame>()))
        = CodeFrame(code, 0u64);
    stack.count += 1u64;
}

address pop_item(inout Rows stack) on cpu {
    while (stack.count != 0u64) {
        address top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<CodeFrame>());
        CodeFrame frame = unsafe_position<CodeFrame>(top);
        if (frame.index >= frame.code.count) {
            stack.count -= 1u64;
            continue;
        }
        unsafe_position<CodeFrame>(top) = CodeFrame(frame.code, frame.index + 1u64);
        return item_at(frame.code, frame.index);
    }
    return address();
}

extern "C" u32 application_writes_local(SnapshotSource source, RegisterHost host,
    cfn<u32,address,address,usize> local_call, address first_item, usize slot) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(local_call) {
    Rows stack = empty_rows();
    address item = first_item;
    while (item != address()) {
        if (writes_slot(item, slot, host.ir)) { free_bytes(stack.data); return 1; }
        View inst = instruction(item, host.ir);
        if (inst.tag == OP_BRANCH || inst.tag == OP_LOOP_VALUE) {
            push_frame(stack, inst.second);
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_SCOPE) {
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_INVOKE) {
            if (local_call(source.context, inst.left.data, slot) != 0) {
                free_bytes(stack.data);
                return 1;
            }
        }
        item = pop_item(stack);
    }
    free_bytes(stack.data);
    return 0;
}

extern "C" u32 application_condition_writes(Span code, usize slot, u32 has_slot, Host ir, address context,
    cfn<u32,address,address> call_overlaps) on cpu
    requires nonzero(ir.inspect) requires nonzero(call_overlaps) {
    Rows stack = empty_rows();
    push_frame(stack, code);
    address item = pop_item(stack);
    while (item != address()) {
        if (has_slot != 0 && writes_slot(item, slot, ir)) { free_bytes(stack.data); return 1; }
        View inst = instruction(item, ir);
        if (inst.tag == OP_BRANCH || inst.tag == OP_LOOP_VALUE) {
            push_frame(stack, inst.second);
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_SCOPE || inst.tag == OP_CLEANUP) {
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_INVOKE) {
            if (call_overlaps(context, inst.left.data) != 0) { free_bytes(stack.data); return 1; }
        } else if (inst.tag == OP_ATOMIC || inst.tag == OP_APPEND || inst.tag == OP_STORE || inst.tag == OP_STORE_INDEXED) {
            free_bytes(stack.data);
            return 1;
        }
        item = pop_item(stack);
    }
    free_bytes(stack.data);
    return 0;
}

u32 read_allocated(SnapshotSource source, RegisterHost host, Node read_source) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block) {
    View from = host.ir.inspect(read_source);
    if (from.tag != INDEXED_VIEW) { return 0; }
    OriginalAddress parts = OriginalAddress(register_at(from.first, 0u64), register_at(from.first, 1u64));
    Word root = application_frame_root(source, host, parts);
    return u32(root.present != 0 && application_allocated(source, host, root.value) != 0);
}

bool store_data_overlap(IndexedByteAccess read, View store, SnapshotSource source, RegisterHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects) {
    View from = host.ir.inspect(read.source);
    if (from.tag != INDEXED_DATA) { return true; }
    if (from.a != store.a) { return false; }
    Word a = application_register_constant(source, host, from.b);
    Word b = application_register_constant(source, host, store.b);
    if (a.present != 0 && b.present != 0 && a.value != b.value) { return false; }
    u64 read_start = u64(read.word);
    u64 read_end = read_start + u64(read.width);
    u64 written_start = store.c;
    u64 written_end = written_start + u64(scalar_storage_bits(u32(register_scalar_byte(source.registers, store.d))) / 8);
    return read_start < written_end && written_start < read_end;
}

bool reference_writes_indexed(Span arguments, IndexedByteAccess read, SnapshotSource source, RegisterHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) {
    usize index = 0u64;
    while (index < arguments.count) {
        View argument = host.ir.inspect(Node(item_at(arguments, index), N_ARGUMENT));
        index += 1u64;
        if (argument.tag != ARGUMENT_REFERENCE || !accessed(argument.a, 1)) { continue; }
        View reference = host.ir.inspect(argument.left);
        View storage = host.ir.inspect(reference.left);
        if (storage.tag != STORAGE_INDEXED) { continue; }
        usize part = 0u64;
        while (part < argument.second.count) {
            View field = host.ir.inspect(Node(item_at(argument.second, part), N_COMPONENT));
            IndexedByteAccess target = IndexedByteAccess(storage.left, u32(reference.a) + u32(field.a), u32(field.b));
            if (application_store_overlap(read, target, reference.first, source, host) != 0) {
                return true;
            }
            part += 1u64;
        }
    }
    return false;
}

extern "C" u32 application_writes_indexed(SnapshotSource source, RegisterHost host,
    cfn<u32,address,address,u32,u32> indexed_call, address first_item, Node read_source, u32 word, u32 width) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) requires nonzero(indexed_call) {
    IndexedByteAccess read = IndexedByteAccess(read_source, word, width);
    Rows stack = empty_rows();
    address item = first_item;
    while (item != address()) {
        View inst = instruction(item, host.ir);
        if (inst.tag == OP_BRANCH || inst.tag == OP_LOOP_VALUE) {
            push_frame(stack, inst.second);
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_SCOPE) {
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_INVOKE) {
            View call = host.ir.inspect(inst.left);
            if (reference_writes_indexed(call.first, read, source, host)
                || indexed_call(source.context, inst.left.data, read_allocated(source, host, read.source),
                    application_call_writes_memory(inst.left, host.ir)) != 0) {
                free_bytes(stack.data);
                return 1;
            }
        } else if (inst.tag == OP_ATOMIC || inst.tag == OP_APPEND) {
            free_bytes(stack.data);
            return 1;
        } else if (inst.tag == OP_STORE) {
            if (store_data_overlap(read, inst, source, host)) {
                free_bytes(stack.data);
                return 1;
            }
        } else if (inst.tag == OP_STORE_INDEXED) {
            u32 written_width = scalar_storage_bits(u32(register_scalar_byte(source.registers, inst.b))) / 8;
            IndexedByteAccess target = IndexedByteAccess(inst.left, u32(inst.c), written_width);
            Rows off_row = empty_rows();
            if (reserve_one(off_row, size_of<usize>())) {
                unsafe_position<usize>(off_row.data) = inst.a;
                u32 hit = application_store_overlap(read, target, Span(off_row.data, 1u64, size_of<usize>()), source, host);
                free_bytes(off_row.data);
                if (hit != 0) { free_bytes(stack.data); return 1; }
            } else {
                free_bytes(stack.data);
                return 1;
            }
        }
        item = pop_item(stack);
    }
    free_bytes(stack.data);
    return 0;
}

extern "C" Word application_field_store(SnapshotSource source, RegisterHost host, Node target_source,
    u32 word, u32 scalar, address item, u32 exact_index) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) {
    View inst = instruction(item, host.ir);
    if (inst.tag != OP_STORE_INDEXED || inst.c != u64(word)
        || u32(register_scalar_byte(source.registers, inst.b)) != scalar
        || !register_is_zero(source, host, inst.a)
        || application_same_position(source, host, target_source, inst.left, exact_index) == 0) {
        return Word(0, 0u64);
    }
    return Word(1, inst.b);
}

extern "C" u32 application_current_reference_writes(SnapshotSource source, RegisterHost host, Node call_node,
    Node target_source, u32 word, u32 width) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) {
    View call = host.ir.inspect(call_node);
    IndexedByteAccess read = IndexedByteAccess(target_source, word, width);
    usize index = 0u64;
    while (index < call.first.count) {
        View argument = host.ir.inspect(Node(item_at(call.first, index), N_ARGUMENT));
        index += 1u64;
        if (argument.tag != ARGUMENT_REFERENCE || !accessed(argument.a, 1)) { continue; }
        View reference = host.ir.inspect(argument.left);
        View storage = host.ir.inspect(reference.left);
        if (storage.tag != STORAGE_INDEXED) { continue; }
        bool overlaps = false;
        usize part = 0u64;
        while (part < argument.second.count) {
            View field = host.ir.inspect(Node(item_at(argument.second, part), N_COMPONENT));
            IndexedByteAccess target = IndexedByteAccess(storage.left, u32(reference.a) + u32(field.a), u32(field.b));
            if (application_store_overlap(read, target, reference.first, source, host) != 0) {
                overlaps = true;
                break;
            }
            part += 1u64;
        }
        if (overlaps) {
            if (reference.first.count != 0u64 && !register_is_zero(source, host, register_at(reference.first, 0u64))) { return 0; }
            if (application_same_position(source, host, target_source, storage.left, 1) == 0) { return 0; }
        }
    }
    return 1;
}

address stored_call_position(Span arguments, SnapshotSource source, RegisterHost host, u32 word, u32 scalar,
    StoredDatasetFrame frame, address index_context, cfn<u32,address,usize> matches) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) requires nonzero(matches) {
    usize index = 0u64;
    while (index < arguments.count) {
        View argument = host.ir.inspect(Node(item_at(arguments, index), N_ARGUMENT));
        index += 1u64;
        if (argument.tag != ARGUMENT_REFERENCE || !accessed(argument.a, 1)) { continue; }
        View reference = host.ir.inspect(argument.left);
        if (reference.first.count != 0u64 && !register_is_zero(source, host, register_at(reference.first, 0u64))) {
            continue;
        }
        View storage = host.ir.inspect(reference.left);
        if (storage.tag != STORAGE_INDEXED) { continue; }
        usize part = 0u64;
        while (part < argument.second.count) {
            View field = host.ir.inspect(Node(item_at(argument.second, part), N_COMPONENT));
            part += 1u64;
            if (field.c == u64(scalar) && u32(reference.a) + u32(field.a) == word) {
                if (application_dataset_position(source, host, storage.left, frame, index_context, matches) != 0) {
                    return storage.left.data;
                }
                break;
            }
        }
    }
    return address();
}

extern "C" address application_stored_position(Span code, SnapshotSource source, RegisterHost host,
    u32 word, u32 scalar, StoredDatasetFrame frame, address index_context,
    cfn<u32,address,usize> matches) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) requires nonzero(matches) {
    Rows stack = empty_rows();
    push_frame(stack, code);
    address item = pop_item(stack);
    while (item != address()) {
        View inst = instruction(item, host.ir);
        if (inst.tag == OP_STORE_INDEXED) {
            if (inst.c == u64(word) && u32(register_scalar_byte(source.registers, inst.b)) == scalar
                && register_is_zero(source, host, inst.a)
                && application_dataset_position(source, host, inst.left, frame, index_context, matches) != 0) {
                free_bytes(stack.data);
                return inst.left.data;
            }
        } else if (inst.tag == OP_INVOKE) {
            View call = host.ir.inspect(inst.left);
            address found = stored_call_position(call.first, source, host, word, scalar, frame, index_context, matches);
            if (found != address()) { free_bytes(stack.data); return found; }
        } else if (inst.tag == OP_BRANCH || inst.tag == OP_LOOP_VALUE) {
            push_frame(stack, inst.second);
            push_frame(stack, inst.first);
        } else if (inst.tag == OP_SCOPE) {
            push_frame(stack, inst.first);
        }
        item = pop_item(stack);
    }
    free_bytes(stack.data);
    return address();
}
