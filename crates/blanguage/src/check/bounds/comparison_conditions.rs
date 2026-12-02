//! Type and borrow adapters for B scalar comparison conditions.
use super::*;
use std::{ffi::c_void, ptr};

pub(super) type Bounds = crate::ir::scalar_ranges::BitRange;

#[repr(C)]
#[derive(Clone, Copy)]
struct Source {
    identity: *const ValueIdentity,
    domains: *const Domains,
}

fn source(identity: &ValueIdentity, domains: Option<&Domains>) -> Source {
    Source { identity, domains: domains.map_or(ptr::null(), ptr::from_ref) }
}

#[repr(C)]
struct Ranges {
    source: Source,
    intervals: *const Bounds,
    count: usize,
}

fn ranges(source: Source, intervals: &[Bounds]) -> Ranges {
    Ranges { source, intervals: intervals.as_ptr(), count: intervals.len() }
}

#[repr(C)]
struct Operands {
    left: Ranges,
    right: Ranges,
    scalar: *const Scalar,
    same: u32,
}

#[repr(C)]
struct Cases {
    no: *const c_void,
    yes: *const c_void,
}

fn cases(value: &Condition) -> Cases {
    Cases { no: value.cases[0].raw(), yes: value.cases[1].raw() }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::comparison_constraint"]
    fn constraint(
        facts: &mut Facts, left: Source, right: Source, strict: u32, scalar: &Scalar,
        left_bounds: Bounds, right_bounds: Bounds,
    );
    #[link_name = "bootstrap.condition_graph::comparison_call_below"]
    fn call_constraint(input: Operands, strict: u32) -> Clause;
    #[link_name = "bootstrap.condition_graph::comparison_integer"]
    fn integer(input: Operands, operation: u32, left_nonzero: u32, right_nonzero: u32) -> Condition;
    #[link_name = "bootstrap.condition_graph::comparison_float"]
    fn float(
        scalar: &Scalar, left: Source, right: Source, left_operand: &Operand,
        right_operand: &Operand, operation: u32,
    ) -> Condition;
    #[link_name = "bootstrap.condition_graph::comparison_boolean"]
    fn boolean(left: Cases, right: Cases, operation: u32) -> Condition;
}

pub(super) fn constrain_parts(
    facts: &mut Facts, ids: [ValueIdentity; 2], bounds: [Bounds; 2], domains: &Domains,
    strict: bool, scalar: Scalar,
) {
    let left = source(&ids[0], None);
    let right = source(&ids[1], Some(domains));
    unsafe { constraint(facts, left, right, u32::from(strict), &scalar, bounds[0], bounds[1]) }
}

pub(super) fn call_below(
    ids: [ValueIdentity; 2], [left, right]: [CallInput<'_>; 2], strict: bool, scalar: Scalar,
) -> Clause {
    let left_domains = left.proof().and_then(|proof| proof.domains.first());
    let right_domains = right.proof().and_then(|proof| proof.domains.first());
    let input = Operands {
        left: ranges(source(&ids[0], left_domains), left.intervals()),
        right: ranges(source(&ids[1], right_domains), right.intervals()),
        scalar: &scalar,
        same: u32::from(left.origins().iter().any(|id| right.origins().contains(id))),
    };
    unsafe { call_constraint(input, u32::from(strict)) }
}

pub(super) fn compare(op: Comparison, a: &Value, b: &Value) -> Condition {
    if a.ty.components.len() != 1 || b.ty != a.ty {
        return Condition::default();
    }
    let scalar = a.ty.components[0].0;
    if a.ty == Ty::scalar(Scalar::Bool) {
        let left = Condition::of(a);
        let right = Condition::of(b);
        return unsafe { boolean(cases(&left), cases(&right), op as u32) };
    }
    let ids = [a.identity(), b.identity()];
    let left = source(&ids[0], a.proof.domains.first());
    let right = source(&ids[1], b.proof.domains.first());
    if scalar.is_float() {
        let left_operand = Operand::of(a, 0);
        let right_operand = Operand::of(b, 0);
        return unsafe { float(&scalar, left, right, &left_operand, &right_operand, op as u32) };
    }
    if !scalar.is_integer() {
        return Condition::default();
    }
    let left_ranges = a.component_ranges(0);
    let right_ranges = b.component_ranges(0);
    let input = Operands {
        left: ranges(left, &left_ranges.0),
        right: ranges(right, &right_ranges.0),
        scalar: &scalar,
        same: u32::from(a.same_component(0, b, 0)),
    };
    unsafe { integer(input, op as u32, u32::from(a.is_nonzero()), u32::from(b.is_nonzero())) }
}

