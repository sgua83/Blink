//! Each numeric proof query owns the bounds folded from its original facts.
use super::{EqualityRoots, Facts};
use std::{ffi::c_void, ptr};

pub(super) struct Bounds(Facts);

unsafe extern "C" {
    #[link_name = "bootstrap.numeric_bounds::numeric_bounds"]
    fn fold(source: &Facts, roots: *const c_void, output: &mut Facts);
}

impl Bounds {
    pub(super) fn collect(facts: &Facts, roots: &EqualityRoots) -> Self {
        let mut result = Facts::new();
        unsafe { fold(facts, ptr::from_ref(roots.bindings()).cast(), &mut result) };
        Self(result)
    }

    pub(super) fn facts(&self) -> &Facts { &self.0 }

}
