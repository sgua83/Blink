module blink.windows.work;
import blink.windows.time;

extern "C" handle CreateThreadpoolWork(cfn<void,address,address,address> callback,
    address context, address environment) on cpu requires nonzero(callback) from "KERNEL32.dll";
extern "C" void SubmitThreadpoolWork(handle work) on cpu from "KERNEL32.dll";
extern "C" void WaitForThreadpoolWorkCallbacks(handle work, i32 cancel) on cpu from "KERNEL32.dll";
extern "C" void CloseThreadpoolWork(handle work) on cpu from "KERNEL32.dll";
extern "C" u32 GetLastError() on cpu from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address bytes) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

extern "C" CreatedWork open_work(cfn<void,address,address,address> entry, address context) on cpu
    requires nonzero(entry) {
    handle work = CreateThreadpoolWork(entry, context, address());
    return CreatedWork(work, work == handle() ? GetLastError() : 0);
}

extern "C" void submit_work(handle work) on cpu { SubmitThreadpoolWork(work); }

extern "C" void complete_work(handle work) on cpu {
    WaitForThreadpoolWorkCallbacks(work, i32(0));
    CloseThreadpoolWork(work);
}

struct TaskWork { handle work; address payload; };

extern "C" address allocate_task_work(usize bytes, usize alignment) on cpu requires nonzero(alignment) {
    let mask = alignment-1u64;
    let task = HeapAlloc(GetProcessHeap(),0,size_of<TaskWork>()+mask+bytes);
    if (task == address()) { abort(); }
    let begin = address_bits(task)+size_of<TaskWork>();
    let payload = unsafe_address((begin+mask)&~mask);
    unsafe_position<TaskWork>(task) = TaskWork(handle(),payload);
    return task;
}

extern "C" address task_work_payload(address task) on cpu {
    return unsafe_position<TaskWork>(task).payload;
}

extern "C" CreatedTask open_task_work(address task, cfn<void,address,address,address> entry) on cpu
    requires nonzero(entry) {
    let created = open_work(entry,task_work_payload(task));
    unsafe_position<TaskWork>(task).work = created.work;
    return CreatedTask(created.work == handle() ? address() : task,created.error);
}

extern "C" void submit_task_work(address task) on cpu {
    submit_work(unsafe_position<TaskWork>(task).work);
}

extern "C" void wait_task_work(address task) on cpu {
    complete_work(unsafe_position<TaskWork>(task).work);
    unsafe_position<TaskWork>(task).work = handle();
}

extern "C" void release_task_work(address task, cfn<void,address> drop_payload) on cpu
    requires nonzero(drop_payload) {
    if (unsafe_position<TaskWork>(task).work != handle()) { wait_task_work(task); }
    drop_payload(task_work_payload(task));
    HeapFree(GetProcessHeap(),0,task);
}

extern "C" CreatedTask create_task_work(TaskWorkCreate input) on cpu
    requires nonzero(input.alignment) requires nonzero(input.initialize)
    requires nonzero(input.entry) requires nonzero(input.drop_payload) {
    let work = allocate_task_work(input.bytes,input.alignment);
    input.initialize(input.context,task_work_payload(work));
    let opened = open_task_work(work,input.entry);
    if (opened.task == address()) { release_task_work(work,input.drop_payload); }
    return opened;
}

extern "C" void prepare_and_submit_task_work(address task,address preparation,address context,
    cfn<u32,address,address> prepare,cfn<void,address> drop_payload) on cpu
    requires nonzero(prepare) requires nonzero(drop_payload) {
    if (preparation == address() && prepare(context,task_work_payload(task)) != 0) {
        submit_task_work(task);
        return;
    }
    release_task_work(task,drop_payload);
}

extern "C" address finish_task_work(address task,address context,cfn<address,address,address> publish,
    cfn<void,address> drop_payload) on cpu requires nonzero(publish) requires nonzero(drop_payload) {
    wait_task_work(task);
    let status = publish(context,task_work_payload(task));
    release_task_work(task,drop_payload);
    return status;
}

extern "C" RangePlan plan_ranges(u32 count, u32 workers, u32 width) on cpu
    requires nonzero(workers) requires nonzero(width) {
    u64 target = u64(workers) * 4u64;
    if (count == 0) { return RangePlan(0u64, u64(width), 0u64, 0u64); }
    u64 last = u64(count - 1);
    u64 grain = last / target + 1u64;
    u64 aligned = ((grain - 1u64) / u64(width) + 1u64) * u64(width);
    u64 ranges = last / aligned + 1u64;
    return RangePlan(u64(count), aligned, ranges, min(u64(workers), ranges));
}

struct BufferSlot { address data; u64 stride; };
struct RangeState { RangeInput input; u64 cursor; u64 memory_failures; };

address offset_at(address start, u64 bytes) on cpu {
    return unsafe_address(address_bits(start) + bytes);
}

address frame_words(address uniforms,usize offset) on cpu {
    return offset_at(uniforms,offset*size_of<u32>());
}

void bind_range_frame(address words,address frame) on cpu {
    let bits = address_bits(frame);
    unsafe_position<u32>(words) = u32(bits);
    unsafe_position<u32>(offset_at(words,4u64)) = u32(bits>>32);
}

address invoke_range(RangeInvocation invocation) on cpu
    requires nonzero(invocation.call.entry) requires nonzero(invocation.publish) {
    let call = invocation.call;
    if (invocation.timing == address()) {
        return call.entry(call.buffers,call.uniforms,u64(call.end),u64(call.begin),call.output);
    }
    let sample = observe_cpu_range(call);
    invocation.publish(invocation.timing,sample,call.begin,call.end);
    return sample.result;
}

extern "C" address invoke_range_with_frame(RangeInvocation invocation,address frame) on cpu
    requires nonzero(invocation.call.entry) requires nonzero(invocation.publish) {
    bind_range_frame(frame_words(invocation.call.uniforms,invocation.frame_offset),frame);
    return invoke_range(invocation);
}

address dispatch_range(CpuRangeCall call,RangeContext context,usize range) on cpu
    requires nonzero(call.entry) requires nonzero(context.publish) {
    let timing = context.timings == address() ? address()
        : offset_at(context.timings,range*context.timing_stride);
    let invocation = RangeInvocation(call,context.frame_offset,timing,context.publish);
    if (context.with_frame != cfn<address,address,RangeInvocation>()) {
        return context.with_frame(context.frame,invocation);
    }
    return invoke_range(invocation);
}

void skip_ranges(RangeInput input, u64 first, address cursor, address memory_failures) on cpu {
    atomic_add(unsafe_position<atomic<u64>>(memory_failures), 1u64, relaxed);
    u64 range = first;
    while (range < input.plan.ranges) {
        unsafe_position<address>(offset_at(input.errors, range * 8u64)) = address();
        range = atomic_add(unsafe_position<atomic<u64>>(cursor),1u64,relaxed);
    }
}

void execute_worker(RangeInput input, address cursor, address memory_failures) on cpu
    requires nonzero(input.entry) requires nonzero(input.context.publish) {
    u64 range = atomic_add(unsafe_position<atomic<u64>>(cursor),1u64,relaxed);
    if (range >= input.plan.ranges) { return; }

    u64 uniform_bytes = input.frame_words * 4u64;
    u64 prefix_bytes = input.parameter_slot * size_of<BufferSlot>();
    bool private_slot = address_bits(input.parameters) != 0u64;
    u64 slot_start = (uniform_bytes + 7u64) & ~7u64;
    u64 bytes = private_slot ? slot_start + prefix_bytes + size_of<BufferSlot>() : uniform_bytes;
    address scratch = address();
    address uniforms = input.uniforms;
    address buffers = input.buffers;
    address slot = address();
    if (bytes != 0u64) {
        scratch = HeapAlloc(GetProcessHeap(), 0, bytes);
        if (address_bits(scratch) == 0u64) {
            skip_ranges(input, range, cursor, memory_failures);
            return;
        }
        if (uniform_bytes != 0u64) {
            uniforms = scratch;
            RtlMoveMemory(uniforms, input.uniforms, uniform_bytes);
        }
        if (private_slot) {
            buffers = offset_at(scratch, slot_start);
            if (prefix_bytes != 0u64) { RtlMoveMemory(buffers, input.buffers, prefix_bytes); }
            slot = offset_at(buffers, prefix_bytes);
        }
    }

    while (range < input.plan.ranges) {
        if (private_slot) {
            u64 stride = input.parameter_words * 4u64;
            unsafe_position<BufferSlot>(slot) = BufferSlot(offset_at(input.parameters, range * stride), stride);
        }
        u64 begin = range * input.plan.grain;
        u64 end = min(begin + input.plan.grain, input.plan.count);
        address output = input.result_words == 0u64 ? address()
            : offset_at(input.partials, range * input.result_words * 4u64);
        let failure = dispatch_range(CpuRangeCall(input.entry,buffers,uniforms,u32(begin),u32(end),output),input.context,range);
        unsafe_position<address>(offset_at(input.errors, range * 8u64)) = failure;
        range = atomic_add(unsafe_position<atomic<u64>>(cursor),1u64,relaxed);
    }
    if (address_bits(scratch) != 0u64) { HeapFree(GetProcessHeap(), 0, scratch); }
}

extern "C" void range_callback(address instance, address context, address work) on cpu {
    RangeInput input = unsafe_position<RangeState>(context).input;
    if (input.entry != cfn<address,address,address,u64,u64,address>()
        && input.context.publish != cfn<void,address,CpuRangeSample,u32,u32>()) {
        address cursor = address_of(unsafe_position<RangeState>(context).cursor);
        address memory_failures = address_of(unsafe_position<RangeState>(context).memory_failures);
        execute_worker(input, cursor, memory_failures);
    }
}

extern "C" RangeCompletion run_ranges(RangeInput input) on cpu
    requires nonzero(input.entry) requires nonzero(input.context.publish) {
    if (input.plan.ranges == 0u64) { return RangeCompletion(0, 1); }
    RangeState state = RangeState(input,0u64,0u64);
    CreatedWork work = open_work(c_function(range_callback), address_of(state));
    if (work.work == handle()) { return RangeCompletion(work.error, 0); }
    u64 submitted = 0u64;
    while (submitted < input.plan.submissions) {
        submit_work(work.work);
        submitted += 1u64;
    }
    complete_work(work.work);
    // The join ends every callback's access to the counters before the frame is read or released.
    u32 error = state.memory_failures == 0u64 ? 0 : 8;
    return RangeCompletion(error, 1);
}

extern "C" RangeRunResult run_and_collect_ranges(RangeInput input,RangeErrorOwner owner) on cpu
    requires nonzero(input.entry) requires nonzero(input.context.publish)
    requires nonzero(owner.join) requires nonzero(owner.release) {
    let completion = run_ranges(input);
    if (completion.joined == 0) { return RangeRunResult(address(),completion.error,1); }

    address error = address();
    usize index = 0u64;
    while (index < input.plan.ranges) {
        let next = unsafe_position<address>(offset_at(input.errors,index*size_of<address>()));
        if (next != address()) {
            if (completion.error != 0) { owner.release(next); }
            else if (error == address()) { error = next; }
            else { error = owner.join(error,next); }
        }
        index += 1u64;
    }
    return RangeRunResult(error,completion.error,u32(completion.error!=0));
}

struct BufferReplacement { usize index; BufferSlot slot; };

void swap_range_buffer(address buffers,address replacements,usize index) on cpu {
    let row = offset_at(replacements,index*size_of<BufferReplacement>());
    let slot = offset_at(buffers,unsafe_position<BufferReplacement>(row).index*size_of<BufferSlot>());
    let saved = unsafe_position<BufferSlot>(slot);
    unsafe_position<BufferSlot>(slot) = unsafe_position<BufferReplacement>(row).slot;
    unsafe_position<BufferReplacement>(row).slot = saved;
}

extern "C" address run_serial_range(SerialRangeBindings bindings,RangeContext context,
    cfn<address,address,address,u64,u64,address> entry,u32 end,address output) on cpu
    requires nonzero(entry) requires nonzero(context.publish) {
    usize index = 0u64;
    while (index < bindings.count) {
        swap_range_buffer(bindings.buffers,bindings.replacements,index);
        index += 1u64;
    }
    let framed = context.with_frame != cfn<address,address,RangeInvocation>();
    let word = frame_words(bindings.uniforms,context.frame_offset);
    u32 low = 0;
    u32 high = 0;
    if (framed) {
        low = unsafe_position<u32>(word);
        high = unsafe_position<u32>(offset_at(word,4u64));
    }
    let failure = dispatch_range(CpuRangeCall(entry,bindings.buffers,bindings.uniforms,0,end,output),context,0u64);
    if (framed) {
        unsafe_position<u32>(word) = low;
        unsafe_position<u32>(offset_at(word,4u64)) = high;
    }
    while (index != 0u64) {
        index -= 1u64;
        swap_range_buffer(bindings.buffers,bindings.replacements,index);
    }
    return failure;
}
