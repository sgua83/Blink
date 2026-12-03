//! Queries borrow the original emitted image; execution ABI bytes carry no observation ranges.
use super::{CodeSources, ContinuationCode, DecodeError, NativeCode, NativeSymbol, ProgramImage, RangeResult, RegionKind, Relocation, StageCode};
use super::disassemble::{array, bits, bytes, object, text};
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[path = "image_json.rs"]
mod image_json;
#[path = "relocation_view.rs"]
mod relocation_view;

fn region(code: &[u8], kind: &str, start: usize, end: usize, ip: u64, instructions: bool) -> Result<Vec<(&'static str, String)>> {
    let raw = &code[start..end];
    let decoded = if instructions {
        super::instructions_json(raw, ip.wrapping_add(start as u64)).map_err(|error| DecodeError {
            offset: start + error.offset, ip: error.ip, reason: error.reason,
        })?
    } else { "null".into() };
    Ok(vec![("kind", text(kind)), ("offset_bytes", start.to_string()),
        ("length_bytes", raw.len().to_string()), ("bytes", bytes(raw)), ("instructions", decoded)])
}
pub(crate) mod material;
pub use material::SavedSources;
impl CodeSources {
    pub(crate) fn function_abi_json(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        match self {
            Self::Emitted { function_abi: abi, .. } => abi.as_ref().map_or_else(|| "null".into(), |abi| material::abi::emitted_json(abi, selected)),
            Self::Restored(saved) => saved.function_abi_json(selected),
            Self::Unavailable => "null".into(),
        }
    }
    pub(crate) fn operation_ranges_json(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        match self {
            Self::Emitted { operation_ranges, .. } => operation_ranges.as_ref().map_or_else(|| "null".into(), |ranges| array(ranges.iter().filter(|range| selected.is_none_or(|selected|
                range.start.max(selected.start) < range.end.min(selected.end))).map(|range| object(&[
                ("start_byte", range.start.to_string()), ("end_byte", range.end.to_string()),
                ("byte_length", (range.end - range.start).to_string()),
                ("includes_nested_operations", range.includes_nested_operations.to_string()), ("origin", range.origin.ir_json()),
            ])))),
            Self::Restored(saved) => saved.operation_ranges_json(selected),
            Self::Unavailable => "null".into(),
        }
    }
}
fn source_json(code: &NativeCode, range: &std::ops::Range<usize>) -> String {
    let regions = code.tail_regions.as_ref().map_or_else(|| "null".into(), |tails| {
        let mut start = 0;
        let parts = std::iter::once(("main_function", code.function_end)).chain(tails.iter().map(|part| {
            (match part.kind { RegionKind::StackProbe => "stack_probe", RegionKind::Alignment => "alignment", RegionKind::Literal => "literal" }, part.end)
        }));
        array(parts.filter_map(|(kind, end)| {
            let begin = start; start = end;
            (begin.max(range.start) < end.min(range.end)).then(|| object(&[("kind", text(kind)),
                ("start_byte", begin.to_string()), ("end_byte", end.to_string()), ("byte_length", (end - begin).to_string())]))
        }))
    });
    object(&[("kind", text("native_source_ranges")), ("address_basis", text("image_relative")),
        ("range_unit", text("byte")), ("range_kind", text("half_open")),
        ("start_byte", range.start.to_string()), ("end_byte", range.end.to_string()),
        ("byte_length", code.bytes.len().to_string()), ("function_end", code.function_end.to_string()),
        ("regions", regions), ("function_abi", code.sources.function_abi_json(Some(range))),
        ("operation_ranges", code.sources.operation_ranges_json(Some(range)))])
}
impl NativeCode {
    /// Borrows original source records for a byte range relative to this code image.
    pub fn source_json(&self, range: std::ops::Range<usize>) -> Result<String> {
        if range.start > range.end { return Err("CPU source query range is reversed".into()); }
        Ok(source_json(self, &range))
    }
    /// Queries this actual compiler result. `ip` is the caller's address for byte zero.
    /// Execution-only deserialization does not retain these observation facts.
    pub fn code_json(&self, ip: u64) -> Result<String> {
        image_json::encode(self, ip)
    }
}
impl StageCode {
    /// Each nested code image uses its own byte-zero origin, not a shared loaded address.
    pub fn code_json(&self) -> Result<String> {
        self.facts_json(&|code| code.code_json(0))
    }
    fn facts_json(&self, observe: &impl Fn(&NativeCode) -> Result<String>) -> Result<String> {
        Ok(match self {
            Self::Element { main, continuation, result } => {
                let continuation = match continuation {
                    None => "null".into(),
                    Some(ContinuationCode::ReductionTail(code)) => single("reduction_tail", code, observe)?,
                    Some(ContinuationCode::ScanAdd(code)) => single("scan_add", code, observe)?,
                    Some(ContinuationCode::CompactScatter(code)) => single("compact_scatter", code, observe)?,
                    Some(ContinuationCode::SegmentedFinish(code)) => single("segmented_finish", code, observe)?,
                    Some(ContinuationCode::Scan { prefix, apply, source, target }) => object(&[
                        ("kind", text("scan")), ("source", source.to_string()), ("target", target.to_string()),
                        ("prefix", observe(prefix)?), ("apply", observe(apply)?),
                    ]),
                };
                let result = match result {
                    RangeResult::None => object(&[("kind", text("none"))]),
                    RangeResult::Values(words) => object(&[("kind", text("values")), ("words", words.to_string())]),
                };
                object(&[("kind", text("element")), ("main", observe(main)?),
                    ("continuation", continuation), ("result", result)])
            }
            Self::Sort(code) => object(&[("kind", text("sort")), ("source", code.source.to_string()),
                ("target", code.target.to_string()),
                ("initialize", array(code.initialize.iter().map(observe).collect::<Result<Vec<_>>>()?)),
                ("histogram", observe(&code.histogram)?), ("scatter", observe(&code.scatter)?),
                ("gather", observe(&code.gather)?)]),
        })
    }
}
fn single(kind: &str, code: &NativeCode, observe: &impl Fn(&NativeCode) -> Result<String>) -> Result<String> {
    Ok(object(&[("kind", text(kind)), ("code", observe(code)?)]))
}
impl super::ModuleCode {
    /// Borrows the selected sections. Addresses remain section-relative until actual loading.
    pub fn code_json(&self) -> Result<String> {
        let address = |section: &super::ModuleSection, at: usize| -> Result<(Option<(usize, usize)>, String)> {
            let addend = u32::from_le_bytes(section.bytes[at..at + 4].try_into()?);
            let mut references = section.relocations.iter().enumerate().filter(|(_, row)| row.offset == at);
            let relocation = references.next();
            if references.next().is_some() { return Err("COFF module .pdata field has multiple relocations".into()); }
            let (position, status) = match relocation {
                None => (None, "no_relocation"),
                Some((_, row)) if row.kind != 3 => (None, "relocation_type_not_supported"),
                Some((_, row)) => match &row.target {
                    super::ModuleTarget::Import(_) => (None, "target_not_section_relative"),
                    super::ModuleTarget::Section { section, value } => {
                        let target = self.sections.get(*section).ok_or("COFF module .pdata target section is outside the section table")?;
                        let offset = value.wrapping_add(addend) as usize;
                        if offset > target.bytes.len() { return Err("COFF module .pdata address is outside its target section".into()); }
                        (Some((*section, offset)), "resolved")
                    }
                },
            };
            Ok((position, object(&[("addend", addend.to_string()), ("status", text(status)),
                ("relocation_index", relocation.map_or_else(|| "null".into(), |(index, _)| index.to_string())),
                ("position", position.map_or_else(|| "null".into(), |(section, offset)| object(&[
                    ("section_index", section.to_string()), ("offset_bytes", offset.to_string()),
                ])))])))
        };
        let mut spans = Vec::new(); let mut records = Vec::new();
        for (index, section) in self.sections.iter().enumerate() {
            if section.name != ".pdata" { continue; }
            if section.bytes.len() % 12 != 0 { return Err("COFF module x64 .pdata contains an incomplete function record".into()); }
            for at in (0..section.bytes.len()).step_by(12) {
                let (begin, begin_json) = address(section, at)?;
                let (end, end_json) = address(section, at + 4)?;
                let (_, unwind_json) = address(section, at + 8)?;
                let status = match (begin, end) {
                    (Some((a, _)), Some((b, _))) if a != b => "cross_section_range",
                    (Some((section, start)), Some((_, end))) => {
                        if start > end { return Err("COFF module .pdata function range is reversed".into()); }
                        spans.push((section, start, end, records.len())); "resolved"
                    }
                    _ => "unresolved",
                };
                records.push(object(&[("section_index", index.to_string()), ("offset_bytes", at.to_string()),
                    ("record_bytes", bytes(&section.bytes[at..at + 12])), ("status", text(status)),
                    ("begin", begin_json), ("end", end_json), ("unwind", unwind_json)]));
            }
        }
        Ok(object(&[("address_basis", text("section_relative")), ("function_tables", array(records)),
            ("sections", array(self.sections.iter().enumerate().map(|(index, section)| -> Result<String> {
                let mut code = spans.iter().filter(|(at, _, _, _)| *at == index).collect::<Vec<_>>();
                code.sort_by_key(|(_, start, end, _)| (*start, *end));
                let mut regions = Vec::new(); let mut end = 0;
                for &&(_, start, stop, record) in &code {
                    if start > end { regions.push(object(&region(&section.bytes, "unclassified", end, start, 0, false)?)); }
                    let mut fields = region(&section.bytes, "runtime_function", start, stop, 0, true)
                        .map_err(|error| format!("COFF module section {index}: {error}"))?;
                    fields.push(("function_table_index", record.to_string()));
                    regions.push(object(&fields)); end = end.max(stop);
                }
                if end < section.bytes.len() { regions.push(object(&region(&section.bytes, "unclassified", end, section.bytes.len(), 0, false)?)); }
                Ok(object(&[("section_index", index.to_string()), ("name", text(&section.name)),
                    ("flags", section.flags.to_string()), ("byte_length", section.bytes.len().to_string()), ("bytes", bytes(&section.bytes)),
                    ("regions", array(regions)),
                    ("relocations", array(section.relocations.iter().map(|relocation| object(&[
                        ("offset_bytes", relocation.offset.to_string()), ("type", relocation.kind.to_string()),
                        ("target", match &relocation.target {
                            super::ModuleTarget::Section { section, value } => object(&[
                                ("kind", text("section")), ("section_index", section.to_string()), ("offset_bytes", value.to_string()),
                            ]),
                            super::ModuleTarget::Import(name) => object(&[
                                ("kind", text("import")), ("library", text(&name.library)), ("symbol", text(&name.symbol)),
                            ]),
                        }),
                    ]))))]))
            }).collect::<Result<Vec<_>>>()?)),
            ("symbols", array(self.symbols.iter().map(|(name, (section, offset))| object(&[
                ("name", text(name)), ("section_index", section.to_string()), ("offset_bytes", offset.to_string()),
            ]))))]))
    }
}
impl<P> ProgramImage<P> {
    /// Observes the original root and resource images without recompiling or loading executable memory.
    pub fn code_json(&self) -> Result<String> { self.facts_json(None) }
    /// Retains original stage, function and resource contexts for CPU source-range queries.
    pub fn source_json(&self, range: std::ops::Range<usize>) -> Result<String> {
        if range.start > range.end { return Err("CPU source query range is reversed".into()); }
        self.facts_json(Some(&range))
    }
    pub(crate) fn facts_json(&self, selected: Option<&std::ops::Range<usize>>) -> Result<String> {
        use crate::ir::ProgramInterface;
        let observe = |code: &NativeCode| match selected {
            Some(range) => Ok(source_json(code, range)), None => code.code_json(0),
        };
        let module = match (&self.module_code, selected) {
            (None, _) => "null".into(),
            (Some(_), Some(_)) => object(&[("address_basis", text("section_relative")), ("status", text("not_collected"))]),
            (Some(module), None) => module.code_json()?,
        };
        let mut fields = vec![("kind", text(if selected.is_some() { "native_program_source_ranges" } else { "native_program_image" })),
            ("program", text(self.program().name())), ("address_basis", text("each_image_relative")),
            ("stages", array(self.stages().iter().map(|stage| stage.facts_json(&observe)).collect::<Result<Vec<_>>>()?)),
            ("functions", array(self.functions().iter().map(|(name, code)| {
                Ok(object(&[("name", text(name)), ("code", observe(code)?)]))
            }).collect::<Result<Vec<_>>>()?)), ("module_code", module),
            ("resource_images", array(self.resources.iter().flat_map(|module| &module.images).enumerate().map(|(index, image)| {
                let (target, code) = match image {
                    crate::resource::Image::Cpu(image) => ("cpu", image.facts_json(selected)?),
                    crate::resource::Image::Gpu(_) if selected.is_some() => ("gpu", object(&[("status", text("not_supported"))])),
                    crate::resource::Image::Gpu(image) => ("gpu", image.code_json()?),
                };
                Ok(object(&[("index", index.to_string()), ("target", text(target)), ("code", code)]))
            }).collect::<Result<Vec<_>>>()?))];
        if let Some(range) = selected {
            fields.push(("source_range", object(&[("start_byte", range.start.to_string()), ("end_byte", range.end.to_string()),
                ("range_unit", text("byte")), ("range_kind", text("half_open"))])));
        }
        Ok(object(&fields))
    }
}
