//! JSON text escaping shared by actual compiler query outputs.
use std::ffi::c_void;

unsafe extern "C" {
    #[link_name = "blink.text_core::append_json_string"]
    fn append_json_string(
        input: *const u8,
        count: usize,
        output: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    );
}

unsafe extern "C" fn append(output: *mut c_void, bytes: *const u8, count: usize) {
    // The encoder lends a UTF-8 input range or its own ASCII escape sequence.
    let value = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes, count)) };
    unsafe { &mut *output.cast::<String>() }.push_str(value);
}

pub(crate) fn string(out: &mut String, value: &str) {
    unsafe { append_json_string(value.as_ptr(), value.len(), std::ptr::from_mut(out).cast(), append) }
}

pub(crate) fn bytes(out: &mut String, value: &[u8]) {
    out.push('"');
    crate::text::hexadecimal(out, value);
    out.push('"');
}

pub(crate) fn path(out: &mut String, name: &str, value: &std::path::Path) {
    string(out, name);
    out.push(':');
    if let Some(value) = value.to_str() { string(out, value); }
    else { out.push_str("null"); }
    out.push(',');
    string(out, &format!("{name}_encoded_bytes"));
    out.push(':');
    bytes(out, value.as_os_str().as_encoded_bytes());
}
