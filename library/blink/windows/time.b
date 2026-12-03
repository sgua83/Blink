module blink.windows.time;
import blink.windows.error;
import blink.windows.thread;

u64 file_time_ticks(FileTime value) on cpu {
    return (u64(value.high) << 32) | u64(value.low);
}

CpuThreadSample thread_sample() on cpu {
    FileTime created;
    FileTime exited;
    FileTime kernel;
    FileTime user;
    if (GetThreadTimes(GetCurrentThread(),created,exited,kernel,user) == i32(0)) {
        return CpuThreadSample(0u64,0u64,GetLastError(),0);
    }
    return CpuThreadSample(file_time_ticks(kernel),file_time_ticks(user),0,1);
}

i64 clock_ticks() on cpu {
    i64 value;
    return QueryPerformanceCounter(value) != i32(0) ? value : i64(0);
}

extern "C" i64 cpu_range_timer_frequency() on cpu {
    let error = GetLastError();
    i64 frequency;
    let available = QueryPerformanceFrequency(frequency);
    SetLastError(error);
    return available != i32(0) ? frequency : i64(0);
}

extern "C" CpuRangeSample observe_cpu_range(CpuRangeCall call) on cpu requires nonzero(call.entry) {
    let before = GetLastError();
    let thread = GetCurrentThreadId();
    let start_thread = thread_sample();
    let started = CpuClockSample(clock_ticks(),start_thread);
    SetLastError(before);

    let result = call.entry(call.buffers,call.uniforms,u64(call.end),u64(call.begin),call.output);
    let after = GetLastError();
    let ticks = clock_ticks();
    let finished = CpuClockSample(ticks,thread_sample());
    SetLastError(after);
    return CpuRangeSample(result,thread,started,finished);
}
