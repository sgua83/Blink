//! 已编译模块公开接口、原生定义和实际产物；导入不读取实现源码。
pub(crate) use crate::codec;
pub(crate) mod domain {
    use crate::{ast::Target, ir::*};

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Output {
        pub binding: usize,
        pub domain: Option<usize>,
        pub words: Vec<u32>,
    }
    #[derive(Clone)]
    pub(crate) struct Interface {
        pub instance: String,
        pub target: Target,
        pub buffers: Vec<Buffer>,
        pub textures: Vec<TextureBinding>,
        pub write_regions: std::collections::BTreeMap<usize, std::collections::BTreeSet<(u32, u32)>>,
        pub uniforms: Vec<Uniform>,
        pub length_requirements: Vec<(usize, usize)>,
        pub element_requirements: Vec<ElementFact>,
        pub prefix_guarantees: Vec<PrefixRelation>,
        pub outputs: Vec<Output>,
        pub elements: crate::check::ElementProofs,
    }

    pub(crate) fn symbol(name: &str, target: Target) -> String {
        use crate::{json::ArtifactSink, names::Bytes};
        unsafe extern "C" {
            #[link_name = "bootstrap.names::write_domain_symbol"]
            fn write(name: Bytes, cpu: u32, output: ArtifactSink);
        }
        let mut symbol = String::with_capacity(name.len() + "#domaingpu".len());
        unsafe { write(Bytes::new(name), u32::from(target == Target::Cpu), ArtifactSink::string(&mut symbol)); }
        symbol
    }

    crate::codec::contracts::projected_record!(Output,
        "bootstrap.contract_codec::contract_write_domain_output", "bootstrap.contract_codec::contract_read_domain_output", {
            binding: usize,
            domain: Option<usize>,
            words: Vec<u32>,
        });

    crate::codec::contracts::projected_record!(Interface,
        "bootstrap.contract_codec::contract_write_domain_interface", "bootstrap.contract_codec::contract_read_domain_interface", {
            instance: String,
            target: Target,
            buffers: Vec<Buffer>,
            textures: Vec<TextureBinding>,
            write_regions: std::collections::BTreeMap<usize, std::collections::BTreeSet<(u32, u32)>>,
            uniforms: Vec<Uniform>,
            length_requirements: Vec<(usize, usize)>,
            element_requirements: Vec<ElementFact>,
            prefix_guarantees: Vec<PrefixRelation>,
            outputs: Vec<Output>,
            elements: crate::check::ElementProofs,
        });
}
use crate::{
    application::{Resources, Unit, UnitKind},
    frontend::declarations::{Directory, OrderedDirectory},
    ir::FunctionBody,
    object::{self, Kind, Object},
};
use std::{borrow::Cow, cell::UnsafeCell, collections::{BTreeMap, BTreeSet}, path::Path, sync::{Arc, OnceLock}};

/// Execution participation carried by a compiled module's public interface.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub(crate) enum Requirement {
    #[default]
    Invocation,
    Domain,
    Host,
}

#[derive(Clone)]
pub(crate) struct ModuleInterface {
    pub header: Arc<str>,
    pub requirements: Arc<BTreeMap<String, Requirement>>,
}

#[derive(Clone)]
pub(crate) struct Imported {
    pub interface: ModuleInterface,
    pub definitions: Arc<PublishedContracts>,
}
pub(crate) struct PublishedContracts {
    pub(crate) source_unit: Option<usize>,
    definitions: OnceLock<Arc<ContractDefinitions>>,
}

impl PublishedContracts {
    fn ready(definitions: ContractDefinitions) -> Self {
        Self { source_unit: None, definitions: OnceLock::from(Arc::new(definitions)) }
    }

    pub(crate) fn from_source(source_unit: usize) -> Self {
        Self { source_unit: Some(source_unit), definitions: OnceLock::new() }
    }

    pub(crate) fn publish(&self, definitions: Arc<ContractDefinitions>) {
        self.definitions.get_or_init(|| definitions);
    }

    pub(crate) fn get(&self, name: &str) -> Option<&Vec<u8>> {
        // The build graph releases contract consumers after the provider finishes.
        self.definitions.get().unwrap().get(name)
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

pub(crate) type ContractSlot = Arc<OnceLock<Vec<u8>>>;
pub(crate) type ContractTable = OrderedDirectory<ContractSlot>;

fn contract_table<N: AsRef<str>>(entries: impl IntoIterator<Item = (N, Vec<u8>)>) -> ContractTable {
    let mut directory = Directory::default();
    for (name, bytes) in entries {
        directory.insert(name.as_ref(), Arc::new(OnceLock::from(bytes)));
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
        self.imports.compiled(&self.exports, name).and_then(|slot| slot.get())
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
    pub(crate) requirements: Arc<BTreeMap<String, Requirement>>,
    pub(crate) definitions: Arc<ContractDefinitions>,
}
pub(crate) struct ContractBuild {
    pub(crate) contract: ModuleContract,
    encodings: Vec<ContractEncoding>,
}

struct ContractEncoding {
    value: UnsafeCell<Option<crate::check::NativeContract>>,
    output: ContractSlot,
}

// The build graph hands each contract input to a single encoder.
unsafe impl Sync for ContractEncoding {}

impl ContractBuild {
    pub(crate) fn new(
        name: String,
        interface: ModuleInterface,
        mut imported: BTreeMap<String, Vec<u8>>,
        imports: BTreeMap<String, crate::check::NativeContract>,
        exports: BTreeMap<String, Option<crate::check::NativeContract>>,
    ) -> Self {
        let mut import_slots = Directory::default();
        let mut export_slots = Directory::default();
        let mut encodings = Vec::new();
        for (name, contract) in imports {
            imported.remove(&name);
            let output = Arc::new(OnceLock::new());
            import_slots.insert(&name, output.clone());
            encodings.push(ContractEncoding { value: UnsafeCell::new(Some(contract)), output });
        }
        for (name, bytes) in imported {
            import_slots.insert(&name, Arc::new(OnceLock::from(bytes)));
        }
        for (name, contract) in exports {
            let output = if let Some(contract) = contract {
                let output = Arc::new(OnceLock::new());
                encodings.push(ContractEncoding { value: UnsafeCell::new(Some(contract)), output: output.clone() });
                output
            } else {
                Arc::new(OnceLock::from(Vec::new()))
            };
            export_slots.insert(&name, output);
        }
        Self {
            contract: ModuleContract {
                name, header: interface.header, requirements: interface.requirements,
                definitions: Arc::new(ContractDefinitions { imports: import_slots.publish(), exports: export_slots.publish() }),
            },
            encodings,
        }
    }

    pub(crate) fn len(&self) -> usize { self.encodings.len() }

    pub(crate) unsafe fn encode(&self, index: usize) {
        use self::codec::Encode;
        let encoding = &self.encodings[index];
        let value = unsafe { (&mut *encoding.value.get()).take().unwrap() };
        encoding.output.get_or_init(|| value.bytes());
    }

    pub(crate) fn finish(&self, worker: &crate::compiler::Worker) -> std::io::Result<()> {
        // The direct build lends these same disjoint slots to its original worker batch.
        crate::parallel::try_map(worker, 0..self.len(), |_| (), |_, index| {
            unsafe { self.encode(index) };
            Ok::<_, std::convert::Infallible>(())
        }).map_err(|error| match error {
            crate::parallel::Error::Resource(error) => error,
            crate::parallel::Error::Work(error) => match error {},
        })?;
        Ok(())
    }
}

pub(crate) struct ModuleBody {
    pub(crate) functions: Vec<FunctionBody>,
    pub(crate) resources: Resources,
    pub(crate) unframed: BTreeSet<String>,
    pub(crate) framed: BTreeSet<String>,
    pub(crate) fallible: BTreeSet<String>,
    pub(crate) ranges: Vec<crate::check::ModuleRange>,
    pub(crate) declarations: Arc<crate::Declarations>,
}

pub(crate) struct ModuleCodeBuild {
    pub(crate) functions: Vec<UnsafeCell<FunctionBody>>,
    pub(crate) ranges: Vec<UnsafeCell<crate::check::ModuleRange>>,
    pub(crate) resources: Resources,
    pub(crate) unframed: BTreeSet<String>,
    pub(crate) framed: BTreeSet<String>,
    pub(crate) fallible: BTreeSet<String>,
    pub(crate) declarations: Arc<crate::Declarations>,
}

// Every lowering job has an exclusive code slot. The object sees them after they finish.
unsafe impl Sync for ModuleCodeBuild {}

impl ModuleBody {
    pub(crate) fn into_build(self) -> ModuleCodeBuild {
        ModuleCodeBuild {
            functions: self.functions.into_iter().map(UnsafeCell::new).collect(),
            ranges: self.ranges.into_iter().map(UnsafeCell::new).collect(),
            resources: self.resources,
            unframed: self.unframed, framed: self.framed, fallible: self.fallible, declarations: self.declarations,
        }
    }
}

impl ModuleCodeBuild {
    pub(crate) fn len(&self) -> usize { self.functions.len() + self.ranges.len() }

    pub(crate) fn prepare(&self, worker: &crate::compiler::Worker, path: &Path) -> crate::ast::Result<()> {
        crate::parallel::try_map(worker, 0..self.len(), Clone::clone, |worker, index| unsafe { self.lower(worker, index) })
            .map_err(|error| match error {
                crate::parallel::Error::Resource(error) => crate::compiler::diagnostic(path, error),
                crate::parallel::Error::Work(error) => error,
            })?;
        Ok(())
    }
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
                .map(|(name, contract)| (name.to_owned(), contract.get().unwrap().clone())).collect()),
            resources: code.resources.as_ref(),
        }.compile(worker)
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
            contract.finish(worker).map_err(|error| crate::compiler::diagnostic(path, error))?;
            let code = body.into_build();
            code.prepare(worker, path)?;
            let code = code.assemble();
            Ok(Module { compiler: worker.compiler().clone(), contract: contract.contract, code })
        })
    }
}
