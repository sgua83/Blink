//! Blink owns named task input snapshots. Types and Builder operations retain their native owners.
use super::*;
use super::contract_condition::{Bytes, SnapshotRoot, TaskWord, visit_input_names};
use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
use std::ffi::c_void;
use std::ptr;

type Address = *mut c_void;

#[repr(C)]
#[derive(Clone, Copy)]
struct SnapshotOperand {
    value: bounds::Operand,
    present: u32,
}

impl From<Option<bounds::Operand>> for SnapshotOperand {
    fn from(value: Option<bounds::Operand>) -> Self {
        Self {
            value: value.unwrap_or(bounds::Operand::Constant(Scalar::U32, 0)),
            present: u32::from(value.is_some()),
        }
    }
}

impl SnapshotOperand {
    fn operand(self) -> Option<bounds::Operand> { (self.present != 0).then_some(self.value) }
}

impl Native for SnapshotOperand {
    fn empty() -> Self { None.into() }

    unsafe fn write(&self, output: Slot) {
        unsafe { self.operand().write(output) };
    }

    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let mut value = None::<bounds::Operand>;
        let status = unsafe { Native::read(context, &mut value) };
        if status == ReadStatus::Success { *output = value.into(); }
        status
    }
}

#[repr(u32)]
enum SnapshotNames { Output, Parameter }

#[repr(C)]
struct SnapshotArgument {
    identity: ValueIdentity,
    ranges: *const crate::ir::scalar_ranges::BitRange,
    count: usize,
    exists: u32,
    symbolic: u32,
}

#[repr(C)]
struct SnapshotRow {
    name: Bytes,
    ty: *const Ty,
    words: *const SnapshotOperand,
    count: usize,
}

#[repr(C)]
struct SnapshotInput {
    key: Bytes,
    value: *const Value,
    ty: *const Ty,
    components: usize,
    literal: u32,
}

#[repr(C)]
struct CaptureHost {
    roots: unsafe extern "C" fn(Address, usize, Address, SnapshotRoot),
    next: unsafe extern "C" fn(Address) -> SnapshotInput,
    word: unsafe extern "C" fn(*const Value, usize, u32) -> SnapshotOperand,
    keep_type: unsafe extern "C" fn(*const Ty) -> *const Ty,
    drop_type: unsafe extern "C" fn(*const Ty),
}

#[repr(C)]
struct MaterializeHost {
    word: unsafe extern "C" fn(Address, SnapshotOperand) -> TaskWord,
    constant: unsafe extern "C" fn(Address, Scalar, u64) -> Reg,
    append: unsafe extern "C" fn(Address, Reg),
    finish: unsafe extern "C" fn(Address, SnapshotRow),
}

#[repr(C)]
struct Cursor { front: usize, back: usize }

#[derive(Default)]
#[repr(C)]
pub(super) struct TaskSnapshots {
    records: Address,
    root: usize,
    count: usize,
    capacity: usize,
}

// The native store mutates only through an exclusive borrow. Each retained Ty
// has its own shared lifetime. Read cursors borrow storage without retaining it.
unsafe impl Send for TaskSnapshots where Ty: Send + Sync {}
unsafe impl Sync for TaskSnapshots where Ty: Send + Sync {}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::capture_task_snapshots"]
    fn capture_snapshots(output: &mut TaskSnapshots, clauses: usize, context: Address, host: CaptureHost);
    #[link_name = "bootstrap.task_parameters::insert_task_snapshot"]
    fn insert_snapshot(output: &mut TaskSnapshots, row: SnapshotRow, drop_type: unsafe extern "C" fn(*const Ty));
    #[link_name = "bootstrap.task_parameters::clone_task_snapshots"]
    fn clone_snapshots(source: &TaskSnapshots, output: &mut TaskSnapshots,
        retain_type: unsafe extern "C" fn(*const Ty) -> *const Ty);
    #[link_name = "bootstrap.task_parameters::clear_task_snapshots"]
    fn clear_snapshots(output: &mut TaskSnapshots, drop_type: unsafe extern "C" fn(*const Ty));
    #[link_name = "bootstrap.task_parameters::task_snapshot_cursor"]
    fn snapshot_cursor(source: &TaskSnapshots) -> Cursor;
    #[link_name = "bootstrap.task_parameters::next_task_snapshot"]
    fn next_snapshot(source: &TaskSnapshots, cursor: &mut Cursor) -> *const SnapshotRow;
    #[link_name = "bootstrap.task_parameters::bind_task_snapshot_names"]
    fn bind_snapshot_names(output: &mut TaskSnapshots, bindings: &bounds::OutputBindings, role: SnapshotNames);
    #[link_name = "bootstrap.task_parameters::bind_task_snapshot_arguments"]
    fn bind_snapshot_arguments(output: &mut TaskSnapshots, context: *const c_void, preserve_unbound: u32,
        find: unsafe extern "C" fn(*const c_void, &ValueIdentity) -> SnapshotArgument);
    #[link_name = "bootstrap.task_parameters::materialize_task_conditions"]
    fn materialize_snapshots(source: &TaskSnapshots, context: Address, host: MaterializeHost) -> u32;
    #[link_name = "codec.value_format::contract_write_text"]
    fn write_text(value: Bytes, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
}

unsafe extern "C" fn keep_type(ty: *const Ty) -> *const Ty {
    Arc::into_raw(Arc::new(unsafe { &*ty }.clone()))
}

unsafe extern "C" fn retain_type(ty: *const Ty) -> *const Ty {
    unsafe { Arc::increment_strong_count(ty) };
    ty
}

unsafe extern "C" fn drop_type(ty: *const Ty) {
    drop(unsafe { Arc::from_raw(ty) });
}

impl Clone for TaskSnapshots {
    fn clone(&self) -> Self {
        let mut output = Self::default();
        unsafe { clone_snapshots(self, &mut output, retain_type) };
        output
    }
}

impl Drop for TaskSnapshots {
    fn drop(&mut self) {
        unsafe { clear_snapshots(self, drop_type) };
    }
}

impl TaskSnapshots {
    pub(super) fn capture(clauses: &[(Vec<usize>, OutputCondition)], inputs: &BTreeMap<String, Value>) -> Self {
        struct Capture<'a> {
            clauses: &'a [(Vec<usize>, OutputCondition)],
            input: std::collections::btree_map::Iter<'a, String, Value>,
        }

        unsafe extern "C" fn roots(context: Address, index: usize, output: Address, emit: SnapshotRoot) {
            let state = unsafe { &*context.cast::<Capture<'_>>() };
            visit_input_names(&state.clauses[index].1, output, emit);
        }

        unsafe extern "C" fn next(context: Address) -> SnapshotInput {
            let state = unsafe { &mut *context.cast::<Capture<'_>>() };
            match state.input.next() {
                Some((key, value)) => SnapshotInput { key: Bytes::of(key), value, ty: &value.ty,
                    components: value.regs.len(), literal: u32::from(value.constant.is_some()) },
                None => SnapshotInput { key: Bytes { data: ptr::null(), count: 0 }, value: ptr::null(),
                    ty: ptr::null(), components: 0, literal: 0 },
            }
        }

        unsafe extern "C" fn word(value: *const Value, index: usize, literal: u32) -> SnapshotOperand {
            let value = unsafe { &*value };
            Some(if literal != 0 {
                bounds::Operand::Constant(value.ty.components[index].0, value.constant.as_ref().unwrap()[index])
            } else {
                bounds::Operand::Value(ValueIdentity::Register(value.regs[index]))
            }).into()
        }

        let mut output = Self::default();
        let mut state = Capture { clauses, input: inputs.iter() };
        let host = CaptureHost { roots, next, word, keep_type, drop_type };
        unsafe { capture_snapshots(&mut output, clauses.len(), ptr::from_mut(&mut state).cast(), host) };
        output
    }

    pub(super) fn bind_arguments(&mut self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>, preserve_unbound: bool) {
        unsafe extern "C" fn find(context: *const c_void, identity: &ValueIdentity) -> SnapshotArgument {
            let bindings = unsafe { &*context.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
            let Some(proof) = bindings.get(identity) else {
                return SnapshotArgument { identity: *identity, ranges: ptr::null(), count: 0, exists: 0, symbolic: 0 };
            };
            let actual = proof.known_identity(0);
            let view = proof.element_view(0);
            SnapshotArgument { identity: actual.unwrap_or(*identity), ranges: view.ranges, count: view.count,
                exists: 1, symbolic: u32::from(actual.is_some()) }
        }
        unsafe { bind_snapshot_arguments(self, ptr::from_ref(bindings).cast(), u32::from(preserve_unbound), find) };
    }

    pub(super) fn bind_outputs(&mut self, bindings: &bounds::OutputBindings) {
        unsafe { bind_snapshot_names(self, bindings, SnapshotNames::Output) };
    }

    pub(super) fn bind_parameters(&mut self, bindings: &bounds::OutputBindings) {
        unsafe { bind_snapshot_names(self, bindings, SnapshotNames::Parameter) };
    }

    pub(super) fn materialize<F>(&self, builder: &mut Builder<'_>, map: F) -> Option<BTreeMap<String, Value>>
    where F: Fn(bounds::Operand) -> Option<bounds::Operand> {
        struct Output<'a, 'b, F> {
            builder: &'a mut Builder<'b>,
            registers: Vec<Reg>,
            values: BTreeMap<String, Value>,
            map: F,
        }

        unsafe extern "C" fn word<F>(context: Address, word: SnapshotOperand) -> TaskWord
        where F: Fn(bounds::Operand) -> Option<bounds::Operand> {
            let state = unsafe { &*context.cast::<Output<'_, '_, F>>() };
            word.operand().and_then(&state.map).into()
        }

        unsafe extern "C" fn constant<F>(context: Address, scalar: Scalar, bits: u64) -> Reg {
            let state = unsafe { &mut *context.cast::<Output<'_, '_, F>>() };
            state.builder.constant(scalar, bits).regs[0]
        }

        unsafe extern "C" fn append<F>(context: Address, register: Reg) {
            unsafe { &mut *context.cast::<Output<'_, '_, F>>() }.registers.push(register);
        }

        unsafe extern "C" fn finish<F>(context: Address, row: SnapshotRow) {
            let state = unsafe { &mut *context.cast::<Output<'_, '_, F>>() };
            state.values.insert(unsafe { row.name.text() }.to_owned(), Value {
                ty: unsafe { &*row.ty }.clone(), regs: std::mem::take(&mut state.registers),
                proof: bounds::Proof::default(), uniform: false, literal: false, constant: None,
            });
        }

        let mut state = Output { builder, registers: Vec::new(), values: BTreeMap::new(), map };
        let host = MaterializeHost { word: word::<F>, constant: constant::<F>, append: append::<F>, finish: finish::<F> };
        let complete = unsafe { materialize_snapshots(self, ptr::from_mut(&mut state).cast(), host) };
        (complete != 0).then_some(state.values)
    }
}

impl Native for TaskSnapshots {
    fn empty() -> Self { Self::default() }

    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" fn name(name: contracts::Address, output: Slot) {
            unsafe { write_text(*name.cast::<Bytes>(), output, contracts::append) };
        }

        unsafe extern "C" fn fields(source: contracts::Address, output: Slot) {
            let row = unsafe { &*source.cast::<SnapshotRow>() };
            let words = unsafe { std::slice::from_raw_parts(row.words, row.count) };
            unsafe {
                contracts::write_pair_with(row.ty.cast(), contracts::address(&words), output,
                    contracts::write_value::<Ty>, contracts::write_slice_value::<SnapshotOperand>);
            }
        }

        unsafe extern "C" fn row(source: contracts::Address, output: Slot) {
            let row = unsafe { *source.cast::<&SnapshotRow>() };
            unsafe { contracts::write_pair_with(contracts::address(&row.name), contracts::address(row), output, name, fields) };
        }

        let mut cursor = unsafe { snapshot_cursor(self) };
        let rows = std::iter::from_fn(|| unsafe { next_snapshot(self, &mut cursor).as_ref() });
        unsafe { contracts::write_entries(self.count, rows, output, row) };
    }

    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" fn row(context: Slot, destination: Slot) -> ReadStatus {
            let mut row = <(String, (Ty, Vec<SnapshotOperand>))>::empty();
            let status = unsafe { Native::read(context, &mut row) };
            if status == ReadStatus::Success {
                let (name, (ty, words)) = row;
                let row = SnapshotRow { name: Bytes::of(&name), ty: Arc::into_raw(Arc::new(ty)),
                    words: words.as_ptr(), count: words.len() };
                let destination = unsafe { &mut *destination.cast::<TaskSnapshots>() };
                unsafe { insert_snapshot(destination, row, drop_type) };
            }
            status
        }

        unsafe { contracts::read_entries(context, contracts::slot(output), row) }
    }
}
