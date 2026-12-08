//! 独立链接阶段只读取 COFF 目标文件及其已编译静态库，不调用 B／Rust 编译器。
mod selection;
use selection::entry;
pub(crate) use selection::{RootBindings, bind_root_contracts};
pub use crate::object::static_library::host_archive;
use crate::{
    native::{CoffRelocationStatus, ModuleCode, ModuleName, ModuleRelocation, ModuleSection, ModuleTarget},
    object::{Archive, Kind, Relocation, Symbol, Target, Definition, Input, LinkSectionBytes, Object, ObjectBytes, ReadMode, ReadSection, Section, SectionData, stack},
};
use std::{collections::BTreeMap, ffi::c_void, path::Path};
pub(crate) type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
pub fn link(input: &Path, output: &Path) -> Result<()> {
    link_inputs(&[input], output)
}
/// Assembles the GPU program and its execution layout from an already compiled entry artifact.
#[doc(hidden)]
pub fn gpu_library(image: &[u8]) -> Result<Vec<u8>> {
    use crate::ir::ProgramInterface;

    let module = unsafe { crate::resource::from_compiler_output(image) }?;
    let [crate::resource::Image::Gpu(program)] = module.images.as_slice() else {
        return Err("GPU libraries require exactly one compiled GPU program".into());
    };
    if program.program().requires_bindings() {
        return Err("GPU libraries require a standalone program".into());
    }
    Ok(program.compiler_output_bytes())
}

/// Assembles the CPU entry using only its compiled root and original object or archive providers.
#[doc(hidden)]
pub fn cpu_image(image: &[u8], contracts: &[u8], inputs: &[impl AsRef<Path>]) -> Result<Vec<u8>> {
    use crate::resource;

    let mut module = unsafe { resource::from_compiler_output(image) }?;
    let root = module.entry_link().ok_or("CPU entry object has no CPU root")?;
    let bindings = selection::bind_wire_root_contracts(&root.external, contracts)?;
    let inputs = inputs.iter().map(|path| {
        ObjectBytes::read(path.as_ref())?.decode_input(
            ReadMode::Link { stack: false }, Input::Object, Input::Library,
        )
    }).collect::<Result<_>>()?;
    link_module(root, inputs, std::iter::empty(), bindings)?;
    Ok(resource::compiler_output(&module))
}

/// Assemble the external providers for an already compiled CPU image.
pub(crate) fn link_module<'a, 'object>(
    image: crate::native::ModuleLink<'a>, inputs: Vec<Input>,
    borrowed: impl IntoIterator<Item = &'object Object>,
    roots: RootBindings<'a>,
) -> std::result::Result<bool, String> {
    let linked = if image.external.is_empty() {
        None
    } else {
        let types = u32::try_from(image.types).map_err(|error| error.to_string())?;
        let programs = u32::try_from(image.programs).map_err(|error| error.to_string())?;
        let mut linked = Inputs { sources: Vec::new(), libraries: Vec::new() };
        for input in inputs {
            linked.push(input);
        }
        linked.sources.extend(borrowed.into_iter().map(Source::Borrowed));
        let selected = selection::select(linked, Roots::Symbols(&roots, types, programs), |bytes| LinkSectionBytes::Borrowed(bytes))
            .map_err(|error| error.to_string())?;
        if selected.objects.is_empty() {
            None
        } else {
            Some(combine_module(selected.objects, &image.local).map_err(|error| error.to_string())?)
        }
    };
    if *image.output == linked {
        return Ok(false);
    }
    *image.output = linked;
    Ok(true)
}

pub fn link_inputs(inputs: &[impl AsRef<Path>], output: &Path) -> Result<()> {
    let bytes = inputs.iter().map(|path| ObjectBytes::read(path.as_ref()));
    link_objects(read_inputs(bytes, false)?, output)
}

fn read_inputs<Bytes: ReadSection>(
    bytes: impl IntoIterator<Item = Result<ObjectBytes>>, stack_output: bool,
) -> Result<Inputs<'static, Bytes>> {
    let mut inputs = Inputs { sources: Vec::new(), libraries: Vec::new() };
    for source in bytes {
        inputs.read(source?, stack_output)?;
    }
    Ok(inputs)
}

struct Inputs<'a, Bytes> {
    sources: Vec<Source<'a, Bytes>>,
    libraries: Vec<crate::object::Library>,
}

impl<Payload: ReadSection> Inputs<'_, Payload> {
    fn read(&mut self, source: ObjectBytes, stack_output: bool) -> Result<()> {
        source.decode_input(
            ReadMode::Link { stack: stack_output },
            |object| self.sources.push(Source::Owned(object)),
            |library| self.libraries.push(library),
        )
    }
    fn push(&mut self, input: Input) {
        match input {
            Input::Object(object) => self.sources.push(Source::Owned(Payload::from_generated(object))),
            Input::Library(library) => self.libraries.push(library),
        }
    }
}

/// One original object owner; graph consumers borrow the same compiled value.
enum Source<'a, Bytes> {
    Owned(Object<Bytes>),
    Borrowed(&'a Object),
}
impl<Bytes> Source<'_, Bytes> {
    fn archive(&self) -> Option<&Archive> {
        match self {
            Self::Owned(object) => object.archive.as_ref(),
            Self::Borrowed(object) => object.archive.as_ref(),
        }
    }
}
struct Selected<Bytes> {
    name: String,
    library: Option<LibraryBinding>,
    sections: Vec<Section<SectionData<Bytes>>>,
    definitions: Vec<Definition>,
    archive: Option<Archive>,
    stack: Vec<stack::Frame>,
}

struct LibraryBinding {
    header: String,
    binding: String,
    prefix: String,
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum EntryProduct {
    None,
    Pe,
    HostApplication,
    Dll,
    DllWithoutArchive,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct EntryPlan {
    product: EntryProduct,
    uses_runtime: u32,
    stack_reserve: u64,
}

struct Selection<Bytes> {
    objects: Vec<Selected<Bytes>>,
    plan: EntryPlan,
}

enum Roots<'a> {
    Entry { stack_output: bool },
    Symbols(&'a RootBindings<'a>, u32, u32),
}
pub(crate) fn link_object(object: Object, path: &Path) -> Result<()> {
    link_objects(Inputs { sources: vec![Source::Owned(LinkSectionBytes::from_generated(object))], libraries: Vec::new() }, path)
}
pub fn stack_report_inputs(inputs: &[impl AsRef<Path>], budget: Option<u64>) -> Result<String> {
    let bytes = inputs.iter().map(|path| ObjectBytes::read(path.as_ref()));
    stack_report(read_inputs(bytes, true)?, budget)
}

/// The B host holds each input open for shared reading through report publication.
pub fn write_stack_report(inputs: &[impl AsRef<Path>], output: &Path, budget: Option<u64>) -> Result<()> {
    use crate::{
        file_bytes::{FileBytes, HostFilePart, HostWriteResult, host_path, paths::UnitSpan},
    };
    use std::{ffi::c_void, mem::MaybeUninit, ptr};

    #[repr(C)]
    struct ReportFile {
        path: UnitSpan,
        file: *mut c_void,
    }
    struct Report {
        inputs: Inputs<'static, usize>,
        budget: Option<u64>,
        text: Result<String>,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.host_file::write_disk_stack_report"]
        fn write_disk_stack_report(
            files: *mut ReportFile, count: usize, output: UnitSpan, parent: UnitSpan,
            context: *mut c_void, accept: unsafe extern "C" fn(*mut c_void, FileBytes) -> bool,
            render: unsafe extern "C" fn(*mut c_void) -> HostFilePart,
            written: *mut HostWriteResult,
        ) -> bool;
    }
    unsafe extern "C" fn accept(context: *mut c_void, bytes: FileBytes) -> bool {
        let report = unsafe { &mut *context.cast::<Report>() };
        let result = bytes.into_result().map(ObjectBytes::captured).map_err(Into::into)
            .and_then(|source| report.inputs.read(source, true));
        if let Err(error) = result {
            report.text = Err(error);
            return false;
        }
        true
    }
    unsafe extern "C" fn render(context: *mut c_void) -> HostFilePart {
        let report = unsafe { &mut *context.cast::<Report>() };
        let inputs = std::mem::replace(&mut report.inputs, Inputs { sources: Vec::new(), libraries: Vec::new() });
        report.text = stack_report(inputs, report.budget);
        report.text.as_ref().map_or_else(|_| HostFilePart::absent(), |text| text.as_bytes().into())
    }

    let paths = inputs.iter().map(|path| host_path(path.as_ref())).collect::<std::io::Result<Vec<_>>>()?;
    let mut files: Vec<_> = paths.iter().map(|path| ReportFile {
        path: UnitSpan::terminated(path),
        file: ptr::null_mut(),
    }).collect();
    let parent = host_path(output.parent().unwrap_or(Path::new("")))?;
    let output = host_path(output)?;
    let mut report = Report { inputs: Inputs { sources: Vec::new(), libraries: Vec::new() }, budget, text: Ok(String::new()) };
    let mut written = MaybeUninit::uninit();
    // B owns the opened handles and synchronously hands each source to accept.
    // A false result leaves the diagnostic from accept or render in report.text.
    let completed = unsafe {
        write_disk_stack_report(
            files.as_mut_ptr(), files.len(), UnitSpan::terminated(&output),
            UnitSpan::terminated(&parent), ptr::from_mut(&mut report).cast(),
            accept, render, written.as_mut_ptr(),
        )
    };
    if completed {
        unsafe { written.assume_init() }.into_result()?;
    }
    report.text.map(|_| ())
}

fn stack_report(inputs: Inputs<'_, usize>, budget: Option<u64>) -> Result<String> {
    let Selection { objects, plan } = entry(inputs, true, Vec::len)?;
    let runtime = plan.uses_runtime != 0;
    let reserve = match plan.product {
        EntryProduct::Pe | EntryProduct::HostApplication => Some(plan.stack_reserve),
        _ => None,
    };
    if let [object] = objects.as_slice() {
        Ok(stack::report(&object.name, &object.stack, crate::ir::dataflow::Span::slice(&object.definitions),
            &object.sections, budget, reserve, runtime, ""))
    } else {
        combine_stack_report(&objects, budget, reserve, runtime)
    }
}
#[cfg(not(all(target_os = "windows", target_arch = "x86_64")))]
fn link_objects<'a>(inputs: Inputs<'a, LinkSectionBytes<'a>>, _: &Path) -> Result<()> {
    entry(inputs, false, |bytes| LinkSectionBytes::Borrowed(bytes))?;
    Err("本机链接当前输出 Windows x64".into())
}

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
use windows_output::link_objects;

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
mod windows_output {
    use super::*;
    use crate::{
        file_bytes::{FileBytes, HostFilePart, HostWriteResult, InstalledSdk, ProcessOutput, host_path},
        object::{CoffError, NativeImports, encode_native_with_imports},
        file_bytes::paths::{UnitSpan, absolute},
    };
    use std::{ffi::c_void, io, ptr};

    #[repr(C)]
    struct LinkBindings { header: HostFilePart, rust: HostFilePart, prefix: HostFilePart }

    #[repr(C)]
    struct LinkRequest {
        path: UnitSpan,
        parent: UnitSpan,
        plan: EntryPlan,
        bindings: LinkBindings,
        objects: usize,
    }

    #[repr(C)]
    struct LinkArchive { bytes: HostFilePart, libraries: usize, exports: usize }


    #[repr(u32)]
    #[allow(dead_code)]
    enum LinkInputKind { Archive, Code, Imports, Resources }

    #[repr(C)]
    struct LinkInput { bytes: HostFilePart, failed: u32 }

    #[repr(C)]
    struct LinkCallbacks {
        context: *mut c_void,
        archive: unsafe extern "C" fn(*const c_void, usize) -> LinkArchive,
        name: unsafe extern "C" fn(*const c_void, usize, bool, usize) -> HostFilePart,
        resource: unsafe extern "C" fn(*const c_void, usize) -> ResourceRow,
        input: unsafe extern "C" fn(*mut c_void, LinkInputKind, usize) -> LinkInput,
        consumed: unsafe extern "C" fn(*mut c_void),
        sdk: unsafe extern "C" fn(*mut c_void) -> UnitSpan,
        pe: unsafe extern "C" fn(*mut c_void, u64) -> HostFilePart,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum MsvcDiscovery {
        Found, System, Locator, MissingTools, FileRead, VersionText, SdkRoot, MissingSdk,
        InvalidPath, TextLength,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum MsvcFailure { None, InvalidTool, InvalidText, TextLength, TextSystem }

    #[repr(u32)]
    #[allow(dead_code)]
    enum LinkFailure { None, Native, MissingArchive, LibraryName, NoProduct, MissingProgramFiles }

    #[repr(C)]
    struct HostWide { data: *const u16, first: u32, units: u32, status: i32 }

    impl HostWide {
        fn diagnostic(self) -> Result<String> {
            if self.status == -1 {
                return Err("out of range integral type conversion attempted".into());
            }
            if self.status != 0 { return Err(io::Error::from_raw_os_error(self.status).into()); }
            if self.data.is_null() { return Ok(String::new()); }
            // The B result owns these UTF-16 units through this synchronous copy.
            let units = unsafe { std::slice::from_raw_parts(
                self.data.add(self.first as usize), self.units as usize,
            ) };
            let text = String::from_utf16(units);
            if unsafe { release_host_wide(self.data) } == 0 {
                return Err(io::Error::last_os_error().into());
            }
            Ok(text?)
        }
    }

    #[repr(C)]
    struct LinkResult {
        written: HostWriteResult,
        process: ProcessOutput,
        diagnostic: HostWide,
        cleanup: u32,
        failure: MsvcFailure,
        status: u32,
        discovery: MsvcDiscovery,
        output: LinkFailure,
        resources: ResourceIssue,
        coff: CoffError,
    }

    fn invalid_tool_name() -> io::Error {
        io::Error::new(io::ErrorKind::InvalidInput, "file name contained an unexpected NUL byte")
    }

    impl LinkResult {
        fn into_result(self, path: &Path) -> Result<()> {
            self.resources.result()?;
            self.coff.check()?;
            self.written.into_result()?;
            match self.output {
                LinkFailure::None => return Ok(()),
                LinkFailure::MissingArchive => return Err("DLL 目标文件没有静态目标库".into()),
                LinkFailure::LibraryName => return Err("DLL 文件名不是 UTF-8".into()),
                LinkFailure::MissingProgramFiles => return Err("缺少 Windows ProgramFiles(x86)".into()),
                LinkFailure::NoProduct => unreachable!(),
                LinkFailure::Native => {}
            }
            match self.discovery {
                MsvcDiscovery::Found => {}
                MsvcDiscovery::System => return Err(io::Error::from_raw_os_error(self.status as i32).into()),
                MsvcDiscovery::Locator => {
                    let status = self.process.checked_status()?;
                    return Err(format!("Visual Studio 工具定位失败（{}）\n{}{}", status,
                        String::from_utf8_lossy(&self.process.stdout),
                        String::from_utf8_lossy(&self.process.stderr)).into());
                }
                MsvcDiscovery::MissingTools => return Err("未安装 Visual Studio C++ 本机工具".into()),
                MsvcDiscovery::FileRead => return Err(self.process.stdout.read_error().into()),
                MsvcDiscovery::VersionText => {
                    let error = if self.status == 1113 {
                        io::Error::new(io::ErrorKind::InvalidData, "stream did not contain valid UTF-8")
                    } else {
                        io::Error::from_raw_os_error(self.status as i32)
                    };
                    return Err(error.into());
                }
                MsvcDiscovery::SdkRoot => return Err(format!("无法读取 Windows SDK KitsRoot10：{}",
                    io::Error::from_raw_os_error(self.status as i32)).into()),
                MsvcDiscovery::MissingSdk => return Err("Windows SDK 没有已安装的本机库".into()),
                MsvcDiscovery::InvalidPath => return Err(invalid_tool_name().into()),
                MsvcDiscovery::TextLength => return Err("out of range integral type conversion attempted".into()),
            }
            match self.failure {
                MsvcFailure::None => {}
                MsvcFailure::InvalidTool => return Err(invalid_tool_name().into()),
                MsvcFailure::InvalidText => return Err(io::Error::new(
                    io::ErrorKind::InvalidInput, "nul byte found in provided data",
                ).into()),
                MsvcFailure::TextLength => return Err("out of range integral type conversion attempted".into()),
                MsvcFailure::TextSystem => return Err(io::Error::from_raw_os_error(self.status as i32).into()),
            }
            let status = self.process.checked_status()?;
            if status.success() { return Err(io::Error::from_raw_os_error(self.cleanup as i32).into()); }
            let details = match self.diagnostic.diagnostic() {
                Ok(text) => text,
                Err(error) => format!("链接工具诊断解码失败：{error}"),
            };
            Err(format!("本机链接工具失败（{}）：{path:?}\n{details}", status).into())
        }
    }

    enum LinkBytes {
        Code(Vec<u8>),
        Imports(FileBytes),
    }

    impl LinkBytes {
        fn as_slice(&self) -> &[u8] {
            match self {
                Self::Code(bytes) => bytes,
                Self::Imports(bytes) => bytes,
            }
        }
    }

    struct Link<'a, 'code> {
        objects: &'a [Selected<LinkSectionBytes<'code>>],
        sdk: Option<InstalledSdk>,
        imports: NativeImports<'a>,
        bytes: Option<LinkBytes>,
        error: Result<()>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.msvc_link::deliver_link_output"]
        fn deliver_link_output(request: LinkRequest, host: LinkCallbacks) -> LinkResult;
        #[link_name = "bootstrap.host_sdk::release_host_wide"]
        fn release_host_wide(data: *const u16) -> i32;
    }

    unsafe extern "C" fn link_archive(context: *const c_void, index: usize) -> LinkArchive {
        let link = unsafe { &*context.cast::<Link<'_, '_>>() };
        match &link.objects[index].archive {
            Some(archive) => LinkArchive {
                bytes: archive.bytes.as_ref().into(), libraries: archive.libraries.len(), exports: archive.exports.len(),
            },
            None => LinkArchive { bytes: HostFilePart::absent(), libraries: 0, exports: 0 },
        }
    }

    unsafe extern "C" fn link_name(context: *const c_void, index: usize, exports: bool, slot: usize) -> HostFilePart {
        let link = unsafe { &*context.cast::<Link<'_, '_>>() };
        let archive = link.objects[index].archive.as_ref().unwrap();
        let names = if exports { &archive.exports } else { &archive.libraries };
        names[slot].as_bytes().into()
    }

    unsafe extern "C" fn link_resource(context: *const c_void, index: usize) -> ResourceRow {
        let link = unsafe { &*context.cast::<Link<'_, '_>>() };
        ResourceRow::borrow(link.objects[index].archive.as_ref())
    }

    impl Link<'_, '_> {
        fn encode(&mut self, kind: LinkInputKind, index: usize) -> Result<Option<LinkBytes>> {
            Ok(match kind {
                LinkInputKind::Archive | LinkInputKind::Resources => unreachable!("B owns these link inputs"),
                LinkInputKind::Code => {
                    let object = &self.objects[index];
                    Some(LinkBytes::Code(encode_native_with_imports(
                        &object.name, &object.sections, &object.definitions, &mut self.imports,
                    )?))
                }
                LinkInputKind::Imports => {
                    if self.imports.is_empty() { return Ok(None); }
                    Some(LinkBytes::Imports(std::mem::take(&mut self.imports).archive()?))
                }
            })
        }
    }

    unsafe extern "C" fn link_input(context: *mut c_void, kind: LinkInputKind, index: usize) -> LinkInput {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        link.bytes = None;
        match link.encode(kind, index) {
            Ok(Some(bytes)) => {
                let bytes = link.bytes.insert(bytes);
                LinkInput { bytes: bytes.as_slice().into(), failed: 0 }
            }
            Ok(None) => LinkInput { bytes: HostFilePart::absent(), failed: 0 },
            Err(error) => {
                link.error = Err(error);
                LinkInput { bytes: HostFilePart::absent(), failed: 1 }
            }
        }
    }

    unsafe extern "C" fn release_input(context: *mut c_void) {
        unsafe { &mut *context.cast::<Link<'_, '_>>() }.bytes = None;
    }

    unsafe extern "C" fn open_sdk(context: *mut c_void) -> UnitSpan {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        if let Some(sdk) = &link.sdk {
            return UnitSpan::of(sdk.root());
        }
        match InstalledSdk::open() {
            Ok(sdk) => UnitSpan::of(link.sdk.insert(sdk).root()),
            Err(error) => {
                link.error = Err(error.into());
                UnitSpan::absent()
            }
        }
    }

    unsafe extern "C" fn link_pe(context: *mut c_void, reserve: u64) -> HostFilePart {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        match link_pe_image(link.objects, reserve) {
            Ok(bytes) => link.bytes.insert(LinkBytes::Code(bytes)).as_slice().into(),
            Err(error) => { link.error = Err(error); HostFilePart::absent() }
        }
    }

    fn runtime_libraries(sdk: &InstalledSdk) -> Result<Vec<String>> {
        use std::{slice, str};
        #[repr(C)]
        struct ReportPart { data: *const u8, length: usize }
        unsafe extern "C" {
            #[link_name = "bootstrap.runtime_report::visit_runtime_libraries"]
            fn visit_runtime_libraries(root: UnitSpan, context: *mut c_void,
                library: unsafe extern "C" fn(*mut c_void, ReportPart)) -> crate::file_bytes::PluginInputIssue;
        }
        unsafe extern "C" fn library(context: *mut c_void, word: ReportPart) {
            let names = unsafe { &mut *context.cast::<Vec<String>>() };
            // B lends each validated UTF-8 link input to this callback.
            let word = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(word.data, word.length)) };
            names.push(word.to_owned());
        }

        let root = UnitSpan::of(sdk.root());
        let path = unsafe { root.to_path() }.join("Plugins/runtime/BRuntime/plugin.blplugin");
        let mut names = Vec::new();
        unsafe { visit_runtime_libraries(root, ptr::from_mut(&mut names).cast(), library) }.into_result(&path)?;
        Ok(names)
    }

    pub(super) fn link_objects<'a>(inputs: Inputs<'a, LinkSectionBytes<'a>>, path: &Path) -> Result<()> {
        let Selection { mut objects, plan } = entry(inputs, false, |bytes| LinkSectionBytes::Borrowed(bytes))?;
        let mut sdk = None;
        let mut runtime = None;
        for archive in objects.iter_mut().filter_map(|object| object.archive.as_mut()) {
            if let Some(index) = archive.libraries.iter().position(|name| name == crate::object::RUNTIME_LINK_INPUT) {
                if runtime.is_none() {
                    runtime = Some(runtime_libraries(sdk.insert(InstalledSdk::open()?))?);
                }
                archive.libraries.splice(index..=index, runtime.as_ref().unwrap().iter().cloned());
            }
        }
        let output = absolute(path)?;
        let path = host_path(&output)?;
        let parent = host_path(output.parent().unwrap())?;
        let (header, rust, prefix) = objects[0].library.as_ref().map_or(("", "", ""), |binding|
            (binding.header.as_str(), binding.binding.as_str(), binding.prefix.as_str()));
        let request = LinkRequest {
            path: UnitSpan::terminated(&path), parent: UnitSpan::terminated(&parent),
            plan, objects: objects.len(),
            bindings: LinkBindings {
                header: header.as_bytes().into(), rust: rust.as_bytes().into(), prefix: prefix.as_bytes().into(),
            },
        };
        let mut link = Link {
            objects: &objects, sdk, imports: NativeImports::default(),
            bytes: None, error: Ok(()),
        };
        let result = unsafe { deliver_link_output(request, LinkCallbacks {
            context: ptr::from_mut(&mut link).cast(), archive: link_archive, name: link_name,
            resource: link_resource, input: link_input, consumed: release_input,
            sdk: open_sdk, pe: link_pe,
        }) };
        link.error?;
        result.into_result(&output)
    }
}


#[repr(C)]
struct CombineSymbol {name:*const u8,name_length:u64,section:u64,value:u64}
#[repr(C)]
struct CombineRelocation {
    source:u64,slot:u64,offset:u64,target_kind:u64,section:u64,value:u64,
    name:*const u8,name_length:u64,kind:u64,library:*const u8,library_length:u64,
}
#[repr(C)]
struct CombineFrame {section:u64,start:u64,present:u64,relocation_start:usize,original:*const c_void}
#[repr(C)]
struct CombinePlan {
    groups: usize,
    imports: usize,
    absolutes: usize,
    error: u64,
    at: usize,
}

#[repr(C)]
struct CombineSourceObject {
    sections: *const c_void,
    section_count: usize,
    symbols: *const c_void,
    symbol_count: usize,
    frames: *const c_void,
    frame_count: usize,
}

#[repr(C)]
struct CombineSourceSection {
    name: *const u8,
    name_length: usize,
    bytes: *const u8,
    byte_length: usize,
    flags: u64,
    relocations: *const c_void,
    relocation_count: usize,
}

#[repr(C)]
pub(crate) struct CombineSource {
    context: *const c_void,
    count: usize,
    object: unsafe extern "C" fn(*const c_void, usize) -> CombineSourceObject,
    relocation_count: unsafe extern "C" fn(*const c_void, usize) -> usize,
    section: unsafe extern "C" fn(*const c_void, *const c_void, usize) -> CombineSourceSection,
    symbol: unsafe extern "C" fn(*const c_void, usize) -> CombineSymbol,
    relocation: unsafe extern "C" fn(*const c_void, usize) -> CombineRelocation,
    frame: unsafe extern "C" fn(*const c_void, usize) -> CombineFrame,
}


#[repr(C)]
struct CombineName { data: *const u8, length: usize }

impl CombineName {
    fn text(&self) -> &str {
        // The original selected COFF owns the borrowed UTF-8 name.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data, self.length)) }
    }
}

#[repr(C)]
pub(crate) struct CombineIssue { error: u64, name: CombineName }

impl CombineIssue {
    pub(crate) fn result(&self) -> Result<()> {
        match self.error {
            0 => Ok(()),
            1 => Err("合并节偏移超出32位范围".into()),
            2 => Err("模块符号地址溢出".into()),
            3 => Err("栈函数节地址溢出".into()),
            4 => Err("模块节地址溢出".into()),
            5 => Err(format!("未定义模块符号 {}", self.name.text()).into()),
            6 => Err(format!("重复定义模块符号 {}", self.name.text()).into()),
            7 => Err("无法分配COFF节组合工作区".into()),
            code => Err(format!("COFF节组合失败 {code}").into()),
        }
    }
}

#[repr(C)]
struct ModuleOutput {
    context: *mut c_void,
    section: unsafe extern "C" fn(*mut c_void, CombineName, usize, usize, u32) -> *mut u8,
    initialized: unsafe extern "C" fn(*mut c_void, usize, usize),
    symbol: unsafe extern "C" fn(*mut c_void, usize, usize, usize, u32),
    relocation: unsafe extern "C" fn(*mut c_void, usize, usize, usize, CombineRelocation),
}

struct ModuleRows<'code> {
    objects: *mut Selected<LinkSectionBytes<'code>>,
    image: ModuleCode,
}

unsafe extern "C" fn module_section(
    context: *mut c_void, name: CombineName, bytes: usize, relocations: usize, flags: u32,
) -> *mut u8 {
    let output = unsafe { &mut *context.cast::<ModuleRows<'_>>() };
    let mut section = ModuleSection {
        name: name.text().to_owned(), bytes: Vec::with_capacity(bytes), flags,
        relocations: Vec::with_capacity(relocations),
    };
    let storage = section.bytes.as_mut_ptr();
    output.image.sections.push(section);
    storage
}

unsafe extern "C" fn module_initialized(context: *mut c_void, group: usize, bytes: usize) {
    let output = unsafe { &mut *context.cast::<ModuleRows<'_>>() };
    // The module writer initializes the full group before committing its length.
    unsafe { output.image.sections[group].bytes.set_len(bytes); }
}

unsafe extern "C" fn module_symbol(context: *mut c_void, object: usize, symbol: usize, section: usize, value: u32) {
    let output = unsafe { &mut *context.cast::<ModuleRows<'_>>() };
    let original = unsafe { &mut *output.objects.add(object) };
    let name = std::mem::take(&mut original.definitions[symbol].name);
    output.image.symbols.insert(name, (section, value));
}

unsafe extern "C" fn module_relocation(
    context: *mut c_void, object: usize, section: usize, slot: usize, row: CombineRelocation,
) {
    let output = unsafe { &mut *context.cast::<ModuleRows<'_>>() };
    let target = if row.target_kind == 0 {
        ModuleTarget::Section { section: row.section as usize, value: row.value as u32 }
    } else {
        // Only original imports still have a named target after B resolves symbols.
        let original = unsafe { &mut *output.objects.add(object) };
        let target = &mut original.sections[section].relocations[slot].target;
        let Target::Import(import) = std::mem::replace(target, Target::Section(0, 0)) else { unreachable!() };
        ModuleTarget::Import(crate::ast::ExternalName { library: import.dll, symbol: import.name })
    };
    output.image.sections[row.source as usize].relocations.push(ModuleRelocation {
        offset: row.offset as usize, kind: row.kind as u16, target,
    });
}

#[repr(C)]
struct PeOutput {
    context: *mut c_void,
    reserve: unsafe extern "C" fn(*mut c_void, usize) -> *mut u8,
}
#[repr(C)]
struct PeWriteResult {
    error: u64,
    status: CoffRelocationStatus,
    kind: u32,
    length: usize,
}
#[repr(C)]
struct PeCombination { issue: CombineIssue, written: PeWriteResult }

unsafe extern "C" {
    #[link_name = "bootstrap.combine::module_image"]
    fn module_image(source: CombineSource, local: *const ModuleName<'_>, count: usize, output: ModuleOutput) -> CombineIssue;
    #[link_name = "bootstrap.pe::link_objects"]
    fn write_pe(source: CombineSource, stack_reserve: u64, output: PeOutput) -> PeCombination;
}

fn combine_module(mut objects: Vec<Selected<LinkSectionBytes<'_>>>, local: &[ModuleName<'_>]) -> Result<ModuleCode> {
    let rows = objects.as_mut_ptr();
    let source = CombineBorrow { objects: rows, count: objects.len(), extent };
    let mut output = ModuleRows { objects: rows, image: ModuleCode { sections: Vec::new(), symbols: BTreeMap::new() } };
    let host = ModuleOutput {
        context: std::ptr::from_mut(&mut output).cast(), section: module_section,
        initialized: module_initialized, symbol: module_symbol, relocation: module_relocation,
    };
    unsafe { module_image(source.source(), local.as_ptr(), local.len(), host) }.result()?;
    Ok(output.image)
}

unsafe extern "C" fn reserve_pe(context: *mut c_void, bytes: usize) -> *mut u8 {
    let output = unsafe { &mut *context.cast::<Vec<u8>>() };
    match output.try_reserve_exact(bytes) {
        Ok(()) => output.as_mut_ptr(),
        Err(_) => std::ptr::null_mut(),
    }
}

fn link_pe_image(objects: &[Selected<LinkSectionBytes<'_>>], stack_reserve: u64) -> Result<Vec<u8>> {
    let input = CombineBorrow { objects: objects.as_ptr(), count: objects.len(), extent };
    let mut output = Vec::new();
    let destination = PeOutput { context: std::ptr::from_mut(&mut output).cast(), reserve: reserve_pe };
    let PeCombination { issue, written } = unsafe { write_pe(input.source(), stack_reserve, destination) };
    issue.result()?;
    match written.error {
        0 => {}
        1 => return Err("PE映像或节目录超出格式范围".into()),
        2 => return Err("重定位引用未知节".into()),
        3 => return Err("无法分配PE链接工作区或输出缓冲".into()),
        4 => return Err("应用目标文件缺少展开信息".into()),
        code => return Err(format!("PE格式生成失败 {code}").into()),
    }
    written.status.result(written.kind)?;
    unsafe { output.set_len(written.length); }
    Ok(output)
}

fn combine_stack_report(
    objects: &[Selected<usize>], budget: Option<u64>, reserve: Option<u64>, runtime: bool,
) -> Result<String> {
    let input = CombineBorrow {
        objects: objects.as_ptr(), count: objects.len(), extent: |&length| (std::ptr::null(), length),
    };
    stack::report_combined(input.source(), &objects[0].name, budget, reserve, runtime)
}

fn extent(bytes: &LinkSectionBytes<'_>) -> (*const u8, usize) {
    let bytes = bytes.as_ref();
    (bytes.as_ptr(), bytes.len())
}

struct CombineBorrow<Payload> {
    objects: *const Selected<Payload>,
    count: usize,
    extent: fn(&Payload) -> (*const u8, usize),
}

impl<Payload> CombineBorrow<Payload> {
    fn source(&self) -> CombineSource {
        CombineSource {
            context: std::ptr::from_ref(self).cast(), count: self.count,
            object: source_object::<Payload>, relocation_count: relocation_count::<Payload>,
            section: source_section::<Payload>, symbol: source_symbol,
            relocation: source_relocation, frame: source_frame,
        }
    }
}

// These views borrow original selected records. B owns indexing, projection order and storage.
unsafe extern "C" fn source_object<Payload>(context: *const c_void, index: usize) -> CombineSourceObject {
    let source = unsafe { &*context.cast::<CombineBorrow<Payload>>() };
    let object = unsafe { &*source.objects.add(index) };
    CombineSourceObject {
        sections: object.sections.as_ptr().cast(), section_count: object.sections.len(),
        symbols: object.definitions.as_ptr().cast(), symbol_count: object.definitions.len(),
        frames: object.stack.as_ptr().cast(), frame_count: object.stack.len(),
    }
}

unsafe extern "C" fn relocation_count<Payload>(sections: *const c_void, index: usize) -> usize {
    let entry = unsafe { &*sections.cast::<Section<SectionData<Payload>>>().add(index) };
    entry.relocations.len()
}

unsafe extern "C" fn source_section<Payload>(
    context: *const c_void, sections: *const c_void, index: usize,
) -> CombineSourceSection {
    let source = unsafe { &*context.cast::<CombineBorrow<Payload>>() };
    let entry = unsafe { &*sections.cast::<Section<SectionData<Payload>>>().add(index) };
    let (bytes, byte_length) = match &entry.bytes {
        SectionData::Initialized(bytes) => (source.extent)(bytes),
        SectionData::ZeroFill(length) => (std::ptr::null(), *length),
    };
    CombineSourceSection {
        name: entry.name.as_ptr(), name_length: entry.name.len(),
        bytes, byte_length, flags: u64::from(entry.flags),
        relocations: entry.relocations.as_ptr().cast(), relocation_count: entry.relocations.len(),
    }
}

unsafe extern "C" fn source_symbol(symbols: *const c_void, index: usize) -> CombineSymbol {
    let symbol = unsafe { &*symbols.cast::<Definition>().add(index) };
    CombineSymbol {
        name: symbol.name.as_ptr(), name_length: symbol.name.len() as u64,
        section: symbol.section as u64, value: u64::from(symbol.value),
    }
}

unsafe extern "C" fn source_relocation(rows: *const c_void, index: usize) -> CombineRelocation {
    let row = unsafe { &*rows.cast::<Relocation>().add(index) };
    let empty = "";
    let (target_kind, section, value, name, library) = match &row.target {
        Target::Section(section, value) => (0, *section as u64, u64::from(*value), empty, empty),
        Target::Import(import) => (1, 0, 0, import.name.as_str(), import.dll.as_str()),
        Target::Symbol(name) => (2, 0, 0, name.as_str(), empty),
    };
    CombineRelocation {
        source: 0, slot: 0, offset: row.offset as u64,
        target_kind, section, value, name: name.as_ptr(), name_length: name.len() as u64,
        kind: u64::from(row.kind), library: library.as_ptr(), library_length: library.len() as u64,
    }
}

unsafe extern "C" fn source_frame(frames: *const c_void, index: usize) -> CombineFrame {
    let frame = unsafe { &*frames.cast::<stack::Frame>().add(index) };
    let (section, start, present) = frame.coff.map_or((0, 0, 0), |(section, start)| (section as u64, u64::from(start), 1));
    CombineFrame { section, start, present, relocation_start: 0, original: std::ptr::from_ref(frame).cast() }
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct ImportBytes {
    pub(super) bytes: *const u8,
    pub(super) length: u64,
}

impl ImportBytes {
    pub(super) fn new(text: &str) -> Self { Self::borrow(text.as_bytes()) }

    fn borrow(bytes: &[u8]) -> Self {
        Self { bytes: bytes.as_ptr(), length: bytes.len() as u64 }
    }

    unsafe fn text(&self) -> &str {
        if self.length == 0 { return ""; }
        // The B producer borrows UTF-8 names through the synchronous handoff.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length as usize)) }
    }
}

#[repr(C)]
struct ResourceModule { prefix: ImportBytes, abi: ImportBytes, types: u64, programs: u64 }

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct ResourceLocal { pub(super) slot: ImportBytes, pub(super) name: ImportBytes }

#[repr(C)]
pub(super) struct ResourceRuntime { pub(super) name: ImportBytes, pub(super) used: u64 }

#[repr(C)]
struct ResourceRow { module: ResourceModule, present: u64 }

impl ResourceRow {
    fn borrow(archive: Option<&Archive>) -> Self {
        match archive.and_then(|archive| archive.resources.as_ref()) {
            Some(row) => Self {
                module: ResourceModule {
                    prefix: ImportBytes::new(&row.prefix), abi: ImportBytes::borrow(&row.abi),
                    types: row.types.into(), programs: row.programs.into(),
                },
                present: 1,
            },
            None => Self {
                module: ResourceModule {
                    prefix: ImportBytes::new(""), abi: ImportBytes::new(""), types: 0, programs: 0,
                },
                present: 0,
            },
        }
    }
}

#[repr(C)]
struct ResourceFeed {
    context: *const c_void,
    count: usize,
    row: unsafe extern "C" fn(*const c_void, usize) -> ResourceRow,
}

#[repr(C)]
struct ResourceRoot {
    locals: *const ResourceLocal,
    local_count: usize,
    runtime: *const ResourceRuntime,
    runtime_count: usize,
    abi: ImportBytes,
    runtime_library: ImportBytes,
    types: u64,
    programs: u64,
}

#[repr(C)]
struct ResourceIssue { error: u64, prefix: ImportBytes }

impl ResourceIssue {
    fn result(&self) -> Result<()> {
        match self.error {
            0 => Ok(()),
            1 => Err("模块资源 C ABI 不一致，须重编为同一实际资源 ABI".into()),
            2 => Err(format!("重复的模块资源定义 {}", unsafe { self.prefix.text() }).into()),
            3 => Err("模块类型索引超出原生 ABI".into()),
            4 => Err("模块程序索引超出原生 ABI".into()),
            5 => Err("模块资源字段位置超出COFF格式".into()),
            code => Err(format!("模块资源绑定失败 {code}").into()),
        }
    }
}

#[repr(C)]
struct ResourceName { prefix: ImportBytes, suffix: ImportBytes }

impl ResourceName {
    unsafe fn owned(&self) -> String {
        let prefix = unsafe { self.prefix.text() };
        let suffix = unsafe { self.suffix.text() };
        let mut name = String::with_capacity(prefix.len() + suffix.len());
        name.push_str(prefix);
        name.push_str(suffix);
        name
    }
}

#[repr(C)]
struct ResourceHost {
    context: *mut c_void,
    section: unsafe extern "C" fn(*mut c_void, ImportBytes, usize, u32) -> *mut u8,
    definition: unsafe extern "C" fn(*mut c_void, ResourceName, usize, u32, bool),
    relocation: unsafe extern "C" fn(*mut c_void, ResourceName, ImportBytes, usize, usize, u16),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_resources::generate_object"]
    fn generate_resource_object(feed: ResourceFeed, root: ResourceRoot, host: ResourceHost) -> ResourceIssue;
}

unsafe extern "C" fn resource_row<'archive, F>(context: *const c_void, index: usize) -> ResourceRow
where
    F: Fn(usize) -> Option<&'archive Archive>,
{
    let archive = unsafe { &*context.cast::<F>() };
    ResourceRow::borrow(archive(index))
}

unsafe extern "C" fn resource_section(context: *mut c_void, name: ImportBytes, size: usize, flags: u32) -> *mut u8 {
    let output = unsafe { &mut *context.cast::<Object>() };
    let mut bytes = vec![0; size];
    let destination = bytes.as_mut_ptr();
    output.sections.push(Section::initialized(Section {
        name: unsafe { name.text() }.to_owned(), bytes, flags, associated: Vec::new(),
        #[cfg(feature = "compiler")]
        layout: None,
        relocations: Vec::new(),
    }));
    destination
}

unsafe extern "C" fn resource_definition(
    context: *mut c_void, name: ResourceName, section: usize, value: u32, function: bool,
) {
    let output = unsafe { &mut *context.cast::<Object>() };
    output.symbols.push(Symbol {
        definition: Definition { name: unsafe { name.owned() }, section, value, function },
        contract: Vec::new(),
    });
}

unsafe extern "C" fn resource_relocation(
    context: *mut c_void, name: ResourceName, library: ImportBytes, section: usize, offset: usize, kind: u16,
) {
    let output = unsafe { &mut *context.cast::<Object>() };
    let name = unsafe { name.owned() };
    let target = if library.length == 0 {
        output.imports.entry(name.clone()).or_default();
        Target::Symbol(name)
    } else {
        Target::Import(crate::object::Import { dll: unsafe { library.text() }.to_owned(), name })
    };
    output.sections[section].relocations.push(Relocation { offset, kind, target });
}

fn resource_object<'archive, F>(
    count: usize, archive: F, types: u64, programs: u64,
    runtime: &[ResourceRuntime], locals: &[ResourceLocal],
) -> Result<Option<Object>>
where
    F: Fn(usize) -> Option<&'archive Archive>,
{
    let feed = ResourceFeed { context: std::ptr::from_ref(&archive).cast(), count, row: resource_row::<F> };
    let root = ResourceRoot {
        locals: locals.as_ptr(), local_count: locals.len(), runtime: runtime.as_ptr(), runtime_count: runtime.len(),
        abi: ImportBytes::borrow(crate::resource::ABI), runtime_library: ImportBytes::new(crate::resource::RUNTIME_LIBRARY),
        types, programs,
    };
    let mut output = Object {
        name: String::new(),
        kind: Kind::Module { interface: "".into(), requirements: Default::default(), stack_bytes: 0 },
        sections: Vec::new(), symbols: Vec::new(), imports: BTreeMap::new(), archive: None, stack: Vec::new(),
    };
    let host = ResourceHost {
        context: std::ptr::from_mut(&mut output).cast(), section: resource_section,
        definition: resource_definition, relocation: resource_relocation,
    };
    let result = unsafe { generate_resource_object(feed, root, host) };
    result.result()?;
    if output.sections.is_empty() { return Ok(None); }
    output.name = "@blink.resources@".into();
    Ok(Some(output))
}

#[doc(hidden)]
#[repr(C)]
pub struct ImageExportResult {
    open_status: u32,
    read_kind: u32,
    read_code: u32,
    envelope_status: crate::resource::BuildImageStatus,
    write: crate::file_bytes::HostWriteResult,
    assembly_status: u32,
}

impl ImageExportResult {
    pub fn into_result(self) -> Result<()> {
        if self.open_status != 0 || self.read_kind != 0 {
            return Err(crate::file_bytes::artifact_read_error(self.open_status, self.read_kind, self.read_code).into());
        }
        if !self.envelope_status.is_build_image()? {
            return Err("不支持的入口构建映像".into());
        }
        match self.assembly_status {
            0 => {}
            3 => return Err("GPU library output requires a .bll path".into()),
            _ => return Err("extra module inputs require an unlinked CPU entry object".into()),
        }
        self.write.into_result()?;
        Ok(())
    }
}

// Native product interface consumed by the B command in blink.exe.
mod command_abi {
    use super::{ImageExportResult, Result, cpu_image, gpu_library, host_archive, link_inputs, write_stack_report};
    use crate::{PluginInputIssue, file_bytes::HostWriteResult, object::archive};
    use std::{borrow::Cow, ffi::{OsString, c_void}, os::windows::ffi::OsStringExt, path::Path, slice, str};

    type Diagnostic = unsafe extern "C" fn(*const u8, usize);
    type Append = unsafe extern "C" fn(*mut c_void, *const u8, usize);
    type Consume = unsafe extern "C" fn(*mut c_void, ImageBytes);
    type PathProduct = unsafe extern "C" fn(*const CommandPath, usize, CommandPath, Diagnostic) -> u32;

    #[repr(C)]
    struct ImageBytes { data: *const u8, length: usize }

    impl ImageBytes {
        fn borrowed(bytes: &[u8]) -> Self {
            Self { data: bytes.as_ptr(), length: bytes.len() }
        }

        unsafe fn as_slice(&self) -> &[u8] {
            unsafe { slice::from_raw_parts(self.data, self.length) }
        }
    }

    #[repr(C)]
    struct WidePath { data: *const u16, length: usize }

    #[repr(C)]
    struct CommandPath { wide: WidePath, encoded: ImageBytes, text: bool }

    impl CommandPath {
        unsafe fn path(&self) -> Cow<'_, Path> {
            if self.text {
                let name = unsafe { str::from_utf8_unchecked(self.encoded.as_slice()) };
                return Cow::Borrowed(Path::new(name));
            }
            let wide = unsafe { slice::from_raw_parts(self.wide.data, self.wide.length) };
            Cow::Owned(OsString::from_wide(wide).into())
        }
    }

    #[repr(C)]
    struct LinkCommandHost {
        plugin_failure: unsafe extern "C" fn(CommandPath, PluginInputIssue, Diagnostic) -> u32,
        version: extern "C" fn() -> ImageBytes,
        link: PathProduct,
        archive: PathProduct,
        host_archive: PathProduct,
        stack_report: unsafe extern "C" fn(*const CommandPath, usize, CommandPath, u64, u64, Diagnostic) -> u32,
        gpu_image: unsafe extern "C" fn(ImageBytes, *mut c_void, Consume, Diagnostic) -> u32,
        cpu_image: unsafe extern "C" fn(*const CommandPath, usize, ImageBytes, ImageBytes, *mut c_void, Consume, Diagnostic) -> u32,
        display_path: unsafe extern "C" fn(CommandPath, *mut c_void, Append),
        image_result: unsafe extern "C" fn(ImageExportResult, Diagnostic) -> u32,
        output_result: unsafe extern "C" fn(HostWriteResult, Diagnostic) -> u32,
    }

    #[unsafe(no_mangle)]
    extern "C" fn blink_linker_invoke(command: unsafe extern "C" fn(LinkCommandHost) -> u32) -> u32 {
        unsafe {
            command(LinkCommandHost {
                plugin_failure, version, link, archive: module_archive, host_archive: native_archive,
                stack_report, gpu_image: assemble_gpu, cpu_image: assemble_cpu, display_path,
                image_result, output_result,
            })
        }
    }

    fn report(result: Result<()>, emit: Diagnostic) -> u32 {
        match result {
            Ok(()) => 0,
            Err(error) => {
                let text = error.to_string();
                unsafe { emit(text.as_ptr(), text.len()); }
                1
            }
        }
    }

    unsafe fn paths<'a>(pointer: *const CommandPath, count: usize) -> Vec<Cow<'a, Path>> {
        unsafe { slice::from_raw_parts(pointer, count) }.iter().map(|input| unsafe { input.path() }).collect()
    }

    unsafe fn produce(
        inputs: *const CommandPath, count: usize, output: CommandPath,
        diagnostic: Diagnostic, product: impl FnOnce(&[Cow<'_, Path>], &Path) -> Result<()>,
    ) -> u32 {
        let inputs = unsafe { paths(inputs, count) };
        report(product(&inputs, &unsafe { output.path() }), diagnostic)
    }

    unsafe extern "C" fn plugin_failure(path: CommandPath, issue: PluginInputIssue, diagnostic: Diagnostic) -> u32 {
        report(issue.into_result(&unsafe { path.path() }).map_err(Into::into), diagnostic)
    }

    extern "C" fn version() -> ImageBytes {
        ImageBytes::borrowed(include_str!("../../../../VERSION").trim().as_bytes())
    }

    unsafe extern "C" fn link(inputs: *const CommandPath, count: usize, output: CommandPath, diagnostic: Diagnostic) -> u32 {
        unsafe { produce(inputs, count, output, diagnostic, |inputs, path| link_inputs(inputs, path)) }
    }

    unsafe extern "C" fn module_archive(inputs: *const CommandPath, count: usize, output: CommandPath, diagnostic: Diagnostic) -> u32 {
        unsafe { produce(inputs, count, output, diagnostic, |inputs, path| archive(inputs, path)) }
    }

    unsafe extern "C" fn native_archive(inputs: *const CommandPath, count: usize, output: CommandPath, diagnostic: Diagnostic) -> u32 {
        unsafe { produce(inputs, count, output, diagnostic, |inputs, path| host_archive(inputs, path)) }
    }

    unsafe extern "C" fn stack_report(
        inputs: *const CommandPath, count: usize, output: CommandPath, budget: u64, has_budget: u64,
        diagnostic: Diagnostic,
    ) -> u32 {
        let budget = (has_budget != 0).then_some(budget);
        unsafe { produce(inputs, count, output, diagnostic, |inputs, path| write_stack_report(inputs, path, budget)) }
    }

    fn consume_image(
        image: Result<Vec<u8>>, context: *mut c_void, consume: Consume, diagnostic: Diagnostic,
    ) -> u32 {
        report(image.map(|bytes| unsafe { consume(context, ImageBytes::borrowed(&bytes)) }), diagnostic)
    }

    unsafe extern "C" fn assemble_gpu(image: ImageBytes, context: *mut c_void, consume: Consume, diagnostic: Diagnostic) -> u32 {
        consume_image(gpu_library(unsafe { image.as_slice() }), context, consume, diagnostic)
    }

    unsafe extern "C" fn assemble_cpu(
        inputs: *const CommandPath, count: usize, image: ImageBytes, contracts: ImageBytes,
        context: *mut c_void, consume: Consume, diagnostic: Diagnostic,
    ) -> u32 {
        let inputs = unsafe { paths(inputs, count) };
        consume_image(cpu_image(unsafe { image.as_slice() }, unsafe { contracts.as_slice() }, &inputs),
            context, consume, diagnostic)
    }

    unsafe extern "C" fn display_path(path: CommandPath, context: *mut c_void, append: Append) {
        let text = unsafe { path.path() }.display().to_string();
        unsafe { append(context, text.as_ptr(), text.len()); }
    }

    unsafe extern "C" fn image_result(result: ImageExportResult, diagnostic: Diagnostic) -> u32 {
        report(result.into_result(), diagnostic)
    }

    unsafe extern "C" fn output_result(result: HostWriteResult, diagnostic: Diagnostic) -> u32 {
        report(result.into_result().map_err(Into::into), diagnostic)
    }
}
