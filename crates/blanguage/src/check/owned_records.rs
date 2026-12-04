//! 记录的字段投影保持原局部槽、Frame 数据和每个资源叶的唯一拥有关系。
use super::*;
use application::Ownership;
use owned_values::{OwnedValue,OwnedValuePayload,ReadName as MemberName,read_field as member_field,read_field_name as member_field_name};
use returns::Returned;
mod projection {
    use super::*;
    use crate::check::owned_values::{self, InitialWrite, LoopTarget};
    use std::{ffi::c_void,ptr};
    type Address=*const c_void;
    #[derive(Clone,Copy)]
    #[repr(C)]pub(in crate::check) struct SyntaxSource{nodes:Address,source:Address,stored:Address,expression:crate::syntax::wire::ExprRef}
    #[derive(Clone,Copy)]
    #[repr(C)]pub(in crate::check) struct Bytes{data:*const u8,count:u64}
    impl Bytes{pub(in crate::check) unsafe fn text<'a>(self)->&'a str{unsafe{std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data,self.count as usize))}}}

    #[repr(u32)]
    #[allow(dead_code)] // Produced by the B syntax query.
    enum PlaceRootKind { Other, Named, Address, Temporary }

    #[repr(C)]
    struct RawPlaceRoot { name: Bytes, kind: PlaceRootKind }

    #[derive(Clone, Copy)]
    pub(in crate::check) enum PlaceRoot<'a> {
        Other,
        Name(&'a str),
        Address,
        Temporary,
    }

    impl<'a> PlaceRoot<'a> {
        pub(in crate::check) fn name(self) -> Option<&'a str> {
            match self { Self::Name(name) => Some(name), _ => None }
        }

        pub(in crate::check) fn is_address(self) -> bool { matches!(self, Self::Address) }
    }

    #[derive(Clone,Copy)]
    #[repr(C)]struct TypeInfo{array:Address,length:u64,fields:u64,components:u64,cleanup:bool}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Field{name:Bytes,offset:u32,ty:Address}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Part{offset:u32,ty:Address}
    #[derive(Clone,Copy,Default)]
    #[repr(C)]struct KnownIndex{present:u32,value:u32}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Projection{ty:Address,root:crate::syntax::wire::Text,offset:u32}
    #[derive(Clone,Copy)]
    #[repr(C)]struct Host{
     root:unsafe extern "C" fn(Address,Bytes)->Address,
     index:unsafe extern "C" fn(Address,Bytes)->KnownIndex,
     ty:unsafe extern "C" fn(Address)->TypeInfo,
     owns:unsafe extern "C" fn(Address)->bool,
     field:unsafe extern "C" fn(Address,u64)->Field,
     element:unsafe extern "C" fn(Address,u64)->Part,
     selected_field:unsafe extern "C" fn(Address,Bytes)->Address,
     word:unsafe extern "C" fn(Address,u64)->u32,
     push:unsafe extern "C" fn(*mut c_void,u64),
    }
    unsafe extern "C"{
     #[link_name="bootstrap.ownership_projection::owned"]
     fn b_owned(source:SyntaxSource,env:Address,path:*mut c_void,host:Host)->Projection;
     #[link_name="bootstrap.ownership_projection::owned_type"]
     fn b_type(source:SyntaxSource,env:Address,extraction:bool,host:Host)->OwnedType;
     #[link_name="bootstrap.ownership_projection::initial_loop_projection"]
     fn b_loop_projection(source: SyntaxSource, context: *mut c_void, shape: bool, host: Host) -> InitialPlace;
     #[link_name="bootstrap.ownership_projection::place_root"]
     fn b_place_root(source: SyntaxSource) -> RawPlaceRoot;
     #[link_name="bootstrap.ownership_projection::field_layout"]
     fn b_field_layout(root: Address, fields: *const usize, count: u64, host: Host) -> Part;
     #[link_name="bootstrap.ownership_projection::components"]
     fn b_components(root:Address,selected:Address,offset:u32,output:*mut c_void,host:Host);
     #[link_name="bootstrap.ownership_projection::path_components"]
     fn b_path_components(root:Address,fields:*const usize,count:u64,output:*mut c_void,host:Host);
     #[link_name="bootstrap.ownership_projection::static_function"]
     fn b_static_function(source:SyntaxSource)->Bytes;
     #[link_name="bootstrap.ownership_projection::visit_path"]
     pub(super) fn visit_path(fields:*const usize,count:u64,context:*mut c_void,
         select:unsafe extern "C" fn(*mut c_void,u64)->bool);
    }
    fn address<T>(value:&T)->Address{ptr::from_ref(value).cast()}
    pub(in crate::check) fn source(expr:&Expr)->SyntaxSource{
     let node=expr.signature_node();
     SyntaxSource{nodes:node.storage.nodes.cast_const(),source:node.storage.source.cast_const(),
      stored:node.storage.text.cast_const(),expression:crate::syntax::wire::ExprRef{offset:node.offset}}
    }
    unsafe extern "C" fn root(env:Address,name:Bytes)->Address{
     match unsafe{&*env.cast::<BTreeMap<String,Binding>>()}.get(unsafe{name.text()}){
      Some(Binding::OwnedValue(value))=>address(&value.value.ty),_=>ptr::null(),
     }
    }
    unsafe extern "C" fn known_index(env:Address,name:Bytes)->KnownIndex{
     let known=match unsafe{&*env.cast::<BTreeMap<String,Binding>>()}.get(unsafe{name.text()}){
      Some(Binding::Value(value))if value.ty==Ty::scalar(Scalar::U32)=>value.constant.as_ref().and_then(|v|v.first().copied()).map(|v|v as u32),
      Some(Binding::Owned(value))if value.place.ty()==&Ty::scalar(Scalar::U32)=>value.proof.known_value(value.place.ty()).and_then(|v|v.first().copied()).map(|v|v as u32),
      _=>None,
     };
     known.map_or_else(KnownIndex::default,|value|KnownIndex{present:1,value})
    }
    unsafe extern "C" fn type_info(value:Address)->TypeInfo{
     let ty=unsafe{&*value.cast::<Ty>()};
     TypeInfo{array:ty.array.as_deref().map_or(ptr::null(),address),length:if ty.array.is_some(){ty.aggregate_len()as u64}else{0},
      fields:ty.fields.len()as u64,components:ty.components.len()as u64,cleanup:ty.cleanup.is_some()}
    }
    unsafe extern "C" fn owns(value:Address)->bool{
        unsafe{&*value.cast::<Ty>()}.owns_resources()
    }
    unsafe extern "C" fn field(value:Address,index:u64)->Field{
     let(name,offset,ty)=&unsafe{&*value.cast::<Ty>()}.fields[index as usize];
     Field{name:Bytes{data:name.as_ptr(),count:name.len()as u64},offset:*offset,ty:address(ty.as_ref())}
    }
    unsafe extern "C" fn element(value:Address,index:u64)->Part{
     let(offset,ty)=unsafe{&*value.cast::<Ty>()}.aggregate_part(index as usize);
     Part{offset,ty:address(ty)}
    }
    unsafe extern "C" fn selected_field(value:Address,name:Bytes)->Address{
     unsafe{&*value.cast::<Ty>()}.field(unsafe{name.text()}).map_or(ptr::null(),|(_,ty)|address(ty))
    }
    unsafe extern "C" fn word(value:Address,index:u64)->u32{unsafe{&*value.cast::<Ty>()}.components[index as usize].1}
    unsafe extern "C" fn push(output:*mut c_void,value:u64){unsafe{&mut *output.cast::<Vec<usize>>()}.push(value as usize);}
    const HOST:Host=Host{root,index:known_index,ty:type_info,owns,field,element,selected_field,word,push};
    pub(super) fn owned<'a>(builder:&'a Builder<'_>,expr:&Expr)->Option<(OwnedProjection,&'a Ty)>{
     let mut path=Vec::new();
     let result=unsafe{b_owned(source(expr),address(&builder.env),ptr::from_mut(&mut path).cast(),HOST)};
     // Every returned Ty is a borrow from this unchanged env and its actual fields.
     let ty=unsafe{result.ty.cast::<Ty>().as_ref()}?;
     let root=expr.source_view().text(result.root).to_owned();
     Some((OwnedProjection{root,path,offset:result.offset},ty))
    }
    #[repr(C)]
    struct OwnedType { ty: Address, requires_extraction: bool }

    pub(super) fn ty<'a>(builder:&'a Builder<'_>,expr:&Expr)->Option<&'a Ty>{
        let selection=unsafe{b_type(source(expr),address(&builder.env),false,HOST)};
        unsafe{selection.ty.cast::<Ty>().as_ref()}
    }

    pub(in crate::check) fn requires_extraction(builder:&Builder<'_>,expr:&Expr)->bool{
        unsafe{b_type(source(expr),address(&builder.env),true,HOST)}.requires_extraction
    }

    pub(super) fn static_function(expr:&Expr)->Option<&str>{
        let name=unsafe{b_static_function(source(expr))};
        (!name.data.is_null()).then(||unsafe{name.text()})
    }

    #[repr(u32)]
    #[allow(dead_code)] // Produced by bootstrap.ownership_projection.
    enum InitialPlace { Ready, Root, Child, RootShape }

    struct LoopProjection<'a> {
        bindings: &'a BTreeMap<String, Binding>,
        root: Option<&'a Binding>,
        selected: Option<LoopTarget<'a>>,
    }

    unsafe extern "C" fn loop_root(context: Address, name: Bytes) -> Address {
        let probe = unsafe { &mut *context.cast_mut().cast::<LoopProjection<'_>>() };
        probe.root = probe.bindings.get(unsafe { name.text() });
        match probe.root {
            Some(Binding::OwnedValue(owner)) => {
                probe.selected = Some(LoopTarget::Aggregate(owner));
                address(&owner.value.ty)
            }
            _ => ptr::null(),
        }
    }

    unsafe extern "C" fn loop_index(context: Address, name: Bytes) -> KnownIndex {
        let probe = unsafe { &*context.cast::<LoopProjection<'_>>() };
        unsafe { known_index(address(probe.bindings), name) }
    }

    unsafe extern "C" fn loop_payload(context: *mut c_void, index: u64) {
        let probe = unsafe { &mut *context.cast::<LoopProjection<'_>>() };
        let owner = match probe.selected.take() {
            Some(LoopTarget::Aggregate(owner)) => Some(owner),
            Some(LoopTarget::Projected(Returned::OwnedValue(owner))) => Some(owner.as_ref()),
            _ => None,
        };
        // A known prefix may still select an ordinary field or precede a dynamic index.
        probe.selected = owner.and_then(|owner| owner.payloads.get(index as usize))
            .and_then(Option::as_deref).map(LoopTarget::Projected);
    }

    const LOOP_HOST: Host = Host { root: loop_root, index: loop_index, push: loop_payload, ..HOST };

    pub(in crate::check) fn initial_loop_write(builder: &Builder<'_>, expr: &Expr, shape: bool) -> InitialWrite {
        let mut probe = LoopProjection { bindings: &builder.env, root: None, selected: None };
        let selection = unsafe { b_loop_projection(source(expr), ptr::from_mut(&mut probe).cast(), shape, LOOP_HOST) };
        match selection {
            InitialPlace::Ready => InitialWrite::Ready,
            InitialPlace::Child => owned_values::initial_write(builder, probe.selected.unwrap(), shape),
            InitialPlace::Root | InitialPlace::RootShape => {
                let root = match probe.root {
                    Some(Binding::OwnedValue(owner)) => LoopTarget::Aggregate(owner),
                    Some(Binding::ApplicationData(data)) => LoopTarget::Dataset(data),
                    _ => return InitialWrite::Ready,
                };
                if matches!(selection, InitialPlace::Root) {
                    owned_values::initial_write(builder, root, shape)
                } else if owned_values::initial_root_incomplete(root) {
                    InitialWrite::IncompleteShape
                } else {
                    InitialWrite::Ready
                }
            }
        }
    }

    pub(in crate::check) fn place_root(expr: &Expr) -> PlaceRoot<'_> {
        let root = unsafe { b_place_root(source(expr)) };
        match root.kind {
            PlaceRootKind::Other => PlaceRoot::Other,
            // The name borrows the sealed syntax held by expr.
            PlaceRootKind::Named => PlaceRoot::Name(unsafe { root.name.text() }),
            PlaceRootKind::Address => PlaceRoot::Address,
            PlaceRootKind::Temporary => PlaceRoot::Temporary,
        }
    }

    pub(in crate::check) fn root_name(expr: &Expr) -> Option<&str> { place_root(expr).name() }
    pub(in crate::check) fn field_layout<'a>(root: &'a Ty, fields: &[usize]) -> (u32, &'a Ty) {
        let selected = unsafe { b_field_layout(address(root), fields.as_ptr(), fields.len() as u64, HOST) };
        // The checked field path selects a Ty borrowed from the original layout.
        (selected.offset, unsafe { &*selected.ty.cast::<Ty>() })
    }
    pub(in crate::check) fn components(root:&Ty,selected:&Ty,offset:u32)->Vec<usize>{
     let mut output=Vec::new();unsafe{b_components(address(root),address(selected),offset,ptr::from_mut(&mut output).cast(),HOST)};output
    }
    pub(in crate::check) fn path_components(root:&Ty,fields:&[usize])->Vec<usize>{
        let mut result=Vec::new();
        unsafe{b_path_components(address(root),fields.as_ptr(),fields.len()as u64,ptr::from_mut(&mut result).cast(),HOST);}
        result
    }
}
pub(super) use projection::{Bytes as ProjectionBytes, SyntaxSource as ProjectionSource, source as projection_source};
pub(super) use projection::{requires_extraction, PlaceRoot, components as field_components, field_layout, initial_loop_write, path_components, place_root, root_name};

#[derive(Clone)]
pub(super) struct OwnedProjection {
    pub root: String,
    pub path: Vec<usize>,
    pub offset: u32,
}
fn metadata_mut<'a>(owner: &'a mut OwnedValue, path: &[usize]) -> &'a mut Returned {
    let item = owner.payloads[path[0]].as_deref_mut().unwrap();
    if path.len() == 1 {
        item
    } else {
        let Returned::OwnedValue(child) = item else {
            unreachable!()
        };
        metadata_mut(child, &path[1..])
    }
}
pub(super) fn owned_field_place(ty: &Ty, place: &Place, field: &Ty, offset: u32) -> Place {
    place.clone().project(field.clone(), &projection::components(ty, field, offset))
}

impl Builder<'_> {
    pub(super) fn record_component(&self, value:&Value,index:usize)->Value {
        let(offset,ty)=value.ty.aggregate_part(index);
        let components=projection::components(&value.ty,ty,offset);
        self.component_value(value,ty,&components)
    }
    pub(super) fn component_value(&self,value:&Value,ty:&Ty,components:&[usize])->Value {
        value.project_components(ty.clone(),components,None).0
    }
    pub(super) fn unpack_record(&self, owner: &OwnedValue, index: usize) -> Returned {
        let (offset, ty) = owner.value.ty.aggregate_part(index);
        let components = projection::components(&owner.value.ty, ty, offset);
        let value = self.component_value(&owner.value, ty, &components);
        let place = owner.place.as_ref().map(|place| move || place.clone().project(ty.clone(), &components));
        owned_values::storage::unpack(self, value, || unsafe { owner.payloads[index].as_deref().unwrap_unchecked() }, place)
    }
    pub(super) fn owned_projection(&self, expr: &Expr) -> Option<OwnedProjection> {
        projection::owned(self,expr).map(|(value,_)|value)
    }
    fn projection_place(&self, p: &OwnedProjection, ty:&Ty) -> Option<Place> {
        let Binding::OwnedValue(owner) = self.env.get(&p.root)? else { return None; };
        let place=owner.place()?;
        let components=projection::components(&owner.value.ty,ty,p.offset);
        Some(place.project(ty.clone(),&components))
    }
    pub(super) async fn projected_owned(&mut self, p: &OwnedProjection, span: Span) -> Result<Returned> {
        let mut item = self.project_payload(p,span)?;
        self.resolve_owned_model(&mut item,None);
        match item {
            Returned::Value(value) => {
                if let Some(place) = self.projection_place(p,&value.ty) {
                    unsafe { self.world.call(self.read_place(&place, span, None)).await }.map(Returned::value)
                } else {
                    Ok(Returned::Value(value))
                }
            }
            Returned::Dataset(data) => {
                let mut data=data;data.residency=self.resolve_owned_residency(&data.residency,None);self.application_available(&data,span)?;self.prepare_owned_data(&data);
                Ok(Returned::Dataset(unsafe { self.world.call(self.refresh_application_data(data,span)).await }?))
            }
            other => Ok(other),
        }
    }
    pub(super) async fn application_named_reference(
        &mut self, name: &str, span: Span,
    ) -> Result<Option<application::DataReference>> {
        if let Some(Binding::DataReference(data)) = self.env.get(name).cloned() {
            self.application_available(&data.data, span)?;
            return Ok(Some(data));
        }
        unsafe { self.world.call(self.application_value(name, span)).await }.map(|data| data.map(application::DataReference::direct))
    }
    pub(super) async fn application_reference(
        &mut self,
        expr: &Expr,
    ) -> Result<Option<application::DataReference>> {
        if let ExprKind::Name(name) = expr.kind() {
            return unsafe { self.world.call(self.application_named_reference(name, expr.span())).await };
        }
        if let ExprKind::Member(base,field)=expr.kind() {
            if let Some(mut data)=unsafe { self.world.call(self.application_reference(&base)).await }? {
                let(_,ty)=data.element_layout();
                let Some(index)=ty.fields.iter().position(|(name,..)|name==field)else{
                    return if field=="length"{Ok(None)}else{self.fail(expr.span(),"B141","dataset字段不存在")};
                };
                data.projection.push(index);return Ok(Some(data));
            }
        }
        let Some(p) = projection::owned(self,expr)
            .filter(|(_,ty)|ty.dataset.is_some()).map(|(value,_)|value)
        else {
            if !self.owned_element_type(expr).is_some_and(|ty|ty.dataset.is_some())
                && !unsafe { self.world.call(self.read_expression_type(expr)).await }?.is_some_and(|ty|ty.dataset.is_some()) {
                return Ok(None);
            }
            let Some(place) = unsafe { self.world.call(self.place(expr)).await }? else {
                return Ok(None);
            };
            return unsafe { self.world.call(self.application_place_reference(place,expr.span())).await }.map(Some);
        };
        let Returned::Dataset(data) = unsafe { self.world.call(self.projected_owned(&p, expr.span())).await }? else {
            unreachable!()
        };
        self.application_available(&data, expr.span())?;
        let Binding::OwnedValue(root) = self.env.get_mut(&p.root).unwrap() else {
            unreachable!()
        };
        let Returned::Dataset(meta) = metadata_mut(root, &p.path) else {
            unreachable!()
        };
        meta.root.proof = data.root.proof.clone();
        meta.length.proof = data.length.proof.clone();
        Ok(Some(application::DataReference::direct(data)))
    }
    #[inline(never)]
    pub(super) async fn member_returned(
        &mut self, expr: &Expr, base: &Expr, name: &str, projected_owner: Option<&mut Option<String>>,
    ) -> Result<Option<Returned>> {
        let mut cursor=super::flow::LocalCursor {phase:0};
        let mut facts=MemberFacts {name:MemberName::of(name),owns:0,present:0,variants:0,temporary:0,place:0,resource:0,binding:0,continuing:0,kind:0,found:0,field_owns:0,item_kind:0,empty:0,array:0,view:0};
        let mut place=None;let mut projection=None;let mut reference=None;let mut parent=None;let mut item=None;let mut field=0usize;let mut borrowed_owner=None;let mut dataset=None;let mut ordinary=None;let mut count=None;
        loop {let step=unsafe {member_step(cursor,facts)};cursor=step.cursor;match step.need {
            MemberNeed::Type=>facts.owns=u32::from(self.owned_element_type(expr).is_some_and(|ty|ty.owns_resources())),
            MemberNeed::Place=>{place=unsafe{self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
            MemberNeed::Take=>return unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}.map(Some),
            MemberNeed::Projection=>{projection=self.owned_projection(expr);facts.present=u32::from(projection.is_some());},
            MemberNeed::Projected=>return unsafe{self.world.call(self.projected_owned(projection.as_ref().unwrap(),expr.span())).await}.map(Some),
            MemberNeed::Reference=>{reference=unsafe{self.world.call(self.application_reference(base)).await}?;facts.present=u32::from(reference.is_some());},
            MemberNeed::ReferenceLength=>return Ok(Some(Returned::value(reference.take().unwrap().data.length))),
            MemberNeed::BadField=>return self.fail(expr.span(),"B141","dataset只公开只读length"),
            MemberNeed::Variants=>facts.variants=u32::from(self.owned_element_type(base).is_some_and(|ty|ty.has_variants())),
            MemberNeed::BadVariant=>return self.fail(expr.span(),"B269","变体载荷通过match使用"),
            MemberNeed::Temporary=>facts.temporary=u32::from(self.temporary_projection(base)),
            MemberNeed::IsPlace=>facts.place=u32::from(self.is_place(expr)),
            MemberNeed::Resource=>{dataset=self.dataset_reference(base)?;facts.resource=u32::from(dataset.is_some());},
            MemberNeed::Binding=>facts.binding=match base.kind(){ExprKind::Name(n)=>match self.env.get(n){Some(Binding::Texture(_))=>1,Some(Binding::Tile(_))=>2,_=>0},_=>0},
            MemberNeed::TextureShape=>{let ExprKind::Name(n)=base.kind()else{unsafe{std::hint::unreachable_unchecked()}};let Some(Binding::Texture(reference))=self.env.get(n)else{unsafe{std::hint::unreachable_unchecked()}};count=reference.shape(self.program);facts.present=u32::from(count.is_some());},
            MemberNeed::TextureLength=>return Ok(Some(Returned::value(self.constant(Scalar::U32,Bits::from(count.unwrap()))))),
            MemberNeed::BadTexture=>return self.fail(expr.span(),"B239","纹理资源数组只公开只读 length"),
            MemberNeed::TileLength=>{let ExprKind::Name(n)=base.kind()else{unsafe{std::hint::unreachable_unchecked()}};let Some(Binding::Tile(view))=self.env.get(n)else{unsafe{std::hint::unreachable_unchecked()}};let length=view.length.clone();return Ok(Some(Returned::value(self.tile_length(length))));},
            MemberNeed::TileLane=>return Ok(Some(Returned::value(self.tile_lane()))),
            MemberNeed::BadTile=>return self.fail(expr.span(),"B141","tile 只公开只读 length 与 lane"),
            MemberNeed::DatasetLength=>return Ok(Some(Returned::value(self.data_length(dataset.as_ref().unwrap())))),
            MemberNeed::BasePlace=>facts.present=u32::from(self.is_place(base)),
            MemberNeed::OrdinaryPlace=>{place=unsafe{self.world.call(self.place(base)).await}?;facts.present=u32::from(place.is_some());},
            MemberNeed::PlaceKind=>{let ty=place.as_ref().unwrap().ty();facts.array=u32::from(ty.array.is_some());facts.view=u32::from(ty.view.is_some());},
            MemberNeed::ArrayLength=>{let length=place.as_ref().unwrap().ty().values[0];return Ok(Some(Returned::value(self.constant(Scalar::U32,Bits::from(length)))));},
            MemberNeed::ReadView=>{let view=unsafe{self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}?;return Ok(Some(Returned::value(Self::view_length(&view))));},
            MemberNeed::BadView=>return self.fail(expr.span(),"B185","view 只公开只读 length，不公开设备地址分量"),
            MemberNeed::ReadField=>{let p=place.take().unwrap();let(sub,components)=member_type(p.ty(),name,self.scope.source(),expr.span())?;return unsafe{self.world.call(self.read_place(&p.project(sub,&components),expr.span(),None)).await}.map(|value|Some(Returned::value(value)));},
            MemberNeed::OrdinaryValue=>{ordinary=unsafe{self.world.call(self.expr(base)).await}?;facts.present=u32::from(ordinary.is_some());},
            MemberNeed::OrdinaryMemberValue=>return self.member_value(ordinary.take().unwrap(),name,expr.span()).map(|value|Some(Returned::value(value))),
            MemberNeed::Evaluate => {
                let world = self.world;
                parent = if facts.temporary != 0 && let ExprKind::Member(root, field) = base.kind() {
                    let mut value = unsafe { world.call(self.at_source(base.span(), SourceSyntax::Expression, async |builder| {
                        builder.view_uses.before(base.span());
                        unsafe { world.call(builder.member_returned(base, &root, field, Some(&mut borrowed_owner))).await }
                    })).await }?;
                    if let Some(value) = value.as_mut().and_then(Returned::view_value_mut) {
                        self.bound_value(value);
                    }
                    value
                } else {
                    unsafe { world.call(self.evaluate_returned(base, None)).await }?
                };
                facts.continuing = u32::from(self.flow.continues());
                facts.kind = parent.as_ref().map_or(0, Returned::kind);
            },
            MemberNeed::Find=>{let Returned::OwnedValue(owner)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};field=unsafe{member_field(MemberName::of(name),owner.value.ty.fields.len(),&owner.value.ty,member_field_name)};facts.found=u32::from(field<owner.value.ty.fields.len());},
            MemberNeed::MissingField=>return self.fail(expr.span(),"B141","拥有值字段不存在"),
            MemberNeed::Unpack=>{let Returned::OwnedValue(owner)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};item=Some(self.unpack_record(owner,field));},
            MemberNeed::FieldType => {
                let Some(Returned::OwnedValue(owner)) = parent.take() else { unsafe { std::hint::unreachable_unchecked() } };
                facts.field_owns = u32::from(owner.value.ty.aggregate_part(field).1.owns_resources());
                if facts.field_owns != 0 && (borrowed_owner.is_some() || owner.value.ty.cleanup.is_some()) {
                    let Some(projected_owner) = projected_owner else {
                        return self.fail(expr.span(), "B224", "拥有包装的资源载荷须用into_inner移出，不能部分移动其字段");
                    };
                    *projected_owner = borrowed_owner.or_else(|| Some(self.hold_binding(Binding::OwnedValue(owner))));
                    return Ok(item);
                }
                parent = Some(Returned::OwnedValue(owner));
            },
            MemberNeed::ItemKind=>{let Returned::OwnedValue(owner)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};facts.item_kind=owner.payloads[field].as_deref().unwrap().kind();},
            MemberNeed::MoveData=>{let Returned::OwnedValue(owner)=parent.as_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let Returned::Dataset(data)=owner.payloads[field].as_deref_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};data.ownership=Ownership::Moved;},
            MemberNeed::MoveOwner=>{let Returned::OwnedValue(owner)=parent.as_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let Returned::OwnedValue(value)=owner.payloads[field].as_deref_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};value.mark_moved();},
            MemberNeed::Retained => {
                facts.empty = u32::from(item.as_ref().unwrap().view_value()
                    .is_none_or(|value| value.proof.typed_view_borrow(&value.ty).empty()));
            }
            MemberNeed::DropOwner | MemberNeed::DropData => {
                if let Some(owner) = borrowed_owner.take() {
                    unsafe { self.world.call(self.finish_scoped_argument(&owner, expr.span())).await }?;
                } else {
                    unsafe { self.world.call(self.drop_returned(parent.take().unwrap(), &view::Borrow::default(), expr.span())).await }?;
                }
            }
            MemberNeed::HoldOwner => {
                if borrowed_owner.is_none() {
                    let Returned::OwnedValue(owner) = parent.take().unwrap() else { unsafe { std::hint::unreachable_unchecked() } };
                    self.hold_binding(Binding::OwnedValue(owner));
                }
            }
            MemberNeed::Length=>{let Returned::Dataset(data)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};item=Some(Returned::value(data.length.clone()));},
            MemberNeed::Value=>{let Returned::Value(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};return self.member_value(*value,name,expr.span()).map(|value|Some(Returned::value(value)));},
            MemberNeed::Missing=>return self.fail(expr.span(),"B228","字段访问需要值"),
            MemberNeed::Return=>return Ok(item),
            MemberNeed::Complete=>return Ok(None),
        }}
    }

}

impl Binding {
    pub(super) fn proof_storage(&mut self) -> Option<(&mut bounds::Proof, &mut bool, Place)> {
        self.proof_storage_ref().map(|(proof, uniform, place)| (proof, uniform, place.clone()))
    }

    pub(super) fn proof_storage_ref(&mut self) -> Option<(&mut bounds::Proof, &mut bool, &Place)> {
        match self {
            Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => {
                Some((&mut owner.proof, &mut owner.uniform, &owner.place))
            }
            Binding::OwnedValue(owner) => {
                Some((&mut owner.value.proof, &mut owner.value.uniform, owner.place.as_ref()?))
            }
            _ => None,
        }
    }
    pub(super) fn stored_place(&self) -> Option<Place> {
        match self {
            Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => Some(owner.place.clone()),
            Binding::OwnedValue(owner) => owner.place(),
            _ => None,
        }
    }
}

impl Builder<'_> {
    fn owned_expression_type(&self, expr: &Expr) -> Option<&Ty> {
        projection::ty(self,expr)
    }
    pub(super) async fn read_expression_type(&self,expr:&Expr)->Result<Option<Ty>> {
        Ok(match expr.kind() {
            ExprKind::Name(name)=>match self.env.get(name) {
                Some(Binding::OwnedValue(value))=>Some(value.value.ty.clone()),
                Some(Binding::Owned(owner))if matches!(owner.place.storage(),Place::ApplicationElement{..})=>Some(owner.place.ty().clone()),
                Some(Binding::ApplicationData(data))=>Some(Ty::owned_dataset(data.ty.syntax(),data.count)),
                Some(Binding::DataReference(data))=>Some(Ty::owned_dataset(data.element_layout().1.syntax(),data.count)),
                _=>None,
            },
            ExprKind::Member(base,field)=>{
                let Some(ty)=unsafe { self.world.call(self.read_expression_type(&base)).await }? else{return Ok(None);};
                if let Some(reference)=&ty.dataset {
                    let element=unsafe { self.world.call(self.expected_storage(reference,expr.span())).await }?;
                    element.field(field).map(|(_,field)|Ty::owned_dataset(field.syntax(),ty.values.first().copied()))
                }else{ty.field(field).map(|(_,ty)|ty.clone())}
            },
            ExprKind::Index(base,_)=>{
                let Some(ty)=unsafe { self.world.call(self.read_expression_type(&base)).await }? else{return Ok(None);};
                if let Some(reference)=ty.dataset {Some(unsafe { self.world.call(self.expected_storage(&reference,expr.span())).await }?)}
                else{ty.array.map(|element|*element)}
            },
            _=>None,
        })
    }
    pub(super) fn owned_element_type(&self, expr: &Expr) -> Option<&Ty> {
        self.owned_expression_type(expr)
    }
    #[inline(never)]
    pub(super) async fn owned_array_index(&mut self,expr:&Expr,base:&Expr,index:&Expr)->Result<Option<Returned>> {
        let mut cursor=super::flow::LocalCursor {phase:0};let mut facts=OwnedIndexFacts::default();
        let mut parent=None;let mut place=None;let mut held=None;let mut data=None;let mut offset=None;let mut item=None;
        loop {let step=unsafe{owned_index_step(cursor,facts)};cursor=step.cursor;match step.need {
            OwnedIndexNeed::ExistingType=>facts.defined=u32::from(self.owned_expression_type(base).is_some()),
            OwnedIndexNeed::Place=>{place=unsafe{self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
            OwnedIndexNeed::TakePlace=>return unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}.map(Some),
            OwnedIndexNeed::Evaluate=>{parent=unsafe{self.world.call(self.evaluate_returned(base,None)).await}?;facts.continuing=u32::from(self.flow.continues());},
            OwnedIndexNeed::Inspect=>{facts.kind=parent.as_ref().map_or(0,Returned::kind);facts.array=u32::from(matches!(parent.as_ref(),Some(Returned::OwnedValue(value))if value.value.ty.array.is_some()));facts.indexed=u32::from(matches!(parent.as_ref(),Some(Returned::Value(value))if value.ty.indexed_count().is_some()));},
            OwnedIndexNeed::BadArray=>return self.fail(expr.span(),"B224","拥有数组元素需要实际拥有数组值"),
            OwnedIndexNeed::HoldData=>{let Returned::Dataset(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};held=Some(self.hold_binding(Binding::ApplicationData(value.clone())));data=Some(application::DataReference::direct(value));},
            OwnedIndexNeed::DataIndex=>{place=unsafe{self.world.call(self.application_index(data.take().unwrap(),index)).await}?;facts.present=u32::from(place.is_some());},
            OwnedIndexNeed::DataType=>facts.owns=u32::from(place.as_ref().unwrap().ty().owns_resources()),
            OwnedIndexNeed::TakeData=>item=Some(unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}?),
            OwnedIndexNeed::ReadData=>item=Some(Returned::value(unsafe{self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}?)),
            OwnedIndexNeed::Storage=>{let value=self.returned_storage(item.as_ref().unwrap());facts.empty=u32::from(value.proof.typed_view_borrow(&value.ty).empty());},
            OwnedIndexNeed::Release=>unsafe{self.world.call(self.finish_scoped_argument(held.as_ref().unwrap(),expr.span())).await}?,
            OwnedIndexNeed::Return=>return Ok(item),
            OwnedIndexNeed::HoldOwner=>{let Returned::OwnedValue(owner)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let owner=self.owned_value_binding(owner,true);place=Some(owner.place().unwrap());held=Some(self.hold_binding(Binding::OwnedValue(owner)));},
            OwnedIndexNeed::Index=>{offset=unsafe{self.world.call(self.expr(index)).await}?;facts.present=u32::from(offset.is_some());},
            OwnedIndexNeed::ArrayPlace=>place=Some(self.array_index(place.take().unwrap(),offset.take().unwrap(),index.span())?),
            OwnedIndexNeed::TakeElement=>item=Some(unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}?),
            OwnedIndexNeed::ArrayValue=>{let Returned::Value(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.array_value_index(*value,index)).await}.map(|value|value.map(Returned::value));},
            OwnedIndexNeed::ViewPlace=>{let Returned::Value(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};place=unsafe{self.world.call(self.view_value_place(*value,index)).await}?;facts.present=u32::from(place.is_some());},
            OwnedIndexNeed::ReadView=>return unsafe{self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}.map(|value|Some(Returned::value(value))),
            OwnedIndexNeed::Complete=>return Ok(None),
        }}
    }

}

impl Builder<'_> {
    pub(super) async fn application_place_reference(
        &mut self,
        place: Place,
        span: Span,
    ) -> Result<application::DataReference> {
        let (mut data,sources)=if let Place::ApplicationElement{access,..}=place.storage() {
            let Returned::Dataset(mut data)=unsafe { self.world.call(self.application_owned_argument(&place,true,span)).await }?else{unreachable!()};
            data.access=*access;
            (data,Vec::new())
        }else{
            let candidates=self.owned_place_candidates(&place);
            let model=self.join_owned_place_candidates(&place, &candidates);self.prepare_owned_read(&model);unsafe { self.world.call(self.require_initialized(&place,span)).await }?;
            let Returned::Dataset(mut data)=model else{unreachable!()};
            let sources:Vec<_>=candidates.iter().map(|(_,_,model)|{let Returned::Dataset(data)=model else{unreachable!()};data.root.identity()}).collect();
            data.root.proof.set_view_borrow(0,self.data_borrow(&sources));
            (data,sources)
        };
        self.application_available(&data,span)?;
        data=unsafe { self.world.call(self.refresh_application_data(data,span)).await }?;data.ownership=Ownership::Borrowed;data.place=Some(place);
        Ok(application::DataReference { data, sources, projection:Vec::new() })
    }
}

impl Builder<'_> {
    pub(super) fn temporary_projection(&self, expr: &Expr) -> bool {
        matches!(projection::place_root(expr), PlaceRoot::Temporary)
    }
}

#[repr(C)]#[derive(Clone,Copy)]struct MemberFacts {name:MemberName,owns:u32,present:u32,variants:u32,temporary:u32,place:u32,resource:u32,binding:u32,continuing:u32,kind:u32,found:u32,field_owns:u32,item_kind:u32,empty:u32,array:u32,view:u32}
#[repr(u32)]enum MemberNeed {Type,Place,Take,Projection,Projected,Reference,ReferenceLength,BadField,Variants,BadVariant,Temporary,IsPlace,Resource,Binding,TextureShape,Evaluate,Find,MissingField,Unpack,FieldType,ItemKind,MoveData,MoveOwner,Retained,DropOwner,HoldOwner,Length,DropData,Value,Missing,Return,Complete,TextureLength,BadTexture,TileLength,TileLane,BadTile,DatasetLength,BasePlace,OrdinaryPlace,PlaceKind,ArrayLength,ReadView,BadView,ReadField,OrdinaryValue,OrdinaryMemberValue}
#[repr(C)]struct MemberStep {cursor:super::flow::LocalCursor,need:MemberNeed}
#[repr(C)]#[derive(Clone,Copy,Default)]struct OwnedIndexFacts {defined:u32,present:u32,continuing:u32,kind:u32,array:u32,indexed:u32,owns:u32,empty:u32}
#[repr(u32)]enum OwnedIndexNeed {ExistingType,Place,TakePlace,Evaluate,Inspect,BadArray,HoldData,DataIndex,DataType,TakeData,ReadData,Storage,Release,Return,HoldOwner,Index,ArrayPlace,TakeElement,ArrayValue,ViewPlace,ReadView,Complete}
#[repr(C)]struct OwnedIndexStep {cursor:super::flow::LocalCursor,need:OwnedIndexNeed}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::member_step"]fn member_step(cursor:super::flow::LocalCursor,facts:MemberFacts)->MemberStep;
 #[link_name="bootstrap.function_body::owned_index_step"]fn owned_index_step(cursor:super::flow::LocalCursor,facts:OwnedIndexFacts)->OwnedIndexStep;
}

struct PayloadPath<'a,'w> {
    builder: &'a mut Builder<'w>,
    item: Option<Result<Returned>>,
    span: Span,
}

unsafe extern "C" fn select_payload(context:*mut std::ffi::c_void,index:u64)->bool {
    let path=unsafe{&mut *context.cast::<PayloadPath<'_,'_>>()};
    let index=index as usize;
    let item=path.item.take().unwrap().unwrap();
    let result=match item {
        Returned::OwnedValue(mut owner)=>path.builder.require_user_owner(&mut owner,path.span)
            .map(|()|path.builder.unpack_record(&owner,index)),
        Returned::Value(value)=>Ok(Returned::value(path.builder.record_component(&value,index))),
        other=>{
            path.item=Some(Ok(other));
            return false;
        }
    };
    let continues=result.is_ok();
    path.item=Some(result);
    continues
}

#[derive(Clone,Copy)]
#[allow(dead_code)] // Produced by bootstrap.ownership_cleanup.
#[repr(u32)]
enum UserInput { Ready, Arity, Target }

#[allow(dead_code)] // Produced by bootstrap.ownership_cleanup.
#[repr(u32)]
enum UserPayload { Scalar, Resource, Extract, NeedOwner, NeedWrapper }

unsafe extern "C" {
    #[link_name="bootstrap.ownership_cleanup::user_input"]
    fn user_input(wrapping:bool,count:u64,cpu_application:bool)->UserInput;
    #[link_name="bootstrap.ownership_cleanup::user_payload"]
    fn user_payload(wrapping:bool,owner:bool,wrapper:bool,resource:bool)->UserPayload;
}

impl Builder<'_> {
    fn project_payload(&mut self,projection:&OwnedProjection,span:Span)->Result<Returned>{
        let Some(Binding::OwnedValue(root))=self.env.get(&projection.root).cloned() else{unreachable!()};
        let mut path=PayloadPath{builder:self,item:Some(Ok(Returned::OwnedValue(root))),span};
        unsafe{
            projection::visit_path(projection.path.as_ptr(),projection.path.len()as u64,
                std::ptr::from_mut(&mut path).cast(),select_payload);
        }
        path.item.unwrap()
    }

    pub(super) fn require_user_projection(&mut self,expr:&Expr)->Result<()> {
        if let Some(projection)=self.owned_projection(expr){
            self.project_payload(&projection,expr.span())?;
        }
        Ok(())
    }

    fn require_user_owner(&mut self,owner:&mut OwnedValue,span:Span)->Result<()> {
        if owner.value.ty.cleanup.is_some(){
            owner.ownership=self.resolve_ownership(&owner.ownership,None);
            if !owner.ownership.available(){
                return self.fail(span,"B227","用户拥有值已经移动或尚未初始化，不能访问其载荷");
            }
            self.prepare_owned_value(&owner);
        }
        Ok(())
    }

    pub(super) fn user_owned_function<'a>(source:&Source,function:&'a Expr)->Result<&'a str> {
        match projection::static_function(function){
            Some(name)=>Ok(name),
            None=>source.fail(function.span(),"B224","释放函数使用静态函数名称，其类型从载荷推导"),
        }
    }

    pub(super) async fn user_owned_type(world:&World,scope:&LexicalScope,payload:&Ty,function:&str,span:Span)->Result<Ty>{
        let mut syntax=TypeName::named("owned");
        syntax.arguments=vec![GenericArgument::Type(payload.syntax()),GenericArgument::Type(TypeName::named(function))];
        unsafe{world.call(world.ty(&syntax,scope.source(),span,scope.module(),scope.imports())).await}
    }

    #[inline(never)]
    pub(super) async fn make_user_owned(&mut self,args:&Expressions,span:Span)->Result<Option<Returned>> {
        let cpu_application=self.application.is_some() && self.program.target==Target::Cpu;
        match unsafe{user_input(true,args.len()as u64,cpu_application)}{
            UserInput::Ready=>{},
            UserInput::Arity=>return self.fail(span,"B157","own(value,F)需要实际载荷和静态释放函数"),
            UserInput::Target=>return self.fail(span,"B224","用户拥有值由普通CPU应用组织"),
        }
        let function_reference=args.at(1);
        let function=Self::user_owned_function(self.scope.source(),&function_reference)?;
        let Some(payload)=unsafe{self.world.call(self.evaluate_returned(&args.at(0),None)).await}? else{return Ok(None)};
        let value=self.returned_storage(&payload);
        let ty=unsafe{self.world.call(Self::user_owned_type(self.world,&self.scope,&value.ty,function,span)).await}?;
        let value=self.pack_record(ty,vec![value],span)?;
        let action=unsafe{user_payload(true,false,false,value.ty.arguments[0].owns_resources())};
        let payloads=vec![matches!(action,UserPayload::Resource).then(||Box::new(payload))];
        Ok(Some(Returned::OwnedValue(Box::new(OwnedValuePayload{value,payloads,ownership:Ownership::Owned,place:None,declaration:0}))))
    }

    #[inline(never)]
    pub(super) async fn into_user_inner(&mut self,args:&Expressions,span:Span)->Result<Option<Returned>> {
        if matches!(unsafe{user_input(false,args.len()as u64,false)},UserInput::Arity){
            return self.fail(span,"B157","into_inner需要一个实际拥有包装");
        }
        let Some(value)=unsafe{self.world.call(self.evaluate_returned(&args.at(0),None)).await}? else{return Ok(None)};
        let owner=match &value{
            Returned::OwnedValue(owner)=>Some(owner),
            _=>None,
        };
        let wrapped=owner.is_some_and(|owner|owner.value.ty.cleanup.is_some());
        match unsafe{user_payload(false,owner.is_some(),wrapped,false)}{
            UserPayload::NeedOwner=>self.fail(span,"B224","into_inner需要实际用户拥有包装"),
            UserPayload::NeedWrapper=>self.fail(span,"B224","into_inner只解除用户拥有包装"),
            UserPayload::Extract=>Ok(Some(self.unpack_record(owner.unwrap(),0))),
            _=>unreachable!(),
        }
    }
}
