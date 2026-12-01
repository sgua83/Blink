//! A read-only view of an explicitly selected x64 instruction byte range.
use std::{fmt::{self, Display}, error::Error};

#[path = "instruction_json.rs"]
mod instruction_json;
pub(super) use instruction_json::{Sink, emit};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DecodeError {
    pub offset: usize,
    pub ip: u64,
    pub reason: String,
}
impl Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "x64 instruction decode failed at byte {} / IP 0x{:016x}: {}", self.offset, self.ip, self.reason)
    }
}
impl Error for DecodeError {}

pub(super) fn text(value: &str) -> String {
    let mut out = String::new(); crate::json::string(&mut out, value); out
}
pub(super) fn bits(value: u64) -> String { text(&format!("0x{value:016x}")) }
pub(super) fn bytes(value: &[u8]) -> String {
    let mut out = String::new();
    crate::json::bytes(&mut out, value);
    out
}
pub(super) fn array(values: impl IntoIterator<Item = String>) -> String {
    format!("[{}]", values.into_iter().collect::<Vec<_>>().join(","))
}
pub(super) fn object(fields: &[(&str, String)]) -> String {
    format!("{{{}}}", fields.iter().map(|(key, value)| format!("{}:{value}", text(key))).collect::<Vec<_>>().join(","))
}
/// Decodes exactly this declared instruction range in 64-bit mode. Does not classify code/data.
/// IP is the caller's address for byte zero; successful decoding is not execution evidence.
pub fn instructions_json(raw: &[u8], ip: u64) -> Result<String, DecodeError> {
    let mut output = String::new();
    emit(raw, ip, Sink::string(&mut output))?;
    Ok(output)
}
