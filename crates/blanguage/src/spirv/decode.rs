//! Read-only SPIR-V module facts; parsing is independent of shader generation and execution.
use crate::{file_bytes, syntax::wire::StorageError};
use std::{error::Error, ffi::c_void, fmt, io, path::Path, slice, str};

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

#[repr(C)]
pub(super) struct ReadOutcome {
    word_offset: u64,
    valid: bool,
}

#[repr(C)]
struct FileOutcome {
    decoded: ReadOutcome,
    read_error: StorageError,
    open_status: u32,
    partial_word: bool,
}

type Append = unsafe extern "C" fn(*mut c_void, *const u8, u64);

#[repr(C)]
pub(super) struct Host {
    summary: *mut c_void,
    instructions: *mut c_void,
    diagnostic: *mut c_void,
    append: Append,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_observation::read_module"]
    fn read_module(input: Words, host: Host) -> ReadOutcome;
    #[link_name = "bootstrap.spirv_file::read_path"]
    fn read_path(path: *const u16, units: usize, host: Host) -> FileOutcome;
    #[link_name = "bootstrap.spirv_observation::finish"]
    fn finish(output: *mut c_void, instructions: Text, append: Append);
}

unsafe extern "C" fn append(output: *mut c_void, bytes: *const u8, count: u64) {
    let bytes = unsafe { slice::from_raw_parts(bytes, count as usize) };
    // The Blink reader writes validated UTF-8 spans and ASCII literals and escapes.
    unsafe { &mut *output.cast::<String>() }.push_str(unsafe { str::from_utf8_unchecked(bytes) });
}

#[derive(Default)]
pub(super) struct Output {
    summary: String,
    instructions: String,
    diagnostic: String,
}

impl Output {
    pub(super) fn host(&mut self) -> Host {
        Host {
            summary: (&raw mut self.summary).cast(),
            instructions: (&raw mut self.instructions).cast(),
            diagnostic: (&raw mut self.diagnostic).cast(),
            append,
        }
    }

    fn into_module(mut self, outcome: ReadOutcome) -> Result<String, DecodeError> {
        if outcome.valid {
            unsafe { finish((&raw mut self.summary).cast(), Text::new(&self.instructions), append) };
        }
        self.into_result(outcome)
    }

    pub(super) fn into_result(self, outcome: ReadOutcome) -> Result<String, DecodeError> {
        if outcome.valid {
            Ok(self.summary)
        } else {
            Err(DecodeError {
                offset_words: (outcome.word_offset != u64::MAX).then_some(outcome.word_offset as usize),
                reason: self.diagnostic,
            })
        }
    }
}

/// Borrows the original words for the synchronous Blink reader.
pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
    let words = Words::new(input);
    let mut output = Output::default();
    let outcome = unsafe { read_module(words, output.host()) };
    output.into_module(outcome)
}

pub fn module_json_file(path: &Path) -> Result<String, Box<dyn Error>> {
    let path = file_bytes::host_path(path)?;
    let mut output = Output::default();
    let outcome = unsafe { read_path(path.as_ptr(), path.len() - 1, output.host()) };
    if outcome.open_status != 0 {
        return Err(io::Error::from_raw_os_error(outcome.open_status as i32).into());
    }
    if outcome.read_error.kind != 0 {
        return Err(file_bytes::source_read_error(outcome.read_error).into());
    }
    if outcome.partial_word {
        return Err(output.diagnostic.into());
    }
    Ok(output.into_module(outcome.decoded)?)
}
