//! Lend native function bodies and their disjoint contract flags to B.
use super::{Module, Unit};
use crate::ir::dataflow::{self, Host, Span};
use std::collections::{BTreeMap, BTreeSet, btree_map};
use std::ffi::c_void;
use std::ptr;

#[repr(C)]
pub(super) struct Text {
    pub(super) data: *const u8,
    pub(super) length: usize,
}

impl Text {
    pub(super) fn of(value: &str) -> Self {
        Self { data: value.as_ptr(), length: value.len() }
    }
}

#[repr(C)]
struct EffectUnit {
    name: Text,
    code: Span,
    roots: Span,
    outputs: Span,
    flag: *mut bool,
}

type Failures<'a> = btree_map::IterMut<'a, String, Option<Unit>>;
type Frames<'a> = btree_map::IterMut<'a, String, Unit>;

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.ir_call_effects::infer_call_effects"]
    fn infer(
        count: usize,
        cursor: *mut c_void,
        next: unsafe extern "C-unwind" fn(*mut c_void) -> EffectUnit,
        ir: Host,
        failures: u32,
    );
}

unsafe extern "C-unwind" fn next_failure(cursor: *mut c_void) -> EffectUnit {
    let units = unsafe { &mut *cursor.cast::<Failures<'_>>() };
    let (name, unit) = units.next().unwrap();
    let Unit { contract, function, .. } = unit.as_mut().unwrap();
    EffectUnit {
        name: Text::of(name),
        code: function.as_ref().map_or(Span::EMPTY, |function| Span::slice(&function.body.code)),
        roots: Span::EMPTY,
        outputs: Span::EMPTY,
        flag: &mut contract.fallible,
    }
}

unsafe extern "C-unwind" fn next_frame(cursor: *mut c_void) -> EffectUnit {
    let units = unsafe { &mut *cursor.cast::<Frames<'_>>() };
    let (name, Unit { contract, function, .. }) = units.next().unwrap();
    let (code, roots, outputs) = function.as_ref().map_or(
        (Span::EMPTY, Span::EMPTY, Span::EMPTY),
        |function| {
            let body = &function.body;
            (Span::slice(&body.code), Span::slice(&body.inputs[..2]), Span::slice(&body.outputs))
        },
    );
    EffectUnit { name: Text::of(name), code, roots, outputs, flag: &mut contract.frame }
}

pub(super) fn fallibility(module: &mut Module) {
    let mut units = module.units.iter_mut();
    // B finishes all reads and writes before releasing the disjoint Unit loans.
    unsafe { infer(units.len(), ptr::from_mut(&mut units).cast(), next_failure, dataflow::HOST, 1) }
}

pub(super) fn frame(units: &mut BTreeMap<String, Unit>) -> BTreeSet<String> {
    let mut cursor = units.iter_mut();
    unsafe { infer(cursor.len(), ptr::from_mut(&mut cursor).cast(), next_frame, dataflow::HOST, 0) }
    units.iter().filter(|(_, unit)| unit.contract.frame).map(|(name, _)| name.clone()).collect()
}
