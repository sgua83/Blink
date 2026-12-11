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

Word field_store(SnapshotSource source, RegisterHost host, Node target_source,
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

u32 current_reference_writes(SnapshotSource source, RegisterHost host, Node call_node,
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

bool is_current_reference_call(View inst, StoredWriteQuery query) on cpu
    requires nonzero(query.host.ir.inspect) requires nonzero(query.host.block)
    requires nonzero(query.host.writes_local) requires nonzero(query.host.loop_effects)
    requires nonzero(query.host.writes_load) requires nonzero(query.writes_only_refs) {
    if (inst.tag != OP_INVOKE) { return false; }
    View call = query.host.ir.inspect(inst.left);
    View target = query.host.ir.inspect(call.left);
    if (target.tag != 1) { return false; }
    return query.writes_only_refs(query.source.context, target.first) != 0
        && current_reference_writes(query.source, query.host, inst.left, query.target_source, query.word, query.width) != 0;
}

struct WritePathFrame { Span code; usize index; Span pending_no; u32 kind; u32 has_no; };

void push_write_frame(inout Rows stack, Span code, Span pending_no, u32 kind, u32 has_no) on cpu {
    if (!reserve_one(stack, size_of<WritePathFrame>())) { return; }
    unsafe_position<WritePathFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<WritePathFrame>()))
        = WritePathFrame(code, 0u64, pending_no, kind, has_no);
    stack.count += 1u64;
}

extern "C" void application_stored_write_paths(Span code, StoredWriteQuery query, address context,
    cfn<u32,address,u32,usize> control, cfn<void,address,u32,usize> write) on cpu
    requires nonzero(query.host.ir.inspect) requires nonzero(query.host.block)
    requires nonzero(query.host.writes_local) requires nonzero(query.host.loop_effects)
    requires nonzero(query.host.writes_load) requires nonzero(query.indexed_call)
    requires nonzero(query.writes_only_refs) requires nonzero(control) requires nonzero(write) {
    Span empty = Span(address(), 0u64, 0u64);
    Rows stack = empty_rows();
    push_write_frame(stack, code, empty, 0, 0);
    while (stack.count != 0u64) {
        address top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<WritePathFrame>());
        WritePathFrame frame = unsafe_position<WritePathFrame>(top);
        if (frame.index < frame.code.count) {
            address item = item_at(frame.code, frame.index);
            unsafe_position<WritePathFrame>(top).index = frame.index + 1u64;
            View inst = instruction(item, query.host.ir);
            u32 kind = inst.tag;
            if (kind == OP_CONTINUE_VALUE) {
                control(context, 0, 0u64);
                unsafe_position<WritePathFrame>(top).index = frame.code.count;
            } else if (kind == OP_EXIT_VALUE) {
                control(context, 1, 0u64);
                unsafe_position<WritePathFrame>(top).index = frame.code.count;
            } else if (kind == OP_BREAK_VALUE) {
                control(context, 2, 0u64);
                unsafe_position<WritePathFrame>(top).index = frame.code.count;
            } else if (kind == OP_SCOPE) {
                control(context, 3, 0u64);
                push_write_frame(stack, inst.first, empty, 1, 0);
                continue;
            } else if (kind == OP_BRANCH) {
                u32 truth = control(context, 5, inst.a);
                if (truth != 2) {
                    control(context, 6, 1u64);
                    push_write_frame(stack, inst.first, inst.second, 2, u32(truth != 1));
                    continue;
                }
                if (truth != 1) {
                    control(context, 6, 0u64);
                    push_write_frame(stack, inst.second, empty, 3, 0);
                    continue;
                }
                if (control(context, 8, 0u64) == 0) {
                    unsafe_position<WritePathFrame>(top).index = frame.code.count;
                }
            } else {
                if (is_current_reference_call(inst, query)
                    && application_writes_indexed(query.source, query.host, query.indexed_call,
                        item, query.target_source, query.word, query.width) != 0) {
                    write(context, 3, address_bits(inst.left.data));
                } else {
                    Word exact = field_store(query.source, query.host, query.target_source,
                        query.word, query.scalar, item, 1);
                    if (exact.present != 0) {
                        write(context, 2, exact.value);
                    } else if (application_writes_indexed(query.source, query.host, query.indexed_call,
                        item, query.target_source, query.word, query.width) != 0) {
                        write(context, 1, 0u64);
                    }
                }
                continue;
            }
        }
        while (stack.count != 0u64) {
            address finish_top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<WritePathFrame>());
            WritePathFrame finished = unsafe_position<WritePathFrame>(finish_top);
            if (finished.index < finished.code.count) { break; }
            stack.count -= 1u64;
            if (finished.kind == 0) { continue; }
            if (finished.kind == 1) {
                if (control(context, 4, 0u64) == 0 && stack.count != 0u64) {
                    address parent_top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<WritePathFrame>());
                    unsafe_position<WritePathFrame>(parent_top).index = unsafe_position<WritePathFrame>(parent_top).code.count;
                }
            } else if (finished.kind == 2) {
                control(context, 7, 1u64);
                if (finished.has_no != 0) {
                    control(context, 6, 0u64);
                    push_write_frame(stack, finished.pending_no, empty, 3, 0);
                    break;
                }
                if (control(context, 8, 0u64) == 0 && stack.count != 0u64) {
                    address parent_top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<WritePathFrame>());
                    unsafe_position<WritePathFrame>(parent_top).index = unsafe_position<WritePathFrame>(parent_top).code.count;
                }
            } else {
                control(context, 7, 0u64);
                if (control(context, 8, 0u64) == 0 && stack.count != 0u64) {
                    address parent_top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<WritePathFrame>());
                    unsafe_position<WritePathFrame>(parent_top).index = unsafe_position<WritePathFrame>(parent_top).code.count;
                }
            }
        }
    }
    free_bytes(stack.data);
}

struct InterferenceFrame { Span code; usize index; u32 pop_path; };

void push_interference_frame(inout Rows stack, Span code, u32 pop_path) on cpu {
    if (pop_path == 0 && code.count == 0u64) { return; }
    if (!reserve_one(stack, size_of<InterferenceFrame>())) { return; }
    unsafe_position<InterferenceFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<InterferenceFrame>()))
        = InterferenceFrame(code, 0u64, pop_path);
    stack.count += 1u64;
}

extern "C" void application_iteration_interference(Span code, StoredWriteQuery query, address context,
    cfn<u32,address,u32,usize> branch, cfn<void,address,u32,usize> record) on cpu
    requires nonzero(query.host.ir.inspect) requires nonzero(query.host.block)
    requires nonzero(query.host.writes_local) requires nonzero(query.host.loop_effects)
    requires nonzero(query.host.writes_load) requires nonzero(query.indexed_call)
    requires nonzero(query.writes_only_refs) requires nonzero(branch) requires nonzero(record) {
    Rows stack = empty_rows();
    push_interference_frame(stack, code, 0);
    while (stack.count != 0u64) {
        address top = unsafe_address(address_bits(stack.data) + (stack.count - 1u64) * size_of<InterferenceFrame>());
        InterferenceFrame frame = unsafe_position<InterferenceFrame>(top);
        if (frame.index >= frame.code.count) {
            stack.count -= 1u64;
            if (frame.pop_path != 0) { branch(context, 1, 0u64); }
            continue;
        }
        unsafe_position<InterferenceFrame>(top).index = frame.index + 1u64;
        address item = item_at(frame.code, frame.index);
        View inst = instruction(item, query.host.ir);
        u32 kind = inst.tag;
        if (kind == OP_BRANCH) {
            u32 truth = branch(context, 0, inst.a);
            if (truth != 1) { push_interference_frame(stack, inst.second, 1); }
            if (truth != 2) { push_interference_frame(stack, inst.first, 1); }
        } else if (kind == OP_SCOPE || kind == OP_LOOP_VALUE) {
            push_interference_frame(stack, inst.second, 0);
            push_interference_frame(stack, inst.first, 0);
        } else if (kind == OP_STORE || kind == OP_STORE_INDEXED || kind == OP_INVOKE
            || kind == OP_ATOMIC || kind == OP_APPEND) {
            if (is_current_reference_call(inst, query)) { continue; }
            if (field_store(query.source, query.host, query.target_source,
                query.word, query.scalar, item, 1).present != 0) { continue; }
            if (application_writes_indexed(query.source, query.host, query.indexed_call,
                item, query.target_source, query.word, query.width) == 0) { continue; }
            Word any_value = field_store(query.source, query.host, query.target_source,
                query.word, query.scalar, item, 0);
            record(context, any_value.present, any_value.value);
        }
    }
    free_bytes(stack.data);
}
