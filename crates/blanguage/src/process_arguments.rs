use std::{ffi::{OsString, c_void}, os::windows::ffi::OsStringExt, ptr, slice};

#[repr(C)]
struct ArgumentSpan {
    data: *const u16,
    length: u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.process_core::blink_process_arguments_visit"]
    fn visit(
        context: *mut c_void,
        accept: unsafe extern "C" fn(*mut c_void, ArgumentSpan),
    );
}

unsafe extern "C" fn accept(context: *mut c_void, argument: ArgumentSpan) {
    let arguments = unsafe { &mut *context.cast::<Vec<OsString>>() };
    let units = unsafe { slice::from_raw_parts(argument.data, argument.length as usize) };
    arguments.push(OsString::from_wide(units));
}

pub(crate) fn read() -> Vec<OsString> {
    let mut arguments = Vec::new();
    // B borrows this output until the visit returns. Each span is valid only
    // until its callback returns, so the final OsString takes its own units.
    unsafe { visit(ptr::from_mut(&mut arguments).cast(), accept) };
    arguments
}
