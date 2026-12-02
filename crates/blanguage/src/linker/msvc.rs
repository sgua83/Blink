//! Rust 执行框架的静态目标库使用既有 Windows 本机链接工具；不执行源码编译。
use super::{Result, Selected, resources::{Generated, ImportBytes}};
use crate::{
    file_bytes::{FileBytes, HostWriteResult, host_path},
    object::{InstalledSdk, LinkSectionBytes, NativeImports, encode_native, encode_native_with_imports},
};
use std::{
    ffi::c_void,
    io,
    os::windows::{
        ffi::OsStrExt,
        process::ExitStatusExt,
    },
    path::Path,
    process::ExitStatus,
    ptr,
};
#[repr(C)]
struct HostWide {
    data: *const u16,
    first: u32,
    units: u32,
    status: i32,
}

#[repr(u32)]
#[derive(Clone, Copy)]
enum HostText {
    LinkOutput = 0,
}

impl HostWide {
    fn consume<T>(self, copy: impl FnOnce(&[u16]) -> T) -> io::Result<T> {
        // A successful decode owns this initialized span until the copy ends.
        let units = unsafe {
            std::slice::from_raw_parts(self.data.add(self.first as usize), self.units as usize)
        };
        let result = copy(units);
        if unsafe { release_host_wide(self.data) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(result)
    }
}

#[repr(C)]
struct HostProcessOutput {
    stdout: FileBytes,
    stderr: FileBytes,
    exit_code: u32,
    status: u32,
}

#[repr(C)]
struct MsvcGroup<T> {
    spans: *const T,
    count: u64,
}

impl<T> From<&[T]> for MsvcGroup<T> {
    fn from(spans: &[T]) -> Self {
        Self { spans: spans.as_ptr(), count: spans.len() as u64 }
    }
}

#[repr(C)]
struct MsvcName<'a> {
    bytes: *const u8,
    length: usize,
    sdk_relative: u64,
    borrowed: std::marker::PhantomData<&'a str>,
}

impl<'a> MsvcName<'a> {
    fn new(text: &'a str) -> Self {
        Self { bytes: text.as_ptr(), length: text.len(), sdk_relative: 0, borrowed: std::marker::PhantomData }
    }

}

unsafe extern "C" {
    #[link_name = "bootstrap.msvc_link::link_selected"]
    fn link_selected(sources: LinkSources<'_>, paths: LinkPaths, host: LinkCallbacks) -> LinkResult;
    #[link_name = "bootstrap.host_sdk::discover_msvc_tools"]
    fn discover_msvc_tools(program_files: ToolPath) -> MsvcTools;
    #[link_name = "bootstrap.host_sdk::decode_host_text"]
    fn decode_host_text(input: *const u8, bytes: i32, kind: HostText) -> HostWide;
    #[link_name = "bootstrap.host_sdk::release_host_wide"]
    fn release_host_wide(data: *const u16) -> i32;
}

fn host_text<T>(bytes: &[u8], kind: HostText, copy: impl FnOnce(&[u16]) -> T) -> Result<T> {
    if bytes.is_empty() {
        return Ok(copy(&[]));
    }
    let decoded = unsafe { decode_host_text(bytes.as_ptr(), i32::try_from(bytes.len())?, kind) };
    if decoded.status != 0 {
        return Err(io::Error::from_raw_os_error(decoded.status).into());
    }
    Ok(decoded.consume(copy)?)
}

impl HostProcessOutput {
    fn checked_status(&self) -> io::Result<ExitStatus> {
        if self.status != 0 {
            return Err(io::Error::from_raw_os_error(self.status as i32));
        }
        self.stdout.check()?;
        self.stderr.check()?;
        Ok(ExitStatus::from_raw(self.exit_code))
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ToolPath { data: *const u16, length: usize }

impl ToolPath {
    fn of(units: &[u16]) -> Self {
        Self { data: units.as_ptr(), length: units.len() }
    }

}

#[allow(dead_code)]
#[repr(u32)]
enum MsvcDiscovery {
    Found, System, Locator, MissingTools, FileRead, VersionText, SdkRoot, MissingSdk,
    InvalidPath, TextLength,
}

#[repr(C)]
struct MsvcTools {
    paths: [ToolPath; 4],
    output: HostProcessOutput,
    failure: MsvcDiscovery,
    status: u32,
}

impl Drop for MsvcTools {
    fn drop(&mut self) {
        for path in &self.paths {
            if !path.data.is_null() {
                unsafe { release_host_wide(path.data); }
            }
        }
    }
}

fn invalid_tool_name() -> io::Error {
    io::Error::new(io::ErrorKind::InvalidInput, "file name contained an unexpected NUL byte")
}

fn tools() -> Result<MsvcTools> {
    let program_files = std::env::var_os("ProgramFiles(x86)").ok_or("缺少 Windows ProgramFiles(x86)")?;
    let units = host_path(Path::new(&program_files))?;
    let tools = unsafe {
        discover_msvc_tools(ToolPath { data: units.as_ptr(), length: units.len() - 1 })
    };
    match tools.failure {
        MsvcDiscovery::Found => Ok(tools),
        MsvcDiscovery::System => Err(io::Error::from_raw_os_error(tools.status as i32).into()),
        MsvcDiscovery::Locator => {
            let status = tools.output.checked_status()?;
            Err(format!("Visual Studio 工具定位失败（{}）\n{}{}", status,
                String::from_utf8_lossy(&tools.output.stdout),
                String::from_utf8_lossy(&tools.output.stderr)).into())
        }
        MsvcDiscovery::MissingTools => Err("未安装 Visual Studio C++ 本机工具".into()),
        MsvcDiscovery::FileRead => Err(tools.output.stdout.read_error().into()),
        MsvcDiscovery::VersionText => {
            const ERROR_NO_UNICODE_TRANSLATION: u32 = 1113;
            let error = if tools.status == ERROR_NO_UNICODE_TRANSLATION {
                io::Error::new(io::ErrorKind::InvalidData, "stream did not contain valid UTF-8")
            } else {
                io::Error::from_raw_os_error(tools.status as i32)
            };
            Err(error.into())
        }
        MsvcDiscovery::SdkRoot => Err(format!("无法读取 Windows SDK KitsRoot10：{}",
            io::Error::from_raw_os_error(tools.status as i32)).into()),
        MsvcDiscovery::MissingSdk => Err("Windows SDK 没有已安装的本机库".into()),
        MsvcDiscovery::InvalidPath => Err(invalid_tool_name().into()),
        MsvcDiscovery::TextLength => Err("out of range integral type conversion attempted".into()),
    }
}

#[repr(u32)]
#[allow(dead_code)]
enum LinkInputKind { Archive, Code, Imports, Resources }

#[repr(C)]
struct LinkInput {
    data: *const u8,
    bytes: usize,
    failed: u32,
}

#[repr(C)]
struct LinkSources<'a> {
    libraries: MsvcGroup<MsvcName<'a>>,
    exports: MsvcGroup<MsvcName<'a>>,
    sdk_prefix: ImportBytes,
    archives: usize,
    objects: usize,
}

#[repr(C)]
struct LinkPaths {
    directory: ToolPath,
    executable: ToolPath,
    output: ToolPath,
    search_paths: MsvcGroup<ToolPath>,
    identity: ToolPath,
    stack_reserve: u64,
    import_library: u32,
}

#[repr(C)]
struct LinkCallbacks {
    context: *mut c_void,
    input: unsafe extern "C" fn(*mut c_void, LinkInputKind, usize) -> LinkInput,
    consumed: unsafe extern "C" fn(*mut c_void),
    sdk: unsafe extern "C" fn(*mut c_void) -> ToolPath,
}

#[repr(u32)]
#[allow(dead_code)]
enum MsvcFailure { None, InvalidTool, InvalidText, TextLength, TextSystem }

#[repr(C)]
struct LinkResult {
    written: HostWriteResult,
    process: HostProcessOutput,
    cleanup: u32,
    failure: MsvcFailure,
    status: u32,
}

struct LinkHost<'a, 'code> {
    archive_objects: std::slice::Iter<'a, Selected<LinkSectionBytes<'code>>>,
    objects: &'a [Selected<LinkSectionBytes<'code>>],
    binding: Option<Generated>,
    sdk: Option<(InstalledSdk, Vec<u16>)>,
    imports: NativeImports<'a>,
    bytes: Vec<u8>,
    error: Result<()>,
}

impl LinkHost<'_, '_> {
    fn input(&mut self, kind: LinkInputKind, index: usize) -> Result<Option<&[u8]>> {
        self.bytes = Vec::new();
        self.bytes = match kind {
            LinkInputKind::Archive => return Ok(self.archive_objects
                .find_map(|object| object.archive.as_ref()).map(|archive| archive.bytes.as_ref())),
            LinkInputKind::Code => {
                let object = &self.objects[index];
                encode_native_with_imports(
                    &object.name, &object.sections, &object.definitions, &mut self.imports,
                )?
            }
            LinkInputKind::Imports => {
                if self.imports.is_empty() { return Ok(None); }
                std::mem::take(&mut self.imports).append_archive(None)?
            }
            LinkInputKind::Resources => {
                let Some(binding) = self.binding.take() else { return Ok(None) };
                encode_native(Generated::NAME, &binding.sections, &binding.definitions)?
            }
        };
        Ok(Some(&self.bytes))
    }
}

unsafe extern "C" fn prepare_link_input(context: *mut c_void, kind: LinkInputKind, index: usize) -> LinkInput {
    let host = unsafe { &mut *context.cast::<LinkHost<'_, '_>>() };
    let failed = match host.input(kind, index) {
        Ok(Some(bytes)) => return LinkInput { data: bytes.as_ptr(), bytes: bytes.len(), failed: 0 },
        Ok(None) => 0,
        Err(error) => {
            host.error = Err(error);
            1
        }
    };
    LinkInput { data: ptr::null(), bytes: 0, failed }
}

unsafe extern "C" fn consumed_link_inputs(context: *mut c_void) {
    unsafe { &mut *context.cast::<LinkHost<'_, '_>>() }.bytes = Vec::new();
}

unsafe extern "C" fn open_link_sdk(context: *mut c_void) -> ToolPath {
    let host = unsafe { &mut *context.cast::<LinkHost<'_, '_>>() };
    match InstalledSdk::open().and_then(|sdk| host_path(&sdk.root).map(|path| (sdk, path))) {
        Ok(sdk) => {
            let (_, path) = host.sdk.insert(sdk);
            ToolPath::of(&path[..path.len() - 1])
        }
        Err(error) => {
            host.error = Err(error.into());
            ToolPath { data: ptr::null(), length: 0 }
        }
    }
}

pub(super) fn link(
    objects: &[Selected<LinkSectionBytes<'_>>], path: &Path, output: &[u16], stack_reserve: u64, import_library: bool,
) -> Result<()> {
    let archives = objects.iter().filter_map(|object| object.archive.as_ref());
    let binding = super::resources::resources(archives.clone(), 0, 0, &[], &[], None)?;
    let tools = tools()?;
    let mut libraries = Vec::new();
    let mut exports = Vec::new();
    let archive_count = archives.map(|archive| {
        libraries.extend(archive.libraries.iter().map(|name| MsvcName::new(name)));
        exports.extend(archive.exports.iter().map(|name| MsvcName::new(name)));
    }).count();
    let sources = LinkSources {
        libraries: MsvcGroup { spans: libraries.as_mut_ptr(), count: libraries.len() as u64 },
        exports: MsvcGroup { spans: exports.as_mut_ptr(), count: exports.len() as u64 },
        sdk_prefix: ImportBytes::new(crate::object::SDK_RUNTIME), archives: archive_count, objects: objects.len(),
    };
    let id: Vec<_> = format!("{}-{}", std::process::id(), std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?.as_nanos()).encode_utf16().collect();
    let directory: Vec<_> = std::env::temp_dir().as_os_str().encode_wide().collect();
    let paths = LinkPaths {
        directory: ToolPath::of(&directory), executable: tools.paths[0],
        output: ToolPath::of(output), search_paths: (&tools.paths[1..]).into(),
        identity: ToolPath::of(&id), stack_reserve, import_library: u32::from(import_library),
    };
    let mut host = LinkHost {
        archive_objects: objects.iter(), objects, binding, sdk: None,
        imports: NativeImports::default(), bytes: Vec::new(), error: Ok(()),
    };
    let result = unsafe { link_selected(sources, paths, LinkCallbacks {
        context: ptr::from_mut(&mut host).cast(), input: prepare_link_input,
        consumed: consumed_link_inputs, sdk: open_link_sdk,
    }) };
    host.error?;
    result.written.into_result()?;
    match result.failure {
        MsvcFailure::None => {}
        MsvcFailure::InvalidTool => return Err(invalid_tool_name().into()),
        MsvcFailure::InvalidText => return Err(io::Error::new(io::ErrorKind::InvalidInput,
            "nul byte found in provided data").into()),
        MsvcFailure::TextLength => return Err("out of range integral type conversion attempted".into()),
        MsvcFailure::TextSystem => return Err(io::Error::from_raw_os_error(result.status as i32).into()),
    }
    let status = result.process.checked_status()?;
    if status.success() {
        if result.cleanup != 0 {
            return Err(io::Error::from_raw_os_error(result.cleanup as i32).into());
        }
        return Ok(());
    }
    let stdout = &result.process.stdout[..];
    let stderr = &result.process.stderr[..];
    let joined;
    let diagnostics = match (stdout, stderr) {
        ([], bytes) | (bytes, []) => bytes,
        _ => {
            // The decoder consumes one contiguous byte range in stdout, stderr order.
            joined = [stdout, stderr].concat();
            &joined
        }
    };
    let details = match host_text(diagnostics, HostText::LinkOutput, String::from_utf16)
        .and_then(|text| Ok(text?)) {
        Ok(text) => text,
        Err(error) => format!("链接工具诊断解码失败：{error}"),
    };
    Err(format!("本机链接工具失败（{}）：{path:?}\n{details}", status).into())
}
