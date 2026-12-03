//! 固定数组与数值向量按原逻辑分量索引；动态位置直接访问真实存储。
use super::*;
use std::{borrow::Cow, ffi::c_void};

#[repr(C)]
struct PlaceComponents { indices: *const usize, count: usize }

impl PlaceComponents {
    fn new(indices: &[usize]) -> Self { Self { indices: indices.as_ptr(), count: indices.len() } }
}

#[repr(C)]
struct PlaceWordInput { words: *const c_void, count: usize }

impl PlaceWordInput {
    fn new<T>(words: &[T]) -> Self { Self { words: words.as_ptr().cast(), count: words.len() } }
}

#[repr(u32)]
#[allow(dead_code)] // The native projection supplies the kind.
enum ProjectedPosition { Location, Initialization }

#[repr(C)]
struct PlacePositionProjection {
    context: *mut c_void,
    locations: usize,
    initialization: usize,
    emit: unsafe extern "C" fn(*mut c_void, usize, ProjectedPosition),
}

#[repr(C)]
struct ValueComponentOutput { source: PlaceWordInput, output: *mut c_void }

impl ValueComponentOutput {
    fn new<T>(source: &[T], output: &mut Vec<T>) -> Self {
        Self { source:PlaceWordInput::new(source),output:output.as_mut_ptr().cast() }
    }

    const ABSENT: Self = Self {
        source:PlaceWordInput { words:std::ptr::null(),count:0 }, output:std::ptr::null_mut(),
    };
}

#[repr(C)]
struct ValueComponentColumns {
    registers: ValueComponentOutput,
    constants: ValueComponentOutput,
    root: ValueComponentOutput,
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::project_place_words"]
    fn b_project_place_words(components: PlaceComponents, input: PlaceWordInput, output: *mut u32) -> u32;
    #[link_name = "bootstrap.operator_types::project_place_slots"]
    fn b_project_place_slots(components: PlaceComponents, input: PlaceWordInput, output: *mut usize) -> u32;
    #[link_name = "bootstrap.operator_types::project_indexed_place"]
    fn b_project_indexed_place(
        components: PlaceComponents, input: PlaceWordInput, output: *mut u32, positions: PlacePositionProjection,
    ) -> u32;
    #[link_name = "bootstrap.operator_types::project_value_components"]
    fn b_project_value_components(components: PlaceComponents, columns: ValueComponentColumns) -> u32;
}

fn project_words(words: &[u32], components: &[usize]) -> Vec<u32> {
    let mut output = Vec::with_capacity(components.len());
    let valid = unsafe {
        b_project_place_words(PlaceComponents::new(components),PlaceWordInput::new(words),output.as_mut_ptr())
    };
    assert_ne!(valid,0,"component lies outside the original place");
    unsafe { output.set_len(components.len()); }
    output
}

pub(super) fn project_slots(slots: &[usize], components: &[usize]) -> Vec<usize> {
    let mut output = Vec::with_capacity(components.len());
    let valid = unsafe {
        b_project_place_slots(PlaceComponents::new(components),PlaceWordInput::new(slots),output.as_mut_ptr())
    };
    assert_ne!(valid,0,"component lies outside the original slots");
    unsafe { output.set_len(components.len()); }
    output
}

struct IndexedProjection<'a> {
    locations: &'a [Position],
    initialization: &'a [Position],
    projected_locations: Vec<Position>,
    projected_initialization: Vec<Position>,
}

impl IndexedProjection<'_> {
    unsafe extern "C" fn emit(context: *mut c_void, component: usize, kind: ProjectedPosition) {
        let output = unsafe { &mut *context.cast::<Self>() };
        match kind {
            ProjectedPosition::Location => output.projected_locations.push(output.locations[component].clone()),
            ProjectedPosition::Initialization => {
                output.projected_initialization.push(output.initialization[component].clone());
            }
        }
    }
}

fn project_indexed(
    words: &[u32], locations: &[Position], initialization: &[Position], components: &[usize],
) -> (Vec<u32>,Vec<Position>,Vec<Position>) {
    let count = components.len();
    let mut projection = IndexedProjection {
        locations, initialization,
        projected_locations: Vec::with_capacity(if locations.is_empty() { 0 } else { count }),
        projected_initialization: Vec::with_capacity(if initialization.is_empty() { 0 } else { count }),
    };
    let host = PlacePositionProjection {
        context: std::ptr::from_mut(&mut projection).cast(),
        locations: locations.len(), initialization: initialization.len(), emit: IndexedProjection::emit,
    };
    let mut output = Vec::with_capacity(count);
    let valid = unsafe {
        b_project_indexed_place(PlaceComponents::new(components),PlaceWordInput::new(words),output.as_mut_ptr(),host)
    };
    assert_ne!(valid,0,"component lies outside the original indexed place");
    unsafe { output.set_len(count); }
    (output,projection.projected_locations,projection.projected_initialization)
}

impl Value {
    pub(super) fn project_components(
        &self, ty: Ty, components: &[usize], root: Option<&[usize]>,
    ) -> (Value,Option<Vec<usize>>) {
        let count = components.len();
        let mut regs = Vec::with_capacity(count);
        let mut constants = self.constant.as_deref().map(|input| (input,Vec::with_capacity(count)));
        let mut roots = root.map(|input| (input,Vec::with_capacity(count)));
        let columns = ValueComponentColumns {
            registers: ValueComponentOutput::new(&self.regs,&mut regs),
            constants: constants.as_mut().map_or(ValueComponentOutput::ABSENT,
                |(input,output)| ValueComponentOutput::new(input,output)),
            root: roots.as_mut().map_or(ValueComponentOutput::ABSENT,
                |(input,output)| ValueComponentOutput::new(input,output)),
        };
        let valid = unsafe { b_project_value_components(PlaceComponents::new(components),columns) };
        assert_ne!(valid,0,"component lies outside the original value");
        unsafe {
            regs.set_len(count);
            if let Some((_,values)) = &mut constants { values.set_len(count); }
            if let Some((_,indices)) = &mut roots { indices.set_len(count); }
        }
        let value = Value { ty, regs, proof:self.projected_proof(components),uniform:self.uniform,
            literal:false,constant:constants.map(|(_,values)| values) };
        (value,roots.map(|(_,indices)| indices))
    }
}

impl Place {
    pub(super) fn read_only(self, local: LocalRead) -> Self {
        match self {
            Self::Local(ty, slots, storage) => Self::ReadOnlyLocal(ty, slots, storage, local),
            Self::Indexed { ty, initialization, locations, base, offset, words } => Self::Indexed {
                ty, initialization, locations, base: Box::new((*base).read_only(local)), offset, words,
            },
            mut place => {
                match &mut place {
                    Self::Reference { access, .. } | Self::ApplicationElement { access, .. } => {
                        if *access != Access::Atomic { *access = Access::Read; }
                    }
                    Self::Element { writable, .. } => *writable = false,
                    _ => {}
                }
                place
            }
        }
    }
    pub(super) fn immutable_local(&self) -> bool {
        matches!(self.storage(), Self::ReadOnlyLocal(.., LocalRead::Value))
    }

    pub(super) fn project(self, ty: Ty, components: &[usize]) -> Self {
        match self {
            Self::Reference {
                address,
                scope,
                words,
                access,
                ..
            } => Self::Reference {
                ty,
                address,
                scope,
                access,
                words: project_words(&words,components),
            },
            Self::ApplicationElement {
                handle,
                identity,
                sources,
                resource,
                initialization,
                index,
                index_value,
                index_expression,
                parent,
                element_layout,
                index_range,
                stride,
                words,
                access,
                ..
            } => Self::ApplicationElement {
                ty,
                handle,
                identity,
                sources,
                resource,
                initialization,
                index,
                index_value,
                index_expression,
                parent,
                element_layout,
                index_range,
                stride,
                access,
                words: project_words(&words,components),
            },
            Self::AtomicParameter(_) => Self::AtomicParameter(ty),
            Self::Local(_, slots, storage) => {
                Self::Local(ty,project_slots(&slots,components),storage)
            }
            Self::ReadOnlyLocal(_, slots, storage, local) => {
                Self::ReadOnlyLocal(ty,project_slots(&slots,components),storage,local)
            }
            Self::Indexed {
                base,
                offset,
                words,
                initialization,
                locations,
                ..
            } => {
                let (words,locations,initialization) = project_indexed(&words,&locations,&initialization,components);
                Self::Indexed { ty,base,offset,words,locations,initialization }
            }
            Self::Element {
                binding,
                index,
                words,
                writable,
                ..
            } => Self::Element {
                ty,
                binding,
                index,
                words: project_words(&words,components),
                writable,
            },
            Self::ViewElement {
                source,
                resource,
                element_layout,
                address,
                index,
                stride,
                words,
                ..
            } => Self::ViewElement {
                ty,
                source,
                resource,
                element_layout,
                address,
                index,
                stride,
                words: project_words(&words,components),
            },
            Self::TileElement {
                tile, index, words, ..
            } => Self::TileElement {
                ty,
                tile,
                index,
                words: project_words(&words,components),
            },
        }
    }
    pub(super) fn storage(&self) -> &Place {
        if let Self::Indexed { base, .. } = self {
            base
        } else {
            self
        }
    }

    pub(super) fn indexed_parts(&self) -> (&Place, Reg, &[u32]) {
        let Self::Indexed { base, offset, words, .. } = self else { unreachable!() };
        (base, *offset, words)
    }
}
#[allow(dead_code)]
#[repr(u32)]
enum FixedIndexScope { Start, Hold, Evaluate, Release, Complete }

enum FixedIndexBase<'a> {
    Value(&'a Value),
    Place(&'a Place),
}

impl FixedIndexBase<'_> {
    fn facts(&self) -> (bool, bool) {
        match self {
            Self::Value(value) => (value.ty.contains_borrows(), false),
            Self::Place(place) => (false, matches!(place.storage(), Place::ApplicationElement { .. })),
        }
    }

    fn binding(&self) -> Binding {
        match self {
            Self::Value(value) => Binding::Value((*value).clone()),
            Self::Place(place) => Binding::AtomicBorrow((*place).clone()),
        }
    }
}

#[repr(u32)]
enum FixedProjectionKind { Components, Vector, Array }

#[repr(C)]
struct FixedIndexShape {
    width: usize,
    place: u32,
    array: u32,
    value_uniform: u32,
    index_uniform: u32,
}

#[repr(C)]
struct FixedProjection {
    first: usize,
    end: usize,
    kind: FixedProjectionKind,
    valid: u32,
    uniform: u32,
}

#[repr(C)]
struct FixedIndexHost {
    context: *mut c_void,
    check_type: unsafe extern "C" fn(*mut c_void) -> u32,
    in_bounds: unsafe extern "C" fn(*const c_void) -> u32,
    observe: unsafe extern "C" fn(*mut c_void),
    constant: unsafe extern "C" fn(*const c_void) -> usize,
}

struct FixedIndexCheck<'a, 'w> {
    builder: &'a mut Builder<'w>,
    index: &'a Value,
    count: u32,
    span: Span,
    type_result: Result<()>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::fixed_index_scope"]
    fn fixed_index_scope(previous: FixedIndexScope, value_borrows: u32, application_element: u32) -> FixedIndexScope;

    #[link_name = "bootstrap.operator_types::plan_fixed_index"]
    fn plan_fixed_index(shape: FixedIndexShape, host: FixedIndexHost) -> FixedProjection;
}

unsafe extern "C" fn fixed_index_type(context: *mut c_void) -> u32 {
    let state = unsafe { &mut *context.cast::<FixedIndexCheck<'_, '_>>() };
    state.type_result = state.builder.require_same(&Ty::scalar(Scalar::U32), &state.index.ty, state.span);
    u32::from(state.type_result.is_ok())
}

unsafe extern "C" fn fixed_index_bounds(context: *const c_void) -> u32 {
    let state = unsafe { &*context.cast::<FixedIndexCheck<'_, '_>>() };
    u32::from(state.builder.index_in(state.index, IndexDomain::Fixed(state.count), state.count, None))
}

unsafe extern "C" fn fixed_index_observe(context: *mut c_void) {
    let state = unsafe { &mut *context.cast::<FixedIndexCheck<'_, '_>>() };
    state.builder.observe_bounds(state.index);
}

unsafe extern "C" fn fixed_index_constant(context: *const c_void) -> usize {
    let state = unsafe { &*context.cast::<FixedIndexCheck<'_, '_>>() };
    // A validated fixed index is u32, so it cannot use the absence marker.
    state.index.constant.as_ref().map_or(usize::MAX, |bits| bits[0] as usize)
}

#[repr(C)]
struct FixedArrayAddress {
    element_size: u32,
    alignment: u32,
    first_word: u32,
    nested: u32,
    parent_offset: Reg,
    component_count: usize,
}

#[repr(C)]
struct FixedArrayEmitter {
    context: *mut c_void,
    scale_index: unsafe extern "C" fn(*mut c_void, u32) -> Reg,
    add_offset: unsafe extern "C" fn(*mut c_void, Reg, Reg) -> Reg,
    component_offset: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    append_word: unsafe extern "C" fn(*mut c_void, u32),
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::fixed_array_address"]
    fn fixed_array_address(layout: FixedArrayAddress, emitter: FixedArrayEmitter) -> Reg;
}

struct FixedArrayEmission<'a, 'w> {
    builder: &'a mut Builder<'w>,
    index: &'a Value,
    components: &'a [(Scalar, u32)],
    words: Vec<u32>,
}

unsafe extern "C" fn array_scale_index(context: *mut c_void, stride: u32) -> Reg {
    let state = unsafe { &mut *context.cast::<FixedArrayEmission<'_, '_>>() };
    let factor = state.builder.constant(Scalar::U32, Bits::from(stride));
    state.builder.lower_numeric_binary(
        "*", Ty::scalar(Scalar::U32), state.index, &factor, Scalar::U32,
        false, Some(BinaryOp::IMul), false, None, None,
    ).regs[0]
}

unsafe extern "C" fn array_add_offset(context: *mut c_void, parent: Reg, relative: Reg) -> Reg {
    let state = unsafe { &mut *context.cast::<FixedArrayEmission<'_, '_>>() };
    emit_index_add(state.builder, parent, relative)
}

unsafe extern "C" fn array_component_offset(context: *mut c_void, component: usize) -> u32 {
    let state = unsafe { &*context.cast::<FixedArrayEmission<'_, '_>>() };
    state.components[component].1
}

unsafe extern "C" fn array_append_word(context: *mut c_void, word: u32) {
    let state = unsafe { &mut *context.cast::<FixedArrayEmission<'_, '_>>() };
    state.words.push(word);
}

#[repr(C)]
struct IndexedOffsetEmitter {
    context: *mut c_void,
    constant_word: unsafe extern "C" fn(*mut c_void, u32) -> Reg,
    add: unsafe extern "C" fn(*mut c_void, Reg, Reg) -> Reg,
}

impl IndexedOffsetEmitter {
    fn new(builder: &mut Builder<'_>) -> Self {
        Self { context: std::ptr::from_mut(builder).cast(), constant_word: indexed_constant, add: indexed_add }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::local_vector_words"]
    fn local_vector_words(slots: *mut usize, count: usize, start: usize, words: *mut u32,
        context: *const c_void, component_word: unsafe extern "C" fn(*const c_void, usize) -> u32);

    #[link_name = "bootstrap.operator_types::join_vector_offset"]
    fn join_vector_offset(nested: u32, parent: Reg, relative: Reg, emitter: IndexedOffsetEmitter) -> Reg;


}

unsafe extern "C" fn local_component_word(context: *const c_void, component: usize) -> u32 {
    unsafe { (&*context.cast::<Ty>()).components[component].1 }
}

fn emit_index_add(builder: &mut Builder<'_>, base: Reg, relative: Reg) -> Reg {
    let dst = builder.reg(Scalar::U32);
    builder.emit(InstKind::Binary { dst, op: BinaryOp::IAdd, a: base, b: relative });
    dst
}

unsafe extern "C" fn indexed_add(context: *mut c_void, base: Reg, relative: Reg) -> Reg {
    emit_index_add(unsafe { &mut *context.cast::<Builder<'_>>() }, base, relative)
}

unsafe extern "C" fn indexed_constant(context: *mut c_void, word: u32) -> Reg {
    unsafe { &mut *context.cast::<Builder<'_>>() }.constant(Scalar::U32, Bits::from(word)).regs[0]
}

#[repr(C)]
struct ComponentChoice { key: u32, registers: [Reg; 2] }

#[repr(C)]
struct SelectedComponents { registers: [Reg; 2] }

#[repr(C)]
struct ComponentEmitter {
    context: *mut c_void,
    choice: unsafe extern "C" fn(*mut c_void, usize) -> ComponentChoice,
    equal: unsafe extern "C" fn(*mut c_void, Reg, u32) -> Reg,
    select: unsafe extern "C" fn(*mut c_void, Reg, Reg, Reg) -> Reg,
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::select_indexed_components"]
    fn select_indexed_components(index: Reg, count: usize, paired: u32, emitter: ComponentEmitter) -> SelectedComponents;
}

enum ComponentChoices<'a> {
    Values(Scalar, &'a [Reg]),
    Offsets(&'a [u32]),
    Addresses(&'a [u32], &'a BTreeMap<u32, [Reg; 2]>),
}

struct ComponentSelection<'a, 'w> {
    builder: &'a mut Builder<'w>,
    choices: ComponentChoices<'a>,
    scalar: Scalar,
}

impl ComponentChoices<'_> {
    fn select(self, builder: &mut Builder<'_>, index: Reg) -> [Reg; 2] {
        let (scalar, count, paired) = match self {
            Self::Values(scalar, values) => (scalar, values.len(), 0),
            Self::Offsets(words) => (Scalar::U32, words.len(), 0),
            Self::Addresses(words, _) => (Scalar::U32, words.len(), 1),
        };
        let mut state = ComponentSelection { builder, choices: self, scalar };
        let emitter = ComponentEmitter {
            context: std::ptr::from_mut(&mut state).cast(),
            choice: component_choice, equal: component_equal, select: component_select,
        };
        unsafe { select_indexed_components(index, count, paired, emitter) }.registers
    }
}

unsafe extern "C" fn component_choice(context: *mut c_void, ordinal: usize) -> ComponentChoice {
    let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
    match state.choices {
        ComponentChoices::Values(_, values) => ComponentChoice { key: ordinal as u32, registers: [values[ordinal], 0] },
        ComponentChoices::Offsets(words) => {
            let word = state.builder.constant(Scalar::U32, Bits::from(words[ordinal])).regs[0];
            ComponentChoice { key: ordinal as u32, registers: [word, 0] }
        }
        ComponentChoices::Addresses(words, addresses) => {
            let key = words[ordinal];
            ComponentChoice { key, registers: addresses[&key] }
        }
    }
}

unsafe extern "C" fn component_equal(context: *mut c_void, index: Reg, key: u32) -> Reg {
    let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
    let b = &mut *state.builder;
    let number = b.constant(Scalar::U32, Bits::from(key)).regs[0];
    let dst = b.reg(Scalar::Bool);
    b.emit(InstKind::Binary {
        dst, op: BinaryOp::Compare(ir::Comparison::Equal), a: index, b: number,
    });
    dst
}

unsafe extern "C" fn component_select(context: *mut c_void, condition: Reg, a: Reg, b: Reg) -> Reg {
    let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
    let dst = state.builder.reg(state.scalar);
    state.builder.emit(InstKind::Select { dst, condition, a, b });
    dst
}


#[allow(dead_code)]
#[repr(u32)]
enum InputValueKind { End, Other, Value, Array }

#[allow(dead_code)]
#[repr(u32)]
enum InputStorage { Parameter, ArrayParameter }

struct InputStorageSelection<'a> {
    bindings: std::collections::btree_map::Iter<'a, String, Binding>,
    uses: &'a BindingUses,
    name: &'a str,
    selected: Vec<(String, InputStorage)>,
}

struct LocalValueStorage<'a, 'w> {
    builder: &'a mut Builder<'w>,
    place: &'a Place,
    source_site: Option<Arc<SourceSite>>,
    generated_origin: Option<Arc<GeneratedOrigin>>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::select_input_storage"]
    fn select_input_storage(context: *mut c_void,
        next: unsafe extern "C" fn(*mut c_void) -> InputValueKind,
        needs_place: unsafe extern "C" fn(*const c_void) -> bool,
        select: unsafe extern "C" fn(*mut c_void, InputStorage));

    #[link_name = "bootstrap.function_inputs::materialize_local_value"]
    fn emit_local_value(first_slot: usize, slots: usize, registers: *const Reg, register_count: usize,
        context: *mut c_void, store: unsafe extern "C" fn(*mut c_void, usize, Reg),
        initialize: unsafe extern "C" fn(*mut c_void));
}

unsafe extern "C" fn input_value_kind(context: *mut c_void) -> InputValueKind {
    let selection = unsafe { &mut *context.cast::<InputStorageSelection<'_>>() };
    let Some((name, binding)) = selection.bindings.next() else {
        return InputValueKind::End;
    };
    selection.name = name;
    match binding {
        Binding::Value(value) if value.ty.contains_arrays() => InputValueKind::Array,
        Binding::Value(_) => InputValueKind::Value,
        _ => InputValueKind::Other,
    }
}

unsafe extern "C" fn input_value_needs_place(context: *const c_void) -> bool {
    let selection = unsafe { &*context.cast::<InputStorageSelection<'_>>() };
    selection.uses.needs_place(selection.name)
}

unsafe extern "C" fn select_input_value(context: *mut c_void, kind: InputStorage) {
    let selection = unsafe { &mut *context.cast::<InputStorageSelection<'_>>() };
    selection.selected.push((selection.name.to_owned(), kind));
}

unsafe extern "C" fn store_local_value(context: *mut c_void, slot: usize, register: Reg) {
    let state = unsafe { &mut *context.cast::<LocalValueStorage<'_, '_>>() };
    state.builder.code.push(Inst {
        source_site: state.source_site.clone(),
        generated_origin: state.generated_origin.clone(),
        ..Inst::new(InstKind::StoreLocal(slot, register))
    });
}

unsafe extern "C" fn initialize_local_value(context: *mut c_void) {
    let state = unsafe { &mut *context.cast::<LocalValueStorage<'_, '_>>() };
    state.builder.initialize(state.place);
}


#[repr(u32)]
enum IndexedMemoryBase { Dataset, Tile, View, Application, Contiguous, External, Borrowed, Components }

#[allow(dead_code)]
#[repr(u32)]
enum IndexedMemorySource { Dataset, Tile, View, Application, ReferenceView, Pointer, BorrowedPointer, SelectedView }

#[repr(C)]
struct IndexedMemoryPlan {
    offset: Reg,
    reference_index: Reg,
    registers: [Reg; 2],
    byte: u32,
    source: IndexedMemorySource,
}

#[repr(C)]
struct IndexedMemoryEmitter {
    offset_emitter: IndexedOffsetEmitter,
    select: unsafe extern "C" fn(*mut c_void, Reg) -> SelectedComponents,
}

struct IndexedReferenceEmission<'a, 'w> {
    builder: &'a mut Builder<'w>,
    base: &'a Place,
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::plan_indexed_memory"]
    fn plan_indexed_memory(base: IndexedMemoryBase, offset: Reg, byte: u32,
        emitter: IndexedMemoryEmitter) -> IndexedMemoryPlan;

    #[link_name = "bootstrap.operator_types::indexed_local_byte"]
    fn local_byte(first_slot: usize, storage_start: usize, byte: u32,
        layout: *const c_void, component_word: unsafe extern "C" fn(*const c_void, usize) -> u32) -> u32;
}

unsafe extern "C" fn indexed_memory_add(context: *mut c_void, base: Reg, relative: Reg) -> Reg {
    let state = unsafe { &mut *context.cast::<IndexedReferenceEmission<'_, '_>>() };
    emit_index_add(state.builder, base, relative)
}

unsafe extern "C" fn indexed_memory_constant(context: *mut c_void, word: u32) -> Reg {
    let state = unsafe { &mut *context.cast::<IndexedReferenceEmission<'_, '_>>() };
    state.builder.constant(Scalar::U32, Bits::from(word)).regs[0]
}

unsafe extern "C" fn indexed_memory_select(context: *mut c_void, key: Reg) -> SelectedComponents {
    let state = unsafe { &mut *context.cast::<IndexedReferenceEmission<'_, '_>>() };
    let Place::Reference { address: ReferenceAddress::Components(addresses), words, .. } = state.base else { unreachable!() };
    SelectedComponents { registers: ComponentChoices::Addresses(words, addresses).select(state.builder, key) }
}

pub(super) fn indexed_local_byte(base: &Place, locals: &BTreeMap<usize, Ty>, byte: u32) -> u32 {
    let (Place::Local(_, slots, storage) | Place::ReadOnlyLocal(_, slots, storage, _)) = base else { unreachable!() };
    unsafe { local_byte(slots[0], storage.start, byte, std::ptr::from_ref(&locals[&storage.end]).cast(), local_component_word) }
}

impl Builder<'_> {
    pub(super) fn local_slots(&mut self, ty: &Ty) -> (Vec<usize>, std::ops::Range<usize>) {
        let base = self.locals.last_key_value().map_or(0, |(end, _)| *end);
        let end = base + ty.components.len();
        if end != base { self.locals.insert(end, ty.clone()); }
        ((base..end).collect(), base..end)
    }
    pub(super) fn materialize_input_bindings(&mut self) {
        let mut selection = InputStorageSelection {
            bindings: self.env.iter(),
            uses: &self.binding_uses,
            name: "",
            selected: Vec::new(),
        };
        unsafe {
            select_input_storage(std::ptr::from_mut(&mut selection).cast(),
                input_value_kind, input_value_needs_place, select_input_value);
        }
        for (name, kind) in selection.selected {
            let Some(Binding::Value(value)) = self.env.remove(&name) else { unreachable!() };
            let site = match &self.scope {
                LexicalScope::Parallel { site, .. } => site.clone(),
                _ => match self.scope.function().map(|instance| &instance.definition.syntax_origin) {
                    Some(crate::frontend::DefinitionSyntax::Source) => self.scope.parameters()
                        .find(|parameter| parameter.name() == name)
                        .and_then(|parameter| self.source_at(parameter.span(), SourceSyntax::Parameter)),
                    Some(crate::frontend::DefinitionSyntax::CompiledInterface) | None => None,
                },
            };
            let (site, origin) = match kind {
                InputStorage::Parameter => (site, None),
                InputStorage::ArrayParameter => (None, Some(Arc::new(GeneratedOrigin {
                    reason: GenerationReason::ArrayParameterStore,
                    trigger: site.map(GenerationAnchor::Syntax),
                }))),
            };
            let mut owner = self.materialize_local_value(value, site, origin);
            owner.place = owner.place.read_only(LocalRead::Value);
            self.env.insert(name, Binding::Owned(owner));
        }
    }

    pub(super) fn materialize_array(&mut self, value: Value, generated_origin: Option<Arc<GeneratedOrigin>>) -> OwnedBinding {
        let source_site = if generated_origin.is_none() { self.source_site.clone() } else { None };
        self.materialize_local_value(value, source_site, generated_origin)
    }

    fn materialize_local_value(&mut self, value: Value, source_site: Option<Arc<SourceSite>>,
        generated_origin: Option<Arc<GeneratedOrigin>>) -> OwnedBinding {
        let proof = bounds::Proof::capture(&value);
        let uniform = value.uniform;
        let (slots, storage) = self.local_slots(&value.ty);
        let (first_slot, count) = (storage.start, slots.len());
        let place = Place::Local(value.ty, slots, storage);
        let mut state = LocalValueStorage { builder: self, place: &place, source_site, generated_origin };
        unsafe {
            emit_local_value(first_slot, count, value.regs.as_ptr(), value.regs.len(),
                std::ptr::from_mut(&mut state).cast(), store_local_value, initialize_local_value);
        }
        OwnedBinding { place, proof, uniform, initialization: None }
    }
    async fn evaluate_fixed_index(&mut self, base: FixedIndexBase<'_>,
        evaluate: impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<Value>>) -> Result<Option<Value>> {
        let (value_borrows, application_element) = base.facts();
        let mut step = FixedIndexScope::Start;
        let mut held = None;
        let mut evaluate = Some(evaluate);
        let mut result = None;
        loop {
            step = unsafe { fixed_index_scope(step, u32::from(value_borrows), u32::from(application_element)) };
            match step {
                FixedIndexScope::Hold => held = Some(self.hold_binding(base.binding())),
                FixedIndexScope::Evaluate => result = Some(evaluate.take().unwrap()(self).await),
                FixedIndexScope::Release => { self.env.remove(&held.take().unwrap()); }
                FixedIndexScope::Complete => return result.unwrap(),
                FixedIndexScope::Start => unreachable!(),
            }
        }
    }

    pub(super) async fn array_place(&mut self, place: Place, expr: &Expr) -> Result<Option<Place>> {
        let index = unsafe { self.world.call(self.evaluate_fixed_index(FixedIndexBase::Place(&place),
            async |builder| unsafe { builder.world.call(builder.expr(expr)).await })).await }?;
        index.map(|index| self.array_index(place, index, expr.span())).transpose()
    }

    pub(super) async fn array_value_index(&mut self,value:Value,expr:&Expr)->Result<Option<Value>> {
        unsafe { self.world.call(self.array_value_at(value,expr.span(),async |builder|unsafe { builder.world.call(builder.expr(expr)).await })).await }
    }
    pub(super) async fn array_value_at(&mut self,value:Value,span:Span,index:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>> {
        let selected = unsafe { self.world.call(self.evaluate_fixed_index(FixedIndexBase::Value(&value), index)).await }?;
        let Some(index) = selected else { return Ok(None); };
        let (ty, count) = value.ty.indexed_element().unwrap();
        let shape = FixedIndexShape {
            width: ty.components.len(), place: 0, array: u32::from(value.ty.array.is_some()),
            value_uniform: u32::from(value.uniform), index_uniform: u32::from(index.uniform),
        };
        let projection = self.prepare_fixed_index(shape, count, &index, span)?;
        match projection.kind {
            FixedProjectionKind::Components => {
                let components: Vec<_> = (projection.first..projection.end).collect();
                let (mut projected,_) = value.project_components(ty,&components,None);
                projected.uniform = projection.uniform != 0;
                Ok(Some(projected))
            }
            FixedProjectionKind::Vector => {
                let proof = bounds::Proof::capture(&value);
                let [reg, _] = ComponentChoices::Values(ty.components[0].0, &value.regs)
                    .select(self, index.regs[0]);
                let selected = ownership::ApplicationIndex::of(&index);
                let proof = self.array_value_proof(&proof, &value.ty, &ty, count, selected, &[reg]);
                let constant = proof.known_value(&ty);
                let uniform = projection.uniform != 0;
                Ok(Some(Value { ty, regs: vec![reg], proof, uniform, constant, literal: false }))
            }
            FixedProjectionKind::Array => {
                let array = value.ty.clone();
                let selected = ownership::ApplicationIndex::of(&index);
                let OwnedBinding { place, proof, .. } = self.materialize_array(value, None);
                self.observe_bounds(&index);
                let place = self.lower_array_storage(place, &index, ty);
                let mut result = unsafe { self.world.call(self.read_place(&place, span, None)).await }?;
                result.proof = self.array_value_proof(&proof, &array, &result.ty, count, selected, &result.regs);
                result.uniform = projection.uniform != 0;
                result.constant = result.proof.known_value(&result.ty);
                Ok(Some(result))
            }
        }
    }

    fn prepare_fixed_index(&mut self, shape: FixedIndexShape, count: u32, index: &Value, span: Span) -> Result<FixedProjection> {
        let mut state = FixedIndexCheck { builder: self, index, count, span, type_result: Ok(()) };
        let host = FixedIndexHost {
            context: std::ptr::from_mut(&mut state).cast(), check_type: fixed_index_type,
            in_bounds: fixed_index_bounds, observe: fixed_index_observe, constant: fixed_index_constant,
        };
        let diagnostic = if shape.place != 0 {
            "固定值下标有效性无法静态证明；使用常量下标、有界循环或实际长度条件"
        } else {
            "固定值下标有效性无法静态证明"
        };
        let projection = unsafe { plan_fixed_index(shape, host) };
        state.type_result?;
        if projection.valid != 0 { Ok(projection) } else { self.fail(span, "B137", diagnostic) }
    }

    pub(super) fn array_index(&mut self, place: Place, index: Value, span: Span) -> Result<Place> {
        let (element, count) = place.ty().indexed_element().unwrap();
        let shape = FixedIndexShape {
            width: element.components.len(), place: 1, array: u32::from(place.ty().array.is_some()),
            value_uniform: 0, index_uniform: 0,
        };
        let projection = self.prepare_fixed_index(shape, count, &index, span)?;
        match projection.kind {
            FixedProjectionKind::Components => {
                let components: Vec<_> = (projection.first..projection.end).collect();
                Ok(place.project(element, &components))
            }
            FixedProjectionKind::Vector => Ok(self.vector_index(place, index, element)),
            FixedProjectionKind::Array => Ok(self.lower_array_storage(place, &index, element)),
        }
    }

    fn lower_array_storage(&mut self, place: Place, index: &Value, element: Ty) -> Place {
        if element.components.is_empty() {
            return place.project(element, &[]);
        }
        let component_count = element.components.len();
        let initialization = self.indexed_positions(&place, index, component_count);
        let locations = Position::index(place.data_positions(), ownership::ApplicationIndex::of(index), component_count);
        let (base, parent, first_word) = match place {
            Place::Indexed { base, offset, words, .. } => (base, Some(offset), words[0]),
            base => {
                let first = match &base {
                    Place::Reference { words, .. }
                    | Place::Element { words, .. }
                    | Place::ApplicationElement { words, .. }
                    | Place::ViewElement { words, .. }
                    | Place::TileElement { words, .. } => words[0],
                    _ => 0,
                };
                (Box::new(base), None, first)
            }
        };
        let layout = FixedArrayAddress {
            element_size: element.size,
            alignment: element.align,
            first_word,
            nested: u32::from(parent.is_some()),
            parent_offset: parent.unwrap_or(0),
            component_count,
        };
        let mut state = FixedArrayEmission {
            builder: self, index, components: &element.components,
            words: Vec::with_capacity(component_count),
        };
        let emitter = FixedArrayEmitter {
            context: std::ptr::from_mut(&mut state).cast(),
            scale_index: array_scale_index,
            add_offset: array_add_offset,
            component_offset: array_component_offset,
            append_word: array_append_word,
        };
        let offset = unsafe { fixed_array_address(layout, emitter) };
        let words = state.words;
        Place::Indexed {
            ty: element,
            initialization,
            locations,
            base,
            offset,
            words,
        }
    }
    fn vector_index(&mut self, mut place: Place, index: Value, ty: Ty) -> Place {
        let initialization = self.indexed_positions(&place, &index, 1);
        let locations = Position::index(place.data_positions(), ownership::ApplicationIndex::of(&index), 1);
        let [relative, _] = {
            let offsets: Cow<'_, [u32]> = match &mut place {
                Place::Local(_, slots, storage) | Place::ReadOnlyLocal(_, slots, storage, _) => {
                    let layout = &self.locals[&storage.end];
                    let count = slots.len();
                    let mut offsets = Vec::with_capacity(count);
                    // The B pass fills each logical word and reorders the original physical slots.
                    unsafe {
                        local_vector_words(slots.as_mut_ptr(), count, storage.start, offsets.as_mut_ptr(),
                            std::ptr::from_ref(layout).cast(), local_component_word);
                        offsets.set_len(count);
                    }
                    Cow::Owned(offsets)
                }
                Place::Reference { words, .. } | Place::ApplicationElement { words, .. }
                | Place::Element { words, .. } | Place::ViewElement { words, .. }
                | Place::TileElement { words, .. } | Place::Indexed { words, .. } => Cow::Borrowed(words),
                Place::AtomicParameter(ty) => Cow::Owned(ty.components.iter().map(|(_, offset)| *offset).collect()),
            };
            ComponentChoices::Offsets(&offsets).select(self, index.regs[0])
        };
        let (base, parent) = match place {
            Place::Indexed { base, offset, .. } => (base, Some(offset)),
            base => (Box::new(base), None),
        };
        let offset = unsafe {
            join_vector_offset(u32::from(parent.is_some()), parent.unwrap_or(0), relative, IndexedOffsetEmitter::new(self))
        };
        Place::Indexed { ty, initialization, locations, base, offset, words: vec![0] }
    }
    pub(super) fn array_memory(&mut self, base: &Place, offset: Reg, word: u32, scalar: Scalar, write: bool, span: Span) -> Result<(IndexedSource, Reg, u32)> {
        let kind = match base {
            Place::Element { .. } => IndexedMemoryBase::Dataset,
            Place::TileElement { .. } => IndexedMemoryBase::Tile,
            Place::ViewElement { .. } => IndexedMemoryBase::View,
            Place::ApplicationElement { .. } => IndexedMemoryBase::Application,
            Place::Reference { address, .. } => match address {
                ReferenceAddress::Contiguous(_) => IndexedMemoryBase::Contiguous,
                ReferenceAddress::External { .. } => IndexedMemoryBase::External,
                ReferenceAddress::Borrowed { .. } => IndexedMemoryBase::Borrowed,
                ReferenceAddress::Components(_) => IndexedMemoryBase::Components,
            },
            _ => unreachable!(),
        };
        let mut state = IndexedReferenceEmission { builder: self, base };
        let emitter = IndexedMemoryEmitter {
            offset_emitter: IndexedOffsetEmitter {
                context: std::ptr::from_mut(&mut state).cast(),
                add: indexed_memory_add, constant_word: indexed_memory_constant,
            },
            select: indexed_memory_select,
        };
        let plan = unsafe { plan_indexed_memory(kind, offset, word, emitter) };
        let source = match plan.source {
            IndexedMemorySource::Dataset => {
                let Place::Element { binding, index, .. } = base else { unreachable!() };
                IndexedSource::Data { binding: *binding, index: *index }
            }
            IndexedMemorySource::Tile => {
                let Place::TileElement { tile, index, .. } = base else { unreachable!() };
                IndexedSource::Tile { tile: *tile, index: *index }
            }
            IndexedMemorySource::View => {
                let Place::ViewElement { address, index, stride, .. } = base else { unreachable!() };
                IndexedSource::View { address: *address, index: *index, stride: *stride }
            }
            IndexedMemorySource::Application => {
                let Place::ApplicationElement { handle, identity, index, stride, .. } = base else { unreachable!() };
                let (address, index, stride) = self.application_memory(
                    *handle, *identity, *index, *stride, write, Some(plan.offset), [(scalar, plan.byte)], span,
                )?;
                IndexedSource::View { address, index, stride: ElementStride::Constant(u64::from(stride)) }
            }
            IndexedMemorySource::ReferenceView => {
                let Place::Reference { address: ReferenceAddress::Contiguous(address), .. } = base else { unreachable!() };
                IndexedSource::View { address: *address, index: plan.reference_index, stride: ElementStride::Constant(0) }
            }
            IndexedMemorySource::Pointer => {
                let Place::Reference { address: ReferenceAddress::External { address, .. }, .. } = base else { unreachable!() };
                IndexedSource::Pointer { address: *address, index: plan.reference_index, stride: 0, aliases: Vec::new() }
            }
            IndexedMemorySource::BorrowedPointer => {
                let Place::Reference { address: ReferenceAddress::Borrowed { address, borrow, .. }, .. } = base else { unreachable!() };
                IndexedSource::Pointer { address: *address, index: plan.reference_index, stride: 0, aliases: borrow.aliases(&|_| true) }
            }
            IndexedMemorySource::SelectedView => IndexedSource::View {
                address: plan.registers, index: plan.reference_index, stride: ElementStride::Constant(0),
            },
        };
        Ok((source, plan.offset, plan.byte))
    }

    pub(super) fn indexed_local_word(&self, base: &Place, word: u32) -> (std::ops::Range<usize>, u32) {
        let (Place::Local(_, _, storage) | Place::ReadOnlyLocal(_, _, storage, _)) = base else { unreachable!() };
        (storage.clone(), indexed_local_byte(base, &self.locals, word))
    }
}
