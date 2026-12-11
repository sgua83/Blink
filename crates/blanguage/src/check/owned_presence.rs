//! 局部拥有关系复用原条件及真实控制值；不形成运行时拥有表。
use super::*;
use application::Ownership;
use returns::Returned;

#[derive(Clone)]
#[repr(C)]
pub(super) struct PresenceInput {
    identity: ValueIdentity,
    register: Reg,
    facts: bounds::CapturedConditionInput,
}

impl PresenceInput {
    fn capture(value: &Value) -> Self {
        Self {
            identity: value.identity(),
            register: value.regs[0],
            facts: bounds::CapturedConditionInput::capture(value, 0),
        }
    }
}

#[repr(C, u32)]
pub(super) enum Presence {
    None = 0,
    All = 1,
    Input(PresenceInput) = 2,
    Selected(Comparison, ownership::ApplicationIndex, ownership::ApplicationIndex) = 3,
    Not(PresenceNode) = 4,
    Both(PresenceNode, PresenceNode) = 5,
    Either(PresenceNode, PresenceNode) = 6,
}

use ownership::{
    PositionIndex, PositionView, POSITION_VIEW,
    position_equal, position_index, required_index, retain_shared_positions,
};
use std::ffi::c_void;

type Address = *mut c_void;
fn pointer<T>(value: &T) -> Address { (value as *const T).cast_mut().cast() }

#[repr(C)]
#[derive(Clone, Copy)]
pub(in crate::check) struct PresenceSelection { operation: u32, a: PositionIndex, b: PositionIndex }

#[repr(C)]
pub(in crate::check) struct PresenceView {
    payload_offset: usize,
    first_index_offset: usize,
    ownership_payload_offset: usize,
    positions: &'static PositionView,
    width: usize,
}

pub(in crate::check) const PRESENCE_VIEW: PresenceView = PresenceView {
    payload_offset: size_of::<u32>().next_multiple_of(align_of::<Presence>()),
    first_index_offset: size_of::<Comparison>().next_multiple_of(align_of::<ownership::ApplicationIndex>()),
    ownership_payload_offset: size_of::<u32>().next_multiple_of(align_of::<Ownership>()),
    positions: &POSITION_VIEW,
    width: size_of::<Presence>(),
};

#[repr(u32)]
pub(in crate::check) enum SharedNodeKind { Position = 0, Presence = 1 }

pub(in crate::check) unsafe extern "C" fn capture_input(output: Address, value: Address) {
    let value = PresenceInput::capture(unsafe { &*value.cast::<Value>() });
    unsafe { *output.cast::<Presence>() = Presence::Input(value); }
}

pub(in crate::check) unsafe extern "C" fn drop_payload(value: Address, kind: SharedNodeKind) {
    unsafe {
        match kind {
            SharedNodeKind::Position => value.cast::<Position>().drop_in_place(),
            SharedNodeKind::Presence => value.cast::<PresenceInput>().drop_in_place(),
        }
    }
}

#[repr(transparent)]
pub(in crate::check) struct PresenceNode(std::ptr::NonNull<Presence>);
unsafe impl Send for PresenceNode {}
unsafe impl Sync for PresenceNode {}

impl PresenceNode {
    pub(in crate::check) fn new(mut value: Presence) -> Self {
        const { assert!(align_of::<Presence>() <= 16); }
        let node = unsafe { publish_presence(std::ptr::from_mut(&mut value).cast(), &PRESENCE_VIEW) };
        Self(unsafe { std::ptr::NonNull::new_unchecked(node.cast()) })
    }
}
impl std::ops::Deref for PresenceNode {
    type Target = Presence;
    fn deref(&self) -> &Presence { unsafe { self.0.as_ref() } }
}
impl AsRef<Presence> for PresenceNode { fn as_ref(&self) -> &Presence { self } }
impl Clone for PresenceNode {
    fn clone(&self) -> Self { unsafe { retain_shared_positions(self.0.cast().as_ptr()) }; Self(self.0) }
}
impl Drop for PresenceNode {
    fn drop(&mut self) { unsafe { release_shared_presence(self.0.cast().as_ptr(), &PRESENCE_VIEW, drop_payload) }; }
}
impl PartialEq for PresenceNode { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
impl Eq for PresenceNode {}
impl PartialOrd for PresenceNode { fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) } }
impl Ord for PresenceNode {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        if self.0 == other.0 { return std::cmp::Ordering::Equal; }
        self.as_ref().cmp(other.as_ref())
    }
}

unsafe extern "C" fn condition_substitute(output: Address, value: Address, inputs: Address, a: PositionIndex, b: PositionIndex) {
    let inputs = unsafe { &*inputs.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let omitted = |index: PositionIndex| if index.kind == 2 { Some(unsafe { *index.identity.cast::<ValueIdentity>() }) } else { None };
    let (a, b) = (omitted(a), omitted(b));
    let substituted = unsafe { &*value.cast::<bounds::Condition>() }.substitute_values_with(|id| {
        if Some(id) == a || Some(id) == b { None } else { inputs.get(&id) }
    });
    unsafe { output.cast::<bounds::Condition>().write(substituted); }
}

unsafe extern "C" fn input_offset(inputs: Address, index: PositionIndex) -> u32 {
    let inputs = unsafe { &*inputs.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let found = match unsafe { required_index(index) } {
        ownership::ApplicationIndex::Constant(_) => false,
        ownership::ApplicationIndex::Value(id, _) => inputs.get(&id).is_some_and(|proof| proof.domains(0).contains(&IndexDomain::Offset(id, 1))),
    };
    u32::from(found)
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(in crate::check) struct PresenceHost {
    layout: &'static PresenceView,
    drop_payload: unsafe extern "C" fn(Address, SharedNodeKind),
    position_equal: unsafe extern "C" fn(Address, Address) -> u32,
    condition_substitute: unsafe extern "C" fn(Address, Address, Address, PositionIndex, PositionIndex),
    input_offset: unsafe extern "C" fn(Address, PositionIndex) -> u32,
    condition_query: unsafe extern "C" fn(&bounds::Clause) -> u32,
}

pub(in crate::check) const PRESENCE_HOST: PresenceHost = PresenceHost {
    layout: &PRESENCE_VIEW, drop_payload, position_equal, condition_substitute, input_offset, condition_query: bounds::condition_query,
};

#[repr(C)]
struct EmitBranch { value: Address, slot: usize, condition: Reg, either: u32 }

#[repr(C)]
struct EmitHost {
    layout: &'static PresenceView,
    constant: unsafe extern "C" fn(Address, u32, u32) -> Reg,
    compare: unsafe extern "C" fn(Address, u32, Reg, Reg) -> Reg,
    invert: unsafe extern "C" fn(Address, Reg) -> Reg,
    slot: unsafe extern "C" fn(Address) -> usize,
    store: unsafe extern "C" fn(Address, usize, Reg),
    load: unsafe extern "C" fn(Address, usize) -> Reg,
    scoped_branch: unsafe extern "C" fn(Address, EmitBranch),
    swap_code: unsafe extern "C" fn(Address, Address),
    fixed_store: unsafe extern "C" fn(Address, Address, usize, Reg),
    branch: unsafe extern "C" fn(Address, Reg, Address, Address),
}

const EMITTER: EmitHost = EmitHost {
    layout: &PRESENCE_VIEW, constant: emit_constant, compare: emit_compare,
    invert: emit_invert, slot: bool_slot, store: store_bool, load: load_bool,
    scoped_branch, swap_code, fixed_store, branch: emit_branch,
};

unsafe extern "C" {
    #[link_name = "bootstrap.ownership_position::publish_presence"]
    fn publish_presence(value: Address, layout: &PresenceView) -> Address;
    #[link_name = "bootstrap.ownership_position::release_shared_presence"]
    fn release_shared_presence(value: Address, layout: &PresenceView, drop_payload: unsafe extern "C" fn(Address, SharedNodeKind));
    #[link_name = "bootstrap.ownership_position::clone_ownership"]
    fn source_clone_ownership(output: Address, source: Address, layout: &PresenceView, drop_payload: unsafe extern "C" fn(Address, SharedNodeKind));
    #[link_name = "bootstrap.ownership_presence::relation"]
    pub(in crate::check) fn source_relation(output: Address, value: PresenceSelection, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::compare"]
    fn source_compare(a: Address, b: Address, host: PresenceHost) -> i32;
    #[link_name = "bootstrap.ownership_presence::same_presence"]
    pub(in crate::check) fn source_same_presence(a: Address, b: Address, layout: &PresenceView) -> u32;
    #[link_name = "bootstrap.ownership_presence::uses_index_direct"]
    pub(in crate::check) fn source_uses_index_direct(value: Address, wanted: PositionIndex, layout: &PresenceView) -> u32;
    #[link_name = "bootstrap.ownership_presence::uses_index"]
    fn source_uses_index(value: Address, wanted: PositionIndex, host: PresenceHost) -> u32;
    #[link_name = "bootstrap.ownership_presence::from_value"]
    fn source_from_value(output: Address, value: Address, constant: u32, layout: &PresenceView,
        capture: unsafe extern "C" fn(Address, Address), drop_payload: unsafe extern "C" fn(Address, SharedNodeKind));
    #[link_name = "bootstrap.ownership_presence::combine"]
    pub(in crate::check) fn source_combine(left: Address, right: Address, any: u32, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::negate"]
    pub(in crate::check) fn source_negate(value: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::selected"]
    fn source_selected(output: Address, position: Address, wanted: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::condition"]
    fn source_condition(output: Address, value: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::clone_presence"]
    pub(in crate::check) fn source_clone_presence(output: Address, source: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::ownership_may_own"]
    fn source_may_own(value: Address, host: PresenceHost) -> u32;
    #[link_name = "bootstrap.ownership_presence::ownership_available"]
    fn source_available(value: Address, host: PresenceHost) -> u32;
    #[link_name = "bootstrap.ownership_presence::ownership_presence"]
    pub(in crate::check) fn source_presence(output: Address, value: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::ownership_from_presence"]
    pub(in crate::check) fn source_from_presence(output: Address, value: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::ownership_either"]
    pub(in crate::check) fn source_either(output: Address, a: Address, b: Address, choice: Address, has_choice: u32, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::ownership_restricted"]
    fn source_restricted(output: Address, value: Address, when: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::ownership_compatible"]
    pub(in crate::check) fn source_compatible(a: Address, b: Address, inputs: Address, path: Address, host: PresenceHost) -> u32;
    #[link_name = "bootstrap.ownership_presence::emit_presence"]
    fn source_emit_presence(context: Address, value: Address, host: EmitHost) -> Reg;
    #[link_name = "bootstrap.ownership_presence::emit_presence_branch"]
    fn source_emit_branch(context: Address, work: EmitBranch, right: Address, fixed: Address, host: EmitHost);
    #[link_name = "bootstrap.ownership_presence::merge_output_guards"]
    fn merge_output_guards(values: Address, declared: *mut u8, components: *const usize, count: usize, when: Address, host: PresenceHost);
    #[link_name = "bootstrap.ownership_presence::finish_output_guards"]
    fn finish_output_guards(values: Address, declared: *const u8, count: usize, host: PresenceHost);
}

struct Emission<'a, 'w> { builder: &'a mut Builder<'w>, origin: Option<&'a Arc<GeneratedOrigin>> }
impl Emission<'_, '_> {
    fn emit(&mut self, kind: InstKind) {
        match self.origin {
            Some(origin) => self.builder.code.push(Inst::generated(kind, origin.clone())),
            None => self.builder.emit(kind),
        }
    }
    fn value(&mut self, scalar: Scalar, instruction: impl FnOnce(Reg) -> InstKind) -> Reg {
        let dst = self.builder.reg(scalar);
        self.emit(instruction(dst));
        dst
    }
}
unsafe extern "C" fn emit_constant(context: Address, value: u32, index: u32) -> Reg {
    let scalar = if index == 0 { Scalar::Bool } else { Scalar::U32 };
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.value(scalar, |dst| InstKind::Constant(dst, scalar, Bits::from(value)))
}
unsafe extern "C" fn emit_compare(context: Address, operation: u32, a: Reg, b: Reg) -> Reg {
    let op = BinaryOp::Compare([Comparison::Equal, Comparison::NotEqual, Comparison::Less, Comparison::Greater, Comparison::LessEqual, Comparison::GreaterEqual][operation as usize]);
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.value(Scalar::Bool, |dst| InstKind::Binary { dst, op, a, b })
}
unsafe extern "C" fn emit_invert(context: Address, a: Reg) -> Reg {
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.value(Scalar::Bool, |dst| InstKind::Unary { dst, op: UnaryOp::LogicalNot, a })
}
unsafe extern "C" fn bool_slot(context: Address) -> usize {
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.builder.local_slots(&Ty::scalar(Scalar::Bool)).0[0]
}
unsafe extern "C" fn store_bool(context: Address, slot: usize, value: Reg) {
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.emit(InstKind::StoreLocal(slot, value));
}
unsafe extern "C" fn load_bool(context: Address, slot: usize) -> Reg {
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.value(Scalar::Bool, |dst| InstKind::LoadLocal(dst, slot))
}
unsafe extern "C" fn scoped_branch(context: Address, work: EmitBranch) {
    let (mut right, mut fixed) = (Vec::<Inst>::new(), Vec::<Inst>::new());
    unsafe { source_emit_branch(context, work, std::ptr::from_mut(&mut right).cast(), std::ptr::from_mut(&mut fixed).cast(), EMITTER); }
}
unsafe extern "C" fn swap_code(context: Address, code: Address) {
    std::mem::swap(&mut unsafe { &mut *context.cast::<Emission<'_, '_>>() }.builder.code, unsafe { &mut *code.cast::<Vec<Inst>>() });
}
unsafe extern "C" fn fixed_store(context: Address, code: Address, slot: usize, value: Reg) {
    let kind = InstKind::StoreLocal(slot, value);
    let store = match unsafe { &*context.cast::<Emission<'_, '_>>() }.origin {
        Some(origin) => Inst::generated(kind, origin.clone()),
        None => Inst::new(kind),
    };
    unsafe { &mut *code.cast::<Vec<Inst>>() }.push(store);
}
unsafe extern "C" fn emit_branch(context: Address, condition: Reg, yes: Address, no: Address) {
    let (yes, no) = (std::mem::take(unsafe { &mut *yes.cast::<Vec<Inst>>() }), std::mem::take(unsafe { &mut *no.cast::<Vec<Inst>>() }));
    unsafe { &mut *context.cast::<Emission<'_, '_>>() }.emit(InstKind::If { condition, yes, no });
}

pub(in crate::check) struct OutputGuards { values: Vec<Presence>, declared: Vec<u8> }
impl OutputGuards {
    pub(in crate::check) fn new(count: usize) -> Self {
        let mut values = Vec::new();
        values.resize_with(count, || Presence::None);
        Self { values, declared: vec![0; count] }
    }
    pub(in crate::check) fn merge(&mut self, components: &[usize], when: &Presence) {
        unsafe { merge_output_guards(self.values.as_mut_ptr().cast(), self.declared.as_mut_ptr(), components.as_ptr(), components.len(), pointer(when), PRESENCE_HOST); }
    }
    pub(in crate::check) fn finish(mut self) -> Vec<Presence> {
        unsafe { finish_output_guards(self.values.as_mut_ptr().cast(), self.declared.as_ptr(), self.values.len(), PRESENCE_HOST); }
        self.values
    }
}
pub(super) mod path {
    use super::*;
    use crate::ir::properties::{DATASET_PATH_TYPES, Host as TypeHost};
    use ownership::{PositionView, POSITION_VIEW};
    use residency::Residency;
    use std::{ffi::c_void, mem::MaybeUninit, ptr};

    type Read = *const c_void;
    type Write = *mut c_void;

    fn read<T>(value: &T) -> Read { ptr::from_ref(value).cast() }
    fn write<T>(value: &mut T) -> Write { ptr::from_mut(value).cast() }

    struct Refinement<'a, 'b> {
        builder: &'a Builder<'b>,
        assumption: Option<&'a bounds::Condition>,
        presence: Option<&'a Presence>,
    }

    #[repr(C)]
    struct Branch { condition: Read, yes: Read, no: Read }
    #[repr(C)]
    struct ResidencyHost {
        branch: unsafe extern "C" fn(Read) -> Branch,
        truth: unsafe extern "C" fn(Read, Read) -> u32,
        copy: unsafe extern "C" fn(Read, Write),
        join: unsafe extern "C" fn(Read, Write, Branch),
    }

    #[repr(C)]
    struct ModelHost {
        refine: unsafe extern "C" fn(Read, Write) -> usize,
        child: unsafe extern "C" fn(Write, usize) -> Write,
    }

    #[repr(C)]
    pub(super) struct Metadata { node: Read, ty: Read, place: Read, ownership: Read, kind: u32 }
    #[repr(C)]
    struct Field { ty: Read, offset: u32 }
    #[repr(C)]
    struct MetadataHost {
        types: TypeHost,
        field: unsafe extern "C" fn(Read, usize) -> Field,
        child: unsafe extern "C" fn(Read, usize) -> Metadata,
        resolved_kind: unsafe extern "C" fn(Write, Read) -> u32,
        apply: unsafe extern "C" fn(Write, Read, u32),
        project: unsafe extern "C" fn(Write, Read, Read, Field, Metadata, u32, u32),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_path::ownership_kind"]
        fn b_ownership_kind(value: Read) -> u32;
        #[link_name = "bootstrap.ownership_path::ownership"]
        fn b_ownership(kind: u32, truth: u32) -> u32;
        #[link_name = "bootstrap.ownership_path::possible"]
        fn b_possible(truth: u32) -> u32;
        #[link_name = "bootstrap.ownership_path::resolve_path_residency"]
        fn b_residency(context: Read, value: Read, output: Write, host: ResidencyHost);
        #[link_name = "bootstrap.ownership_path::resolve_path_model"]
        fn b_model(context: Read, value: Write, host: ModelHost);
        #[link_name = "bootstrap.ownership_path::update_path_metadata"]
        fn b_metadata(context: Write, value: Metadata, declared: Read, inherited: Read,
            is_field: u32, forget: u32, resolved: u32, host: MetadataHost);
        #[link_name = "bootstrap.ownership_path::path_overlaps"]
        fn b_overlap(changed: Read, value: Read, positions: PositionView, contains: unsafe extern "C" fn(Read, Read) -> u32) -> u32;
    }

    fn truth(value: Option<bool>) -> u32 { value.map_or(2, u32::from) }

    pub(in crate::check) fn ownership_code(value: &Ownership) -> u32 {
        unsafe { b_ownership_kind(read(value)) }
    }

    pub(in crate::check) fn resolved_ownership_code(builder: &Builder<'_>, value: &Ownership, assuming: Option<&bounds::Condition>) -> u32 {
        let known = match value {
            Ownership::Conditional(when) => truth(builder.condition_truth(&when.condition(), assuming)),
            _ => 2,
        };
        unsafe { b_ownership(ownership_code(value), known) }
    }

    pub(in crate::check) fn ownership_in(builder: &Builder<'_>, value: &Ownership, assuming: Option<&bounds::Condition>) -> Ownership {
        match resolved_ownership_code(builder, value, assuming) {
            0 => Ownership::Moved, 1 => Ownership::Owned, 2 => Ownership::Borrowed, _ => value.clone(),
        }
    }

    pub(in crate::check) fn ownership(builder: &Builder<'_>, value: &Ownership, assuming: Option<&Presence>) -> Ownership {
        ownership_in(builder, value, assuming.map(Presence::condition).as_ref())
    }

    pub(in crate::check) fn possible(builder: &Builder<'_>, value: &Presence) -> bool {
        unsafe { b_possible(truth(builder.condition_truth(&value.condition(), None))) != 0 }
    }

    pub(in crate::check) fn initialization(builder: &Builder<'_>, value: &Position, assuming: Option<&Presence>) -> Position {
        ownership::resolve_initialization(builder, value, assuming, assuming.map(Presence::condition).as_ref())
    }

    unsafe extern "C" fn branch(value: Read) -> Branch {
        match unsafe { &*value.cast::<Residency>() } {
            Residency::Selected(when, yes, no) => Branch { condition: read(when.as_ref()), yes: read(yes.as_ref()), no: read(no.as_ref()) },
            _ => Branch { condition: ptr::null(), yes: ptr::null(), no: ptr::null() },
        }
    }

    unsafe extern "C" fn condition(context: Read, when: Read) -> u32 {
        let context = unsafe { &*context.cast::<Refinement<'_, '_>>() };
        truth(context.builder.condition_truth(unsafe { &*when.cast() }, context.assumption))
    }

    unsafe extern "C" fn copy(value: Read, output: Write) {
        unsafe { output.cast::<Residency>().write((&*value.cast::<Residency>()).clone()); }
    }

    unsafe extern "C" fn join(context: Read, output: Write, branch: Branch) {
        let output = output.cast::<Residency>();
        let yes = unsafe { output.read() };
        let no = unsafe { residency_at(context, branch.no) };
        let when = unsafe { &*branch.condition.cast::<bounds::Condition>() };
        unsafe { output.write(Residency::conditional(when.clone(), yes, no)); }
    }

    unsafe fn residency_at(context: Read, value: Read) -> Residency {
        let mut output = MaybeUninit::<Residency>::uninit();
        unsafe {
            b_residency(context, value, output.as_mut_ptr().cast(), ResidencyHost { branch, truth: condition, copy, join });
            output.assume_init()
        }
    }

    pub(in crate::check) fn residency_in(builder: &Builder<'_>, value: &Residency, assumption: Option<&bounds::Condition>) -> Residency {
        let context = Refinement { builder, assumption, presence: None };
        unsafe { residency_at(read(&context), read(value)) }
    }

    pub(in crate::check) fn resolve_residency(builder: &Builder<'_>, value: &Residency, assuming: Option<&Presence>) -> Residency {
        residency_in(builder, value, assuming.map(Presence::condition).as_ref())
    }

    unsafe extern "C" fn refine_model(raw: Read, value: Write) -> usize {
        let context = unsafe { &*raw.cast::<Refinement<'_, '_>>() };
        match unsafe { &mut *value.cast::<Returned>() } {
            Returned::Dataset(data) => {
                data.ownership = ownership_in(context.builder, &data.ownership, context.assumption);
                data.residency = unsafe { residency_at(raw, read(&data.residency)) };
                if let Some(position) = &mut data.initialization {
                    *position = ownership::resolve_initialization(context.builder, position, context.presence, context.assumption);
                }
                0
            }
            Returned::OwnedValue(value) => {
                value.ownership = ownership_in(context.builder, &value.ownership, context.assumption);
                value.payloads.len()
            }
            _ => 0,
        }
    }

    unsafe extern "C" fn model_child(value: Write, index: usize) -> Write {
        let Returned::OwnedValue(value) = (unsafe { &mut *value.cast::<Returned>() }) else { unsafe { std::hint::unreachable_unchecked() } };
        value.payloads[index].as_deref_mut().map_or(ptr::null_mut(), write)
    }

    pub(in crate::check) fn resolve_model(builder: &Builder<'_>, value: &mut Returned, presence: Option<&Presence>) {
        let assumption = presence.map(Presence::condition);
        let context = Refinement { builder, assumption: assumption.as_ref(), presence };
        unsafe { b_model(read(&context), write(value), ModelHost { refine: refine_model, child: model_child }); }
    }

    impl Metadata {
        pub(super) fn dataset(data: &application::Data) -> Self {
            Self { node: read(data), ty: ptr::null(), place: data.place.as_ref().map_or(ptr::null(), read), ownership: read(&data.ownership), kind: 2 }
        }

        pub(super) fn aggregate(value: &owned_values::OwnedValuePayload) -> Self {
            Self { node: read(value), ty: read(&value.value.ty), place: value.place.as_ref().map_or(ptr::null(), read), ownership: read(&value.ownership), kind: 3 }
        }

        pub(super) fn returned(value: &Returned) -> Self {
            match value {
                Returned::Dataset(data) => Self::dataset(data),
                Returned::OwnedValue(value) => Self::aggregate(value),
                _ => Self { node: ptr::null(), ty: ptr::null(), place: ptr::null(), ownership: ptr::null(), kind: 0 },
            }
        }
    }

    unsafe extern "C" fn metadata_field(ty: Read, index: usize) -> Field {
        let (offset, ty) = unsafe { &*ty.cast::<Ty>() }.aggregate_part(index);
        Field { ty: read(ty), offset }
    }

    unsafe extern "C" fn metadata_child(value: Read, index: usize) -> Metadata {
        let owner = unsafe { &*value.cast::<owned_values::OwnedValuePayload>() };
        Metadata::returned(owner.payloads[index].as_deref().unwrap())
    }

    unsafe extern "C" fn metadata_resolved_kind(context: Write, value: Read) -> u32 {
        resolved_ownership_code(unsafe { &*context.cast() }, unsafe { &*value.cast() }, None)
    }

    unsafe extern "C" fn contains_position(changed: Read, value: Read) -> u32 {
        u32::from(unsafe { &*changed.cast::<BTreeSet<Position>>() }.contains(unsafe { &*value.cast() }))
    }

    unsafe extern "C" fn metadata_apply(context: Write, place: Read, forget: u32) {
        let builder = unsafe { &mut *context.cast::<Builder<'_>>() };
        let place = unsafe { &*place.cast::<Place>() };
        if forget == 0 {
            builder.initialize(place);
        } else {
            let changed: BTreeSet<Position> = place.owned_positions().unwrap().into_iter().collect();
            builder.initialized.retain(|position| unsafe {
                b_overlap(read(&changed), read(position), POSITION_VIEW, contains_position) == 0
            });
        }
    }

    unsafe extern "C" fn metadata_project(context: Write, ty: Read, place: Read, field: Field, value: Metadata, forget: u32, resolved: u32) {
        let (ty, child, place) = unsafe { (&*ty.cast::<Ty>(), &*field.ty.cast::<Ty>(), &*place.cast::<Place>()) };
        let components = owned_records::field_components(ty, child, field.offset);
        let place = place.clone().project(child.clone(), &components);
        unsafe { b_metadata(context, value, field.ty, read(&place), 1, forget, resolved, METADATA); }
    }

    const METADATA: MetadataHost = MetadataHost {
        types: DATASET_PATH_TYPES, field: metadata_field, child: metadata_child,
        resolved_kind: metadata_resolved_kind, apply: metadata_apply, project: metadata_project,
    };

    pub(super) fn metadata(builder: &mut Builder<'_>, value: Metadata, forget: u32, resolved: u32) {
        unsafe { b_metadata(write(builder), value, ptr::null(), ptr::null(), 0, forget, resolved, METADATA); }
    }
}

impl Clone for Presence {
    fn clone(&self) -> Self {
        let mut out = Self::None;
        unsafe { source_clone_presence(pointer(&mut out), pointer(self), PRESENCE_HOST); }
        out
    }
}
impl Clone for Ownership {
    fn clone(&self) -> Self {
        let mut out = Self::Moved;
        unsafe { source_clone_ownership(pointer(&mut out), pointer(self), &PRESENCE_VIEW, drop_payload); }
        out
    }
}
impl PartialEq for Presence { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
impl Eq for Presence {}
impl PartialOrd for Presence { fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) } }
impl Ord for Presence {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        unsafe { source_compare(pointer(self), pointer(other), PRESENCE_HOST) }.cmp(&0)
    }
}
impl Presence {
    pub(super) fn uses_index(&self, index: ownership::ApplicationIndex) -> bool {
        unsafe { source_uses_index(pointer(self), position_index(Some(&index)), PRESENCE_HOST) != 0 }
    }
    pub(super) fn indices(operator: Comparison, a: ownership::ApplicationIndex, b: ownership::ApplicationIndex) -> Self {
        let mut out = Self::None;
        let sel = PresenceSelection { operation: operator as u32, a: position_index(Some(&a)), b: position_index(Some(&b)) };
        unsafe { source_relation(pointer(&mut out), sel, PRESENCE_HOST); }
        out
    }
    pub(super) fn input(value: &Value) -> Self {
        let constant = match value.constant.as_deref() { Some([0]) => 1, Some([_]) => 2, _ => 0 };
        let mut out = Self::None;
        unsafe { source_from_value(pointer(&mut out), pointer(value), constant, &PRESENCE_VIEW, capture_input, drop_payload); }
        out
    }
    pub(super) fn not(mut self) -> Self { unsafe { source_negate(pointer(&mut self), PRESENCE_HOST); } self }
    pub(super) fn and(mut self, mut other: Self) -> Self { unsafe { source_combine(pointer(&mut self), pointer(&mut other), 0, PRESENCE_HOST); } self }
    pub(super) fn or(mut self, mut other: Self) -> Self { unsafe { source_combine(pointer(&mut self), pointer(&mut other), 1, PRESENCE_HOST); } self }
    pub(super) fn selected(position: &Position, wanted: &Position) -> Self {
        let mut out = Self::None;
        unsafe { source_selected(pointer(&mut out), pointer(position), pointer(wanted), PRESENCE_HOST); }
        out
    }
    pub(super) fn condition(&self) -> bounds::Condition {
        let mut out = std::mem::MaybeUninit::<bounds::Condition>::uninit();
        unsafe { source_condition(out.as_mut_ptr().cast(), pointer(self), PRESENCE_HOST); out.assume_init() }
    }
}
impl Ownership {
    pub(super) fn may_own(&self) -> bool { unsafe { source_may_own(pointer(self), PRESENCE_HOST) != 0 } }
    pub(super) fn available(&self) -> bool { unsafe { source_available(pointer(self), PRESENCE_HOST) != 0 } }
    pub(super) fn presence(&self) -> Presence {
        let mut out = Presence::None;
        unsafe { source_presence(pointer(&mut out), pointer(self), PRESENCE_HOST); }
        out
    }
    pub(super) fn from_presence(mut value: Presence) -> Self {
        let mut out = Self::Moved;
        unsafe { source_from_presence(pointer(&mut out), pointer(&mut value), PRESENCE_HOST); }
        out
    }
    pub(super) fn loop_compatible(&self, other: &Self, inputs: &BTreeMap<ValueIdentity, bounds::Proof>, path: &bounds::Clause) -> bool {
        unsafe { source_compatible(pointer(self), pointer(other), pointer(inputs), pointer(path), PRESENCE_HOST) != 0 }
    }
    pub(super) fn either(a: &Self, b: &Self, choice: Option<&Presence>) -> Self {
        let mut out = Self::Moved;
        let selected = choice.map_or(std::ptr::null_mut(), pointer);
        unsafe { source_either(pointer(&mut out), pointer(a), pointer(b), selected, u32::from(choice.is_some()), PRESENCE_HOST); }
        out
    }
    pub(super) fn restricted(&self, when: &Presence) -> Self {
        let mut out = Self::Moved;
        unsafe { source_restricted(pointer(&mut out), pointer(self), pointer(when), PRESENCE_HOST); }
        out
    }
}
impl Returned{
    pub(super) fn restrict_owned(&mut self,when:&Presence){match self{Self::Dataset(data)=>data.ownership=data.ownership.restricted(when),Self::OwnedValue(value)=>value.restrict_owned(when),_=>{}}}
}
impl Builder<'_>{
    pub(super) fn resolve_owned_initialization(&self,value:&Position,assuming:Option<&Presence>)->Position{path::initialization(self,value,assuming)}
    pub(super) fn resolve_owned_residency(&self,value:&residency::Residency,assuming:Option<&Presence>)->residency::Residency{path::resolve_residency(self,value,assuming)}
    pub(super) fn owned_possible(&self,value:&Presence)->bool{path::possible(self,value)}
    pub(super) fn resolve_ownership(&self,value:&Ownership,assuming:Option<&Presence>)->Ownership{path::ownership(self,value,assuming)}
    pub(super) fn resolve_owned_model(&self,value:&mut Returned,assuming:Option<&Presence>){path::resolve_model(self,value,assuming)}
    pub(super) fn prepare_owned_read(&mut self,value:&Returned){path::metadata(self,path::Metadata::returned(value),0,0)}
    pub(super) fn prepare_owned_value(&mut self,value:&owned_values::OwnedValuePayload){path::metadata(self,path::Metadata::aggregate(value),0,0)}
    pub(super) fn prepare_owned_data(&mut self,value:&application::Data){path::metadata(self,path::Metadata::dataset(value),0,0)}
    pub(super) fn prepare_selected_owned_read(&mut self,value:&owned_values::OwnedValuePayload){path::metadata(self,path::Metadata::aggregate(value),0,1)}
    pub(super) fn forget_owned_metadata(&mut self,value:&Returned){path::metadata(self,path::Metadata::returned(value),1,0)}
    pub(super) fn forget_owned_value(&mut self,value:&owned_values::OwnedValuePayload){path::metadata(self,path::Metadata::aggregate(value),1,0)}
    pub(super) fn presence_register(&mut self, value: &Presence, origin: Option<&Arc<GeneratedOrigin>>) -> Reg {
        let mut emission = Emission { builder: self, origin };
        unsafe { source_emit_presence(std::ptr::from_mut(&mut emission).cast(), pointer(value), EMITTER) }
    }
    pub(super) async fn owned_when(&mut self,value:&Presence,branch_origin:Option<Arc<GeneratedOrigin>>,condition_origin:Option<Arc<GeneratedOrigin>>,body:impl std::ops::AsyncFnOnce(&mut Self)->Result<()>)->Result<()>{
        let projected = value.condition();
        match self.condition_truth(&projected,None){
            Some(false)=>Ok(()),
            Some(true)=>body(self).await,
            None=>{
                let condition=self.presence_register(value,condition_origin.as_ref());let outer=std::mem::take(&mut self.code);let initialized=self.initialized.clone();let path=self.path.clone();
                let unselected=self.env.clone();
                self.path=projected.assume(&path,true);
                body(self).await?;
                self.path=path;
                let selected=self.take_application_initialization_state();
                self.join_initialization(value,selected,initialized);
                self.join_environment_selected(unselected,value,&projected);
                let yes=std::mem::replace(&mut self.code,outer);let kind=InstKind::If{condition,yes,no:Vec::new()};
                if let Some(origin)=branch_origin{self.code.push(Inst::generated(kind,origin));}else{self.emit(kind);}
                Ok(())
            }
        }
    }
}

impl owned_values::OwnedValuePayload {
    pub(super) fn restrict_owned(&mut self,when:&Presence){
        if self.value.ty.has_owned_presence(){self.ownership=self.ownership.restricted(when);}
        else{for payload in self.payloads.iter_mut().flatten(){payload.restrict_owned(when);}}
    }
}
