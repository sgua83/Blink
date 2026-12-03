use crate::syntax;
use std::{
    fs::File,
    io,
    ops::Deref,
    os::windows::{
        ffi::OsStrExt,
        process::ExitStatusExt,
        io::{FromRawHandle, RawHandle},
    },
    path::Path,
    process::ExitStatus,
};

#[repr(C)]
pub(crate) struct FileBytes {
    data: *mut u8,
    length: usize,
    error: syntax::wire::StorageError,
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

pub(crate) fn capture_cargo(
    arguments: &[std::ffi::OsString], directory: &Path, mask: usize, group: u16,
) -> io::Result<ProcessOutput> {
    let mut units = Vec::new();
    for argument in arguments {
        for unit in argument.encode_wide() {
            if unit == 0 {
                return Err(io::Error::new(io::ErrorKind::InvalidInput, "进程参数包含NUL"));
            }
            units.push(unit);
        }
        units.push(0);
    }
    let directory: Vec<u16> = directory.as_os_str().encode_wide().chain([0]).collect();
    Ok(unsafe { run_compiler_process(directory.as_ptr(), units.as_ptr(), units.len(), mask, group) })
}

#[repr(C)]
struct HostFileOpen {
    file: RawHandle,
    status: u32,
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

#[repr(C)]
struct HostPublishResult {
    written: HostWriteResult,
    replacement: u32,
    cleanup: u32,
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

#[repr(C)]
struct HostArtifact {
    data: HostFilePart,
    identity: HostFilePart,
}

unsafe extern "C" {
    #[link_name = "bootstrap.host_sdk::run_compiler_process"]
    fn run_compiler_process(directory: *const u16, arguments: *const u16, argument_units: usize,
        mask: usize, group: u16) -> ProcessOutput;
    #[link_name = "bootstrap.host_file::open_shared_read"]
    fn open_host_shared_read(path: *const u16, units: usize) -> HostFileOpen;
    #[link_name = "bootstrap.host_file::read_host_file"]
    fn read_host_file(path: *const u16, units: usize) -> HostFileRead;
    #[link_name = "bootstrap.artifact_publish::publish_host_file"]
    fn publish_host_file(
        target: *const u16,
        target_units: usize,
        temporary: *const u16,
        temporary_units: usize,
        artifact: HostArtifact,
        replace_existing: u32,
    ) -> HostPublishResult;
    #[link_name = "blink.windows.path_core::create_output_directories"]
    fn create_output_directories(path: *const u16, units: usize) -> u32;
    #[link_name = "bootstrap.host_file::write_host_output"]
    fn write_host_output(path: *const u16, units: usize, data: *const u8, bytes: usize) -> HostWriteResult;
    #[link_name = "bootstrap.host_file::create_host_output"]
    fn create_host_output(path: *const u16, units: usize, data: *const u8, bytes: usize) -> HostWriteResult;
    #[link_name = "bootstrap.ast_storage::release_source"]
    fn release_source(data: *mut u8) -> i32;
}

// ReadFile finishes before the buffer is shared. Every consumer only borrows
// its initialized bytes, and the last owner releases it on the Windows heap.
unsafe impl Send for FileBytes {}
unsafe impl Sync for FileBytes {}

impl FileBytes {
    /// Takes ownership of initialized bytes allocated from the Windows process heap.
    pub(crate) unsafe fn from_heap(data: *mut u8, length: usize) -> Self {
        Self { data, length, error: syntax::wire::StorageError { kind: 0, native_code: 0 } }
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
        source_read_error(self.error)
    }
}

pub(crate) fn source_read_error(error: syntax::wire::StorageError) -> io::Error {
    const SOURCE_READ_ERROR: u32 = 4;
    let native_code = error.native_code;
    match error.kind {
        SOURCE_READ_ERROR => io::Error::from_raw_os_error(native_code as i32),
        kind => io::Error::other(syntax::StorageFailure { kind, native_code }),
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
        if !self.data.is_null() && unsafe { release_source(self.data) } == 0 {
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

pub(crate) fn open_shared_read(path: &Path) -> io::Result<File> {
    let path = host_path(path)?;
    let opened = unsafe { open_host_shared_read(path.as_ptr(), path.len() - 1) };
    if opened.status != 0 {
        return Err(io::Error::from_raw_os_error(opened.status as i32));
    }
    // B transfers one handle from CreateFileW to this File owner.
    Ok(unsafe { File::from_raw_handle(opened.file) })
}

pub(crate) fn write(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let path = host_path(path)?;
    unsafe { write_host_output(path.as_ptr(), path.len() - 1, bytes.as_ptr(), bytes.len()) }.into_result()
}

pub(crate) fn create_new(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let path = host_path(path)?;
    unsafe { create_host_output(path.as_ptr(), path.len() - 1, bytes.as_ptr(), bytes.len()) }.into_result()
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

pub(crate) fn publish(
    path: &Path, temporary: &Path, data: &[u8], identity: Option<&[u8]>, replace_existing: bool,
) -> io::Result<()> {
    let artifact = HostArtifact {
        data: data.into(),
        identity: identity.map_or(HostFilePart { data: std::ptr::null(), bytes: 0 }, HostFilePart::from),
    };
    let temporary = host_path(temporary)?;
    let target = host_path(path)?;
    let published = unsafe {
        publish_host_file(
            target.as_ptr(), target.len() - 1, temporary.as_ptr(), temporary.len() - 1,
            artifact, u32::from(replace_existing),
        )
    };
    let result = published.written.into_result().and_then(|()| {
        if published.replacement == 0 { return Ok(()); }
        let error = io::Error::from_raw_os_error(published.replacement as i32);
        if !replace_existing && error.kind() == io::ErrorKind::AlreadyExists {
            return Err(io::Error::new(error.kind(), format!("产物路径已被占用：{}", path.display())));
        }
        Err(error)
    });
    result.map_err(|error| {
        if published.cleanup == 0 { error }
        else {
            let cleanup = io::Error::from_raw_os_error(published.cleanup as i32);
            io::Error::other(format!("{error}；删除未完成产物：{cleanup}"))
        }
    })
}
