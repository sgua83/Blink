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
    ranges: *const ScalarRanges,
    range_count: usize,
    nonzero: *const bool,
    nonzero_count: usize,
    domains: *const Domains,
    domain_count: usize,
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
            ranges: proof.ranges.as_ptr(),
            range_count: proof.ranges.len(),
            nonzero: proof.nonzero.as_ptr(),
            nonzero_count: proof.nonzero.len(),
            domains: proof.domains.as_ptr(),
            domain_count: proof.domains.len(),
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
    source_views: *const ProofViews,
    source_addresses: *const ProofAddresses,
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
    storage: unsafe extern "C" fn(*const Proof, usize, *mut view::Borrow, *mut Option<address::Identity>),
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::capture_value_condition"]
    fn capture_condition(source: Source, component: usize) -> Option<NonNull<StoredClause>>;
    #[link_name = "bootstrap.value_proof_capture::capture_value_proof"]
    fn capture(source: *const Proof, input: Input, kind: CaptureKind, host: Host);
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

unsafe extern "C" fn storage(source: *const Proof, component: usize, view: *mut view::Borrow,
    address: *mut Option<address::Identity>) {
    let source = unsafe { &*source };
    unsafe { view.write(source.view_borrow(component)) };
    if !address.is_null() {
        unsafe { address.write(source.addresses.get(component).cloned().flatten()) };
    }
}

fn write(value: &Value, output: &mut Proof, kind: CaptureKind, indices: &[usize], width: usize) {
    let input = Input {
        source: Source::borrow(value),
        output_origins: &mut output.origins,
        output_conditions: &mut output.conditions,
        output_ranges: &mut output.ranges,
        output_nonzero: &mut output.nonzero,
        output_domains: &mut output.domains,
        source_views: &value.proof.views,
        source_addresses: &value.proof.addresses,
        output_views: &mut output.views,
        output_addresses: &mut output.addresses,
        indices: indices.as_ptr(),
        selected_count: indices.len(),
        selected_width: width,
    };
    let host = Host { views: OwnedRows::of::<view::Borrow>(),
        addresses: OwnedRows::of::<Option<address::Identity>>(), storage };
    unsafe { capture(&value.proof, input, kind, host) };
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
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::cast_value_proof"]
    fn cast_proof(addresses: *mut ProofAddresses, input: CastInput, target: u32,
        clear_address: unsafe extern "C" fn(*mut ProofAddresses, usize));
    #[link_name = "bootstrap.value_proof_capture::bitcast_value_proof"]
    fn bitcast_proof(source: Source, target: u32, output: &mut ProofRanges);
}

unsafe extern "C" fn clear_cast_address(addresses: *mut ProofAddresses, component: usize) {
    let addresses = unsafe { &mut *addresses };
    if let Some(address) = addresses.get_mut(component) {
        *address = None;
    }
}

pub(super) fn cast(value: &Value, target: Scalar) -> Proof {
    let mut output = Proof {
        views: value.proof.views.clone(),
        addresses: value.proof.addresses.clone(),
        ..Proof::default()
    };
    let input = CastInput {
        source: Source::borrow(value),
        origins: &mut output.origins,
        conditions: &mut output.conditions,
        range_column: &mut output.ranges,
        nonzero: &mut output.nonzero,
        domains: &mut output.domains,
    };
    unsafe { cast_proof(&mut output.addresses, input, target as u32, clear_cast_address) };
    output
}

pub(super) fn bitcast(value: &Value, target: Scalar) -> Proof {
    let mut output = Proof::default();
    unsafe { bitcast_proof(Source::borrow(value), target as u32, &mut output.ranges) };
    output
}
