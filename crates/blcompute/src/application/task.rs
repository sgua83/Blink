//! A task owns its work Frame until completion and successful result transfer.
use super::{CpuBorrow, CpuBorrowLayout, Frame, ResidentData, abi};
use crate::{
    DomainBindings, Result,
    cpu::CpuDataset,
    error,
};
use blanguage::ir::{
    TaskBuffers, TaskInputAccess, TaskPacket, TaskPayloadElements, TaskPayloadError, TaskResultAccess,
    TaskResultAction, TaskResultPosition, TaskResultPositions, Ty,
};
use std::{
    ffi::c_void,
    mem::{MaybeUninit, align_of, size_of},
    ptr,
};

pub(super) type Entry = unsafe extern "C" fn(*mut Frame, *const u8, *mut u8) -> *mut c_void;
pub(super) type Cleanup = unsafe extern "C" fn(*mut Frame, *const u8, *const u8, *mut c_void, u32) -> *mut c_void;

// The native selection owns its members and handle positions through the work handoff.
#[repr(C)]
#[derive(Default)]
struct Selection {
    members: *mut c_void,
    capacity: usize,
    span: usize,
    selected: usize,
    words: *mut c_void,
    words_count: usize,
    words_capacity: usize,
}

#[repr(C)]
struct TaskBorrowHost {
    context: *mut c_void,
    reserve: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    install: unsafe extern "C" fn(*mut c_void, usize, u32),
    relations: unsafe extern "C" fn(*mut c_void, &Selection),
}

#[repr(C)]
struct TaskMoveHost {
    context: *mut c_void,
    location: unsafe extern "C" fn(*mut c_void, usize, usize) -> *mut u8,
    move_slot: unsafe extern "C" fn(*mut c_void, usize, usize),
}

#[repr(C)]
struct TaskSlotPlan { rows: *mut c_void, count: usize, additional: usize, rejected: usize }

#[repr(C)]
struct TaskDestination { binding: usize, present: u32 }

impl TaskSlotPlan {
    fn target(&self, source: usize) -> Option<usize> {
        let target = unsafe { task_slot_destination(self, source) };
        (target.present != 0).then_some(target.binding)
    }
}

impl Drop for TaskSlotPlan {
    fn drop(&mut self) { unsafe { release_task_slot_plan(self); } }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::select_task_slot"]
    fn select_task_slot(selection: &mut Selection, slot: usize, writable: u32) -> u32;
    #[link_name = "codec.type_layout::selected_task_slot"]
    fn selected_task_slot(selection: &Selection, slot: usize) -> u32;
    #[link_name = "codec.type_layout::install_task_borrows"]
    fn install_task_borrows(selection: &Selection, host: TaskBorrowHost);
    #[link_name = "codec.type_layout::release_task_selection"]
    fn release_task_selection(selection: &mut Selection);
    #[link_name = "codec.type_layout::plan_task_slots"]
    fn plan_task_slots(selection: &Selection, existing: usize, context: *const c_void,
        occupied: unsafe extern "C" fn(*const c_void, usize) -> u32) -> TaskSlotPlan;
    #[link_name = "codec.type_layout::task_slot_destination"]
    fn task_slot_destination(plan: &TaskSlotPlan, source: usize) -> TaskDestination;
    #[link_name = "codec.type_layout::release_task_slot_plan"]
    fn release_task_slot_plan(plan: &mut TaskSlotPlan);
    #[link_name = "codec.type_layout::apply_task_slots"]
    fn apply_task_slots(selection: &Selection, plan: &TaskSlotPlan, host: TaskMoveHost);
}

impl Selection {
    fn select(&mut self, slot: usize, writable: bool) -> bool {
        unsafe { select_task_slot(self, slot, u32::from(writable)) != 0 }
    }

    fn contains(&self, slot: usize) -> bool {
        unsafe { selected_task_slot(self, slot) != 0 }
    }

    fn destinations(&self, frame: &Frame) -> Result<TaskSlotPlan> {
        let plan = unsafe { plan_task_slots(self, frame.data.datasets.len(), ptr::from_ref(frame).cast(),
            task_slot_occupied) };
        u32::try_from(plan.rejected)?;
        Ok(plan)
    }

    unsafe fn apply(&self, plan: &TaskSlotPlan, source: &mut Frame, destination: &mut Frame) {
        let mut transfer = TaskSlotTransfer { source, destination };
        let host = TaskMoveHost { context: ptr::from_mut(&mut transfer).cast(),
            location: task_word_location, move_slot: task_slot_move };
        unsafe { apply_task_slots(self, plan, host); }
    }
}

impl Drop for Selection {
    fn drop(&mut self) { unsafe { release_task_selection(self); } }
}

struct TaskSlotTransfer<'a> {
    source: &'a mut Frame,
    destination: &'a mut Frame,
}

unsafe extern "C" fn task_slot_occupied(context: *const c_void, slot: usize) -> u32 {
    let frame = unsafe { &*context.cast::<Frame>() };
    u32::from(frame.data.datasets[slot].is_some())
}

unsafe extern "C" fn task_word_location(context: *mut c_void, slot: usize, byte: usize) -> *mut u8 {
    let transfer = unsafe { &mut *context.cast::<TaskSlotTransfer<'_>>() };
    let Some(ResidentData::Cpu(CpuDataset::Owned(data))) = transfer.source.data.datasets[slot].as_mut() else {
        unreachable!("gathered element belongs to the original CPU owner");
    };
    unsafe { data.words.as_mut_ptr().cast::<u8>().add(byte) }
}

unsafe extern "C" fn task_slot_move(context: *mut c_void, old: usize, new: usize) {
    let transfer = unsafe { &mut *context.cast::<TaskSlotTransfer<'_>>() };
    let storage = transfer.source.data.datasets[old].take().unwrap();
    let datasets = &mut transfer.destination.data.datasets;
    if new == datasets.len() {
        datasets.push(Some(storage));
    } else {
        datasets[new] = Some(storage);
    }
}

pub(super) struct InputCompletionWrites {
    input_type:usize,
    output_base:usize,
    positions: TaskResultPositions,
}
impl InputCompletionWrites {
    fn consumed(&self,error:*mut c_void) {
        // Receiving Frames retain the immutable Definitions that supplied the layouts.
        unsafe {
            self.positions.consume(|ty,address| abi::consumed(error,address as usize,ty.size as usize));
        }
    }
}

fn cpu_storage(data: &ResidentData) -> Option<(&Ty, u32, u32, *const u32)> {
    match data {
        ResidentData::Cpu(data) => Some((&data.ty, data.stride, data.count, data.words.as_ptr())),
        ResidentData::CpuBorrow(data) => Some((data.layout(), data.stride, data.count, data.pointer.cast_const())),
        ResidentData::Gpu(_) => None,
    }
}

unsafe fn gather_value(
    datasets: &[Option<ResidentData>],
    ty: &Ty,
    value: *const u8,
    selected: &mut Selection,
    shared: bool,
    status: *const c_void,
) -> Result<()> {
    let visited = |address: *const u8, bytes: u32| {
        unsafe { abi::blink_error_consumed(status, address as usize, bytes as usize) != 0 }
    };
    let dataset = |slot: usize| {
        let storage = datasets[slot].as_ref()?;
        let owned = matches!(storage, ResidentData::Cpu(CpuDataset::Owned(_)));
        let (element, stride, count, pointer) = cpu_storage(storage)?;
        Some(TaskPayloadElements { layout: element, data: pointer.cast(), stride, count, owned })
    };
    unsafe { ty.select_task_payload(value,ptr::from_mut(selected).cast(),shared,visited,dataset) }
        .map_err(|reason| error(match reason {
            TaskPayloadError::OwnedStorage => "CPU task transfer requires owned CPU storage",
            TaskPayloadError::CpuStorage => "CPU task read requires CPU storage",
            TaskPayloadError::CrossBorrow => "CPU task datasets cannot carry cross-task borrows",
        }))
}

fn require_task_cpu(datasets: &[Option<ResidentData>], slot: usize) -> Result<()> {
    if !matches!(datasets[slot], Some(ResidentData::Cpu(_) | ResidentData::CpuBorrow(_))) {
        return Err(error("CPU task read requires CPU storage"));
    }
    Ok(())
}

struct TaskInputs<'a> {
    source: &'a mut Frame,
    destination: &'a mut DomainBindings<Option<ResidentData>>,
    borrowed: Selection,
    owned: &'a mut Selection,
}

impl TaskInputAccess for TaskInputs<'_> {
    type Error = Box<dyn std::error::Error + Send + Sync>;

    fn gather(&mut self, position: TaskResultPosition, shared: bool) -> Result<()> {
        let (ty, address) = unsafe { position.parts() };
        let selected = if shared { &mut self.borrowed } else { &mut *self.owned };
        unsafe { gather_value(&self.source.data.datasets,ty,address,selected,shared,ptr::null()) }
    }

    fn lend(&mut self, slot: usize, writable: bool) -> Result<()> {
        require_task_cpu(&self.source.data.datasets,slot)?;
        self.borrowed.select(slot,writable);
        Ok(())
    }

    fn row_base(&mut self, slot: usize, writable: bool) -> *const u8 {
        let storage = &mut self.source.data.datasets[slot];
        if writable {
            storage.as_mut().unwrap().storage_address() as usize as *const u8
        } else {
            let (_,_,_,pointer) = storage.as_ref().and_then(cpu_storage).unwrap();
            pointer.cast()
        }
    }

    fn install(&mut self) -> Result<()> {
        let borrowed = std::mem::take(&mut self.borrowed);
        let Self { source, destination, .. } = self;
        let mut installation = TaskBorrowInstallation { source, destination, result: Ok(()) };
        let host = TaskBorrowHost { context: ptr::from_mut(&mut installation).cast(),
            reserve: reserve_task_borrows, install: install_task_borrow, relations: install_task_borrow_relations };
        unsafe { install_task_borrows(&borrowed, host) };
        installation.result
    }
}

struct TaskBorrowInstallation<'a> {
    source: &'a mut Frame,
    destination: &'a mut DomainBindings<Option<ResidentData>>,
    result: Result<()>,
}

unsafe extern "C" fn reserve_task_borrows(context: *mut c_void, span: usize) -> u32 {
    let state = unsafe { &mut *context.cast::<TaskBorrowInstallation<'_>>() };
    if let Err(error) = state.destination.datasets.try_reserve(span) {
        state.result = Err(error.into());
        return 0;
    }
    state.destination.datasets.resize_with(span, || None);
    1
}

unsafe extern "C" fn install_task_borrow(context: *mut c_void, slot: usize, writable: u32) {
    let state = unsafe { &mut *context.cast::<TaskBorrowInstallation<'_>>() };
    let (ty, stride, count, pointer) = state.source.data.datasets[slot].as_ref().and_then(cpu_storage).unwrap();
    // The parent may move its slots before the task completes.
    let layout = CpuBorrowLayout::Task(ty.clone());
    let writable = writable != 0;
    let pointer = if writable {
        state.source.storage_address(slot as u32) as usize as *mut u32
    } else {
        pointer.cast_mut()
    };
    state.destination.datasets[slot] = Some(ResidentData::CpuBorrow(CpuBorrow {
        layout, stride, count, pointer, writable,
    }));
}

unsafe extern "C" fn install_task_borrow_relations(context: *mut c_void, selected: &Selection) {
    let state = unsafe { &mut *context.cast::<TaskBorrowInstallation<'_>>() };
    state.source.data.domains.borrow_task_into(&mut state.destination.domains, |slot| selected.contains(slot));
}

/// Every recorded word stays live through this Frame handoff. Reserve before rewriting any word.
unsafe fn transfer(source: &mut Frame, destination: &mut Frame, selected: Selection) -> Result<()> {
    if selected.span == 0 {
        return Ok(());
    }
    let destinations = selected.destinations(destination)?;
    let plan = source.data.domains.plan_task_transfer(|old| destinations.target(old))?;
    destination.data.datasets.try_reserve(destinations.additional)?;
    if plan.moved != 0 {
        destination.data.domains.try_reserve(plan.moved)?;
    }

    unsafe { selected.apply(&destinations,source,destination); }
    drop(selected);
    drop(destinations);
    source.data.domains.transfer_task_into(&mut destination.data.domains, plan);
    Ok(())
}

struct Work {
    payload: TaskPayload,
    outcome: TaskOutcome,
}

struct TaskPayload {
    frame: Option<Frame>,
    entry: Entry,
    cleanup: Option<Cleanup>,
    input_type: usize,
    buffers: TaskBuffers,
}

#[repr(C)]
#[derive(Default)]
struct TaskOutcome {
    selected: Selection,
    status: *mut c_void,
    transferable: u32,
}

impl TaskPayload {
    fn abandon_result(&mut self, error: *mut c_void, status:*mut c_void) -> *mut c_void {
        let error=if status.is_null(){error}else{unsafe {abi::blink_error_join(status,error)}};
        let frame = self.frame.as_mut().unwrap();
        let error = self.cleanup.map_or(error, |cleanup| unsafe {
            cleanup(frame,self.buffers.output_address(),self.buffers.input_address(),error,u32::from(status.is_null()))
        });
        let packet = TaskPacket {
            types: &frame.definitions.types, input_type: self.input_type, input: self.buffers.input(),
        };
        unsafe { packet.retire(|ty,address| abi::consumed(error,address as usize,ty.size as usize)); }
        if let Some(completions)=&frame.task_completion_writes {
            completions.consumed(error);
        }
        self.frame = None;
        self.buffers.clear_output();
        error
    }
}

type WorkEntry = unsafe extern "system" fn(*mut c_void,*mut c_void,*mut c_void);

#[repr(C)]
struct CreatedTask { task: *mut c_void, error: u32 }

#[repr(C)]
struct TaskWorkCreate {
    bytes: usize,
    alignment: usize,
    context: *mut c_void,
    initialize: unsafe extern "C" fn(*mut c_void, *mut c_void),
    entry: WorkEntry,
    drop_payload: unsafe extern "C" fn(*mut c_void),
}

unsafe extern "C" {
    #[link_name = "blink.windows.work::create_task_work"]
    fn create_task_work(input: TaskWorkCreate) -> CreatedTask;
    #[link_name = "blink.windows.work::prepare_and_submit_task_work"]
    fn prepare_and_submit_task_work(task: *mut c_void, preparation: *mut c_void, context: *mut c_void,
        prepare: unsafe extern "C" fn(*mut c_void, *mut c_void) -> u32,
        drop_payload: unsafe extern "C" fn(*mut c_void));
    #[link_name = "blink.windows.work::finish_task_work"]
    fn finish_task_work(task: *mut c_void, context: *mut c_void,
        publish: unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void,
        drop_payload: unsafe extern "C" fn(*mut c_void)) -> *mut c_void;
}

unsafe extern "C" fn initialize_task_payload(context: *mut c_void, payload: *mut c_void) {
    unsafe { payload.cast::<Work>().write(context.cast::<Work>().read()); }
}

unsafe extern "C" fn drop_task_payload(payload: *mut c_void) {
    unsafe { ptr::drop_in_place(payload.cast::<Work>()); }
}

struct TaskResults<'a> {
    datasets: &'a mut [Option<ResidentData>],
    selected: &'a mut Selection,
    status: *mut c_void,
}

impl TaskResultAccess for TaskResults<'_> {
    type Error = Box<dyn std::error::Error + Send + Sync>;

    fn visit(&mut self, position: TaskResultPosition, action: TaskResultAction) -> Result<()> {
        let (ty, address) = unsafe { position.parts() };
        match action {
            TaskResultAction::Consume => {
                unsafe { abi::consumed(self.status, address as usize, ty.size as usize) };
                Ok(())
            }
            TaskResultAction::Gather => {
                unsafe { gather_value(self.datasets, ty, address, self.selected, false, ptr::null()) }
            }
            TaskResultAction::Borrowed => {
                unsafe { gather_value(self.datasets, ty, address, self.selected, false, self.status) }
            }
        }
    }

    fn check_cpu(&mut self, slot: usize) -> Result<()> {
        require_task_cpu(self.datasets, slot)
    }

    fn writable_base(&mut self, slot: usize) -> *mut u8 {
        self.datasets[slot].as_mut().unwrap().storage_address() as usize as *mut u8
    }
}

#[repr(C)]
struct TaskOutcomeExecution {
    context: *mut c_void,
    invoke: unsafe extern "C" fn(*mut c_void) -> *mut c_void,
    collect: unsafe extern "C" fn(*mut c_void, &mut Selection, *mut c_void) -> *mut c_void,
    finish_device: unsafe extern "C" fn(*mut c_void),
    abandon: unsafe extern "C" fn(*mut c_void, *mut c_void, *mut c_void) -> *mut c_void,
}

#[repr(C)]
struct TaskOutcomeTransfer {
    context: *mut c_void,
    transfer: unsafe extern "C" fn(*mut c_void, &mut Selection, *mut c_void) -> *mut c_void,
    abandon: unsafe extern "C" fn(*mut c_void, *mut c_void, *mut c_void) -> *mut c_void,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::execute_task_outcome"]
    fn execute_task_outcome(outcome: &mut TaskOutcome, host: TaskOutcomeExecution);
    #[link_name = "codec.type_layout::transfer_task_outcome"]
    fn transfer_task_outcome(outcome: &mut TaskOutcome, host: TaskOutcomeTransfer) -> *mut c_void;
}

unsafe extern "C" fn invoke_task_body(context: *mut c_void) -> *mut c_void {
    let payload = unsafe { &mut *context.cast::<TaskPayload>() };
    let frame = payload.frame.as_mut().unwrap();
    unsafe { (payload.entry)(frame, payload.buffers.input_address(), payload.buffers.output_address()) }
}

unsafe extern "C" fn collect_task_outputs(context: *mut c_void, selected: &mut Selection, status: *mut c_void) -> *mut c_void {
    let payload = unsafe { &mut *context.cast::<TaskPayload>() };
    let frame = payload.frame.as_mut().unwrap();
    let (input, output) = payload.buffers.execution();
    let packet = TaskPacket { types: &frame.definitions.types, input_type: payload.input_type, input };
    let nested = frame.task_completion_writes.as_ref().map(|writes| &writes.positions);
    let mut results = TaskResults { datasets: &mut frame.data.datasets, selected, status };
    unsafe { packet.capture(output, status.is_null(), nested, &mut results) }
        .err().map_or(ptr::null_mut(), abi::into_error)
}

unsafe extern "C" fn finish_task_device(context: *mut c_void) {
    let payload = unsafe { &mut *context.cast::<TaskPayload>() };
    let frame = payload.frame.as_mut().unwrap();
    // Device consumers stay with the worker; the result handoff moves CPU storage.
    frame.gpu_programs = Vec::new();
    frame.device = None;
}

unsafe extern "C" fn abandon_task_body(context: *mut c_void, status: *mut c_void, error: *mut c_void) -> *mut c_void {
    unsafe { &mut *context.cast::<TaskPayload>() }.abandon_result(error, status)
}

unsafe extern "system" fn execute(_: *mut c_void, context: *mut c_void, _: *mut c_void) {
    let Work { payload, outcome } = unsafe { &mut *context.cast::<Work>() };
    let host = TaskOutcomeExecution { context: ptr::from_mut(payload).cast(),
        invoke: invoke_task_body, collect: collect_task_outputs, finish_device: finish_task_device,
        abandon: abandon_task_body };
    unsafe { execute_task_outcome(outcome, host) };
}

/// The input and output storage are the layouts bound by the originating module.
pub(super) unsafe fn start(
    frame: &Frame,
    index: usize,
    entry: Entry,
    cleanup: Option<Cleanup>,
    input: *const u8,
    output: *mut u8,
) -> Result<()> {
    let definitions = &frame.definitions;
    let input_type = &definitions.types[index];
    let start_type = &definitions.types[index + 2];
    let layout = input_type.arguments.last().unwrap();
    let mut buffers = unsafe { input_type.task_buffers(layout,input) };
    let mut worker = unsafe { Frame::from_definitions(definitions.clone(),&[],None) };
    if buffers.has_nested_completions() {
        worker.task_completion_writes=Some(InputCompletionWrites{
            input_type:index,output_base:buffers.output_address() as usize,positions:TaskResultPositions::default(),
        });
    }
    let payload = TaskPayload { frame: Some(worker), entry, cleanup, input_type: index, buffers };
    let mut work = MaybeUninit::new(Work { payload, outcome: TaskOutcome::default() });
    unsafe { start_type.clear_task_start(output); }
    let input = TaskWorkCreate { bytes: size_of::<Work>(), alignment: align_of::<Work>(),
        context: work.as_mut_ptr().cast(), initialize: initialize_task_payload, entry: execute,
        drop_payload: drop_task_payload };
    let opened = unsafe { create_task_work(input) };
    let success = !opened.task.is_null();
    let payload = if success { opened.task as u64 } else { u64::from(opened.error) };
    unsafe { start_type.publish_task_start(output, success, payload); }
    Ok(())
}

struct TaskSubmission<'a> {
    frame: &'a mut Frame,
    result: Result<()>,
}

unsafe extern "C" fn prepare_task_payload(context: *mut c_void, payload: *mut c_void) -> u32 {
    let submission = unsafe { &mut *context.cast::<TaskSubmission<'_>>() };
    let work = unsafe { &mut *payload.cast::<Work>() };
    submission.result = unsafe { bind_task_frame(submission.frame, &mut work.payload) };
    u32::from(submission.result.is_ok())
}

unsafe fn bind_task_frame(frame: &mut Frame, work: &mut TaskPayload) -> Result<()> {
    let worker=work.frame.as_mut().unwrap();
    let mut selected=Selection::default();
    {
        let mut inputs = TaskInputs {
            source: frame, destination: &mut worker.data, borrowed: Selection::default(), owned: &mut selected,
        };
        unsafe { TaskPacket::bind(&worker.definitions.types,work.input_type,work.buffers.input_mut(),&mut inputs)?; }
    }
    unsafe { transfer(frame,worker,selected) }
}

/// An accepted work object stays with the caller through its original write cleanup.
pub(super) unsafe fn submit(frame: &mut Frame, owner: *mut c_void, preparation: *mut c_void) -> Result<()> {
    let mut submission = TaskSubmission { frame, result: Ok(()) };
    unsafe { prepare_and_submit_task_work(owner, preparation, ptr::from_mut(&mut submission).cast(),
        prepare_task_payload, drop_task_payload); }
    submission.result
}

struct TaskCompletionOutput<'a> { frame: &'a mut Frame, completion: *mut u8 }

struct TaskOutcomePublication<'a, 'payload> {
    destination: &'a mut Frame,
    output: *mut u8,
    payload: &'payload mut TaskPayload,
}

unsafe extern "C" fn transfer_task_outputs(context: *mut c_void, selected: &mut Selection, status: *mut c_void) -> *mut c_void {
    let plan = unsafe { &mut *context.cast::<TaskOutcomePublication<'_, '_>>() };
    let payload = &mut *plan.payload;
    let worker = payload.frame.as_mut().unwrap();
    let destination = &mut *plan.destination;
    if let Err(error) = unsafe { transfer(worker, destination, std::mem::take(selected)) } {
        return abi::into_error(error);
    }
    if let Some(completions) = &mut destination.task_completion_writes {
        let layout = destination.definitions.types[completions.input_type].arguments.last().unwrap();
        if layout.matches_task_completion(completions.output_base as *const u8, plan.output) {
            if status.is_null() {
                let packet = TaskPacket {
                    types: &worker.definitions.types, input_type: payload.input_type, input: payload.buffers.input(),
                };
                unsafe { packet.record(payload.buffers.output(), &mut completions.positions); }
            }
            if let Some(mut nested) = worker.task_completion_writes.take() {
                completions.positions.merge(&mut nested.positions);
            }
        }
    }
    ptr::null_mut()
}

unsafe extern "C" fn abandon_task_outputs(context: *mut c_void, status: *mut c_void, error: *mut c_void) -> *mut c_void {
    let plan = unsafe { &mut *context.cast::<TaskOutcomePublication<'_, '_>>() };
    plan.payload.abandon_result(error, status)
}

unsafe extern "C" fn publish_task_payload(context: *mut c_void, payload: *mut c_void) -> *mut c_void {
    let TaskCompletionOutput { frame, completion } = unsafe { &mut *context.cast::<TaskCompletionOutput<'_>>() };
    let Work { payload, outcome } = unsafe { &mut *payload.cast::<Work>() };
    let mut plan = TaskOutcomePublication { destination: frame, output: *completion, payload };
    let host = TaskOutcomeTransfer { context: ptr::from_mut(&mut plan).cast(),
        transfer: transfer_task_outputs, abandon: abandon_task_outputs };
    let status = unsafe { transfer_task_outcome(outcome, host) };
    unsafe { Ty::publish_task_completion(plan.output, plan.payload.buffers.output(), status); }
    status
}

pub(super) unsafe fn wait(frame: &mut Frame, owner: *mut c_void, completion: *mut u8) -> *mut c_void {
    let mut output = TaskCompletionOutput { frame, completion };
    unsafe { finish_task_work(owner, ptr::from_mut(&mut output).cast(), publish_task_payload, drop_task_payload) }
}
