//! Windows x64 应用编译为 COFF 目标文件；PE 链接由独立 linker 模块负责。
pub(crate) use crate::resource::RUNTIME_LIBRARY;
use crate::{
    ast::{Access, Target},
    ir::{self, CallArgument, CallParameter, CallParameterKind, CallTarget, FunctionBody, Inst, InstKind, Program, Scalar, Ty, ValueCode},
    optimize::{self, BlockSpan, InstructionStorage, SelectionTail},
    object::{self, BuildIdentity, Object},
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
        self.compiler.execute(|worker| self.compile_in(worker, true).map_err(|error| error.to_string()))
            .map_err(|error| std::io::Error::other(error.to_string()).into())
    }
    pub(crate) fn compile_in(
        &self, worker: &crate::compiler::Worker, retain_observations: bool,
    ) -> object::Result<Object> {
        Unit {
            name: &self.name,
            kind: UnitKind::Application(&self.body),
            functions: &self.functions,
            imports: Cow::Borrowed(&self.imports),
            resources: self.resources.as_ref(),
        }.compile(worker, retain_observations)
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
        self, worker: &crate::compiler::Worker, retain_observations: bool,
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
            self.resources, &task_types, body.as_deref(), ordinary, worker, retain_observations, |entry| {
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
        let identity = match self.kind {
            UnitKind::Application(_) => BuildIdentity::Application,
            UnitKind::Module { interface, requirements, exports } => BuildIdentity::Module {
                interface: interface.as_ref(),
                requirements: requirements.as_ref(),
                exports,
            },
        };
        let mut built = object::build_emitted(
            self.name, identity, main.map(|code| (self.name.into(), code)),
            functions, factory_entry_count, &self.imports, &prefix,
        )?;
        if let Some((archive, factory)) = compiled_resources {
            built.object.attach_archive(archive, root.is_some())?;
            factory.emit(&mut built.object, built.factory_entries, built.factory_entry_count);
        }
        Ok(built.object)
    }
}

mod wire{
 use std::ffi::c_void;
 pub(super) use crate::object::BindingBytes as Text;
 #[derive(Clone, Copy)]
 #[repr(C)]
 pub(super) struct AddressBook {
  pub(super) rows: *mut c_void,
  pub(super) found: u32,
 }
 #[repr(C)]
 pub(super) struct BindBody { pub(super) code: super::ir::dataflow::Span, pub(super) registers: usize }
 #[derive(Clone, Copy)]
 #[repr(C)]
 pub(super) struct TaskKey {
  pub(super) worker: Text,
  pub(super) input: *const super::Ty,
  pub(super) result: *const super::Ty,
  pub(super) selector: Text,
 }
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
  pub(super) reg: unsafe extern "C" fn(*mut c_void, super::Scalar) -> usize,
  pub(super) entry_address: unsafe extern "C" fn(*mut Vec<super::Inst>, usize, Text),
  pub(super) emit: unsafe extern "C" fn(*mut Vec<super::Inst>, *mut super::InstKind),
  pub(super) instruction: *mut super::InstKind,
  pub(super) start: unsafe extern "C" fn(*mut Vec<super::Inst>, *mut super::Inst, StartRewrite),
 }
 #[repr(C)]pub(super)struct EntrySpec {
  pub(super) parameters: *const EntryParameter,
  pub(super) parameter_count: usize,
  pub(super) inputs: *const EntrySlot,
  pub(super) input_count: usize,
  pub(super) outputs: *const EntrySlot,
  pub(super) output_count: usize,
  pub(super) result: super::ir::dataflow::Node,
  pub(super) pointer: super::ir::dataflow::Node,
  pub(super) first_type: usize,
  pub(super) fallible: u32,
 }
 #[repr(C)]pub(super)struct EntryParameter {
  pub(super) ty: super::ir::dataflow::Node,
  pub(super) access: super::Access,
  pub(super) reference: u32,
 }
 #[repr(C)]pub(super)struct EntrySlot { pub(super) ty: *const c_void, pub(super) name: Text, pub(super) offset: u32 }
 #[repr(C)]pub(super)struct EntryCreate {
  pub(super) owner: usize,
  pub(super) status: u32,
 }
 unsafe extern "C"{
  #[link_name="bootstrap.task_lower::bind"]
  pub(super) fn bind(context: *mut c_void, root_body: BindBody, has_root: u32, bodies: *const BindBody, functions: usize, prefix: Text, ir: super::ir::dataflow::Host,
   rewrite: unsafe extern "C" fn(*mut c_void, usize, super::ir::dataflow::Span, Text, *mut c_void, AddressBook) -> u32,
   publish: unsafe extern "C" fn(*mut c_void, Text, usize)) -> u32;
  #[link_name="bootstrap.task_lower::rewrite_block"]
  pub(super) fn rewrite_block(block: *mut Vec<super::Inst>, original: super::ir::dataflow::Span, context: *mut c_void, book: AddressBook, symbol: Text, bindings: *mut c_void, host: RewriteHost) -> u32;
  #[link_name="bootstrap.task_lower::emit_entry"]
  pub(super) fn emit_entry(context: *mut c_void, spec: EntrySpec, worker: Text, selector: Text, ir: super::ir::dataflow::Host,
   valid: unsafe extern "C" fn(*mut c_void, usize, *const super::Ty, u32) -> u32,
   publish_position: unsafe extern "C" fn(*mut c_void, usize, usize, Text)) -> EntryCreate;
  #[link_name="bootstrap.task_lower::format_task_error"]
  pub(super) fn format_task_error(status: u32, out: *mut u8, cap: usize) -> usize;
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
 pub(crate) fn emit(self, retain_observations: bool) -> Result<(String, crate::native::NativeCode), &'static str> {
  match self {
   Self::Borrowed(function) => crate::native::emit_function(function, retain_observations).map(|code| (function.name.clone(), code)),
   Self::Owned(function) => crate::native::emit_function(&function, retain_observations).map(|code| (function.name, code)),
   Self::Task(name, entry) => entry.emit(&name, retain_observations).map(|code| (name, code)),
  }
 }
}

struct TaskTypes {
 original_count: usize,
 added: Vec<Ty>,
}

fn format_b_error(format: unsafe extern "C" fn(u32, *mut u8, usize) -> usize, status: u32) -> String {
 let mut buf = [0u8; 256];
 let len = unsafe { format(status, buf.as_mut_ptr(), buf.len()) };
 unsafe { std::str::from_utf8_unchecked(&buf[..len]) }.to_owned()
}

struct TaskBindingInput<'a, 'src> {
 root: Option<&'src ValueCode>,
 root_output: Option<ValueCode>,
 definitions: &'src [FunctionBody],
 jobs: &'a mut Vec<NativeFunction<'src>>,
 imports: &'a BTreeMap<String, Vec<u8>>,
 types: TaskTypes,
 error: Option<String>,
}

fn prepare_functions<'src>(
 prefix: &str,
 root: Option<&'src ValueCode>,
 definitions: &'src [FunctionBody],
 imports: &BTreeMap<String, Vec<u8>>,
 resources: Option<&Resources>,
) -> Result<(Option<Cow<'src, ValueCode>>, Vec<NativeFunction<'src>>, Vec<Ty>), String> {
 let mut jobs: Vec<_> = definitions.iter().map(NativeFunction::Borrowed).collect();
 let Some(resources) = resources.filter(|resources| resources.task_starts) else {
  return Ok((root.map(Cow::Borrowed), jobs, Vec::new()));
 };

 let view = |b: &ValueCode| w::BindBody { code: ir::dataflow::Span::slice(&b.code), registers: b.registers.len() };
 let bodies: Vec<w::BindBody> = definitions.iter().map(|d| view(&d.body)).collect();
 let root_body = root.map_or(w::BindBody { code: ir::dataflow::Span::EMPTY, registers: 0 }, view);
 let mut input = TaskBindingInput {
  root, root_output: None, definitions, jobs: &mut jobs, imports,
  types: TaskTypes { original_count: resources.types.len(), added: Vec::new() },
  error: None,
 };
 unsafe { w::bind(ptr::from_mut(&mut input).cast(), root_body, u32::from(root.is_some()),
  bodies.as_ptr(), bodies.len(), w::Text::from_str(prefix), ir::dataflow::HOST, rewrite_body, publish_task) };
 if let Some(error) = input.error { return Err(error); }
 let TaskBindingInput { root_output, types, .. } = input;
 let body = match root_output {
  Some(body) => Some(Cow::Owned(body)),
  None => root.map(Cow::Borrowed),
 };
 Ok((body, jobs, types.added))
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
) -> Result<(), String> {
 let mut rewrite = TaskRewrite { registers: &mut body.registers, functions, imports, types, error: None };
 let mut instruction = std::mem::MaybeUninit::uninit();
 let host = w::RewriteHost {
  ir: ir::dataflow::HOST, block: optimize::instruction_span, storage: optimize::instruction_storage,
  detach: optimize::selection_start, keep: optimize::selection_keep, release: optimize::selection_release,
  same_type: same_task_type, create: create_binding,
  reg: binding_register, entry_address, emit: emit_binding,
  instruction: instruction.as_mut_ptr(), start: rewrite_task_start,
 };
 let status = unsafe { w::rewrite_block(&mut body.code, original, ptr::from_mut(&mut rewrite).cast(), addresses, symbol, bindings, host) };
 if let Some(error) = rewrite.error { return Err(error); }
 if status != 0 { return Err(format_b_error(w::format_task_error, status)); }
 crate::optimize::value_code(body);
 Ok(())
}

struct TaskRewrite<'a> {
 registers: &'a mut Vec<Scalar>,
 functions: &'a [FunctionBody],
 imports: &'a BTreeMap<String, Vec<u8>>,
 types: &'a mut TaskTypes,
 error: Option<String>,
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

unsafe extern "C" fn same_task_type(left: *const Ty, right: *const Ty) -> u32 {
 u32::from(unsafe { *left == *right })
}

unsafe extern "C" fn create_binding(context: *mut c_void, key: w::TaskKey) -> w::CreatedTask {
 let state = unsafe { &mut *context.cast::<TaskRewrite<'_>>() };
 match unsafe { new_binding(key, state.functions, state.imports, state.types) } {
  Ok((entry, type_index)) => w::CreatedTask { entry, type_index, status: 0 },
  Err(error) => {
   state.error = Some(error);
   w::CreatedTask { entry: 0, type_index: 0, status: 5 }
  }
 }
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
unsafe fn new_binding(
 key: w::TaskKey, functions: &[FunctionBody], imports: &BTreeMap<String, Vec<u8>>,
 types: &mut TaskTypes,
) -> Result<(usize, usize), String> {
 let (worker, input, start) = unsafe { (key.worker.as_str(), &*key.input, &*key.result) };
 let selector = (!key.selector.bytes.is_null()).then(|| unsafe { key.selector.as_str() });
 let (parameters, result, fallible) = signature(worker, functions, imports)?;
 let completion = match result.as_deref() {
  Some(result) => result.task_wait_layout(),
  None => Ty::unit().task_wait_layout(),
 }.ok_or("task result layout is too large")?;
 let output = input.arguments.last().unwrap();
 let layout = types.added.len();
 let index = types.original_count + layout;
 types.added.extend([input.clone(), completion, start.clone()]);
 let code = task_entry(worker, &parameters, result.as_deref(), fallible, input, output, selector,
     index, layout, &mut types.added)?;
 Ok((code, index))
}

fn argument(scalar: Scalar, reg: usize) -> CallArgument {
 CallArgument::Value { ty: Ty::scalar(scalar), values: vec![reg], dataset_borrow: None, origin: None }
}

struct TaskEntry<'a> {
 parameters: &'a [CallParameter],
 layout: usize,
 layouts: &'a mut Vec<Ty>,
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

fn entry_slots(ty: &Ty) -> Vec<w::EntrySlot> {
 ty.fields.iter().map(|(name, offset, ty)| w::EntrySlot { ty: ptr::from_ref(ty.as_ref()).cast(), name: w::Text::from_str(name), offset: *offset }).collect()
}

fn task_entry(
 worker: &str, parameters: &[CallParameter], result: Option<&Ty>,
 fallible: bool, input: &Ty, output: &Ty, selector: Option<&str>,
 first_type: usize, layout: usize, layouts: &mut Vec<Ty>,
) -> Result<usize, String> {
 let pointer = Ty::vector(Scalar::U32, 2);
 let param_rows: Vec<w::EntryParameter> = parameters.iter().map(|p| {
  let (ty, access) = parameter(p);
  w::EntryParameter { ty: ir::dataflow::Node::ty(ty), access: access.unwrap_or(Access::Value), reference: u32::from(access.is_some()) }
 }).collect();
 let input_slots = entry_slots(input);
 let output_slots = entry_slots(output);
 let mut state = TaskEntry { parameters, layout, layouts };
 let spec = w::EntrySpec {
  parameters: param_rows.as_ptr(), parameter_count: param_rows.len(),
  inputs: input_slots.as_ptr(), input_count: input_slots.len(),
  outputs: output_slots.as_ptr(), output_count: output_slots.len(),
  result: result.map_or(ir::dataflow::Node::EMPTY, ir::dataflow::Node::ty),
  pointer: ir::dataflow::Node::ty(&pointer),
  first_type, fallible: u32::from(fallible),
 };
 let product = unsafe { w::emit_entry(ptr::from_mut(&mut state).cast(), spec,
  w::Text::from_str(worker), selector.map_or(w::Text::EMPTY, w::Text::from_str),
  ir::dataflow::HOST, entry_valid, publish_position) };
 if product.status != 0 { return Err(format_b_error(w::format_task_error, product.status)); }
 Ok(product.owner)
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
    use super::{Resources, format_b_error};
    use crate::ir::{dataflow::{self, Span}, layout::Text};
    use crate::object::{self, BindingBytes, Object};
    use std::ffi::c_void;

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Names { factory: Text, ranges: Text }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct FactoryInfo { prefix: Text, names: Names, types: u32, programs: u32 }

    pub(super) struct ResourceFactory { info: FactoryInfo, image: Vec<u8> }

    unsafe extern "C" {
        #[link_name = "bootstrap.resource_factory::own_factory"]
        fn own_factory(prefix: Text, types: u32, programs: u32, expose_ranges: u32) -> FactoryInfo;
        #[link_name = "bootstrap.resource_factory::release_factory"]
        fn release_factory(info: FactoryInfo);
        #[link_name = "bootstrap.object_build::object_build_emit_factory"]
        fn object_build_emit_factory(
            obj: *mut c_void, info: FactoryInfo, image: BindingBytes,
            entries: *const c_void, entry_count: u64, abi: BindingBytes,
        );
        #[link_name = "bootstrap.resource_factory::write_range_name"]
        fn write_range_name(prefix: Text, index: usize, output: *mut u8) -> usize;
        #[link_name = "bootstrap.resource_factory::encode_wrappers"]
        fn encode_wrappers(
            input: WrapperInput, programs: *const ProgramCallInput,
            completion_counts: *const usize, completion_fields: *const CompletionField,
            ir: dataflow::Host,
        ) -> WrapperResult;
        #[link_name = "bootstrap.resource_factory::format_wrapper_error"]
        fn format_wrapper_error(status: u32, out: *mut u8, cap: usize) -> usize;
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

        pub(super) fn emit(self, object: &mut Object, entries: *const c_void, entry_count: u64) {
            unsafe {
                object_build_emit_factory(
                    object.handle(), self.info, BindingBytes::from_slice(&self.image),
                    entries, entry_count, BindingBytes::from_slice(crate::resource::ABI),
                );
            }
        }
    }

    impl Drop for ResourceFactory {
        fn drop(&mut self) { unsafe { release_factory(self.info) } }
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

    #[repr(C)]
    struct WrapperResult {
        archive: object::EntryArchive,
        status: u32,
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

    pub(super) fn wrappers(
        factory: &ResourceFactory, resources: &Resources, root: bool, tasks: bool,
    ) -> object::Result<object::EntryArchive> {
        let programs: Vec<ProgramCallInput> = resources.programs.iter().enumerate().map(|(index, (_, p))| ProgramCallInput {
            index, datasets: p.buffers.len(), textures: p.textures.len(), uniforms: Span::slice(&p.uniforms),
        }).collect();
        let completion_counts: Vec<usize> = resources.completions.iter().map(Vec::len).collect();
        let completion_fields: Vec<CompletionField> = resources.completions.iter().flatten().map(|field| CompletionField {
            offset: field.offset, known_mask: field.known_bits.0, known_value: field.known_bits.1,
            intervals: Span::slice(&field.intervals), limits: Span::slice(&field.limits),
        }).collect();
        let input = WrapperInput {
            prefix: factory.info.prefix, factory: factory.info.names.factory,
            types: factory.info.types,
            root: u32::from(root),
            tasks: u32::from(tasks),
            programs: programs.len(),
            completions: completion_counts.len(),
        };
        let result = unsafe { encode_wrappers(
            input, programs.as_ptr(), completion_counts.as_ptr(), completion_fields.as_ptr(), dataflow::HOST,
        ) };
        if result.status != 0 { return Err(format_b_error(format_wrapper_error, result.status).into()); }
        result.coff.check()?;
        Ok(result.archive)
    }
}

pub(crate) mod dll {
    use super::{Resources, format_b_error, factory::{ResourceFactory, range_name}, object::{self, BindingBytes}};
    use crate::{ExecutableProgram, ast::Target, codec::ArtifactBuffer, native::NativeCode,
        ir::{layout::{DllLayoutHost, LayoutInterface, Text, invalid_dll_identifier},
            properties::{Host as TypeHost, DATASET_PATH_TYPES}}};
    use std::{ffi::c_void, path::Path, ptr};
    type Result<T> = object::Result<T>;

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

    #[repr(C)]
    struct CpuProduct { image: BindingBytes, functions: usize, complete: u32 }
    #[repr(C)]
    struct FactoryProduct { range_table: BindingBytes, factory: BindingBytes, functions: usize, complete: u32 }
    #[repr(C)]
    struct GpuProduct { image: BindingBytes, complete: u32 }

    #[repr(C)]
    struct Host {
        interface: InterfaceHost,
        context: *mut c_void,
        resources: *const c_void,
        cpu: unsafe extern "C" fn(*mut c_void) -> CpuProduct,
        build_factory: unsafe extern "C" fn(*mut c_void, *const c_void) -> FactoryProduct,
        gpu: unsafe extern "C" fn(*mut c_void) -> GpuProduct,
        function_name: unsafe extern "C" fn(*const c_void, usize) -> Text,
    }

    #[repr(C)]
    struct Product {
        archive: object::EntryArchive,
        invalid: Text,
        factory_entries: usize,
        status: u32,
        coff: object::CoffError,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.dll_output::compile_product"]
        fn compile_product(input: InterfaceInput, target: Target, host: Host) -> Product;
        #[link_name = "bootstrap.dll_output::format_dll_error"]
        fn format_dll_error(status: u32, out: *mut u8, cap: usize) -> usize;
    }

    struct Outputs<'a> {
        worker: &'a crate::compiler::Worker,
        program: &'a ExecutableProgram,
        prefix: &'a str,
        retain_observations: bool,
        functions: Vec<(String, NativeCode)>,
        resources: Option<ResourceFactory>,
        cpu: Vec<u8>,
        gpu: Vec<u8>,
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
            let root = crate::native::program::compile_linked(outputs.worker, outputs.program, outputs.retain_observations,
                |name, code| outputs.enter_function(name, code));
            let complete = match root {
                Ok(image) => { outputs.cpu = crate::resource::compiler_output(&image); true }
                Err(error) => { outputs.error = Some(std::io::Error::other(error).into()); false }
            };
            CpuProduct { image: BindingBytes::from_slice(&outputs.cpu), functions: outputs.functions.len(), complete: u32::from(complete) }
        }

        fn resource_image(&mut self, resources: &Resources) -> Result<ResourceFactory> {
            let image = crate::resource::compile_linked(resources, &[], self.worker, self.retain_observations,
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
            FactoryProduct {
                range_table: range_table.map_or(BindingBytes::EMPTY, BindingBytes::from_str),
                factory: factory.map_or(BindingBytes::EMPTY, BindingBytes::from_str),
                functions: outputs.functions.len(), complete: u32::from(complete),
            }
        }

        unsafe extern "C" fn gpu(context: *mut c_void) -> GpuProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let complete = match crate::spirv::program::compile_in(outputs.worker, outputs.program) {
                Ok(image) => { outputs.gpu = image.compiler_output_bytes(); true }
                Err(error) => { outputs.error = Some(std::io::Error::other(error).into()); false }
            };
            GpuProduct { image: BindingBytes::from_slice(&outputs.gpu), complete: u32::from(complete) }
        }

        unsafe extern "C" fn function_name(context: *const c_void, index: usize) -> Text {
            let outputs = unsafe { &*context.cast::<Self>() };
            outputs.functions[index].0.as_str().into()
        }
    }

    /// 编译算法DLL的CPU代码节、GPU映像、执行框架静态库及C/Rust接口。
    pub fn compile_object(program: &ExecutableProgram, prefix: &str) -> Result<crate::object::Object> {
        crate::Compiler::available()?.compile_dll(program, prefix)
    }
    impl crate::Compiler {
        pub fn compile_dll(&self, program: &ExecutableProgram, prefix: &str) -> Result<crate::object::Object> {
            self.execute(|worker| compile_in(worker, program, prefix, true).map_err(|error| error.to_string()))
                .map_err(|error| std::io::Error::other(error.to_string()).into())
        }
    }
    pub(crate) fn compile_in(worker: &crate::compiler::Worker, program: &ExecutableProgram, prefix: &str, retain_observations: bool)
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
        let mut outputs = Outputs { worker, program, prefix, retain_observations, functions: Vec::new(), resources: None,
            cpu: Vec::new(), gpu: Vec::new(), error: None };
        let product = unsafe { compile_product(input, program.target(), Host {
            interface: InterfaceHost { layout: DllLayoutHost::new(&mut header, &mut binding),
                program: ptr::from_ref(&ir).cast(), values: LayoutInterface::for_program::<crate::ir::Program>(),
                types: DATASET_PATH_TYPES, dataset_flags: dataset_flags.as_mut_ptr() },
            context: ptr::from_mut(&mut outputs).cast(),
            resources: program.resources.as_deref().map_or(ptr::null(), |value| ptr::from_ref(value).cast()),
            cpu: Outputs::cpu, build_factory: Outputs::build_factory, gpu: Outputs::gpu,
            function_name: Outputs::function_name,
        }) };
        if product.status == 2 {
            return Err(invalid_dll_identifier(unsafe { product.invalid.as_str() }));
        }
        if product.status != 0 {
            return Err(format_b_error(format_dll_error, product.status).into());
        }
        if let Some(error) = outputs.error { return Err(error); }
        product.coff.check()?;
        let mut built = object::build_emitted(
            program.name(),
            object::BuildIdentity::Library {
                prefix, header: &header.into_text(), binding: &binding.into_text(),
            },
            None, outputs.functions, product.factory_entries, &program.imports, prefix,
        )?;
        built.object.attach_archive(product.archive, true)?;
        if let Some(factory) = outputs.resources {
            factory.emit(&mut built.object, built.factory_entries, built.factory_entry_count);
        }
        Ok(built.object)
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
