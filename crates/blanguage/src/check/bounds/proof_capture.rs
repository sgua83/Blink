//! The original Value supplies fields, and the original Proof owns each result.
use super::*;
use std::{ffi::c_void, mem::{offset_of, size_of}, ptr::{self, NonNull}};

type Slot = *mut c_void;

#[repr(u32)]
enum CaptureKind { Full, Selected, Append, Returned, Projected }

#[repr(u32)]
enum Storage { Project = 1, ProjectAddress = 2 }

#[repr(u32)]
enum Preparation { Preserve, AlignAddresses, Project }

#[repr(C)]
struct Capture<'a> {
    value: &'a Value,
    ranges: &'a mut Vec<ScalarRanges>,
    nonzero: &'a mut Vec<bool>,
    domains: &'a mut Vec<Domains>,
    views: &'a mut Vec<view::Borrow>,
    addresses: &'a mut Vec<Option<address::Identity>>,
}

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
    indices: *const usize,
    selected_count: usize,
    selected_width: usize,
    source_addresses: u32,
    output_addresses: u32,
}

#[repr(C)]
struct Lengths {
    ranges: usize,
    nonzero: usize,
    domains: usize,
}

#[repr(C)]
struct Output {
    ranges: *mut ScalarRanges,
    nonzero: *mut bool,
    domains: *mut Domains,
}

#[repr(C)]
struct Host {
    prepare: unsafe extern "C" fn(Slot, Preparation, usize, Lengths) -> Output,
    storage: unsafe extern "C" fn(Slot, usize, Storage),
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::capture_value_condition"]
    fn capture_condition(source: Source, component: usize) -> Option<NonNull<StoredClause>>;
    #[link_name = "bootstrap.value_proof_capture::capture_value_proof"]
    fn capture(context: Slot, input: Input, kind: CaptureKind, host: Host) -> Lengths;
}

pub(super) fn value_condition(value: &Value, component: usize) -> Option<SharedCondition> {
    unsafe { capture_condition(Source::borrow(value), component) }.map(SharedCondition)
}

unsafe extern "C" fn prepare(context: Slot, mode: Preparation, count: usize, lengths: Lengths) -> Output {
    let state = unsafe { &mut *context.cast::<Capture<'_>>() };
    let original = &state.value.proof;
    match mode {
        Preparation::AlignAddresses => state.addresses.resize_with(count, || None),
        Preparation::Preserve => {
            state.views.clone_from(&original.views);
            state.addresses.clone_from(&original.addresses);
        }
        Preparation::Project => {}
    }
    state.ranges.reserve(lengths.ranges);
    state.nonzero.reserve(lengths.nonzero);
    state.domains.reserve(lengths.domains);
    unsafe {
        Output {
            ranges: state.ranges.as_mut_ptr().add(state.ranges.len()),
            nonzero: state.nonzero.as_mut_ptr().add(state.nonzero.len()),
            domains: state.domains.as_mut_ptr().add(state.domains.len()),
        }
    }
}

unsafe extern "C" fn storage(context: Slot, component: usize, mode: Storage) {
    let state = unsafe { &mut *context.cast::<Capture<'_>>() };
    let value = state.value;
    state.views.push(value.proof.view_borrow(component));
    if matches!(mode, Storage::ProjectAddress) {
        state.addresses.push(value.proof.addresses.get(component).cloned().flatten());
    }
}

fn write(value: &Value, output: &mut Proof, kind: CaptureKind, indices: &[usize], width: usize) {
    let input = Input {
        source: Source::borrow(value),
        output_origins: &mut output.origins,
        output_conditions: &mut output.conditions,
        indices: indices.as_ptr(),
        selected_count: indices.len(),
        selected_width: width,
        source_addresses: u32::from(!value.proof.addresses.is_empty()),
        output_addresses: u32::from(!output.addresses.is_empty()),
    };
    let mut state = Capture { value, ranges: &mut output.ranges, nonzero: &mut output.nonzero,
        domains: &mut output.domains, views: &mut output.views, addresses: &mut output.addresses };
    unsafe {
        let lengths = capture(ptr::from_mut(&mut state).cast(), input, kind, Host { prepare, storage });
        // Blink initializes the appended portion of each native buffer before returning.
        state.ranges.set_len(state.ranges.len() + lengths.ranges);
        state.nonzero.set_len(state.nonzero.len() + lengths.nonzero);
        state.domains.set_len(state.domains.len() + lengths.domains);
    }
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
    ranges: *mut ScalarRanges,
    nonzero: *mut bool,
    domains: *mut Domains,
}

#[repr(C)]
struct CastHost {
    bind_domain: unsafe extern "C" fn(*mut Proof, usize, *const IndexDomain),
    clear_address: unsafe extern "C" fn(*mut Proof, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::cast_value_proof"]
    fn cast_proof(context: *mut Proof, input: CastInput, target: u32, host: CastHost) -> usize;
    #[link_name = "bootstrap.value_proof_capture::bitcast_value_proof"]
    fn bitcast_proof(source: Source, target: u32, output: *mut ScalarRanges);
}

unsafe extern "C" fn bind_cast_domain(context: *mut Proof, component: usize, domain: *const IndexDomain) {
    unsafe { (*context).mark_domain(component, *domain) };
}

unsafe extern "C" fn clear_cast_address(context: *mut Proof, component: usize) {
    let addresses = unsafe { &mut *ptr::addr_of_mut!((*context).addresses) };
    if let Some(address) = addresses.get_mut(component) {
        *address = None;
    }
}

pub(super) fn cast(value: &Value, target: Scalar) -> Proof {
    let width = value.regs.len();
    let mut output = Proof {
        nonzero: vec![false; width],
        views: value.proof.views.clone(),
        addresses: value.proof.addresses.clone(),
        ..Proof::default()
    };
    output.ranges.resize_with(width, ScalarRanges::empty);
    output.domains.resize_with(width.max(value.proof.domains.len()), Domains::new);
    let context = &raw mut output;
    // All output pointers share the callback context's provenance. B writes a
    // row before the original refinement owner can update that same row.
    let input = unsafe {
        CastInput {
            source: Source::borrow(value),
            origins: &raw mut (*context).origins,
            conditions: &raw mut (*context).conditions,
            ranges: (*context).ranges.as_mut_ptr(),
            nonzero: (*context).nonzero.as_mut_ptr(),
            domains: (*context).domains.as_mut_ptr(),
        }
    };
    let domain_count = unsafe {
        cast_proof(context, input, target as u32, CastHost { bind_domain: bind_cast_domain, clear_address: clear_cast_address })
    };
    output.domains.truncate(domain_count);
    output
}

pub(super) fn bitcast(value: &Value, target: Scalar) -> Proof {
    let width = value.regs.len();
    let mut ranges = Vec::with_capacity(width);
    unsafe {
        bitcast_proof(Source::borrow(value), target as u32, ranges.as_mut_ptr());
        ranges.set_len(width);
    }
    Proof { ranges, ..Proof::default() }
}
