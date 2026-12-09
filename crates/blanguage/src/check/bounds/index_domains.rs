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
struct ScopedIndexInput {
    path: Borrowed,
    identity: Borrowed,
    domain: Borrowed,
    limit: u32,
    lengths: usize,
}

#[repr(C)]
struct ScopedIndexCases {
    no: Borrowed,
    yes: Borrowed,
}

#[repr(C)]
struct ScopedIndexOrigins {
    identities: Borrowed,
    count: usize,
}

#[repr(C)]
struct ScopedIndexHost {
    condition: unsafe extern "C" fn(Borrowed, usize) -> ScopedIndexCases,
    length: unsafe extern "C" fn(Borrowed, usize, Slot) -> ScopedIndexOrigins,
    overlaps: unsafe extern "C" fn(std::ptr::NonNull<c_void>, std::ptr::NonNull<c_void>) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::scoped_index"]
    fn b_scoped_index(input: ScopedIndexInput, environment: Slot, context: Borrowed, host: ScopedIndexHost) -> u32;
}

struct ScopedIndex<'a> {
    value: &'a Proof,
    lengths: &'a [(&'a Proof, usize)],
}

impl ScopedIndex<'_> {
    unsafe extern "C" fn condition(context: Borrowed, part: usize) -> ScopedIndexCases {
        let query = unsafe { &*context.cast::<Self>() };
        let (proof, component) = if part == 0 { (query.value, 0) } else { query.lengths[part - 1] };
        proof.component_condition(component).map_or(
            ScopedIndexCases { no: ptr::null(), yes: ptr::null() },
            |when| ScopedIndexCases { no: when.cases[0].raw(), yes: when.cases[1].raw() },
        )
    }

    unsafe extern "C" fn length(context: Borrowed, part: usize, output: Slot) -> ScopedIndexOrigins {
        let query = unsafe { &*context.cast::<Self>() };
        let (proof, component) = query.lengths[part];
        proof_facts::append_component(unsafe { &mut *output.cast::<Facts>() }, proof, component, Scalar::U32);
        let identities = proof.origins.get(component).map(OriginList::as_slice).unwrap_or_default();
        ScopedIndexOrigins { identities: identities.as_ptr().cast(), count: identities.len() }
    }

    unsafe extern "C" fn overlaps(left: std::ptr::NonNull<c_void>, right: std::ptr::NonNull<c_void>) -> u32 {
        // The native query owns the roots through the overlap check.
        let left = std::mem::ManuallyDrop::new(unsafe { Clause::from_raw(left) });
        let right = std::mem::ManuallyDrop::new(unsafe { Clause::from_raw(right) });
        u32::from(left.overlaps(&right))
    }
}

pub(super) fn scoped_index(
    path: &Clause, env: &std::collections::BTreeMap<String, Binding>, value: &Value,
    domain: &IndexDomain, limit: u32, lengths: &[(&Proof, usize)],
) -> bool {
    let proof = Proof::capture(value);
    let mut environment = environment_facts(env);
    environment.extend(proof.facts(&value.ty));
    let mut environment = std::mem::ManuallyDrop::new(environment);
    let identity = value.identity();
    let query = ScopedIndex { value: &proof, lengths };
    let input = ScopedIndexInput {
        path: path.raw(), identity: borrow(&identity), domain: borrow(domain), limit, lengths: lengths.len(),
    };
    let host = ScopedIndexHost {
        condition: ScopedIndex::condition, length: ScopedIndex::length, overlaps: ScopedIndex::overlaps,
    };
    unsafe { b_scoped_index(input, ptr::from_mut(&mut *environment).cast(), borrow(&query), host) != 0 }
}

#[repr(u32)]
pub(super) enum ResourceLengthMode { LowerAndProofs, Lower, Upper }

#[repr(C)]
#[derive(Default)]
struct ResourceLengthSource {
    proof: Borrowed,
    layout: Borrowed,
    width: usize,
}

impl ResourceLengthSource {
    fn value(layout: &Ty, proof: &Proof) -> Self {
        Self { proof: borrow(proof), layout: borrow(layout), width: layout.components.len() }
    }

    fn length(proof: &Proof) -> Self {
        Self { proof: borrow(proof), layout: ptr::null(), width: 1 }
    }
}

#[repr(C)]
struct ResourceLengthField {
    scalar: u32,
    domains: Borrowed,
}

#[repr(C)]
struct ResourceLengthHost {
    next: unsafe extern "C" fn(Slot) -> ResourceLengthSource,
    field: unsafe extern "C" fn(ResourceLengthSource, usize) -> ResourceLengthField,
    measure: unsafe extern "C" fn(Borrowed, Borrowed, usize) -> u32,
    emit: unsafe extern "C" fn(Slot, Borrowed, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::resource_length_query"]
    fn b_resource_lengths(target: Borrowed, mode: ResourceLengthMode, initial: u32,
        selected: Borrowed, context: Slot, host: ResourceLengthHost) -> u32;
}

fn length_sources(binding: &Binding) -> impl Iterator<Item = ResourceLengthSource> + '_ {
    let mut resources = Vec::new();
    let (value, direct) = match binding {
        Binding::Value(value) => (Some((&value.ty, &value.proof)), None),
        Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } =>
            (Some((owner.place.ty(), &owner.proof)), None),
        Binding::OwnedValue(owner) => {
            resources = owner.resources();
            (Some((&owner.value.ty, &owner.value.proof)), None)
        }
        Binding::ApplicationData(data) => (None, Some(&data.length.proof)),
        Binding::DataReference(data) => (None, Some(&data.length.proof)),
        Binding::Data(DatasetView { length, .. }) | Binding::Tile(TileView { length, .. }) =>
            (None, Some(length)),
        _ => (None, None),
    };
    resources.into_iter().map(|data| ResourceLengthSource::length(&data.length.proof))
        .chain(direct.map(ResourceLengthSource::length))
        .chain(value.map(|(layout, proof)| ResourceLengthSource::value(layout, proof)))
}

struct ResourceLengthQuery<'a, I, F> {
    sources: I,
    proofs: Vec<(&'a Proof, usize)>,
    measure: F,
}

impl<I: Iterator<Item = ResourceLengthSource>, F: Fn(&Proof, usize) -> u32> ResourceLengthQuery<'_, I, F> {
    unsafe extern "C" fn next(context: Slot) -> ResourceLengthSource {
        unsafe { frame::<Self>(context) }.sources.next().unwrap_or_default()
    }

    unsafe extern "C" fn field(source: ResourceLengthSource, component: usize) -> ResourceLengthField {
        let proof = unsafe { &*source.proof.cast::<Proof>() };
        let scalar = unsafe { source.layout.cast::<Ty>().as_ref() }
            .map_or(Scalar::U32, |layout| layout.components[component].0);
        ResourceLengthField { scalar: u32::from(scalar as u8),
            domains: proof.domains.get(component).map_or(ptr::null(), borrow) }
    }

    unsafe extern "C" fn measure(context: Borrowed, proof: Borrowed, component: usize) -> u32 {
        let query = unsafe { &*context.cast::<Self>() };
        (query.measure)(unsafe { &*proof.cast::<Proof>() }, component)
    }

    unsafe extern "C" fn emit(context: Slot, proof: Borrowed, component: usize) {
        let query = unsafe { frame::<Self>(context) };
        // Sources and the optional selected snapshot live for the returned proof borrows.
        query.proofs.push((unsafe { &*proof.cast::<Proof>() }, component));
    }

    fn run(&mut self, target: &IndexDomain, mode: ResourceLengthMode, initial: u32, selected: Option<&Proof>) -> u32 {
        let host = ResourceLengthHost {
            next: Self::next, field: Self::field, measure: Self::measure, emit: Self::emit,
        };
        unsafe { b_resource_lengths(borrow(target), mode, initial, selected.map_or(ptr::null(), borrow),
            ptr::from_mut(self).cast(), host) }
    }
}

pub(super) fn resource_lengths<'a>(
    env: &'a std::collections::BTreeMap<String, Binding>, target: &IndexDomain, mode: ResourceLengthMode,
    initial: u32, selected: Option<&'a Proof>, measure: impl Fn(&Proof, usize) -> u32,
) -> (u32, Vec<(&'a Proof, usize)>) {
    let mut query = ResourceLengthQuery { sources: env.values().flat_map(length_sources), proofs: Vec::new(), measure };
    let bound = query.run(target, mode, initial, selected);
    (bound, query.proofs)
}

unsafe extern "C" {
    #[link_name = "bootstrap.predicate_cases::proof_length_relation"]
    fn b_length_relation(
        index_origins: IdentityRecords, index_domains: Borrowed,
        length_origins: IdentityRecords, length_domains: Borrowed, strict: u32,
    ) -> u32;
    #[link_name = "bootstrap.predicate_cases::index_domains_below"]
    fn b_below(domains: Borrowed, output: Slot, strict: u32);
    #[link_name = "bootstrap.predicate_cases::arithmetic_index_domains"]
    fn b_arithmetic(
        left: ArithmeticSide, right: ArithmeticSide, output: Slot, operation: u32,
    );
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

#[repr(C)]
struct ArithmeticSide {
    domains: Borrowed,
    identity: Borrowed,
    origins: IdentityRecords,
    component: range_sets::ProofComponentInput,
    scalar: u32,
    nonzero: u32,
}

pub(super) fn arithmetic(op: &str, a: &Value, b: &Value, component: usize) -> Domains {
    let ai = component % a.regs.len();
    let bi = component % b.regs.len();
    let left_id = a.component_identity(ai);
    let right_id = b.component_identity(bi);
    let left_reg = [ValueIdentity::Register(a.regs[ai])];
    let right_reg = [ValueIdentity::Register(b.regs[bi])];
    let side = |value: &Value, index: usize, id: &ValueIdentity, fallback: &[ValueIdentity; 1]| {
        let origins = value.proof.origins.get(index).filter(|o| !o.is_empty())
            .map_or(&fallback[..], OriginList::as_slice);
        ArithmeticSide {
            domains: value.proof.domains.get(index).map_or(ptr::null(), borrow),
            identity: borrow(id),
            origins: IdentityRecords::borrow(origins),
            component: range_sets::ProofComponentInput::value(value, index),
            scalar: value.ty.components[index].0 as u32,
            nonzero: u32::from(value.proof.nonzero.get(index) == Some(&true)),
        }
    };
    let mut output = Domains::new();
    let operation = match op {
        "+" => 0, "-" => 1, "*" => 2, "/" => 3, "%" => 4, "&" => 5, "|" => 6,
        "^" => 7, "<<" => 8, ">>" => 9, "min" => 10, "max" => 11, _ => 12,
    };
    unsafe {
        b_arithmetic(side(a, ai, &left_id, &left_reg), side(b, bi, &right_id, &right_reg),
            ptr::from_mut(&mut output).cast(), operation);
    }
    output
}
