use self::paths::UnitSpan;
#[cfg(feature = "compiler")]
use std::borrow::Cow;
use std::{
    ffi::c_void,
    io,
    mem::MaybeUninit,
    ops::Deref,
    os::windows::{
        ffi::OsStrExt,
        process::ExitStatusExt,
    },
    path::{Path, PathBuf},
    ptr,
    process::ExitStatus,
};

#[repr(C)]
#[derive(Clone, Copy)]
struct BSdkInput {
    root: *const u16,
    units: usize,
    version: *mut std::ffi::c_void,
}

#[repr(C)]
struct BSdkOpen { sdk: BSdkInput, status: u32, missing_root: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.host_sdk::open_installed_blink_sdk"]
    fn open_installed_blink_sdk() -> BSdkOpen;
    #[link_name = "bootstrap.host_sdk::release_installed_blink_sdk"]
    fn release_installed_blink_sdk(sdk: BSdkInput);
}

pub(crate) struct InstalledSdk(BSdkInput);

// The UTF-16 root is read-only. B closes the shared file after the last owner.
unsafe impl Send for InstalledSdk {}
unsafe impl Sync for InstalledSdk {}

impl InstalledSdk {
    pub(crate) fn open() -> io::Result<Self> {
        let opened = unsafe { open_installed_blink_sdk() };
        if opened.missing_root != 0 {
            return Err(io::Error::new(io::ErrorKind::NotFound, "没有找到安装工具所属的 SDK 根"));
        }
        if opened.status != 0 { return Err(io::Error::from_raw_os_error(opened.status as i32)); }
        Ok(Self(opened.sdk))
    }

    pub(crate) fn root(&self) -> &[u16] {
        unsafe { std::slice::from_raw_parts(self.0.root, self.0.units) }
    }
}

impl Drop for InstalledSdk {
    fn drop(&mut self) { unsafe { release_installed_blink_sdk(self.0); } }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct HostReadError {
    kind: u32,
    native_code: u32,
}

#[repr(C)]
pub(crate) struct FileBytes {
    data: *mut u8,
    length: usize,
    error: HostReadError,
}

#[repr(C)]
pub(crate) struct ProcessOutput {
    pub(crate) stdout: FileBytes,
    pub(crate) stderr: FileBytes,
    exit_code: u32,
    status: u32,
}

impl ProcessOutput {
    pub(crate) fn checked_status(&self) -> io::Result<ExitStatus> {
        if self.status != 0 { return Err(io::Error::from_raw_os_error(self.status as i32)); }
        self.stdout.check()?;
        self.stderr.check()?;
        Ok(ExitStatus::from_raw(self.exit_code))
    }
}

#[repr(C)]
struct HostFileRead {
    bytes: FileBytes,
    open_status: u32,
}

#[repr(u32)]
enum HostWriteKind {
    Written,
    OpenError,
    WriteError,
    NoProgress,
    CloseError,
}

#[repr(C)]
pub(crate) struct HostWriteResult {
    kind: HostWriteKind,
    status: u32,
}

impl HostWriteResult {
    pub(crate) fn into_result(self) -> io::Result<()> {
        match self.kind {
            HostWriteKind::Written => Ok(()),
            HostWriteKind::OpenError | HostWriteKind::WriteError | HostWriteKind::CloseError => {
                Err(io::Error::from_raw_os_error(self.status as i32))
            }
            HostWriteKind::NoProgress => Err(io::Error::new(io::ErrorKind::WriteZero, "failed to write whole buffer")),
        }
    }
}

#[cfg(feature = "compiler")]
#[repr(C)]
pub(crate) struct HostPublishResult {
    written: HostWriteResult,
    replacement: u32,
    cleanup: u32,
}

#[cfg(feature = "compiler")]
impl HostPublishResult {
    pub(crate) fn into_result(self, exclusive_path: Option<&Path>) -> io::Result<()> {
        let result = self.written.into_result().and_then(|()| {
            if self.replacement == 0 { return Ok(()); }
            let error = io::Error::from_raw_os_error(self.replacement as i32);
            if let Some(path) = exclusive_path.filter(|_| error.kind() == io::ErrorKind::AlreadyExists) {
                return Err(io::Error::new(error.kind(), format!("产物路径已被占用：{}", path.display())));
            }
            Err(error)
        });
        result.map_err(|error| {
            if self.cleanup == 0 { error }
            else {
                let cleanup = io::Error::from_raw_os_error(self.cleanup as i32);
                io::Error::other(format!("{error}；删除未完成产物：{cleanup}"))
            }
        })
    }
}

#[repr(C)]
pub(crate) struct HostFilePart {
    data: *const u8,
    bytes: usize,
}

impl HostFilePart {
    pub(crate) fn absent() -> Self {
        Self { data: std::ptr::null(), bytes: 0 }
    }
}

impl From<&[u8]> for HostFilePart {
    fn from(bytes: &[u8]) -> Self {
        Self { data: bytes.as_ptr(), bytes: bytes.len() }
    }
}

#[cfg(feature = "compiler")]
#[repr(u32)]
pub(crate) enum ArtifactPublication { None, Generation, Relink }

#[cfg(feature = "compiler")]
impl ArtifactPublication {
    pub(crate) fn entry(reused: bool, changed: bool) -> Self {
        unsafe { entry_publication(u32::from(reused), u32::from(changed)) }
    }
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct HostArtifact {
    data: HostFilePart,
    identity: HostFilePart,
    contracts: HostFilePart,
}

#[repr(C)]
pub struct PluginInputIssue {
    kind: u32,
    detail: u32,
}

impl PluginInputIssue {
    pub fn into_result(self, input: &Path) -> io::Result<()> {
        let cause = match self.kind {
            0 => return Ok(()),
            1 => return Err(io::Error::from_raw_os_error(self.detail as i32)),
            2 => return Err(host_read_error(HostReadError { kind: self.detail, native_code: 0 })),
            3 => "Invalid Blink plugin description",
            4 => "Invalid Blink plugin identity",
            5 => "Invalid Blink plugin artifacts",
            6 => "Plugin directory and declared name differ",
            7 => "The selected artifact must use a relative path and the expected extension",
            8 => "The selected artifact points outside the plugin directory",
            9 => "Missing or invalid plugin dependency",
            10 => "Plugin dependency has multiple providers",
            11 => "Plugin dependency version differs",
            12 => "Missing Blink installation root",
            13 => "Missing Windows x64 runtime artifact",
            14 => "Repeated Windows x64 runtime artifact",
            15 => "Cyclic module dependency",
            16 => "Missing Windows x64 module archive",
            _ => "Unknown Blink plugin input error",
        };
        Err(io::Error::new(io::ErrorKind::InvalidData, format!("{}: {cause}", input.display())))
    }
}

#[cfg(feature = "compiler")]
/// Resolves compiled module archives for a compiler invocation.
#[derive(Default)]
#[repr(C)]
pub struct ModuleInputs {
    records: *mut c_void,
    root: u64,
    count: u64,
    capacity: u64,
}

#[cfg(feature = "compiler")]
impl ModuleInputs {
    pub fn expand<'a>(&mut self, input: &'a Path) -> io::Result<Vec<Cow<'a, Path>>> {
        if input.extension().and_then(|value| value.to_str()) != Some("blplugin") {
            return Ok(vec![Cow::Borrowed(input)]);
        }
        unsafe extern "C" fn accept(context: *mut c_void, path: UnitSpan) {
            let archives = unsafe { &mut *context.cast::<Vec<PathBuf>>() };
            archives.push(unsafe { path.to_path() });
        }
        let manifest = host_path(input)?;
        let mut archives: Vec<PathBuf> = Vec::new();
        let status = unsafe {
            resolve_module_inputs(self, UnitSpan::of(&manifest[..manifest.len() - 1]),
                ptr::from_mut(&mut archives).cast(), accept)
        };
        status.into_result(input)?;
        Ok(archives.into_iter().map(Cow::Owned).collect())
    }
}

#[cfg(feature = "compiler")]
impl Drop for ModuleInputs {
    fn drop(&mut self) {
        unsafe { close_module_inputs(self) }
    }
}

pub(crate) fn runtime_plugin_inputs(root: &[u16]) -> io::Result<(PathBuf, PathBuf)> {
    unsafe extern "C" fn accept(context: *mut c_void, archive: UnitSpan, report: UnitSpan) {
        let inputs = context.cast::<(PathBuf, PathBuf)>();
        unsafe { inputs.write((archive.to_path(), report.to_path())) };
    }
    let mut inputs = MaybeUninit::<(PathBuf, PathBuf)>::uninit();
    let status = unsafe { resolve_runtime_inputs(UnitSpan::of(root), inputs.as_mut_ptr().cast(), accept) };
    if status.kind != 0 {
        use std::{ffi::OsString, os::windows::ffi::OsStringExt};
        let root = PathBuf::from(OsString::from_wide(root));
        status.into_result(&root.join("Plugins/runtime/BRuntime/plugin.blplugin"))?;
    }
    // The B reader calls accept exactly once when both artifacts are ready.
    Ok(unsafe { inputs.assume_init() })
}

unsafe extern "C" {
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.plugin_inputs::resolve_module_inputs"]
    fn resolve_module_inputs(packages: &mut ModuleInputs, manifest: UnitSpan,
        context: *mut c_void, accept: unsafe extern "C" fn(*mut c_void, UnitSpan)) -> PluginInputIssue;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.plugin_inputs::close_module_inputs"]
    fn close_module_inputs(packages: &mut ModuleInputs);
    #[link_name = "bootstrap.plugin_inputs::resolve_runtime_inputs"]
    fn resolve_runtime_inputs(root: UnitSpan, context: *mut c_void,
        accept: unsafe extern "C" fn(*mut c_void, UnitSpan, UnitSpan)) -> PluginInputIssue;
    #[link_name = "bootstrap.host_file::read_host_file"]
    fn read_host_file(path: *const u16, units: usize) -> HostFileRead;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.artifact_publish::entry_publication"]
    fn entry_publication(reused: u32, changed: u32) -> ArtifactPublication;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.artifact_publish::publish_host_file"]
    fn publish_host_file(
        target: UnitSpan, artifact: HostArtifact,
        replace_existing: u32, mode: ArtifactPublication,
    ) -> HostPublishResult;
    #[link_name = "blink.windows.path_core::create_output_directories"]
    fn create_output_directories(path: *const u16, units: usize) -> u32;
    #[link_name = "bootstrap.host_file::write_host_output"]
    fn write_host_output(path: *const u16, units: usize, data: *const u8, bytes: usize) -> HostWriteResult;
    #[link_name = "bootstrap.host_file::release_host_bytes"]
    fn release_host_bytes(data: *mut u8) -> i32;
}

// ReadFile finishes before the buffer is shared. Every consumer only borrows
// its initialized bytes, and the last owner releases it on the Windows heap.
unsafe impl Send for FileBytes {}
unsafe impl Sync for FileBytes {}

impl FileBytes {
    /// Takes ownership of initialized bytes allocated from the Windows process heap.
    pub(crate) unsafe fn from_heap(data: *mut u8, length: usize) -> Self {
        Self { data, length, error: HostReadError { kind: 0, native_code: 0 } }
    }

    pub(crate) fn read_path(path: &Path) -> io::Result<Self> {
        Self::read_host_path(path)?.into_result()
    }

    pub(crate) fn read_optional_path(path: &Path) -> io::Result<Option<Self>> {
        match Self::read_host_path(path) {
            Ok(bytes) => bytes.into_result().map(Some),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    fn read_host_path(path: &Path) -> io::Result<Self> {
        let path = host_path(path)?;
        let read = unsafe { read_host_file(path.as_ptr(), path.len() - 1) };
        if read.open_status != 0 {
            return Err(io::Error::from_raw_os_error(read.open_status as i32));
        }
        Ok(read.bytes)
    }

    pub(crate) fn into_result(self) -> io::Result<Self> {
        self.check()?;
        Ok(self)
    }

    pub(crate) fn check(&self) -> io::Result<()> {
        if self.error.kind == 0 { Ok(()) } else { Err(self.read_error()) }
    }

    pub(crate) fn read_error(&self) -> io::Error {
        host_read_error(self.error)
    }
}

#[doc(hidden)]
pub fn artifact_read_error(open: u32, kind: u32, code: u32) -> io::Error {
    if open != 0 {
        return io::Error::from_raw_os_error(open as i32);
    }
    host_read_error(HostReadError { kind, native_code: code })
}

pub(crate) fn host_read_error(error: HostReadError) -> io::Error {
    const READ_SYSTEM_FAILURE: u32 = 4;
    let native_code = error.native_code;
    match error.kind {
        READ_SYSTEM_FAILURE => io::Error::from_raw_os_error(native_code as i32),
        kind => io::Error::other(format!("B file buffer error {kind}, native code {native_code}")),
    }
}

impl Deref for FileBytes {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        // A successful B read owns exactly this initialized byte range.
        unsafe { std::slice::from_raw_parts(self.data, self.length) }
    }
}

impl Drop for FileBytes {
    fn drop(&mut self) {
        if !self.data.is_null() && unsafe { release_host_bytes(self.data) } == 0 {
            panic!("无法释放 B 文件缓冲");
        }
    }
}

pub(crate) fn host_path(path: &Path) -> io::Result<Vec<u16>> {
    let mut units: Vec<_> = path.as_os_str().encode_wide().collect();
    if units.contains(&0) {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "file name contained an unexpected NUL byte"));
    }
    units.push(0);
    Ok(units)
}

pub(crate) fn write(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let path = host_path(path)?;
    unsafe { write_host_output(path.as_ptr(), path.len() - 1, bytes.as_ptr(), bytes.len()) }.into_result()
}

pub(crate) fn create_dir_all(path: &Path) -> io::Result<()> {
    if path.parent().is_none() {
        return Ok(());
    }
    let units = host_path(path)?;
    let status = unsafe { create_output_directories(units.as_ptr(), units.len() - 1) };
    if status == 0 {
        Ok(())
    } else {
        Err(io::Error::from_raw_os_error(status as i32))
    }
}

#[cfg(feature = "compiler")]
pub(crate) fn publish(
    path: &Path, data: &[u8], identity: Option<&[u8]>, contracts: Option<&[u8]>,
    replace_existing: bool, mode: ArtifactPublication,
) -> io::Result<()> {
    let artifact = HostArtifact {
        data: data.into(),
        identity: identity.map_or_else(HostFilePart::absent, HostFilePart::from),
        contracts: contracts.map_or_else(HostFilePart::absent, HostFilePart::from),
    };
    let target = host_path(path)?;
    let published = unsafe {
        publish_host_file(UnitSpan::of(&target[..target.len()-1]),
            artifact, u32::from(replace_existing), mode)
    };
    published.into_result((!replace_existing).then_some(path))
}

// Typed paths at the Rust SDK boundary.
pub(crate) mod paths {
    use std::{ffi::{OsStr, OsString}, io, os::windows::ffi::{OsStrExt, OsStringExt}, path::{Path, PathBuf}};

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct UnitSpan { data: *const u16, length: u64 }
    impl UnitSpan {
        pub(crate) fn of(units: &[u16]) -> Self { Self { data: units.as_ptr(), length: units.len() as u64 } }
        pub(crate) fn terminated(units: &[u16]) -> Self { Self::of(&units[..units.len() - 1]) }
        pub(crate) fn absent() -> Self { Self { data: std::ptr::null(), length: 0 } }

        // The caller guarantees this span belongs to a live UTF-16 path.
        pub(crate) unsafe fn to_path(self) -> PathBuf {
            let units = unsafe { std::slice::from_raw_parts(self.data, self.length as usize) };
            PathBuf::from(OsString::from_wide(units))
        }
    }

    #[repr(C)]
    struct NativePath {
        name: *const u16,
        allocation: *mut u16,
        units: usize,
        status: u32,
    }
    unsafe extern "C" {
        #[link_name = "blink.windows.path_core::absolute_path"]
        fn absolute_path(path: *const u16, units: usize) -> NativePath;
        #[link_name = "blink.windows.path_core::canonicalize_path"]
        fn canonicalize_path(path: *const u16, units: usize, scratch: *mut u16, capacity: u32) -> NativePath;
        #[link_name = "blink.windows.path_core::release_native_path"]
        fn release_native_path(path: NativePath);
        #[link_name = "blink.windows.path_core::join_owned_path"]
        fn join_owned_path(base: UnitSpan, tail: UnitSpan) -> NativePath;
        #[link_name = "blink.windows.path_core::extend_owned_path"]
        fn extend_owned_path(path: UnitSpan, suffix: UnitSpan) -> NativePath;
        #[link_name = "blink.windows.path_core::module_owned_path"]
        fn module_owned_path(root: UnitSpan, name: UnitSpan, suffix: u16) -> NativePath;
    }

    impl NativePath {
        fn consume<T>(self, accept: impl FnOnce(&[u16]) -> T) -> io::Result<T> {
            if self.status != 0 {
                return Err(io::Error::from_raw_os_error(self.status as i32));
            }
            let units = unsafe { std::slice::from_raw_parts(self.name, self.units) };
            let value = accept(units);
            unsafe { release_native_path(self); }
            Ok(value)
        }

        fn into_path(self) -> io::Result<PathBuf> {
            self.consume(|units| PathBuf::from(OsString::from_wide(units)))
        }

        fn derived(self) -> PathBuf {
            self.into_path().unwrap_or_else(|_| std::process::abort())
        }
    }

    pub(crate) fn module(root: &Path, name: &str, suffix: u16) -> PathBuf {
        let root: Vec<u16> = root.as_os_str().encode_wide().collect();
        let name: Vec<u16> = name.encode_utf16().collect();
        unsafe { module_owned_path(UnitSpan::of(&root), UnitSpan::of(&name), suffix) }.derived()
    }

    pub(crate) fn join(base: &Path, tail: impl AsRef<Path>) -> PathBuf {
        let base: Vec<u16> = base.as_os_str().encode_wide().collect();
        let tail: Vec<u16> = tail.as_ref().as_os_str().encode_wide().collect();
        unsafe { join_owned_path(UnitSpan::of(&base), UnitSpan::of(&tail)) }.derived()
    }

    pub(crate) fn with_extension(path: &Path, suffix: u16) -> PathBuf {
        with_extension_units(path, &[suffix])
    }

    pub(crate) fn with_extension_units(path: &Path, tail: &[u16]) -> PathBuf {
        let path: Vec<u16> = path.as_os_str().encode_wide().collect();
        unsafe { extend_owned_path(UnitSpan::of(&path), UnitSpan::of(tail)) }.derived()
    }

    pub(crate) fn path_units(path: &OsStr) -> io::Result<Vec<u16>> {
        if path.as_encoded_bytes().contains(&0) {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "strings passed to WinAPI cannot contain NULs"));
        }
        Ok(path.encode_wide().chain([0]).collect())
    }

    pub(crate) fn absolute(path: &Path) -> io::Result<PathBuf> {
        if path.as_os_str().is_empty() {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "cannot make an empty path absolute"));
        }
        let units = path_units(path.as_os_str())?;
        unsafe { absolute_path(units.as_ptr(), units.len() - 1) }.into_path()
    }

    pub fn canonicalize(path: &Path) -> io::Result<PathBuf> {
        let units = path_units(path.as_os_str())?;
        unsafe { canonicalize_path(units.as_ptr(), units.len() - 1, std::ptr::null_mut(), 0) }.into_path()
    }

}
