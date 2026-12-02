//! The linker borrows complete COFF import members owned by B.
use super::*;
use crate::object::static_library::MemberView;

#[repr(C)]
struct NativeImportMember {
    name: BindingBytes,
    bytes: BindingBytes,
    slot_start: usize,
    slot_end: usize,
}

impl NativeImportMember {
    fn view(&self) -> MemberView<'_> {
        // The member name is assembled from the original UTF-8 names and ASCII.
        let name = unsafe { validated_text(ReadBytes { bytes: self.name.bytes, length: self.name.length }) };
        let bytes = unsafe { std::slice::from_raw_parts(self.bytes.bytes, self.bytes.length) };
        MemberView::import(name, bytes, &name[self.slot_start..self.slot_end])
    }
}

#[repr(C)]
struct NativeImportArchive {
    members: *const NativeImportMember,
    count: usize,
    error: u32,
    coff_error: CoffError,
}

impl NativeImportArchive {
    fn views(&self) -> impl Iterator<Item = MemberView<'_>> + Clone {
        let members = if self.count == 0 { &[] } else {
            unsafe { std::slice::from_raw_parts(self.members, self.count) }
        };
        members.iter().map(NativeImportMember::view)
    }
}

impl Drop for NativeImportArchive {
    fn drop(&mut self) {
        unsafe { release_members(self.members, self.count); }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_import::build_members"]
    fn build_members(rows: *mut c_void, runtime: BindingBytes) -> NativeImportArchive;
    #[link_name = "bootstrap.native_import::release_imports"]
    fn release_imports(rows: *mut c_void);
    #[link_name = "bootstrap.native_import::release_members"]
    fn release_members(members: *const NativeImportMember, count: usize);
}

/// The original relocation names outlive the native key rows.
#[derive(Default)]
pub(crate) struct NativeImports<'a> {
    rows: *mut c_void,
    source: std::marker::PhantomData<&'a [u8]>,
}

impl NativeImports<'_> {
    pub(crate) fn is_empty(&self) -> bool { self.rows.is_null() }

    pub(super) fn slot(&mut self) -> *mut c_void {
        std::ptr::from_mut(&mut self.rows).cast()
    }

    pub(crate) fn append_archive(self, members: Option<&HostMembers<'_>>) -> Result<Vec<u8>> {
        let runtime = BindingBytes::new(crate::application::RUNTIME_LIBRARY.as_bytes());
        let imports = unsafe { build_members(self.rows, runtime) };
        imports.coff_error.check()?;
        match imports.error {
            0 => (),
            1 => return Err("原生导入材料超出COFF格式范围".into()),
            2 => return Err("无法为原生导入成员分配内存".into()),
            code => return Err(format!("原生导入布局失败 {code}").into()),
        }
        let host = members.into_iter().flat_map(HostMembers::views);
        crate::object::library_bytes(host.chain(imports.views()))
    }
}

impl Drop for NativeImports<'_> {
    fn drop(&mut self) {
        unsafe { release_imports(self.rows); }
    }
}
