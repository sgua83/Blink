//! Physical owners and constructors for B's native failure IR lowering.
use super::{FailureContext, FailureContinuation, FailureScope, Module, World, Result};
use crate::names::Bytes;
use crate::check::application;
use crate::ir::{BinaryOp, CallArgument, Comparison, GeneratedOrigin, Inst, InstKind, Reg, Scalar, SourceSite, Ty, ValueCode};
use crate::ir::dataflow::{self, Host, Span};
use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void, ptr, sync::Arc};

#[derive(Clone, Copy)]
#[repr(C)]
struct Word { present: u32, value: usize }
#[derive(Clone, Copy)]
#[repr(C)]
struct EffectRead {
    known: *const BTreeSet<String>,
    ir: Host,
    contains: unsafe extern "C-unwind" fn(*const BTreeSet<String>, Bytes) -> u32,
}

unsafe extern "C-unwind" fn contains_effect(known: *const BTreeSet<String>, name: Bytes) -> u32 {
    // A defined target lends the bytes of its original String.
    let name = unsafe { name.text() };
    u32::from(unsafe { &*known }.contains(name))
}

#[repr(C)]
struct LowerNode {
    present: u32, kind: u32, source: *mut Inst,
    first: *mut Vec<Inst>, second: *mut Vec<Inst>, body: Span, slot: usize,
    error: Word, error_slot: *mut Option<Reg>,
    continuation: u32, payload: *mut c_void,
}
#[derive(Clone, Copy)]
#[repr(C)]
struct LowerHost {
    effects: EffectRead,
    next: unsafe extern "C-unwind" fn(*mut c_void) -> LowerNode,
    reg: unsafe extern "C-unwind" fn(*mut c_void, u32) -> Reg,
    capture: unsafe extern "C-unwind" fn(*mut c_void, *const Inst, *mut c_void, u32),
    set_error: unsafe extern "C-unwind" fn(*mut Option<Reg>, Reg),
    original: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>),
    cleanup_body: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, *mut Vec<Inst>),
    cleanup_scope: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, *mut Vec<Inst>),
    runtime: Bytes,
    registers: unsafe extern "C-unwind" fn(*const c_void) -> usize,
    replace: unsafe extern "C-unwind" fn(*mut Inst, Reg, u32),
    constant: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg, u64),
    load: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg, usize),
    store: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, usize, Reg),
    compare: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg, Reg, Reg),
    raise: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg),
    join: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg, Reg, Reg),
    finish_if: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg, *mut Vec<Inst>, *mut Vec<Inst>),
}
#[repr(C)]
struct FailureBlock {
    owner: *mut c_void,
    output: *mut Vec<Inst>,
    yes: *mut Vec<Inst>,
    no: *mut Vec<Inst>,
    joined: *mut Vec<Inst>,
    unjoined: *mut Vec<Inst>,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct WalkHost {
    lower: LowerHost,
    state: *mut c_void,
    bytes: usize,
    alignment: usize,
    open: unsafe extern "C-unwind" fn(*mut c_void, *mut c_void, *mut Vec<Inst>) -> FailureBlock,
    close: unsafe extern "C-unwind" fn(*mut c_void, u32),
}

#[repr(C)]
struct FailureAction {
    block: *mut c_void,
    output: *mut Vec<Inst>,
    flags: u32,
    existing: u32,
    error: Reg,
    slot: usize,
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.ir_failure::start_failure_walk"]
    fn start_failure_walk(input: *mut Vec<Inst>, host: WalkHost) -> *mut c_void;
    #[link_name = "bootstrap.ir_failure::run_failure_walk"]
    fn run_failure_walk(current: &mut *mut c_void, host: WalkHost) -> FailureAction;
    #[link_name = "bootstrap.ir_failure::release_failure_walk"]
    fn release_failure_walk(current: *mut c_void, host: WalkHost);
}

struct Walk { current: *mut c_void, host: WalkHost }
impl Drop for Walk {
    fn drop(&mut self) { unsafe { release_failure_walk(self.current, self.host) }; }
}

struct State<'b, 'c, 'm> {
    registers: &'b mut Vec<Scalar>,
    locals: &'b mut BTreeMap<usize, Ty>,
    context: Option<FailureContext<'c>>,
    module: Option<&'m mut Module>,
}

struct Origin { site: Option<Arc<SourceSite>>, generated: Option<Arc<GeneratedOrigin>> }
struct Block<'b, 'c, 'm> {
    state: *mut State<'b, 'c, 'm>,
    input: std::vec::IntoIter<Inst>,
    destination: *mut Vec<Inst>,
    current: Option<Inst>,
    origin: Option<Origin>,
    scope: Option<Box<FailureScope>>,
    output: Vec<Inst>,
    arms: [Vec<Inst>; 4],
}

unsafe extern "C-unwind" fn open(slot: *mut c_void, state: *mut c_void, code: *mut Vec<Inst>) -> FailureBlock {
    let block = slot.cast::<Block<'_, '_, '_>>();
    unsafe {
        block.write(Block {
            state: state.cast(), input: std::mem::take(&mut *code).into_iter(), destination: code,
            current: None, origin: None, scope: None, output: Vec::new(), arms: Default::default(),
        });
        let arms = (&raw mut (*block).arms).cast::<Vec<Inst>>();
        FailureBlock {
            owner: slot, output: &raw mut (*block).output,
            yes: arms, no: arms.add(1), joined: arms.add(2), unjoined: arms.add(3),
        }
    }
}

unsafe extern "C-unwind" fn close(block: *mut c_void, publish: u32) {
    let block = block.cast::<Block<'_, '_, '_>>();
    unsafe {
        if publish != 0 {
            *(*block).destination = std::mem::take(&mut (*block).output);
        }
        ptr::drop_in_place(block);
    }
}

fn host(known: &BTreeSet<String>) -> LowerHost {
    LowerHost {
        effects: EffectRead { known, ir: dataflow::HOST, contains: contains_effect },
        next, reg, capture, set_error, original, cleanup_body, cleanup_scope,
        runtime: Bytes::new(crate::application::RUNTIME_LIBRARY), registers, replace: replace_read,
        constant, load, store, compare, raise, join, finish_if,
    }
}
pub(super) async fn run(world: &World, body: &mut ValueCode, context: Option<FailureContext<'_>>, known: &BTreeSet<String>, module: Option<&mut Module>) -> Result<(bool,bool)> {
    let mut state = State { registers: &mut body.registers, locals: &mut body.locals, context, module };
    let host = WalkHost {
        lower: host(known), state: ptr::from_mut(&mut state).cast(),
        bytes: size_of::<Block<'_, '_, '_>>(), alignment: align_of::<Block<'_, '_, '_>>(), open, close,
    };
    let mut walk = Walk { current: unsafe { start_failure_walk(&mut body.code, host) }, host };
    loop {
        let action = unsafe { run_failure_walk(&mut walk.current, walk.host) };
        if action.block.is_null() {
            return Ok((action.flags & 1 != 0, action.flags & 2 != 0));
        }
        let scope = unsafe { (*action.block.cast::<Block<'_, '_, '_>>()).scope.take().unwrap() };
        let state = unsafe { &mut *host.state.cast::<State<'_, '_, '_>>() };
        let code = unsafe { world.call(super::failure_scope(world, *scope, action.error,
            state.registers, state.locals, state.context.as_mut().unwrap(),
            state.module.as_deref_mut().unwrap(), (action.existing != 0).then_some(action.slot))).await }?;
        unsafe { *action.output = code; }
    }
}

unsafe extern "C-unwind" fn next(context: *mut c_void) -> LowerNode {
    let owner=unsafe { &mut *context.cast::<Block<'_, '_, '_>>() };
    owner.origin=None; owner.scope=None; owner.current=owner.input.next();
    let mut node=LowerNode {
        present: 0, kind: 0, source: ptr::null_mut(), first: ptr::null_mut(), second: ptr::null_mut(),
        body: Span::EMPTY, slot: 0, error: Word { present: 0, value: 0 },
        error_slot: ptr::null_mut(), continuation: 0, payload: ptr::null_mut(),
    };
    if let Some(instruction)=owner.current.as_mut() {
        node.present=1; node.source=ptr::from_mut(instruction);
        match &mut instruction.kind {
            InstKind::Cleanup { slot, body, failure } => {
                node.kind=1; node.slot=*slot; node.body=Span::mutable(body); node.first=ptr::from_mut(body);
                node.continuation=if failure.is_some() {2} else {0}; node.payload=ptr::from_mut(failure).cast();
            }
            InstKind::Call(call) => {
                node.kind=2; node.error=Word { present: u32::from(call.error.is_some()), value: call.error.unwrap_or(0) };
                node.error_slot=ptr::from_mut(&mut call.error); node.payload=ptr::from_mut(&mut call.failure).cast();
                node.continuation=match &call.failure {
                    None => 0, Some(FailureContinuation::Return) => 1,
                    Some(FailureContinuation::Scope(_)) => 2,
                    Some(FailureContinuation::Cleanup(slot)) => { node.slot=*slot; 3 }
                };
            }
            InstKind::Scope(body) => { node.kind=3; node.first=ptr::from_mut(body); }
            InstKind::If { yes, no, .. } => { node.kind=4; node.first=ptr::from_mut(yes); node.second=ptr::from_mut(no); }
            InstKind::Loop { condition, body, .. } => { node.kind=5; node.first=ptr::from_mut(condition); node.second=ptr::from_mut(body); }
            _ => {}
        }
    }
    node
}
unsafe extern "C-unwind" fn reg(context: *mut c_void, boolean: u32) -> Reg {
    let state=unsafe { &mut *(*context.cast::<Block<'_, '_, '_>>()).state };
    let result=state.registers.len();state.registers.push(if boolean!=0 {Scalar::Bool} else {Scalar::U64});result
}
unsafe extern "C-unwind" fn capture(context: *mut c_void, source: *const Inst, payload: *mut c_void, cleanup: u32) {
    let source=unsafe { &*source };
    let origin=Origin { site: source.source_site.clone(), generated: source.generated_origin.clone() };
    let scope=if cleanup!=0 {
        unsafe { (&mut *payload.cast::<Option<Box<FailureScope>>>()).take() }
    } else {
        match unsafe { (&mut *payload.cast::<Option<FailureContinuation>>()).take() } {
            Some(FailureContinuation::Scope(scope)) => Some(scope), _ => None,
        }
    };
    unsafe { (*context.cast::<Block<'_, '_, '_>>()).origin=Some(origin);(*context.cast::<Block<'_, '_, '_>>()).scope=scope; }
}
unsafe extern "C-unwind" fn set_error(slot: *mut Option<Reg>, value: Reg) { unsafe { *slot=Some(value); } }
unsafe extern "C-unwind" fn original(context: *mut c_void, output: *mut Vec<Inst>) {
    let instruction=unsafe { (*context.cast::<Block<'_, '_, '_>>()).current.take().unwrap() };
    unsafe { (&mut *output).push(instruction); }
}
fn generated(context: *mut c_void, kind: InstKind) -> Inst {
    let origin=unsafe { (&*context.cast::<Block<'_, '_, '_>>()).origin.as_ref().unwrap() };
    Inst { source_site: origin.site.clone(), generated_origin: origin.generated.clone(), ..Inst::new(kind) }
}
unsafe extern "C-unwind" fn cleanup_body(context: *mut c_void, output: *mut Vec<Inst>, body: *mut Vec<Inst>) {
    let code=unsafe { std::mem::take(&mut *body) };
    let instruction=generated(context,InstKind::Scope(code));unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn cleanup_scope(context: *mut c_void, output: *mut Vec<Inst>, body: *mut Vec<Inst>) {
    let code=unsafe { std::mem::take(&mut *body) };
    let mut instruction=unsafe { (*context.cast::<Block<'_, '_, '_>>()).current.take().unwrap() };
    instruction.kind=InstKind::Scope(code);unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn constant(context: *mut c_void, output: *mut Vec<Inst>, dst: Reg, value: u64) {
    let instruction=generated(context,InstKind::Constant(dst,Scalar::U64,value));unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn load(context: *mut c_void, output: *mut Vec<Inst>, dst: Reg, slot: usize) {
    let instruction=generated(context,InstKind::LoadLocal(dst,slot));unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn store(context: *mut c_void, output: *mut Vec<Inst>, slot: usize, value: Reg) {
    let instruction=generated(context,InstKind::StoreLocal(slot,value));unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn compare(context: *mut c_void, output: *mut Vec<Inst>, dst: Reg, a: Reg, b: Reg) {
    let instruction=generated(context,InstKind::Binary { dst, op: BinaryOp::Compare(Comparison::NotEqual), a, b });unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn raise(context: *mut c_void, output: *mut Vec<Inst>, error: Reg) {
    let instruction=generated(context,InstKind::Raise(error));unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn join(context: *mut c_void, output: *mut Vec<Inst>, dst: Reg, previous: Reg, error: Reg) {
    let ty=Ty::scalar(Scalar::U64);
    let argument=|value|CallArgument::Value { origin: None, dataset_borrow: None, ty: ty.clone(), values: vec![value] };
    let call=application::runtime_call("error_join",vec![argument(previous),argument(error)],Some(ty),vec![dst],None,None);
    let instruction=generated(context,call.kind);unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn finish_if(context: *mut c_void, output: *mut Vec<Inst>, condition: Reg, yes: *mut Vec<Inst>, no: *mut Vec<Inst>) {
    let yes=unsafe { std::mem::take(&mut *yes) };let no=unsafe { std::mem::take(&mut *no) };
    let instruction=generated(context,InstKind::If { condition, yes, no });unsafe { (&mut *output).push(instruction); }
}
unsafe extern "C-unwind" fn registers(context: *const c_void) -> usize {
    let block = unsafe { &*context.cast::<Block<'_, '_, '_>>() };
    unsafe { (&*block.state).registers.len() }
}
unsafe extern "C-unwind" fn replace_read(source: *mut Inst, reg: Reg, boolean: u32) {
    unsafe { (*source).kind=InstKind::Constant(reg,if boolean!=0 {Scalar::Bool} else {Scalar::U64},0); }
}
