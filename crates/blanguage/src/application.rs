//! Windows x64 应用编译为 COFF 目标文件；PE 链接由独立 linker 模块负责。
pub(crate) use crate::resource::RUNTIME_LIBRARY;
use crate::{
    ast::{Access, Target},
    ir::{self, CallArgument, CallParameter, CallParameterKind, CallTarget, FunctionBody, Inst, InstKind, Program, Scalar, Ty, ValueCode},
    optimize::{self, BlockSpan, InstructionStorage, SelectionTail},
    object::{self, Kind, Object},
};
use std::{borrow::Cow, collections::BTreeMap, ffi::c_void, path::Path, ptr, sync::Arc};
pub struct Application {
    pub(crate) compiler: crate::Compiler,
    pub(crate) name: String,
    pub(crate) body: ValueCode,
    pub(crate) functions: Vec<crate::ir::FunctionBody>,
    pub(crate) imports: std::collections::BTreeMap<String, Vec<u8>>,
    pub(crate) resources: Option<Resources>,
}
#[derive(Clone, Debug, Default)]
pub(crate) struct Resources {
    pub types: Vec<Ty>,
    pub programs: Vec<(Target, Program)>,
    pub completions: Vec<Vec<ElementCompletion>>,
    pub task_starts: bool,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ElementCompletion {
    pub offset: u32,
    pub intervals: Vec<CompletionInterval>,
    pub known_bits: (u64, u64),
    pub limits: Vec<CompletionLimit>,
}
#[repr(C)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct CompletionInterval { pub lower: u64, pub upper: u64 }
#[repr(C)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct CompletionLimit { pub parameter: usize, pub distance: u32 }
impl Application {
    pub fn name(&self) -> &str {
        &self.name
    }
    pub fn compile(&self) -> Result<Object, Box<dyn std::error::Error>> {
        self.compiler.execute(|worker| self.compile_in(worker).map_err(|error| error.to_string()))
            .map_err(|error| std::io::Error::other(error.to_string()).into())
    }
    pub(crate) fn compile_in(
        &self, worker: &crate::compiler::Worker,
    ) -> object::Result<Object> {
        Unit {
            name: &self.name,
            kind: UnitKind::Application(&self.body),
            functions: &self.functions,
            imports: Cow::Borrowed(&self.imports),
            resources: self.resources.as_ref(),
        }.compile(worker)
    }
    pub fn write_object(&self, path: &Path) -> Result<(), Box<dyn std::error::Error>> {
        self.compile()?.write(path)
    }
}

pub(crate) enum UnitKind<'a> {
    Application(&'a ValueCode),
    Module {
        interface: &'a Arc<str>,
        requirements: &'a Arc<BTreeMap<String, crate::module::Requirement>>,
        exports: &'a crate::module::ContractTable,
    },
}

pub(crate) struct Unit<'a> {
    pub(crate) name: &'a str,
    pub(crate) kind: UnitKind<'a>,
    pub(crate) functions: &'a [crate::ir::FunctionBody],
    pub(crate) imports: Cow<'a, BTreeMap<String, Vec<u8>>>,
    pub(crate) resources: Option<&'a Resources>,
}

impl Unit<'_> {
    pub(crate) fn compile(
        self, worker: &crate::compiler::Worker,
    ) -> object::Result<Object> {
        let root = match &self.kind {
            UnitKind::Application(body) => Some(*body),
            UnitKind::Module { .. } => None,
        };
        let prefix = resource_prefix(self.name);
        let (body, ordinary, task_types) = prepare_functions(
            &prefix, root, self.functions, &self.imports, self.resources,
        ).map_err(std::io::Error::other)?;
        let mut resource_code = Vec::new();
        let crate::resource::UnitCode { root: main, mut functions, resources } = crate::resource::compile_unit(
            self.resources, &task_types, body.as_deref(), ordinary, worker, |entry| {
                let index = resource_code.len();
                resource_code.push((factory::range_name(&prefix, index), entry));
                index
            },
        )?;
        let compiled_resources = resources.map(|(resources, image)| {
            let types = u32::try_from(resources.types.len() + task_types.len())?;
            let factory = factory::ResourceFactory::new(&prefix, types, resources.programs.len().try_into()?, image, false);
            let archive = factory::wrappers(&factory, resources, main.is_some(), resources.task_starts)?;
            Ok::<_, Box<dyn std::error::Error>>((archive, factory))
        }).transpose()?;
        let factory_entry_count = resource_code.len();
        functions.extend(resource_code);
        let emitted = match main {
            Some(main) => object::application_code(
                main, functions, factory_entry_count, &self.imports, &prefix, self.name,
            ),
            None => object::module_code(functions, factory_entry_count, &self.imports, &prefix),
        }?;
        let symbol = |name: &str, contract| {
            let (section, value) = emitted.positions[name];
            object::Symbol {
                definition: object::Definition { name: name.into(), section, value, function: true },
                contract,
            }
        };
        let stack_bytes = emitted.stack_bytes;
        let (kind, mut symbols) = match self.kind {
            UnitKind::Application(_) => (Kind::Application { stack_bytes }, vec![symbol("main", Vec::new())]),
            UnitKind::Module { interface, requirements, exports } => (
                Kind::Module { interface: interface.clone(), requirements: requirements.clone(), stack_bytes },
                exports.iter().map(|(name, contract)| symbol(name, contract.get().unwrap().clone())).collect(),
            ),
        };
        symbols.extend(emitted.factory_symbols());
        let (archive, factory) = match compiled_resources {
            Some((archive, factory)) => (Some(archive), Some(factory)),
            None => (None, None),
        };
        let mut object = Object {
            name: self.name.into(), kind, sections: emitted.sections, stack: emitted.stack,
            symbols, imports: self.imports.into_owned(), archive,
        };
        if let Some(factory) = factory {
            factory.emit(&mut object, emitted.factory_entries);
        }
        Ok(object)
    }
}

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
  pub(super) symbol: Text,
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
  pub(super) reg: unsafe extern "C" fn(*mut c_void, super::Scalar) -> usize,
  pub(super) entry_address: unsafe extern "C" fn(*mut Vec<super::Inst>, usize, Text),
  pub(super) emit: unsafe extern "C" fn(*mut Vec<super::Inst>, *mut super::InstKind),
  pub(super) instruction: *mut super::InstKind,
  pub(super) start: unsafe extern "C" fn(*mut Vec<super::Inst>, *mut super::Inst, StartRewrite),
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
 unsafe extern "C"{
  #[link_name="bootstrap.task_lower::bind"]
  pub(super) fn bind(context: *mut c_void, root: u32, functions: usize, prefix: Text, host: BindHost) -> u32;
  #[link_name="bootstrap.task_lower::rewrite_block"]
  pub(super) fn rewrite_block(block: *mut Vec<super::Inst>, original: super::ir::dataflow::Span, context: *mut c_void, book: AddressBook, symbol: Text, bindings: *mut c_void, host: RewriteHost) -> u32;
  #[link_name="bootstrap.task_lower::emit_entry"]
  pub(super) fn emit_entry(context: *mut c_void, spec: EntrySpec, names: EntryNames, host: EntryHost) -> EntryCreate;

 }
}
use wire as w;
fn parameter(ty:&CallParameter)->(&Ty,Option<Access>){match &ty.kind{CallParameterKind::Value(ty)=>(ty,None),CallParameterKind::Reference{ty,access}=>(ty,Some(*access))}}
pub(crate) enum NativeFunction<'a> {
 Borrowed(&'a FunctionBody),
 Owned(Box<FunctionBody>),
 Task(String, crate::native::TaskEntry),
}
impl NativeFunction<'_> {
 pub(crate) fn emit(self) -> Result<(String, crate::native::NativeCode), &'static str> {
  match self {
   Self::Borrowed(function) => crate::native::emit_function(function).map(|code| (function.name.clone(), code)),
   Self::Owned(function) => crate::native::emit_function(&function).map(|code| (function.name, code)),
   Self::Task(name, entry) => entry.emit(&name).map(|code| (name, code)),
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

fn prepare_functions<'src>(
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
 input.jobs.push(NativeFunction::Task(unsafe { name.as_str() }.to_owned(), crate::native::TaskEntry(entry)));
}

fn bind_task_entries(
 body: &mut ValueCode, original: ir::dataflow::Span, addresses: w::AddressBook,
 functions: &[FunctionBody], imports: &BTreeMap<String, Vec<u8>>, types: &mut TaskTypes,
 bindings: *mut c_void, symbol: w::Text,
) -> Result<(), &'static str> {
 let mut rewrite = TaskRewrite { registers: &mut body.registers, functions, imports, types, error: None };
 let mut instruction = std::mem::MaybeUninit::uninit();
 let host = w::RewriteHost {
  ir: ir::dataflow::HOST, block: optimize::instruction_span, storage: optimize::instruction_storage,
  detach: optimize::selection_start, keep: optimize::selection_keep, release: optimize::selection_release,
  same_type: same_task_type, create: create_binding,
  error: binding_error, reg: binding_register, entry_address, emit: emit_binding,
  instruction: instruction.as_mut_ptr(), start: rewrite_task_start,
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

unsafe extern "C" fn binding_register(context: *mut c_void, scalar: Scalar) -> usize {
 let registers = &mut *unsafe { &mut *context.cast::<TaskRewrite<'_>>() }.registers;
 let index = registers.len();
 registers.push(scalar);
 index
}

unsafe extern "C" fn entry_address(block: *mut Vec<Inst>, register: usize, name: w::Text) {
 let name = unsafe { name.as_str() }.to_owned();
 unsafe { &mut *block }.push(Inst::new(InstKind::FunctionAddress(register, CallTarget::Defined(name))));
}

unsafe extern "C" fn emit_binding(block: *mut Vec<Inst>, instruction: *mut InstKind) {
 unsafe { &mut *block }.push(Inst::new(unsafe { instruction.read() }));
}

unsafe extern "C" fn rewrite_task_start(
 block: *mut Vec<Inst>, instruction: *mut Inst, patch: w::StartRewrite,
) {
 let mut instruction = unsafe { instruction.read() };
 let InstKind::Call(call) = &mut instruction.kind else { unsafe { std::hint::unreachable_unchecked() } };
 call.arguments[patch.worker_argument] = argument(patch.entry_scalar, patch.entry_reg);
 call.arguments.truncate(patch.retained_arguments);
 call.arguments.push(argument(patch.type_scalar, patch.type_reg));
 let CallTarget::External(target) = &mut call.target else { unsafe { std::hint::unreachable_unchecked() } };
 target.symbol = unsafe { patch.symbol.as_str() }.to_owned();
 unsafe { &mut *block }.push(instruction);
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

unsafe extern "C" {
    #[link_name = "bootstrap.native_resources::module_prefix"]
    fn module_resource_prefix(name: *const u8, length: usize, output: *mut u8) -> usize;
}
pub(crate) fn resource_prefix(name: &str) -> String {
    let length = unsafe { module_resource_prefix(name.as_ptr(), name.len(), std::ptr::null_mut()) };
    let mut output = Vec::with_capacity(length);
    unsafe {
        module_resource_prefix(name.as_ptr(), name.len(), output.as_mut_ptr());
        output.set_len(length);
        String::from_utf8_unchecked(output)
    }
}
mod factory {
    use super::{ElementCompletion, Resources};
    use crate::ir::{dataflow::{self, Span}, layout::Text};
    use crate::object::{self, CodeLayout, Definition, Object, Relocation, ResourceBinding, Section, Symbol, Target, stack::Frame};
    use std::{ffi::c_void, ptr};

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Names { factory: Text, ranges: Text }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct FactoryInfo { prefix: Text, names: Names, types: u32, programs: u32 }

    pub(super) struct ResourceFactory { info: FactoryInfo, image: Vec<u8> }

    #[repr(C)]
    struct FactoryRelocation { offset: usize, section: usize, kind: u16 }

    #[repr(u32)]
    #[allow(dead_code)]
    enum SectionKind { Image, Ranges, Code }

    #[repr(C)]
    struct FactorySection {
        name: Text,
        bytes: *const u8,
        length: usize,
        relocations: *const FactoryRelocation,
        relocation_count: usize,
        flags: u32,
        kind: SectionKind,
    }

    #[repr(C)]
    struct FactoryObject {
        section: unsafe extern "C" fn(*mut c_void, FactorySection),
        define: unsafe extern "C" fn(*mut c_void, Text, usize, u32),
        bind: unsafe extern "C" fn(*mut c_void, FactoryInfo, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.resource_factory::own_factory"]
        fn own_factory(prefix: Text, types: u32, programs: u32, expose_ranges: u32) -> FactoryInfo;
        #[link_name = "bootstrap.resource_factory::release_factory"]
        fn release_factory(info: FactoryInfo);
        #[link_name = "bootstrap.resource_factory::emit_module_factory"]
        fn emit_module_factory(info: FactoryInfo, section: usize, bytes: u64, entries: u64,
            context: *mut c_void, output: FactoryObject);
        #[link_name = "bootstrap.resource_factory::write_range_name"]
        fn write_range_name(prefix: Text, index: usize, output: *mut u8) -> usize;
        #[link_name = "bootstrap.resource_factory::encode_wrappers"]
        fn encode_wrappers(input: WrapperInput, resources: *const c_void, host: WrapperHost) -> WrapperResult;
    }

    pub(super) fn range_name(prefix: &str, index: usize) -> String {
        let mut output = Vec::with_capacity(prefix.len() + 35);
        unsafe {
            let length = write_range_name(prefix.into(), index, output.as_mut_ptr());
            output.set_len(length);
            String::from_utf8_unchecked(output)
        }
    }

    impl ResourceFactory {
        pub(super) fn new(prefix: &str, types: u32, programs: u32, image: Vec<u8>, expose_ranges: bool) -> Self {
            Self { info: unsafe { own_factory(prefix.into(), types, programs, u32::from(expose_ranges)) }, image }
        }

        pub(super) fn symbol(&self) -> &str { unsafe { self.info.names.factory.as_str() } }

        pub(super) fn range_table(&self) -> Option<&str> {
            (!self.info.names.ranges.bytes.is_null()).then(|| unsafe { self.info.names.ranges.as_str() })
        }

        pub(super) fn emit(mut self, object: &mut Object, entries: Vec<Relocation>) {
            let section = object.sections.len();
            let bytes = self.image.len() as u64;
            let count = entries.len() as u64;
            let mut output = Output { object, image: std::mem::take(&mut self.image), entries };
            unsafe {
                emit_module_factory(self.info, section, bytes, count, ptr::from_mut(&mut output).cast(),
                    FactoryObject { section: Output::section, define: Output::define, bind: Output::bind });
            }
        }
    }

    impl Drop for ResourceFactory {
        fn drop(&mut self) { unsafe { release_factory(self.info) } }
    }

    struct Output<'a> {
        object: &'a mut Object,
        image: Vec<u8>,
        entries: Vec<Relocation>,
    }

    impl Output<'_> {
        unsafe extern "C" fn section(context: *mut c_void, input: FactorySection) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let (bytes, relocations, layout) = match input.kind {
                SectionKind::Image => (std::mem::take(&mut state.image), Vec::new(), None),
                SectionKind::Ranges => (vec![0; input.length], std::mem::take(&mut state.entries), None),
                SectionKind::Code => {
                    let bytes = unsafe { std::slice::from_raw_parts(input.bytes, input.length) }.to_vec();
                    let rows = unsafe { std::slice::from_raw_parts(input.relocations, input.relocation_count) };
                    let relocations = rows.iter().map(|row| Relocation {
                        offset: row.offset, kind: row.kind, target: Target::Section(row.section, 0),
                    }).collect();
                    (bytes, relocations, Some(CodeLayout::ResourceFactory))
                }
            };
            state.object.sections.push(Section {
                name: unsafe { input.name.as_str() }.to_owned(), bytes, flags: input.flags, relocations,
                associated: Vec::new(), layout,
            }.initialized());
        }

        unsafe extern "C" fn define(context: *mut c_void, text: Text, section: usize, function: u32) {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.object.symbols.push(Symbol {
                definition: Definition { name: unsafe { text.as_str() }.to_owned(), section, value: 0, function: function != 0 },
                contract: Vec::new(),
            });
        }

        unsafe extern "C" fn bind(context: *mut c_void, info: FactoryInfo, section: usize) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let name = unsafe { info.names.factory.as_str() }.to_owned();
            state.object.stack.push(Frame { name: name.clone(), coff: Some((section, 0)), local: 0, calls: Vec::new() });
            state.object.archive.as_mut().unwrap().resources = Some(ResourceBinding {
                prefix: unsafe { info.prefix.as_str() }.to_owned(), types: info.types, programs: info.programs,
                abi: crate::resource::ABI.to_vec(), code: vec![name],
            });
        }
    }

    #[repr(C)]
    struct WrapperInput {
        prefix: Text,
        factory: Text,
        types: u32,
        root: u32,
        tasks: u32,
        programs: usize,
        completions: usize,
    }

    #[repr(u32)]
    #[allow(dead_code)] // Returned by Blink's wrapper encoder.
    enum WrapperStatus { Complete, NumberRange, ProgramStack, CompletionStack }

    #[repr(C)]
    struct WrapperResult {
        archive: object::EntryArchive,
        status: WrapperStatus,
        coff: object::CoffError,
    }

    #[repr(C)]
    struct ProgramCallInput {
        index: usize,
        datasets: usize,
        textures: usize,
        uniforms: Span,
    }

    #[repr(C)]
    struct CompletionField {
        offset: u32,
        known_mask: u64,
        known_value: u64,
        intervals: Span,
        limits: Span,
    }

    #[repr(C)]
    struct WrapperHost {
        ir: dataflow::Host,
        program: unsafe extern "C" fn(*const c_void, usize) -> ProgramCallInput,
        fields: unsafe extern "C" fn(*const c_void, usize) -> Span,
        field: unsafe extern "C" fn(*const c_void, u32) -> CompletionField,
        exports: *mut c_void,
        export_name: unsafe extern "C" fn(*mut c_void, Text),
    }

    unsafe extern "C" fn program_input(context: *const c_void, index: usize) -> ProgramCallInput {
        let resources = unsafe { &*context.cast::<Resources>() };
        let program = &resources.programs[index].1;
        ProgramCallInput {
            index,
            datasets: program.buffers.len(),
            textures: program.textures.len(),
            uniforms: Span::slice(&program.uniforms),
        }
    }

    unsafe extern "C" fn completion_input(context: *const c_void, index: usize) -> Span {
        let resources = unsafe { &*context.cast::<Resources>() };
        Span::slice(&resources.completions[index])
    }

    unsafe extern "C" fn completion_field(fields: *const c_void, index: u32) -> CompletionField {
        let field = unsafe { &*fields.cast::<ElementCompletion>().add(index as usize) };
        CompletionField {
            offset: field.offset,
            known_mask: field.known_bits.0,
            known_value: field.known_bits.1,
            intervals: Span::slice(&field.intervals),
            limits: Span::slice(&field.limits),
        }
    }

    unsafe extern "C" fn export_name(context: *mut c_void, name: Text) {
        let exports = unsafe { &mut *context.cast::<Vec<String>>() };
        exports.push(unsafe { name.as_str() }.to_owned());
    }

    pub(super) fn wrappers(
        factory: &ResourceFactory, resources: &Resources, root: bool, tasks: bool,
    ) -> object::Result<object::Archive> {
        let input = WrapperInput {
            prefix: factory.info.prefix, factory: factory.info.names.factory,
            types: factory.info.types,
            root: u32::from(root),
            tasks: u32::from(tasks),
            programs: resources.programs.len(),
            completions: resources.completions.len(),
        };
        let mut exports = Vec::new();
        let result = unsafe { encode_wrappers(input, ptr::from_ref(resources).cast(), WrapperHost {
            ir: dataflow::HOST,
            program: program_input,
            fields: completion_input,
            field: completion_field,
            exports: ptr::from_mut(&mut exports).cast(),
            export_name,
        }) };
        match result.status {
            WrapperStatus::Complete => {}
            WrapperStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
            WrapperStatus::ProgramStack => return Err("应用程序包装超出 Windows x64 栈位移或代码范围".into()),
            WrapperStatus::CompletionStack => return Err("应用完成包装超出 Windows x64 栈位移或代码范围".into()),
        }
        result.coff.check()?;
        result.archive.finish(exports, root)
    }
}

pub(crate) mod dll {
    use super::{Resources, factory::{ResourceFactory, range_name}, object};
    use crate::{ExecutableProgram, ast::Target, codec::ArtifactBuffer, native::NativeCode,
        ir::{layout::{DllLayoutHost, LayoutInterface, Text, invalid_dll_identifier},
            properties::{Host as TypeHost, DATASET_PATH_TYPES}}};
    use std::{ffi::c_void, path::Path, ptr};
    type Result<T> = object::Result<T>;

    #[repr(C)]
    struct ImageBytes {
        bytes: *const u8,
        length: usize,
    }

    impl From<Option<&[u8]>> for ImageBytes {
        fn from(image: Option<&[u8]>) -> Self {
            match image {
                Some(bytes) => Self { bytes: bytes.as_ptr(), length: bytes.len() },
                None => Self { bytes: std::ptr::null(), length: 0 },
            }
        }
    }

    #[repr(C)]
    struct InterfaceInput {
        prefix: Text,
        c_template: Text,
        rust_template: Text,
        datasets: usize,
        uniforms: usize,
        extra_resources: u32,
    }

    #[repr(C)]
    struct InterfaceHost {
        layout: DllLayoutHost,
        program: *const c_void,
        values: LayoutInterface,
        types: TypeHost,
        dataset_flags: *mut u8,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum InterfaceStatus { Complete, Resource, Identifier }

    #[repr(C)]
    struct InterfaceResult { uniforms: usize, invalid: Text, status: InterfaceStatus }

    #[repr(u32)]
    #[allow(dead_code)]
    enum DllEntryStatus { Complete, NumberRange, StackRange }

    #[repr(C)]
    struct DllEntryResult { archive: object::EntryArchive, status: DllEntryStatus, coff: object::CoffError }

    #[repr(C)]
    struct CpuProduct { image: ImageBytes, functions: usize, complete: u32 }
    #[repr(C)]
    struct FactoryProduct { range_table: ImageBytes, factory: ImageBytes, functions: usize, complete: u32 }
    #[repr(C)]
    struct GpuProduct { image: ImageBytes, complete: u32 }

    #[repr(C)]
    struct Host {
        interface: InterfaceHost,
        context: *mut c_void,
        resources: *const c_void,
        cpu: unsafe extern "C" fn(*mut c_void) -> CpuProduct,
        build_factory: unsafe extern "C" fn(*mut c_void, *const c_void) -> FactoryProduct,
        gpu: unsafe extern "C" fn(*mut c_void) -> GpuProduct,
        function_name: unsafe extern "C" fn(*const c_void, usize) -> Text,
        export_name: unsafe extern "C" fn(*mut c_void, Text),
    }

    #[repr(C)]
    struct Product { interface: InterfaceResult, entry: DllEntryResult, factory_entries: usize }

    unsafe extern "C" {
        #[link_name = "bootstrap.dll_output::compile_product"]
        fn compile_product(input: InterfaceInput, target: Target, host: Host) -> Product;
    }

    struct Outputs<'a> {
        worker: &'a crate::compiler::Worker,
        program: &'a ExecutableProgram,
        prefix: &'a str,
        functions: Vec<(String, NativeCode)>,
        resources: Option<ResourceFactory>,
        cpu: Vec<u8>,
        gpu: Vec<u8>,
        exports: Vec<String>,
        error: Option<Box<dyn std::error::Error>>,
    }

    impl Outputs<'_> {
        fn enter_function(&mut self, name: Option<&str>, code: NativeCode) -> usize {
            let index = self.functions.len();
            let name = name.map(str::to_owned).unwrap_or_else(|| range_name(self.prefix, index));
            self.functions.push((name, code));
            index
        }

        unsafe extern "C" fn cpu(context: *mut c_void) -> CpuProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let root = crate::native::program::compile_linked(outputs.worker, outputs.program,
                |name, code| outputs.enter_function(name, code));
            let complete = match root {
                Ok(image) => { outputs.cpu = crate::resource::compiler_output(&image); true }
                Err(error) => { outputs.error = Some(std::io::Error::other(error).into()); false }
            };
            CpuProduct { image: Some(outputs.cpu.as_slice()).into(), functions: outputs.functions.len(), complete: u32::from(complete) }
        }

        fn resource_image(&mut self, resources: &Resources) -> Result<ResourceFactory> {
            let image = crate::resource::compile_linked(resources, &[], self.worker,
                |code| self.enter_function(None, code))
                .map_err(|error| std::io::Error::other(error.to_string()))?;
            Ok(ResourceFactory::new(&super::resource_prefix(self.program.name()),
                resources.types.len().try_into()?, resources.programs.len().try_into()?, image, true))
        }

        unsafe extern "C" fn build_factory(context: *mut c_void, resources: *const c_void) -> FactoryProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let complete = match outputs.resource_image(unsafe { &*resources.cast::<Resources>() }) {
                Ok(factory) => { outputs.resources = Some(factory); true }
                Err(error) => { outputs.error = Some(error); false }
            };
            let range_table = outputs.resources.as_ref().and_then(ResourceFactory::range_table);
            let factory = outputs.resources.as_ref().map(ResourceFactory::symbol);
            FactoryProduct { range_table: range_table.map(str::as_bytes).into(),
                factory: factory.map(str::as_bytes).into(), functions: outputs.functions.len(), complete: u32::from(complete) }
        }

        unsafe extern "C" fn gpu(context: *mut c_void) -> GpuProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let complete = match crate::spirv::program::compile_in(outputs.worker, outputs.program) {
                Ok(image) => { outputs.gpu = image.compiler_output_bytes(); true }
                Err(error) => { outputs.error = Some(std::io::Error::other(error).into()); false }
            };
            GpuProduct { image: Some(outputs.gpu.as_slice()).into(), complete: u32::from(complete) }
        }

        unsafe extern "C" fn function_name(context: *const c_void, index: usize) -> Text {
            let outputs = unsafe { &*context.cast::<Self>() };
            outputs.functions[index].0.as_str().into()
        }


        unsafe extern "C" fn export_name(context: *mut c_void, name: Text) {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            outputs.exports.push(unsafe { name.as_str() }.to_owned());
        }
    }

    /// 编译算法DLL的CPU代码节、GPU映像、执行框架静态库及C/Rust接口。
    pub fn compile_object(program: &ExecutableProgram, prefix: &str) -> Result<crate::object::Object> {
        crate::Compiler::available()?.compile_dll(program, prefix)
    }
    impl crate::Compiler {
        pub fn compile_dll(&self, program: &ExecutableProgram, prefix: &str) -> Result<crate::object::Object> {
            self.execute(|worker| compile_in(worker, program, prefix).map_err(|error| error.to_string()))
                .map_err(|error| std::io::Error::other(error.to_string()).into())
        }
    }
    pub(crate) fn compile_in(worker: &crate::compiler::Worker, program: &ExecutableProgram, prefix: &str)
        -> Result<object::Object> {
        let input = InterfaceInput {
            prefix: prefix.into(), c_template: include_str!("dll/header.h.in").into(),
            rust_template: include_str!("dll/binding.rs.in").into(),
            datasets: program.buffers().len(), uniforms: program.uniforms().len(),
            extra_resources: u32::from(!program.accelerations().is_empty() || !program.textures().is_empty()),
        };
        let mut header = ArtifactBuffer::default();
        let mut binding = ArtifactBuffer::default();
        let mut dataset_flags = vec![0; input.datasets];
        let ir: &crate::ir::Program = program;
        let mut outputs = Outputs { worker, program, prefix, functions: Vec::new(), resources: None,
            cpu: Vec::new(), gpu: Vec::new(), exports: Vec::new(), error: None };
        let product = unsafe { compile_product(input, program.target(), Host {
            interface: InterfaceHost { layout: DllLayoutHost::new(&mut header, &mut binding),
                program: ptr::from_ref(&ir).cast(), values: LayoutInterface::for_program::<crate::ir::Program>(),
                types: DATASET_PATH_TYPES, dataset_flags: dataset_flags.as_mut_ptr() },
            context: ptr::from_mut(&mut outputs).cast(),
            resources: program.resources.as_deref().map_or(ptr::null(), |value| ptr::from_ref(value).cast()),
            cpu: Outputs::cpu, build_factory: Outputs::build_factory, gpu: Outputs::gpu,
            function_name: Outputs::function_name, export_name: Outputs::export_name,
        }) };
        match product.interface.status {
            InterfaceStatus::Complete => {}
            InterfaceStatus::Resource => return Err("DLL 数据接口目前支持纯值 dataset 与 uniform；view、纹理和加速结构需要原生 Rust 资源 API".into()),
            InterfaceStatus::Identifier => return Err(invalid_dll_identifier(unsafe { product.interface.invalid.as_str() })),
        }
        if let Some(error) = outputs.error { return Err(error); }
        match product.entry.status {
            DllEntryStatus::Complete => {}
            DllEntryStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
            DllEntryStatus::StackRange => return Err("算法 DLL 宿主入口超出 Windows x64 栈位移或代码范围".into()),
        }
        product.entry.coff.check()?;
        let imports = program.imports.clone();
        let emitted = object::module_code(outputs.functions, product.factory_entries, &imports, prefix)?;
        let archive = product.entry.archive.finish(outputs.exports, true)?;
        let mut object = object::Object {
            name: program.name().into(), kind: object::Kind::Library {
                prefix: prefix.to_owned(), header: header.into_text(), binding: binding.into_text(),
            },
            sections: emitted.sections, stack: emitted.stack, symbols: Vec::new(), imports, archive: Some(archive),
        };
        if let Some(factory) = outputs.resources {
            factory.emit(&mut object, emitted.factory_entries);
        }
        object.symbols.extend(emitted.positions.into_iter().map(|(name, (section, value))| object::Symbol {
            definition: object::Definition { name, section, value, function: true }, contract: Vec::new(),
        }));
        Ok(object)
    }

    /// SDK 现有构建 API 组合正式编译与链接；C/C++ 和 Rust 的 DLL ABI 保持。
    pub fn build(program: &ExecutableProgram, output: &Path) -> Result<()> {
        let prefix = output
            .file_stem()
            .and_then(|s| s.to_str())
            .ok_or("缺少 DLL 名称")?;
        crate::linker::link_object(compile_object(program, prefix)?, output)
    }
}
