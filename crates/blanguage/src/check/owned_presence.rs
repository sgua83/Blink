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

    fn condition(&self) -> bounds::Condition { self.facts.project(self.identity) }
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
mod host;
pub(super) use host::OutputGuards;
pub(in crate::check) use host::{
    Host as PresenceHost, HOST as PRESENCE_HOST, PresenceNode, PresenceView, Selection as PresenceSelection,
    SharedNodeKind, PRESENCE_VIEW, capture_input, drop_payload, input_mentions,
    source_clone_presence, source_combine, source_compatible, source_either,
    source_from_presence, source_negate, source_presence, source_relation,
    source_same_presence, source_uses_index_direct,
};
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

impl Clone for Presence { fn clone(&self) -> Self { host::clone_presence(self) } }
impl Clone for Ownership { fn clone(&self) -> Self { host::clone_ownership(self) } }
impl PartialEq for Presence { fn eq(&self, other: &Self) -> bool { host::compare(self, other).is_eq() } }
impl Eq for Presence {}
impl PartialOrd for Presence { fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) } }
impl Ord for Presence { fn cmp(&self, other: &Self) -> std::cmp::Ordering { host::compare(self, other) } }
impl Presence {
    pub(super) fn uses_index(&self, index: ownership::ApplicationIndex) -> bool { host::uses_index(self, index) }
    pub(super) fn indices(operator: Comparison, a: ownership::ApplicationIndex, b: ownership::ApplicationIndex) -> Self { host::relation(operator, a, b) }
    fn loop_condition(&self, inputs: &BTreeMap<ValueIdentity,bounds::Proof>) -> bounds::Condition { host::loop_condition(self, inputs) }
    pub(super) fn input(value: &Value) -> Self { host::from_value(value) }
    pub(super) fn not(self) -> Self { host::negate(self) }
    pub(super) fn and(self, other: Self) -> Self { host::combine(self, other, false) }
    pub(super) fn or(self, other: Self) -> Self { host::combine(self, other, true) }
    pub(super) fn selected(position: &Position, wanted: &Position) -> Self { host::selected_presence(position, wanted) }
    pub(super) fn condition(&self) -> bounds::Condition { host::condition(self) }
}
impl Ownership {
    pub(super) fn may_own(&self) -> bool { host::may_own(self) }
    pub(super) fn available(&self) -> bool { host::available(self) }
    pub(super) fn presence(&self) -> Presence { host::presence(self) }
    pub(super) fn from_presence(value: Presence) -> Self { host::from_presence(value) }
    pub(super) fn loop_compatible(&self, other: &Self, inputs: &BTreeMap<ValueIdentity,bounds::Proof>, path: &bounds::Clause) -> bool { host::compatible(self, other, inputs, path) }
    pub(super) fn either(a: &Self, b: &Self, choice: Option<&Presence>) -> Self { host::either(a, b, choice) }
    pub(super) fn restricted(&self, when: &Presence) -> Self { host::restricted(self, when) }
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
        host::emit_presence(self, value, origin)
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
