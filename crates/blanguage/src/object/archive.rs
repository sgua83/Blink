//! 编译阶段把执行框架和 ABI 编译为静态目标库；链接器不再调用 Cargo 或 rustc。
use super::{Archive, Result};
use crate::file_bytes::{FileBytes, HostPublishResult, source_read_error};
use crate::source_path::UnitSpan;
use std::{marker::PhantomData, path::{Path, PathBuf}, slice, str, sync::atomic::{AtomicU64, Ordering}};

pub(crate) struct InstalledSdk {
    pub(crate) root: PathBuf,
    _version: std::fs::File,
}

impl InstalledSdk {
    pub(crate) fn open() -> std::io::Result<Self> {
        let executable = std::env::current_exe()?.canonicalize()?;
        let root = executable.parent().and_then(Path::parent).ok_or_else(||
            std::io::Error::new(std::io::ErrorKind::NotFound, "没有找到安装工具所属的 SDK 根"))?;
        let version = crate::file_bytes::open_shared_read(&root.join("VERSION"))?;
        Ok(Self { root: root.to_path_buf(), _version: version })
    }
}

pub(crate) const SDK_RUNTIME: &str = "crates/blcompute/native/";

fn sdk_root(_worker: &crate::compiler::Worker) -> std::io::Result<PathBuf> {
    #[cfg(feature = "installed")]
    { _worker.compiler().with_sdk_input(Path::to_path_buf) }
    #[cfg(not(feature = "installed"))]
    { Ok(Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap().parent().unwrap().into()) }
}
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
    Ready, InvalidJson, Filenames, Multiple, Missing, MissingLibraries, System, Read, Publish,
    CargoFailed, InvalidText,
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
            RuntimeArchiveStatus::InvalidJson => Err("Cargo 返回的执行库构建报告不是有效的 JSON".into()),
            RuntimeArchiveStatus::Filenames => Err("Cargo 未返回执行库的产物文件名".into()),
            RuntimeArchiveStatus::Multiple => Err("Cargo 返回了多个执行库静态归档".into()),
            RuntimeArchiveStatus::Missing => Err("Cargo 未返回执行库的静态归档".into()),
            RuntimeArchiveStatus::MissingLibraries => Err("Rust 未返回静态目标库的本机库依赖".into()),
            RuntimeArchiveStatus::System => Err(std::io::Error::from_raw_os_error(self.system as i32).into()),
            RuntimeArchiveStatus::Read => Err(source_read_error(self.read).into()),
            RuntimeArchiveStatus::Publish => self.publication.into_result(None).map_err(Into::into),
            RuntimeArchiveStatus::CargoFailed => Err(std::mem::take(&mut output.diagnostic).into()),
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
    #[link_name = "bootstrap.runtime_report::finish_runtime_cargo"]
    fn finish_runtime_cargo(
        succeeded: u32, stdout: ReportPart<'_>, stderr: ReportPart<'_>, cache: ReportPart<'_>,
        workspace: UnitSpan, host: RuntimeCargoReportHost, identity: &mut [u8; 32],
    ) -> RuntimeArchiveDelivery;
    #[link_name = "bootstrap.runtime_report::collect_runtime_libraries"]
    fn collect_runtime_libraries(
        first: ReportPart<'_>, list: ReportPart<'_>, context: *mut std::ffi::c_void,
        emit: LibraryEmitter, identity: &mut [u8; 32],
    );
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

#[repr(C)]
pub(crate) struct RuntimeCargoRequest<'a> {
    directory: UnitSpan,
    workspace: UnitSpan,
    cache: ReportPart<'a>,
    value_archive: ReportPart<'a>,
}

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

pub(crate) fn runtime_libraries(worker: &crate::compiler::Worker) -> Result<RuntimeLibraries> {
    let sdk = sdk_root(worker)?;
    if cfg!(feature = "installed") {
        let text = FileBytes::read_path(&sdk.join(SDK_RUNTIME).join("native-static-libs.txt"))?;
        let text = str::from_utf8(&text)?;
        return native_libraries(|report, identity| {
            unsafe { collect_runtime_libraries("".into(), text.into(),
                report.context(), RuntimeReportOutput::library, identity); }
            Ok(())
        });
    }
    let sdk_target = sdk.join("target");
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let created = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_nanos();
    let id = format!("{}-{created}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed));
    let workspaces = sdk_target.join("blc-object");
    std::fs::create_dir_all(&workspaces)?;
    let build = workspaces.join(id);
    std::fs::create_dir(&build)?;
    let result = development_runtime(&sdk, &sdk_target.join("dll"), &build, worker);
    finish(result, std::fs::remove_dir_all(build).map_err(Into::into))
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
