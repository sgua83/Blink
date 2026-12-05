//! Borrowed physical COFF facts, using the existing B structural reader.
use super::*;
use crate::{codec::{Decode, Encode, variants}, native::{Region, TailReference}};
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
enum ReportStatus {
    Ready, Outside, Missing, Ambiguous, Undefined, Typed, Layout, Physical, Primary, Memory, Pdata,
}

#[repr(C)]
struct QueryLayout { view: LayoutView, scalar: ReadBytes, references: ReadBytes, sources: crate::native::material::SavedSourceView, has_references: u32 }

#[repr(C)]
struct QueryReference { target: usize, fields: ReadBytes }

#[repr(C)]
struct QueryRange { start: usize, end: usize, source: u32 }

#[repr(C)]
struct QueryInput {
    artifact: ReadBytes,
    material: ReadBytes,
    context: *mut c_void,
    reader: MaterialReader,
    layout: unsafe extern "C" fn(*const c_void, usize) -> QueryLayout,
    reference: unsafe extern "C" fn(*const TailReference, usize) -> QueryReference,
    name: unsafe extern "C" fn(*mut c_void, ReadBytes) -> bool,
    decode: unsafe extern "C" fn(*mut c_void, usize, usize, ReadBytes, MaterialSink) -> bool,
}

#[repr(C)]
struct QueryResult {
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
            ReportStatus::Layout => self.layout.result(error),
            ReportStatus::Physical => self.format.check(),
            ReportStatus::Primary => Err("COFF relocation does not refer to a primary symbol record".into()),
            ReportStatus::Memory => Err("COFF observation working memory allocation failed".into()),
            ReportStatus::Pdata => match self.pdata {
                PdataStatus::Ready => Ok(()),
                PdataStatus::Incomplete => Err("COFF x64 .pdata contains an incomplete function record".into()),
                PdataStatus::Multiple => Err("COFF .pdata field has multiple relocations".into()),
                PdataStatus::Target => Err("COFF .pdata target section is outside the section table".into()),
                PdataStatus::Outside => Err("COFF .pdata address is outside its target section".into()),
                PdataStatus::Reversed => Err("COFF .pdata function range is reversed".into()),
                PdataStatus::Name => Err(error.unwrap()),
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

struct Report {
    sections: Vec<SectionLayout>,
    error: Option<Box<dyn std::error::Error>>,
}

impl Report {
    fn layout_at(&self, index: usize) -> Option<&Layout<crate::native::SavedSources>> {
        self.sections.binary_search_by_key(&(index + 1), |section| section.section)
            .ok().map(|position| &self.sections[position].layout)
    }

    unsafe extern "C" fn layout(context: *const c_void, index: usize) -> QueryLayout {
        let report = unsafe { &*context.cast::<Self>() };
        let empty = ReadBytes::new(&[]);
        match report.layout_at(index) {
            Some(layout) => {
                let scalar = match layout { Layout::Print(scalar) => ReadBytes::new(scalar.name().as_bytes()), _ => empty };
                let (references, sources) = match layout {
                    Layout::Function { references, sources, .. } => (references.as_deref(), sources.view()),
                    _ => (None, crate::native::material::SavedSourceView::empty()),
                };
                QueryLayout { view: layout.view(), scalar, references: references.map_or(empty, rows), sources,
                    has_references: u32::from(references.is_some()) }
            }
            None => QueryLayout { view: LayoutView { tails: empty, kind: LayoutKind::Missing },
                scalar: empty, references: empty, sources: crate::native::material::SavedSourceView::empty(), has_references: 0 },
        }
    }

    unsafe extern "C" fn reference(references: *const TailReference, at: usize) -> QueryReference {
        let row = unsafe { &*references.add(at) };
        QueryReference { target: row.target, fields: rows(&row.rel32_fields) }
    }

    unsafe extern "C" fn name(context: *mut c_void, value: ReadBytes) -> bool {
        let report = unsafe { &mut *context.cast::<Self>() };
        if let Err(error) = std::str::from_utf8(unsafe { value.borrowed() }) {
            report.error = Some(error.into());
            return false;
        }
        true
    }

    unsafe extern "C" fn decode(context: *mut c_void, section: usize, start: usize, raw: ReadBytes,
        sink: MaterialSink) -> bool {
        let report = unsafe { &mut *context.cast::<Self>() };
        let output = crate::native::ArtifactSink::borrowed(sink.context, sink.append);
        match crate::native::append_instructions(unsafe { raw.borrowed() }, start as u64, output) {
            Ok(()) => true,
            Err(error) => {
                report.error = Some(format!("COFF section {}: {}", section + 1, crate::native::DecodeError {
                    offset: start + error.offset, ip: error.ip, reason: error.reason,
                }).into());
                false
            }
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
    let mut report = Report { sections: Vec::new(), error: None };
    let context = ptr::from_mut(&mut report).cast();
    let mut output = Vec::new();
    let input = QueryInput {
        artifact: ReadBytes::new(bytes),
        material: material.map_or(ReadBytes { bytes: ptr::null(), length: 0 }, ReadBytes::new),
        context,
        reader: MaterialReader { context, decode: Report::decode_layout, row: Report::row, verify: Report::verify },
        layout: Report::layout, reference: Report::reference, name: Report::name, decode: Report::decode,
    };
    let range = range.map_or(QueryRange { start: 0, end: 0, source: 0 },
        |range| QueryRange { start: range.start, end: range.end, source: 1 });
    let result = unsafe { write_report(input, range, target, MaterialSink::report(&mut output)) };
    result.result(report.error)?;
    Ok(String::from_utf8(output)?)
}

pub(crate) enum Layout<S = crate::native::CodeSources> {
    /// The original .pdata owns the main end; ABI facts and tails belong to this section.
    Function { tails: Vec<Region>, references: Option<Vec<TailReference>>, sources: S },
    /// Each original handwritten producer owns this entire code section.
    Startup,
    Print(crate::ir::Scalar),
    ImportThunk,
    ResourceFactory,
}
struct SectionLayout {
    section: usize,
    identity: [u8; 32],
    layout: Layout<crate::native::SavedSources>,
}
variants!(@<S> Layout<S> { 0=>Function{tails,references,sources}, 1=>Startup, 2=>Print(scalar), 3=>ImportThunk, 4=>ResourceFactory });
#[repr(u32)]
#[allow(dead_code)]
enum MaterialStatus {
    Ready, Unsupported, Truncated, Extra, Count, Identity, MissingLayout,
    MissingMain, AmbiguousMain, Tail, Coverage, Typed,
}

impl MaterialStatus {
    fn result(self, typed: Option<Box<dyn std::error::Error>>) -> Result<()> {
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
            Self::Typed => typed.unwrap(),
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

impl<S> Layout<S> {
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

#[repr(C)]
struct SavedLayout { section: usize, identity: *const u8, layout: LayoutView }

#[repr(C)]
struct MaterialReader {
    context: *mut c_void,
    decode: unsafe extern "C" fn(*mut c_void, usize, *const [u8; 32], ReadBytes, &mut usize) -> bool,
    row: unsafe extern "C" fn(*const c_void, usize) -> SavedLayout,
    verify: unsafe extern "C" fn(*mut c_void, usize, usize, ReadBytes) -> bool,
}

unsafe extern "C" {
    #[link_name = "bootstrap.coff_observation::write_coff_observations"]
    fn write_coff_observations(plan: *const c_void, writer: MaterialWriter) -> QueryResult;
}

impl Report {
    unsafe extern "C" fn decode_layout(context: *mut c_void, section: usize, identity: *const [u8; 32],
        input: ReadBytes, position: &mut usize) -> bool {
        let state = unsafe { &mut *context.cast::<Self>() };
        let bytes = unsafe { input.borrowed() };
        let mut source = crate::codec::Reader::new(&bytes[*position..]);
        let result = Layout::decode(&mut source)
            .and_then(|layout| source.with_native_input(|_, used| Ok((layout, *used))));
        match result {
            Ok((layout, used)) => {
                state.sections.push(SectionLayout { section, identity: unsafe { *identity }, layout });
                *position += used;
                true
            }
            Err(error) => { state.error = Some(error); false }
        }
    }

    unsafe extern "C" fn row(context: *const c_void, index: usize) -> SavedLayout {
        let state = unsafe { &*context.cast::<Self>() };
        let row = &state.sections[index];
        SavedLayout { section: row.section, identity: row.identity.as_ptr(), layout: row.layout.view() }
    }

    unsafe extern "C" fn verify(context: *mut c_void, index: usize, end: usize, bytes: ReadBytes) -> bool {
        let state = unsafe { &mut *context.cast::<Self>() };
        if let Layout::Function { sources, references, .. } = &state.sections[index].layout {
            let checked = sources.validate(end).and_then(|()| {
                if let Some(references) = references {
                    crate::native::material::references(unsafe { bytes.borrowed() }, references)?;
                }
                Ok(())
            });
            if let Err(error) = checked { state.error = Some(error); return false; }
        }
        true
    }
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

mod stack_report {
    use super::{BindingBytes, BindingDefinition, BindingRelocation, Definition, Section, SectionData, borrow_relocation};
    use crate::{ir::dataflow::Span, json::ArtifactSink, linker::{CombineIssue, CombineSource}, object::stack::{Call, Frame}};
    use std::ffi::c_void;

    #[repr(C)]
    struct Position { section: u64, start: u32, present: u32 }

    #[repr(C)]
    struct FrameInfo { name: BindingBytes, position: Position, calls: u64, local: u32 }

    #[repr(C)]
    struct CallInfo {
        name: BindingBytes, dll: BindingBytes, section: u64, start: u32,
        kind: u32, target: u32, relocation: usize,
    }

    #[repr(C)]
    struct StackSource { frames: Span, symbols: Span, sections: Span }

    #[repr(C)]
    struct Report {
        name: BindingBytes, budget: u64, reserve: u64, has_budget: u32, has_reserve: u32,
        runtime: u32, runtime_library: BindingBytes,
    }

    #[repr(C)]
    struct Host {
        frame: unsafe extern "C" fn(*const Frame) -> FrameInfo,
        call: unsafe extern "C" fn(*const Frame, usize) -> CallInfo,
        symbol: unsafe extern "C" fn(*const Definition) -> BindingDefinition,
        section: unsafe extern "C" fn(*const c_void) -> Span,
        relocation: unsafe extern "C" fn(*const c_void, usize) -> BindingRelocation,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.stack_report::report"]
        fn write_report(source: StackSource, report: Report, sink: ArtifactSink, host: Host);
        #[link_name = "bootstrap.stack_report::combined_report"]
        fn write_combined_report(source: CombineSource, report: Report, sink: ArtifactSink, host: Host) -> CombineIssue;
    }

    unsafe extern "C" fn frame(value: *const Frame) -> FrameInfo {
        let frame = unsafe { &*value };
        let position = frame.coff.map_or(Position { section: 0, start: 0, present: 0 },
            |(section, start)| Position { section: section as u64, start, present: 1 });
        FrameInfo { name: BindingBytes::new(frame.name.as_bytes()), position, calls: frame.calls.len() as u64, local: frame.local }
    }

    unsafe extern "C" fn call(frame: *const Frame, index: usize) -> CallInfo {
        let (kind, relocation, name) = match &unsafe { &*frame }.calls[index] {
            Call::Reference { relocation, tail } => (u32::from(*tail), *relocation, ""),
            Call::Indirect => (2, 0, ""),
            Call::Unreported(reason) => (3, 0, reason.as_str()),
        };
        CallInfo { name: BindingBytes::new(name.as_bytes()), dll: BindingBytes::new(&[]),
            section: 0, start: 0, kind, target: 0, relocation }
    }

    unsafe extern "C" fn symbol(value: *const Definition) -> BindingDefinition {
        unsafe { &*value }.into()
    }

    unsafe extern "C" fn section<Bytes>(value: *const c_void) -> Span {
        Span::slice(&unsafe { &*value.cast::<Section<SectionData<Bytes>>>() }.relocations)
    }

    fn host<Bytes>() -> Host {
        Host { frame, call, symbol, section: section::<Bytes>, relocation: borrow_relocation }
    }

    fn request(name: &str, budget: Option<u64>, reserve: Option<u64>, runtime: bool, runtime_library: &str) -> Report {
        Report { name: BindingBytes::new(name.as_bytes()), budget: budget.unwrap_or(0), reserve: reserve.unwrap_or(0),
            has_budget: budget.is_some().into(), has_reserve: reserve.is_some().into(),
            runtime: runtime.into(), runtime_library: BindingBytes::new(runtime_library.as_bytes()) }
    }

    pub(crate) fn report<Bytes>(
        name: &str, frames: &[Frame], symbols: Span, sections: &[Section<SectionData<Bytes>>],
        budget: Option<u64>, reserve: Option<u64>, runtime: bool, runtime_library: &str,
    ) -> String {
        let source = StackSource { frames: Span::slice(frames), symbols, sections: Span::slice(sections) };
        let mut output = String::new();
        unsafe { write_report(source, request(name, budget, reserve, runtime, runtime_library), ArtifactSink::string(&mut output), host::<Bytes>()); }
        output
    }

    pub(crate) fn report_combined(source: CombineSource, name: &str, budget: Option<u64>, reserve: Option<u64>,
        runtime: bool) -> crate::linker::Result<String> {
        let mut output = String::new();
        unsafe { write_combined_report(source, request(name, budget, reserve, runtime, ""),
            ArtifactSink::string(&mut output), host::<usize>()) }.result()?;
        Ok(output)
    }
}
pub(crate) use stack_report::{report, report_combined};
