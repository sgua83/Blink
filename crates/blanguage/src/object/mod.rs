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
use std::{collections::BTreeMap, ffi::c_void, mem, path::Path, ptr, sync::Arc};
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
    use crate::native::{NativeCode, NativeSymbol};

    #[repr(C)]
    struct RuntimeFunctionFields {
        begin: u32,
        end: u32,
        unwind: u32,
        relocation: u32,
    }

    #[repr(C)]
    pub(crate) struct NativeFunctionPlan {
        text_flags: u32,
        unwind_flags: u32,
        pdata: usize,
        xdata: usize,
        fields: RuntimeFunctionFields,
    }

    pub(crate) fn append_sections(
        sections: &mut Vec<Section>,
        bytes: Vec<u8>,
        unwind: Option<Vec<u8>>,
        record: [u8; 12],
        plan: NativeFunctionPlan,
        layout: Option<CodeLayout>,
    ) -> usize {
        let text = sections.len();
        sections.push(Section {
            name: ".text".into(), bytes, flags: plan.text_flags,
            relocations: Vec::new(), associated: Vec::new(), layout,
        });
        if let Some(unwind) = unwind {
            sections[text].associated = vec![plan.pdata, plan.xdata];
            let fields = plan.fields;
            sections.push(Section {
                name: ".pdata".into(), bytes: record.to_vec(), flags: plan.unwind_flags,
                relocations: [(fields.begin, text), (fields.end, text), (fields.unwind, plan.xdata)].into_iter()
                    .map(|(offset, section)| Relocation {
                        offset: offset as usize,
                        kind: fields.relocation as u16,
                        target: Target::Section(section, 0),
                    }).collect(),
                associated: Vec::new(), layout: None,
            });
            sections.push(Section {
                name: ".xdata".into(), bytes: unwind, flags: plan.unwind_flags,
                relocations: Vec::new(), associated: Vec::new(), layout: None,
            });
        }
        text
    }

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
    struct NativeTargetName { bytes: *const u8, length: usize }

    impl NativeTargetName {
        const EMPTY: Self = Self { bytes: ptr::null(), length: 0 };

        fn string(value: &str) -> Self {
            Self { bytes: value.as_ptr(), length: value.len() }
        }

        unsafe fn text<'a>(self) -> &'a str {
            unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length)) }
        }
    }

    #[repr(C)]
    struct NativeTargetKey { first: NativeTargetName, second: NativeTargetName }

    #[repr(C)]
    struct HelperStorage {
        code: *mut u8,
        unwind: *mut u8,
        record: *mut u8,
    }

    #[repr(C)]
    struct HelperPatch {
        offset: usize,
        relocation: u32,
        target: u32,
        tail: u32,
        section: usize,
        dll: NativeTargetName,
        name: NativeTargetName,
    }

    #[repr(C)]
    struct HelperHost {
        reserve: unsafe extern "C" fn(*mut c_void, u32, u32) -> HelperStorage,
        patch: unsafe extern "C" fn(*mut c_void, HelperPatch),
    }

    #[repr(C)]
    struct HelperShape {
        code: u32,
        unwind: u32,
        local: u32,
        sections: NativeFunctionPlan,
    }

    #[derive(Default)]
    struct GeneratedCode {
        bytes: Vec<u8>,
        unwind: Vec<u8>,
        record: [u8; 12],
        relocations: Vec<Relocation>,
        calls: Vec<Call>,
    }

    impl GeneratedCode {
        fn publish(
            mut self,
            sections: &mut Vec<Section>,
            frames: &mut Vec<Frame>,
            name: String,
            layout: CodeLayout,
            shape: HelperShape,
        ) {
            unsafe {
                self.bytes.set_len(shape.code as usize);
                self.unwind.set_len(shape.unwind as usize);
            }
            let unwind = (shape.unwind != 0).then_some(self.unwind);
            let text = append_sections(sections, self.bytes, unwind, self.record, shape.sections, Some(layout));
            sections[text].relocations = self.relocations;
            frames.push(Frame { name, coff: Some((text, 0)), local: shape.local, calls: self.calls });
        }
    }

    unsafe extern "C" fn reserve_generated(context: *mut c_void, code: u32, unwind: u32) -> HelperStorage {
        let output = unsafe { &mut *context.cast::<GeneratedCode>() };
        output.bytes = Vec::with_capacity(code as usize);
        output.unwind = Vec::with_capacity(unwind as usize);
        HelperStorage {
            code: output.bytes.as_mut_ptr(), unwind: output.unwind.as_mut_ptr(),
            record: output.record.as_mut_ptr(),
        }
    }

    unsafe extern "C" fn store_generated_patch(context: *mut c_void, patch: HelperPatch) {
        let output = unsafe { &mut *context.cast::<GeneratedCode>() };
        let target = if patch.target == 0 {
            Target::Section(patch.section, 0)
        } else {
            Target::Import(Import {
                dll: unsafe { patch.dll.text() }.to_owned(),
                name: unsafe { patch.name.text() }.to_owned(),
            })
        };
        let relocation = output.relocations.len();
        output.relocations.push(Relocation { offset: patch.offset, kind: patch.relocation as u16, target });
        output.calls.push(Call::Reference { relocation, tail: patch.tail != 0 });
    }

    #[repr(u32)]
    enum NativeTargetKind { Print, External, Function }

    struct NativeImageBindings {
        section: usize,
        frame: usize,
        relocations: Vec<crate::native::Relocation>,
        calls: Vec<Option<usize>>,
    }

    #[repr(C)]
    struct NativeObjectImage { section: usize, fields: usize, frame: usize, calls: usize, code: *mut u8 }

    #[repr(C)]
    struct NativeObjectCall { offset: usize, direct: bool }

    #[repr(C)]
    struct NativeObjectField {
        offset: usize,
        target: *const c_void,
        key: NativeTargetKey,
        kind: NativeTargetKind,
    }

    #[repr(u32)]
    enum NativeTargetBinding { Missing, Local, Import }

    #[repr(C)]
    struct NativeObjectPlace { section: usize, binding: NativeTargetBinding }

    #[repr(C)]
    struct NativeObjectFixupHost {
        image: unsafe extern "C" fn(*mut c_void, usize) -> NativeObjectImage,
        field: unsafe extern "C" fn(*const c_void, usize, usize) -> NativeObjectField,
        call_site: unsafe extern "C" fn(*const c_void, usize, usize) -> NativeObjectCall,
        record_call: unsafe extern "C" fn(*mut c_void, usize, usize, bool),
        helper: HelperHost,
        publish: unsafe extern "C" fn(*mut c_void, *mut c_void, *const c_void, HelperShape),
        function: unsafe extern "C" fn(*const c_void, *const c_void) -> NativeObjectPlace,
        section: unsafe extern "C" fn(*mut c_void, usize, usize, u16, usize),
        symbol: unsafe extern "C" fn(*mut c_void, usize, usize, u16, *const c_void),
    }

    struct NativeObjectFixups<'a> {
        images: &'a [NativeImageBindings],
        definitions: &'a BTreeMap<String, (usize, u32)>,
        imports: &'a BTreeMap<String, Vec<u8>>,
        sections: &'a mut Vec<Section>,
        frames: &'a mut Vec<Frame>,
    }

    unsafe extern "C" fn native_image(context: *mut c_void, index: usize) -> NativeObjectImage {
        let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
        let image = &fixups.images[index];
        NativeObjectImage {
            section: image.section, fields: image.relocations.len(), frame: image.frame, calls: image.calls.len(),
            code: fixups.sections[image.section].bytes.as_mut_ptr(),
        }
    }

    unsafe extern "C" fn native_field(context: *const c_void, image: usize, index: usize) -> NativeObjectField {
        let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
        let field = &fixups.images[image].relocations[index];
        let symbol = ptr::from_ref(&field.target).cast();
        let empty = NativeTargetName::EMPTY;
        let (kind, target, first, second) = match &field.target {
            NativeSymbol::Print(scalar) => (
                NativeTargetKind::Print, symbol,
                NativeTargetName { bytes: ptr::from_ref(scalar).cast(), length: 1 }, empty,
            ),
            NativeSymbol::External(name) => (
                NativeTargetKind::External, symbol,
                NativeTargetName::string(&name.library), NativeTargetName::string(&name.symbol),
            ),
            NativeSymbol::Function(name) => (
                NativeTargetKind::Function, ptr::from_ref(name).cast(), NativeTargetName::string(name), empty,
            ),
        };
        NativeObjectField { offset: field.offset, target, key: NativeTargetKey { first, second }, kind }
    }

    unsafe extern "C" fn native_call_site(context: *const c_void, image: usize, index: usize) -> NativeObjectCall {
        let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
        match fixups.images[image].calls[index] {
            Some(offset) => NativeObjectCall { offset, direct: true },
            None => NativeObjectCall { offset: 0, direct: false },
        }
    }

    unsafe extern "C" fn record_object_call(context: *mut c_void, frame: usize, relocation: usize, direct: bool) {
        let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
        let call = if direct { Call::Reference { relocation, tail: false } } else { Call::Indirect };
        fixups.frames[frame].calls.push(call);
    }

    unsafe extern "C" fn publish_native_helper(
        context: *mut c_void, storage: *mut c_void, symbol: *const c_void, shape: HelperShape,
    ) {
        let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
        let symbol = unsafe { &*symbol.cast::<NativeSymbol>() };
        let layout = match symbol {
            NativeSymbol::Print(scalar) => CodeLayout::Print(*scalar),
            _ => CodeLayout::ImportThunk,
        };
        let generated = unsafe { mem::take(&mut *storage.cast::<GeneratedCode>()) };
        generated.publish(fixups.sections, fixups.frames, format!("{symbol:?}"), layout, shape);
    }

    unsafe extern "C" fn function_place(context: *const c_void, name: *const c_void) -> NativeObjectPlace {
        let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
        let name = unsafe { &*name.cast::<String>() };
        if let Some(&(section, _)) = fixups.definitions.get(name) {
            return NativeObjectPlace { section, binding: NativeTargetBinding::Local };
        }
        let binding = if fixups.imports.contains_key(name) {
            NativeTargetBinding::Import
        } else {
            NativeTargetBinding::Missing
        };
        NativeObjectPlace { section: 0, binding }
    }

    unsafe extern "C" fn fixup_section(context: *mut c_void, section: usize, offset: usize, kind: u16, target: usize) {
        let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
        let output = &mut fixups.sections[section];
        output.relocations.push(Relocation { offset, kind, target: Target::Section(target, 0) });
    }

    unsafe extern "C" fn fixup_symbol(context: *mut c_void, section: usize, offset: usize, kind: u16, name: *const c_void) {
        let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
        let target = Target::Symbol(unsafe { &*name.cast::<String>() }.clone());
        fixups.sections[section].relocations.push(Relocation { offset, kind, target });
    }

    const HELPER_HOST: HelperHost = HelperHost { reserve: reserve_generated, patch: store_generated_patch };

    const FIXUP_HOST: NativeObjectFixupHost = NativeObjectFixupHost {
        image: native_image,
        field: native_field,
        call_site: native_call_site,
        record_call: record_object_call,
        helper: HELPER_HOST,
        publish: publish_native_helper,
        function: function_place,
        section: fixup_section,
        symbol: fixup_symbol,
    };

    unsafe extern "C" {
        #[link_name = "bootstrap.object_emit::bind_native_object_fixups"]
        fn bind_native_object_fixups(context: *mut c_void, images: usize, section: usize, storage: *mut c_void,
            prefix: NativeTargetName,
            runtime: NativeTargetName, host: NativeObjectFixupHost) -> *const c_void;
    }

    fn bind_object_targets(
        sections: &mut Vec<Section>,
        frames: &mut Vec<Frame>,
        images: &[NativeImageBindings],
        definitions: &BTreeMap<String, (usize, u32)>,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
    ) -> Result<()> {
        let first_helper = sections.len();
        let mut generated = GeneratedCode::default();
        let mut fixups = NativeObjectFixups { images, definitions, imports, sections, frames };
        let missing = unsafe {
            bind_native_object_fixups(ptr::from_mut(&mut fixups).cast(), images.len(), first_helper, ptr::from_mut(&mut generated).cast(),
                NativeTargetName::string(prefix), NativeTargetName::string(crate::resource::RUNTIME_LIBRARY), FIXUP_HOST)
        };
        if let Some(name) = unsafe { missing.cast::<String>().as_ref() } {
            return Err(format!("缺少模块函数接口 {name}").into());
        }
        Ok(())
    }

    #[repr(C)]
    struct NativeObjectBody {
        section: usize,
        frame: usize,
        stack_bytes: u32,
        end: u32,
        ready: u32,
    }

    #[repr(C)]
    struct NativeObjectAssembly {
        first_factory_frame: usize,
        stack_bytes: u32,
        ready: u32,
    }

    #[repr(C)]
    struct NativeObjectBodyHost {
        startup: unsafe extern "C" fn(*mut c_void, *mut c_void, HelperShape),
        inspect: unsafe extern "C" fn(*mut c_void, u32) -> NativeObjectBody,
        emit: unsafe extern "C" fn(*mut c_void, u32, *const [u8; 12], NativeFunctionPlan),
        factory: unsafe extern "C" fn(*mut c_void, usize, u16, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.object_emit::assemble_native_object"]
        fn assemble_native_object(context: *mut c_void, functions: usize, factories: usize,
            application: u32, storage: *mut c_void, helper: HelperHost, host: NativeObjectBodyHost) -> NativeObjectAssembly;
    }

    struct ObjectEmission {
        application: Option<(String, NativeCode)>,
        defined: std::vec::IntoIter<(String, NativeCode)>,
        sections: Vec<Section>,
        frames: Vec<Frame>,
        images: Vec<NativeImageBindings>,
        symbols: BTreeMap<String, (usize, u32)>,
        factory_entries: Vec<Relocation>,
        main: Option<usize>,
        error: Option<std::num::TryFromIntError>,
    }

    unsafe extern "C" fn emit_startup(context: *mut c_void, storage: *mut c_void, shape: HelperShape) {
        let output = unsafe { &mut *context.cast::<ObjectEmission>() };
        let generated = unsafe { mem::take(&mut *storage.cast::<GeneratedCode>()) };
        generated.publish(&mut output.sections, &mut output.frames, "mainCRTStartup".into(), CodeLayout::Startup, shape);
    }

    unsafe extern "C" fn inspect_body(context: *mut c_void, entry: u32) -> NativeObjectBody {
        let output = unsafe { &mut *context.cast::<ObjectEmission>() };
        let code = if entry != 0 { &output.application.as_ref().unwrap().1 } else { &output.defined.as_slice()[0].1 };
        match u32::try_from(code.function_end) {
            Ok(end) => NativeObjectBody {
                section: output.sections.len(), frame: output.frames.len(), stack_bytes: code.stack_bytes, end, ready: 1,
            },
            Err(error) => {
                output.error = Some(error);
                NativeObjectBody { section: 0, frame: 0, stack_bytes: 0, end: 0, ready: 0 }
            }
        }
    }

    unsafe extern "C" fn emit_body(
        context: *mut c_void, entry: u32, record: *const [u8; 12], plan: NativeFunctionPlan,
    ) {
        let output = unsafe { &mut *context.cast::<ObjectEmission>() };
        let (name, code) = if entry != 0 { output.application.take().unwrap() } else { output.defined.next().unwrap() };
        let frame = output.frames.len();
        let layout = code.tail_regions.map(|tails| CodeLayout::Function {
            tails, references: code.tail_references, sources: code.sources,
        });
        let section = append_sections(&mut output.sections, code.bytes, Some(code.unwind), unsafe { *record }, plan, layout);
        let frame_name = if entry != 0 {
            output.main = Some(section);
            format!("entry {name}")
        } else {
            output.symbols.insert(name.clone(), (section, 0));
            name
        };
        output.frames.push(Frame {
            name: frame_name, coff: Some((section, 0)), local: code.stack_bytes, calls: Vec::with_capacity(code.calls.len()),
        });
        output.images.push(NativeImageBindings { section, frame, relocations: code.relocations, calls: code.calls });
    }

    unsafe extern "C" fn emit_factory_entry(context: *mut c_void, offset: usize, kind: u16, section: usize) {
        let output = unsafe { &mut *context.cast::<ObjectEmission>() };
        output.factory_entries.push(Relocation { offset, kind, target: Target::Section(section, 0) });
    }

    fn functions(
        native: Option<(String, NativeCode)>,
        defined: Vec<(String, NativeCode)>,
        factory_entry_count: usize,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
    ) -> Result<EmittedFunctions> {
        let count = defined.len();
        let application = u32::from(native.is_some());
        let mut output = ObjectEmission {
            application: native, defined: defined.into_iter(), sections: Vec::new(), frames: Vec::new(),
            images: Vec::new(), symbols: BTreeMap::new(), factory_entries: Vec::with_capacity(factory_entry_count),
            main: None, error: None,
        };
        let mut generated = GeneratedCode::default();
        let assembly = unsafe { assemble_native_object(ptr::from_mut(&mut output).cast(), count, factory_entry_count,
            application, ptr::from_mut(&mut generated).cast(), HELPER_HOST, NativeObjectBodyHost {
                startup: emit_startup, inspect: inspect_body, emit: emit_body, factory: emit_factory_entry,
            })
        };
        if assembly.ready == 0 {
            return Err(output.error.unwrap().into());
        }
        bind_object_targets(&mut output.sections, &mut output.frames, &output.images, &output.symbols, imports, prefix)?;
        if let Some(main) = output.main {
            output.symbols.entry("main".into()).or_insert((main, 0));
        }
        Ok(EmittedFunctions {
            sections: output.sections.into_iter().map(Section::initialized).collect(),
            positions: output.symbols, stack: output.frames, factory_entries: output.factory_entries,
            stack_bytes: assembly.stack_bytes, first_factory_frame: assembly.first_factory_frame,
        })
    }
}
