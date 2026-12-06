//! The original Value supplies fields, and the original Proof owns each result.
use super::*;
use crate::ir::scalar_ranges::RangeInput;
use std::{mem::{offset_of, size_of}, ptr::{self, NonNull}};

#[repr(u32)]
enum CaptureKind { Full, Selected, Append, Returned, Projected }

#[repr(C)]
struct Source {
    origins: *const OriginRows,
    registers: *const Reg,
    registers_count: usize,
    ranges: *const ProofRanges,
    nonzero: *const ProofNonzero,
    domains: *const ProofDomains,
    views: *const ProofViews,
    addresses: *const ProofAddresses,
    conditions: *const ConditionSlots,
    constants: *const Bits,
    scalar_fields: *const Scalar,
    scalar_stride: usize,
}

impl Source {
    fn borrow(value: &Value) -> Self {
        let proof = &value.proof;
        let components = value.ty.components.as_ptr().cast::<u8>();
        let scalar_fields = components.wrapping_add(offset_of!((Scalar, u32), 0)).cast();
        Self {
            origins: &proof.origins,
            registers: value.regs.as_ptr(),
            registers_count: value.regs.len(),
            ranges: &proof.ranges,
            nonzero: &proof.nonzero,
            domains: &proof.domains,
            views: &proof.views,
            addresses: &proof.addresses,
            conditions: &proof.conditions,
            constants: value.constant.as_ref().map_or(ptr::null(), |bits| bits.as_ptr()),
            scalar_fields,
            scalar_stride: size_of::<(Scalar, u32)>(),
        }
    }
}

#[repr(C)]
struct Input {
    source: Source,
    output_origins: *mut OriginRows,
    output_conditions: *mut ConditionSlots,
    output_ranges: *mut ProofRanges,
    output_nonzero: *mut ProofNonzero,
    output_domains: *mut ProofDomains,
    output_views: *mut ProofViews,
    output_addresses: *mut ProofAddresses,
    indices: *const usize,
    selected_count: usize,
    selected_width: usize,
}

#[repr(C)]
struct Host {
    views: OwnedRows,
    addresses: OwnedRows,
}

const PROOF_ROWS: Host = Host {
    views: OwnedRows::of::<view::Borrow>(),
    addresses: OwnedRows::of::<Option<address::Identity>>(),
};

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::capture_value_condition"]
    fn capture_condition(source: Source, component: usize) -> Option<NonNull<StoredClause>>;
    #[link_name = "bootstrap.value_proof_capture::capture_value_proof"]
    fn capture(input: Input, kind: CaptureKind, host: Host);
    #[link_name = "bootstrap.value_proof_capture::declared_range_path"]
    fn declared_range_path(source: Source, scalar: &Scalar, ranges: RangeInput) -> NonNull<std::ffi::c_void>;
    #[link_name = "bootstrap.value_proof_capture::observed_range_path"]
    fn observed_range_path(source: Source, scalar: &Scalar) -> NonNull<std::ffi::c_void>;
}

pub(super) fn declared_range(value: &Value, scalar: Scalar, ranges: &[(Bits, Bits)]) -> Clause {
    unsafe { Clause::from_raw(declared_range_path(Source::borrow(value), &scalar, RangeInput::borrowed(&ranges))) }
}

pub(super) fn observed_range(value: &Value, scalar: Scalar) -> Clause {
    unsafe { Clause::from_raw(observed_range_path(Source::borrow(value), &scalar)) }
}

pub(super) fn value_condition(value: &Value, component: usize) -> Option<SharedCondition> {
    unsafe { capture_condition(Source::borrow(value), component) }.map(SharedCondition)
}

fn write(value: &Value, output: &mut Proof, kind: CaptureKind, indices: &[usize], width: usize) {
    let input = Input {
        source: Source::borrow(value),
        output_origins: &mut output.origins,
        output_conditions: &mut output.conditions,
        output_ranges: &mut output.ranges,
        output_nonzero: &mut output.nonzero,
        output_domains: &mut output.domains,
        output_views: &mut output.views,
        output_addresses: &mut output.addresses,
        indices: indices.as_ptr(),
        selected_count: indices.len(),
        selected_width: width,
    };
    unsafe { capture(input, kind, PROOF_ROWS) };
}

pub(super) fn full(value: &Value) -> Proof {
    let mut output = Proof::default();
    write(value, &mut output, CaptureKind::Full, &[], 0);
    output
}

pub(super) fn selected(value: &Value, indices: &[usize], width: usize) -> Proof {
    let mut output = Proof::default();
    write(value, &mut output, CaptureKind::Selected, indices, width);
    output
}

pub(super) fn append(output: &mut Proof, value: &Value) {
    write(value, output, CaptureKind::Append, &[], 0);
}

pub(super) fn returned(value: &Value) -> Proof {
    let mut output = Proof::default();
    write(value, &mut output, CaptureKind::Returned, &[], 0);
    output
}

pub(super) fn projected(value: &Value, indices: &[usize]) -> Proof {
    let mut output = Proof::default();
    write(value, &mut output, CaptureKind::Projected, indices, 0);
    output
}

#[repr(C)]
struct CastInput {
    source: Source,
    origins: *mut OriginRows,
    conditions: *mut ConditionSlots,
    range_column: *mut ProofRanges,
    nonzero: *mut ProofNonzero,
    domains: *mut ProofDomains,
    views: *mut ProofViews,
    addresses: *mut ProofAddresses,
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::cast_value_proof"]
    fn cast_proof(input: CastInput, target: u32, host: Host);
    #[link_name = "bootstrap.value_proof_capture::bitcast_value_proof"]
    fn bitcast_proof(source: Source, target: u32, output: &mut ProofRanges);
}

pub(super) fn cast(value: &Value, target: Scalar) -> Proof {
    let mut output = Proof::default();
    let input = CastInput {
        source: Source::borrow(value),
        origins: &mut output.origins,
        conditions: &mut output.conditions,
        range_column: &mut output.ranges,
        nonzero: &mut output.nonzero,
        domains: &mut output.domains,
        views: &mut output.views,
        addresses: &mut output.addresses,
    };
    unsafe { cast_proof(input, target as u32, PROOF_ROWS) };
    output
}

pub(super) fn bitcast(value: &Value, target: Scalar) -> Proof {
    let mut output = Proof::default();
    unsafe { bitcast_proof(Source::borrow(value), target as u32, &mut output.ranges) };
    output
}
