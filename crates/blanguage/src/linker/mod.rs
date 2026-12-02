//! 独立链接阶段只读取 COFF 目标文件及其已编译静态库，不调用 B／Rust 编译器。
mod combine;
mod selection;
use selection::entry;
pub(crate) use selection::{RootBindings, bind_root_contracts};
mod imports;
pub use imports::host_archive;
mod resources;
pub(crate) mod native;
use crate::{
    object::{Archive, Definition, Input, LinkSectionBytes, Object, ObjectBytes, ReadSection, Section, SectionData, stack},
};
use std::path::Path;
pub(crate) type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
pub fn link(input: &Path, output: &Path) -> Result<()> {
    link_inputs(&[input], output)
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
            stack_output,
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
        file_bytes::{FileBytes, HostFilePart, HostWriteResult, host_path},
        source_path::UnitSpan,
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
        #[link_name = "bootstrap.host_sdk::write_disk_stack_report"]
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
        path: UnitSpan::of(&path[..path.len() - 1]),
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
            files.as_mut_ptr(), files.len(), UnitSpan::of(&output[..output.len() - 1]),
            UnitSpan::of(&parent[..parent.len() - 1]), ptr::from_mut(&mut report).cast(),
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
        let code = stack::Code {
            target: &|section, slot| (&object.sections[section].relocations[slot].target).into(),
            frames: &object.stack,
            definitions: stack::Definitions::Linked(&object.definitions),
        };
        Ok(stack::report(&object.name, code, budget, reserve, runtime))
    } else {
        combine::report(objects, budget, reserve, runtime)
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
        file_bytes::{FileBytes, HostFilePart, HostWriteResult, host_path},
        object::{InstalledSdk, NativeImports, encode_native, encode_native_with_imports},
        source_path,
    };
    use super::resources::Generated;
    use std::{ffi::c_void, io, os::windows::{ffi::OsStrExt, process::ExitStatusExt}, process::ExitStatus, ptr};

    #[repr(C)]
    struct PathUnits { data: *const u16, length: usize }

    impl PathUnits {
        fn of(units: &[u16]) -> Self { Self { data: units.as_ptr(), length: units.len() } }
        fn terminated(units: &[u16]) -> Self { Self::of(&units[..units.len() - 1]) }
        fn absent() -> Self { Self { data: ptr::null(), length: 0 } }
    }

    #[repr(C)]
    struct LinkBindings { header: HostFilePart, rust: HostFilePart, prefix: HostFilePart }

    #[repr(C)]
    struct LinkRequest {
        path: PathUnits,
        parent: PathUnits,
        plan: EntryPlan,
        bindings: LinkBindings,
        sdk_prefix: HostFilePart,
        objects: usize,
    }

    #[repr(C)]
    struct LinkArchive { bytes: HostFilePart, libraries: usize, exports: usize }

    #[repr(C)]
    struct LinkLaunch { directory: PathUnits, identity: PathUnits }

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
        resources: unsafe extern "C" fn(*mut c_void) -> bool,
        input: unsafe extern "C" fn(*mut c_void, LinkInputKind, usize) -> LinkInput,
        consumed: unsafe extern "C" fn(*mut c_void),
        sdk: unsafe extern "C" fn(*mut c_void) -> PathUnits,
        program_files: unsafe extern "C" fn(*mut c_void) -> PathUnits,
        launch: unsafe extern "C" fn(*mut c_void) -> LinkLaunch,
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
    enum LinkFailure { None, Native, MissingArchive, LibraryName, NoProduct }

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
    struct ProcessOutput { stdout: FileBytes, stderr: FileBytes, exit_code: u32, status: u32 }

    impl ProcessOutput {
        fn checked_status(&self) -> io::Result<ExitStatus> {
            if self.status != 0 { return Err(io::Error::from_raw_os_error(self.status as i32)); }
            self.stdout.check()?;
            self.stderr.check()?;
            Ok(ExitStatus::from_raw(self.exit_code))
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
    }

    fn invalid_tool_name() -> io::Error {
        io::Error::new(io::ErrorKind::InvalidInput, "file name contained an unexpected NUL byte")
    }

    impl LinkResult {
        fn into_result(self, path: &Path) -> Result<()> {
            self.written.into_result()?;
            match self.output {
                LinkFailure::None => return Ok(()),
                LinkFailure::MissingArchive => return Err("DLL 目标文件没有静态目标库".into()),
                LinkFailure::LibraryName => return Err("DLL 文件名不是 UTF-8".into()),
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
        objects: &'a [Selected<LinkSectionBytes<'code>>],
        binding: Option<Generated>,
        sdk: Option<(InstalledSdk, Vec<u16>)>,
        imports: NativeImports<'a>,
        bytes: Vec<u8>,
        program_files: Vec<u16>,
        directory: Vec<u16>,
        identity: Vec<u16>,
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

    unsafe extern "C" fn link_resources(context: *mut c_void) -> bool {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        let archives = link.objects.iter().filter_map(|object| object.archive.as_ref());
        match resources::resources(archives, 0, 0, &[], &[], None) {
            Ok(binding) => { link.binding = binding; true }
            Err(error) => { link.error = Err(error); false }
        }
    }

    impl Link<'_, '_> {
        fn encode(&mut self, kind: LinkInputKind, index: usize) -> Result<Option<Vec<u8>>> {
            Ok(match kind {
                LinkInputKind::Archive => unreachable!("native archive bytes already borrowed"),
                LinkInputKind::Code => {
                    let object = &self.objects[index];
                    Some(encode_native_with_imports(
                        &object.name, &object.sections, &object.definitions, &mut self.imports,
                    )?)
                }
                LinkInputKind::Imports => {
                    if self.imports.is_empty() { return Ok(None); }
                    Some(std::mem::take(&mut self.imports).append_archive(None)?)
                }
                LinkInputKind::Resources => {
                    let Some(binding) = self.binding.take() else { return Ok(None) };
                    Some(encode_native(Generated::NAME, &binding.sections, &binding.definitions)?)
                }
            })
        }
    }

    unsafe extern "C" fn link_input(context: *mut c_void, kind: LinkInputKind, index: usize) -> LinkInput {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        link.bytes = Vec::new();
        match link.encode(kind, index) {
            Ok(Some(bytes)) => {
                link.bytes = bytes;
                LinkInput { bytes: link.bytes.as_slice().into(), failed: 0 }
            }
            Ok(None) => LinkInput { bytes: HostFilePart::absent(), failed: 0 },
            Err(error) => {
                link.error = Err(error);
                LinkInput { bytes: HostFilePart::absent(), failed: 1 }
            }
        }
    }

    unsafe extern "C" fn release_input(context: *mut c_void) {
        unsafe { &mut *context.cast::<Link<'_, '_>>() }.bytes = Vec::new();
    }

    unsafe extern "C" fn open_sdk(context: *mut c_void) -> PathUnits {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        match InstalledSdk::open().and_then(|sdk| host_path(&sdk.root).map(|path| (sdk, path))) {
            Ok(sdk) => PathUnits::terminated(&link.sdk.insert(sdk).1),
            Err(error) => {
                link.error = Err(error.into());
                PathUnits::absent()
            }
        }
    }

    unsafe extern "C" fn program_files(context: *mut c_void) -> PathUnits {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        let result: Result<Vec<u16>> = std::env::var_os("ProgramFiles(x86)").ok_or_else(|| "缺少 Windows ProgramFiles(x86)".into())
            .and_then(|value| host_path(Path::new(&value)).map_err(Into::into));
        match result {
            Ok(units) => { link.program_files = units; PathUnits::terminated(&link.program_files) }
            Err(error) => { link.error = Err(error); PathUnits::absent() }
        }
    }

    unsafe extern "C" fn launch(context: *mut c_void) -> LinkLaunch {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        match std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH) {
            Ok(created) => {
                link.identity = format!("{}-{}", std::process::id(), created.as_nanos()).encode_utf16().collect();
                link.directory = std::env::temp_dir().as_os_str().encode_wide().collect();
                LinkLaunch { directory: PathUnits::of(&link.directory), identity: PathUnits::of(&link.identity) }
            }
            Err(error) => {
                link.error = Err(error.into());
                LinkLaunch { directory: PathUnits::absent(), identity: PathUnits::absent() }
            }
        }
    }

    unsafe extern "C" fn link_pe(context: *mut c_void, reserve: u64) -> HostFilePart {
        let link = unsafe { &mut *context.cast::<Link<'_, '_>>() };
        match combine::link_pe(link.objects, reserve) {
            Ok(bytes) => { link.bytes = bytes; link.bytes.as_slice().into() }
            Err(error) => { link.error = Err(error); HostFilePart::absent() }
        }
    }

    pub(super) fn link_objects<'a>(inputs: Inputs<'a, LinkSectionBytes<'a>>, path: &Path) -> Result<()> {
        let Selection { objects, plan } = entry(inputs, false, |bytes| LinkSectionBytes::Borrowed(bytes))?;
        let output = source_path::absolute(path)?;
        let path = host_path(&output)?;
        let parent = host_path(output.parent().unwrap())?;
        let (header, rust, prefix) = objects[0].library.as_ref().map_or(("", "", ""), |binding|
            (binding.header.as_str(), binding.binding.as_str(), binding.prefix.as_str()));
        let request = LinkRequest {
            path: PathUnits::terminated(&path), parent: PathUnits::terminated(&parent),
            plan, objects: objects.len(), sdk_prefix: crate::object::SDK_RUNTIME.as_bytes().into(),
            bindings: LinkBindings {
                header: header.as_bytes().into(), rust: rust.as_bytes().into(), prefix: prefix.as_bytes().into(),
            },
        };
        let mut link = Link {
            objects: &objects, binding: None, sdk: None, imports: NativeImports::default(),
            bytes: Vec::new(), program_files: Vec::new(), directory: Vec::new(), identity: Vec::new(), error: Ok(()),
        };
        let result = unsafe { deliver_link_output(request, LinkCallbacks {
            context: ptr::from_mut(&mut link).cast(), archive: link_archive, name: link_name,
            resources: link_resources, input: link_input, consumed: release_input,
            sdk: open_sdk, program_files, launch, pe: link_pe,
        }) };
        link.error?;
        result.into_result(&output)
    }
}
