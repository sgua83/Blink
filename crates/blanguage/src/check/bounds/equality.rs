//! B owns equality roots and computed expression closure. Rust lends the original
//! facts and passes borrowed or owned results to the query.
use super::{Facts, OutputBindingEntries, OutputBindings, QueryFacts, ValueIdentity};
use std::{
    borrow::Cow,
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

type Slot = *mut c_void;
unsafe extern "C" {
    #[link_name = "bootstrap.output_bindings::extend_equality_roots"]
    fn extend_roots(roots: &mut Roots, facts: &Facts) -> u32;
    #[link_name = "bootstrap.output_bindings::close_computed_facts"]
    fn close_computed(roots: &mut Roots, environment: &Facts, additions: *const Facts);
    #[link_name = "bootstrap.output_bindings::additional_equality_roots"]
    fn extend_additional(environment: &Facts, original: &Roots, additions: &Facts, output: &mut Roots) -> u32;
}

pub(super) fn extend(roots: &mut Roots, facts: &Facts) -> bool {
    unsafe { extend_roots(roots, facts) != 0 }
}

pub(super) fn computed(roots: &mut Roots, facts: &Facts) {
    unsafe { close_computed(roots, facts, ptr::null()) }
}

pub(super) fn roots(facts: &Facts) -> Roots {
    let mut roots = Roots::new();
    extend(&mut roots, facts);
    computed(&mut roots, facts);
    roots
}

pub(super) fn additional<'a>(environment: &Facts, original: &'a Roots, additions: &Facts) -> Cow<'a, Roots> {
    let mut result = Roots::new();
    if unsafe { extend_additional(environment, original, additions, &mut result) } != 0 {
        Cow::Owned(result)
    } else {
        Cow::Borrowed(original)
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct MemberStorage {
    records: Slot,
    count: usize,
}

pub(super) struct Members<'a> {
    roots: &'a Roots,
    storage: MemberStorage,
}

unsafe extern "C" {
    #[link_name = "bootstrap.output_bindings::build_equality_members"]
    fn build_members(roots: &Roots) -> MemberStorage;
    #[link_name = "bootstrap.output_bindings::release_equality_members"]
    fn release_members(records: Slot);
    #[link_name = "bootstrap.output_bindings::project_alias_facts"]
    fn project_aliases(environment: &Facts, facts: &Facts, roots: &Roots, members: MemberStorage,
        previous: *const Roots, output: &mut Facts);
}

impl<'a> Members<'a> {
    pub(super) fn new(roots: &'a Roots) -> Self {
        Self { roots, storage: unsafe { build_members(roots) } }
    }

    pub(super) fn roots(&self) -> &'a Roots { self.roots }
}

impl Drop for Members<'_> {
    fn drop(&mut self) { unsafe { release_members(self.storage.records) } }
}

pub(super) fn equivalent<'a>(environment: &Facts, mut facts: QueryFacts<'a>, members: &Members<'_>,
    inherited: Option<&Roots>) -> QueryFacts<'a> {
    let mut inferred = Facts::new();
    let previous = inherited.map_or(ptr::null(), ptr::from_ref);
    unsafe { project_aliases(environment, &facts, members.roots, members.storage, previous, &mut inferred) };
    if !inferred.is_empty() {
        facts.extend(inferred);
    }
    facts
}
