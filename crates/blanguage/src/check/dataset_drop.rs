use std::ffi::c_void;

#[repr(u32)]
pub(super) enum ParentRelease { Handle, StoredHandle, Elements, RefreshElements }

#[repr(u32)]
pub(super) enum ElementRelease { Owned, Native }

#[repr(u32)]
pub(super) enum LoopSite { Cursor, Condition, Index, Advance, Loop }

#[repr(C)]
pub(super) struct DropLoop { slot: usize, pub(super) index: usize, test: usize, pub(super) index_maximum: u32 }

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct LoopCode {
    pub(super) output: *mut c_void,
    pub(super) blocks: crate::ir::dataflow::NativeBlocks,
    pub(super) slot: unsafe extern "C" fn(*mut c_void) -> usize,
    pub(super) reg: unsafe extern "C" fn(*mut c_void, crate::ir::Scalar) -> usize,
    pub(super) emit: unsafe extern "C" fn(*mut c_void, *mut crate::ir::InstKind, LoopSite),
    pub(super) swap: unsafe extern "C" fn(*mut c_void, *mut Vec<crate::ir::Inst>),
}

unsafe extern "C" {
    #[link_name = "bootstrap.dataset_drop::parent_release"]
    pub(super) fn parent_release(children: u32, nonempty: u32, stored: u32) -> ParentRelease;
    #[link_name = "bootstrap.dataset_drop::element_release"]
    pub(super) fn element_release(model: *const super::application::ElementFacts) -> ElementRelease;
    #[link_name = "bootstrap.dataset_drop::begin_drop_loop"]
    pub(super) fn begin_drop_loop(context: *mut c_void, maximum: u32, length: usize, code: LoopCode) -> DropLoop;
    #[link_name = "bootstrap.dataset_drop::finish_drop_loop"]
    pub(super) fn finish_drop_loop(context: *mut c_void, state: DropLoop, code: LoopCode);
}

#[repr(u32)]
pub(super) enum CleanupInput { Dataset, Owned, Value }

unsafe extern "C" {
    #[link_name = "bootstrap.dataset_drop::prepare_cleanup_input"]
    pub(super) fn prepare_cleanup_input(context: *mut c_void, dataset: u32, owns: u32, count: usize,
        emit_register: unsafe extern "C" fn(*mut c_void, usize)) -> CleanupInput;
}
