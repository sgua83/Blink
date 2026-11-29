//! B owns equality roots and computed expression closure. Rust lends the original
//! facts and passes borrowed or owned results to the query.
use super::{Facts, OutputBindingEntries, OutputBindings, ValueIdentity};
use std::{
    ffi::c_void,
    ptr,
};
#[derive(Clone, PartialEq, Eq)]
#[repr(transparent)]
pub(super) struct Roots(OutputBindings);

impl Roots {
    pub(super) fn new() -> Self { Self(OutputBindings::new()) }
    pub(super) fn is_empty(&self) -> bool { self.0.is_empty() }
    pub(super) fn get(&self, id: &ValueIdentity) -> Option<&ValueIdentity> { self.0.get(id) }
    pub(super) fn bindings(&self) -> &OutputBindings { &self.0 }
    pub(super) fn iter(&self) -> OutputBindingEntries<'_> { self.0.iter() }
}

impl<'a> IntoIterator for &'a Roots {
    type Item = (&'a ValueIdentity, &'a ValueIdentity);
    type IntoIter = OutputBindingEntries<'a>;

    fn into_iter(self) -> Self::IntoIter { self.iter() }
}

unsafe extern "C" {
    #[link_name = "bootstrap.output_bindings::extend_equality_roots"]
    fn extend_roots(roots: &mut Roots, facts: &Facts) -> u32;
    #[link_name = "bootstrap.output_bindings::close_computed_facts"]
    fn close_computed(roots: &mut Roots, environment: &Facts, additions: *const Facts);
}

pub(super) fn roots(facts: &Facts) -> Roots {
    let mut roots = Roots::new();
    unsafe {
        extend_roots(&mut roots, facts);
        close_computed(&mut roots, facts, ptr::null());
    }
    roots
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct MemberStorage {
    records: *const c_void,
    count: usize,
}

pub(super) struct Members<'a> {
    roots: &'a Roots,
    storage: MemberStorage,
}

impl<'a> Members<'a> {
    pub(super) fn borrowed(roots: &'a Roots, storage: MemberStorage) -> Self {
        Self { roots, storage }
    }

    pub(super) fn roots(&self) -> &'a Roots { self.roots }

    pub(super) fn storage(&self) -> MemberStorage { self.storage }
}
