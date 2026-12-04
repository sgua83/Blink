//! 编译阶段把执行框架和 ABI 编译为静态目标库；链接器不再调用 Cargo 或 rustc。
use super::{Archive, Result};
use crate::file_bytes::{FileBytes, HostPublishResult, source_read_error};
use crate::source_path::UnitSpan;
use std::{marker::PhantomData, slice, str};
#[cfg(not(feature = "installed"))]
use std::{path::Path, sync::atomic::{AtomicU64, Ordering}};

#[repr(C)]
#[derive(Clone, Copy)]
struct BlinkSdkInput {
    root: *const u16,
    units: usize,
    version: *mut std::ffi::c_void,
}

#[repr(C)]
struct BlinkSdkOpen { sdk: BlinkSdkInput, status: u32, missing_root: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.host_sdk::open_installed_blink_sdk"]
    fn open_installed_blink_sdk() -> BlinkSdkOpen;
    #[link_name = "bootstrap.host_sdk::release_installed_blink_sdk"]
    fn release_installed_blink_sdk(sdk: BlinkSdkInput);
}

pub(crate) struct InstalledSdk(BlinkSdkInput);

// The UTF-16 root is read-only. B closes the shared file after the last owner.
unsafe impl Send for InstalledSdk {}
unsafe impl Sync for InstalledSdk {}

impl InstalledSdk {
    pub(crate) fn open() -> std::io::Result<Self> {
        let opened = unsafe { open_installed_blink_sdk() };
        if opened.missing_root != 0 {
            return Err(std::io::Error::new(std::io::ErrorKind::NotFound, "没有找到安装工具所属的 SDK 根"));
        }
        if opened.status != 0 { return Err(std::io::Error::from_raw_os_error(opened.status as i32)); }
        Ok(Self(opened.sdk))
    }

    pub(crate) fn root(&self) -> &[u16] {
        unsafe { slice::from_raw_parts(self.0.root, self.0.units) }
    }
}

impl Drop for InstalledSdk {
    fn drop(&mut self) { unsafe { release_installed_blink_sdk(self.0); } }
}

#[cfg(not(feature = "installed"))]
fn finish<T>(result: Result<T>, cleanup: Result<()>) -> Result<T> {
    match (result, cleanup) {
        (Ok(value), Ok(())) => Ok(value),
        (Err(error), Ok(())) | (Ok(_), Err(error)) => Err(error),
        (Err(error), Err(cleanup)) => Err(format!("{error}\n编译暂存清理失败：{cleanup}").into()),
    }
}
#[derive(Clone, Copy)]
#[repr(C)]
struct ReportPart<'a> {
    data: *const u8,
    length: usize,
    text: PhantomData<&'a [u8]>,
}

impl<'a> From<&'a str> for ReportPart<'a> {
    fn from(text: &'a str) -> Self {
        text.as_bytes().into()
    }
}

impl<'a> From<&'a [u8]> for ReportPart<'a> {
    fn from(bytes: &'a [u8]) -> Self {
        Self { data: bytes.as_ptr(), length: bytes.len(), text: PhantomData }
    }
}

#[repr(u32)]
#[allow(dead_code)] // Returned by the Blink archive owner.
enum RuntimeArchiveStatus {
    Ready = 0,
    System = 6,
    Read = 7,
    Publish = 8,
    Reported = 9,
    InvalidText = 10,
}

#[repr(C)]
struct RuntimeArchiveDelivery {
    status: RuntimeArchiveStatus,
    system: u32,
    read: crate::syntax::wire::StorageError,
    publication: HostPublishResult,
}

impl RuntimeArchiveDelivery {
    fn into_result(self, output: &mut RuntimeReportOutput) -> Result<()> {
        match self.status {
            RuntimeArchiveStatus::Ready => Ok(()),
            RuntimeArchiveStatus::System => Err(std::io::Error::from_raw_os_error(self.system as i32).into()),
            RuntimeArchiveStatus::Read => Err(source_read_error(self.read).into()),
            RuntimeArchiveStatus::Publish => self.publication.into_result(None).map_err(Into::into),
            RuntimeArchiveStatus::Reported => Err(std::mem::take(&mut output.diagnostic).into()),
            RuntimeArchiveStatus::InvalidText => Err(output.invalid_text.take().unwrap().into()),
        }
    }
}

type LibraryEmitter = unsafe extern "C" fn(*mut std::ffi::c_void, ReportPart<'_>);

#[repr(C)]
struct RuntimeCargoReportHost {
    context: *mut std::ffi::c_void,
    library: LibraryEmitter,
    validate: unsafe extern "C" fn(*mut std::ffi::c_void, ReportPart<'_>) -> u32,
    diagnostic: LibraryEmitter,
}

unsafe extern "C" {
    #[cfg(not(feature = "installed"))]
    #[link_name = "bootstrap.runtime_report::finish_runtime_cargo"]
    fn finish_runtime_cargo(
        succeeded: u32, stdout: ReportPart<'_>, stderr: ReportPart<'_>, cache: ReportPart<'_>,
        workspace: UnitSpan, host: RuntimeCargoReportHost, identity: &mut [u8; 32],
    ) -> RuntimeArchiveDelivery;
    #[cfg(feature = "installed")]
    #[link_name = "bootstrap.runtime_report::read_installed_runtime"]
    fn read_installed_runtime(
        root: UnitSpan, host: RuntimeCargoReportHost, identity: &mut [u8; 32],
    ) -> RuntimeArchiveDelivery;
}

pub(crate) struct RuntimeLibraries {
    names: Vec<String>,
    pub(crate) identity: [u8; 32],
}

#[derive(Default)]
struct RuntimeReportOutput {
    names: Vec<String>,
    diagnostic: String,
    invalid_text: Option<str::Utf8Error>,
}

impl RuntimeReportOutput {
    fn context(&mut self) -> *mut std::ffi::c_void { std::ptr::from_mut(self).cast() }

    fn host(&mut self) -> RuntimeCargoReportHost {
        RuntimeCargoReportHost {
            context: self.context(), library: Self::library, validate: Self::validate, diagnostic: Self::diagnostic,
        }
    }

    unsafe extern "C" fn library(context: *mut std::ffi::c_void, word: ReportPart<'_>) {
        // The report validates input before delivering library names.
        let text = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(word.data, word.length)) };
        unsafe { &mut *context.cast::<Self>() }.names.push(text.to_owned());
    }

    unsafe extern "C" fn validate(context: *mut std::ffi::c_void, text: ReportPart<'_>) -> u32 {
        let bytes = unsafe { slice::from_raw_parts(text.data, text.length) };
        match str::from_utf8(bytes) {
            Ok(_) => 1,
            Err(error) => {
                unsafe { &mut *context.cast::<Self>() }.invalid_text = Some(error);
                0
            }
        }
    }

    unsafe extern "C" fn diagnostic(context: *mut std::ffi::c_void, text: ReportPart<'_>) {
        let bytes = unsafe { slice::from_raw_parts(text.data, text.length) };
        unsafe { &mut *context.cast::<Self>() }.diagnostic.push_str(&String::from_utf8_lossy(bytes));
    }
}

fn native_libraries(
    collect: impl FnOnce(&mut RuntimeReportOutput, &mut [u8; 32]) -> Result<()>,
) -> Result<RuntimeLibraries> {
    let mut output = RuntimeReportOutput::default();
    let mut identity = [0; 32];
    collect(&mut output, &mut identity)?;
    Ok(RuntimeLibraries { names: output.names, identity })
}

#[cfg(not(feature = "installed"))]
#[repr(C)]
pub(crate) struct RuntimeCargoRequest<'a> {
    directory: UnitSpan,
    workspace: UnitSpan,
    cache: ReportPart<'a>,
    value_archive: ReportPart<'a>,
}

#[cfg(not(feature = "installed"))]
fn development_runtime(
    sdk: &Path,
    cache: &Path,
    work: &Path,
    worker: &crate::compiler::Worker,
) -> Result<RuntimeLibraries> {
    let cache_directory = cache.to_str().ok_or("运行库缓存路径不能编码为 UTF-8")?;
    let directory = crate::file_bytes::host_path(sdk)?;
    let workspace = crate::file_bytes::host_path(work)?;
    let value_archive = match option_env!("BLINK_BUILT_VALUE_ARCHIVE") {
        Some(archive) => archive.into(),
        None => ReportPart { data: std::ptr::null(), length: 0, text: PhantomData },
    };
    let workspace = UnitSpan::of(&workspace[..workspace.len() - 1]);
    let output = worker.runtime_cargo(RuntimeCargoRequest {
        directory: UnitSpan::of(&directory[..directory.len() - 1]),
        workspace,
        cache: cache_directory.into(),
        value_archive,
    });
    let status = output.checked_status()?;
    native_libraries(|report, identity| {
        let result = unsafe { finish_runtime_cargo(u32::from(status.success()),
            (&output.stdout[..]).into(), (&output.stderr[..]).into(), cache_directory.into(),
            workspace, report.host(), identity) };
        result.into_result(report)
    })
}

#[cfg(feature = "installed")]
pub(crate) fn runtime_libraries(worker: &crate::compiler::Worker) -> Result<RuntimeLibraries> {
    let sdk = worker.compiler().installed_sdk()?;
    native_libraries(|report, identity| {
        let result = unsafe { read_installed_runtime(UnitSpan::of(sdk.root()), report.host(), identity) };
        result.into_result(report)
    })
}

#[cfg(not(feature = "installed"))]
pub(crate) fn runtime_libraries(worker: &crate::compiler::Worker) -> Result<RuntimeLibraries> {
    let sdk = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap().parent().unwrap();
    let sdk_target = sdk.join("target");
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let created = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_nanos();
    let id = format!("{}-{created}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed));
    let workspaces = sdk_target.join("blc-object");
    std::fs::create_dir_all(&workspaces)?;
    let build = workspaces.join(id);
    std::fs::create_dir(&build)?;
    let result = development_runtime(sdk, &sdk_target.join("dll"), &build, worker);
    let cleanup = crate::file_bytes::host_path(&build).and_then(|path| {
        unsafe extern "C" {
            #[link_name = "bootstrap.host_file::remove_runtime_workspace"]
            fn remove_runtime_workspace(path: *const u16, units: usize) -> u32;
        }
        let status = unsafe { remove_runtime_workspace(path.as_ptr(), path.len() - 1) };
        if status == 0 { Ok(()) } else { Err(std::io::Error::from_raw_os_error(status as i32)) }
    });
    finish(result, cleanup.map_err(Into::into))
}

#[repr(C)]
struct DllBytes {
    bytes: *const u8,
    length: usize,
}

impl From<Option<&[u8]>> for DllBytes {
    fn from(image: Option<&[u8]>) -> Self {
        match image {
            Some(bytes) => Self { bytes: bytes.as_ptr(), length: bytes.len() },
            None => Self { bytes: std::ptr::null(), length: 0 },
        }
    }
}

#[repr(C)]
struct DllImageAbi {
    size: usize,
    data: usize,
    bytes: usize,
    code: usize,
    codes: usize,
}

#[repr(C)]
struct DllEntryInput {
    prefix: crate::ir::layout::Text,
    cpu: DllBytes,
    gpu: DllBytes,
    range_table: DllBytes,
    functions: *const crate::ir::layout::Text,
    function_count: usize,
    dataset_flags: *const u8,
    datasets: usize,
    uniforms: u32,
    image: DllImageAbi,
}

#[repr(C)]
struct DllEntrySink {
    context: *mut std::ffi::c_void,
    exports: unsafe extern "C" fn(
        *mut std::ffi::c_void,
        crate::ir::layout::Text,
        crate::ir::layout::Text,
        crate::ir::layout::Text,
    ),
}

#[repr(u32)]
#[allow(dead_code)]
enum DllEntryStatus { Complete, NumberRange, StackRange }

#[repr(C)]
pub(crate) struct EntryArchive {
    bytes: *mut u8,
    length: usize,
    error: super::static_library::ArchiveError,
}

impl EntryArchive {
    pub(crate) fn into_bytes(self) -> Result<super::ObjectBytes> {
        // The B archive writer transfers the initialized process-heap buffer.
        let bytes = unsafe { FileBytes::from_heap(self.bytes, self.length) };
        self.error.check()?;
        Ok(super::ObjectBytes::captured(bytes))
    }
}

#[repr(C)]
struct DllEntryResult {
    archive: EntryArchive,
    status: DllEntryStatus,
    coff: super::CoffError,
}

unsafe extern "C" {
    #[link_name = "bootstrap.dll_output::encode_entries"]
    fn native_dll_entry(input: &DllEntryInput, sink: DllEntrySink) -> DllEntryResult;
}

pub(crate) fn encode_dll_entry(
    prefix: &str, cpu: Option<&[u8]>, gpu: Option<&[u8]>, ranges: Option<&str>,
    functions: &[(String, crate::native::NativeCode)], dataset_flags: &[u8], uniforms: u32,
) -> Result<(super::ObjectBytes, Vec<String>)> {
    use crate::{ir::layout::Text, resource::ModuleImage};
    use std::mem::{offset_of, size_of};
    use std::{ffi::c_void, ptr};

    unsafe extern "C" fn export_names(context: *mut c_void, create: Text, run: Text, destroy: Text) {
        let exports = unsafe { &mut *context.cast::<Vec<String>>() };
        exports.extend([create, run, destroy].into_iter().map(|name| unsafe { name.as_str() }.to_owned()));
    }

    let names: Vec<Text> = functions.iter().map(|(name, _)| name.as_str().into()).collect();
    let input = DllEntryInput {
        prefix: prefix.into(),
        cpu: cpu.into(),
        gpu: gpu.into(),
        range_table: ranges.map(str::as_bytes).into(),
        functions: names.as_ptr(),
        function_count: names.len(),
        dataset_flags: dataset_flags.as_ptr(),
        datasets: dataset_flags.len(),
        uniforms,
        image: DllImageAbi {
            size: size_of::<ModuleImage>(),
            data: offset_of!(ModuleImage, data),
            bytes: offset_of!(ModuleImage, bytes),
            code: offset_of!(ModuleImage, code),
            codes: offset_of!(ModuleImage, codes),
        },
    };
    let mut exports = Vec::new();
    let result = unsafe { native_dll_entry(&input, DllEntrySink {
        context: ptr::from_mut(&mut exports).cast(), exports: export_names,
    }) };
    match result.status {
        DllEntryStatus::Complete => {}
        DllEntryStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
        DllEntryStatus::StackRange => return Err("算法 DLL 宿主入口超出 Windows x64 栈位移或代码范围".into()),
    }
    result.coff.check()?;
    Ok((result.archive.into_bytes()?, exports))
}

pub(crate) fn compile(
    bytes: super::ObjectBytes,
    exports: Vec<String>,
    runtime: bool,
    worker: &crate::compiler::Worker,
    libraries: Option<RuntimeLibraries>,
) -> Result<(Archive, Option<[u8; 32]>)> {
    let (libraries, native) = if runtime {
        let RuntimeLibraries { names, identity } = libraries.map_or_else(|| runtime_libraries(worker), Ok)?;
        (names, Some(identity))
    } else {
        (Vec::new(), None)
    };
    Ok((Archive { bytes, libraries, exports, resources: None }, native))
}
