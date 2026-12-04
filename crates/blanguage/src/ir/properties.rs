//! Synchronously borrow the original Ty containers for B layout queries.
use super::{Scalar, TaskBuffers, TaskInputAccess, TaskPacket, TaskPayloadElements, TaskPayloadError, Ty, VectorLayout};
use super::{TaskResultAccess, TaskResultAction, TaskResultPosition, TaskResultPositions};
use crate::builtin_types::Builtin;
use std::{ffi::c_void, ptr};

fn address(value: &Ty) -> *const c_void { ptr::from_ref(value).cast() }

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum Query { Dataset=0, Resources=1, Arrays=3, Views=4, Borrows=5 }
#[derive(Clone, Copy)]
#[repr(u32)]
#[allow(dead_code)] // B supplies the child kind.
enum Child { Variant, Array, Field }
#[repr(C)]
struct Node {
    task: u32, cleanup: u32, dataset: u32, view: u32, array: u32, address: u32,
    variants: usize, fields: usize, count: u32, alignment: u32,
}
#[repr(C)]
pub(crate) struct Host {
    inspect: unsafe extern "C" fn(*const c_void) -> Node,
    child: unsafe extern "C" fn(*const c_void, Child, usize) -> *const c_void,
}

#[cfg(feature = "compiler")]
pub(crate) const DATASET_PATH_TYPES: Host = Host { inspect, child };

#[repr(C)]
struct NumericNode {
    name:*const u8,length:usize,function:u32,enumeration:u32,variants:usize,
    view:u32,array:u32,fields:usize,components:usize,
}
#[repr(C)]
struct NumericHost {
    types:Host,
    inspect:unsafe extern "C" fn(*const c_void)->NumericNode,
    scalar:unsafe extern "C" fn(*const c_void,usize)->u32,
}
#[repr(C)]
struct Part { value: *const c_void, offset: u32 }
#[cfg(feature = "compiler")]
#[repr(u32)]
pub(super) enum FieldSelection { Borrow, Address }

#[repr(C)]
pub(crate) struct FieldHost {
    types: Host,
    part: unsafe extern "C" fn(*const c_void, usize) -> Part,
}

#[cfg(feature = "compiler")]
pub(crate) const FIELD_HOST: FieldHost = FieldHost { types: Host { inspect, child }, part };

#[cfg(feature = "compiler")]
#[repr(C)]
pub(crate) struct TaskSlots { data: *mut c_void, capacity: usize }

#[cfg(feature = "compiler")]
#[repr(C)]
struct TaskComponentHost {
    fields: FieldHost,
    word: unsafe extern "C" fn(*const Ty, usize) -> u32,
    grow: unsafe extern "C" fn(*mut c_void, usize) -> TaskSlots,
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::task_components"]
    fn b_task_components(value: *const Ty, output: *mut c_void, host: TaskComponentHost) -> usize;
}

#[cfg(feature = "compiler")]
pub(crate) unsafe extern "C" fn task_component_word(value: *const Ty, index: usize) -> u32 {
    let ty = unsafe { &*value };
    ty.components[index].1
}

#[cfg(feature = "compiler")]
pub(crate) unsafe extern "C" fn grow_task_slots<T>(output: *mut c_void, initialized: usize) -> TaskSlots {
    let values = unsafe { &mut *output.cast::<Vec<T>>() };
    // Blink has initialized this prefix before requesting more capacity.
    unsafe { values.set_len(initialized) };
    values.reserve(1);
    TaskSlots { data: values.as_mut_ptr().cast(), capacity: values.capacity() }
}

#[cfg(feature = "compiler")]
pub(super) fn task_components(value: &Ty) -> Vec<usize> {
    let mut components = Vec::new();
    let host = TaskComponentHost { fields: FIELD_HOST, word: task_component_word, grow: grow_task_slots::<usize> };
    let count = unsafe { b_task_components(value, ptr::from_mut(&mut components).cast(), host) };
    unsafe { components.set_len(count) };
    components
}

#[cfg(feature = "compiler")]
type DatasetPathEmit = unsafe extern "C" fn(*mut c_void, *const usize, usize);
#[repr(C)]
struct Text { bytes: *const u8, length: usize }
#[repr(C)]
struct PathEntry { name: Text, part: Part, discriminant: u32 }
#[repr(C)]
pub(crate) struct PathHost {
    fields: FieldHost,
    entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry,
    tag: unsafe extern "C" fn(*const c_void, u32) -> u32,
}
#[derive(Clone, Copy)]
#[repr(u32)]
#[cfg(feature = "compiler")]
pub(crate) enum StorageMode { Borrow, CleanupBorrow, CleanupRequirement }
#[repr(u32)]
#[cfg(feature = "compiler")]
pub(crate) enum StorageNeed { Absent, Present, Contract, Field, Variant, Array, Dataset }
#[repr(C)]
#[cfg(feature = "compiler")]
struct StorageCursor {
    next: usize,
    mode: StorageMode,
}
#[repr(C)]
#[cfg(feature = "compiler")]
pub(crate) struct StorageStep {
    pub(crate) index: usize,
    pub(crate) need: StorageNeed,
}

#[cfg(feature = "compiler")]
pub(crate) struct StorageWalk<'a> {
    cursor: StorageCursor,
    node: Node,
    empty_dataset: u32,
    name: &'a str,
}

#[cfg(feature = "compiler")]
impl<'a> StorageWalk<'a> {
    pub(crate) fn new(ty: &'a Ty, mode: StorageMode) -> Self {
        Self {
            cursor: StorageCursor { next: 0, mode },
            node: unsafe { inspect(address(ty)) },
            empty_dataset: u32::from(ty.values.first() == Some(&0)),
            name: &ty.name,
        }
    }

    pub(crate) fn mode(&self) -> StorageMode {
        self.cursor.mode
    }

    pub(crate) fn step(&mut self, found: bool, visited: &mut crate::frontend::ActiveTypes) -> StorageStep {
        unsafe { b_storage_step(&mut self.cursor, &self.node, self.empty_dataset, u32::from(found),
            visited, crate::names::Bytes::new(self.name)) }
    }
}

#[repr(u32)]
#[cfg(feature = "compiler")]
pub(crate) enum ReferenceNeed {
    Done, Signature, Parameter, Result, Argument, Field, Variant, Array, View, Dataset,
}
#[repr(C)]
#[derive(Default)]
#[cfg(feature = "compiler")]
struct ReferenceCursor {
    next: usize,
    phase: u32,
}
#[repr(C)]
#[cfg(feature = "compiler")]
struct ReferenceShape {
    arguments: usize,
    fields: usize,
    variants: usize,
    parameters: usize,
    signature: u32,
    result: u32,
    array: u32,
    view: u32,
    dataset: u32,
}
#[repr(C)]
#[cfg(feature = "compiler")]
pub(crate) struct ReferenceStep {
    pub(crate) index: usize,
    pub(crate) need: ReferenceNeed,
}

#[cfg(feature = "compiler")]
pub(crate) struct ReferenceWalk<'a> {
    cursor: ReferenceCursor,
    shape: ReferenceShape,
    name: &'a str,
}

#[cfg(feature = "compiler")]
impl<'a> ReferenceWalk<'a> {
    pub(crate) fn new(ty: &'a Ty) -> Self {
        Self {
            cursor: ReferenceCursor::default(),
            name: &ty.name,
            shape: ReferenceShape {
                arguments: ty.arguments.len(),
                fields: ty.fields.len(),
                variants: ty.variants.len(),
                parameters: 0,
                signature: u32::from(ty.function.is_some()),
                result: 0,
                array: u32::from(ty.array.is_some()),
                view: u32::from(ty.view.is_some()),
                dataset: u32::from(ty.dataset.is_some()),
            },
        }
    }

    pub(crate) fn signature(&mut self, parameters: usize, result: bool) {
        self.shape.parameters = parameters;
        self.shape.result = u32::from(result);
    }

    pub(crate) fn step(&mut self, visited: &mut crate::frontend::ActiveTypes) -> ReferenceStep {
        unsafe { b_reference_step(&mut self.cursor, &self.shape, visited, crate::names::Bytes::new(self.name)) }
    }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::numeric"]
    fn b_numeric(value:*const c_void,host:NumericHost)->u32;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::reference_step"]
    fn b_reference_step(cursor: &mut ReferenceCursor, shape: &ReferenceShape,
        visited: &mut crate::frontend::ActiveTypes, name: crate::names::Bytes) -> ReferenceStep;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::storage_step"]
    fn b_storage_step(cursor: &mut StorageCursor, node: &Node, empty_dataset: u32, found: u32,
        visited: &mut crate::frontend::ActiveTypes, name: crate::names::Bytes) -> StorageStep;
    #[link_name = "codec.type_layout::contains"]
    fn b_contains(value: *const c_void, query: Query, host: Host) -> u32;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::zero_valid"]
    fn b_zero_valid(value: *const c_void, host: Host,
        discriminant: unsafe extern "C" fn(*const c_void, usize) -> u32) -> u32;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::visit_fields"]
    fn b_visit_fields(value: *const c_void, host: FieldHost, selection: FieldSelection, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, u32, *const c_void));
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::select_snapshot_columns"]
    fn b_select_snapshot_columns(columns: *mut SnapshotColumn, count: usize, ranges: usize,
        write: u32, context: *const c_void, host: SnapshotColumnHost);
    #[link_name = "codec.type_layout::task_output_owners"]
    fn b_task_output_owners(value: *const c_void, base: u32, host: FieldHost, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, u32, *const c_void));
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::dataset_count"]
    fn source_dataset_count(value: *const c_void, host: Host) -> usize;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::dataset_path"]
    fn source_dataset_path(value: *const c_void, ordinal: usize, host: Host, context: *mut c_void, emit: DatasetPathEmit);
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.type_layout::dataset_paths"]
    fn source_dataset_paths(value: *const c_void, host: Host, context: *mut c_void, emit: DatasetPathEmit);
    #[link_name = "codec.type_layout::field"]
    fn b_field(value: *const c_void, path: Text, words: *const u32, word_count: usize,
        active: u32, host: PathHost) -> Part;
    #[link_name = "codec.type_layout::field_layout_at"]
    fn b_field_layout_at(value: *const c_void, offset: u32, expected: *const c_void, host: PathHost,
        equal: unsafe extern "C" fn(*const c_void, *const c_void) -> u32) -> *const c_void;
    #[link_name = "codec.type_layout::linear_positions"]
    fn linear_positions(base: u32, stride: u32, count: u64, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, u64, u32));
    #[link_name = "codec.type_layout::ray_hit_fields"]
    fn b_ray_hit_fields(context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, Text, u32, Builtin)) -> VectorLayout;
}

#[cfg(feature = "compiler")]
pub(crate) fn dataset_count(value: &Ty) -> usize {
    unsafe { source_dataset_count(address(value), DATASET_PATH_TYPES) }
}

#[cfg(feature = "compiler")]
pub(crate) unsafe fn dataset_indices<'a>(indices: *const usize, count: usize) -> &'a [usize] {
    if count == 0 { return &[]; }
    unsafe { std::slice::from_raw_parts(indices, count) }
}

#[cfg(feature = "compiler")]
pub(crate) fn dataset_path(value: &Ty, ordinal: usize) -> Option<Vec<usize>> {
    unsafe extern "C" fn emit(context: *mut c_void, indices: *const usize, count: usize) {
        *unsafe { &mut *context.cast::<Option<Vec<usize>>>() } = Some(unsafe { dataset_indices(indices, count) }.to_vec());
    }
    let mut path = None;
    unsafe {
        source_dataset_path(address(value), ordinal, DATASET_PATH_TYPES, ptr::from_mut(&mut path).cast(), emit);
    }
    path
}

#[cfg(feature = "compiler")]
pub(crate) fn dataset_paths(value: &Ty) -> Vec<Vec<usize>> {
    unsafe extern "C" fn emit(context: *mut c_void, indices: *const usize, count: usize) {
        unsafe { &mut *context.cast::<Vec<Vec<usize>>>() }.push(unsafe { dataset_indices(indices, count) }.to_vec());
    }
    let mut rows = Vec::new();
    unsafe {
        source_dataset_paths(address(value), DATASET_PATH_TYPES, ptr::from_mut(&mut rows).cast(), emit);
    }
    rows
}

pub(super) fn contains(value: &Ty, query: Query) -> bool {
    unsafe { b_contains(address(value), query, Host { inspect, child }) != 0 }
}
pub(super) fn numeric(value:&Ty)->bool {
    unsafe { b_numeric(address(value),NumericHost {types:Host {inspect,child},inspect:numeric_node,scalar:numeric_scalar})!=0 }
}
unsafe extern "C" fn numeric_node(value:*const c_void)->NumericNode {
    let ty=unsafe { &*value.cast::<Ty>() };
    NumericNode {name:ty.name.as_ptr(),length:ty.name.len(),function:u32::from(ty.function.is_some()),
        enumeration:u32::from(ty.enumeration),variants:ty.variants.len(),view:u32::from(ty.view.is_some()),
        array:u32::from(ty.array.is_some()),fields:ty.fields.len(),components:ty.components.len()}
}
unsafe extern "C" fn numeric_scalar(value:*const c_void,index:usize)->u32 {
    unsafe { &*value.cast::<Ty>() }.components[index].0 as u32
}
unsafe extern "C" fn inspect(value: *const c_void) -> Node {
    let ty = unsafe { &*value.cast::<Ty>() };
    Node {
        task: u32::from(ty.task_result().is_some()),
        cleanup: u32::from(ty.cleanup.is_some()),
        dataset: u32::from(ty.dataset.is_some()),
        view: u32::from(ty.view.is_some()),
        array: u32::from(ty.array.is_some()),
        address: u32::from(ty.is_address()),
        variants: ty.variants.len(), fields: ty.fields.len(),
        count: if ty.array.is_some() { ty.values[0] } else { 0 }, alignment: ty.align,
    }
}
unsafe extern "C" fn child(value: *const c_void, kind: Child, index: usize) -> *const c_void {
    let ty = unsafe { &*value.cast::<Ty>() };
    address(match kind {
        Child::Variant => ty.variants[index].ty.as_ref(),
        Child::Array => ty.array.as_deref().unwrap(),
        Child::Field => ty.fields[index].2.as_ref(),
    })
}

#[cfg(feature = "compiler")]
pub(super) fn borrows(value: &Ty) -> Vec<(u32, &Ty)> {
    let mut output = Vec::new();
    visit_fields(value, FieldSelection::Borrow, |offset, value| output.push((offset, value)));
    output
}

#[cfg(feature = "compiler")]
pub(super) fn visit_fields<'a, F: FnMut(u32, &'a Ty)>(value: &'a Ty, selection: FieldSelection, mut visit: F) {
    unsafe extern "C" fn dispatch<'a, F: FnMut(u32, &'a Ty)>(
        context: *mut c_void, offset: u32, value: *const c_void,
    ) {
        // B visits only the original value and layout children during this call.
        unsafe { (&mut *context.cast::<F>())(offset, &*value.cast::<Ty>()) };
    }
    unsafe {
        b_visit_fields(address(value), FieldHost { types: Host { inspect, child }, part }, selection,
            ptr::from_mut(&mut visit).cast(), dispatch::<F>);
    }
}

#[cfg(feature = "compiler")]
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum SnapshotColumn { Skip, Scalar, Address }

#[cfg(feature = "compiler")]
impl SnapshotColumn {
    pub(crate) fn captured(self) -> bool { self != Self::Skip }
    pub(crate) fn address(self) -> bool { self == Self::Address }
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct MetadataRange { start: u32, end: u32 }

#[cfg(feature = "compiler")]
#[repr(C)]
struct SnapshotColumnHost {
    word: unsafe extern "C" fn(*const c_void, usize) -> u32,
    metadata: unsafe extern "C" fn(*const c_void, usize) -> MetadataRange,
}

#[cfg(feature = "compiler")]
impl Ty {
    pub(crate) fn snapshot_columns(
        &self, count: usize, write: bool, ranges: &[std::ops::Range<u32>],
    ) -> Vec<SnapshotColumn> {
        struct Marks<'a> { ty: &'a Ty, columns: &'a mut [SnapshotColumn] }
        struct Source<'a> { ty: &'a Ty, ranges: &'a [std::ops::Range<u32>] }

        unsafe extern "C" fn mark(context: *mut c_void, word: u32, _: *const c_void) {
            let source = unsafe { &mut *context.cast::<Marks<'_>>() };
            let component = source.ty.components.iter().position(|(_, offset)| *offset == word).unwrap();
            if let Some(mark) = source.columns.get_mut(component) {
                *mark = SnapshotColumn::Address;
            }
        }
        unsafe extern "C" fn word(context: *const c_void, component: usize) -> u32 {
            unsafe { &*context.cast::<Source<'_>>() }.ty.components[component].1
        }
        unsafe extern "C" fn metadata(context: *const c_void, index: usize) -> MetadataRange {
            let range = &unsafe { &*context.cast::<Source<'_>>() }.ranges[index];
            MetadataRange { start: range.start, end: range.end }
        }

        let mut columns = vec![SnapshotColumn::Skip; count];
        unsafe {
            let mut marks = Marks { ty: self, columns: &mut columns };
            b_visit_fields(address(self), FieldHost { types: Host { inspect, child }, part },
                FieldSelection::Address, ptr::from_mut(&mut marks).cast(), mark);
            let source = Source { ty: self, ranges };
            b_select_snapshot_columns(columns.as_mut_ptr(), count, ranges.len(), u32::from(write),
                ptr::from_ref(&source).cast(), SnapshotColumnHost { word, metadata });
        }
        columns
    }
}

pub(super) fn task_output_owners(value: &Ty) -> Vec<(u32, &Ty)> {
    let mut output: Vec<(u32, &Ty)> = Vec::new();
    unsafe {
        b_task_output_owners(address(value), 0, FieldHost { types: Host { inspect, child }, part },
            ptr::from_mut(&mut output).cast(), emit);
    }
    output
}

unsafe extern "C" fn part(value: *const c_void, index: usize) -> Part {
    let (offset, value) = unsafe { &*value.cast::<Ty>() }.aggregate_part(index);
    Part { value: address(value), offset }
}
// B emits only the original value or its owned layout children. The result
// remains borrowed from the input Ty; no reference escapes that ownership.
unsafe extern "C" fn emit(context: *mut c_void, offset: u32, value: *const c_void) {
    let output = unsafe { &mut *context.cast::<Vec<(u32, &Ty)>>() };
    output.push((offset, unsafe { &*value.cast::<Ty>() }));
}

#[cfg(feature = "compiler")]
pub(super) fn zero_valid(value: &Ty) -> bool {
    unsafe { b_zero_valid(address(value), Host { inspect, child }, discriminant) != 0 }
}
#[cfg(feature = "compiler")]
unsafe extern "C" fn discriminant(value: *const c_void, index: usize) -> u32 {
    unsafe { &*value.cast::<Ty>() }.variants[index].discriminant
}

pub(super) fn field<'a>(value: &'a Ty, path: &str, words: Option<&[u32]>) -> Option<(u32, &'a Ty)> {
    let (words, word_count, active) = match words {
        Some(words) => (words.as_ptr(), words.len(), 1),
        None => (ptr::null(), 0, 0),
    };
    let found = unsafe {
        b_field(address(value), Text { bytes: path.as_ptr(), length: path.len() }, words, word_count,
            active, path_host())
    };
    if found.value.is_null() { None } else { Some((found.offset, unsafe { &*found.value.cast::<Ty>() })) }
}
unsafe extern "C" fn entry(value: *const c_void, kind: Child, index: usize) -> PathEntry {
    let ty = unsafe { &*value.cast::<Ty>() };
    let (name, offset, value, discriminant) = if matches!(kind, Child::Variant) {
        let variant = &ty.variants[index];
        (&variant.name, ty.variant_payload_offset(), variant.ty.as_ref(), variant.discriminant)
    } else {
        let (name, offset, field) = &ty.fields[index];
        (name, *offset, field.as_ref(), 0)
    };
    PathEntry { name: Text { bytes: name.as_ptr(), length: name.len() },
        part: Part { value: address(value), offset }, discriminant }
}
unsafe extern "C" fn tag(value: *const c_void, bits: u32) -> u32 {
    unsafe { &*value.cast::<Ty>() }.variant_tag(bits)
}

pub(crate) fn path_host() -> PathHost {
    PathHost { fields: FieldHost { types: Host { inspect, child }, part }, entry, tag }
}

#[repr(C)]
struct TaskPayloadShape { size: u32, tag_bytes: u32 }

#[repr(C)]
struct TaskPayloadStorage {
    element: *const c_void,
    data: *const u8,
    stride: u32,
    count: u32,
    owned: u32,
}

#[repr(C)]
struct TaskPayloadHost {
    paths: PathHost,
    shape: unsafe extern "C" fn(*const c_void) -> TaskPayloadShape,
    context: *mut c_void,
    consumed: unsafe extern "C" fn(*const c_void, *const u8, u32) -> u32,
    dataset: unsafe extern "C" fn(*mut c_void, usize) -> TaskPayloadStorage,
    borrowed_field: Text,
    selection: *mut c_void,
    shared: u32,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::select_task_payload"]
    fn b_select_task_payload(value: *const c_void, data: *const u8, host: TaskPayloadHost) -> u32;
}

struct TaskPayloadInput<Consumed, Dataset> {
    consumed: Consumed,
    dataset: Dataset,
}

unsafe extern "C" fn task_payload_shape(value: *const c_void) -> TaskPayloadShape {
    let ty = unsafe { &*value.cast::<Ty>() };
    let tag_bytes = if ty.variants.is_empty() { 0 } else { ty.components[0].0.size() };
    TaskPayloadShape { size: ty.size, tag_bytes }
}

unsafe extern "C" fn task_payload_consumed<Consumed, Dataset>(
    ctx: *const c_void, value: *const u8, size: u32,
) -> u32
where
    Consumed: Fn(*const u8, u32) -> bool,
{
    let host = unsafe { &*ctx.cast::<TaskPayloadInput<Consumed, Dataset>>() };
    u32::from((host.consumed)(value, size))
}

unsafe extern "C" fn task_payload_dataset<'a, Consumed, Dataset>(
    ctx: *mut c_void, slot: usize,
) -> TaskPayloadStorage
where
    Dataset: FnMut(usize) -> Option<TaskPayloadElements<'a>>,
{
    let host = unsafe { &mut *ctx.cast::<TaskPayloadInput<Consumed, Dataset>>() };
    if let Some(storage) = (host.dataset)(slot) {
        return TaskPayloadStorage {
            element: address(storage.layout), data: storage.data, stride: storage.stride,
            count: storage.count, owned: u32::from(storage.owned),
        };
    }
    TaskPayloadStorage { element: ptr::null(), data: ptr::null(), stride: 0, count: 0, owned: 0 }
}

pub(super) unsafe fn select_task_payload<'a, Consumed, Dataset>(
    value: &Ty, data: *const u8, selection: *mut c_void, shared: bool,
    consumed: Consumed, dataset: Dataset,
) -> Result<(), TaskPayloadError>
where
    Consumed: Fn(*const u8, u32) -> bool,
    Dataset: FnMut(usize) -> Option<TaskPayloadElements<'a>>,
{
    let mut input = TaskPayloadInput { consumed, dataset };
    let host = TaskPayloadHost { paths: path_host(), shape: task_payload_shape,
        context: ptr::from_mut(&mut input).cast(), consumed: task_payload_consumed::<Consumed, Dataset>,
        dataset: task_payload_dataset::<Consumed, Dataset>,
        borrowed_field: task_bytes(Ty::TASK_READ_FIELD_PREFIX.as_bytes()), selection, shared: u32::from(shared) };
    match unsafe { b_select_task_payload(address(value),data,host) } {
        0 => Ok(()),
        2 => Err(TaskPayloadError::OwnedStorage),
        3 => Err(TaskPayloadError::CpuStorage),
        4 => Err(TaskPayloadError::CrossBorrow),
        _ => panic!("active task payload must use a declared variant tag"),
    }
}

#[repr(C)]
struct TaskPacketCell { offset: u32, size: u32, pointer: u32 }
#[repr(C)]
struct TaskPacketHost {
    paths: PathHost,
    cell: unsafe extern "C" fn(*const c_void, usize) -> TaskPacketCell,
}
unsafe extern "C" fn task_packet_cell(ty: *const c_void, index: usize) -> TaskPacketCell {
    let value = unsafe { &*ty.cast::<Ty>() };
    let (scalar, offset) = value.components[index];
    TaskPacketCell { offset, size: scalar.size(), pointer: u32::from(scalar == Scalar::U64) }
}

#[repr(C)]
struct TaskResultInput {
    layout: *const c_void,
    types: *const c_void,
    input: Text,
    flags: Text,
    position_prefix: Text,
    dataset_prefix: Text,
    flag_stride: usize,
}

#[repr(C)]
struct TaskResultLayout {
    packet: TaskPacketHost,
    type_at: unsafe extern "C" fn(*const c_void, usize) -> *const c_void,
    argument: unsafe extern "C" fn(*const c_void, usize) -> *const c_void,
}

#[repr(C)]
struct TaskResultSink {
    context: *mut c_void,
    visit: unsafe extern "C" fn(*mut c_void, TaskResultPosition, TaskResultAction) -> u32,
}

#[repr(C)]
struct TaskResultStorage {
    check: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    writable_base: unsafe extern "C" fn(*mut c_void, usize) -> *mut u8,
}

#[repr(u32)]
#[allow(dead_code)] // B supplies the action.
enum TaskInputAction { Owned, Shared, Consumed }

#[repr(C)]
struct TaskInputValues {
    context: *mut c_void,
    visit: unsafe extern "C" fn(*mut c_void, TaskResultPosition, TaskInputAction) -> u32,
}

#[repr(C)]
struct TaskInputStorage {
    lend: unsafe extern "C" fn(*mut c_void, usize, u32) -> u32,
    row_base: unsafe extern "C" fn(*mut c_void, usize, u32) -> *const u8,
    install: unsafe extern "C" fn(*mut c_void) -> u32,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::bind_task_inputs"]
    fn b_bind_task_inputs(input: TaskResultInput, read_prefix: Text, host: TaskResultLayout,
        values: TaskInputValues, storage: TaskInputStorage) -> u32;
    #[link_name = "codec.type_layout::retire_task_inputs"]
    fn b_retire_task_inputs(input: TaskResultInput, host: TaskResultLayout, values: TaskInputValues) -> u32;
    #[link_name = "codec.type_layout::consume_task_result_positions"]
    fn b_consume_task_result_positions(positions: &TaskResultPositions, values: TaskInputValues);
    #[link_name = "codec.type_layout::capture_task_results"]
    fn b_capture_task_results(input: TaskResultInput, result: *const c_void, success: u32,
        nested: *const TaskResultPosition, nested_count: usize,
        host: TaskResultLayout, sink: TaskResultSink, storage: TaskResultStorage) -> u32;
    #[link_name = "codec.type_layout::record_task_results"]
    fn b_record_task_results(input: TaskResultInput, host: TaskResultLayout, positions: &mut TaskResultPositions) -> u32;
    #[link_name = "codec.type_layout::merge_task_result_positions"]
    fn b_merge_task_result_positions(parent: &mut TaskResultPositions, nested: &mut TaskResultPositions);
    #[link_name = "codec.type_layout::release_task_result_positions"]
    fn b_release_task_result_positions(positions: &mut TaskResultPositions);
    #[link_name = "codec.type_layout::matches_task_completion"]
    fn b_matches_task_completion(layout: *const c_void, output: *const u8, completion: *const u8,
        host: PathHost) -> u32;
}

unsafe extern "C" fn task_result_type(types: *const c_void, index: usize) -> *const c_void {
    let types = unsafe { &*types.cast::<&[Ty]>() };
    address(&types[index])
}

unsafe extern "C" fn task_result_argument(ty: *const c_void, index: usize) -> *const c_void {
    let ty = unsafe { &*ty.cast::<Ty>() };
    address(&ty.arguments[index])
}

fn task_result_layout() -> TaskResultLayout {
    TaskResultLayout { packet: TaskPacketHost { paths: path_host(), cell: task_packet_cell },
        type_at: task_result_type, argument: task_result_argument }
}

fn task_bytes(bytes: &[u8]) -> Text { Text { bytes: bytes.as_ptr(), length: bytes.len() } }

fn task_packet_input(types: &&[Ty], input_type: usize, input: Text, flags: Text) -> TaskResultInput {
    TaskResultInput {
        layout: address(&types[input_type]), types: ptr::from_ref(types).cast(), input, flags,
        position_prefix: task_bytes(Ty::TASK_OWNED_REFERENCE_PREFIX.as_bytes()),
        dataset_prefix: task_bytes(Ty::TASK_BORROWED_DATASET_PREFIX.as_bytes()),
        flag_stride: Scalar::Bool.size() as usize,
    }
}

struct TaskBinding<'a,A: TaskInputAccess> {
    access: &'a mut A,
    error: Option<A::Error>,
}

impl<A: TaskInputAccess> TaskBinding<'_,A> {
    unsafe extern "C" fn visit(
        context: *mut c_void, position: TaskResultPosition, action: TaskInputAction,
    ) -> u32 {
        let binding = unsafe { &mut *context.cast::<Self>() };
        binding.error = binding.access.gather(position, matches!(action, TaskInputAction::Shared)).err();
        u32::from(binding.error.is_none())
    }

    unsafe extern "C" fn lend(context: *mut c_void, slot: usize, writable: u32) -> u32 {
        let binding = unsafe { &mut *context.cast::<Self>() };
        binding.error = binding.access.lend(slot,writable != 0).err();
        u32::from(binding.error.is_none())
    }

    unsafe extern "C" fn row_base(context: *mut c_void, slot: usize, writable: u32) -> *const u8 {
        let binding = unsafe { &mut *context.cast::<Self>() };
        binding.access.row_base(slot,writable != 0)
    }

    unsafe extern "C" fn install(context: *mut c_void) -> u32 {
        let binding = unsafe { &mut *context.cast::<Self>() };
        binding.error = binding.access.install().err();
        u32::from(binding.error.is_none())
    }
}

pub(super) unsafe fn bind_task_inputs<A: TaskInputAccess>(
    types: &[Ty], input_type: usize, input: &mut [u8], access: &mut A,
) -> Result<(), A::Error> {
    let input = task_packet_input(&types,input_type,
        Text { bytes: input.as_mut_ptr(), length: input.len() },task_bytes(&[]));
    let mut binding = TaskBinding { access, error: None };
    let values = TaskInputValues { context: ptr::from_mut(&mut binding).cast(), visit: TaskBinding::<A>::visit };
    let storage = TaskInputStorage { lend: TaskBinding::<A>::lend, row_base: TaskBinding::<A>::row_base,
        install: TaskBinding::<A>::install };
    let status = unsafe {
        b_bind_task_inputs(input,task_bytes(Ty::TASK_READ_FIELD_PREFIX.as_bytes()),task_result_layout(),values,storage)
    };
    match status {
        1 => Ok(()),
        0 => Err(binding.error.expect("task binding stopped at the original storage error")),
        _ => panic!("task input descriptors must match the generated packet"),
    }
}

unsafe extern "C" fn consume_task_position<F: FnMut(&Ty,*mut u8)>(
    context: *mut c_void, position: TaskResultPosition, _: TaskInputAction,
) -> u32 {
    let consumed = unsafe { &mut *context.cast::<F>() };
    let (ty,address) = unsafe { position.parts() };
    consumed(ty,address);
    1
}

pub(super) unsafe fn retire_task_inputs<F: FnMut(&Ty,*mut u8)>(packet: TaskPacket<'_>, mut consumed: F) {
    let input = task_packet_input(&packet.types,packet.input_type,task_bytes(packet.input),task_bytes(&[]));
    let values = TaskInputValues { context: ptr::from_mut(&mut consumed).cast(), visit: consume_task_position::<F> };
    assert_eq!(unsafe { b_retire_task_inputs(input,task_result_layout(),values) },1,
        "retired task descriptors must match the generated packet");
}

pub(super) unsafe fn consume_task_result_positions<F: FnMut(&Ty,*mut u8)>(
    positions: &TaskResultPositions, mut consumed: F,
) {
    let values = TaskInputValues { context: ptr::from_mut(&mut consumed).cast(), visit: consume_task_position::<F> };
    unsafe { b_consume_task_result_positions(positions,values); }
}

struct TaskCapture<'a, A: TaskResultAccess> {
    access: &'a mut A,
    error: Option<A::Error>,
}

impl<A: TaskResultAccess> TaskCapture<'_, A> {
    unsafe extern "C" fn visit(
        context: *mut c_void, position: TaskResultPosition, action: TaskResultAction,
    ) -> u32 {
        let capture = unsafe { &mut *context.cast::<Self>() };
        capture.error = capture.access.visit(position, action).err();
        u32::from(capture.error.is_none())
    }

    unsafe extern "C" fn check(context: *mut c_void, slot: usize) -> u32 {
        let capture = unsafe { &mut *context.cast::<Self>() };
        capture.error = capture.access.check_cpu(slot).err();
        u32::from(capture.error.is_none())
    }

    unsafe extern "C" fn writable_base(context: *mut c_void, slot: usize) -> *mut u8 {
        let capture = unsafe { &mut *context.cast::<Self>() };
        capture.access.writable_base(slot)
    }
}

pub(super) unsafe fn capture_task_results<A: TaskResultAccess>(
    packet: TaskPacket<'_>, output: &mut [u8], success: bool,
    nested: Option<&TaskResultPositions>, access: &mut A,
) -> Result<(), A::Error> {
    let mut capture = TaskCapture { access, error: None };
    let input = task_packet_input(&packet.types,packet.input_type,task_bytes(packet.input),
        Text { bytes: output.as_mut_ptr(), length: output.len() });
    let sink = TaskResultSink { context: ptr::from_mut(&mut capture).cast(), visit: TaskCapture::<A>::visit };
    let storage = TaskResultStorage { check: TaskCapture::<A>::check, writable_base: TaskCapture::<A>::writable_base };
    let result = address(&packet.types[packet.input_type + 1]);
    let (positions,count) = nested.map_or((ptr::null(),0), |nested| (nested.rows.cast_const(),nested.count));
    let status = unsafe {
        b_capture_task_results(input, result, u32::from(success), positions, count,
            task_result_layout(), sink, storage)
    };
    match status {
        1 => Ok(()),
        0 => Err(capture.error.expect("task result capture stopped at the original storage error")),
        _ => panic!("task result descriptors must match the generated output"),
    }
}

pub(super) unsafe fn record_task_results(
    packet: TaskPacket<'_>, output: &[u8], positions: &mut TaskResultPositions,
) {
    let input = task_packet_input(&packet.types,packet.input_type,task_bytes(packet.input),task_bytes(output));
    let status = unsafe { b_record_task_results(input,task_result_layout(),positions) };
    assert_eq!(status, 1, "task result descriptors must match the generated output");
}

pub(super) unsafe fn merge_task_result_positions(parent: &mut TaskResultPositions, nested: &mut TaskResultPositions) {
    unsafe { b_merge_task_result_positions(parent,nested); }
}

pub(super) unsafe fn release_task_result_positions(positions: &mut TaskResultPositions) {
    unsafe { b_release_task_result_positions(positions); }
}

pub(super) fn matches_task_completion(value: &Ty, output: *const u8, completion: *const u8) -> bool {
    unsafe { b_matches_task_completion(address(value), output, completion, path_host()) != 0 }
}

#[repr(C)]
struct TaskCompletionWords { state: u32, extent: u32, payload: u32, success: u32, failed: u32 }
const TASK_COMPLETION_WORDS: TaskCompletionWords = TaskCompletionWords {
    state: Ty::TASK_COMPLETION_STATUS, extent: Ty::TASK_COMPLETION_EXTENT,
    payload: Ty::TASK_COMPLETION_PAYLOAD, success: Ty::TASK_COMPLETION_SUCCESS,
    failed: Ty::TASK_COMPLETION_FAILED,
};

#[repr(C)]
struct TaskCompletionLayout {
    paths: PathHost,
    shape: unsafe extern "C" fn(*const c_void) -> TaskPayloadShape,
}

#[repr(C)]
struct PackedValueField { scalar: u32, offset: u32 }

#[repr(C)]
struct PackedValueLayout {
    fields: *const c_void,
    count: usize,
    field: unsafe extern "C" fn(*const c_void, usize) -> PackedValueField,
}

impl PackedValueLayout {
    fn new(fields: &[(Scalar, u32)]) -> Self {
        unsafe extern "C" fn field(fields: *const c_void, index: usize) -> PackedValueField {
            let (scalar, offset) = unsafe { *fields.cast::<(Scalar,u32)>().add(index) };
            PackedValueField { scalar: scalar as u32, offset }
        }
        Self { fields: fields.as_ptr().cast(), count: fields.len(), field }
    }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::create_task_buffers"]
    fn b_create_task_buffers(input: *const c_void, output: *const c_void, source: *const u8,
        fields: PackedValueLayout, words: TaskCompletionWords, host: TaskCompletionLayout) -> TaskBuffers;
    #[link_name = "codec.type_layout::release_task_buffers"]
    fn b_release_task_buffers(allocation: *mut u8);
    #[link_name = "codec.type_layout::clear_task_storage"]
    fn b_clear_task_storage(output: *mut u8, bytes: usize);
    #[link_name = "codec.type_layout::publish_task_start"]
    fn b_publish_task_start(layout: *const c_void, output: *mut u8, success: u32, value: u64, host: PathHost);
    #[link_name = "codec.type_layout::publish_task_completion"]
    fn b_publish_task_completion(output: *mut u8, result: *const u8, count: usize,
        error: *const c_void, words: TaskCompletionWords);
    #[link_name = "codec.type_layout::copy_record_fields"]
    fn b_copy_record_fields(source: *const u8, target: *mut u8, records: usize, stride: usize, layout: PackedValueLayout);
    #[link_name = "codec.type_layout::encode_packed_uniform"]
    fn b_encode_packed_uniform(source: *const c_void, layout: PackedValueLayout, target: *mut crate::resource::Value);
}

pub(super) unsafe fn create_task_buffers(input: &Ty, output: &Ty, source: *const u8) -> TaskBuffers {
    let fields = PackedValueLayout::new(&input.components);
    let host = TaskCompletionLayout { paths: path_host(), shape: task_payload_shape };
    unsafe { b_create_task_buffers(address(input),address(output),source,fields,TASK_COMPLETION_WORDS,host) }
}

pub(super) unsafe fn release_task_buffers(allocation: *mut u8) {
    unsafe { b_release_task_buffers(allocation); }
}

pub(super) unsafe fn clear_task_storage(output: *mut u8, bytes: usize) {
    unsafe { b_clear_task_storage(output,bytes); }
}

pub(super) unsafe fn copy_initialized_fields(
    layout: &Ty, records: usize, stride: usize, source: *const u8, target: *mut u8,
) {
    let fields = PackedValueLayout::new(&layout.components);
    unsafe { b_copy_record_fields(source,target,records,stride,fields); }
}

pub(super) unsafe fn decode_packed_uniform(layout: &Ty, source: *const c_void, target: *mut crate::resource::Value) {
    let fields = PackedValueLayout::new(&layout.components);
    unsafe { b_encode_packed_uniform(source,fields,target); }
}

pub(super) unsafe fn publish_task_start(value: &Ty, output: *mut u8, success: bool, payload: u64) {
    unsafe { b_publish_task_start(address(value), output, u32::from(success), payload, path_host()) }
}

pub(super) unsafe fn publish_task_completion(output: *mut u8, result: &[u8], error: *const c_void) {
    unsafe { b_publish_task_completion(output, result.as_ptr(), result.len(), error, TASK_COMPLETION_WORDS) }
}

pub(super) unsafe extern "C" fn layout_equal(left: *const c_void, right: *const c_void) -> u32 {
    u32::from(unsafe { *left.cast::<Ty>() == *right.cast::<Ty>() })
}

pub(super) fn field_layout_at<'a>(value: &'a Ty, offset: u32, expected: &Ty) -> Option<&'a Ty> {
    let found = unsafe { b_field_layout_at(address(value), offset, address(expected), path_host(), layout_equal) };
    unsafe { found.cast::<Ty>().as_ref() }
}

pub(super) fn vector_slots(scalar: Scalar, count: usize) -> Vec<(Scalar, u32)> {
    let mut result = Vec::with_capacity(count);
    append_linear_slots(&mut result, 0, scalar, count);
    result
}

pub(super) fn append_linear_slots(result: &mut Vec<(Scalar, u32)>, base: u32, scalar: Scalar, count: usize) {
    struct Slots<'a> {
        scalar: Scalar,
        result: &'a mut Vec<(Scalar, u32)>,
    }
    unsafe extern "C" fn append(context: *mut c_void, _: u64, offset: u32) {
        let slots = unsafe { &mut *context.cast::<Slots<'_>>() };
        slots.result.push((slots.scalar, offset));
    }

    let mut slots = Slots { scalar, result };
    unsafe { linear_positions(base, scalar.size(), count as u64, ptr::from_mut(&mut slots).cast(), append) };
}

pub(super) fn matrix_fields(row: &Ty, count: usize, stride: u32) -> Vec<(String, u32, Box<Ty>)> {
    struct Fields<'a> {
        row: &'a Ty,
        result: Vec<(String, u32, Box<Ty>)>,
    }
    unsafe extern "C" fn append(context: *mut c_void, index: u64, offset: u32) {
        let fields = unsafe { &mut *context.cast::<Fields<'_>>() };
        fields.result.push((format!("r{index}"), offset, Box::new(fields.row.clone())));
    }

    let mut fields = Fields { row, result: Vec::with_capacity(count) };
    unsafe { linear_positions(0, stride, count as u64, ptr::from_mut(&mut fields).cast(), append) };
    fields.result
}

pub(super) fn ray_hit_fields(value: &mut Ty) -> VectorLayout {
    unsafe extern "C" fn append(context: *mut c_void, name: Text, offset: u32, kind: Builtin) {
        let value = unsafe { &mut *context.cast::<Ty>() };
        let spelling = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(name.bytes, name.length)) };
        let field = Ty::from_builtin(kind).unwrap();
        value.fields.push((spelling.to_owned(), offset, Box::new(field)));
    }

    unsafe { b_ray_hit_fields(ptr::from_mut(value).cast(), append) }
}

#[repr(u32)]
#[cfg(feature = "compiler")]
enum MemberKind {
    Missing,
    Variant,
    HiddenView,
    Length,
    Declared,
    Swizzle,
    UnknownComponent,
    ComponentBounds,
}
#[repr(C)]
#[cfg(feature = "compiler")]
struct MemberSelection {
    kind: MemberKind,
    count: u32,
    part: Part,
    lanes: [u32; 4],
}
#[repr(C)]
#[cfg(feature = "compiler")]
pub(crate) struct MemberHost {
    inspect: unsafe extern "C" fn(*const c_void) -> Node,
    entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry,
    swizzle_width: unsafe extern "C" fn(*const c_void) -> usize,
}

#[cfg(feature = "compiler")]
#[repr(u32)]
pub(crate) enum MemberIssue {
    Missing = 0,
    Variant = 1,
    HiddenView = 2,
    UnknownComponent = 6,
    ComponentBounds = 7,
}

#[cfg(feature = "compiler")]
pub(crate) enum SourceMember<'a> {
    Issue(MemberIssue),
    Length,
    Declared { ty: &'a Ty, offset: u32 },
    Swizzle { lanes: [u32; 4], count: u32 },
}
#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.type_layout::source_member"]
    fn b_source_member(value: *const c_void, name: Text, host: MemberHost) -> MemberSelection;
}
#[cfg(feature = "compiler")]
unsafe extern "C" fn swizzle_width(value: *const c_void) -> usize {
    let ty = unsafe { &*value.cast::<Ty>() };
    if ty.is_handle() { 0 } else { ty.components.len() }
}
#[cfg(feature = "compiler")]
pub(crate) fn member_host() -> MemberHost {
    MemberHost { inspect, entry, swizzle_width }
}

#[cfg(feature = "compiler")]
pub(crate) fn source_member<'a>(value: &'a Ty, name: &str) -> SourceMember<'a> {
    let selected = unsafe {
        b_source_member(address(value), Text { bytes: name.as_ptr(), length: name.len() },
            member_host())
    };
    match selected.kind {
        MemberKind::Missing => SourceMember::Issue(MemberIssue::Missing),
        MemberKind::Variant => SourceMember::Issue(MemberIssue::Variant),
        MemberKind::HiddenView => SourceMember::Issue(MemberIssue::HiddenView),
        MemberKind::Length => SourceMember::Length,
        MemberKind::Declared => SourceMember::Declared {
            ty: unsafe { &*selected.part.value.cast::<Ty>() }, offset: selected.part.offset,
        },
        MemberKind::Swizzle => SourceMember::Swizzle { lanes: selected.lanes, count: selected.count },
        MemberKind::UnknownComponent => SourceMember::Issue(MemberIssue::UnknownComponent),
        MemberKind::ComponentBounds => SourceMember::Issue(MemberIssue::ComponentBounds),
    }
}

#[repr(C)]
#[cfg(feature = "compiler")]
struct VariantMember {
    present: u32,
    discriminant: u32,
}
#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.type_layout::declared_variant"]
    fn b_declared_variant(value: *const c_void, name: Text, count: usize,
        entry: unsafe extern "C" fn(*const c_void, Child, usize) -> PathEntry) -> VariantMember;
}
#[cfg(feature = "compiler")]
impl Ty {
    pub(crate) fn declared_variant(&self, name: &str) -> Option<u32> {
        let selected = unsafe {
            b_declared_variant(address(self), Text { bytes: name.as_ptr(), length: name.len() },
                self.variants.len(), entry)
        };
        (selected.present != 0).then_some(selected.discriminant)
    }
}
