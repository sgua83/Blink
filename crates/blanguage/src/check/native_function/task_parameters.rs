use crate::ir::{CallArgument, Scalar, Ty, properties::{FIELD_HOST, FieldHost, TaskSlots, grow_task_slots, task_component_word}};
use crate::check::view::TaskInputCompletion;
use std::{ffi::c_void, ptr};

#[repr(C)]
struct Input {
    ty: *const Ty,
    width: usize,
}

#[repr(C)]
struct Slot {
    input: usize,
    argument: usize,
    parent: usize,
    component: usize,
    nested: u32,
}

#[repr(C)]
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
struct PlanLayout { stride: usize, result: usize }

#[repr(C)]
struct PlanCounts { input: usize, rows: usize }

#[repr(C)]
struct PlanHost {
    fields: FieldHost,
    next: unsafe extern "C" fn(*mut c_void) -> Input,
    grow: unsafe extern "C" fn(*mut c_void, usize) -> TaskSlots,
    same_type: unsafe extern "C" fn(*const Ty, *const Ty) -> u32,
    initialize_type: unsafe extern "C" fn(*mut Ty, *const Ty),
    word: unsafe extern "C" fn(*const Ty, usize) -> u32,
    result: unsafe extern "C" fn(*const Ty) -> *const Ty,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::plan_parameters"]
    fn plan_parameters(output: *mut c_void, arguments: *mut c_void, start: usize,
        layout: PlanLayout, host: PlanHost) -> PlanCounts;
}

unsafe extern "C" fn next<'a, I: Iterator<Item = (usize, Option<&'a Ty>)>>(arguments: *mut c_void) -> Input {
    let arguments = unsafe { &mut *arguments.cast::<I>() };
    match arguments.next() {
        Some((width, ty)) => Input { ty: ty.map_or(ptr::null(), ptr::from_ref), width },
        None => Input { ty: ptr::null(), width: 0 },
    }
}

unsafe extern "C" fn same_type(left: *const Ty, right: *const Ty) -> u32 {
    u32::from(unsafe { *left == *right })
}

unsafe extern "C" fn initialize_type(destination: *mut Ty, result: *const Ty) {
    unsafe { destination.write((&*result).clone()) };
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
    let layout = PlanLayout { stride: std::mem::size_of::<TaskCompletionParameter>(),
        result: std::mem::offset_of!(TaskCompletionParameter, result) };
    let host = PlanHost { fields: FIELD_HOST, next: next::<P::IntoIter>,
        grow: grow_task_slots::<TaskCompletionParameter>, same_type, initialize_type, word: task_component_word, result };
    let counts = unsafe {
        plan_parameters(ptr::from_mut(&mut rows).cast(), ptr::from_mut(&mut arguments).cast(), start, layout, host)
    };
    unsafe { rows.set_len(counts.rows) };
    (counts.input, rows)
}

pub(in crate::check) fn task_argument_slots(argument: &CallArgument) -> (usize, Option<&Ty>) {
    match argument {
        CallArgument::Value { ty, .. } => (ty.components.len(), Some(ty)),
        CallArgument::Reference { .. } => (2, None),
    }
}

#[repr(C)]
struct WaitExtent { size: u32, alignment: u32 }
#[repr(C)]
struct WaitInput { ty: *const Ty, components: usize, offset: u32, extent: WaitExtent }
#[repr(C)]
struct WaitWord { offset: u32, scalar: Scalar }
#[repr(C)]
struct WaitHost {
    next: unsafe extern "C" fn(*mut c_void) -> WaitInput,
    word: unsafe extern "C" fn(*const Ty, usize) -> WaitWord,
    append: unsafe extern "C" fn(*mut Ty, WaitWord),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::merge_wait_layout"]
    fn merge_wait_layout(inputs: *mut c_void, output: *mut Ty, extent: WaitExtent, host: WaitHost) -> WaitExtent;
    #[link_name = "bootstrap.task_parameters::task_return_index"]
    fn b_task_return_index(components: *const usize, count: usize, component: usize) -> usize;
}

pub(in crate::check) fn merge_task_wait_outputs<'a, I>(layout: &mut Ty, mut inputs: I)
where
    I: Iterator<Item = &'a TaskInputCompletion>,
{
    unsafe extern "C" fn next<'a, I: Iterator<Item = &'a TaskInputCompletion>>(inputs: *mut c_void) -> WaitInput {
        let inputs = unsafe { &mut *inputs.cast::<I>() };
        match inputs.next() {
            Some(value) => WaitInput {
                ty: &value.layout, components: value.layout.components.len(), offset: value.offset,
                extent: WaitExtent { size: value.layout.size, alignment: value.layout.align },
            },
            None => WaitInput { ty: ptr::null(), components: 0, offset: 0, extent: WaitExtent { size: 0, alignment: 0 } },
        }
    }
    unsafe extern "C" fn word(input: *const Ty, index: usize) -> WaitWord {
        let (scalar, offset) = unsafe { &*input }.components[index];
        WaitWord { offset, scalar }
    }
    unsafe extern "C" fn append(output: *mut Ty, word: WaitWord) {
        unsafe { &mut *output }.components.push((word.scalar, word.offset));
    }
    let extent = WaitExtent { size: layout.size, alignment: layout.align };
    let host = WaitHost { next: next::<I>, word, append };
    let combined = unsafe { merge_wait_layout(ptr::from_mut(&mut inputs).cast(), layout, extent, host) };
    layout.size = combined.size;
    layout.align = combined.alignment;
}

pub(in crate::check) fn task_return_index(components: &[usize], component: usize) -> Option<usize> {
    let result = unsafe { b_task_return_index(components.as_ptr(), components.len(), component) };
    (result < components.len()).then_some(result)
}
