use std::ffi::c_void;

#[repr(C)]
#[derive(Default)]
struct OrderedStorage {
    records: *mut c_void,
    root: u64,
    count: u64,
    capacity: u64,
}

/// Storage for the B-owned set of active type evaluation identities.
#[repr(transparent)]
#[derive(Default)]
pub(crate) struct ActiveTypes(OrderedStorage);

/// The B-owned keys of one record or variant expansion borrow its declaration.
#[repr(transparent)]
#[derive(Default)]
pub(super) struct MemberKeys(OrderedStorage);

unsafe extern "C" {
    #[link_name = "bootstrap.active_types::release_types"]
    fn release_types(active: &mut ActiveTypes);
    #[link_name = "bootstrap.proof_facts::fact_tree_clear"]
    fn release_members(members: *mut c_void);
}

impl Drop for ActiveTypes {
    fn drop(&mut self) {
        unsafe { release_types(self) };
    }
}

impl Drop for MemberKeys {
    fn drop(&mut self) {
        unsafe { release_members(std::ptr::from_mut(&mut self.0).cast()) };
    }
}
