//! B reads the original fact trees and owns the coefficient memo for each integer query.
//! This module borrows typed inputs and returns final facts through their native store.
use super::facts;
use super::*;
use std::{cell::UnsafeCell, ffi::c_void, mem::MaybeUninit, ptr};
type Slot = *mut c_void;
type Borrowed = *const c_void;
fn borrow<T>(v: &T) -> Borrowed {
    ptr::from_ref(v).cast()
}
unsafe fn frame<'a, T>(s: Slot) -> &'a mut T {
    unsafe { &mut *s.cast() }
}
#[derive(Clone, Copy)]
#[repr(C)]
struct Wide {
    low: u64,
    high: u64,
}
impl From<i128> for Wide {
    fn from(v: i128) -> Self {
        let v = v as u128;
        Self {
            low: v as u64,
            high: (v >> 64) as u64,
        }
    }
}
impl From<Wide> for i128 {
    fn from(v: Wide) -> Self {
        (u128::from(v.low) | (u128::from(v.high) << 64)) as i128
    }
}
#[repr(C)]
struct Affine {
    present: u32,
    source: Borrowed,
    scale: Wide,
    offset: Wide,
}
impl From<&IntegerAffine> for Affine {
    fn from(v: &IntegerAffine) -> Self {
        Self {
            present: 1,
            source: v.source.as_ref().map(borrow).unwrap_or(ptr::null()),
            scale: v.scale.into(),
            offset: v.offset.into(),
        }
    }
}
impl Affine {
    fn absent() -> Self {
        Self {
            present: 0,
            source: ptr::null(),
            scale: 0.into(),
            offset: 0.into(),
        }
    }
}
unsafe fn owned(v: Affine) -> IntegerAffine {
    IntegerAffine {
        source: if v.source.is_null() {
            None
        } else {
            Some(unsafe { *v.source.cast::<ValueIdentity>() })
        },
        scale: v.scale.into(),
        offset: v.offset.into(),
    }
}
#[repr(C)]
struct Range {
    present: u32,
    lower: Wide,
    upper: Wide,
}
impl From<(i128, i128)> for Range {
    fn from((a, b): (i128, i128)) -> Self {
        Self {
            present: 1,
            lower: a.into(),
            upper: b.into(),
        }
    }
}
fn range(value: Option<(i128, i128)>) -> Range {
    value.map(Range::from).unwrap_or(Range {
        present: 0,
        lower: 0.into(),
        upper: 0.into(),
    })
}
fn decoded(v: Range) -> Option<(i128, i128)> {
    (v.present != 0).then(|| (v.lower.into(), v.upper.into()))
}
#[derive(Clone, Copy)]
#[repr(C)]
struct RelationBoundStore<'a> {
    limits: &'a Facts,
    roots: &'a EqualityRoots,
}

impl<'a> From<&IntegerQuery<'a>> for RelationBoundStore<'a> {
    fn from(query: &IntegerQuery<'a>) -> Self {
        Self { limits: query.storage.bounds.facts(), roots: query.roots }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::relation_value_bounds"]
    fn b_value_bounds(store: RelationBoundStore<'_>, id: &ValueIdentity, scalar: &Scalar) -> Range;
    #[link_name = "bootstrap.condition_graph::relation_interval"]
    fn b_interval(store: RelationBoundStore<'_>, value: Affine, scalar: &Scalar) -> Range;
}

pub(super) fn bounds(query: &IntegerQuery<'_>, id: ValueIdentity, scalar: Scalar) -> (i128, i128) {
    let range = unsafe { b_value_bounds(query.into(), &id, &scalar) };
    (range.lower.into(), range.upper.into())
}

pub(super) fn interval(
    query: &IntegerQuery<'_>,
    value: IntegerAffine,
    scalar: Scalar,
) -> Option<(i128, i128)> {
    decoded(unsafe { b_interval(query.into(), Affine::from(&value), &scalar) })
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
pub(super) struct RelationMemo(UnsafeCell<RelationMemoTree>);

impl Drop for RelationMemo {
    fn drop(&mut self) {
        unsafe { facts::clear_tree(ptr::from_mut(self.0.get_mut()).cast()) };
    }
}

#[repr(C)]
struct RelationOperandInput<'a> {
    facts: &'a Facts,
    bounds: RelationBoundStore<'a>,
    memo: Slot,
    source_scratch: *mut ValueIdentity,
}

struct OperandFrame<'a> {
    query: *mut IntegerQuery<'a>,
    scalar: Scalar,
    result: *mut IntegerAffine,
}
unsafe extern "C" fn operand_expression(s: Slot, definition: Borrowed) -> Affine {
    let c = unsafe { frame::<OperandFrame<'_>>(s) };
    let expression = unsafe { *definition.cast::<IntegerExpression>() };
    match unsafe { &mut *c.query }.expression(expression, c.scalar) {
        Some(value) => {
            unsafe { c.result.write(value) };
            Affine::from(unsafe { &*c.result })
        }
        None => Affine::absent(),
    }
}
unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::relation_operand"]
    fn b_operand(
        context: Slot,
        input: RelationOperandInput<'_>,
        operand: fact_fields::OperandView,
        scalar: &Scalar,
        expression: unsafe extern "C" fn(Slot, Borrowed) -> Affine,
    ) -> Affine;
}

pub(super) fn operand(
    query: &mut IntegerQuery<'_>,
    operand: Operand,
    scalar: Scalar,
) -> IntegerAffine {
    let mut result = MaybeUninit::<IntegerAffine>::uninit();
    let mut source = MaybeUninit::<ValueIdentity>::uninit();
    let input = RelationOperandInput {
        facts: query.facts,
        bounds: RelationBoundStore::from(&*query),
        memo: query.storage.memo.0.get().cast(),
        source_scratch: source.as_mut_ptr(),
    };
    let mut frame = OperandFrame { query, scalar, result: result.as_mut_ptr() };
    let value = unsafe {
        b_operand(
            ptr::from_mut(&mut frame).cast(),
            input,
            fact_fields::operand(&operand),
            &scalar,
            operand_expression,
        )
    };
    unsafe { owned(value) }
}

struct ExpressionFrame<'a> {
    query: *mut IntegerQuery<'a>,
    scalar: Scalar,
    operands: [Operand; 2],
    values: [*mut IntegerAffine; 2],
}
unsafe extern "C" fn expression_operand(s: Slot, side: u32) -> Affine {
    let c = unsafe { frame::<ExpressionFrame<'_>>(s) };
    let value = unsafe { &mut *c.query }.operand(c.operands[side as usize], c.scalar);
    let out = c.values[side as usize];
    unsafe { out.write(value) };
    Affine::from(unsafe { &*out })
}
unsafe extern "C" fn expression_interval(s: Slot, value: Affine) -> Range {
    let value = unsafe { owned(value) };
    let c = unsafe { frame::<ExpressionFrame<'_>>(s) };
    range(unsafe { &*c.query }.interval(value, c.scalar))
}
#[repr(C)]
struct ExpressionHost {
    operand: unsafe extern "C" fn(Slot, u32) -> Affine,
    interval: unsafe extern "C" fn(Slot, Affine) -> Range,
    same_scalar: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
    compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
}
unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::relation_expression"]
    fn b_expression(
        context: Slot,
        expression: fact_fields::ExpressionView,
        scalar: Borrowed,
        info: fact_fields::ScalarView,
        host: ExpressionHost,
    ) -> Affine;
}
pub(super) fn expression(
    query: &mut IntegerQuery<'_>,
    expression: IntegerExpression,
    scalar: Scalar,
) -> Option<IntegerAffine> {
    let operands = match expression {
        IntegerExpression::Binary(_, _, a, b) => [a, b],
        IntegerExpression::Selection(index) => {
            if scalar != Scalar::U32 { return None; }
            let value = index.0.affine(query)?;
            let (lower, upper) = query.interval(value, scalar)?;
            return (lower >= 0 && upper <= i128::from(u32::MAX)).then_some(value);
        }
    };
    let mut a = MaybeUninit::<IntegerAffine>::uninit();
    let mut b = MaybeUninit::<IntegerAffine>::uninit();
    let mut c = ExpressionFrame {
        query,
        scalar,
        operands,
        values: [a.as_mut_ptr(), b.as_mut_ptr()],
    };
    let value = unsafe {
        b_expression(
            (&mut c as *mut ExpressionFrame<'_>).cast(),
            fact_fields::expression(&expression),
            borrow(&scalar),
            fact_fields::scalar(borrow(&scalar)),
            ExpressionHost {
                operand: expression_operand,
                interval: expression_interval,
                same_scalar: fact_fields::same_scalar,
                compare: fact_fields::compare,
            },
        )
    };
    if value.present != 0 {
        Some(unsafe { owned(value) })
    } else {
        None
    }
}

struct Infer<'a> {
    query: *mut IntegerQuery<'a>,
    values: [*mut IntegerAffine; 3],
}
unsafe extern "C" fn infer_operand(
    s: Slot,
    side: u32,
    operand: fact_fields::OperandView,
    scalar: Borrowed,
) -> Affine {
    let operand = unsafe { fact_fields::operand_key(operand) };
    let scalar = unsafe { *scalar.cast::<Scalar>() };
    let c = unsafe { frame::<Infer<'_>>(s) };
    let value = unsafe { &mut *c.query }.operand(operand, scalar);
    let out = c.values[side as usize];
    unsafe { out.write(value) };
    Affine::from(unsafe { &*out })
}
unsafe extern "C" fn infer_expression(s: Slot, definition: Borrowed, scalar: Borrowed) -> Affine {
    let expression = unsafe { *definition.cast::<IntegerExpression>() };
    let scalar = unsafe { *scalar.cast::<Scalar>() };
    let c = unsafe { frame::<Infer<'_>>(s) };
    match unsafe { &mut *c.query }.expression(expression, scalar) {
        Some(value) => {
            let out = c.values[2];
            unsafe { out.write(value) };
            Affine::from(unsafe { &*out })
        }
        None => Affine::absent(),
    }
}
#[repr(C)]
struct RelationFactInput<'a> {
    facts: &'a Facts,
    bounds: RelationBoundStore<'a>,
    output: *mut Facts,
}

#[repr(C)]
struct InferHost {
    operand: unsafe extern "C" fn(Slot, u32, fact_fields::OperandView, Borrowed) -> Affine,
    expression: unsafe extern "C" fn(Slot, Borrowed, Borrowed) -> Affine,
    compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
}
unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::relation_facts"]
    fn b_facts(context: Slot, input: RelationFactInput<'_>, host: InferHost) -> u32;
}
pub(super) fn facts(
    facts: &Facts,
    roots: &EqualityRoots,
) -> Option<Facts> {
    let storage = IntegerQueryStorage::new(facts, roots);
    let mut query = IntegerQuery::new(facts, roots, &storage);
    let bounds = RelationBoundStore::from(&query);
    let mut output = Facts::new();
    let mut a = MaybeUninit::<IntegerAffine>::uninit();
    let mut b = MaybeUninit::<IntegerAffine>::uninit();
    let mut value = MaybeUninit::<IntegerAffine>::uninit();
    let output_view = ptr::from_mut(&mut output);
    let result = {
        let mut c = Infer {
            query: &mut query,
            values: [a.as_mut_ptr(), b.as_mut_ptr(), value.as_mut_ptr()],
        };
        unsafe {
            b_facts(
                (&mut c as *mut Infer<'_>).cast(),
                RelationFactInput { facts, bounds, output: output_view },
                InferHost {
                    operand: infer_operand,
                    expression: infer_expression,
                    compare: fact_fields::compare,
                },
            )
        }
    };
    if result != 0 { Some(output) } else { None }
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
    #[link_name = "bootstrap.condition_graph::relation_source_plan"]
    fn b_source_plan(query: RelationSourceQuery<'_>, left: &ValueIdentity, right: &ValueIdentity) -> SourcePlan;
    #[link_name = "bootstrap.condition_graph::relation_source_below"]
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
    let intervals = crate::ir::scalar_ranges::RangeInput::records(ranges, range_sets::read_record);
    unsafe { b_source_below(input, &left, &right, plan, intervals) != 0 }
}
