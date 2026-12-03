//! 编译阶段把执行框架和 ABI 编译为静态目标库；链接器不再调用 Cargo 或 rustc。
use super::{Archive, Result};
use crate::file_bytes::FileBytes;
use std::{ffi::OsString, marker::PhantomData, path::{Path, PathBuf}, slice, str, sync::atomic::{AtomicU64, Ordering}};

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
    text: PhantomData<&'a str>,
}

impl<'a> From<&'a str> for ReportPart<'a> {
    fn from(text: &'a str) -> Self {
        Self { data: text.as_ptr(), length: text.len(), text: PhantomData }
    }
}

#[repr(u32)]
#[allow(dead_code)] // Returned by the native report reader.
enum RuntimeArchiveStatus { Ready, InvalidJson, Filenames, Multiple, Missing }

#[repr(C)]
struct RuntimeArchiveReport {
    archive: FileBytes,
    status: RuntimeArchiveStatus,
}

unsafe extern "C" {
    #[link_name = "bootstrap.runtime_report::runtime_cargo_archive"]
    fn runtime_cargo_archive(stdout: ReportPart<'_>) -> RuntimeArchiveReport;
    #[link_name = "bootstrap.runtime_report::runtime_native_libraries"]
    fn runtime_native_libraries(stderr: ReportPart<'_>) -> ReportPart<'_>;
    #[link_name = "bootstrap.runtime_report::collect_runtime_libraries"]
    fn collect_runtime_libraries(
        first: ReportPart<'_>, list: ReportPart<'_>, context: *mut std::ffi::c_void,
        emit: unsafe extern "C" fn(*mut std::ffi::c_void, ReportPart<'_>), identity: &mut [u8; 32],
    );
}

fn runtime_artifact(stdout: &str) -> Result<PathBuf> {
    let report = unsafe { runtime_cargo_archive(stdout.into()) };
    match report.status {
        RuntimeArchiveStatus::Ready => {
            // Blink decoded the selected JSON path into UTF-8.
            Ok(PathBuf::from(unsafe { str::from_utf8_unchecked(&report.archive) }))
        }
        RuntimeArchiveStatus::InvalidJson => Err("Cargo 返回的执行库构建报告不是有效的 JSON".into()),
        RuntimeArchiveStatus::Filenames => Err("Cargo 未返回执行库的产物文件名".into()),
        RuntimeArchiveStatus::Multiple => Err("Cargo 返回了多个执行库静态归档".into()),
        RuntimeArchiveStatus::Missing => Err("Cargo 未返回执行库的静态归档".into()),
    }
}

pub(crate) struct RuntimeLibraries {
    names: Vec<String>,
    pub(crate) identity: [u8; 32],
}

fn native_libraries(first: &str, bytes: ReportPart<'_>) -> RuntimeLibraries {
    unsafe extern "C" fn emit(context: *mut std::ffi::c_void, word: ReportPart<'_>) {
        // This span is borrowed from a validated report, manifest, or archive path.
        let text = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(word.data, word.length)) };
        unsafe { &mut *context.cast::<Vec<String>>() }.push(text.to_owned());
    }

    let mut names = Vec::new();
    let mut identity = [0; 32];
    unsafe {
        collect_runtime_libraries(first.into(), bytes, std::ptr::from_mut(&mut names).cast(), emit, &mut identity)
    };
    RuntimeLibraries { names, identity }
}

fn cargo_path_setting(key: &str, value: &str) -> OsString {
    let mut setting = String::from(key);
    setting.push('=');
    crate::json::string(&mut setting, value);
    setting.into()
}

fn development_runtime(
    sdk: &Path,
    cache: &Path,
    work: &Path,
    worker: &crate::compiler::Worker,
) -> Result<RuntimeLibraries> {
    let cache_directory = cache.to_str().ok_or("运行库缓存路径不能编码为 UTF-8")?;
    // Cargo shares its intermediates, while this call owns the reported final archive until publication.
    let mut arguments: Vec<OsString> = [
        "rustc".into(), "--offline".into(), "--locked".into(), "--release".into(),
        "--manifest-path".into(), sdk.join("Cargo.toml").into_os_string(),
        "--target-dir".into(), work.as_os_str().into(), "--package".into(), "blcompute".into(),
        "--config".into(), cargo_path_setting("build.build-dir", cache_directory),
        "--lib".into(), "--no-default-features".into(), "--config".into(), "profile.release.lto=false".into(),
        "--color".into(), "never".into(), "--message-format=json-render-diagnostics".into(),
    ].into();
    if let Some(archive) = option_env!("BLINK_BUILT_VALUE_ARCHIVE") {
        arguments.extend([
            "--config".into(),
            cargo_path_setting("env.BLINK_DEVELOPMENT_VALUE_ARCHIVE.value", archive),
            "--config".into(),
            "env.BLINK_DEVELOPMENT_VALUE_ARCHIVE.force=true".into(),
        ]);
    }
    arguments.extend(["--", "--print", "native-static-libs"].map(OsString::from));
    let output = worker.cargo_output(arguments, sdk)?;
    let status = output.checked_status()?;
    let stderr = std::str::from_utf8(&output.stderr)?;
    if !status.success() {
        let stdout = String::from_utf8_lossy(&output.stdout);
        let messages = stdout.split_inclusive('\n').filter(|line| !line.starts_with('{')).collect::<String>();
        return Err(format!("执行库编译失败：\n{messages}{stderr}").into());
    }
    let dependencies = unsafe { runtime_native_libraries(stderr.into()) };
    if dependencies.data.is_null() {
        return Err("Rust 未返回静态目标库的本机库依赖".into());
    }

    let archive = runtime_artifact(std::str::from_utf8(&output.stdout)?)?;
    let product = crate::file_bytes::FileBytes::read_path(&archive)?;
    let hash = crate::build::hash::hex(&crate::build::hash::digest(&product));
    let shared = cache.join(format!("blink-runtime-{hash}.lib"));
    if !shared.try_exists()? {
        std::fs::create_dir_all(cache)?;
        if let Err(error) = crate::file_bytes::publish(&shared, &work.join("runtime.lib"), &product, None, true)
            && !shared.try_exists()?
        {
            return Err(error.into());
        }
    }
    let shared = shared.to_str().ok_or("运行库路径不能编码为 UTF-8")?;
    Ok(native_libraries(shared, dependencies))
}

pub(crate) fn runtime_libraries(worker: &crate::compiler::Worker) -> Result<RuntimeLibraries> {
    let sdk = sdk_root(worker)?;
    if cfg!(feature = "installed") {
        let text = FileBytes::read_path(&sdk.join(SDK_RUNTIME).join("native-static-libs.txt"))?;
        let text = str::from_utf8(&text)?;
        return Ok(native_libraries("", text.into()));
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

pub(crate) fn encode_entry(
    name: &str, sections: &[super::Section], definitions: &[super::Definition],
) -> Result<super::ObjectBytes> {
    super::coff::with_native(name, sections, definitions, |output| {
        let member = super::static_library::MemberView::generated("entry.obj", &output, definitions);
        super::static_library::encode(std::iter::once(member))
    }).map(super::ObjectBytes::generated)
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
struct DllEntryResult {
    bytes: crate::file_bytes::FileBytes,
    status: DllEntryStatus,
    coff: super::CoffError,
    archive: super::static_library::ArchiveError,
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
    result.archive.check()?;
    Ok((super::ObjectBytes::captured(result.bytes), exports))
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
