use crate::ir::{ArgumentOrigin, CallArgument, ElementStride, InstKind, Reg, Scalar, Ty, properties::{FIELD_HOST, FieldHost, TaskSlots, grow_task_slots, task_component_word}};
use crate::check::{Access, Builder, Value, application::TaskOutputSelection, bounds, outputs::TaskGuard, view::TaskInputCompletion};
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
    unsafe extern "C" fn append(output: *mut Ty, word: WaitWord) {
        unsafe { &mut *output }.components.push((word.scalar, word.offset));
    }
    let extent = WaitExtent { size: layout.size, alignment: layout.align };
    let host = WaitHost { next: next::<I>, word: completion_field, append };
    let combined = unsafe { merge_wait_layout(ptr::from_mut(&mut inputs).cast(), layout, extent, host) };
    layout.size = combined.size;
    layout.align = combined.alignment;
}

pub(in crate::check) fn task_return_index(components: &[usize], component: usize) -> Option<usize> {
    let result = unsafe { b_task_return_index(components.as_ptr(), components.len(), component) };
    (result < components.len()).then_some(result)
}

unsafe extern "C" fn completion_field(input: *const Ty, index: usize) -> WaitWord {
    let (scalar, offset) = unsafe { &*input }.components[index];
    WaitWord { offset, scalar }
}

#[repr(C)]
struct CompletionFields {
    ty: *const Ty,
    count: usize,
}

#[repr(C)]
struct CompletionHeader {
    size: u32,
    payload: u32,
}

#[repr(C)]
struct CompletionReadHost {
    inspect: unsafe extern "C" fn(*const Ty, usize) -> WaitWord,
    local: unsafe extern "C" fn(*mut c_void, Scalar, usize) -> Reg,
    indexed: unsafe extern "C" fn(*mut c_void, Scalar, u32) -> Reg,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::completion_word"]
    fn completion_word(fields: CompletionFields, word: WaitWord,
        inspect: unsafe extern "C" fn(*const Ty, usize) -> WaitWord) -> usize;
    #[link_name = "bootstrap.task_parameters::project_completion_slots"]
    fn project_completion_slots(output: CompletionFields, slots: *const usize, input: CompletionFields,
        base: u32, projected: *mut usize, inspect: unsafe extern "C" fn(*const Ty, usize) -> WaitWord) -> usize;
    #[link_name = "bootstrap.task_parameters::completion_return_index"]
    fn completion_return_index(result_count: usize, components: *const usize,
        count: usize, component: usize) -> usize;
    #[link_name = "bootstrap.task_parameters::initialize_completion"]
    fn initialize_completion(slots: *const usize, status: u32, header: CompletionHeader,
        context: *mut c_void, store: unsafe extern "C" fn(*mut c_void, usize, u32));
    #[link_name = "bootstrap.task_parameters::read_completion"]
    fn read_completion(fields: CompletionFields, slots: *const usize, registers: *mut Reg,
        context: *mut c_void, host: CompletionReadHost);
}

pub(in crate::check) fn task_input_slots(layout: &Ty, slots: &[usize], input: &TaskInputCompletion,
    payload: u32) -> Vec<usize> {
    let count = input.layout.components.len();
    let mut projected = Vec::with_capacity(count);
    let mapped = unsafe {
        project_completion_slots(
            CompletionFields { ty: layout, count: layout.components.len() }, slots.as_ptr(),
            CompletionFields { ty: &input.layout, count }, payload + input.offset, projected.as_mut_ptr(), completion_field,
        )
    };
    assert_eq!(mapped, count, "completion input field is missing from its containing layout");
    unsafe { projected.set_len(mapped) };
    projected
}

pub(super) fn completion_payload_slot(layout: &Ty, slots: &[usize], word: u32) -> usize {
    let (payload, _) = layout.task_completion_payload();
    let fields = CompletionFields { ty: layout, count: layout.components.len() };
    let word = WaitWord { offset: payload + word, scalar: Scalar::U32 };
    slots[unsafe { completion_word(fields, word, completion_field) }]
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
    let fields = CompletionFields { ty: layout, count };
    let host = CompletionReadHost { inspect: completion_field, local, indexed };
    let slots = forwarded.map_or(slots.as_ptr(), |_| ptr::null());
    unsafe {
        read_completion(fields, slots, registers.as_mut_ptr(), ptr::from_mut(&mut reader).cast(), host);
        registers.set_len(count);
    }
    registers
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum PacketArgumentKind { End, Frame, Value, Position }

#[repr(u32)]
enum PacketFieldMode { Value, Read, OwnedPosition, ReadDataset, WriteDataset, InOutDataset }

#[repr(C)]
struct PacketArgument {
    extent: WaitExtent,
    kind: PacketArgumentKind,
    mode: PacketFieldMode,
    owns_position: u32,
}

#[repr(C)]
struct PacketField {
    offset: u32,
    mode: PacketFieldMode,
    ordinal: usize,
}

#[repr(C)]
struct PacketHost {
    next: unsafe extern "C" fn(*mut c_void) -> PacketArgument,
    append: unsafe extern "C" fn(*mut c_void, PacketField),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::pack_task_arguments"]
    fn pack_task_arguments(context: *mut c_void, host: PacketHost) -> WaitExtent;
}

pub(in crate::check) fn task_argument_packet(builder: &mut Builder<'_>, arguments: Vec<CallArgument>,
    borrowed: &BTreeMap<usize, Option<(Ty, Access)>>) -> Option<Value> {
    struct Packet<'a, 'b> {
        builder: &'a mut Builder<'b>,
        arguments: std::iter::Enumerate<std::vec::IntoIter<CallArgument>>,
        borrowed: &'a BTreeMap<usize, Option<(Ty, Access)>>,
        pending: Option<(usize, CallArgument)>,
        reference: Ty,
        ty: Ty,
        registers: Vec<Reg>,
    }
    unsafe extern "C" fn next(context: *mut c_void) -> PacketArgument {
        let packet = unsafe { &mut *context.cast::<Packet<'_, '_>>() };
        packet.pending = packet.arguments.next();
        let Some((index, argument)) = &packet.pending else {
            return PacketArgument { extent: WaitExtent { size: 0, alignment: 1 },
                kind: PacketArgumentKind::End, mode: PacketFieldMode::Value, owns_position: 0 };
        };
        let (ty, kind, owns_position) = match argument {
            CallArgument::Value { ty, .. } if ty.name == "__blink_frame" =>
                (ty, PacketArgumentKind::Frame, false),
            CallArgument::Value { ty, .. } => (ty, PacketArgumentKind::Value, false),
            CallArgument::Reference { ty, access, .. } =>
                (&packet.reference, PacketArgumentKind::Position, access.writes() && ty.owns_resources()),
        };
        let borrowed = if owns_position || matches!(kind, PacketArgumentKind::Frame) { None } else { packet.borrowed.get(index) };
        let mode = match borrowed {
            Some(Some((_, Access::Read))) => PacketFieldMode::ReadDataset,
            Some(Some((_, Access::Write))) => PacketFieldMode::WriteDataset,
            Some(Some((_, Access::InOut))) => PacketFieldMode::InOutDataset,
            Some(Some(_)) => unreachable!(),
            Some(None) => PacketFieldMode::Read,
            None => PacketFieldMode::Value,
        };
        PacketArgument {
            extent: WaitExtent { size: ty.size, alignment: ty.align },
            kind, mode, owns_position: u32::from(owns_position),
        }
    }
    unsafe extern "C" fn append(context: *mut c_void, field: PacketField) {
        let packet = unsafe { &mut *context.cast::<Packet<'_, '_>>() };
        let (index, argument) = packet.pending.take().unwrap();
        let (ty, values) = match argument {
            CallArgument::Value { ty, values, .. } => (ty, values),
            CallArgument::Reference { address, .. } => {
                let dst = packet.builder.reg(Scalar::U64);
                packet.builder.emit(InstKind::PositionAddress { dst, address });
                (packet.reference.clone(), vec![dst])
            },
        };
        let ordinal = field.ordinal;
        let name = match field.mode {
            PacketFieldMode::Value => ordinal.to_string(),
            PacketFieldMode::Read => format!("{}{ordinal}", Ty::TASK_READ_FIELD_PREFIX),
            PacketFieldMode::OwnedPosition => format!("{}{ordinal}", Ty::TASK_OWNED_REFERENCE_PREFIX),
            mode => {
                let (element, _) = packet.borrowed[&index].as_ref().unwrap();
                packet.ty.arguments.push(element.clone());
                let access = match mode {
                    PacketFieldMode::ReadDataset => "read",
                    PacketFieldMode::WriteDataset => "write",
                    PacketFieldMode::InOutDataset => "inout",
                    _ => unreachable!(),
                };
                format!("{}{access}:{ordinal}", Ty::TASK_BORROWED_DATASET_PREFIX)
            },
        };
        packet.ty.components.extend(ty.components.iter().map(|&(kind, word)| (kind, field.offset + word)));
        packet.ty.fields.push((name, field.offset, Box::new(ty)));
        packet.registers.extend(values);
    }

    let mut ty = Ty::unit();
    ty.name = "@task_arguments".into();
    let mut packet = Packet { builder, arguments: arguments.into_iter().enumerate(), borrowed, pending: None,
        reference: Ty::builtin("address").unwrap(), ty, registers: Vec::new() };
    let extent = unsafe { pack_task_arguments(ptr::from_mut(&mut packet).cast(), PacketHost { next, append }) };
    if extent.alignment == 0 { return None; }
    packet.ty.size = extent.size;
    packet.ty.align = extent.alignment;
    Some(Value { ty: packet.ty, regs: packet.registers, proof: bounds::Proof::default(),
        uniform: false, literal: false, constant: None })
}

#[repr(u32)]
enum LaunchArgumentKind { Frame, Other, Position, Dataset }

#[repr(C)]
struct LaunchArgument {
    parameter: usize,
    kind: LaunchArgumentKind,
    writes: u32,
    replaces: u32,
    cleanup: u32,
}

#[repr(C)]
struct LaunchGuard { parameter: usize, applicable: u32 }

#[repr(C)]
struct LaunchOutput { argument: usize, field: usize, guard: usize }

#[repr(C)]
struct LaunchOutputHost {
    argument: unsafe extern "C" fn(*const c_void, usize) -> LaunchArgument,
    guard: unsafe extern "C" fn(*const c_void, usize) -> LaunchGuard,
    append: unsafe extern "C" fn(*mut c_void, LaunchOutput),
}

#[repr(C)]
struct LaunchReady { owners: usize, present: u32 }

#[repr(C)]
struct LaunchOutputSpace { tail: u32, alignment: u32, width: u32 }

#[repr(C)]
struct LaunchOutputPlace { index: usize, marker: usize, base: u32, guarded: u32 }

#[repr(C)]
struct LaunchOutputLayoutHost {
    inspect: unsafe extern "C" fn(*mut c_void, usize) -> LaunchReady,
    append: unsafe extern "C" fn(*mut c_void, LaunchOutputPlace),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::collect_launch_outputs"]
    fn collect_launch_outputs(arguments: usize, guards: usize, context: *mut c_void, host: LaunchOutputHost);
    #[link_name = "bootstrap.task_parameters::layout_launch_outputs"]
    fn layout_launch_outputs(space: LaunchOutputSpace, count: usize, context: *mut c_void,
        host: LaunchOutputLayoutHost) -> u64;
}

pub(in crate::check) struct TaskOutputPlace<'a> {
    field: usize,
    ty: Ty,
    layout: Option<Ty>,
    guard: Option<&'a TaskGuard>,
    access: Access,
}

pub(in crate::check) fn task_output_places<'a>(arguments: &[CallArgument], borrowed: &BTreeMap<usize, Option<(Ty, Access)>>,
    guards: &'a [(usize, TaskGuard)]) -> Vec<TaskOutputPlace<'a>> {
    struct Places<'a, 'b> {
        arguments: &'a [CallArgument],
        borrowed: &'a BTreeMap<usize, Option<(Ty, Access)>>,
        guards: &'b [(usize, TaskGuard)],
        places: Vec<TaskOutputPlace<'b>>,
    }
    unsafe extern "C" fn argument(context: *const c_void, index: usize) -> LaunchArgument {
        let source = unsafe { &*context.cast::<Places<'_, '_>>() };
        let view = &source.arguments[index];
        let absent = LaunchArgument { parameter: usize::MAX, kind: LaunchArgumentKind::Other,
            writes: 0, replaces: 0, cleanup: 0 };
        let (origin, kind, access, cleanup) = match view {
            CallArgument::Value { ty, .. } if ty.name == "__blink_frame" =>
                return LaunchArgument { kind: LaunchArgumentKind::Frame, ..absent },
            CallArgument::Reference { ty, access, origin: Some(origin), .. } =>
                (origin, LaunchArgumentKind::Position, *access, access.writes() && ty.contains_dataset()),
            CallArgument::Value { origin: Some(origin), .. } => {
                let Some(Some((element, access))) = source.borrowed.get(&index) else { return absent };
                (origin, LaunchArgumentKind::Dataset, *access, access.writes() && element.owns_resources())
            },
            _ => return absent,
        };
        let ArgumentOrigin::Parameter { index, .. } = origin.as_ref() else { return absent };
        LaunchArgument { parameter: *index, kind, writes: u32::from(access.writes()),
            replaces: u32::from(access == Access::Write), cleanup: u32::from(cleanup) }
    }

    unsafe extern "C" fn guard(context: *const c_void, index: usize) -> LaunchGuard {
        let source = unsafe { &*context.cast::<Places<'_, '_>>() };
        let (parameter, guard) = &source.guards[index];
        LaunchGuard { parameter: *parameter, applicable: u32::from(guard.frame_output_type().is_some()) }
    }

    unsafe extern "C" fn append(context: *mut c_void, output: LaunchOutput) {
        let source = unsafe { &mut *context.cast::<Places<'_, '_>>() };
        let (ty, access, layout) = match &source.arguments[output.argument] {
            CallArgument::Reference { ty, access, .. } => (ty, *access, None),
            CallArgument::Value { ty, .. } => {
                let (element, access) = source.borrowed[&output.argument].as_ref().unwrap();
                (element, *access, Some(ty.clone()))
            },
        };
        source.places.push(TaskOutputPlace { field: output.field, ty: ty.clone(), layout,
            guard: source.guards.get(output.guard).map(|(_, guard)| guard), access });
    }

    let mut source = Places { arguments, borrowed, guards, places: Vec::new() };
    let host = LaunchOutputHost { argument, guard, append };
    unsafe { collect_launch_outputs(arguments.len(), guards.len(), ptr::from_mut(&mut source).cast(), host) };
    source.places
}

pub(in crate::check) struct TaskOutputLayout<'a> {
    pub tail: u32,
    pub positions: Vec<(u32, &'a Ty, Option<usize>)>,
    pub datasets: Vec<(u32, &'a Ty, &'a Ty, Access, Option<usize>)>,
    pub selection: Vec<TaskOutputSelection<'a>>,
}

pub(in crate::check) fn task_output_layout<'a>(places: &'a [TaskOutputPlace<'a>], packed: &mut Ty,
    tail: u32) -> Option<TaskOutputLayout<'a>> {
    struct Layout<'a, 'b> {
        places: &'a [TaskOutputPlace<'a>],
        packed: &'b mut Ty,
        pending_owners: Vec<(u32, &'a Ty)>,
        output: TaskOutputLayout<'a>,
    }

    unsafe extern "C" fn inspect(context: *mut c_void, index: usize) -> LaunchReady {
        let state = unsafe { &mut *context.cast::<Layout<'_, '_>>() };
        let place = &state.places[index];
        let present = place.guard.is_some();
        if present { state.pending_owners = place.ty.task_output_owners(); }
        LaunchReady { owners: state.pending_owners.len(), present: u32::from(present) }
    }

    unsafe extern "C" fn append(context: *mut c_void, row: LaunchOutputPlace) {
        let state = unsafe { &mut *context.cast::<Layout<'_, '_>>() };
        let place = &state.places[row.index];
        let (name, offset, _) = &mut state.packed.fields[place.field];
        let ready = if row.guarded != 0 {
            name.push(':');
            name.push_str(&row.base.to_string());
            let owners = std::mem::take(&mut state.pending_owners);
            state.output.selection.push(TaskOutputSelection { base: row.base, guard: place.guard.unwrap(), owners });
            Some(row.marker)
        } else { None };
        if let Some(layout) = &place.layout {
            state.output.datasets.push((*offset, layout, &place.ty, place.access, ready));
        } else {
            state.output.positions.push((*offset, &place.ty, ready));
        }
    }

    let output = TaskOutputLayout { tail, positions: Vec::new(), datasets: Vec::new(), selection: Vec::new() };
    let mut state = Layout { places, packed, pending_owners: Vec::new(), output };
    let space = LaunchOutputSpace { tail, alignment: Scalar::Bool.align(), width: Scalar::Bool.size() };
    let host = LaunchOutputLayoutHost { inspect, append };
    let end = unsafe { layout_launch_outputs(space, places.len(), ptr::from_mut(&mut state).cast(), host) };
    state.output.tail = u32::try_from(end).ok()?;
    Some(state.output)
}
