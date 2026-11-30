//! Native import members use the same binding and COFF writer as other objects.
use super::*;
use crate::object::static_library::MemberView;

#[repr(C)]
struct NativeImportInput { dll: BindingBytes, name: BindingBytes, runtime: BindingBytes }

#[repr(C)]
struct NativeImportMemberName {
    bytes: *const u8,
    length: usize,
    slot_start: usize,
    slot_end: usize,
    error: u64,
}

impl NativeImportMemberName {
    fn text(&self) -> &str {
        // The generated name combines UTF-8 input with fixed ASCII components.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length)) }
    }
}

impl Drop for NativeImportMemberName {
    fn drop(&mut self) {
        if !self.bytes.is_null() {
            unsafe { release_member(self.bytes); }
        }
    }
}

type Emit = unsafe extern "C" fn(*mut c_void, *mut CoffSectionView, usize, BindingBytes, BindingDefinition);

unsafe extern "C" {
    #[link_name = "bootstrap.native_import::build_member"]
    fn build_member(input: NativeImportInput, context: *mut c_void, emit: Emit) -> NativeImportMemberName;
    #[link_name = "bootstrap.native_import::release_member"]
    fn release_member(bytes: *const u8);
}

pub(crate) struct NativeImportMember {
    name: NativeImportMemberName,
    bytes: Vec<u8>,
}

impl NativeImportMember {
    pub(crate) fn view(&self) -> MemberView<'_> {
        MemberView::new(self.name.text(), &self.bytes)
    }

    pub(crate) fn symbol(&self) -> &str {
        &self.name.text()[self.name.slot_start..self.name.slot_end]
    }
}

unsafe extern "C" fn emit(
    output: *mut c_void, sections: *mut CoffSectionView, count: usize,
    module: BindingBytes, slot: BindingDefinition,
) {
    // B keeps its section rows and the module name alive through this call.
    let module = unsafe {
        std::str::from_utf8_unchecked(std::slice::from_raw_parts(module.bytes, module.length))
    };
    let bytes = encode_coff(
        module, sections, count, count, None::<std::iter::Empty<CoffSectionView>>,
        1, std::iter::once(slot), None, None, owned_output,
    );
    unsafe { *output.cast::<Option<Result<Vec<u8>>>>() = Some(bytes); }
}

pub(crate) fn member(import: ImportKey<'_>) -> Result<NativeImportMember> {
    let input = NativeImportInput {
        dll: BindingBytes::new(import.dll().as_bytes()),
        name: BindingBytes::new(import.symbol().as_bytes()),
        runtime: BindingBytes::new(crate::application::RUNTIME_LIBRARY.as_bytes()),
    };
    let mut bytes: Option<Result<Vec<u8>>> = None;
    let name = unsafe { build_member(input, std::ptr::from_mut(&mut bytes).cast(), emit) };
    match name.error {
        0 => (),
        1 => return Err("原生导入材料超出COFF格式范围".into()),
        2 => return Err("无法为原生导入成员分配内存".into()),
        code => return Err(format!("原生导入布局失败 {code}").into()),
    }
    Ok(NativeImportMember { name, bytes: bytes.expect("native COFF encoder completed")? })
}
