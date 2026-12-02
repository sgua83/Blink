//! Borrow native inputs and receive the synchronous Blink stack report.
use super::{Call, CallTarget, Code, Frame};
use crate::linker::{CombineIssue, CombineSource};
use std::{
    alloc::{self, Layout},
    ffi::c_void,
};

#[repr(C)]
#[derive(Clone, Copy)]
struct Name {
    data: *const u8,
    length: u64,
}

impl Name {
    fn new(text: &str) -> Self {
        Self { data: text.as_ptr(), length: text.len() as u64 }
    }
}

#[repr(C)]
struct Position {
    section: u64,
    start: u32,
    present: u32,
}

#[repr(C)]
struct FrameInfo {
    name: Name,
    position: Position,
    calls: u64,
    local: u32,
}

#[repr(C)]
struct SymbolInfo {
    name: Name,
    position: Position,
}

#[repr(u32)]
enum CallKind { Reference, Tail, Indirect, Unreported }

#[repr(u32)]
enum TargetKind { Section, Symbol, Import }

#[repr(C)]
struct CallInfo {
    name: Name,
    dll: Name,
    section: u64,
    start: u32,
    kind: CallKind,
    target: TargetKind,
    relocation: usize,
}

#[repr(C)]
struct StackMap { frames: *const c_void, relocations: *const c_void }

#[repr(C)]
struct Report {
    name: Name,
    budget: u64,
    reserve: u64,
    has_budget: u32,
    has_reserve: u32,
    runtime: u32,
    map: StackMap,
}

#[repr(C)]
struct Host {
    frame: unsafe extern "C" fn(*const c_void, u64) -> FrameInfo,
    call: unsafe extern "C" fn(*const c_void, u64, u64) -> CallInfo,
    symbol: unsafe extern "C" fn(*const c_void, u64) -> SymbolInfo,
    resize: unsafe extern "C" fn(*mut u8, u64, u64) -> *mut u8,
    append: unsafe extern "C" fn(*mut c_void, *const u8, u64),
}

unsafe extern "C" {
    #[link_name = "bootstrap.stack_report::report"]
    fn write_report(
        context: *const c_void,
        frames: u64,
        symbols: u64,
        input: Report,
        output: *mut c_void,
        host: Host,
    );
    #[link_name = "bootstrap.stack_report::combined_report"]
    fn write_combined_report(source: CombineSource, input: Report, output: *mut c_void, host: Host) -> CombineIssue;
}

unsafe extern "C" fn read_frame(slot: *const c_void, index: u64) -> FrameInfo {
    let code = unsafe { &*slot.cast::<Code<'_>>() };
    frame_info(&code.frames[index as usize])
}

fn frame_info(frame: &Frame) -> FrameInfo {
    let position = frame.coff.map_or(
        Position { section: 0, start: 0, present: 0 },
        |(section, start)| Position { section: section as u64, start, present: 1 },
    );
    FrameInfo {
        name: Name::new(&frame.name),
        position,
        calls: frame.calls.len() as u64,
        local: frame.local,
    }
}

fn raw_call(call: &Call) -> CallInfo {
    let mut value = CallInfo {
        name: Name::new(""),
        dll: Name::new(""),
        section: 0,
        start: 0,
        kind: CallKind::Indirect,
        target: TargetKind::Section,
        relocation: 0,
    };
    match call {
        Call::Unreported(reason) => {
            value.kind = CallKind::Unreported;
            value.name = Name::new(reason);
        }
        Call::Indirect => {}
        Call::Reference { relocation, tail } => {
            value.kind = if *tail { CallKind::Tail } else { CallKind::Reference };
            value.relocation = *relocation;
        }
    }
    value
}

unsafe extern "C" fn read_call(slot: *const c_void, index: u64, ordinal: u64) -> CallInfo {
    let code = unsafe { &*slot.cast::<Code<'_>>() };
    let frame = &code.frames[index as usize];
    let call = &frame.calls[ordinal as usize];
    let mut value = raw_call(call);
    if let Call::Reference { relocation, .. } = call {
        match (code.target)(frame.coff.unwrap().0, *relocation) {
            CallTarget::Section(section, start) => {
                value.section = section as u64;
                value.start = start;
            }
            CallTarget::Symbol(name) => {
                value.target = TargetKind::Symbol;
                value.name = Name::new(name);
            }
            CallTarget::Import { dll, name } => {
                value.target = TargetKind::Import;
                value.name = Name::new(name);
                value.dll = Name::new(dll);
            }
        }
    }
    value
}

unsafe extern "C" fn combined_frame(frame: *const c_void, _index: u64) -> FrameInfo {
    frame_info(unsafe { &*frame.cast::<Frame>() })
}

unsafe extern "C" fn combined_call(frame: *const c_void, _index: u64, ordinal: u64) -> CallInfo {
    let frame = unsafe { &*frame.cast::<Frame>() };
    raw_call(&frame.calls[ordinal as usize])
}

unsafe extern "C" fn read_symbol(slot: *const c_void, index: u64) -> SymbolInfo {
    let code = unsafe { &*slot.cast::<Code<'_>>() };
    let symbol = code.definitions.at(index as usize);
    SymbolInfo {
        name: Name::new(&symbol.name),
        position: Position { section: symbol.section as u64, start: symbol.value, present: 1 },
    }
}

// B owns each allocation's size and lifetime. This is the native allocator
// used by the original report. The largest graph-field alignment is eight.
unsafe extern "C" fn resize(data: *mut u8, old: u64, new: u64) -> *mut u8 {
    let layout = |size| Layout::from_size_align(size as usize, 8).unwrap();
    if new == 0 {
        unsafe { alloc::dealloc(data, layout(old)) };
        return std::ptr::null_mut();
    }
    let target = layout(new);
    let result = if old == 0 {
        unsafe { alloc::alloc(target) }
    } else {
        unsafe { alloc::realloc(data, layout(old), target.size()) }
    };
    if result.is_null() {
        alloc::handle_alloc_error(target);
    }
    result
}

unsafe extern "C" fn append_text(output: *mut c_void, data: *const u8, length: u64) {
    let output = unsafe { &mut *output.cast::<String>() };
    // B writes UTF-8 literals, decimal digits and spans borrowed from Code.
    let bytes = unsafe { std::slice::from_raw_parts(data, length as usize) };
    output.push_str(unsafe { std::str::from_utf8_unchecked(bytes) });
}

fn report_input(name: &str, budget: Option<u64>, reserve: Option<u64>, runtime: bool) -> Report {
    Report {
        name: Name::new(name),
        budget: budget.unwrap_or(0),
        reserve: reserve.unwrap_or(0),
        has_budget: u32::from(budget.is_some()),
        has_reserve: u32::from(reserve.is_some()),
        runtime: u32::from(runtime),
        map: StackMap { frames: std::ptr::null(), relocations: std::ptr::null() },
    }
}

pub(crate) fn report(name: &str, code: Code<'_>, budget: Option<u64>, reserve: Option<u64>, runtime: bool) -> String {
    let input = report_input(name, budget, reserve, runtime);
    let mut output = String::new();
    let host = Host { frame: read_frame, call: read_call, symbol: read_symbol, resize, append: append_text };
    unsafe {
        write_report(
            std::ptr::from_ref(&code).cast(),
            code.frames.len() as u64,
            code.definitions.len() as u64,
            input,
            std::ptr::from_mut(&mut output).cast(),
            host,
        );
    }
    output
}

pub(crate) fn report_combined(
    source: CombineSource, name: &str, budget: Option<u64>, reserve: Option<u64>, runtime: bool,
) -> crate::linker::Result<String> {
    let input = report_input(name, budget, reserve, runtime);
    let mut output = String::new();
    let host = Host { frame: combined_frame, call: combined_call, symbol: read_symbol, resize, append: append_text };
    unsafe { write_combined_report(source, input, std::ptr::from_mut(&mut output).cast(), host) }.result()?;
    Ok(output)
}
