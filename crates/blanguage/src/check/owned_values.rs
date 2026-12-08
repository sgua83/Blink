//! 拥有值沿原 Frame 持有资源；记录按字段组合，结果判别实际交付或释放的载荷。
use super::*;
#[path="owned_values/model.rs"]
mod model;
pub(super) use model::{live_data_at, owned_data_at, owned_data_at_mut};
pub(super) use model::{InitialWrite, LoopTarget, initial_root_incomplete, initial_write};
pub(super) use model::{select_aggregate, select_dataset};
use application::{Data, DataPayload, Ownership};
use returns::Returned;
use std::ffi::c_void;

#[repr(u32)]
enum ReleaseEntry { Present, ErrorPosition }

#[derive(Default)]
#[repr(C)]
struct ReleaseTree { phase: u32, index: usize }

#[repr(u32)]
enum TreeReleaseAction { Conditional, Data, Load, Task, User, Field, Variant, Complete }

#[repr(C)]
struct TreeNext {
    action: TreeReleaseAction,
    field: usize,
    condition: Option<owned_presence::PresenceNode>,
}

#[repr(u32)]
enum VariantReleaseAction { Select, Drop, Rest, Complete }

#[derive(Clone, Copy)]
#[repr(C)]
struct BranchCode {
    builder: *mut c_void,
    output: *mut c_void,
    blocks: ir::dataflow::NativeBlocks,
    condition: Reg,
    origin: *const Arc<GeneratedOrigin>,
    swap: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>),
    emit: unsafe extern "C" fn(*mut c_void, *mut InstKind, *const Arc<GeneratedOrigin>),
}

unsafe extern "C" {
    #[link_name = "bootstrap.ownership_release::entry"]
    fn release_entry(owner: *const Ownership, pending: u32, stored_words: u32) -> ReleaseEntry;
    #[link_name = "bootstrap.ownership_release::resume_tree"]
    fn resume_release_tree(tree: &mut ReleaseTree, value: *const Returned, ownership: *mut Ownership,
        ty: *const Ty, placed: u32, fields: ir::properties::FieldHost, presence: &owned_presence::PresenceView) -> TreeNext;
    #[link_name = "bootstrap.ownership_release::resume_variant"]
    fn resume_release_variant(phase: &mut u32, index: usize, count: usize,
        constant: *const Bits, code: BranchCode) -> VariantReleaseAction;
}

fn release_owner(value: &mut Returned) -> &mut OwnedValue {
    let Returned::OwnedValue(owner) = value else { unsafe { std::hint::unreachable_unchecked() } };
    owner
}

fn release_origin(reason: ir::GenerationReason, trigger: Option<ir::GenerationAnchor>) -> Arc<GeneratedOrigin> {
    Arc::new(GeneratedOrigin { reason, trigger })
}

impl Builder<'_>{
 pub(in crate::check) async fn drop_owned_tree(&mut self,value:Returned,retained:&view::Borrow,span:Span)->Result<()>{
  unsafe{self.world.call(self.drop_owned_tree_with(value,retained,span,Self::application_drop)).await}
 }
 pub(in crate::check) async fn drop_owned_tree_with(
  &mut self,value:Returned,retained:&view::Borrow,span:Span,
  drop_dataset:impl std::ops::AsyncFn(&mut Self,&application::Data,&view::Borrow,Span)->Result<()>+Copy,
 )->Result<()>{
  let (owner, place) = match &value {
   Returned::Dataset(data) => (&raw const data.ownership, data.place.as_ref()),
   Returned::OwnedValue(value) => (&raw const value.ownership, value.place.as_ref()),
   _ => (std::ptr::null(), None),
  };
  let stored_words = place.is_some_and(|place| !place.ty().components.is_empty());
  match unsafe { release_entry(owner, u32::from(self.pending_error.is_some()), u32::from(stored_words)) } {
   ReleaseEntry::Present=>unsafe{self.world.call(self.drop_present_owned_tree(value,retained,span,drop_dataset)).await},
   ReleaseEntry::ErrorPosition=>{
    let error=unsafe{self.pending_error.unwrap_unchecked()};let place=unsafe{place.unwrap_unchecked()};
    let status=self.reg(Scalar::U64);self.emit(InstKind::LoadLocal(status,error.slot()));
    let arguments=self.error_position_arguments(place,status,span)?;let consumed=self.reg(Scalar::Bool);
    self.emit(application::runtime_call("error_consumed",arguments,Some(Ty::scalar(Scalar::Bool)),vec![consumed],None,None).kind);
    let no_error=bounds::Condition::guard(bounds::Clause::zero_results([status]));
    let consumed_proof=bounds::Proof::condition(no_error.negate().logical(bounds::Condition::default(),false));
    let retained_owner=owned_presence::Presence::input(&Value{ty:Ty::scalar(Scalar::Bool),regs:vec![consumed],proof:consumed_proof,uniform:false,literal:false,constant:None}).not();
    unsafe{self.world.call(self.owned_when(&retained_owner,None,None,async |builder|unsafe{builder.world.call(builder.drop_present_owned_tree(value,retained,span,drop_dataset)).await})).await}
   }
  }
 }

    async fn drop_present_owned_tree(
        &mut self, mut value: Returned, retained: &view::Borrow, span: Span,
        drop_dataset: impl std::ops::AsyncFn(&mut Self, &Data, &view::Borrow, Span) -> Result<()> + Copy,
    ) -> Result<()> {
        let mut tree = ReleaseTree::default();
        let world = self.world;
        loop {
            let address = &raw mut value;
            let (ownership, ty, placed) = match &mut value {
                Returned::Dataset(data) => (&raw mut data.ownership, std::ptr::null(), 0),
                Returned::OwnedValue(owner) => (
                    &raw mut owner.ownership, &raw const owner.value.ty, u32::from(owner.place.is_some()),
                ),
                _ => (std::ptr::null_mut(), std::ptr::null(), 0),
            };
            let next = unsafe { resume_release_tree(
                &mut tree, address.cast_const(), ownership, ty, placed,
                ir::properties::FIELD_HOST, &owned_presence::PRESENCE_VIEW,
            ) };
            match next.action {
                TreeReleaseAction::Conditional => {
                    let when = unsafe { next.condition.unwrap_unchecked() };
                    let trigger = self.source_site.clone().map(ir::GenerationAnchor::Syntax);
                    let branch = release_origin(ir::GenerationReason::ConditionalDropBranch, trigger.clone());
                    let condition = release_origin(ir::GenerationReason::ConditionalDropCondition, trigger);
                    return unsafe { world.call(self.owned_when(&when, Some(branch), Some(condition), async |builder| {
                        world.call(builder.drop_present_owned_tree(value, retained, span, drop_dataset)).await
                    })).await };
                }
                TreeReleaseAction::Data => {
                    let Returned::Dataset(data) = value else { unsafe { std::hint::unreachable_unchecked() } };
                    self.application_frame(span)?;
                    return drop_dataset(self, &data, retained, span).await;
                }
                TreeReleaseAction::Load => {
                    let owner = release_owner(&mut value);
                    let place = unsafe { owner.place().unwrap_unchecked() };
                    unsafe { world.call(self.read_cleanup_storage(&place, async |builder| {
                        world.call(builder.load_owned_value(owner, span)).await
                    })).await }?;
                }
                TreeReleaseAction::Task => {
                    let Returned::OwnedValue(owner) = value else { unsafe { std::hint::unreachable_unchecked() } };
                    return unsafe { world.call(self.wait_task_value(owner.value, span, async |builder, value| {
                        world.call(builder.drop_owned_tree_with(value, retained, span, drop_dataset)).await
                    })).await };
                }
                TreeReleaseAction::User => {
                    let Returned::OwnedValue(owner) = value else { unsafe { std::hint::unreachable_unchecked() } };
                    return unsafe { world.call(self.drop_user_owned(owner, retained, span)).await };
                }
                TreeReleaseAction::Field => {
                    let index = next.field;
                    let owner = release_owner(&mut value);
                    let field = self.unpack_record(owner, index);
                    unsafe { owner.payloads[index].as_deref_mut().unwrap_unchecked() }.restrict_owned(&owned_presence::Presence::None);
                    let mut remaining = retained.clone();
                    unsafe { world.call(owner.cleanup_borrow(self, &mut remaining)).await }?;
                    unsafe { world.call(self.drop_owned_tree_with(field, &remaining, span, drop_dataset)).await }?;
                }
                TreeReleaseAction::Variant => {
                    let owner = release_owner(&mut value);
                    owner.place = None;
                    return unsafe { world.call(self.drop_variant(owner, 0, retained, span, drop_dataset)).await };
                }
                TreeReleaseAction::Complete => return Ok(()),
            }
        }
    }

    async fn drop_variant(
        &mut self, value: &OwnedValue, index: usize, retained: &view::Borrow, span: Span,
        drop_dataset: impl std::ops::AsyncFn(&mut Self, &Data, &view::Borrow, Span) -> Result<()> + Copy,
    ) -> Result<()> {
        let mut phase = 0;
        let mut constant: Option<Vec<Bits>> = None;
        let mut condition = 0;
        let mut origin = None;
        let mut yes = Vec::<Inst>::new();
        let mut outer = Vec::<Inst>::new();
        let mut output = std::mem::MaybeUninit::<InstKind>::uninit();
        let world = self.world;
        loop {
            let code = BranchCode {
                builder: std::ptr::from_mut(&mut *self).cast(), output: output.as_mut_ptr().cast(),
                blocks: ir::dataflow::NativeBlocks {
                    first: (&raw mut yes).cast(), second: (&raw mut outer).cast(),
                    bytes: std::mem::size_of::<Vec<Inst>>(), take: ir::dataflow::take_block,
                },
                condition, origin: origin.as_ref().map_or(std::ptr::null(), std::ptr::from_ref),
                swap: application::swap_drop_code, emit: application::emit_drop,
            };
            let action = {
                let bits = constant.take();
                let bits = bits.as_ref().map_or(std::ptr::null(), |bits| bits.as_ptr());
                unsafe { resume_release_variant(&mut phase, index, value.payloads.len(), bits, code) }
            };
            match action {
                VariantReleaseAction::Select => {
                    let trigger = self.source_site.clone().map(ir::GenerationAnchor::Syntax);
                    let selected = release_origin(ir::GenerationReason::VariantDropCondition, trigger.clone());
                    let test = self.owned_variant_condition(value, index, span, Some(selected))?;
                    constant = test.constant;
                    if constant.is_none() {
                        condition = test.regs[0];
                        origin = Some(release_origin(ir::GenerationReason::VariantDropBranch, trigger));
                    }
                }
                VariantReleaseAction::Drop => {
                    let field = unsafe { world.call(self.unpack_variant(value, index)).await }?;
                    unsafe { world.call(self.drop_owned_tree_with(field, retained, span, drop_dataset)).await }?;
                }
                VariantReleaseAction::Rest => unsafe {
                    world.call(self.drop_variant(value, index + 1, retained, span, drop_dataset)).await
                }?,
                VariantReleaseAction::Complete => return Ok(()),
            }
        }
    }

    pub(in crate::check) async fn drop_user_owned(&mut self, value: OwnedValue, retained: &view::Borrow, span: Span) -> Result<()> {
        let payload = self.unpack_record(&value, 0);
        self.check_cleanup_movable(&payload, retained, span)?;
        let argument = cooperative::Argument::resource(payload);
        let key = unsafe { value.value.ty.cleanup.as_ref().unwrap_unchecked() }.clone();
        let instance = unsafe {
            self.world.call(self.specialized_arguments(key, std::slice::from_ref(&argument), None, span)).await
        }?;
        let origin = Arc::new(GeneratedOrigin {
            reason: ir::GenerationReason::UserOwnedDrop,
            trigger: self.source_site.clone().map(ir::GenerationAnchor::Syntax),
        });
        unsafe { self.world.call(self.invoke_returned(instance, vec![argument], span, Some(origin), None)).await }?;
        Ok(())
    }
}
// 拥有聚合保持原资源树；间接持有其 CPU 元数据，不扩大设备表达式栈帧。
pub(super) type OwnedValue = Box<OwnedValuePayload>;
pub(super) type OwnedValuePayload =
    crate::codec::contracts::results::OwnedValue<bounds::Proof, Ownership, Place, residency::Residency, prefix::Fields, Position>;
impl OwnedValuePayload {
    pub(super) fn place(&self)->Option<Place>{self.place.clone()}
    pub(super) fn all_available(&self)->bool{model::all_available(self)}
    pub(super) fn available(&self)->bool{model::available(self)}
    pub(super) fn borrow(&mut self){model::borrow(self)}
    pub(super) fn incomplete(&self)->bool{model::incomplete(self)}
    pub(super) async fn loop_compatible(&self,other:&Self,builder:&mut Builder<'_>,span:Span,path:&bounds::Clause,inputs:&BTreeMap<ValueIdentity,bounds::Proof>)->Result<bool>{model::loop_compatible(self,other,builder,span,path,inputs).await}
    pub(super) fn invalidate(&mut self){model::invalidate(self)}
    pub(super) fn invalidate_components(&mut self,components:&[usize],borrowed:Option<ValueIdentity>){model::invalidate_components(self,components,borrowed)}
    pub(super) fn mark_moved(&mut self){model::mark_moved(self)}
    pub(super) fn handles(&self)->Vec<ValueIdentity>{model::handles(self)}
    pub(super) fn resources(&self)->Vec<&Data>{model::resources(self)}
    pub(super) fn any_resource<'a>(&'a self, visit: &mut impl FnMut(&'a Data) -> bool) -> bool {
        model::any_resource(self, visit)
    }
    pub(super) fn visit_resources(&self,visit:&mut impl FnMut(&Data)){model::visit_resources(self,visit)}
    pub(super) fn visit_live_paths(
        &self, visit: impl FnMut(&[usize], &Data, bool) -> std::ops::ControlFlow<()>,
    ) -> std::ops::ControlFlow<()> {
        model::visit_live_paths(self, visit)
    }
    pub(super) fn resources_mut(&mut self,visit:&mut impl FnMut(&mut Data)){model::resources_mut(self,visit)}
}

pub(super) enum StorageLayout {
    Value(Ty),
    Dataset { element: Ty, count: Option<u32> },
}

impl StorageLayout {
    async fn resolve(
        world: &World, ty: &TypeName, context: (&Source, &str, &crate::names::Imports), span: Span,
    ) -> Result<Self> {
        let (source, module, imports) = context;
        let value = unsafe { world.call(world.ty(ty, source, span, module, imports)).await }?;
        if ty.dataset {
            let count = unsafe { world.call(world.shape(&ty.count, source, span, module, imports)).await }?;
            Ok(Self::Dataset { element: value, count })
        } else {
            Ok(Self::Value(value))
        }
    }

    pub(super) fn storage(&self) -> std::borrow::Cow<'_, Ty> {
        match self {
            Self::Value(ty) => std::borrow::Cow::Borrowed(ty),
            Self::Dataset { element, count } => std::borrow::Cow::Owned(Ty::owned_dataset(element.syntax(), *count)),
        }
    }
}

pub(super) async fn storage_type(world:&World,ty:&TypeName,context:(&Source,&str,&crate::names::Imports),span:Span)->Result<Ty> {
    let layout = unsafe { world.call(StorageLayout::resolve(world, ty, context, span)).await }?;
    Ok(match layout {
        StorageLayout::Value(value) => value,
        dataset => dataset.storage().into_owned(),
    })
}

impl Builder<'_> {
    pub(super) async fn expected_storage(&self,ty:&TypeName,span:Span)->Result<Ty> {
        unsafe { self.world.call(storage_type(self.world,ty,(self.scope.source(),self.scope.module(),self.scope.imports()),span)).await }
    }

    pub(super) async fn storage_layout(&self, ty: &TypeName, span: Span) -> Result<StorageLayout> {
        let context = (self.scope.source(), self.scope.module(), self.scope.imports());
        unsafe { self.world.call(StorageLayout::resolve(self.world, ty, context, span)).await }
    }

    pub(super) async fn check_returned_type(
        &self,
        value: &mut Returned,
        expected: &Ty,
        span: Span,
    ) -> Result<()> {
        match value {
            Returned::Dataset(data)=>{if self.application_initialized(data){data.initialization=None;}},
            Returned::OwnedValue(value)=>value.resources_mut(&mut |data|{if self.application_initialized(data){data.initialization=None;}}),
            _=>{},
        }
        match value {
            Returned::Dataset(data) if expected.dataset.is_some() => {
                let count = expected.values.first().copied();
                let element=unsafe { self.world.call(self.expected_storage(expected.dataset.as_deref().unwrap(),span)).await }?;
                self.application_data_type(
                    data,
                    &element,
                    count,
                    span,
                )?;
                data.count = count;
                Ok(())
            }
            Returned::OwnedValue(result) if expected.owns_resources() => {
                self.require_same(expected, &result.value.ty, span)
            }
            Returned::Value(value) if !expected.owns_resources() => {
                self.require_same(expected, &value.ty, span)
            }
            Returned::Unit if expected.name == "void" => Ok(()),
            _ => self.fail(
                span,
                "B224",
                "普通值与拥有资源不能互换，结果交接需要相同载荷与所有权类型",
            ),
        }
    }
    pub(super) async fn require_returned_initialized(&mut self, value: &mut Returned, span: Span) -> Result<()> {
        let complete = |data: &mut Data, elements| {
            if let Some(elements) = elements {
                data.elements = application::ElementFacts::Known(elements);
            }
            data.initialization = None;
        };
        match value {
            Returned::Dataset(data) => {
                let elements = unsafe { self.world.call(self.require_application_initialized(data, span)).await }?;
                complete(data, elements);
            },
            Returned::OwnedValue(value) => {
                let mut checked = Vec::new();
                for data in value.resources() {
                    checked.push(unsafe { self.world.call(self.require_application_initialized(data, span)).await }?);
                }
                let mut checked = checked.into_iter();
                value.resources_mut(&mut |data| complete(data, checked.next().unwrap()));
            },
            _ => {},
        }
        Ok(())
    }


    pub(super) fn value_component(&self, value: &Value, index: usize) -> Value {
        Value {
            ty: Ty::scalar(value.ty.components[index].0),
            regs: vec![value.regs[index]],
            proof: value.projected_proof(&[index]),
            uniform: value.uniform,
            literal: false,
            constant: value.constant.as_ref().map(|v| vec![v[index]]),
        }
    }
    pub(super) async fn incoming_owned_value(&mut self, mut value: Value) -> Result<OwnedValue> {
        value.proof=bounds::Proof::capture(&value);
        let Returned::OwnedValue(result) = unsafe { self.world.call(self.template_returned(value, true)).await }? else {
            unreachable!()
        };
        Ok(result)
    }
    pub(super) async fn read_aggregate(&mut self,expr:&Expr,expected:Option<&Ty>)->Result<Option<(Returned,Option<String>)>> {
        let mut cursor=ReadCursor {phase:0,path:0};let mut facts=ReadFacts {source:0,binding:0,application:0,owns:0,dataset:0,present:0,kind:0,available:0,variants:0,place:0,continuing:0};
        let mut syntax=None;let mut place=None;let mut projection=None;let mut model=None;let mut owner=None;
        loop {
            facts.continuing=u32::from(self.flow.continues());let step=unsafe {read_step(cursor,facts)};cursor=step.cursor;
            match step.need {
                ReadNeed::Inspect=>{let kind=expr.kind();facts.source=match &kind{ExprKind::Name(_)=>1,ExprKind::Member(..)=>2,ExprKind::Index(..)=>3,_=>0};syntax=Some(kind);},
                ReadNeed::Name=>{let ExprKind::Name(name)=syntax.as_ref().unwrap()else{unreachable!()};facts.binding=u32::from(matches!(self.env.get(*name),Some(Binding::Owned(_))));},
                ReadNeed::NameStorage=>{let ExprKind::Name(name)=syntax.as_ref().unwrap()else{unreachable!()};let Some(Binding::Owned(value))=self.env.get(*name)else{unreachable!()};facts.application=u32::from(matches!(value.place.storage(),Place::ApplicationElement{..}));},
                ReadNeed::NameType=>{let ExprKind::Name(name)=syntax.as_ref().unwrap()else{unreachable!()};let Some(Binding::Owned(value))=self.env.get(*name)else{unreachable!()};facts.owns=u32::from(value.place.ty().owns_resources());facts.dataset=u32::from(value.place.ty().dataset.is_some());},
                ReadNeed::Application=>{let ExprKind::Name(name)=syntax.as_ref().unwrap()else{unreachable!()};let Some(Binding::Owned(value))=self.env.get(*name)else{unreachable!()};let place=value.place.clone();model=Some(unsafe {self.world.call(self.application_owned_argument(&place,true,expr.span())).await}?);facts.kind=model.as_ref().unwrap().kind();},
                ReadNeed::ElementType=>facts.owns=u32::from(self.owned_element_type(expr).is_some_and(Ty::owns_resources)),
                ReadNeed::Place=>{place=unsafe {self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
                ReadNeed::Model=>{model=Some(self.owned_place_model(place.as_ref().unwrap()));facts.kind=model.as_ref().unwrap().kind();},
                ReadNeed::Projection=>{projection=self.owned_projection(expr);facts.present=u32::from(projection.is_some());},
                ReadNeed::Projected=>{model=Some(unsafe {self.world.call(self.projected_owned(projection.as_ref().unwrap(),expr.span())).await}?);projection=None;facts.kind=model.as_ref().unwrap().kind();},
                ReadNeed::BadOwned=>return self.fail(expr.span(),"B224","read聚合需要拥有记录、数组或变体"),
                ReadNeed::Available=>{let Returned::OwnedValue(value)=model.as_ref().unwrap()else{unreachable!()};facts.available=u32::from(value.available());},
                ReadNeed::BadAvailable=>return self.fail(expr.span(),"B227","只读借用需要已初始化且未移动的全部活动资源"),
                ReadNeed::Prepare=>{let Returned::OwnedValue(value)=model.as_ref().unwrap()else{unreachable!()};self.prepare_owned_value(value);},
                ReadNeed::Variants=>facts.variants=u32::from(model.as_ref().unwrap().view_value().unwrap().ty.has_variants()),
                ReadNeed::ProjectionPlace=>{let Returned::OwnedValue(value)=model.as_ref().unwrap()else{unreachable!()};place=value.place();facts.place=u32::from(place.is_some());},
                ReadNeed::Initialize=>unsafe {self.world.call(self.require_initialized(place.as_ref().unwrap(),expr.span())).await}?,
                ReadNeed::Load=>{let Returned::OwnedValue(value)=model.as_mut().unwrap()else{unreachable!()};unsafe {self.world.call(self.load_owned_value(value,expr.span())).await}?;},
                ReadNeed::HoldOwned=>{let Returned::OwnedValue(value)=model.as_ref().unwrap()else{unreachable!()};owner=Some(self.hold_binding(Binding::OwnedValue(value.clone())));},
                ReadNeed::Borrow=>{let Returned::OwnedValue(value)=model.as_mut().unwrap()else{unreachable!()};value.borrow();},
                ReadNeed::HoldData=>{let Returned::Dataset(data)=model.as_mut().unwrap()else{unreachable!()};owner=Some(self.hold_binding(Binding::ApplicationData(data.clone())));data.ownership=Ownership::Borrowed;},
                ReadNeed::Return=>return Ok(Some((model.take().unwrap(),owner))),
                ReadNeed::BadRead=>return self.fail(expr.span(),"B224","read需要实际普通值或拥有聚合"),
                ReadNeed::Complete=>return Ok(None),
                ReadNeed::Evaluate=>{model=unsafe {self.world.call(self.evaluate_returned(expr,expected)).await}?;facts.present=u32::from(model.is_some());facts.kind=model.as_ref().map_or(0,Returned::kind);},
                ReadNeed::Member=>{
                    let ExprKind::Member(base,field)=syntax.as_ref().unwrap()else{unreachable!()};let mut cursor=ReadLocalCursor {phase:0};
                    let mut facts=ReadMemberFacts {field:ReadName::of(field),present:0,kind:0,found:0,empty:0,owner:0};
                    let mut parent=None;let mut owner=None;let mut item=None;let mut retained=None;let mut index=0;
                    loop {let step=unsafe {read_member_step(cursor,facts)};cursor=step.cursor;match step.need {
                        ReadMemberNeed::Parent=>{if let Some((value,name))=unsafe {self.world.call(self.read_aggregate(base,None)).await}? {parent=Some(value);owner=name;}facts.present=u32::from(parent.is_some());facts.kind=parent.as_ref().map_or(0,Returned::kind);},
                        ReadMemberNeed::Find=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};index=unsafe {read_field(ReadName::of(field),value.value.ty.fields.len(),&value.value.ty,read_field_name)};facts.found=u32::from(index<value.value.ty.fields.len());},
                        ReadMemberNeed::MissingField=>return self.fail(expr.span(),"B141","拥有值字段不存在"),
                        ReadMemberNeed::Unpack=>{let Returned::OwnedValue(value)=parent.take().unwrap()else{unreachable!()};item=Some(self.unpack_record(&value,index));},
                        ReadMemberNeed::Value=>{let Returned::Value(value)=parent.take().unwrap()else{unreachable!()};item=Some(Returned::value(self.member_value(*value,field,expr.span())?));},
                        ReadMemberNeed::Length=>{let Returned::Dataset(data)=parent.take().unwrap()else{unreachable!()};item=Some(Returned::value(data.length));},
                        ReadMemberNeed::BadField=>return self.fail(expr.span(),"B141","read字段需要实际记录或普通值"),
                        ReadMemberNeed::Item=>facts.kind=item.as_ref().unwrap().kind(),
                        ReadMemberNeed::Retained=>{let value=item.as_ref().unwrap().view_value().unwrap();let borrow=value.proof.typed_view_borrow(&value.ty);facts.empty=u32::from(borrow.empty());facts.owner=u32::from(owner.is_some());retained=Some(borrow);},
                        ReadMemberNeed::Release=>{let binding=self.env.remove(&owner.take().unwrap()).unwrap();unsafe {self.world.call(self.drop_binding(binding,retained.as_ref().unwrap(),expr.span())).await}?;},
                        ReadMemberNeed::Plain=>return Ok(Some((item.take().unwrap(),None))),
                        ReadMemberNeed::Return=>return Ok(Some((item.take().unwrap(),owner))),
                        ReadMemberNeed::Complete=>return Ok(None),
                    }}
                },
                ReadNeed::Index=>{
                    let ExprKind::Index(base,expression)=syntax.as_ref().unwrap()else{unreachable!()};let mut cursor=ReadIndexCursor {phase:0,model:0,index:0};
                    let mut facts=ReadIndexFacts {present:0,kind:0,indexed:0,owns:0,array:0,owner:0,place:0,valid:0,count:0,minimum:0,maximum:0,components:0};
                    let mut parent=None;let mut owner=None;let mut data=None;let mut place=None;let mut packed=None;let mut item=None;let mut index=None;let mut regs=Vec::new();
                    loop {let step=unsafe {read_index_step(cursor,facts)};cursor=step.cursor;match step.need {
                        ReadIndexNeed::Reference=>{data=unsafe {self.world.call(self.application_reference(base)).await}?;facts.present=u32::from(data.is_some());},
                        ReadIndexNeed::Parent=>{if let Some((value,name))=unsafe {self.world.call(self.read_aggregate(base,None)).await}? {parent=Some(value);owner=name;}facts.present=u32::from(parent.is_some());},
                        ReadIndexNeed::Kind=>{facts.kind=parent.as_ref().unwrap().kind();if let Returned::Value(value)=parent.as_ref().unwrap(){facts.indexed=u32::from(value.ty.indexed_count().is_some());}},
                        ReadIndexNeed::ArrayValue=>{let Returned::Value(value)=parent.take().unwrap()else{unreachable!()};item=unsafe {self.world.call(self.array_value_index(*value,expression)).await}?.map(Returned::value);facts.present=u32::from(item.is_some());},
                        ReadIndexNeed::ViewPlace=>{let Returned::Value(value)=parent.take().unwrap()else{unreachable!()};place=unsafe {self.world.call(self.view_value_place(*value,expression)).await}?;facts.present=u32::from(place.is_some());},
                        ReadIndexNeed::Data=>{let Returned::Dataset(value)=parent.take().unwrap()else{unreachable!()};data=Some(application::DataReference::direct(value));},
                        ReadIndexNeed::DataIndex=>{place=unsafe {self.world.call(self.application_index(data.as_ref().unwrap().clone(),expression)).await}?;facts.present=u32::from(place.is_some());},
                        ReadIndexNeed::DataType=>facts.owns=u32::from(place.as_ref().unwrap().ty().owns_resources()),
                        ReadIndexNeed::Plain=>item=Some(Returned::value(unsafe {self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}?)),
                        ReadIndexNeed::Storage=>packed=Some(unsafe {self.world.call(self.read_storage_value(place.as_ref().unwrap(),expr.span(),None)).await}?),
                        ReadIndexNeed::Materialize=>item=Some(unsafe {self.world.call(self.materialize_element(data.as_ref().unwrap(),packed.take(),place.as_ref().unwrap())).await}?),
                        ReadIndexNeed::BorrowElement=>{let Returned::OwnedValue(value)=item.as_mut().unwrap()else{unreachable!()};value.borrow();value.place=place.take();},
                        ReadIndexNeed::Return=>return Ok(Some((item.take().unwrap(),owner))),
                        ReadIndexNeed::BadIndex=>return self.fail(expr.span(),"B224","read下标需要实际数组或存储"),
                        ReadIndexNeed::ArrayType=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};facts.array=u32::from(value.value.ty.array.is_some());if value.value.ty.array.is_some(){facts.count=u64::from(value.value.ty.values[0]);}},
                        ReadIndexNeed::BadArray=>return self.fail(expr.span(),"B224","聚合只读下标需要固定拥有数组"),
                        ReadIndexNeed::Owner=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};facts.owner=u32::from(owner.is_some());facts.place=u32::from(value.place.is_some());},
                        ReadIndexNeed::Hold=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};owner=Some(self.hold_binding(Binding::OwnedValue(value.clone())));},
                        ReadIndexNeed::Expression=>{index=unsafe {self.world.call(self.expr(expression)).await}?;facts.present=u32::from(index.is_some());},
                        ReadIndexNeed::Type=>self.require_same(&Ty::scalar(Scalar::U32),&index.as_ref().unwrap().ty,expr.span())?,
                        ReadIndexNeed::Bounds=>facts.valid=u32::from(self.index_in(index.as_ref().unwrap(),IndexDomain::Fixed(facts.count as u32),facts.count as u32,None)),
                        ReadIndexNeed::BadBounds=>return self.fail(expr.span(),"B137","拥有数组下标有效性无法静态证明"),
                        ReadIndexNeed::Range=>{facts.minimum=u64::from(index.as_ref().unwrap().minimum());facts.maximum=u64::from(index.as_ref().unwrap().maximum());},
                        ReadIndexNeed::Unpack|ReadIndexNeed::First=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};item=Some(self.unpack_record(value,step.position as usize));},
                        ReadIndexNeed::Join=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};let next=self.unpack_record(value,step.position as usize);item.as_mut().unwrap().join(next,false,None);},
                        ReadIndexNeed::SourcePlace=>{let Returned::OwnedValue(value)=parent.as_ref().unwrap()else{unreachable!()};place=value.place();facts.place=u32::from(place.is_some());},
                        ReadIndexNeed::MaterializeArray=>{let Returned::OwnedValue(value)=parent.take().unwrap()else{unreachable!()};place=Some(self.materialize_array(value.value,None).place);},
                        ReadIndexNeed::ArrayPlace=>{place=Some(self.array_index(place.take().unwrap(),index.take().unwrap(),expr.span())?);facts.components=place.as_ref().unwrap().ty().components.len()as u64;},
                        ReadIndexNeed::Component=>{let place=place.as_ref().unwrap();let scalar=place.ty().components[step.position as usize].0;regs.push(unsafe {self.world.call(self.read_place(&place.clone().project(Ty::scalar(scalar),&[step.position as usize]),expr.span(),None)).await}?.regs[0]);},
                        ReadIndexNeed::Rebind=>self.rebind_returned(item.as_mut().unwrap(),std::mem::take(&mut regs)),
                        ReadIndexNeed::ModelKind=>facts.kind=item.as_ref().unwrap().kind(),
                        ReadIndexNeed::SetPlace=>{let Returned::OwnedValue(value)=item.as_mut().unwrap()else{unreachable!()};value.place=place.take();},
                        ReadIndexNeed::BorrowModel=>{let Returned::OwnedValue(value)=item.as_mut().unwrap()else{unreachable!()};value.borrow();},
                        ReadIndexNeed::Complete=>return Ok(None),
                    }}
                },
            }
        }
    }
    // 资源只读取实际位置中的元数据；载荷仍由原Frame持有。
    pub(super) async fn read_storage_value(&mut self,place:&Place,span:Span,element_read_origin:Option<Arc<GeneratedOrigin>>)->Result<Value> {
        let ty=place.ty().clone();let mut regs=Vec::new();
        for(index,(scalar,_))in ty.components.iter().enumerate(){regs.push(unsafe { self.world.call(self.read_place(&place.clone().project(Ty::scalar(*scalar),&[index]),span,element_read_origin.clone())).await }?.regs[0]);}
        let (proof, uniform, _)=unsafe { self.world.call(self.read_owned_proof(place, &regs, &[])).await }?;
        Ok(Value{ty,regs,proof,uniform,literal:false,constant:None})
    }
    pub(super) async fn write_storage_value(&mut self,place:&Place,value:&Value,span:Span,local_origin:Option<Arc<GeneratedOrigin>>)->Result<()> {
        for(index,(scalar,_))in value.ty.components.iter().enumerate(){unsafe { self.world.call(self.write_place(&place.clone().project(Ty::scalar(*scalar),&[index]),self.value_component(value,index),span,local_origin.clone())).await }?;}
        Ok(())
    }
    pub(super) async fn load_owned_value(&mut self,result:&mut OwnedValue,span:Span)->Result<()> {
        if let Some(place)=result.place(){let value=unsafe { self.world.call(self.read_storage_value(&place,span, None)).await }?;result.value.regs=value.regs;result.value.proof=value.proof;}
        Ok(())
    }
    #[inline(never)]
    pub(super) async fn take_owned_value(&mut self, name: &str, span: Span) -> Result<OwnedValue> {
        let Some(Binding::OwnedValue(result)) = self.env.get(name).cloned() else {
            unreachable!()
        };
        let mut model=Returned::OwnedValue(result);self.resolve_owned_model(&mut model,None);let Returned::OwnedValue(mut result)=model else{unreachable!()};
        // 元数据移动不迁移Frame存储；借用在实际调用、改写和释放处交接。
        if result
            .handles()
            .iter()
            .any(|id| self.application_position_borrowed(*id))
        {
            return self.fail(span, "B227", "资源字段仍被游标或位置借用，不能移动拥有值");
        }
        if !result.all_available() {
            return self.fail(span, "B227", "拥有值存在未初始化或已移动的资源字段");
        }
        self.prepare_owned_value(&result);
        if let Some(place)=result.place() {
            unsafe { self.world.call(self.require_place_access(&place,Access::Write,span)).await }?;
            if !result.value.ty.has_variants() {
                unsafe { self.world.call(self.require_initialized(&place,span)).await }?;
            }
        }
        unsafe { self.world.call(self.load_owned_value(&mut result,span)).await }?;
        self.forget_owned_value(&result);
        if let Some(Binding::OwnedValue(source)) = self.env.get_mut(name) {
            source.mark_moved();
        }
        result.place = None;
        Ok(result)
    }
    pub(super) fn owned_value_binding(
        &mut self,
        mut result: OwnedValue,
        mutable: bool,
    ) -> OwnedValue {
        if result.place.is_none() && (mutable || result.value.ty.contains_arrays()) {
            let(slots,storage)=self.local_slots(&result.value.ty);
            for(slot,reg)in slots.iter().zip(&result.value.regs){self.emit(InstKind::StoreLocal(*slot,*reg));}
            result.place=Some(Place::Local(result.value.ty.clone(),slots,storage));
        }
        if let Some(place) = result.place() {
            self.initialize(&place);
        }
        result
    }
    pub(super) async fn owned_value_declare(&mut self, name: &str, ty: Ty, span: Span) -> Result<()> {
        if self.program.target != Target::Cpu || self.application.is_none() {
            return self.fail(span, "B224", "拥有结果属于普通CPU应用资源组织");
        }
        let regs = ty.components.iter().map(|(s, _)| self.reg(*s)).collect();
        let value = Value {
            ty,
            regs,
            proof: bounds::Proof::default(),
            constant: None,
            uniform: false,
            literal: false,
        };
        let mut result = if value.ty.has_variants() {
            let payloads=vec![None;value.ty.variants.len()];
            Box::new(OwnedValuePayload {
                value,
                payloads,
                ownership: Ownership::Moved,
                place: None, declaration: 0,
            })
        } else {
            let Returned::OwnedValue(v) = unsafe { self.world.call(self.template_returned(value, false)).await }? else {
                unreachable!()
            };
            v
        };
        let(slots,storage)=self.local_slots(&result.value.ty);
        result.place=Some(Place::Local(result.value.ty.clone(),slots,storage));
        result.declaration=span.start;
        self.env.insert(name.to_string(), Binding::OwnedValue(result));
        Ok(())
    }
    #[inline(never)]
    pub(super) async fn make_owned_variant(&mut self,ty:Ty,index:usize,args:&Expressions,span:Span)->Result<Option<OwnedValue>> {
        use super::results::{VariantBuildFacts,VariantBuildNeed,variant_build_step};
        let mut cursor=super::flow::LocalCursor {phase:0};
        let mut facts=VariantBuildFacts {owned:1,cpu:u32::from(self.program.target==Target::Cpu),application:u32::from(self.application.is_some()),unit:0,arguments:args.len(),continuing:0,present:0};
        let mut item=None;let mut payload=None;
        loop {
            let step=unsafe {variant_build_step(cursor,facts)};cursor=step.cursor;
            match step.need {
                VariantBuildNeed::InvalidTarget=>return self.fail(span,"B224","拥有变体属于普通CPU应用资源组织"),
                VariantBuildNeed::Payload=>facts.unit=u32::from(ty.variants[index].ty.name=="void"),
                VariantBuildNeed::VoidArguments=>return self.fail(span,"B269","void分支没有载荷"),
                VariantBuildNeed::PayloadArguments=>return self.fail(span,"B269","结果分支需要一个载荷"),
                VariantBuildNeed::Unit=>item=Some(Returned::Unit),
                VariantBuildNeed::Evaluate=>{
                    item=unsafe {self.world.call(self.evaluate_returned(&args.at(0),Some(&ty.variants[index].ty))).await}?;
                    facts.continuing=u32::from(self.flow.continues());facts.present=u32::from(item.is_some());
                }
                VariantBuildNeed::Missing=>return self.fail(span,"B228","结果分支需要载荷"),
                VariantBuildNeed::Check=>unsafe {self.world.call(self.check_returned_type(item.as_mut().unwrap(),&ty.variants[index].ty,span)).await}?,
                VariantBuildNeed::Storage=>payload=Some(self.returned_storage(item.as_ref().unwrap())),
                VariantBuildNeed::Build=>{
                    let count=ty.variants.len();let value=self.variant_value(ty,index,payload);
                    let mut payloads=vec![None;count];payloads[index]=Some(Box::new(item.take().unwrap()));
                    return Ok(Some(Box::new(OwnedValuePayload {value,payloads,ownership:Ownership::Owned,place:None,declaration:0})));
                }
                VariantBuildNeed::Complete=>return Ok(None),
            }
        }
    }
    fn owned_variant_condition(&mut self,value:&OwnedValue,index:usize,span:Span,origin:Option<Arc<GeneratedOrigin>>)->Result<Value> {
        if value.payloads[index].is_none(){return Ok(self.constant_with_origin(Scalar::Bool,0,origin));}
        if value.payloads.iter().enumerate().all(|(i,p)|i==index||p.is_none()){return Ok(self.constant_with_origin(Scalar::Bool,1,origin));}
        self.variant_condition(&value.value,index,span,origin)
    }
    pub(super) async fn unpack_variant(&mut self,value:&OwnedValue,index:usize)->Result<Returned> {
        let payload=self.variant_payload(&value.value,index);
        let Some(meta)=&value.payloads[index] else {return match payload {Some(value)=>unsafe { self.world.call(self.template_returned(value,false)).await },None=>Ok(Returned::Unit)};};
        let mut item=(**meta).clone();if let Some(value)=payload {
            match &mut item {Returned::Value(current)=>**current=value,Returned::OwnedValue(current)=>{current.value=value;current.place=None;},_=>self.rebind_returned(&mut item,value.regs)}
        }Ok(item)
    }
    pub(super) async fn evaluate_returned(
        &mut self,
        expr: &Expr,
        expected: Option<&Ty>,
    ) -> Result<Option<Returned>> {
        let world = self.world;
        let mut returned = unsafe { world.call(self.at_source(expr.span(), SourceSyntax::Expression,
            async |b| {b.view_uses.before(expr.span());b.require_returned_projection(expr)?;unsafe {world.call(source_call::returned(b,expr,expected)).await}})) .await }?;
        match &mut returned {
            Some(Returned::Value(value)) => self.bound_value(value),
            Some(Returned::OwnedValue(value)) => self.bound_value(&mut value.value),
            _ => {}
        }
        Ok(returned)
    }
    pub(super) async fn evaluate_returned_other(&mut self,expr:&Expr,expected:Option<&Ty>)->Result<Option<Returned>> {
        let syntax=expr.kind();let source=expr.signature_node();let mut cursor=super::flow::LocalCursor {phase:0};
        let mut facts=ReturnExprFacts::default();let mut name=None;let mut ty:Option<Ty>=None;let mut place=None;
        loop {let step=unsafe {return_expr_step(cursor,source,facts)};cursor=step.cursor;match step.need {
            ReturnExprNeed::Target=>{let ExprKind::Target(target,call)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.target_call(*target,call,expr.span())).await};},
            ReturnExprNeed::Member=>{let ExprKind::Member(base,field)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.member_returned(expr,base,field,None)).await};},
            ReturnExprNeed::IndexType=>{let ExprKind::Index(base,_)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};facts.owns=u32::from(self.owned_element_type(base).is_some_and(|ty|ty.array.is_some()&&ty.owns_resources()));},
            ReturnExprNeed::Temporary=>{let ExprKind::Index(base,_)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};facts.temporary=u32::from(self.temporary_projection(base));},
            ReturnExprNeed::ExpressionType=>facts.owns=u32::from(unsafe{self.world.call(self.read_expression_type(expr)).await}?.is_some_and(|ty|ty.owns_resources())),
            ReturnExprNeed::OwnedIndex=>{let ExprKind::Index(base,index)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.owned_array_index(expr,base,index)).await};},
            ReturnExprNeed::Place=>{place=unsafe{self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
            ReturnExprNeed::Take=>return unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}.map(Some),
            ReturnExprNeed::BindType=>{let ExprKind::Construct(raw,_)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};name=Some(unsafe{self.world.call(self.scope.bindings().type_name(self.world,raw,(self.scope.source(),self.scope.module(),self.scope.imports()),expr.span())).await}?);},
            ReturnExprNeed::Storage=>{let value=unsafe{self.world.call(self.expected_storage(name.as_ref().unwrap(),expr.span())).await}?;facts.task=u32::from(value.task_result().is_some());facts.owns=u32::from(value.owns_resources());ty=Some(value);},
            ReturnExprNeed::BadTask=>return self.fail(expr.span(),"B224","任务只能从start_task取得"),
            ReturnExprNeed::OwnedRecord=>{let ExprKind::Construct(_,args)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.make_owned_record(ty.take().unwrap(),args,expr.span())).await};},
            ReturnExprNeed::Record=>{let ExprKind::Construct(_,args)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.record_values(ty.take().unwrap(),args.len(),expr.span(),async |builder,index,expected|unsafe{builder.world.call(builder.expr_expected(&args.at(index),expected)).await})).await}.map(|value|value.map(Returned::value));},
            ReturnExprNeed::Binding=>{let ExprKind::Name(name)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};facts.binding=match self.env.get(*name){Some(Binding::ApplicationData(_))=>1,Some(Binding::OwnedValue(_))=>2,_=>0};},
            ReturnExprNeed::Dataset=>{let ExprKind::Name(name)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.move_application_dataset(name,expr.span())).await}.map(|value|value.map(Returned::Dataset));},
            ReturnExprNeed::Owned=>{let ExprKind::Name(name)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.take_owned_value(name,expr.span())).await}.map(|value|Some(Returned::OwnedValue(value)));},
            ReturnExprNeed::Selection=>{let ExprKind::Select(condition,yes,no)=&syntax else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.selection_returned(condition,yes,no,expr.span(),expected)).await};},
            ReturnExprNeed::Value=>return unsafe{self.world.call(self.expr_expected(expr,expected)).await}.map(|value|value.map(Returned::value)),
            ReturnExprNeed::Complete=>return Ok(None),
        }}
    }
    #[inline(never)]
    pub(super) fn require_returned_projection(&self, expr: &Expr) -> Result<()> {
        if owned_records::requires_extraction(self,expr) {
            return self.fail(expr.span(),"B224","拥有包装的资源载荷须用into_inner移出，不能部分移动其字段");
        }
        Ok(())
    }
    pub(super) async fn prepared_variant_returned(&mut self,expr:&Expr,ty:Ty,index:usize,args:&Expressions,owned:bool)->Result<Option<Returned>>{
        let world=self.world;
        let mut returned=unsafe{world.call(self.at_source(expr.span(),SourceSyntax::Expression,async |builder|{
            builder.view_uses.before(expr.span());
            builder.require_returned_projection(expr)?;
            if owned{
                unsafe{world.call(builder.make_owned_variant(ty,index,args,expr.span())).await}.map(|value|value.map(Returned::OwnedValue))
            }else{unsafe{world.call(builder.value_variant_constructor(ty,index,args,expr.span())).await}.map(|value|value.map(Returned::value))}
        })).await}?;
        match &mut returned{
            Some(Returned::Value(value))=>self.bound_value(value),
            Some(Returned::OwnedValue(value))=>self.bound_value(&mut value.value),
            _=>{}
        }
        Ok(returned)
    }
    #[inline(never)]
    pub(super) async fn propagate_returned(&mut self,args:&Expressions,span:Span)->Result<Option<Returned>> {
        let mut cursor=TryCursor {phase:0};
        let mut facts=TryFacts {arguments:args.len(),continuing:0,present:0,kind:0,result:0,expected:0};
        let mut source=None;let mut condition=None;
        loop {
            facts.continuing=u32::from(self.flow.continues());facts.present=u32::from(source.is_some());
            let step=unsafe {try_step(cursor,facts)};cursor=step.cursor;
            match step.need {
                TryNeed::Arity=>return self.fail(span,"B269","try需要一个结果表达式"),
                TryNeed::Evaluate=>source=unsafe {self.world.call(self.evaluate_returned(&args.at(0),None)).await}?,
                TryNeed::Inspect=>{let source=source.as_ref().unwrap();facts.kind=source.kind();facts.result=u32::from(source.view_value().is_some_and(|value|value.ty.result));},
                TryNeed::BadSource=>return self.fail(span,"B269","try需要结果"),
                TryNeed::Expected=>facts.expected=u32::from(self.result_return_type().is_some_and(|ty|ty.result)),
                TryNeed::BadFunction=>return self.fail(span,"B269","try所在函数必须返回结果"),
                TryNeed::ErrorType=>self.require_same(&self.result_return_type().unwrap().arguments[1],&source.as_ref().unwrap().view_value().unwrap().ty.arguments[1],span)?,
                TryNeed::ValueCondition=>condition=Some(self.result_condition(source.as_ref().unwrap().view_value().unwrap(),span)?),
                TryNeed::OwnedCondition=>{let Returned::OwnedValue(value)=source.as_ref().unwrap() else{unreachable!()};condition=Some(self.owned_variant_condition(value,0,span,None)?);},
                TryNeed::Branches=>{
                    let source=source.as_ref().unwrap();let source_kind=facts.kind;
                    unsafe {self.world.call(self.conditional_blocks(condition.take().unwrap(),async |_|Ok(()),async |builder|{
                        let mut cursor=TryCursor {phase:0};let mut facts=TryErrorFacts {kind:source_kind,owns:0,item:0};
                        let mut item=None;let mut expected=None;let mut payload=None;let mut value=None;
                        loop {
                            facts.item=item.as_ref().map_or(0,Returned::kind);
                            let step=unsafe {try_error_step(cursor,facts)};cursor=step.cursor;
                            match step.need {
                                TryErrorNeed::Value=>item=Some(builder.result_payload(source.view_value().unwrap(),false).map_or(Returned::Unit,Returned::value)),
                                TryErrorNeed::Owned=>{let Returned::OwnedValue(source)=source else{unreachable!()};item=Some(unsafe {builder.world.call(builder.unpack_variant(source,1)).await}?);},
                                TryErrorNeed::Expected=>{let ty=builder.result_return_type().unwrap().clone();facts.owns=u32::from(ty.owns_resources());expected=Some(ty);},
                                TryErrorNeed::Storage=>payload=Some(builder.returned_storage(item.as_ref().unwrap())),
                                TryErrorNeed::MoveValue=>{let Returned::Value(item)=item.take().unwrap() else{unreachable!()};payload=Some(*item);},
                                TryErrorNeed::Build=>value=Some(builder.result_value(expected.take().unwrap(),false,payload.take())),
                                TryErrorNeed::ValueReturn=>return unsafe {builder.world.call(builder.finish_return(Some(Returned::value(value.take().unwrap())),span)).await},
                                TryErrorNeed::OwnedReturn=>{
                                    let value=value.take().unwrap();let mut payloads=vec![None;value.ty.variants.len()];payloads[1]=Some(Box::new(item.take().unwrap()));
                                    let result=Returned::OwnedValue(Box::new(OwnedValuePayload {value,payloads,ownership:Ownership::Owned,place:None,declaration:0}));
                                    return unsafe {builder.world.call(builder.finish_return(Some(result),span)).await};
                                }
                            }
                        }
                    },span)).await}?;
                },
                TryNeed::ValueSuccess=>return Ok(self.result_payload(source.as_ref().unwrap().view_value().unwrap(),true).map(Returned::value)),
                TryNeed::OwnedSuccess=>{let Returned::OwnedValue(value)=source.as_ref().unwrap() else{unreachable!()};return unsafe {self.world.call(self.unpack_variant(value,0)).await}.map(Some);},
                TryNeed::Complete=>return Ok(None),
            }
        }
    }
    #[inline(never)]
    pub(super) async fn match_returned(&mut self,expr:&Expr,arms:&MatchArms,span:Span)->Result<()> {
        let mut cursor=MatchCursor {phase:0};let mut facts=MatchFacts {owns:0,root:0,borrowed:0,continuing:0,present:0,kind:0};
        let mut root=None;let mut parent=None;let mut returned=None;let mut selected=Vec::new();
        loop {
            facts.continuing=u32::from(self.flow.continues());facts.present=u32::from(returned.is_some());facts.kind=returned.as_ref().map_or(0,Returned::kind);
            let step=unsafe {match_step(cursor,facts)};cursor=step.cursor;
            match step.need {
                MatchNeed::Type=>facts.owns=u32::from(self.owned_element_type(expr).is_some_and(Ty::owns_resources)),
                MatchNeed::Root=>root=Some(expr.clone()),
                MatchNeed::RootKind=>{facts.root=match root.as_ref().unwrap().kind(){ExprKind::Member(base,_)=>{parent=Some(base);1},ExprKind::Index(base,_)=>{parent=Some(base);2},ExprKind::Name(_)=>3,_=>0};},
                MatchNeed::Parent=>root=parent.take(),
                MatchNeed::Borrowed=>{facts.borrowed=u32::from(matches!(root.as_ref().unwrap().kind(),ExprKind::Name(name)if matches!(self.env.get(name),Some(Binding::OwnedValue(value))if value.ownership==Ownership::Borrowed)));},
                MatchNeed::Read=>returned=unsafe {self.world.call(self.read_aggregate(expr,None)).await}?.map(|(value,_)|value),
                MatchNeed::Evaluate=>returned=unsafe {self.world.call(self.evaluate_returned(expr,None)).await}?,
                MatchNeed::Missing=>return self.fail(span,"B269","match需要变体值"),
                MatchNeed::InvalidType=>return self.fail(span,"B269","match需要带载荷变体或result值"),
                MatchNeed::Patterns=>{selected=unsafe {self.world.call(self.check_variant_patterns(&returned.as_ref().unwrap().view_value().unwrap().ty,arms,span)).await}?;},
                MatchNeed::Arms=>unsafe {self.world.call(self.match_variant_arms(returned.as_ref().unwrap(),&selected,0,span)).await}?,
                MatchNeed::Complete=>return Ok(()),
            }
        }
    }
    async fn match_variant_arms(&mut self,value:&Returned,arms:&[MatchArm],index:usize,span:Span)->Result<()> {
        let condition=match unsafe {match_branch(index,arms.len(),value.kind())} {
            MatchBranch::Last=>return unsafe {self.world.call(self.match_variant_arm(value,index,&arms[index])).await},
            MatchBranch::Value=>{let Returned::Value(value)=value else{unreachable!()};self.variant_condition(value,index,span,None)?},
            MatchBranch::Owned=>{let Returned::OwnedValue(value)=value else{unreachable!()};self.owned_variant_condition(value,index,span,None)?},
        };
        unsafe {self.world.call(self.conditional_blocks(condition,async |b|unsafe {b.world.call(b.match_variant_arm(value,index,&arms[index])).await},async |b|unsafe {b.world.call(b.match_variant_arms(value,arms,index+1,span)).await},span)).await}
    }
    async fn match_variant_arm(&mut self,value:&Returned,index:usize,arm:&MatchArm)->Result<()> {
        let mut cursor=MatchCursor {phase:0};let mut facts=MatchArmFacts {owned:u32::from(matches!(value,Returned::OwnedValue(_))),named:0,continuing:0,present:0};
        let mut item=None;let mut payload=None;let mut name=None;let mut binding=None;
        loop {
            facts.continuing=u32::from(self.flow.continues());let step=unsafe {match_arm_step(cursor,facts)};cursor=step.cursor;
            match step.need {
                MatchArmNeed::Unpack=>{let Returned::OwnedValue(value)=value else{unreachable!()};item=Some(unsafe {self.world.call(self.unpack_variant(value,index)).await}?);},
                MatchArmNeed::Payload=>{let Returned::Value(value)=value else{unreachable!()};payload=self.variant_payload(value,index);},
                MatchArmNeed::Name=>{name=arm.binding();let spelling=name.unwrap_or("");facts.named=unsafe {match_binding(u32::from(name.is_some()),spelling.as_ptr(),spelling.len())};},
                MatchArmNeed::BindValue=>self.bind_local_value(name.unwrap(),payload.take().unwrap(),arm.span())?,
                MatchArmNeed::BindReturned=>self.bind_returned(name.unwrap(),item.take().unwrap(),arm.span())?,
                MatchArmNeed::Body=>unsafe {self.world.call(self.block(&arm.body())).await}?,
                MatchArmNeed::Lookup=>{binding=self.env.get(name.unwrap()).cloned();facts.present=u32::from(binding.is_some());},
                MatchArmNeed::DropBinding=>unsafe {self.world.call(self.drop_binding(binding.take().unwrap(),&view::Borrow::default(),arm.span())).await}?,
                MatchArmNeed::Remove=>{self.env.remove(name.unwrap());return Ok(());},
                MatchArmNeed::DropValue=>unsafe {self.world.call(self.drop_returned(item.take().unwrap(),&view::Borrow::default(),arm.span())).await}?,
                MatchArmNeed::Complete=>return Ok(()),
            }
        }
    }
    pub(super) async fn drop_returned(&mut self,value:Returned,retained:&view::Borrow,span:Span) -> Result<()> {
        let transferred=match &value{
            Returned::OwnedValue(value)if value.ownership.may_own()=>view_liveness::Transfer::Owned{value,place:value.place.as_ref()},
            Returned::Dataset(data)if data.ownership.may_own()=>view_liveness::Transfer::OwnedData(data),
            _=>return Ok(()),
        };
        let mut borrow=unsafe { self.world.call(self.view_uses.all(self,std::slice::from_ref(&transferred))).await }?;borrow.union(retained);
        let consumed=match &value {
            Returned::OwnedValue(value)=>value.place(),
            Returned::Dataset(data)=>data.place.clone(),
            _=>None,
        };
        if let Some(place)=&consumed {
            unsafe { self.world.call(self.require_place_access(place,Access::Write,span)).await }?;
        }
        unsafe { self.world.call(self.cleanup_group(consumed.into_iter().collect(),async |builder|unsafe { builder.world.call(builder.drop_owned_tree(value,&borrow,span)).await })).await }
    }
    pub(super) fn error_position_arguments(&mut self, place: &Place, status: Reg, span: Span) -> Result<Vec<CallArgument>> {
        let address = self.call_reference(place, Access::Read, false, span)?;
        let pointer = self.reg(Scalar::U64);
        self.emit(InstKind::PositionAddress { dst: pointer, address });
        let extent = self.constant(Scalar::U64, Bits::from(place.ty().size)).regs[0];
        Ok([status, pointer, extent].into_iter().map(|reg| CallArgument::Value {
            origin: None, ty: Ty::scalar(Scalar::U64), values: vec![reg], dataset_borrow: None,
        }).collect())
    }

    pub(super) async fn drop_binding(&mut self,binding:Binding,retained:&view::Borrow,span:Span) -> Result<()> {
        match binding {
            Binding::OwnedValue(r) => unsafe { self.world.call(self.drop_returned(Returned::OwnedValue(r),retained,span)).await },
            Binding::ApplicationData(data) => unsafe { self.world.call(self.drop_returned(Returned::Dataset(data),retained,span)).await },
            _ => Ok(()),
        }
    }
}

impl Builder<'_> {
    pub(super) fn hold_binding(&mut self, binding: Binding) -> String {
        let index=self.env.keys().filter_map(|name|name.strip_prefix("\0argument:"))
            .fold(0,|next,index|next.max(index.parse::<usize>().unwrap()+1));
        let name=format!("\0argument:{index}");
        self.env.insert(name.clone(), binding);
        name
    }
    pub(super) fn abandon_arguments(&mut self, held: &[(usize, String)]) {
        for (_, name) in held {
            self.env.remove(name);
        }
    }
    pub(super) async fn scoped_argument(&mut self, expr: &Expr) -> Result<Option<cooperative::Argument>> {
        let value = unsafe { self.world.call(self.evaluate_returned(expr, None)).await }?;
        if !self.flow.continues() {
            return Ok(None);
        }
        let Some(Returned::Dataset(data)) = value else {
            return self.fail(
                expr.span(),
                "B224",
                "dataset借用需要实际资源或拥有数据的临时值",
            );
        };
        let mut reference = data.clone();
        reference.ownership = Ownership::Borrowed;
        let name=self.hold_binding(Binding::ApplicationData(data));
        Ok(Some(cooperative::Argument::Scoped {
            value: Returned::Dataset(reference),
            owner: name,
        }))
    }
    pub(super) async fn finish_scoped_argument(&mut self, name: &str, span: Span) -> Result<()> {
        let binding=self.env.remove(name).unwrap();
        unsafe { self.world.call(self.drop_binding(binding,&view::Borrow::default(),span)).await }
    }
}




impl Builder<'_> {
    // 临时拥有者仍只在原env中；完整消费结束后沿原资源作用域出口释放。
    pub(super) async fn temporary_scope<T>(&mut self, span: Span, work: impl std::ops::AsyncFnOnce(&mut Self)->Result<(T,view::Borrow)>)->Result<T> {
        let world = self.world;
        let original=self.env.keys().filter(|name|name.starts_with("\0argument:")).cloned().collect::<BTreeSet<_>>();
        let (value,retained)=work(self).await?;
        if self.flow.continues() {
            self.view_uses.after(span);
            let keep=self.env.keys().filter(|name|!name.starts_with("\0argument:")||original.contains(*name)).cloned().collect::<BTreeSet<_>>();
            unsafe { world.call(self.release_application_data(Some(&keep),retained)) .await }?;
        }
        Ok(value)
    }
}

#[repr(C)]#[derive(Clone,Copy)]struct OwnedFacts {collision:u32,rebound:u32,variants:u32}
#[repr(u32)]enum OwnedNeed {Collision,Rebound,Variants,Bind}
#[repr(C)]struct OwnedStep {cursor:super::flow::LocalCursor,need:OwnedNeed,mutable:u32}
#[repr(C)]#[derive(Clone,Copy)]struct ReturnedFacts {kind:u32,collision:u32,rebound:u32}
#[repr(u32)]enum ReturnedNeed {Value,Owned,Unit,Collision,Rebound,Dataset,Name}
#[repr(C)]struct ReturnedStep {cursor:super::flow::LocalCursor,need:ReturnedNeed,mutable:u32}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::owned_step"]fn owned_step(cursor:super::flow::LocalCursor,facts:OwnedFacts)->OwnedStep;
 #[link_name="bootstrap.function_body::returned_step"]fn returned_step(cursor:super::flow::LocalCursor,facts:ReturnedFacts)->ReturnedStep;
}
impl Builder<'_> {
 pub(super) fn bind_owned_value(&mut self,name:&str,result:OwnedValue,span:Span)->Result<()> {
  let mut cursor=super::flow::LocalCursor {phase:0};let mut facts=OwnedFacts {collision:u32::from(self.env.contains_key(name)),rebound:0,variants:0};let mut result=Some(result);
  loop {let step=unsafe {owned_step(cursor,facts)};cursor=step.cursor;match step.need {
   OwnedNeed::Collision=>return self.fail(span,"B125",format!("重复局部变量或覆盖参数 {name}")),
   OwnedNeed::Rebound=>facts.rebound=u32::from(self.scope.body().is_some_and(|body|application::rebound(&body,name))),
   OwnedNeed::Variants=>facts.variants=u32::from(result.as_ref().unwrap().value.ty.has_variants()),
   OwnedNeed::Bind=>{let mut result=self.owned_value_binding(result.take().unwrap(),step.mutable!=0);result.declaration=span.start;self.env.insert(name.to_string(),Binding::OwnedValue(result));return Ok(());},
  }}
 }
 pub(super) fn bind_returned(&mut self,name:&str,value:Returned,span:Span)->Result<()> {
  let(kind,mut plain,mut owned,mut data)=match value {Returned::Value(v)=>(0,Some(v),None,None),Returned::OwnedValue(v)=>(1,None,Some(v),None),Returned::Dataset(v)=>(2,None,None,Some(v)),Returned::Unit=>(3,None,None,None)};
  let mut cursor=super::flow::LocalCursor {phase:0};let mut facts=ReturnedFacts {kind,collision:0,rebound:0};
  loop {let step=unsafe {returned_step(cursor,facts)};cursor=step.cursor;match step.need {
   ReturnedNeed::Value=>return self.bind_local_value(name,*plain.take().unwrap(),span),
   ReturnedNeed::Owned=>return self.bind_owned_value(name,owned.take().unwrap(),span),
   ReturnedNeed::Unit=>return self.fail(span,"B228","void分支没有可绑定值"),
   ReturnedNeed::Name=>facts.collision=u32::from(self.env.contains_key(name)),
   ReturnedNeed::Collision=>return self.fail(span,"B125","重复局部绑定"),
   ReturnedNeed::Rebound=>facts.rebound=u32::from(self.scope.body().is_some_and(|body|application::rebound(&body,name))),
   ReturnedNeed::Dataset=>{let data=self.application_bind(data.take().unwrap(),step.mutable!=0);self.env.insert(name.to_string(),Binding::ApplicationData(data));return Ok(());},
  }}
 }
}

#[repr(C)]#[derive(Clone,Copy)]struct MatchCursor {phase:u32}
#[repr(C)]#[derive(Clone,Copy)]struct MatchFacts {owns:u32,root:u32,borrowed:u32,continuing:u32,present:u32,kind:u32}
#[repr(u32)]enum MatchNeed {Type,Root,RootKind,Parent,Borrowed,Read,Evaluate,Missing,InvalidType,Patterns,Arms,Complete}
#[repr(C)]struct MatchStep {cursor:MatchCursor,need:MatchNeed}
#[repr(u32)]enum MatchBranch {Last,Value,Owned}
#[repr(C)]#[derive(Clone,Copy)]struct MatchArmFacts {owned:u32,named:u32,continuing:u32,present:u32}
#[repr(u32)]enum MatchArmNeed {Unpack,Payload,Name,BindValue,BindReturned,Body,Lookup,DropBinding,Remove,DropValue,Complete}
#[repr(C)]struct MatchArmStep {cursor:MatchCursor,need:MatchArmNeed}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::match_step"]fn match_step(cursor:MatchCursor,facts:MatchFacts)->MatchStep;
 #[link_name="bootstrap.function_body::match_branch"]fn match_branch(index:usize,count:usize,kind:u32)->MatchBranch;
 #[link_name="bootstrap.function_body::match_binding"]fn match_binding(present:u32,data:*const u8,length:usize)->u32;
 #[link_name="bootstrap.function_body::match_arm_step"]fn match_arm_step(cursor:MatchCursor,facts:MatchArmFacts)->MatchArmStep;
}

#[repr(C)]#[derive(Clone,Copy)]struct TryCursor {phase:u32}
#[repr(C)]#[derive(Clone,Copy)]struct TryFacts {arguments:usize,continuing:u32,present:u32,kind:u32,result:u32,expected:u32}
#[repr(u32)]enum TryNeed {Arity,Evaluate,Inspect,BadSource,Expected,BadFunction,ErrorType,ValueCondition,OwnedCondition,Branches,ValueSuccess,OwnedSuccess,Complete}
#[repr(C)]struct TryStep {cursor:TryCursor,need:TryNeed}
#[repr(C)]#[derive(Clone,Copy)]struct TryErrorFacts {kind:u32,owns:u32,item:u32}
#[repr(u32)]enum TryErrorNeed {Value,Owned,Expected,Storage,MoveValue,Build,ValueReturn,OwnedReturn}
#[repr(C)]struct TryErrorStep {cursor:TryCursor,need:TryErrorNeed}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::try_step"]fn try_step(cursor:TryCursor,facts:TryFacts)->TryStep;
 #[link_name="bootstrap.function_body::try_error_step"]fn try_error_step(cursor:TryCursor,facts:TryErrorFacts)->TryErrorStep;
}

#[repr(C)]#[derive(Clone,Copy)]struct ReadCursor {phase:u32,path:u32}
#[repr(C)]#[derive(Clone,Copy)]struct ReadFacts {source:u32,binding:u32,application:u32,owns:u32,dataset:u32,present:u32,kind:u32,available:u32,variants:u32,place:u32,continuing:u32}
#[repr(u32)]enum ReadNeed {Inspect,Name,NameStorage,NameType,Application,ElementType,Place,Model,Projection,Projected,BadOwned,Available,BadAvailable,Prepare,Variants,ProjectionPlace,Initialize,Load,HoldOwned,Borrow,HoldData,Return,Member,Index,Evaluate,BadRead,Complete}
#[repr(C)]struct ReadStep {cursor:ReadCursor,need:ReadNeed}
#[repr(C)]#[derive(Clone,Copy)]struct ReadLocalCursor {phase:u32}
#[repr(C)]#[derive(Clone,Copy)]pub(super) struct ReadName {data:*const u8,length:usize}
impl ReadName {pub(super) fn of(value:&str)->Self{Self{data:value.as_ptr(),length:value.len()}}}
#[repr(C)]#[derive(Clone,Copy)]struct ReadMemberFacts {field:ReadName,present:u32,kind:u32,found:u32,empty:u32,owner:u32}
#[repr(u32)]enum ReadMemberNeed {Parent,Find,MissingField,Unpack,Value,Length,BadField,Item,Retained,Release,Plain,Return,Complete}
#[repr(C)]struct ReadMemberStep {cursor:ReadLocalCursor,need:ReadMemberNeed}
#[repr(C)]#[derive(Clone,Copy)]struct ReadIndexCursor {phase:u32,model:u32,index:u64}
#[repr(C)]#[derive(Clone,Copy)]struct ReadIndexFacts {present:u32,kind:u32,indexed:u32,owns:u32,array:u32,owner:u32,place:u32,valid:u32,count:u64,minimum:u64,maximum:u64,components:u64}
#[repr(u32)]enum ReadIndexNeed {Reference,Parent,Kind,ArrayValue,ViewPlace,Data,DataIndex,DataType,Plain,Storage,Materialize,BorrowElement,Return,BadIndex,ArrayType,BadArray,Owner,Hold,Expression,Type,Bounds,BadBounds,Range,Unpack,First,Join,SourcePlace,MaterializeArray,ArrayPlace,Component,Rebind,ModelKind,BorrowModel,Complete,SetPlace}
#[repr(C)]struct ReadIndexStep {cursor:ReadIndexCursor,need:ReadIndexNeed,position:u64}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::read_step"]fn read_step(cursor:ReadCursor,facts:ReadFacts)->ReadStep;
 #[link_name="bootstrap.function_body::read_member_step"]fn read_member_step(cursor:ReadLocalCursor,facts:ReadMemberFacts)->ReadMemberStep;
 #[link_name="bootstrap.function_body::read_field"]pub(super) fn read_field(name:ReadName,count:usize,context:*const Ty,field:unsafe extern "C" fn(*const Ty,usize)->ReadName)->usize;
 #[link_name="bootstrap.function_body::read_index_step"]fn read_index_step(cursor:ReadIndexCursor,facts:ReadIndexFacts)->ReadIndexStep;
}
pub(super) unsafe extern "C" fn read_field_name(context:*const Ty,index:usize)->ReadName {ReadName::of(&unsafe{&*context}.fields[index].0)}

#[repr(C)]#[derive(Clone,Copy,Default)]struct ReturnExprFacts {binding:u32,owns:u32,temporary:u32,present:u32,task:u32}
#[repr(u32)]enum ReturnExprNeed {Target,Member,IndexType,Temporary,ExpressionType,OwnedIndex,Place,Take,BindType,Storage,BadTask,OwnedRecord,Record,Binding,Dataset,Owned,Selection,Value,Complete}
#[repr(C)]struct ReturnExprStep {cursor:super::flow::LocalCursor,need:ReturnExprNeed}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::return_expr_step"]fn return_expr_step(cursor:super::flow::LocalCursor,source:crate::syntax::wire::SignatureNode,facts:ReturnExprFacts)->ReturnExprStep;
}

pub(super) mod storage {
    //! B owns model production; the original typed products stay in these callers.
    use super::*;
    use std::{ffi::c_void,ptr};
    #[derive(Clone,Copy,Default)]
    #[repr(u32)]enum Kind{#[default]Unit,Value,Owned,Data}
    fn kind(value:&Returned)->Kind{match value{Returned::Unit=>Kind::Unit,Returned::Value(_)=>Kind::Value,Returned::OwnedValue(_)=>Kind::Owned,Returned::Dataset(_)=>Kind::Data}}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Cursor{phase:u32,index:u64}
    #[repr(C)]struct Step<T>{cursor:Cursor,need:T}
    #[repr(C)]struct Layout{length_offset:u32,alignment:u32,size:u32}
    #[repr(u32)]enum UnpackNeed{Value,Clone,Inspect,ValueRegs,Owned,Root,Length,Count,Place,Complete}
    #[derive(Clone,Copy,Default)]
    #[repr(C)]struct UnpackFacts{owns:u32,kind:Kind,count:u32,place:u32}
    #[derive(Clone,Copy)]
    #[repr(u32)]enum TemplateNeed{Retain,Element,Handle,Length,FixedLength,LengthProof,DataOwned,DataMoved,InspectField,Field,Recurse,AggregateEmpty,AggregateStore,AggregateOwned,AggregateMoved,VariantSlots,VariantField,VariantStore,VariantOwned,VariantMoved,Unit,Value}
    #[derive(Clone,Copy,Default)]
    #[repr(C)]struct TemplateFacts{dataset:u32,owns:u32,variant:u32,cleanup:u32,task:u32,available:u32,void_type:u32,child_owns:u32,count:u32,fields:u64,variants:u64}
    #[repr(u32)]enum ConstructNeed{Variant,Target,Count,Evaluate,AbandonInspect,AbandonRemove,Empty,Missing,InspectArray,ReturnItem,Copy,Check,InspectHold,Hold,Store,Finish,Take,Unhold,InspectItem,MoveValue,Storage,Payload,EmptyPayload,Pack}
    #[derive(Clone,Copy,Default)]
    #[repr(C)]struct ConstructFacts{variant:u32,cpu:u32,application:u32,array:u32,continues:u32,present:u32,kind:Kind,same_array:u32,borrows:u32,held:u32,field_owns:u32,arguments:u64,fields:u64,prepared:u64}
    #[repr(C)]struct Component{scalar:u32,word:u32,size:u32}
    #[repr(C)]struct VariantHost{
     count:unsafe extern "C" fn(*const c_void)->u64,
     component:unsafe extern "C" fn(*const c_void,u64)->Component,
     select:unsafe extern "C" fn(*mut c_void,u64),
     proof:unsafe extern "C" fn(*mut c_void),
     selected:unsafe extern "C" fn(*const c_void,u64)->u64,
     forget:unsafe extern "C" fn(*mut c_void,u64,u64),
    }
    unsafe extern "C"{
     #[link_name="bootstrap.ownership_storage::start"]fn start()->Cursor;
     #[link_name="bootstrap.ownership_storage::dataset_layout"]fn dataset_layout(root_size:u32,root_align:u32,length_size:u32,length_align:u32)->Layout;
     #[link_name="bootstrap.ownership_storage::unpack_step"]fn unpack_step(cursor:Cursor,facts:UnpackFacts)->Step<UnpackNeed>;
     #[link_name="bootstrap.ownership_storage::template_step"]fn template_step(cursor:Cursor,facts:TemplateFacts)->Step<TemplateNeed>;
     #[link_name="bootstrap.ownership_storage::construct_step"]fn construct_step(cursor:Cursor,facts:ConstructFacts)->Step<ConstructNeed>;
     #[link_name="bootstrap.ownership_storage::variant_projection"]fn project_variant(root:*const c_void,child:*const c_void,offset:u32,output:*mut c_void,host:VariantHost);
    }
    struct VariantProjection<'a>{value:&'a Value,components:Vec<usize>,proof:Option<bounds::Proof>}
    unsafe extern "C" fn component_count(ty:*const c_void)->u64{unsafe{&*ty.cast::<Ty>()}.components.len()as u64}
    unsafe extern "C" fn component(ty:*const c_void,index:u64)->Component{let(scalar,word)=unsafe{&*ty.cast::<Ty>()}.components[index as usize];Component{scalar:scalar as u32,word,size:scalar.size()}}
    unsafe extern "C" fn select(output:*mut c_void,index:u64){unsafe{&mut *output.cast::<VariantProjection<'_>>()}.components.push(index as usize);}
    unsafe extern "C" fn project_proof(output:*mut c_void){let p=unsafe{&mut *output.cast::<VariantProjection<'_>>()};p.proof=Some(p.value.projected_proof(&p.components));}
    unsafe extern "C" fn selected(output:*const c_void,index:u64)->u64{unsafe{&*output.cast::<VariantProjection<'_>>()}.components[index as usize]as u64}
    unsafe extern "C" fn forget(output:*mut c_void,index:u64,count:u64){unsafe{(&mut *output.cast::<VariantProjection<'_>>()).proof.as_mut().unwrap_unchecked().forget_value(&[index as usize],count as usize)};}
    fn variant_value(value:&Value,ty:&Ty,offset:u32)->Value{
     let mut output=VariantProjection{value,components:Vec::new(),proof:None};
     unsafe{project_variant(ptr::from_ref(&value.ty).cast(),ptr::from_ref(ty).cast(),offset,ptr::from_mut(&mut output).cast(),VariantHost{count:component_count,component,select,proof:project_proof,selected,forget})};
     Value{ty:ty.clone(),regs:crate::check::array::project_slots(&value.regs,&output.components),proof:unsafe{output.proof.take().unwrap_unchecked()},uniform:value.uniform,literal:false,constant:None}
    }
    pub(in crate::check) fn dataset_storage_type(data:&Data)->Ty{
     let layout=unsafe{dataset_layout(data.root.ty.size,data.root.ty.align,data.length.ty.size,data.length.ty.align)};
     let mut ty=Ty::owned_dataset(data.ty.syntax(),data.count);ty.components=vec![(data.root.ty.components[0].0,0),(Scalar::U32,layout.length_offset)];ty.align=layout.alignment;ty.size=layout.size;ty
    }
    impl Builder<'_>{
     pub(in crate::check) fn dataset_storage_value(data:&Data)->Value {
      let mut proof=bounds::Proof::default();
      proof.append(&data.root);proof.append(&data.length);
      Value{ty:dataset_storage_type(data),regs:vec![data.root.regs[0],data.length.regs[0]],proof,uniform:data.root.uniform&&data.length.uniform,literal:false,constant:None}
     }
     pub(in crate::check) fn returned_storage(&self,value:&Returned)->Value {
      match value {
       Returned::Value(value)=>(**value).clone(),
       Returned::OwnedValue(value)=>value.value.clone(),
       Returned::Unit=>Value{ty:Ty::unit(),regs:Vec::new(),proof:bounds::Proof::default(),uniform:true,literal:false,constant:Some(Vec::new())},
       Returned::Dataset(data)=>Self::dataset_storage_value(data),
      }
     }
     pub(in crate::check) fn rebind_returned(&mut self,value:&mut Returned,regs:Vec<Reg>){
      native_function::rebind_storage_value(value,regs);
     }
     pub(in crate::check) async fn template_returned(&self,mut value:Value,available:bool)->Result<Returned>{
      let mut cursor=unsafe{start()};let mut facts=TemplateFacts{dataset:u32::from(value.ty.dataset.is_some()),owns:u32::from(value.ty.owns_resources()),variant:u32::from(value.ty.has_variants()),cleanup:u32::from(value.ty.cleanup.is_some()),task:u32::from(value.ty.task_result().is_some()),available:u32::from(available),void_type:u32::from(value.ty.name=="void"),count:u32::from(!value.ty.values.is_empty()),fields:value.ty.aggregate_len()as u64,variants:value.ty.variants.len()as u64,..TemplateFacts::default()};
      let mut payloads:Vec<Option<Box<Returned>>>=Vec::new();let mut element=None;let mut handle:Option<Value>=None;let mut length:Option<Value>=None;let mut field=None;let mut returned=None;
      loop{let step=unsafe{template_step(cursor,facts)};cursor=step.cursor;let need=step.need;match need{
       TemplateNeed::Retain=>value.proof.retain_view_borrows(&value.ty),
       TemplateNeed::Element=>{element=Some(unsafe{self.world.call(self.expected_storage(value.ty.dataset.as_deref().unwrap_unchecked(),self.scope.span())).await}?);}
       TemplateNeed::Handle=>{let mut v=self.value_component(&value,0);v.proof=bounds::Proof::capture(&v);handle=Some(v);}
       TemplateNeed::Length=>{length=Some(self.value_component(&value,1));}
       TemplateNeed::FixedLength=>{let n=unsafe{*value.ty.values.first().unwrap_unchecked()};let v=unsafe{length.as_mut().unwrap_unchecked()};v.proof=bounds::Proof::unsigned(n,n).with_domains(Domains::from([IndexDomain::ApplicationLength(unsafe{handle.as_ref().unwrap_unchecked()}.identity())]));v.constant=Some(vec![Bits::from(n)]);}
       TemplateNeed::LengthProof=>{let v=unsafe{length.as_mut().unwrap_unchecked()};v.proof=bounds::Proof::capture(v).with_domains(Domains::from([IndexDomain::ApplicationLength(unsafe{handle.as_ref().unwrap_unchecked()}.identity())]));}
       TemplateNeed::DataOwned|TemplateNeed::DataMoved=>{
        let ownership=if matches!(need,TemplateNeed::DataOwned){Ownership::Owned}else{Ownership::Moved};
        return Ok(Returned::Dataset(Box::new(DataPayload{prefixes:Default::default(),elements:application::ElementFacts::Unknown,root:unsafe{handle.take().unwrap_unchecked()},length:unsafe{length.take().unwrap_unchecked()},ty:unsafe{element.take().unwrap_unchecked()},count:value.ty.values.first().copied(),layout:application::DataLayout::Declared,residency:residency::Residency::default(),ownership,access:Access::InOut,place:None,initialization:None})));
       }
       TemplateNeed::InspectField=>{facts.child_owns=u32::from(value.ty.aggregate_part(cursor.index as usize).1.owns_resources());}
       TemplateNeed::Field=>{field=Some(self.record_component(&value,cursor.index as usize));}
       TemplateNeed::Recurse=>{returned=Some(unsafe{self.world.call(self.template_returned(field.take().unwrap_unchecked(),available)).await}?);}
       TemplateNeed::AggregateEmpty=>payloads.push(None),
       TemplateNeed::AggregateStore=>payloads.push(Some(Box::new(unsafe{returned.take().unwrap_unchecked()}))),
       TemplateNeed::VariantSlots=>{payloads=vec![None;value.ty.variants.len()];}
       TemplateNeed::VariantField=>{field=Some(variant_value(&value,&value.ty.variants[cursor.index as usize].ty,value.ty.variant_payload_offset()));}
       TemplateNeed::VariantStore=>{payloads[cursor.index as usize]=Some(Box::new(unsafe{returned.take().unwrap_unchecked()}));}
       TemplateNeed::AggregateOwned|TemplateNeed::AggregateMoved|TemplateNeed::VariantOwned|TemplateNeed::VariantMoved=>{
        let ownership=if matches!(need,TemplateNeed::AggregateOwned|TemplateNeed::VariantOwned){Ownership::Owned}else{Ownership::Moved};
        return Ok(Returned::OwnedValue(Box::new(OwnedValuePayload{value,payloads,ownership,place:None,declaration:0})));
       }
       TemplateNeed::Unit=>return Ok(Returned::Unit),
       TemplateNeed::Value=>return Ok(Returned::value(value)),
      }}
     }
    }

    enum PreparedField{Value(Returned),Held(String)}
    impl Builder<'_>{
     pub(in crate::check) async fn make_owned_record(&mut self,ty:Ty,args:&Expressions,span:Span)->Result<Option<Returned>>{
      let mut cursor=unsafe{start()};let mut facts=ConstructFacts{variant:u32::from(ty.has_variants()),cpu:u32::from(self.program.target==Target::Cpu),application:u32::from(self.application.is_some()),array:u32::from(ty.array.is_some()),arguments:args.len()as u64,fields:ty.aggregate_len()as u64,..ConstructFacts::default()};
      let mut fields=Vec::new();let mut pending=Vec::new().into_iter();let mut item:Option<Returned>=None;let mut arg:Option<Expr>=None;let mut held:Option<String>=None;let mut payloads=Vec::new();let mut values=Vec::new();
      loop{let step=unsafe{construct_step(cursor,facts)};cursor=step.cursor;match step.need{
       ConstructNeed::Variant=>return self.fail(span,"B269","带载荷变体通过声明的分支构造"),
       ConstructNeed::Target=>return self.fail(span,"B224","拥有资源的记录由普通CPU应用函数组织"),
       ConstructNeed::Count=>return self.fail(span,"B157","记录构造需要按声明顺序提供每个字段"),
       ConstructNeed::Evaluate=>{
        arg=Some(args.at(cursor.index as usize));let field=ty.aggregate_part(cursor.index as usize).1;
        item=unsafe{self.world.call(self.evaluate_returned(arg.as_ref().unwrap_unchecked(),Some(field))).await}?;
        facts.continues=u32::from(self.flow.continues());facts.present=u32::from(item.is_some());facts.prepared=fields.len()as u64;
       }
       ConstructNeed::AbandonInspect=>{facts.held=u32::from(matches!(fields[cursor.index as usize],PreparedField::Held(_)));}
       ConstructNeed::AbandonRemove=>{let PreparedField::Held(name)=&fields[cursor.index as usize]else{unsafe{std::hint::unreachable_unchecked()}};self.env.remove(name);}
       ConstructNeed::Empty=>return Ok(None),
       ConstructNeed::Missing=>return self.fail(unsafe{arg.as_ref().unwrap_unchecked()}.span(),"B228","记录字段需要值或拥有资源"),
       ConstructNeed::InspectArray=>{facts.same_array=u32::from(matches!(item.as_ref(),Some(Returned::OwnedValue(value))if value.value.ty==ty));}
       ConstructNeed::ReturnItem=>return Ok(item),
       ConstructNeed::Copy=>return self.fail(span,"B157","拥有数组构造需要逐项交付全部元素，不能复制一个拥有值填充"),
       ConstructNeed::Check=>{
        let field=ty.aggregate_part(cursor.index as usize).1;let at=unsafe{arg.as_ref().unwrap_unchecked()}.span();
        unsafe{self.world.call(self.check_returned_type(item.as_mut().unwrap_unchecked(),field,at)).await}?;arg.take();
       }
       ConstructNeed::InspectHold=>{
        let value=unsafe{item.as_ref().unwrap_unchecked()};facts.kind=kind(value);
        facts.borrows=u32::from(matches!(value,Returned::Value(value)if value.ty.contains_borrows()));
       }
       ConstructNeed::Hold=>{
        let binding=match unsafe{item.take().unwrap_unchecked()}{Returned::Dataset(data)=>Binding::ApplicationData(data),Returned::OwnedValue(value)=>Binding::OwnedValue(value),Returned::Value(value)=>Binding::Value(*value),Returned::Unit=>unsafe{std::hint::unreachable_unchecked()}};
        fields.push(PreparedField::Held(self.hold_binding(binding)));
       }
       ConstructNeed::Store=>fields.push(PreparedField::Value(unsafe{item.take().unwrap_unchecked()})),
       ConstructNeed::Finish=>{pending=std::mem::take(&mut fields).into_iter();}
       ConstructNeed::Take=>{match unsafe{pending.next().unwrap_unchecked()}{PreparedField::Value(value)=>{item=Some(value);facts.held=0;},PreparedField::Held(name)=>{held=Some(name);facts.held=1;}}}
       ConstructNeed::Unhold=>{
        let binding=unsafe{self.env.remove(&held.take().unwrap_unchecked()).unwrap_unchecked()};
        item=Some(match binding{Binding::ApplicationData(data)=>Returned::Dataset(data),Binding::OwnedValue(value)=>Returned::OwnedValue(value),Binding::Value(value)=>Returned::value(value),_=>unsafe{std::hint::unreachable_unchecked()}});
       }
       ConstructNeed::InspectItem=>{facts.kind=kind(unsafe{item.as_ref().unwrap_unchecked()});facts.field_owns=u32::from(ty.aggregate_part(cursor.index as usize).1.owns_resources());}
       ConstructNeed::MoveValue=>{let Returned::Value(value)=(unsafe{item.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};values.push(*value);}
       ConstructNeed::Storage=>{values.push(self.returned_storage(unsafe{item.as_ref().unwrap_unchecked()}));}
       ConstructNeed::Payload=>payloads.push(Some(Box::new(unsafe{item.take().unwrap_unchecked()}))),
       ConstructNeed::EmptyPayload=>{item.take();payloads.push(None);}
       ConstructNeed::Pack=>{
        let mut value=self.pack_record(ty,values,span)?;value.proof.retain_view_borrows(&value.ty);
        return Ok(Some(Returned::OwnedValue(Box::new(OwnedValuePayload{value,payloads,ownership:Ownership::Owned,place:None,declaration:0}))));
       }
      }}
     }
    }
    pub(in crate::check) fn unpack<'a>(
     builder: &Builder<'_>, value: Value, payload: impl FnOnce() -> &'a Returned,
     mut project: Option<impl FnOnce() -> Place>,
    ) -> Returned {
     let mut cursor=unsafe{start()};let mut facts=UnpackFacts{owns:u32::from(value.ty.owns_resources()),place:u32::from(project.is_some()),..UnpackFacts::default()};let mut value=Some(value);let mut item:Option<Returned>=None;
     let mut payload = Some(payload);
     loop{let step=unsafe{unpack_step(cursor,facts)};cursor=step.cursor;match step.need{
      UnpackNeed::Value=>return Returned::value(unsafe{value.take().unwrap_unchecked()}),
      UnpackNeed::Clone=>{item=Some(unsafe{payload.take().unwrap_unchecked()}().clone());}
      UnpackNeed::Inspect=>{let v=unsafe{item.as_ref().unwrap_unchecked()};facts.kind=kind(v);facts.count=u32::from(matches!(v,Returned::Dataset(data)if data.count.is_some()));}
      UnpackNeed::ValueRegs=>{let Returned::Value(v)=(unsafe{item.as_mut().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};v.regs=std::mem::take(&mut unsafe{value.as_mut().unwrap_unchecked()}.regs);}
      UnpackNeed::Owned=>{let Returned::OwnedValue(v)=(unsafe{item.as_mut().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};v.value=unsafe{value.take().unwrap_unchecked()};v.place=None;}
      UnpackNeed::Root=>{let Returned::Dataset(data)=(unsafe{item.as_mut().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};data.root.regs=vec![unsafe{value.as_ref().unwrap_unchecked()}.regs[0]];data.root.proof=bounds::Proof::capture(&data.root);}
      UnpackNeed::Length=>{let Returned::Dataset(data)=(unsafe{item.as_mut().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};data.length=builder.value_component(unsafe{value.as_ref().unwrap_unchecked()},1);}
      UnpackNeed::Count=>{let Returned::Dataset(data)=(unsafe{item.as_mut().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};data.length.proof.assume_same_length(&bounds::Proof::unsigned(unsafe{data.count.unwrap_unchecked()},unsafe{data.count.unwrap_unchecked()}));}
      UnpackNeed::Place=>{
       let place=unsafe{project.take().unwrap_unchecked()}();
       match unsafe{item.as_mut().unwrap_unchecked()}{Returned::Dataset(data)=>data.place=Some(place),Returned::OwnedValue(child)=>child.place=Some(place),_=>unsafe{std::hint::unreachable_unchecked()}}
      }
      UnpackNeed::Complete=>return unsafe{item.take().unwrap_unchecked()},
     }}
    }
}

pub(super) mod places {
    //! 拥有位置直接引用原资源树；静态、动态赋值和函数输出共用同一位置交接。
    use super::super::*;
    use returns::Returned;
    use owned_presence::Presence;
    use super::application::Ownership;
    use std::{borrow::Cow, ffi::c_void, ptr};
    pub(in crate::check) use ownership::position::owned_leaves as positions;
    pub(in crate::check) use super::model::each_data;

    fn storage_ref(model: &Returned) -> Option<&Place> {
        match model {
            Returned::Dataset(data) => data.place.as_ref(),
            Returned::OwnedValue(value) => value.place.as_ref(),
            _ => None,
        }
    }
    fn storage(model: &Returned) -> Option<Place> { storage_ref(model).cloned() }
    fn at<'a>(model:&'a Returned,path:&[usize])->Option<&'a application::Data>{match model{Returned::Dataset(data)if path.is_empty()=>Some(data),Returned::OwnedValue(value)=>view::owned_data_at(value,path),_=>None}}
    pub(in crate::check) fn set_storage(model:&mut Returned,place:Place){match model{Returned::Dataset(data)=>data.place=Some(place),Returned::OwnedValue(value)=>value.place=Some(place),_=>unreachable!()}}
    struct PlaceSource<'a> {
        position: Position,
        value: &'a Returned,
        selected: Option<(Presence, bounds::Condition)>,
    }

    struct PlaceJoin<'a, 'w> {
        builder: &'a Builder<'w>,
        root: &'a Position,
        sources: Vec<PlaceSource<'a>>,
        result: Option<Returned>,
    }

    #[repr(C)]
    struct PlaceChoiceHost {
        condition: unsafe extern "C" fn(*mut c_void, u64) -> u32,
        merge: unsafe extern "C" fn(*mut c_void, u64, u32),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_payload::join_place_candidates"]
        fn source_join_place_candidates(context: *mut c_void, count: u64, host: PlaceChoiceHost);
    }

    unsafe extern "C" fn place_condition(context: *mut c_void, at: u64) -> u32 {
        let context = unsafe { &mut *context.cast::<PlaceJoin<'_, '_>>() };
        let source = &mut context.sources[at as usize];
        let when = Presence::selected(context.root, &source.position);
        let condition = when.condition();
        let possible = context.builder.condition_truth(&condition, None) != Some(false);
        source.selected = possible.then_some((when, condition));
        u32::from(possible)
    }

    unsafe extern "C" fn merge_place_payload(context: *mut c_void, at: u64, have: u32) {
        let context = unsafe { &mut *context.cast::<PlaceJoin<'_, '_>>() };
        let source = context.sources[at as usize].value.clone();
        if have == 0 {
            context.result = Some(source);
        } else {
            context.result.as_mut().unwrap().join_place_payload(source);
        }
    }

    impl Builder<'_>{
        pub(in crate::check) fn owned_place_model(&self, place: &Place) -> Returned {
            self.join_owned_place_candidates(place, &self.owned_place_candidates(place))
        }

        pub(in crate::check) fn join_owned_place_candidates(&self, place: &Place, candidates: &[(String, Vec<usize>, Returned)]) -> Returned {
            fn initialization(position: &Position, path: &[usize], sources: &[PlaceSource<'_>]) -> Position {
                match position {
                    Position::Indexed(choices, index) => Position::Indexed(
                        choices.iter().map(|choice| initialization(choice, path, sources)).collect(), *index,
                    ),
                    position => {
                        let source = sources.iter().find(|source| source.position == *position).unwrap();
                        at(source.value, path).and_then(|data| data.initialization.clone()).unwrap_or(Position::Initialized)
                    }
                }
            }

            let root = place.owned_positions().unwrap().into_iter().next().unwrap();
            let mut join = PlaceJoin {
                builder: self,
                root: &root,
                result: None,
                sources: candidates.iter().map(|(_, _, value)| PlaceSource {
                    position: storage_ref(value).unwrap().owned_positions().unwrap().into_iter().next().unwrap(),
                    value,
                    selected: None,
                }).collect(),
            };
            let count = join.sources.len() as u64;
            let host = PlaceChoiceHost { condition: place_condition, merge: merge_place_payload };
            unsafe { source_join_place_candidates((&mut join as *mut PlaceJoin<'_, '_>).cast(), count, host) };
            let mut model = join.result.take().unwrap();
            model.select_place_presence(self, join.sources.iter().filter_map(|source| {
                source.selected.as_ref().map(|(when, condition)| (when, condition, source.value))
            }));
            each_data(&mut model, &mut Vec::new(), &mut |data, path| {
                data.initialization = Some(initialization(&root, path, &join.sources));
            });
            set_storage(&mut model, place.clone());
            self.resolve_owned_model(&mut model, None);
            model
        }
        pub(in crate::check) async fn mutable_argument(&mut self,expr:&Expr,access:Access)->Result<Option<cooperative::Argument>> {
            let mut cursor=MutableCursor {phase:0};let mut facts=MutableInputFacts::default();
            let mut data=None;let mut place=None;let mut result=None;
            loop {let step=unsafe{mutable_input_step(cursor,facts)};cursor=step.cursor;match step.need {
                MutableInputNeed::Reference=>{data=unsafe{self.world.call(self.application_reference(expr)).await}?;facts.present=u32::from(data.is_some());},
                MutableInputNeed::Borrowed=>return Ok(Some(cooperative::Argument::BorrowedData(data.take().unwrap()))),
                MutableInputNeed::IsPlace=>facts.place=u32::from(self.is_place(expr)),
                MutableInputNeed::Place=>{place=unsafe{self.world.call(self.mutable_place(expr,access)).await}?;facts.present=u32::from(place.is_some());},
                MutableInputNeed::Dataset=>facts.dataset=u32::from(place.as_ref().unwrap().ty().dataset.is_some()),
                MutableInputNeed::Application=>{let data=unsafe{self.world.call(self.application_place_reference(place.take().unwrap(),expr.span())).await}?;return Ok(Some(cooperative::Argument::BorrowedData(data)));},
                MutableInputNeed::Owns=>facts.owns=u32::from(place.as_ref().unwrap().ty().owns_resources()),
                MutableInputNeed::Plain=>return Ok(Some(cooperative::Argument::Reference(self.borrow_owned(place.take().unwrap())))),
                MutableInputNeed::Owned=>return unsafe{self.world.call(self.owned_reference_argument(place.take().unwrap(),None,access,expr.span())).await},
                MutableInputNeed::Evaluate=>{result=unsafe{self.world.call(self.evaluate_returned(expr,None)).await}?;facts.continuing=u32::from(self.flow.continues());},
                MutableInputNeed::Returned=>return unsafe{self.world.call(self.mutable_returned_argument(result,access,expr.span())).await},
                MutableInputNeed::Empty=>return Ok(None),
            }}
        }
        pub(in crate::check) async fn mutable_returned_argument(&mut self,mut result:Option<Returned>,access:Access,span:Span)->Result<Option<cooperative::Argument>> {
            let mut cursor=MutableCursor {phase:0};let kind=result.as_ref().map_or(0,Returned::kind);
            let mut owner=None;let mut value=None;let mut place=None;
            loop {let step=unsafe{mutable_value_step(cursor,kind)};cursor=step.cursor;match step.need {
                MutableValueNeed::HoldData=>{let Returned::Dataset(data)=result.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};owner=Some(self.hold_binding(Binding::ApplicationData(data.clone())));},
                MutableValueNeed::BorrowData=>{let Returned::Dataset(data)=result.as_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};data.ownership=Ownership::Borrowed;},
                MutableValueNeed::Scoped=>return Ok(Some(cooperative::Argument::Scoped{value:result.take().unwrap(),owner:owner.take().unwrap()})),
                MutableValueNeed::BindOwner=>{let Returned::OwnedValue(item)=result.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};value=Some(self.owned_value_binding(item,true));},
                MutableValueNeed::OwnerPlace=>place=value.as_ref().unwrap().place(),
                MutableValueNeed::HoldOwner=>owner=Some(self.hold_binding(Binding::OwnedValue(value.take().unwrap()))),
                MutableValueNeed::Reference=>return unsafe{self.world.call(self.owned_reference_argument(place.take().unwrap(),owner,access,span)).await},
                MutableValueNeed::Invalid=>return self.fail(span,"B224","独占临时参数需要实际拥有值或dataset"),
            }}
        }
        async fn owned_reference_argument(&mut self,place:Place,owner:Option<String>,access:Access,span:Span)->Result<Option<cooperative::Argument>> {
            let mut cursor=MutableCursor {phase:0};let mut facts=OwnedInputFacts {application:u32::from(matches!(place.storage(),Place::ApplicationElement{..})),borrowed:0,available:0,access};
            let mut value=None;
            loop {let step=unsafe{owned_input_step(cursor,facts)};cursor=step.cursor;match step.need {
                need @ (OwnedInputNeed::Application|OwnedInputNeed::Model)=>{
                    let model=match need{OwnedInputNeed::Application=>unsafe{self.world.call(self.application_owned_argument(&place,step.reading!=0,span)).await}?,_=>self.owned_place_model(&place)};
                    let Returned::OwnedValue(item)=model else{unsafe{std::hint::unreachable_unchecked()}};facts.borrowed=u32::from(item.ownership==Ownership::Borrowed);value=Some(item);
                }
                OwnedInputNeed::Borrowed=>return self.fail(span,"B227","read聚合不能提升为独占借用"),
                OwnedInputNeed::Prepare=>self.prepare_owned_value(value.as_ref().unwrap()),
                OwnedInputNeed::Available=>facts.available=u32::from(value.as_ref().unwrap().all_available()),
                OwnedInputNeed::Unavailable=>return self.fail(span,"B227","inout聚合需要全部活动拥有资源"),
                OwnedInputNeed::Load=>unsafe{self.world.call(self.load_owned_value(value.as_mut().unwrap(),span)).await}?,
                OwnedInputNeed::Reference=>return Ok(Some(cooperative::Argument::OwnedReference{value:value.take().unwrap(),place,owner})),
            }}
        }
        pub(in crate::check) async fn complete_task_owned_places(
            &mut self,sources:&view::Borrow,
            returned:impl Fn(&mut Self,&outputs::TaskGuard)->Option<Value>,success:Option<&Value>,
            complete_inputs:impl std::ops::AsyncFn(&mut Self,&[view::TaskInputCompletion])->Result<()>,span:Span,
        )->Result<()> {
            let sources=sources.restricted(&self.path);
            let active=sources.sources.entries().filter(|(_,when)|when.possible()).collect::<Vec<_>>();
            let closed=!sources.inputs.entries().any(|(_,when)|when.possible())
                && !sources.calls.entries().any(|(_,when)|when.possible())
                && !sources.reads.entries().any(|(_,when)|when.possible());
            let mut step=unsafe { next_task_completion(active.as_ptr().cast(), active.len(), 0, u32::from(closed), task_source) };
            if matches!(step.mode, TaskCompletionMode::Complete) {
                return Ok(());
            }
            let owners=self.env.values().filter_map(|binding|match binding {
                Binding::OwnedValue(value)=>Some(value.clone()),
                _=>None,
            }).collect::<Vec<_>>();
            while !matches!(step.mode, TaskCompletionMode::Complete) {
                let current = step;
                step = unsafe { next_task_completion(active.as_ptr().cast(), active.len(), current.index + 1,
                    u32::from(closed), task_source) };
                let (source_kind, when) = &active[current.index];
                let view::Source::Task { guards, completions, .. } = source_kind else { continue };
                let complete=async |builder:&mut Self| {
                    builder.path=bounds::Clause::both(&builder.path,when);
                    let complete_guards=async |builder:&mut Self| {
                        for guard in guards {
                            let target=address::Initialization{
                                source:address::InitializationSource::Task(guard.target.clone()),
                                when:bounds::Condition::constant(true),
                            }.positions(&builder.path);
                            if !guard.ty.owns_resources() {
                                let returned=returned(builder,guard);
                                let guards=unsafe { builder.world.call(guard.guards(builder,returned.as_ref(),span,Some)).await }?;
                                builder.initialize_output_positions(target,&guards);
                            } else if let Some(reference) = builder.task_dataset_output_reference(&guard.target, &guard.ty) {
                                let returned = returned(builder, guard);
                                let guards = unsafe { builder.world.call(guard.guards(builder, returned.as_ref(), span, Some)).await }?;
                                let mut model = unsafe { builder.world.call(guard.written_value(builder, returned.as_ref())).await }?;
                                outputs::apply_ownership(&mut model, &guard.ty, 0, &guards);
                                unsafe { builder.world.call(builder.apply_application_dataset_model(&reference, application::ElementFacts::Known(Box::new(model)))).await }?;
                                builder.initialize_output_positions(target, &guards);
                            } else if let Some(place)=builder.task_owned_write_place(&owners,&target) {
                                let returned=returned(builder,guard);
                                let guards=unsafe { builder.world.call(guard.guards(builder,returned.as_ref(),span,Some)).await }?;
                                let mut model=unsafe { builder.world.call(guard.written_value(builder,returned.as_ref())).await }?;
                                outputs::apply_ownership(&mut model,place.ty(),0,&guards);
                                let proof=bounds::Proof::capture(&builder.returned_storage(&model));
                                unsafe { builder.world.call(builder.assign_owned_proof(&place,proof,false)).await }?;
                                unsafe { builder.world.call(builder.assign_owned_place(&place,model)).await }?;
                                builder.initialize_output(&place,&guards);
                            }
                        }
                        Ok(())
                    };
                    if !guards.is_empty() {
                        if let Some(success)=success {
                            unsafe { builder.world.call(builder.conditional_blocks(success.clone(),complete_guards,async |_|Ok(()),span)).await }?;
                        } else {
                            complete_guards(builder).await?;
                        }
                    }
                    complete_inputs(builder,completions).await
                };
                if matches!(current.mode, TaskCompletionMode::Direct) {
                    return complete(self).await;
                }
                if let Some(presence) = self.task_source_presence(source_kind, &active) {
                    let condition = Value {
                        ty: Ty::scalar(Scalar::Bool),
                        regs: vec![self.presence_register(&presence, None)],
                        proof: bounds::Proof::condition(presence.condition()),
                        literal: false,
                        uniform: false,
                        constant: None,
                    };
                    unsafe { self.world.call(self.conditional_blocks(condition,complete,async |_|Ok(()),span)).await }?;
                }
            }
            Ok(())
        }
        fn task_source_controls<'a>(&'a self, active: &[(&view::Source, bounds::Clause)]) -> Vec<Cow<'a, Value>> {
            let values = self.env.values().filter_map(|binding| match binding {
                Binding::Value(value) if value.ty == Ty::scalar(Scalar::Bool) => Some(value),
                _ => None,
            });
            task_control_values(active, values)
        }

        pub(in crate::check) fn task_source_presence(
            &self, source: &view::Source, active: &[(&view::Source, bounds::Clause)],
        ) -> Option<Presence> {
            let mut search = TaskSourceSearch::new(self, source, active);
            let mut result = Presence::None;
            let selected = unsafe {
                task_source_select(ptr::from_mut(&mut search).cast(), active.len(),
                    ptr::from_mut(&mut result).cast(), TASK_SOURCE_HOST)
            };
            (selected != 0).then_some(result)
        }

        pub(in crate::check) async fn assign_owned_place(&mut self,place:&Place,value:Returned)->Result<()>{
            if matches!(place.storage(),Place::ApplicationElement{..}) {
                return unsafe { self.world.call(self.assign_application_owned_argument(place, Some(&value))).await };
            }
            for(name,path,old)in self.owned_place_candidates(place){
                let mut value=value.clone();
                if let(Returned::OwnedValue(value),Returned::OwnedValue(old))=(&mut value,&old){value.declaration=old.declaration;}
                let actual=storage(&old).unwrap();let when=Presence::selected(&place.owned_positions().unwrap()[0],&actual.owned_positions().unwrap()[0]);value.join_presence(old,&when,None);set_storage(&mut value,actual);
                self.store_owned_candidate(name,&path,value);
            }
            Ok(())
        }
        fn store_owned_candidate(&mut self,name:String,path:&[usize],value:Returned){
            fn replace(owner:&mut owned_values::OwnedValue,path:&[usize],value:Returned){let target=owner.payloads[path[0]].as_deref_mut().unwrap();if path.len()==1{*target=value;}else{let Returned::OwnedValue(child)=target else{unreachable!()};replace(child,&path[1..],value);}}
            if path.is_empty(){self.env.insert(name,match value{Returned::Dataset(data)=>Binding::ApplicationData(data),Returned::OwnedValue(value)=>Binding::OwnedValue(value),_=>unreachable!()});}else{let Some(Binding::OwnedValue(owner))=self.env.get_mut(&name)else{unreachable!()};replace(owner,path,value);}
        }
        pub(in crate::check) async fn move_owned_place(&mut self, place: &Place) -> Result<()> {
            if matches!(place.storage(), Place::ApplicationElement { .. }) {
                return unsafe { self.world.call(self.assign_application_owned_argument(place, None)).await };
            }
            for (name, path, mut old) in self.owned_place_candidates(place) {
                let actual = storage(&old).unwrap();
                let when = Presence::selected(&place.owned_positions().unwrap()[0], &actual.owned_positions().unwrap()[0]);
                self.forget_owned_metadata(&old);
                old.restrict_owned(&when.not());
                self.store_owned_candidate(name, &path, old);
            }
            Ok(())
        }
        pub(in crate::check) async fn take_owned_place(&mut self,place:Place,span:Span)->Result<Returned>{
            unsafe { self.world.call(self.require_place_access(&place,Access::Write,span)).await }?;
            let element=matches!(place.storage(),Place::ApplicationElement{..});
            let mut value=if element{
                self.require_owned_writable(&place,span)?;unsafe { self.world.call(self.writable_storage(&place,span,None)).await }?;
                unsafe { self.world.call(self.application_owned_argument(&place,true,span)).await }?
            }else{self.owned_place_model(&place)};
            let resources=match &value{Returned::Dataset(data)=>vec![data],Returned::OwnedValue(value)=>value.resources(),_=>Vec::new()};
            for data in resources{if self.application_position_borrowed(data.root.identity()){return self.fail(span,"B227","dataset的元素仍被游标或位置借用，不能移动拥有值");}}
            match &value{Returned::Dataset(data)=>{self.application_available(data,span)?;if data.ownership!=Ownership::Owned{return self.fail(span,"B227","借用资源不能从拥有位置移动");}},Returned::OwnedValue(value)=>{if !value.all_available(){return self.fail(span,"B227","拥有位置仍有未初始化或已经移动的资源");}},_=>unreachable!()}
            self.prepare_owned_read(&value);unsafe { self.world.call(self.require_initialized(&place,span)).await }?;
            let packed=if element{self.returned_storage(&value)}else{unsafe { self.world.call(self.read_storage_value(&place,span,None)).await }?};
            unsafe { self.world.call(self.move_owned_place(&place)).await }?;
            native_function::rebind_moved_model(&mut value,packed.regs);
            Ok(value)
        }
        pub(in crate::check) async fn assign_owned_storage(&mut self,place:Place,op:&str,rhs:&Expr,span:Span)->Result<()> {
            self.require_owned_writable(&place,span)?;
            unsafe { self.world.call(self.writable_storage(&place,span,Some(bounds::Proof::default()))).await }?;
            if op!="="{return self.fail(span,"B224","拥有内容只支持整份移动赋值");}
            let held = matches!(place.storage(), Place::ApplicationElement { .. })
                .then(|| self.hold_binding(Binding::AtomicBorrow(place.clone())));
            let result=unsafe { self.world.call(self.evaluate_returned(rhs,Some(place.ty()))).await };
            if let Some(held)=held{self.env.remove(&held);}
            let result=result?;
            if !self.flow.continues(){return Ok(());}
            let value=result.ok_or_else(||Diagnostic{source:self.scope.source().clone(),span,code:"B228",message:"拥有赋值需要实际值或资源".into()})?;
            self.view_uses.after(rhs.span());
            let old=if matches!(place.storage(),Place::ApplicationElement{..}) {
                unsafe { self.world.call(self.application_owned_argument(&place,false,span)).await }?
            } else {
                self.owned_place_model(&place)
            };
            unsafe { self.world.call(self.store_owned_returned(place,old,value,span)).await }
        }
        pub(in crate::check) async fn store_owned_returned(&mut self,place:Place,old:Returned,mut value:Returned,span:Span)->Result<()> {
            unsafe { self.world.call(self.check_returned_type(&mut value,place.ty(),span)).await }?;
            let packed=self.returned_storage(&value);
            let held=self.hold_binding(match &value {
                Returned::Dataset(data)=>Binding::ApplicationData(data.clone()),
                Returned::OwnedValue(owner)=>Binding::OwnedValue(owner.clone()),
                _=>unreachable!(),
            });
            unsafe { self.world.call(self.move_owned_place(&place)).await }?;
            unsafe { self.world.call(self.drop_returned(old,&view::Borrow::default(),span)).await }?;
            unsafe { self.world.call(self.write_storage_value(&place,&packed,span,None)).await }?;
            unsafe { self.world.call(self.assign_owned_proof(&place,bounds::Proof::capture(&packed),packed.uniform)).await }?;
            self.initialize(&place);
            unsafe { self.world.call(self.assign_owned_place(&place,value)).await }?;
            self.env.remove(&held);
            Ok(())
        }
    }

    #[repr(u32)]
    enum TaskCompletionMode { Complete, Direct, Conditional }

    #[repr(C)]
    struct TaskCompletion {
        index: usize,
        mode: TaskCompletionMode,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_payload::next_task_completion"]
        fn next_task_completion(inputs: *const c_void, count: usize, start: usize, closed: u32,
            task: unsafe extern "C" fn(*const c_void, usize) -> bool) -> TaskCompletion;
    }

    unsafe extern "C" fn task_source(inputs: *const c_void, index: usize) -> bool {
        let (source, _) = unsafe { &*inputs.cast::<(&view::Source, bounds::Clause)>().add(index) };
        matches!(source, view::Source::Task { .. })
    }

    #[repr(C)]#[derive(Clone,Copy)]struct MutableCursor {phase:u32}
    #[repr(C)]#[derive(Clone,Copy,Default)]struct MutableInputFacts {present:u32,place:u32,dataset:u32,owns:u32,continuing:u32}
    #[repr(u32)]enum MutableInputNeed {Reference,Borrowed,IsPlace,Place,Dataset,Application,Owns,Plain,Owned,Evaluate,Returned,Empty}
    #[repr(C)]struct MutableInputStep {cursor:MutableCursor,need:MutableInputNeed}
    #[repr(u32)]enum MutableValueNeed {HoldData,BorrowData,Scoped,BindOwner,OwnerPlace,HoldOwner,Reference,Invalid}
    #[repr(C)]struct MutableValueStep {cursor:MutableCursor,need:MutableValueNeed}
    #[repr(C)]#[derive(Clone,Copy)]struct OwnedInputFacts {application:u32,borrowed:u32,available:u32,access:Access}
    #[repr(u32)]enum OwnedInputNeed {Application,Model,Borrowed,Prepare,Available,Unavailable,Load,Reference}
    #[repr(C)]struct OwnedInputStep {cursor:MutableCursor,need:OwnedInputNeed,reading:u32}
    unsafe extern "C" {
     #[link_name="bootstrap.call_arguments::mutable_input_step"]fn mutable_input_step(cursor:MutableCursor,facts:MutableInputFacts)->MutableInputStep;
     #[link_name="bootstrap.call_arguments::mutable_value_step"]fn mutable_value_step(cursor:MutableCursor,kind:u32)->MutableValueStep;
     #[link_name="bootstrap.call_arguments::owned_input_step"]fn owned_input_step(cursor:MutableCursor,facts:OwnedInputFacts)->OwnedInputStep;
    }

    type Address = *mut c_void;
    type SourceControls<'a> = std::vec::IntoIter<Cow<'a, Value>>;

    #[repr(C)]
    struct TaskControlValue {
        register: Reg,
        value: *const Value,
    }

    #[repr(C)]
    struct TaskControlHost {
        environment: unsafe extern "C" fn(Address) -> TaskControlValue,
        required: unsafe extern "C" fn(Address, usize) -> *const c_void,
        add_case: unsafe extern "C" fn(Address, usize, u32),
        append: unsafe extern "C" fn(Address, TaskControlValue),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_presence::task_source_controls"]
        fn b_task_source_controls(sources: usize, context: Address, host: TaskControlHost);
    }

    fn task_control_values<'a, I>(active: &[(&view::Source, bounds::Clause)], values: I) -> Vec<Cow<'a, Value>>
    where I: Iterator<Item = &'a Value> {
        struct Controls<'a, 'b, I> {
            active: &'b [(&'b view::Source, bounds::Clause)],
            values: I,
            required: bounds::TaskControlFacts,
            paths: [bounds::Clause; 2],
            results: Vec<Cow<'a, Value>>,
        }

        unsafe extern "C" fn environment<'a, I: Iterator<Item = &'a Value>>(context: Address) -> TaskControlValue {
            let state = unsafe { &mut *context.cast::<Controls<'a, '_, I>>() };
            match state.values.next() {
                Some(value) => TaskControlValue { register: value.regs[0], value },
                None => TaskControlValue { register: 0, value: ptr::null() },
            }
        }

        unsafe extern "C" fn required<I>(context: Address, index: usize) -> *const c_void {
            let state = unsafe { &mut *context.cast::<Controls<'_, '_, I>>() };
            state.required.required(&state.active[index].1)
        }

        unsafe extern "C" fn add_case<I>(context: Address, index: usize, truth: u32) {
            let state = unsafe { &mut *context.cast::<Controls<'_, '_, I>>() };
            let path = &mut state.paths[truth as usize];
            *path = bounds::Clause::either(path, &state.active[index].1);
        }

        unsafe extern "C" fn append<I>(context: Address, control: TaskControlValue) {
            let state = unsafe { &mut *context.cast::<Controls<'_, '_, I>>() };
            if let Some(value) = unsafe { control.value.as_ref() } {
                state.results.push(Cow::Borrowed(value));
            } else {
                let [no, yes] = std::mem::replace(&mut state.paths, std::array::from_fn(|_| bounds::Clause::impossible()));
                let proof = bounds::Proof::condition(bounds::Condition::paths(yes, no));
                state.results.push(Cow::Owned(Value { ty: Ty::scalar(Scalar::Bool), regs: vec![control.register],
                    proof, literal: false, uniform: false, constant: None }));
            }
        }

        let mut state = Controls { active, values, required: bounds::TaskControlFacts::default(),
            paths: std::array::from_fn(|_| bounds::Clause::impossible()), results: Vec::new() };
        let host = TaskControlHost { environment: environment::<I>, required: required::<I>,
            add_case: add_case::<I>, append: append::<I> };
        unsafe { b_task_source_controls(active.len(), ptr::from_mut(&mut state).cast(), host) };
        state.results
    }

    struct TaskSourceSearch<'a, 'world> {
        builder: &'a Builder<'world>,
        source: &'a view::Source,
        active: &'a [(&'a view::Source, bounds::Clause)],
        controls: Option<SourceControls<'a>>,
        current: Option<Cow<'a, Value>>,
    }

    impl<'a, 'world> TaskSourceSearch<'a, 'world> {
        fn new(builder: &'a Builder<'world>, source: &'a view::Source,
            active: &'a [(&'a view::Source, bounds::Clause)]) -> Self {
            Self { builder, source, active, controls: None, current: None }
        }
    }

    #[repr(C)]
    struct TaskSourceBranches {
        yes: Address,
        yes_count: usize,
        yes_result: Address,
        no: Address,
        no_count: usize,
        no_result: Address,
    }

    #[repr(C)]
    struct TaskSourceHost {
        matches: unsafe extern "C" fn(Address, usize) -> u32,
        next_control: unsafe extern "C" fn(Address) -> *const c_void,
        partition: unsafe extern "C" fn(Address, *const c_void, Address) -> u32,
        truth: unsafe extern "C" fn(Address, u32),
        merge: unsafe extern "C" fn(Address, *const c_void, Address, Address),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_presence::task_source_select"]
        fn task_source_select(input: Address, count: usize, output: Address, host: TaskSourceHost) -> u32;
        #[link_name = "bootstrap.ownership_presence::task_source_split"]
        fn task_source_split(count: usize, control: *const c_void, branches: TaskSourceBranches,
            output: Address, host: TaskSourceHost) -> u32;
    }

    unsafe extern "C" fn source_matches(input: Address, index: usize) -> u32 {
        let search = unsafe { &*input.cast::<TaskSourceSearch<'_, '_>>() };
        u32::from(search.active[index].0 == search.source)
    }

    unsafe extern "C" fn next_control(input: Address) -> *const c_void {
        let search = unsafe { &mut *input.cast::<TaskSourceSearch<'_, '_>>() };
        let controls = search.controls.get_or_insert_with(||
            search.builder.task_source_controls(search.active).into_iter());
        search.current = controls.next();
        search.current.as_deref().map_or(ptr::null(), |value| ptr::from_ref(value).cast())
    }

    // Both branch containers and the selected control live until this synchronous B call returns.
    unsafe extern "C" fn partition_sources(input: Address, control: *const c_void, output: Address) -> u32 {
        let search = unsafe { &*input.cast::<TaskSourceSearch<'_, '_>>() };
        let value = unsafe { &*control.cast::<Value>() };
        let condition = bounds::Condition::of(value);
        let select = |truth| search.active.iter().filter_map(|(source, when)| {
            let when = condition.assume(when, truth);
            when.possible().then_some((*source, when))
        }).collect::<Vec<_>>();
        let yes = select(true);
        let no = select(false);
        let mut yes_search = TaskSourceSearch::new(search.builder, search.source, &yes);
        let mut no_search = TaskSourceSearch::new(search.builder, search.source, &no);
        let mut yes_result = Presence::None;
        let mut no_result = Presence::None;
        let branches = TaskSourceBranches {
            yes: ptr::from_mut(&mut yes_search).cast(),
            yes_count: yes.len(),
            yes_result: ptr::from_mut(&mut yes_result).cast(),
            no: ptr::from_mut(&mut no_search).cast(),
            no_count: no.len(),
            no_result: ptr::from_mut(&mut no_result).cast(),
        };
        unsafe { task_source_split(search.active.len(), control, branches, output, TASK_SOURCE_HOST) }
    }

    unsafe extern "C" fn task_source_truth(output: Address, value: u32) {
        unsafe { *output.cast::<Presence>() = if value == 0 { Presence::None } else { Presence::All }; }
    }

    unsafe extern "C" fn merge_task_source(output: Address, control: *const c_void, yes: Address, no: Address) {
        let condition = Presence::input(unsafe { &*control.cast::<Value>() });
        let yes = std::mem::replace(unsafe { &mut *yes.cast::<Presence>() }, Presence::None);
        let no = std::mem::replace(unsafe { &mut *no.cast::<Presence>() }, Presence::None);
        unsafe { *output.cast::<Presence>() = condition.clone().and(yes).or(condition.not().and(no)); }
    }

    const TASK_SOURCE_HOST: TaskSourceHost = TaskSourceHost {
        matches: source_matches,
        next_control,
        partition: partition_sources,
        truth: task_source_truth,
        merge: merge_task_source,
    };
}

pub(super) mod cleanup {
    use super::*;
    use std::{ffi::c_void,ptr};
    type Address=*const c_void;
    #[derive(Clone,Copy,Default)]
    #[repr(u32)] enum Kind { #[default] Unknown = 0, Value = 2, Owned = 3, Data = 4 }
    #[derive(Clone,Copy)]
    #[repr(C)]struct Info{flags:u32,count:u64}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Field{word:u32,ty:Address}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Host{
     inspect:unsafe extern "C" fn(Address)->Info,
     selected:unsafe extern "C" fn(Address,u32,Address,*mut c_void,Info),
     fields:unsafe extern "C" fn(Address,u32,Address,*mut c_void),
     child:unsafe extern "C" fn(Address,u64)->Address,
     offset:unsafe extern "C" fn(Address,u64,u32)->u32,
     word:unsafe extern "C" fn(Address,u64)->u32,
     field:unsafe extern "C" fn(Address,u64)->Field,
     emit:unsafe extern "C" fn(*mut c_void,u64,Address,Address),
    }
    type ViewEntry=unsafe extern "C" fn(Address,u32,Address,*mut c_void,Info,Host);
    unsafe extern "C"{
     #[link_name="bootstrap.ownership_cleanup::views"]fn views(node:Address,offset:u32,path:Address,context:*mut c_void,info:Info,host:Host);
     #[link_name="bootstrap.ownership_cleanup::views_active"]fn views_active(node:Address,offset:u32,path:Address,context:*mut c_void,info:Info,host:Host);
     #[link_name="bootstrap.ownership_cleanup::views_selected"]fn views_selected(node:Address,offset:u32,path:Address,context:*mut c_void,info:Info,host:Host);
     #[link_name="bootstrap.ownership_cleanup::fields"]fn fields(list:Address,count:u64,offset:u32,path:Address,context:*mut c_void,host:Host);
    }
    fn info(value:&OwnedValuePayload)->Info{
     let ty=&value.value.ty;
     Info{flags:u32::from(value.ownership.may_own())|(u32::from(matches!(value.ownership,Ownership::Conditional(_)))<<1)|(u32::from(ty.cleanup.is_some())<<2)|(u32::from(ty.task_result().is_some())<<3)|(u32::from(ty.has_variants())<<4),count:value.payloads.len()as u64}
    }
    unsafe extern "C" fn inspect(node:Address)->Info{info(unsafe{&*node.cast::<OwnedValuePayload>()})}
    unsafe extern "C" fn child(node:Address,index:u64)->Address{
     match unsafe{&*node.cast::<OwnedValuePayload>()}.payloads[index as usize].as_deref(){Some(Returned::OwnedValue(value))=>ptr::from_ref(value.as_ref()).cast(),_=>ptr::null()}
    }
    unsafe extern "C" fn offset(node:Address,index:u64,variant:u32)->u32{
     let ty=&unsafe{&*node.cast::<OwnedValuePayload>()}.value.ty;
     if variant!=0{ty.variant_payload_offset()}else{ty.aggregate_part(index as usize).0}
    }
    struct Views<'a,F>{root:&'a Value,into:&'a mut view::Borrow,map:&'a F}
    fn host<F:Fn(usize,&Ty,view::Borrow)->view::Borrow>()->Host{Host{inspect,selected:selected::<F>,fields:borrow_fields::<F>,child,offset,word:word::<F>,field,emit:emit::<F>}}
    unsafe extern "C" fn selected<F:Fn(usize,&Ty,view::Borrow)->view::Borrow>(node:Address,offset:u32,path:Address,context:*mut c_void,info:Info){
     let value=unsafe{&*node.cast::<OwnedValuePayload>()};let Ownership::Conditional(when)=&value.ownership else{unsafe{std::hint::unreachable_unchecked()}};
     let selected=when.condition().assume(unsafe{&*path.cast::<bounds::Clause>()},true);
     unsafe{views_selected(node,offset,ptr::from_ref(&selected).cast(),context,info,host::<F>())};
    }
    unsafe extern "C" fn borrow_fields<F:Fn(usize,&Ty,view::Borrow)->view::Borrow>(node:Address,offset:u32,path:Address,context:*mut c_void){
     let value=unsafe{&*node.cast::<OwnedValuePayload>()};let list=value.value.ty.borrow_fields();
     unsafe{fields(ptr::from_ref(&list).cast(),list.len()as u64,offset,path,context,host::<F>())};
    }
    unsafe extern "C" fn field(list:Address,index:u64)->Field{
     let list=unsafe{&*list.cast::<Vec<(u32,&Ty)>>()};let(word,ty)=list[index as usize];Field{word,ty:ptr::from_ref(ty).cast()}
    }
    unsafe extern "C" fn word<F>(context:Address,index:u64)->u32{unsafe{&*context.cast::<Views<'_,F>>()}.root.ty.components[index as usize].1}
    unsafe extern "C" fn emit<F:Fn(usize,&Ty,view::Borrow)->view::Borrow>(context:*mut c_void,index:u64,ty:Address,path:Address){
     let context=unsafe{&mut *context.cast::<Views<'_,F>>()};let borrow=context.root.proof.view_borrow(index as usize).restricted(unsafe{&*path.cast::<bounds::Clause>()});
     context.into.union(&(context.map)(index as usize,unsafe{&*ty.cast::<Ty>()},borrow));
    }
    fn accumulate_views<F:Fn(usize,&Ty,view::Borrow)->view::Borrow>(value:&OwnedValuePayload,into:&mut view::Borrow,map:&F,info:Info,entry:ViewEntry){
     let mut context=Views{root:&value.value,into,map};let path=bounds::Clause::default();
     unsafe{entry(ptr::from_ref(value).cast(),0,ptr::from_ref(&path).cast(),ptr::from_mut(&mut context).cast(),info,host::<F>())};
    }

    #[repr(C)]
    struct CleanupNode {
        node: Address,
        kind: Kind,
    }

    impl CleanupNode {
        fn owned(value: &OwnedValuePayload) -> Self {
            Self { node: ptr::from_ref(value).cast(), kind: Kind::Owned }
        }

        fn data(value: &application::Data) -> Self {
            Self { node: ptr::from_ref(value).cast(), kind: Kind::Data }
        }

        fn returned(value: Option<&Returned>) -> Self {
            match value {
                Some(Returned::OwnedValue(value)) => Self::owned(value),
                Some(Returned::Dataset(value)) => Self::data(value),
                Some(_) => Self { node: ptr::null(), kind: Kind::Value },
                None => Self { node: ptr::null(), kind: Kind::Unknown },
            }
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CleanupHost {
        borrow_size: usize,
        borrow_align: usize,
        owner: unsafe extern "C" fn(Address) -> Info,
        data: unsafe extern "C" fn(Address) -> u32,
        owner_views: unsafe extern "C" fn(Address, *mut view::Borrow, Info),
        child: unsafe extern "C" fn(Address, usize) -> CleanupNode,
        element: unsafe extern "C" fn(Address) -> CleanupNode,
        initialize: unsafe extern "C" fn(*mut view::Borrow),
        drop_borrow: unsafe extern "C" fn(*mut view::Borrow),
        restrict_owner: unsafe extern "C" fn(Address, &mut view::Borrow),
        restrict_data: unsafe extern "C" fn(Address, &mut view::Borrow),
        unresolved: unsafe extern "C" fn(&mut view::Borrow),
        merge: unsafe extern "C" fn(&mut view::Borrow, &view::Borrow),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_cleanup::cleanup_begin"]
        fn cleanup_begin(subject: CleanupNode, output: &mut view::Borrow, host: CleanupHost) -> *mut c_void;
        #[link_name = "bootstrap.ownership_cleanup::cleanup_advance"]
        fn cleanup_advance(top: &mut *mut c_void, stored: bool, host: CleanupHost) -> *const application::Data;
        #[link_name = "bootstrap.ownership_cleanup::cleanup_cancel"]
        fn cleanup_cancel(top: *mut c_void, host: CleanupHost);
    }

    const CLEANUP_HOST: CleanupHost = CleanupHost {
        borrow_size: std::mem::size_of::<view::Borrow>(),
        borrow_align: std::mem::align_of::<view::Borrow>(),
        owner: inspect,
        data: data_flags,
        owner_views,
        child: cleanup_child,
        element: cleanup_element,
        initialize: initialize_borrow,
        drop_borrow,
        restrict_owner,
        restrict_data,
        unresolved,
        merge,
    };

    unsafe extern "C" fn data_flags(node: Address) -> u32 {
        let data = unsafe { &*node.cast::<application::Data>() };
        let active = data.ownership.may_own() && data.length.maximum() != 0;
        u32::from(active) | (u32::from(matches!(data.ownership, Ownership::Conditional(_))) << 1)
    }

    unsafe extern "C" fn owner_views(node: Address, output: *mut view::Borrow, info: Info) {
        let owner = unsafe { &*node.cast::<OwnedValuePayload>() };
        accumulate_views(owner, unsafe { &mut *output }, &|_, _, borrow| borrow, info, views_active);
    }

    unsafe extern "C" fn cleanup_child(node: Address, index: usize) -> CleanupNode {
        let owner = unsafe { &*node.cast::<OwnedValuePayload>() };
        CleanupNode::returned(owner.payloads[index].as_deref())
    }

    unsafe extern "C" fn cleanup_element(node: Address) -> CleanupNode {
        let data = unsafe { &*node.cast::<application::Data>() };
        CleanupNode::returned(data.elements.known())
    }

    unsafe extern "C" fn initialize_borrow(output: *mut view::Borrow) {
        unsafe { output.write(view::Borrow::default()); }
    }

    unsafe extern "C" fn drop_borrow(output: *mut view::Borrow) {
        unsafe { output.drop_in_place(); }
    }

    unsafe extern "C" fn restrict_owner(node: Address, output: &mut view::Borrow) {
        restrict(&unsafe { &*node.cast::<OwnedValuePayload>() }.ownership, output);
    }

    unsafe extern "C" fn restrict_data(node: Address, output: &mut view::Borrow) {
        restrict(&unsafe { &*node.cast::<application::Data>() }.ownership, output);
    }

    fn restrict(ownership: &Ownership, output: &mut view::Borrow) {
        let Ownership::Conditional(when) = ownership else { unsafe { std::hint::unreachable_unchecked() } };
        *output = std::mem::take(output).restricted_by(&when.condition().assume(&bounds::Clause::default(), true));
    }

    unsafe extern "C" fn unresolved(output: &mut view::Borrow) {
        *output = view::Borrow::source(view::Source::Unresolved);
    }

    unsafe extern "C" fn merge(output: &mut view::Borrow, nested: &view::Borrow) {
        output.union(nested);
    }

    struct CleanupWalk(*mut c_void);

    impl Drop for CleanupWalk {
        fn drop(&mut self) {
            unsafe { cleanup_cancel(self.0, CLEANUP_HOST); }
        }
    }

    async fn walk(builder: &Builder<'_>, subject: CleanupNode, output: &mut view::Borrow) -> Result<()> {
        // The caller holds the original subject and output for the whole traversal.
        let mut walk = CleanupWalk(unsafe { cleanup_begin(subject, output, CLEANUP_HOST) });
        let mut stored = false;
        loop {
            let pending = unsafe { cleanup_advance(&mut walk.0, stored, CLEANUP_HOST).as_ref() };
            let Some(data) = pending else { return Ok(()); };
            stored = unsafe { builder.world.call(builder.world.stored_borrows(
                &data.ty, builder.scope.source(), builder.scope.span(), builder.scope.module(), builder.scope.imports(), true,
            )).await }?;
        }
    }

    pub(in crate::check) async fn cleanup_borrow(builder: &Builder<'_>, value: &Binding, into: &mut view::Borrow) -> Result<()> {
        let subject = match value {
            Binding::OwnedValue(value) => CleanupNode::owned(value),
            Binding::ApplicationData(value) => CleanupNode::data(value),
            _ => return Ok(()),
        };
        walk(builder, subject, into).await
    }

    impl OwnedValuePayload {
        pub(in crate::check) fn cleanup_views(&self, into: &mut view::Borrow,
            map: &impl Fn(usize, &Ty, view::Borrow) -> view::Borrow,
        ) {
            accumulate_views(self, into, map, info(self), views);
        }

        pub(in crate::check) async fn cleanup_borrow(&self, builder: &Builder<'_>, into: &mut view::Borrow) -> Result<()> {
            walk(builder, CleanupNode::owned(self), into).await
        }
    }
}
