//! The original Value supplies fields, and the original Proof owns each result.
use super::*;
use crate::ir::scalar_ranges::RangeInput;
use std::{mem::{offset_of, size_of}, ptr::{self, NonNull}};

#[repr(u32)]
enum CaptureKind { Full, Selected, Append, Returned, Projected }

#[repr(C)]
pub(super) struct Source {
    proof: *const Proof,
    registers: *const Reg,
    registers_count: usize,
    constants: *const Bits,
    scalar_fields: *const Scalar,
    scalar_stride: usize,
}

impl Source {
    pub(super) fn borrow(value: &Value) -> Self {
        let mut source = Self::proof(&value.proof, &value.ty);
        source.registers = value.regs.as_ptr();
        source.registers_count = value.regs.len();
        source.constants = value.constant.as_ref().map_or(ptr::null(), |bits| bits.as_ptr());
        source
    }

    pub(super) fn proof(proof: &Proof, ty: &Ty) -> Self {
        let components = ty.components.as_ptr().cast::<u8>();
        let scalar_fields = components.wrapping_add(offset_of!((Scalar, u32), 0)).cast();
        Self {
            proof,
            registers: ptr::null(),
            registers_count: ty.components.len(),
            constants: ptr::null(),
            scalar_fields,
            scalar_stride: size_of::<(Scalar, u32)>(),
        }
    }

    pub(super) fn scalar(proof: &Proof, scalar: &Scalar) -> Self {
        Self {
            proof,
            registers: ptr::null(),
            registers_count: 0,
            constants: ptr::null(),
            scalar_fields: scalar,
            scalar_stride: 0,
        }
    }
}

#[repr(C)]
struct Input {
    source: Source,
    output: *mut Proof,
    indices: *const usize,
    selected_count: usize,
    selected_width: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::capture_value_cases"]
    fn capture_cases(source: Source, component: usize) -> OwnedValueCases;
    #[link_name = "bootstrap.value_proof_capture::capture_value_condition"]
    fn capture_condition(source: Source, component: usize) -> Option<NonNull<StoredClause>>;
    #[link_name = "bootstrap.value_proof_capture::capture_value_proof"]
    fn capture(input: Input, kind: CaptureKind, host: ProofFieldHost);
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

pub(super) fn project_component_condition(value: &Value, component: usize) -> Condition {
    let OwnedValueCases { no, yes } = unsafe { capture_cases(Source::borrow(value), component) };
    Condition { cases: unsafe { [Clause::from_raw(no), Clause::from_raw(yes)] } }
}

fn write(value: &Value, output: &mut Proof, kind: CaptureKind, indices: &[usize], width: usize) {
    let input = Input {
        source: Source::borrow(value),
        output,
        indices: indices.as_ptr(),
        selected_count: indices.len(),
        selected_width: width,
    };
    unsafe { capture(input, kind, PROOF_FIELD_HOST) };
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

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::cast_value_proof"]
    fn cast_proof(source: Source, output: &mut Proof, target: u32, host: ProofFieldHost);
    #[link_name = "bootstrap.value_proof_capture::bitcast_value_proof"]
    fn bitcast_proof(source: Source, target: u32, output: &mut ProofRanges);
}

pub(super) fn cast(value: &Value, target: Scalar) -> Proof {
    let mut output = Proof::default();
    unsafe { cast_proof(Source::borrow(value), &mut output, target as u32, PROOF_FIELD_HOST) };
    output
}

pub(super) fn bitcast(value: &Value, target: Scalar) -> Proof {
    let mut output = Proof::default();
    unsafe { bitcast_proof(Source::borrow(value), target as u32, &mut output.ranges) };
    output
}
