use super::{DecodeError, NativeCode, Relocation, Result, relocation_view::{BorrowedBytes, RelocationRow, relocation}};
use std::{ffi::c_void, ptr, slice, str};

#[repr(C)]
struct View {
    bytes: BorrowedBytes,
    unwind: BorrowedBytes,
    tails: BorrowedBytes,
    relocations: BorrowedBytes,
    function_end: usize,
    stack_bytes: u64,
    calls: usize,
    references: usize,
    has_references: u32,
}

#[repr(C)]
struct Offset {
    value: usize,
    present: u32,
}

#[repr(C)]
struct Reference {
    target: usize,
    fields: BorrowedBytes,
}

#[repr(u32)]
#[expect(dead_code, reason = "the B writer supplies the ABI discriminants")]
enum Origin {
    Operations,
    FunctionAbi,
}

#[repr(C)]
struct Source {
    context: *mut c_void,
    call_site: unsafe extern "C" fn(*const c_void, usize) -> Offset,
    relocation: unsafe extern "C" fn(*const Relocation, usize) -> RelocationRow,
    reference_at: unsafe extern "C" fn(*const c_void, usize) -> Reference,
    decode: unsafe extern "C" fn(*mut c_void, Sink, usize, usize, u64) -> u32,
    origin: unsafe extern "C" fn(*const c_void, Sink, Origin),
}

#[repr(C)]
struct Sink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

impl Sink {
    fn append(&self, text: &str) {
        unsafe { (self.append)(self.context, text.as_ptr(), text.len()) }
    }
}

#[repr(u32)]
#[expect(dead_code, reason = "the B writer supplies the ABI discriminants")]
enum Encoding {
    Ready,
    DecodeFailed,
    InvalidRegion,
}

unsafe extern "C" {
    #[link_name = "bootstrap.artifact_encoding::write_native_code"]
    fn write_native_code(code: View, source: Source, ip: u64, sink: Sink) -> Encoding;
}

struct Query<'a> {
    code: &'a NativeCode,
    error: Option<DecodeError>,
}

pub(super) fn encode(code: &NativeCode, ip: u64) -> Result<String> {
    let tails = code.tail_regions.as_deref().ok_or("native image observation ranges were not retained")?;
    let view = View {
        bytes: BorrowedBytes::new(&code.bytes),
        unwind: BorrowedBytes::new(&code.unwind),
        // Region is repr(C), with a machine-word end and the original repr(u32) kind.
        tails: BorrowedBytes::new(tails),
        relocations: BorrowedBytes::new(&code.relocations),
        function_end: code.function_end,
        stack_bytes: u64::from(code.stack_bytes),
        calls: code.calls.len(),
        references: code.tail_references.as_ref().map_or(0, Vec::len),
        has_references: u32::from(code.tail_references.is_some()),
    };
    let mut query = Query { code, error: None };
    let source = Source {
        context: ptr::from_mut(&mut query).cast(),
        call_site,
        relocation,
        reference_at,
        decode,
        origin,
    };
    let mut output = String::new();
    let sink = Sink { context: ptr::from_mut(&mut output).cast(), append };
    match unsafe { write_native_code(view, source, ip, sink) } {
        Encoding::Ready => Ok(output),
        Encoding::DecodeFailed => match query.error {
            Some(error) => Err(error.into()),
            None => Err("native image instruction decode did not complete".into()),
        },
        Encoding::InvalidRegion => Err("native image observation range exceeds emitted bytes".into()),
    }
}

unsafe extern "C" fn append(output: *mut c_void, data: *const u8, length: usize) {
    // The B writer sends ASCII or whole UTF-8 spans from the original facts.
    let text = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(data, length)) };
    unsafe { &mut *output.cast::<String>() }.push_str(text);
}

unsafe extern "C" fn call_site(context: *const c_void, index: usize) -> Offset {
    let query = unsafe { &*context.cast::<Query<'_>>() };
    let value = query.code.calls[index];
    Offset { value: value.unwrap_or_default(), present: u32::from(value.is_some()) }
}

unsafe extern "C" fn reference_at(context: *const c_void, index: usize) -> Reference {
    let query = unsafe { &*context.cast::<Query<'_>>() };
    let reference = &query.code.tail_references.as_deref().unwrap()[index];
    Reference { target: reference.target, fields: BorrowedBytes::new(&reference.rel32_fields) }
}

unsafe extern "C" fn decode(context: *mut c_void, sink: Sink, start: usize, end: usize, ip: u64) -> u32 {
    let query = unsafe { &mut *context.cast::<Query<'_>>() };
    match super::super::instructions_json(&query.code.bytes[start..end], ip.wrapping_add(start as u64)) {
        Ok(text) => {
            sink.append(&text);
            1
        }
        Err(error) => {
            query.error = Some(DecodeError { offset: start + error.offset, ip: error.ip, reason: error.reason });
            0
        }
    }
}

unsafe extern "C" fn origin(context: *const c_void, sink: Sink, kind: Origin) {
    let query = unsafe { &*context.cast::<Query<'_>>() };
    let text = match kind {
        Origin::Operations => query.code.sources.operation_ranges_json(None),
        Origin::FunctionAbi => query.code.sources.function_abi_json(None),
    };
    sink.append(&text);
}
