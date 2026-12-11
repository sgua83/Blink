use super::Fact;
pub(crate) use crate::compiled_facts::clear_tree;
use std::{ffi::c_void, ptr};

type Borrowed = *const c_void;
type Slot = *mut c_void;

/// The node allocation and all order operations belong to the B fact tree.
/// The original C-layout fact is stored and compared in place.
#[repr(C)]
pub(crate) struct Facts {
    records: Slot,
    root: usize,
    count: usize,
    capacity: usize,
}

// B only mutates the store under an exclusive borrow. Its payloads are Copy
// and share the original Fact type's lifetimes; neither addresses nor cursors
// are persisted in the store.
unsafe impl Send for Facts {}
unsafe impl Sync for Facts {}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_facts::fact_tree_insert"]
    fn insert(tree: &mut Facts, key: Borrowed) -> u32;
}

impl Facts {
    pub(crate) const fn new() -> Self {
        Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0 }
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.count == 0
    }

    pub(crate) fn insert(&mut self, key: Fact) -> bool {
        unsafe { insert(self, ptr::from_ref(&key).cast()) != 0 }
    }
}

impl Default for Facts {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for Facts {
    fn drop(&mut self) {
        unsafe { clear_tree(ptr::from_mut(self).cast()) }
    }
}

impl Extend<Fact> for Facts {
    fn extend<I: IntoIterator<Item = Fact>>(&mut self, incoming: I) {
        for key in incoming {
            self.insert(key);
        }
    }
}

impl FromIterator<Fact> for Facts {
    fn from_iter<I: IntoIterator<Item = Fact>>(incoming: I) -> Self {
        let mut output = Self::new();
        output.extend(incoming);
        output
    }
}

impl<const N: usize> From<[Fact; N]> for Facts {
    fn from(keys: [Fact; N]) -> Self {
        keys.into_iter().collect()
    }
}
