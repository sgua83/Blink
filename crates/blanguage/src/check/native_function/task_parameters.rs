use crate::ir::{dataflow, ArgumentOrigin, CallArgument, ElementStride, InstKind, Reg, Scalar, Ty, properties::{FIELD_HOST, FieldHost, TaskSlots, grow_task_slots, task_component_word}};
use crate::check::{Access, Builder, Value, bounds, outputs::TaskGuard, view::TaskInputCompletion};
use std::collections::BTreeMap;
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
    grow: unsafe extern "C" fn(*mut c_void, usize) -> TaskSlots,
    same_type: unsafe extern "C" fn(*const Ty, *const Ty) -> u32,
    initialize_type: unsafe extern "C" fn(*mut Ty, *const Ty),
    word: unsafe extern "C" fn(*const Ty, usize) -> u32,
    result: unsafe extern "C" fn(*const Ty) -> *const Ty,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::plan_parameters"]
    fn plan_parameters(output: *mut c_void, arguments: *mut c_void, start: usize,
        layout: PlanLayout, host: PlanHost, next: unsafe extern "C" fn(*mut c_void) -> Input) -> PlanCounts;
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

const PLAN_LAYOUT: PlanLayout = PlanLayout { stride: std::mem::size_of::<TaskCompletionParameter>(),
    result: std::mem::offset_of!(TaskCompletionParameter, result) };
const PLAN_HOST: PlanHost = PlanHost { fields: FIELD_HOST, grow: grow_task_slots::<TaskCompletionParameter>,
    same_type, initialize_type, word: task_component_word, result };

pub(in crate::check) fn task_completion_parameters<'a, P>(
    parameters: P,
    start: usize,
) -> (usize, Plan)
where
    P: IntoIterator<Item = (usize, Option<&'a Ty>)>,
{
    let mut rows = Vec::new();
    let mut arguments = parameters.into_iter();
    let counts = unsafe {
        plan_parameters(ptr::from_mut(&mut rows).cast(), ptr::from_mut(&mut arguments).cast(), start, PLAN_LAYOUT, PLAN_HOST, next::<P::IntoIter>)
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
struct WaitInput { ty: dataflow::Node, offset: u32 }
#[repr(C)]
struct WaitWord { offset: u32, scalar: Scalar }
#[repr(C)]
struct WaitHost {
    ir: dataflow::Host,
    next: unsafe extern "C" fn(*mut c_void) -> WaitInput,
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
            Some(value) => WaitInput { ty: dataflow::Node::ty(&value.layout), offset: value.offset },
            None => WaitInput { ty: dataflow::Node::EMPTY, offset: 0 },
        }
    }
    unsafe extern "C" fn append(output: *mut Ty, word: WaitWord) {
        unsafe { &mut *output }.components.push((word.scalar, word.offset));
    }
    let extent = WaitExtent { size: layout.size, alignment: layout.align };
    let host = WaitHost { ir: dataflow::HOST, next: next::<I>, append };
    let combined = unsafe { merge_wait_layout(ptr::from_mut(&mut inputs).cast(), layout, extent, host) };
    layout.size = combined.size;
    layout.align = combined.alignment;
}

pub(in crate::check) fn task_return_index(components: &[usize], component: usize) -> Option<usize> {
    let result = unsafe { b_task_return_index(components.as_ptr(), components.len(), component) };
    (result < components.len()).then_some(result)
}

#[repr(C)]
struct CompletionHeader {
    size: u32,
    payload: u32,
}

#[repr(C)]
struct CompletionReadHost {
    ir: dataflow::Host,
    local: unsafe extern "C" fn(*mut c_void, Scalar, usize) -> Reg,
    indexed: unsafe extern "C" fn(*mut c_void, Scalar, u32) -> Reg,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::completion_word"]
    fn completion_word(layout: dataflow::Node, word: WaitWord, ir: dataflow::Host) -> usize;
    #[link_name = "bootstrap.task_parameters::project_completion_slots"]
    fn project_completion_slots(output: dataflow::Node, slots: *const usize, input: dataflow::Node,
        base: u32, projected: *mut usize, ir: dataflow::Host) -> usize;
    #[link_name = "bootstrap.task_parameters::completion_return_index"]
    fn completion_return_index(result_count: usize, components: *const usize,
        count: usize, component: usize) -> usize;
    #[link_name = "bootstrap.task_parameters::initialize_completion"]
    fn initialize_completion(slots: *const usize, status: u32, header: CompletionHeader,
        context: *mut c_void, store: unsafe extern "C" fn(*mut c_void, usize, u32));
    #[link_name = "bootstrap.task_parameters::read_completion"]
    fn read_completion(layout: dataflow::Node, count: usize, slots: *const usize, registers: *mut Reg,
        context: *mut c_void, host: CompletionReadHost);
}

pub(in crate::check) fn task_input_slots(layout: &Ty, slots: &[usize], input: &TaskInputCompletion,
    payload: u32) -> Vec<usize> {
    let count = input.layout.components.len();
    let mut projected = Vec::with_capacity(count);
    let mapped = unsafe {
        project_completion_slots(
            dataflow::Node::ty(layout), slots.as_ptr(),
            dataflow::Node::ty(&input.layout), payload + input.offset, projected.as_mut_ptr(), dataflow::HOST,
        )
    };
    assert_eq!(mapped, count, "completion input field is missing from its containing layout");
    unsafe { projected.set_len(mapped) };
    projected
}

pub(super) fn completion_payload_slot(layout: &Ty, slots: &[usize], word: u32) -> usize {
    let (payload, _) = layout.task_completion_payload();
    let word = WaitWord { offset: payload + word, scalar: Scalar::U32 };
    slots[unsafe { completion_word(dataflow::Node::ty(layout), word, dataflow::HOST) }]
}

pub(super) fn completion_return_slot(slots: &[usize], result: &Ty, components: &[usize],
    component: usize) -> usize {
    let index = unsafe { completion_return_index(result.components.len(), components.as_ptr(), components.len(), component) };
    slots[index]
}

pub(in crate::check) fn initialize_task_completion(builder: &mut Builder<'_>, layout: &Ty, slots: &[usize]) {
    unsafe extern "C" fn store(context: *mut c_void, slot: usize, value: u32) {
        let builder = unsafe { &mut *context.cast::<Builder<'_>>() };
        let value = builder.constant(Scalar::U32, u64::from(value)).regs[0];
        builder.emit(InstKind::StoreLocal(slot, value));
    }
    let (payload, work) = layout.task_completion_payload();
    let header = CompletionHeader { size: work.size, payload };
    unsafe { initialize_completion(slots.as_ptr(), Ty::TASK_COMPLETION_PENDING, header, ptr::from_mut(builder).cast(), store) };
}

pub(in crate::check) fn read_task_completion(builder: &mut Builder<'_>, layout: &Ty, count: usize,
    slots: &[usize], forwarded: Option<([Reg; 2], Reg)>) -> Vec<Reg> {
    struct Reader<'a, 'b> {
        builder: &'a mut Builder<'b>,
        indexed: Option<([Reg; 2], Reg)>,
    }
    unsafe extern "C" fn local(context: *mut c_void, scalar: Scalar, slot: usize) -> Reg {
        let reader = unsafe { &mut *context.cast::<Reader<'_, '_>>() };
        let dst = reader.builder.reg(scalar);
        reader.builder.emit(InstKind::LoadLocal(dst, slot));
        dst
    }
    unsafe extern "C" fn indexed(context: *mut c_void, scalar: Scalar, word: u32) -> Reg {
        let reader = unsafe { &mut *context.cast::<Reader<'_, '_>>() };
        let (address, index) = reader.indexed.unwrap();
        let dst = reader.builder.reg(scalar);
        reader.builder.emit(InstKind::ViewLoad { dst, address, index, stride: ElementStride::Constant(1), word });
        dst
    }
    let mut reader = Reader { builder, indexed: forwarded };
    let mut registers = Vec::with_capacity(count);
    let host = CompletionReadHost { ir: dataflow::HOST, local, indexed };
    let slots = forwarded.map_or(slots.as_ptr(), |_| ptr::null());
    unsafe {
        read_completion(dataflow::Node::ty(layout), count, slots, registers.as_mut_ptr(), ptr::from_mut(&mut reader).cast(), host);
        registers.set_len(count);
    }
    registers
}

#[repr(C)]
struct PacketArgument {
    value: dataflow::Node,
    element: *const Ty,
    dataset_access: Access,
    borrowed: u32,
    parameter: usize,
}

#[repr(C)]
struct PacketNames {
    read: crate::ir::layout::Text,
    owned_position: crate::ir::layout::Text,
    dataset: crate::ir::layout::Text,
    frame: crate::ir::layout::Text,
    reference: dataflow::Node,
}

#[repr(C)]
struct PacketPlacement { offset: u32, cleanup: u32, field: usize, guard: usize }

#[repr(C)]
struct PacketField {
    placement: PacketPlacement,
    dataset: u32,
    prefix: crate::ir::layout::Text,
    access: crate::ir::layout::Text,
    ordinal: crate::ir::layout::Text,
}

#[repr(C)]
struct LaunchGuard { parameter: usize, applicable: u32 }

#[repr(C)]
struct PacketHost {
    ir: dataflow::Host,
    next: unsafe extern "C" fn(*mut c_void) -> PacketArgument,
    guard: unsafe extern "C" fn(*const c_void, usize) -> LaunchGuard,
    append: unsafe extern "C" fn(*mut c_void, PacketField),
}

#[repr(C)]
struct PackedArguments { extent: WaitExtent, completions: PlanCounts }

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::pack_task_arguments"]
    fn pack_task_arguments(context: *mut c_void, guards: usize, names: PacketNames, host: PacketHost,
        output: *mut c_void, layout: PlanLayout, planning: PlanHost) -> PackedArguments;
}

pub(in crate::check) fn task_argument_packet<'a>(builder: &mut Builder<'_>, arguments: Vec<CallArgument>,
    borrowed: BTreeMap<usize, Option<(Ty, Access)>>, guards: &'a [(usize, TaskGuard)])
    -> Option<(Value, Vec<TaskOutputPlace<'a>>, (usize, Plan))> {
    struct Packet<'a, 'b, 'g> {
        builder: &'a mut Builder<'b>,
        arguments: std::iter::Enumerate<std::vec::IntoIter<CallArgument>>,
        borrowed: BTreeMap<usize, Option<(Ty, Access)>>,
        guards: &'g [(usize, TaskGuard)],
        pending: Option<(usize, CallArgument)>,
        reference: &'a Ty,
        ty: Ty,
        registers: Vec<Reg>,
        places: Vec<TaskOutputPlace<'g>>,
    }
    unsafe extern "C" fn next(context: *mut c_void) -> PacketArgument {
        let packet = unsafe { &mut *context.cast::<Packet<'_, '_, '_>>() };
        packet.pending = packet.arguments.next();
        let Some((index, argument)) = &packet.pending else {
            return PacketArgument {
                value: dataflow::Node::EMPTY, element: ptr::null(), dataset_access: Access::Value,
                borrowed: 0, parameter: 0,
            };
        };
        let borrowed = packet.borrowed.get(index);
        let (element, dataset_access) = borrowed.and_then(Option::as_ref)
            .map_or((ptr::null(), Access::Value), |(ty, access)| (ptr::from_ref(ty), *access));
        let parameter = match argument.origin() {
            Some(ArgumentOrigin::Parameter { index, .. }) => *index,
            _ => usize::MAX,
        };
        PacketArgument {
            value: dataflow::Node::argument(argument), element, dataset_access,
            borrowed: u32::from(borrowed.is_some()), parameter,
        }
    }
    unsafe extern "C" fn guard(context: *const c_void, index: usize) -> LaunchGuard {
        let packet = unsafe { &*context.cast::<Packet<'_, '_, '_>>() };
        let (parameter, guard) = &packet.guards[index];
        LaunchGuard { parameter: *parameter, applicable: u32::from(guard.frame_output_type().is_some()) }
    }
    unsafe extern "C" fn append(context: *mut c_void, field: PacketField) {
        let packet = unsafe { &mut *context.cast::<Packet<'_, '_, '_>>() };
        let (index, argument) = packet.pending.take().unwrap();
        let placement = field.placement;
        let (ty, values, cleanup) = match argument {
            CallArgument::Value { ty, values, .. } => {
                let cleanup = if field.dataset != 0 {
                    let (element, access) = packet.borrowed.remove(&index).unwrap().unwrap();
                    let dataset = packet.ty.arguments.len();
                    packet.ty.arguments.push(element);
                    (placement.cleanup != 0).then_some((TaskCleanupType::Dataset(dataset), access))
                } else {
                    None
                };
                (ty, values, cleanup)
            }
            CallArgument::Reference { ty, access, address, .. } => {
                let dst = packet.builder.reg(Scalar::U64);
                packet.builder.emit(InstKind::PositionAddress { dst, address });
                ((*packet.reference).clone(), vec![dst],
                    (placement.cleanup != 0).then_some((TaskCleanupType::Position(ty), access)))
            }
        };
        if let Some((ty, access)) = cleanup {
            packet.places.push(TaskOutputPlace { field: placement.field, ty,
                guard: packet.guards.get(placement.guard).map(|(_, guard)| guard), access });
        }
        let mut name = unsafe { field.prefix.as_str() }.to_owned();
        name.push_str(unsafe { field.access.as_str() });
        name.push_str(unsafe { field.ordinal.as_str() });
        packet.ty.components.extend(ty.components.iter().map(|&(kind, word)| (kind, placement.offset + word)));
        packet.ty.fields.push((name, placement.offset, Box::new(ty)));
        packet.registers.extend(values);
    }

    let mut ty = Ty::unit();
    ty.name = "@task_arguments".into();
    let reference = Ty::builtin("address").unwrap();
    let mut packet = Packet { builder, arguments: arguments.into_iter().enumerate(), borrowed, guards, pending: None,
        reference: &reference, ty, registers: Vec::new(), places: Vec::new() };
    let names = PacketNames {
        read: Ty::TASK_READ_FIELD_PREFIX.into(),
        owned_position: Ty::TASK_OWNED_REFERENCE_PREFIX.into(),
        dataset: Ty::TASK_BORROWED_DATASET_PREFIX.into(),
        frame: "__blink_frame".into(),
        reference: dataflow::Node::ty(&reference),
    };
    let mut rows = Vec::new();
    let packed = unsafe {
        pack_task_arguments(ptr::from_mut(&mut packet).cast(), guards.len(), names, PacketHost { ir: dataflow::HOST, next, guard, append },
            ptr::from_mut(&mut rows).cast(), PLAN_LAYOUT, PLAN_HOST)
    };
    unsafe { rows.set_len(packed.completions.rows) };
    if packed.extent.alignment == 0 { return None; }
    packet.ty.size = packed.extent.size;
    packet.ty.align = packed.extent.alignment;
    Some((Value { ty: packet.ty, regs: packet.registers, proof: bounds::Proof::default(),
        uniform: false, literal: false, constant: None }, packet.places, (packed.completions.input, rows)))
}

#[repr(C)]
struct LaunchReady { owners: usize, present: u32 }

#[repr(C)]
struct LaunchOutputSpace { tail: u32, alignment: u32, width: u32 }

#[repr(C)]
struct LaunchOutputPlace { index: usize, base: u32, guarded: u32 }

#[repr(C)]
struct LaunchOutputLayoutHost {
    inspect: unsafe extern "C" fn(*mut c_void, usize) -> LaunchReady,
    append: unsafe extern "C" fn(*mut c_void, LaunchOutputPlace),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::layout_launch_outputs"]
    fn layout_launch_outputs(space: LaunchOutputSpace, count: usize, context: *mut c_void,
        host: LaunchOutputLayoutHost) -> u64;
}

enum TaskCleanupType { Position(Ty), Dataset(usize) }

pub(in crate::check) struct TaskOutputPlace<'a> {
    field: usize,
    ty: TaskCleanupType,
    guard: Option<&'a TaskGuard>,
    access: Access,
}

#[repr(C)]
pub(in crate::check) struct TaskOutputLocation<'a> {
    ty: dataflow::Node,
    layout: dataflow::Node,
    pub guard: Option<&'a TaskGuard>,
    packet: u32,
    writes: u32,
    pub base: u32,
    owner_offsets: dataflow::Span,
    owner_types: dataflow::Span,
}

pub(in crate::check) struct TaskOutput<'a> {
    pub location: TaskOutputLocation<'a>,
    pub owners: Vec<(u32, &'a Ty)>,
}

pub(in crate::check) struct TaskOutputLayout<'a> {
    pub tail: u32,
    pub outputs: Vec<TaskOutput<'a>>,
}

pub(in crate::check) fn task_output_layout<'a>(places: &'a [TaskOutputPlace<'a>],
    fields: &'a mut [(String, u32, Box<Ty>)], arguments: &'a [Ty], tail: u32) -> Option<TaskOutputLayout<'a>> {
    struct Layout<'a> {
        places: &'a [TaskOutputPlace<'a>],
        fields: std::slice::IterMut<'a, (String, u32, Box<Ty>)>,
        next_field: usize,
        arguments: &'a [Ty],
        pending_owners: Vec<(u32, &'a Ty)>,
        output: TaskOutputLayout<'a>,
    }

    unsafe extern "C" fn inspect(context: *mut c_void, index: usize) -> LaunchReady {
        let state = unsafe { &mut *context.cast::<Layout<'_>>() };
        let place = &state.places[index];
        let present = place.guard.is_some();
        if present {
            let ty = match &place.ty {
                TaskCleanupType::Position(ty) => ty,
                TaskCleanupType::Dataset(element) => &state.arguments[*element],
            };
            state.pending_owners = ty.task_output_owners();
        }
        LaunchReady { owners: state.pending_owners.len(), present: u32::from(present) }
    }

    unsafe extern "C" fn append(context: *mut c_void, row: LaunchOutputPlace) {
        let state = unsafe { &mut *context.cast::<Layout<'_>>() };
        let place = &state.places[row.index];
        let (name, offset, layout) = state.fields.nth(place.field - state.next_field).unwrap();
        state.next_field = place.field + 1;
        if row.guarded != 0 {
            name.push(':');
            name.push_str(&row.base.to_string());
        }
        let owners = std::mem::take(&mut state.pending_owners);
        let (ty, layout) = match &place.ty {
            TaskCleanupType::Position(ty) => (ty, dataflow::Node::EMPTY),
            TaskCleanupType::Dataset(element) => (&state.arguments[*element], dataflow::Node::ty(layout)),
        };
        let location = TaskOutputLocation {
            ty: dataflow::Node::ty(ty), layout, guard: place.guard, packet: *offset,
            writes: u32::from(place.access == Access::Write), base: row.base,
            owner_offsets: dataflow::Span::field(&owners, |owner| &owner.0),
            owner_types: dataflow::Span::field(&owners, |owner| &owner.1),
        };
        state.output.outputs.push(TaskOutput { location, owners });
    }

    let output = TaskOutputLayout { tail, outputs: Vec::with_capacity(places.len()) };
    let mut state = Layout { places, fields: fields.iter_mut(), next_field: 0, arguments, pending_owners: Vec::new(), output };
    let space = LaunchOutputSpace { tail, alignment: Scalar::Bool.align(), width: Scalar::Bool.size() };
    let host = LaunchOutputLayoutHost { inspect, append };
    let end = unsafe { layout_launch_outputs(space, places.len(), ptr::from_mut(&mut state).cast(), host) };
    state.output.tail = u32::try_from(end).ok()?;
    Some(state.output)
}
