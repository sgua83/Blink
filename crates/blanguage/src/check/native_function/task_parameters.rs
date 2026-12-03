use crate::ir::{CallArgument, Ty, properties::{FIELD_HOST, FieldHost}};
use std::{ffi::c_void, ptr};

#[repr(C)]
struct Input {
    ty: *const Ty,
    width: usize,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct Slot {
    input: usize,
    argument: usize,
    parent: usize,
    component: usize,
    nested: u32,
}

pub(in crate::check) struct TaskCompletionParameter {
    slot: Slot,
    pub result: Ty,
}

impl TaskCompletionParameter {
    pub(in crate::check) fn input(&self) -> usize {
        self.slot.input
    }

    pub(in crate::check) fn parent(&self) -> Option<(usize, usize)> {
        (self.slot.nested != 0).then_some((self.slot.parent, self.slot.component))
    }

    pub(super) fn argument_register(&self, arguments: &[CallArgument]) -> usize {
        let CallArgument::Value { values, .. } = &arguments[self.slot.argument] else { unreachable!() };
        values[self.slot.component]
    }
}

type Plan = Vec<TaskCompletionParameter>;

#[repr(C)]
struct PlanHost {
    fields: FieldHost,
    next: unsafe extern "C" fn(*mut c_void) -> Input,
    length: unsafe extern "C" fn(*const c_void) -> usize,
    slot: unsafe extern "C" fn(*const c_void, usize) -> Slot,
    same_type: unsafe extern "C" fn(*const c_void, usize, *const Ty) -> u32,
    append: unsafe extern "C" fn(*mut c_void, Slot, *const Ty) -> usize,
    word: unsafe extern "C" fn(*const Ty, usize) -> u32,
    result: unsafe extern "C" fn(*const Ty) -> *const Ty,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::plan_parameters"]
    fn plan_parameters(rows: *mut c_void, arguments: *mut c_void, start: usize, host: PlanHost) -> usize;
}

unsafe extern "C" fn next<'a, I: Iterator<Item = (usize, Option<&'a Ty>)>>(arguments: *mut c_void) -> Input {
    let arguments = unsafe { &mut *arguments.cast::<I>() };
    match arguments.next() {
        Some((width, ty)) => Input { ty: ty.map_or(ptr::null(), ptr::from_ref), width },
        None => Input { ty: ptr::null(), width: 0 },
    }
}

unsafe extern "C" fn length(rows: *const c_void) -> usize {
    unsafe { &*rows.cast::<Plan>() }.len()
}

unsafe extern "C" fn slot(rows: *const c_void, index: usize) -> Slot {
    (unsafe { &*rows.cast::<Plan>() })[index].slot
}

unsafe extern "C" fn same_type(rows: *const c_void, index: usize, result: *const Ty) -> u32 {
    let rows = unsafe { &*rows.cast::<Plan>() };
    u32::from(rows[index].result == *unsafe { &*result })
}

unsafe extern "C" fn append(rows: *mut c_void, slot: Slot, result: *const Ty) -> usize {
    let rows = unsafe { &mut *rows.cast::<Plan>() };
    let index = rows.len();
    rows.push(TaskCompletionParameter { slot, result: unsafe { &*result }.clone() });
    index
}

unsafe extern "C" fn word(ty: *const Ty, index: usize) -> u32 {
    let ty = unsafe { &*ty };
    ty.components[index].1
}

unsafe extern "C" fn result(task: *const Ty) -> *const Ty {
    let task = unsafe { &*task };
    &task.arguments[0]
}

pub(in crate::check) fn task_completion_parameters<'a, P>(
    parameters: P,
    start: usize,
) -> (usize, Plan)
where
    P: IntoIterator<Item = (usize, Option<&'a Ty>)>,
{
    let mut rows = Vec::new();
    let mut arguments = parameters.into_iter();
    let host = PlanHost { fields: FIELD_HOST, next: next::<P::IntoIter>, length, slot, same_type, append, word, result };
    let end = unsafe {
        plan_parameters(ptr::from_mut(&mut rows).cast(), ptr::from_mut(&mut arguments).cast(), start, host)
    };
    (end, rows)
}

pub(in crate::check) fn task_argument_slots(argument: &CallArgument) -> (usize, Option<&Ty>) {
    match argument {
        CallArgument::Value { ty, .. } => (ty.components.len(), Some(ty)),
        CallArgument::Reference { .. } => (2, None),
    }
}
