//! Windows paths at the Rust SDK boundary.
use std::{ffi::{OsStr, OsString}, io, mem::MaybeUninit, os::windows::ffi::{OsStrExt, OsStringExt}, path::{Path, PathBuf}};

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct UnitSpan { data: *const u16, length: u64 }
impl UnitSpan {
    pub(crate) fn of(units: &[u16]) -> Self { Self { data: units.as_ptr(), length: units.len() as u64 } }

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
    let mut scratch = [MaybeUninit::<u16>::uninit(); 512];
    unsafe {
        canonicalize_path(units.as_ptr(), units.len() - 1, scratch.as_mut_ptr().cast(), scratch.len() as u32)
    }.into_path()
}

