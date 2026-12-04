use std::{ffi::c_void, io, os::windows::ffi::OsStrExt, path::Path};

#[repr(u32)]
#[allow(dead_code)] // Produced by the B file owner.
enum FailureKind {
    None,
    System,
    UnexpectedEnd,
    InvalidName,
    WriteZero,
}

#[repr(C)]
struct Failure {
    kind: FailureKind,
    code: u32,
}

impl Failure {
    fn error(&self) -> io::Error {
        match self.kind {
            FailureKind::None => unreachable!("the file owner reported no failure"),
            FailureKind::System => io::Error::from_raw_os_error(self.code as i32),
            FailureKind::UnexpectedEnd => io::Error::new(io::ErrorKind::UnexpectedEof, "failed to fill whole buffer"),
            FailureKind::InvalidName => io::Error::new(io::ErrorKind::InvalidInput, "strings passed to WinAPI cannot contain NULs"),
            FailureKind::WriteZero => io::Error::new(io::ErrorKind::WriteZero, "failed to write whole buffer"),
        }
    }
}

#[repr(C)]
struct FileState {
    file: *mut c_void,
    buffer: *mut u8,
    pending: usize,
    failure: Failure,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.asset_file::open_asset_file"]
    fn open_asset_file(path: *const u16, units: usize, writing: u32) -> FileState;
    #[link_name = "codec.asset_file::close_asset_file"]
    fn close_asset_file(owner: &mut FileState);
}

#[repr(transparent)]
pub(crate) struct AssetFile(FileState);

impl AssetFile {
    pub(crate) fn open(path: &Path, writing: bool) -> io::Result<Self> {
        let mut units: Vec<u16> = path.as_os_str().encode_wide().collect();
        units.push(0);
        let state = unsafe { open_asset_file(units.as_ptr(), units.len() - 1, u32::from(writing)) };
        if matches!(state.failure.kind, FailureKind::None) {
            Ok(Self(state))
        } else {
            Err(state.failure.error())
        }
    }

    pub(crate) fn error(&self) -> io::Error {
        self.0.failure.error()
    }

    pub(crate) fn finish(self, succeeded: u32) -> crate::Result<()> {
        if succeeded != 0 { Ok(()) } else { Err(self.error().into()) }
    }
}

impl Drop for AssetFile {
    fn drop(&mut self) {
        unsafe { close_asset_file(&mut self.0); }
    }
}
