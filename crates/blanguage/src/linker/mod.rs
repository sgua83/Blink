//! 独立链接阶段只读取 COFF 目标文件及其已编译静态库，不调用 B／Rust 编译器。
use std::marker::PhantomData;
pub use crate::object::host_archive;
use crate::{
    native::{CoffRelocationStatus, ModuleCode, ModuleName, ModuleRelocation, ModuleSection, ModuleTarget},
    object::{Archive, CoffEncoded, Kind, Library, NativeImports, Relocation, Symbol, Target, Definition, Input, LinkSectionBytes, Object, ObjectBytes, ReadMode, ReadSection, Section, SectionData, stack},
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
    let bindings = bind_wire_root_contracts(&root.external, contracts)?;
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
        let selected = select(linked, Roots::Symbols(&roots, types, programs), extent)
            .map_err(|error| error.to_string())?;
        if selected.len() == 0 {
            None
        } else {
            Some(selected.project().and_then(|physical| combine_module(physical.source, &image.local))
                .map_err(|error| error.to_string())?)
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


struct Selection<'a, Payload> {
    product: SelectionProduct,
    sources: Vec<Source<'a, Payload>>,
}

impl<'a, Payload> Selection<'a, Payload> {
    fn len(&self) -> usize { self.product.view.object_count as usize }

    fn plan(&self) -> EntryPlan { self.product.result.plan }

    fn row(&self, index: usize) -> &ObjectView {
        // B compacted these rows in product order. Original inputs keep their index.
        unsafe { &*self.product.view.objects.add(index) }
    }

    fn archive(&self, index: usize) -> Option<&Archive> {
        let row = self.row(index);
        (row.keep_archive != 0).then(|| self.sources[row.source as usize].archive().unwrap())
    }

    fn archive_mut(&mut self, index: usize) -> Option<&mut Archive> {
        let row = self.row(index);
        if row.keep_archive == 0 { return None; }
        let source = row.source as usize;
        match &mut self.sources[source] {
            Source::Owned(object) => object.archive.as_mut(),
            Source::Borrowed(_) => unreachable!("B retains archives only for owned inputs"),
        }
    }

    fn exports(&self, index: usize) -> &[ExportView] {
        let row = self.row(index);
        unsafe { row_slice(self.product.view.exports, row.export_start, row.export_count) }
    }

    fn object_kind(&self, index: usize) -> &Kind {
        match &self.sources[self.row(index).source as usize] {
            Source::Owned(object) => &object.kind,
            Source::Borrowed(object) => &object.kind,
        }
    }

    fn project(&self) -> Result<LinkProjection> {
        let projection = unsafe { project_selection(&self.product) };
        if projection.storage.is_null() && self.len() != 0 {
            return Err("无法分配COFF节组合工作区".into());
        }
        Ok(projection)
    }

    fn encode_coff<'selected>(&'selected self, index: usize, imports: &mut NativeImports<'selected>) -> Result<crate::file_bytes::FileBytes> {
        let encoded = unsafe { encode_selected_coff(&self.product.view, index as u64, imports.slot()) };
        encoded.error.check()?;
        Ok(encoded.bytes)
    }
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
    let selected = entry(inputs, true, |&length| (std::ptr::null(), length))?;
    let plan = selected.plan();
    let reserve = match plan.product {
        EntryProduct::Pe | EntryProduct::HostApplication => Some(plan.stack_reserve),
        _ => None,
    };
    let physical = selected.project()?;
    stack::report_selected(physical.source, text(&selected.row(0).name), budget, reserve, plan.uses_runtime != 0)
}
#[cfg(not(all(target_os = "windows", target_arch = "x86_64")))]
fn link_objects<'a>(inputs: Inputs<'a, LinkSectionBytes<'a>>, _: &Path) -> Result<()> {
    entry(inputs, false, extent)?;
    Err("本机链接当前输出 Windows x64".into())
}

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
use windows_output::link_objects;

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
mod windows_output {
    use super::*;
    use crate::{
        file_bytes::{FileBytes, HostFilePart, HostWriteResult, InstalledSdk, ProcessOutput, host_path},
        object::CoffError,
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

    struct Link<'a, 'code> {
        selected: &'a Selection<'code, LinkSectionBytes<'code>>,
        sdk: Option<InstalledSdk>,
        imports: NativeImports<'a>,
        bytes: Option<FileBytes>,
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
        match link.selected.archive(index) {
            Some(archive) => LinkArchive {
                bytes: archive.bytes.as_ref().into(), libraries: archive.libraries.len(), exports: link.selected.exports(index).len(),
            },
            None => LinkArchive { bytes: HostFilePart::absent(), libraries: 0, exports: 0 },
        }
    }

    unsafe extern "C" fn link_name(context: *const c_void, index: usize, exports: bool, slot: usize) -> HostFilePart {
        let link = unsafe { &*context.cast::<Link<'_, '_>>() };
        if exports {
            text(&link.selected.exports(index)[slot].name).as_bytes().into()
        } else {
            link.selected.archive(index).unwrap().libraries[slot].as_bytes().into()
        }
    }

    unsafe extern "C" fn link_resource(context: *const c_void, index: usize) -> ResourceRow {
        let link = unsafe { &*context.cast::<Link<'_, '_>>() };
        ResourceRow::borrow(link.selected.archive(index))
    }

    impl Link<'_, '_> {
        fn encode(&mut self, kind: LinkInputKind, index: usize) -> Result<Option<FileBytes>> {
            Ok(match kind {
                LinkInputKind::Archive | LinkInputKind::Resources => unreachable!("B owns these link inputs"),
                LinkInputKind::Code => Some(self.selected.encode_coff(index, &mut self.imports)?),
                LinkInputKind::Imports => {
                    if self.imports.is_empty() { return Ok(None); }
                    Some(std::mem::take(&mut self.imports).archive()?)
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
                LinkInput { bytes: (&bytes[..]).into(), failed: 0 }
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
        let image = link.selected.project().and_then(|physical| link_pe_image(physical.source, reserve));
        match image {
            Ok(bytes) => (&link.bytes.insert(bytes)[..]).into(),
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
        let mut selected = entry(inputs, false, extent)?;
        let mut sdk = None;
        let mut runtime = None;
        for object in 0..selected.len() {
            if let Some(archive) = selected.archive_mut(object) {
                if let Some(index) = archive.libraries.iter().position(|name| name == crate::object::RUNTIME_LINK_INPUT) {
                    if runtime.is_none() {
                        runtime = Some(runtime_libraries(sdk.insert(InstalledSdk::open()?))?);
                    }
                    archive.libraries.splice(index..=index, runtime.as_ref().unwrap().iter().cloned());
                }
            }
        }
        let output = absolute(path)?;
        let path = host_path(&output)?;
        let parent = host_path(output.parent().unwrap())?;
        let (header, rust, prefix) = match selected.object_kind(0) {
            Kind::Library { header, binding, prefix } => (header.as_str(), binding.as_str(), prefix.as_str()),
            _ => ("", "", ""),
        };
        let request = LinkRequest {
            path: UnitSpan::terminated(&path), parent: UnitSpan::terminated(&parent),
            plan: selected.plan(), objects: selected.len(),
            bindings: LinkBindings {
                header: header.as_bytes().into(), rust: rust.as_bytes().into(), prefix: prefix.as_bytes().into(),
            },
        };
        let mut link = Link {
            selected: &selected, sdk, imports: NativeImports::default(),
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
struct CombineObject {
    section_start: u64, section_count: u64, symbol_start: u64, symbol_count: u64,
    frame_start: u64, frame_count: u64,
}
#[repr(C)]
struct CombineSection {
    name: *const u8, name_length: u64, bytes: *const u8, byte_length: u64, flags: u64, object: u64,
    group: u64, begin: u64, padding: u64, relocation_start: u64, relocation_base: u64,
}
#[repr(C)]
struct CombineSymbol { name: *const u8, name_length: u64, section: u64, value: u64 }
#[repr(C)]
struct CombineRelocation {
    source: u64, slot: u64, offset: u64, target_kind: u64, section: u64, value: u64,
    name: *const u8, name_length: u64, kind: u64, library: *const u8, library_length: u64,
}
#[repr(C)]
struct CombineFrame { section: u64, start: u64, present: u64, relocation_start: u64, original: *const c_void }

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct CombineSource {
    objects: *const CombineObject, object_count: u64,
    sections: *const CombineSection, section_count: u64,
    symbols: *const CombineSymbol, symbol_count: u64,
    relocations: *const CombineRelocation, relocation_count: u64,
    frames: *const CombineFrame, frame_count: u64,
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
struct CombinedModuleSection {
    name: CombineName, byte_offset: u64, byte_length: u64, relocation_count: u64, flags: u64,
}
#[repr(C)]
struct CombinedModule {
    issue: CombineIssue, storage: *mut c_void, pool: *mut c_void,
    sections: *const CombinedModuleSection, section_count: u64, bytes: *const u8,
    symbols: *const CombineSymbol, symbol_count: u64,
    relocations: *const CombineRelocation, relocation_count: u64,
}
impl Drop for CombinedModule {
    fn drop(&mut self) { unsafe { release_module_image(self.storage, self.pool); } }
}

#[repr(C)]
struct PeWriteResult {
    bytes: crate::file_bytes::FileBytes,
    error: u64,
    status: CoffRelocationStatus,
    kind: u32,
}
#[repr(C)]
struct PeCombination { issue: CombineIssue, written: PeWriteResult }

unsafe extern "C" {
    #[link_name = "bootstrap.combine::module_image"]
    fn module_image(source: CombineSource, local: *const ModuleName<'_>, count: usize) -> CombinedModule;
    #[link_name = "bootstrap.combine::release"]
    fn release_projection(storage: *mut c_void);
    #[link_name = "bootstrap.combine::release_module_image"]
    fn release_module_image(storage: *mut c_void, pool: *mut c_void);
    #[link_name = "bootstrap.pe::link_objects"]
    fn write_pe(source: CombineSource, stack_reserve: u64) -> PeCombination;
}

#[repr(C)]
struct LinkProjection {
    storage: *mut c_void,
    source: CombineSource,
}

impl Drop for LinkProjection {
    fn drop(&mut self) { unsafe { release_projection(self.storage) }; }
}

fn combine_module(source: CombineSource, local: &[ModuleName<'_>]) -> Result<ModuleCode> {
    let owned = unsafe { module_image(source, local.as_ptr(), local.len()) };
    owned.issue.result()?;
    let sections_slice = if owned.section_count == 0 { &[] } else {
        unsafe { std::slice::from_raw_parts(owned.sections, owned.section_count as usize) }
    };
    let mut sections: Vec<ModuleSection> = sections_slice.iter().map(|row| ModuleSection {
        name: row.name.text().to_owned(),
        bytes: if row.byte_length == 0 { Vec::new() } else {
            unsafe { std::slice::from_raw_parts(owned.bytes.add(row.byte_offset as usize), row.byte_length as usize) }.to_vec()
        },
        flags: row.flags as u32,
        relocations: Vec::with_capacity(row.relocation_count as usize),
    }).collect();
    let symbols_slice = if owned.symbol_count == 0 { &[] } else {
        unsafe { std::slice::from_raw_parts(owned.symbols, owned.symbol_count as usize) }
    };
    let symbols = symbols_slice.iter().map(|row| {
        let name = CombineName { data: row.name, length: row.name_length as usize }.text().to_owned();
        (name, (row.section as usize, row.value as u32))
    }).collect::<BTreeMap<_, _>>();
    let relocations_slice = if owned.relocation_count == 0 { &[] } else {
        unsafe { std::slice::from_raw_parts(owned.relocations, owned.relocation_count as usize) }
    };
    for row in relocations_slice {
        let target = if row.target_kind == 0 {
            ModuleTarget::Section { section: row.section as usize, value: row.value as u32 }
        } else {
            ModuleTarget::Import(crate::ast::ExternalName {
                library: CombineName { data: row.library, length: row.library_length as usize }.text().to_owned(),
                symbol: CombineName { data: row.name, length: row.name_length as usize }.text().to_owned(),
            })
        };
        sections[row.source as usize].relocations.push(ModuleRelocation {
            offset: row.offset as usize, kind: row.kind as u16, target,
        });
    }
    Ok(ModuleCode { sections, symbols })
}

fn link_pe_image(source: CombineSource, stack_reserve: u64) -> Result<crate::file_bytes::FileBytes> {
    let PeCombination { issue, written } = unsafe { write_pe(source, stack_reserve) };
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
    Ok(written.bytes)
}

fn extent(bytes: &LinkSectionBytes<'_>) -> (*const u8, usize) {
    let bytes = bytes.as_ref();
    (bytes.as_ptr(), bytes.len())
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
pub(super) struct ResourceModule { prefix: ImportBytes, abi: ImportBytes, types: u64, programs: u64 }

impl ResourceModule {
    pub(super) fn borrow(row: &crate::object::ResourceBinding) -> Self {
        Self {
            prefix: ImportBytes::new(&row.prefix), abi: ImportBytes::borrow(&row.abi),
            types: row.types.into(), programs: row.programs.into(),
        }
    }
}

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
            Some(row) => Self { module: ResourceModule::borrow(row), present: 1 },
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
struct GeneratedResourceSection { name: ImportBytes, bytes: *const u8, byte_length: u64, flags: u64 }
#[repr(C)]
struct GeneratedResourceDefinition { name: ImportBytes, section: u64, value: u32, function: u32 }
#[repr(C)]
struct GeneratedResourceRelocation { name: ImportBytes, library: ImportBytes, section: u64, offset: u64, kind: u64 }
#[repr(C)]
struct GeneratedResourceObject {
    issue: ResourceIssue, storage: *mut c_void,
    sections: *const GeneratedResourceSection, section_count: u64,
    definitions: *const GeneratedResourceDefinition, definition_count: u64,
    relocations: *const GeneratedResourceRelocation, relocation_count: u64,
}
impl Drop for GeneratedResourceObject {
    fn drop(&mut self) { unsafe { release_generated_object(self.storage); } }
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_resources::generate_object"]
    fn generate_resource_object(modules: *const ResourceModule, count: u64, root: ResourceRoot) -> GeneratedResourceObject;
    #[link_name = "bootstrap.native_resources::release_generated_object"]
    fn release_generated_object(storage: *mut c_void);
}

fn resource_object(
    modules: &[ResourceModule], types: u64, programs: u64,
    runtime: &[ResourceRuntime], locals: &[ResourceLocal],
) -> Result<Option<Object>> {
    let root = ResourceRoot {
        locals: locals.as_ptr(), local_count: locals.len(), runtime: runtime.as_ptr(), runtime_count: runtime.len(),
        abi: ImportBytes::borrow(crate::resource::ABI), runtime_library: ImportBytes::new(crate::resource::RUNTIME_LIBRARY),
        types, programs,
    };
    let generated = unsafe { generate_resource_object(modules.as_ptr(), modules.len() as u64, root) };
    generated.issue.result()?;
    if generated.section_count == 0 { return Ok(None); }
    let sec_rows = unsafe { std::slice::from_raw_parts(generated.sections, generated.section_count as usize) };
    let mut sections: Vec<_> = sec_rows.iter().map(|row| Section::initialized(Section {
        name: unsafe { row.name.text() }.to_owned(),
        bytes: unsafe { std::slice::from_raw_parts(row.bytes, row.byte_length as usize) }.to_vec(),
        flags: row.flags as u32, associated: Vec::new(),
        #[cfg(feature = "compiler")]
        layout: None,
        relocations: Vec::new(),
    })).collect();
    let def_rows = if generated.definition_count == 0 { &[] } else {
        unsafe { std::slice::from_raw_parts(generated.definitions, generated.definition_count as usize) }
    };
    let symbols = def_rows.iter().map(|row| Symbol {
        definition: Definition {
            name: unsafe { row.name.text() }.to_owned(), section: row.section as usize,
            value: row.value, function: row.function != 0,
        },
        contract: Vec::new(),
    }).collect();
    let mut imports = BTreeMap::new();
    let rel_rows = if generated.relocation_count == 0 { &[] } else {
        unsafe { std::slice::from_raw_parts(generated.relocations, generated.relocation_count as usize) }
    };
    for row in rel_rows {
        let name = unsafe { row.name.text() }.to_owned();
        let target = if row.library.length == 0 {
            imports.entry(name.clone()).or_default();
            Target::Symbol(name)
        } else {
            Target::Import(crate::object::Import { dll: unsafe { row.library.text() }.to_owned(), name })
        };
        sections[row.section as usize].relocations.push(Relocation {
            offset: row.offset as usize, kind: row.kind as u16, target,
        });
    }
    Ok(Some(Object {
        name: "@blink.resources@".into(),
        kind: Kind::Module { interface: "".into(), requirements: Default::default(), stack_bytes: 0 },
        sections, symbols, imports, archive: None, stack: Vec::new(),
    }))
}

#[derive(Clone,Copy)]#[repr(C)]
struct ObjectView {
    kind:u64,name:ImportBytes,section_start:u64,section_count:u64,symbol_start:u64,symbol_count:u64,
    import_start:u64,import_count:u64,export_start:u64,export_count:u64,code_start:u64,code_count:u64,
    frame_start:u64,frame_count:u64,prefix:ImportBytes,archive:u64,has_resources:u64,selected:u64,active_archive:u64,keep_archive:u64,borrowed:u64,stack_bytes:u64,
    relocation_start:u64,relocation_count:u64,source:u64,
}
#[derive(Clone,Copy)]#[repr(C)]
struct SectionView {owner:u64,flags:u64,associated:*const usize,associated_count:u64,relocation_start:u64,relocation_count:u64,live:u64,mapping:u64,name:ImportBytes,body:*const u8,length:u64,zero_fill:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct RelocationView {kind:u64,section:u64,name:ImportBytes,dll:ImportBytes,rewrite:u64,offset:u64,coff_kind:u64,value:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct SymbolView {name:ImportBytes,contract:ImportBytes,owner:u64,section:u64,keep:u64,value:u64,function:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct ImportView {name:ImportBytes,contract:ImportBytes}
#[derive(Clone,Copy)]#[repr(C)]
struct ExportView {name:ImportBytes,keep:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct FrameView {section:u64,present:u64,keep:u64,mapping:u64,start:u64,original:*const stack::Frame}
#[repr(C)]
pub(crate) struct RootBindings<'a> {
    rows: *const c_void,
    count: u64,
    owner: PhantomData<&'a [u8]>,
}
impl Drop for RootBindings<'_> {
    fn drop(&mut self) {
        unsafe { release_root_contracts(self.rows) };
    }
}
#[repr(C)]
struct RootBinding<'a> {
    roots: RootBindings<'a>,
    missing: ImportBytes,
}
#[repr(u32)]
#[expect(dead_code, reason = "contract decoding in Blink produces these results")]
enum WireRootStatus { Ready, Overflow, Truncated, InvalidName, Duplicate, Trailing }

#[repr(C)]
struct WireRootBinding<'a> {
    binding: RootBinding<'a>,
    diagnostic: ImportBytes,
    status: WireRootStatus,
}

impl<'a> RootBinding<'a> {
    fn into_roots(self) -> std::result::Result<RootBindings<'a>, String> {
        if self.missing.bytes.is_null() {
            Ok(self.roots)
        } else {
            Err(format!("缺少模块函数接口 {}", text(&self.missing)))
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.entry_contracts::bind_wire_root_contracts"]
    fn bind_wire_roots<'a>(names: *const ModuleName<'a>, count: u64, input: ImportBytes) -> WireRootBinding<'a>;
    #[link_name = "bootstrap.native_select::bind_root_contracts"]
    fn bind_native_roots<'a>(names: *const ModuleName<'a>, count: u64, context: *const c_void,
        lookup: unsafe extern "C" fn(*const c_void, ImportBytes) -> ImportBytes) -> RootBinding<'a>;
    #[link_name = "bootstrap.native_select::release_root_contracts"]
    fn release_root_contracts(rows: *const c_void);
}

unsafe extern "C" fn lookup_contract<'a, F>(context: *const c_void, name: ImportBytes) -> ImportBytes
where
    F: Fn(&str) -> Option<&'a [u8]>,
{
    let lookup = unsafe { &*context.cast::<F>() };
    lookup(text(&name)).map_or(ImportBytes { bytes: std::ptr::null(), length: 0 }, borrowed)
}

pub(crate) fn bind_root_contracts<'a, F>(
    names: &[ModuleName<'a>], lookup: F,
) -> std::result::Result<RootBindings<'a>, String>
where
    F: Fn(&str) -> Option<&'a [u8]>,
{
    let binding = unsafe {
        bind_native_roots(names.as_ptr(), names.len() as u64, std::ptr::from_ref(&lookup).cast(), lookup_contract::<F>)
    };
    binding.into_roots()
}

fn bind_wire_root_contracts<'a>(names: &[ModuleName<'a>], contracts: &'a [u8]) -> Result<RootBindings<'a>> {
    let result = unsafe { bind_wire_roots(names.as_ptr(), names.len() as u64, borrowed(contracts)) };
    match result.status {
        WireRootStatus::Ready => Ok(result.binding.into_roots()?),
        WireRootStatus::Overflow => Err("模块接口长度溢出".into()),
        WireRootStatus::Truncated => Err("模块接口被截断".into()),
        WireRootStatus::InvalidName => {
            let bytes = unsafe { std::slice::from_raw_parts(result.diagnostic.bytes, result.diagnostic.length as usize) };
            Err(std::str::from_utf8(bytes).unwrap_err().into())
        }
        WireRootStatus::Duplicate => Err(format!("duplicate CPU entry contract {}", text(&result.diagnostic)).into()),
        WireRootStatus::Trailing => Err("模块接口有未消费内容".into()),
    }
}

#[repr(C)]
struct View {
    objects:*mut ObjectView,object_count:u64,sections:*mut SectionView,section_count:u64,
    relocations:*mut RelocationView,symbols:*mut SymbolView,symbol_count:u64,imports:*mut ImportView,
    exports:*mut ExportView,code:*mut ImportBytes,frames:*mut FrameView,
    runtime:*mut ResourceRuntime,runtime_count:u64,library_count:u64,
}
#[derive(Clone,Copy)]#[repr(C)]
struct Params {native_mode:u64,roots:*const c_void,root_count:u64,types:u64,programs:u64,runtime_library:ImportBytes}
#[repr(u32)]
enum AppendStatus { Unchanged, Appended, Failed }
#[derive(Clone,Copy)]#[repr(C)]
struct ResourceRequest {runtime:*const ResourceRuntime,runtime_count:u64,locals:*const ResourceLocal,local_count:u64,types:u64,programs:u64}
#[repr(C)]
#[derive(Clone,Copy)]
struct LocalSlots {rows:*const ResourceLocal,count:u64}
#[repr(C)]
struct SelectionResult {error:u64,name:ImportBytes,owner:ImportBytes,entry:u64,plan:EntryPlan,slots:LocalSlots}
#[repr(C)]
struct SelectionProduct { result: SelectionResult, view: View }
impl Drop for SelectionProduct {
    fn drop(&mut self) {
        unsafe { release_selection(self); }
    }
}

#[repr(C)]
struct SelectionInput {
    objects: u64,
    libraries: u64,
    runtime: u64,
}

#[repr(C)]
struct SelectionHost {
    object: unsafe extern "C" fn(*const c_void, u64) -> ObjectView,
    rows: unsafe extern "C" fn(*const c_void, u64, &ObjectView, &View),
    runtime: unsafe extern "C" fn(*const c_void, u64) -> ImportBytes,
    extract: unsafe extern "C" fn(*mut c_void, u64, ImportBytes) -> AppendStatus,
    archive: unsafe extern "C" fn(*mut c_void, u64) -> u64,
    resources: unsafe extern "C" fn(*mut c_void, &View, ResourceRequest) -> AppendStatus,
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_select::choose"]
    fn choose(input: SelectionInput, params: Params, context: *mut c_void, host: SelectionHost) -> SelectionProduct;
    #[link_name = "bootstrap.native_select::release_selection"]
    fn release_selection(product: &SelectionProduct);
    #[link_name = "bootstrap.combine::retain_selection"]
    fn retain_selection(view: &mut View);
    #[link_name = "bootstrap.combine::project_selection"]
    fn project_selection(product: &SelectionProduct) -> LinkProjection;
    #[link_name = "bootstrap.combine::encode_selected_coff"]
    fn encode_selected_coff(view: &View, index: u64, imports: *mut c_void) -> CoffEncoded;
}
fn borrowed(bytes:&[u8])->ImportBytes {ImportBytes{bytes:bytes.as_ptr(),length:bytes.len() as u64}}
fn text(bytes: &ImportBytes) -> &str { unsafe { bytes.text() } }
struct Context<'a, Payload> {
    sources: Vec<Source<'a, Payload>>,
    libraries: Vec<Library>,
    stack_output: bool,
    extent: fn(&Payload) -> (*const u8, usize),
    error: Option<Box<dyn std::error::Error>>,
}

impl<'a, Payload> Context<'a, Payload> {
    fn append_result(&mut self, result: Result<Option<Object<Payload>>>) -> AppendStatus {
        match result {
            Ok(Some(object)) => {
                self.sources.push(Source::Owned(object));
                AppendStatus::Appended
            }
            Ok(None) => AppendStatus::Unchanged,
            Err(error) => {
                self.error = Some(error);
                AppendStatus::Failed
            }
        }
    }
}

fn describe_object<Payload>(object: &Object<Payload>, source: u64, is_borrowed: bool, stack_output: bool) -> ObjectView {
    let (kind, stack_bytes) = match object.kind {
        Kind::Module { stack_bytes, .. } => (0, stack_bytes),
        Kind::Application { stack_bytes } => (1, stack_bytes),
        Kind::Library { .. } => (2, 0),
    };
    let archive = object.archive.as_ref();
    let resources = archive.and_then(|archive| archive.resources.as_ref());
    ObjectView {
        kind,
        name: ImportBytes::new(&object.name),
        section_start: 0,
        section_count: object.sections.len() as u64,
        symbol_start: 0,
        symbol_count: object.symbols.len() as u64,
        import_start: 0,
        import_count: object.imports.len() as u64,
        export_start: 0,
        export_count: archive.map_or(0, |archive| archive.exports.len() as u64),
        code_start: 0,
        code_count: resources.map_or(0, |resources| resources.code.len() as u64),
        frame_start: 0,
        frame_count: if stack_output { object.stack.len() as u64 } else { 0 },
        prefix: resources.map_or_else(|| ImportBytes::new(""), |resources| ImportBytes::new(&resources.prefix)),
        archive: u64::from(archive.is_some()),
        has_resources: u64::from(resources.is_some()),
        selected: 0,
        active_archive: 0,
        keep_archive: 0,
        borrowed: u64::from(is_borrowed),
        stack_bytes: u64::from(stack_bytes),
        relocation_start: 0,
        source,
        relocation_count: object.sections.iter().map(|section| section.relocations.len() as u64).sum(),
    }
}

unsafe extern "C" fn object_view<Payload>(context: *const c_void, index: u64) -> ObjectView {
    let context = unsafe { &*context.cast::<Context<'_, Payload>>() };
    match &context.sources[index as usize] {
        Source::Owned(object) => describe_object(object, index, false, context.stack_output),
        Source::Borrowed(object) => describe_object(object, index, true, context.stack_output),
    }
}

unsafe fn write_object_rows<Payload>(object: &Object<Payload>, index: u64, row: &ObjectView, view: &View, extent: impl Fn(&Payload) -> (*const u8, usize)) {
    let empty = ImportBytes::new("");
    let mut relocation_index = row.relocation_start as usize;
    for (offset, section) in object.sections.iter().enumerate() {
        let (body, length, zero_fill) = match &section.bytes {
            SectionData::Initialized(bytes) => { let (data, length) = extent(bytes); (data, length, 0) }
            SectionData::ZeroFill(length) => (std::ptr::null(), *length, 1),
        };
        let section_row = SectionView {
            owner: index, flags: section.flags.into(), associated: section.associated.as_ptr(),
            associated_count: section.associated.len() as u64,
            relocation_start: relocation_index as u64, relocation_count: section.relocations.len() as u64,
            live: 0, mapping: 0, name: ImportBytes::new(&section.name), body, length: length as u64, zero_fill,
        };
        unsafe { view.sections.add(row.section_start as usize + offset).write(section_row); }
        for relocation in &section.relocations {
            let (kind, section, value, name, dll) = match &relocation.target {
                Target::Section(section, value) => (0, *section as u64, u64::from(*value), empty, empty),
                Target::Symbol(name) => (1, 0, 0, ImportBytes::new(name), empty),
                Target::Import(import) => (2, 0, 0, ImportBytes::new(&import.name), ImportBytes::new(&import.dll)),
            };
            unsafe { view.relocations.add(relocation_index).write(RelocationView {
                kind, section, name, dll, rewrite: 0, offset: relocation.offset as u64,
                coff_kind: u64::from(relocation.kind), value,
            }); }
            relocation_index += 1;
        }
    }
    for (offset, symbol) in object.symbols.iter().enumerate() {
        let value = SymbolView {
            name: ImportBytes::new(&symbol.definition.name), contract: borrowed(&symbol.contract),
            owner: index, section: symbol.definition.section as u64, keep: 0,
            value: u64::from(symbol.definition.value), function: u64::from(symbol.definition.function),
        };
        unsafe { view.symbols.add(row.symbol_start as usize + offset).write(value); }
    }
    for (offset, (name, contract)) in object.imports.iter().enumerate() {
        let value = ImportView { name: ImportBytes::new(name), contract: borrowed(contract) };
        unsafe { view.imports.add(row.import_start as usize + offset).write(value); }
    }
    if let Some(archive) = &object.archive {
        let keep = u64::from(row.kind != 0);
        for (offset, name) in archive.exports.iter().enumerate() {
            unsafe { view.exports.add(row.export_start as usize + offset).write(ExportView { name: ImportBytes::new(name), keep }); }
        }
        if let Some(res) = &archive.resources {
            for (offset, name) in res.code.iter().enumerate() {
                unsafe { view.code.add(row.code_start as usize + offset).write(ImportBytes::new(name)); }
            }
        }
    }
    for (index, frame) in object.stack.iter().take(row.frame_count as usize).enumerate() {
        let value = FrameView {
            section: frame.coff.map_or(0, |(section, _)| section as u64),
            present: u64::from(frame.coff.is_some()), keep: 0, mapping: 0,
            start: frame.coff.map_or(0, |(_, start)| u64::from(start)), original: frame,
        };
        unsafe { view.frames.add(row.frame_start as usize + index).write(value); }
    }
}

unsafe extern "C" fn object_rows<Payload>(context: *const c_void, index: u64, row: &ObjectView, view: &View) {
    let context = unsafe { &*context.cast::<Context<'_, Payload>>() };
    unsafe {
        match &context.sources[index as usize] {
            Source::Owned(object) => write_object_rows(object, index, row, view, context.extent),
            Source::Borrowed(object) => write_object_rows(object, index, row, view, |bytes| (bytes.as_ptr(), bytes.len())),
        }
    }
}

unsafe extern "C" fn runtime_name(_: *const c_void, index: u64) -> ImportBytes {
    ImportBytes::new(crate::resource::MODULE_RUNTIME_SYMBOLS[index as usize])
}

unsafe fn row_slice<'a, T>(rows: *const T, start: u64, count: u64) -> &'a [T] {
    if count == 0 { return &[]; }
    unsafe { std::slice::from_raw_parts(rows.add(start as usize), count as usize) }
}

unsafe extern "C" fn extract<Payload: ReadSection>(
    context: *mut c_void, library: u64, name: ImportBytes,
) -> AppendStatus {
    let context = unsafe { &mut *context.cast::<Context<'_, Payload>>() };
    let result = context.libraries[library as usize].extract(text(&name), context.stack_output);
    context.append_result(result)
}
unsafe extern "C" fn native_archive<Payload>(context: *mut c_void, index: u64) -> u64 {
    let context = unsafe { &mut *context.cast::<Context<'_, Payload>>() };
    let result = Library::native(context.sources[index as usize].archive().unwrap().bytes.clone());
    match result {
        Ok(library) => {
            context.libraries.push(library);
            context.libraries.len() as u64
        }
        Err(error) => {
            context.error = Some(error);
            0
        }
    }
}
unsafe extern "C" fn binding<Payload: ReadSection>(
    context: *mut c_void, view: &View, request: ResourceRequest,
) -> AppendStatus {
    let context=unsafe{&mut *context.cast::<Context<'_, Payload>>()};
    let runtime=unsafe{std::slice::from_raw_parts(request.runtime,request.runtime_count as usize)};
    let locals = if request.local_count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(request.locals, request.local_count as usize) }
    };
    // B activates archives from live sections. Borrow those sources in their original order.
    let modules: Vec<ResourceModule> = context.sources.iter().enumerate().filter_map(|(index, source)| {
        (unsafe { (*view.objects.add(index)).active_archive != 0 })
            .then(|| source.archive().unwrap().resources.as_ref())
            .flatten()
            .map(ResourceModule::borrow)
    }).collect();
    let result = resource_object(&modules, request.types, request.programs, runtime, locals)
        .map(|code| code.map(Payload::from_generated));
    context.append_result(result)
}
fn entry<'a, Payload: ReadSection>(
    inputs: Inputs<'a, Payload>, stack_output: bool, extent: fn(&Payload) -> (*const u8, usize),
) -> Result<Selection<'a, Payload>> {
    select(inputs, Roots::Entry { stack_output }, extent)
}
fn select<'a, Payload: ReadSection>(
    inputs: Inputs<'a, Payload>, roots: Roots<'_>,
    extent: fn(&Payload) -> (*const u8, usize),
) -> Result<Selection<'a, Payload>> {
    let (native_mode, types, programs, roots, root_count, stack_output) = match roots {
        Roots::Entry { stack_output } => (0, 0, 0, std::ptr::null(), 0, stack_output),
        Roots::Symbols(roots, types, programs) => (1, u64::from(types), u64::from(programs), roots.rows, roots.count, false),
    };
    let mut context = Context { sources: inputs.sources, libraries: inputs.libraries, stack_output, extent, error: None };
    let input = SelectionInput {
        objects: context.sources.len() as u64,
        libraries: context.libraries.len() as u64,
        runtime: if native_mode != 0 { crate::resource::MODULE_RUNTIME_SYMBOLS.len() as u64 } else { 0 },
    };
    let params = Params { native_mode, types, programs, roots, root_count, runtime_library: ImportBytes::new(crate::resource::RUNTIME_LIBRARY) };
    let host = SelectionHost {
        object: object_view::<Payload>, rows: object_rows::<Payload>, runtime: runtime_name,
        extract: extract::<Payload>, archive: native_archive::<Payload>, resources: binding::<Payload>,
    };
    let mut product = unsafe { choose(input, params, std::ptr::from_mut(&mut context).cast(), host) };
    let result = &product.result;
    match result.error{
        0=>{},
        1=>return Err("原生链接需要且只能有一个实际应用或算法库入口对象".into()),
        2=>return Err(format!("重复定义模块符号 {}",text(&result.name)).into()),
        3=>return Err(format!("未定义模块符号 {}",text(&result.name)).into()),
        4=>return Err(format!("模块接口不匹配 {}；调用方与定义须使用相同的类型、布局、访问及函数事实",text(&result.name)).into()),
        5=>return Err(format!("静态库目录选中的模块 {} 未定义请求符号 {}",text(&result.owner),text(&result.name)).into()),
        6=>return Err(format!("模块资源缺少所属CPU入口 {}",text(&result.name)).into()),
        7=>return Err(context.error.take().unwrap()),
        8=>return Err(format!("模块 {} 的实际引用缺少导入合同 {}",text(&result.owner),text(&result.name)).into()),
        9=>return Err("无法为链接选择分配内存".into()),
        code=>return Err(format!("原生链接选择失败 {code}").into()),
    }
    unsafe { retain_selection(&mut product.view) };
    Ok(Selection { product, sources: context.sources })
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
