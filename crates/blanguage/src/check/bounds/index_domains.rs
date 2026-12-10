//! B selects index-domain projections and arithmetic relations. Inputs borrow
//! the original immutable Proof; only the actual result and max lookup are owned.
use super::*;
use std::{ffi::c_void, ptr};
type Slot = *mut c_void;
type Borrowed = *const c_void;
fn borrow<T>(value: &T) -> Borrowed {
    ptr::from_ref(value).cast()
}
unsafe fn frame<'a, T>(slot: Slot) -> &'a mut T {
    unsafe { &mut *slot.cast() }
}
#[repr(C)]
struct KnownIndexUpper {
    value: Bits,
    present: u32,
}

#[repr(u32)]
enum KnownIndexLength { Exhausted, Miss, Match }

#[repr(C)]
struct KnownIndexHost {
    same_length: unsafe extern "C" fn(Borrowed, usize, usize) -> u32,
    upper: unsafe extern "C" fn(Borrowed) -> KnownIndexUpper,
    next_length: unsafe extern "C" fn(Slot) -> KnownIndexLength,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::known_index"]
    fn b_known_index(domains: Borrowed, target: Borrowed, limit: u32, context: Slot, host: KnownIndexHost) -> u32;
}

struct KnownIndexQuery<'proof, S, U, I> {
    domains: &'proof Domains,
    value: &'proof Value,
    component: usize,
    origins: Option<OriginList>,
    same_length: S,
    upper: U,
    lengths: I,
}

impl<'a, S, U, I> KnownIndexQuery<'_, S, U, I>
where
    S: Fn(usize, usize) -> bool,
    U: Fn() -> Option<Bits>,
    I: Iterator<Item = (Cow<'a, [ValueIdentity]>, Cow<'a, Domains>)>,
{
    unsafe extern "C" fn same_length(context: Borrowed, target: usize, other: usize) -> u32 {
        let query = unsafe { &*context.cast::<Self>() };
        u32::from((query.same_length)(target, other))
    }

    unsafe extern "C" fn upper(context: Borrowed) -> KnownIndexUpper {
        let query = unsafe { &*context.cast::<Self>() };
        let upper = (query.upper)();
        KnownIndexUpper { value: upper.unwrap_or_default(), present: u32::from(upper.is_some()) }
    }

    unsafe extern "C" fn next_length(context: Slot) -> KnownIndexLength {
        let query = unsafe { frame::<Self>(context) };
        let Some((origins, domains)) = query.lengths.next() else { return KnownIndexLength::Exhausted; };
        let index = query.origins.get_or_insert_with(|| query.value.component_origins(query.component));
        if length_relation((index.as_slice(), query.domains), (&origins, &domains), true) {
            KnownIndexLength::Match
        } else {
            KnownIndexLength::Miss
        }
    }

    fn check(&mut self, target: &IndexDomain, limit: u32) -> bool {
        unsafe {
            b_known_index(borrow(self.domains), borrow(target), limit, ptr::from_mut(self).cast(), KnownIndexHost {
                same_length: Self::same_length,
                upper: Self::upper,
                next_length: Self::next_length,
            }) != 0
        }
    }
}

pub(super) fn known_index<'a>(
    value: &Value, component: usize, target: &IndexDomain, limit: u32,
    same_length: impl Fn(usize, usize) -> bool,
    upper: impl Fn() -> Option<Bits>,
    lengths: impl Iterator<Item = (Cow<'a, [ValueIdentity]>, Cow<'a, Domains>)>,
) -> bool {
    let domains = value.proof.domains(component);
    let mut query = KnownIndexQuery {
        domains: &domains, value, component, origins: None, same_length, upper, lengths,
    };
    query.check(target, limit)
}

#[repr(C)]
pub(super) struct LengthProofSlot<'a> {
    pub(super) proof: &'a Proof,
    pub(super) component: usize,
}

#[repr(C)]
struct ScopedIndexInput {
    path: Borrowed,
    identity: Borrowed,
    domain: Borrowed,
    limit: u32,
    reserved: u32,
    value_proof: Borrowed,
    lengths: Borrowed,
    length_count: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::scoped_index"]
    fn b_scoped_index(input: ScopedIndexInput, environment: Slot,
        overlaps: unsafe extern "C" fn(std::ptr::NonNull<c_void>, std::ptr::NonNull<c_void>) -> u32) -> u32;
}

unsafe extern "C" fn clause_overlaps_cb(left: std::ptr::NonNull<c_void>, right: std::ptr::NonNull<c_void>) -> u32 {
    let left = std::mem::ManuallyDrop::new(unsafe { Clause::from_raw(left) });
    let right = std::mem::ManuallyDrop::new(unsafe { Clause::from_raw(right) });
    u32::from(left.overlaps(&right))
}

pub(super) fn scoped_index(
    path: &Clause, env: &std::collections::BTreeMap<String, Binding>, value: &Value,
    domain: &IndexDomain, limit: u32, lengths: &[LengthProofSlot<'_>],
) -> bool {
    let proof = Proof::capture(value);
    let mut environment = environment_facts(env);
    environment.extend(proof.facts(&value.ty));
    let mut environment = std::mem::ManuallyDrop::new(environment);
    let identity = value.identity();
    let input = ScopedIndexInput {
        path: path.raw(), identity: borrow(&identity), domain: borrow(domain), limit, reserved: 0,
        value_proof: borrow(&proof), lengths: lengths.as_ptr().cast(), length_count: lengths.len(),
    };
    unsafe { b_scoped_index(input, ptr::from_mut(&mut *environment).cast(), clause_overlaps_cb) != 0 }
}

#[repr(u32)]
pub(super) enum ResourceLengthMode { LowerAndProofs, Lower }

#[repr(C)]
struct ResourceLengthSource {
    proof: Borrowed,
    scalars: *const Scalar,
    scalar_stride: usize,
    width: usize,
}

impl ResourceLengthSource {
    fn value(layout: &Ty, proof: &Proof) -> Self {
        let scalars = layout.components.as_ptr().cast::<u8>().wrapping_add(offset_of!((Scalar, u32), 0)).cast();
        Self { proof: borrow(proof), scalars, scalar_stride: size_of::<(Scalar, u32)>(), width: layout.components.len() }
    }

    fn length(proof: &Proof) -> Self {
        Self { proof: borrow(proof), scalars: ptr::null(), scalar_stride: 0, width: 1 }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::resource_length_lower"]
    fn b_resource_length_lower(target: Borrowed, mode: ResourceLengthMode, initial: u32, selected: Borrowed,
        sources: *const ResourceLengthSource, source_count: usize, context: Slot,
        emit: unsafe extern "C" fn(Slot, Borrowed, usize)) -> u32;
    #[link_name = "bootstrap.prefix_facts::resource_length_upper"]
    fn b_resource_length_upper(target: Borrowed, initial: u32,
        sources: *const ResourceLengthSource, source_count: usize, context: Borrowed,
        measure: unsafe extern "C" fn(Borrowed, Borrowed, usize) -> u32) -> u32;
}

fn collect_length_sources(env: &std::collections::BTreeMap<String, Binding>) -> Vec<ResourceLengthSource> {
    let mut out = Vec::new();
    for binding in env.values() {
        match binding {
            Binding::Value(v) => out.push(ResourceLengthSource::value(&v.ty, &v.proof)),
            Binding::Owned(o) | Binding::ViewElement { element: o, .. } =>
                out.push(ResourceLengthSource::value(o.place.ty(), &o.proof)),
            Binding::OwnedValue(o) => {
                for d in o.resources() { out.push(ResourceLengthSource::length(&d.length.proof)); }
                out.push(ResourceLengthSource::value(&o.value.ty, &o.value.proof));
            }
            Binding::ApplicationData(d) => out.push(ResourceLengthSource::length(&d.length.proof)),
            Binding::DataReference(d) => out.push(ResourceLengthSource::length(&d.length.proof)),
            Binding::Data(DatasetView { length, .. }) | Binding::Tile(TileView { length, .. }) =>
                out.push(ResourceLengthSource::length(length)),
            _ => {}
        }
    }
    out
}

pub(super) fn resource_lengths_lower<'a>(
    env: &'a std::collections::BTreeMap<String, Binding>, target: &IndexDomain, mode: ResourceLengthMode,
    initial: u32, selected: Option<&'a Proof>,
) -> (u32, Vec<LengthProofSlot<'a>>) {
    unsafe extern "C" fn emit(ctx: Slot, proof: Borrowed, component: usize) {
        unsafe { frame::<Vec<LengthProofSlot<'_>>>(ctx) }.push(LengthProofSlot { proof: unsafe { &*proof.cast() }, component });
    }
    let sources = collect_length_sources(env);
    let mut proofs = Vec::new();
    let bound = unsafe {
        b_resource_length_lower(borrow(target), mode, initial, selected.map_or(ptr::null(), borrow),
            sources.as_ptr(), sources.len(), ptr::from_mut(&mut proofs).cast(), emit)
    };
    (bound, proofs)
}

pub(super) fn resource_length_upper<F: Fn(&Proof, usize) -> u32>(
    env: &std::collections::BTreeMap<String, Binding>, target: &IndexDomain, initial: u32,
    measure: F,
) -> u32 {
    unsafe extern "C" fn call<F: Fn(&Proof, usize) -> u32>(ctx: Borrowed, proof: Borrowed, component: usize) -> u32 {
        unsafe { (&*ctx.cast::<F>())(&*proof.cast(), component) }
    }
    let sources = collect_length_sources(env);
    unsafe {
        b_resource_length_upper(borrow(target), initial, sources.as_ptr(), sources.len(), borrow(&measure), call::<F>)
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.predicate_cases::proof_length_relation"]
    fn b_length_relation(
        index_origins: IdentityRecords, index_domains: Borrowed,
        length_origins: IdentityRecords, length_domains: Borrowed, strict: u32,
    ) -> u32;
    #[link_name = "bootstrap.predicate_cases::index_domains_below"]
    fn b_below(domains: Borrowed, output: Slot, strict: u32);
}

pub(super) fn length_relation(
    (origins, index): (&[ValueIdentity], &Domains),
    (length_origins, length): (&[ValueIdentity], &Domains),
    strict: bool,
) -> bool {
    unsafe {
        b_length_relation(
            IdentityRecords::borrow(origins), borrow(index),
            IdentityRecords::borrow(length_origins), borrow(length), u32::from(strict),
        ) != 0
    }
}

pub(super) fn below(domains: &Domains, strict: bool) -> Domains {
    let mut output = Domains::new();
    unsafe { b_below(borrow(domains), ptr::from_mut(&mut output).cast(), u32::from(strict)) };
    output
}

