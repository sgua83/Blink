module blink.windows.time;

struct FileTime { u32 low; u32 high; };

extern "C" i32 QueryPerformanceCounter(write i64 count) on cpu
    ensures initialized(count, returned != 0)
    from "KERNEL32.dll";

extern "C" i32 QueryPerformanceFrequency(write i64 frequency) on cpu
    ensures initialized(frequency, returned != 0)
    from "KERNEL32.dll";

extern "C" i32 GetThreadTimes(
    handle thread,write FileTime created,write FileTime exited,
    write FileTime kernel,write FileTime user
) on cpu
    ensures initialized(created, returned != 0)
    ensures initialized(exited, false)
    ensures initialized(kernel, returned != 0)
    ensures initialized(user, returned != 0)
    from "KERNEL32.dll";

extern "C" i32 GetProcessTimes(
    handle process,write FileTime created,write FileTime exited,
    write FileTime kernel,write FileTime user
) on cpu
    ensures initialized(created, returned != 0)
    ensures initialized(exited, false)
    ensures initialized(kernel, returned != 0)
    ensures initialized(user, returned != 0)
    from "KERNEL32.dll";

u64 file_time_ticks(FileTime value) on cpu;

struct CpuThreadSample { u64 kernel; u64 user; u32 error; u32 available; };
struct CpuClockSample { i64 ticks; CpuThreadSample thread; };
struct CpuRangeSample {
    address result;
    u32 thread_id;
    CpuClockSample started;
    CpuClockSample finished;
};
struct CpuRangeCall {
    // Range coordinates occupy the Win64 integer registers. The native call
    // supplies full zero-extended registers for existing executable images.
    cfn<address,address,address,u64,u64,address> entry;
    address buffers;
    address uniforms;
    u32 begin;
    u32 end;
    address output;
};
extern "C" i64 cpu_range_timer_frequency() on cpu;
extern "C" CpuRangeSample observe_cpu_range(CpuRangeCall call) on cpu requires nonzero(call.entry);
