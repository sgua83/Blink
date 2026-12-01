use std::ffi::c_void;

/// Storage for the B-owned set of active type evaluation identities.
#[repr(C)]
#[derive(Default)]
pub(crate) struct ActiveTypes {
    records: *mut c_void,
    root: u64,
    count: u64,
    capacity: u64,
}

unsafe extern "C" {
    #[link_name = "bootstrap.active_types::release_types"]
    fn release_types(active: &mut ActiveTypes);
}

impl Drop for ActiveTypes {
    fn drop(&mut self) {
        unsafe { release_types(self) };
    }
}
