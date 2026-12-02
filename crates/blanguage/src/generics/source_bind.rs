//! B reads the one sealed syntax store and selects the instance's binding.
//! These adapters construct the existing semantic values in their native owner.
use super::*;
use crate::syntax::{self, wire};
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
struct BindingSlot { cursor: BindingCursor, depth: usize }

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
    save: unsafe extern "C" fn(*mut c_void, BindingCursor),
    descend: unsafe extern "C" fn(*mut c_void, BindingCursor),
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
    #[link_name="bootstrap.source_bind::condition"]
    fn condition_b(source:wire::SignatureNode,bindings:BindingView<'_>,parameters:wire::Optional<u64>,output:u32,context:*mut c_void,
        construct:unsafe extern "C" fn(*mut c_void,wire::ConditionNode));
    #[link_name="bootstrap.source_bind::predicate"]
    fn predicate_b(source:wire::SignatureNode,parameters:wire::Optional<u64>,context:*mut c_void,
        reserve:unsafe extern "C" fn(*mut c_void,u64),
        append_interval:unsafe extern "C" fn(*mut c_void,wire::ConditionRef,wire::ConditionRef),
        construct:unsafe extern "C" fn(*mut c_void,wire::PredicateNode,u32));
    #[link_name="bootstrap.source_bind::runtime_contract"]
    fn runtime_contract_b(source:wire::SignatureNode,bindings:BindingView<'_>)->bool;
}

fn count(value: wire::Optional<u32>) -> Option<Shape> {
    (value.present != 0).then_some(Shape::Literal(value.value))
}

struct BindingFrame {
    cursor: BindingCursor,
    arguments: Vec<GenericArgument>,
    contracts: Vec<ContractPredicate>,
    result: MaybeUninit<TypeName>,
}

impl BindingFrame {
    fn new(cursor: BindingCursor) -> Self {
        Self { cursor, arguments: Vec::new(), contracts: Vec::new(), result: MaybeUninit::uninit() }
    }
}

struct SourceBinding<'a> {
    source: syntax::SourceView<'a>,
    bindings: &'a Arc<Bindings>,
    context: (&'a Source, &'a str, &'a [String]),
    span: Span,
    frames: Vec<BindingFrame>,
    error: Option<Diagnostic>,
}

impl<'a> SourceBinding<'a> {
    fn new(
        source: syntax::SourceView<'a>, bindings: &'a Arc<Bindings>, cursor: BindingCursor,
        context: (&'a Source, &'a str, &'a [String]), span: Span,
    ) -> Self {
        Self { source, bindings, context, span, frames: vec![BindingFrame::new(cursor)], error: None }
    }

    fn frame(&mut self) -> &mut BindingFrame { self.frames.last_mut().unwrap() }

    unsafe fn state<'b>(raw: *mut c_void) -> &'b mut Self { unsafe { &mut *raw.cast() } }

    unsafe extern "C" fn reserve_arguments(raw: *mut c_void, count: u64) {
        unsafe { Self::state(raw) }.frame().arguments.reserve(count as usize);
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
        unsafe { Self::state(raw) }.frame().arguments.push(GenericArgument::Value(Shape::Literal(value)));
    }

    unsafe extern "C" fn begin_contracts(raw: *mut c_void, count: u64) {
        unsafe { Self::state(raw) }.frame().contracts.reserve(count as usize);
    }

    unsafe extern "C" fn append_predicate(raw: *mut c_void, reference: wire::PredicateRef, parameters: u64) {
        let state = unsafe { Self::state(raw) };
        let value = predicate(state.source, state.bindings.view(), reference, wire::Optional { present: 1, value: parameters });
        state.frame().contracts.push(value);
    }

    unsafe extern "C" fn construct_type(
        raw: *mut c_void, name: wire::Text, canonical: u32, size: wire::Optional<u32>, contracts: u32,
    ) {
        let state = unsafe { Self::state(raw) };
        let name = state.source.text(name).into();
        let frame = state.frame();
        frame.result.write(TypeName {
            name, canonical: canonical != 0, arguments: mem::take(&mut frame.arguments),
            dataset: false, view: false, tile: false, count: count(size),
            contracts: (contracts != 0).then(|| Box::new(mem::take(&mut frame.contracts))),
        });
    }

    unsafe extern "C" fn clone_actual(raw: *mut c_void, actual: *const c_void) {
        unsafe { Self::state(raw) }.frame().result.write(unsafe { &*actual.cast::<TypeName>() }.clone());
    }

    unsafe extern "C" fn wrap_type(raw: *mut c_void, dataset: u32, view: u32, tile: u32, size: wire::Optional<u32>) {
        let state = unsafe { Self::state(raw) };
        let result = unsafe { state.frame().result.assume_init_mut() };
        result.dataset = dataset != 0;
        result.view = view != 0;
        result.tile = tile != 0;
        result.count = count(size);
    }

    unsafe extern "C" fn current(raw: *mut c_void) -> BindingSlot {
        let state = unsafe { Self::state(raw) };
        let depth = state.frames.len();
        BindingSlot { cursor: state.frame().cursor, depth }
    }

    unsafe extern "C" fn save(raw: *mut c_void, cursor: BindingCursor) {
        unsafe { Self::state(raw) }.frame().cursor = cursor;
    }

    unsafe extern "C" fn descend(raw: *mut c_void, cursor: BindingCursor) {
        unsafe { Self::state(raw) }.frames.push(BindingFrame::new(cursor));
    }

    unsafe extern "C" fn append_child(raw: *mut c_void) {
        let state = unsafe { Self::state(raw) };
        let child = state.frames.pop().unwrap();
        let value = unsafe { child.result.assume_init() };
        state.frame().arguments.push(GenericArgument::Type(value));
    }

    const HOST: BindingHost = BindingHost {
        reserve: Self::reserve_arguments, check: Self::check_type, append_value: Self::append_value,
        begin_contracts: Self::begin_contracts, append_predicate: Self::append_predicate,
        construct: Self::construct_type, clone_actual: Self::clone_actual, wrap: Self::wrap_type,
        current: Self::current, save: Self::save, descend: Self::descend, append_child: Self::append_child,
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
    context: (&Source, &str, &[String]), span: Span,
) -> Result<TypeName> {
    let node = source.signature_node();
    let cursor = unsafe { type_start(node.storage, node.offset) };
    let work = SourceBinding::new(source.source_view(), bindings, cursor, context, span);
    let frame = unsafe { world.call(work.bind(world)).await }?;
    Ok(unsafe { frame.result.assume_init() })
}

pub(super) async fn arguments(
    bindings: &Arc<Bindings>, world: &World, arguments: &syntax::List<wire::ArgumentNode>,
    context: (&Source, &str, &[String]), span: Span,
) -> Result<Vec<GenericArgument>> {
    let source = arguments.source_view();
    let cursor = unsafe { arguments_start(arguments.source_slice()) };
    let work = SourceBinding::new(source, bindings, cursor, context, span);
    Ok(unsafe { world.call(work.bind(world)).await }?.arguments)
}

struct ConditionFrame<'a> {
    source:syntax::SourceView<'a>,bindings:BindingView<'a>,
    parameters:wire::Optional<u64>,output:u32,result:MaybeUninit<OutputCondition>,
}
unsafe extern "C" fn construct_condition(raw:*mut c_void,node:wire::ConditionNode) {
    let f=unsafe{&mut *raw.cast::<ConditionFrame<'_>>()};
    // The descriptor is selected by B. Native construction lends each actual
    // child destination back to the same B binder; no Rust source walk remains.
    let child=|reference:wire::ConditionRef|condition(f.source,f.bindings,reference,f.parameters,f.output);
    let text=|value|f.source.text(value).to_owned();
    let value=match node {
        wire::ConditionNode::Name(v)=>OutputCondition::Name(text(v)),
        wire::ConditionNode::Number(v)=>OutputCondition::Number(text(v)),
        wire::ConditionNode::Bool(v)=>OutputCondition::Bool(v!=0),
        wire::ConditionNode::StaticU32(v)=>OutputCondition::StaticU32(v),
        wire::ConditionNode::Member(v)=>OutputCondition::Member(Box::new(child(v.base)),text(v.field)),
        wire::ConditionNode::Unary(v)=>OutputCondition::Unary(text(v.operation),Box::new(child(v.value))),
        wire::ConditionNode::Binary(v)=>OutputCondition::Binary(text(v.operation),Box::new(child(v.left)),Box::new(child(v.right))),
    };
    f.result.write(value);
}
fn condition(source:syntax::SourceView<'_>,bindings:BindingView<'_>,reference:wire::ConditionRef,
    parameters:wire::Optional<u64>,output:u32)->OutputCondition {
    let mut frame=ConditionFrame{source,bindings,parameters,output,result:MaybeUninit::uninit()};
    unsafe{condition_b(wire::SignatureNode{storage:source.storage(),offset:reference.offset},bindings,parameters,output,
        (&mut frame as *mut ConditionFrame<'_>).cast(),construct_condition);
        frame.result.assume_init()}
}
struct PredicateFrame<'a> {
    source:syntax::SourceView<'a>,bindings:BindingView<'a>,parameters:wire::Optional<u64>,
    intervals:Vec<(OutputCondition,OutputCondition)>,result:MaybeUninit<ContractPredicate>,
}
unsafe extern "C" fn reserve_intervals(raw:*mut c_void,count:u64) {
    unsafe{&mut *raw.cast::<PredicateFrame<'_>>()}.intervals.reserve(count as usize);
}
unsafe extern "C" fn append_interval(raw:*mut c_void,lower:wire::ConditionRef,upper:wire::ConditionRef) {
    let f=unsafe{&mut *raw.cast::<PredicateFrame<'_>>()};
    f.intervals.push((condition(f.source,f.bindings,lower,f.parameters,0),condition(f.source,f.bindings,upper,f.parameters,0)));
}
unsafe extern "C" fn construct_predicate(raw:*mut c_void,node:wire::PredicateNode,output:u32) {
    let f=unsafe{&mut *raw.cast::<PredicateFrame<'_>>()};
    let text=|value|f.source.text(value).to_owned();
    let child=|reference|condition(f.source,f.bindings,reference,f.parameters,output);
    let value=match node {
        wire::PredicateNode::Prefix(v)=>ContractPredicate::Prefix{data:text(v.data),count:text(v.count),field:text(v.field)},
        wire::PredicateNode::Nonzero(v)=>ContractPredicate::Nonzero(text(v)),
        wire::PredicateNode::Nonempty(v)=>ContractPredicate::Nonempty(text(v)),
        wire::PredicateNode::Contiguous(v)=>ContractPredicate::Contiguous(text(v)),
        wire::PredicateNode::Memory(v)=>ContractPredicate::Memory((v.present!=0).then_some(v.value)),
        wire::PredicateNode::Index(v)=>ContractPredicate::Index{value:text(v.value),resource:text(v.resource)},
        wire::PredicateNode::Range(v)=>ContractPredicate::Range{value:text(v.value),intervals:mem::take(&mut f.intervals)},
        wire::PredicateNode::SameLength(v)=>ContractPredicate::SameLength{left:text(v.left),right:text(v.right)},
        wire::PredicateNode::Initialized(v)=>ContractPredicate::Initialized{value:text(v.value),condition:child(v.condition)},
        wire::PredicateNode::Cleanup(v)=>ContractPredicate::Cleanup{value:text(v.value),condition:child(v.condition)},
    };
    f.result.write(value);
}
fn predicate(source:syntax::SourceView<'_>,bindings:BindingView<'_>,reference:wire::PredicateRef,
    parameters:wire::Optional<u64>)->ContractPredicate {
    let mut frame=PredicateFrame{source,bindings,parameters,intervals:Vec::new(),result:MaybeUninit::uninit()};
    unsafe{predicate_b(wire::SignatureNode{storage:source.storage(),offset:reference.offset},parameters,
        (&mut frame as *mut PredicateFrame<'_>).cast(),reserve_intervals,append_interval,construct_predicate);
        frame.result.assume_init()}
}
pub(super) fn contract(contract:syntax::Contract,bindings:BindingView<'_>)->Option<FunctionContract> {
    let source=contract.source_view();
    if !unsafe{runtime_contract_b(contract.signature_node(),bindings)} {return None;}
    Some(FunctionContract{kind:contract.kind(),
        predicate:predicate(source,bindings,wire::PredicateRef{offset:contract.predicate().signature_node().offset},wire::Optional{present:0,value:0}),
        span:contract.span()})
}
