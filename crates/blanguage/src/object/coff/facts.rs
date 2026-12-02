//! Borrowed physical COFF facts, using the existing B structural reader.
use super::*;
use crate::{build::hash, codec::{Decode, Encode, variants}, native::{Region, RegionKind, TailReference}};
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
}

struct Pdata<'a, F> {
    sections: &'a [SectionFacts],
    spans: Vec<Span>,
    record: F,
    error: Option<std::str::Utf8Error>,
}

impl<'a, F: FnMut(usize, usize, &[AddressFacts<'a>; 3], &'static str)> Pdata<'a, F> {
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
        let rows = unsafe { &*rows };
        let status = match kind {
            PdataRangeKind::Resolved => {
                state.spans.push(Span { section: rows[0].section, start: rows[0].offset, end: rows[1].offset,
                    pdata_section: section, record_offset: at });
                "resolved"
            }
            PdataRangeKind::Unresolved => "unresolved",
            PdataRangeKind::CrossSection => "cross_section_range",
        };
        let addresses = std::array::from_fn(|i| {
            let row = &rows[i];
            let (resolved, status) = match row.kind {
                PdataAddressKind::NoRelocation => (None, "no_relocation"),
                PdataAddressKind::RelocationType => (None, "relocation_type_not_supported"),
                PdataAddressKind::SectionRelative => (None, "symbol_not_section_relative"),
                PdataAddressKind::Resolved => (Some((row.section, row.offset)), "resolved"),
            };
            let relocation = state.sections[section].relocations.get(row.relocation);
            let symbol_name = if relocation.is_some() { unsafe { std::str::from_utf8_unchecked(row.name.borrowed()) } }
                else { "" };
            AddressFacts { resolved, addend: row.addend, relocation, symbol_name, status }
        });
        (state.record)(section, at, &addresses, status);
    }
}

fn ranges<'a, F: FnMut(usize, usize, &[AddressFacts<'a>; 3], &'static str)>(
    sections: &'a [SectionFacts], symbol: impl Fn(usize) -> SymbolPosition, record: F,
) -> Result<Vec<Span>> {
    let input = PhysicalSections { sections, spans: &[], symbol };
    let mut output = Pdata { sections, spans: Vec::new(), record, error: None };
    let status = unsafe { coff_pdata(input.input(), PdataOutput {
        context: ptr::from_mut(&mut output).cast(), name: Pdata::<F>::name, record: Pdata::<F>::record,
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
impl SectionFacts {
    fn selected(&self, index: usize, only: Option<usize>) -> bool {
        only.map_or(self.row.flags & 0x20 != 0, |section| index == section)
    }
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
struct AddressFacts<'a> {
    resolved: Option<(usize, usize)>,
    addend: u32,
    relocation: Option<&'a ReadRelocation>,
    symbol_name: &'a str,
    status: &'static str,
}
impl AddressFacts<'_> {
    fn json(&self, facts: &Facts<'_>) -> String {
        object(&[("addend", self.addend.to_string()), ("status", text(self.status)),
            ("relocation", self.relocation.map(|row| facts.relocation_named(row, self.symbol_name)).unwrap_or_else(|| "null".into())),
            ("position", self.resolved.map(|(s, o)| position(s, o)).unwrap_or_else(|| "null".into()))])
    }
}
fn text(value: &str) -> String {
    let mut out = String::new(); crate::json::string(&mut out, value); out
}
fn hex(value: &[u8]) -> String {
    let mut out = String::new();
    crate::json::bytes(&mut out, value);
    out
}
fn array(values: impl IntoIterator<Item = String>) -> String {
    format!("[{}]", values.into_iter().collect::<Vec<_>>().join(","))
}
fn object(values: &[(&str, String)]) -> String {
    format!("{{{}}}", values.iter().map(|(key, value)| format!("{}:{value}", text(key))).collect::<Vec<_>>().join(","))
}
fn position(section: usize, offset: usize) -> String {
    object(&[("section_number", (section + 1).to_string()), ("offset_bytes", offset.to_string())])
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
    fn symbol(&self, index: usize, row: &ReadSymbol) -> Result<String> {
        let begin = self.table.offset + index * 18;
        let end = self.table.offset + row.next * 18;
        let raw = self.reader.bytes.get(begin..end).ok_or("COFF symbol records are truncated")?;
        Ok(object(&[("symbol_index", index.to_string()), ("file_offset_bytes", begin.to_string()), ("name", text(&read_text(row.name)?)),
            ("name_bytes", hex(unsafe { row.name.borrowed() })), ("section_number", row.section.to_string()),
            ("value", row.value.to_string()), ("storage_class", row.storage.to_string()),
            ("function", (row.function != 0).to_string()), ("record_bytes", hex(&raw[..18])),
            ("auxiliary_count", row.auxiliary.to_string()), ("auxiliary_bytes", hex(&raw[18..]))]))
    }
    fn relocation(&self, row: &ReadRelocation) -> Result<String> {
        let symbol = self.symbols[row.symbol].as_ref().unwrap();
        Ok(self.relocation_named(row, &read_text(symbol.name)?))
    }
    fn relocation_named(&self, row: &ReadRelocation, name: &str) -> String {
        let symbol = self.symbols[row.symbol].as_ref().unwrap();
        object(&[("offset_bytes", row.offset.to_string()), ("type", row.kind.to_string()),
            ("symbol_index", row.symbol.to_string()), ("symbol_name", text(name)),
            ("symbol_section_number", symbol.section.to_string()), ("symbol_value", symbol.value.to_string())])
    }
    fn ranges(&self, record: impl FnMut(usize, usize, &[AddressFacts<'_>; 3], &'static str)) -> Result<Vec<Span>> {
        ranges(&self.sections, |index| self.symbol_position(index), record)
    }
    fn symbol_position(&self, index: usize) -> SymbolPosition {
        let symbol = self.symbols[index].as_ref().unwrap();
        SymbolPosition { name: symbol.name, section: symbol.section, value: symbol.value }
    }
    fn selected(&self, selection: CodeSelection<'_>) -> Result<(Option<usize>, String)> {
        Ok(match selection {
            CodeSelection::CodeSections => (None, object(&[("kind", text("code_sections"))])),
            CodeSelection::Section(number) => {
                let index = number.checked_sub(1).filter(|&i| i < self.sections.len()).ok_or("COFF section number is outside the section table")?;
                (Some(index), object(&[("kind", text("section")), ("section_number", number.to_string())]))
            }
            CodeSelection::Function(name) => {
                let mut found = self.symbols.iter().enumerate().filter_map(|(i, row)| row.as_ref().map(|r| (i, r)))
                    .filter(|(_, row)| row.function != 0 && unsafe { row.name.borrowed() } == name.as_bytes());
                let (index, row) = found.next().ok_or("COFF function symbol was not found")?;
                if found.next().is_some() { return Err("COFF function symbol is ambiguous; select its physical section".into()); }
                let section = usize::try_from(row.section).ok().and_then(|s| s.checked_sub(1)).filter(|&s| s < self.sections.len())
                    .ok_or("COFF function symbol has no defined section")?;
                (Some(section), object(&[("kind", text("function")), ("name", text(name)),
                    ("symbol_index", index.to_string()), ("section_number", (section + 1).to_string()), ("value", row.value.to_string())]))
            }
        })
    }
    fn section_json(&self, index: usize, selected: bool, spans: &[Span], material: Option<&Material>) -> Result<String> {
        let section = &self.sections[index]; let row = section.row;
        let mut values = vec![("section_number", (index + 1).to_string()), ("name", text(&read_text(row.name)?)),
            ("header_file_offset_bytes", (20 + index * 40).to_string()),
            ("data_file_offset_bytes", (row.bytes.bytes as usize - self.reader.bytes.as_ptr() as usize).to_string()),
            ("relocation_table_file_offset_bytes", row.relocations.to_string()),
            ("header_bytes", hex(&self.reader.headers[index * 40..(index + 1) * 40])),
            ("characteristics", row.flags.to_string()), ("byte_length", row.bytes.length.to_string()),
            ("relocation_count", section.relocations.len().to_string()), ("selected", selected.to_string())];
        if row.zero_fill != 0 {
            values.push(("zero_fill_bytes", row.zero_fill.to_string()));
        }
        if selected {
            let bytes = unsafe { row.bytes.borrowed() };
            let layout = material.and_then(|material| material.layout(index));
            let regions = if let Some(layout) = layout {
                let (_, ranges) = layout.regions(bytes.len(), section_spans(spans, index))?;
                ranges.map(|(kind, start, end)| {
                    let instructions = if matches!(kind, "literal" | "alignment") { "null".into() }
                    else {
                        crate::native::instructions_json(&bytes[start..end], start as u64).map_err(|error| {
                            format!("COFF section {}: {}", index + 1, crate::native::DecodeError {
                                offset: start + error.offset, ip: error.ip, reason: error.reason,
                            })
                        })?
                    };
                    Ok(object(&[("kind", text(kind)), ("offset_bytes", start.to_string()),
                        ("length_bytes", (end - start).to_string()), ("bytes", hex(&bytes[start..end])), ("instructions", instructions)]))
                }).collect::<Result<Vec<_>>>()?
            } else {
            let mut regions = Vec::new(); let mut code = section_spans(spans, index).iter().collect::<Vec<_>>();
            code.sort_by_key(|s| (s.start, s.end));
            let mut end = 0;
            for span in code {
                if span.start > end { regions.push(raw_region(bytes, end, span.start)); }
                let raw = &bytes[span.start..span.end];
                let instructions = crate::native::instructions_json(raw, span.start as u64).map_err(|error| {
                    format!("COFF section {}: {}", index + 1, crate::native::DecodeError {
                        offset: span.start + error.offset, ip: error.ip, reason: error.reason,
                    })
                })?;
                regions.push(object(&[("kind", text("runtime_function")), ("offset_bytes", span.start.to_string()),
                    ("length_bytes", raw.len().to_string()), ("bytes", hex(raw)), ("instructions", instructions),
                    ("pdata_section_number", (span.pdata_section + 1).to_string()), ("pdata_record_offset_bytes", span.record_offset.to_string())]));
                end = end.max(span.end);
            }
            if end < bytes.len() { regions.push(raw_region(bytes, end, bytes.len())); }
            regions
            };
            values.extend([("bytes", hex(bytes)), ("regions", array(regions)),
                ("relocations", array(section.relocations.iter().map(|r| self.relocation(r)).collect::<Result<Vec<_>>>()?)),
                ("generation", layout.map_or_else(|| "null".into(), |layout| layout.generation())),
                ("function_abi", layout.map_or_else(|| "null".into(), |layout| layout.function_abi(None))),
                ("operation_ranges", layout.map_or_else(|| "null".into(), |layout| layout.operation_ranges(None))),
                ("tail_references", layout.and_then(|layout| layout.references()).map_or_else(|| "null".into(), |references|
                    array(references.iter().map(|reference| object(&[
                        ("target_offset_bytes", reference.target.to_string()),
                        ("rel32_field_offsets_bytes", array(reference.rel32_fields.iter().map(usize::to_string))),
                    ])))))]);
        }
        Ok(object(&values))
    }
}
fn raw_region(bytes: &[u8], start: usize, end: usize) -> String {
    object(&[("kind", text("unclassified")), ("offset_bytes", start.to_string()),
        ("length_bytes", (end - start).to_string()), ("bytes", hex(&bytes[start..end])), ("instructions", "null".into())])
}
/// Inspects original physical COFF records without source, compilation, loading, or execution.
/// Only resolved x64 `.pdata` ranges are decoded; other bytes remain explicitly unclassified.
/// A selected symbol identifies its containing section, not an inferred function end.
pub fn code_facts(bytes: &[u8], selection: CodeSelection<'_>) -> Result<String> {
    query(bytes, selection, None)
}
/// Reads explicitly supplied producer material. A mismatch is an error, not a partial query.
pub fn code_facts_with_observations(bytes: &[u8], selection: CodeSelection<'_>, material: &[u8]) -> Result<String> {
    query(bytes, selection, Some(material))
}
fn query(bytes: &[u8], selection: CodeSelection<'_>, material: Option<&[u8]>) -> Result<String> {
    let facts = Facts::read(bytes)?;
    let (selected, selection_json) = facts.selected(selection)?;
    let mut records = Vec::new();
    let spans = facts.ranges(|index, at, addresses, status| {
        let bytes = unsafe { facts.sections[index].row.bytes.borrowed() };
        records.push(object(&[("section_number", (index + 1).to_string()), ("offset_bytes", at.to_string()),
            ("record_bytes", hex(&bytes[at..at + 12])), ("status", text(status)),
            ("begin", addresses[0].json(&facts)), ("end", addresses[1].json(&facts)), ("unwind", addresses[2].json(&facts))]));
    })?;
    let tables = array(records);
    let material = material.map(|bytes| Material::read(&facts, &spans, bytes)).transpose()?;
    let mut values = vec![("kind", text("coff_code")),
        ("artifact_sha256", hex(&hash::digest(bytes))), ("bitness", "64".into()), ("address_basis", text("section_relative")),
        ("header_bytes", hex(&bytes[..20])), ("symbol_table_file_offset_bytes", facts.table.offset.to_string()),
        ("string_table_file_offset_bytes", (facts.table.strings.bytes as usize - bytes.as_ptr() as usize).to_string()),
        ("string_table_bytes", hex(unsafe { facts.table.strings.borrowed() })),
        ("selection", selection_json), ("symbol_record_count", facts.table.count.to_string()),
        ("symbols", array(facts.symbols.iter().enumerate().filter_map(|(i, s)| s.as_ref().map(|s| facts.symbol(i, s))).collect::<Result<Vec<_>>>()?)),
        ("function_tables", tables),
        ("sections", array(facts.sections.iter().enumerate().map(|(i, section)| facts.section_json(i, section.selected(i, selected), &spans, material.as_ref())).collect::<Result<Vec<_>>>()?))];
    if material.is_some() { values.push(("code_observations", text("matched"))); }
    Ok(object(&values))
}

/// Queries all original source records intersecting a section-relative byte range.
/// Context and original ranges are retained; absent material is not an empty capture.
pub fn source_facts(bytes: &[u8], selection: CodeSelection<'_>, range: std::ops::Range<usize>, material: Option<&[u8]>) -> Result<String> {
    if range.start > range.end { return Err("COFF source query range is reversed".into()); }
    let facts = Facts::read(bytes)?;
    let (selected, selection_json) = facts.selected(selection)?;
    let spans = facts.ranges(|_, _, _, _| {})?;
    let material = material.map(|bytes| Material::read(&facts, &spans, bytes)).transpose()?;
    let sections = facts.sections.iter().enumerate()
        .filter(|(index, section)| section.selected(*index, selected))
        .map(|(index, section)| {
            let row = section.row;
            let layout = material.as_ref().and_then(|material| material.layout(index));
            let regions = layout.map(|layout| -> Result<String> {
                let (_, regions) = layout.regions(row.bytes.length, section_spans(&spans, index))?;
                Ok(array(regions
                    .filter(|(_, start, end)| (*start).max(range.start) < (*end).min(range.end))
                    .map(|(kind, start, end)| object(&[("kind", text(kind)),
                        ("start_byte", start.to_string()), ("end_byte", end.to_string()),
                        ("byte_length", (end - start).to_string())]))))
            }).transpose()?.unwrap_or_else(|| "null".into());
            Ok(object(&[("section_number", (index + 1).to_string()), ("name", text(&read_text(row.name)?)),
                ("byte_length", row.bytes.length.to_string()), ("regions", regions),
                ("generation", layout.map_or_else(|| "null".into(), |layout| layout.generation())),
                ("function_abi", layout.map_or_else(|| "null".into(), |layout| layout.function_abi(Some(&range)))),
                ("operation_ranges", layout.map_or_else(|| "null".into(), |layout| layout.operation_ranges(Some(&range))))]))
        }).collect::<Result<Vec<_>>>()?;
    Ok(object(&[("kind", text("coff_source_ranges")), ("artifact_sha256", hex(&hash::digest(bytes))),
        ("address_basis", text("section_relative")),
        ("range_unit", text("byte")), ("range_kind", text("half_open")),
        ("start_byte", range.start.to_string()), ("end_byte", range.end.to_string()),
        ("selection", selection_json), ("sections", array(sections))]))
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
impl<S> Layout<S> {
    pub(super) fn regions(&self, length: usize, spans: &[Span])
        -> Result<(usize, impl Iterator<Item = (&'static str, usize, usize)> + '_)>
    {
        let result = unsafe { coff_layout_ranges(self.view(), length, rows(spans)) };
        result.status.result(None)?;
        let end = result.main_end;
        let (kind, tails) = match self {
            Self::Function { tails, .. } => ("runtime_function", tails.as_slice()),
            _ => ("generated_code", &[][..]),
        };
        let regions = std::iter::once((kind, 0, end)).chain(tails.iter().scan(end, |start, tail| {
            let kind = match tail.kind { RegionKind::StackProbe => "stack_probe", RegionKind::Alignment => "alignment", RegionKind::Literal => "literal" };
            let region = (kind, *start, tail.end);
            *start = tail.end;
            Some(region)
        }));
        Ok((end, regions))
    }
    pub(super) fn references(&self) -> Option<&[TailReference]> {
        match self {
            Self::Function { references, .. } => references.as_deref(),
            Self::Startup | Self::Print(_) | Self::ImportThunk | Self::ResourceFactory => None,
        }
    }
    pub(super) fn generation(&self) -> String {
        match self {
            Self::Function { .. } => "null".into(),
            Self::Startup => object(&[("reason", text("application_startup"))]),
            Self::Print(scalar) => object(&[("reason", text("scalar_output")), ("scalar", text(scalar.name()))]),
            Self::ImportThunk => object(&[("reason", text("import_thunk"))]),
            Self::ResourceFactory => object(&[("reason", text("resource_factory"))]),
        }
    }
}
impl Layout<crate::native::SavedSources> {
    pub(super) fn operation_ranges(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        match self {
            Self::Function { sources, .. } => sources.operation_ranges_json(selected),
            Self::Startup | Self::Print(_) | Self::ImportThunk | Self::ResourceFactory => "null".into(),
        }
    }
    pub(super) fn function_abi(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        match self {
            Self::Function { sources, .. } => sources.function_abi_json(selected),
            Self::Startup | Self::Print(_) | Self::ImportThunk | Self::ResourceFactory => "null".into(),
        }
    }
}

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

#[repr(C)]
struct LayoutRanges { main_end: usize, status: MaterialStatus }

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
    #[link_name = "bootstrap.coff_observation::coff_layout_ranges"]
    fn coff_layout_ranges(layout: LayoutView, length: usize, spans: ReadBytes) -> LayoutRanges;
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
    let state = CapturedMaterial { object, writer: crate::codec::Writer(Vec::new()) };
    if layouts.count() == 0 {
        return state.write(PhysicalSections { sections: &[], spans: &[], symbol: |_| unreachable!() }.input());
    }
    with_object_sections(object, std::iter::empty(), 0, |plan| {
        let mut zero_sections = Vec::new();
        let sections = planned_sections(object, &plan, &mut zero_sections);
        let mut generated_names = Vec::new();
        let symbols = planned_symbols(&plan, &sections, &mut generated_names);
        let symbol = |index: usize| symbols[index].unwrap();
        let spans = ranges(&sections, symbol, |_, _, _, _| {})?;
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
