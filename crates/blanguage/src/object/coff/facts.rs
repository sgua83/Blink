//! Borrowed physical COFF facts, using the existing B structural reader.
use super::*;
use crate::{codec::{Encode, Writer}, native::{Region, TailReference}};
use std::{ffi::c_void, ptr};

#[repr(u32)]
#[allow(dead_code)]
enum PdataStatus { Ready, Incomplete, Multiple, Target, Outside, Reversed, Name }

#[derive(Clone, Copy, Debug)]
pub enum CodeSelection<'a> {
    CodeSections,
    /// The original COFF section number, starting at one.
    Section(usize),
    /// An exact, defined function symbol; aliases do not determine a new function end.
    Function(&'a str),
}
#[repr(u32)]
enum QueryTargetKind { CodeSections, Section, Function }

#[repr(C)]
struct QueryTarget { name: ReadBytes, number: usize, kind: QueryTargetKind }

#[repr(u32)]
#[allow(dead_code)]
enum ReportStatus {
    Ready, Outside, Missing, Ambiguous, Undefined, Typed, Layout, Physical, Primary, Memory, Pdata, Utf8,
}

#[repr(C)]
struct QueryRange { start: usize, end: usize, source: u32 }

#[repr(C)]
struct QueryInput {
    artifact: ReadBytes,
    material: ReadBytes,
    context: *mut c_void,
    decode: unsafe extern "C" fn(*mut c_void, usize, usize, ReadBytes, MaterialSink) -> bool,
}

#[repr(C)]
struct QueryResult {
    source: crate::native::material::SavedSourceError,
    status: ReportStatus,
    layout: MaterialStatus,
    format: ReadError,
    pdata: PdataStatus,
}

unsafe extern "C" {
    #[link_name = "bootstrap.coff_observation::write_coff_report"]
    fn write_report(input: QueryInput, range: QueryRange, target: QueryTarget, sink: MaterialSink) -> QueryResult;
}

impl QueryResult {
    fn result(self, error: Option<Box<dyn std::error::Error>>) -> Result<()> {
        match self.status {
            ReportStatus::Ready => Ok(()),
            ReportStatus::Outside => Err("COFF section number is outside the section table".into()),
            ReportStatus::Missing => Err("COFF function symbol was not found".into()),
            ReportStatus::Ambiguous => Err("COFF function symbol is ambiguous; select its physical section".into()),
            ReportStatus::Undefined => Err("COFF function symbol has no defined section".into()),
            ReportStatus::Typed => Err(error.unwrap()),
            ReportStatus::Layout => self.layout.result(self.source),
            ReportStatus::Physical => self.format.check(),
            ReportStatus::Primary => Err("COFF relocation does not refer to a primary symbol record".into()),
            ReportStatus::Memory => Err("COFF observation working memory allocation failed".into()),
            ReportStatus::Utf8 => Err(unsafe { self.source.utf8_error() }),
            ReportStatus::Pdata => match self.pdata {
                PdataStatus::Ready => Ok(()),
                PdataStatus::Incomplete => Err("COFF x64 .pdata contains an incomplete function record".into()),
                PdataStatus::Multiple => Err("COFF .pdata field has multiple relocations".into()),
                PdataStatus::Target => Err("COFF .pdata target section is outside the section table".into()),
                PdataStatus::Outside => Err("COFF .pdata address is outside its target section".into()),
                PdataStatus::Reversed => Err("COFF .pdata function range is reversed".into()),
                PdataStatus::Name => Err(unsafe { self.source.utf8_error() }),
            },
        }
    }
}

unsafe extern "C" fn append_report(context: *mut c_void, bytes: *const u8, length: usize) {
    unsafe { &mut *context.cast::<Vec<u8>>() }.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
}

impl MaterialSink {
    fn report(output: &mut Vec<u8>) -> Self {
        Self { context: ptr::from_mut(output).cast(), append: append_report }
    }
}

unsafe extern "C" fn decode_instructions(
    context: *mut c_void, section: usize, start: usize, raw: ReadBytes, sink: MaterialSink,
) -> bool {
    let error = unsafe { &mut *context.cast::<Option<Box<dyn std::error::Error>>>() };
    let output = crate::native::ArtifactSink::borrowed(sink.context, sink.append);
    match crate::native::append_instructions(unsafe { raw.borrowed() }, start as u64, output) {
        Ok(()) => true,
        Err(decoded) => {
            *error = Some(format!("COFF section {}: {}", section + 1, crate::native::DecodeError {
                offset: start + decoded.offset, ip: decoded.ip, reason: decoded.reason,
            }).into());
            false
        }
    }
}

/// Inspects original physical COFF records without source, compilation, loading, or execution.
/// A selected symbol identifies its containing section. Only resolved x64 ranges are decoded.
pub fn code_facts(bytes: &[u8], selection: CodeSelection<'_>) -> Result<String> {
    query(bytes, selection, None, None)
}

/// Reads explicitly supplied producer material and verifies it against the physical object.
pub fn code_facts_with_observations(bytes: &[u8], selection: CodeSelection<'_>, material: &[u8]) -> Result<String> {
    query(bytes, selection, Some(material), None)
}

/// Queries all original source records intersecting a section-relative byte range.
pub fn source_facts(bytes: &[u8], selection: CodeSelection<'_>, range: std::ops::Range<usize>, material: Option<&[u8]>) -> Result<String> {
    if range.start > range.end { return Err("COFF source query range is reversed".into()); }
    query(bytes, selection, material, Some(range))
}

fn query(bytes: &[u8], selection: CodeSelection<'_>, material: Option<&[u8]>, range: Option<std::ops::Range<usize>>) -> Result<String> {
    let empty = ReadBytes::new(&[]);
    let target = match selection {
        CodeSelection::CodeSections => QueryTarget { name: empty, number: 0, kind: QueryTargetKind::CodeSections },
        CodeSelection::Section(number) => QueryTarget { name: empty, number, kind: QueryTargetKind::Section },
        CodeSelection::Function(name) => QueryTarget { name: ReadBytes::new(name.as_bytes()), number: 0, kind: QueryTargetKind::Function },
    };
    let mut decode_error: Option<Box<dyn std::error::Error>> = None;
    let mut output = Vec::new();
    let input = QueryInput {
        artifact: ReadBytes::new(bytes),
        material: material.map_or(ReadBytes { bytes: ptr::null(), length: 0 }, ReadBytes::new),
        context: ptr::from_mut(&mut decode_error).cast(),
        decode: decode_instructions,
    };
    let range = range.map_or(QueryRange { start: 0, end: 0, source: 0 },
        |range| QueryRange { start: range.start, end: range.end, source: 1 });
    let result = unsafe { write_report(input, range, target, MaterialSink::report(&mut output)) };
    result.result(decode_error)?;
    Ok(String::from_utf8(output)?)
}

pub(crate) enum Layout {
    /// The original .pdata owns the main end; ABI facts and tails belong to this section.
    Function { tails: Vec<Region>, references: Option<Vec<TailReference>>, sources: crate::native::CodeSources },
    /// Each original handwritten producer owns this entire code section.
    Startup,
    Print(crate::ir::Scalar),
    ImportThunk,
    ResourceFactory,
}
impl Encode for Layout {
    fn encode(&self, w: &mut Writer) {
        match self {
            Self::Function { tails, references, sources } => {
                0u32.encode(w); tails.encode(w); references.encode(w); sources.encode(w);
            }
            Self::Startup => 1u32.encode(w),
            Self::Print(scalar) => { 2u32.encode(w); scalar.encode(w); }
            Self::ImportThunk => 3u32.encode(w),
            Self::ResourceFactory => 4u32.encode(w),
        }
    }
}
#[repr(u32)]
#[allow(dead_code)]
enum MaterialStatus {
    Ready, Unsupported, Truncated, Extra, Count, Identity, MissingLayout,
    MissingMain, AmbiguousMain, Tail, Coverage, Source,
}

impl MaterialStatus {
    fn result(self, source: crate::native::material::SavedSourceError) -> Result<()> {
        Err(match self {
            Self::Ready => return Ok(()),
            Self::Unsupported => "unsupported COFF code observation material".into(),
            Self::Truncated => "模块接口被截断".into(),
            Self::Extra => "模块接口有未消费内容".into(),
            Self::Count => "COFF observation code section count does not match".into(),
            Self::Identity => "COFF observation material does not match the original code section and relocations".into(),
            Self::MissingLayout => "COFF producer code ranges were not retained".into(),
            Self::MissingMain => "COFF generated function material has no matching original .pdata range".into(),
            Self::AmbiguousMain => "COFF original main range is ambiguous".into(),
            Self::Tail => "COFF generated tail is outside or out of order in its section".into(),
            Self::Coverage => "COFF generated ranges do not cover the complete section".into(),
            Self::Source => return unsafe { source.check("COFF observation working memory allocation failed") },
        })
    }
}

fn rows<T>(rows: &[T]) -> ReadBytes {
    ReadBytes { bytes: rows.as_ptr().cast(), length: rows.len() }
}

#[repr(u32)]
enum LayoutKind { Function, Startup, Print, ImportThunk, ResourceFactory, Missing }

#[repr(C)]
struct LayoutView { tails: ReadBytes, kind: LayoutKind }

impl Layout {
    fn view(&self) -> LayoutView {
        let empty = ReadBytes::new(&[]);
        match self {
            Self::Function { tails, .. } => LayoutView { tails: rows(tails), kind: LayoutKind::Function },
            Self::Startup => LayoutView { tails: empty, kind: LayoutKind::Startup },
            Self::Print(_) => LayoutView { tails: empty, kind: LayoutKind::Print },
            Self::ImportThunk => LayoutView { tails: empty, kind: LayoutKind::ImportThunk },
            Self::ResourceFactory => LayoutView { tails: empty, kind: LayoutKind::ResourceFactory },
        }
    }
}

#[repr(C)]
struct MaterialSink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

#[repr(C)]
struct MaterialWriter {
    context: *mut c_void,
    layout: unsafe extern "C" fn(*mut c_void, usize) -> LayoutView,
    encode: unsafe extern "C" fn(*mut c_void, usize),
    output: MaterialSink,
}

unsafe extern "C" {
    #[link_name = "bootstrap.coff_observation::write_coff_observations"]
    fn write_coff_observations(plan: *const c_void, writer: MaterialWriter) -> QueryResult;
}

struct CapturedMaterial<'a> {
    object: &'a Object,
    writer: crate::codec::Writer,
}

impl CapturedMaterial<'_> {
    unsafe extern "C" fn view(context: *mut c_void, index: usize) -> LayoutView {
        let state = unsafe { &*context.cast::<Self>() };
        state.object.sections[index].layout.as_ref().map_or(
            LayoutView { tails: ReadBytes::new(&[]), kind: LayoutKind::Missing }, Layout::view)
    }

    unsafe extern "C" fn encode(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.object.sections[index].layout.as_ref().unwrap().encode(&mut state.writer);
    }

    unsafe extern "C" fn append(context: *mut c_void, bytes: *const u8, length: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.writer.0.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
    }

    fn write(mut self, plan: *const c_void) -> Result<Vec<u8>> {
        let context = ptr::from_mut(&mut self).cast();
        let status = unsafe { write_coff_observations(plan, MaterialWriter {
            context, layout: Self::view, encode: Self::encode, output: MaterialSink { context, append: Self::append },
        }) };
        status.result(None)?;
        Ok(self.writer.0)
    }
}

pub(crate) fn capture(object: &Object) -> Result<Vec<u8>> {
    let layouts = object.sections.iter().filter(|section| section.flags & 0x20 != 0);
    if layouts.clone().any(|section| section.layout.is_none()) {
        return Err("COFF producer code ranges were not retained".into());
    }
    let state = CapturedMaterial { object, writer: crate::codec::Writer::default() };
    if layouts.count() == 0 {
        return state.write(ptr::null());
    }
    with_object_sections(object, std::iter::empty(), 0, |plan| state.write(ptr::from_ref(&plan).cast()))
}
