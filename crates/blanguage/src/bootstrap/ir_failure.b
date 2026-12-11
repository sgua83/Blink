module bootstrap.ir_failure;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.ir_call_effects;
import blink.windows.native_rows;

bool failure_token<const N:u32 in {20}>(DependencyText text, read array<u8,N> expected) on cpu {
    if (text.length != usize(N)) { return false; }
    u32 index = 0;
    while (index < N) {
        if (unsafe_position<u8>(unsafe_address(address_bits(text.data) + u64(index))) != expected[index]) {
            return false;
        }
        index += 1;
    }
    return true;
}

bool status_read(address reads, usize reg) on cpu {
    return (unsafe_position<u8>(unsafe_address(address_bits(reads) + reg / 8u64)) & u8(1u64 << (reg % 8u64))) != u8(0);
}

void record_status_read(address reads, usize reg) on cpu {
    address byte = unsafe_address(address_bits(reads) + reg / 8u64);
    unsafe_position<u8>(byte) = unsafe_position<u8>(byte) | u8(1u64 << (reg % 8u64));
}

void push_failure_span(inout Rows stack, Span span) on cpu {
    if (span.count == 0u64) { return; }
    if (!reserve_one(stack, size_of<Span>())) { abort_memory(); }
    unsafe_position<Span>(unsafe_address(address_bits(stack.data) + stack.count * size_of<Span>())) = span;
    stack.count += 1u64;
}

void collect_status_reads(Span root, usize slot, address reads, Host ir) on cpu
    requires nonzero(ir.inspect)
{
    Rows stack = empty_rows();
    push_failure_span(stack, root);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        Span code = unsafe_position<Span>(unsafe_address(address_bits(stack.data) + stack.count * size_of<Span>()));
        usize index = 0u64;
        while (index < code.count) {
            View inst = ir.inspect(node_at(code, index, N_INSTRUCTION));
            if (inst.tag == OP_LOAD_LOCAL && inst.b == slot) { record_status_read(reads, inst.a); }
            if (effect_blocks(inst.tag)) {
                push_failure_span(stack, inst.second);
                push_failure_span(stack, inst.first);
            }
            index += 1u64;
        }
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}

bool consumed_status(View inst, address reads, LowerHost host) on cpu
    requires nonzero(host.ir.inspect)
{
    View call = host.ir.inspect(inst.left);
    View target = host.ir.inspect(call.left);
    if (target.tag != 0
        || compare_effect_name(effect_text(target.first), host.runtime) != 0
        || !failure_token(effect_text(target.second), "blink_error_consumed")
        || call.first.count == 0u64) {
        return false;
    }
    View argument = host.ir.inspect(node_at(call.first, 0u64, N_ARGUMENT));
    return argument.tag == 0 && status_read(reads, word_at(argument.first, 0u64));
}

void replace_status_reads(Span root, address reads, address scratch, LowerHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.replace)
{
    Rows stack = empty_rows();
    push_failure_span(stack, root);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        Span code = unsafe_position<Span>(unsafe_address(address_bits(stack.data) + stack.count * size_of<Span>()));
        usize index = 0u64;
        while (index < code.count) {
            Node node = node_at(code, index, N_INSTRUCTION);
            View inst = host.ir.inspect(node);
            if (inst.tag == OP_LOAD_LOCAL && status_read(reads, inst.a)) {
                write_constant(scratch, inst.a, NATIVE_U64, 0u64);
                host.replace(node.data, scratch);
            } else if (inst.tag == OP_INVOKE && consumed_status(inst, reads, host)) {
                write_constant(scratch, word_at(inst.first, 0u64), NATIVE_BOOL, 0u64);
                host.replace(node.data, scratch);
            } else if (effect_blocks(inst.tag)) {
                push_failure_span(stack, inst.second);
                push_failure_span(stack, inst.first);
            }
            index += 1u64;
        }
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}

void fold_empty_status(FailureBlock block, LowerNode node, LowerHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.replace)
{
    usize registers = node.register_count;
    u64 bytes = registers == 0u64 ? 1u64 : (registers + 7u64) / 8u64;
    address reads = alloc_zeroed(bytes);
    collect_status_reads(node.body, node.slot, reads, host.ir);
    replace_status_reads(node.body, reads, block.scratch, host);
    free_bytes(reads);
}

extern "C" void cleanup_success_facts(Span code, usize slot, address facts, CleanupFactsHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.error) requires nonzero(host.zero)
{
    Rows stack = empty_rows();
    push_failure_span(stack, code);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        Span block = unsafe_position<Span>(unsafe_address(address_bits(stack.data) + stack.count * size_of<Span>()));
        usize index = 0u64;
        while (index < block.count) {
            View inst = host.ir.inspect(node_at(block, index, N_INSTRUCTION));
            if (inst.tag == OP_LOAD_LOCAL && inst.b == slot) {
                host.zero(facts, inst.a);
            } else if (inst.tag == OP_INVOKE) {
                CleanupError error = host.error(inst.left.data);
                if (error.present != 0 && error.slot == slot) { host.zero(facts, error.reg); }
            } else if (inst.tag == OP_SCOPE || inst.tag == OP_CLEANUP) {
                push_failure_span(stack, inst.first);
            } else if (inst.tag == OP_BRANCH || inst.tag == OP_LOOP_VALUE) {
                push_failure_span(stack, inst.second);
                push_failure_span(stack, inst.first);
            }
            index += 1u64;
        }
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}

enum FailureStep:u32 { Next = 0; FirstChild = 1; LastChild = 2; Scope = 3; };

struct FailureFrame {
    address parent;
    FailureBlock block;
    address second;
    Word test;
    u32 flags;
    FailureStep step;
};

address failure_frame(address parent, address input, address state, u64 bytes, u64 alignment,
    cfn<FailureBlock,address,address,address> open) on cpu
    requires nonzero(open)
{
    u64 prefix = size_of<FailureFrame>();
    address frame = alloc_bytes(prefix + bytes + alignment - 1u64);
    address slot = unsafe_address((address_bits(frame) + prefix + alignment - 1u64) & ~(alignment - 1u64));
    FailureBlock block = open(slot, state, input);
    unsafe_position<FailureFrame>(frame) = FailureFrame(parent, block, address(), Word(0, 0u64), 0, FailureStep::Next);
    return frame;
}

void finish_failure(FailureBlock block, Word test, LowerHost host) on cpu
    requires nonzero(host.reg) requires nonzero(host.emit) requires nonzero(host.take)
{
    usize condition = test.value;
    if (test.present == 0) {
        usize zero = host.reg(block.owner, NATIVE_U64);
        condition = host.reg(block.owner, NATIVE_BOOL);
        write_constant(block.scratch, zero, NATIVE_U64, 0u64);
        host.emit(block.owner, block.output, block.scratch);
        write_binary(block.scratch, condition, NATIVE_COMPARE, COMPARE_NOT_EQUAL, test.value, zero);
        host.emit(block.owner, block.output, block.scratch);
    }
    write_branch(block.scratch, condition, NativeBlocks(block.yes, block.no, host.blocks_bytes, host.take));
    host.emit(block.owner, block.output, block.scratch);
}

void merge_failure(FailureBlock block, usize slot, usize error, LowerHost host) on cpu
    requires nonzero(host.reg) requires nonzero(host.emit) requires nonzero(host.join) requires nonzero(host.take)
{
    usize previous = host.reg(block.owner, NATIVE_U64);
    usize joined = host.reg(block.owner, NATIVE_U64);
    usize zero = host.reg(block.owner, NATIVE_U64);
    usize present = host.reg(block.owner, NATIVE_BOOL);
    write_local(block.scratch, OP_LOAD_LOCAL, previous, slot);
    host.emit(block.owner, block.yes, block.scratch);
    write_constant(block.scratch, zero, NATIVE_U64, 0u64);
    host.emit(block.owner, block.yes, block.scratch);
    write_binary(block.scratch, present, NATIVE_COMPARE, COMPARE_NOT_EQUAL, previous, zero);
    host.emit(block.owner, block.yes, block.scratch);
    host.join(block.owner, block.joined, joined, previous, error);
    write_local(block.scratch, OP_STORE_LOCAL, slot, joined);
    host.emit(block.owner, block.joined, block.scratch);
    write_local(block.scratch, OP_STORE_LOCAL, slot, error);
    host.emit(block.owner, block.unjoined, block.scratch);
    write_branch(block.scratch, present, NativeBlocks(block.joined, block.unjoined, host.blocks_bytes, host.take));
    host.emit(block.owner, block.yes, block.scratch);
}

struct PreparedCleanup { u64 error; u64 test; };

PreparedCleanup prepare_cleanup(FailureBlock block, LowerNode node, LowerHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.reg) requires nonzero(host.emit) requires nonzero(host.take)
{
    host.capture(block.owner, node.source, node.payload, 1);
    usize zero = host.reg(block.owner, NATIVE_U64);
    usize error = host.reg(block.owner, NATIVE_U64);
    usize failed = host.reg(block.owner, NATIVE_BOOL);
    write_constant(block.scratch, zero, NATIVE_U64, 0u64);
    host.emit(block.owner, block.output, block.scratch);
    write_local(block.scratch, OP_STORE_LOCAL, node.slot, zero);
    host.emit(block.owner, block.output, block.scratch);
    write_scope(block.scratch, node.first, host.take);
    host.emit(block.owner, block.output, block.scratch);
    write_local(block.scratch, OP_LOAD_LOCAL, error, node.slot);
    host.emit(block.owner, block.output, block.scratch);
    write_binary(block.scratch, failed, NATIVE_COMPARE, COMPARE_NOT_EQUAL, error, zero);
    host.emit(block.owner, block.output, block.scratch);
    return PreparedCleanup(error, failed);
}

FailureAction lower_failure_site(address frame, FailureBlock block, LowerNode node, u32 operation, LowerHost host) on cpu
    requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error)
    requires nonzero(host.original)
    requires nonzero(host.emit) requires nonzero(host.take)
    requires nonzero(host.replace)
    requires nonzero(host.join)
    requires nonzero(host.ir.inspect) requires nonzero(host.contains)
{
    usize error = 0u64;
    Word test = Word(0, 0u64);
    u32 branch = 0;
    u32 existing = 0;
    if (operation == OP_CLEANUP) {
        if (!effect_body(node.body, host.known, host.ir, host.contains, 1)) {
            fold_empty_status(block, node, host);
            host.capture(block.owner, node.source, node.payload, 1);
            write_scope(block.scratch, node.first, host.take);
            host.emit(block.owner, block.output, block.scratch);
            unsafe_position<FailureFrame>(frame).flags |= 1;
            return FailureAction(address(), address(), 0, 0, 0u64, 0u64);
        }
        PreparedCleanup prepared = prepare_cleanup(block, node, host);
        test = Word(1, prepared.test);
        error = prepared.error;
        branch = node.continuation == 2 ? 2 : 1;
        existing = 1;
    } else if (operation == OP_INVOKE && node.continuation != 0) {
        Node call = host.ir.inspect(Node(node.source, N_INSTRUCTION)).left;
        if (effect_call(call, host.known, host.ir, host.contains, 1)) {
            error = node.error_value;
            if (node.error_present == 0) {
                error = host.reg(block.owner, NATIVE_U64);
                host.set_error(node.error_slot, error);
            }
            host.capture(block.owner, node.source, node.payload, 0);
            host.original(block.owner, block.output);
            test = Word(0, error);
            branch = node.continuation;
        }
    }
    if (branch == 0) {
        host.original(block.owner, block.output);
        return FailureAction(address(), address(), 0, 0, 0u64, 0u64);
    }
    unsafe_position<FailureFrame>(frame).flags |= 1;
    if (branch == 2) {
        unsafe_position<FailureFrame>(frame).flags |= 2;
        unsafe_position<FailureFrame>(frame).step = FailureStep::Scope;
        unsafe_position<FailureFrame>(frame).test = test;
        return FailureAction(block.owner, block.yes, 0, existing, error, node.slot);
    }
    if (branch == 1) {
        write_raise(block.scratch, error);
        host.emit(block.owner, block.yes, block.scratch);
    } else {
        merge_failure(block, node.slot, error, host);
    }
    finish_failure(block, test, host);
    return FailureAction(address(), address(), 0, 0, 0u64, 0u64);
}

extern "C" FailureAction run_failure_walk(inout address cursor, address input, LowerHost lower,
    address state, u64 bytes, u64 alignment,
    cfn<FailureBlock,address,address,address> open, cfn<void,address,u32> close) on cpu
    requires nonzero(open) requires nonzero(close) requires nonzero(lower.next)
    requires nonzero(lower.reg) requires nonzero(lower.capture) requires nonzero(lower.set_error)
    requires nonzero(lower.original)
    requires nonzero(lower.emit) requires nonzero(lower.take)
    requires nonzero(lower.replace)
    requires nonzero(lower.join)
    requires nonzero(lower.ir.inspect) requires nonzero(lower.contains)
{
    if (cursor == address()) { cursor = failure_frame(address(), input, state, bytes, alignment, open); }
    while (true) {
        address frame = cursor;
        FailureBlock block = unsafe_position<FailureFrame>(frame).block;
        FailureStep step = unsafe_position<FailureFrame>(frame).step;
        if (step == FailureStep::Scope) {
            finish_failure(block, unsafe_position<FailureFrame>(frame).test, lower);
            unsafe_position<FailureFrame>(frame).step = FailureStep::Next;
            continue;
        }
        if (step == FailureStep::FirstChild) {
            unsafe_position<FailureFrame>(frame).step = FailureStep::LastChild;
            cursor = failure_frame(frame, unsafe_position<FailureFrame>(frame).second, state, bytes, alignment, open);
            continue;
        }
        if (step == FailureStep::LastChild) {
            lower.original(block.owner, block.output);
            unsafe_position<FailureFrame>(frame).step = FailureStep::Next;
            continue;
        }
        LowerNode node = lower.next(block.owner);
        if (node.present == 0) {
            u32 flags = unsafe_position<FailureFrame>(frame).flags;
            cursor = unsafe_position<FailureFrame>(frame).parent;
            close(block.owner, 1);
            free_bytes(frame);
            if (cursor == address()) { return FailureAction(address(), address(), flags, 0, 0u64, 0u64); }
            unsafe_position<FailureFrame>(cursor).flags |= flags;
            continue;
        }
        u32 operation = unsafe_position<u32>(node.operation);
        if (operation == OP_SCOPE || operation == OP_BRANCH || operation == OP_LOOP_VALUE) {
            unsafe_position<FailureFrame>(frame).second = node.second;
            unsafe_position<FailureFrame>(frame).step = operation == OP_SCOPE
                ? FailureStep::LastChild : FailureStep::FirstChild;
            cursor = failure_frame(frame, node.first, state, bytes, alignment, open);
            continue;
        }
        FailureAction action = lower_failure_site(frame, block, node, operation, lower);
        if (action.block != address()) { return action; }
    }
}

extern "C" void release_failure_walk(address current, cfn<void,address,u32> close) on cpu
    requires nonzero(close)
{
    address frame = current;
    while (frame != address()) {
        FailureFrame owner = unsafe_position<FailureFrame>(frame);
        close(owner.block.owner, 0);
        free_bytes(frame);
        frame = owner.parent;
    }
}

