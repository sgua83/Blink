//! 编译完成的 Windows x64 COFF 目标文件；机器码、重定位及运行库依赖在编译阶段确定。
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
use crate::file_bytes::FileBytes;
use std::{collections::BTreeMap, ffi::c_void, ops::{Deref, Range}, path::Path, ptr::{self, NonNull}, sync::Arc};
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
    error: ArchiveError,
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

fn has_signature(bytes: &[u8]) -> bool {
    unsafe { archive_has_signature(bytes.as_ptr(), bytes.len()) }
}

pub enum Input {
    Object(Object),
    Library(Library),
}
impl Input {
    pub fn read(path: &Path) -> Result<Self> {
        ObjectBytes::read(path)?.decode_input(ReadMode::Full, Self::Object, Self::Library)
    }
    /// 编译导入已有模块接口；不重编库成员。
    pub fn objects(self) -> Result<Vec<Object>> {
        match self {
            Self::Object(object) => Ok(vec![object]),
            Self::Library(library) => (0..library.member_count())
                .filter_map(|index| {
                    let member=library.member(index);
                    (member.available!=0).then(|| {
                        let (name,bytes)=library.member_bytes(member.member);
                        member_object(name, &bytes, library.native, ReadMode::Full)
                    })
                }).collect(),
        }
    }
}
/// The compiled declarations and contracts consumed by source compilation.
pub struct CompiledInterface {
    pub(crate) name: String,
    pub(crate) kind: Kind,
    pub(crate) definitions: BTreeMap<String, Vec<u8>>,
}

impl CompiledInterface {
    /// Reads source-facing interfaces in the original COFF input order.
    pub fn read(path: &Path) -> Result<Vec<Self>> {
        let bytes = FileBytes::read_path(path)?;
        if !has_signature(&bytes) {
            return Ok(vec![read_interface(&bytes)?]);
        }
        let members = list_archive_members(&bytes)?;
        let mut interfaces = Vec::with_capacity(members.as_slice().len());
        for member in members.as_slice() {
            interfaces.push(read_member_interface(
                member.name.validated_name(&bytes), member.body.bytes(&bytes),
            )?);
        }
        Ok(interfaces)
    }
}

fn read_interface(bytes: &[u8]) -> Result<CompiledInterface> {
    let (name, kind, definitions) = coff::Reader::new(bytes)?.interface()?;
    Ok(CompiledInterface { name, kind, definitions })
}

fn read_member_interface(name: &str, bytes: &[u8]) -> Result<CompiledInterface> {
    read_interface(bytes).map_err(|error| format!("静态库成员 {name}：{error}").into())
}

#[derive(Clone)]
enum Storage {
    Captured(Arc<FileBytes>),
    Generated(Arc<Vec<u8>>),
}

// The original snapshot owns storage. Each consumer holds the range it reads.
#[derive(Clone)]
pub(crate) struct ObjectBytes {
    storage: Storage,
    range: Range<usize>,
}

impl ObjectBytes {
    pub(crate) fn read(path: &Path) -> Result<Self> {
        Ok(Self::captured(FileBytes::read_path(path)?))
    }

    pub(crate) fn read_optional(path: &Path) -> std::io::Result<Option<Self>> {
        FileBytes::read_optional_path(path).map(|bytes| bytes.map(Self::captured))
    }

    pub(crate) fn captured(bytes: FileBytes) -> Self {
        let range = 0..bytes.len();
        Self { storage: Storage::Captured(Arc::new(bytes)), range }
    }

    pub(crate) fn decode_input<Bytes: ReadSection, Output>(
        self,
        mode: ReadMode,
        object: impl FnOnce(Object<Bytes>) -> Output,
        library: impl FnOnce(Library) -> Output,
    ) -> Result<Output> {
        if has_signature(&self) {
            Ok(library(Library::decode(self, false)?))
        } else {
            Ok(object(coff::decode(&self, mode)?))
        }
    }

    pub(super) fn generated(bytes: Vec<u8>) -> Self {
        let range = 0..bytes.len();
        Self { storage: Storage::Generated(Arc::new(bytes)), range }
    }

    pub(super) fn slice(&self, range: Range<usize>) -> Self {
        let start = self.range.start;
        Self { storage: self.storage.clone(), range: start + range.start..start + range.end }
    }
}

impl Deref for ObjectBytes {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        let bytes: &[u8] = match &self.storage {
            Storage::Captured(bytes) => bytes,
            Storage::Generated(bytes) => bytes,
        };
        &bytes[self.range.clone()]
    }
}

impl AsRef<[u8]> for ObjectBytes {
    fn as_ref(&self) -> &[u8] { self }
}

fn member_object<Bytes: ReadSection>(name: &str, bytes: &ObjectBytes, native: bool, mode: ReadMode) -> Result<Object<Bytes>> {
    (if native {coff::Reader::new(bytes)?.native(name)} else {coff::decode(bytes, mode)})
        .map_err(|error|format!("静态库成员 {name}：{error}").into())
}
pub struct Library {
    directory: NonNull<std::ffi::c_void>,
    bytes: ObjectBytes,
    native: bool,
}
impl Library {
    pub(crate) fn interfaces(&self) -> impl Iterator<Item = Result<CompiledInterface>> + '_ {
        (0..self.member_count()).filter_map(move |index| {
            let member = self.member(index);
            (member.available != 0).then(|| {
                let member = member.member;
                read_member_interface(member.name.validated_name(&self.bytes), member.body.bytes(&self.bytes))
            })
        })
    }
}

// The compiler moves this unique directory into its native worker. B keeps
// only CRT allocations and immutable input ranges; mutation requires &mut Self.
unsafe impl Send for Library {}
impl Drop for Library {
    fn drop(&mut self) { unsafe {library_destroy(self.directory.as_ptr());} }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveRange { start: usize, length: usize }
impl ArchiveRange {
    fn range(self) -> Range<usize> { self.start..self.start + self.length }
    fn bytes<'a>(&self, bytes: &'a [u8]) -> &'a [u8] { &bytes[self.range()] }
    fn validated_name<'a>(&self, bytes: &'a [u8]) -> &'a str {
        // B hands off this name only after the UTF-8 receiver accepts it.
        unsafe { std::str::from_utf8_unchecked(self.bytes(bytes)) }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadMember { name: ArchiveRange, body: ArchiveRange }
#[repr(u32)]
#[derive(Clone, Copy)]
enum ArchiveReadError {
    None, Truncated, Header, Decimal, MissingDirectory, ZeroIndex,
    IndexRange, StringOffset, UnterminatedString, UnterminatedName, MemberOffset, Receiver, Allocation, Signature,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadResult { error: ArchiveReadError, at: usize, invalid_name: ArchiveRange }
#[repr(C)]
struct ArchiveMemberList { members: *mut ArchiveReadMember, count: usize, read: ArchiveReadResult }
impl ArchiveMemberList {
    fn as_slice(&self) -> &[ArchiveReadMember] {
        if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.members, self.count) } }
    }
}
impl Drop for ArchiveMemberList {
    fn drop(&mut self) { unsafe { release_member_list(self.members); } }
}
#[repr(C)]
struct ArchiveLoad {
    library: *mut std::ffi::c_void,
    read: ArchiveReadResult,
}
unsafe extern "C" {
    #[link_name = "bootstrap.archive::has_signature"]
    fn archive_has_signature(bytes: *const u8, length: usize) -> bool;
    #[link_name = "bootstrap.archive::load"]
    fn archive_load(bytes: *const u8, length: usize, recognized: bool) -> ArchiveLoad;
    #[link_name = "bootstrap.archive::list_members"]
    fn archive_list_members(bytes: *const u8, length: usize) -> ArchiveMemberList;
    #[link_name = "bootstrap.archive::release_member_list"]
    fn release_member_list(members: *mut ArchiveReadMember);
    #[link_name="bootstrap.archive::library_member_count"]
    fn library_member_count(library:*mut std::ffi::c_void)->usize;
    #[link_name="bootstrap.archive::library_member"]
    fn library_member(library:*mut std::ffi::c_void,index:usize)->ArchiveMemberState;
    #[link_name="bootstrap.archive::library_take"]
    fn library_take(library:*mut std::ffi::c_void,name:*const u8,length:usize)->ArchiveSelection;
    #[link_name="bootstrap.archive::library_destroy"]
    fn library_destroy(library:*mut std::ffi::c_void);
}
#[repr(C)]
struct ArchiveMemberState {member:ArchiveReadMember,available:u32}
#[repr(C)]
struct ArchiveSelection {member:ArchiveReadMember,result:u32}

fn archive_read_result(bytes: &[u8], result: ArchiveReadResult) -> Result<()> {
    if matches!(result.error, ArchiveReadError::Receiver) && result.invalid_name.length > 0 {
        return Err(std::str::from_utf8(result.invalid_name.bytes(bytes)).unwrap_err().into());
    }
    let message=match result.error {
        ArchiveReadError::None => return Ok(()),
        ArchiveReadError::Truncated => "静态库被截断",
        ArchiveReadError::Header => "静态库成员头错误",
        ArchiveReadError::Decimal => "静态库十进制成员大小或名称偏移错误",
        ArchiveReadError::MissingDirectory => "COFF 静态库缺少第二链接成员",
        ArchiveReadError::ZeroIndex => "静态库成员索引为零",
        ArchiveReadError::IndexRange => "静态库成员索引越界",
        ArchiveReadError::StringOffset => "静态库字符串偏移错误",
        ArchiveReadError::UnterminatedString => "静态库字符串未终止",
        ArchiveReadError::UnterminatedName => "静态库成员名未终止",
        ArchiveReadError::MemberOffset => "静态库成员偏移超出 COFF 格式",
        ArchiveReadError::Receiver => "静态库输出接收失败",
        ArchiveReadError::Signature => "COFF 静态库签名错误",
        ArchiveReadError::Allocation => return Err("静态库目录内存分配失败".into()),
    };
    Err(format!("{message}（归档字节偏移 {}）",result.at).into())
}
impl Library {
    pub(crate) fn native(bytes:ObjectBytes)->Result<Self> {
        Self::decode(bytes, true)
    }
    fn decode(bytes: ObjectBytes, native: bool) -> Result<Self> {
        // File input passed archive classification. The embedded range arrives from its COFF section.
        let recognized = !native;
        let result = unsafe { archive_load(bytes.as_ptr(), bytes.len(), recognized) };
        archive_read_result(&bytes, result.read)?;
        // Successful load transfers the directory while the original bytes stay owned here.
        let directory = unsafe { NonNull::new_unchecked(result.library) };
        Ok(Self { directory, bytes, native })
    }
    fn member_count(&self)->usize {unsafe{library_member_count(self.directory.as_ptr())}}
    fn member(&self,index:usize)->ArchiveMemberState {unsafe{library_member(self.directory.as_ptr(),index)}}
    fn member_bytes(&self,member:ArchiveReadMember)->(&str,ObjectBytes) {
        (member.name.validated_name(&self.bytes),self.bytes.slice(member.body.range()))
    }
    pub(crate) fn extract<Bytes: ReadSection>(&mut self, symbol: &str, stack_output: bool) -> Result<Option<Object<Bytes>>> {
        let selected=unsafe{library_take(self.directory.as_ptr(),symbol.as_ptr(),symbol.len())};
        match selected.result {
            0=>return Ok(None),
            1=>{},
            _=>return Err("静态库目录未指向对象成员".into()),
        }
        let (name,bytes)=self.member_bytes(selected.member);
        let object=member_object(name, &bytes, self.native, ReadMode::Link { stack: stack_output })?;
        if !matches!(object.kind,Kind::Module{..}) {
            return Err(format!("静态库成员 {name} 不是独立模块").into());
        }
        Ok(Some(object))
    }
}
#[repr(u32)]
pub(super) enum ArchiveError {
    None, MemberField, MemberOffset, SymbolCount, MemberCount, MemberIndex, Allocation, Source,
}
impl ArchiveError {
    pub(super) fn check(self) -> Result<()> {
        match self {
            ArchiveError::None => Ok(()),
            ArchiveError::MemberField => Err("静态库成员头字段超出 COFF 格式".into()),
            ArchiveError::MemberOffset => Err("静态库成员偏移超出 COFF u32 范围".into()),
            ArchiveError::SymbolCount => Err("静态库符号数量超出 COFF u32 范围".into()),
            ArchiveError::MemberCount => Err("静态库成员数量超出 COFF u32 范围".into()),
            ArchiveError::MemberIndex => Err("静态库符号的成员编号超出 COFF u16 范围".into()),
            ArchiveError::Allocation => Err("静态库写出内存分配失败".into()),
            ArchiveError::Source => Err("静态库成员生成失败".into()),
        }
    }
}

fn list_archive_members(source: &[u8]) -> Result<ArchiveMemberList> {
    let list = unsafe { archive_list_members(source.as_ptr(), source.len()) };
    archive_read_result(source, list.read)?;
    Ok(list)
}

/// 将已编译模块保存为标准 COFF 静态库；原对象字节保持。
pub fn archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    coff::file_archive(inputs, path, false)
}

/// Publish the compiled modules and native import members for static host linking.
pub fn host_archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    coff::file_archive(inputs, path, true)
}
