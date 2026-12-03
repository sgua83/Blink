//! The native work queue borrows these exact bindings until Windows reports completion.
use super::{CpuRangeTiming, RangeEntry, RangeWork};
use std::{ffi::c_void, mem, ptr};

type ObservedEntry = unsafe extern "C" fn(
    *const c_void, *const super::BufferAddress, *mut u32, u32, u32, *mut u32, usize,
) -> *mut c_void;

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct RangePlan {
    count: usize,
    grain: usize,
    pub(super) ranges: usize,
    submissions: usize,
}

#[repr(C)]
struct RangeInput {
    plan: RangePlan,
    entry: RangeEntry,
    buffers: *const super::BufferAddress,
    parameter_slot: usize,
    uniforms: *const u32,
    frame_words: usize,
    partials: *mut u32,
    result_words: usize,
    errors: *mut *mut c_void,
    parameters: *const u32,
    parameter_words: usize,
    context: *const c_void,
    observed_entry: Option<ObservedEntry>,
}

#[repr(C)]
pub(super) struct RangeCompletion {
    pub(super) error: u32,
    pub(super) joined: u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.work::plan_ranges"]
    fn plan_ranges(count: u32, workers: u32, width: u32) -> RangePlan;
    #[link_name = "blink.windows.work::run_ranges"]
    fn run_ranges(input: RangeInput) -> RangeCompletion;
}

pub(super) fn plan(count: u32, workers: usize, width: u32) -> RangePlan {
    // The OS reports a positive count of logical processors within its u32 ABI.
    unsafe { plan_ranges(count, workers as u32, width) }
}

unsafe extern "C" fn observed(
    context: *const c_void,
    buffers: *const super::BufferAddress,
    uniforms: *mut u32,
    end: u32,
    begin: u32,
    output: *mut u32,
    range: usize,
) -> *mut c_void {
    let work = unsafe { &*context.cast::<RangeWork<'_>>() };
    let timing = work.timing.map(|first| unsafe { first.add(range) });
    unsafe { work.invoke(work.entry, buffers, uniforms, end, begin, output, timing) }
}

pub(super) unsafe fn run(
    work: &mut RangeWork<'_>, errors: *mut *mut c_void, timing: Option<*mut CpuRangeTiming>,
) -> RangeCompletion {
    work.timing = timing;
    let observed_entry = (work.frame.is_some() || timing.is_some()).then_some(observed as ObservedEntry);
    let completion = unsafe {
        run_ranges(RangeInput {
            plan: work.plan,
            entry: mem::transmute::<*mut c_void, RangeEntry>(work.entry),
            buffers: work.buffers,
            parameter_slot: work.range_parameter_slot,
            uniforms: work.uniforms,
            frame_words: work.frame.map_or(0, |(_, _, words, _, _)| words),
            partials: work.partials,
            result_words: work.result.words(),
            errors,
            parameters: work.range_parameters,
            parameter_words: work.range_parameter_words,
            context: ptr::from_ref(work).cast(),
            observed_entry,
        })
    };
    work.timing = None;
    completion
}
