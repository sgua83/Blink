//! CPU代码映像由编译器与执行器共用；x64发射只属于compiler角色。
mod image;
pub use image::*;
mod module;
pub use module::*;
#[cfg(feature="compiler")]
mod codegen;
#[cfg(feature="compiler")]
pub use codegen::*;
#[cfg(feature="compiler")]
pub(crate) use codegen::{emit_application,emit_function,emit_task_entry,program};

#[cfg(feature = "compiler")]
#[path = "native/instruction_json.rs"]
mod instruction_json;
#[cfg(feature = "compiler")]
pub use instruction_json::{DecodeError, instructions_json};
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use crate::json::ArtifactSink;
#[cfg(feature = "compiler")]
pub(crate) use instruction_json::emit as append_instructions;
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use report::{ImageStage, NativeCodeSource, NativeCodeView, NativeEncoding};

#[cfg(feature = "compiler")]
#[path = "native/facts/material.rs"]
pub(crate) mod material;
#[cfg(feature = "compiler")]
pub use material::SavedSources;

// The native writer consumes these views synchronously, while their image stays borrowed.
#[cfg(feature = "compiler")]
mod report {
    use super::*;
    use crate::{TemplateProgram, ir::ProgramInterface, resource};
    use std::{collections::btree_map, ffi::c_void, ops::Range, ptr};
    use instruction_json::{Sink, emit};
    use image::BorrowedBytes as Bytes;

    type Addr = *const c_void;
    type Context = *mut c_void;
    type Error = Box<dyn std::error::Error>;
    pub(super) type Result<T> = std::result::Result<T, Error>;
    fn addr<T>(value: &T) -> Addr { ptr::from_ref(value).cast() }
    fn text(value: &str) -> Bytes { Bytes::new(value.as_bytes()) }
    fn report(build: impl FnOnce(Sink) -> Result<()>) -> Result<String> {
        let mut output = String::new();
        build(Sink::string(&mut output))?;
        Ok(output)
    }

    use material::ObservationRange as ImageRange;
    impl ImageRange {
        fn checked(range: Range<usize>) -> Result<Self> {
            if range.start > range.end { return Err("CPU source query range is reversed".into()); }
            Ok(Self { start: range.start, end: range.end, selected: 1 })
        }
    }
    #[repr(C)]
    struct Regions { total: usize, main: usize, tails: Bytes, retained: u32 }
    #[repr(C)]
    pub struct ImageStage { kind: u32, continuation: u32, values: u32, words: usize, source: usize, target: usize,
        first: Addr, second: Addr, third: Addr, initialize: Bytes, stride: usize }
    #[repr(C)]
    struct ImageEmit { context: Context, leaf: unsafe extern "C" fn(Context, u32, Addr, ImageRange, Sink) -> u32 }
    #[repr(C)]
    struct Program { name: Bytes, stages: usize, functions: usize, resources: usize, module: Addr }
    #[repr(C)]
    struct Part { item: Addr, name: Bytes, kind: u32 }
    #[repr(C)]
    struct Section { name: Bytes, bytes: Bytes, section: Addr, flags: u32, relocations: usize }
    #[repr(C)]
    struct Relocation { offset: usize, section: usize, value: u32, kind: u32, imported: u32, library: Bytes, symbol: Bytes }
    #[repr(C)]
    struct Symbol { name: Bytes, section: usize, value: u32, present: u32 }
    #[repr(C)]
    struct ModuleHost {
        context: Context,
        section: unsafe extern "C" fn(Context, usize) -> Section,
        relocation: unsafe extern "C" fn(Addr, usize) -> Relocation,
        symbol: unsafe extern "C" fn(Context) -> Symbol,
        decode: unsafe extern "C" fn(Context, usize, usize, usize, Sink) -> u32,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.artifact_encoding::write_native_source_report"]
        fn write_source(view: Regions, range: ImageRange, sink: Sink, source: Addr,
            origin: unsafe extern "C" fn(Addr, Sink, ImageRange, u32));
        #[link_name = "bootstrap.artifact_encoding::write_native_stage_report"]
        fn write_stage(view: ImageStage, range: ImageRange, sink: Sink, emit: ImageEmit) -> u32;
        #[link_name = "bootstrap.artifact_encoding::write_native_program_report"]
        fn write_program(view: Program, range: ImageRange, sink: Sink, image: Addr,
            part: unsafe extern "C" fn(Addr, u32, usize) -> Part, emit: ImageEmit) -> u32;
        #[link_name = "bootstrap.artifact_encoding::write_module_image_report"]
        fn write_module(sections: usize, sink: Sink, host: ModuleHost) -> u32;
    }

    #[repr(C)]
    pub struct NativeCodeView {
        bytes: Bytes,
        unwind: Bytes,
        tails: Bytes,
        relocations: Bytes,
        function_end: usize,
        stack_bytes: u64,
        calls: usize,
        references: usize,
        has_references: u32,
        retained: u32,
        owner: Addr,
    }

    #[repr(C)]
    struct Offset { value: usize, present: u32 }

    #[repr(C)]
    struct Reference { target: usize, fields: Bytes }

    #[repr(C)]
    pub struct NativeCodeSource {
        context: Context,
        call_site: unsafe extern "C" fn(Addr, usize) -> Offset,
        relocation: unsafe extern "C" fn(Addr, usize) -> RelocationRow,
        reference_at: unsafe extern "C" fn(Addr, usize) -> Reference,
        decode: unsafe extern "C" fn(Context, Addr, Sink, usize, usize, u64) -> u32,
        origin: unsafe extern "C" fn(Addr, Sink, u32),
    }

    impl NativeCodeSource {
        #[doc(hidden)]
        pub fn new(context: *mut Option<Error>) -> Self {
            Self { context: context.cast(), call_site, relocation, reference_at, decode, origin }
        }
    }

    #[repr(u32)]
    pub enum NativeEncoding { Ready, DecodeFailed, InvalidRegion, MissingRegions }

    impl NativeEncoding {
        #[doc(hidden)]
        pub fn result(self, error: Option<Error>) -> Result<()> {
            match self {
                Self::Ready => Ok(()),
                Self::DecodeFailed => Err(error.unwrap_or_else(|| "native image instruction decode did not complete".into())),
                Self::InvalidRegion => Err("native image observation range exceeds emitted bytes".into()),
                Self::MissingRegions => Err("native image observation ranges were not retained".into()),
            }
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.artifact_encoding::write_native_code"]
        fn write_code(code: NativeCodeView, source: NativeCodeSource, ip: u64, sink: Sink) -> NativeEncoding;
    }

    unsafe extern "C" fn relocation(rows: Addr, index: usize) -> RelocationRow {
        unsafe { super::Relocation::encoded(rows.cast(), index) }
    }

    unsafe extern "C" fn call_site(code: Addr, index: usize) -> Offset {
        let value = unsafe { &*code.cast::<NativeCode>() }.calls[index];
        Offset { value: value.unwrap_or_default(), present: u32::from(value.is_some()) }
    }

    unsafe extern "C" fn reference_at(code: Addr, index: usize) -> Reference {
        let reference = &unsafe { &*code.cast::<NativeCode>() }.tail_references.as_deref().unwrap()[index];
        Reference { target: reference.target, fields: Bytes::new(&reference.rel32_fields) }
    }

    unsafe extern "C" fn decode(error: Context, code: Addr, sink: Sink, start: usize, end: usize, ip: u64) -> u32 {
        match emit(&unsafe { &*code.cast::<NativeCode>() }.bytes[start..end], ip.wrapping_add(start as u64), sink) {
            Ok(()) => 1,
            Err(decoded) => {
                unsafe { *error.cast::<Option<Error>>() = Some(DecodeError { offset: start + decoded.offset, ip: decoded.ip, reason: decoded.reason }.into()); }
                0
            }
        }
    }

    unsafe extern "C" fn origin(code: Addr, sink: Sink, kind: u32) {
        unsafe { &*code.cast::<NativeCode>() }.sources.write_origin(ImageRange::default(), u32::from(kind == 0), sink);
    }

    impl NativeCode {
        /// # Safety
        /// The original emitted code stays borrowed until the artifact writer returns.
        #[doc(hidden)]
        pub unsafe extern "C" fn artifact_view(owner: Addr) -> NativeCodeView {
            let code = unsafe { &*owner.cast::<Self>() };
            NativeCodeView {
                bytes: Bytes::new(&code.bytes), unwind: Bytes::new(&code.unwind),
                tails: Bytes::new(code.tail_regions.as_deref().unwrap_or(&[])),
                relocations: Bytes::new(&code.relocations), function_end: code.function_end,
                stack_bytes: u64::from(code.stack_bytes), calls: code.calls.len(),
                references: code.tail_references.as_ref().map_or(0, Vec::len),
                has_references: code.tail_references.is_some().into(),
                retained: code.tail_regions.is_some().into(), owner,
            }
        }
    }

    impl NativeCode {
        /// Borrows original source records for a range relative to byte zero of this code image.
        pub fn source_json(&self, range: Range<usize>) -> Result<String> {
            let range = ImageRange::checked(range)?;
            report(|sink| self.report_into(range, 0, sink))
        }

        /// Observes emitted code using the caller's address for byte zero.
        pub fn code_json(&self, ip: u64) -> Result<String> {
            report(|sink| self.code_json_into(ip, sink))
        }

        #[doc(hidden)]
        pub fn code_json_into(&self, ip: u64, sink: Sink) -> Result<()> {
            let mut error = None;
            let source = NativeCodeSource::new(ptr::from_mut(&mut error));
            unsafe { write_code(Self::artifact_view(addr(self)), source, ip, sink) }.result(error)
        }

        fn report_into(&self, range: ImageRange, ip: u64, sink: Sink) -> Result<()> {
            if range.selected == 0 { return self.code_json_into(ip, sink); }
            unsafe extern "C" fn origin(source: Addr, sink: Sink, range: ImageRange, kind: u32) {
                let source = unsafe { &*source.cast::<CodeSources>() };
                source.write_origin(range, kind, sink);
            }
            let view = Regions { total: self.bytes.len(), main: self.function_end,
                tails: Bytes::new(self.tail_regions.as_deref().unwrap_or(&[])),
                retained: self.tail_regions.is_some().into() };
            unsafe { write_source(view, range, sink, addr(&self.sources), origin) };
            Ok(())
        }
    }

    fn emit_image(sink: Sink, build: impl FnOnce(Sink, ImageEmit) -> u32) -> Result<()> {
        unsafe extern "C" fn leaf(output: Context, kind: u32, item: Addr, range: ImageRange, sink: Sink) -> u32 {
            let result = unsafe {
                match kind {
                    0 => (&*item.cast::<NativeCode>()).report_into(range, 0, sink),
                    1 => (&*item.cast::<StageCode>()).report_into(range, sink),
                    2 => (&*item.cast::<ModuleCode>()).report_into(sink),
                    3 => (&*item.cast::<ProgramImage<TemplateProgram>>()).report_into(range, sink),
                    4 => (&*item.cast::<crate::spirv::ProgramImage<TemplateProgram>>())
                        .code_json().map(|value| sink.append(&value)).map_err(Into::into),
                    _ => unreachable!(),
                }
            };
            match result {
                Ok(()) => 1,
                Err(error) => { unsafe { *output.cast::<Option<Error>>() = Some(error) }; 0 }
            }
        }
        let mut error: Option<Error> = None;
        let host = ImageEmit { context: ptr::from_mut(&mut error).cast(), leaf };
        if build(sink, host) != 0 { Ok(()) } else { Err(error.unwrap()) }
    }

    impl StageCode {
        /// Each leaf is observed at its own byte-zero origin.
        pub fn code_json(&self) -> Result<String> { report(|sink| self.report_into(ImageRange::default(), sink)) }

        fn report_into(&self, range: ImageRange, sink: Sink) -> Result<()> {
            emit_image(sink, |sink, host| unsafe { write_stage(self.image_stage(), range, sink, host) })
        }

        #[doc(hidden)]
        pub fn image_stage(&self) -> ImageStage {
            match self {
                Self::Element { main, continuation, result } => {
                    let (tag, second, third, source, target) = match continuation {
                        None => (0, ptr::null(), ptr::null(), 0, 0),
                        Some(ContinuationCode::ReductionTail(code)) => (1, addr(code), ptr::null(), 0, 0),
                        Some(ContinuationCode::ScanAdd(code)) => (2, addr(code), ptr::null(), 0, 0),
                        Some(ContinuationCode::CompactScatter(code)) => (3, addr(code), ptr::null(), 0, 0),
                        Some(ContinuationCode::SegmentedFinish(code)) => (4, addr(code), ptr::null(), 0, 0),
                        Some(ContinuationCode::Scan { prefix, apply, source, target }) =>
                            (5, addr(prefix), addr(apply), *source, *target),
                    };
                    ImageStage { kind: 0, continuation: tag, values: matches!(result, RangeResult::Values(_)).into(),
                        words: result.words(), source, target, first: addr(main), second, third, initialize: Bytes::new::<NativeCode>(&[]), stride: 0 }
                }
                Self::Sort(code) => ImageStage { kind: 1, continuation: 0, values: 0, words: 0, source: code.source,
                    target: code.target, first: addr(&code.histogram), second: addr(&code.scatter), third: addr(&code.gather),
                    initialize: Bytes::new(&code.initialize), stride: std::mem::size_of::<NativeCode>() },
            }
        }
    }

    impl<P> ProgramImage<P> {
        /// Observes the current compiler output and its resource images.
        pub fn code_json(&self) -> Result<String> { self.facts_json(None) }
        pub fn source_json(&self, range: Range<usize>) -> Result<String> {
            let range = ImageRange::checked(range)?;
            report(|sink| self.report_into(range, sink))
        }
        pub(crate) fn facts_json(&self, selected: Option<&Range<usize>>) -> Result<String> {
            let range = selected.map_or(Ok(ImageRange::default()), |range| ImageRange::checked(range.clone()))?;
            report(|sink| self.report_into(range, sink))
        }
        fn report_into(&self, range: ImageRange, sink: Sink) -> Result<()> {
            unsafe extern "C" fn part<P>(image: Addr, kind: u32, index: usize) -> Part {
                let image = unsafe { &*image.cast::<ProgramImage<P>>() };
                let (item, name, kind) = match kind {
                    0 => (addr(&image.stages()[index]), "", 1),
                    1 => { let (name, code) = &image.functions()[index]; (addr(code), name.as_str(), 0) },
                    2 => match &image.resources.as_ref().unwrap().images[index] {
                        resource::Image::Cpu(code) => (addr(code), "", 3),
                        resource::Image::Gpu(code) => (addr(code), "", 4),
                    },
                    _ => unreachable!(),
                };
                Part { item, name: text(name), kind }
            }
            let view = Program { name: text(self.program().name()), stages: self.stages().len(),
                functions: self.functions().len(), resources: self.resources.as_ref().map_or(0, |module| module.images.len()),
                module: self.module_code.as_ref().map_or(ptr::null(), addr) };
            emit_image(sink, |sink, host| unsafe { write_program(view, range, sink, addr(self), part::<P>, host) })
        }
    }

    struct ModuleReport<'a> {
        image: &'a ModuleCode, symbols: btree_map::Iter<'a, String, (usize, u32)>, error: Option<String>,
    }
    impl ModuleReport<'_> {
        unsafe extern "C" fn section(context: Context, at: usize) -> Section {
            let section = &unsafe { &*context.cast::<Self>() }.image.sections[at];
            Section { name: text(&section.name), bytes: Bytes::new(&section.bytes), section: addr(section),
                flags: section.flags, relocations: section.relocations.len() }
        }
        unsafe extern "C" fn relocation(section: Addr, at: usize) -> Relocation {
            let row = &unsafe { &*section.cast::<ModuleSection>() }.relocations[at];
            let (section, value, imported, library, symbol) = match &row.target {
                ModuleTarget::Section { section, value } => (*section, *value, 0, "", ""),
                ModuleTarget::Import(name) => (0, 0, 1, name.library.as_str(), name.symbol.as_str()),
            };
            Relocation { offset: row.offset, section, value, kind: row.kind.into(), imported,
                library: text(library), symbol: text(symbol) }
        }
        unsafe extern "C" fn symbol(context: Context) -> Symbol {
            match unsafe { &mut *context.cast::<Self>() }.symbols.next() {
                Some((name, &(section, value))) => Symbol { name: text(name), section, value, present: 1 },
                None => Symbol { name: text(""), section: 0, value: 0, present: 0 },
            }
        }
        unsafe extern "C" fn decode(context: Context, index: usize, start: usize, end: usize, sink: Sink) -> u32 {
            let input = unsafe { &mut *context.cast::<Self>() };
            match emit(&input.image.sections[index].bytes[start..end], start as u64, sink) {
                Ok(()) => 1,
                Err(mut error) => {
                    error.offset += start;
                    input.error = Some(format!("COFF module section {index}: {error}"));
                    0
                }
            }
        }
    }

    impl ModuleCode {
        /// Observes selected COFF sections, with addresses relative to each section.
        pub fn code_json(&self) -> Result<String> { report(|sink| self.report_into(sink)) }

        fn report_into(&self, sink: Sink) -> Result<()> {
            let mut input = ModuleReport { image: self, symbols: self.symbols.iter(), error: None };
            let host = ModuleHost { context: ptr::from_mut(&mut input).cast(), section: ModuleReport::section,
                relocation: ModuleReport::relocation, symbol: ModuleReport::symbol, decode: ModuleReport::decode };
            let message = match unsafe { write_module(self.sections.len(), sink, host) } {
                0 => return Ok(()),
                1 => return Err(input.error.unwrap().into()),
                2 => "COFF module x64 .pdata contains an incomplete function record",
                3 => "COFF module .pdata field has multiple relocations",
                4 => "COFF module .pdata target section is outside the section table",
                5 => "COFF module .pdata address is outside its target section",
                6 => "COFF module .pdata function range is reversed",
                7 => "COFF module report range storage allocation failed",
                _ => unreachable!(),
            };
            Err(message.into())
        }
    }
}
