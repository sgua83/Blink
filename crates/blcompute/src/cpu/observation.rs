use crate::Result;
use blanguage::native::{BufferAddress, RangeEntry};
use std::ffi::c_void;

#[repr(C)]
struct NativeThreadSample {
    kernel: u64,
    user: u64,
    error: u32,
    available: u32,
}

#[repr(C)]
struct NativeClockSample {
    ticks: i64,
    thread: NativeThreadSample,
}

#[repr(C)]
struct NativeRangeSample {
    result: *mut c_void,
    thread_id: u32,
    started: NativeClockSample,
    finished: NativeClockSample,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct RangeCall {
    pub(super) entry: RangeEntry,
    pub(super) buffers: *const BufferAddress,
    pub(super) uniforms: *const u32,
    pub(super) begin: u32,
    pub(super) end: u32,
    pub(super) output: *mut u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.time::cpu_range_timer_frequency"]
    fn cpu_range_timer_frequency() -> i64;
    #[link_name = "blink.windows.time::observe_cpu_range"]
    fn observe_cpu_range(call: RangeCall) -> NativeRangeSample;
}

#[derive(Clone, Copy, Debug)]
pub struct CpuThreadTime {
    pub kernel_100ns: u64,
    pub user_100ns: u64,
}

#[derive(Clone, Copy, Debug)]
pub struct CpuTimePoint {
    pub qpc_ticks: i64,
    /// Cumulative worker CPU time or the original Windows query error.
    pub thread_time: std::result::Result<CpuThreadTime, u32>,
}

impl From<NativeClockSample> for CpuTimePoint {
    fn from(sample: NativeClockSample) -> Self {
        let thread = sample.thread;
        let thread_time = if thread.available == 0 {
            Err(thread.error)
        } else {
            Ok(CpuThreadTime { kernel_100ns: thread.kernel, user_100ns: thread.user })
        };
        Self { qpc_ticks: sample.ticks, thread_time }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct CpuRangeTiming {
    pub begin: u32,
    pub end: u32,
    pub thread_id: u32,
    pub failed: bool,
    pub started: CpuTimePoint,
    pub finished: CpuTimePoint,
}

pub struct CpuRangeCall {
    /// The stage index in the original execution plan.
    pub stage: usize,
    /// The actual loaded entry at the time of the call.
    pub entry: usize,
    pub ranges: Vec<CpuRangeTiming>,
}

pub struct CpuRangeTimings {
    pub ticks_per_second: i64,
    pub calls: Vec<CpuRangeCall>,
}

impl CpuRangeTimings {
    pub fn new() -> Self {
        let ticks_per_second = unsafe { cpu_range_timer_frequency() };
        Self { ticks_per_second, calls: Vec::new() }
    }
}

/// A successful invocation writes all requested slots before returning.
pub(super) unsafe fn capture<T>(
    timings: &mut Option<&mut CpuRangeTimings>,
    stage: usize,
    entry: usize,
    count: usize,
    run: impl FnOnce(Option<*mut CpuRangeTiming>) -> Result<T>,
) -> Result<T> {
    let Some(timings) = timings.as_deref_mut().filter(|_| count != 0) else {
        return run(None);
    };
    timings.calls.try_reserve(1)?;
    let mut ranges = Vec::new();
    ranges.try_reserve_exact(count)?;
    let result = run(Some(ranges.as_mut_ptr()))?;
    unsafe { ranges.set_len(count) };
    timings.calls.push(CpuRangeCall { stage, entry, ranges });
    Ok(result)
}

/// An observed invocation owns its destination until the original caller joins.
pub(super) unsafe fn measure(timing: Option<*mut CpuRangeTiming>, call: RangeCall) -> *mut c_void {
    let Some(timing) = timing else {
        return unsafe { (call.entry)(call.buffers, call.uniforms, call.end, call.begin, call.output) };
    };
    let sample = unsafe { observe_cpu_range(call) };
    unsafe {
        timing.write(CpuRangeTiming {
            begin: call.begin, end: call.end, thread_id: sample.thread_id, failed: !sample.result.is_null(),
            started: sample.started.into(), finished: sample.finished.into(),
        });
    }
    sample.result
}
