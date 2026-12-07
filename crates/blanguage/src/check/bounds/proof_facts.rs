//! B projects facts directly from original proof/value fields into the result.
use super::*;
use std::{ffi::c_void,ptr::{self,NonNull}};
#[repr(u32)]
enum ProjectionMode { Proof, Value, Identity }

#[repr(C)]
struct FactSource {
    value: proof_capture::Source,
    first: usize,
    count: usize,
    primary: *const ValueIdentity,
    mode: ProjectionMode,
    numeric_only: u32,
}

enum Source<'a> {
    Proof(&'a Proof, &'a Ty),
    Value(&'a Value, bool),
    Identity(&'a Proof, Scalar, ValueIdentity),
    Component(&'a Proof, usize, Scalar),
}

impl Source<'_> {
    fn describe(&self) -> FactSource {
        match self {
            Self::Proof(proof, ty) => FactSource {
                value: proof_capture::Source::proof(proof, ty),
                first: 0, count: ty.components.len(), primary: ptr::null(),
                mode: ProjectionMode::Proof, numeric_only: 0,
            },
            Self::Value(value, numeric_only) => FactSource {
                value: proof_capture::Source::borrow(value),
                first: 0, count: value.regs.len(), primary: ptr::null(),
                mode: ProjectionMode::Value, numeric_only: u32::from(*numeric_only),
            },
            Self::Identity(proof, scalar, primary) => FactSource {
                value: proof_capture::Source::scalar(proof, scalar),
                first: 0, count: 1, primary,
                mode: ProjectionMode::Identity, numeric_only: 0,
            },
            Self::Component(proof, component, scalar) => FactSource {
                value: proof_capture::Source::scalar(proof, scalar),
                first: *component, count: 1, primary: ptr::null(),
                mode: ProjectionMode::Proof, numeric_only: 0,
            },
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_sources::project_fact_source"]
    fn project_source(facts: &mut Facts, source: FactSource);
}

fn append_source(facts: &mut Facts, source: Source<'_>) {
    unsafe { project_source(facts, source.describe()) }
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
    for source in sources {
        append_source(&mut facts, source);
    }
    facts
}

pub(super) fn collect(proof: &Proof, ty: &Ty) -> Facts {
    let mut facts = Facts::new();
    append_source(&mut facts, Source::Proof(proof, ty));
    facts
}

pub(super) fn append_value(facts: &mut Facts, value: &Value, numeric_only: bool) {
    append_source(facts, Source::Value(value, numeric_only));
}

pub(super) fn value(value: &Value) -> Facts {
    let mut facts = Facts::new();
    append_value(&mut facts, value, false);
    facts
}

pub(super) fn append_identity(facts: &mut Facts, proof: &Proof, scalar: Scalar, identity: ValueIdentity) {
    append_source(facts, Source::Identity(proof, scalar, identity));
}

pub(super) fn append_component(facts: &mut Facts, proof: &Proof, component: usize, scalar: Scalar) {
    append_source(facts, Source::Component(proof, component, scalar));
}

#[repr(C)]
struct OutputAliasInput<'a> {
    registers: *const Reg,
    width: usize,
    scalar_types: *const Scalar,
    proof: &'a Proof,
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
        proof,
        bindings,
    };
    unsafe { Clause::from_raw(project_output(input)) }
}
