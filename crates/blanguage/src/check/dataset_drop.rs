use std::ffi::c_void;

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum Model { Known, Common, Selected, Unknown, Input, Cleanup }

#[repr(u32)]
pub(super) enum ParentRelease { Handle, StoredHandle, Elements, RefreshElements }

#[repr(u32)]
pub(super) enum ElementRelease { Owned, Native }

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum LoopSite { Condition, Index }

#[repr(u32)]
pub(super) enum LoopBinary { Positive, Previous }

#[repr(C)]
pub(super) struct DropLoop { slot: usize, pub(super) index: usize, test: usize }

#[repr(C)]
pub(super) struct LoopHost {
    pub(super) start: unsafe extern "C" fn(*mut c_void) -> usize,
    pub(super) load: unsafe extern "C" fn(*mut c_void, usize) -> usize,
    pub(super) constant: unsafe extern "C" fn(*mut c_void, u32, LoopSite) -> usize,
    pub(super) binary: unsafe extern "C" fn(*mut c_void, LoopBinary, usize, usize) -> usize,
    pub(super) body: unsafe extern "C" fn(*mut c_void),
    pub(super) advance: unsafe extern "C" fn(*mut c_void, usize, usize),
    pub(super) finish: unsafe extern "C" fn(*mut c_void, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.dataset_drop::parent_release"]
    pub(super) fn parent_release(children: u32, nonempty: u32, stored: u32) -> ParentRelease;
    #[link_name = "bootstrap.dataset_drop::element_release"]
    pub(super) fn element_release(model: Model) -> ElementRelease;
    #[link_name = "bootstrap.dataset_drop::index_maximum"]
    pub(super) fn index_maximum(maximum: u32) -> u32;
    #[link_name = "bootstrap.dataset_drop::begin_drop_loop"]
    pub(super) fn begin_drop_loop(context: *mut c_void, host: LoopHost) -> DropLoop;
    #[link_name = "bootstrap.dataset_drop::finish_drop_loop"]
    pub(super) fn finish_drop_loop(context: *mut c_void, state: DropLoop, host: LoopHost);
}

#[repr(u32)]
pub(super) enum CleanupInput { Dataset, Owned, Value }

unsafe extern "C" {
    #[link_name = "bootstrap.dataset_drop::prepare_cleanup_input"]
    pub(super) fn prepare_cleanup_input(context: *mut c_void, dataset: u32, owns: u32, count: usize,
        emit_register: unsafe extern "C" fn(*mut c_void, usize)) -> CleanupInput;
    #[link_name = "bootstrap.dataset_drop::check_cleanup_resources"]
    pub(super) fn check_cleanup_resources(context: *mut c_void, count: usize,
        movable: unsafe extern "C" fn(*mut c_void, usize) -> u32);
}
