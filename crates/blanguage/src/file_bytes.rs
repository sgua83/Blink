use crate::source_path::UnitSpan;
use std::{
    io,
    ops::Deref,
    os::windows::{
        ffi::OsStrExt,
        process::ExitStatusExt,
    },
    path::Path,
    process::ExitStatus,
};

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

#[repr(C)]
pub(crate) struct HostPublishResult {
    written: HostWriteResult,
    replacement: u32,
    cleanup: u32,
}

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

#[repr(u32)]
pub(crate) enum ArtifactPublication { None, Generation, Relink }

impl ArtifactPublication {
    pub(crate) fn entry(reused: bool, changed: bool) -> Self {
        unsafe { entry_publication(u32::from(reused), u32::from(changed)) }
    }
}

#[repr(C)]
struct HostArtifact {
    data: HostFilePart,
    identity: HostFilePart,
    contracts: HostFilePart,
}

unsafe extern "C" {
    #[link_name = "bootstrap.host_file::read_host_file"]
    fn read_host_file(path: *const u16, units: usize) -> HostFileRead;
    #[link_name = "bootstrap.artifact_publish::entry_publication"]
    fn entry_publication(reused: u32, changed: u32) -> ArtifactPublication;
    #[link_name = "bootstrap.artifact_publish::publish_host_file"]
    fn publish_host_file(
        target: UnitSpan, parent: UnitSpan, artifact: HostArtifact,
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

pub(crate) fn publish(
    path: &Path, data: &[u8], identity: Option<&[u8]>, contracts: Option<&[u8]>,
    replace_existing: bool, mode: ArtifactPublication,
) -> io::Result<()> {
    let artifact = HostArtifact {
        data: data.into(),
        identity: identity.map_or_else(HostFilePart::absent, HostFilePart::from),
        contracts: contracts.map_or_else(HostFilePart::absent, HostFilePart::from),
    };
    let parent = host_path(path.parent().unwrap_or(Path::new("")))?;
    let target = host_path(path)?;
    let published = unsafe {
        publish_host_file(UnitSpan::of(&target[..target.len()-1]), UnitSpan::of(&parent[..parent.len()-1]),
            artifact, u32::from(replace_existing), mode)
    };
    published.into_result((!replace_existing).then_some(path))
}
