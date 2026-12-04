//! Borrows the canonical interval storage and supplies the actual proof inputs.
use super::{Bits, CallBindings, IntegerExpression, IntegerOperation, Operand, Scalar, ScalarRanges, Value, ValueIdentity};
use super::integer::Wide;
use crate::ir::scalar_ranges::{BitRange as Range, Pair};
use std::{ffi::c_void, ops::Deref, ptr, slice};

type Slot = *mut c_void;
type Borrowed = *const c_void;
type Push = unsafe extern "C" fn(Slot, Range);
type Pull = unsafe extern "C" fn(Slot) -> Next;
type Invoke = unsafe extern "C" fn(Slot, Range, Slot) -> usize;
type Lookup = unsafe extern "C" fn(Slot, u32, Borrowed) -> CallBinding;
type Possible = unsafe extern "C" fn(Borrowed, u32) -> bool;

#[repr(C)]
struct Next { value: Range, present: u32 }

#[repr(C)]
struct CastSummary { hull: Range, contains: u32 }

#[repr(C)]
pub(super) struct RangeRecords { records: *const Range, count: usize }

impl RangeRecords {
    pub(super) fn borrow(values: &[Range]) -> Self {
        Self { records: values.as_ptr(), count: values.len() }
    }
}

#[repr(C)]
struct CastChain { source: u32, low: u32, extended: u32, target: u32, nonzero: u32 }

impl CastChain {
    fn new([source, low, extended, target]: [Scalar; 4], nonzero: bool) -> Self {
        Self {
            source: source as u32, low: low as u32, extended: extended as u32,
            target: target as u32, nonzero: u32::from(nonzero),
        }
    }
}

#[repr(C)]
struct BinaryRangeInputs {
    scalar: u32,
    right_scalar: u32,
    same_value: u32,
    zero_quotient: u32,
    minimum_difference: u32,
    track_origin: u32,
}

#[repr(C)]
#[derive(Default)]
pub(super) struct ProofComponentInput {
    records: *const Range,
    count: usize,
    bits: Bits,
    constant: u32,
}

impl ProofComponentInput {
    pub(super) fn new(records: &[Range], constant: Option<Bits>) -> Self {
        Self {
            records: records.as_ptr(),
            count: records.len(),
            bits: constant.unwrap_or_default(),
            constant: u32::from(constant.is_some()),
        }
    }

    pub(super) fn value(value: &Value, component: usize) -> Self {
        Self::new(value.proof.interval_source(component), value.constant.as_ref().map(|bits| bits[component]))
    }
}
/// B owns this physical layout. The payload holds one interval inline or the
/// heap capacity and record address once more than one interval is present.
#[repr(C)]
pub(super) struct RangeStorage {
    count: usize,
    payload: Range,
}

impl RangeStorage {
    pub(super) fn empty() -> Self {
        Self { count: 0, payload: Range::default() }
    }

    pub(super) fn as_slice(&self) -> &[Range] {
        match self.count {
            0 => &[],
            1 => slice::from_ref(&self.payload),
            count => unsafe {
                slice::from_raw_parts(ptr::with_exposed_provenance(self.payload.upper as usize), count)
            },
        }
    }

    pub(super) fn to_pairs(&self) -> Vec<Pair> {
        self.as_slice().iter().copied().map(Pair::from).collect()
    }

    fn slot(&mut self) -> Slot {
        ptr::from_mut(self).cast()
    }
}

impl Deref for RangeStorage {
    type Target = [Range];
    fn deref(&self) -> &Self::Target {
        self.as_slice()
    }
}

impl PartialEq for RangeStorage {
    fn eq(&self, other: &Self) -> bool {
        self.as_slice() == other.as_slice()
    }
}

impl Clone for RangeStorage {
    fn clone(&self) -> Self {
        let mut result = Self::empty();
        unsafe { clone_ranges(ptr::from_ref(self).cast(), result.slot()) }
        result
    }
}

impl Drop for RangeStorage {
    fn drop(&mut self) {
        unsafe { drop_ranges(self.slot()) }
    }
}

// Shared borrows only read initialized records. A move transfers the whole
// allocation, and cloning gives each owner independent storage.
unsafe impl Send for RangeStorage {}
unsafe impl Sync for RangeStorage {}

pub(super) struct BinaryEvidence {
    pub(super) same_value: bool,
    pub(super) zero_quotient: bool,
    pub(super) minimum_difference: u32,
    pub(super) right_scalar: Scalar,
}

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum Origin {
    Neither,
    Left,
    Right,
}

#[repr(C)]
struct CallOperand {
    kind: u32,
    identity: Borrowed,
    bits: u64,
}

impl CallOperand {
    fn borrowed(value: &Operand) -> Self {
        match value {
            Operand::Value(id) => Self { kind: 1, identity: ptr::from_ref(id).cast(), bits: 0 },
            Operand::Constant(_, bits) => Self { kind: 2, identity: ptr::null(), bits: *bits },
        }
    }

    unsafe fn projected(self, original: Operand, scalar: Scalar) -> Option<Operand> {
        match self.kind {
            0 => None,
            1 => Some(Operand::Value(unsafe { *self.identity.cast::<ValueIdentity>() })),
            2 => Some(match original {
                Operand::Constant(..) => original,
                Operand::Value(_) => Operand::Constant(scalar, self.bits),
            }),
            _ => unreachable!("invalid integer call operand"),
        }
    }
}

#[repr(C)]
struct CallBinding {
    present: u32,
    identity: Borrowed,
    intervals: Borrowed,
    count: usize,
}

struct CallInputs<'a, P> {
    bindings: &'a P,
    identities: [Option<ValueIdentity>; 2],
}

unsafe extern "C" fn call_input<P: CallBindings>(context: Slot, side: u32, source: Borrowed) -> CallBinding {
    let call = context.cast::<CallInputs<'_, P>>();
    let bindings = unsafe { (*call).bindings };
    let source = unsafe { *source.cast::<ValueIdentity>() };
    let Some(input) = bindings.input(source) else {
        return CallBinding { present: 0, identity: ptr::null(), intervals: ptr::null(), count: 0 };
    };
    // B may already borrow the other identity slot.
    let slot = unsafe { &mut *ptr::addr_of_mut!((*call).identities).cast::<Option<ValueIdentity>>().add(side as usize) };
    *slot = input.identity();
    let identity = slot.as_ref().map_or(ptr::null(), |id| ptr::from_ref(id).cast());
    let intervals = input.intervals();
    CallBinding { present: 1, identity, intervals: intervals.as_ptr().cast(), count: intervals.len() }
}

#[repr(C)]
struct CallResult {
    present: u32,
    has_ranges: u32,
    left: CallOperand,
    right: CallOperand,
}
#[repr(C)]
pub(super) struct Projection {
    lower: u64,
    upper: u64,
    excluded: u64,
    exclude: u32,
}

impl Projection {
    pub(super) fn new(lower: u64, upper: u64, excluded: Option<u64>) -> Self {
        Self { lower, upper, excluded: excluded.unwrap_or_default(), exclude: u32::from(excluded.is_some()) }
    }
}

unsafe extern "C" fn pull<I:Iterator<Item=Pair>>(slot:Slot)->Next {
    unsafe{&mut *slot.cast::<I>()}.next().map(|v|Next{value:v.into(),present:1}).unwrap_or(Next{value:Range::default(),present:0})
}
unsafe extern "C" fn invoke<F: FnMut(Pair) -> ScalarRanges>(slot: Slot, input: Range, output: Slot) -> usize {
    let value = unsafe { &mut *slot.cast::<F>() }(input.into());
    unsafe { append_ranges(output, ptr::from_ref(&value.0).cast()) }
}

fn output(run: impl FnOnce(Slot)) -> ScalarRanges {
    let mut values = RangeStorage::empty();
    run(values.slot());
    ScalarRanges(values)
}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_range_storage::proof_range_record"]
    pub(super) fn read_record(records: Borrowed, index: usize) -> Range;
    #[link_name = "bootstrap.proof_range_storage::proof_range_clone"]
    fn clone_ranges(storage: Borrowed, output: Slot);
    #[link_name = "bootstrap.proof_range_storage::proof_range_drop"]
    fn drop_ranges(storage: Slot);
    #[link_name = "bootstrap.proof_range_storage::proof_range_append"]
    fn append_ranges(storage: Slot, source: Borrowed) -> usize;
    #[link_name = "bootstrap.proof_range_storage::proof_range_collect"]
    fn collect_ranges(input: Slot, pull: Pull, output: Slot);
    #[link_name = "bootstrap.proof_range_storage::range_set_sorted"]
    fn sorted(input: Slot, pull: Pull, output: Slot);
    #[link_name = "bootstrap.proof_range_storage::range_set_full"]
    fn all(output: Slot);
    #[link_name = "bootstrap.proof_range_storage::range_set_interval"]
    fn single(output: Slot, lower: u64, upper: u64);
    #[link_name = "bootstrap.scalar_fold::proof_range_hull"]
    fn outer(input: RangeRecords) -> Range;
    #[link_name = "bootstrap.scalar_fold::range_set_contains"]
    fn member(input: RangeRecords, value: u64) -> bool;
    #[link_name = "bootstrap.scalar_fold::range_set_intersection"]
    fn intersect(left: RangeRecords, right: RangeRecords, output: Slot);
    #[link_name = "bootstrap.scalar_fold::range_set_restrict"]
    fn clipped(input: RangeRecords, output: Slot, lower: u64, upper: u64);
    #[link_name = "bootstrap.scalar_fold::proof_component_ranges"]
    fn proof_component_ranges(scalar: u32, input: ProofComponentInput, nonzero: bool,
        check_zero: bool, output: Slot) -> bool;
    #[link_name = "bootstrap.scalar_fold::proof_component_observation"]
    fn proof_component_observation(scalar: u32, input: ProofComponentInput, nonzero: bool,
        output: Slot, append: Push);
    #[link_name = "bootstrap.scalar_fold::proof_range_projected_hull"]
    fn projected_hull(input: RangeRecords, projection: Projection) -> Range;
    #[link_name = "bootstrap.scalar_fold::range_set_without"]
    fn excluded(input: RangeRecords, output: Slot, value: u64);
    #[link_name = "bootstrap.scalar_fold::range_set_cast"]
    fn converted(input: RangeRecords, output: Slot, chain: CastChain);
    #[link_name = "bootstrap.scalar_fold::range_set_cast_summary"]
    fn converted_summary(input: RangeRecords, chain: CastChain) -> CastSummary;
    #[link_name = "bootstrap.scalar_fold::range_set_counts"]
    fn counts(input: RangeRecords, output: Slot, scalar: u32);
    #[link_name = "bootstrap.scalar_fold::range_set_map"]
    fn mapped(input: RangeRecords, operation: Slot, invoke: Invoke, output: Slot);
    #[link_name = "bootstrap.scalar_fold::loop_shift_ranges"]
    fn shift_loop_u32(input: RangeRecords, output: Slot, lower: Wide, upper: Wide, nonzero: u32);
    #[link_name = "bootstrap.scalar_fold::loop_reflect_ranges"]
    fn reflect_loop_u32(input: RangeRecords, output: Slot, amount: u32);
    #[link_name = "bootstrap.scalar_fold::proof_range_binary"]
    fn integer_binary(operator: *const u8, length: usize, left: RangeRecords, right: RangeRecords,
        flags: BinaryRangeInputs, output: Slot) -> Origin;
    #[link_name = "bootstrap.scalar_fold::project_integer_call"]
    fn project_call(context: Slot, operation: u32, scalar: u32, left: CallOperand,
        right: CallOperand, with_ranges: u32, output: Slot, lookup: Lookup) -> CallResult;
    #[link_name = "bootstrap.scalar_fold::proof_known_value"]
    fn proof_known_value(scalar: u32, ranges: *const Range, count: usize,
        condition: Borrowed, possible: Possible) -> KnownProofValue;
}

pub(super) fn full() -> ScalarRanges {
    output(|dest| unsafe { all(dest) })
}

pub(super) fn interval(lower: u64, upper: u64) -> ScalarRanges {
    output(|dest| unsafe { single(dest, lower, upper) })
}

pub(super) fn from_intervals<I: IntoIterator<Item = Pair>>(values: I) -> ScalarRanges {
    let mut stream = values.into_iter();
    output(|dest| unsafe { collect_ranges(ptr::from_mut(&mut stream).cast(), pull::<I::IntoIter>, dest) })
}

pub(super) fn from_sorted_intervals<I: IntoIterator<Item = Pair>>(values: I) -> ScalarRanges {
    let mut stream = values.into_iter();
    output(|dest| unsafe { sorted(ptr::from_mut(&mut stream).cast(), pull::<I::IntoIter>, dest) })
}

pub(super) fn hull(values: &[Range]) -> Pair {
    unsafe { outer(RangeRecords::borrow(values)).into() }
}

pub(super) fn contains(values: &[Range], value: u64) -> bool {
    unsafe { member(RangeRecords::borrow(values), value) }
}

pub(super) fn intersection(left: &[Range], right: &[Range]) -> ScalarRanges {
    output(|dest| unsafe { intersect(RangeRecords::borrow(left), RangeRecords::borrow(right), dest) })
}

pub(super) fn restrict(values: &[Range], lower: u64, upper: u64) -> ScalarRanges {
    output(|dest| unsafe { clipped(RangeRecords::borrow(values), dest, lower, upper) })
}

pub(super) fn component(value: &Value, component: usize, check_zero: bool) -> (ScalarRanges, bool) {
    let mut output = RangeStorage::empty();
    let input = ProofComponentInput::value(value, component);
    let scalar = value.ty.components[component].0;
    let nonzero = value.proof.nonzero.get(component) == Some(&true);
    let proof = unsafe { proof_component_ranges(scalar as u32, input, nonzero, check_zero, output.slot()) };
    (ScalarRanges(output), proof)
}

unsafe extern "C" fn observation_pair(output: Slot, range: Range) {
    unsafe { &mut *output.cast::<Vec<Pair>>() }.push(range.into());
}

pub(super) fn component_observation(value: &Value, component: usize) -> Vec<Pair> {
    let mut output = Vec::new();
    let input = ProofComponentInput::value(value, component);
    let scalar = value.ty.components[component].0;
    let nonzero = value.proof.nonzero.get(component) == Some(&true);
    unsafe {
        proof_component_observation(scalar as u32, input, nonzero, ptr::from_mut(&mut output).cast(), observation_pair);
    }
    output
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
#[allow(dead_code)] // Constructed by the B proof query.
pub(super) enum KnownProofSource { Unknown, BooleanCondition, SingletonRange, ZeroCondition }

#[repr(C)]
pub(super) struct KnownProofValue {
    pub(super) bits: Bits,
    pub(super) source: KnownProofSource,
}

impl KnownProofValue {
    pub(super) fn bits(self) -> Option<Bits> {
        (self.source != KnownProofSource::Unknown).then_some(self.bits)
    }
}

unsafe extern "C" fn condition_possible(condition: Borrowed, side: u32) -> bool {
    unsafe { &*condition.cast::<super::Condition>() }.cases[side as usize].possible()
}

pub(super) fn known_value(scalar: Scalar, ranges: &[Range], condition: Option<&super::Condition>) -> KnownProofValue {
    let condition = condition.map_or(ptr::null(), |value| ptr::from_ref(value).cast());
    unsafe { proof_known_value(scalar as u32, ranges.as_ptr(), ranges.len(), condition, condition_possible) }
}

pub(super) fn restricted_hull(values: &[Range], (lower, upper): Pair, except: Option<Bits>) -> Pair {
    let projection = Projection::new(lower, upper, except);
    unsafe { projected_hull(RangeRecords::borrow(values), projection).into() }
}

pub(super) fn without(values: &[Range], value: u64) -> ScalarRanges {
    output(|dest| unsafe { excluded(RangeRecords::borrow(values), dest, value) })
}

pub(super) fn loop_shift(values: &[Range], (lower, upper): (Wide, Wide), nonzero: bool) -> ScalarRanges {
    output(|dest| unsafe { shift_loop_u32(RangeRecords::borrow(values), dest, lower, upper, u32::from(nonzero)) })
}

pub(super) fn loop_reflect(values: &[Range], amount: u32) -> ScalarRanges {
    output(|dest| unsafe { reflect_loop_u32(RangeRecords::borrow(values), dest, amount) })
}

pub(super) fn cast(values: &[Range], source: Scalar, target: Scalar, nonzero: bool) -> ScalarRanges {
    cast_chain(values, [source, target, target, target], nonzero)
}

pub(super) fn cast_chain(values: &[Range], chain: [Scalar; 4], nonzero: bool) -> ScalarRanges {
    output(|dest| unsafe { converted(RangeRecords::borrow(values), dest, CastChain::new(chain, nonzero)) })
}

pub(super) fn cast_summary(values: &[Range], chain: [Scalar; 4], nonzero: bool) -> (Pair, u32) {
    let result = unsafe { converted_summary(RangeRecords::borrow(values), CastChain::new(chain, nonzero)) };
    (result.hull.into(), result.contains)
}

pub(super) fn shift_counts(values: &[Range], scalar: Scalar) -> ScalarRanges {
    output(|dest| unsafe { counts(RangeRecords::borrow(values), dest, scalar as u32) })
}

pub(super) fn computed_at_call<P: CallBindings>(
    op: IntegerOperation, scalar: Scalar, left: Operand, right: Operand, bindings: &P, with_ranges: bool,
) -> Option<(Option<IntegerExpression>, Option<ScalarRanges>)> {
    let mut input = CallInputs { bindings, identities: [None; 2] };
    let mut result_ranges = RangeStorage::empty();
    let result = unsafe {
        project_call(ptr::from_mut(&mut input).cast(), op as u32, scalar as u32,
            CallOperand::borrowed(&left), CallOperand::borrowed(&right), u32::from(with_ranges),
            result_ranges.slot(), call_input::<P>)
    };
    if result.present == 0 {
        return None;
    }
    let (a, b) = unsafe { (result.left.projected(left, scalar), result.right.projected(right, scalar)) };
    let expression = a.zip(b).map(|(a, b)| IntegerExpression::Binary(op, scalar, a, b));
    Some((expression, (result.has_ranges != 0).then_some(ScalarRanges(result_ranges))))
}

pub(super) fn binary(
    op: &str, scalar: Scalar, left: &ScalarRanges, right: &ScalarRanges, evidence: Option<BinaryEvidence>,
) -> (ScalarRanges, Origin) {
    let mut flags = BinaryRangeInputs {
        scalar: scalar as u32, right_scalar: scalar as u32, same_value: 0,
        zero_quotient: 0, minimum_difference: 0, track_origin: 0,
    };
    if let Some(evidence) = evidence {
        flags.right_scalar = evidence.right_scalar as u32;
        flags.same_value = u32::from(evidence.same_value);
        flags.zero_quotient = u32::from(evidence.zero_quotient);
        flags.minimum_difference = evidence.minimum_difference;
        flags.track_origin = 1;
    }
    let mut ranges = RangeStorage::empty();
    let origin = unsafe {
        integer_binary(op.as_ptr(), op.len(), RangeRecords::borrow(left.0.as_slice()),
            RangeRecords::borrow(right.0.as_slice()), flags, ranges.slot())
    };
    (ScalarRanges(ranges), origin)
}

pub(super) fn map<F: FnMut(Pair) -> ScalarRanges>(values: &[Range], mut operation: F) -> ScalarRanges {
    output(|dest| unsafe {
        mapped(RangeRecords::borrow(values), ptr::from_mut(&mut operation).cast(), invoke::<F>, dest)
    })
}
