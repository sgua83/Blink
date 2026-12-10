//! 已链接COFF模块的最小代码集合；装载不再重读未选中符号。
use std::{ffi::c_void, fmt, ptr::NonNull, slice};

#[derive(Clone, Copy)]
#[repr(C)]
pub struct ModBytes {
    pub data: *const u8,
    pub length: usize,
}

impl ModBytes {
    pub fn from_bytes(bytes: &[u8]) -> Self {
        Self { data: bytes.as_ptr(), length: bytes.len() }
    }
    pub unsafe fn as_slice<'a>(self) -> &'a [u8] {
        if self.length == 0 { &[] } else { unsafe { slice::from_raw_parts(self.data, self.length) } }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
pub struct ModSectionView {
    pub name: ModBytes,
    pub bytes: ModBytes,
    pub flags: u32,
    pub reserved: u32,
    pub reloc_count: usize,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub struct ModRelocView {
    pub offset: usize,
    pub section: usize,
    pub value: u32,
    pub kind: u32,
    pub is_import: u32,
    pub reserved: u32,
    pub library: ModBytes,
    pub symbol: ModBytes,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub struct ModSymbolView {
    pub name: ModBytes,
    pub section: usize,
    pub value: u32,
    pub present: u32,
}

unsafe extern "C" {
    #[link_name = "codec.module_code_store::module_code_empty"]
    fn module_code_empty() -> *mut c_void;
    #[link_name = "codec.module_code_store::module_code_clone"]
    fn module_code_clone(handle: *mut c_void) -> *mut c_void;
    #[link_name = "codec.module_code_store::module_code_drop"]
    fn module_code_drop(handle: *mut c_void);
    #[link_name = "codec.module_code_store::module_code_eq"]
    fn module_code_eq(left: *mut c_void, right: *mut c_void) -> u32;
    #[link_name = "codec.module_code_store::module_code_section_count"]
    fn module_code_section_count(handle: *mut c_void) -> usize;
    #[link_name = "codec.module_code_store::module_code_section_view"]
    fn module_code_section_view(handle: *mut c_void, index: usize) -> ModSectionView;
    #[link_name = "codec.module_code_store::module_code_reloc_view"]
    fn module_code_reloc_view(handle: *mut c_void, section_index: usize, reloc_index: usize) -> ModRelocView;
    #[link_name = "codec.module_code_store::module_code_lookup_symbol"]
    fn module_code_lookup_symbol(handle: *mut c_void, name: ModBytes) -> ModSymbolView;
}

pub struct ModuleCode(NonNull<c_void>);

unsafe impl Send for ModuleCode {}
unsafe impl Sync for ModuleCode {}

impl ModuleCode {
    pub(crate) fn empty() -> Self {
        Self(NonNull::new(unsafe { module_code_empty() }).expect("B module_code_empty returned null"))
    }
    #[cfg(feature = "linker")]
    pub(crate) unsafe fn from_handle(handle: NonNull<c_void>) -> Self {
        Self(handle)
    }
    pub(crate) fn handle(&self) -> *mut c_void {
        self.0.as_ptr()
    }
    pub(crate) fn handle_slot(&mut self) -> *mut *mut c_void {
        &raw mut self.0 as *mut *mut c_void
    }
    #[doc(hidden)]
    pub fn section_count(&self) -> usize {
        unsafe { module_code_section_count(self.0.as_ptr()) }
    }
    #[doc(hidden)]
    pub fn section_view(&self, index: usize) -> ModSectionView {
        unsafe { module_code_section_view(self.0.as_ptr(), index) }
    }
    #[doc(hidden)]
    pub fn reloc_view(&self, section_index: usize, reloc_index: usize) -> ModRelocView {
        unsafe { module_code_reloc_view(self.0.as_ptr(), section_index, reloc_index) }
    }
    #[doc(hidden)]
    pub fn lookup_symbol(&self, name: &[u8]) -> Option<(usize, u32)> {
        let view = unsafe { module_code_lookup_symbol(self.0.as_ptr(), ModBytes::from_bytes(name)) };
        (view.present != 0).then_some((view.section, view.value))
    }
}

impl Clone for ModuleCode {
    fn clone(&self) -> Self {
        Self(NonNull::new(unsafe { module_code_clone(self.0.as_ptr()) }).expect("B module_code_clone returned null"))
    }
}

impl Drop for ModuleCode {
    fn drop(&mut self) {
        unsafe { module_code_drop(self.0.as_ptr()) };
    }
}

impl PartialEq for ModuleCode {
    fn eq(&self, other: &Self) -> bool {
        unsafe { module_code_eq(self.0.as_ptr(), other.0.as_ptr()) != 0 }
    }
}

impl Eq for ModuleCode {}

impl fmt::Debug for ModuleCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ModuleCode").field("sections", &self.section_count()).finish()
    }
}

#[allow(dead_code, reason = "The B COFF implementation returns these ABI statuses.")]
#[repr(u32)]
pub(crate) enum CoffRelocationStatus {
    Applied,
    Unsupported,
    OutsideSection,
    OutsideField,
}

impl CoffRelocationStatus {
    pub(crate) fn result(self, kind: u32) -> Result<(), String> {
        match self {
            Self::Applied => Ok(()),
            Self::Unsupported => Err(format!("不支持的 AMD64 重定位类型 {kind}")),
            Self::OutsideSection => Err("COFF 重定位位置越界".into()),
            Self::OutsideField => Err("out of range integral type conversion attempted".into()),
        }
    }
}

unsafe extern "C" {
    #[link_name = "blink.windows.coff::apply_relocation"]
    fn apply_relocation(
        bytes: *mut u8, length: usize, offset: usize, kind: u32,
        base: u64, source: u64, target: u64,
    ) -> CoffRelocationStatus;
}

/// PE写入与原始VM装载共用同一COFF地址计算；target和source属于同一映像地址空间。
#[doc(hidden)]
pub fn coff_relocate(
    bytes: &mut [u8], offset: usize, kind: u16, base: u64, source: u64, target: u64,
) -> Result<(), String> {
    // The slice exclusively owns the same section until B finishes the write.
    unsafe { apply_relocation(bytes.as_mut_ptr(), bytes.len(), offset, kind.into(), base, source, target) }
        .result(kind.into())
}
