//! 已编译模块公开接口、原生定义和实际产物；导入不读取实现源码。
pub(crate) use crate::codec;
pub(crate) mod domain;
use crate::{
    application::{Resources, Unit, UnitKind},
    ir::FunctionBody,
    object::{self, Kind, Object},
};
use std::{collections::BTreeMap, path::Path, sync::Arc};
pub(crate) struct Imported {
    pub header: Arc<str>,
    pub definitions: Arc<BTreeMap<String, Vec<u8>>>,
    pub requirements: Arc<BTreeMap<String, crate::execution::Requirement>>,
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
        self.insert(object.name.clone(), object.kind.clone(), object.symbols.iter()
            .map(|symbol| (symbol.definition.name.clone(), symbol.contract.clone()))
            .chain(object.imports.iter().map(|(name,contract)|(name.clone(),contract.clone()))).collect())
    }
    pub(crate) fn insert(&mut self, name: String, kind: Kind, definitions: BTreeMap<String, Vec<u8>>) -> codec::Result<()> {
        let Kind::Module { interface, requirements, .. } = kind else {
            return Err(format!("{name} 不是独立模块产物").into());
        };
        self.insert_module(name, interface, requirements, definitions)
    }
    fn insert_module(&mut self, name: String, header: Arc<str>,
        requirements: Arc<BTreeMap<String, crate::execution::Requirement>>,
        definitions: BTreeMap<String, Vec<u8>>,
    ) -> codec::Result<()> {
        match self.modules.entry(name) {
            std::collections::btree_map::Entry::Vacant(entry) => {
                entry.insert(Imported { header, requirements, definitions: Arc::new(definitions) });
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
    pub(crate) imports: BTreeMap<String, Vec<u8>>,
    pub(crate) exports: BTreeMap<String, Vec<u8>>,
}
pub(crate) struct ModuleCode {
    pub(crate) functions: Vec<FunctionBody>,
    pub(crate) resources: Option<Resources>,
}

impl ModuleContract {
    pub(crate) fn import_into(&self, imports: &mut Imports) -> codec::Result<()> {
        let definitions = self.exports.iter().chain(&self.imports)
            .map(|(name, contract)| (name.clone(), contract.clone())).collect();
        imports.insert_module(self.name.clone(), self.header.clone(), self.requirements.clone(), definitions)
    }
    pub(crate) fn emit(&self, code: &ModuleCode, worker: &crate::compiler::Worker) -> codec::Result<Object> {
        Unit {
            name: &self.name,
            kind: UnitKind::Module {
                interface: &self.header, requirements: &self.requirements, exports: &self.exports,
            },
            functions: &code.functions,
            imports: &self.imports,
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
            unsafe { world.run(crate::check::compile_native_module(&world, &entry, requests, imported)) }
        })
    }
}
