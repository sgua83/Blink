//! CPU借用值的实际后续使用；只从原AST导出，生命周期关系仍由Proof持有。
use super::*;
use crate::syntax::{wire, SourceView};
use std::{ffi::c_void, ptr, ptr::NonNull};

#[derive(Clone, Copy)]
#[repr(C)]
struct Bytes {
    data: *const u8,
    length: u64,
}

impl Bytes {
    fn from_str(value: &str) -> Self {
        Self { data: value.as_ptr(), length: value.len() as u64 }
    }

    unsafe fn text<'a>(&self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data, self.length as usize)) }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct PathStep {
    field: Bytes,
    kind: u32,
    known: u32,
    index: u32,
}

type Path<'a> = &'a [PathStep];

#[repr(C)]
#[derive(Clone, Copy)]
struct PathView {
    steps: *const PathStep,
    count: u64,
}

impl PathView {
    fn of(path: Path<'_>) -> Self {
        Self { steps: path.as_ptr(), count: path.len() as u64 }
    }

    unsafe fn path<'a>(self) -> Path<'a> {
        if self.count == 0 {
            return &[];
        }
        unsafe { std::slice::from_raw_parts(self.steps, self.count as usize) }
    }
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum Selection {
    Before,
    After,
    Invocation,
    Return,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct UseCursor {
    live: *const c_void,
    next: u64,
}

#[repr(C)]
struct UseRow {
    path: PathView,
    excluded: *const c_void,
    next: u64,
    present: u32,
}

#[repr(C)]
struct ProjectionType {
    element: *const Ty,
    width: u64,
    fields: u64,
    view: u32,
    elements: u64,
}

#[repr(C)]
struct ProjectionField {
    name: Bytes,
    type_owner: *const Ty,
    first: u64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ComponentProjection {
    shape: unsafe extern "C" fn(*const Ty) -> ProjectionType,
    field: unsafe extern "C" fn(*const Ty, u64) -> ProjectionField,
}

const COMPONENT_PROJECTION: ComponentProjection = ComponentProjection {
    shape: projection_type,
    field: projection_field,
};

#[repr(C)]
struct Host {
    resolve: unsafe extern "C" fn(*const c_void, Bytes) -> wire::Optional<wire::SignatureNode>,
    literal: unsafe extern "C" fn(*const c_void, wire::ExprRef) -> wire::Optional<u32>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.view_liveness::run"]
    fn produce(function: wire::SignatureNode, host: Host, context: *const c_void) -> *mut c_void;

    #[link_name = "bootstrap.view_liveness_store::release_state"]
    fn release_state(state: *mut c_void);

    #[link_name = "bootstrap.view_liveness_store::select_point"]
    fn select_point(state: *mut c_void, span: wire::Span, selection: Selection);

    #[link_name = "bootstrap.view_liveness_store::seek_use"]
    fn seek_use(state: *const c_void, name: Bytes) -> UseCursor;

    #[link_name = "bootstrap.view_liveness_store::read_use"]
    fn read_use(cursor: UseCursor, name: Bytes) -> UseRow;

    #[link_name = "bootstrap.view_liveness_store::selected_view_component"]
    fn selected_view_component(ty: *const Ty, path: PathView, excluded: *const c_void,
        prefix: *const c_void, component: u64, host: ComponentProjection) -> bool;
}

struct Context<'a> {
    world: &'a World,
    instance: &'a crate::generics::Instance,
    source: SourceView<'a>,
}

struct Analysis {
    data: NonNull<c_void>,
    _source: crate::syntax::Function,
}

// B's completed tables are immutable. Only the exclusive cursor selection
// changes, and the retained syntax owner keeps the source bytes alive.
unsafe impl Send for Analysis {}
unsafe impl Sync for Analysis {}

impl Drop for Analysis {
    fn drop(&mut self) {
        unsafe { release_state(self.data.as_ptr()) }
    }
}

#[derive(Clone, Copy)]
struct Excluded<'a> {
    tree: *const c_void,
    prefix: Option<&'a Prefix<'a>>,
}

#[repr(C)]
struct Prefix<'a> {
    prior: Option<&'a Prefix<'a>>,
    length: u64,
    step: PathStep,
}

impl<'a> Excluded<'a> {
    fn empty() -> Self {
        Self { tree: ptr::null(), prefix: None }
    }

    fn prefix(self, step: PathStep) -> Prefix<'a> {
        Prefix { prior: self.prefix, length: self.prefix.map_or(1, |value| value.length + 1), step }
    }

    fn below<'b>(self, prefix: &'b Prefix<'b>) -> Excluded<'b>
    where
        'a: 'b,
    {
        Excluded { tree: self.tree, prefix: Some(prefix) }
    }

    fn includes(self, ty: &Ty, path: Path<'_>, component: usize) -> bool {
        let path = PathView::of(path);
        let prefix = self.prefix.map_or(ptr::null(), ptr::from_ref).cast();
        unsafe {
            selected_view_component(
                ptr::from_ref(ty), path, self.tree, prefix, component as u64, COMPONENT_PROJECTION,
            )
        }
    }
}

pub(super) enum Transfer<'a> {
    Owned { value:&'a owned_values::OwnedValue, place:Option<&'a Place> },
    BorrowedData(&'a application::DataReference),
    OwnedData(&'a application::Data),
}
#[derive(Default)]
pub(super) struct State {
    native: Option<Analysis>,
}

impl State {
    pub(super) fn new(world: &World, instance: &crate::generics::Instance) -> Self {
        let function = &instance.definition.function;
        let context = Context { world, instance, source: function.source_view() };
        let data = unsafe {
            produce(function.signature_node(), Host { resolve, literal }, ptr::from_ref(&context).cast())
        };
        Self { native: Some(Analysis {
            data: unsafe { NonNull::new_unchecked(data) },
            _source: function.clone(),
        }) }
    }

    fn uses<'a>(&'a self, name: &'a str) -> impl Iterator<Item = (Path<'a>, Excluded<'a>)> {
        let name = Bytes::from_str(name);
        let mut cursor = self.native.as_ref().map(|owner| unsafe { seek_use(owner.data.as_ptr(), name) });
        std::iter::from_fn(move || {
            let cursor = cursor.as_mut()?;
            let row = unsafe { read_use(*cursor, name) };
            cursor.next = row.next;
            (row.present != 0).then(|| (unsafe { row.path.path() }, Excluded { tree: row.excluded, prefix: None }))
        })
    }

    pub(super) fn used(&self, name: &str) -> bool {
        name.starts_with('\0') || self.uses(name).next().is_some()
    }

    fn select(&mut self, span: Span, selection: Selection) {
        if let Some(owner) = &mut self.native {
            unsafe { select_point(owner.data.as_ptr(), wire::Span { start: span.start as u64, end: span.end as u64 }, selection) }
        }
    }

    pub(super) fn returning(&mut self) {
        self.select(Span { start: 0, end: 0 }, Selection::Return);
    }

    pub(super) fn before(&mut self, span: Span) {
        self.select(span, Selection::Before);
    }

    pub(super) fn after(&mut self, span: Span) {
        self.select(span, Selection::After);
    }

    pub(super) fn invocation(&mut self, span: Span) {
        self.select(span, Selection::Invocation);
    }

    pub(super) async fn all(&self,builder:&Builder<'_>,transferred:&[Transfer<'_>])->Result<view::Borrow> {
        let mut borrow=view::Borrow::default();
        for(name,binding)in &builder.env{borrow.union(&unsafe { builder.world.call(self.borrow(builder,name,binding,transferred)).await }?);}
        Ok(borrow)
    }
    pub(super) async fn borrow(&self,builder:&Builder<'_>,name:&str,binding:&Binding,transferred:&[Transfer<'_>])->Result<view::Borrow> {
        let mut omitted=BTreeMap::<usize,owned_presence::Presence>::new();
        for transfer in transferred{if let Transfer::Owned{value,place}=transfer{
            let components=match (binding.stored_place(),*place){
                (Some(root),Some(Place::Indexed{initialization,..}))=>root.owned_positions().into_iter().flatten().enumerate().map(|(component,position)|{
                    let when=initialization.iter().fold(owned_presence::Presence::None,|when,selected|when.or(owned_presence::Presence::selected(selected,&position)));
                    (component,when)
                }).collect::<Vec<_>>(),
                (Some(root),Some(place))=>place.components_in(&root).into_iter().flatten().map(|component|(component,owned_presence::Presence::All)).collect(),
                (_,None)if matches!(binding,Binding::OwnedValue(stored)if stored.value.ty==value.value.ty&&stored.value.regs==value.value.regs)=>(0..value.value.regs.len()).map(|component|(component,owned_presence::Presence::All)).collect(),
                _=>Vec::new(),
            };
            for(component,when)in components{if when!=owned_presence::Presence::None{omitted.entry(component).and_modify(|old|*old=old.clone().or(when.clone())).or_insert(when);}}
        }}

        if name.starts_with('\0') {
            if matches!(binding,Binding::DataReference(_)|Binding::ViewElement{..})||matches!(binding,Binding::OwnedValue(value)if value.ownership==application::Ownership::Borrowed){return unsafe { builder.world.call(binding.view_borrow(builder)).await };}
            let mut result=unsafe { builder.world.call(stored_element_borrow(builder,binding,&[],Excluded::empty(),&omitted,transferred,true)).await }?;
            if let Some((ty,proof))=binding.view_parts(){for component in view_contracts::components(ty){result.union(&retained_component(proof.view_borrow(component),component,&omitted));}}
            return Ok(result);
        }
        let mut result=unsafe { builder.world.call(stored_element_borrow(builder,binding,&[],Excluded::empty(),&omitted,transferred,true)).await }?;
        let mut uses = self.uses(name).peekable();
        if uses.peek().is_none(){return Ok(result);}
        for (path, excluded) in uses {
            result.union(&unsafe { builder.world.call(stored_element_borrow(builder,binding,path,excluded,&omitted,transferred,false)).await }?);
        }
        let (ty, proof) = match binding {
            Binding::Value(v) => (&v.ty, &v.proof),
            Binding::Owned(v) => (v.place.ty(), &v.proof),
            Binding::OwnedValue(v) => (&v.value.ty,&v.value.proof),
            Binding::ViewElement { view, .. } => return Ok(view.proof.borrowed_view()),
            _ => return Ok(result),
        };
        let views=view_contracts::components(ty);
        for (path, excluded) in self.uses(name) {
            for &component in &views {
                if excluded.includes(ty, path, component) {
                    result.union(&retained_component(proof.view_borrow(component), component, &omitted));
                }
            }
        }
        Ok(result)
    }
}
impl Builder<'_> {
    pub(super) async fn live_view_borrow(&self,name:&str,binding:&Binding)->Result<view::Borrow> {unsafe { self.world.call(self.view_uses.borrow(self,name,binding,&[])).await }}
}

// Reuse the original AST locations and stored Proof; only real indexed element
// consumers expose content borrows, while metadata-only use stays metadata.
fn retained_component(borrow:view::Borrow,component:usize,omitted:&BTreeMap<usize,owned_presence::Presence>)->view::Borrow {
    match omitted.get(&component){Some(when)=>borrow.restricted(&when.condition().assume(&bounds::Clause::default(),false)),None=>borrow}
}

#[repr(C)]
struct StoredRange {
    first: usize,
    end: usize,
    suffix: PathView,
}

#[repr(C)]
struct StoredLayout {
    ty: *const Ty,
    name: Bytes,
    offset: u32,
    kind: u32,
}

impl StoredLayout {
    fn of(ty: &Ty, ordinal: usize) -> Self {
        if ty.has_variants() {
            return Self { ty: ty.variants[ordinal].ty.as_ref(), name: Bytes::from_str(""),
                offset: ty.variant_payload_offset(), kind: 2 };
        }
        let (offset, child) = ty.aggregate_part(ordinal);
        let (name, kind) = if ty.array.is_some() { ("", 1) } else { (ty.fields[ordinal].0.as_str(), 0) };
        Self { ty: child, name: Bytes::from_str(name), offset, kind }
    }
}

#[repr(C)]
struct StoredChild {
    ty: *const Ty,
    prefix: PathStep,
    offset: u32,
    selected: u32,
}

#[repr(C)]
struct StoredIndex {
    suffix: PathView,
    prefix: PathStep,
    indexed: u32,
    whole: u32,
}

#[repr(C)]
struct TransferWords {
    words: *const u32,
    count: usize,
    depth: usize,
}

#[repr(C)]
struct TransferDepth {
    depth: usize,
    present: u32,
}

#[repr(C)]
struct ComponentTransfer {
    word: unsafe extern "C" fn(*const Ty, usize) -> u32,
    retain: unsafe extern "C" fn(*mut c_void, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.view_liveness_store::stored_range"]
    fn stored_range(owner: &Ty, path: PathView, count: usize, host: ComponentProjection) -> StoredRange;
    #[link_name = "bootstrap.view_liveness_store::stored_child"]
    fn stored_child(layout: StoredLayout, path: PathView, index: usize) -> StoredChild;
    #[link_name = "bootstrap.view_liveness_store::stored_index"]
    fn stored_index(path: PathView) -> StoredIndex;
    #[link_name = "bootstrap.view_liveness_store::transfer_depth"]
    fn transfer_depth(rows: *const c_void, count: usize, word: u32,
        row: unsafe extern "C" fn(*const c_void, usize) -> TransferWords) -> TransferDepth;
    #[link_name = "bootstrap.view_liveness_store::transfer_components"]
    fn transfer_components(parent: &Ty, width: usize, child: &Ty, count: usize, offset: u32,
        context: *mut c_void, host: ComponentTransfer);
}

unsafe extern "C" fn transfer_row(rows: *const c_void, index: usize) -> TransferWords {
    let (depth, words) = unsafe { &*rows.cast::<(usize, Vec<u32>)>().add(index) };
    TransferWords { words: words.as_ptr(), count: words.len(), depth: *depth }
}

fn retained_depth(passed: &[(usize, Vec<u32>)], word: u32) -> Option<usize> {
    let result = unsafe { transfer_depth(passed.as_ptr().cast(), passed.len(), word, transfer_row) };
    (result.present != 0).then_some(result.depth)
}

type Omitted = BTreeMap<usize, owned_presence::Presence>;

struct TransferMap<'a> {
    from: &'a Omitted,
    output: &'a mut Omitted,
}

unsafe extern "C" fn component_word(ty: *const Ty, index: usize) -> u32 {
    unsafe { &*ty }.components[index].1
}

unsafe extern "C" fn retain_component(context: *mut c_void, root: usize, child: usize) {
    let context = unsafe { &mut *context.cast::<TransferMap<'_>>() };
    if let Some(when) = context.from.get(&root) {
        context.output.insert(child, when.clone());
    }
}

fn child_omissions(parent: &Ty, child: &StoredChild, omitted: &Omitted) -> Omitted {
    let ty = unsafe { &*child.ty };
    let mut result = Omitted::new();
    let mut map = TransferMap { from: omitted, output: &mut result };
    unsafe { transfer_components(parent, parent.components.len(), ty, ty.components.len(), child.offset,
        ptr::from_mut(&mut map).cast(), ComponentTransfer { word: component_word, retain: retain_component }); }
    result
}

async fn stored_element_borrow(builder:&Builder<'_>,binding:&Binding,path:Path<'_>,excluded:Excluded<'_>,omitted:&BTreeMap<usize,owned_presence::Presence>,transferred:&[Transfer<'_>],cleanup:bool)->Result<view::Borrow> {
    fn external(borrow:view::Borrow,depth:Option<usize>)->view::Borrow{
        borrow.resources().map_sources(|source|match source{
            view::Source::Data(ValueIdentity::ElementComponent(_)) if depth.is_some()=>view::Borrow::default(),
            view::Source::Data(ValueIdentity::ElementParent(parent,_)) if depth.is_some_and(|depth|parent<depth)=>view::Borrow::default(),
            view::Source::Element{parent,fields,index}=>view::Borrow::selected_element(external(*parent,depth),fields,index),
            view::Source::Projection{parent,fields}=>view::Borrow::projection(external(*parent,depth),fields),
            source=>view::Borrow::source(source),
        })
    }
    fn projected(value:&Value,path:Path<'_>,excluded:Excluded<'_>,bindings:&BTreeMap<ValueIdentity,bounds::Proof>,omitted:&BTreeMap<usize,owned_presence::Presence>,passed:&[(usize,Vec<u32>)])->view::Borrow{
        let mut out = view::Borrow::default();
        for component in view_contracts::components(&value.ty) {
            if !excluded.includes(&value.ty, path, component) {
                continue;
            }
            let depth = retained_depth(passed, value.ty.components[component].1);
            let borrow = retained_component(value.proof.view_borrow(component), component, omitted);
            out.union(&external(borrow, depth).at_call(bindings));
        }
        out
    }
    async fn data(builder:&Builder<'_>,data:&application::Data,path:Path<'_>,excluded:Excluded<'_>,parent:view::Borrow,mut bindings:BTreeMap<ValueIdentity,bounds::Proof>,transferred:&[Transfer<'_>],cleanup:bool)->Result<view::Borrow>{
        if data.ownership==application::Ownership::Moved||data.length.maximum()==0||cleanup&&(!data.ownership.may_own()||matches!(data.elements.known(),Some(returns::Returned::Value(_)))){return Ok(view::Borrow::default());}

        let mut passed=Vec::new();let mut omitted=BTreeMap::new();
        for transfer in transferred{match transfer{
            Transfer::BorrowedData(reference)=>{
                for(scope,complete,_)in builder.application_element_scopes(&[],&parent,&reference.data,(&builder.path,&builder.env)){
                    if scope.first().is_none_or(|fields|fields.starts_with(&reference.projection)){
                        let words=reference.words();
                        if scope.is_empty()&&complete{for(component,(_,word))in data.ty.components.iter().enumerate(){if words.contains(word){omitted.insert(component,owned_presence::Presence::All);}}}
                        passed.push((scope.len(),words));
                    }
                }
            },
            Transfer::Owned{value,place}=>{
                if let Some(Place::ApplicationElement{sources,resource,words,index_range,..})=place{
                    for(scope,complete,_)in builder.application_element_scopes(sources,resource,data,(&builder.path,&builder.env)){if scope.is_empty(){
                        passed.push((0,words.clone()));
                        if complete&&*index_range==(0,0)&&data.length.minimum()==1&&data.length.maximum()==1{
                            for(component,(_,word))in data.ty.components.iter().enumerate(){if words.contains(word){omitted.insert(component,owned_presence::Presence::All);}}
                        }
                    }}
                }
                value.visit_resources(&mut |resource| {
                    for (scope, _, _) in builder.application_element_scopes(&[], &parent, resource, (&builder.path, &builder.env)) {
                        passed.push((scope.len()+1, Vec::new()));
                    }
                });
            },
            Transfer::OwnedData(owner)=>{
                if data.ownership.may_own()&&builder.application_element_scopes(&[],&parent,owner,(&builder.path,&builder.env)).iter().any(|(scope,complete,_)|scope.is_empty()&&*complete){return Ok(view::Borrow::default());}
            },
        }}
        let selected = unsafe { stored_index(PathView::of(path)) };
        if selected.indexed != 0 && selected.prefix.known != 0 {
            let index = selected.prefix.index;
            let value = bounds::Operand::Constant(Scalar::U32, Bits::from(index));
            bindings.insert(ValueIdentity::ElementIndex(0), bounds::Proof::element_operand(value, (index,index)));
        }
        builder.bind_element_resource_borrows(data,&parent,&mut bindings);
        let out=match data.elements.known(){
            Some(elements) if selected.whole != 0 || selected.indexed != 0 => {
                let prefix = (selected.indexed != 0).then(|| excluded.prefix(selected.prefix));
                let scoped = prefix.as_ref().map_or(excluded, |prefix| excluded.below(prefix));
                let suffix = unsafe { selected.suffix.path() };
                unsafe { builder.world.call(model(builder,elements,suffix,scoped,true,&omitted,Some(&bindings),&passed,transferred,cleanup)).await }?
            }
            Some(_) => view::Borrow::default(),
            None if unsafe { builder.world.call(builder.world.stored_borrows(&data.ty,builder.scope.source(),builder.scope.span(),builder.scope.module(),builder.scope.imports(),cleanup)).await }?=>view::Borrow::source(view::Source::Unresolved),
            None=>view::Borrow::default(),
        };
        Ok(if let application::Ownership::Conditional(when)=&data.ownership{out.restricted(&when.condition().projected_case(true, &bindings))}else{out})
    }
    async fn owned(builder:&Builder<'_>,value:&owned_values::OwnedValue,path:Path<'_>,excluded:Excluded<'_>,stored:bool,omitted:&BTreeMap<usize,owned_presence::Presence>,bindings:Option<&BTreeMap<ValueIdentity,bounds::Proof>>,passed:&[(usize,Vec<u32>)],transferred:&[Transfer<'_>],cleanup:bool,root:bool)->Result<view::Borrow>{
        let mut out=if cleanup{
            if root{
                let mut borrow=view::Borrow::default();value.cleanup_views(&mut borrow,&|component,_,borrow|{
                    let borrow=retained_component(borrow,component,omitted);
                    if stored {
                        let depth = retained_depth(passed, value.value.ty.components[component].1);
                        external(borrow, depth).at_call(bindings.unwrap())
                    } else { borrow }
                });borrow
            }else{view::Borrow::default()}
        }else if stored{projected(&value.value,path,excluded,bindings.unwrap(),omitted,passed)}else{view::Borrow::default()};
        let ty = &value.value.ty;
        let path = PathView::of(path);
        let range = unsafe { stored_range(ty, path, value.payloads.len(), COMPONENT_PROJECTION) };
        let suffix = unsafe { range.suffix.path() };
        for index in range.first..range.end {
            let Some(payload) = value.payloads[index].as_deref() else { continue };
            let child = unsafe { stored_child(StoredLayout::of(ty, index), path, index) };
            let prefix = (child.selected != 0).then(|| excluded.prefix(child.prefix));
            let selected = prefix.as_ref().map_or(excluded, |prefix| excluded.below(prefix));
            let omitted = child_omissions(ty, &child, omitted);
            out.union(&unsafe { builder.world.call(model(
                builder,payload,suffix,selected,false,&omitted,bindings,passed,transferred,cleanup,
            )).await }?);
        }
        Ok(out)
    }
    async fn model(builder:&Builder<'_>,model:&returns::Returned,path:Path<'_>,excluded:Excluded<'_>,stored:bool,omitted:&BTreeMap<usize,owned_presence::Presence>,bindings:Option<&BTreeMap<ValueIdentity,bounds::Proof>>,passed:&[(usize,Vec<u32>)],transferred:&[Transfer<'_>],cleanup:bool)->Result<view::Borrow>{match model{
        returns::Returned::Dataset(value)=>{
            let(parent,bindings)=if let Some(bindings)=bindings{
                (view::resource_borrow(value).at_call(bindings),application::element_scope_bindings(bindings,0,true))
            }else{(view::resource_borrow(value),builder.element_owner_bindings(value))};
            Ok(retained_component(unsafe { builder.world.call(data(builder,value,path,excluded,parent,bindings,transferred,cleanup)).await }?,0,omitted))
        },
        returns::Returned::OwnedValue(value)=>unsafe { builder.world.call(owned(builder,value,path,excluded,stored,omitted,bindings,passed,transferred,cleanup,stored)).await },
        returns::Returned::Value(v)if stored&&!cleanup=>Ok(projected(v,path,excluded,bindings.unwrap(),omitted,passed)),
        _=>Ok(view::Borrow::default()),
    }}
    match binding{
        Binding::ApplicationData(value)=>unsafe { builder.world.call(data(builder,value,path,excluded,view::resource_borrow(value),builder.element_owner_bindings(value),transferred,cleanup)).await },
        Binding::OwnedValue(value)=>unsafe { builder.world.call(owned(builder,value,path,excluded,false,omitted,None,&[],transferred,cleanup,true)).await },
        _=>Ok(view::Borrow::default()),
    }
}

unsafe extern "C" fn projection_type(ty: *const Ty) -> ProjectionType {
    let ty = unsafe { &*ty };
    ProjectionType {
        element: ty.array.as_deref().map_or(ptr::null(), ptr::from_ref),
        width: ty.components.len() as u64,
        fields: ty.fields.len() as u64,
        view: u32::from(ty.view.is_some()),
        elements: ty.aggregate_len() as u64,
    }
}

unsafe extern "C" fn projection_field(ty: *const Ty, ordinal: u64) -> ProjectionField {
    let ty = unsafe { &*ty };
    let (name, offset, field) = &ty.fields[ordinal as usize];
    ProjectionField {
        name: Bytes::from_str(name),
        type_owner: ptr::from_ref(field.as_ref()),
        first: ty.components.partition_point(|(_, word)| word < offset) as u64,
    }
}

unsafe extern "C" fn resolve(context: *const c_void, name: Bytes) -> wire::Optional<wire::SignatureNode> {
    let context = unsafe { &*context.cast::<Context<'_>>() };
    let definition = &context.instance.definition;
    let function = context.world.resolve(unsafe { name.text() }, &definition.module, &definition.imports, true)
        .unique().and_then(|key| context.world.functions.get(&key));
    match function {
        Some(function) => wire::Optional::some(function.function.signature_node()),
        None => wire::Optional { present: 0, value: definition.function.signature_node() },
    }
}
unsafe extern "C" fn literal(context: *const c_void, expression: wire::ExprRef) -> wire::Optional<u32> {
    let context = unsafe { &*context.cast::<Context<'_>>() };
    let expression: crate::syntax::Expr = context.source.node(expression.offset);
    let value = match expression.kind() {
        ExprKind::StaticU32(value) => Some(value),
        ExprKind::Name(name) => context.instance.bindings.value(name),
        ExprKind::Number(text) => number(&context.instance.definition.source, expression.span(), text).ok()
            .and_then(|(ty, value)| (ty == Ty::scalar(Scalar::U32)).then_some(value as u32)),
        _ => None,
    };
    value.map_or_else(wire::Optional::none, wire::Optional::some)
}
