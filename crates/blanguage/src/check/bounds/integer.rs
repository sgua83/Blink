//! B owns integer interval values and complete set rules; native retains the actual containers.
use super::{
    Bits, CallBindings, Facts, IntegerQuery, Operand, Scalar, ScalarRanges, ValueIdentity,
};
use super::integer_relations::RelationBoundStore;
use std::ffi::c_void;

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum Unary {
    BitNot,
    Negate,
}
#[derive(Clone, Copy)]
#[repr(C)]
struct Range {
    lower: Bits,
    upper: Bits,
}
impl From<(Bits, Bits)> for Range {
    fn from((lower, upper): (Bits, Bits)) -> Self {
        Self { lower, upper }
    }
}
#[derive(Clone, Copy, Default)]
#[repr(C)]
pub(in crate::check) struct Wide {
    low: Bits,
    high: Bits,
}
impl From<i128> for Wide {
    fn from(value: i128) -> Self {
        let bits = value as u128;
        Self {
            low: bits as Bits,
            high: (bits >> 64) as Bits,
        }
    }
}

#[repr(C)]
struct CallIndexAffine {
    present: u32,
    scale: Wide,
    offset: Wide,
}

#[repr(C)]
#[derive(Default)]
struct CallIndexInput {
    lower: u64,
    upper: u64,
    count: usize,
    has_identity: u32,
}

#[repr(u32)]
enum CallIndexKind { Unbound, Identity, Constant }

#[repr(C)]
struct CallIndexBinding {
    kind: CallIndexKind,
    bits: u64,
}

unsafe extern "C" {
    #[link_name = "bootstrap.integer_ranges::bind_call_index"]
    fn b_bind_call_index(context: *mut c_void, identity: *const ValueIdentity, affine: CallIndexAffine,
        lookup: unsafe extern "C" fn(*mut c_void, *const ValueIdentity) -> CallIndexInput) -> CallIndexBinding;
}

pub(super) fn bind_index<P: CallBindings>(
    identity: ValueIdentity, affine: Option<(i128, i128)>, bindings: &P,
) -> Option<Operand> {
    struct Input<'a, P> {
        bindings: &'a P,
        actual: Option<ValueIdentity>,
    }
    unsafe extern "C" fn lookup<P: CallBindings>(context: *mut c_void, identity: *const ValueIdentity) -> CallIndexInput {
        let context = unsafe { &mut *context.cast::<Input<'_, P>>() };
        let Some(input) = context.bindings.input(unsafe { *identity }) else {
            return CallIndexInput::default();
        };
        context.actual = input.identity();
        let intervals = input.intervals();
        let range = intervals.first().copied().unwrap_or(crate::ir::scalar_ranges::BitRange { lower: 0, upper: 0 });
        CallIndexInput { lower: range.lower, upper: range.upper, count: intervals.len(),
            has_identity: u32::from(context.actual.is_some()) }
    }
    let present = u32::from(affine.is_some());
    let (scale, offset) = affine.unwrap_or_default();
    let affine = CallIndexAffine { present, scale: scale.into(), offset: offset.into() };
    let mut input = Input { bindings, actual: None };
    let binding = unsafe { b_bind_call_index(std::ptr::from_mut(&mut input).cast(), &identity, affine, lookup::<P>) };
    match binding.kind {
        CallIndexKind::Unbound => None,
        CallIndexKind::Identity => input.actual.map(Operand::Value),
        CallIndexKind::Constant => Some(Operand::Constant(Scalar::U32, binding.bits)),
    }
}
#[repr(C)]
struct Pieces {
    first: Range,
    second: Range,
    count: u32,
}
#[repr(C)]
struct TileSumLanes {
    minimum: u32,
    maximum: u32,
    has_nonzero: u32,
    nonzero: u32,
}
#[repr(C)]
struct TileNonzeroBound {
    present: u32,
    value: u32,
}

fn decoded(value: Pieces) -> ScalarRanges {
    let pieces = [value.first, value.second];
    ScalarRanges::from_sorted_intervals(
        pieces[..value.count as usize]
            .iter()
            .map(|v| (v.lower, v.upper)),
    )
}
unsafe extern "C" {
    #[link_name = "bootstrap.integer_ranges::integer_range_unary"]
    fn evaluate_unary(operation: Unary, width: u32, signed: u32, value: Range) -> Pieces;
    #[link_name = "bootstrap.condition_relation_expression::tile_nonzero_bound"]
    fn nonzero_bound(
        facts: &Facts, store: RelationBoundStore<'_>, index: &ValueIdentity, width: u32, maximum: u32,
    ) -> TileNonzeroBound;
    #[link_name = "bootstrap.integer_ranges::integer_range_tile_sum"]
    fn evaluate_tile_sum(width: u32, signed: u32, values: Range, lanes: TileSumLanes) -> Pieces;
}
pub(super) fn unary(operation: Unary, scalar: Scalar, value: (Bits, Bits)) -> ScalarRanges {
    decoded(unsafe {
        evaluate_unary(
            operation,
            scalar.bit_width(),
            u32::from(scalar.is_signed()),
            value.into(),
        )
    })
}
pub(super) fn tile_nonzero_count<'a>(
    facts: &'a Facts, query: IntegerQuery<'a>, index: ValueIdentity, width: u32, maximum: u32,
) -> Option<u32> {
    let bound = unsafe { nonzero_bound(facts, (&query).into(), &index, width, maximum) };
    (bound.present != 0).then_some(bound.value)
}

pub(super) fn tile_sum(
    scalar: Scalar, values: (Bits, Bits), (minimum, maximum): (u32, u32), nonzero: Option<u32>,
) -> ScalarRanges {
    let lanes = TileSumLanes {
        minimum,
        maximum,
        has_nonzero: u32::from(nonzero.is_some()),
        nonzero: nonzero.unwrap_or_default(),
    };
    decoded(unsafe {
        evaluate_tile_sum(scalar.bit_width(), u32::from(scalar.is_signed()), values.into(), lanes)
    })
}

