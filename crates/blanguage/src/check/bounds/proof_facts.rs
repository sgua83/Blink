//! B projects facts directly from original proof/value fields into the result.
use super::*;
use std::{ffi::c_void,ptr::{self,NonNull}};
type Slot=*mut c_void;
type Borrowed=*const c_void;
#[repr(C)]
struct Span {
    data: Borrowed,
    count: usize,
}

impl Span {
    fn borrow<T>(values: &[T]) -> Self {
        Self { data: values.as_ptr().cast(), count: values.len() }
    }
}

#[repr(C)]
struct Cases {
    no: Borrowed,
    yes: Borrowed,
}

#[repr(u32)]
enum ProjectionMode { Proof, Value, Identity }

#[repr(C)]
struct Input {
    scalar: *const Scalar,
    primary: *const ValueIdentity,
    origins: Span,
    ranges: Span,
    domains: *const Domains,
    bindings: *const OutputBindings,
    cases: Cases,
    bits: Bits,
    mode: ProjectionMode,
    nonzero: u32,
    constant: u32,
    numeric_only: u32,
}
enum Source<'a> {
    Proof(&'a Proof, &'a Ty),
    Value(&'a Value, bool),
    Identity(&'a Proof, Scalar, ValueIdentity),
    Component(&'a Proof, usize, Scalar),
}

impl Source<'_> {
    fn width(&self) -> usize {
        match self {
            Self::Proof(_, ty) => ty.components.len(),
            Self::Value(value, _) => value.regs.len(),
            Self::Identity(..) | Self::Component(..) => 1,
        }
    }
}

#[repr(C)]
struct FactProjectionSource {
    next: unsafe extern "C" fn(Slot) -> usize,
    component: unsafe extern "C" fn(Slot, usize) -> Input,
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_sources::project_fact_sources"]
    fn project_sources(context: Slot, facts: &mut Facts, source: FactProjectionSource);
}

struct Batch<'a, I> {
    sources: I,
    current: Option<Source<'a>>,
    condition: Option<Condition>,
    primary: Option<ValueIdentity>,
    scalar: Scalar,
}

impl<'a, I: Iterator<Item = Source<'a>>> Batch<'a, I> {
    unsafe extern "C" fn next(context: Slot) -> usize {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.condition = None;
        state.current = state.sources.find(|source| source.width() != 0);
        state.current.as_ref().map_or(0, Source::width)
    }

    unsafe extern "C" fn component(context: Slot, index: usize) -> Input {
        let state = unsafe { &mut *context.cast::<Self>() };
        let (proof, value, component, scalar, primary, mode, numeric_only) = match *state.current.as_ref().unwrap() {
            Source::Proof(proof, ty) => (proof, None, index, ty.components[index].0, None, ProjectionMode::Proof, false),
            Source::Value(value, numeric_only) => (
                &value.proof, Some(value), index, value.ty.components[index].0,
                Some(ValueIdentity::Register(value.regs[index])), ProjectionMode::Value, numeric_only,
            ),
            Source::Identity(proof, scalar, primary) => (proof, None, 0, scalar, Some(primary), ProjectionMode::Identity, false),
            Source::Component(proof, component, scalar) => (proof, None, component, scalar, None, ProjectionMode::Proof, false),
        };
        state.primary = primary;
        state.scalar = scalar;
        let boolean = scalar == Scalar::Bool && !numeric_only;
        state.condition = value.filter(|_| boolean).map(|value| Condition::component(value, component));
        let condition = boolean.then(|| state.condition.as_ref().or_else(|| proof.component_condition(component))).flatten();
        let cases = condition.map_or(Cases { no: ptr::null(), yes: ptr::null() }, |condition| Cases {
            no: condition.cases[0].raw(),
            yes: condition.cases[1].raw(),
        });
        let origins = proof.origins.get(component).map_or(&[][..], |row| row.as_slice());
        let constant = value.and_then(|value| value.constant.as_ref()).map(|bits| bits[component]);
        Input {
            scalar: &state.scalar,
            primary: state.primary.as_ref().map_or(ptr::null(), ptr::from_ref),
            origins: Span::borrow(origins),
            ranges: Span::borrow(proof.interval_source(component)),
            domains: proof.domains.get(component).map_or(ptr::null(), ptr::from_ref),
            bindings: ptr::null(),
            cases,
            bits: constant.unwrap_or(0),
            mode,
            nonzero: u32::from(proof.nonzero.get(component) == Some(&true)),
            constant: u32::from(constant.is_some()),
            numeric_only: u32::from(numeric_only),
        }
    }

    fn run(&mut self, facts: &mut Facts) {
        let source = FactProjectionSource { next: Self::next, component: Self::component };
        unsafe { project_sources(ptr::from_mut(self).cast(), facts, source); }
    }
}

fn append_sources<'a, I: Iterator<Item = Source<'a>>>(facts: &mut Facts, sources: I) {
    let mut batch = Batch {
        sources, current: None, condition: None, primary: None, scalar: Scalar::U32,
    };
    batch.run(facts);
}

pub(super) fn environment(environment: &std::collections::BTreeMap<String, Binding>) -> Facts {
    let sources = environment.values().filter_map(|binding| Some(match binding {
        Binding::ApplicationData(data) => Source::Proof(&data.length.proof, &data.length.ty),
        Binding::Value(value) => Source::Value(value, false),
        Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => Source::Proof(&owner.proof, owner.place.ty()),
        Binding::OwnedValue(owner) => Source::Proof(&owner.value.proof, &owner.value.ty),
        Binding::Data(view) => Source::Identity(&view.length, Scalar::U32, ValueIdentity::DataLength(view.binding)),
        Binding::Tile(view) => Source::Identity(&view.length, Scalar::U32, ValueIdentity::TileLength),
        _ => return None,
    }));
    let mut facts = Facts::new();
    append_sources(&mut facts, sources);
    facts
}

pub(super) fn collect(proof: &Proof, ty: &Ty) -> Facts {
    let mut facts = Facts::new();
    append_sources(&mut facts, std::iter::once(Source::Proof(proof, ty)));
    facts
}

pub(super) fn append_value(facts: &mut Facts, value: &Value, numeric_only: bool) {
    append_sources(facts, std::iter::once(Source::Value(value, numeric_only)));
}

pub(super) fn value(value: &Value) -> Facts {
    let mut facts = Facts::new();
    append_value(&mut facts, value, false);
    facts
}

pub(super) fn append_identity(facts: &mut Facts, proof: &Proof, scalar: Scalar, identity: ValueIdentity) {
    append_sources(facts, std::iter::once(Source::Identity(proof, scalar, identity)));
}

pub(super) fn append_component(facts: &mut Facts, proof: &Proof, component: usize, scalar: Scalar) {
    append_sources(facts, std::iter::once(Source::Component(proof, component, scalar)));
}

#[repr(C)]
struct OutputAliasInput<'a> {
    registers: *const Reg,
    width: usize,
    scalar_types: *const Scalar,
    origins: &'a OriginRows,
    ranges: *const ScalarRanges,
    range_count: usize,
    nonzero: *const bool,
    nonzero_count: usize,
    domains: *const Domains,
    domain_count: usize,
    conditions: &'a ConditionSlots,
    bindings: &'a OutputBindings,
}

unsafe extern "C" {
    #[link_name = "bootstrap.output_proof_aliases::output_aliases"]
    fn project_output(input: OutputAliasInput<'_>) -> NonNull<c_void>;
}

pub(super) fn output_aliases(proof: &Proof, registers: &[Reg], types: &[Scalar], bindings: &OutputBindings) -> Clause {
    let input = OutputAliasInput {
        registers: registers.as_ptr(),
        width: registers.len(),
        scalar_types: types.as_ptr(),
        origins: &proof.origins,
        ranges: proof.ranges.as_ptr(),
        range_count: proof.ranges.len(),
        nonzero: proof.nonzero.as_ptr(),
        nonzero_count: proof.nonzero.len(),
        domains: proof.domains.as_ptr(),
        domain_count: proof.domains.len(),
        conditions: &proof.conditions,
        bindings,
    };
    unsafe { Clause::from_raw(project_output(input)) }
}
