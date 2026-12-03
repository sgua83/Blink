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
struct RangeRunResult {
    error: *mut c_void,
    system: u32,
    failed: u32,
}

#[repr(C)]
struct RangeErrorOwner {
    join: unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void,
    release: unsafe extern "C" fn(*mut c_void),
}

#[repr(C)]
pub(super) struct BufferReplacement {
    pub(super) index: usize,
    pub(super) slot: super::BufferAddress,
}

#[repr(C)]
struct SerialRangeBindings {
    buffers: *mut super::BufferAddress,
    replacements: *mut BufferReplacement,
    count: usize,
    uniforms: *mut u32,
    frame_words: *mut u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.work::plan_ranges"]
    fn plan_ranges(count: u32, workers: u32, width: u32) -> RangePlan;
    #[link_name = "blink.windows.work::run_and_collect_ranges"]
    fn run_and_collect_ranges(input: RangeInput, owner: RangeErrorOwner) -> RangeRunResult;
    #[link_name = "blink.windows.work::run_serial_range"]
    fn run_serial_range(bindings: SerialRangeBindings, context: *const c_void,
        invoke: unsafe extern "C" fn(*const c_void, *const super::BufferAddress, *mut u32) -> *mut c_void,
    ) -> *mut c_void;
    #[link_name = "blink.windows.work::bind_range_frame"]
    pub(super) fn bind_range_frame(frame_words: *mut u32, frame: *mut c_void);
}

pub(super) fn plan(count: u32, workers: usize, width: u32) -> RangePlan {
    // The OS reports a positive count of logical processors within its u32 ABI.
    unsafe { plan_ranges(count, workers as u32, width) }
}

pub(super) struct SerialCall<'a, 'b> {
    pub(super) work: &'a RangeWork<'b>,
    pub(super) entry: *mut c_void,
    pub(super) end: u32,
    pub(super) output: *mut u32,
    pub(super) timing: Option<*mut CpuRangeTiming>,
}

unsafe extern "C" fn serial_entry(
    context: *const c_void, buffers: *const super::BufferAddress, uniforms: *mut u32,
) -> *mut c_void {
    let call = unsafe { &*context.cast::<SerialCall<'_, '_>>() };
    unsafe { call.work.invoke(call.entry, buffers, uniforms, call.end, 0, call.output, call.timing) }
}

pub(super) unsafe fn serial(
    buffers: &mut [super::BufferAddress], replacements: &mut [BufferReplacement], uniforms: &mut [u32],
    call: SerialCall<'_, '_>,
) -> *mut c_void {
    let uniform_count = uniforms.len();
    let uniforms = uniforms.as_mut_ptr();
    let frame_words = call.work.frame.map_or(ptr::null_mut(), |(_, word, _, _, _)| {
        assert!(word + 2 <= uniform_count);
        unsafe { uniforms.add(word) }
    });
    let bindings = SerialRangeBindings {
        buffers: buffers.as_mut_ptr(), replacements: replacements.as_mut_ptr(), count: replacements.len(),
        uniforms, frame_words,
    };
    unsafe { run_serial_range(bindings, ptr::from_ref(&call).cast(), serial_entry) }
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
) -> crate::Result<*mut c_void> {
    work.timing = timing;
    let observed_entry = (work.frame.is_some() || timing.is_some()).then_some(observed as ObservedEntry);
    let completion = unsafe {
        run_and_collect_ranges(RangeInput {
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
        }, RangeErrorOwner {
            join: crate::application::blink_error_join,
            release: crate::application::blink_error_destroy,
        })
    };
    work.timing = None;
    if completion.failed != 0 {
        Err(std::io::Error::from_raw_os_error(completion.system as i32).into())
    } else {
        Ok(completion.error)
    }
}
