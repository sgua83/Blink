//! Windows x64 应用编译为 COFF 目标文件；PE 链接由独立 linker 模块负责。
pub(crate) use crate::resource::RUNTIME_LIBRARY;
use crate::{
    ast::Target,
    ir::{Program, Ty, ValueCode},
    object::{self, Kind, Object},
};
use std::{borrow::Cow, collections::BTreeMap, path::Path, sync::Arc};
mod tasks;
use tasks::prepare_functions;
pub(crate) use tasks::NativeFunction;
pub(crate) mod factory;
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
    pub intervals: Vec<(u64, u64)>,
    pub known_bits: (u64, u64),
    pub limits: Vec<(usize, u32)>,
}
impl Application {
    pub fn name(&self) -> &str {
        &self.name
    }
    pub fn compile(&self) -> Result<Object, Box<dyn std::error::Error>> {
        self.compiler.execute(|worker| self.compile_in(worker, None).map(|(object, _)| object).map_err(|error| error.to_string()))
            .map_err(|error| std::io::Error::other(error.to_string()).into())
    }
    pub(crate) fn compile_in(
        &self, worker: &crate::compiler::Worker, libraries: Option<object::RuntimeLibraries>,
    ) -> object::Result<(Object, Option<[u8; 32]>)> {
        Unit {
            name: &self.name,
            kind: UnitKind::Application(&self.body),
            functions: &self.functions,
            imports: Cow::Borrowed(&self.imports),
            resources: self.resources.as_ref(),
        }.compile(worker, libraries)
    }
    pub fn write_object(&self, path: &Path) -> Result<(), Box<dyn std::error::Error>> {
        self.compile()?.write(path)
    }
}

pub(crate) enum UnitKind<'a> {
    Application(&'a ValueCode),
    Module {
        interface: &'a Arc<str>,
        requirements: &'a Arc<BTreeMap<String, crate::frontend::Requirement>>,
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
        self, worker: &crate::compiler::Worker, libraries: Option<object::RuntimeLibraries>,
    ) -> object::Result<(Object, Option<[u8; 32]>)> {
        let mut body = match &self.kind {
            UnitKind::Application(body) => Some(Cow::Borrowed(*body)),
            UnitKind::Module { .. } => None,
        };
        let prefix = resource_prefix(self.name);
        let (ordinary, task_types) = prepare_functions(
            &prefix, body.as_mut(), self.functions, &self.imports, self.resources,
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
            compile_resource_factory(&prefix, resources, image, &task_types, main.is_some(), worker, libraries)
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
        let (archive, factory, native) = match compiled_resources {
            Some((archive, factory, native)) => (Some(archive), Some(factory), native),
            None => (None, None, None),
        };
        let mut object = Object {
            name: self.name.into(), kind, sections: emitted.sections, stack: emitted.stack,
            symbols, imports: self.imports.into_owned(), archive,
        };
        if let Some(factory) = factory {
            factory.emit(&mut object, emitted.factory_entries);
        }
        Ok((object, native))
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
fn compile_resource_factory(
    prefix: &str,
    resources: &Resources,
    image: Vec<u8>,
    task_types: &[Ty],
    root: bool,
    worker: &crate::compiler::Worker,
    libraries: Option<object::RuntimeLibraries>,
) -> object::Result<(object::Archive, factory::ResourceFactory, Option<[u8; 32]>)> {
    let types = u32::try_from(resources.types.len() + task_types.len())?;
    let (entry, mut exports) = factory::wrappers(prefix, resources, types, root, resources.task_starts)?;
    let factory = factory::ResourceFactory::new(
        prefix.to_owned(), types, u32::try_from(resources.programs.len())?, image, None,
    );
    exports.push(factory.symbol().to_owned());
    let (archive, native) = object::compile_archive(entry, exports, root, worker, libraries)?;
    Ok((archive, factory, native))
}
