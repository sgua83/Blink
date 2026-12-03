//! A task owns its work Frame until completion and successful result transfer.
use super::{CpuBorrow, CpuBorrowLayout, Frame, ResidentData, abi};
use crate::{
    DomainBindings, Result,
    cpu::{CpuDataset, WorkHandle},
    error,
};
use blanguage::{ast::Access, ir::{Scalar, TaskPacketKind, TaskPayloadElements, Ty, align_up}};
use std::{
    ffi::c_void,
    ptr::{self, NonNull},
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
struct SelectedTaskSlot { slot: usize, flags: u32 }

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
    #[link_name = "codec.type_layout::next_selected_task_slot"]
    fn next_selected_task_slot(selection: &Selection, first: usize) -> SelectedTaskSlot;
    #[link_name = "codec.type_layout::remember_task_word"]
    fn remember_task_word(selection: &mut Selection, root: *const u8, parent: usize, byte: usize, slot: usize);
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

    fn slots(&self) -> impl Iterator<Item = (usize, bool)> + '_ {
        let mut first = 0;
        std::iter::from_fn(move || {
            let slot = unsafe { next_selected_task_slot(self, first) };
            if slot.flags == 0 { return None; }
            first = slot.slot + 1;
            Some((slot.slot, slot.flags & 2 != 0))
        })
    }

    fn remember(&mut self, word: *const u8, element: Option<(usize, usize)>, slot: usize) {
        let (parent, byte) = element.unwrap_or((usize::MAX, 0));
        unsafe { remember_task_word(self, word, parent, byte, slot); }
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

fn positions<'a>(
    types: &'a [Ty],
    packet: &'a Ty,
    bytes: &'a [u8],
) -> impl Iterator<Item = (&'a Ty, *mut u8, bool, Option<usize>)> + 'a {
    packet.task_packet_loans(bytes, TaskPacketKind::Position).map(move |loan| {
        (&types[loan.layout], loan.base as *mut u8, loan.access == Access::InOut, loan.ready)
    })
}

fn completed_positions<'a>(
    types: &'a [Ty], input_type: &'a Ty, input: &'a [u8], output: &'a [u8],
) -> impl Iterator<Item = (&'a Ty, *mut u8)> + 'a {
    positions(types, input_type, input).flat_map(move |(ty, address, _, ready)| {
        let whole = ready.is_none().then_some((ty, address));
        let selected = ready.into_iter().flat_map(move |base| {
            ty.ready_task_output_owners(output, base).into_iter()
                .map(move |(offset, owner)| (owner, address.wrapping_add(offset as usize)))
        });
        whole.into_iter().chain(selected)
    })
}

pub(super) struct InputCompletionWrites {
    input_type:usize,
    output_base:usize,
    positions: Vec<(NonNull<Ty>, *mut u8)>,
}
impl InputCompletionWrites {
    fn positions(&self) -> impl Iterator<Item = (&Ty, *mut u8)> {
        self.positions.iter().map(|(ty, address)| {
            // Work Frames inherit the same immutable Definitions from the
            // originating Frame. Each receiving Frame keeps that owner alive.
            (unsafe { ty.as_ref() }, *address)
        })
    }

    fn consumed(&self,error:*mut c_void) {
        for (ty, address) in self.positions() {
            unsafe { abi::consumed(error, address as usize, ty.size as usize) };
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

unsafe fn gather(frame: &Frame, ty: &Ty, value: *const u8, selected: &mut Selection, shared: bool) -> Result<()> {
    unsafe { gather_value(frame,ty,value,selected,shared,ptr::null()) }
}

unsafe fn gather_value(
    frame: &Frame,
    ty: &Ty,
    value: *const u8,
    selected: &mut Selection,
    shared: bool,
    status: *const c_void,
) -> Result<()> {
    let visited = |address: *const u8, bytes: u32| {
        unsafe { abi::blink_error_consumed(status, address as usize, bytes as usize) != 0 }
    };
    let dataset = |slot, word: *const u8, element: Option<(usize, usize)>| {
        if !shared {
            selected.remember(word, element, slot);
        }
        if !selected.select(slot, false) {
            return Ok(None);
        }
        let storage = frame.data.datasets[slot].as_ref();
        if !shared && !matches!(storage, Some(ResidentData::Cpu(CpuDataset::Owned(_)))) {
            return Err(error("CPU task transfer requires owned CPU storage"));
        }
        let (element, stride, count, pointer) = storage.and_then(cpu_storage)
            .ok_or_else(|| error("CPU task read requires CPU storage"))?;
        if element.contains_borrows() {
            return Err(error("CPU task datasets cannot carry cross-task borrows"));
        }
        Ok(Some(TaskPayloadElements { layout: element, data: pointer.cast(), stride, count }))
    };
    unsafe { ty.walk_task_payload(value, visited, dataset) }
}

enum DatasetBase {
    Address(*const u8),
    Frame(usize),
}

struct DatasetLoan<'a> {
    base: DatasetBase,
    element: &'a Ty,
    access: Access,
    ready: Option<usize>,
    count: usize,
    stride: usize,
    offset: usize,
}

impl DatasetLoan<'_> {
    fn require_cpu(&self, frame: &Frame) -> Result<()> {
        if let DatasetBase::Frame(slot) = self.base
            && !matches!(frame.data.datasets[slot], Some(ResidentData::Cpu(_) | ResidentData::CpuBorrow(_)))
        {
            return Err(error("CPU task read requires CPU storage"));
        }
        Ok(())
    }

    fn elements(&self, datasets: &mut [Option<ResidentData>]) -> impl Iterator<Item = *const u8> + use<> {
        let base = match self.base {
            DatasetBase::Address(address) => address,
            DatasetBase::Frame(slot) if self.access.writes() => {
                datasets[slot].as_mut().unwrap().storage_address() as usize as *const u8
            }
            DatasetBase::Frame(slot) => {
                let (_, _, _, pointer) = datasets[slot].as_ref().and_then(cpu_storage).unwrap();
                pointer.cast()
            }
        };
        let offset = self.offset;
        let stride = self.stride;
        (0..self.count).map(move |index| base.wrapping_add(offset + index * stride))
    }
}

fn dataset_loans<'a>(packet: &'a Ty, bytes: &'a [u8]) -> impl Iterator<Item = DatasetLoan<'a>> + 'a {
    packet.task_packet_loans(bytes, TaskPacketKind::Dataset).map(move |loan| {
        let base = if loan.address {
            DatasetBase::Address(loan.base as *const u8)
        } else {
            DatasetBase::Frame(loan.base)
        };
        DatasetLoan {
            base, element: &packet.arguments[loan.layout], access: loan.access, ready: loan.ready,
            count: loan.count, stride: loan.stride, offset: loan.offset,
        }
    })
}

fn bind_borrowed_inputs(
    source: &mut Frame, destination: &mut DomainBindings<Option<ResidentData>>,
    layout: &Ty, bytes: &[u8], owned: &mut Selection,
) -> Result<()> {
    let mut borrowed = Selection::default();
    for loan in dataset_loans(layout, bytes) {
        loan.require_cpu(source)?;
        if let DatasetBase::Frame(root) = loan.base {
            borrowed.select(root, loan.access.writes());
        }
        if loan.access.reads() && loan.count != 0 && loan.element.contains_dataset() {
            let shared = loan.access == Access::Read;
            let selection = if shared { &mut borrowed } else { &mut *owned };
            for address in loan.elements(&mut source.data.datasets) {
                // The outer rows stay with the caller. Their child handle words
                // are stable addresses for the original Frame transfer.
                unsafe { gather(source, loan.element, address, selection, shared)? };
            }
        }
    }
    for (name, offset, field) in &layout.fields {
        if name.starts_with(Ty::TASK_READ_FIELD_PREFIX) {
            unsafe { gather(source, field, bytes.as_ptr().add(*offset as usize), &mut borrowed, true)? };
        }
    }
    if borrowed.span != 0 {
        // Borrowed element storage keeps the caller's nested handle numbers.
        destination.datasets.try_reserve(borrowed.span)?;
        destination.datasets.resize_with(borrowed.span,||None);
        for (slot, writable) in borrowed.slots() {
            let (ty, stride, count, pointer) = source.data.datasets[slot].as_ref().and_then(cpu_storage).unwrap();
            // The parent may move storage slots while the task is still active.
            let layout = CpuBorrowLayout::Task(ty.clone());
            let pointer = if writable {
                source.storage_address(slot as u32) as usize as *mut u32
            } else {
                pointer.cast_mut()
            };
            destination.datasets[slot] = Some(ResidentData::CpuBorrow(CpuBorrow {
                layout, stride, count, pointer, writable,
            }));
        }
        source.data.domains.borrow_task_into(&mut destination.domains, |slot| borrowed.contains(slot));
    }
    Ok(())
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
    frame: Option<Frame>,
    entry: Entry,
    cleanup: Option<Cleanup>,
    input: Vec<u8>,
    result_type: usize,
    output: Vec<u8>,
    completion: Option<std::result::Result<Completion, *mut c_void>>,
}

struct Completion {
    selected: Selection,
    status: *mut c_void,
}

impl Work {
    fn abandon_result(&mut self, error: Box<dyn std::error::Error + Send + Sync>, status:*mut c_void) -> *mut c_void {
        let error = abi::into_error(error);
        let error=if status.is_null(){error}else{unsafe {abi::blink_error_join(status,error)}};
        let frame = self.frame.as_mut().unwrap();
        let error = self.cleanup.map_or(error, |cleanup| unsafe {
            cleanup(frame, self.output.as_ptr(), self.input.as_ptr(), error, u32::from(status.is_null()))
        });
        let types = &frame.definitions.types;
        let input_type = &types[self.result_type - 1];
        for (ty, address, _, _) in positions(types, input_type, &self.input) {
            if ty.contains_dataset() {
                unsafe { abi::consumed(error, address as usize, ty.size as usize) };
            }
        }
        if let Some(completions)=&frame.task_completion_writes {
            completions.consumed(error);
        }
        self.frame = None;
        self.output.fill(0);
        error
    }
}

struct Task {
    handle: Option<WorkHandle>,
    work: Work,
}

unsafe extern "system" fn execute(_: *mut c_void, context: *mut c_void, _: *mut c_void) {
    let work = unsafe { &mut *context.cast::<Work>() };
    let frame = work.frame.as_mut().unwrap();
    let status = unsafe { (work.entry)(frame, work.input.as_ptr(), work.output.as_mut_ptr()) };
    let mut selected = Selection::default();
    let collected: Result<()> = (|frame: &mut Frame| {
        let types = &frame.definitions.types;
        let input_type = &types[work.result_type - 1];
        if !status.is_null() {
            for (ty,address,_,_) in positions(types,input_type,&work.input) {
                unsafe { abi::consumed(status,address as usize,ty.size as usize) };
            }
        } else {
            let result_type = &types[work.result_type];
            unsafe { gather(frame,result_type,work.output.as_mut_ptr(),&mut selected,false)?; }
            for (ty,address) in completed_positions(types,input_type,&work.input,&work.output) {
                unsafe { gather(frame,ty,address,&mut selected,false)?; }
            }
        }
        for loan in dataset_loans(input_type, &work.input) {
            if loan.access.writes() && (status.is_null() || loan.access.reads()) && loan.element.contains_dataset() {
                loan.require_cpu(frame)?;
                if loan.count == 0 {
                    continue;
                }
                let whole = [(0, loan.element)];
                let ready = loan.ready.map(|base| loan.element.ready_task_output_owners(&work.output, base));
                let owners = ready.as_deref().unwrap_or(&whole);
                if owners.is_empty() {
                    continue;
                }
                for address in loan.elements(&mut frame.data.datasets) {
                    for &(offset, ty) in owners {
                        let position = address.wrapping_add(offset as usize);
                        unsafe { gather_value(frame, ty, position, &mut selected, false, status)? };
                    }
                }
            }
        }
        if let Some(completions)=&frame.task_completion_writes {
            for (ty, address) in completions.positions() {
                unsafe { gather(frame, ty, address, &mut selected, false)?; }
            }
        }
        Ok(())
    })(frame);
    work.completion = Some(
        match collected {
            Ok(()) => {
                // Only owned CPU results leave the work thread. Device consumers end here.
                frame.gpu_programs = Vec::new();
                frame.device = None;
                Ok(Completion{selected,status})
            }
            Err(error) => Err(work.abandon_result(error,status)),
        },
    );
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
    let result_type = index + 1;
    let start_type = &definitions.types[index + 2];
    let mut bytes = vec![0; input_type.size as usize];
    for &(scalar, offset) in &input_type.components {
        let offset = offset as usize;
        unsafe {
            ptr::copy_nonoverlapping(
                input.add(offset),
                bytes.as_mut_ptr().add(offset),
                scalar.size() as usize,
            )
        };
    }
    let mut worker = unsafe { Frame::from_definitions(definitions.clone(), &[], None) };
    let layout=input_type.arguments.last().unwrap();
    let mut work_output=vec![0;layout.size as usize];
    for (_,offset,completion) in &layout.fields {
        let (payload,result)=completion.task_completion_payload();
        for (word,value) in [(Ty::TASK_COMPLETION_EXTENT,result.size),(Ty::TASK_COMPLETION_PAYLOAD,payload)] {
            let start=(*offset+word) as usize;
            work_output[start..start+Scalar::U32.size() as usize].copy_from_slice(&value.to_le_bytes());
        }
    }
    if !layout.fields.is_empty() {
        worker.task_completion_writes=Some(InputCompletionWrites{
            input_type:index,output_base:work_output.as_ptr() as usize,positions:Vec::new(),
        });
    }
    let task = Box::into_raw(Box::new(Task {
        handle: None,
        work: Work {
            frame: Some(worker),
            entry,
            cleanup,
            input: bytes,
            output: work_output,
            result_type,
            completion: None,
        },
    }));
    let context = unsafe { ptr::addr_of_mut!((*task).work) };
    let result = unsafe {
        ptr::write_bytes(output, 0, start_type.size as usize);
        std::slice::from_raw_parts_mut(output, start_type.size as usize)
    };
    let payload = align_up(4, start_type.align) as usize;
    let handle = match unsafe { WorkHandle::new(execute, context.cast()) } {
        Ok(handle) => handle,
        Err(error) => {
            drop(unsafe { Box::from_raw(task) });
            let failure = &start_type.variants[1];
            let code = payload + failure.ty.fields[0].1 as usize;
            result[..4].copy_from_slice(&failure.discriminant.to_le_bytes());
            result[code..code + 4]
                .copy_from_slice(&(error.raw_os_error().unwrap() as u32).to_le_bytes());
            return Ok(());
        }
    };
    unsafe { ptr::addr_of_mut!((*task).handle).write(Some(handle)); }
    result[..4].copy_from_slice(&start_type.variants[0].discriminant.to_le_bytes());
    result[payload..payload + 8].copy_from_slice(&(task as u64).to_le_bytes());
    Ok(())
}

/// An accepted work object stays with the caller through its original write cleanup.
pub(super) unsafe fn submit(frame:&mut Frame,owner:*mut c_void,preparation:*mut c_void)->Result<()> {
    let mut task=unsafe { Box::from_raw(owner.cast::<Task>()) };
    if !preparation.is_null() {
        return Ok(());
    }
    let work=&mut task.work;
    let worker=work.frame.as_mut().unwrap();
    let types = &worker.definitions.types;
    let input_type = &types[work.result_type - 1];
    let mut selected=Selection::default();
    bind_borrowed_inputs(frame, &mut worker.data, input_type, &work.input, &mut selected)?;
    unsafe {
        gather(frame,input_type,work.input.as_mut_ptr(),&mut selected,false)?;
        for (ty,address,inout,_) in positions(types,input_type,&work.input) {
            if inout { gather(frame,ty,address,&mut selected,false)?; }
        }
        transfer(frame,worker,selected)?;
    }
    let task=Box::into_raw(task);
    unsafe { (*ptr::addr_of!((*task).handle)).as_ref().unwrap().submit() };
    Ok(())
}

/// The task pointer is uniquely owned. Only its native handle is read while work is active.
pub(super) unsafe fn wait(frame: &mut Frame, owner: *mut c_void, completion: *mut u8) -> *mut c_void {
    let task = owner.cast::<Task>();
    drop(unsafe { (&mut *ptr::addr_of_mut!((*task).handle)).take().unwrap() });
    let mut task = unsafe { Box::from_raw(task) };
    let work = &mut task.work;
    let status=match work.completion.take().unwrap() {
        Ok(Completion{selected,status})=>{
            let worker=work.frame.as_mut().unwrap();
            match unsafe { transfer(worker,frame,selected) } {
                Ok(())=>{
                    if let Some(completions)=&mut frame.task_completion_writes {
                        let layout=frame.definitions.types[completions.input_type].arguments.last().unwrap();
                        if layout.fields.iter().any(|(_,offset,_)|
                            completions.output_base+*offset as usize==completion as usize) {
                            if status.is_null() {
                                let types=&worker.definitions.types;
                                completions.positions.extend(completed_positions(types,&types[work.result_type-1],&work.input,&work.output)
                                    .filter(|(ty,_)|ty.contains_dataset()).map(|(ty, address)| (NonNull::from(ty), address)));
                            }
                            if let Some(nested)=worker.task_completion_writes.take() {
                                completions.positions.extend(nested.positions);
                            }
                        }
                    }
                    status
                }
                Err(error)=>work.abandon_result(error,status),
            }
        }
        Err(error)=>error,
    };
    let read=|word:u32| u32::from_le(unsafe {completion.add(word as usize).cast::<u32>().read_unaligned()}) as usize;
    let extent=read(Ty::TASK_COMPLETION_EXTENT);
    let payload=read(Ty::TASK_COMPLETION_PAYLOAD);
    let state=if status.is_null(){Ty::TASK_COMPLETION_SUCCESS}else{Ty::TASK_COMPLETION_FAILED};
    unsafe {
        ptr::copy_nonoverlapping(work.output.as_ptr(),completion.add(payload),extent.min(work.output.len()));
        completion.add(Ty::TASK_COMPLETION_STATUS as usize).cast::<u32>().write_unaligned(state.to_le());
    }
    status
}
