//! 已编译模块公开接口、原生定义和实际产物；导入不读取实现源码。
pub(crate) use crate::codec;
pub(crate) mod domain;
use crate::{
    application::{Resources, Unit, UnitKind},
    frontend::declarations::{Directory, OrderedDirectory},
    ir::FunctionBody,
    object::{self, Kind, Object},
};
use std::{borrow::Cow, collections::BTreeMap, path::Path, sync::{Arc, OnceLock}};

#[derive(Clone)]
pub(crate) struct ModuleInterface {
    pub header: Arc<str>,
    pub requirements: Arc<BTreeMap<String, crate::execution::Requirement>>,
}

#[derive(Clone)]
pub(crate) struct Imported {
    pub interface: ModuleInterface,
    pub definitions: Arc<PublishedContracts>,
}
#[derive(Default)]
pub(crate) struct PublishedContracts(OnceLock<Arc<ContractDefinitions>>);

impl PublishedContracts {
    fn ready(definitions: ContractDefinitions) -> Self {
        Self(OnceLock::from(Arc::new(definitions)))
    }

    pub(crate) fn publish(&self, definitions: Arc<ContractDefinitions>) {
        self.0.get_or_init(|| definitions);
    }

    pub(crate) fn get(&self, name: &str) -> Option<&Vec<u8>> {
        // The build graph releases contract consumers after the provider finishes.
        self.0.get().unwrap().get(name)
    }
}

impl ModuleInterface {
    pub(crate) fn declared(world: &crate::Declarations, name: &str) -> Self {
        Self {
            header: world.modules[name].interface.source.text.clone(),
            requirements: Arc::new(world.functions.iter()
                .filter(|(_, definition)| definition.module == name && definition.public)
                .map(|(symbol, definition)| (symbol.to_owned(), definition.execution)).collect()),
        }
    }
}

pub(crate) type ContractTable = OrderedDirectory<Vec<u8>>;

fn contract_table<N: AsRef<str>>(entries: impl IntoIterator<Item = (N, Vec<u8>)>) -> ContractTable {
    let mut directory = Directory::default();
    for (name, bytes) in entries {
        directory.insert(name.as_ref(), bytes);
    }
    directory.publish()
}

pub(crate) struct ContractDefinitions {
    pub(crate) imports: ContractTable,
    pub(crate) exports: ContractTable,
}

impl ContractDefinitions {
    pub(crate) fn new(imports: BTreeMap<String, Vec<u8>>, exports: BTreeMap<String, Vec<u8>>) -> Self {
        Self { imports: contract_table(imports), exports: contract_table(exports) }
    }

    pub(crate) fn get(&self, name: &str) -> Option<&Vec<u8>> {
        self.imports.compiled(&self.exports, name)
    }

    pub(crate) fn from_object(object: &Object) -> Self {
        Self {
            imports: contract_table(object.imports.iter().map(|(name, contract)| (name, contract.clone()))),
            exports: contract_table(object.symbols.iter().map(|symbol| (&symbol.definition.name, symbol.contract.clone()))),
        }
    }
}

/// The compiled declarations and contracts consumed by source compilation.
pub struct CompiledInterface {
    pub(crate) name: String,
    pub(crate) kind: Kind,
    pub(crate) definitions: BTreeMap<String, Vec<u8>>,
}

#[derive(Default)]
pub(crate) struct Imports {
    pub modules: BTreeMap<String, Imported>,
}
impl Imports {
    pub fn new<'a>(objects: impl IntoIterator<Item = &'a Object>) -> codec::Result<Self> {
        let mut imports = Self::default();
        for object in objects { imports.object(object)?; }
        Ok(imports)
    }
    pub(crate) fn inputs(inputs: &[object::Input]) -> codec::Result<Self> {
        let mut imports = Self::default();
        for input in inputs { input.imports(&mut imports)?; }
        Ok(imports)
    }
    pub(crate) fn interfaces(interfaces: Vec<CompiledInterface>) -> codec::Result<Self> {
        let mut imports = Self::default();
        for interface in interfaces {
            imports.interface(interface)?;
        }
        Ok(imports)
    }
    pub(crate) fn interface(&mut self, interface: CompiledInterface) -> codec::Result<()> {
        self.insert(interface.name, interface.kind, interface.definitions)
    }
    pub(crate) fn object(&mut self, object: &Object) -> codec::Result<()> {
        let Kind::Module { interface, requirements, .. } = &object.kind else {
            return Err(format!("{} 不是独立模块产物", object.name).into());
        };
        let definitions = ContractDefinitions::from_object(object);
        self.insert_provider(object.name.clone(), Imported {
            interface: ModuleInterface { header: interface.clone(), requirements: requirements.clone() },
            definitions: Arc::new(PublishedContracts::ready(definitions)),
        })
    }
    pub(crate) fn insert(&mut self, name: String, kind: Kind, definitions: BTreeMap<String, Vec<u8>>) -> codec::Result<()> {
        let Kind::Module { interface, requirements, .. } = kind else {
            return Err(format!("{name} 不是独立模块产物").into());
        };
        let definitions = ContractDefinitions::new(BTreeMap::new(), definitions);
        self.insert_provider(name, Imported {
            interface: ModuleInterface { header: interface, requirements },
            definitions: Arc::new(PublishedContracts::ready(definitions)),
        })
    }
    pub(crate) fn insert_provider(&mut self, name: String, provider: Imported) -> codec::Result<()> {
        match self.modules.entry(name) {
            std::collections::btree_map::Entry::Vacant(entry) => {
                entry.insert(provider);
                Ok(())
            }
            std::collections::btree_map::Entry::Occupied(entry) => {
                Err(format!("模块有多个提供者 {}", entry.key()).into())
            }
        }
    }
}

pub struct Module {
    pub(crate) compiler: crate::Compiler,
    pub(crate) contract: ModuleContract,
    pub(crate) code: ModuleCode,
}
pub(crate) struct ModuleContract {
    pub(crate) name: String,
    pub(crate) header: Arc<str>,
    pub(crate) requirements: Arc<BTreeMap<String, crate::execution::Requirement>>,
    pub(crate) definitions: Arc<ContractDefinitions>,
}
pub(crate) struct ModuleBody {
    pub(crate) functions: Vec<FunctionBody>,
    pub(crate) resources: Resources,
    pub(crate) unframed: std::collections::BTreeSet<String>,
}

pub(crate) struct ModuleCode {
    pub(crate) functions: Vec<FunctionBody>,
    pub(crate) resources: Option<Resources>,
}

impl ModuleContract {
    pub(crate) fn emit(&self, code: &ModuleCode, worker: &crate::compiler::Worker) -> codec::Result<Object> {
        Unit {
            name: &self.name,
            kind: UnitKind::Module {
                interface: &self.header, requirements: &self.requirements, exports: &self.definitions.exports,
            },
            functions: &code.functions,
            imports: Cow::Owned(self.definitions.imports.iter()
                .map(|(name, contract)| (name.to_owned(), contract.clone())).collect()),
            resources: code.resources.as_ref(),
        }.compile(worker, None).map(|(object, _)| object)
    }
}

impl Module {
    pub fn name(&self) -> &str {
        &self.contract.name
    }
    pub fn compile(&self) -> codec::Result<Object> {
        self.compiler.execute(|worker| self.contract.emit(&self.code, worker).map_err(|error| error.to_string()))
            .map_err(|error| std::io::Error::other(error.to_string()).into())
    }
}
/// 编译一个普通原生模块；dependencies 是实际已编译模块，instances 选择开放泛型的具体导出。
pub fn compile(
    path: &Path,
    module_root: &Path,
    dependencies: &[Object],
    instances: &[String],
) -> crate::ast::Result<Module> {
    let compiler = crate::Compiler::available().map_err(|error| crate::compiler::diagnostic(path, error))?;
    compiler.compile_native_module(path, module_root, dependencies, instances)
}
impl crate::Compiler {
    pub fn compile_native_module(
        &self, path: &Path, module_root: &Path, dependencies: &[Object], instances: &[String],
    ) -> crate::ast::Result<Module> {
        self.compile_native_module_importing(path, module_root, instances, || Imports::new(dependencies))
    }

    /// Compiles a native module against the declared interfaces of compiled providers.
    pub fn compile_native_module_with_interfaces(
        &self, path: &Path, module_root: &Path, interfaces: Vec<CompiledInterface>, instances: &[String],
    ) -> crate::ast::Result<Module> {
        self.compile_native_module_importing(path, module_root, instances, || Imports::interfaces(interfaces))
    }

    fn compile_native_module_importing(
        &self, path: &Path, module_root: &Path, instances: &[String],
        load: impl FnOnce() -> codec::Result<Imports> + Send,
    ) -> crate::ast::Result<Module> {
        self.ast(path, |worker| {
            let imports = load().map_err(|error| crate::ast::Diagnostic {
                source: crate::ast::Source { path: path.into(), text: "".into() },
                span: crate::ast::Span::default(), code: "B270", message: error.to_string(),
            })?;
            let imported = (!imports.modules.is_empty()).then_some(&imports);
            let (world, entry, requests) = crate::read_world(path, module_root, imported, instances, worker, None, None)?;
            let interface = ModuleInterface::declared(&world.declarations, &entry);
            let (contract, body) = unsafe {
                world.run(crate::check::compile_native_module(&world, &entry, requests, imported, interface))
            }?;
            drop(world);
            let code = body.prepare(worker).map_err(|error| crate::compiler::diagnostic(path, error))?;
            Ok(Module { compiler: worker.compiler().clone(), contract, code })
        })
    }
}
