//! The original Value supplies fields, and the original Proof owns each result.
use super::*;
use std::{ffi::c_void, ptr};

type Slot = *mut c_void;

#[repr(u32)]
enum CaptureKind { Full, Selected, Append, Returned }

#[repr(u32)]
enum ConditionSource { Missing, Stored, Derived }

#[repr(u32)]
enum Storage { None, Project, ProjectAddress, ConditionsOnly }

#[repr(u32)]
enum Preparation { PreserveStorage, PreserveReturn, AlignAddresses }

#[repr(C)]
struct Capture<'a> {
    value: &'a Value,
    ranges: &'a mut Vec<ScalarRanges>,
    nonzero: &'a mut Vec<bool>,
    conditions: &'a mut ConditionSlots,
    domains: &'a mut Vec<Domains>,
    views: &'a mut Vec<view::Borrow>,
    addresses: &'a mut Vec<Option<address::Identity>>,
}

#[repr(C)]
struct Input {
    origins: *const OriginRows,
    output_origins: *mut OriginRows,
    registers: *const Reg,
    registers_count: usize,
    indices: *const usize,
    selected_count: usize,
    selected_width: usize,
    source_addresses: u32,
    output_addresses: u32,
}

#[repr(C)]
struct Host {
    scalar: unsafe extern "C" fn(Slot, usize) -> u32,
    prepare: unsafe extern "C" fn(Slot, Preparation, usize),
    row: unsafe extern "C" fn(Slot, usize, ConditionSource, Storage),
}

unsafe extern "C" {
    #[link_name = "bootstrap.value_proof_capture::value_condition_source"]
    fn condition_source(scalar: u32) -> ConditionSource;
    #[link_name = "bootstrap.value_proof_capture::capture_value_proof"]
    fn capture(context: Slot, input: Input, kind: CaptureKind, host: Host);
}

fn read_condition(value: &Value, component: usize, source: ConditionSource) -> Option<SharedCondition> {
    match source {
        ConditionSource::Missing => None,
        ConditionSource::Stored => value.proof.conditions.get(component).cloned().flatten(),
        ConditionSource::Derived => Some(Condition::component(value, component).shared()),
    }
}

pub(super) fn value_condition(value: &Value, component: usize) -> Option<SharedCondition> {
    let scalar = value.ty.components[component].0;
    read_condition(value, component, unsafe { condition_source(scalar as u32) })
}

unsafe extern "C" fn scalar(context: Slot, component: usize) -> u32 {
    unsafe { &*context.cast::<Capture<'_>>() }.value.ty.components[component].0 as u32
}

unsafe extern "C" fn prepare(context: Slot, mode: Preparation, count: usize) {
    let state = unsafe { &mut *context.cast::<Capture<'_>>() };
    let original = &state.value.proof;
    match mode {
        Preparation::AlignAddresses => state.addresses.resize_with(count, || None),
        Preparation::PreserveStorage | Preparation::PreserveReturn => {
            state.domains.clone_from(&original.domains);
            state.views.clone_from(&original.views);
            state.addresses.clone_from(&original.addresses);
            if matches!(mode, Preparation::PreserveReturn) {
                state.ranges.clone_from(&original.ranges);
                state.nonzero.clone_from(&original.nonzero);
            }
        }
    }
}

unsafe extern "C" fn row(context: Slot, component: usize, condition: ConditionSource, storage: Storage) {
    let state = unsafe { &mut *context.cast::<Capture<'_>>() };
    let value = state.value;
    if !matches!(storage, Storage::ConditionsOnly) {
        let (range, nonzero) = if matches!(condition, ConditionSource::Missing) {
            (ScalarRanges::default(), false)
        } else {
            value.component_numeric_facts(component)
        };
        state.ranges.push(range);
        state.nonzero.push(nonzero);
    }
    state.conditions.push(read_condition(value, component, condition));
    if matches!(storage, Storage::Project | Storage::ProjectAddress) {
        state.domains.push(value.proof.domains(component).into_owned());
        state.views.push(value.proof.view_borrow(component));
    }
    if matches!(storage, Storage::ProjectAddress) {
        state.addresses.push(value.proof.addresses.get(component).cloned().flatten());
    }
}

fn write(value: &Value, output: &mut Proof, kind: CaptureKind, indices: &[usize], width: usize) {
    let input = Input {
        origins: &value.proof.origins,
        output_origins: &mut output.origins,
        registers: value.regs.as_ptr(),
        registers_count: value.regs.len(),
        indices: indices.as_ptr(),
        selected_count: indices.len(),
        selected_width: width,
        source_addresses: u32::from(!value.proof.addresses.is_empty()),
        output_addresses: u32::from(!output.addresses.is_empty()),
    };
    let mut state = Capture { value, ranges: &mut output.ranges, nonzero: &mut output.nonzero,
        conditions: &mut output.conditions, domains: &mut output.domains, views: &mut output.views,
        addresses: &mut output.addresses };
    unsafe { capture(ptr::from_mut(&mut state).cast(), input, kind, Host { scalar, prepare, row }); }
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
    let count = value.regs.len();
    output.ranges.reserve(count);
    output.nonzero.reserve(count);
    write(value, output, CaptureKind::Append, &[], 0);
}

pub(super) fn returned(value: &Value) -> Proof {
    let mut output = Proof::default();
    write(value, &mut output, CaptureKind::Returned, &[], 0);
    output
}
