//! 编译生成执行入口及其对原生执行库的依赖。
use super::{Archive, Result};
use crate::file_bytes::FileBytes;
use std::slice;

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

pub(crate) fn compile(bytes: super::ObjectBytes, exports: Vec<String>, runtime: bool) -> Archive {
    let libraries = if runtime { vec![super::RUNTIME_PACKAGE.into()] } else { Vec::new() };
    Archive { bytes, libraries, exports, resources: None }
}
