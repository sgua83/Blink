//! B reads the one sealed syntax store and selects the instance's binding.
//! These adapters construct the existing semantic values in their native owner.
use super::*;
use crate::{frontend::ActiveTypes, syntax::{self, wire}};
use std::{ffi::c_void, mem::{self, MaybeUninit}, ptr, sync::Arc};

#[repr(C)]
#[derive(Clone, Copy)]
struct BindingCursor {
    offset: u64,
    arguments: wire::Slice,
    index: u64,
    mode: u32,
    stage: u32,
}

#[repr(u32)]
#[allow(dead_code)]
enum BindingStatus {
    Complete = 0,
    Shape = 1,
    Failed = 2,
}

#[repr(C)]
struct BindingRequest { kind: BindingStatus, reference: u64 }

#[repr(C)]
struct BindingSlot { cursor: *mut BindingCursor, depth: usize }

#[repr(C)]
struct BindingHost {
    reserve: unsafe extern "C" fn(*mut c_void, u64),
    check: unsafe extern "C" fn(*mut c_void, wire::TypeRef) -> u32,
    append_value: unsafe extern "C" fn(*mut c_void, u32),
    begin_contracts: unsafe extern "C" fn(*mut c_void, u64),
    append_predicate: unsafe extern "C" fn(*mut c_void, wire::PredicateRef, u64),
    construct: unsafe extern "C" fn(*mut c_void, wire::Text, u32, wire::Optional<u32>, u32),
    clone_actual: unsafe extern "C" fn(*mut c_void, *const c_void),
    wrap: unsafe extern "C" fn(*mut c_void, u32, u32, u32, wire::Optional<u32>),
    current: unsafe extern "C" fn(*mut c_void) -> BindingSlot,
    descend: unsafe extern "C" fn(*mut c_void) -> *mut BindingCursor,
    append_child: unsafe extern "C" fn(*mut c_void),
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_bind::type_start"]
    fn type_start(storage: wire::StorageView, offset: u64) -> BindingCursor;
    #[link_name = "bootstrap.source_bind::arguments_start"]
    fn arguments_start(arguments: wire::Slice) -> BindingCursor;
    #[link_name = "bootstrap.source_bind::bind_source"]
    fn bind_source(
        context: *mut c_void, storage: wire::StorageView, bindings: BindingView<'_>, resolved: u32, host: BindingHost,
    ) -> BindingRequest;
    #[link_name="bootstrap.source_bind::predicate"]
    fn predicate_b(source:wire::SignatureNode,bindings:BindingView<'_>,parameters:wire::Optional<u64>,
        target:*mut c_void,host:SourceContractHost);
    #[link_name="bootstrap.source_bind::runtime_contract"]
    fn runtime_contract_b(source:wire::SignatureNode,bindings:BindingView<'_>)->bool;
}

fn count(value: wire::Optional<u32>) -> Option<Shape> {
    (value.present != 0).then_some(Shape::Literal(value.value))
}

struct BindingFrame {
    cursor: MaybeUninit<BindingCursor>,
    arguments: Vec<GenericArgument>,
    contracts: Vec<ContractPredicate>,
    result: MaybeUninit<TypeName>,
}

impl BindingFrame {
    fn new(cursor: MaybeUninit<BindingCursor>) -> Self {
        Self { cursor, arguments: Vec::new(), contracts: Vec::new(), result: MaybeUninit::uninit() }
    }
}

struct SourceBinding<'a> {
    source: syntax::SourceView<'a>,
    bindings: &'a Arc<Bindings>,
    context: (&'a Source, &'a str, &'a crate::names::Imports),
    span: Span,
    frames: Vec<BindingFrame>,
    error: Option<Diagnostic>,
}

impl<'a> SourceBinding<'a> {
    fn new(
        source: syntax::SourceView<'a>, bindings: &'a Arc<Bindings>, cursor: BindingCursor,
        context: (&'a Source, &'a str, &'a crate::names::Imports), span: Span,
    ) -> Self {
        Self { source, bindings, context, span, frames: vec![BindingFrame::new(MaybeUninit::new(cursor))], error: None }
    }

    fn frame(&mut self) -> *mut BindingFrame {
        // B borrows the cursor while Rust writes the disjoint typed fields.
        unsafe { self.frames.as_mut_ptr().add(self.frames.len()-1) }
    }

    unsafe fn state<'b>(raw: *mut c_void) -> &'b mut Self { unsafe { &mut *raw.cast() } }

    unsafe extern "C" fn reserve_arguments(raw: *mut c_void, count: u64) {
        unsafe { (*Self::state(raw).frame()).arguments.reserve(count as usize); }
    }

    unsafe extern "C" fn check_type(raw: *mut c_void, reference: wire::TypeRef) -> u32 {
        let state = unsafe { Self::state(raw) };
        match state.bindings.check_type(&state.source.node(reference.offset), state.context.0, state.span) {
            Ok(()) => 1,
            Err(error) => {
                state.error = Some(error);
                0
            }
        }
    }

    unsafe extern "C" fn append_value(raw: *mut c_void, value: u32) {
        unsafe { (*Self::state(raw).frame()).arguments.push(GenericArgument::Value(Shape::Literal(value))); }
    }

    unsafe extern "C" fn begin_contracts(raw: *mut c_void, count: u64) {
        unsafe { (*Self::state(raw).frame()).contracts.reserve(count as usize); }
    }

    unsafe extern "C" fn append_predicate(raw: *mut c_void, reference: wire::PredicateRef, parameters: u64) {
        let state = unsafe { Self::state(raw) };
        let value = predicate(state.source, state.bindings.view(), reference, wire::Optional { present: 1, value: parameters });
        unsafe { (*state.frame()).contracts.push(value); }
    }

    unsafe extern "C" fn construct_type(
        raw: *mut c_void, name: wire::Text, canonical: u32, size: wire::Optional<u32>, contracts: u32,
    ) {
        let state = unsafe { Self::state(raw) };
        let name = state.source.text(name).into();
        let frame = state.frame();
        unsafe {
            let arguments = mem::take(&mut (*frame).arguments);
            let contracts = (contracts != 0).then(|| Box::new(mem::take(&mut (*frame).contracts)));
            (*frame).result.write(TypeName {
                name, canonical: canonical != 0, arguments,
                dataset: false, view: false, tile: false, count: count(size), contracts,
            });
        }
    }

    unsafe extern "C" fn clone_actual(raw: *mut c_void, actual: *const c_void) {
        unsafe { (*Self::state(raw).frame()).result.write((&*actual.cast::<TypeName>()).clone()); }
    }

    unsafe extern "C" fn wrap_type(raw: *mut c_void, dataset: u32, view: u32, tile: u32, size: wire::Optional<u32>) {
        let state = unsafe { Self::state(raw) };
        let result = unsafe { (*state.frame()).result.assume_init_mut() };
        result.dataset = dataset != 0;
        result.view = view != 0;
        result.tile = tile != 0;
        result.count = count(size);
    }

    unsafe extern "C" fn current(raw: *mut c_void) -> BindingSlot {
        let state = unsafe { Self::state(raw) };
        let depth = state.frames.len();
        BindingSlot { cursor: unsafe { (*state.frame()).cursor.as_mut_ptr() }, depth }
    }

    unsafe extern "C" fn descend(raw: *mut c_void) -> *mut BindingCursor {
        let state = unsafe { Self::state(raw) };
        state.frames.push(BindingFrame::new(MaybeUninit::uninit()));
        unsafe { (*state.frame()).cursor.as_mut_ptr() }
    }

    unsafe extern "C" fn append_child(raw: *mut c_void) {
        let state = unsafe { Self::state(raw) };
        let child = state.frames.pop().unwrap();
        let value = unsafe { child.result.assume_init() };
        unsafe { (*state.frame()).arguments.push(GenericArgument::Type(value)); }
    }

    const HOST: BindingHost = BindingHost {
        reserve: Self::reserve_arguments, check: Self::check_type, append_value: Self::append_value,
        begin_contracts: Self::begin_contracts, append_predicate: Self::append_predicate,
        construct: Self::construct_type, clone_actual: Self::clone_actual, wrap: Self::wrap_type,
        current: Self::current, descend: Self::descend, append_child: Self::append_child,
    };

    async fn bind(mut self, world: &World) -> Result<BindingFrame> {
        let mut resolved = 0;
        loop {
            let request = unsafe { bind_source(ptr::from_mut(&mut self).cast(), self.source.storage(), self.bindings.view(), resolved, Self::HOST) };
            match request.kind {
                BindingStatus::Complete => return Ok(self.frames.pop().unwrap()),
                BindingStatus::Failed => return Err(self.error.take().unwrap()),
                BindingStatus::Shape => {
                    let node = self.source.node(request.reference);
                    let (source, module, imports) = self.context;
                    resolved = unsafe {
                        world.call(world.source_shape(&node, self.bindings, source, self.span, module, imports)).await
                    }?;
                }
            }
        }
    }
}

pub(super) async fn type_name(
    bindings: &Arc<Bindings>, world: &World, source: &syntax::Type,
    context: (&Source, &str, &crate::names::Imports), span: Span,
) -> Result<TypeName> {
    let node = source.signature_node();
    let cursor = unsafe { type_start(node.storage, node.offset) };
    let work = SourceBinding::new(source.source_view(), bindings, cursor, context, span);
    let frame = unsafe { world.call(work.bind(world)).await }?;
    Ok(unsafe { frame.result.assume_init() })
}

pub(super) async fn arguments(
    bindings: &Arc<Bindings>, world: &World, arguments: &syntax::List<wire::ArgumentNode>,
    context: (&Source, &str, &crate::names::Imports), span: Span,
) -> Result<Vec<GenericArgument>> {
    let source = arguments.source_view();
    let cursor = unsafe { arguments_start(arguments.source_slice()) };
    let work = SourceBinding::new(source, bindings, cursor, context, span);
    Ok(unsafe { world.call(work.bind(world)).await }?.arguments)
}


#[repr(C)]
struct SourceContractHost {
    condition: unsafe extern "C" fn(*mut c_void, crate::codec::ConditionTag) -> crate::codec::ConditionFields,
    predicate: unsafe extern "C" fn(*mut c_void, crate::codec::PredicateTag) -> crate::codec::PredicateFields,
    text: unsafe extern "C" fn(*mut c_void, *const u8, u64),
    interval: unsafe extern "C" fn(*mut c_void) -> crate::codec::IntervalSlots,
    reserve: unsafe extern "C" fn(*mut c_void, u64),
    access: unsafe extern "C" fn(*mut c_void, u32, Access),
}

fn predicate(source:syntax::SourceView<'_>,bindings:BindingView<'_>,reference:wire::PredicateRef,
    parameters:wire::Optional<u64>)->ContractPredicate {
    unsafe extern "C" fn text(slot:*mut c_void,bytes:*const u8,count:u64){
        let bytes=unsafe{std::slice::from_raw_parts(bytes,count as usize)};
        unsafe{*slot.cast::<String>()=std::str::from_utf8_unchecked(bytes).to_owned()};
    }
    unsafe extern "C" fn reserve(slot:*mut c_void,count:u64){
        unsafe{&mut *slot.cast::<Vec<(OutputCondition,OutputCondition)>>()}.reserve(count as usize);
    }
    unsafe extern "C" fn access(slot:*mut c_void,present:u32,value:Access){
        unsafe{*slot.cast::<Option<Access>>()=(present!=0).then_some(value)};
    }
    let host=SourceContractHost{condition:crate::codec::condition_fields,predicate:crate::codec::predicate_fields,
        text,interval:crate::codec::append_interval,reserve,access};
    let mut value=ContractPredicate::Memory(None);
    unsafe{predicate_b(wire::SignatureNode{storage:source.storage(),offset:reference.offset},bindings,parameters,
        std::ptr::from_mut(&mut value).cast(),host)};
    value
}

pub(super) fn contract(contract:syntax::Contract,bindings:BindingView<'_>)->Option<FunctionContract> {
    let source=contract.source_view();
    if !unsafe{runtime_contract_b(contract.signature_node(),bindings)} {return None;}
    Some(FunctionContract{kind:contract.kind(),
        predicate:predicate(source,bindings,wire::PredicateRef{offset:contract.predicate().signature_node().offset},wire::Optional{present:0,value:0}),
        span:contract.span()})
}

#[repr(u32)]
enum NamedSetUse { Validate, Match, Enumerate }

#[allow(dead_code)] // The native B cursor produces these actions.
#[repr(u32)]
enum NamedSetNeed { Empty, Recursive, Wrapped, Bind, Done }

#[repr(C)]
struct NamedSetCursor {
    storage: wire::StorageView,
    members: wire::Slice,
    next: u64,
    usage: NamedSetUse,
    phase: u32,
    matched: u32,
}

#[repr(C)]
struct NamedSetStep { need: NamedSetNeed, matched: u32, member: wire::TypeRef }

unsafe extern "C" {
    #[link_name = "bootstrap.type_families::named_set_next"]
    fn named_set_next(cursor: &mut NamedSetCursor, active: &mut ActiveTypes, name: NameBytes) -> NamedSetStep;
    #[link_name = "bootstrap.type_families::named_set_member"]
    fn named_set_member(cursor: &mut NamedSetCursor, expected: NameBytes, actual: NameBytes) -> u32;
    #[link_name = "bootstrap.type_families::finish_named_members"]
    fn finish_named_members(count: u64, context: *mut c_void,
        name: unsafe extern "C" fn(*mut c_void, usize) -> NameBytes,
        swap: unsafe extern "C" fn(*mut c_void, usize, usize)) -> u64;
}

enum FamilyUse<'a> {
    Validate,
    Match(&'a str),
    Enumerate(&'a mut Vec<TypeArgument>),
}

unsafe extern "C" fn named_member_name(context: *mut c_void, index: usize) -> NameBytes {
    let member = unsafe { &*context.cast::<TypeArgument>().add(index) };
    NameBytes::new(&member.name)
}

unsafe extern "C" fn swap_named_member(context: *mut c_void, left: usize, right: usize) {
    let members = context.cast::<TypeArgument>();
    // The B permutation moves only initialized rows in this live vector.
    unsafe { std::ptr::swap(members.add(left), members.add(right)); }
}

impl World {
    pub(crate) async fn family_accepts(
        &self,
        family: &Option<crate::syntax::TypeFamily>,
        actual: &Ty,
        source: &Source,
        span: Span,
        module: &str,
        imports: &crate::names::Imports,
        stack: &mut ActiveTypes,
    ) -> Result<bool> {
        let Some(family) = family else { return Ok(true); };
        match family.named_set() {
            Some(name) => self.named_family(name, (source, span, module, imports), stack,
                FamilyUse::Match(&actual.name)).await,
            None => Ok(family.contains_builtin(&actual.name)),
        }
    }

    pub(crate) async fn family_arguments(
        &self,
        family: &crate::syntax::TypeFamily,
        source: &Source,
        span: Span,
        module: &str,
        imports: &crate::names::Imports,
    ) -> Result<Vec<TypeArgument>> {
        match family.named_set() {
            Some(name) => {
                let mut members = Vec::new();
                self.named_family(name, (source, span, module, imports), &mut ActiveTypes::default(), FamilyUse::Enumerate(&mut members)).await?;
                let unique = unsafe { finish_named_members(members.len() as u64,
                    members.as_mut_ptr().cast(), named_member_name, swap_named_member) };
                members.truncate(unique as usize);
                Ok(members)
            }
            None => Ok(family.builtin_names().iter().map(|name| TypeArgument {
                name: name.to_owned(), syntax: TypeName::named(name),
            }).collect()),
        }
    }

    pub(crate) async fn validate_named_family(
        &self, name: &str, context: (&Source, Span, &str, &crate::names::Imports),
    ) -> Result<()> {
        self.named_family(name, context, &mut ActiveTypes::default(), FamilyUse::Validate).await.map(|_| ())
    }

    pub(crate) async fn validate_type_set(&self, key: &str) -> Result<()> {
        unsafe { self.call(self.named_type_set(key, &mut ActiveTypes::default(), FamilyUse::Validate)).await }.map(|_| ())
    }

    async fn named_family(
        &self,
        name: &str,
        (source, span, module, imports): (&Source, Span, &str, &crate::names::Imports),
        stack: &mut ActiveTypes,
        usage: FamilyUse<'_>,
    ) -> Result<bool> {
        if let Some(inputs) = &self.build_declarations {
            inputs.borrow_mut().insert(crate::build::Declaration::TypeSetName {
                name: name.into(), module: module.into(), imports: imports.iter().map(str::to_owned).collect(),
            });
        }
        let key = self.declarations.resolve_type_set(name, module, imports)
            .ok_or_else(|| Diagnostic {
                source: source.clone(),
                span,
                code: "B233",
                message: format!("未知或不明确的类型集合 {name}"),
            })?;
        unsafe { self.call(self.named_type_set(&key, stack, usage)).await }
    }

    async fn named_type_set(
        &self, key: &str, stack: &mut ActiveTypes, mut usage: FamilyUse<'_>,
    ) -> Result<bool> {
        if let Some(inputs) = &self.build_declarations {
            inputs.borrow_mut().insert(crate::build::Declaration::TypeSet(key.into()));
        }
        let (set, source, module, imports) = &self.type_sets[key];
        let span = set.span();
        let members = set.members();
        let (mode, expected) = match &usage {
            FamilyUse::Validate => (NamedSetUse::Validate, ""),
            FamilyUse::Match(name) => (NamedSetUse::Match, *name),
            FamilyUse::Enumerate(_) => (NamedSetUse::Enumerate, ""),
        };
        let expected = NameBytes::new(expected);
        let mut cursor = NamedSetCursor { storage: members.source_view().storage(), members: members.source_slice(),
            next: 0, usage: mode, phase: 0, matched: 0 };
        let identity = NameBytes::new(key);
        let mut bindings = None;
        loop {
            let step = unsafe { named_set_next(&mut cursor, stack, identity) };
            match step.need {
                NamedSetNeed::Empty => return source.fail(span, "B233", "类型集合至少需要一个具体成员类型"),
                NamedSetNeed::Recursive => return source.fail(span, "B233", format!("类型集合与记录约束递归引用 {key}")),
                NamedSetNeed::Wrapped => return source.fail(span, "B233", "类型集合成员必须是普通值类型，不能直接是资源包装"),
                NamedSetNeed::Bind => {
                    let member = set.child(step.member.offset);
                    let bindings = bindings.get_or_insert_with(|| std::sync::Arc::new(crate::generics::Bindings::default()));
                    let member = unsafe { self.call(bindings.type_name(self, &member, (source, module, imports), span)).await }?;
                    let ty = unsafe { self.call(self.ty_inner(&member, source, span, module, imports, stack)).await }?;
                    if unsafe { named_set_member(&mut cursor, expected, NameBytes::new(&ty.name)) } != 0 {
                        let FamilyUse::Enumerate(output) = &mut usage else { unreachable!() };
                        let syntax = ty.syntax();
                        output.push(TypeArgument { name: ty.name, syntax });
                    }
                }
                NamedSetNeed::Done => return Ok(step.matched != 0),
            }
        }
    }
}

impl crate::Declarations {
    pub(crate) fn resolve_type_set(&self, name: &str, module: &str, imports: &crate::names::Imports) -> Option<String> {
        self.type_sets.resolve(name, module, imports).unique()
    }
}
