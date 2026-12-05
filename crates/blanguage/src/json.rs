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

#[derive(Clone, Copy)]
#[repr(C)]
pub struct ArtifactSink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

impl ArtifactSink {
    pub(crate) fn borrowed(context: *mut c_void, append: unsafe extern "C" fn(*mut c_void, *const u8, usize)) -> Self {
        Self { context, append }
    }

    pub(crate) fn string(output: &mut String) -> Self {
        Self::borrowed(std::ptr::from_mut(output).cast(), append)
    }

    pub(crate) fn context(&self) -> *mut c_void { self.context }

    pub(crate) fn append(&self, value: &str) {
        unsafe { (self.append)(self.context, value.as_ptr(), value.len()); }
    }

    pub(crate) fn quoted(&self, value: &str) {
        unsafe { append_json_string(value.as_ptr(), value.len(), self.context, self.append); }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn hex(&self, data: &[u8]) {
        #[repr(C)]
        struct Bytes { data: *const u8, length: usize }
        unsafe extern "C" {
            #[link_name = "bootstrap.artifact_encoding::json_hex"]
            fn write_hexadecimal(sink: ArtifactSink, bytes: Bytes);
        }
        unsafe { write_hexadecimal(*self, Bytes { data: data.as_ptr(), length: data.len() }); }
    }
}

unsafe extern "C" fn append(output: *mut c_void, bytes: *const u8, count: usize) {
    // The encoder lends a UTF-8 input range or its own ASCII escape sequence.
    let value = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes, count)) };
    unsafe { &mut *output.cast::<String>() }.push_str(value);
}

impl std::fmt::Write for ArtifactSink {
    fn write_str(&mut self, value: &str) -> std::fmt::Result {
        self.append(value);
        Ok(())
    }
}

pub(crate) fn string(out: &mut String, value: &str) {
    ArtifactSink::string(out).quoted(value);
}

pub(crate) fn bytes(out: &mut String, value: &[u8]) {
    out.push('"');
    crate::text::hexadecimal(out, value);
    out.push('"');
}

