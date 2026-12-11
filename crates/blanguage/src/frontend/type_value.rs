//! B controls ordinary type expansion. This file lends the original World,
//! declared source and single semantic containers to that query. B returns real
//! semantic child requests; those World queries run after native stepping returns.
use super::{ActiveTypes};
use crate::names::Bytes;
use crate::{
    Diagnostic, Result, Source, World,
    ast::*,
    ir::layout::{Builtin, Kind},
    generics,
    ir::{self, Ty},
    syntax,
};
use std::{
    ffi::c_void,
    mem, ptr,
    sync::Arc,
};

#[repr(C)]
#[derive(Clone, Copy)]
struct TypeInfo {
    value: *mut c_void,
    name: Bytes,
    arguments: u64,
    flags: u32,
    canonical: u32,
}
impl TypeInfo {
    fn of(value: &TypeName) -> Self {
        Self {
            value: (value as *const TypeName).cast_mut().cast(),
            name: Bytes::new(&value.name),
            arguments: value.arguments.len() as u64,
            flags: u32::from(value.dataset)
                | (u32::from(value.view) << 1)
                | (u32::from(value.tile) << 2)
                | (u32::from(value.count.is_some()) << 3)
                | (u32::from(value.contracts.is_some()) << 4),
            canonical: u32::from(value.canonical),
        }
    }
    fn absent() -> Self {
        Self {
            value: ptr::null_mut(),
            name: Bytes::absent(),
            arguments: 0,
            flags: 0,
            canonical: 0,
        }
    }
}
#[repr(C)]
struct Facts {
    numeric: u32,
    integer: u32,
    components: u64,
    name: Bytes,
}
impl Facts {
    fn of(value: &Ty) -> Self {
        Self {
            numeric: u32::from(value.is_numeric()),
            integer: u32::from(
                value
                    .components
                    .first()
                    .is_some_and(|(s, _)| s.is_integer()),
            ),
            components: value.components.len() as u64,
            name: Bytes::new(&value.name),
        }
    }
}
#[repr(C)]
struct Count {
    present: u32,
    value: u32,
}
#[repr(C)]
struct Extent {
    size: u32,
    alignment: u32,
}
#[repr(C)]
struct PhysicalShape {
    size: u32,
    alignment_order: u32,
}
impl PhysicalShape {
    fn of(value: &Ty) -> Self {
        Self { size: value.size, alignment_order: value.align.trailing_zeros() }
    }
}
#[repr(C)]
struct TypeSource {
    node: syntax::wire::TypeRef,
    span: Span,
}
#[repr(u32)]
#[derive(Clone, Copy)]
enum Site {
    Root,
    Record,
    Field,
    Variant,
    CleanupParameter,
}
#[repr(u32)]
#[derive(Clone, Copy)]
enum Binding {
    Record,
    Cleanup,
}

#[derive(Clone, Copy)]
struct Context<'a> {
    world: &'a World,
    source: &'a Source,
    span: Span,
    module: &'a str,
    imports: &'a crate::names::Imports,
}
struct RecordState<'a> {
    source: &'a syntax::Record,
    context: Context<'a>,
    key: String,
    arguments: Vec<Ty>,
    values: Vec<u32>,
    bindings: Arc<generics::Bindings>,
    ty: Option<Ty>,
    representation: Option<Ty>,
    variants: Vec<ir::Variant>,
}
struct ReleaseState<'a> {
    name: &'a str,
    declaration: &'a super::Definition,
    owner: Option<Ty>,
    instance: Option<generics::Instance>,
}
enum InputOwner<'a> {Borrowed(&'a TypeName),Shared(Arc<TypeName>)}
// A direct view into the one actual input tree. Root calls borrow their input;
// bound inputs share their existing allocation with real child consumers.
struct TypeInput<'a> {owner:InputOwner<'a>,value:*const TypeName}
impl<'a> TypeInput<'a> {
    fn borrowed(value:&'a TypeName)->Self {Self{owner:InputOwner::Borrowed(value),value}}
    fn shared(value:&Arc<TypeName>)->Self {Self{owner:InputOwner::Shared(value.clone()),value:Arc::as_ptr(value)}}
    fn child(&self,value:TypeInfo)->Self {
        let owner=match &self.owner {
            InputOwner::Borrowed(root)=>InputOwner::Borrowed(root),
            InputOwner::Shared(root)=>InputOwner::Shared(root.clone()),
        };
        Self{owner,value:value.value.cast()}
    }
}
impl std::ops::Deref for TypeInput<'_> {
    type Target=TypeName;
    fn deref(&self)->&TypeName {unsafe{&*self.value}}
}

struct Frame<'a> {
    context: Context<'a>,
    input: TypeInput<'a>,
    builtin: Builtin,
    referenced: bool,
    stack: *mut ActiveTypes,
    current: Option<Ty>,
    record: Option<RecordState<'a>>,
    release: Option<ReleaseState<'a>>,
    payloads: Vec<Ty>,
    // One actual bound temporary, kept at a stable address for B's borrow.
    // It is moved here, not cloned into a source/type mirror.
    bound: Option<Arc<TypeName>>,
    field_count: Option<Shape>,
    reference: Option<TypeName>,
    error: Option<Diagnostic>,
}
impl Frame<'_> {
    fn referenced_layout(&self) -> bool {
        self.referenced || self.input.view
    }
}
impl<'a> Frame<'a> {
    fn new(context:Context<'a>,input:TypeInput<'a>,stack:*mut ActiveTypes,referenced:bool)->Self {
        let builtin=Builtin::recognize(&input.name);
        Self{context,input,builtin,referenced,stack,current:None,record:None,release:None,
            payloads:Vec::new(),bound:None,field_count:None,reference:None,error:None}
    }

    fn start(&self) -> FrameInput {
        FrameInput {value:TypeInfo::of(&self.input),kind:self.builtin.kind}
    }
}

unsafe fn frame<'a>(raw: *mut c_void) -> &'a mut Frame<'a> {
    unsafe { &mut *raw.cast() }
}
unsafe fn input<'a>(value: TypeInfo) -> &'a TypeName {
    unsafe { &*value.value.cast::<TypeName>() }
}
fn scope<'a>(
    context: Context<'a>,
    record: &Option<RecordState<'a>>,
    release: &Option<ReleaseState<'a>>,
    site: Site,
    index: u64,
) -> Context<'a> {
    match site {
        Site::Root => context,
        Site::Record => record.as_ref().unwrap().context,
        Site::Field => {
            let r = record.as_ref().unwrap();
            Context {
                span: r.source.fields().at(index as usize).span(),
                ..r.context
            }
        }
        Site::Variant => {
            let r = record.as_ref().unwrap();
            Context {
                span: r.source.variants().at(index as usize).span(),
                ..r.context
            }
        }
        Site::CleanupParameter => {
            // Instance formation shares this World declaration's Definition Arc.
            let d=release.as_ref().unwrap().declaration;
            Context {
                world: context.world,
                source: &d.source,
                span: d.function.params().at(0).span(),
                module: &d.module,
                imports: &d.imports,
            }
        }
    }
}
unsafe extern "C" fn failure(raw: *mut c_void, site: Site, index: u64, code: u32, message: Bytes) {
    let f = unsafe { frame(raw) };
    let c = scope(f.context, &f.record, &f.release, site, index);
    let code = match code {
        32 => "B032", 33 => "B033", 34 => "B034", 124 => "B124", 207 => "B207",
        224 => "B224", 225 => "B225", 228 => "B228", 232 => "B232", 235 => "B235",
        238 => "B238", 239 => "B239", 241 => "B241", 268 => "B268", 269 => "B269",
        _ => unreachable!(),
    };
    f.error = Some(Diagnostic {
        source: c.source.clone(),
        span: c.span,
        code,
        message: unsafe { message.text() }.into(),
    });
}
async fn function(f:&mut Frame<'_>)->Result<()> {
    let c=f.context;
    let value=unsafe { c.world.call(crate::c_function::reference(c.world,&f.input,c.source,c.span,c.module,c.imports)).await }?;
    f.current=Some(value.into_ty());Ok(())
}

unsafe extern "C" fn builtin(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.current = Ty::from_builtin(f.builtin);
}
unsafe extern "C" fn unit(raw: *mut c_void) {
    unsafe { frame(raw) }.current = Some(Ty::unit());
}
unsafe extern "C" fn view(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    let element = f.current.take().unwrap();
    f.current = Some(Ty {
        name: format!("view<{}>", element.name),
        arguments: Vec::new(),
        values: Vec::new(),
        size: 24,
        align: 8,
        components: vec![
            (ir::Scalar::U32, 0),
            (ir::Scalar::U32, 4),
            (ir::Scalar::U32, 8),
            (ir::Scalar::U32, 12),
            (ir::Scalar::U32, 16),
        ],
        fields: Vec::new(),
        view: Some(Box::new(element)),
        array: None,
        enumeration: false,
        result: false,
        variants: Vec::new(),
        dataset: None,
        cleanup: None,
        function: None,
    });
}
unsafe extern "C" fn argument(parent: *mut c_void, index: u64) -> TypeInfo {
    match &unsafe { &*parent.cast::<TypeName>() }.arguments[index as usize] {
        GenericArgument::Type(value) => TypeInfo::of(value),
        GenericArgument::Value(_) => TypeInfo::absent(),
    }
}
async fn dataset(f:&mut Frame<'_>,value:TypeInfo,site:Site,index:u64)->Result<()> {
    let c=scope(f.context,&f.record,&f.release,site,index);
    let syntax=f.current.as_ref().unwrap().syntax();
    let count=unsafe { c.world.call(c.world.shape(&input(value).count,c.source,c.span,c.module,c.imports)).await }?;
    f.current=Some(Ty::owned_dataset(syntax,count));Ok(())
}

unsafe extern "C" fn cleanup(raw: *mut c_void, value: TypeInfo, declaration: *mut syntax::wire::SignatureNode) -> Bytes {
    let f = unsafe { frame(raw) };
    let name = unsafe { input(value) };
    let c = f.context;
    let Some((key, definition)) = c.world.resolved_function(name, c.module, c.imports) else {
        f.error = Some(Diagnostic {
            source: c.source.clone(),
            span: c.span,
            code: "B158",
            message: format!("未知或未导出的释放函数 {}", name.name),
        });
        return Bytes::absent();
    };
    unsafe { declaration.write(definition.function.signature_node()) };
    f.release = Some(ReleaseState {
        name: key,
        declaration: definition,
        owner: None,
        instance: None,
    });
    Bytes::new(key)
}
unsafe extern "C" fn owner(raw: *mut c_void) -> Bytes {
    let f = unsafe { frame(raw) };
    let referenced = f.referenced_layout();
    let r = f.release.as_mut().unwrap();
    let mut ty = Ty::owned(f.current.take().unwrap(), r.name.to_owned());
    if referenced {
        ty.components.clear();
    }
    Bytes::new(&r.owner.insert(ty).arguments[0].name)
}
unsafe extern "C" fn cleanup_identity(raw: *mut c_void) -> Bytes {
    let f = unsafe { frame(raw) };
    Bytes::new(&f.release.as_ref().unwrap().owner.as_ref().unwrap().name)
}
async fn specialize_cleanup(f:&mut Frame<'_>)->Result<()> {
    let r=f.release.as_mut().unwrap();
    let definition=r.declaration;
    let instance=unsafe { f.context.world.call(crate::generics::specialize(f.context.world,r.name,
        &[crate::generics::Actual::value(&r.owner.as_ref().unwrap().arguments[0])],None,
        (&definition.source,&definition.module,&definition.imports),definition.function.span())).await }
        .map_err(|error|Diagnostic{source:f.context.source.clone(),span:f.context.span,code:error.code,
            message:format!("释放函数 {}：{}",r.name,error.message)})?;
    r.instance=Some(instance);Ok(())
}

async fn bind(f: &mut Frame<'_>, binding: Binding, source: TypeSource) -> Result<TypeInfo> {
    let (node, scope, bindings) = match binding {
        Binding::Record => {
            let record = f.record.as_ref().unwrap();
            let c = record.context;
            (record.source.child(source.node.offset), (c.source, c.module, c.imports), &record.bindings)
        }
        Binding::Cleanup => {
            let instance = f.release.as_ref().unwrap().instance.as_ref().unwrap();
            let d = &instance.definition;
            (d.function.child(source.node.offset), (&d.source, d.module.as_str(), &d.imports), &instance.bindings)
        }
    };
    let world = f.context.world;
    let value = unsafe { world.call(bindings.type_name(world, &node, scope, source.span)).await }?;
    f.bound = Some(Arc::new(value));
    Ok(TypeInfo::of(f.bound.as_ref().unwrap()))
}

unsafe extern "C" fn owner_matches(raw: *mut c_void) -> u32 {
    let f = unsafe { frame(raw) };
    let expected = f.current.as_ref().unwrap();
    let payload = &f
        .release
        .as_ref()
        .unwrap()
        .owner
        .as_ref()
        .unwrap()
        .arguments[0];
    u32::from(if let (Some(expected), Some(actual)) = (&expected.dataset, &payload.dataset) {
        expected == actual
    } else {
        expected.same_layout(payload)
    })
}
unsafe extern "C" fn use_owner(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.current = f.release.as_mut().unwrap().owner.take();
}
unsafe extern "C" fn save_payload(raw: *mut c_void) -> Extent {
    let f = unsafe { frame(raw) };
    let payload = f.current.take().unwrap();
    let extent = Extent { size: payload.size, alignment: payload.align };
    f.payloads.push(payload);
    extent
}
unsafe extern "C" fn result(raw: *mut c_void, extent: Extent) {
    let f = unsafe { frame(raw) };
    let error = f.payloads.pop().unwrap();
    let ok = f.payloads.pop().unwrap();
    let mut ty = Ty::result_with_extent(ok, error, extent.size, extent.alignment);
    if !f.referenced_layout() {
        ty.fill_components();
    }
    f.current = Some(ty);
}
async fn shape_argument(f:&mut Frame<'_>,index:u64)->Result<u32> {
    let c=f.context;let shape=f.input.arguments[index as usize].borrowed_shape().unwrap();
    Ok(unsafe { c.world.call(crate::check::borrowed_shape(c.world,Some(shape),c.source,c.span,c.module,c.imports)).await }?.unwrap())
}

unsafe extern "C" fn current_shape(raw: *mut c_void) -> PhysicalShape {
    PhysicalShape::of(unsafe { frame(raw) }.current.as_ref().unwrap())
}
unsafe extern "C" fn array(raw: *mut c_void, count: u32, extent: Extent) {
    let f = unsafe { frame(raw) };
    let element = f.current.take().unwrap();
    let mut ty = Ty {
        name: format!("array<{},{}>", element.name, count),
        arguments: Vec::new(),
        values: vec![count],
        size: extent.size,
        align: extent.alignment,
        components: Vec::new(),
        fields: Vec::new(),
        view: None,
        array: Some(Box::new(element)),
        enumeration: false,
        result: false,
        variants: Vec::new(),
        dataset: None,
        cleanup: None,
        function: None,
    };
    if !f.referenced_layout() {
        ty.fill_components();
    }
    f.current = Some(ty);
}
#[repr(u32)]
enum Query {Function=1,Dataset=3,SpecializeCleanup,Bind,ShapeArgument,Family,VariantTag,Reference,FieldCount,RecordStride}
#[repr(C)]
struct Request {
    kind:Query,site:Site,binding:Binding,index:u64,temporary:TypeInfo,source:TypeSource,context:*mut c_void,
}

#[repr(C,u32)]
enum TypeReply { Unit, Bound(TypeInfo), Scalar(u32), Extent(Count) }

#[repr(C)]
struct Host {
    failure: unsafe extern "C" fn(*mut c_void, Site, u64, u32, Bytes) -> (),
    builtin: unsafe extern "C" fn(*mut c_void) -> (),
    unit: unsafe extern "C" fn(*mut c_void) -> (),
    view: unsafe extern "C" fn(*mut c_void) -> (),
    argument: unsafe extern "C" fn(*mut c_void, u64) -> TypeInfo,
    cleanup: unsafe extern "C" fn(*mut c_void, TypeInfo, *mut syntax::wire::SignatureNode) -> Bytes,
    owner: unsafe extern "C" fn(*mut c_void) -> Bytes,
    cleanup_identity: unsafe extern "C" fn(*mut c_void) -> Bytes,
    owner_matches: unsafe extern "C" fn(*mut c_void) -> u32,
    use_owner: unsafe extern "C" fn(*mut c_void) -> (),
    save_payload: unsafe extern "C" fn(*mut c_void) -> Extent,
    result: unsafe extern "C" fn(*mut c_void, Extent) -> (),
    current_shape: unsafe extern "C" fn(*mut c_void) -> PhysicalShape,
    array: unsafe extern "C" fn(*mut c_void, u32, Extent) -> (),
    record: unsafe extern "C" fn(*mut c_void, *mut syntax::wire::SignatureNode) -> u32,
    type_argument: unsafe extern "C" fn(*mut c_void, Bytes) -> (),
    const_argument: unsafe extern "C" fn(*mut c_void, Bytes, u32) -> (),
    arguments_done: unsafe extern "C" fn(*mut c_void) -> (),
    record_identity: unsafe extern "C" fn(*mut c_void) -> Bytes,
    simple_enum: unsafe extern "C" fn(*mut c_void) -> (),
    begin_variants: unsafe extern "C" fn(*mut c_void) -> (),
    variant: unsafe extern "C" fn(*mut c_void, Bytes, u32) -> Extent,
    variants_done: unsafe extern "C" fn(*mut c_void, Extent) -> (),
    begin_record: unsafe extern "C" fn(*mut c_void) -> (),
    dataset_field: unsafe extern "C" fn(*mut c_void) -> TypeInfo,
    reference_dataset: unsafe extern "C" fn(*mut c_void, Count) -> (),
    field: unsafe extern "C" fn(*mut c_void, Bytes, u32) -> (),
    use_record: unsafe extern "C" fn(*mut c_void, Extent) -> (),
    facts: unsafe extern "C" fn(*mut c_void) -> Facts,
    views: unsafe extern "C" fn(*mut c_void) -> u32,
    task: unsafe extern "C" fn(*mut c_void, u32) -> u32,
}
unsafe extern "C" {
    #[link_name="bootstrap.type_value::type_frame_root"]
    fn type_frame_root(frames: &mut NativeFrames, shape:FrameShape, input:FrameInput) -> RootFrame;
    #[link_name="bootstrap.type_value::type_frames_drop"]
    fn type_frames_drop(frames: &mut NativeFrames, layout:FrameLayout, release: unsafe extern "C" fn(*mut c_void));
    #[link_name="bootstrap.type_value::type_advance"]
    fn type_advance(frames:&mut NativeFrames,frame_host:FrameHost,host:Host,reply:TypeReply,pending:*mut Request)->bool;
}
fn host() -> Host {
    Host {
        failure,
        builtin,
        unit,
        view,
        argument,
        cleanup,
        owner,
        cleanup_identity,
        owner_matches,
        use_owner,
        save_payload,
        result,
        current_shape,
        array,
        record,
        type_argument,
        const_argument,
        arguments_done,
        record_identity,
        simple_enum,
        begin_variants,
        variant,
        variants_done,
        begin_record,
        dataset_field,
        reference_dataset,
        field,
        use_record,
        facts,
        views,
        task,
    }
}


unsafe extern "C" fn record(raw: *mut c_void, declaration: *mut syntax::wire::SignatureNode) -> u32 {
    let f = unsafe { frame(raw) };
    let c = f.context;
    let Some((key, (source, s, m, i))) = c.world.resolved_record(
        &f.input.name, c.module, c.imports, f.input.canonical,
    ) else {
        f.error = Some(Diagnostic {
            source: c.source.clone(),
            span: c.span,
            code: "B031",
            message: format!("未知或不明确的类型 {}", f.input.name),
        });
        return 0;
    };
    unsafe { declaration.write(source.signature_node()) };
    f.record = Some(RecordState {
        source,
        context: Context {
            world: c.world,
            source: s,
            span: source.span(),
            module: m,
            imports: i,
        },
        key: key.to_owned(),
        arguments: Vec::new(),
        values: Vec::new(),
        bindings: Arc::new(generics::Bindings::default()),
        ty: None,
        representation: None,
        variants: Vec::new(),
    });
    1
}
async fn family(f:&mut Frame<'_>,index:u64)->Result<bool> {
    let r=f.record.as_ref().unwrap();let parameter=r.source.types().at(index as usize);let c=r.context;
    unsafe { c.world.call(c.world.family_accepts(&parameter.family(),f.current.as_ref().unwrap(),
        c.source,c.span,c.module,c.imports,&mut *f.stack)).await }
}

unsafe extern "C" fn type_argument(raw: *mut c_void, name: Bytes) {
    let f = unsafe { frame(raw) };
    let r = f.record.as_mut().unwrap();
    let actual = f.current.take().unwrap();
    Arc::get_mut(&mut r.bindings).unwrap().add_type(
        unsafe { name.text() },
        actual.syntax(),
    );
    r.arguments.push(actual);
}
unsafe extern "C" fn const_argument(raw: *mut c_void, name: Bytes, value: u32) {
    let r = unsafe { frame(raw) }.record.as_mut().unwrap();
    r.values.push(value);
    Arc::get_mut(&mut r.bindings).unwrap().add_value(
        unsafe { name.text() },
        value,
    );
}
unsafe extern "C" fn arguments_done(raw: *mut c_void) {
    let r = unsafe { frame(raw) }.record.as_mut().unwrap();
    if !r.arguments.is_empty() || !r.values.is_empty() {
        r.key = generics::key(
            &r.key,
            r.arguments.iter().map(|ty| ty.name.as_str()),
            &r.values,
        );
    }
}
unsafe extern "C" fn record_identity(raw: *mut c_void) -> Bytes {
    Bytes::new(&unsafe { frame(raw) }.record.as_ref().unwrap().key)
}
unsafe extern "C" fn simple_enum(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    let ty = f.current.as_mut().unwrap();
    ty.name = f.record.as_ref().unwrap().key.clone();
    ty.enumeration = true;
}
unsafe extern "C" fn begin_variants(raw: *mut c_void) {
    let f = unsafe { frame(raw) };
    f.record.as_mut().unwrap().representation = f.current.take();
}
async fn variant_tag(f:&mut Frame<'_>,index:u64)->Result<u32> {
    let r=f.record.as_ref().unwrap();let variant=r.source.variants().at(index as usize);
    let expression=variant.discriminant();let c=r.context;
    unsafe { c.world.call(crate::check::variant_discriminant(c.world,&format!("{}::{}",r.key,variant.name()),
        c.source,c.module,c.imports,r.representation.as_ref().unwrap(),&expression,&r.bindings)).await }
}

unsafe extern "C" fn variant(raw: *mut c_void, name: Bytes, tag: u32) -> Extent {
    let f = unsafe { frame(raw) };
    let payload = f.current.take().unwrap();
    let extent = Extent { size: payload.size, alignment: payload.align };
    f.record.as_mut().unwrap().variants.push(ir::Variant {
        name: unsafe { name.text() }.to_owned(),
        discriminant: tag,
        ty: Box::new(payload),
    });
    extent
}
unsafe extern "C" fn variants_done(raw: *mut c_void, extent: Extent) {
    let f = unsafe { frame(raw) };
    let referenced = f.referenced_layout();
    let r = f.record.as_mut().unwrap();
    let tag = r.representation.as_ref().unwrap().components[0].0;
    let mut ty = Ty::variant_with_extent(
        r.key.clone(),
        mem::take(&mut r.arguments),
        mem::take(&mut r.values),
        tag,
        mem::take(&mut r.variants),
        extent.size,
        extent.alignment,
    );
    if !referenced {
        ty.fill_components();
    }
    f.current = Some(ty);
}
unsafe extern "C" fn begin_record(raw: *mut c_void) {
    let r = unsafe { frame(raw) }.record.as_mut().unwrap();
    r.ty = Some(Ty {
        name: r.key.clone(),
        arguments: mem::take(&mut r.arguments),
        values: mem::take(&mut r.values),
        size: 0,
        align: 1,
        components: Vec::new(),
        fields: Vec::new(),
        view: None,
        array: None,
        enumeration: false,
        result: false,
        variants: Vec::new(),
        dataset: None,
        cleanup: None,
        function: None,
    });
}
unsafe extern "C" fn dataset_field(raw: *mut c_void) -> TypeInfo {
    let f = unsafe { frame(raw) };
    let value = Arc::get_mut(f.bound.as_mut().unwrap()).unwrap();
    value.dataset = false;
    f.field_count = value.count.take();
    TypeInfo::of(value)
}
async fn reference(f:&mut Frame<'_>,value:TypeInfo,site:Site,index:u64)->Result<()> {
    let c=scope(f.context,&f.record,&f.release,site,index);
    let value=unsafe { c.world.call(c.world.type_reference(input(value),c.source,c.span,c.module,c.imports)).await }?;
    f.reference=Some(value);Ok(())
}

async fn field_count(f:&mut Frame<'_>,index:u64)->Result<Count> {
    let c=scope(f.context,&f.record,&f.release,Site::Field,index);
    let value=unsafe { c.world.call(c.world.shape(&f.field_count,c.source,c.span,c.module,c.imports)).await }?;
    Ok(Count{present:u32::from(value.is_some()),value:value.unwrap_or(0)})
}

unsafe extern "C" fn reference_dataset(raw: *mut c_void, count: Count) {
    let f = unsafe { frame(raw) };
    f.current = Some(Ty::owned_dataset(
        f.reference.take().unwrap(),
        (count.present != 0).then_some(count.value),
    ));
}
unsafe extern "C" fn field(raw: *mut c_void, name: Bytes, offset: u32) {
    let f = unsafe { frame(raw) };
    let field = f.current.take().unwrap();
    let ty = f.record.as_mut().unwrap().ty.as_mut().unwrap();
    ty.fields.push((unsafe { name.text() }.to_owned(), offset, Box::new(field)));
}
async fn record_stride(f:&mut Frame<'_>)->Result<u32> {
    let r=f.record.as_ref().unwrap();let c=r.context;
    unsafe { c.world.call(c.world.source_shape(&r.source.stride().unwrap(),&r.bindings,
        c.source,c.span,c.module,c.imports)).await }
}

unsafe extern "C" fn use_record(raw: *mut c_void, extent: Extent) {
    let f = unsafe { frame(raw) };
    let mut ty = f.record.as_mut().unwrap().ty.take().unwrap();
    ty.size = extent.size;
    ty.align = extent.alignment;
    if !f.referenced_layout() {
        ty.fill_components();
    }
    f.current = Some(ty);
}
unsafe extern "C" fn facts(raw: *mut c_void) -> Facts {
    Facts::of(unsafe { frame(raw) }.current.as_ref().unwrap())
}
unsafe extern "C" fn views(raw: *mut c_void) -> u32 {
    u32::from(unsafe { frame(raw) }
        .current
        .as_ref()
        .unwrap()
        .contains_views())
}
unsafe extern "C" fn task(raw: *mut c_void, error: u32) -> u32 {
    let f = unsafe { frame(raw) };
    let payload = f.current.take().unwrap();
    f.current = if error != 0 {
        if f.referenced_layout() { Ty::task_start_error_layout(payload) } else { Ty::task_start_error(payload) }
    } else {
        Some(Ty::task(payload))
    };
    u32::from(f.current.is_some())
}

#[repr(C)]
struct NativeFrames {
    records: *mut c_void,
    length: usize,
    capacity: usize,
}
#[repr(C)]
#[derive(Clone,Copy)]
struct FrameLayout {
    stride: usize,
    data: usize,
}
#[repr(C)]
struct FrameShape {bytes:u32,alignment:u32}
#[repr(C)]
struct RootFrame {context:*mut c_void,layout:FrameLayout}
#[repr(C)]
struct FrameInput {value:TypeInfo,kind:Kind}
#[repr(C)]
struct FrameHost {
    layout: FrameLayout,
    active: *mut ActiveTypes,
    result: *mut c_void,
    child: unsafe extern "C" fn(*const c_void, *mut c_void, TypeInfo, Site, u64) -> FrameInput,
    finish: unsafe extern "C" fn(*mut c_void, *mut c_void, *mut c_void) -> u32,
}
struct TypeFrames<'a> {
    frames: NativeFrames,
    layout: FrameLayout,
    result: mem::MaybeUninit<Result<Ty>>,
    values: std::marker::PhantomData<Frame<'a>>,
}
impl Drop for TypeFrames<'_> {
    fn drop(&mut self) {
        unsafe { type_frames_drop(&mut self.frames, self.layout, drop_frame); }
    }
}
unsafe extern "C" fn drop_frame(value: *mut c_void) {
    unsafe { value.cast::<Frame<'_>>().drop_in_place(); }
}
unsafe extern "C" fn push_child(parent: *const c_void, output: *mut c_void, value: TypeInfo, site: Site, index: u64) -> FrameInput {
    let parent = unsafe { &*parent.cast::<Frame<'_>>() };
    let scope = scope(parent.context, &parent.record, &parent.release, site, index);
    let input = match site {
        Site::Root => parent.input.child(value),
        _ => TypeInput::shared(parent.bound.as_ref().unwrap()),
    };
    let child = Frame::new(scope, input, parent.stack, parent.referenced_layout());
    let start=child.start();
    unsafe { output.cast::<Frame<'_>>().write(child); }
    start
}
unsafe extern "C" fn finish_frame(value: *mut c_void, parent: *mut c_void, output: *mut c_void) -> u32 {
    let finished = unsafe { value.cast::<Frame<'_>>().read() };
    let result = match finished.error {
        Some(error) => Err(error),
        None => Ok(finished.current.unwrap()),
    };
    match (result, unsafe { parent.cast::<Frame<'_>>().as_mut() }) {
        (Ok(ty), Some(parent)) => { parent.current=Some(ty); 1 }
        (result, _) => { unsafe { output.cast::<Result<Ty>>().write(result); } 0 }
    }
}

pub(super) async fn resolve(
    world:&World,value:&TypeName,source:&Source,span:Span,module:&str,imports:&crate::names::Imports,
    stack:&mut ActiveTypes,
)->Result<Ty> {
    let context=Context{world,source,span,module,imports};
    let root=Frame::new(context,TypeInput::borrowed(value),stack,false);
    let mut frames=NativeFrames {records:ptr::null_mut(),length:0,capacity:0};
    let shape=FrameShape {bytes:mem::size_of::<Frame<'_>>() as u32,alignment:mem::align_of::<Frame<'_>>() as u32};
    let location=unsafe { type_frame_root(&mut frames, shape, root.start()) };
    unsafe { location.context.cast::<Frame<'_>>().write(root); }
    let mut walk=TypeFrames{
        frames,layout:location.layout,result:mem::MaybeUninit::uninit(),values:std::marker::PhantomData,
    };
    let mut pending=mem::MaybeUninit::uninit();
    let mut reply=TypeReply::Unit;
    while unsafe { type_advance(&mut walk.frames,FrameHost {
        layout:walk.layout,
        active:stack,
        result:walk.result.as_mut_ptr().cast(),child:push_child,finish:finish_frame,
    },host(),reply,pending.as_mut_ptr()) } {
        let request=unsafe { pending.assume_init_read() };
        let active=unsafe { frame(request.context) };
        reply=match request.kind {
            Query::Function=>{unsafe { world.call(function(active)).await }?;TypeReply::Unit}
            Query::Dataset=>{unsafe { world.call(dataset(active,request.temporary,request.site,request.index)).await }?;TypeReply::Unit}
            Query::SpecializeCleanup=>{unsafe { world.call(specialize_cleanup(active)).await }?;TypeReply::Unit}
            Query::Bind=>TypeReply::Bound(unsafe { world.call(bind(active,request.binding,request.source)).await }?),
            Query::ShapeArgument=>TypeReply::Scalar(unsafe { world.call(shape_argument(active,request.index)).await }?),
            Query::Family=>TypeReply::Scalar(u32::from(unsafe { world.call(family(active,request.index)).await }?)),
            Query::VariantTag=>TypeReply::Scalar(unsafe { world.call(variant_tag(active,request.index)).await }?),
            Query::Reference=>{unsafe { world.call(reference(active,request.temporary,request.site,request.index)).await }?;TypeReply::Unit}
            Query::FieldCount=>TypeReply::Extent(unsafe { world.call(field_count(active,request.index)).await }?),
            Query::RecordStride=>TypeReply::Scalar(unsafe { world.call(record_stride(active)).await }?),
        };
    }
    unsafe { walk.result.assume_init_read() }
}

pub(super) mod reference {
    use crate::*;
    use super::{super::RecordDeclaration, NativeFrames};
    use crate::{ir::layout::{Builtin,Kind},names::Bytes,syntax::wire::Optional};
    use std::{borrow::Cow,ffi::c_void,mem::MaybeUninit,ptr,sync::Arc};

    #[repr(C)]
    struct Reference {kind:Kind,wrappers:u32,resource:u32,pending_count:u32,arguments:u64,name:Bytes,known_count:Optional<u32>}
    impl Reference {
        fn of(input:&TypeName,builtin:Builtin)->Self {
            let name=builtin.canonical(&input.name).unwrap_or(&input.name);
            let (known_count,pending_count)=match input.count.as_ref() {
                None => (Optional::none(),0),
                Some(Shape::Literal(value)) => (Optional::some(*value),0),
                Some(_) => (Optional::none(),1),
            };
            Self{kind:builtin.kind,wrappers:wrappers(input),resource:u32::from(input.is_texture()||input.is_acceleration()),
                pending_count,arguments:input.arguments.len() as u64,name:Bytes::new(name),known_count}
        }
    }
    #[repr(C)]
    struct SelectedRecord { node:syntax::wire::SignatureNode,name:Bytes,declaration:*const c_void }
    #[repr(C,u32)]
    enum RecordSelection {Missing,Selected(SelectedRecord)}
    #[repr(C)]
    struct Argument {reference:*const c_void,wrappers:u32,arguments:u64,literal:Optional<u32>}
    #[repr(C)]
    struct Node {input:*const c_void,output:*mut c_void}
    #[repr(C)]
    struct ValueRequest { node:Node,index:u64 }
    #[repr(C,u32)]
    enum Need {Done,Failed,Function(Node),Value(ValueRequest),Count(*const c_void)}
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct Host {
        layout:generics::source_bind::BoundTypeLayout,
        put_count:unsafe extern "C" fn(*mut c_void,Optional<u32>),
        describe:unsafe extern "C" fn(*const c_void)->Reference,
        resource:unsafe extern "C" fn(Node),
        record:unsafe extern "C" fn(*mut c_void,*const c_void)->RecordSelection,
        argument:unsafe extern "C" fn(*const c_void,u64)->Argument,
        append_type:unsafe extern "C" fn(*mut c_void)->*mut c_void,
        append_value:unsafe extern "C" fn(*mut c_void,u32),
        append_release:unsafe extern "C" fn(*mut c_void,*mut c_void,*const c_void)->bool,
        fail:unsafe extern "C" fn(*mut c_void,u32,Bytes),
        finish:unsafe extern "C" fn(Node,Bytes),
    }
    unsafe extern "C" {
        #[link_name="bootstrap.type_reference::reference_start"]
        fn start(stack:&mut NativeFrames,node:Node,source:Reference);
        #[link_name="bootstrap.type_reference::reference_advance"]
        fn advance(stack:&mut NativeFrames,context:*mut c_void,root_record:&mut *const c_void,resolved:Optional<u32>,host:Host)->Need;
        #[link_name="bootstrap.clause_storage::traversal_stack_drop"]
        fn release_stack(stack:&mut NativeFrames);
    }
    struct ReferenceFrames(NativeFrames);
    impl Drop for ReferenceFrames {
        fn drop(&mut self) { unsafe { release_stack(&mut self.0) } }
    }
    struct Site<'world, 'a> {
        world:&'world World,source:&'a Source,span:Span,module:&'a str,imports:&'a crate::names::Imports,
        error:Option<Diagnostic>,
    }
    fn wrappers(value:&TypeName)->u32 {u32::from(value.dataset)|(u32::from(value.view)<<1)|(u32::from(value.tile)<<2)}
    unsafe extern "C" fn describe(input:*const c_void)->Reference {
        let input=unsafe{&*input.cast::<TypeName>()};
        Reference::of(input,Builtin::recognize(&input.name))
    }
    unsafe extern "C" fn resource(node:Node) {
        unsafe{*node.output.cast::<TypeName>()=(*node.input.cast::<TypeName>()).clone();}
    }
    unsafe extern "C" fn record(raw:*mut c_void,input:*const c_void)->RecordSelection {
        let site=unsafe{&mut *raw.cast::<Site<'_, '_>>()};
        let input=unsafe{&*input.cast::<TypeName>()};
        let Some((key,declaration))=site.world.resolved_record(&input.name,site.module,site.imports,input.canonical) else {
            site.error=Some(Diagnostic{source:site.source.clone(),span:site.span,code:"B031",message:format!("未知或不明确的类型 {}",input.name)});
            return RecordSelection::Missing;
        };
        RecordSelection::Selected(SelectedRecord {
            node:declaration.0.signature_node(),name:Bytes::new(key),declaration:ptr::from_ref(declaration).cast(),
        })
    }
    unsafe extern "C" fn argument(input:*const c_void,index:u64)->Argument {
        let input=unsafe{&*input.cast::<TypeName>()};
        match &input.arguments[index as usize] {
            GenericArgument::Type(value) => Argument { reference: ptr::from_ref(value).cast(),
                wrappers: wrappers(value), arguments: value.arguments.len() as u64, literal: Optional::none() },
            GenericArgument::Value(value) => {
                let literal=match value {
                    Shape::Literal(value) => Optional::some(*value),
                    _ => Optional::none(),
                };
                Argument { reference: ptr::null(), wrappers: 0, arguments: 0, literal }
            }
        }
    }
    unsafe extern "C" fn append_type(output:*mut c_void)->*mut c_void {
        let arguments=&mut unsafe{&mut *output.cast::<TypeName>()}.arguments;
        let argument=arguments.push_mut(GenericArgument::Type(TypeName::named("")));
        // GenericArgument is repr(C, u32), with the payload union after its u32 tag.
        let alignment=std::mem::align_of::<TypeName>().max(std::mem::align_of::<Shape>());
        let payload=std::mem::size_of::<u32>().next_multiple_of(alignment);
        unsafe{ptr::from_mut(argument).byte_add(payload).cast()}
    }
    unsafe extern "C" fn append_value(output:*mut c_void,value:u32) {
        unsafe{&mut *output.cast::<TypeName>()}.arguments.push(GenericArgument::Value(Shape::Literal(value)));
    }
    unsafe extern "C" fn append_release(raw:*mut c_void,output:*mut c_void,input:*const c_void)->bool {
        let site=unsafe{&mut *raw.cast::<Site<'_, '_>>()};
        let value=unsafe{&*input.cast::<TypeName>()};
        match site.world.resolved_function(value,site.module,site.imports) {
            Some((key, _))=>{
                let mut value=TypeName::named(key);
                value.canonical=true;
                unsafe{&mut *output.cast::<TypeName>()}.arguments.push(GenericArgument::Type(value));
                true
            }
            None=>{
                site.error=Some(Diagnostic{source:site.source.clone(),span:site.span,code:"B158",message:format!("未知或未导出的释放函数 {}",value.name)});
                false
            }
        }
    }
    unsafe extern "C" fn fail(raw:*mut c_void,code:u32,message:Bytes) {
        let site=unsafe{&mut *raw.cast::<Site<'_, '_>>()};
        let code=match code {
            31=>"B031",147=>"B147",148=>"B148",224=>"B224",225=>"B225",
            228=>"B228",232=>"B232",235=>"B235",238=>"B238",269=>"B269",
            _=>unreachable!(),
        };
        site.error=Some(Diagnostic{source:site.source.clone(),span:site.span,code,message:unsafe{message.text()}.into()});
    }
    unsafe extern "C" fn finish(node:Node,name:Bytes) {
        let output=unsafe{&mut *node.output.cast::<TypeName>()};
        output.name=unsafe{name.text()}.into();
        output.contracts=unsafe{&*node.input.cast::<TypeName>()}.contracts.clone();
    }
    pub(in crate::frontend) struct BoundReference<'a> {
        pub(in crate::frontend) name: TypeName,
        record: Option<&'a RecordDeclaration>,
    }

    pub(in crate::frontend) async fn bind<'world>(world:&'world World,input:&TypeName,source:&Source,span:Span,
        module:&str,imports:&crate::names::Imports,builtin:Builtin)->Result<BoundReference<'world>> {
        let mut site=Site{world,source,span,module,imports,error:None};
        let mut name=TypeName::named("");
        let mut declaration=ptr::null();
        let mut frames=ReferenceFrames(NativeFrames{records:ptr::null_mut(),length:0,capacity:0});
        let node=Node{input:ptr::from_ref(input).cast(),output:ptr::from_mut(&mut name).cast()};
        let host=Host{layout:generics::source_bind::BOUND_TYPE_LAYOUT,put_count:generics::source_bind::put_bound_count,
            describe,resource,record,argument,append_type,append_value,append_release,fail,finish};
        let mut resolved=Optional::none();
        // A child writes into its parent's final argument slot before that vector can grow again.
        unsafe{start(&mut frames.0,node,Reference::of(input,builtin));}
        loop {
            match unsafe{advance(&mut frames.0,ptr::from_mut(&mut site).cast(),&mut declaration,resolved,host)} {
                Need::Done=>return Ok(BoundReference{name,record:unsafe{declaration.cast::<RecordDeclaration>().as_ref()}}),
                Need::Failed=>return Err(site.error.unwrap()),
                Need::Function(node)=>{
                    let input=unsafe{&*node.input.cast::<TypeName>()};
                    let value=unsafe{world.call(crate::c_function::reference(world,input,source,span,module,imports)).await}?;
                    unsafe{*node.output.cast::<TypeName>()=value.into_syntax();}
                }
                Need::Value(request)=>{
                    let input=unsafe{&*request.node.input.cast::<TypeName>()};
                    let Some(value)=input.arguments[request.index as usize].borrowed_shape() else {
                        return source.fail(span,"B235","const实参需要u32编译期表达式");
                    };
                    let value=unsafe{world.call(crate::check::borrowed_shape(world,Some(value),source,span,module,imports)).await}?;
                    unsafe{append_value(request.node.output,value.unwrap());}
                }
                Need::Count(input)=>{
                    let input=unsafe{&*input.cast::<TypeName>()};
                    resolved=match unsafe{world.call(world.shape(&input.count,source,span,module,imports)).await}? {
                        Some(value)=>Optional::some(value),
                        None=>Optional::none(),
                    };
                }
            }
        }
    }

    #[repr(C)]
    struct ContractPath {
        index: u64,
        count: u64,
    }

    #[repr(u32)]
    enum PathAction { Layout, Specialize, Builtin, Length, Variant, Failed }

    #[repr(C)]
    struct PathInput { kind: Kind, wrappers: u32, builtin: u32, type_name: Bytes, field: Bytes }

    unsafe extern "C" {
        #[link_name = "bootstrap.type_reference::contract_path_start"]
        fn contract_path_start(kind: Kind, wrappers: u32, remaining: u64,
            error_context: *mut c_void, fail: unsafe extern "C" fn(*mut c_void, u32, Bytes)) -> bool;
        #[link_name = "bootstrap.type_reference::contract_path_next"]
        fn contract_path_next(path: &mut ContractPath, input: PathInput, context: *mut c_void,
            record: unsafe extern "C" fn(*mut c_void, *mut syntax::wire::SignatureNode) -> u32,
            selected: *mut syntax::wire::TypeRef,
            error_context: *mut c_void, fail: unsafe extern "C" fn(*mut c_void, u32, Bytes)) -> PathAction;
        #[link_name = "bootstrap.type_reference::contract_path_bindings"]
        fn contract_path_bindings(types: usize, values: usize, context: *mut c_void,
            add_type: unsafe extern "C" fn(*mut c_void, usize) -> u32,
            add_value: unsafe extern "C" fn(*mut c_void, usize) -> u32,
            error_context: *mut c_void, fail: unsafe extern "C" fn(*mut c_void, u32, Bytes)) -> bool;
    }

    struct PathLookup<'world, 'a> {
        world: &'world World,
        name: &'a TypeName,
        module: &'a str,
        imports: &'a crate::names::Imports,
        record: Option<&'world RecordDeclaration>,
    }

    unsafe extern "C" fn path_declaration(raw: *mut c_void, source: *mut syntax::wire::SignatureNode) -> u32 {
        let lookup = unsafe { &mut *raw.cast::<PathLookup<'_, '_>>() };
        let declaration = lookup.record.or_else(|| {
            lookup.world.resolved_record(&lookup.name.name, lookup.module, lookup.imports, false)
                .map(|(_, declaration)| declaration)
        });
        let Some(declaration) = declaration else { return 0; };
        lookup.record = Some(declaration);
        unsafe { source.write(declaration.0.signature_node()) };
        1
    }

    struct PathBindings<'a> {
        record: &'a crate::syntax::Record,
        arguments: std::vec::IntoIter<GenericArgument>,
        value: crate::generics::Bindings,
    }
    unsafe extern "C" fn bind_path_type(raw: *mut c_void, index: usize) -> u32 {
        let output = unsafe { &mut *raw.cast::<PathBindings<'_>>() };
        let Some(GenericArgument::Type(ty)) = output.arguments.next() else { return 0; };
        output.value.add_type(output.record.types().at(index).name(), ty);
        1
    }
    unsafe extern "C" fn bind_path_value(raw: *mut c_void, index: usize) -> u32 {
        let output = unsafe { &mut *raw.cast::<PathBindings<'_>>() };
        let Some(GenericArgument::Value(Shape::Literal(value))) = output.arguments.next() else { return 0; };
        output.value.add_value(output.record.values().at(index).name(), value);
        1
    }

    impl World {
        /// Resolve each selected member in the scope of its declaration before laying out the leaf.
        pub(crate) async fn output_path_type(&self, input: &TypeName, fields: &[&str], source: &Source,
            span: Span, module: &str, imports: &crate::names::Imports,
        ) -> Result<ir::Ty> {
            let mut path = ContractPath { index: 0, count: fields.len() as u64 };
            let mut input = Cow::Borrowed(input);
            let mut scope = (source, module, imports);
            loop {
                let (source, module, imports) = scope;
                let mut site = Site { world: self, source, span, module, imports, error: None };
                let builtin = Builtin::recognize(&input.name);
                let wrappers = wrappers(&input);
                if !unsafe { contract_path_start(builtin.kind, wrappers, path.count - path.index,
                    ptr::from_mut(&mut site).cast(), fail) } {
                    return Err(site.error.unwrap());
                }

                let BoundReference { name, record } =
                    unsafe { self.call(bind(self, &input, source, span, module, imports, builtin)).await }?;
                let field_index = path.index as usize;
                let field = fields.get(field_index).copied().unwrap_or_default();
                let mut lookup = PathLookup { world: self, name: &name, module, imports, record };
                let descriptor = PathInput { kind: builtin.kind, wrappers, builtin: u32::from(builtin.is_present()),
                    type_name: Bytes::new(&name.name), field: Bytes::new(field) };
                let mut selected = MaybeUninit::uninit();
                let action = unsafe { contract_path_next(&mut path, descriptor,
                    ptr::from_mut(&mut lookup).cast(), path_declaration, selected.as_mut_ptr(),
                    ptr::from_mut(&mut site).cast(), fail) };
                let declaration = match action {
                    PathAction::Specialize => lookup.record.unwrap(),
                    PathAction::Layout => return unsafe { self.call(self.ty(&name, source, span, module, imports)).await },
                    PathAction::Builtin => {
                        let ty = ir::Ty::from_builtin(builtin).unwrap();
                        let selected = fields[field_index..].iter().try_fold(Cow::Borrowed(&ty), |ty, field| {
                            crate::check::member_type_only(ty, field, source, span)
                        })?;
                        return Ok(selected.into_owned());
                    }
                    PathAction::Length => return Ok(ir::Ty::scalar(ir::Scalar::U32)),
                    PathAction::Variant => return Ok(ir::Ty::scalar(ir::Scalar::Bool)),
                    PathAction::Failed => return Err(site.error.unwrap()),
                };
                let (record, record_source, record_module, record_imports) = declaration;
                let field_type = record.child(unsafe { selected.assume_init() }.offset);
                let mut output = PathBindings {
                    record, arguments: name.arguments.into_iter(), value: crate::generics::Bindings::default(),
                };
                if !unsafe { contract_path_bindings(record.types().len(), record.values().len(),
                    ptr::from_mut(&mut output).cast(), bind_path_type, bind_path_value,
                    ptr::from_mut(&mut site).cast(), fail) } {
                    return Err(site.error.unwrap());
                }
                let bindings = Arc::new(output.value);
                scope = (record_source, record_module, record_imports);
                input = Cow::Owned(unsafe { self.call(bindings.type_name(self, &field_type, scope, span)).await }?);
            }
        }
    }
}
