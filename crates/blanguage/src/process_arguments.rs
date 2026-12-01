use std::{
    ffi::{OsString, c_void},
    os::windows::ffi::OsStringExt,
    ptr, slice,
};

#[repr(C)]
struct ArgumentSpan {
    data: *const u16,
    length: u32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.process_core::blink_process_arguments_visit"]
    fn visit(context: *mut c_void, accept: unsafe extern "C" fn(*mut c_void, ArgumentSpan));
}

unsafe extern "C" fn accept(context: *mut c_void, argument: ArgumentSpan) {
    let arguments = unsafe { &mut *context.cast::<Vec<OsString>>() };
    let units = unsafe { slice::from_raw_parts(argument.data, argument.length as usize) };
    arguments.push(OsString::from_wide(units));
}

// The tool owns both arrays until the synchronous B command returns. Paths
// stay in their original Windows encoding, including non-text arguments.
pub struct ToolArguments {
    values: Vec<OsString>,
    native: Vec<ToolArgument>,
}

#[repr(C)]
pub struct ToolArgument {
    bytes: *const u8,
    length: u64,
    text: u64,
}

impl ToolArguments {
    pub fn read() -> Self {
        let values = read_values();
        let native = values
            .iter()
            .map(|argument| {
                let bytes = argument.as_encoded_bytes();
                ToolArgument {
                    bytes: bytes.as_ptr(),
                    length: bytes.len() as u64,
                    text: u64::from(argument.to_str().is_some()),
                }
            })
            .collect();
        Self { values, native }
    }

    pub fn values(&self) -> &[OsString] {
        &self.values
    }

    pub fn native(&self) -> &[ToolArgument] {
        &self.native
    }
}

fn read_values() -> Vec<OsString> {
    let mut arguments = Vec::new();
    // B borrows this output until the visit returns. Each span is valid only
    // until its callback returns, so the final OsString takes its own units.
    unsafe { visit(ptr::from_mut(&mut arguments).cast(), accept) };
    arguments
}
