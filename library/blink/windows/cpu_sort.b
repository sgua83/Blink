module blink.windows.cpu_sort;

import blink.windows.work;
import blink.windows.time;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address bytes) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

struct Histogram { u32 shift; array<u32,16> bins; };
struct SortRecord { u32 key; u32 index; };

address offset_at(address start, u64 bytes) on cpu {
    return unsafe_address(address_bits(start) + bytes);
}

void reset_histograms(address rows, u64 ranges, u32 shift) on cpu {
    for (range in 0..u32(ranges)) {
        unsafe_position<Histogram>(offset_at(rows, u64(range) * size_of<Histogram>())) =
            Histogram(shift, array<u32,16>(0));
    }
}

void prefix_histograms(address rows, u64 ranges) on cpu {
    u32 offset = 0;
    for (bin in 0..16) {
        for (range in 0..u32(ranges)) {
            u64 position = u64(range) * size_of<Histogram>() + u64(bin + 1) * size_of<u32>();
            address slot = offset_at(rows, position);
            u32 count = unsafe_position<u32>(slot);
            unsafe_position<u32>(slot) = offset;
            offset += count;
        }
    }
}

struct SortPass {
    cfn<address,address,address,u64,u64,address> entry;
    address buffers;
    RangePlan plan;
    address parameters;
    address errors;
};

RangeRunResult execute_pass(SortPass pass, RangeErrorOwner owner, SortObservation observation) on cpu
    requires nonzero(owner.join) requires nonzero(owner.release)
    requires nonzero(observation.reserve) requires nonzero(observation.complete) requires nonzero(observation.publish) {
    let entry = pass.entry;
    if (entry == cfn<address,address,address,u64,u64,address>()) {
        // The image installer supplies the original non-null native entries.
        abort();
        return RangeRunResult(address(), 0, 1);
    }
    address slots = address();
    bool observed = observation.context != address();
    if (observed) {
        let timing = observation.reserve(observation.context, function_address(entry), pass.plan.ranges);
        if (timing.failed != 0) { return RangeRunResult(address(), 0, 1); }
        slots = timing.slots;
    }
    let context = RangeContext(address(), 0u64, cfn<address,address,RangeInvocation>(),
        slots, observation.stride, observation.publish);
    let result = run_and_collect_ranges(RangeInput(pass.plan, entry, pass.buffers, 4u64, address(),
        0u64, address(), 0u64, pass.errors, pass.parameters, size_of<Histogram>() / size_of<u32>(), context), owner);
    if (observed && result.failed == 0) { observation.complete(observation.context); }
    return result;
}

RangeRunResult sort_passes(SortImage image, address bindings, RangePlan plan, address first, address second,
    address rows, address errors, RangeErrorOwner owner, SortObservation observation) on cpu
    requires nonzero(owner.join) requires nonzero(owner.release)
    requires nonzero(observation.reserve) requires nonzero(observation.complete) requires nonzero(observation.publish) {
    address source = first;
    address target = second;
    array<SortBuffer,4> buffers = array<SortBuffer,4>(
        unsafe_position<SortBuffer>(offset_at(bindings, image.source * size_of<SortBuffer>())),
        unsafe_position<SortBuffer>(offset_at(bindings, image.target * size_of<SortBuffer>())),
        SortBuffer(source, size_of<SortRecord>()), SortBuffer(target, size_of<SortRecord>()));
    SortPass pass = SortPass(cfn<address,address,address,u64,u64,address>(), address_of(buffers),
        plan, address(), errors);

    u64 key = 0u64;
    while (key < image.keys) {
        buffers[2] = SortBuffer(source, size_of<SortRecord>());
        buffers[3] = buffers[2];
        pass.entry = unsafe_position<cfn<address,address,address,u64,u64,address>>(
            offset_at(image.initializers, key * size_of<address>()));
        pass.parameters = address();
        let initialized = execute_pass(pass, owner, observation);
        if (initialized.failed != 0 || initialized.error != address()) { return initialized; }
        for (digit in 0..8) {
            reset_histograms(rows, plan.ranges, digit * 4);
            buffers[2] = SortBuffer(source, size_of<SortRecord>());
            buffers[3] = SortBuffer(target, size_of<SortRecord>());
            pass.entry = image.histogram;
            pass.parameters = rows;
            let counted = execute_pass(pass, owner, observation);
            if (counted.failed != 0 || counted.error != address()) { return counted; }
            prefix_histograms(rows, plan.ranges);
            pass.entry = image.scatter;
            let scattered = execute_pass(pass, owner, observation);
            if (scattered.failed != 0 || scattered.error != address()) { return scattered; }
            address previous = source;
            source = target;
            target = previous;
        }
        key += 1u64;
    }
    buffers[2] = SortBuffer(source, size_of<SortRecord>());
    pass.entry = image.gather;
    pass.parameters = address();
    return execute_pass(pass, owner, observation);
}

extern "C" RangeRunResult sort_records(SortImage image, address buffers, u32 count, u32 workers,
    RangeErrorOwner owner, SortObservation observation) on cpu
    requires nonzero(workers) requires nonzero(owner.join) requires nonzero(owner.release)
    requires nonzero(observation.reserve) requires nonzero(observation.complete) requires nonzero(observation.publish) {
    if (count == 0) { return RangeRunResult(address(), 0, 0); }
    RangePlan plan = plan_ranges(count, workers, 1);
    u64 record_bytes = u64(count) * size_of<SortRecord>();
    u64 errors_begin = record_bytes * 2u64;
    u64 rows_begin = errors_begin + plan.ranges * size_of<address>();
    handle heap = GetProcessHeap();
    address scratch = HeapAlloc(heap, 0, rows_begin + plan.ranges * size_of<Histogram>());
    if (scratch == address()) { return RangeRunResult(address(), 8, 1); }
    let result = sort_passes(image, buffers, plan, scratch, offset_at(scratch, record_bytes),
        offset_at(scratch, rows_begin), offset_at(scratch, errors_begin), owner, observation);
    HeapFree(heap, 0, scratch);
    return result;
}
