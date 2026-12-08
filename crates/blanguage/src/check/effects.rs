//! 从已声明的 write／inout 参数追踪调用方位置写入，覆盖表达式与各控制流入口。
use std::borrow::Cow;
use crate::ir::layout::{Builtin, Kind};
use crate::names::Bytes;
use super::*;
use super::owned_records::{PlaceRoot, ProjectionBytes, ProjectionSource, place_root, projection_source, root_name};
use crate::syntax::wire::{ExprRef, Optional, SignatureNode, Slice, StmtRef, StorageView, Text, TypeRef};
use std::ops::ControlFlow;
mod loop_projection;
#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
enum EffectCallKind { Ordinary, Dataset, View, Address, Callback, Position, Layout, Try, Construct, Own, Resize, Function }

#[derive(Clone, Copy)]
#[repr(C)]
struct ExpressionBindings {
    uses: *const BindingUses,
    mutable_name: unsafe extern "C" fn(*const BindingUses, crate::names::Bytes) -> u32,
}

impl ExpressionBindings {
    fn new(builder: Option<&Builder<'_>>) -> Self {
        unsafe extern "C" fn mutable_name(uses: *const BindingUses, name: crate::names::Bytes) -> u32 {
            u32::from(unsafe { &*uses }.mutable(unsafe { name.text() }))
        }

        Self {
            uses: builder.map_or(std::ptr::null(), |builder| std::ptr::from_ref(&builder.binding_uses)),
            mutable_name,
        }
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum SnapshotNeed {
    Place, Value, Ordinal, Initializer, DatasetLength, AddressOf, Position,
    AddressMember, AddressElement, Number, Boolean, Comparison, Literal, Missing,
}

#[allow(dead_code)]
#[repr(u32)]
enum WriteComparisonKind { Ordered, Equality }

#[repr(C)]
struct WriteComparison {
    kind: WriteComparisonKind,
    reverse: u32,
    strict: u32,
    negate: u32,
}

impl WriteComparison {
    fn condition(self, left: (Option<bounds::Operand>, &bounds::Proof),
        right: (Option<bounds::Operand>, &bounds::Proof)) -> bounds::Condition {
        let left = bounds::IndexConditionInput::borrow(left.0.as_ref(), left.1);
        let right = bounds::IndexConditionInput::borrow(right.0.as_ref(), right.1);
        unsafe { apply_index_comparison(self.kind as u32, self.reverse, self.strict, self.negate, &left, &right) }
    }
}

fn u32_operand(proof: &bounds::Proof) -> Option<bounds::Operand> {
    proof.known_component_bits(Scalar::U32, 0).map(|bits| bounds::Operand::Constant(Scalar::U32, bits))
        .or_else(|| proof.known_identity(0).map(bounds::Operand::Value))
}

#[repr(C)]
struct SnapshotSource {
    need: SnapshotNeed,
    value: u32,
    limit: usize,
    query: ExprRef,
    peer: ExprRef,
    text: Text,
    types: Slice,
    comparison: WriteComparison,
}

#[allow(dead_code)]
#[repr(u32)]
enum SnapshotRootKind { Missing, Current, Element }

#[repr(C)]
struct SnapshotRoot {
    kind: SnapshotRootKind,
    name: crate::names::Bytes,
    element: crate::names::Bytes,
}

unsafe extern "C" {
    #[link_name = "bootstrap.predicate_cases::apply_index_comparison"]
    fn apply_index_comparison(equality: u32, reverse: u32, strict: u32, negate: u32,
        left: &bounds::IndexConditionInput, right: &bounds::IndexConditionInput) -> bounds::Condition;
    #[link_name = "bootstrap.source_writes::snapshot_source"]
    fn snapshot_source(source: SignatureNode, locals: EffectBindingTable, bindings: crate::generics::BindingView<'_>,
        ordinal: crate::names::Bytes, uses: ExpressionBindings) -> SnapshotSource;
    #[link_name = "bootstrap.source_writes::snapshot_root"]
    fn snapshot_root(source: ProjectionSource, locals: EffectBindingTable) -> SnapshotRoot;
    #[link_name = "bootstrap.source_writes::write_boolean"]
    fn write_boolean(left: Option<&bounds::Condition>, right: Option<&bounds::Condition>, any: u32) -> WriteCondition;
}

type ComponentProjection = (Ty, Vec<Vec<usize>>);

// One original future-write query: resource identity can precede emitted storage.
pub(super) struct DataProjection<'a> {
    data: Option<&'a application::Data>,
    pub(super) resource: view::Borrow,
    pub(super) base: Ty,
    access: Access,
    pub(super) index: Option<bounds::Operand>,
    pub(super) value: ComponentProjection,
}


// The native write record owns both clause roots or has no condition.
#[derive(Default)]
#[repr(C)]
struct WriteCondition { no: *mut std::ffi::c_void, yes: *mut std::ffi::c_void }

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::release_write_condition"]
    fn release_write_condition(value: &WriteCondition);
}

impl WriteCondition {
    fn as_ref(&self) -> Option<&bounds::Condition> {
        (!self.no.is_null()).then(|| unsafe { &*std::ptr::from_ref(self).cast() })
    }

    fn into_condition(self) -> Option<bounds::Condition> {
        let value = std::mem::ManuallyDrop::new(self);
        std::ptr::NonNull::new(value.no).map(|no| unsafe {
            bounds::Condition::paths(
                bounds::Clause::from_raw(std::ptr::NonNull::new_unchecked(value.yes)),
                bounds::Clause::from_raw(no),
            )
        })
    }
}

impl From<bounds::Condition> for WriteCondition {
    fn from(value: bounds::Condition) -> Self {
        let [no, yes] = value.cases;
        Self { no: no.into_raw(), yes: yes.into_raw() }
    }
}

impl Drop for WriteCondition {
    fn drop(&mut self) {
        unsafe { release_write_condition(self) };
    }
}

struct FactoryWrite {
    source: Expr,
    resolved: Option<FactoryInstance>,
}

struct FactoryInstance {
    instance: crate::generics::Instance,
    owns: bool,
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::can_close_factory_effect"]
    fn can_close_factory_effect(declaration: SignatureNode) -> u32;
}

enum Write {
    Move { place: Expr, when: bounds::Condition },
    Position {
        place: Expr,
        call: Option<Expr>,
        contents: bool,
        iterator: Option<(String, Expr)>,
        when: WriteCondition,
        local_value: bool,
    },
    External { call:Expr, instance:Option<crate::generics::Instance>, arguments:BTreeMap<ValueIdentity,bounds::Proof>, syntax:Expressions },
    Memory {
        call: Expr,
        borrow: view::Borrow,
        effect: std::cell::OnceCell<Option<address::MemoryEffect>>,
    },
    Generator(FactoryWrite),
}

#[repr(u32)]
enum LoopIndexBinding { Missing, Value, Stored }

#[repr(C, u32)]
enum LoopIndexWrite {
    Unchanged,
    External,
    Memory(u32),
    Position(ProjectionSource),
}

#[repr(C)]
struct LoopIndexLiteral {
    token: Text,
    literal: SourceLiteral,
}

#[repr(C, u32)]
#[allow(dead_code)] // Constructed by the B source query.
enum LoopIndexSelection {
    Missing,
    Constant(u32),
    Invalid(LoopIndexLiteral),
    Bound,
    Operand,
}

#[repr(C)]
struct LoopIndexHost {
    context: *mut std::ffi::c_void,
    bind: unsafe extern "C" fn(*mut std::ffi::c_void, ProjectionBytes) -> LoopIndexBinding,
    write: unsafe extern "C" fn(*const std::ffi::c_void, u64) -> LoopIndexWrite,
}

unsafe extern "C" {
    #[link_name = "bootstrap.ownership_projection::loop_index"]
    fn b_loop_index(source: ProjectionSource, preserve_value: u32, host: LoopIndexHost, count: u64) -> LoopIndexSelection;
}

struct LoopIndexQuery<'a, 'w> {
    builder: &'a Builder<'w>,
    writes: &'a [Write],
    binding: Option<&'a Binding>,
}

impl LoopIndexQuery<'_, '_> {
    unsafe extern "C" fn bind(context: *mut std::ffi::c_void, name: ProjectionBytes) -> LoopIndexBinding {
        let query = unsafe { &mut *context.cast::<Self>() };
        query.binding = query.builder.env.get(unsafe { name.text() });
        match query.binding {
            Some(Binding::Value(value)) if value.ty == Ty::scalar(Scalar::U32) => LoopIndexBinding::Value,
            Some(Binding::Owned(owner)) if *owner.place.ty() == Ty::scalar(Scalar::U32) => LoopIndexBinding::Stored,
            _ => LoopIndexBinding::Missing,
        }
    }

    unsafe extern "C" fn write(context: *const std::ffi::c_void, index: u64) -> LoopIndexWrite {
        let query = unsafe { &*context.cast::<Self>() };
        let write = &query.writes[index as usize];
        match write {
            Write::External { .. } | Write::Generator(..) => LoopIndexWrite::External,
            Write::Memory { .. } => {
                let changed = query.binding.and_then(Binding::stored_place).is_some_and(|owner|
                    !query.builder.memory_effect_components(write.memory_effect(), &owner, false).is_empty());
                LoopIndexWrite::Memory(changed.into())
            }
            Write::Position { contents: false, place, .. } => LoopIndexWrite::Position(projection_source(place)),
            _ => LoopIndexWrite::Unchanged,
        }
    }
}

#[repr(C)]
struct WriteProjectionIndex { expression: ExprRef, index: ExprRef }

#[repr(C)]
struct WriteProjectionMember { expression: ExprRef, field: Text }

#[repr(C)]
struct WriteProjectionAddress { expression: ExprRef, types: Slice }

#[repr(C, u32)]
#[allow(dead_code)] // Constructed from sealed syntax by the B projection.
enum WriteProjectionStep {
    Member(WriteProjectionMember),
    Index(WriteProjectionIndex),
}

#[repr(C, u32)]
#[allow(dead_code)] // Constructed from sealed syntax by the B projection.
enum WriteProjectionHead {
    Missing,
    Name(Text),
    Anchor(ExprRef),
    Address(WriteProjectionAddress),
}

#[repr(C)]
struct WriteProjectionHost {
    context: *mut std::ffi::c_void,
    anchor: unsafe extern "C" fn(*mut std::ffi::c_void, ExprRef, Optional<Text>) -> u32,
    push: unsafe extern "C" fn(*mut std::ffi::c_void, WriteProjectionStep),
}

unsafe extern "C" {
    #[link_name = "bootstrap.ownership_projection::write_projection_path"]
    fn b_write_projection_path(source: ProjectionSource, address_projection: u32, host: WriteProjectionHost) -> WriteProjectionHead;
}

struct WriteProjectionWalk<'a, F> {
    source: &'a Expr,
    anchor: F,
    steps: Vec<WriteProjectionStep>,
}

impl<F: FnMut(&Expr, Option<&str>) -> bool> WriteProjectionWalk<'_, F> {
    unsafe extern "C" fn anchor(context: *mut std::ffi::c_void, base: ExprRef, name: Optional<Text>) -> u32 {
        let walk = unsafe { &mut *context.cast::<Self>() };
        let base = walk.source.child(base.offset);
        let name = (name.present != 0).then(|| walk.source.source_view().text(name.value));
        (walk.anchor)(&base, name).into()
    }

    unsafe extern "C" fn push(context: *mut std::ffi::c_void, step: WriteProjectionStep) {
        unsafe { &mut *context.cast::<Self>() }.steps.push(step);
    }

    fn path(mut self, address_projection: bool) -> (WriteProjectionHead, Vec<WriteProjectionStep>) {
        let host = WriteProjectionHost {
            context: std::ptr::from_mut(&mut self).cast(),
            anchor: Self::anchor,
            push: Self::push,
        };
        let head = unsafe { b_write_projection_path(projection_source(self.source), address_projection.into(), host) };
        (head, self.steps)
    }
}

// The existing write consumer borrows its captures through one original call.
trait WriteSink {
    fn accept<'a>(&'a mut self, world: &'a World, value: Write) -> crate::frontend::Call<'a, Result<()>>;
}
impl<F: std::ops::AsyncFnMut(Write) -> Result<()>> WriteSink for F {
    fn accept<'a>(&'a mut self, world: &'a World, value: Write) -> crate::frontend::Call<'a, Result<()>> {
        unsafe { world.call(self(value)) }
    }
}

impl Write {
    fn memory(call: Expr, borrow: view::Borrow) -> Self {
        Self::Memory { call, borrow, effect: std::cell::OnceCell::new() }
    }

    fn memory_effect(&self) -> Option<&address::MemoryEffect> {
        let Self::Memory { borrow, effect, .. } = self else { return None; };
        effect.get_or_init(|| Builder::address_write_effect(borrow)).as_ref()
    }
}

#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)]
pub(super) enum StorageWriteKind { Descendants, Frame, Bytes }

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct StorageWrite {
    pub root: Reg,
    begin: u64,
    end: u64,
    pub kind: StorageWriteKind,
}

impl StorageWrite {
    pub fn frame(root: Reg) -> Self {
        Self { root, begin: 0, end: 0, kind: StorageWriteKind::Frame }
    }

    pub fn descendants(root: Reg) -> Self {
        Self { root, begin: 0, end: 0, kind: StorageWriteKind::Descendants }
    }
}

// B appends and frees the initialized prefix. Borrowing the slice excludes
// mutation and keeps the B buffer alive for the original consumers.
#[repr(C)]
pub(super) struct LoopStorage<T: Copy = StorageWrite> {
    data: *mut T,
    count: usize,
    capacity: usize,
}

impl<T: Copy> Default for LoopStorage<T> {
    fn default() -> Self {
        Self { data: std::ptr::null_mut(), count: 0, capacity: 0 }
    }
}

unsafe impl<T: Copy + Send> Send for LoopStorage<T> {}
unsafe impl<T: Copy + Sync> Sync for LoopStorage<T> {}

impl<T: Copy> std::ops::Deref for LoopStorage<T> {
    type Target = [T];

    fn deref(&self) -> &[T] {
        if self.count == 0 { return &[]; }
        unsafe { std::slice::from_raw_parts(self.data, self.count) }
    }
}

impl<T: Copy> Drop for LoopStorage<T> {
    fn drop(&mut self) {
        unsafe { drop_loop_storage(std::ptr::from_mut(self).cast()) };
    }
}

// The B ordered tree is borrowed from a live loop. Only an exclusive
// borrow can grow or release its records.
#[repr(C)]
#[derive(Default)]
pub(super) struct LoopSlots {
    records: *mut std::ffi::c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

unsafe impl Send for LoopSlots {}
unsafe impl Sync for LoopSlots {}

impl LoopSlots {
    pub fn contains(&self, slot: &usize) -> bool {
        unsafe { has_loop_slot(self, *slot) != 0 }
    }

    pub fn insert(&mut self, slot: usize) {
        unsafe { insert_loop_slot(self, slot) };
    }

    fn extend(&mut self, slots: impl IntoIterator<Item = usize>) {
        for slot in slots { self.insert(slot); }
    }
}

impl Drop for LoopSlots {
    fn drop(&mut self) {
        unsafe { super::clear_ordered_tree(std::ptr::from_mut(self).cast()) };
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::has_loop_slot"]
    fn has_loop_slot(slots: &LoopSlots, slot: usize) -> u32;
    #[link_name = "bootstrap.source_writes::insert_loop_slot"]
    fn insert_loop_slot(slots: &mut LoopSlots, slot: usize);
    #[link_name = "bootstrap.source_writes::drop_loop_storage"]
    fn drop_loop_storage(storage: *mut std::ffi::c_void);
}
// Immutable output of the existing loop write preanalysis, not memory state.
#[derive(Default)]
pub(super) struct LoopWrites {
    pub locals: LoopSlots,
    pub storage: LoopStorage,
    pub unknown_storage: bool,
    pub external: bool,
    pub body_bounds: Vec<(String, (u32, u32))>,
}

impl Builder<'_> {
    // 只投影可能改写的现有所有者，不求值下标或再次生成表达式代码。
    async fn written_projection(&self,expr:&Expr,name:&str,owner:&Place,iterator:Option<(&str,&Expr)>,writes:&[Write])->Result<Option<ComponentProjection>> {
        unsafe { self.world.call(self.component_projection(expr,name,owner.ty(),Some(owner),iterator,&|index|self.constant_index(index,writes))).await }
    }
    async fn component_projection(
        &self,
        expr: &Expr,
        name: &str,
        root_ty: &Ty,
        owner: Option<&Place>,
        iterator: Option<(&str, &Expr)>,
        known_index: &impl Fn(&Expr) -> Result<Option<u32>>,
    ) -> Result<Option<ComponentProjection>> {
        let mut anchor = None;
        let walk = WriteProjectionWalk {
            source: expr,
            steps: Vec::new(),
            anchor: |base: &Expr, root: Option<&str>| {
                if let Some(selected) = owner.and_then(|owner| self.application_write_projection(base, owner)) {
                    anchor = Some((selected, true));
                    return true;
                }
                let Some(Binding::Data(view)) = root.and_then(|root| self.env.get(root)) else { return false; };
                if let Some(Place::Element { binding, words, .. }) = owner
                    && *binding == view.binding
                {
                    let (base, ty) = self.dataset_layout(view);
                    let components = ty.components.iter().map(|(_, offset)| {
                        words.iter().enumerate().filter_map(|(i, word)| (*word == base + offset).then_some(i)).collect()
                    }).collect();
                    anchor = Some(((ty.clone(), components), false));
                }
                true
            },
        };
        let (head, steps) = walk.path(owner.is_some());
        let (mut ty, mut components) = match head {
            WriteProjectionHead::Missing => return Ok(None),
            WriteProjectionHead::Name(root) => {
                let root = expr.source_view().text(root);
                if let Some((iterator, source)) = iterator && root == iterator {
                    let Some(selected) = owner.and_then(|owner| self.application_write_projection(source, owner))
                    else { return Ok(None); };
                    selected
                } else if root == name {
                    (root_ty.clone(), (0..root_ty.components.len()).map(|i| vec![i]).collect())
                } else {
                    let Some(Binding::Owned(source)) = self.env.get(root) else { return Ok(None); };
                    let Place::ApplicationElement { identity: source_id, words: source_words,
                        index_range: source_range, .. } = &source.place else { return Ok(None); };
                    let Some(owner) = owner else { return Ok(None); };
                    let Place::ApplicationElement { identity, words, index_range, .. } = owner.storage()
                    else { return Ok(None); };
                    if source_id != identity { return Ok(None); }
                    let overlaps = source_range.0 <= index_range.1 && index_range.0 <= source_range.1;
                    let components = source_words.iter().map(|word| {
                        if !overlaps { Vec::new() }
                        else if matches!(owner, Place::ApplicationElement { .. }) {
                            words.iter().enumerate().filter_map(|(i, target)| (target == word).then_some(i)).collect()
                        } else if words.contains(word) { (0..owner.ty().components.len()).collect() }
                        else { Vec::new() }
                    }).collect();
                    (source.place.ty().clone(), components)
                }
            }
            WriteProjectionHead::Anchor(index) => {
                let Some(((ty, mut components), application)) = anchor else { return Ok(None); };
                if application {
                    let index = expr.child(index.offset);
                    if let (Some(value), Some(Place::ApplicationElement { index_range, .. })) =
                        (known_index(&index)?, owner.map(Place::storage))
                        && (value < index_range.0 || value > index_range.1)
                    {
                        for selected in &mut components { selected.clear(); }
                    }
                }
                (ty, components)
            }
            WriteProjectionHead::Address(address) => {
                let Some(owner) = owner else { return Ok(None); };
                let source: Expr = expr.child(address.expression.offset);
                let explicit = expr.source_view().list(address.types);
                let location = (self.scope.source(), self.scope.module(), self.scope.imports());
                let explicit = unsafe { self.world.call(self.scope.bindings().arguments(
                    self.world, &explicit, location, source.span(),
                )).await }?;
                let [GenericArgument::Type(syntax)] = explicit.as_slice() else { return Ok(None); };
                let ty = unsafe { self.world.call(self.world.ty(
                    &syntax, self.scope.source(), source.span(), self.scope.module(), self.scope.imports(),
                )).await }?;
                // Actual Memory and loop producers resolve the address writes.
                let components = vec![(0..owner.ty().components.len()).collect(); ty.components.len()];
                (ty, components)
            }
        };
        for step in steps.into_iter().rev() {
            match step {
                WriteProjectionStep::Member(member) => {
                    let source: Expr = expr.child(member.expression.offset);
                    let field = expr.source_view().text(member.field);
                    let (selected, indices) = member_type(&ty, field, self.scope.source(), source.span())?;
                    components = loop_projection::field_rows(&components, &indices);
                    ty = selected;
                }
                WriteProjectionStep::Index(index) => {
                    let Some(element) = &ty.array else { return Ok(None); };
                    let index = expr.child(index.index.offset);
                    let constant = known_index(&index)?;
                    let width = element.components.len();
                    components = loop_projection::array_rows(&components, ty.values[0], width, constant);
                    ty = (**element).clone();
                }
            }
        }
        Ok(Some((ty, components)))
    }
    fn constant_index(&self, index: &Expr, writes: &[Write]) -> Result<Option<u32>> {
        Ok(match self.query_loop_index(index, writes, false)? {
            Some(bounds::Operand::Constant(_, value)) => Some(value as u32),
            _ => None,
        })
    }

    fn query_loop_index(&self, index: &Expr, writes: &[Write], preserve_value: bool) -> Result<Option<bounds::Operand>> {
        let mut query = LoopIndexQuery { builder: self, writes, binding: None };
        let host = LoopIndexHost {
            context: std::ptr::from_mut(&mut query).cast(),
            bind: LoopIndexQuery::bind,
            write: LoopIndexQuery::write,
        };
        let selected = unsafe { b_loop_index(projection_source(index), preserve_value.into(), host, writes.len() as u64) };
        let constant = |value| bounds::Operand::Constant(Scalar::U32, value);
        Ok(match (selected, query.binding) {
            (LoopIndexSelection::Constant(value), _) => Some(constant(Bits::from(value))),
            (LoopIndexSelection::Invalid(invalid), _) => {
                return finish_literal(self.scope.source(), index.span(),
                    index.source_view().text(invalid.token), invalid.literal)
                    .map(|(_, value)| Some(constant(value)));
            }
            (LoopIndexSelection::Operand, Some(Binding::Value(value))) => Some(bounds::Operand::of(value, 0)),
            (LoopIndexSelection::Bound, Some(Binding::Value(value))) => {
                value.constant.as_ref().map(|bits| constant(bits[0]))
            }
            (LoopIndexSelection::Bound, Some(Binding::Owned(owner))) => {
                owner.proof.known_value(owner.place.ty()).map(|bits| constant(bits[0]))
            }
            _ => None,
        })
    }

    fn written_application_data(&self, expr: &Expr) -> Option<(&application::Data,u32,&Ty)> {
        if let ExprKind::Name(name) = expr.kind() {
            match self.env.get(name) {
                Some(Binding::ApplicationData(data))=>return Some((data,0,&data.ty)),
                Some(Binding::DataReference(data))=>{let(offset,ty)=data.element_layout();return Some((&data.data,offset,ty));},
                _=>{},
            }
        }
        if let ExprKind::Member(base,field)=expr.kind() && let Some((data,offset,ty))=self.written_application_data(&base) {
            let(word,ty)=ty.field(field)?;return Some((data,offset+word,ty));
        }
        let projection = self.owned_projection(expr)?;
        let Binding::OwnedValue(owner) = self.env.get(&projection.root)? else {
            return None;
        };
        let mut owner = owner;
        for index in projection.path {
            match owner.payloads[index].as_deref()? {
                returns::Returned::Dataset(data) => return Some((data,0,&data.ty)),
                returns::Returned::OwnedValue(child) => owner = child,
                _ => return None,
            }
        }
        None
    }
    fn application_write_projection(
        &self,
        expr: &Expr,
        owner: &Place,
    ) -> Option<ComponentProjection> {
        let (data,offset,ty) = self.written_application_data(expr)?;
        let Place::ApplicationElement {
            identity, words, ..
        } = owner.storage()
        else {
            return None;
        };
        if *identity != data.root.identity() {
            return None;
        }
        let components = ty
            .components
            .iter()
            .map(|(_, at)| {
                if matches!(owner, Place::ApplicationElement { .. }) {
                    words
                        .iter()
                        .enumerate()
                        .filter_map(|(i, word)| (*word == offset+*at).then_some(i))
                        .collect()
                } else if words.contains(&(offset+*at)) {
                    (0..owner.ty().components.len()).collect()
                } else {
                    Vec::new()
                }
            })
            .collect();
        Some((ty.clone(), components))
    }
    async fn loop_write_projection<'a>(
        &'a self,
        expr: &Expr,
        known_index: &impl std::ops::AsyncFn(&Expr, bool) -> Result<(Option<bounds::Operand>, Option<bounds::Condition>)>,
    ) -> Result<Option<(DataProjection<'a>, &'a application::Data, Option<bounds::Condition>)>> {
        let mut anchor = None;
        let walk = WriteProjectionWalk {
            source: expr,
            steps: Vec::new(),
            anchor: |base: &Expr, _: Option<&str>| {
                anchor = self.written_application_data(base);
                anchor.is_some()
            },
        };
        let (head, steps) = walk.path(false);
        let (mut projection, input, mut when) = match head {
            WriteProjectionHead::Name(name) => {
                let name = expr.source_view().text(name);
                let Some(Binding::Owned(owner)) = self.env.get(name) else { return Ok(None); };
                let Place::ApplicationElement { identity, words, index_value, .. } = &owner.place
                else { return Ok(None); };
                let Some(data) = self.env.values().flat_map(Binding::application_resources)
                    .find(|data| data.root.identity() == *identity) else { return Ok(None); };
                let components = words.iter().map(|word| data.ty.components.iter().enumerate()
                    .filter_map(|(i, (_, offset))| (word == offset).then_some(i)).collect()).collect();
                (DataProjection {
                    data: Some(data), resource: view::resource_borrow(data), base: data.ty.clone(),
                    access: data.access, index: Some(*index_value), value: (owner.place.ty().clone(), components),
                }, data, None)
            }
            WriteProjectionHead::Anchor(index) => {
                let Some((data, offset, ty)) = anchor else { return Ok(None); };
                let components = loop_projection::layout_rows(&data.ty, ty, offset);
                let index = expr.child(index.offset);
                let (index, when) = known_index(&index, true).await?;
                (DataProjection {
                    data: Some(data), resource: view::resource_borrow(data), base: data.ty.clone(),
                    access: data.access, index, value: (ty.clone(), components),
                }, data, when)
            }
            WriteProjectionHead::Missing | WriteProjectionHead::Address(_) => return Ok(None),
        };
        for step in steps.into_iter().rev() {
            match step {
                WriteProjectionStep::Member(member) => {
                    let source: Expr = expr.child(member.expression.offset);
                    let field = expr.source_view().text(member.field);
                    let (ty, selected) = member_type(&projection.value.0, field, self.scope.source(), source.span())?;
                    projection.value = (ty, loop_projection::field_rows(&projection.value.1, &selected));
                }
                WriteProjectionStep::Index(step) => {
                    let index = expr.child(step.index.offset);
                    let (ty, components) = projection.value;
                    if let Some(element) = &ty.dataset {
                        let mut resource = view::Borrow::default();
                        for fields in view::resource_paths(&projection.base) {
                            let (offset, field) = super::owned_records::field_layout(&projection.base, &fields);
                            if loop_projection::layout_covers(&projection.base, field, offset, &components) {
                                resource.union(&view::Borrow::element(projection.resource.clone(), fields, projection.index));
                            }
                        }
                        let source: Expr = expr.child(step.expression.offset);
                        let element = unsafe { self.world.call(self.world.ty(
                            element, self.scope.source(), source.span(), self.scope.module(), self.scope.imports(),
                        )).await }?;
                        let components = (0..element.components.len()).map(|i| vec![i]).collect();
                        let (index, selection) = known_index(&index, true).await?;
                        when = when.map(|when| when.scope_element_indices(1));
                        if let Some(selection) = selection {
                            when = Some(match when {
                                Some(previous) => previous.logical(selection, false),
                                None => selection,
                            });
                        }
                        projection.data = None;
                        projection.resource = resource;
                        projection.base = element.clone();
                        projection.index = index;
                        projection.value = (element, components);
                    } else {
                        let Some(element) = &ty.array else { return Ok(None); };
                        let constant = match known_index(&index, false).await?.0 {
                            Some(bounds::Operand::Constant(Scalar::U32, value)) => Some(value as u32),
                            _ => None,
                        };
                        let width = element.components.len();
                        let selected = loop_projection::array_rows(&components, ty.values[0], width, constant);
                        projection.value = ((**element).clone(), selected);
                    }
                }
            }
        }
        Ok(Some((projection, input, when)))
    }
    async fn normalize_writes(&mut self,writes:Vec<Write>)->Result<Vec<Write>>{
        let mut normalized=Vec::new();
        for write in writes {
            let write=match write {
                Write::Position{place,call:None,contents:false,when,..}if place_root(&place).is_address()=>{
                    let scope=Scope::current(self,place.source_view());
                    let mut borrow=match unsafe { self.world.call(scope.input_snapshot(&place,scope.bindings.len(),Access::Write,None,None)).await }? {
                        Some((_,_,borrow))=>borrow,
                        None=>view::Borrow::source(view::Source::Unresolved),
                    };
                    if let Some(when)=when.as_ref() {borrow=borrow.restricted(&when.assume(&self.path,true));}
                    Write::memory(place,borrow)
                },
                Write::Generator(mut factory) => {
                    if let Some(FactoryInstance { instance, owns }) = factory.resolved.take()
                        && unsafe { can_close_factory_effect(instance.definition.function.signature_node()) } != 0
                    {
                        unsafe { self.world.call(self.native_declaration(&instance)).await }?;
                        if !owns && self.functions.writes_only_references(&instance.name) { continue; }
                    }
                    Write::Generator(factory)
                },
                // Domain effects stay possible writes; its execution interface is not an ordinary call contract.
                Write::External{call,instance:Some(instance),arguments,syntax}
                    if instance.definition.execution!=crate::frontend::Requirement::Domain
                        || instance.definition.function.target()==Target::Cpu&&!unsafe { self.world.call(super::kernel_interface(self.world,&instance)).await }?=>{
                    unsafe { self.world.call(self.native_declaration(&instance)).await }?;
                    if self.functions.read_only(&instance.name) {
                        normalized.retain(|write|!matches!(write,Write::Position{call:Some(origin),..} if origin.same_node(&call)));
                    }
                    let local=normalized.iter().filter_map(|write|match write {
                        Write::Position{call:Some(origin),place,local_value:true,..}if origin.same_node(&call)=>Some(place.clone()),
                        _=>None,
                    }).collect::<Vec<_>>();
                    // Direct lexical storage stays a syntax position; other memory uses the closed contract.
                    let mut owned=Vec::new();
                    for(parameter,arg)in instance.parameters(self.world).zip(&syntax){
                        let parameter=unsafe { self.world.call(parameter).await }?;
                        // Texture descriptors are borrowed resources, not ordinary owning values.
                        if !parameter.ty.is_texture_resource() && unsafe { self.world.call(cooperative::parameter_type(self.world,&parameter,(&instance.definition.source,&instance.definition.module,&instance.definition.imports,instance.definition.function.kind()),self.program.target)).await }?.owns_resources(){owned.push(arg);}
                    }
                    normalized.retain(|write|!matches!(write,Write::Position{call:Some(origin),place,..}
                        if origin.same_node(&call)&&!owned.iter().chain(local.iter()).any(|arg|arg.same_node(place))));
                    match self.native_call_memory(&instance.name, &arguments, false, |parameter| {
                        syntax.get(parameter).is_some_and(|arg| local.iter().any(|place| place.same_node(&arg)))
                    }) {
                        Some(memory)=>{
                            normalized.extend(memory.into_iter().filter_map(|(borrow,_,_)|{
                                let borrow=borrow.restricted(&self.path);
                                borrow.active().then_some(Write::memory(call.clone(),borrow))
                            }));
                            continue;
                        },
                        None=>Write::memory(call,view::Borrow::source(view::Source::Unresolved)),
                    }
                },
                write=>write,
            };
            normalized.push(write);
        }
        Ok(normalized)
    }
    pub(super) async fn loop_writes(
        &mut self,
        condition: Option<&Expr>,
        body: &Block,
        borrowed_data: Option<ValueIdentity>,
        cursor: Option<&str>,
        initial: bool,
    ) -> Result<LoopWrites> {
        let mut writes = Vec::new();
        unsafe { self.world.call(statement_writes(self, body, &mut async |place: Write| {writes.push(place);Ok(())})).await }?;
        if let Some(condition)=condition {
            unsafe { self.world.call(expression_writes(self, condition, &mut async |place: Write| {writes.push(place);Ok(())})).await }?;
        }
        let writes=unsafe { self.world.call(self.normalize_writes(writes)).await }?;
        let mut effect=unsafe { self.world.call(self.project_loop_writes(&writes)).await }?;
        let body_bounds=if !initial && let Some(condition)=condition {
            unsafe { self.world.call(self.prepare_loop_scalar_headers(condition,body,&writes,&effect)).await }?
        }else{Vec::new()};
        let writes=if !effect.external && self.env.values().any(|binding|matches!(binding,Binding::Owned(owner) if *owner.place.ty()==Ty::scalar(Scalar::Bool) || condition.is_some() && *owner.place.ty()==Ty::scalar(Scalar::U32))) {
            let mut selected=Vec::new();
            {
                let mut scope=Scope::current(self,body.source_view());scope.writes=Some(&effect);
                unsafe { self.world.call(scope.writes_statements(body,body,&mut async |write: Write|{selected.push(write);Ok(())},None)).await }?;
                if let Some(condition)=condition {unsafe { self.world.call(scope.writes_expression(condition,&mut async |write: Write|{selected.push(write);Ok(())},None,Access::Value,None)).await }?;}
            }
            let writes=unsafe { self.world.call(self.normalize_writes(selected)).await }?;
            effect=unsafe { self.world.call(self.project_loop_writes(&writes)).await }?;
            writes
        }else{writes};
        effect.body_bounds=body_bounds;
        if !initial {
            unsafe { self.world.call(self.invalidate_writes(&writes,borrowed_data,&effect,condition,cursor)).await }?;
        }
        Ok(effect)
    }
}

// B selects source types. The World supplies the selected typed values.
unsafe extern "C" {
    #[link_name = "bootstrap.source_call::effect_binding"]
    fn effect_binding(table: EffectBindingTable, name: Bytes) -> usize;
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum EffectActuals { Implicit, OneType, Explicit }

#[repr(u32)]
enum EffectResolution { Missing, Unique, Ambiguous }

#[repr(C)]
#[derive(Clone, Copy)]
struct EffectDeclarationHost {
    declared_type: unsafe extern "C" fn(*const std::ffi::c_void, Bytes) -> u32,
    function: unsafe extern "C" fn(*mut std::ffi::c_void, Bytes, *mut SignatureNode) -> EffectResolution,
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_call::advance_effect_call"]
    fn advance_effect_call(state: &mut EffectValueSource, actuals: EffectActuals, name: Bytes,
        bindings: crate::generics::BindingView<'_>, context: *mut std::ffi::c_void, host: EffectDeclarationHost);
}

struct DeclarationQuery<'a> {
    world: &'a World,
    lexical: &'a LexicalScope,
    function: crate::frontend::NameResolution,
}

impl<'a> DeclarationQuery<'a> {
    const HOST: EffectDeclarationHost = EffectDeclarationHost {
        declared_type: Self::declared_type,
        function: Self::function,
    };

    fn new(world: &'a World, lexical: &'a LexicalScope) -> Self {
        Self { world, lexical, function: crate::frontend::NameResolution::Missing }
    }

    unsafe fn take_function(&mut self) -> String {
        let selected = std::mem::replace(&mut self.function, crate::frontend::NameResolution::Missing);
        unsafe { selected.unique().unwrap_unchecked() }
    }

    unsafe extern "C" fn declared_type(context: *const std::ffi::c_void, name: Bytes) -> u32 {
        let query = unsafe { &*context.cast::<Self>() };
        u32::from(!query.world.resolve(unsafe { name.text() }, query.lexical.module(), query.lexical.imports(), false).is_missing())
    }

    unsafe extern "C" fn function(context: *mut std::ffi::c_void, name: Bytes,
        declaration: *mut SignatureNode) -> EffectResolution {
        let query = unsafe { &mut *context.cast::<Self>() };
        query.function = query.world.resolve(unsafe { name.text() }, query.lexical.module(), query.lexical.imports(), true);
        match &query.function {
            crate::frontend::NameResolution::Unique(key) => {
                if !declaration.is_null() {
                    unsafe { declaration.write(query.world.functions[key].function.signature_node()); }
                }
                EffectResolution::Unique
            }
            crate::frontend::NameResolution::Ambiguous => EffectResolution::Ambiguous,
            crate::frontend::NameResolution::Missing => EffectResolution::Missing,
        }
    }
}

#[repr(u32)]
#[allow(dead_code)]
enum EffectNameSource { GenericValue, Current, SourceParameter, BoundParameter, Constant, Missing }

#[repr(C)]
struct EffectTypedName {
    kind: EffectNameSource,
    index: usize,
    value: *const std::ffi::c_void,
}

#[repr(C, u32)]
enum EffectParameterTable {
    Function(SignatureNode),
    Bound { records: *const Param, count: usize },
}

#[repr(C)]
struct EffectParameterBorrow {
    name: Bytes,
    parameter: *const Param,
}

unsafe extern "C" fn effect_bound_parameter(parameters: *const Param, index: usize) -> EffectParameterBorrow {
    let parameter = unsafe { &*parameters.add(index) };
    EffectParameterBorrow { name: Bytes::new(&parameter.name), parameter }
}

#[repr(C)]
struct EffectSourceHost {
    current: unsafe extern "C" fn(*const std::ffi::c_void, Bytes) -> *const std::ffi::c_void,
    parameters: unsafe extern "C" fn(*const std::ffi::c_void) -> EffectParameterTable,
    bound_parameter: unsafe extern "C" fn(*const Param, usize) -> EffectParameterBorrow,
    constant: unsafe extern "C" fn(*const std::ffi::c_void, Bytes, *mut SignatureNode) -> *const std::ffi::c_void,
}

impl Scope<'_, '_> {
    const NAME_HOST: EffectSourceHost = EffectSourceHost {
        current: Self::current_name, parameters: Self::parameters,
        bound_parameter: effect_bound_parameter, constant: Self::constant,
    };

    unsafe extern "C" fn current_name(context: *const std::ffi::c_void, name: Bytes) -> *const std::ffi::c_void {
        let scope = unsafe { &*context.cast::<Self>() };
        scope.builder.and_then(|builder| builder.env.get(unsafe { name.text() }))
            .map_or(std::ptr::null(), |value| std::ptr::from_ref(value).cast())
    }

    unsafe extern "C" fn parameters(context: *const std::ffi::c_void) -> EffectParameterTable {
        let scope = unsafe { &*context.cast::<Self>() };
        match scope.lexical {
            LexicalScope::Function(instance) => EffectParameterTable::Function(instance.definition.function.signature_node()),
            LexicalScope::Parallel { parameters, .. } | LexicalScope::Values { parameters, .. } => {
                EffectParameterTable::Bound { records: parameters.as_ptr(), count: parameters.len() }
            }
        }
    }

    unsafe extern "C" fn constant(context: *const std::ffi::c_void, name: Bytes, signature: *mut SignatureNode) -> *const std::ffi::c_void {
        let scope = unsafe { &*context.cast::<Self>() };
        scope.world.resolve(unsafe { name.text() }, scope.lexical.module(), scope.lexical.imports(), true).unique()
            .map_or(std::ptr::null(), |key| {
                let definition = scope.world.functions[&key].as_ref();
                unsafe { signature.write(definition.function.signature_node()) };
                std::ptr::from_ref(definition).cast()
            })
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum EffectValueNeed {
    Missing, Name, Number, U32, Bool, Call, Declaration, Local, Alias, Dataset, View,
    Address, Callback, Parameter, TryValue, Construct, FunctionResult, Layout, Own, Resize,
}

#[allow(dead_code)]
#[repr(u32)]
enum EffectProjectionNeed { Missing, Field, U32, Element, Invoke, Value, Payload }

#[repr(u32)]
enum EffectProjectionBase { Value, Tile, Texture, CountedTexture }

#[repr(C)]
struct EffectProjection {
    need: EffectProjectionNeed,
    span: crate::syntax::wire::Span,
    member: Bytes,
}

#[repr(C)]
struct EffectTypeScope<'a> {
    locals: EffectBindingTable,
    generics: crate::generics::BindingView<'a>,
    context: *const std::ffi::c_void,
}

#[repr(C, u32)]
enum EffectTypeRoot {
    Expression(SignatureNode),
    Name { name: Bytes, span: crate::syntax::wire::Span, constants: u32 },
    Local { read: EffectLocalRead, span: crate::syntax::wire::Span },
}

#[repr(C)]
struct EffectValueSource {
    need: EffectValueNeed,
    call: EffectCallKind,
    span: crate::syntax::wire::Span,
    text: Text,
    types: Optional<Slice>,
    arguments: Slice,
    declaration: TypeRef,
    named: EffectTypedName,
    alias: *const TypeName,
    limit: usize,
    lexical: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum EffectElementNeed { Missing, Dataset, View, Array, Scalar }

unsafe extern "C" {
    #[link_name = "bootstrap.source_call::effect_value_source"]
    fn effect_value_source(source: &EffectTypeRoot, scope: &EffectTypeScope<'_>, host: EffectSourceHost,
        projections: &mut crate::compiled_facts::conditions::TraversalStack) -> EffectValueSource;
    #[link_name = "bootstrap.source_call::effect_next_projection"]
    fn effect_next_projection(projections: &mut crate::compiled_facts::conditions::TraversalStack,
        base: EffectProjectionBase) -> Optional<EffectProjection>;
    #[link_name = "bootstrap.source_call::effect_element"]
    fn effect_element(dataset: u32, view: u32, array: u32, component: u32) -> EffectElementNeed;
}

#[derive(Clone, Copy)]
#[repr(C)]
struct StatementBinding {
    kind: u32,
    name: Text,
    label: Text,
    annotation: Optional<TypeRef>,
    value: ExprRef,
    after: Slice,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct EffectBindingTable {
    storage: StorageView,
    rows: *const StatementBinding,
    count: usize,
}

#[allow(dead_code)]
#[repr(u32)]
enum EffectLocalNeed { Declaration, Initializer, Range, Element, NamedElement, Payload }

#[repr(C)]
struct EffectLocalRead { need: EffectLocalNeed, offset: u64, label: Bytes }

#[repr(C)]
struct EffectLocalSlot { index: usize, direct: u32, name: Bytes, read: EffectLocalRead }

unsafe extern "C" {
    #[link_name = "bootstrap.source_call::effect_local_write"]
    fn effect_local_write(table: EffectBindingTable, place: ProjectionSource,
        bindings: crate::generics::BindingView<'_>) -> Optional<EffectLocalSlot>;
    #[link_name = "bootstrap.source_writes::parallel_effect_binding"]
    fn parallel_effect_binding(rows: &mut LoopStorage<StatementBinding>, domain: SignatureNode, name: Text);
    #[link_name = "bootstrap.source_writes::copy_effect_bindings"]
    fn copy_effect_bindings(table: EffectBindingTable) -> LoopStorage<StatementBinding>;
}

// A tile binding supplies an element type, never a movable storage value.
enum ExpressionType {
    Value(Ty),
    Tile(Ty),
    Texture(Option<u32>),
}
impl ExpressionType {
    fn value(self) -> Option<Ty> {
        match self {
            Self::Value(ty) => Some(ty),
            Self::Tile(_) | Self::Texture(_) => None,
        }
    }
}

struct Scope<'b, 'w> {
    world: &'b World,
    lexical: &'b LexicalScope,
    builder: Option<&'b Builder<'w>>,
    binding_uses: Option<&'b std::cell::RefCell<BindingUses>>,
    pub bindings: LoopStorage<StatementBinding>,
    source: crate::syntax::SourceView<'b>,
    writes: Option<&'b LoopWrites>,
}

impl<'b, 'w> Scope<'b, 'w> {
    fn fork_bindings(&self, limit: usize) -> Self {
        Self {
            world: self.world, lexical: self.lexical, builder: self.builder, binding_uses: self.binding_uses,
            bindings: unsafe { copy_effect_bindings(self.binding_table(limit)) }, source: self.source, writes: self.writes,
        }
    }

    fn binding_table(&self, limit: usize) -> EffectBindingTable {
        EffectBindingTable {
            storage: self.source.storage(),
            rows: self.bindings.as_ptr(),
            count: limit,
        }
    }

    fn has_binding(&self, name: &str, limit: usize) -> bool {
        unsafe { effect_binding(self.binding_table(limit), Bytes::new(name)) != limit }
    }

    fn declared(world: &'b World, lexical: &'b LexicalScope, uses: &'b std::cell::RefCell<BindingUses>, code: &'b Block) -> Self {
        Self { world, lexical, builder: None, binding_uses: Some(uses), bindings: LoopStorage::default(), source: code.source_view(), writes: None }
    }
    fn current(builder: &'b Builder<'w>, source: crate::syntax::SourceView<'b>) -> Self {
        Self { world: builder.world, lexical: &builder.scope, builder: Some(builder), binding_uses: None,
            bindings: LoopStorage::default(), source, writes: None }
    }
    async fn element(&self, ty: ExpressionType, span: Span) -> Result<Option<Ty>> {
        let ty = match ty {
            ExpressionType::Value(ty) => ty,
            ExpressionType::Tile(element) => return Ok(Some(element)),
            ExpressionType::Texture(_) => return Ok(None),
        };
        let need = unsafe { effect_element(u32::from(ty.dataset.is_some()), u32::from(ty.view.is_some()),
            u32::from(ty.array.is_some()), u32::from(!ty.components.is_empty())) };
        match need {
            EffectElementNeed::Dataset => {
                let reference = unsafe { ty.dataset.unwrap_unchecked() };
                unsafe { self.world.call(self.world.ty(&reference, self.lexical.source(), span,
                    self.lexical.module(), self.lexical.imports())).await }.map(Some)
            }
            EffectElementNeed::View => {
                let mut element = unsafe { ty.view.unwrap_unchecked() };
                element.complete_value_layout();
                Ok(Some(*element))
            }
            EffectElementNeed::Array => Ok(Some(*unsafe { ty.array.unwrap_unchecked() })),
            EffectElementNeed::Scalar => Ok(Some(Ty::scalar(unsafe { ty.components.get_unchecked(0) }.0))),
            EffectElementNeed::Missing => Ok(None),
        }
    }

    async fn name(&self, name: &str, span: Span, limit: usize, constants: bool) -> Result<Option<ExpressionType>> {
        self.read_type(EffectTypeRoot::Name {
            name: Bytes::new(name),
            span: crate::syntax::wire::Span { start: span.start as u64, end: span.end as u64 },
            constants: u32::from(constants),
        }, self.source, limit).await
    }

    async fn read_name(&self, source: EffectTypedName, span: Span) -> Result<Option<ExpressionType>> {
        let context = (self.lexical.source(), self.lexical.module(), self.lexical.imports());
        match source.kind {
            EffectNameSource::GenericValue => Ok(Some(ExpressionType::Value(Ty::scalar(Scalar::U32)))),
            EffectNameSource::Current => {
                let binding = unsafe { &*source.value.cast::<Binding>() };
                let builder = unsafe { self.builder.unwrap_unchecked() };
                let ty = match binding {
                    Binding::Value(value) => Some(value.ty.clone()),
                    Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => Some(owner.place.ty().clone()),
                    Binding::OwnedValue(owner) => owner.place.as_ref().map(|place| place.ty().clone()),
                    Binding::ApplicationData(data) => Some(Ty::owned_dataset(data.ty.syntax(), data.count)),
                    Binding::DataReference(data) => Some(Ty::owned_dataset(data.element_layout().1.syntax(), data.count)),
                    Binding::Data(view) => Some(Ty::owned_dataset(builder.dataset_layout(view).1.syntax(), builder.program.buffers[view.binding].count)),
                    Binding::Tile(view) => return Ok(Some(ExpressionType::Tile(view.ty.clone()))),
                    Binding::Texture(resource) => return Ok(Some(ExpressionType::Texture(resource.shape(builder.program)))),
                    Binding::AtomicBorrow(_) | Binding::Acceleration(_) => None,
                };
                Ok(ty.map(ExpressionType::Value))
            }
            EffectNameSource::SourceParameter | EffectNameSource::BoundParameter => {
                let param = if matches!(source.kind, EffectNameSource::SourceParameter) {
                    let instance = unsafe { self.lexical.function().unwrap_unchecked() };
                    ScopeParameter::Declaration(instance, instance.definition.function.source_view().node(source.index as u64))
                } else {
                    ScopeParameter::Bound(unsafe { &*source.value.cast::<Param>() })
                };
                let bound = unsafe { self.world.call(param.bound(self.world)).await }?;
                let texture = bound.ty.texture_type();
                match function_inputs::parameter_form_with_texture(&bound, texture.is_some()) {
                    function_inputs::Parameter::Acceleration => Ok(None),
                    function_inputs::Parameter::Texture => {
                        let texture = unsafe { texture.unwrap_unchecked() };
                        unsafe { self.world.call(texture::shape(self.world, texture, context, param.span())).await }
                            .map(|count| Some(ExpressionType::Texture(count)))
                    }
                    function_inputs::Parameter::Tile => {
                        let mut ty = bound.ty;
                        ty.tile = false;
                        let (source, module, imports) = context;
                        unsafe { self.world.call(self.world.ty(&ty, source, param.span(), module, imports)).await }
                            .map(|element| Some(ExpressionType::Tile(element)))
                    }
                    function_inputs::Parameter::Dataset | function_inputs::Parameter::Ordinary => {
                        unsafe { self.world.call(self.world.declared_value(&bound.ty, context, param.span())).await }
                            .map(|ty| Some(ExpressionType::Value(ty)))
                    }
                }
            }
            EffectNameSource::Constant => {
                let definition = unsafe { &*source.value.cast::<crate::frontend::Definition>() };
                let context = (&definition.source, definition.module.as_str(), &definition.imports);
                let span = definition.function.span();
                let bindings = Arc::new(crate::generics::Bindings::default());
                let ty = unsafe { self.world.call(bindings.type_name(self.world, &definition.function.result(), context, span)).await }?;
                unsafe { self.world.call(self.world.declared_value(&ty, context, span)).await }
                    .map(|ty| Some(ExpressionType::Value(ty)))
            }
            EffectNameSource::Missing => Ok(None),
        }
    }
    async fn local_value_write(&self,place:&Expr)->Result<Option<bool>> {
        let table = self.binding_table(self.bindings.len());
        let selected = unsafe { effect_local_write(table, projection_source(place), self.lexical.bindings().view()) };
        if selected.present == 0 { return Ok(None); }
        let slot = selected.value;
        let name = unsafe { slot.name.text() };
        let span = place.span();
        let root = EffectTypeRoot::Local {
            read: slot.read,
            span: crate::syntax::wire::Span { start: span.start as u64, end: span.end as u64 },
        };
        let ty = unsafe { self.world.call(self.read_type(root, self.source, slot.index)).await }?
            .and_then(ExpressionType::value);
        let Some(ty) = ty else { return Ok(Some(false)); };
        Ok(Some(slot.direct != 0 && !ty.owns_resources()
            && unsafe { self.world.call(self.builder.unwrap().component_projection(place, name, &ty, None, None, &|_| Ok(None))).await }?.is_some()))
    }
    async fn named(&self, name: &str, span: Span) -> Result<Option<Ty>> {
        self.name(name, span, self.bindings.len(), false).await
            .map(|ty| ty.and_then(ExpressionType::value))
    }
    async fn returned(&self, ty: Ty, span: Span) -> Result<Option<Ty>> {
        let Some(function) = ty.function else { return Ok(None); };
        if matches!(Builtin::recognize(&function.result.name).kind, Kind::Void | Kind::Never) { return Ok(None); }
        unsafe { self.world.call(self.world.declared_value(&function.result,(self.lexical.source(),self.lexical.module(),self.lexical.imports()),span)).await }.map(Some)
    }
    async fn ty(&self, expr: &Expr, limit: usize) -> Result<Option<ExpressionType>> {
        self.read_type(EffectTypeRoot::Expression(expr.signature_node()), expr.source_view(), limit).await
    }

    async fn read_type(&self, root: EffectTypeRoot, view: crate::syntax::SourceView<'_>, limit: usize) -> Result<Option<ExpressionType>> {
        let mut projections = crate::compiled_facts::conditions::TraversalStack::default();
        let scope = EffectTypeScope {
            locals: self.binding_table(limit), generics: self.lexical.bindings().view(),
            context: std::ptr::from_ref(self).cast(),
        };
        let mut source = unsafe { effect_value_source(&root, &scope, Self::NAME_HOST, &mut projections) };
        let span = Span { start: source.span.start as usize, end: source.span.end as usize };
        let view = if source.lexical != 0 { self.source } else { view };
        let name = view.text(source.text);
        let context = (self.lexical.source(), self.lexical.module(), self.lexical.imports());
        let bindings = self.lexical.bindings();
        let explicit = if source.types.present != 0 {
            let syntax = view.list(source.types.value);
            Some(unsafe { self.world.call(bindings.arguments(self.world, &syntax, context, span)).await }?)
        } else {
            None
        };
        let (actuals, parameter) = match explicit.as_deref() {
            None => (EffectActuals::Implicit, None),
            Some([GenericArgument::Type(ty)]) => (EffectActuals::OneType, Some(ty)),
            Some(_) => (EffectActuals::Explicit, None),
        };
        let mut query = DeclarationQuery::new(self.world, self.lexical);
        let mut ty = loop {
            let value: Result<Option<Ty>> = match source.need {
                EffectValueNeed::Name => break self.read_name(source.named, span).await?,
                EffectValueNeed::Number => break Some(ExpressionType::Value(number(self.lexical.source(), span, name)?.0)),
                EffectValueNeed::U32 => break Some(ExpressionType::Value(Ty::scalar(Scalar::U32))),
                EffectValueNeed::Bool => break Some(ExpressionType::Value(Ty::scalar(Scalar::Bool))),
                EffectValueNeed::Declaration => {
                    let syntax = view.node(source.declaration.offset);
                    let ty = unsafe { self.world.call(bindings.type_name(self.world, &syntax, context, span)).await }?;
                    unsafe { self.world.call(self.world.declared_value(&ty, context, span)).await }.map(Some)
                }
                EffectValueNeed::Missing => break None,
                EffectValueNeed::Call => {
                    unsafe { advance_effect_call(&mut source, actuals, Bytes::new(name), bindings.view(),
                        (&raw mut query).cast(), DeclarationQuery::HOST) };
                    continue;
                }
                EffectValueNeed::Local => {
                    if let Some(ty) = unsafe { self.world.call(self.name(name, span, source.limit, false)).await }? {
                        match ty.value() {
                            Some(ty) => unsafe { self.world.call(self.returned(ty, span)).await },
                            None => Ok(None),
                        }
                    } else {
                        unsafe { advance_effect_call(&mut source, actuals, Bytes::new(name), bindings.view(),
                            (&raw mut query).cast(), DeclarationQuery::HOST) };
                        continue;
                    }
                }
                EffectValueNeed::Alias => {
                    let ty = match crate::generics::TypeCall::from_bound(unsafe { &*source.alias }) {
                        crate::generics::TypeCall::Builtin(name) => Cow::Owned(TypeName::named(name)),
                        crate::generics::TypeCall::Construct(ty) => Cow::Borrowed(ty),
                    };
                    unsafe { self.world.call(self.world.declared_value(&ty, context, span)).await }.map(Some)
                }
                EffectValueNeed::Dataset => {
                    let types = unsafe { explicit.as_deref().unwrap_unchecked() };
                    unsafe { self.world.call(Builder::dataset_constructor_type(self.world, self.lexical, types, source.arguments.count as usize, span)).await }
                        .map(|(ty, count)| Some(Ty::owned_dataset(ty.syntax(), count)))
                }
                EffectValueNeed::View => {
                    let mut syntax = unsafe { parameter.unwrap_unchecked() }.clone();
                    syntax.view = true;
                    unsafe { self.world.call(self.world.declared_value(&syntax, context, span)).await }.map(Some)
                }
                EffectValueNeed::Parameter => {
                    let syntax = unsafe { parameter.unwrap_unchecked() };
                    unsafe { self.world.call(self.world.declared_value(syntax, context, span)).await }.map(Some)
                }
                EffectValueNeed::Address => Ok(Ty::builtin("address")),
                EffectValueNeed::Callback => {
                    let args: Expressions = view.list(source.arguments);
                    unsafe { self.world.call(callback::signature(self.world, self.lexical, &args, span)).await }
                        .map(|(_, ty)| Some(ty))
                }
                EffectValueNeed::TryValue => {
                    let args: Expressions = view.list(source.arguments);
                    let value = &args.at(0);
                    Ok(unsafe { self.world.call(self.value_type(value, source.limit)).await }?
                        .and_then(|ty| ty.variants.first().map(|variant| *variant.ty.clone())))
                }
                EffectValueNeed::Construct => {
                    let mut syntax = TypeName::named(name);
                    syntax.arguments = explicit.unwrap_or_default();
                    unsafe { self.world.call(self.world.declared_value(&syntax, context, span)).await }.map(Some)
                }
                EffectValueNeed::FunctionResult => {
                    let args: Expressions = view.list(source.arguments);
                    let key = unsafe { query.take_function() };
                    let instance = unsafe { self.world.call(self.source_instance(&key, &args, explicit.as_deref(), span, source.limit)).await }?;
                    let definition = &instance.definition;
                    let context = (&definition.source, definition.module.as_str(), &definition.imports);
                    let result = unsafe { self.world.call(instance.bindings.type_name(self.world, &definition.function.result(), context, span)).await }?;
                    if Builtin::recognize(&result.name).kind == Kind::Void || result.is_never() { return Ok(None); }
                    unsafe { self.world.call(self.world.declared_value(&result, context, span)).await }.map(Some)
                }
                EffectValueNeed::Layout => Ok(Some(Ty::scalar(Scalar::U64))),
                EffectValueNeed::Own => {
                    let args: Expressions = view.list(source.arguments);
                    let value = &args.at(0);
                    let function = &args.at(1);
                    let function = Builder::user_owned_function(self.lexical.source(), function)?;
                    match unsafe { self.world.call(self.value_type(value, source.limit)).await }? {
                        Some(ty) => unsafe { self.world.call(Builder::user_owned_type(self.world, self.lexical, &ty, function, span)).await }.map(Some),
                        None => Ok(None),
                    }
                }
                EffectValueNeed::Resize => {
                    let args: Expressions = view.list(source.arguments);
                    let data = &args.at(0);
                    Ok(unsafe { self.world.call(self.value_type(data, source.limit)).await }?
                        .and_then(|ty| ty.dataset.map(|element| Ty::owned_dataset(*element, None))))
                }
            };
            break value?.map(ExpressionType::Value);
        };
        while let Some(base) = ty {
            let shape = match &base {
                ExpressionType::Value(_) => EffectProjectionBase::Value,
                ExpressionType::Tile(_) => EffectProjectionBase::Tile,
                ExpressionType::Texture(None) => EffectProjectionBase::Texture,
                ExpressionType::Texture(Some(_)) => EffectProjectionBase::CountedTexture,
            };
            let selected = unsafe { effect_next_projection(&mut projections, shape) };
            if selected.present == 0 { return Ok(Some(base)); }
            let projection = selected.value;
            let span = Span { start: projection.span.start as usize, end: projection.span.end as usize };
            ty = match projection.need {
                EffectProjectionNeed::Missing => None,
                EffectProjectionNeed::Field => unsafe { base.value().unwrap_unchecked() }
                    .field(unsafe { projection.member.text() }).map(|(_, field)| field.clone()),
                EffectProjectionNeed::U32 => Some(Ty::scalar(Scalar::U32)),
                EffectProjectionNeed::Value => base.value(),
                EffectProjectionNeed::Payload => unsafe { base.value().unwrap_unchecked() }
                    .declared_variant_payload(unsafe { projection.member.text() }).cloned(),
                EffectProjectionNeed::Element => unsafe { self.world.call(self.element(base, span)).await }?,
                EffectProjectionNeed::Invoke => unsafe {
                    self.world.call(self.returned(base.value().unwrap_unchecked(), span)).await
                }?,
            }.map(ExpressionType::Value);
        }
        Ok(None)
    }
    async fn source_instance(&self, key: &str, args: &Expressions,
        explicit: Option<&[GenericArgument]>, span: Span, limit: usize) -> Result<generics::Instance> {
        let world = self.world;
        let read = |index| {
            let actual = async move {
                let arg = args.at(index);
                let (ty, count) = match unsafe { world.call(self.ty(&arg, limit)).await }? {
                    Some(ExpressionType::Value(ty)) => {
                        let count = ty.dataset.as_ref().and(ty.values.first().copied());
                        (Some(ty), count)
                    }
                    Some(ExpressionType::Tile(element)) => (Some(element), None),
                    Some(ExpressionType::Texture(count)) => (None, count),
                    None => (None, None),
                };
                Ok(generics::Actual { ty: ty.map(std::borrow::Cow::Owned), count })
            };
            unsafe { world.call(actual) }
        };
        let context = (self.lexical.source(), self.lexical.module(), self.lexical.imports());
        generics::specialize_source(world, key, args.len(), &read, explicit, context, span).await
    }
    async fn value_type(&self, expr: &Expr, limit: usize) -> Result<Option<Ty>> {
        self.ty(expr, limit).await.map(|ty| ty.and_then(ExpressionType::value))
    }
    async fn expression(&self, expr: &Expr) -> Result<Option<Ty>> {
        self.value_type(expr, self.bindings.len()).await
    }
}

// B owns write traversal and routes. The World materializes writes through the original sink.
#[derive(Clone, Copy)]
#[repr(u32)]
enum WritePath { Direct, WhenTrue, WhenFalse, Unknown, TrueMoves, FalseMoves, Range, Elements, Loop }

#[allow(dead_code)]
#[repr(u32)]
enum ExpressionAction { Finish, Visit, Name, Comparison, Call, Resource, Move }

#[derive(Default)]
#[repr(C)]
struct ExpressionCursor {
    phase: u32,
    argument: u64,
    capture: u32,
    control: WriteCondition,
    right: WriteCondition,
}

#[repr(C)]
struct ExpressionStep {
    action: ExpressionAction,
    child: ExprRef,
    access: Access,
    path: WritePath,
    condition: WriteCondition,
}

#[allow(dead_code)]
#[repr(u32)]
enum StatementAction { Finish, Expression, Block, MemoryQuery, Memory, Position, WhileBounds, Drain, Range }

#[derive(Default)]
#[repr(C)]
struct StatementCursor {
    index: u64,
    arm: u64,
    phase: u32,
    feedback: u32,
    condition: WriteCondition,
    range: WriteCondition,
}

#[repr(C)]
struct StatementStep {
    action: StatementAction,
    path: WritePath,
    access: Access,
    value: ExprRef,
    body: Slice,
    name: Text,
    local: u32,
    comparison: WriteComparison,
}

#[allow(dead_code)]
#[repr(u32)]
enum CallAction {
    Finish, Local, Target, BadSignature, Instance,
    ReadOnly, Contents, Position, External, Visit, LengthProblem,
    Factory, FactoryEffects, Generator, ReadPlace,
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct IndirectSignature {
    function: *const std::ffi::c_void,
    parameters: u64,
    typed: u32,
    writes_memory: u32,
}

struct IndirectCallee {
    function: Option<Box<crate::ir::CFunctionType>>,
    writes_memory: u32,
}

impl IndirectCallee {
    fn new(ty: Ty) -> Self {
        let function = ty.function;
        let writes_memory = u32::from(function.as_ref().is_some_and(|function| {
            outputs::external_memory(function.contracts.iter()).is_some_and(|access| access.writes())
        }));
        Self { function, writes_memory }
    }

    fn signature(&self) -> IndirectSignature {
        self.function.as_deref().map_or(
            IndirectSignature { typed: 1, ..IndirectSignature::default() },
            |function| IndirectSignature {
                function: std::ptr::from_ref(function).cast(),
                parameters: function.parameters.len() as u64,
                typed: 1,
                writes_memory: self.writes_memory,
            },
        )
    }
}

#[repr(C)]
struct EffectCallHost<'a> {
    context: *mut std::ffi::c_void,
    names: EffectDeclarationHost,
    bindings: crate::generics::BindingView<'a>,
    parameter: unsafe extern "C" fn(*const std::ffi::c_void, u64) -> Access,
    locals: EffectBindingTable,
    uses: ExpressionBindings,
    current: *const std::ffi::c_void,
    empty_extent: unsafe extern "C" fn(*const std::ffi::c_void, crate::names::Bytes) -> u32,
}

unsafe extern "C" fn empty_extent(current: *const std::ffi::c_void, name: crate::names::Bytes) -> u32 {
    let builder = unsafe { &*current.cast::<Builder<'_>>() };
    u32::from(matches!(
        builder.env.get(unsafe { name.text() }), Some(Binding::Value(value))
        if value.ty == Ty::scalar(Scalar::U32) && value.constant.as_ref().is_some_and(|bits| bits.first() == Some(&0))
    ))
}

unsafe extern "C" fn indirect_parameter(function: *const std::ffi::c_void, index: u64) -> Access {
    unsafe { &*function.cast::<crate::ir::CFunctionType>() }.parameters[index as usize].0
}

#[repr(C)]
struct WriteCallSource {
    form: u32,
    text: Text,
    types: Optional<Slice>,
    arguments: Slice,
    callee: ExprRef,
}

#[repr(C)]
struct CallCursor {
    index: u64, parameter: u64, phase: u32, signature: u32, default_access: Access,
    declaration: SignatureNode,
    syntax: WriteCallSource,
    instantiated: u32,
    read_only: u32,
}

#[repr(C)]
struct CallStep {
    action: CallAction,
    value: ExprRef,
    name: crate::names::Bytes,
    span: crate::syntax::wire::Span,
    literal: SourceLiteral,
    types: Optional<Slice>,
    arguments: Slice,
    access: Access,
    contents: u32,
    local: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::expression_step"]
    fn expression_step(source: SignatureNode, cursor: &mut ExpressionCursor, access: Access,
        bindings: ExpressionBindings, loop_scope: u32, previous: WriteCondition, fact: u32) -> ExpressionStep;
    #[link_name = "bootstrap.source_writes::restrict_write_position"]
    fn restrict_write_position(previous: &mut WriteCondition, condition: WriteCondition);
    #[link_name = "bootstrap.source_writes::restrict_write_path"]
    fn restrict_write_path(path: WritePath, previous: &mut bounds::Condition, predicate: Option<&bounds::Condition>);
    #[link_name = "bootstrap.source_writes::statement_step"]
    fn statement_step(storage: StorageView, body: Slice, cursor: &mut StatementCursor,
        current: u32, previous: WriteCondition, present: u32,
        locals: &mut LoopStorage<StatementBinding>, outer: usize) -> StatementStep;
    #[link_name = "bootstrap.source_writes::start_call"]
    fn start_call(source: SignatureNode) -> CallCursor;
    #[link_name = "bootstrap.source_writes::call_step"]
    fn call_step(source: SignatureNode, cursor: &mut CallCursor, previous: u32,
        signature: IndirectSignature, host: EffectCallHost<'_>) -> CallStep;
}

#[repr(C)]
struct WriteRoute<'a> {
    parent: Option<&'a WriteRoute<'a>>,
    path: WritePath,
    predicate: Option<&'a bounds::Condition>,
    range: Option<&'a bounds::Condition>,
    name: crate::names::Bytes,
    operand: ExprRef,
    source: &'a crate::syntax::SourceView<'a>,
}

#[allow(dead_code)]
#[repr(u32)]
enum RouteAction { Done, Range, Element }

#[repr(C)]
struct RoutePosition<'a> { action: RouteAction, route: Option<&'a WriteRoute<'a>> }

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::route_move"]
    fn route_move(when: &mut bounds::Condition, next: Option<&WriteRoute<'_>>);
    #[link_name = "bootstrap.source_writes::route_position"]
    fn route_position<'a>(next: &mut Option<&'a WriteRoute<'a>>, condition: Option<&mut WriteCondition>,
        source: ProjectionSource) -> RoutePosition<'a>;
    #[link_name = "bootstrap.source_writes::dataset_write_index"]
    fn dataset_write_index(expression: SignatureNode, dataset: u32, selected: crate::names::Bytes) -> Optional<crate::names::Bytes>;
}

impl Scope<'_, '_> {
    async fn deliver_write(&self, writes: &mut dyn WriteSink, mut write: Write,
        mut pending: Option<&WriteRoute<'_>>) -> Result<()> {
        match &mut write {
            Write::Move { when, .. } => unsafe { route_move(when, pending) },
            Write::Position { place, when, call, iterator, .. } => loop {
                let selected = unsafe { route_position(&mut pending, call.is_none().then_some(&mut *when),
                    projection_source(place)) };
                match selected.action {
                    RouteAction::Done => break,
                    RouteAction::Range => {
                        let route = unsafe { selected.route.unwrap_unchecked() };
                        let builder = unsafe { self.builder.unwrap_unchecked() };
                        let range = unsafe { route.range.unwrap_unchecked() };
                        let selected = unsafe { self.world.call(builder.loop_write_projection(place, &async |index, dataset| {
                            let selected = dataset_write_index(index.signature_node(), u32::from(dataset), route.name);
                            Ok((None, (selected.present != 0).then(|| range.clone())))
                        })).await }?;
                        if let Some((_, _, Some(selection))) = selected {
                            unsafe { restrict_write_position(when, selection.into()) };
                        }
                    }
                    RouteAction::Element => {
                        let route = unsafe { selected.route.unwrap_unchecked() };
                        *iterator = Some((unsafe { route.name.text() }.to_owned(), route.source.node(route.operand.offset)));
                    }
                }
            },
            _ => {}
        }
        writes.accept(self.world, write).await
    }
}

// B owns the pending slots. Rust initializes and consumes each typed write.
#[derive(Default)]
#[repr(C)]
struct DeferredWrites {
    data: *mut std::ffi::c_void,
    count: usize,
    capacity: usize,
    next: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::append_deferred_write"]
    fn append_deferred_write(writes: &mut DeferredWrites, width: usize) -> *mut std::ffi::c_void;
    #[link_name = "bootstrap.source_writes::take_deferred_write"]
    fn take_deferred_write(writes: &mut DeferredWrites, width: usize) -> *mut std::ffi::c_void;
    #[link_name = "bootstrap.source_writes::drop_deferred_writes"]
    fn drop_deferred_writes(writes: &mut DeferredWrites, width: usize, release: unsafe extern "C" fn(*mut std::ffi::c_void));
}

impl DeferredWrites {
    fn pending(&mut self) -> &mut [Write] {
        let Some(data) = std::ptr::NonNull::new(self.data) else { return &mut [] };
        unsafe { std::slice::from_raw_parts_mut(data.cast::<Write>().as_ptr().add(self.next), self.count - self.next) }
    }
}

impl WriteSink for DeferredWrites {
    fn accept<'a>(&'a mut self, world: &'a World, value: Write) -> crate::frontend::Call<'a, Result<()>> {
        unsafe { world.call(async move {
            append_deferred_write(self, std::mem::size_of::<Write>()).cast::<Write>().write(value);
            Ok(())
        }) }
    }
}

impl Iterator for DeferredWrites {
    type Item = Write;

    fn next(&mut self) -> Option<Write> {
        std::ptr::NonNull::new(unsafe { take_deferred_write(self, std::mem::size_of::<Write>()) })
            .map(|item| unsafe { item.cast::<Write>().as_ptr().read() })
    }
}

impl Drop for DeferredWrites {
    fn drop(&mut self) {
        unsafe extern "C" fn release(value: *mut std::ffi::c_void) {
            unsafe { value.cast::<Write>().drop_in_place() };
        }
        unsafe { drop_deferred_writes(self, std::mem::size_of::<Write>(), release) };
    }
}

fn position(place: Expr, call: Option<Expr>, contents: bool, local_value: bool) -> Write {
    Write::Position { place, call, contents, local_value, iterator: None, when: WriteCondition::default() }
}

impl Scope<'_, '_> {
    async fn writes_expression(&self, expr: &Expr, writes: &mut dyn WriteSink,
        element: Option<(&DataProjection<'_>, &bounds::Clause)>, access: Access, routes: Option<&WriteRoute<'_>>
    ) -> Result<WriteCondition> {
        let world = self.world;
        let view = expr.source_view();
        let source = expr.signature_node();
        let bindings = ExpressionBindings::new(self.builder);
        let loop_scope = u32::from(self.writes.is_some());
        let mut cursor = ExpressionCursor::default();
        let mut fact = 0;
        let mut previous = WriteCondition::default();
        loop {
            let step = unsafe { expression_step(source, &mut cursor, access, bindings, loop_scope, previous, fact) };
            previous = WriteCondition::default();
            match step.action {
                ExpressionAction::Finish => {
                    return Ok(step.condition);
                }
                ExpressionAction::Visit => {
                    let child = view.node(step.child.offset);
                    let route = WriteRoute { parent: routes, path: step.path, predicate: cursor.control.as_ref(),
                        range: None, name: crate::names::Bytes::absent(), source: &view, operand: step.child };
                    let path = if matches!(step.path, WritePath::Direct) { routes } else { Some(&route) };
                    previous = unsafe { world.call(self.writes_expression(&child, writes, element, step.access, path)).await }?;
                }
                ExpressionAction::Name | ExpressionAction::Comparison => {
                    if let Some((ty, proof, _)) = unsafe { world.call(self.input_snapshot(
                        expr, self.bindings.len(), Access::Value, element, None
                    )).await }? && ty == Ty::scalar(Scalar::Bool) {
                        let condition = proof.component_condition(0).cloned().or_else(|| {
                            if matches!(step.action, ExpressionAction::Name) {
                                proof.known_value(&ty).map(|bits| bounds::Condition::constant(bits[0] != 0))
                            } else {
                                None
                            }
                        });
                        previous = condition.map(WriteCondition::from).unwrap_or_default();
                    }
                }
                ExpressionAction::Call => unsafe { world.call(self.call_writes(expr, writes, element, routes)).await }?,
                ExpressionAction::Resource => fact = u32::from(unsafe { world.call(self.expression(expr)).await }?
                    .is_some_and(|ty| ty.owns_resources())),
                ExpressionAction::Move => self.deliver_write(writes, Write::Move {
                    place: expr.clone(), when: bounds::Condition::constant(true),
                }, routes).await?,
            }
        }
    }

    async fn writes_statements(&mut self, code: &Block, root: &Block, writes: &mut dyn WriteSink,
        routes: Option<&WriteRoute<'_>>) -> Result<()> {
        let view = code.source_view();
        let storage = view.storage();
        let source = code.source_slice();
        let world = self.world;
        let outer = self.bindings.len();
        let builder = self.builder;
        let current = u32::from(builder.is_some());
        let mut cursor = StatementCursor::default();
        let mut previous = WriteCondition::default();
        let mut borrow = None;
        let mut present = 0;
        let mut future = DeferredWrites::default();
        loop {
            let step = unsafe { statement_step(storage, source, &mut cursor, current, previous, present,
                &mut self.bindings, outer) };
            previous = WriteCondition::default();
            match step.action {
                StatementAction::Finish => return Ok(()),
                StatementAction::Expression => {
                    let value = view.node(step.value.offset);
                    previous = if matches!(step.path, WritePath::Loop) {
                        unsafe { world.call(self.writes_expression(&value, &mut future, None, step.access, None)).await }?
                    } else {
                        unsafe { world.call(self.writes_expression(&value, writes, None, step.access, routes)).await }?
                    };
                }
                StatementAction::Block => {
                    let body = view.list(step.body);
                    if matches!(step.path, WritePath::Loop) {
                        unsafe { world.call(self.writes_statements(&body, root, &mut future, None)).await }?;
                    } else {
                        let route = WriteRoute { parent: routes, path: step.path, predicate: cursor.condition.as_ref(),
                            range: cursor.range.as_ref(), name: crate::names::Bytes::new(view.text(step.name)),
                            source: &view, operand: step.value };
                        let path = if matches!(step.path, WritePath::Direct) { routes } else { Some(&route) };
                        unsafe { world.call(self.writes_statements(&body, root, writes, path)).await }?;
                    }
                }
                StatementAction::MemoryQuery => {
                    let value = view.node(step.value.offset);
                    borrow = unsafe { world.call(self.input_snapshot(&value, self.bindings.len(), Access::Write, None, None)).await }?
                        .map(|(_, _, borrow)| borrow);
                    present = u32::from(borrow.is_some());
                }
                StatementAction::Memory => self.deliver_write(writes,
                    Write::memory(view.node(step.value.offset), borrow.take().unwrap()), routes).await?,
                StatementAction::Position => {
                    let place = view.node(step.value.offset);
                    let local = step.local != 0 && unsafe { world.call(self.local_value_write(&place)).await }? == Some(true);
                    self.deliver_write(writes, position(place, None, false, local), routes).await?;
                }
                StatementAction::WhileBounds => {
                    let value = view.node(step.value.offset);
                    let body = view.list(step.body);
                    unsafe { world.call(self.while_write_bounds(&value, &body, root, future.pending())).await }?;
                }
                StatementAction::Drain => {
                    for mut write in &mut future {
                        if let Write::Move { when, .. } = &mut write {
                            unsafe { restrict_write_path(WritePath::Loop, when, None) };
                        }
                        self.deliver_write(writes, write, routes).await?;
                    }
                }
                StatementAction::Range => {
                    let value = view.node(step.value.offset);
                    previous = unsafe { world.call(self.range_write_bound(&value, step.comparison)).await }?;
                }
            }
        }
    }

    async fn call_writes(&self, expr: &Expr, writes: &mut dyn WriteSink,
        element: Option<(&DataProjection<'_>, &bounds::Clause)>, routes: Option<&WriteRoute<'_>>
    ) -> Result<()> {
        let world = self.world;
        let lexical = self.lexical;
        let view = expr.source_view();
        let source = expr.signature_node();
        let mut names = DeclarationQuery::new(world, lexical);
        let mut cursor = unsafe { start_call(source) };
        let mut previous = 0;
        let mut typed = None::<IndirectCallee>;
        let mut instance = None;
        loop {
            let host = EffectCallHost {
                context: (&raw mut names).cast(),
                names: DeclarationQuery::HOST,
                bindings: lexical.bindings().view(),
                parameter: indirect_parameter,
                locals: self.binding_table(self.bindings.len()),
                uses: ExpressionBindings::new(self.builder),
                current: self.builder.map_or(std::ptr::null(), |builder| std::ptr::from_ref(builder).cast()),
                empty_extent,
            };
            let signature = typed.as_ref().map_or_else(IndirectSignature::default, IndirectCallee::signature);
            let step = unsafe { call_step(source, &mut cursor, previous, signature, host) };
            match step.action {
                CallAction::Finish => return Ok(()),
                CallAction::Local => {
                    let name = unsafe { step.name.text() };
                    typed = unsafe { world.call(self.named(name, expr.span())).await }?.map(IndirectCallee::new);
                }
                CallAction::Target => {
                    let callee = view.node(step.value.offset);
                    let ty = unsafe { world.call(self.expression(&callee)).await }?.ok_or_else(|| Diagnostic {
                        source: lexical.source().clone(), span: callee.span(), code: "B263",
                        message: "不能从原声明与词法来源取得间接调用签名".into(),
                    })?;
                    typed = Some(IndirectCallee::new(ty));
                }
                CallAction::BadSignature => return lexical.source().fail(expr.span(), "B263", "间接调用目标需要cfn原生C签名值"),
                CallAction::Instance => {
                    let context = (lexical.source(), lexical.module(), lexical.imports());
                    let explicit = if step.types.present != 0 {
                        let syntax = view.list(step.types.value);
                        Some(unsafe { world.call(lexical.bindings().arguments(world, &syntax, context, expr.span())).await }?)
                    } else {
                        None
                    };
                    let declaration = unsafe { names.take_function() };
                    let args = view.list(step.arguments);
                    instance = Some(unsafe { world.call(self.source_instance(
                        &declaration, &args, explicit.as_deref(), expr.span(), self.bindings.len(),
                    )).await }?);
                }
                CallAction::ReadOnly => previous = u32::from(self.builder.unwrap().functions
                    .effect_read_only(world, &instance.as_ref().unwrap().name)?),
                CallAction::Contents => {
                    let place = view.node(step.value.offset);
                    previous = u32::from(unsafe { world.call(self.expression(&place)).await }?
                        .and_then(|ty| ty.dataset).is_some());
                }
                CallAction::Position => {
                    let place = view.node(step.value.offset);
                    let local = step.local != 0 && unsafe { world.call(self.local_value_write(&place)).await }? == Some(true);
                    self.deliver_write(writes, position(place, Some(expr.clone()), step.contents != 0, local), routes).await?;
                }
                CallAction::ReadPlace => {
                    if let Some(name) = root_name(&view.node(step.value.offset)) {
                        self.binding_uses.unwrap().borrow_mut().read_place(name.to_owned());
                    }
                }
                CallAction::External => {
                    let args = view.list(step.arguments);
                    let arguments = match &instance {
                        Some(instance) => unsafe { world.call(self.call_inputs(instance, &args)).await }?,
                        None => BTreeMap::new(),
                    };
                    self.deliver_write(writes, Write::External {
                        call: expr.clone(), instance: instance.take(), arguments, syntax: args,
                    }, routes).await?;
                }
                CallAction::Visit => {
                    let value = view.node(step.value.offset);
                    unsafe { world.call(self.writes_expression(&value, writes, element, step.access, routes)).await }?;
                }
                CallAction::LengthProblem => {
                    let span = Span { start: step.span.start as usize, end: step.span.end as usize };
                    return finish_literal(lexical.source(), span, unsafe { step.name.text() }, step.literal).map(|_| ());
                }
                CallAction::Factory => {
                    let span = Span { start: step.span.start as usize, end: step.span.end as usize };
                    let context = (lexical.source(), lexical.module(), lexical.imports());
                    let explicit = if step.types.present != 0 {
                        let syntax = view.list(step.types.value);
                        Some(unsafe { world.call(lexical.bindings().arguments(world, &syntax, context, span)).await }?)
                    } else {
                        None
                    };
                    let key = unsafe { names.take_function() };
                    let index = Ty::scalar(Scalar::U32);
                    let selected = unsafe { world.call(generics::specialize(world, &key,
                        &[generics::Actual::value(&index)], explicit.as_deref(), context, span)).await }?;
                    let definition = &selected.definition;
                    let context = (&definition.source, definition.module.as_str(), &definition.imports);
                    let span = definition.function.span();
                    let result = unsafe { world.call(selected.bindings.type_name(world, &definition.function.result(), context, span)).await }?;
                    let ty = unsafe { world.call(world.ty(&result, context.0, span, context.1, context.2)).await }?;
                    previous = u32::from(ty.owns_resources());
                    instance = Some(selected);
                }
                CallAction::FactoryEffects => previous = u32::from(self.builder.unwrap().functions
                    .effect_writes_only_references(world, &instance.as_ref().unwrap().name)?),
                CallAction::Generator => {
                    let resolved = instance.take().map(|instance| FactoryInstance { instance, owns: step.contents != 0 });
                    let source = view.node(step.value.offset);
                    self.deliver_write(writes, Write::Generator(FactoryWrite { source, resolved }), routes).await?;
                }
            }
        }
    }

}

#[repr(C)]
struct NumericCandidate {
    kind: u32,
    index: usize,
    name: crate::names::Bytes,
    owner: *const OwnedBinding,
    initializer: ExprRef,
    prefix: Slice,
}

#[repr(C)]
struct NumericAmbient {
    present: u32,
    name: crate::names::Bytes,
    owner: *const OwnedBinding,
    ordinal: u32,
    located: u32,
}

type AmbientBindings<'a> = std::collections::btree_map::Iter<'a, String, Binding>;

unsafe extern "C" fn numeric_ambient(context: *mut std::ffi::c_void) -> NumericAmbient {
    let bindings = unsafe { &mut *context.cast::<AmbientBindings<'_>>() };
    let mut row = NumericAmbient {
        present: 0,
        name: crate::names::Bytes::absent(),
        owner: std::ptr::null(),
        ordinal: 0,
        located: 0,
    };
    if let Some((name, binding)) = bindings.next() {
        row.present = 1;
        if let Binding::Owned(owner) = binding {
            row.name = crate::names::Bytes::new(name);
            row.owner = std::ptr::from_ref(owner);
            row.ordinal = u32::from(owner.place.ty() == &Ty::scalar(Scalar::U32));
            row.located = u32::from(matches!(owner.place.storage(), Place::Local(..) | Place::Reference { .. }));
        }
    }
    row
}

#[derive(Clone, Copy)]
#[repr(C)]
struct NumericCandidateHost {
    locals: EffectBindingTable,
    environment: *mut std::ffi::c_void,
    ambient: unsafe extern "C" fn(*mut std::ffi::c_void) -> NumericAmbient,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct NumericWriteBound {
    name: crate::names::Bytes,
    transfer: NumericTransfer,
    input: NumericRange,
}

#[derive(Default)]
#[repr(C)]
struct NumericWriteSet {
    rows: LoopStorage<NumericWriteBound>,
    limit: NumericIterations,
}

#[allow(dead_code)]
#[repr(u32)]
enum NumericWriteSelectionKind { None, Never, Guard, Range }

#[repr(C)]
struct NumericWriteSelection { kind: NumericWriteSelectionKind, range: NumericRange }

#[allow(dead_code)]
#[repr(u32)]
enum NumericPreparationNeed { Type = 1, Initializer, Entry, Before, Guard, Body, Complete }

#[repr(C)]
struct NumericPreparation {
    next: usize,
    need: u32,
    candidate: NumericCandidate,
    input: NumericRange,
    guard: NumericRange,
}

#[repr(C)]
struct NumericPreparationResult { present: u32, transfer: NumericTransfer, range: NumericRange }

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::prepare_numeric_write"]
    fn prepare_numeric_write(cursor: &mut NumericPreparation, writes: &mut NumericWriteSet, result: &NumericPreparationResult,
        ambient_live: u32, host: NumericCandidateHost) -> NumericPreparationNeed;
    #[link_name = "bootstrap.source_writes::numeric_write_selection"]
    fn numeric_write_selection(writes: &NumericWriteSet, name: crate::names::Bytes,
        guard: Option<&bounds::Condition>) -> NumericWriteSelection;
    #[link_name = "bootstrap.source_writes::numeric_write_condition"]
    fn numeric_write_condition(selection: NumericWriteSelection, guard: Option<&bounds::Condition>,
        observed: NumericTransfer) -> WriteCondition;
}

impl Scope<'_, '_> {
    async fn while_write_bounds(&self, expr: &Expr, body: &Block, root: &Block, future: &mut [Write]) -> Result<()> {
        let builder = self.builder.unwrap();
        let scope = self;
        let mut retained = NumericWriteSet::default();
        let mut environment = builder.env.iter();
        let host = NumericCandidateHost {
            locals: scope.binding_table(scope.bindings.len()),
            environment: (&raw mut environment).cast(),
            ambient: numeric_ambient,
        };
        let ambient_live = scope.writes.is_some()
            && builder.loop_contexts.last().is_some_and(|context| context.control_source.cursor.is_none());
        let mut cursor = NumericPreparation {
            next: 0, need: 0, candidate: NumericCandidate { kind: 0, index: 0, name: crate::names::Bytes::absent(),
                owner: std::ptr::null(), initializer: ExprRef { offset: 0 }, prefix: Slice { offset: 0, count: 0 } },
            input: NumericRange::default(), guard: NumericRange::default(),
        };
        let mut result = NumericPreparationResult {
            present: 0, transfer: transfer_path(None), range: NumericRange::default(),
        };
        let mut input = None;
        let mut target = LoopPlace::Local;
        let mut before = None;
        let clause = bounds::Clause::default();
        loop {
            let need = unsafe { prepare_numeric_write(&mut cursor, &mut retained, &result, u32::from(ambient_live), host) };
            let candidate = &cursor.candidate;
            match need {
                NumericPreparationNeed::Complete => break,
                NumericPreparationNeed::Type => {
                    let name = unsafe { candidate.name.text() };
                    let ty = unsafe { self.world.call(scope.named(name, expr.span())).await }?;
                    result.present = u32::from(ty == Some(Ty::scalar(Scalar::U32)));
                }
                NumericPreparationNeed::Initializer => {
                    let initial = scope.source.node(candidate.initializer.offset);
                    input = unsafe { self.world.call(scope.input_snapshot(
                        &initial, candidate.index, Access::Value, None, None,
                    )).await }?.and_then(|(ty, proof, _)| (ty == Ty::scalar(Scalar::U32)).then_some(proof));
                    result.present = u32::from(input.is_some());
                }
                NumericPreparationNeed::Entry => {
                    let name = unsafe { candidate.name.text() };
                    let local;
                    let (prefix, limit, proof) = if let Some(owner) = unsafe { candidate.owner.as_ref() } {
                        target = LoopPlace::Stored(owner.place.clone(), 0);
                        (root, 0, owner.proof.clone())
                    } else {
                        local = scope.source.list(candidate.prefix);
                        target = builder.env.get(name).and_then(Binding::stored_place)
                            .map_or(LoopPlace::Local, |place| LoopPlace::Stored(place, 0));
                        (&local, candidate.index + 1, unsafe { input.take().unwrap_unchecked() })
                    };
                    let mut entry = None;
                    let mut prefix_scope = scope.fork_bindings(limit);
                    unsafe { builder.world.call(builder.numeric_loop_paths(prefix, Some(NumericEffect::Assign(proof)),
                        &mut None, name, &target, future, false, &mut prefix_scope, &clause,
                        Some(expr), &mut entry)).await }?;
                    result.transfer = transfer_path(entry.as_ref());
                    if let Some(NumericEffect::Assign(proof)) = entry { result.range = (&proof).into(); }
                }
                NumericPreparationNeed::Before => {
                    let name = unsafe { candidate.name.text() };
                    let value = unsafe { builder.world.call(builder.numeric_expression_effect(expr, name, &target, future)).await }?;
                    result.transfer = value.transfer();
                    before = Some(value);
                }
                NumericPreparationNeed::Guard => {
                    let name = unsafe { candidate.name.text() };
                    result.range = unsafe { self.world.call(scope.ordinal_range(expr, scope.bindings.len(), name)).await }?;
                }
                NumericPreparationNeed::Body => {
                    let name = unsafe { candidate.name.text() };
                    let mut numeric_scope = scope.fork_bindings(scope.bindings.len());
                    let mut continues = None;
                    let next = unsafe { builder.world.call(builder.numeric_loop_paths(body, before.take(), &mut continues,
                        name, &target, future, false, &mut numeric_scope, &clause, None, &mut None)).await }?;
                    result.transfer = transfer_path(join_numeric_paths(next, continues).as_ref());
                }
            }
        }
        for at in 0..future.len(){
            let selection=if let Write::Position{place,call:None,..}=&future[at]{
                unsafe { builder.world.call(builder.loop_write_projection(place,&async |index,dataset|{
                    let operand=builder.loop_index_operand(index,&future)?;
                    let selected = unsafe { dataset_write_index(index.signature_node(), u32::from(dataset), crate::names::Bytes::absent()) };
                    if selected.present == 0 { return Ok((operand, None)); }
                    let name = unsafe { selected.value.text() };
                    if unsafe { self.world.call(scope.named(name, index.span())).await }? != Some(Ty::scalar(Scalar::U32)) {
                        return Ok((operand, None));
                    }
                    let snapshot = unsafe { self.world.call(scope.input_snapshot(
                        expr, scope.bindings.len(), Access::Value, None, Some(name),
                    )).await }?;
                    let guard = snapshot.as_ref().and_then(|(_, proof, _)| proof.component_condition(0));
                    let selection = unsafe { numeric_write_selection(&retained, crate::names::Bytes::new(name), guard) };
                    let mut observed = None;
                    if matches!(selection.kind, NumericWriteSelectionKind::Guard | NumericWriteSelectionKind::Range) {
                        let target = builder.env.get(name).and_then(Binding::stored_place)
                            .map_or(LoopPlace::Local, |place| LoopPlace::Stored(place, 0));
                        let mut numeric_scope = scope.fork_bindings(scope.bindings.len());
                        let before = unsafe { builder.world.call(builder.numeric_expression_effect(expr, name, &target, future)).await }?;
                        unsafe { builder.world.call(builder.numeric_loop_paths(body, Some(before), &mut None, name,
                            &target, future, false, &mut numeric_scope, &bounds::Clause::default(), Some(place), &mut observed)).await }?;
                    }
                    let condition = unsafe { numeric_write_condition(selection, guard, transfer_path(observed.as_ref())) };
                    Ok((operand, condition.into_condition()))
                })).await }?.and_then(|(_,_,selection)|selection)
            }else{None};
            if let(Some(selection),Write::Position{when,..})=(selection,&mut future[at]){
                unsafe { restrict_write_position(when, selection.into()) };
            }
        }
        Ok(())
    }

    async fn range_write_bound(&self, expr: &Expr, comparison: WriteComparison) -> Result<WriteCondition> {
        let Some((ty, bound, _)) = (unsafe {
            self.world.call(self.input_snapshot(expr, self.bindings.len(), Access::Value, None, None)).await
        })? else { return Ok(WriteCondition::default()); };
        if ty != Ty::scalar(Scalar::U32) { return Ok(WriteCondition::default()); }
        let Some(operand) = u32_operand(&bound) else { return Ok(WriteCondition::default()); };
        let ordinal = bounds::Operand::Value(ValueIdentity::ElementIndex(0));
        let proof = bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(0));
        Ok(comparison.condition((Some(operand), &bound), (Some(ordinal), &proof)).into())
    }
}

impl<'b, 'w> Scope<'b, 'w> {

    async fn ordinal_range(&self, expr: &Expr, limit: usize, name: &str) -> Result<NumericRange> {
        let snapshot = unsafe { self.world.call(self.input_snapshot(expr, limit, Access::Value, None, Some(name))).await }?;
        let condition = snapshot.as_ref().and_then(|(_, proof, _)| proof.component_condition(0));
        Ok(condition.map_or(NumericRange::FULL, |condition| {
            let ordinal = bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(0));
            let path = condition.assume(&bounds::Clause::default(), true);
            let proof = bounds::scoped_proof(&Ty::scalar(Scalar::U32), ordinal, &path, &BTreeMap::new());
            NumericRange::from(&proof)
        }))
    }

    async fn input_snapshot(&self,expr:&Expr,limit:usize,access:Access,element:Option<(&DataProjection<'_>,&bounds::Clause)>,ordinal:Option<&str>)->Result<Option<(Ty,bounds::Proof,view::Borrow)>> {
        let view = expr.source_view();
        let source = unsafe { snapshot_source(expr.signature_node(), self.binding_table(limit), self.lexical.bindings().view(),
            ordinal.map_or_else(crate::names::Bytes::absent, crate::names::Bytes::new), ExpressionBindings::new(self.builder)) };
        let builder = self.builder.unwrap();
        match source.need {
            SnapshotNeed::Value => return Ok(Some((Ty::scalar(Scalar::U32), bounds::Proof::unsigned(source.value, source.value), view::Borrow::default()))),
            SnapshotNeed::Ordinal => return Ok(Some((Ty::scalar(Scalar::U32), bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(0)), view::Borrow::default()))),
            SnapshotNeed::Initializer => {
                let value = self.source.node(source.query.offset);
                return unsafe { self.world.call(self.input_snapshot(&value, source.limit, access, element, ordinal)).await };
            }
            SnapshotNeed::DatasetLength => {
                let base = view.node(source.query.offset);
                if let Some((ty,proof,_))=unsafe { self.world.call(self.input_snapshot(&base,limit,Access::Value,element,ordinal)).await }? && ty.dataset.is_some() {
                    return Ok(Some((Ty::scalar(Scalar::U32),proof.project(&[1],ty.components.len()),view::Borrow::default())));
                }
            },
            SnapshotNeed::AddressOf => {
                let place = view.node(source.query.offset);
                let Some((_,_,borrow))=unsafe { self.world.call(self.input_snapshot(&place,limit,Access::Read,element,ordinal)).await }?else{return Ok(None);};
                if !borrow.active(){return Ok(None);}
                return Ok(Some((Ty::builtin("address").unwrap(),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,borrow);component_proof},view::Borrow::default())));
            },
            SnapshotNeed::Position => {
                let address = view.node(source.query.offset);
                let explicit = view.list(source.types);
                let explicit=unsafe { self.world.call(self.lexical.bindings().arguments(self.world,&explicit,
                    (self.lexical.source(),self.lexical.module(),self.lexical.imports()),expr.span())).await }?;
                let [GenericArgument::Type(syntax)]=explicit.as_slice()else{return Ok(None);};
                let Some((ty,proof,_))=unsafe { self.world.call(self.input_snapshot(&address,limit,Access::Value,element,ordinal)).await }?else{return Ok(None);};
                if !ty.is_address(){return Ok(None);}
                let ty=unsafe { builder.world.call(builder.world.ty(&syntax,builder.scope.source(),expr.span(),builder.scope.module(),builder.scope.imports())).await }?;
                let layout=address::Layout::of(&ty);
                let origin=address::Origin{root:address::Root::Derived(proof.view_borrow(0)),base:layout.clone(),layout,words:ty.components.iter().map(|(_,word)|*word).collect(),positions:Default::default(),writable:true,initialized:vec![false;ty.components.len()].into()};
                return Ok(Some((ty.clone(),bounds::Proof::default().with_external_borrows(&ty),origin.normalize())));
            },
            SnapshotNeed::AddressMember => {
                let base = view.node(source.query.offset);
                let field = view.text(source.text);
                let Some((ty,proof,borrow))=unsafe { self.world.call(self.input_snapshot(&base,limit,access,element,ordinal)).await }?else{return Ok(None);};
                let(selected,parts)=member_type(&ty,field,builder.scope.source(),expr.span())?;
                let origin=address::Origin{root:address::Root::Derived(borrow),base:address::Layout::of(&ty),layout:address::Layout::of(&selected),words:parts.iter().map(|part|ty.components[*part].1).collect(),positions:Default::default(),writable:true,initialized:vec![false;selected.components.len()].into()};
                return Ok(Some((selected,proof.project(&parts,ty.components.len()),origin.normalize())));
            },
            SnapshotNeed::AddressElement => {
                let base = view.node(source.query.offset);
                let index = view.node(source.peer.offset);
                let Some((ty,_,borrow))=unsafe { self.world.call(self.input_snapshot(&base,limit,access,element,ordinal)).await }?else{return Ok(None);};
                let Some(selected)=ty.array.as_deref()else{return Ok(None);};
                let known=unsafe { self.world.call(self.input_snapshot(&index,limit,Access::Value,element,ordinal)).await }?.and_then(|(ty,proof,_)|(ty==Ty::scalar(Scalar::U32)).then(||proof.known_value(&ty)).flatten()).map(|bits|bits[0]);
                let mut locations=view::Borrow::default();
                for at in (0..ty.values[0]).filter(|at|known.is_none_or(|known|known==u64::from(*at))) {
                    let(offset,_)=ty.aggregate_part(at as usize);
                    let origin=address::Origin{root:address::Root::Derived(borrow.clone()),base:address::Layout::of(&ty),layout:address::Layout::of(selected),words:selected.components.iter().map(|(_,word)|offset+word).collect(),positions:Default::default(),writable:true,initialized:vec![false;selected.components.len()].into()};locations.union(&origin.normalize());
                }
                return Ok(Some((selected.clone(),bounds::Proof::default().with_external_borrows(selected),locations)));
            },
            SnapshotNeed::Number => {
                let(ty,value)=super::number(self.lexical.source(),expr.span(),view.text(source.text))?;
                return Ok((ty==Ty::scalar(Scalar::U32)).then(||(ty,bounds::Proof::unsigned(value as u32,value as u32),view::Borrow::default())));
            },
            SnapshotNeed::Boolean => {
                fn predicate((ty,proof,_): &(Ty,bounds::Proof,view::Borrow)) -> Option<&bounds::Condition> {
                    if *ty==Ty::scalar(Scalar::Bool) { proof.component_condition(0) } else { None }
                }

                let a = view.node(source.query.offset);
                let b = view.node(source.peer.offset);
                let left=unsafe { self.world.call(self.input_snapshot(&a,limit,Access::Value,element,ordinal)).await }?;
                let right=unsafe { self.world.call(self.input_snapshot(&b,limit,Access::Value,element,ordinal)).await }?;
                let condition=unsafe { write_boolean(left.as_ref().and_then(predicate),right.as_ref().and_then(predicate),source.value) };
                return Ok(condition.into_condition().map(|condition|
                    (Ty::scalar(Scalar::Bool),bounds::Proof::condition(condition),view::Borrow::default())));
            },
            SnapshotNeed::Comparison => {
                let a = view.node(source.query.offset);
                let b = view.node(source.peer.offset);
                let(Some((left,a,_)),Some((right,b,_)))=(unsafe { self.world.call(self.input_snapshot(&a,limit,Access::Value,element,ordinal)).await }?,unsafe { self.world.call(self.input_snapshot(&b,limit,Access::Value,element,ordinal)).await }?)else{return Ok(None);};
                if left!=Ty::scalar(Scalar::U32)||right!=left{return Ok(None);}
                let condition=source.comparison.condition((u32_operand(&a),&a),(u32_operand(&b),&b));
                return Ok(Some((Ty::scalar(Scalar::Bool),bounds::Proof::condition(condition),view::Borrow::default())));
            },
            SnapshotNeed::Literal => return Ok(Some((Ty::scalar(Scalar::Bool),
                bounds::Proof::condition(bounds::Condition::constant(source.value != 0)), view::Borrow::default()))),
            SnapshotNeed::Missing => return Ok(None),
            SnapshotNeed::Place => {},
        }
        let root = unsafe { snapshot_root(projection_source(expr), self.binding_table(limit)) };
        let name = match root.kind {
            SnapshotRootKind::Missing => return Ok(None),
            SnapshotRootKind::Current | SnapshotRootKind::Element => unsafe { root.name.text() },
        };
        if matches!(root.kind, SnapshotRootKind::Element) {
            let source = unsafe { root.element.text() };
            let Some((data,offset,element))=(match builder.env.get(source) {
                Some(Binding::ApplicationData(data))=>Some((data,0,&data.ty)),
                Some(Binding::DataReference(data))=>{let(offset,ty)=data.element_layout();Some((&data.data,offset,ty))},
                _=>None,
            })else{return Ok(None);};
            let Some((ty,parts))=unsafe { builder.world.call(builder.component_projection(expr,name,element,None,None,&|_|Ok(None))).await }?else{return Ok(None);};
            let mut borrow=view::Borrow::default();
            for choice in 0..parts.first().map_or(0,Vec::len) {
                let mut origin=application::dataset_origin(data,offset,element,false);
                origin.layout=address::Layout::of(&ty);
                origin.words=parts.iter().map(|part|offset+element.components[part[choice]].1).collect();
                origin.initialized=vec![false;ty.components.len()].into();
                borrow.union(&origin.normalize());
            }
            return Ok(Some((ty.clone(),bounds::Proof::default().with_external_borrows(&ty),borrow)));
        }
        let Some(binding)=builder.env.get(name)else{return Ok(None);};
        let known_index=|index:&Expr| {
            if let ExprKind::Name(name)=index.kind()
                &&(self.has_binding(name,limit)||!matches!(builder.env.get(name),Some(Binding::Value(_)))) {return Ok(None);}
            if let Some(index)=builder.constant_index(index,&[])?{return Ok(Some(bounds::Operand::Constant(Scalar::U32,Bits::from(index))));}
            Ok(match index.kind(){ExprKind::Name(name)=>match builder.env.get(name){Some(Binding::Value(value))if value.ty==Ty::scalar(Scalar::U32)=>Some(bounds::Operand::of(value,0)),_=>None},_=>None})
        };
        if matches!(binding,Binding::ApplicationData(_)|Binding::DataReference(_)|Binding::OwnedValue(_))
            && let Some((projection,input,_))=unsafe { builder.world.call(builder.loop_write_projection(expr,&async |index,_|known_index(index).map(|index|(index,None)))).await }? {
            let proof=match(element,self.writes){
                (Some((target,path)),Some(writes))=>unsafe { builder.world.call(builder.application_element_snapshot(&projection,input,target,(writes,path))).await }?,
                _=>bounds::Proof::default().with_external_borrows(&projection.value.0),
            };
            let(ty,parts)=projection.value;
            let mut borrow=view::Borrow::default();
            for choice in 0..parts.first().map_or(0,Vec::len) {
                let origin=address::Origin {
                    root:address::Root::Resource{borrow:projection.resource.clone(),index:projection.index},base:address::Layout::of(&projection.base),layout:address::Layout::of(&ty),
                    words:parts.iter().map(|part|projection.base.components[part[choice]].1).collect(),positions:Default::default(),
                    writable:projection.access.writes(),initialized:vec![false;ty.components.len()].into(),
                };
                borrow.union(&origin.normalize());
            }
            return Ok(Some((ty,proof,borrow)));
        }
        let (ty,source,owner)=match binding {
            Binding::Value(value)=>(value.ty.clone(),Cow::Owned(bounds::Proof::capture(value)),None),
            Binding::Owned(owner)=>(owner.place.ty().clone(),Cow::Borrowed(&owner.proof),Some(owner.place.clone())),
            Binding::OwnedValue(owner)=>(owner.value.ty.clone(),Cow::Owned(bounds::Proof::capture(&owner.value)),owner.place()),
            _=>return Ok(None),
        };
        let kept=match (binding,self.writes,owner.as_ref().map(Place::storage)) {
            (Binding::Value(_),_,_)=>(0..ty.components.len()).collect::<Vec<_>>(),
            (_,Some(writes),Some(Place::Local(_,slots,..)))if !writes.external=>slots.iter().enumerate()
                .filter_map(|(component,slot)|(!writes.locals.contains(slot)).then_some(component)).collect(),
            _=>Vec::new(),
        };
        let mut proof=bounds::Proof::default().with_external_borrows(&ty);
        proof.assign_selected(&kept,ty.components.len(),source);
        let Some((selected,parts))=unsafe { builder.world.call(builder.component_projection(expr,name,&ty,owner.as_ref(),None,&|index|Ok(match known_index(index)?{Some(bounds::Operand::Constant(Scalar::U32,value))=>Some(value as u32),_=>None}))).await }?else{return Ok(None);};
        let mut value=None::<bounds::Proof>;let mut borrow=view::Borrow::default();
        for choice in 0..parts.first().map_or(0,Vec::len) {
            let indices=parts.iter().map(|part|part[choice]).collect::<Vec<_>>();
            let projection=proof.project(&indices,ty.components.len());
            if let Some(value)=&mut value{value.join_condition(&projection,selected.components.len(),None);}else{value=Some(projection);}
            if access!=Access::Value && let Some(place)=&owner{borrow.union(&unsafe { builder.world.call(builder.position_origin(&place.clone().project(selected.clone(),&indices),expr.span())).await }?.normalize());}
        }
        Ok(Some((selected,value.unwrap_or_default(),borrow)))
    }
    async fn call_inputs(&self,instance:&crate::generics::Instance,args:&Expressions)->Result<BTreeMap<ValueIdentity,bounds::Proof>> {
        let definition=&instance.definition;let builder=self.builder.unwrap();let mut inputs=BTreeMap::new();let mut offset=application::pointer_type().components.len();
        for(index,(parameter,arg))in instance.parameters(self.world).zip(args).enumerate() {
            let parameter=unsafe { self.world.call(parameter).await }?;
            if parameter.ty.is_texture_resource() {
                // The native call already passes one texture descriptor address.
                offset += 1;
                continue;
            }
            let ty=unsafe { self.world.call(cooperative::parameter_type(self.world,&parameter,(&definition.source,&definition.module,&definition.imports,definition.function.kind()),builder.program.target)).await }?;
            if parameter.ty.dataset {
                let descriptor=Builder::borrowed_dataset_parameter_type(parameter.access,definition.execution);
                if let Some(name)=root_name(&arg) &&!self.has_binding(name,self.bindings.len()) {
                    if let Some((data,field,ty))=builder.written_application_data(&arg) {
                        let origin=application::dataset_origin(data,field,ty,false);
                        inputs.insert(ValueIdentity::Register(offset),{let mut component_proof=data.root.proof.clone();component_proof.set_view_borrow(0,origin.normalize());component_proof});
                        inputs.insert(ValueIdentity::Register(offset+1),bounds::Proof::capture(&data.length));
                    }
                }
                offset+=descriptor.components.len();continue;
            }
            let(proof,storage)=match unsafe { self.world.call(self.input_snapshot(&arg,self.bindings.len(),parameter.access,None,None)).await }?{Some((_,proof,storage))=>(proof,storage),None=>(bounds::Proof::default().with_external_borrows(&ty),view::Borrow::source(view::Source::Unresolved))};
            if matches!(parameter.access,Access::Read|Access::Write|Access::InOut|Access::Atomic) {
                let storage=if storage.empty(){view::Borrow::source(view::Source::Unresolved)}else{storage};
                inputs.insert(ValueIdentity::ParameterStorage(index),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,storage);component_proof});
                for component in 0..ty.components.len(){inputs.insert(ValueIdentity::ParameterContent(index,component),proof.project(&[component],ty.components.len()));}
                offset += function_inputs::reference_layout(&ty, false).count * 2;
            }else{
                for component in 0..ty.components.len(){inputs.insert(ValueIdentity::Register(offset+component),proof.project(&[component],ty.components.len()));}
                offset+=ty.components.len();
            }
        }
        Ok(inputs)
    }

}
async fn expression_writes(builder: &Builder<'_>, expr: &Expr, writes: &mut dyn WriteSink) -> Result<()> {
    unsafe { builder.world.call(Scope::current(builder,expr.source_view()).writes_expression(expr,writes,None,Access::Value,None)).await }.map(|_| ())
}
async fn statement_writes(builder: &Builder<'_>, code: &Block, writes: &mut dyn WriteSink) -> Result<()> {
    unsafe { builder.world.call(Scope::current(builder,code.source_view()).writes_statements(code, code, writes, None)).await }
}
pub(super) async fn value_writes(builder: &Builder<'_>, body: &Block) -> Result<Vec<Expr>> {
    let mut values = Vec::new();
    unsafe { builder.world.call(statement_writes(builder, body, &mut async |write: Write| {
        if let Write::Position{contents:false,iterator:None,place,..}=write {values.push(place);}
        Ok(())
    })).await }?;
    Ok(values)
}
pub(super) async fn expression_assignments(builder: &Builder<'_>, expr: &Expr, names: &mut BTreeSet<String>) -> Result<()> {
    unsafe { builder.world.call(expression_writes(builder, expr, &mut async |write: Write| {
        if let Write::Position{contents:false,place,..}=write
            && let Some(root)=root_name(&place) {names.insert(root.to_owned());}
        Ok(())
    })).await }
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum BindingUse { ReadPlace, WritePlace }

#[derive(Clone, Default)]
pub(super) struct BindingUses(BTreeMap<String, BindingUse>);
impl BindingUses {
    pub(super) fn mutable(&self, name: &str) -> bool {
        self.0.get(name) == Some(&BindingUse::WritePlace)
    }

    pub(super) fn needs_place(&self, name: &str) -> bool {
        self.0.contains_key(name)
    }

    fn read_place(&mut self, name: String) {
        self.0.entry(name).or_insert(BindingUse::ReadPlace);
    }

    fn record(&mut self, usage: Write) {
        match usage {
            Write::Position { contents: false, place, .. } => {
                if let Some(name) = root_name(&place) {
                    self.0.insert(name.to_owned(), BindingUse::WritePlace);
                }
            },
            _ => {},
        }
    }
}

pub(super) async fn collect_binding_uses(world: &World, lexical: &LexicalScope, code: &Block) -> Result<BindingUses> {
    let uses = std::cell::RefCell::new(BindingUses::default());
    unsafe { world.call(Scope::declared(world, lexical, &uses, code).writes_statements(code, code, &mut async |usage: Write| {
        uses.borrow_mut().record(usage);
        Ok(())
    }, None)).await }?;
    Ok(uses.into_inner())
}

pub(super) async fn collect_parallel_binding_uses(
    world: &World, lexical: &LexicalScope, statement: &Stmt, domain: &ParallelDomain, body: &Block,
) -> Result<BindingUses> {
    let uses = std::cell::RefCell::new(BindingUses::default());
    let mut scope = Scope::declared(world, lexical, &uses, body);
    let mut collect = async |usage: Write| {
        uses.borrow_mut().record(usage);
        Ok(())
    };
    if let Some(count) = domain.count() {
        unsafe { world.call(scope.writes_expression(&count, &mut collect, None, Access::Value, None)).await }?;
    }
    if let Some(selection) = domain.selection() {
        unsafe { world.call(scope.writes_expression(&selection, &mut collect, None, Access::Value, None)).await }?;
    }
    let source = unsafe { source_statement_step(SourceValueCursor { phase: 0 }, statement.signature_node(),
        SourceStatementFacts { present: 0, entry: 0 }) };
    unsafe { parallel_effect_binding(&mut scope.bindings, domain.signature_node(), source.name) };
    unsafe { world.call(scope.writes_statements(body, body, &mut collect, None)).await }?;
    Ok(uses.into_inner())
}

fn contains_expression(root: &Expr, selected: &Expr) -> bool {
    unsafe { numeric_contains_expression(root.signature_node(), selected.signature_node()) }
}

fn contains_statement(statement: &Stmt, selected: &Expr) -> bool {
    unsafe { numeric_contains_statement(statement.signature_node(), selected.signature_node()) }
}
pub(super) fn modified_owners(
    env: &BTreeMap<String, Binding>,
    names: &BTreeSet<String>,
) -> BTreeSet<String> {
    let data: BTreeSet<_> = names
        .iter()
        .filter_map(|name| {
            if let Some(Binding::Data(view)) = env.get(name) {
                Some(view.binding)
            } else {
                None
            }
        })
        .collect();
    let application: BTreeSet<_> = names
        .iter()
        .flat_map(|name| match env.get(name) {
            Some(Binding::ApplicationData(data)) => vec![data],
            Some(Binding::OwnedValue(owner)) => owner.resources(),
            _ => Vec::new(),
        })
        .map(|data| data.root.identity())
        .collect();
    env.iter()
        .filter_map(|(name, binding)| {
            let owner = binding.stored_place()?;
            let through_data =
                matches!(owner,Place::Element{binding,..} if data.contains(&binding));
            let through_application = matches!(owner.storage(), Place::ApplicationElement { identity, .. } if application.contains(identity));
            (names.contains(name) || through_data || through_application).then(|| name.clone())
        })
        .collect()
}


fn has_numeric_loop_control(body: &Block, seek: bool) -> bool {
    unsafe { numeric_loop_control(body.source_view().storage(), body.source_slice(), u32::from(seek)) }
}

enum LoopPlace { Stored(Place, usize), Local, Length, Element(DataProjection<'static>, usize) }

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum NumericKind { Missing, Unknown, Ordered, Assign, Reflect, Shift }


#[derive(Clone, Copy)]
#[repr(C)]
struct NumericTransfer {
    kind: NumericKind, flags: u32, low: bounds::IntegerWide, high: bounds::IntegerWide, least: bounds::IntegerWide, most: bounds::IntegerWide,
}

impl NumericTransfer {
    fn kind(kind: NumericKind, flags: u32) -> Self {
        Self { kind, flags, low: bounds::IntegerWide::default(), high: bounds::IntegerWide::default(),
            least: bounds::IntegerWide::default(), most: bounds::IntegerWide::default() }
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum NumericProofAction { None, Left, Right, Join, Retain, Shift, Reflect }

#[repr(C)]
struct NumericCombination { effect: NumericTransfer, proof: NumericProofAction }

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct NumericRange { lower: u32, upper: u32 }

impl NumericRange {
    const FULL: Self = Self { lower: 0, upper: u32::MAX };
}

impl From<&bounds::Proof> for NumericRange {
    fn from(proof: &bounds::Proof) -> Self {
        let (lower, upper) = proof.unsigned_bounds(0);
        Self { lower, upper }
    }
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct NumericIterations { present: u32, count: u64 }

#[repr(C)]
struct NumericRanges { present: u32, body: NumericRange, header: NumericRange }

#[repr(C)]
struct NumericRetention { flags: u32, proof: NumericProofAction }

#[repr(C)]
struct NumericBounds { ranges: NumericRanges, retention: NumericRetention }

#[repr(u32)]
enum NumericLimitUse { Repeat }

#[derive(Clone, Copy)]
#[allow(dead_code)]
#[repr(u32)]
enum NumericTruth { Absent, Conditional, False, True }

#[derive(Default)]
#[repr(C)]
struct NumericPathCursor { index: u64, arm: u64, phase: u32, child_binding: u32 }

#[allow(dead_code)]
#[repr(u32)]
enum NumericPathAction {
    Next, Stop, Expression, Target, Assignment, Condition,
    Yes, No, Arm, Reenter, Nested, NestedPoint, ObserveLoop, Finish,
}

#[repr(C)]
struct NumericPathStep {
    cursor: NumericPathCursor,
    action: NumericPathAction,
    statement: StmtRef,
    value: ExprRef,
    body: Slice,
    observe: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum NumericRhsAction { Unknown, Preserve, Relative, Shift, Subtract, Reflect, Value, Resize, Length }

#[repr(C)]
struct NumericRhsStep { phase: u32, action: NumericRhsAction, value: ExprRef }

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::numeric_shift"]
    fn numeric_shift(amount: u32, subtract: u32) -> NumericTransfer;
    #[link_name = "bootstrap.source_writes::numeric_identity"]
    fn numeric_identity(effect: NumericTransfer) -> bool;
    #[link_name = "bootstrap.source_writes::numeric_zero_delta"]
    fn numeric_zero_delta(effect: NumericTransfer) -> bool;
    #[link_name = "bootstrap.source_writes::numeric_then"]
    fn numeric_then(left: NumericTransfer, right: NumericTransfer) -> NumericCombination;
    #[link_name = "bootstrap.source_writes::numeric_join"]
    fn numeric_join(left: NumericTransfer, right: NumericTransfer) -> NumericCombination;
    #[link_name = "bootstrap.source_writes::numeric_nested_order"]
    fn numeric_nested_order(effect: NumericTransfer, guard: NumericRange, assigned: NumericRange) -> NumericTransfer;
    #[link_name = "bootstrap.source_writes::numeric_loop_limit"]
    fn numeric_loop_limit(limit: NumericIterations, effect: NumericTransfer, input: NumericRange, guard: NumericRange, consumer: NumericLimitUse) -> NumericIterations;
    #[link_name = "bootstrap.source_writes::numeric_loop_bounds"]
    fn numeric_loop_bounds(effect: NumericTransfer, input: NumericRange, guard: NumericRange, limit: NumericIterations) -> NumericBounds;
    #[link_name = "bootstrap.source_writes::numeric_contains_expression"]
    fn numeric_contains_expression(root: SignatureNode, selected: SignatureNode) -> bool;
    #[link_name = "bootstrap.source_writes::numeric_contains_statement"]
    fn numeric_contains_statement(root: SignatureNode, selected: SignatureNode) -> bool;
    #[link_name = "bootstrap.source_writes::numeric_loop_control"]
    fn numeric_loop_control(storage: StorageView, body: Slice, seek: u32) -> bool;
    #[link_name = "bootstrap.source_writes::numeric_path_step"]
    fn numeric_path_step(storage: StorageView, block: Slice, cursor: NumericPathCursor, truth: NumericTruth,
        reaches: u32, point: Optional<SignatureNode>, locals: &mut LoopStorage<StatementBinding>,
        outer: usize) -> NumericPathStep;
    #[link_name = "bootstrap.source_writes::numeric_rhs_step"]
    fn numeric_rhs_step(source: SignatureNode, phase: u32, accepted: u32, length: u32, same_name: u32) -> NumericRhsStep;
}


#[derive(Clone)]
enum NumericEffect {
    Transfer(NumericTransfer),
    Assign(bounds::Proof),
}

impl NumericEffect {
    fn unknown() -> Self {
        Self::Transfer(NumericTransfer::kind(NumericKind::Unknown, 0))
    }

    fn reflect(amount: u32) -> Self {
        Self::Transfer(NumericTransfer::kind(NumericKind::Reflect, amount))
    }

    fn transfer(&self) -> NumericTransfer {
        match self {
            Self::Transfer(transfer) => *transfer,
            Self::Assign(_) => NumericTransfer::kind(NumericKind::Assign, 0),
        }
    }

    fn into_proof(self) -> Option<bounds::Proof> {
        match self { Self::Assign(proof) => Some(proof), _ => None }
    }

    fn shift(amount: u32, subtract: bool) -> Self {
        Self::Transfer(unsafe { numeric_shift(amount, u32::from(subtract)) })
    }

    fn preserve() -> Self { Self::shift(0, false) }
    fn is_unknown(&self) -> bool { self.transfer().kind == NumericKind::Unknown }
    fn is_identity(&self) -> bool { unsafe { numeric_identity(self.transfer()) } }
    fn zero_delta(&self) -> bool { unsafe { numeric_zero_delta(self.transfer()) } }

    fn combine(left: Option<Self>, right: Option<Self>, combined: NumericCombination) -> Option<Self> {
        match combined.proof {
            NumericProofAction::None => Some(Self::Transfer(combined.effect)),
            NumericProofAction::Left => left,
            NumericProofAction::Right => right,
            NumericProofAction::Join => {
                let mut proof = left.unwrap().into_proof().unwrap();
                proof.join(&right.unwrap().into_proof().unwrap(), 1, None);
                Some(Self::Assign(proof))
            }
            NumericProofAction::Retain => {
                let mut proof = bounds::Proof::default();
                let flags = right.unwrap().transfer().flags;
                proof.retain_loop_bounds(&left.unwrap().into_proof().unwrap(), 0, flags & 1 != 0, flags & 2 != 0);
                Some(Self::Assign(proof))
            }
            NumericProofAction::Shift => {
                let shift = right.unwrap().transfer();
                let proof = left.unwrap().into_proof().unwrap().unsigned_shifted((shift.low, shift.high));
                Some(Self::Assign(proof))
            }
            NumericProofAction::Reflect => unreachable!(),
        }
    }

    fn then(self, other: Self) -> Self {
        let combined = unsafe { numeric_then(self.transfer(), other.transfer()) };
        Self::combine(Some(self), Some(other), combined).unwrap()
    }

    fn nested_order(effect: Option<&Self>, guard: NumericRange) -> Self {
        let transfer = transfer_path(effect);
        let assigned = match effect { Some(Self::Assign(proof)) => proof.into(), _ => NumericRange::default() };
        Self::Transfer(unsafe { numeric_nested_order(transfer, guard, assigned) })
    }
}

impl NumericIterations {
    fn include(&mut self, effect: Option<&NumericEffect>, input: &bounds::Proof, guard: NumericRange, consumer: NumericLimitUse) {
        *self = unsafe { numeric_loop_limit(*self, transfer_path(effect), input.into(), guard, consumer) };
    }

    fn is_zero(self) -> bool {
        self.present != 0 && self.count == 0
    }
}

fn retain_numeric_bounds(
    effect: Option<&NumericEffect>,
    proof: &mut bounds::Proof,
    guard: NumericRange,
    iterations: NumericIterations,
) -> (Option<((u32, u32), (u32, u32))>, bool, bool) {
    let transfer = transfer_path(effect);
    let result = unsafe { numeric_loop_bounds(transfer, (&*proof).into(), guard, iterations) };
    match result.retention.proof {
        NumericProofAction::Join => proof.join(match effect {
            Some(NumericEffect::Assign(assigned)) => assigned,
            _ => unreachable!(),
        }, 1, None),
        NumericProofAction::Reflect => proof.join(&proof.unsigned_reflected(transfer.flags), 1, None),
        _ => {}
    }
    let NumericRanges { present, body, header } = result.ranges;
    let ranges = (present != 0).then_some(((body.lower, body.upper), (header.lower, header.upper)));
    let flags = result.retention.flags;
    (ranges, flags & 1 != 0, flags & 2 != 0)
}

fn transfer_path(effect: Option<&NumericEffect>) -> NumericTransfer {
    effect.map_or_else(|| NumericTransfer::kind(NumericKind::Missing, 0), NumericEffect::transfer)
}

fn join_numeric_paths(left: Option<NumericEffect>, right: Option<NumericEffect>) -> Option<NumericEffect> {
    let joined = unsafe { numeric_join(transfer_path(left.as_ref()), transfer_path(right.as_ref())) };
    NumericEffect::combine(left, right, joined)
}
impl Builder<'_> {
    fn loop_index_operand(&self, index: &Expr, writes: &[Write]) -> Result<Option<bounds::Operand>> {
        self.query_loop_index(index, writes, true)
    }
    async fn loop_element_proof(&mut self,target:&DataProjection<'_>,component:usize,environment:&BTreeMap<String,Binding>,path:&bounds::Clause)->Result<bounds::Proof> {
        let mut result:Option<bounds::Proof>=None;
        for binding in environment.values(){for original in binding.application_resources(){
            for(scope,complete,parents)in self.application_element_scopes(&[],&target.resource,original,(path,environment)){
                let mut data=original.clone();let mut available=true;
                for fields in scope {
                    let model=unsafe { self.world.call(self.element_model(&data.ty,&data.elements,(&data.residency,&[]),self.scope.span())).await }?;
                    let Some(next)=application::model_data(Some(&model),&fields)else{available=false;break;};data=next.clone();
                }
                let proof=if available&&complete&&data.ty==target.base {
                    let model=unsafe { self.world.call(self.element_model(&data.ty,&data.elements,(&data.residency,&[]),self.scope.span())).await }?;
                    let value=self.returned_storage(&model);let mut value=self.value_component(&value,component);
                    let selected=parents.scope_element_indices(1).logical(target.index.map(|index|bounds::Condition::element_index(0,index)).unwrap_or_else(||bounds::Condition::constant(true)),false);
                    let active=selected.assume(path,true);
                    value.proof=bounds::Proof::returning(&value,environment,&active);
                    if bounds::Condition::nonzero_value(&value).truth_in(&bounds::Clause::default())==Some(true){value.proof.mark_nonzero(0);}
                    value.proof=bounds::scoped_proof(&value.ty,value.proof,&active,environment);
                    bounds::Proof::capture(&value)
                }else{bounds::Proof::default()};
                if let Some(previous)=&mut result{previous.join(&proof,1,None);}else{result=Some(proof);}
            }
        }}
        Ok(result.unwrap_or_default())
    }
    async fn retain_loop_element(&mut self,target:&DataProjection<'_>,component:usize,when:&bounds::Condition,environment:&mut BTreeMap<String,Binding>,context:(&bounds::Clause,&BTreeMap<String,Binding>),update:&impl Fn(&Value)->bounds::Proof)->Result<()> {
        for name in environment.keys().cloned().collect::<Vec<_>>(){
            let mut binding=environment[&name].clone();
            for at in 0..application::binding_element_count(&binding){
                let Some(root)=application::binding_element_data_mut(&mut binding,at)else{continue;};
                for(scope,complete,parents)in self.application_element_scopes(&[],&target.resource,root,context){
                    if !complete{continue;}
                    let selected=parents.scope_element_indices(1).logical(target.index.map(|index|bounds::Condition::element_index(0,index)).unwrap_or_else(||bounds::Condition::constant(true)),false).logical(when.clone(),false);
                    let mut data=Some(&mut *root);
                    for fields in scope{data=match data{Some(data)=>{unsafe { self.world.call(self.expand_current_element_facts(data)).await }?;application::model_data_mut(data.elements.known_mut(),&fields)},None=>None};}
                    let Some(data)=data else{continue;};
                    if data.ty!=target.base{continue;}
                    unsafe { self.world.call(self.expand_current_element_facts(data)).await }?;
                    if let Some(value)=data.elements.known_mut().and_then(returns::Returned::view_value_mut){
                        let previous=self.value_component(value,component);
                        let mut next=update(&previous);next.join_condition(&bounds::Proof::capture(&previous),1,Some(&selected));value.proof.assign(&[component],value.regs.len(),next);
                    }
                }
            }
            environment.insert(name,binding);
        }
        Ok(())
    }
    async fn numeric_write(&self, write: &Write, name: &str, target: &LoopPlace, writes: &[Write]) -> Result<bool> {
        if matches!(write,Write::Move{..}){return Ok(false);}
        if matches!(target,LoopPlace::Local) {
            return Ok(match write {
                Write::Position{place,..}=>root_name(place).is_none_or(|root|root==name),
                _=>true,
            });
        }
        if let LoopPlace::Element(target,component)=target {
            fn overlaps(a:&view::Borrow,b:&view::Borrow,path:&bounds::Clause)->bool {
                a.unresolved()||b.unresolved()
                    ||a.sources.entries().any(|(source,when)|b.overlaps_source(source,&bounds::Clause::both(path,&when)))
                    ||a.inputs.iter().any(|input|{
                        let when = bounds::Clause::both(&a.inputs.when(input), &b.inputs.when(input));
                        when == bounds::Clause::default() || when.overlaps(path)
                    })
                    ||a.calls.entries().any(|(call,when)|bounds::Clause::both(path,&when).overlaps(&b.calls.when(call)))
            }
            fn ancestors(resource:&view::Borrow,write:&DataProjection<'_>,path:&bounds::Clause)->bool {
                resource.sources.entries().any(|(source,when)|{
                    let active=bounds::Clause::both(path,&when);
                    match source {
                        view::Source::Element{parent,fields,index}=>{
                            if overlaps(parent,&write.resource,&active)&&index.zip(write.index).is_none_or(|(a,b)|a.overlaps(bounds::Selector::Direct(b),&active)){
                                let(mut offset,mut ty)=(0,&write.base);
                                for field in fields {let(word,next)=ty.aggregate_part(*field);offset+=word;ty=next;}
                                if write.value.1.iter().flatten().any(|part|{let(scalar,word)=write.base.components[*part];word<offset+ty.size&&offset<word+scalar.size()}){return true;}
                            }
                            ancestors(parent,write,&active)
                        },
                        view::Source::Projection{parent,..}=>overlaps(parent,&write.resource,&active)||ancestors(parent,write,&active),
                        _=>false,
                    }
                })
            }
            if let Write::Memory{borrow,..}=write {
                if !borrow.inputs.is_empty()||!borrow.calls.is_empty()||borrow.unresolved()||target.resource.unresolved(){return Ok(true);}
                let(scalar,word)=target.base.components[*component];
                for(source,when)in borrow.sources.entries(){
                    let active=bounds::Clause::both(&self.path,&when);if !active.possible(){continue;}
                    let view::Source::Position(origin)=source else{if matches!(source,view::Source::Inactive){continue;}return Ok(true);};
                    if !origin.writable{continue;}
                    match &origin.root {
                        address::Root::Resource{borrow,index}|address::Root::Dataset{borrow,index}
                            if origin.base==address::Layout::of(&target.base)
                                &&borrow.restricted(&active)==target.resource.restricted(&active)=>{
                            if target.index.zip(*index).is_some_and(|(a,b)|!bounds::Condition::index_equal(a,b).assume(&active,true).possible()){continue;}
                            if origin.layout.parts.iter().zip(origin.words.iter()).any(|((written,_),at)|word<*at+written.size()&&*at<word+scalar.size()){return Ok(true);}
                        },
                        address::Root::Local{..}=>{
                            let Some(positions)=origin.memory_positions(&active)else{return Ok(true);};
                            let mut matched=false;
                            for binding in self.env.values() {
                                let conflict = view::visit_data_paths(binding, |path, data, _| {
                                    if self.application_element_scopes(&[], &target.resource, data, (&active, &self.env)).is_empty() {
                                        return ControlFlow::Continue(());
                                    }
                                    if data.ownership != application::Ownership::Owned {
                                        return ControlFlow::Break(());
                                    }
                                    let descriptor = match binding {
                                        Binding::ApplicationData(data) => data.place.clone(),
                                        _ => binding.stored_place(),
                                    };
                                    if let Some(mut descriptor) = descriptor {
                                        for &field in path {
                                            if descriptor.ty().has_variants() {
                                                return ControlFlow::Break(());
                                            }
                                            let (offset, ty) = descriptor.ty().aggregate_part(field);
                                            let components = ty.components.iter().map(|(_, at)| {
                                                descriptor.ty().components.iter().position(|(_, word)| *word == offset + at).unwrap()
                                            }).collect::<Vec<_>>();
                                            let projected = ty.clone();
                                            descriptor = descriptor.project(projected, &components);
                                        }
                                        if !self.address_write_components(&positions, &descriptor).is_empty() {
                                            return ControlFlow::Break(());
                                        }
                                    }
                                    // Register descriptors have no local slots for this address to write.
                                    matched = true;
                                    ControlFlow::Continue(())
                                });
                                if conflict.is_break() { return Ok(true); }
                            }
                            if !matched{return Ok(true);}
                        },
                        _=>return Ok(true),
                    }
                }
                return Ok(false);
            }
            let Write::Position{place,contents,iterator,local_value,..}=write else{return Ok(true);};
            if *local_value{return Ok(false);}
            let root=place_root(place);
            if root.is_address()||iterator.is_some(){return Ok(true);}
            if *contents{return Ok(self.written_application_data(place).is_none_or(|(data,..)|overlaps(&target.resource.owners(),&view::resource_borrow(data),&self.path)));}
            if let Some((written,_,_))=unsafe { self.world.call(self.loop_write_projection(place,&async |index,_|self.loop_index_operand(index,writes).map(|index|(index,None)))).await }? {
                if ancestors(&target.resource,&written,&self.path){return Ok(true);}
                if !overlaps(&target.resource,&written.resource,&self.path){return Ok(false);}
                if target.index.zip(written.index).is_some_and(|(a,b)|!bounds::Condition::index_equal(a,b).assume(&self.path,true).possible()){return Ok(false);}
                if target.base!=written.base{return Ok(true);}
                let(scalar,word)=target.base.components[*component];
                return Ok(written.value.1.iter().flatten().any(|part|{let(other,at)=written.base.components[*part];word<at+other.size()&&at<word+scalar.size()}));
            }
            let Some(root)=root.name()else{return Ok(true);};let Some(binding)=self.env.get(root)else{return Ok(true);};let Some(owner)=binding.stored_place()else{return Ok(true);};
            let Some((_,parts))=unsafe { self.world.call(self.written_projection(place,root,&owner,None,writes)).await }?else{return Ok(true);};
            for data in binding.application_resources(){
                if !self.application_element_scopes(&[],&target.resource,data,(&self.path,&self.env)).is_empty()
                    && let Some(descriptor)=&data.place {
                    let changed=self.address_write_components(&self.positions(descriptor),&owner);
                    if parts.iter().flatten().any(|component|changed.contains(component)){return Ok(true);}
                }
            }
            let(scalar,word)=target.base.components[*component];let origin=address::Origin{root:address::Root::Resource{borrow:target.resource.clone(),index:target.index},layout:address::Layout{size:scalar.size(),align:scalar.size(),parts:vec![(scalar,0)].into()},base:address::Layout::of(&target.base),words:vec![word].into(),positions:Default::default(),writable:true,initialized:vec![false].into()};
            let borrow=view::Borrow::source(view::Source::Position(Arc::new(origin)));let changed=self.memory_effect_components(Self::address_write_effect(&borrow).as_ref(), &owner, false);
            return Ok(parts.iter().flatten().any(|component|changed.contains(component)));
        }
        let LoopPlace::Stored(owner,component)=target else {
            return Ok(matches!(write,Write::Position{contents:false,place,..}if matches!(place.kind(),ExprKind::Name(bound)if bound==name)));
        };
        let component=*component;
        if matches!(write,Write::Memory{..}){return Ok(self.memory_effect_components(write.memory_effect(), owner, false).contains(&component));}
        let Write::Position{place,contents,iterator,..}=write else{return Ok(true);};
        let projection = if *contents { self.application_write_projection(place, owner) }
            else { unsafe { self.world.call(self.written_projection(place, name, owner, iterator.as_ref().map(|(name,index)|(name.as_str(),index)), writes)).await }? };
        Ok(projection.is_some_and(|(_,parts)|parts.iter().any(|part|part.contains(&component))))
    }
    async fn numeric_expression_effect(&self, expr: &Expr, name: &str, target: &LoopPlace, writes: &[Write]) -> Result<NumericEffect> {
        for write in writes.iter().filter(|write|match write {
            Write::External{call,..}|Write::Memory{call,..}|Write::Generator(FactoryWrite { source: call, .. })=>contains_expression(expr,call),
            Write::Position{call,..}=>call.as_ref().is_some_and(|call|contains_expression(expr,call)),
            Write::Move{..}=>false,
        }) {
            if unsafe { self.world.call(self.numeric_write(write,name,target,writes)).await }? { return Ok(NumericEffect::unknown()); }
        }
        Ok(NumericEffect::preserve())
    }

    async fn numeric_assigned_value(&self, rhs: &Expr, writes: &[Write], absolute: bool) -> Result<NumericEffect> {
        let value = if let Some(value) = self.constant_index(rhs, writes)? {
            bounds::Proof::unsigned(value, value)
        } else if absolute && let ExprKind::Name(source) = rhs.kind() {
            match self.env.get(source) {
                Some(Binding::Value(value)) if value.ty == Ty::scalar(Scalar::U32) => bounds::Proof::capture(value),
                Some(Binding::Owned(value)) if value.place.ty() == &Ty::scalar(Scalar::U32) => {
                    let place = LoopPlace::Stored(value.place.clone(), 0);
                    for write in writes {
                        if unsafe { self.world.call(self.numeric_write(write, source, &place, writes)).await }? {
                            return Ok(NumericEffect::unknown());
                        }
                    }
                    value.proof.clone()
                }
                _ => return Ok(NumericEffect::unknown()),
            }
        } else {
            return Ok(NumericEffect::unknown());
        };
        Ok(NumericEffect::Assign(value))
    }

    async fn numeric_assignment_effect(
        &self, statement: &Stmt, name: &str, target: &LoopPlace, writes: &[Write], absolute: bool,
        scope: &Scope<'_, '_>,
    ) -> Result<NumericEffect> {
        let StmtKind::Assign(lhs, _, rhs) = statement.kind() else { unreachable!() };
        if matches!(target, LoopPlace::Element(..))
            && let Some(local) = unsafe { self.world.call(scope.local_value_write(&lhs)).await }? {
            return Ok(if local { NumericEffect::preserve() } else { NumericEffect::unknown() });
        }
        let length = matches!(target, LoopPlace::Length);
        let projection = match target {
            LoopPlace::Length => {
                if !matches!(lhs.kind(), ExprKind::Name(bound) if bound == name)
                    || scope.has_binding(name,scope.bindings.len()) {
                    return Ok(NumericEffect::preserve());
                }
                None
            }
            LoopPlace::Local => {
                match place_root(&lhs) {
                    PlaceRoot::Address => return Ok(NumericEffect::unknown()),
                    PlaceRoot::Name(root) if root == name => {}
                    _ => return Ok(NumericEffect::preserve()),
                }
                if !matches!(lhs.kind(), ExprKind::Name(bound) if bound == name)
                    || unsafe { self.world.call(scope.named(name, lhs.span())).await }? != Some(Ty::scalar(Scalar::U32)) {
                    return Ok(NumericEffect::unknown());
                }
                Some((Ty::scalar(Scalar::U32), vec![vec![0]], 0))
            }
            LoopPlace::Stored(owner, component) => {
                let Some((ty, parts)) = unsafe { self.world.call(self.written_projection(&lhs, name, owner, None, writes)).await }?
                    else { return Ok(NumericEffect::preserve()); };
                Some((ty, parts, *component))
            }
            LoopPlace::Element(expected, component) => {
                let written = Write::Position { place: lhs.clone(), call: None, contents: false,
                    iterator: None, when: WriteCondition::default(), local_value: false };
                if !unsafe { self.world.call(self.numeric_write(&written, name, target, writes)).await }? {
                    return Ok(NumericEffect::preserve());
                }
                let Some((actual, _, _)) = unsafe { self.world.call(self.loop_write_projection(&lhs,
                    &async |index, _| self.loop_index_operand(index, writes).map(|index| (index, None)))).await }?
                    else { return Ok(NumericEffect::unknown()); };
                if expected.base != actual.base || expected.resource.restricted(&self.path) != actual.resource.restricted(&self.path)
                    || !expected.index.zip(actual.index).is_some_and(|(a, b)|
                        bounds::Condition::index_equal(a, b).truth_in(&self.path) == Some(true)) {
                    return Ok(NumericEffect::unknown());
                }
                Some((actual.value.0, actual.value.1, *component))
            }
        };
        if let Some((_, parts, component)) = &projection {
            if !parts.iter().any(|part| part.contains(component)) { return Ok(NumericEffect::preserve()); }
            // A possible location is not necessarily the position selected by this write.
            if place_root(&lhs).is_address() || parts.iter().any(|part| part.contains(component) && part.len() != 1) {
                return Ok(NumericEffect::unknown());
            }
        }
        let source = statement.signature_node();
        let same_name = u32::from(matches!(rhs.kind(), ExprKind::Name(source) if source == name));
        let mut phase = 0;
        let mut accepted = false;
        loop {
            let step = unsafe { numeric_rhs_step(source, phase, u32::from(accepted), u32::from(length), same_name) };
            phase = step.phase;
            let value: Expr = statement.child(step.value.offset);
            match step.action {
                NumericRhsAction::Unknown => return Ok(NumericEffect::unknown()),
                NumericRhsAction::Preserve => return Ok(NumericEffect::preserve()),
                NumericRhsAction::Relative => {
                    let (ty, parts, _) = projection.as_ref().unwrap();
                    accepted = match target {
                        LoopPlace::Local => matches!(value.kind(), ExprKind::Name(bound) if bound == name),
                        LoopPlace::Stored(owner, _) => unsafe {
                            self.world.call(self.written_projection(&value, name, owner, None, writes)).await
                        }?.is_some_and(|(source, selected)| source == *ty && selected == *parts),
                        LoopPlace::Element(expected, _) => unsafe {
                            self.world.call(self.loop_write_projection(&value,
                                &async |index, _| self.loop_index_operand(index, writes).map(|index| (index, None)))).await
                        }?.is_some_and(|(actual, _, _)| actual.base == expected.base
                            && actual.resource.restricted(&self.path) == expected.resource.restricted(&self.path)
                            && actual.index.zip(expected.index).is_some_and(|(a, b)|
                                bounds::Condition::index_equal(a, b).truth_in(&self.path) == Some(true))
                            && actual.value.0 == *ty && actual.value.1 == *parts),
                        LoopPlace::Length => unreachable!(),
                    };
                }
                NumericRhsAction::Shift | NumericRhsAction::Subtract | NumericRhsAction::Reflect => {
                    let Some(amount) = self.constant_index(&value, writes)? else { return Ok(NumericEffect::unknown()); };
                    return Ok(match step.action {
                        NumericRhsAction::Reflect => NumericEffect::reflect(amount),
                        NumericRhsAction::Subtract => NumericEffect::shift(amount, true),
                        _ => NumericEffect::shift(amount, false),
                    });
                }
                NumericRhsAction::Resize => {
                    accepted = unsafe { self.world.call(scope.named("resize", value.span())).await }?.is_none()
                        && scope.world.resolve("resize", scope.lexical.module(), scope.lexical.imports(), true).is_missing();
                }
                NumericRhsAction::Length => {
                    if matches!(value.kind(), ExprKind::Name(source) if scope.has_binding(source,scope.bindings.len())) {
                        return Ok(NumericEffect::unknown());
                    }
                    return unsafe { self.world.call(self.numeric_assigned_value(&value, writes, absolute)).await };
                }
                NumericRhsAction::Value => {
                    return unsafe { self.world.call(self.numeric_assigned_value(&value, writes, absolute)).await };
                }
            }
        }
    }

    async fn numeric_loop_paths(
        &self, body: &Block, mut next: Option<NumericEffect>, continues: &mut Option<NumericEffect>, name: &str,
        target: &LoopPlace, writes: &[Write], absolute: bool, scope: &mut Scope<'_, '_>,
        path: &bounds::Clause, point: Option<&Expr>, observed: &mut Option<NumericEffect>,
    ) -> Result<Option<NumericEffect>> {
        let outer = scope.bindings.len();
        let view = body.source_view();
        let storage = view.storage();
        let selected = Optional { present: u32::from(point.is_some()),
            value: point.map_or(SignatureNode { storage, offset: 0 }, Expr::signature_node) };
        let mut cursor = NumericPathCursor::default();
        let mut truth = NumericTruth::Absent;
        let mut condition = bounds::Condition::default();
        let mut branches = None;
        let mut nested = None;
        loop {
            let step = unsafe { numeric_path_step(storage, body.source_slice(), cursor, truth,
                u32::from(next.is_some()), selected, &mut scope.bindings, outer) };
            cursor = step.cursor;
            let statement = || -> Stmt { view.node(step.statement.offset) };
            let child = || view.node(step.value.offset);
            let block = || view.list(step.body);
            match step.action {
                NumericPathAction::Next => {
                    if let Some(joined) = branches.take() {
                        next = joined;
                        condition = bounds::Condition::default();
                    }
                    if let Some(nested) = nested.take() { next = next.map(|next| next.then(nested)); }
                    truth = NumericTruth::Absent;
                }
                NumericPathAction::Finish => break,
                NumericPathAction::Stop => {
                    next = None;
                    break;
                }
                NumericPathAction::ObserveLoop => {
                    *observed = join_numeric_paths(observed.take(), next.take());
                    break;
                }
                NumericPathAction::Expression | NumericPathAction::Target => {
                    let expr = child();
                    let effect = unsafe { self.world.call(self.numeric_expression_effect(&expr, name, target, writes)).await }?;
                    if matches!(step.action, NumericPathAction::Target) {
                        next = next.map(|next| next.then(effect));
                        if point.is_some_and(|point|expr.same_node(point)) {
                            *observed = join_numeric_paths(observed.take(), next.clone());
                        }
                    } else {
                        if step.observe == 1 && effect.zero_delta()
                            && point.is_some_and(|point|contains_expression(&expr, point)) {
                            *observed = join_numeric_paths(observed.take(), next.clone());
                        }
                        next = next.map(|next| next.then(effect));
                        if step.observe == 2 { branches = Some(None); }
                    }
                }
                NumericPathAction::Assignment => {
                    let effect = unsafe { self.world.call(self.numeric_assignment_effect(&statement(), name, target, writes, absolute, scope)).await }?;
                    next = next.map(|next| next.then(effect));
                }
                NumericPathAction::Condition => {
                    condition = unsafe { self.world.call(scope.writes_expression(&child(),
                        &mut async |_: Write| Ok(()), match target {
                            LoopPlace::Element(target, _) => Some((target, path)), _ => None,
                        }, Access::Value, None)).await }?.into_condition().unwrap_or_default();
                    truth = match condition.truth_in(path) {
                        Some(false) => NumericTruth::False,
                        Some(true) => NumericTruth::True,
                        None => NumericTruth::Conditional,
                    };
                    branches = Some(None);
                }
                NumericPathAction::Yes | NumericPathAction::No | NumericPathAction::Arm => {
                    let branch_path;
                    let path = match step.action {
                        NumericPathAction::Yes | NumericPathAction::No => {
                            branch_path = condition.assume(path, matches!(step.action, NumericPathAction::Yes));
                            &branch_path
                        }
                        _ => path,
                    };
                    let branch = unsafe { self.world.call(self.numeric_loop_paths(&block(), next.clone(),
                        continues, name, target, writes, absolute, scope, path, point, observed)).await }?;
                    branches = Some(join_numeric_paths(branches.take().unwrap(), branch));
                }
                NumericPathAction::Reenter => {
                    *continues = join_numeric_paths(continues.take(), next.take());
                    break;
                }
                NumericPathAction::Nested => {
                    let statement = statement();
                    let mut changed = false;
                    for write in writes.iter().filter(|write| contains_statement(&statement, match write {
                        Write::External { call, .. } | Write::Memory { call, .. } | Write::Generator(FactoryWrite { source: call, .. }) => call,
                        Write::Position { call, place, .. } => call.as_ref().unwrap_or(place),
                        Write::Move { place, .. } => place,
                    })) {
                        if unsafe { self.world.call(self.numeric_write(write, name, target, writes)).await }? {
                            changed = true;
                            break;
                        }
                    }
                    if !changed {
                        nested = Some(NumericEffect::preserve());
                    } else if step.observe != 0 {
                        let condition = child();
                        let body = block();
                        nested = Some(NumericEffect::unknown());
                        if unsafe { self.world.call(scope.named(name, condition.span())).await }? == Some(Ty::scalar(Scalar::U32))
                            && !has_numeric_loop_control(&body, false) && !has_numeric_loop_control(&body, true)
                            && unsafe { self.world.call(self.numeric_expression_effect(&condition, name, target, writes)).await }?.is_identity() {
                            let guard = unsafe { self.world.call(scope.ordinal_range(&condition, scope.bindings.len(), name)).await }?;
                            let mut nested_scope = scope.fork_bindings(scope.bindings.len());
                            let mut reentries = None;
                            let effect = unsafe { self.world.call(self.numeric_loop_paths(&body, Some(NumericEffect::preserve()),
                                &mut reentries, name, target, writes, absolute, &mut nested_scope, path, None,
                                &mut None)).await }?;
                            let joined = join_numeric_paths(effect, reentries);
                            nested = Some(NumericEffect::nested_order(joined.as_ref(), guard));
                        }
                    } else {
                        nested = Some(NumericEffect::unknown());
                    }
                }
                NumericPathAction::NestedPoint => {
                    unsafe { self.world.call(self.numeric_loop_paths(&block(), next.clone().map(|next| next.then(nested.clone().unwrap())),
                        &mut None, name, target, writes, absolute, scope, path, point, observed)).await }?;
                }
            }
        }
        Ok(next)
    }
    async fn prepare_loop_scalar_headers(&mut self,condition:&Expr,body:&Block,writes:&[Write],effect:&LoopWrites)->Result<Vec<(String,(u32,u32))>> {
        let candidates=self.env.iter().filter_map(|(name,binding)|match binding {
            Binding::Owned(owner)if owner.place.ty()==&Ty::scalar(Scalar::U32)
                &&matches!(owner.place.storage(),Place::Local(..)|Place::Reference{..})=>Some((name.clone(),owner.place.clone(),owner.proof.clone())),
            _=>None,
        }).collect::<Vec<_>>();
        let mut retained=Vec::new();
        let mut iterations = NumericIterations::default();
        for(name,owner,input)in candidates {
            let target=LoopPlace::Stored(owner,0);let mut changed=false;
            for write in writes{if unsafe { self.world.call(self.numeric_write(write,&name,&target,writes)).await }?{changed=true;break;}}
            if !changed{continue;}
            let mut scope=Scope::current(self,body.source_view());scope.writes=Some(effect);
            let pure=unsafe { self.world.call(self.numeric_expression_effect(condition,&name,&target,writes)).await }?.is_identity();
            let guard=if pure {
                unsafe { self.world.call(scope.ordinal_range(condition, 0, &name)).await }?
            } else {
                NumericRange::FULL
            };
            let mut continues=None;
            let next=if pure{unsafe { self.world.call(self.numeric_loop_paths(body,Some(NumericEffect::preserve()),&mut continues,&name,&target,writes,!has_numeric_loop_control(body,true),&mut scope,&bounds::Clause::default(),None,&mut None)).await }?}else{Some(NumericEffect::unknown())};
            let transfer = join_numeric_paths(next, continues);
            iterations.include(transfer.as_ref(), &input, guard, NumericLimitUse::Repeat);
            retained.push((name, input, guard, transfer));
        }
        let mut body_bounds=Vec::new();
        for(name,mut input,guard,transfer)in retained {
            let identity=transfer.as_ref().is_none_or(NumericEffect::is_identity);
            let (bounded, lower, upper) = retain_numeric_bounds(transfer.as_ref(), &mut input, guard, iterations);
            if let Some(Binding::Owned(owner))=self.env.get_mut(&name) {
            owner.uniform=false;
            if !identity {
                owner.proof.forget_value(&[0],1);
                let context=self.loop_contexts.last_mut().unwrap();
                if context.view_scope.is_some()&&context.entry.env.contains_key(&name)
                    &&let Place::Local(_,slots,..)=owner.place.storage()
                    &&!effect.locals.contains(&slots[0]) {
                    let id=context.value_input(&name,None,0,Scalar::U32);
                    owner.proof=std::mem::take(&mut owner.proof).with_component_identity(0,id);
                }
                owner.proof.retain_loop_bounds(&input,0,lower,upper);
            }
            if let Some((body,header))=bounded {
                owner.proof.retain_loop_bounds(&bounds::Proof::unsigned(header.0,header.1),0,true,true);
                body_bounds.push((name,body));
            }
            }
        }
        Ok(body_bounds)
    }
    pub(super) async fn retain_loop_bounds(&mut self, condition:Option<&Expr>, body:&Block, initial:&BTreeMap<String,Binding>, header:&mut BTreeMap<String,Binding>)->Result<bool> {
        let mut writes=Vec::new();unsafe { self.world.call(statement_writes(self,body,&mut async |write: Write|{writes.push(write);Ok(())})).await }?;if let Some(condition)=condition {unsafe { self.world.call(expression_writes(self,condition,&mut async |write: Write|{writes.push(write);Ok(())})).await }?;}
        let places=writes.iter().filter_map(|write|match write{Write::Position{place,contents:false,iterator:None,..}=>Some(place.clone()),_=>None}).collect::<Vec<_>>();
        let writes=unsafe { self.world.call(self.normalize_writes(writes)).await }?;
        let mut elements=Vec::<DataProjection<'static>>::new();
        for place in places{
            if let Some((projection,_,_))=unsafe { self.world.call(self.loop_write_projection(&place,&async |index,_|self.loop_index_operand(index,&writes).map(|index|(index,None)))).await }?{
                elements.push(DataProjection{data:None,resource:projection.resource,base:projection.base,access:projection.access,index:projection.index,value:projection.value});
            }
        }
        let context=self.loop_contexts.last().unwrap();let entry_path=context.entry.path.clone();
        let empty=context.control_source.test.as_ref().unwrap().at_call(&context.control_source.bindings(&context.entry)).negate();
        let mut candidates=Vec::new();
        for(name,binding)in initial {
            let length;let(owner,proof)=match binding {
                Binding::Owned(owner)=>{
                    if condition.is_some()&&owner.place.ty()==&Ty::scalar(Scalar::U32)
                        &&matches!(owner.place.storage(),Place::Local(..)|Place::Reference{..}) {continue;}
                    (Some(owner.place.clone()),&owner.proof)
                },
                Binding::OwnedValue(owner)=>{let Some(place)=owner.place()else{continue};(Some(place),&owner.value.proof)},
                Binding::ApplicationData(data)=>{length=bounds::Proof::capture(&data.length);(None,&length)},_=>continue,
            };
            let components=match &owner{Some(owner)if matches!(owner.storage(),Place::Local(..)|Place::Reference{..})=>owner.ty().components.as_slice(),Some(_)=>continue,None=>&[(Scalar::U32,0)]};
            let guard=match self.env.get(name){Some(Binding::Owned(value))=>&value.proof,Some(Binding::OwnedValue(value))=>&value.value.proof,Some(Binding::ApplicationData(data))=>&data.length.proof,_=>continue};
            for(component,(scalar,_))in components.iter().enumerate(){if *scalar==Scalar::U32{
                let target=match &owner{Some(owner)=>LoopPlace::Stored(owner.clone(),component),None=>LoopPlace::Length};
                candidates.push((name.clone(),target,proof.project(&[component],components.len()),Some(guard.project(&[component],components.len()))));
            }}
        }
        for projection in elements {
            for component in projection.value.1.iter().flatten().copied().collect::<BTreeSet<_>>(){
                if candidates.iter().any(|(_,target,_,_)|matches!(target,LoopPlace::Element(other,at)if *at==component&&other.base==projection.base&&other.resource==projection.resource&&other.index==projection.index)){continue;}
                let input=unsafe { self.world.call(self.loop_element_proof(&projection,component,initial,&entry_path)).await }?;
                let guard=if projection.base.components[component].0==Scalar::U32{Some(unsafe { self.world.call(self.loop_element_proof(&projection,component,header,&self.path.clone())).await }?)}else{None};
                let selected=DataProjection{data:None,resource:projection.resource.clone(),base:projection.base.clone(),access:projection.access,index:projection.index,value:projection.value.clone()};
                candidates.push((String::new(),LoopPlace::Element(selected,component),input,guard));
            }
        }
        let mut retained=Vec::new();
        let mut iterations = NumericIterations::default();
        for(name,target,mut input,guard)in candidates {
            let mut written=false;for write in &writes{if unsafe { self.world.call(self.numeric_write(write,&name,&target,&writes)).await }?{written=true;break;}}
            if !written{continue;}
            if let Some(condition)=condition&&unsafe { self.world.call(self.numeric_expression_effect(condition,&name,&target,&writes)).await }?.is_unknown(){continue;}
            if let LoopPlace::Element(element,component)=&target {
                unsafe { self.world.call(self.retain_loop_element(element,*component,&empty,header,(&entry_path,initial),&|_|input.clone())).await }?;
            }
            let Some(guard)=guard else{continue;};
            if let Some(identity)=input.known_identity(0){let mut domains=input.domains(0).into_owned();domains.insert(IndexDomain::Upper(identity,0));input=input.with_domains(domains);}
            let mut scope=Scope::current(self,body.source_view());scope.writes=Some(&self.loop_contexts.last().unwrap().writes);
            let mut continues=None;let next=unsafe { self.world.call(self.numeric_loop_paths(body,Some(NumericEffect::preserve()),&mut continues,&name,&target,&writes,!has_numeric_loop_control(body,true),&mut scope,&bounds::Clause::default(),None,&mut None)).await }?;
            let transfer = join_numeric_paths(next, continues);
            let guard = NumericRange::from(&guard);
            iterations.include(transfer.as_ref(), &input, guard, NumericLimitUse::Repeat);
            retained.push((name, target, input, guard, transfer));
        }
        for(name,target,mut proof,guard,effect)in retained {
            let (bounded, lower, upper) = retain_numeric_bounds(effect.as_ref(), &mut proof, guard, iterations);
            if !lower&&!upper&&bounded.is_none(){continue;}
            if let LoopPlace::Element(target,component)=target {
                if target.index.is_none(){continue;}
                let retain=|previous:&Value,range:Option<(u32,u32)>|{let mut value=previous.clone();value.proof.retain_loop_bounds(&proof,0,lower,upper);if let Some((low,high))=range{value.proof.retain_loop_bounds(&bounds::Proof::unsigned(low,high),0,true,true);}bounds::Proof::capture(&value)};
                let mut environment=self.env.clone();unsafe { self.world.call(self.retain_loop_element(&target,component,&bounds::Condition::constant(true),&mut environment,(&entry_path,initial),&|value|retain(value,bounded.map(|ranges|ranges.0)))).await }?;self.env=environment;
                unsafe { self.world.call(self.retain_loop_element(&target,component,&bounds::Condition::constant(true),header,(&entry_path,initial),&|value|retain(value,bounded.map(|ranges|ranges.1)))).await }?;
            }else{for(environment,range)in [(&mut self.env,bounded.map(|ranges|ranges.0)),(&mut *header,bounded.map(|ranges|ranges.1))]{
                let Some(binding)=environment.get_mut(&name)else{continue;};
                let current=match &target{
                    LoopPlace::Stored(_,component)=>binding.proof_storage().map(|(proof,_,_)|(proof,*component)),
                    LoopPlace::Length=>if let Binding::ApplicationData(data)=binding{Some((&mut data.length.proof,0))}else{None},
                    LoopPlace::Element(..)|LoopPlace::Local=>None,
                };
                if let Some((current,component))=current{
                    current.retain_loop_bounds(&proof,component,lower,upper);
                    if let Some((low,high))=range{current.retain_loop_bounds(&bounds::Proof::unsigned(low,high),component,true,true);}
                }
            }}
        }
        unsafe { self.world.call(self.retain_loop_ownership(&writes,condition,body,header)).await }?;
        Ok(!iterations.is_zero())
    }
    async fn retain_loop_ownership(&mut self,writes:&[Write],condition:Option<&Expr>,body:&Block,header:&mut BTreeMap<String,Binding>)->Result<()> {
        use owned_presence::Presence;use ownership::ApplicationIndex;use returns::Returned;
        fn index(proof:&bounds::Proof)->Option<ApplicationIndex>{
            if let Some(bits)=proof.known_value(&Ty::scalar(Scalar::U32)){return Some(ApplicationIndex::Constant(bits[0] as u32));}
            match proof.known_identity(0){Some(ValueIdentity::Register(reg))=>Some(ApplicationIndex::Value(ValueIdentity::Register(reg),reg)),_=>None}
        }
        // The mask follows actual already-evaluated inputs. It introduces no new runtime value.
        let context=self.loop_contexts.last().unwrap();let initial=context.control_source.bindings(&context.entry);let mut changes=Vec::new();
        for effect in writes{
            let Write::Move{place,..}=effect else{continue;};
            let point=std::cell::Cell::new(None::<Expr>);
            let Some((projection,_,_))=unsafe { self.world.call(self.loop_write_projection(place,&async |at,dataset|{
                if dataset{point.set(Some(at.clone()));}
                let operand=match at.kind(){ExprKind::Name(name)=>match self.env.get(name){Some(Binding::Owned(value))if value.place.ty()==&Ty::scalar(Scalar::U32)=>value.proof.known_identity(0).map(bounds::Operand::Value),_=>self.loop_index_operand(at,writes)?},_=>self.loop_index_operand(at,writes)?};
                Ok((operand,None))
            })).await }?else{continue;};
            let(Some(data),Some(bounds::Operand::Value(id)))=(projection.data,projection.index)else{continue;};
            let Some(begin)=initial.get(&id).and_then(index)else{continue;};
            let Some(view_contracts::ControlInput::Value{name,contents:None,component})=context.control_source.inputs.get(&id)else{continue;};
            let cursor=if let Some(cursor)=context.control_source.cursor.as_ref().filter(|cursor|cursor.identity()==id){ApplicationIndex::Value(id,cursor.regs[0])}
                else{
                    let Some(Binding::Owned(value))=self.env.get(name)else{continue;};
                    let Place::Local(_,slots,..)=value.place.storage()else{continue;};
                    let Some(reg)=self.code.iter().rev().find_map(|instruction|match instruction.kind{
                        InstKind::LoadLocal(reg,slot)if slot==slots[*component]=>Some(reg),_=>None,
                    })else{continue;};
                    ApplicationIndex::Value(id,reg)
                };
            let target=if context.control_source.cursor.is_some(){LoopPlace::Local}else{match self.env.get(name){Some(Binding::Owned(value))=>LoopPlace::Stored(value.place.clone(),*component),_=>continue}};
            if let Some(condition)=condition{
                if !unsafe { self.world.call(self.numeric_expression_effect(condition,name,&target,writes)).await }?.zero_delta(){continue;}
            }
            let point=point.take();let point=point.as_ref().unwrap_or(place);
            let mut scope=Scope::current(self,body.source_view());scope.writes=Some(&context.writes);let mut observed=None;
            let point_writes=if context.control_source.cursor.is_some(){&[][..]}else{writes};
            unsafe { self.world.call(self.numeric_loop_paths(body,Some(NumericEffect::preserve()),&mut None,name,&target,point_writes,false,&mut scope,&bounds::Clause::default(),Some(point),&mut observed)).await }?;
            if !observed.as_ref().is_some_and(NumericEffect::is_identity){continue;}
            if data.place.as_ref().is_some_and(|place|matches!(place.storage(),Place::Local(_,slots,..)if slots.iter().any(|slot|context.writes.locals.contains(slot)))){continue;}
            let mut components=projection.value.1.iter().flatten().copied().collect::<BTreeSet<_>>();
            for write in writes{if let Write::Position{place,..}=write{
                if let Some((written,_,_))=unsafe { self.world.call(self.loop_write_projection(place,&async |at,_|self.loop_index_operand(at,writes).map(|at|(at,None)))).await }?
                    &&written.data.is_some_and(|other|other.root.identity()==data.root.identity())&&written.base==projection.base {
                    for component in written.value.1.iter().flatten(){components.remove(component);}
                }
            }}
            if components.is_empty(){continue;}
            let mut selected = None;
            for (name, binding) in &self.env {
                let duplicate = view::visit_data_paths(binding, |path, owner, _| {
                    if owner.root.identity() == data.root.identity()
                        && self.resolve_ownership(&owner.ownership, None) == application::Ownership::Owned
                    {
                        if selected.is_some() { return ControlFlow::Break(()); }
                        selected = Some((name, path.to_vec()));
                    }
                    ControlFlow::Continue(())
                });
                if duplicate.is_break() {
                    selected = None;
                    break;
                }
            }
            let Some((name, path)) = selected else { continue; };
            let ordinal=ApplicationIndex::Value(ValueIdentity::ElementIndex(0),0);
            let remaining=Presence::indices(Comparison::Less,ordinal,begin).or(Presence::indices(Comparison::GreaterEqual,ordinal,cursor));
            changes.push((name.clone(), path, components, remaining));
        }
        fn qualify(model:&mut Returned,when:&bounds::Condition){
            let path=when.assume(&bounds::Clause::default(),true);
            match model{
                Returned::Dataset(data)=>{
                    data.root.proof.set_view_borrow(0,view::resource_borrow(data).restricted(&path));
                    if let Some(child)=data.elements.known_mut(){qualify(child,&when.scope_element_indices(1));}
                },
                Returned::OwnedValue(value)=>{
                    for component in 0..value.value.ty.components.len(){let borrow=value.value.proof.view_borrow(component).restricted(&path);value.value.proof.set_view_borrow(component,borrow);}
                    for child in value.payloads.iter_mut().flatten(){qualify(child,when);}
                },_=>{},
            }
        }
        fn restrict(model:&mut Returned,ty:&Ty,components:&BTreeSet<usize>,when:&Presence){
            if (0..ty.components.len()).all(|component|components.contains(&component)){
                model.restrict_owned(when);qualify(model,&when.condition());return;
            }
            let Returned::OwnedValue(value)=model else{return;};if ty.has_owned_presence(){return;}
            for(field,child)in value.payloads.iter_mut().enumerate(){let Some(child)=child.as_deref_mut()else{continue;};let(offset,child_ty)=ty.aggregate_part(field);
                let selected=child_ty.components.iter().enumerate().filter_map(|(part,(scalar,word))|ty.components.iter().position(|item|item==&(*scalar,offset+word)).filter(|at|components.contains(at)).map(|_|part)).collect::<BTreeSet<_>>();
                if !selected.is_empty(){restrict(child,child_ty,&selected,when);}
            }
        }
        for(name,path,components,remaining)in changes{
            let apply=async |builder:&mut Self,binding:&mut Binding|->Result<()>{
                let data=view::data_at_mut(binding,&path).unwrap();let mut model=*unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),builder.scope.span())).await }?;
                restrict(&mut model,&data.ty,&components,&remaining);data.elements=application::ElementFacts::Known(Box::new(model));Ok(())
            };
            let mut current=self.env.remove(&name).unwrap();apply(self,&mut current).await?;self.env.insert(name.clone(),current);
            let mut incoming=self.loop_contexts.last_mut().unwrap().entry.env.remove(&name).unwrap();apply(self,&mut incoming).await?;self.loop_contexts.last_mut().unwrap().entry.env.insert(name.clone(),incoming);
            let mut exit=header.remove(&name).unwrap();apply(self,&mut exit).await?;header.insert(name,exit);
        }
        Ok(())
    }
}
