module blink.windows.cpu_sort;

import blink.windows.work;
import blink.windows.time;

struct SortBuffer { address data; u64 stride; };
struct SortImage {
    usize source;
    usize target;
    address initializers;
    usize keys;
    cfn<address,address,address,u64,u64,address> histogram;
    cfn<address,address,address,u64,u64,address> scatter;
    cfn<address,address,address,u64,u64,address> gather;
};
struct SortTimingSlots { address slots; u32 failed; };
struct SortObservation {
    address context;
    usize stride;
    cfn<SortTimingSlots,address,address,usize> reserve;
    cfn<void,address> complete;
    cfn<void,address,CpuRangeSample,u32,u32> publish;
};

// The image and buffer table are borrowed through the last joined native pass.
extern "C" RangeRunResult sort_records(SortImage image, address buffers, u32 count, u32 workers,
    RangeErrorOwner owner, SortObservation observation) on cpu
    requires nonzero(workers) requires nonzero(owner.join) requires nonzero(owner.release)
    requires nonzero(observation.reserve) requires nonzero(observation.complete) requires nonzero(observation.publish);
