//! Read-only SPIR-V module facts; parsing is independent of shader generation and execution.
#[path = "grammar_data.rs"]
mod grammar_data;

use grammar_data::{Logical, Parameters, Symbol, Syntax};
use std::{error::Error, ffi::c_void, fmt::{self, Write}, ptr, slice, str};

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
    const MISSING: Self = Self { bytes: ptr::null(), count: 0 };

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
struct Fault {
    kind: u32,
    value: u32,
    word_offset: u64,
    byte_offset: u64,
    instruction: u64,
    detail: Text,
}

impl Fault {
    fn into_error(self, _context: &Context) -> DecodeError {
        let Fault { kind, value, word_offset, byte_offset, instruction, detail } = self;
        let detail = || {
            // For the two detail-bearing faults the B reader borrows the SDK kind or the
            // synchronous context label, both of which remain live until the error is copied.
            unsafe { str::from_utf8_unchecked(slice::from_raw_parts(detail.bytes, detail.count as usize)) }
        };
        let reason = match kind {
            1 => format!("incomplete module header: expected more bytes in the stream at index {byte_offset}"),
            2 => "incorrect module header".into(),
            3 => "unsupported endianness".into(),
            4 => "instruction extends past the original module".into(),
            5 => format!("zero word count found for instruction #{instruction} at offset {byte_offset}"),
            6 => format!("unknown opcode ({value}) for instruction #{instruction} at offset {byte_offset}"),
            7 => format!("expected more operands for instruction #{instruction} at offset {byte_offset}"),
            8 => format!("found extra operands for instruction #{instruction} at offset {byte_offset}"),
            9 => format!("unsupported type for instruction #{instruction} at offset {byte_offset}"),
            10 => format!("incorrect SpecConstantOp number for instruction #{instruction} at offset {byte_offset}"),
            11 => format!("operand decoding error: reached word limit at index {byte_offset}"),
            12 => format!("operand decoding error: expected more bytes in the stream at index {byte_offset}"),
            13 => format!("operand decoding error: unknown value {value} for operand kind {} at index {byte_offset}", detail()),
            14 => format!("operand decoding error: cannot decode string at index {byte_offset}: {}", detail()),
            _ => unreachable!("unknown Blink SPIR-V reader error"),
        };
        DecodeError {
            offset_words: (word_offset != u64::MAX).then_some(word_offset as usize),
            reason,
        }
    }
}

#[derive(Default)]
struct Context {
    label: String,
}

type Append = unsafe extern "C" fn(*mut String, *const u8, u64);

#[repr(C)]
struct Host {
    context: *mut Context,
    summary: *mut String,
    instructions: *mut String,
    syntax: unsafe extern "C" fn(*mut Context, u32) -> Syntax,
    logical: unsafe extern "C" fn(*const c_void, u64) -> Logical,
    symbol: unsafe extern "C" fn(*mut Context, u32, u32) -> Symbol,
    parameters: extern "C" fn(u32) -> Parameters,
    utf8: unsafe extern "C" fn(*mut Context, Text) -> Text,
    extension: unsafe extern "C" fn(*mut Context, u32) -> Text,
    append: Append,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_observation::read_module"]
    fn read_module(input: Words, host: Host) -> Fault;
    #[link_name = "bootstrap.spirv_observation::finish"]
    fn finish(output: *mut String, instructions: Text, append: Append);
}

unsafe extern "C" fn append(output: *mut String, bytes: *const u8, count: u64) {
    let bytes = unsafe { slice::from_raw_parts(bytes, count as usize) };
    // B writes complete UTF-8 spans, ASCII literals and ASCII escapes.
    unsafe { &mut *output }.push_str(unsafe { str::from_utf8_unchecked(bytes) });
}

unsafe extern "C" fn utf8(context: *mut Context, text: Text) -> Text {
    let bytes = unsafe { slice::from_raw_parts(text.bytes, text.count as usize) };
    let Err(error) = str::from_utf8(bytes) else { return Text::MISSING; };
    let label = unsafe { &mut (*context).label };
    label.clear();
    write!(label, "{error}").unwrap();
    Text::new(label)
}

unsafe extern "C" fn extension(context: *mut Context, number: u32) -> Text {
    let Some(value) = rspirv::spirv::GlslStd450Op::from_u32(number) else {
        return Text::MISSING;
    };
    let label = unsafe { &mut (*context).label };
    label.clear();
    write!(label, "{value:?}").unwrap();
    Text::new(label)
}

/// Borrows the original words and the SDK grammar for the synchronous Blink reader.
pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
    let words = Words { data: input.as_ptr(), count: input.len() as u64 };
    let mut context = Context::default();
    let mut output = String::new();
    let mut instructions = String::new();
    let fault = unsafe { read_module(words, Host {
        context: &mut context,
        summary: &mut output,
        instructions: &mut instructions,
        syntax: grammar_data::syntax,
        logical: grammar_data::logical,
        symbol: grammar_data::symbol,
        parameters: grammar_data::parameters,
        utf8,
        extension,
        append,
    }) };
    if fault.kind != 0 { return Err(fault.into_error(&context)); }
    unsafe { finish(&mut output, Text::new(&instructions), append) };
    Ok(output)
}
