//! B reads the original fact trees and owns the coefficient memo for each integer query.
//! This module borrows typed inputs and returns final facts through their native store.
use super::facts;
use super::*;
use std::{ffi::c_void, ptr};
type Slot = *mut c_void;
#[derive(Clone, Copy)]
#[repr(C)]
struct Wide {
    low: u64,
    high: u64,
}
impl From<Wide> for i128 {
    fn from(v: Wide) -> Self {
        (u128::from(v.low) | (u128::from(v.high) << 64)) as i128
    }
}
#[repr(C)]
struct Range {
    present: u32,
    lower: Wide,
    upper: Wide,
}
#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct RelationBoundStore<'a> {
    limits: &'a Facts,
    roots: &'a EqualityRoots,
}

impl<'a> From<&'a IntegerQuery<'_>> for RelationBoundStore<'a> {
    fn from(query: &'a IntegerQuery<'_>) -> Self {
        Self { limits: &query.limits, roots: query.roots }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.numeric_bounds::numeric_bounds"]
    pub(super) fn fold_bounds(facts: &Facts, roots: &EqualityRoots, limits: &mut Facts);
    #[link_name = "bootstrap.condition_relation_expression::relation_value_bounds"]
    fn b_value_bounds(store: RelationBoundStore<'_>, id: &ValueIdentity, scalar: &Scalar) -> Range;
}

pub(super) fn bounds(query: &IntegerQuery<'_>, id: ValueIdentity, scalar: Scalar) -> (i128, i128) {
    let range = unsafe { b_value_bounds(query.into(), &id, &scalar) };
    (range.lower.into(), range.upper.into())
}

#[derive(Default)]
#[repr(C)]
struct RelationMemoTree {
    records: Slot,
    root: usize,
    count: usize,
    capacity: usize,
}

#[derive(Default)]
pub(super) struct RelationMemo(RelationMemoTree);

impl Drop for RelationMemo {
    fn drop(&mut self) {
        unsafe { facts::clear_tree(ptr::from_mut(&mut self.0).cast()) };
    }
}

#[repr(C)]
struct RelationOperandInput<'a> {
    facts: &'a Facts,
    bounds: RelationBoundStore<'a>,
    memo: Slot,
}

impl<'a> RelationOperandInput<'a> {
    fn new(query: &'a mut IntegerQuery<'_>) -> Self {
        Self {
            facts: query.facts,
            bounds: RelationBoundStore { limits: &query.limits, roots: query.roots },
            memo: ptr::from_mut(&mut query.memo.0).cast(),
        }
    }
}

#[repr(u32)]
enum RelationSelectorKind { Absent, Constant, Affine, Prefix }

#[repr(u32)]
enum RelationEquality { Unknown, Unequal, Equal }

#[repr(C)]
struct RelationSelector {
    kind: RelationSelectorKind,
    constant: u32,
    source: ValueIdentity,
    scale: Wide,
    offset: Wide,
}

impl RelationSelector {
    fn decoded(self) -> Option<Selector> {
        match self.kind {
            RelationSelectorKind::Constant => Some(Selector::Direct(Operand::Constant(Scalar::U32, u64::from(self.constant)))),
            RelationSelectorKind::Affine => Some(Selector::Affine {
                base: self.source, scale: self.scale.into(), offset: self.offset.into(),
            }),
            RelationSelectorKind::Prefix => Some(Selector::Prefix(Operand::Value(self.source))),
            RelationSelectorKind::Absent => None,
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_relation_expression::relation_selector"]
    fn b_selector(
        input: RelationOperandInput<'_>, operand: fact_fields::OperandView,
        identity: &ValueIdentity, normalize: bool,
    ) -> RelationSelector;
    #[link_name = "bootstrap.condition_relation_expression::relation_selector_prefix"]
    fn b_selector_prefix(input: RelationOperandInput<'_>, index: &Selector) -> RelationSelector;
    #[link_name = "bootstrap.condition_relation_expression::relation_selector_equality"]
    fn b_selector_equality(input: RelationOperandInput<'_>, left: &Selector, right: &Selector) -> RelationEquality;
}

pub(super) fn selector(
    query: &mut IntegerQuery<'_>, operand: Operand, identity: &ValueIdentity, normalize: bool,
) -> Option<Selector> {
    unsafe { b_selector(RelationOperandInput::new(query), fact_fields::operand(&operand), identity, normalize) }.decoded()
}

pub(super) fn selector_prefix(query: &mut IntegerQuery<'_>, index: &Selector) -> Option<Selector> {
    unsafe { b_selector_prefix(RelationOperandInput::new(query), index) }.decoded()
}

pub(super) fn selector_equality(query: &mut IntegerQuery<'_>, left: &Selector, right: &Selector) -> Option<bool> {
    match unsafe { b_selector_equality(RelationOperandInput::new(query), left, right) } {
        RelationEquality::Unequal => Some(false),
        RelationEquality::Equal => Some(true),
        RelationEquality::Unknown => None,
    }
}

#[repr(C)]
struct RelationSourceQuery<'a> {
    facts: &'a Facts,
    bounds: RelationBoundStore<'a>,
    scalar: &'a Scalar,
}

#[repr(C)]
pub(super) struct SourcePlan {
    state: u32,
    source: ValueIdentity,
    order: TraversalStack,
}

impl SourcePlan {
    pub(super) fn proves_below(&self) -> bool { self.state == 2 }
    pub(super) fn source(&self) -> Option<ValueIdentity> {
        (self.state == 1).then_some(self.source)
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_relation_source::relation_source_plan"]
    fn b_source_plan(query: RelationSourceQuery<'_>, left: &ValueIdentity, right: &ValueIdentity) -> SourcePlan;
    #[link_name = "bootstrap.condition_relation_source::relation_source_below"]
    fn b_source_below(
        query: RelationSourceQuery<'_>, left: &ValueIdentity, right: &ValueIdentity,
        plan: &SourcePlan, intervals: crate::ir::scalar_ranges::RangeInput,
    ) -> u32;
}

pub(super) fn source_plan(
    query: &IntegerQuery<'_>, left: ValueIdentity, right: ValueIdentity, scalar: Scalar,
) -> SourcePlan {
    let input = RelationSourceQuery { facts: query.facts, bounds: query.into(), scalar: &scalar };
    unsafe { b_source_plan(input, &left, &right) }
}

pub(super) fn below_in(
    query: &IntegerQuery<'_>, left: ValueIdentity, right: ValueIdentity, scalar: Scalar,
    ranges: &[BitRange], plan: &SourcePlan,
) -> bool {
    let input = RelationSourceQuery { facts: query.facts, bounds: query.into(), scalar: &scalar };
    let intervals = crate::ir::scalar_ranges::RangeInput::records(ranges, crate::compiled_facts::ranges::read_record);
    unsafe { b_source_below(input, &left, &right, plan, intervals) != 0 }
}
