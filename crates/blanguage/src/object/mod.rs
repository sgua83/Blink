//! 编译完成的 Windows x64 COFF 目标文件；机器码、重定位及运行库依赖在编译阶段确定。
pub(crate) mod static_library;
pub use static_library::{Input, archive};
pub(crate) use static_library::{Library, ObjectBytes};
mod coff;
pub(crate) use coff::{CoffError, NativeImports, encode_native, encode_native_with_imports};
pub(crate) mod stack {
    pub(crate) use super::coff::stack_report::{report, report_combined};

    pub(crate) struct Frame {
        pub name: String,
        pub coff: Option<(usize, u32)>,
        pub local: u32,
        pub calls: Vec<Call>,
    }

    pub(crate) enum Call {
        Reference { relocation: usize, tail: bool },
        Indirect,
        Unreported(String),
    }
}
pub(crate) use coff::Reader as ObjectReader;
pub(crate) use coff::ReadBuild as CoffBuildInputs;
#[cfg(feature = "compiler")]
pub(crate) use coff::facts::Layout as CodeLayout;
// This name is stored in compiled objects. The linker resolves it through the installed runtime package.
pub(crate) const RUNTIME_LINK_INPUT: &str = "BRuntime";
use stack::{Call, Frame};
use std::{collections::BTreeMap, ffi::c_void, path::Path, ptr, sync::Arc};
pub(crate) type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Clone, Copy)]
pub(crate) enum ReadMode {
    Full,
    Link { stack: bool },
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Import {
    pub dll: String,
    pub name: String,
}
pub(crate) struct Section<Bytes = Vec<u8>> {
    pub name: String,
    pub bytes: Bytes,
    pub flags: u32,
    pub relocations: Vec<Relocation>,
    pub associated: Vec<usize>,
    #[cfg(feature = "compiler")]
    pub layout: Option<CodeLayout>,
}
pub(crate) enum SectionData<Bytes> {
    Initialized(Bytes),
    ZeroFill(usize),
}

impl<Bytes> SectionData<Bytes> {
    pub(crate) fn as_ref(&self) -> SectionData<&Bytes> {
        match self {
            Self::Initialized(bytes) => SectionData::Initialized(bytes),
            Self::ZeroFill(length) => SectionData::ZeroFill(*length),
        }
    }

    pub(crate) fn map<Output>(self, map: impl FnOnce(Bytes) -> Output) -> SectionData<Output> {
        match self {
            Self::Initialized(bytes) => SectionData::Initialized(map(bytes)),
            Self::ZeroFill(length) => SectionData::ZeroFill(length),
        }
    }
}

impl<Bytes> Section<Bytes> {
    pub(crate) fn initialized(self) -> Section<SectionData<Bytes>> {
        self.map_bytes(SectionData::Initialized)
    }

    pub(crate) fn map_bytes<Output>(self, map: impl FnOnce(Bytes) -> Output) -> Section<Output> {
        let Self {
            name, bytes, flags, relocations, associated,
            #[cfg(feature = "compiler")]
            layout,
        } = self;
        Section {
            name, bytes: map(bytes), flags, relocations, associated,
            #[cfg(feature = "compiler")]
            layout,
        }
    }
}

pub(crate) trait ReadSection: Sized {
    fn from_coff(source: &ObjectBytes, bytes: &[u8]) -> Self;
    fn from_generated_bytes(bytes: Vec<u8>) -> Self;
    fn from_generated(object: Object) -> Object<Self> {
        let Object { name, kind, sections, symbols, imports, archive, stack } = object;
        let sections = sections.into_iter()
            .map(|section| section.map_bytes(|data| data.map(Self::from_generated_bytes)))
            .collect();
        Object { name, kind, sections, symbols, imports, archive, stack }
    }
}

impl ReadSection for Vec<u8> {
    fn from_coff(_: &ObjectBytes, bytes: &[u8]) -> Self { bytes.to_vec() }

    fn from_generated_bytes(bytes: Vec<u8>) -> Self { bytes }
    fn from_generated(object: Object) -> Object<Self> { object }
}

// The report only needs the original logical length for section layout.
impl ReadSection for usize {
    fn from_coff(_: &ObjectBytes, bytes: &[u8]) -> Self { bytes.len() }

    fn from_generated_bytes(bytes: Vec<u8>) -> Self { bytes.len() }
}

pub(crate) enum LinkSectionBytes<'a> {
    Captured(ObjectBytes),
    Owned(Vec<u8>),
    Borrowed(&'a [u8]),
}

impl ReadSection for LinkSectionBytes<'_> {
    fn from_coff(source: &ObjectBytes, bytes: &[u8]) -> Self {
        if bytes.is_empty() {
            return Self::Borrowed(&[]);
        }
        // The COFF reader validated this range in the original snapshot.
        let start = bytes.as_ptr().addr() - source.as_ptr().addr();
        Self::Captured(source.slice(start..start + bytes.len()))
    }

    fn from_generated_bytes(bytes: Vec<u8>) -> Self { Self::Owned(bytes) }
}

impl AsRef<[u8]> for LinkSectionBytes<'_> {
    fn as_ref(&self) -> &[u8] {
        match self {
            Self::Captured(bytes) => bytes,
            Self::Owned(bytes) => bytes,
            Self::Borrowed(bytes) => bytes,
        }
    }
}

#[derive(Clone)]
pub(crate) struct Definition {
    pub name: String,
    pub section: usize,
    pub value: u32,
    pub function: bool,
}

pub(crate) struct Symbol {
    pub definition: Definition,
    pub contract: Vec<u8>,
}
pub(crate) enum Target {
    Symbol(String),
    Section(usize, u32),
    Import(Import),
}
// COFF stack recovery borrows the offset at the start of each owning record.
#[repr(C)]
pub(crate) struct Relocation {
    pub offset: usize,
    pub kind: u16,
    pub target: Target,
}
pub(crate) struct ResourceBinding {
    pub prefix: String,
    pub types: u32,
    pub programs: u32,
    pub abi: Vec<u8>,
    pub code: Vec<String>,
}
pub(crate) struct Archive {
    pub bytes: ObjectBytes,
    pub libraries: Vec<String>,
    pub exports: Vec<String>,
    pub resources: Option<ResourceBinding>,
}


#[cfg(feature = "compiler")]
#[repr(C)]
pub(crate) struct EntryArchive {
    bytes: *mut u8,
    length: usize,
    error: static_library::ArchiveError,
}

#[cfg(feature = "compiler")]
impl EntryArchive {
    pub(crate) fn finish(self, exports: Vec<String>, runtime: bool) -> Result<Archive> {
        // The B archive writer transfers the initialized process-heap buffer.
        let bytes = unsafe { crate::file_bytes::FileBytes::from_heap(self.bytes, self.length) };
        self.error.check()?;
        let libraries = if runtime { vec![RUNTIME_LINK_INPUT.into()] } else { Vec::new() };
        Ok(Archive { bytes: ObjectBytes::captured(bytes), libraries, exports, resources: None })
    }
}

/// Execution participation carried by a compiled module's public interface.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub(crate) enum Requirement {
    #[default]
    Invocation,
    Domain,
    Host,
}

#[derive(Clone)]
pub(crate) enum Kind {
    Module {
        interface: Arc<str>,
        requirements: Arc<BTreeMap<String, Requirement>>,
        stack_bytes: u32,
    },
    Application {
        stack_bytes: u32,
    },
    Library {
        prefix: String,
        header: String,
        binding: String,
    },
}
pub struct Object<Bytes = Vec<u8>> {
    pub(crate) name: String,
    pub(crate) kind: Kind,
    pub(crate) sections: Vec<Section<SectionData<Bytes>>>,
    pub(crate) symbols: Vec<Symbol>,
    pub(crate) imports: std::collections::BTreeMap<String, Vec<u8>>,
    pub(crate) archive: Option<Archive>,
    pub(crate) stack: Vec<stack::Frame>,
}
impl Object {
    pub fn stack_report(&self, budget: Option<u64>) -> String {
        let runtime = self.archive.as_ref().and_then(|archive| archive.resources.as_ref()).is_some()
            || matches!(self.kind, Kind::Library { .. });
        stack::report(&self.name, &self.stack, crate::ir::dataflow::Span::field(&self.symbols, |symbol| &symbol.definition),
            &self.sections, budget, None, runtime, crate::resource::RUNTIME_LIBRARY)
    }
    pub fn write(&self, path: &Path) -> Result<()> {
        if let Some(parent) = path.parent() {
            crate::file_bytes::create_dir_all(parent)?;
        }
        crate::file_bytes::write(path, &self.coff_bytes()?)?;
        Ok(())
    }
    pub(crate) fn coff_bytes(&self) -> Result<Vec<u8>> {
        coff::encode(self)
    }
    pub fn read(path: &Path) -> Result<Self> {
        coff::decode(&ObjectBytes::read(path)?, ReadMode::Full)
    }
    pub(crate) fn build_bytes(&self, inputs: &[u8]) -> Result<Vec<u8>> {
        coff::encode_build(self, Some(inputs))
    }
    pub fn name(&self) -> &str {
        &self.name
    }
}

#[cfg(feature = "compiler")]
pub use coff::facts::{CodeSelection, code_facts, code_facts_with_observations, source_facts};

#[cfg(feature = "compiler")]
impl Object {
    /// Captures original generated code ranges as independent material, without compiling code.
    /// This request borrows the original payloads through the physical COFF binding plan.
    /// Executable object metadata and the attached runtime archive are outside this capture.
    /// Capture returns an error if a code section lacks its original producer layout.
    pub fn code_observations(&self) -> Result<Vec<u8>> {
        coff::facts::capture(self)
    }
}

#[cfg(feature = "compiler")]
pub(crate) use emission::{application_code, module_code};

#[cfg(feature = "compiler")]
mod emission {
    use super::*;
    use crate::{ir::Scalar, native::{NativeCode, NativeSymbol}};
    use std::slice;

    pub(crate) struct EmittedFunctions {
        pub(crate) sections: Vec<Section<SectionData<Vec<u8>>>>,
        pub(crate) positions: BTreeMap<String, (usize, u32)>,
        pub(crate) stack: Vec<Frame>,
        pub(crate) factory_entries: Vec<Relocation>,
        pub(crate) stack_bytes: u32,
        first_factory_frame: usize,
    }

    impl EmittedFunctions {
        pub(crate) fn factory_symbols(&self) -> impl Iterator<Item = Symbol> + '_ {
            let start = self.first_factory_frame;
            self.stack[start..start + self.factory_entries.len()].iter().map(|frame| {
                let (section, value) = self.positions[&frame.name];
                Symbol {
                    definition: Definition { name: frame.name.clone(), section, value, function: true },
                    contract: Vec::new(),
                }
            })
        }
    }

    pub(crate) fn application_code(
        native: NativeCode,
        defined: Vec<(String, NativeCode)>,
        factory_entry_count: usize,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
        name: &str,
    ) -> Result<EmittedFunctions> {
        functions(Some((name.into(), native)), defined, factory_entry_count, imports, prefix)
    }

    pub(crate) fn module_code(
        defined: Vec<(String, NativeCode)>,
        factory_entry_count: usize,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
    ) -> Result<EmittedFunctions> {
        functions(None, defined, factory_entry_count, imports, prefix)
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct BindingBytes { bytes: *const u8, length: usize }

    impl BindingBytes {
        const EMPTY: Self = Self { bytes: ptr::null(), length: 0 };
        fn string(value: &str) -> Self { Self { bytes: value.as_ptr(), length: value.len() } }
        unsafe fn text<'a>(self) -> &'a str {
            if self.length == 0 { return ""; }
            unsafe { std::str::from_utf8_unchecked(slice::from_raw_parts(self.bytes, self.length)) }
        }
    }

    #[repr(u32)]
    enum NativeTargetKind { Print = 0, External = 1, Function = 2 }

    #[repr(C)]
    struct EmittedInputRelocation {
        offset: usize,
        kind: NativeTargetKind,
        scalar: u32,
        first: BindingBytes,
        second: BindingBytes,
    }

    #[repr(C)]
    struct EmittedInputCall {
        offset: usize,
        direct: u32,
        reserved: u32,
    }

    #[repr(C)]
    struct EmittedFunctionInput {
        name: BindingBytes,
        code: *mut u8,
        function_end: u64,
        stack_bytes: u32,
        entry: u32,
        reloc_start: usize,
        reloc_count: usize,
        call_start: usize,
        call_count: usize,
    }

    #[repr(C)]
    struct EmitObjectInput {
        functions: *const EmittedFunctionInput,
        function_count: usize,
        factory_count: usize,
        application: u32,
        reserved: u32,
        relocations: *const EmittedInputRelocation,
        calls: *const EmittedInputCall,
        imports: *const BindingBytes,
        import_count: usize,
        prefix: BindingBytes,
        runtime: BindingBytes,
    }

    #[repr(u32)]
    #[expect(dead_code, reason = "B emitter produces these statuses")]
    enum EmitObjectStatus { Ready = 0, FunctionEndOverflow = 1, MissingFunction = 2 }

    #[repr(u32)]
    #[expect(dead_code, reason = "B emitter produces these section kinds")]
    enum EmittedSectionKind { InputText = 0, InputXdata = 1, GeneratedText = 2, GeneratedPdata = 3, GeneratedXdata = 4 }

    #[repr(u32)]
    #[expect(dead_code, reason = "B emitter produces these relocation targets")]
    enum EmittedRelocTarget { Section = 0, Symbol = 1, Import = 2 }

    #[repr(C)]
    struct EmittedRelocation {
        section: usize,
        offset: usize,
        kind: u16,
        reserved: u16,
        target: EmittedRelocTarget,
        target_section: usize,
        dll: BindingBytes,
        name: BindingBytes,
    }

    #[repr(C)]
    struct EmittedSection {
        kind: EmittedSectionKind,
        flags: u32,
        source_index: usize,
        bytes: *const u8,
        length: usize,
        pdata: usize,
        xdata: usize,
        has_associated: u32,
        layout_kind: u32,
        layout_scalar: u32,
        reserved: u32,
    }

    #[repr(u32)]
    #[expect(dead_code, reason = "B emitter produces these frame kinds")]
    enum EmittedFrameKind { Startup = 0, Entry = 1, Defined = 2, PrintHelper = 3, ThunkHelper = 4 }

    #[repr(C)]
    struct EmittedFrame {
        kind: EmittedFrameKind,
        local: u32,
        section: usize,
        source_index: usize,
        call_start: usize,
        call_count: usize,
    }

    #[repr(C)]
    struct EmittedCall {
        relocation: usize,
        kind: u32,
        reserved: u32,
    }

    #[repr(C)]
    struct EmittedFactory {
        offset: usize,
        kind: u16,
        reserved: u16,
        pad: u32,
        section: usize,
    }

    #[repr(C)]
    struct EmittedObject {
        status: EmitObjectStatus,
        stack_bytes: u32,
        first_factory_frame: usize,
        main_section: usize,
        has_main: u32,
        reserved: u32,
        missing_function: BindingBytes,
        sections: *const EmittedSection,
        section_count: usize,
        relocations: *const EmittedRelocation,
        relocation_count: usize,
        frames: *const EmittedFrame,
        frame_count: usize,
        calls: *const EmittedCall,
        call_count: usize,
        factories: *const EmittedFactory,
        factory_count: usize,
        owner: *mut c_void,
    }

    struct OwnedEmittedObject(EmittedObject);
    impl Drop for OwnedEmittedObject {
        fn drop(&mut self) {
            unsafe { release_emitted_object(self.0.owner); }
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.object_emit::emit_native_object"]
        fn emit_native_object(input: EmitObjectInput) -> EmittedObject;
        #[link_name = "bootstrap.object_emit::release_emitted_object"]
        fn release_emitted_object(owner: *mut c_void);
    }

    fn scalar_from_code(code: u32) -> Scalar {
        match code {
            0 => Scalar::F32, 1 => Scalar::U32, 2 => Scalar::I32, 3 => Scalar::Bool,
            4 => Scalar::U64, 5 => Scalar::I64, 6 => Scalar::F64,
            7 => Scalar::U8, 8 => Scalar::I8, 9 => Scalar::U16, _ => Scalar::I16,
        }
    }

    fn functions(
        native: Option<(String, NativeCode)>,
        defined: Vec<(String, NativeCode)>,
        factory_entry_count: usize,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
    ) -> Result<EmittedFunctions> {
        let application = u32::from(native.is_some());
        let mut all = Vec::with_capacity(usize::from(native.is_some()) + defined.len());
        if let Some(entry) = native { all.push(entry); }
        all.extend(defined);

        let mut input_funcs = Vec::with_capacity(all.len());
        let mut input_relocs = Vec::new();
        let mut input_calls = Vec::new();
        let mut reloc_origins = Vec::new();
        for (func_index, (name, code)) in all.iter_mut().enumerate() {
            let reloc_start = input_relocs.len();
            for (reloc_index, rel) in code.relocations.iter().enumerate() {
                let (kind, scalar, first, second) = match &rel.target {
                    NativeSymbol::Print(s) => (NativeTargetKind::Print, *s as u32, BindingBytes::EMPTY, BindingBytes::EMPTY),
                    NativeSymbol::External(ext) => (
                        NativeTargetKind::External, 0,
                        BindingBytes::string(&ext.library), BindingBytes::string(&ext.symbol),
                    ),
                    NativeSymbol::Function(target) => (
                        NativeTargetKind::Function, 0, BindingBytes::string(target), BindingBytes::EMPTY,
                    ),
                };
                input_relocs.push(EmittedInputRelocation { offset: rel.offset, kind, scalar, first, second });
                reloc_origins.push((func_index, reloc_index));
            }
            let call_start = input_calls.len();
            for call in &code.calls {
                let (offset, direct) = match *call { Some(offset) => (offset, 1), None => (0, 0) };
                input_calls.push(EmittedInputCall { offset, direct, reserved: 0 });
            }
            input_funcs.push(EmittedFunctionInput {
                name: BindingBytes::string(name),
                code: code.bytes.as_mut_ptr(),
                function_end: code.function_end as u64,
                stack_bytes: code.stack_bytes,
                entry: u32::from(application != 0 && func_index == 0),
                reloc_start,
                reloc_count: code.relocations.len(),
                call_start,
                call_count: code.calls.len(),
            });
        }
        let import_names: Vec<BindingBytes> = imports.keys().map(|name| BindingBytes::string(name)).collect();
        let input = EmitObjectInput {
            functions: input_funcs.as_ptr(),
            function_count: input_funcs.len(),
            factory_count: factory_entry_count,
            application,
            reserved: 0,
            relocations: input_relocs.as_ptr(),
            calls: input_calls.as_ptr(),
            imports: import_names.as_ptr(),
            import_count: import_names.len(),
            prefix: BindingBytes::string(prefix),
            runtime: BindingBytes::string(crate::resource::RUNTIME_LIBRARY),
        };
        let owned = OwnedEmittedObject(unsafe { emit_native_object(input) });
        let emitted = &owned.0;
        match emitted.status {
            EmitObjectStatus::Ready => {}
            EmitObjectStatus::FunctionEndOverflow => return Err(u32::try_from(u64::MAX).unwrap_err().into()),
            EmitObjectStatus::MissingFunction => {
                let name = unsafe { emitted.missing_function.text() };
                return Err(format!("缺少模块函数接口 {name}").into());
            }
        }

        let b_sections = if emitted.section_count == 0 { &[] }
            else { unsafe { slice::from_raw_parts(emitted.sections, emitted.section_count) } };
        let b_relocations = if emitted.relocation_count == 0 { &[] }
            else { unsafe { slice::from_raw_parts(emitted.relocations, emitted.relocation_count) } };
        let b_frames = if emitted.frame_count == 0 { &[] }
            else { unsafe { slice::from_raw_parts(emitted.frames, emitted.frame_count) } };
        let b_calls = if emitted.call_count == 0 { &[] }
            else { unsafe { slice::from_raw_parts(emitted.calls, emitted.call_count) } };
        let b_factories = if emitted.factory_count == 0 { &[] }
            else { unsafe { slice::from_raw_parts(emitted.factories, emitted.factory_count) } };

        let mut sections = Vec::with_capacity(b_sections.len());
        for sec in b_sections {
            let (name, bytes) = match sec.kind {
                EmittedSectionKind::InputText => (".text", std::mem::take(&mut all[sec.source_index].1.bytes)),
                EmittedSectionKind::InputXdata => (".xdata", std::mem::take(&mut all[sec.source_index].1.unwind)),
                EmittedSectionKind::GeneratedText => (".text", unsafe { slice::from_raw_parts(sec.bytes, sec.length) }.to_vec()),
                EmittedSectionKind::GeneratedPdata => (".pdata", unsafe { slice::from_raw_parts(sec.bytes, sec.length) }.to_vec()),
                EmittedSectionKind::GeneratedXdata => (".xdata", unsafe { slice::from_raw_parts(sec.bytes, sec.length) }.to_vec()),
            };
            let layout = match sec.layout_kind {
                1 => {
                    let code = &mut all[sec.source_index].1;
                    code.tail_regions.take().map(|tails| CodeLayout::Function {
                        tails,
                        references: std::mem::take(&mut code.tail_references),
                        sources: std::mem::replace(&mut code.sources, crate::native::CodeSources::Unavailable),
                    })
                }
                2 => Some(CodeLayout::Startup),
                3 => Some(CodeLayout::Print(scalar_from_code(sec.layout_scalar))),
                4 => Some(CodeLayout::ImportThunk),
                _ => None,
            };
            let associated = if sec.has_associated != 0 { vec![sec.pdata, sec.xdata] } else { Vec::new() };
            sections.push(Section {
                name: name.into(), bytes: SectionData::Initialized(bytes), flags: sec.flags,
                relocations: Vec::new(), associated, layout,
            });
        }
        for rel in b_relocations {
            let target = match rel.target {
                EmittedRelocTarget::Section => Target::Section(rel.target_section, 0),
                EmittedRelocTarget::Symbol => Target::Symbol(unsafe { rel.name.text() }.to_owned()),
                EmittedRelocTarget::Import => Target::Import(Import {
                    dll: unsafe { rel.dll.text() }.to_owned(),
                    name: unsafe { rel.name.text() }.to_owned(),
                }),
            };
            sections[rel.section].relocations.push(Relocation { offset: rel.offset, kind: rel.kind, target });
        }
        let mut positions = BTreeMap::new();
        let mut stack = Vec::with_capacity(b_frames.len());
        for frame in b_frames {
            let name = match frame.kind {
                EmittedFrameKind::Startup => "mainCRTStartup".into(),
                EmittedFrameKind::Entry => format!("entry {}", all[frame.source_index].0),
                EmittedFrameKind::Defined => {
                    let name = all[frame.source_index].0.clone();
                    positions.insert(name.clone(), (frame.section, 0));
                    name
                }
                EmittedFrameKind::PrintHelper | EmittedFrameKind::ThunkHelper => {
                    let (f, r) = reloc_origins[frame.source_index];
                    format!("{:?}", all[f].1.relocations[r].target)
                }
            };
            let calls = b_calls[frame.call_start..frame.call_start + frame.call_count].iter().map(|call| match call.kind {
                0 => Call::Reference { relocation: call.relocation, tail: false },
                1 => Call::Reference { relocation: call.relocation, tail: true },
                _ => Call::Indirect,
            }).collect();
            stack.push(Frame { name, coff: Some((frame.section, 0)), local: frame.local, calls });
        }
        if emitted.has_main != 0 {
            positions.entry("main".into()).or_insert((emitted.main_section, 0));
        }
        let factory_entries = b_factories.iter().map(|entry| Relocation {
            offset: entry.offset, kind: entry.kind, target: Target::Section(entry.section, 0),
        }).collect();
        Ok(EmittedFunctions {
            sections, positions, stack, factory_entries,
            stack_bytes: emitted.stack_bytes, first_factory_frame: emitted.first_factory_frame,
        })
    }
}
