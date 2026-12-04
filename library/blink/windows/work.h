module blink.windows.work;
import blink.windows.time;

struct CreatedWork { handle work; u32 error; };

// The context and callback hold their original lifetime through complete_work.
extern "C" CreatedWork open_work(cfn<void,address,address,address> entry, address context) on cpu
    requires nonzero(entry);
extern "C" void submit_work(handle work) on cpu;
extern "C" void complete_work(handle work) on cpu;

struct CreatedTask { address task; u32 error; };

// The caller initializes the payload before opening work or releasing the allocation.
extern "C" address allocate_task_work(usize bytes, usize alignment) on cpu requires nonzero(alignment);
extern "C" address task_work_payload(address task) on cpu;
extern "C" CreatedTask open_task_work(address task, cfn<void,address,address,address> entry) on cpu
    requires nonzero(entry);
extern "C" void submit_task_work(address task) on cpu;
extern "C" void wait_task_work(address task) on cpu;
extern "C" void release_task_work(address task, cfn<void,address> drop_payload) on cpu
    requires nonzero(drop_payload);

struct TaskWorkCreate {
    usize bytes;
    usize alignment;
    address context;
    cfn<void,address,address> initialize;
    cfn<void,address,address,address> entry;
    cfn<void,address> drop_payload;
};

// These entries own the work across synchronous handoff and Windows execution.
extern "C" CreatedTask create_task_work(TaskWorkCreate input) on cpu
    requires nonzero(input.alignment) requires nonzero(input.initialize)
    requires nonzero(input.entry) requires nonzero(input.drop_payload);
extern "C" void prepare_and_submit_task_work(address task,address preparation,address context,
    cfn<u32,address,address> prepare,cfn<void,address> drop_payload) on cpu
    requires nonzero(prepare) requires nonzero(drop_payload);
extern "C" address finish_task_work(address task,address context,cfn<address,address,address> publish,
    cfn<void,address> drop_payload) on cpu requires nonzero(publish) requires nonzero(drop_payload);

struct RangePlan {
    u64 count;
    u64 grain;
    u64 ranges;
    u64 submissions;
};
extern "C" RangePlan plan_ranges(u32 count, u32 workers, u32 width) on cpu
    requires nonzero(workers) requires nonzero(width);

struct RangeInvocation {
    CpuRangeCall call;
    usize frame_offset;
    address timing;
    cfn<void,address,CpuRangeSample,u32,u32> publish;
};
struct RangeContext {
    address frame;
    usize frame_offset;
    cfn<address,address,RangeInvocation> with_frame;
    address timings;
    usize timing_stride;
    cfn<void,address,CpuRangeSample,u32,u32> publish;
};

// The Frame owner lends its live stack value for the synchronous native call.
extern "C" address invoke_range_with_frame(RangeInvocation invocation,address frame) on cpu
    requires nonzero(invocation.call.entry) requires nonzero(invocation.publish);

struct RangeInput {
    RangePlan plan;
    cfn<address,address,address,u64,u64,address> entry;
    address buffers;
    u64 parameter_slot;
    address uniforms;
    u64 frame_words;
    address partials;
    u64 result_words;
    address errors;
    address parameters;
    u64 parameter_words;
    RangeContext context;
};
struct RangeCompletion { u32 error; u32 joined; };

// The caller lends one original slot per range and keeps all input and code
// storage alive until the returned completion. On join, every error slot is written.
extern "C" RangeCompletion run_ranges(RangeInput input) on cpu
    requires nonzero(input.entry) requires nonzero(input.context.publish);

struct RangeErrorOwner {
    cfn<address,address,address> join;
    cfn<void,address> release;
};
struct RangeRunResult { address error; u32 system; u32 failed; };

// A completed slot transfers exactly one owned error to this call.
extern "C" RangeRunResult run_and_collect_ranges(RangeInput input,RangeErrorOwner owner) on cpu
    requires nonzero(input.entry) requires nonzero(input.context.publish)
    requires nonzero(owner.join) requires nonzero(owner.release);

struct SerialRangeBindings {
    address buffers;
    address replacements;
    usize count;
    address uniforms;
};

// The invocation borrows the temporary bindings synchronously. The bindings
// and an optional Frame word pair are restored before the result is returned.
extern "C" address run_serial_range(SerialRangeBindings bindings,RangeContext context,
    cfn<address,address,address,u64,u64,address> entry,u32 end,address output) on cpu
    requires nonzero(entry) requires nonzero(context.publish);
