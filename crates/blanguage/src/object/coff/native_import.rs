//! Native import members use the same binding and COFF writer as other objects.
use super::*;
use crate::object::static_library::MemberView;

#[repr(C)]
struct NativeImportMemberName {
    bytes: *const u8,
    length: usize,
    slot_start: usize,
    slot_end: usize,
}

impl NativeImportMemberName {
    fn text(&self) -> &str {
        // The generated name combines UTF-8 input with fixed ASCII components.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length)) }
    }
}

#[repr(C)]
struct NativeImportView {
    name: NativeImportMemberName,
    sections: *mut CoffSectionView,
    count: usize,
    module: BindingBytes,
    slot: BindingDefinition,
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_import::build_members"]
    fn build_members(
        rows: *mut c_void, runtime: BindingBytes, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, NativeImportView) -> bool,
    ) -> u64;
    #[link_name = "bootstrap.native_import::release_imports"]
    fn release_imports(rows: *mut c_void);
    #[link_name = "bootstrap.native_import::release_member"]
    fn release_member(bytes: *const u8);
}

pub(super) struct NativeImportMember {
    name: NativeImportMemberName,
    bytes: Vec<u8>,
}

impl NativeImportMember {
    pub(crate) fn view(&self) -> MemberView<'_> {
        let name = self.name.text();
        MemberView::import(name, &self.bytes, &name[self.name.slot_start..self.name.slot_end])
    }
}

impl Drop for NativeImportMember {
    fn drop(&mut self) {
        unsafe { release_member(self.name.bytes); }
    }
}

struct Members {
    values: Vec<NativeImportMember>,
    result: Result<()>,
}

unsafe extern "C" fn emit(output: *mut c_void, object: NativeImportView) -> bool {
    let output = unsafe { &mut *output.cast::<Members>() };
    // B keeps its rows and name alive for the synchronous COFF write.
    let module = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(object.module.bytes, object.module.length)) };
    match encode_coff(
        module, object.sections, object.count, object.count, None::<std::iter::Empty<CoffSectionView>>,
        1, std::iter::once(object.slot), None, None, owned_output,
    ) {
        Ok(bytes) => {
            output.values.push(NativeImportMember { name: object.name, bytes });
            true
        }
        Err(error) => {
            output.result = Err(error);
            false
        }
    }
}

/// B owns the key rows, which borrow the original relocations for 'a.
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

    pub(crate) fn append_archive(self, members: &[HostMember<'_>]) -> Result<Vec<u8>> {
        let mut output = Members { values: Vec::new(), result: Ok(()) };
        let runtime = BindingBytes::new(crate::application::RUNTIME_LIBRARY.as_bytes());
        let code = unsafe { build_members(self.rows, runtime, std::ptr::from_mut(&mut output).cast(), emit) };
        output.result?;
        match code {
            0 => (),
            1 => return Err("原生导入材料超出COFF格式范围".into()),
            2 => return Err("无法为原生导入成员分配内存".into()),
            code => return Err(format!("原生导入布局失败 {code}").into()),
        }
        let views = members.iter().map(HostMember::view).chain(output.values.iter().map(NativeImportMember::view));
        crate::object::library_bytes(views)
    }
}

impl Drop for NativeImports<'_> {
    fn drop(&mut self) {
        unsafe { release_imports(self.rows); }
    }
}
