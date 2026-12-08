//! B controls task binding, structured start-call rewrite and actual worker entries.
use super::Resources;
use crate::ast::Access;
use crate::ir::{self,CallArgument,CallParameter,CallParameterKind,CallTarget,FunctionBody,Inst,InstKind,Scalar,Ty,ValueCode};
use crate::optimize::{self, BlockSpan, InstructionStorage, SelectionTail};
use std::{borrow::Cow, collections::BTreeMap, ffi::c_void, ptr};
mod wire{
 use std::ffi::c_void;
 #[derive(Clone, Copy)]
 #[repr(C)]
 pub(super) struct Text {
  pub(super) data: *const u8,
  pub(super) count: usize,
 }
 impl Text {
  pub(super) fn borrowed(value: &str) -> Self {
   Self { data: value.as_ptr(), count: value.len() }
  }
  pub(super) const ABSENT: Self = Self { data: std::ptr::null(), count: 0 };
  pub(super) unsafe fn as_str<'a>(self) -> &'a str {
   unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data, self.count)) }
  }
 }
 #[derive(Clone, Copy)]
 #[repr(C)]
 pub(super) struct AddressBook {
  pub(super) rows: *mut c_void,
  pub(super) found: u32,
 }
 #[repr(C)]
 pub(super) struct BindBody { pub(super) code: super::ir::dataflow::Span, pub(super) registers: usize }
 #[repr(C)]
 pub(super) struct BindHost {
  pub(super) ir: super::ir::dataflow::Host,
  pub(super) body: unsafe extern "C" fn(*mut c_void, usize) -> BindBody,
  pub(super) rewrite: unsafe extern "C" fn(*mut c_void, usize, super::ir::dataflow::Span, Text, *mut c_void, AddressBook) -> u32,
  pub(super) publish: unsafe extern "C" fn(*mut c_void, Text, usize),
 }
 #[derive(Clone, Copy)]
 #[repr(C)]
 pub(super) struct TaskKey {
  pub(super) worker: Text,
  pub(super) input: *const super::Ty,
  pub(super) result: *const super::Ty,
  pub(super) selector: Text,
 }
 #[allow(dead_code)] // Produced by bootstrap.task_lower.
 #[repr(u32)]
 pub(super) enum StartError { Input, Worker, Address, Result }
 #[repr(C)]
 pub(super) struct CreatedTask {
  pub(super) entry: usize,
  pub(super) type_index: usize,
  pub(super) status: u32,
 }
 #[repr(C)]
 pub(super) struct StartRewrite {
  pub(super) entry: Text,
  pub(super) symbol: Text,
  pub(super) type_index: usize,
  pub(super) entry_reg: usize,
  pub(super) type_reg: usize,
  pub(super) worker_argument: usize,
  pub(super) retained_arguments: usize,
  pub(super) entry_scalar: super::Scalar,
  pub(super) type_scalar: super::Scalar,
 }
 #[repr(C)]
 pub(super) struct RewriteHost {
  pub(super) ir: super::ir::dataflow::Host,
  pub(super) block: unsafe extern "C" fn(*mut Vec<super::Inst>) -> super::BlockSpan,
  pub(super) storage: unsafe extern "C" fn(*mut super::Inst) -> super::InstructionStorage,
  pub(super) detach: unsafe extern "C" fn(*mut c_void, usize) -> super::SelectionTail,
  pub(super) keep: unsafe extern "C" fn(*mut c_void, *mut super::Inst),
  pub(super) release: unsafe extern "C" fn(super::SelectionTail),
  pub(super) same_type: unsafe extern "C" fn(*const super::Ty, *const super::Ty) -> u32,
  pub(super) create: unsafe extern "C" fn(*mut c_void, TaskKey) -> CreatedTask,
  pub(super) error: unsafe extern "C" fn(*mut c_void, StartError),
  pub(super) registers: unsafe extern "C" fn(*mut c_void) -> usize,
  pub(super) start: unsafe extern "C" fn(*mut c_void, *mut Vec<super::Inst>, *mut super::Inst, StartRewrite),
 }
 #[repr(C)]pub(super)struct EntrySpec {
  pub(super) parameters: usize,
  pub(super) inputs: usize,
  pub(super) outputs: usize,
  pub(super) result: super::ir::dataflow::Node,
  pub(super) pointer: super::ir::dataflow::Node,
  pub(super) first_type: usize,
  pub(super) fallible: u32,
 }
 #[repr(C)]pub(super)struct EntryNames {
  pub(super) frame: Text,
  pub(super) return_source: Text,
  pub(super) completion: Text,
  pub(super) owned_position: Text,
  pub(super) worker: Text,
  pub(super) selector: Text,
 }
 #[repr(C)]pub(super)struct EntryParameter {
  pub(super) ty: super::ir::dataflow::Node,
  pub(super) access: super::Access,
  pub(super) reference: u32,
 }
 #[repr(C)]pub(super)struct EntrySlot { pub(super) ty: *const super::Ty, pub(super) name: Text, pub(super) offset: u32 }
 #[allow(dead_code)] // Produced by bootstrap.task_lower.
 #[repr(u32)]pub(super)enum EntryStatus {
  Complete, MissingResult, MissingCompletion, MissingArgument, BadAddress, BadType, Unused,
 }
 #[repr(C)]pub(super)struct EntryHost {
  pub(super) ir: super::ir::dataflow::Host,
  pub(super) parameter: unsafe extern "C" fn(*mut c_void, usize) -> EntryParameter,
  pub(super) field: unsafe extern "C" fn(*mut c_void, u32, usize) -> EntrySlot,
  pub(super) valid: unsafe extern "C" fn(*mut c_void, usize, *const super::Ty, u32) -> u32,
  pub(super) publish_position: unsafe extern "C" fn(*mut c_void, usize, usize, Text),
 }
 #[repr(C)]pub(super)struct EntryCreate {
  pub(super) owner: usize,
  pub(super) status: EntryStatus,
 }
 #[repr(C)]pub(super)struct EntryProduct {
  pub(super) code: super::ir::dataflow::Span,
  pub(super) registers: super::ir::dataflow::Span,
  pub(super) inputs: super::ir::dataflow::Span,
  pub(super) parameter: super::ir::dataflow::Node,
 }
 pub(crate) struct NativeEntry(pub(super) usize);
 impl Drop for NativeEntry {
  fn drop(&mut self) {
   unsafe { release_entry(self.0) };
  }
 }
 unsafe extern "C"{
  #[link_name="bootstrap.task_lower::bind"]
  pub(super) fn bind(context: *mut c_void, root: u32, functions: usize, prefix: Text, host: BindHost) -> u32;
  #[link_name="bootstrap.task_lower::rewrite_block"]
  pub(super) fn rewrite_block(block: *mut Vec<super::Inst>, original: super::ir::dataflow::Span, context: *mut c_void, book: AddressBook, symbol: Text, bindings: *mut c_void, host: RewriteHost) -> u32;
  #[link_name="bootstrap.task_lower::emit_entry"]
  pub(super) fn emit_entry(context: *mut c_void, spec: EntrySpec, names: EntryNames, host: EntryHost) -> EntryCreate;
  #[link_name="bootstrap.task_lower::view_entry"]
  pub(super) fn view_entry(owner:usize) -> EntryProduct;
  #[link_name="bootstrap.task_lower::release_entry"]
  fn release_entry(owner:usize);
 }
}
use wire as w;
fn parameter(ty:&CallParameter)->(&Ty,Option<Access>){match &ty.kind{CallParameterKind::Value(ty)=>(ty,None),CallParameterKind::Reference{ty,access}=>(ty,Some(*access))}}
pub(crate) enum NativeFunction<'a> {
 Borrowed(&'a FunctionBody),
 Owned(Box<FunctionBody>),
 Task(String, w::NativeEntry),
}
impl NativeFunction<'_> {
 pub(crate) fn emit(self) -> Result<(String, crate::native::NativeCode), &'static str> {
  match self {
   Self::Borrowed(function) => crate::native::emit_function(function).map(|code| (function.name.clone(), code)),
   Self::Owned(function) => crate::native::emit_function(&function).map(|code| (function.name, code)),
   Self::Task(name, entry) => {
    let product = unsafe { w::view_entry(entry.0) };
    unsafe { crate::native::emit_task_entry(&name, product.code, product.registers, product.inputs, product.parameter) }
        .map(|code| (name, code))
   },
  }
 }
}

struct TaskTypes {
 original_count: usize,
 added: Vec<Ty>,
}

struct TaskBindingInput<'a, 'src> {
 root: Option<&'src ValueCode>,
 root_output: Option<ValueCode>,
 definitions: &'src [FunctionBody],
 jobs: &'a mut Vec<NativeFunction<'src>>,
 imports: &'a BTreeMap<String, Vec<u8>>,
 types: TaskTypes,
 error: Option<&'static str>,
}

pub(crate) fn prepare_functions<'src>(
 prefix: &str,
 root: Option<&'src ValueCode>,
 definitions: &'src [FunctionBody],
 imports: &BTreeMap<String, Vec<u8>>,
 resources: Option<&Resources>,
) -> Result<(Option<Cow<'src, ValueCode>>, Vec<NativeFunction<'src>>, Vec<Ty>), &'static str> {
 let mut jobs: Vec<_> = definitions.iter().map(NativeFunction::Borrowed).collect();
 let Some(resources) = resources.filter(|resources| resources.task_starts) else {
  return Ok((root.map(Cow::Borrowed), jobs, Vec::new()));
 };

 let count = jobs.len();
 let has_root = u32::from(root.is_some());
 let mut input = TaskBindingInput {
  root, root_output: None, definitions, jobs: &mut jobs, imports,
  types: TaskTypes { original_count: resources.types.len(), added: Vec::new() },
  error: None,
 };
 let host = w::BindHost { ir: ir::dataflow::HOST, body: inspect_body, rewrite: rewrite_body,
  publish: publish_task };
 unsafe { w::bind(ptr::from_mut(&mut input).cast(), has_root, count, w::Text::borrowed(prefix), host) };
 if let Some(error) = input.error { return Err(error); }
 let TaskBindingInput { root_output, types, .. } = input;
 let body = match root_output {
  Some(body) => Some(Cow::Owned(body)),
  None => root.map(Cow::Borrowed),
 };
 Ok((body, jobs, types.added))
}

unsafe extern "C" fn inspect_body(context: *mut c_void, index: usize) -> w::BindBody {
 let input = unsafe { &*context.cast::<TaskBindingInput<'_, '_>>() };
 let body = if index == usize::MAX {
  input.root.unwrap()
 } else {
  &input.definitions[index].body
 };
 w::BindBody { code: ir::dataflow::Span::slice(&body.code), registers: body.registers.len() }
}

unsafe extern "C" fn rewrite_body(context: *mut c_void, index: usize, original: ir::dataflow::Span,
 symbol: w::Text, bindings: *mut c_void, addresses: w::AddressBook) -> u32 {
 let input = unsafe { &mut *context.cast::<TaskBindingInput<'_, '_>>() };
 let result = if index == usize::MAX {
  let mut body = input.root.unwrap().clone();
  let result = bind_task_entries(&mut body, original, addresses, input.definitions, input.imports, &mut input.types, bindings, symbol);
  if result.is_ok() { input.root_output = Some(body); }
  result
 } else {
  let mut function = Box::new(input.definitions[index].clone());
  let result = bind_task_entries(&mut function.body, original, addresses, input.definitions, input.imports, &mut input.types, bindings, symbol);
  if result.is_ok() { input.jobs[index] = NativeFunction::Owned(function); }
  result
 };
 input.error = result.err();
 u32::from(input.error.is_some())
}

unsafe extern "C" fn publish_task(context: *mut c_void, name: w::Text, entry: usize) {
 let input = unsafe { &mut *context.cast::<TaskBindingInput<'_, '_>>() };
 input.jobs.push(NativeFunction::Task(unsafe { name.as_str() }.to_owned(), w::NativeEntry(entry)));
}

fn bind_task_entries(
 body: &mut ValueCode, original: ir::dataflow::Span, addresses: w::AddressBook,
 functions: &[FunctionBody], imports: &BTreeMap<String, Vec<u8>>, types: &mut TaskTypes,
 bindings: *mut c_void, symbol: w::Text,
) -> Result<(), &'static str> {
 let mut rewrite = TaskRewrite { registers: &mut body.registers, functions, imports, types, error: None };
 let host = w::RewriteHost {
  ir: ir::dataflow::HOST, block: optimize::instruction_span, storage: optimize::instruction_storage,
  detach: optimize::selection_start, keep: optimize::selection_keep, release: optimize::selection_release,
  same_type: same_task_type, create: create_binding,
  error: binding_error, registers: binding_register_count, start: rewrite_task_start,
 };
 unsafe { w::rewrite_block(&mut body.code, original, ptr::from_mut(&mut rewrite).cast(), addresses, symbol, bindings, host) };
 if let Some(error) = rewrite.error { return Err(error); }
 crate::optimize::value_code(body);
 Ok(())
}

struct TaskRewrite<'a> {
 registers: &'a mut Vec<Scalar>,
 functions: &'a [FunctionBody],
 imports: &'a BTreeMap<String, Vec<u8>>,
 types: &'a mut TaskTypes,
 error: Option<&'static str>,
}

unsafe extern "C" fn binding_register_count(context: *mut c_void) -> usize {
 unsafe { &*context.cast::<TaskRewrite<'_>>() }.registers.len()
}

unsafe extern "C" fn rewrite_task_start(
 context: *mut c_void, block: *mut Vec<Inst>, instruction: *mut Inst, patch: w::StartRewrite,
) {
 let state = unsafe { &mut *context.cast::<TaskRewrite<'_>>() };
 let block = unsafe { &mut *block };
 let mut instruction = unsafe { instruction.read() };
 let InstKind::Call(call) = &mut instruction.kind else { unsafe { std::hint::unreachable_unchecked() } };
 state.registers.extend([patch.entry_scalar, patch.type_scalar]);
 block.push(Inst::new(InstKind::FunctionAddress(patch.entry_reg, CallTarget::Defined(unsafe { patch.entry.as_str() }.to_owned()))));
 block.push(Inst::new(InstKind::Constant(patch.type_reg, patch.type_scalar, patch.type_index as u64)));
 call.arguments[patch.worker_argument] = argument(patch.entry_scalar, patch.entry_reg);
 call.arguments.truncate(patch.retained_arguments);
 call.arguments.push(argument(patch.type_scalar, patch.type_reg));
 let CallTarget::External(target) = &mut call.target else { unsafe { std::hint::unreachable_unchecked() } };
 target.symbol = unsafe { patch.symbol.as_str() }.to_owned();
 block.push(instruction);
}

#[derive(Clone, Copy)]
struct TaskKey<'a> {
 worker: &'a str,
 input: &'a Ty,
 start: &'a Ty,
 selector: Option<&'a str>,
}

impl TaskKey<'_> {
 unsafe fn borrowed<'a>(key: w::TaskKey) -> TaskKey<'a> {
  TaskKey {
   worker: unsafe { key.worker.as_str() },
   input: unsafe { &*key.input },
   start: unsafe { &*key.result },
   selector: (!key.selector.data.is_null()).then(|| unsafe { key.selector.as_str() }),
  }
 }
}

unsafe extern "C" fn same_task_type(left: *const Ty, right: *const Ty) -> u32 {
 u32::from(unsafe { *left == *right })
}

unsafe extern "C" fn create_binding(context: *mut c_void, key: w::TaskKey) -> w::CreatedTask {
 let state = unsafe { &mut *context.cast::<TaskRewrite<'_>>() };
 let key = unsafe { TaskKey::borrowed(key) };
 match new_binding(key, state.functions, state.imports, state.types) {
  Ok((entry, type_index)) => w::CreatedTask { entry, type_index, status: 0 },
  Err(error) => {
   state.error = Some(error);
   w::CreatedTask { entry: 0, type_index: 0, status: 1 }
  }
 }
}

unsafe extern "C" fn binding_error(context: *mut c_void, error: w::StartError) {
 let state = unsafe { &mut *context.cast::<TaskRewrite<'_>>() };
 state.error = Some(match error {
  w::StartError::Input => "task start needs an actual input packet",
  w::StartError::Worker => "task start needs a bound worker",
  w::StartError::Address => "missing actual task function address",
  w::StartError::Result => "missing task start result type",
 });
}

type Signature<'a>=(Cow<'a,[CallParameter]>,Option<Cow<'a,Ty>>,bool);
fn signature<'a>(worker:&str,functions:&'a[FunctionBody],imports:&BTreeMap<String,Vec<u8>>)->Result<Signature<'a>,&'static str>{
 if let Some(function)=functions.iter().find(|function|function.name==worker){
  Ok((Cow::Borrowed(&function.parameters),function.result.as_ref().map(Cow::Borrowed),function.fallible))
 }else{
  let(parameters,result,fallible)=crate::check::compiled_task_signature(imports.get(worker).ok_or("missing compiled ordinary worker contract")?)?;
  Ok((Cow::Owned(parameters),result.map(Cow::Owned),fallible))
 }
}
fn new_binding(
 key: TaskKey<'_>, functions: &[FunctionBody], imports: &BTreeMap<String, Vec<u8>>,
 types: &mut TaskTypes,
) -> Result<(usize, usize), &'static str> {
 let (parameters, result, fallible) = signature(key.worker, functions, imports)?;
 let completion = match result.as_deref() {
  Some(result) => result.task_wait_layout(),
  None => Ty::unit().task_wait_layout(),
 }.ok_or("task result layout is too large")?;
 let output = key.input.arguments.last().unwrap();
 let layout = types.added.len();
 let index = types.original_count + layout;
 types.added.extend([key.input.clone(), completion, key.start.clone()]);
 let code = task_entry(key.worker, &parameters, result.as_deref(), fallible, key.input, output, key.selector,
     index, layout, &mut types.added)?;
 Ok((code, index))
}

fn argument(scalar: Scalar, reg: usize) -> CallArgument {
 CallArgument::Value { ty: Ty::scalar(scalar), values: vec![reg], dataset_borrow: None, origin: None }
}

struct TaskEntry<'a> {
 parameters: &'a [CallParameter],
 input: &'a Ty,
 output: &'a Ty,
 layout: usize,
 layouts: &'a mut Vec<Ty>,
}

unsafe extern "C" fn entry_parameter(context: *mut c_void, index: usize) -> w::EntryParameter {
 let state = unsafe { &*context.cast::<TaskEntry<'_>>() };
 let (ty, access) = parameter(&state.parameters[index]);
 w::EntryParameter {
  ty: ir::dataflow::Node::ty(ty), access: access.unwrap_or(Access::Value), reference: u32::from(access.is_some()),
 }
}

unsafe extern "C" fn entry_field(context: *mut c_void, output: u32, index: usize) -> w::EntrySlot {
 let state = unsafe { &*context.cast::<TaskEntry<'_>>() };
 let layout = if output != 0 { state.output } else { state.input };
 let (name, offset, ty) = &layout.fields[index];
 w::EntrySlot { ty: ty.as_ref(), name: w::Text::borrowed(name), offset: *offset }
}

unsafe extern "C" fn entry_valid(context: *mut c_void, index: usize, ty: *const Ty, reference: u32) -> u32 {
 let state = unsafe { &*context.cast::<TaskEntry<'_>>() };
 let actual = unsafe { &*ty };
 u32::from(if reference != 0 {
  actual.is_address()
 } else {
  actual == parameter(&state.parameters[index]).0
 })
}

unsafe extern "C" fn publish_position(context: *mut c_void, field: usize, index: usize, name: w::Text) {
 let state = unsafe { &mut *context.cast::<TaskEntry<'_>>() };
 state.layouts[state.layout].fields[field].0 = unsafe { name.as_str() }.to_owned();
 state.layouts.push(parameter(&state.parameters[index]).0.clone());
}

fn task_entry(
 worker: &str, parameters: &[CallParameter], result: Option<&Ty>,
 fallible: bool, input: &Ty, output: &Ty, selector: Option<&str>,
 first_type: usize, layout: usize, layouts: &mut Vec<Ty>,
) -> Result<usize, &'static str> {
 let pointer = Ty::vector(Scalar::U32, 2);
 let mut state = TaskEntry { parameters, input, output, layout, layouts };
 let spec = w::EntrySpec {
  parameters: parameters.len(), inputs: input.fields.len(), outputs: output.fields.len(),
  result: result.map_or(ir::dataflow::Node::EMPTY, ir::dataflow::Node::ty),
  pointer: ir::dataflow::Node::ty(&pointer),
  first_type, fallible: u32::from(fallible),
 };
 let host = w::EntryHost {
  ir: ir::dataflow::HOST, parameter: entry_parameter, field: entry_field, valid: entry_valid, publish_position,
 };
 let names = w::EntryNames {
  frame: w::Text::borrowed("__blink_frame"),
  return_source: w::Text::borrowed(Ty::TASK_RETURN_SOURCE),
  completion: w::Text::borrowed(Ty::TASK_COMPLETION),
  owned_position: w::Text::borrowed(Ty::TASK_OWNED_REFERENCE_PREFIX),
  worker: w::Text::borrowed(worker), selector: selector.map_or(w::Text::ABSENT, w::Text::borrowed),
 };
 let product = unsafe { w::emit_entry(ptr::from_mut(&mut state).cast(), spec, names, host) };
 match product.status {
  w::EntryStatus::Complete => Ok(product.owner),
  w::EntryStatus::MissingResult => Err("missing result for task return source"),
  w::EntryStatus::MissingCompletion => Err("missing task input completion field"),
  w::EntryStatus::MissingArgument => Err("missing task argument"),
  w::EntryStatus::BadAddress => Err("task reference needs the original position address"),
  w::EntryStatus::BadType => Err("task input layout differs from the ordinary parameter"),
  w::EntryStatus::Unused => Err("unused task argument"),
 }
}
