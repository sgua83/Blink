//! Borrowed physical COFF facts, using the existing B structural reader.
use super::*;
use crate::{codec::{Decode, Encode, variants}, native::{Region, TailReference}};
use std::{ffi::c_void, ptr};

#[repr(C)]
#[derive(Clone, Copy)]
struct SymbolPosition {
    name: ReadBytes,
    section: i64,
    value: u64,
}

#[repr(u32)]
#[allow(dead_code)]
enum PdataStatus { Ready, Incomplete, Multiple, Target, Outside, Reversed, Name }

#[repr(u32)]
#[allow(dead_code)]
enum PdataAddressKind { NoRelocation, RelocationType, SectionRelative, Resolved }

#[repr(u32)]
#[allow(dead_code)]
enum PdataRangeKind { Unresolved, CrossSection, Resolved }

#[repr(C)]
struct PdataAddress {
    name: ReadBytes, section: usize, offset: usize, relocation: usize,
    addend: u32, kind: PdataAddressKind,
}

#[repr(C)]
struct PdataOutput {
    context: *mut c_void,
    name: unsafe extern "C" fn(*mut c_void, ReadBytes) -> bool,
    record: unsafe extern "C" fn(*mut c_void, usize, usize, *const [PdataAddress; 3], PdataRangeKind),
}

unsafe extern "C" {
    #[link_name = "bootstrap.coff_observation::coff_pdata"]
    fn coff_pdata(input: MaterialInput, output: PdataOutput) -> PdataStatus;
    #[link_name = "bootstrap.coff_observation::write_coff_pdata_row"]
    fn write_pdata_row(input: MaterialInput, output: MaterialSink, section: usize, offset: usize,
        addresses: *const [PdataAddress; 3], kind: PdataRangeKind);
}

struct Pdata<'a> {
    input: MaterialInput,
    spans: Vec<Span>,
    records: Option<&'a mut Vec<u8>>,
    error: Option<std::str::Utf8Error>,
}

impl Pdata<'_> {
    unsafe extern "C" fn name(context: *mut c_void, name: ReadBytes) -> bool {
        let state = unsafe { &mut *context.cast::<Self>() };
        if let Err(error) = std::str::from_utf8(unsafe { name.borrowed() }) {
            state.error = Some(error);
            return false;
        }
        true
    }

    unsafe extern "C" fn record(
        context: *mut c_void, section: usize, at: usize, rows: *const [PdataAddress; 3], kind: PdataRangeKind,
    ) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let addresses = unsafe { &*rows };
        if matches!(kind, PdataRangeKind::Resolved) {
            state.spans.push(Span { section: addresses[0].section, start: addresses[0].offset, end: addresses[1].offset,
                pdata_section: section, record_offset: at });
        }
        if let Some(records) = state.records.as_mut() {
            if !records.is_empty() { records.push(b','); }
            unsafe { write_pdata_row(state.input, MaterialSink::report(records), section, at, rows, kind); }
        }
    }
}

fn ranges(
    sections: &[SectionFacts], symbol: impl Fn(usize) -> SymbolPosition, records: Option<&mut Vec<u8>>,
) -> Result<Vec<Span>> {
    let physical = PhysicalSections { sections, spans: &[], symbol };
    let input = physical.input();
    let mut output = Pdata { input, spans: Vec::new(), records, error: None };
    let status = unsafe { coff_pdata(input, PdataOutput {
        context: ptr::from_mut(&mut output).cast(), name: Pdata::name, record: Pdata::record,
    }) };
    match status {
        PdataStatus::Ready => {
            output.spans.sort_by_key(|span| span.section);
            Ok(output.spans)
        }
        PdataStatus::Incomplete => Err("COFF x64 .pdata contains an incomplete function record".into()),
        PdataStatus::Multiple => Err("COFF .pdata field has multiple relocations".into()),
        PdataStatus::Target => Err("COFF .pdata target section is outside the section table".into()),
        PdataStatus::Outside => Err("COFF .pdata address is outside its target section".into()),
        PdataStatus::Reversed => Err("COFF .pdata function range is reversed".into()),
        PdataStatus::Name => Err(output.error.unwrap().into()),
    }
}

#[derive(Clone, Copy, Debug)]
pub enum CodeSelection<'a> {
    CodeSections,
    /// The original COFF section number, starting at one.
    Section(usize),
    /// An exact, defined function symbol; aliases do not determine a new function end.
    Function(&'a str),
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ReadSection {
    name: ReadBytes, bytes: ReadBytes, flags: u64,
    relocations: usize, relocation_count: usize, zero_fill: usize, error: ReadError,
}
unsafe extern "C" {
    #[link_name = "blink.windows.coff::section"]
    fn read_section(input: ReadBytes, headers: ReadBytes, index: usize) -> ReadSection;
}
struct SectionFacts {
    row: ReadSection,
    byte_length: usize,
    relocations: Vec<ReadRelocation>,
}
struct Facts<'a> {
    reader: Reader<'a>,
    table: ReadSymbols,
    symbols: Vec<Option<ReadSymbol>>,
    sections: Vec<SectionFacts>,
}
#[repr(C)]
struct Span {
    section: usize, start: usize, end: usize,
    pdata_section: usize, record_offset: usize,
}
fn section_spans(spans: &[Span], section: usize) -> &[Span] {
    let first = spans.partition_point(|span| span.section < section);
    let end = spans.partition_point(|span| span.section <= section);
    &spans[first..end]
}
impl<'a> Facts<'a> {
    fn read(bytes: &'a [u8]) -> Result<Self> {
        let reader = Reader::new(bytes)?;
        let input = ReadBytes::new(bytes);
        let table = unsafe { read_symbols(input) }; table.error.check()?;
        let mut symbols = vec![None; table.count];
        let mut index = 0;
        while index < table.count {
            let row = unsafe { read_symbol(input, table, index) }; row.error.check()?;
            symbols[index] = Some(row); index = row.next;
        }
        let mut sections = Vec::new();
        for index in 0..reader.headers.len() / 40 {
            let row = unsafe { read_section(input, ReadBytes::new(reader.headers), index) }; row.error.check()?;
            let table = unsafe { read_relocations(input, row.relocations, row.relocation_count, row.flags) }; table.error.check()?;
            let mut relocations = Vec::new();
            for i in 0..table.count {
                let relocation = unsafe { read_relocation(input, table.offset, i) }; relocation.error.check()?;
                if symbols.get(relocation.symbol).and_then(Option::as_ref).is_none() {
                    return Err("COFF relocation does not refer to a primary symbol record".into());
                }
                relocations.push(relocation);
            }
            sections.push(SectionFacts { row, byte_length: row.bytes.length, relocations });
        }
        Ok(Self { reader, table, symbols, sections })
    }
    fn symbol_position(&self, index: usize) -> SymbolPosition {
        let symbol = self.symbols[index].as_ref().unwrap();
        SymbolPosition { name: symbol.name, section: symbol.section, value: symbol.value }
    }
}


#[derive(Clone, Copy)]
#[repr(u32)]
enum QueryTargetKind { CodeSections, Section, Function }

#[derive(Clone, Copy)]
#[repr(C)]
struct QueryTarget { name: ReadBytes, number: usize, kind: QueryTargetKind }

#[derive(Clone, Copy)]
#[repr(u32)]
enum ReportStatus { Ready, Outside, Missing, Ambiguous, Undefined, Typed, Layout }

#[repr(C)]
struct QuerySelection { number: usize, symbol: usize, value: u64, status: ReportStatus }

#[repr(C)]
struct QuerySymbol {
    name: ReadBytes, section: i64, value: u64, storage: u64, function: u64, auxiliary: u64, next: usize,
}

#[repr(C)]
struct QuerySection { relocation_offset: usize, zero_fill: usize }

#[repr(C)]
struct QueryLayout { view: LayoutView, scalar: ReadBytes, references: ReadBytes, has_references: u32 }

#[repr(C)]
struct QueryReference { target: usize, fields: ReadBytes }

#[derive(Clone, Copy)]
#[repr(C)]
struct QueryRange { start: usize, end: usize, source: u32 }

#[repr(C)]
struct QueryInput {
    physical: MaterialInput,
    artifact: ReadBytes,
    headers: ReadBytes,
    strings: ReadBytes,
    records: ReadBytes,
    symbols_offset: usize,
    symbol_count: usize,
    material: u32,
    context: *mut c_void,
    symbol: unsafe extern "C" fn(*const c_void, usize) -> QuerySymbol,
    section: unsafe extern "C" fn(*const c_void, usize) -> QuerySection,
    layout: unsafe extern "C" fn(*const c_void, usize) -> QueryLayout,
    reference: unsafe extern "C" fn(*const TailReference, usize) -> QueryReference,
    name: unsafe extern "C" fn(*mut c_void, ReadBytes) -> bool,
    decode: unsafe extern "C" fn(*mut c_void, usize, usize, ReadBytes, MaterialSink) -> bool,
    origin: unsafe extern "C" fn(*const c_void, usize, QueryRange, u32, MaterialSink),
}

#[repr(C)]
struct QueryResult { status: ReportStatus, layout: MaterialStatus }

unsafe extern "C" {
    #[link_name = "bootstrap.coff_observation::select_coff_report"]
    fn select_report(target: QueryTarget, sections: usize, symbols: usize, context: *const c_void,
        symbol: unsafe extern "C" fn(*const c_void, usize) -> QuerySymbol) -> QuerySelection;
    #[link_name = "bootstrap.coff_observation::write_coff_report"]
    fn write_report(input: QueryInput, range: QueryRange, target: QueryTarget, selected: QuerySelection,
        sink: MaterialSink) -> QueryResult;
}

impl ReportStatus {
    fn result(self, error: Option<Box<dyn std::error::Error>>, layout: MaterialStatus) -> Result<()> {
        match self {
            Self::Ready => Ok(()),
            Self::Outside => Err("COFF section number is outside the section table".into()),
            Self::Missing => Err("COFF function symbol was not found".into()),
            Self::Ambiguous => Err("COFF function symbol is ambiguous; select its physical section".into()),
            Self::Undefined => Err("COFF function symbol has no defined section".into()),
            Self::Typed => Err(error.unwrap()),
            Self::Layout => layout.result(None),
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

    fn bytes(&self, value: &[u8]) {
        unsafe { (self.append)(self.context, value.as_ptr(), value.len()); }
    }
}

struct Report<'a> {
    facts: &'a Facts<'a>,
    material: Option<Material>,
    error: Option<Box<dyn std::error::Error>>,
}

impl Report<'_> {
    fn layout_at(&self, index: usize) -> Option<&Layout<crate::native::SavedSources>> {
        self.material.as_ref().and_then(|material| material.layout(index))
    }

    unsafe extern "C" fn symbol(context: *const c_void, index: usize) -> QuerySymbol {
        let report = unsafe { &*context.cast::<Self>() };
        let ReadSymbol { name, section, value, storage, function, auxiliary, next, .. } =
            report.facts.symbols[index].unwrap();
        QuerySymbol { name, section, value, storage, function, auxiliary, next }
    }

    unsafe extern "C" fn section(context: *const c_void, index: usize) -> QuerySection {
        let report = unsafe { &*context.cast::<Self>() };
        let row = report.facts.sections[index].row;
        QuerySection { relocation_offset: row.relocations, zero_fill: row.zero_fill }
    }

    unsafe extern "C" fn layout(context: *const c_void, index: usize) -> QueryLayout {
        let report = unsafe { &*context.cast::<Self>() };
        let empty = ReadBytes::new(&[]);
        match report.layout_at(index) {
            Some(layout) => {
                let scalar = match layout { Layout::Print(scalar) => ReadBytes::new(scalar.name().as_bytes()), _ => empty };
                let references = match layout {
                    Layout::Function { references, .. } => references.as_deref(),
                    _ => None,
                };
                QueryLayout { view: layout.view(), scalar, references: references.map_or(empty, rows),
                    has_references: u32::from(references.is_some()) }
            }
            None => QueryLayout { view: LayoutView { tails: empty, kind: LayoutKind::Missing },
                scalar: empty, references: empty, has_references: 0 },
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
        let output = crate::native::InstructionSink::borrowed(sink.context, sink.append);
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

    unsafe extern "C" fn origin(context: *const c_void, index: usize, range: QueryRange,
        kind: u32, sink: MaterialSink) {
        let report = unsafe { &*context.cast::<Self>() };
        if let Some(Layout::Function { sources, .. }) = report.layout_at(index) {
            let range = (range.source != 0).then_some(range.start..range.end);
            let value = if kind == 0 { sources.function_abi_json(range.as_ref()) }
                else { sources.operation_ranges_json(range.as_ref()) };
            sink.bytes(value.as_bytes());
        } else {
            sink.bytes(b"null");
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
    let facts = Facts::read(bytes)?;
    let empty = ReadBytes::new(&[]);
    let target = match selection {
        CodeSelection::CodeSections => QueryTarget { name: empty, number: 0, kind: QueryTargetKind::CodeSections },
        CodeSelection::Section(number) => QueryTarget { name: empty, number, kind: QueryTargetKind::Section },
        CodeSelection::Function(name) => QueryTarget { name: ReadBytes::new(name.as_bytes()), number: 0, kind: QueryTargetKind::Function },
    };
    let mut report = Report { facts: &facts, material: None, error: None };
    let selected = unsafe { select_report(target, facts.sections.len(), facts.table.count, ptr::from_ref(&report).cast(), Report::symbol) };
    selected.status.result(None, MaterialStatus::Ready)?;
    let mut records = Vec::new();
    let mut spans = ranges(&facts.sections, |index| facts.symbol_position(index), range.is_none().then_some(&mut records))?;
    report.material = material.map(|bytes| Material::read(&facts, &spans, bytes)).transpose()?;
    if report.material.is_none() {
        spans.sort_by_key(|span| (span.section, span.start, span.end));
    }
    let physical = PhysicalSections { sections: &facts.sections, spans: &spans, symbol: |i| facts.symbol_position(i) };
    let mut output = Vec::new();
    let input = QueryInput {
        physical: physical.input(), artifact: ReadBytes::new(bytes), headers: ReadBytes::new(facts.reader.headers),
        strings: facts.table.strings, records: ReadBytes::new(&records), symbols_offset: facts.table.offset,
        symbol_count: facts.table.count, material: u32::from(report.material.is_some()), context: ptr::from_mut(&mut report).cast(),
        symbol: Report::symbol, section: Report::section, layout: Report::layout, reference: Report::reference,
        name: Report::name, decode: Report::decode, origin: Report::origin,
    };
    let range = range.map_or(QueryRange { start: 0, end: 0, source: 0 },
        |range| QueryRange { start: range.start, end: range.end, source: 1 });
    let result = unsafe { write_report(input, range, target, selected, MaterialSink::report(&mut output)) };
    result.status.result(report.error, result.layout)?;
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
pub(super) struct Material {
    sections: Vec<SectionLayout>,
}
variants!(@<S> Layout<S> { 0=>Function{tails,references,sources}, 1=>Startup, 2=>Print(scalar), 3=>ImportThunk, 4=>ResourceFactory });
impl Material {
    fn read(facts: &Facts<'_>, spans: &[Span], bytes: &[u8]) -> Result<Self> {
        let physical = PhysicalSections { sections: &facts.sections, spans, symbol: |i| facts.symbol_position(i) };
        let mut state = LoadedMaterial { sections: Vec::new(), error: None };
        let status = unsafe { read_coff_observations(ReadBytes::new(bytes), physical.input(), MaterialReader {
            context: ptr::from_mut(&mut state).cast(), decode: LoadedMaterial::decode,
            row: LoadedMaterial::row, verify: LoadedMaterial::verify,
        }) };
        status.result(state.error)?;
        Ok(Self { sections: state.sections })
    }
    pub(super) fn layout(&self, index: usize) -> Option<&Layout<crate::native::SavedSources>> {
        // Reading material verified this order against the original physical code sections.
        self.sections.binary_search_by_key(&(index + 1), |section| section.section)
            .ok().map(|position| &self.sections[position].layout)
    }
}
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

#[repr(C)]
struct MaterialSection {
    name: ReadBytes,
    bytes: ReadBytes,
    length: usize,
    flags: u64,
    relocations: ReadBytes,
    spans: ReadBytes,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct MaterialInput {
    context: *const c_void,
    count: usize,
    section: unsafe extern "C" fn(*const c_void, usize) -> MaterialSection,
    symbol: unsafe extern "C" fn(*const c_void, usize) -> SymbolPosition,
}

struct PhysicalSections<'a, S> {
    sections: &'a [SectionFacts],
    spans: &'a [Span],
    symbol: S,
}

impl<S: Fn(usize) -> SymbolPosition> PhysicalSections<'_, S> {
    fn input(&self) -> MaterialInput {
        MaterialInput { context: ptr::from_ref(self).cast(), count: self.sections.len(),
            section: Self::section, symbol: Self::symbol }
    }

    unsafe extern "C" fn section(context: *const c_void, index: usize) -> MaterialSection {
        let state = unsafe { &*context.cast::<Self>() };
        let section = &state.sections[index];
        MaterialSection { name: section.row.name, bytes: section.row.bytes, length: section.byte_length, flags: section.row.flags,
            relocations: rows(&section.relocations), spans: rows(section_spans(state.spans, index)) }
    }

    unsafe extern "C" fn symbol(context: *const c_void, index: usize) -> SymbolPosition {
        let state = unsafe { &*context.cast::<Self>() };
        (state.symbol)(index)
    }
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
    fn write_coff_observations(input: MaterialInput, writer: MaterialWriter) -> MaterialStatus;
    #[link_name = "bootstrap.coff_observation::read_coff_observations"]
    fn read_coff_observations(bytes: ReadBytes, input: MaterialInput, reader: MaterialReader) -> MaterialStatus;
}

struct LoadedMaterial {
    sections: Vec<SectionLayout>,
    error: Option<Box<dyn std::error::Error>>,
}

impl LoadedMaterial {
    unsafe extern "C" fn decode(context: *mut c_void, section: usize, identity: *const [u8; 32],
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

    fn write(mut self, input: MaterialInput) -> Result<Vec<u8>> {
        let context = ptr::from_mut(&mut self).cast();
        let status = unsafe { write_coff_observations(input, MaterialWriter {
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
        return state.write(PhysicalSections { sections: &[], spans: &[], symbol: |_| unreachable!() }.input());
    }
    with_object_sections(object, std::iter::empty(), 0, |plan| {
        let mut zero_sections = Vec::new();
        let sections = planned_sections(object, &plan, &mut zero_sections);
        let mut generated_names = Vec::new();
        let symbols = planned_symbols(&plan, &sections, &mut generated_names);
        let symbol = |index: usize| symbols[index].unwrap();
        let spans = ranges(&sections, symbol, None)?;
        state.write(PhysicalSections { sections: &sections, spans: &spans, symbol }.input())
    })
}

// Only the physical COFF fields consumed by material and unwind range queries
// are projected. Ordinary names and payloads stay with the binding and Object.
fn planned_symbols(
    plan: &CoffOutput<'_>, sections: &[SectionFacts], generated: &mut Vec<Vec<u8>>,
) -> Vec<Option<SymbolPosition>> {
    let mut used = vec![false; plan.layout.symbol_count];
    for relocation in sections.iter().flat_map(|section| &section.relocations) {
        used[relocation.symbol] = true;
    }
    let mut symbols = Vec::with_capacity(plan.layout.symbol_count);
    let rows = unsafe { std::slice::from_raw_parts(plan.input.symbols, plan.input.symbol_count) };
    for symbol in rows {
        let next = symbols.len() + 1 + symbol.auxiliary as usize;
        if used[symbols.len()] {
            let name = if symbol.generated == 0 {
                ReadBytes { bytes: symbol.name, length: symbol.name_length }
            } else {
                let mut name = vec![0; symbol.name_length];
                unsafe { write_generated_name(&plan.binding, symbol.generated, symbol.source, name.as_mut_ptr()); }
                let view = ReadBytes::new(&name);
                generated.push(name);
                view
            };
            symbols.push(Some(SymbolPosition { name, section: symbol.section as i64, value: symbol.value }));
        }
        symbols.resize(next, None);
    }
    symbols
}

fn planned_sections(object: &Object, plan: &CoffOutput<'_>, zero_sections: &mut Vec<Vec<u8>>) -> Vec<SectionFacts> {
    let physical = unsafe { std::slice::from_raw_parts(plan.input.sections, plan.input.section_count) };
    physical.iter().zip(&object.sections).enumerate().map(|(index, (physical, source))| {
        let name = ReadBytes { bytes: physical.name, length: physical.name_length };
        let consumed = physical.flags & 0x20 != 0 || unsafe { name.borrowed() } == b".pdata";
        let byte_length = if physical.offset == 0 { 0 } else { physical.byte_length };
        let bytes = match &source.bytes {
            SectionData::Initialized(bytes) => ReadBytes::new(bytes.as_ref()),
            SectionData::ZeroFill(_) if consumed && byte_length != 0 => {
                let bytes = vec![0; byte_length];
                let view = ReadBytes::new(&bytes);
                zero_sections.push(bytes);
                view
            }
            SectionData::ZeroFill(_) => ReadBytes::new(&[]),
        };
        let relocations = if consumed {
            source.relocations.iter().enumerate().map(|(at, row)| ReadRelocation {
                offset: row.offset, kind: u64::from(row.kind),
                symbol: unsafe { relocation_symbol(&plan.binding, index, at) }, error: ReadError::None,
            }).collect()
        } else { Vec::new() };
        let row = ReadSection {
            name, bytes, flags: physical.flags,
            relocations: physical.relocation_offset, relocation_count: physical.relocation_count,
            zero_fill: if physical.offset == 0 { physical.byte_length } else { 0 },
            error: ReadError::None,
        };
        SectionFacts { row, byte_length, relocations }
    }).collect()
}
