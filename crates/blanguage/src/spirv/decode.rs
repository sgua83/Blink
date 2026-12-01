//! Read-only SPIR-V module facts; parsing is independent of shader generation and execution.
use std::{error::Error, fmt, slice, str};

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
struct Text {
    bytes: *const u8,
    count: u64,
}

impl Text {
    fn new(value: &str) -> Self {
        Self { bytes: value.as_ptr(), count: value.len() as u64 }
    }
}

#[repr(C)]
struct Words {
    data: *const u32,
    count: u64,
}

#[repr(C)]
struct ReadOutcome {
    word_offset: u64,
    valid: bool,
}

type Append = unsafe extern "C" fn(*mut String, *const u8, u64);

#[repr(C)]
struct Host {
    summary: *mut String,
    instructions: *mut String,
    diagnostic: *mut String,
    append: Append,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_observation::read_module"]
    fn read_module(input: Words, host: Host) -> ReadOutcome;
    #[link_name = "bootstrap.spirv_observation::finish"]
    fn finish(output: *mut String, instructions: Text, append: Append);
}

unsafe extern "C" fn append(output: *mut String, bytes: *const u8, count: u64) {
    let bytes = unsafe { slice::from_raw_parts(bytes, count as usize) };
    // The Blink reader writes validated UTF-8 spans and ASCII literals and escapes.
    unsafe { &mut *output }.push_str(unsafe { str::from_utf8_unchecked(bytes) });
}

/// Borrows the original words for the synchronous Blink reader.
pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
    let words = Words { data: input.as_ptr(), count: input.len() as u64 };
    let mut output = String::new();
    let mut instructions = String::new();
    let mut diagnostic = String::new();
    let outcome = unsafe { read_module(words, Host {
        summary: &mut output,
        instructions: &mut instructions,
        diagnostic: &mut diagnostic,
        append,
    }) };
    if !outcome.valid {
        return Err(DecodeError {
            offset_words: (outcome.word_offset != u64::MAX).then_some(outcome.word_offset as usize),
            reason: diagnostic,
        });
    }
    unsafe { finish(&mut output, Text::new(&instructions), append) };
    Ok(output)
}
