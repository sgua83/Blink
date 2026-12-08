//! CPU代码映像由编译器与执行器共用；x64发射只属于compiler角色。
mod image;
pub use image::*;
mod module;
pub use module::*;
#[cfg(feature="compiler")]
pub use x64::*;
#[cfg(feature="compiler")]
pub(crate) use x64::{emit_application, emit_function, TaskEntry, program};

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

// Blink selects and emits x64 instructions, frames and ranges. This host lends the
// current IR and receives the emitted bytes, references and origins into NativeCode.
#[cfg(feature = "compiler")]
#[path = "native"]
mod x64 {
    use crate::ir::*;
    use super::{BufferAddress,NativeCode,NativeSymbol,Relocation,ContinuationCode,ProgramImage,RangeResult,SortCode,StageCode};
    #[path="program.rs"]
    pub(crate) mod program;
    pub use program::{compile_program, emit};
    use crate::ir::dataflow::{self, Node, Span};
    use crate::native::{AbiRangeKind, FunctionAbi, ParallelRangePart};
    use std::ffi::c_void;
    use super::x64 as structure;
    pub use program::{
        emit_compact_scatter, emit_scan_add, emit_segmented_reduce_finish, emit_sort_gather,
        emit_sort_histogram, emit_sort_key, emit_sort_scatter,
    };


    // Typed instruction storage lent to the B native read scheduler.
    mod reads {
        use super::*;
        use crate::ir::dataflow::{self, Node, Span};
        use std::{borrow::Cow, ffi::c_void, ptr, slice, vec::IntoIter};

        enum Remaining<'code> {
            Borrowed(slice::Iter<'code, Inst>),
            Owned(IntoIter<Inst>),
        }

        impl<'code> Remaining<'code> {
            fn len(&self) -> usize {
                match self {
                    Self::Borrowed(code) => code.len(),
                    Self::Owned(code) => code.len(),
                }
            }

            fn next(&mut self) -> Option<Cow<'code, Inst>> {
                match self {
                    Self::Borrowed(code) => code.next().map(Cow::Borrowed),
                    Self::Owned(code) => code.next().map(Cow::Owned),
                }
            }
        }

        struct Input<'code, 'schedule> {
            remaining: Remaining<'code>,
            current: Option<Cow<'code, Inst>>,
            expanded: IntoIter<Inst>,
            registers: &'schedule mut Cow<'code, [Scalar]>,
            writes: &'schedule [usize],
        }

        #[repr(C)]
        struct ReadPhases {
            ends: Span,
            instructions: usize,
            registers: usize,
        }

        #[repr(C)]
        #[derive(Clone, Copy)]
        struct Host {
            ir: dataflow::Host,
            slot_offset: usize,
            slot_stride: usize,
            math_outgoing: unsafe extern "C" fn(u32) -> u64,
            next: unsafe extern "C" fn(*mut Input<'_, '_>, usize) -> Node,
            sample: unsafe extern "C" fn(*mut Input<'_, '_>, dataflow::View) -> usize,
            children: unsafe extern "C" fn(*mut Input<'_, '_>, *mut c_void, ReadChildren) -> Node,
            save: unsafe extern "C" fn(*mut Input<'_, '_>, *mut c_void),
            queued: unsafe extern "C" fn(*const c_void) -> Node,
            emit: unsafe extern "C" fn(*mut Vec<Inst>, *mut c_void, bool),
            append: unsafe extern "C" fn(*mut Input<'_, '_>, *mut Vec<Inst>, bool),
            materialize_prefix: unsafe extern "C" fn(*mut Vec<Inst>, Span, usize),
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.x64_instruction::scalar_math_outgoing"]
            fn scalar_math_outgoing(operation: u32) -> u64;
            #[link_name = "bootstrap.x64_instruction::texture_sample_ir"]
            fn texture_sample_ir(coordinate: Span, lod: Reg, result: Span, first_register: usize, host: SampleHost) -> usize;
            #[link_name = "bootstrap.ir_reads::place_read_children"]
            fn place_read_children(context: *mut c_void, scratch: *mut c_void, children: ReadChildren,
                output: ReadChildBlocks) -> bool;
            #[link_name = "bootstrap.ir_reads::place_reads"]
            fn place_reads(input: *mut c_void, pending: *mut Vec<Inst>, original: Span,
                writes: Span, phases: ReadPhases, host: Host) -> bool;
            #[link_name = "bootstrap.ir_reads::place_read_block"]
            fn place_read_block(input: *mut c_void, pending: *mut Vec<Inst>, original: Span,
                scratch: *mut c_void, writes: Span, host: Host) -> bool;
        }

        unsafe extern "C" fn next(input: *mut Input<'_, '_>, tail: usize) -> Node {
            let input = unsafe { &mut *input };
            input.current = input.expanded.next().map(Cow::Owned).or_else(|| {
                if input.remaining.len() == tail { None } else { input.remaining.next() }
            });
            input.current.as_deref().map_or(Node::EMPTY, Node::instruction)
        }

        #[repr(C)]
        struct SampleHost {
            context: *mut c_void,
            blocks: Span,
            scratch: *mut InstKind,
            block_bytes: usize,
            texture_bytes: usize,
            register_bytes: usize,
            register: unsafe extern "C" fn(*mut c_void, Scalar),
            emit: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, *mut InstKind),
            texture: unsafe extern "C" fn(*mut c_void, *mut TextureSource),
            copy_registers: unsafe extern "C" fn(*mut Vec<Reg>, *const Reg, usize),
            append: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
            take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        }

        struct SampleWriter<'a> {
            registers: &'a mut Vec<Scalar>,
            origin: std::sync::Arc<GeneratedOrigin>,
            texture: TextureSource,
        }

        unsafe extern "C" fn sample_register(context: *mut c_void, scalar: Scalar) {
            unsafe { &mut *context.cast::<SampleWriter<'_>>() }.registers.push(scalar);
        }

        unsafe extern "C" fn sample_emit(context: *mut c_void, output: *mut Vec<Inst>, raw: *mut InstKind) {
            let origin = &unsafe { &*context.cast::<SampleWriter<'_>>() }.origin;
            unsafe { &mut *output }.push(Inst::generated(unsafe { raw.read() }, origin.clone()));
        }

        unsafe extern "C" fn sample_texture(context: *mut c_void, output: *mut TextureSource) {
            unsafe { output.write((*context.cast::<SampleWriter<'_>>()).texture) };
        }

        unsafe extern "C" fn copy_registers(output: *mut Vec<Reg>, source: *const Reg, count: usize) {
            unsafe { output.write(slice::from_raw_parts(source, count).to_vec()) };
        }

        unsafe extern "C" fn append_block(output: *mut Vec<Inst>, source: *mut Vec<Inst>) {
            unsafe { &mut *output }.append(unsafe { &mut *source });
        }

        unsafe extern "C" fn sample(input: *mut Input<'_, '_>, view: dataflow::View) -> usize {
            let input = unsafe { &mut *input };
            let source = unsafe { input.current.as_deref().unwrap_unchecked() };
            let sample = OperationOrigin::from_instruction(source);
            let texture = unsafe { *view.left_as::<TextureSource>() };
            let origin = std::sync::Arc::new(GeneratedOrigin {
                reason: GenerationReason::CpuTextureSample,
                trigger: Some(GenerationAnchor::CpuTextureSample { sample }),
            });
            let mut blocks: [Vec<Inst>; 10] = std::array::from_fn(|_| Vec::new());
            let registers = input.registers.to_mut();
            let first = registers.len();
            let mut writer = SampleWriter { registers, origin, texture };
            let mut instruction = std::mem::MaybeUninit::<InstKind>::uninit();
            let host = SampleHost {
                context: ptr::from_mut(&mut writer).cast(),
                blocks: Span::mutable(&mut blocks),
                scratch: instruction.as_mut_ptr(),
                block_bytes: std::mem::size_of::<Vec<Inst>>(),
                texture_bytes: std::mem::size_of::<TextureSource>(),
                register_bytes: std::mem::size_of::<Vec<Reg>>(),
                register: sample_register, emit: sample_emit, texture: sample_texture,
                copy_registers, append: append_block, take: dataflow::take_block,
            };
            let count = unsafe { texture_sample_ir(view.second, view.a, view.first, first, host) };
            input.current = None;
            let [output, ..] = blocks;
            input.expanded = output.into_iter();
            count
        }

        #[repr(C)]
        #[derive(Clone, Copy)]
        struct ReadChildren {
            tag: u32,
            test: Reg,
            first: Span,
            second: Span,
        }

        #[repr(C)]
        struct ReadChildBlocks {
            instruction: *mut InstKind,
            first: *mut Vec<Inst>,
            second: *mut Vec<Inst>,
            bytes: usize,
            take: unsafe extern "C" fn(*mut c_void, *mut c_void),
            place: unsafe extern "C" fn(*mut c_void, *mut c_void, usize, Span, *mut Vec<Inst>) -> bool,
            materialize: unsafe extern "C" fn(*mut Vec<Inst>, Span),
        }

        struct ReadChildState<'a, 'code> {
            registers: &'a mut Cow<'code, [Scalar]>,
            writes: &'a [usize],
            original: Cow<'code, Inst>,
        }

        unsafe extern "C" fn place_child(
            context: *mut c_void, scratch: *mut c_void, offset: usize, original: Span, output: *mut Vec<Inst>,
        ) -> bool {
            let state = unsafe { &mut *context.cast::<ReadChildState<'_, '_>>() };
            let code = match &mut state.original {
                Cow::Borrowed(_) => Cow::Borrowed(unsafe { original.as_slice::<Inst>() }),
                Cow::Owned(inst) => {
                    let body = unsafe { &mut *ptr::from_mut(&mut inst.kind).byte_add(offset).cast::<Vec<Inst>>() };
                    Cow::Owned(std::mem::take(body))
                }
            };
            let placed = place_block(code, state.registers, state.writes, |input, pending, original, writes| unsafe {
                place_read_block(input.cast(), pending, original, scratch, writes, HOST)
            });
            if let Cow::Owned(code) = placed {
                unsafe { *output = code };
                true
            } else {
                false
            }
        }

        unsafe extern "C" fn materialize_child(output: *mut Vec<Inst>, original: Span) {
            unsafe { &mut *output }.extend_from_slice(unsafe { original.as_slice::<Inst>() });
        }

        unsafe extern "C" fn children(input: *mut Input<'_, '_>, scratch: *mut c_void, view: ReadChildren) -> Node {
            let input = unsafe { &mut *input };
            let mut state = ReadChildState {
                original: unsafe { input.current.take().unwrap_unchecked() },
                registers: input.registers,
                writes: input.writes,
            };
            let mut first = Vec::new();
            let mut second = Vec::new();
            let mut kind = std::mem::MaybeUninit::<InstKind>::uninit();
            let output = ReadChildBlocks {
                instruction: kind.as_mut_ptr(), first: &mut first, second: &mut second,
                bytes: size_of::<Vec<Inst>>(), take: dataflow::take_block,
                place: place_child, materialize: materialize_child,
            };
            let changed = unsafe { place_read_children(ptr::from_mut(&mut state).cast(), scratch, view, output) };
            let mut inst = state.original;
            if changed {
                let kind = unsafe { kind.assume_init() };
                inst = Cow::Owned(match inst {
                    Cow::Borrowed(original) => Inst {
                        kind,
                        float_preserve: original.float_preserve,
                        source_site: original.source_site.clone(),
                        generated_origin: original.generated_origin.clone(),
                    },
                    Cow::Owned(mut original) => {
                        original.kind = kind;
                        original
                    }
                });
            }
            Node::instruction(input.current.insert(inst))
        }

        // The B scheduler owns the storage and initializes a row before making it live.
        // It may relocate a row between calls. Views borrow the payload only until emission.
        unsafe extern "C" fn save<'code>(input: *mut Input<'code, '_>, row: *mut c_void) {
            let instruction = unsafe { (&mut *input).current.take().unwrap_unchecked() };
            unsafe { row.cast::<Cow<'code, Inst>>().write(instruction) };
        }

        unsafe extern "C" fn queued(row: *const c_void) -> Node {
            let instruction = unsafe { &*row.cast::<Cow<'_, Inst>>() };
            Node::instruction(instruction)
        }

        unsafe extern "C" fn emit(output: *mut Vec<Inst>, row: *mut c_void, owned: bool) {
            let instruction = unsafe { row.cast::<Cow<'_, Inst>>().read() };
            if owned { unsafe { &mut *output }.push(instruction.into_owned()); }
        }

        unsafe extern "C" fn append(input: *mut Input<'_, '_>, output: *mut Vec<Inst>, owned: bool) {
            let instruction = unsafe { (&mut *input).current.take().unwrap_unchecked() };
            if owned { unsafe { &mut *output }.push(instruction.into_owned()); }
        }

        unsafe extern "C" fn materialize_prefix(output: *mut Vec<Inst>, original: Span, count: usize) {
            let prefix = &unsafe { original.as_slice::<Inst>() }[..count];
            unsafe { &mut *output }.extend_from_slice(prefix);
        }

        type ReadSlot = Cow<'static, Inst>;
        // Win64 HeapAlloc and HeapReAlloc return 16-byte aligned storage.
        const _: () = assert!(align_of::<ReadSlot>() <= 16);
        const SLOT_OFFSET: usize = align_of::<ReadSlot>();

        const HOST: Host = Host {
            ir: dataflow::HOST,
            slot_offset: SLOT_OFFSET,
            slot_stride: SLOT_OFFSET + size_of::<ReadSlot>(),
            math_outgoing: scalar_math_outgoing,
            next, sample, children, save, queued, emit, append, materialize_prefix,
        };

        pub(super) fn place<'code>(
            code: &'code [Inst], registers: &'code [Scalar], writes: &[usize],
        ) -> (Cow<'code, [Inst]>, Cow<'code, [Scalar]>) {
            let mut registers = Cow::Borrowed(registers);
            let code = place_outer(Cow::Borrowed(code), &mut registers, writes, &mut []);
            (code, registers)
        }

        pub(super) fn place_phases(
            code: &mut Vec<Inst>, registers: &mut Vec<Scalar>, writes: &[usize], phase_ends: &mut [usize],
        ) {
            let mut scalars = Cow::Owned(std::mem::take(registers));
            *code = place_outer(Cow::Owned(std::mem::take(code)), &mut scalars, writes, phase_ends).into_owned();
            *registers = scalars.into_owned();
        }

        fn place_outer<'code>(
            code: Cow<'code, [Inst]>, registers: &mut Cow<'code, [Scalar]>, writes: &[usize], phase_ends: &mut [usize],
        ) -> Cow<'code, [Inst]> {
            let phases = ReadPhases {
                ends: Span::mutable(phase_ends), instructions: code.len(), registers: registers.len(),
            };
            place_block(code, registers, writes, |input, pending, original, writes| unsafe {
                place_reads(input.cast(), pending, original, writes, phases, HOST)
            })
        }

        fn place_block<'code>(
            code: Cow<'code, [Inst]>, registers: &mut Cow<'code, [Scalar]>, writes: &[usize],
            schedule: impl FnOnce(*mut Input<'code, '_>, *mut Vec<Inst>, Span, Span) -> bool,
        ) -> Cow<'code, [Inst]> {
            let (remaining, original) = match code {
                Cow::Borrowed(code) => (Remaining::Borrowed(code.iter()), Some(code)),
                Cow::Owned(code) => (Remaining::Owned(code.into_iter()), None),
            };
            let mut input = Input {
                remaining, current: None, expanded: Vec::new().into_iter(), registers, writes,
            };
            let mut output = Vec::new();
            let source = original.map_or(Span::EMPTY, Span::slice);
            if schedule(ptr::from_mut(&mut input), &mut output, source, Span::slice(writes)) {
                Cow::Owned(output)
            } else {
                // An unchanged block has the same complete borrowed instruction sequence.
                Cow::Borrowed(unsafe { original.unwrap_unchecked() })
            }
        }
    }

    const BUFFER_BYTES: u32 = std::mem::size_of::<BufferAddress>() as u32;
    const BUFFER_STRIDE: u32 = std::mem::offset_of!(BufferAddress, stride) as u32;

    #[repr(C)]
    struct UnwindOperation {
        offset: u8,
        reg: u8,
        kind: u16,
        amount: u32,
    }

    #[repr(C)]
    struct FrameOutput {
        code: *mut u8,
        operations: *mut UnwindOperation,
    }

    #[repr(C)]
    struct FrameEntry {
        length: usize,
        probe_field: usize,
        operations: usize,
        prolog: u8,
    }

    #[repr(C)]
    struct RangeFrameHost {
        reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize) -> FrameOutput,
        publish: unsafe extern "C" fn(*mut std::ffi::c_void, FrameEntry),
    }

    #[repr(C)]
    #[derive(Default)]
    struct LiteralUses {
        data: *mut std::ffi::c_void,
        count: usize,
        capacity: usize,
    }

    impl Drop for LiteralUses {
        fn drop(&mut self) {
            unsafe { release_literal_uses(self) }
        }
    }

    #[repr(C)]
    struct TailStorage {
        image: *mut u8,
        regions: *mut super::Region,
        unwind: *mut u8,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TailReferenceHost {
        reserve: unsafe extern "C" fn(*mut NativeLeaf, usize) -> *mut usize,
        publish: unsafe extern "C" fn(*mut NativeLeaf, usize, usize),
    }

    #[repr(C)]
    struct TailHost {
        reserve: unsafe extern "C" fn(*mut NativeLeaf, usize, usize, usize, usize) -> TailStorage,
        references: TailReferenceHost,
    }

    unsafe extern "C" fn reserve_tail(
        context: *mut NativeLeaf, bytes: usize, regions: usize, references: usize, unwind: usize,
    ) -> TailStorage {
        let output = unsafe { &mut *context };
        output.bytes.reserve_exact(bytes);
        output.regions.reserve_exact(regions);
        output.references.reserve_exact(references);
        output.unwind.reserve_exact(unwind);
        TailStorage {
            image: output.bytes.as_mut_ptr(),
            regions: output.regions.as_mut_ptr(),
            unwind: output.unwind.as_mut_ptr(),
        }
    }

    unsafe extern "C" fn reserve_tail_fields(context: *mut NativeLeaf, count: usize) -> *mut usize {
        let fields = unsafe { &mut (*context).reference_fields };
        fields.reserve_exact(count);
        fields.as_mut_ptr()
    }

    unsafe extern "C" fn publish_tail_reference(context: *mut NativeLeaf, target: usize, count: usize) {
        let output = unsafe { &mut *context };
        // B has initialized exactly this final field range before publication.
        unsafe { output.reference_fields.set_len(count) };
        let rel32_fields = std::mem::take(&mut output.reference_fields);
        output.references.push(super::TailReference { target, rel32_fields });
    }

    const TAIL_REFERENCE_HOST: TailReferenceHost = TailReferenceHost {
        reserve: reserve_tail_fields,
        publish: publish_tail_reference,
    };

    #[repr(C)]
    struct CodeTail {
        end: usize,
        region_count: usize,
        unwind_bytes: usize,
        function_end: usize,
        stack_bytes: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.x64_instruction::release_literal_uses"]
        fn release_literal_uses(uses: &LiteralUses);
        #[link_name = "bootstrap.x64_instruction::finish_tail"]
        fn finish_tail(end: usize, stack_bytes: u32, probe: usize, literals: &LiteralUses, operations: Span, prolog: u8,
            context: *mut NativeLeaf, host: TailHost) -> CodeTail;
        #[link_name = "bootstrap.native_entries::emit_map_entry"]
        fn emit_map_entry(input: MapRangeInput, host: MapRangeHost, source: MapEntrySource) -> RangeBodyProduct;
    }

    #[repr(C)]
    struct LeafOutput {
        image: *mut u8,
        unwind: *mut u8,
    }

    #[repr(C)]
    struct CollectiveLeafOutput {
        range: LeafOutput,
        regions: *mut super::Region,
    }

    #[derive(Default)]
    struct NativeLeaf {
        bytes: Vec<u8>,
        unwind: Vec<u8>,
        regions: Vec<super::Region>,
        references: Vec<super::TailReference>,
        reference_fields: Vec<usize>,
    }

    impl NativeLeaf {
        fn new() -> Self { Self::default() }

        fn storage(&mut self) -> LeafStorage { LeafStorage::new(std::ptr::from_mut(self)) }

        unsafe fn finish(&mut self, facts: CodeTail) -> NativeCode {
            unsafe {
                self.complete(facts, Vec::new(), Vec::new(),
                    super::CodeSources::Emitted { operation_ranges: None, function_abi: None })
            }
        }

        unsafe fn complete(
            &mut self, facts: CodeTail, relocations: Vec<Relocation>, calls: Vec<Option<usize>>,
            sources: super::CodeSources,
        ) -> NativeCode {
            unsafe {
                self.bytes.set_len(facts.end);
                self.regions.set_len(facts.region_count);
                self.unwind.set_len(facts.unwind_bytes);
            }
            NativeCode {
                bytes: std::mem::take(&mut self.bytes),
                relocations,
                stack_bytes: facts.stack_bytes,
                calls,
                function_end: facts.function_end,
                unwind: std::mem::take(&mut self.unwind),
                tail_regions: Some(std::mem::take(&mut self.regions)),
                tail_references: Some(std::mem::take(&mut self.references)),
                sources,
            }
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct LeafStorage {
        context: *mut NativeLeaf,
        reserve: unsafe extern "C" fn(*mut NativeLeaf, usize, usize) -> CollectiveLeafOutput,
        references: TailReferenceHost,
    }

    impl LeafStorage {
        fn new(context: *mut NativeLeaf) -> Self {
            Self { context, reserve: reserve_leaf, references: TAIL_REFERENCE_HOST }
        }
    }

    unsafe extern "C" fn reserve_leaf(leaf: *mut NativeLeaf, bytes: usize, regions: usize) -> CollectiveLeafOutput {
        let leaf = unsafe { &mut *leaf };
        leaf.bytes.reserve(bytes);
        leaf.unwind.reserve(20);
        leaf.regions.reserve_exact(regions);
        CollectiveLeafOutput {
            range: LeafOutput { image: leaf.bytes.as_mut_ptr(), unwind: leaf.unwind.as_mut_ptr() },
            regions: leaf.regions.as_mut_ptr(),
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ColorLayout { end: u64, gpr: u32, xmm: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ColorPositions { rows: Span, registers: usize }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct SavedLayout { gpr_base: u64, xmm_base: u64, gpr: u32, xmm: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FrameSaveLayout { saved: SavedLayout, count: usize, end: u64 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ScalarValueHost {
        ir: dataflow::Host,
        positions: ColorPositions,
        registers: *const Scalar,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TileSlots { tiles: Span, placed: Span }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct IndexedAddressHost {
        values: ScalarValueHost,
        tiles: TileSlots,
        buffer_bytes: u32,
        stride_field: u32,
        workgroup: u32,
    }

    #[repr(C)]
    struct GraphRequest {
        code: Span,
        registers: Span,
        local_slots: usize,
        locals: *mut std::ffi::c_void,
        live: *mut PrivateSlots,
        empty: *const PrivateSlots,
    }

    #[repr(C)]
    struct GraphHost {
        ir: dataflow::Host,
        next_local: unsafe extern "C" fn(*mut std::ffi::c_void) -> Span,
    }

    #[repr(C)]
    struct LocalLayout { offsets: Span, size: u32, alignment: u32 }

    #[repr(C)]
    struct EntryFrameSource {
        request: *const GraphRequest,
        graph: GraphHost,
        locals: *const std::ffi::c_void,
        local_layout: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LocalLayout,
        tiles: Span,
        shared: Span,
        workgroup: u32,
        buffer_bytes: u32,
        stride_field: u32,
    }

    #[repr(C)]
    struct TileEntryPhases {
        count: usize,
        context: *const std::ffi::c_void,
        live: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> Span,
        scalar: unsafe extern "C" fn(*const std::ffi::c_void, PrivateSlot) -> Scalar,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct EntryFrame {
        graph: *mut std::ffi::c_void,
        scalar: ColorLayout,
        storage: FrameSaveLayout,
        data_end: u64,
        private_slots: Span,
        addresses: IndexedAddressHost,
        uses_r15: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.native_entries::prepare_scalar_frame"]
        fn prepare_scalar_frame(source: EntryFrameSource, inputs: Span, outputs: Span) -> EntryFrame;
        #[link_name = "bootstrap.native_entries::prepare_map_frame"]
        fn prepare_map_frame(source: EntryFrameSource, tile_scope: u32, phases: TileEntryPhases) -> EntryFrame;
        #[link_name = "bootstrap.native_entries::release_entry_frame"]
        fn release_entry_frame(frame: EntryFrame);
    }

    unsafe extern "C" fn next_graph_local(context: *mut std::ffi::c_void) -> Span {
        let types = unsafe { &mut *context.cast::<std::collections::btree_map::Values<'_, usize, Ty>>() };
        types.next().map_or(Span::EMPTY, |ty| Span::field(&ty.components, |component| &component.0))
    }

    unsafe extern "C" fn local_layout(locals: *const std::ffi::c_void, end: usize) -> LocalLayout {
        let declarations = unsafe { &*locals.cast::<std::collections::BTreeMap<usize, Ty>>() };
        let ty = &declarations[&end];
        LocalLayout { offsets: Span::field(&ty.components, |component| &component.1),
            size: ty.size, alignment: ty.align }
    }

    struct TileFacts<'a, 'code> {
        registers: &'a [Scalar],
        locals: &'a std::collections::BTreeMap<usize, Ty>,
        phases: &'a [TilePhase<'code>],
    }

    unsafe extern "C" fn tile_frame_live(context: *const std::ffi::c_void, phase: usize) -> Span {
        let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
        Span::slice(&facts.phases[phase].live_in)
    }

    unsafe extern "C" fn tile_frame_scalar(context: *const std::ffi::c_void, key: PrivateSlot) -> Scalar {
        let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
        *key.scalar(facts.registers, facts.locals)
    }

    struct NativeFrame<'a> {
        result: EntryFrame,
        _tile_shared: dataflow::TileLayout,
        borrowed: std::marker::PhantomData<(&'a [Scalar], &'a [Tile])>,
    }

    impl<'a> NativeFrame<'a> {
        fn prepare(
            code: Span, registers: Span, ir: dataflow::Host, locals: &std::collections::BTreeMap<usize, Ty>,
            live: &mut PrivateSlots, tiles: &'a [Tile], workgroup: u32, mut shared: dataflow::TileLayout,
            produce: impl FnOnce(EntryFrameSource) -> EntryFrame,
        ) -> Self {
            let mut types = locals.values();
            let empty = PrivateSlots::default();
            let request = GraphRequest {
                code, registers,
                local_slots: locals.last_key_value().map_or(0, |(&end, _)| end),
                locals: std::ptr::from_mut(&mut types).cast(), live, empty: &empty,
            };
            let source = EntryFrameSource {
                request: &request,
                graph: GraphHost { ir, next_local: next_graph_local },
                locals: std::ptr::from_ref(locals).cast(), local_layout,
                tiles: Span::slice(tiles), shared: Span::mutable(&mut shared), workgroup,
                buffer_bytes: BUFFER_BYTES, stride_field: BUFFER_STRIDE,
            };
            let result = produce(source);
            Self { result, _tile_shared: shared, borrowed: std::marker::PhantomData }
        }

        fn scalar(
            code: Span, registers: Span, ir: dataflow::Host, locals: &std::collections::BTreeMap<usize, Ty>,
            mut live: PrivateSlots, inputs: Span, outputs: Span,
        ) -> Self {
            Self::prepare(code, registers, ir, locals, &mut live, &[], Stage::DEFAULT_WORKGROUP_WIDTH, Vec::new(),
                |source| unsafe { prepare_scalar_frame(source, inputs, outputs) })
        }

        fn take_graph(&mut self) -> *mut std::ffi::c_void {
            std::mem::replace(&mut self.result.graph, std::ptr::null_mut())
        }
    }

    impl Drop for NativeFrame<'_> {
        fn drop(&mut self) {
            unsafe { release_entry_frame(self.result) };
        }
    }

    struct Emitter<'a> {
        tile_reads: Span,
        code: Vec<u8>,
        unwind: Vec<UnwindOperation>,
        prolog: u8,
        probe: usize,
        relocations: Vec<Relocation>,
        calls: Vec<Option<usize>>,
        operation_ranges: Vec<super::OperationRange>,
        function_abi: Option<super::FunctionAbi>,
        literals: LiteralUses,
        range_origin: OperationOrigin,
        buffer_count: usize,
        textures: &'a [TextureBinding],
        frame: NativeFrame<'a>,
    }
    impl<'a> Emitter<'a> {
        fn entry(frame: NativeFrame<'a>, function_abi: Option<super::FunctionAbi>,
            textures: &'a [TextureBinding], buffer_count: usize) -> Self {
            Self {
                code: Vec::new(), relocations: Vec::new(), calls: Vec::new(),
                unwind: Vec::new(), prolog: 0, probe: 0, literals: LiteralUses::default(),
                operation_ranges: Vec::new(), function_abi, frame,
                tile_reads: Span::EMPTY, range_origin: OperationOrigin::default(), buffer_count, textures,
            }
        }

        // Literal bytes belong to this code image, after all returning instructions
        // and any local helpers. Their references move with the same image.
        fn finish(mut self, stack_bytes: u32) -> NativeCode {
            let mut output = NativeLeaf { bytes: std::mem::take(&mut self.code), ..NativeLeaf::default() };
            let facts = unsafe {
                finish_tail(output.bytes.len(), stack_bytes, self.probe, &self.literals, Span::slice(&self.unwind),
                    self.prolog, std::ptr::from_mut(&mut output),
                    TailHost { reserve: reserve_tail, references: TAIL_REFERENCE_HOST })
            };
            unsafe {
                output.complete(facts, self.relocations, self.calls, super::CodeSources::Emitted {
                    operation_ranges: Some(self.operation_ranges), function_abi: self.function_abi,
                })
            }
        }
        fn reserve_frame(&mut self, code_bytes: usize, operations: usize) -> FrameOutput {
            self.code.reserve(code_bytes);
            self.unwind.reserve(operations);
            FrameOutput {
                code: self.code.as_mut_ptr(), operations: self.unwind.as_mut_ptr(),
            }
        }
        unsafe fn publish_frame(&mut self, entry: FrameEntry) {
            unsafe {
                self.code.set_len(entry.length);
                self.unwind.set_len(entry.operations);
            }
            self.probe = entry.probe_field;
            self.prolog = entry.prolog;
        }
        fn bytes(&mut self, b: &[u8]) {
            self.code.extend_from_slice(b);
        }
        fn abi_range(&mut self, start: usize, kind: super::AbiRangeKind) {
            self.record_abi_range(start..self.code.len(), kind);
        }
        fn record_abi_range(&mut self, range: std::ops::Range<usize>, kind: super::AbiRangeKind) {
            if let Some(abi) = &mut self.function_abi {
                abi.ranges.push(super::AbiRange { start: range.start, end: range.end, kind });
            }
        }
        fn parallel_abi_range(&mut self, range: std::ops::Range<usize>, part: super::ParallelRangePart) {
            self.record_abi_range(range, super::AbiRangeKind::ParallelRange { part, origin: self.range_origin.clone() });
        }
    }
    /// 所有范围共用RangeEntry：buffers、uniforms、end、begin、output，返回执行状态。
    /// 算法输出（包括计数）只写第五参数，map及无摘要续阶段不读取该指针。
    #[repr(C)]
    struct MapRangeInput {
        code: Span,
        inputs: Span,
        phase_count: usize,
        binding: usize,
        word: u32,
        selected: u32,
        tile_scope: u32,
        storage: FrameSaveLayout,
        data_end: u64,
    }

    #[repr(C)]
    struct MapEntrySource {
        graph: MapRangeSlot,
        scalar: ColorLayout,
        strides: Span,
        written: Span,
    }

    #[repr(C)]
    pub(super) struct NativeCodeBuffer { image: *mut u8, end: usize }

    impl NativeCodeBuffer {
        fn reserve(code: &mut Vec<u8>, count: usize) -> Self {
            code.reserve(count);
            Self { image: code.as_mut_ptr(), end: code.len() }
        }
    }

    #[repr(C)]
    struct TilePhaseView { code: Span, step: Node, live_in: Span, saved: Span }

    type MapRangeSlot = *mut std::ffi::c_void;

    #[repr(C)]
    struct RangeBodyProduct {
        stack_bytes: u32,
        status: ScalarBodyStatus,
        oversized: u32,
    }

    impl RangeBodyProduct {
        fn finish(self, emitter: Emitter<'_>, oversized: &'static str) -> Result<NativeCode, &'static str> {
            if self.oversized != 0 {
                return Err(oversized);
            }
            self.status.result()?;
            Ok(emitter.finish(self.stack_bytes))
        }
    }

    #[repr(C)]
    struct MapRangeHost {
        emitter: MapRangeSlot,
        plan: *const std::ffi::c_void,
        frame: RangeFrameHost,
        scalar: ScalarHost,
        phase: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TilePhaseView,
    }

    const RANGE_FRAME_HOST: RangeFrameHost = RangeFrameHost {
        reserve: reserve_range_frame,
        publish: publish_range_frame,
    };

    unsafe extern "C" fn reserve_range_frame(slot: MapRangeSlot, code_bytes: usize, operations: usize) -> FrameOutput {
        unsafe { &mut *slot.cast::<Emitter<'_>>() }.reserve_frame(code_bytes, operations)
    }

    unsafe extern "C" fn publish_range_frame(slot: MapRangeSlot, entry: FrameEntry) {
        unsafe { (&mut *slot.cast::<Emitter<'_>>()).publish_frame(entry) };
    }

    impl Emitter<'_> {
        pub(super) fn reserve_native_code(&mut self, count: usize) -> NativeCodeBuffer {
            NativeCodeBuffer::reserve(&mut self.code, count)
        }

        pub(super) unsafe fn commit_native_code(&mut self, end: usize) {
            unsafe { self.code.set_len(end) };
        }
    }

    unsafe extern "C" fn map_range_phase(plan: *const std::ffi::c_void, index: usize) -> TilePhaseView {
        let phases = unsafe { &*plan.cast::<Vec<TilePhase<'_>>>() };
        let phase = &phases[index];
        TilePhaseView {
            code: Span::slice(phase.code),
            step: phase.step.map_or(Node::EMPTY, Node::instruction),
            live_in: Span::slice(&phase.live_in),
            saved: Span::slice(&phase.saved),
        }
    }

    fn emit_map(
        program: &Program, index: usize, inputs: &crate::ir::dataflow::InputFragments,
        reads: &[crate::ir::dataflow::TileUse], layout: crate::ir::dataflow::TileLayout,
    ) -> Result<NativeCode, &'static str> {
        let stage = &program.stages[index];
        let (code, registers) = reads::place(&stage.code, &stage.registers, &stage.writes);
        let tile_width = stage.tile_workgroup_width_for(&code);
        let tile_scope = tile_width.is_some();
        let workgroup = tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH);
        let phases = if tile_scope { TilePhase::from_code(&code) } else { Vec::new() };
        let mut live = PrivateSlots::default();
        let facts = TileFacts { registers: &registers, locals: &stage.locals, phases: &phases };
        let frame = NativeFrame::prepare(Span::slice(&code), Span::slice(&registers), dataflow::HOST,
            &stage.locals, &mut live, &stage.tiles, workgroup, layout,
            |source| unsafe {
                prepare_map_frame(source, u32::from(tile_scope), TileEntryPhases {
                    count: phases.len(), context: std::ptr::from_ref(&facts).cast(),
                    live: tile_frame_live, scalar: tile_frame_scalar,
                })
            });
        let abi = FunctionAbi { definition: None, instance: None, ranges: Vec::new() };
        let mut e = Emitter::entry(frame, Some(abi), &program.textures, program.buffers.len());
        e.tile_reads = Span::slice(reads);
        e.range_origin = OperationOrigin {
            source_site: stage.operation_source.clone(),
            generated_origin: stage.generated_origin.clone(),
        };
        let (binding, word, selected) = stage.selection.map_or((0, 0, 0), |selection| {
            (selection.binding, selection.word, 1)
        });
        let input = MapRangeInput {
            code: Span::slice(&code),
            inputs: Span::slice(inputs),
            phase_count: phases.len(),
            binding, word, selected, tile_scope: u32::from(tile_scope),
            storage: e.frame.result.storage, data_end: e.frame.result.data_end,
        };
        let graph = e.frame.take_graph();
        let emitter = std::ptr::from_mut(&mut e).cast();
        let emitted = unsafe {
            emit_map_entry(input, MapRangeHost {
                emitter,
                plan: std::ptr::from_ref(&phases).cast(),
                frame: RANGE_FRAME_HOST,
                scalar: ScalarHost::new(emitter),
                phase: map_range_phase,
            }, MapEntrySource {
                graph,
                scalar: e.frame.result.scalar,
                strides: Span::field(&program.buffers, |buffer| &buffer.stride),
                written: Span::slice(&stage.writes),
            })
        };
        emitted.finish(e, "原生 tile 栈帧超过 x64 范围函数 ABI")
    }

    type Slot = *mut c_void;

    unsafe fn emitter<'a, 'b>(slot: Slot) -> &'a mut Emitter<'b> {
        unsafe { &mut *slot.cast() }
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum ScalarBodyStatus { Done, Unlowered, Subgroup, RayQuery }

    impl ScalarBodyStatus {
        fn result(self) -> Result<(), &'static str> {
            match self {
                Self::Done => Ok(()),
                Self::Unlowered => Err("原生操作尚未降低到CPU执行IR"),
                Self::Subgroup => Err("CPU 后端不能执行 GPU subgroup 协作"),
                Self::RayQuery => Err("CPU 后端不能执行硬件光线查询"),
            }
        }
    }

    #[repr(C)]
    struct NativeOperationRange { start: usize, end: usize, nested: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct NativeReferenceHost {
        external: unsafe extern "C" fn(Slot, usize, Span, Span),
        defined: unsafe extern "C" fn(Slot, usize, Span),
        print: unsafe extern "C" fn(Slot, usize, Scalar),
        direct_call: unsafe extern "C" fn(Slot, usize),
        indirect_call: unsafe extern "C" fn(Slot),
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TileBodyHost {
        reads: Span,
        private_slots: Span,
        stack_end: u32,
        observe: unsafe extern "C" fn(Slot, usize, usize, *const ParallelRangePart),
    }

    unsafe extern "C" fn observe_parallel(slot: Slot, start: usize, end: usize, part: *const ParallelRangePart) {
        unsafe { emitter(slot) }.parallel_abi_range(start..end, unsafe { *part });
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ScalarHost {
        position: unsafe extern "C" fn(Slot) -> usize,
        publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
        addresses: IndexedAddressHost,
        reserve: unsafe extern "C" fn(Slot, usize) -> NativeCodeBuffer,
        commit: unsafe extern "C" fn(Slot, usize),
        literals: *mut LiteralUses,
        references: NativeReferenceHost,
        tile: TileBodyHost,
        abi_scalar_offset: u32,
        abi_field_offset: u32,
        textures: Span,
        buffer_count: usize,
    }

    unsafe extern "C" fn reserve_scalar(slot: Slot, count: usize) -> NativeCodeBuffer {
        unsafe { emitter(slot) }.reserve_native_code(count)
    }

    unsafe extern "C" fn commit_scalar(slot: Slot, end: usize) {
        unsafe { emitter(slot).commit_native_code(end) };
    }

    fn native_name(name: Span) -> String {
        // The caller lends UTF-8 bytes until this publication finishes.
        unsafe { std::str::from_utf8_unchecked(name.as_slice::<u8>()) }.to_owned()
    }

    unsafe extern "C" fn publish_external(slot: Slot, offset: usize, library: Span, symbol: Span) {
        let target = NativeSymbol::External(crate::ast::ExternalName {
            library: native_name(library), symbol: native_name(symbol),
        });
        unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
    }

    unsafe extern "C" fn publish_defined(slot: Slot, offset: usize, name: Span) {
        let target = NativeSymbol::Function(native_name(name));
        unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
    }

    unsafe extern "C" fn publish_print(slot: Slot, offset: usize, scalar: Scalar) {
        let target = NativeSymbol::Print(scalar);
        unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
    }

    unsafe extern "C" fn publish_direct_call(slot: Slot, offset: usize) {
        unsafe { emitter(slot) }.calls.push(Some(offset));
    }

    unsafe extern "C" fn publish_indirect_call(slot: Slot) {
        unsafe { emitter(slot) }.calls.push(None);
    }

    unsafe extern "C" fn scalar_position(slot: Slot) -> usize {
        unsafe { &*slot.cast::<Emitter<'_>>() }.code.len()
    }

    fn publish_operation(slot: Slot, range: NativeOperationRange, origin: OperationOrigin) {
        unsafe { emitter(slot) }.operation_ranges.push(crate::native::OperationRange {
            start: range.start, end: range.end, includes_nested_operations: range.nested != 0, origin,
        });
    }

    unsafe extern "C" fn publish_scalar(slot: Slot, inst: *const Inst, range: NativeOperationRange) {
        publish_operation(slot, range, OperationOrigin::from_instruction(unsafe { &*inst }));
    }

    unsafe extern "C" fn publish_entry(slot: Slot, _: *const Inst, range: NativeOperationRange) {
        publish_operation(slot, range, OperationOrigin::default());
    }

    impl ScalarHost {
        unsafe fn new(slot: Slot) -> Self {
            let emitter = slot.cast::<Emitter<'_>>();
            let e = unsafe { &*emitter };
            Self {
                position: scalar_position,
                publish: publish_scalar,
                addresses: e.frame.result.addresses,
                reserve: reserve_scalar,
                commit: commit_scalar,
                literals: unsafe { std::ptr::addr_of_mut!((*emitter).literals) },
                references: NativeReferenceHost {
                    external: publish_external,
                    defined: publish_defined,
                    print: publish_print,
                    direct_call: publish_direct_call,
                    indirect_call: publish_indirect_call,
                },
                tile: TileBodyHost { reads: e.tile_reads, private_slots: e.frame.result.private_slots,
                    stack_end: e.frame.result.storage.end as u32, observe: observe_parallel },
                abi_scalar_offset: std::mem::offset_of!((Scalar, u32), 0) as u32,
                abi_field_offset: std::mem::offset_of!((Scalar, u32), 1) as u32,
                textures: Span::slice(e.textures),
                buffer_count: e.buffer_count,
            }
        }
    }

    pub(crate) fn emit_application(body: &ValueCode) -> Result<NativeCode, &'static str> {
        emit_value(body, &[], Some(&Ty::scalar(Scalar::U32)), false, None, None)
    }
    pub(crate) fn emit_function(function: &FunctionBody) -> Result<NativeCode, &'static str> {
        emit_value(
            &function.body,
            &function.parameters,
            function.result.as_ref(),
            function.fallible,
            function.source_origin.as_ref(),
            Some(&function.name),
        )
    }

    #[repr(C)]
    struct FunctionHost {
        ir: dataflow::Host,
        parameter: unsafe extern "C" fn(*const c_void, usize) -> Node,
        range: *mut AbiRangeKind,
        parameter_origin: unsafe extern "C" fn(*const c_void, usize, *mut Option<std::sync::Arc<ParameterOrigin>>),
        publish: unsafe extern "C" fn(*mut c_void, usize, usize, *mut AbiRangeKind),
    }

    #[repr(C)]
    struct FunctionCodeInput {
        storage: FrameSaveLayout,
        code: dataflow::Span,
        emitter: *mut c_void,
        result: Node,
        flags: u32,
        parameters: usize,
        inputs: dataflow::Span,
        outputs: dataflow::Span,
    }

    #[repr(C)]
    struct FunctionCode { stack: u64, oversized: u32, status: ScalarBodyStatus }

    unsafe extern "C" {
        #[link_name = "bootstrap.x64_instruction::emit_function_code"]
        fn emit_function_code(
            context: *mut c_void, input: FunctionCodeInput, abi: FunctionHost,
            storage: RangeFrameHost, scalar: ScalarHost,
        ) -> FunctionCode;
    }

    #[derive(Clone, Copy)]
    enum FunctionParameters<'a> {
        Checked(&'a [CallParameter]),
        Task(Node),
    }

    impl FunctionParameters<'_> {
        fn len(&self) -> usize {
            match self { Self::Checked(parameters) => parameters.len(), Self::Task(_) => 3 }
        }
    }

    struct FunctionEmission<'a, 'ir> {
        emitter: *mut Emitter<'ir>,
        parameters: FunctionParameters<'a>,
    }

    unsafe extern "C" fn function_parameter(context: *const c_void, index: usize) -> Node {
        let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
        match state.parameters {
            FunctionParameters::Checked(parameters) => match &parameters[index].kind {
                CallParameterKind::Value(ty) => Node::ty(ty),
                CallParameterKind::Reference { .. } => Node::EMPTY,
            },
            FunctionParameters::Task(parameter) => parameter,
        }
    }

    unsafe extern "C" fn function_parameter_origin(
        context: *const c_void, index: usize, output: *mut Option<std::sync::Arc<ParameterOrigin>>,
    ) {
        let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
        let origin = match state.parameters {
            FunctionParameters::Checked(parameters) => parameters[index].origin.clone(),
            FunctionParameters::Task(_) => None,
        };
        unsafe { output.write(origin) };
    }

    unsafe extern "C" fn publish_function(context: *mut c_void, start: usize, end: usize, kind: *mut AbiRangeKind) {
        let state = unsafe { &mut *context.cast::<FunctionEmission<'_, '_>>() };
        unsafe { &mut *state.emitter }.record_abi_range(start..end, unsafe { kind.read() });
    }


    fn emit_value(
        body: &ValueCode,
        parameters: &[CallParameter],
        result: Option<&Ty>,
        fallible: bool,
        definition: Option<&SourceOrigin>,
        instance: Option<&str>,
    ) -> Result<NativeCode, &'static str> {
        let (code, registers) = reads::place(&body.code, &body.registers, &[]);
        let source = ValueSource { code: Span::slice(&code), registers: Span::slice(&registers),
            locals: &body.locals, inputs: Span::slice(&body.inputs), outputs: Span::slice(&body.outputs),
            ir: dataflow::HOST, publish: publish_scalar,
            component_offsets: (std::mem::offset_of!((Scalar, u32), 0) as u32, std::mem::offset_of!((Scalar, u32), 1) as u32) };
        emit_value_source(source, FunctionParameters::Checked(parameters), result, fallible, definition, instance)
    }

    #[repr(C)]
    struct TaskEntryProduct {
        code: Span,
        registers: Span,
        inputs: Span,
        parameter: Node,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_lower::view_entry"]
        fn view_task_entry(owner: usize) -> TaskEntryProduct;
        #[link_name = "bootstrap.task_lower::release_entry"]
        fn release_task_entry(owner: usize);
    }

    pub(crate) struct TaskEntry(pub(crate) usize);

    impl TaskEntry {
        pub(crate) fn emit(&self, name: &str) -> Result<NativeCode, &'static str> {
            let product = unsafe { view_task_entry(self.0) };
            unsafe { emit_task_entry(name, product.code, product.registers, product.inputs, product.parameter) }
        }
    }

    impl Drop for TaskEntry {
        fn drop(&mut self) {
            unsafe { release_task_entry(self.0) };
        }
    }

    // These spans borrow the live B entry product until emission returns.
    unsafe fn emit_task_entry(name: &str, code: Span, registers: Span, inputs: Span,
        parameter: Node) -> Result<NativeCode, &'static str> {
        let locals = std::collections::BTreeMap::new();
        let source = ValueSource { code, registers, locals: &locals, inputs, outputs: Span::EMPTY,
            ir: dataflow::ENTRY_HOST, publish: publish_entry, component_offsets: (4, 0) };
        emit_value_source(source, FunctionParameters::Task(parameter), None, true, None, Some(name))
    }

    struct ValueSource<'a> {
        code: Span,
        registers: Span,
        locals: &'a std::collections::BTreeMap<usize, Ty>,
        inputs: Span,
        outputs: Span,
        ir: dataflow::Host,
        publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
        component_offsets: (u32, u32),
    }

    fn emit_value_source(
        source: ValueSource<'_>, parameters: FunctionParameters<'_>, result: Option<&Ty>, fallible: bool,
        definition: Option<&SourceOrigin>, instance: Option<&str>,
    ) -> Result<NativeCode, &'static str> {
        let frame = NativeFrame::scalar(source.code, source.registers, source.ir, source.locals,
            PrivateSlots::default(), source.inputs, source.outputs);
        let flags = u32::from(fallible) | (frame.result.uses_r15 << 1);
        let abi = FunctionAbi { definition: definition.cloned(), instance: instance.map(str::to_owned), ranges: Vec::new() };
        let mut e = Emitter::entry(frame, Some(abi), &[], 0);

        let emitter = std::ptr::from_mut(&mut e);
        let input = FunctionCodeInput {
            storage: e.frame.result.storage,
            code: source.code,
            emitter: emitter.cast(),
            result: result.map_or(Node::EMPTY, Node::ty),
            flags,
            parameters: parameters.len(),
            inputs: source.inputs,
            outputs: source.outputs,
        };
        let mut emission = FunctionEmission { emitter, parameters };
        let mut range = std::mem::MaybeUninit::<AbiRangeKind>::uninit();
        let function = FunctionHost {
            ir: source.ir, parameter: function_parameter, range: range.as_mut_ptr(),
            parameter_origin: function_parameter_origin, publish: publish_function,
        };
        let mut scalar = unsafe { ScalarHost::new(emitter.cast()) };
        scalar.publish = source.publish;
        (scalar.abi_scalar_offset, scalar.abi_field_offset) = source.component_offsets;
        let compiled = unsafe {
            emit_function_code(
                std::ptr::from_mut(&mut emission).cast(), input, function, RANGE_FRAME_HOST, scalar,
            )
        };
        if compiled.oversized != 0 {
            return Err("应用栈帧超出x64地址编码");
        }
        compiled.status.result()?;
        Ok(e.finish(compiled.stack as u32))
    }

    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Pass {
        Reduce,
        ReduceTail,
        Scan,
        ScanPrefix,
        ScanAdd,
        SegmentReduce,
        SegmentPrefix,
        SegmentFinish,
    }
    pub fn emit_custom_reduce_tail(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::ReduceTail, "摘要合并需要自定义归约阶段")
    }
    pub fn emit_custom_scan_prefix(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::ScanPrefix, "自定义扫描代码生成需要扫描阶段")
    }
    pub fn emit_custom_scan_add(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::ScanAdd, "自定义扫描代码生成需要扫描阶段")
    }
    pub fn emit_custom_segmented_prefix(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::SegmentPrefix, "分段摘要与段尾代码需要自定义分段归约阶段")
    }
    pub fn emit_custom_segmented_finish(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::SegmentFinish, "分段摘要与段尾代码需要自定义分段归约阶段")
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct RangePlan {
        project: u32,
        identity: u32,
        apply: u32,
        finish: u32,
        packed: u32,
        prefix: u32,
        publish: u32,
        payload_bytes: u32,
        summary_words: usize,
        summary_extra: usize,
        buffer_count: usize,
    }

    #[repr(C)]
    struct RangeBlocks {
        body: *mut Vec<Inst>,
        yes: *mut Vec<Inst>,
        no: *mut Vec<Inst>,
        project: *mut Vec<Inst>,
        combine: *mut Vec<Inst>,
    }

    #[repr(C)]
    struct RangeInput {
        pass: Pass,
        has_head: u32,
        head_word: u32,
        counted: u32,
        source: usize,
        target: usize,
        temporary: usize,
        count_binding: usize,
        count_word: u32,
        source_word: u32,
        target_word: u32,
        local_end: usize,
        values: Span,
        source_values: Span,
        initial: Span,
        left: Span,
        source_registers: Span,
        projected: Span,
        result: Span,
        blocks: RangeBlocks,
    }

    #[repr(C)]
    struct RangeBody {
        ends: [usize; 2],
        carry: usize,
        break_on_head: u32,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum RangeType { U32, Bool, Value }

    #[repr(C)]
    struct RangeHost {
        ir: dataflow::Host,
        reg: unsafe extern "C" fn(*mut c_void, RangeType, usize) -> Reg,
        local: unsafe extern "C" fn(*mut c_void, RangeType, usize),
        scratch: *mut InstKind,
        block_bytes: usize,
        emit: unsafe extern "C" fn(*mut Vec<Inst>, *mut InstKind),
        move_block: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
        take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        size: unsafe extern "C" fn(*const Vec<Inst>) -> usize,
        keep_slot: unsafe extern "C" fn(*mut c_void, usize, bool),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.cpu_range::cpu_range_plan"]
        fn cpu_range_plan(pass: Pass, value_bytes: u32, has_head: u32, counted: u32, buffers: usize) -> RangePlan;
        #[link_name = "bootstrap.native_entries::prepare_collective_body"]
        fn prepare_collective_body(input: RangeInput, plan: RangePlan, context: *mut c_void,
            writer: RangeHost, placement: RangePlacement) -> RangeBody;
    }

    #[repr(C)]
    struct RangePlacement {
        live: *mut PrivateSlots,
        place: unsafe extern "C" fn(*mut c_void, *mut RangeBody) -> Span,
    }

    struct RangeWriter<'a> {
        code: *mut Vec<Inst>,
        writes: &'a [usize],
        registers: &'a mut Vec<Scalar>,
        locals: &'a mut std::collections::BTreeMap<usize, Ty>,
        reduction: &'a CustomReduction,
        live: *mut PrivateSlots,
    }

    unsafe extern "C" fn range_reg(context: *mut c_void, ty: RangeType, component: usize) -> Reg {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        let scalar = match ty {
            RangeType::U32 => Scalar::U32,
            RangeType::Bool => Scalar::Bool,
            RangeType::Value => writer.reduction.ty.components[component].0,
        };
        let reg = writer.registers.len();
        writer.registers.push(scalar);
        reg
    }

    unsafe extern "C" fn range_local(context: *mut c_void, ty: RangeType, end: usize) {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        let layout = match ty {
            RangeType::U32 => Ty::scalar(Scalar::U32),
            RangeType::Bool => Ty::scalar(Scalar::Bool),
            RangeType::Value => writer.reduction.ty.clone(),
        };
        writer.locals.insert(end, layout);
    }

    unsafe extern "C" fn range_emit(block: *mut Vec<Inst>, instruction: *mut InstKind) {
        unsafe { &mut *block }.push(Inst::new(unsafe { instruction.read() }));
    }

    unsafe extern "C" fn range_size(block: *const Vec<Inst>) -> usize {
        unsafe { &*block }.len()
    }

    unsafe extern "C" fn keep_range_slot(context: *mut c_void, slot: usize, local: bool) {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        unsafe { &mut *writer.live }.insert(if local { PrivateSlot::Local(slot) } else { PrivateSlot::Register(slot) });
    }

    unsafe extern "C" fn place_collective_reads(context: *mut c_void, phases: *mut RangeBody) -> Span {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        let code = unsafe { &mut *writer.code };
        reads::place_phases(code, writer.registers, writer.writes, unsafe { &mut (*phases).ends });
        Span::slice(code)
    }

    #[repr(C)]
    struct CustomRangeInput {
        code: Span,
        summary: Span,
        body: RangeBody,
        plan: RangePlan,
        storage: FrameSaveLayout,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.x64_instruction::emit_custom_range"]
        fn emit_custom_range(
            emitter: *mut c_void, input: CustomRangeInput, scalar: ScalarHost, frame: RangeFrameHost,
        ) -> RangeBodyProduct;
    }

    fn emit_custom(
        program: &Program,
        index: usize,
        r: &CustomReduction,
        pass: Pass,
        head_word: Option<u32>,
        count: Option<PrefixCount>,
    ) -> Result<NativeCode, &'static str> {
        let private = program.buffers.len();
        let counted = count.is_some();
        let has_head = u32::from(head_word.is_some());
        let plan = unsafe { cpu_range_plan(pass, r.ty.size, has_head, u32::from(counted), private) };
        let stage = &program.stages[index];
        let kernel = crate::optimize::prepare_cpu_reduction(r, plan.project, plan.identity);
        let mut lowered = kernel.stage;
        let [_, mut project, mut combine] = kernel.parts;

        let mut yes = Vec::new();
        let mut no = Vec::new();
        let mut live = PrivateSlots::default();
        let code = &raw mut lowered.code;
        let input = RangeInput {
            pass, has_head, head_word: head_word.unwrap_or_default(), counted: u32::from(counted),
            source: r.fields.source, target: r.fields.target, temporary: private,
            count_binding: count.as_ref().map_or(0, |count| count.binding),
            count_word: count.as_ref().map_or(0, |count| count.word),
            source_word: r.fields.source_word, target_word: r.fields.target_word,
            local_end: lowered.locals.last_key_value().map_or(0, |(&end, _)| end),
            values: Span::slice(&r.ty.components), source_values: Span::slice(&r.source_ty.components),
            initial: Span::slice(&kernel.initial), left: Span::slice(&kernel.left),
            source_registers: Span::slice(&kernel.source), projected: Span::slice(&kernel.projected),
            result: Span::slice(&kernel.result),
            blocks: RangeBlocks {
                body: code, yes: &mut yes, no: &mut no,
                project: &mut project, combine: &mut combine,
            },
        };
        let placement = RangePlacement { live: &mut live, place: place_collective_reads };
        let mut writer = RangeWriter {
            code, writes: &stage.writes, registers: &mut lowered.registers,
            locals: &mut lowered.locals, reduction: r, live: placement.live,
        };
        let mut instruction = std::mem::MaybeUninit::<InstKind>::uninit();
        let host = RangeHost {
            ir: dataflow::HOST, reg: range_reg, local: range_local,
            scratch: instruction.as_mut_ptr(), block_bytes: std::mem::size_of::<Vec<Inst>>(),
            emit: range_emit, move_block: crate::optimize::move_code, take: dataflow::take_block,
            size: range_size, keep_slot: keep_range_slot,
        };
        let body = unsafe {
            prepare_collective_body(input, plan, std::ptr::from_mut(&mut writer).cast(), host, placement)
        };
        let frame = NativeFrame::scalar(Span::slice(&lowered.code), Span::slice(&lowered.registers), dataflow::HOST, &lowered.locals, live, Span::EMPTY, Span::EMPTY);
        let mut e = Emitter::entry(frame, None, &program.textures, plan.buffer_count);
        let emitter = std::ptr::from_mut(&mut e);
        let input = CustomRangeInput {
            code: Span::slice(&lowered.code), summary: Span::slice(&r.ty.components),
            body, plan, storage: e.frame.result.storage,
        };
        let emitted = unsafe {
            emit_custom_range(emitter.cast(), input, ScalarHost::new(emitter.cast()), RANGE_FRAME_HOST)
        };
        emitted.finish(e, "原生集合栈帧超过 x64 范围函数 ABI")
    }
}
