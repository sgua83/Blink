//! B owns equality roots and computed expression closure. Rust lends the original
//! facts and passes borrowed or owned results to the query.
use super::{BitRange, Facts, OriginList, OriginRows, Proof, RequiredFacts, OutputBindingEntries, OutputBindings, ValueIdentity};
use std::{ffi::c_void, ptr};
#[derive(Clone, PartialEq, Eq)]
#[repr(transparent)]
pub(super) struct Roots(OutputBindings);

impl Roots {
    pub(super) fn new() -> Self { Self(OutputBindings::new()) }
    pub(super) fn is_empty(&self) -> bool { self.0.is_empty() }
    pub(super) fn get(&self, id: &ValueIdentity) -> Option<&ValueIdentity> { self.0.get(id) }
    pub(super) fn extend_proof_origins(&self, rows: &mut OriginRows) { unsafe { extend_proof_origins(self, rows) } }
    pub(super) fn bindings(&self) -> &OutputBindings { &self.0 }
    pub(super) fn iter(&self) -> OutputBindingEntries<'_> { self.0.iter() }
}

impl<'a> IntoIterator for &'a Roots {
    type Item = (&'a ValueIdentity, &'a ValueIdentity);
    type IntoIter = OutputBindingEntries<'a>;

    fn into_iter(self) -> Self::IntoIter { self.iter() }
}

unsafe extern "C" {
    #[link_name = "bootstrap.output_bindings::extend_proof_origins"]
    fn extend_proof_origins(roots: &Roots, rows: &mut OriginRows);
    #[link_name = "bootstrap.output_bindings::extend_equality_roots"]
    fn extend_roots(roots: &mut Roots, facts: &Facts) -> u32;
    #[link_name = "bootstrap.output_bindings::close_computed_facts"]
    fn close_computed(roots: &mut Roots, environment: &Facts, additions: *const Facts) -> u32;
}

pub(super) fn roots(facts: &Facts) -> Roots {
    let mut roots = Roots::new();
    unsafe {
        extend_roots(&mut roots, facts);
        close_computed(&mut roots, facts, ptr::null());
    }
    roots
}

#[repr(C)]
struct LengthProofInput {
    origins: *const ValueIdentity,
    origin_count: usize,
    ranges: *const BitRange,
    range_count: usize,
}

impl LengthProofInput {
    fn new(proof: &Proof) -> Self {
        let origins = proof.origins.first().map(OriginList::as_slice).unwrap_or_default();
        let ranges = proof.interval_source(0);
        Self { origins: origins.as_ptr(), origin_count: origins.len(),
            ranges: ranges.as_ptr(), range_count: ranges.len() }
    }
}

#[repr(C)]
struct LengthProofPath {
    facts: *const Facts,
    roots: *const Roots,
}

type RequiredLengthPath = unsafe extern "C" fn(*mut c_void) -> LengthProofPath;

unsafe extern "C" {
    #[link_name = "bootstrap.length_proof::equal_length_proofs"]
    fn equal_length_proofs(left: LengthProofInput, right: LengthProofInput, context: *mut c_void,
        required: RequiredLengthPath) -> bool;
}

pub(super) fn length_proofs_equal<F>(left: &Proof, right: &Proof, required: F) -> bool
where
    F: FnMut() -> Option<RequiredFacts>,
{
    struct LengthContext<F> {
        required: F,
        path: Option<RequiredFacts>,
    }

    unsafe extern "C" fn require<F: FnMut() -> Option<RequiredFacts>>(context: *mut c_void) -> LengthProofPath {
        let state = unsafe { &mut *context.cast::<LengthContext<F>>() };
        state.path = (state.required)();
        state.path.as_ref().map_or(
            LengthProofPath { facts: ptr::null(), roots: ptr::null() },
            |path| LengthProofPath { facts: ptr::from_ref(&path.facts), roots: ptr::from_ref(&path.roots) },
        )
    }

    let mut context = LengthContext { required, path: None };
    unsafe {
        equal_length_proofs(LengthProofInput::new(left), LengthProofInput::new(right),
            ptr::from_mut(&mut context).cast(), require::<F>)
    }
}
