//! Read-only SPIR-V module facts; parsing is independent of shader generation and execution.
use crate::{file_bytes, syntax::wire::StorageError};
use std::{error::Error, fmt, io, path::Path, slice, str};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DecodeError {
    /// The actual failing instruction start, or a known header field; None means unavailable.
    pub offset_words: Option<usize>,
    pub reason: String,
}

impl fmt::Display for DecodeError {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.offset_words {
            Some(offset) => write!(out, "SPIR-V decode failed at word {offset} / byte {}: {}", offset * 4, self.reason),
            None => write!(out, "SPIR-V decode failed (position unavailable): {}", self.reason),
        }
    }
}
impl Error for DecodeError {}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct Text {
    bytes: *const u8,
    count: u64,
}

impl Text {
    pub(super) const ABSENT: Self = Self { bytes: std::ptr::null(), count: 0 };

    pub(super) fn new(value: &str) -> Self {
        Self { bytes: value.as_ptr(), count: value.len() as u64 }
    }
}

#[repr(C)]
pub(super) struct Words {
    data: *const u32,
    count: u64,
}

impl Words {
    pub(super) const ABSENT: Self = Self { data: std::ptr::null(), count: 0 };

    pub(super) fn new(words: &[u32]) -> Self {
        Self { data: words.as_ptr(), count: words.len() as u64 }
    }
}

#[repr(u32)]
#[allow(dead_code)] // Produced by the Blink encoder.
enum EncodeStatus { Ready, FormatError, NoMemory }

#[repr(C)]
pub(super) struct Encoding {
    data: *mut u8,
    length: u64,
    word_offset: u64,
    status: EncodeStatus,
}

#[doc(hidden)]
#[repr(C)]
pub struct SpirvByteEncoding {
    report: Encoding,
    partial_word: bool,
}

impl SpirvByteEncoding {
    pub fn into_result(self) -> Result<String, Box<dyn Error>> {
        match self.report.into_result() {
            Err(error) if self.partial_word => Err(error.reason.into()),
            result => Ok(result?),
        }
    }
}

#[repr(C)]
struct FileOutcome {
    report: Encoding,
    read_error: StorageError,
    open_status: u32,
    partial_word: bool,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_reports::encode_spirv"]
    fn encode_spirv(input: *const u32, count: u64) -> Encoding;
    #[link_name = "bootstrap.spirv_file::read_path"]
    fn read_path(path: *const u16, units: usize) -> FileOutcome;
    #[link_name = "bootstrap.artifact_buffer::release_artifact_bytes"]
    fn release_artifact_bytes(data: *mut u8);
}

impl Encoding {
    fn text(&self) -> String {
        if self.length == 0 { return String::new(); }
        let bytes = unsafe { slice::from_raw_parts(self.data, self.length as usize) };
        // The encoder writes validated UTF-8 or ASCII literals and escapes.
        unsafe { str::from_utf8_unchecked(bytes) }.to_owned()
    }

    pub(super) fn into_result(self) -> Result<String, DecodeError> {
        match self.status {
            EncodeStatus::Ready => Ok(self.text()),
            EncodeStatus::FormatError => Err(DecodeError {
                offset_words: (self.word_offset != u64::MAX).then_some(self.word_offset as usize),
                reason: self.text(),
            }),
            EncodeStatus::NoMemory => Err(DecodeError {
                offset_words: None,
                reason: "cannot allocate SPIR-V report storage".into(),
            }),
        }
    }
}

impl Drop for Encoding {
    fn drop(&mut self) {
        unsafe { release_artifact_bytes(self.data) };
    }
}

/// Borrows the original words for the synchronous Blink reader.
pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
    unsafe { encode_spirv(input.as_ptr(), input.len() as u64) }.into_result()
}

pub fn module_json_file(path: &Path) -> Result<String, Box<dyn Error>> {
    let path = file_bytes::host_path(path)?;
    let outcome = unsafe { read_path(path.as_ptr(), path.len() - 1) };
    if outcome.open_status != 0 {
        return Err(io::Error::from_raw_os_error(outcome.open_status as i32).into());
    }
    if outcome.read_error.kind != 0 {
        return Err(file_bytes::source_read_error(outcome.read_error).into());
    }
    SpirvByteEncoding { report: outcome.report, partial_word: outcome.partial_word }.into_result()
}
