//! Native argv, decoder and stdout adapters for the B x64 file command.
use super::{Argument, CompileError};
use std::{ffi::{OsString, c_void}, io::{self, Write}, os::windows::ffi::OsStrExt, ptr, slice};

type Result = std::result::Result<(), Box<dyn std::error::Error>>;

#[repr(C)]
struct Bytes {
    data: *const u8,
    length: usize,
}

#[repr(C)]
struct Sink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

#[repr(C)]
struct Host {
    context: *mut c_void,
    decode: unsafe extern "C" fn(*mut c_void, Bytes, u64, Sink) -> u32,
    report: unsafe extern "C" fn(*mut c_void, Bytes),
}

#[repr(u32)]
#[expect(dead_code, reason = "the B file command supplies the ABI discriminants")]
enum Status {
    Ready,
    Argument,
    System,
    DecodeFailed,
}

#[repr(C)]
struct Outcome {
    argument: usize,
    error: CompileError,
    status: Status,
    native: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_file::run_x64_file"]
    fn run_x64_file(path: *const u16, units: usize, arguments: *const Argument, count: usize, host: Host) -> Outcome;
}

pub(super) fn print(args: &[OsString], arguments: &[Argument]) -> Result {
    let path = args.get(1).ok_or_else(|| CompileError::X64_USAGE.message(args, 0))?;
    let units: Vec<u16> = path.encode_wide().chain([0]).collect();
    let mut result: Result = Ok(());
    let host = Host { context: ptr::from_mut(&mut result).cast(), decode, report };
    let outcome = unsafe { run_x64_file(units.as_ptr(), units.len() - 1, arguments.as_ptr(), arguments.len(), host) };
    match outcome.status {
        Status::Argument => outcome.error.result(args, outcome.argument),
        Status::System => Err(io::Error::from_raw_os_error(outcome.native as i32).into()),
        Status::Ready | Status::DecodeFailed => result,
    }
}

unsafe extern "C" fn decode(context: *mut c_void, input: Bytes, ip: u64, sink: Sink) -> u32 {
    let bytes = unsafe { slice::from_raw_parts(input.data, input.length) };
    match blanguage::native::instructions_json(bytes, ip) {
        Ok(text) => {
            unsafe { (sink.append)(sink.context, text.as_ptr(), text.len()); }
            1
        }
        Err(error) => {
            unsafe { *context.cast::<Result>() = Err(error.into()); }
            0
        }
    }
}

unsafe extern "C" fn report(context: *mut c_void, output: Bytes) {
    let bytes = unsafe { slice::from_raw_parts(output.data, output.length) };
    let result = io::stdout().lock().write_all(bytes);
    unsafe { *context.cast::<Result>() = result.map_err(Into::into); }
}
