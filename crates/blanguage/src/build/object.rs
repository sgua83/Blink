//! 正式COFF对象的构建输入与最终产物复用；链接端不参与。
use super::{ArtifactProduct, Publication, Result, identity, produce};
use crate::{file_bytes::{host_path, HostFilePart, HostWriteResult}, module::{CompiledInterface, Imports},
    object::Object, source_path::{self, UnitSpan}};
use std::{cell::{RefCell, UnsafeCell}, io::Error, path::{Path, PathBuf}, sync::OnceLock};
/// 与现有三个-c分支相同的产物选择。
#[derive(Clone, Copy)]
pub enum ObjectKind<'a> {
    Module(&'a [String]),
    Application(&'a str),
    Library { entry: &'a str, prefix: &'a str },
}
pub struct ObjectCompilation {
    pub object: Object,
    pub artifact: PathBuf,
    pub reused: bool,
}
unsafe extern "C" {
    #[link_name = "bootstrap.host_file::write_object_stack_report"]
    fn write_object_stack_report(input: UnitSpan, output: UnitSpan, parent: UnitSpan,
        context: *mut std::ffi::c_void, render: unsafe extern "C" fn(*mut std::ffi::c_void) -> HostFilePart)
        -> HostWriteResult;
}

impl ObjectCompilation {
    #[doc(hidden)]
    pub fn write_stack_report(&self, output: &Path, budget: Option<u64>) -> std::io::Result<()> {
        struct Report<'a> {
            object: &'a Object,
            budget: Option<u64>,
            text: String,
        }

        unsafe extern "C" fn render(context: *mut std::ffi::c_void) -> HostFilePart {
            let report = unsafe { &mut *context.cast::<Report<'_>>() };
            report.text = report.object.stack_report(report.budget);
            report.text.as_bytes().into()
        }

        let input = host_path(&self.artifact)?;
        let parent = host_path(output.parent().unwrap_or(Path::new("")))?;
        let output = host_path(output)?;
        let mut report = Report { object: &self.object, budget, text: String::new() };
        unsafe {
            write_object_stack_report(
                UnitSpan::of(&input[..input.len() - 1]),
                UnitSpan::of(&output[..output.len() - 1]),
                UnitSpan::of(&parent[..parent.len() - 1]),
                std::ptr::from_mut(&mut report).cast(), render,
            )
        }.into_result()
    }
}

fn error(value: impl ToString) -> Error { Error::other(value.to_string()) }
pub fn compile_object(
    path: &Path, root: &Path, dependencies: &[Object], kind: ObjectKind<'_>, output: &Path,
) -> Result<ObjectCompilation> {
    crate::Compiler::available()?.build_object(path, root, dependencies, kind, output)
}
impl crate::Compiler {
    /// Builds one object using the normal inputs, cache and compiler workers.
    /// If this request executes an ordinary-function borrow solve, the observer
    /// receives its start and return on the worker, with the actual function
    /// names and source spans. The return describes the solve, not the build.
    pub fn build_object_observed(
        &self, path: &Path, root: &Path, dependencies: &[Object], kind: ObjectKind<'_>, output: &Path,
        observe: impl for<'a> Fn(crate::compiler::BorrowSolveEvent<'a>) + Send + Sync + 'static,
    ) -> Result<ObjectCompilation> {
        let mut compiler = self.clone();
        compiler.borrow_solve_observer = Some(std::sync::Arc::new(observe));
        compiler.build_object(path, root, dependencies, kind, output)
    }
    pub fn build_object(
        &self, path: &Path, root: &Path, dependencies: &[Object], kind: ObjectKind<'_>, output: &Path,
    ) -> Result<ObjectCompilation> {
        self.build_object_importing(path, root, kind, output, || Imports::new(dependencies))
    }

    /// Builds an object using the declared interfaces of compiled providers.
    pub fn build_object_with_interfaces(
        &self, path: &Path, root: &Path, interfaces: Vec<CompiledInterface>, kind: ObjectKind<'_>, output: &Path,
    ) -> Result<ObjectCompilation> {
        self.build_object_importing(path, root, kind, output, || Imports::interfaces(interfaces))
    }

    fn build_object_importing(
        &self, path: &Path, root: &Path, kind: ObjectKind<'_>, output: &Path,
        load: impl FnOnce() -> crate::codec::Result<Imports> + Send,
    ) -> Result<ObjectCompilation> {
        self.execute(|worker| compile_importing(worker, path, root, kind,
            super::Artifact { path: output, replace_existing: true }, None, load))
            .map_err(|value| match value {
                crate::parallel::Error::Work(error) => error,
                crate::parallel::Error::Resource(value) => Box::new(value) as Box<dyn std::error::Error + Send + Sync>,
            })
    }
}
pub(super) enum PreparedObject {
    Built(ObjectCompilation),
    Module(Box<ModuleEmission>),
}
pub(super) struct ModuleEmission {
    pub(super) contracts: crate::module::ContractBuild,
    pub(super) code: crate::module::ModuleCodeBuild,
    manifest: Vec<u8>,
    artifact: PathBuf,
    replace_existing: bool,
}
impl ModuleEmission {
    pub(super) fn emit(self, worker: &crate::compiler::Worker) -> Result<ObjectCompilation> {
        let Self { contracts, code, manifest, artifact, replace_existing } = self;
        let code = code.assemble();
        let object = contracts.contract.emit(&code, worker).map_err(error)?;
        drop(code);
        let bytes = object.build_bytes(&manifest).map_err(error)?;
        super::publish_generation(&artifact, replace_existing, &bytes, None)?;
        Ok(ObjectCompilation { object, artifact, reused: false })
    }
}

fn compile_importing(
    worker: &crate::compiler::Worker, path: &Path, root: &Path,
    kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: Option<&super::Inputs>,
    load: impl FnOnce() -> crate::codec::Result<Imports>,
) -> Result<ObjectCompilation> {
    match prepare_importing(worker, path, root, kind, output, inputs, load)? {
        PreparedObject::Built(value) => Ok(value),
        PreparedObject::Module(module) => module.emit(worker),
    }
}

pub(super) fn prepare_importing(
    worker: &crate::compiler::Worker, path: &Path, root: &Path,
    kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: Option<&super::Inputs>,
    load: impl FnOnce() -> crate::codec::Result<Imports>,
) -> Result<PreparedObject> {
    let source = declare_importing(worker, path, root, kind, output, inputs, load, None)?;
    build_declared(worker, kind, source)
}

pub(super) struct DeclaredObject {
    pub(super) module: String,
    pub(super) declarations: std::sync::Arc<crate::Declarations>,
    requested: Vec<crate::ast::Result<crate::frontend::ExportRequest>>,
    imports: Imports,
    used: std::cell::RefCell<super::InputDeclarations>,
    path: PathBuf,
    root: PathBuf,
    artifact: PathBuf,
    replace_existing: bool,
}

impl DeclaredObject {
    pub(super) fn interface(&self) -> crate::module::ModuleInterface {
        crate::module::ModuleInterface::declared(&self.declarations, &self.module)
    }
}

pub(super) fn declare_importing(
    worker: &crate::compiler::Worker, path: &Path, root: &Path,
    kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: Option<&super::Inputs>,
    load: impl FnOnce() -> crate::codec::Result<Imports>, jobs: Option<&mut Vec<crate::frontend::WorldJob>>,
) -> Result<DeclaredObject> {
    // .h是模块来源；纯类型模块不依赖伪造的.b。
    let header = source_path::with_extension(path, u16::from(b'h'));
    let (source_path, path, root, artifact) = if inputs.is_some() {
        (path.to_path_buf(), header, root.to_path_buf(), output.path.to_path_buf())
    } else {
        (source_path::absolute(path)?, source_path::canonicalize(&header)?, source_path::canonicalize(root)?, source_path::absolute(output.path)?)
    };
    let imports = load().map_err(|value| crate::ast::Diagnostic {
            source: crate::ast::Source { path: source_path.clone(), text: "".into() },
            span: crate::ast::Span::default(), code: "B270", message: value.to_string(),
        })?;
    let imported = (!imports.modules.is_empty()).then_some(&imports);
    let requests = match kind { ObjectKind::Module(requests) => requests, _ => &[] };
    let used = std::cell::RefCell::default();
    let (declarations, module, requests) = crate::frontend::read_declarations(
        &source_path, &root, imported, requests, worker, inputs, Some(&used),
    )?;
    let requested = requests.map(|request| request.map(std::borrow::Cow::into_owned)).collect();
    let world = crate::frontend::prepare_declared_world(declarations, worker, &source_path, Some(used), jobs)?;
    Ok(DeclaredObject {
        module, declarations: world.declarations, requested, imports,
        used: world.build_declarations.unwrap(), path, root, artifact,
        replace_existing: output.replace_existing,
    })
}

fn reuse_object(
    worker: &crate::compiler::Worker,
    artifact: &Path,
    source: &identity::SourceInputs,
    declarations: &crate::Declarations,
    imported: Option<&Imports>,
    libraries: &mut Option<crate::object::RuntimeLibraries>,
) -> Result<Option<ObjectCompilation>> {
    let Some(bytes) = crate::object::ObjectBytes::read_optional(artifact)? else { return Ok(None); };
    let reader = crate::object::ObjectReader::new(&bytes).map_err(error)?;
    let Some(bytes) = reader.build_inputs().map_err(error)? else { return Ok(None); };
    let Some(stored) = identity::match_source(bytes, source)? else { return Ok(None); };
    let inputs = reader.reuse_inputs().map_err(error)?;
    if !stored.matches_object(declarations, imported, inputs.imports(), || {
        let actual = crate::object::runtime_libraries(worker).map_err(error)?;
        let digest = actual.identity;
        *libraries = Some(actual);
        Ok(digest)
    })? {
        return Ok(None);
    }
    Ok(inputs.restore().map_err(error)?.map(|object| ObjectCompilation {
        object, artifact: artifact.to_path_buf(), reused: true,
    }))
}

pub(super) enum ModulePreparation {
    Reused(ObjectCompilation),
    Source(Box<ModuleSource>),
}

pub(super) struct ModuleSource {
    input: DeclaredObject,
    identity: identity::SourceInputs,
    interface: Option<crate::module::ModuleInterface>,
}

pub(super) fn module_source(
    worker: &crate::compiler::Worker, input: DeclaredObject, instances: &[String],
    interface: Option<crate::module::ModuleInterface>,
) -> Result<Box<ModuleSource>> {
    let world = crate::World::new(input.declarations.clone(), worker.clone());
    let identity = identity::sources(&input.path, &input.root, identity::Selection::Module(instances.to_vec()),
        worker.compiler().max_parameter_bytes(), &world, &input.module, true)?;
    Ok(Box::new(ModuleSource { input, identity, interface }))
}

pub(super) fn prepare_module(
    worker: &crate::compiler::Worker, input: DeclaredObject, instances: &[String],
    interface: Option<crate::module::ModuleInterface>,
) -> Result<ModulePreparation> {
    let source = module_source(worker, input, instances, interface)?;
    let input = &source.input;
    let imported = (!input.imports.modules.is_empty()).then_some(&input.imports);
    let (reused, _) = produce::<_, _, Vec<u8>>(
        &input.artifact, input.replace_existing, None,
        |libraries| Ok(reuse_object(worker, &input.artifact, &source.identity, &input.declarations, imported, libraries)?
            .map(|object| ArtifactProduct { value: Some(object), publication: None })),
        |_| Ok(ArtifactProduct { value: None, publication: None }),
    )?;
    if let Some(object) = reused {
        return Ok(ModulePreparation::Reused(object));
    }
    Ok(ModulePreparation::Source(source))
}

struct BindingReceipt {
    instances: crate::ast::Result<crate::check::BoundModuleInstances>,
    declarations: super::InputDeclarations,
}

enum InstanceWork {
    Arguments(crate::check::ModuleInstanceArguments),
    Bound(crate::ast::Result<crate::generics::Instance>, super::InputDeclarations),
}

struct InstanceBindings {
    declaration: u64,
    plan: crate::check::ModulePlan,
    work: Vec<UnsafeCell<Option<InstanceWork>>>,
}

// The B graph gives each instance slot to one job, then joins all jobs before moving the slots.
unsafe impl Sync for InstanceBindings {}

enum BindingOutput {
    Bound(BindingReceipt),
    Expanded(InstanceBindings, super::InputDeclarations),
}

impl BindingOutput {
    fn finish(self) -> BindingReceipt {
        match self {
            Self::Bound(receipt) => receipt,
            Self::Expanded(expanded, mut declarations) => {
                let instances = expanded.work.into_iter().map(|slot| {
                    let Some(InstanceWork::Bound(instance, used)) = slot.into_inner() else { unreachable!() };
                    declarations.merge(used);
                    instance
                }).collect::<crate::ast::Result<Vec<_>>>();
                BindingReceipt {
                    instances: instances.map(|instances| crate::check::BoundModuleInstances::new(instances, expanded.plan)),
                    declarations,
                }
            }
        }
    }
}

pub(super) struct ModuleBindings {
    source: Box<ModuleSource>,
    work: Vec<(crate::check::ModuleBinding, OnceLock<BindingOutput>)>,
}

impl ModuleSource {
    pub(super) fn bind(self: Box<Self>) -> ModuleBindings {
        let work = crate::check::module_bindings(&self.input.declarations, &self.input.module,
            self.input.requested.len()).into_iter().map(|binding| (binding, OnceLock::new())).collect();
        ModuleBindings { source: self, work }
    }

    fn complete(
        self,
        worker: &crate::compiler::Worker,
        build: impl FnOnce(&crate::World, &str, crate::frontend::ExportRequests<'_>, Option<&Imports>, crate::module::ModuleInterface)
            -> crate::ast::Result<(crate::module::ContractBuild, crate::module::ModuleBody)>,
    ) -> Result<ModuleEmission> {
        let Self { input, identity: source, interface } = self;
        let DeclaredObject { module, declarations, requested, imports, used, artifact, replace_existing, .. } = input;
        let imported = (!imports.modules.is_empty()).then_some(&imports);
        let mut world = crate::World::new(declarations, worker.clone());
        world.build_declarations = Some(used);
        let interface = interface.unwrap_or_else(|| crate::module::ModuleInterface::declared(&world.declarations, &module));
        let requests = crate::frontend::ExportRequests::Owned(requested.into_iter());
        let (contract, body) = build(&world, &module, requests, imported, interface)?;
        let direct = world.build_declarations.as_ref().unwrap().borrow();
        let declarations = super::used_declarations(&world, &direct);
        let imports = identity::references(&world.declarations, imported,
            contract.contract.definitions.imports.keys(), declarations.iter());
        let manifest = identity::encode(&source, &imports, None, &declarations);
        Ok(ModuleEmission { contracts: contract, code: body.into_build(), manifest, artifact, replace_existing })
    }
}

impl ModuleBindings {
    pub(super) fn declarations(&self) -> &std::sync::Arc<crate::Declarations> { &self.source.input.declarations }

    pub(super) fn len(&self) -> usize { self.work.len() }

    pub(super) fn bind(&self, worker: &crate::compiler::Worker, index: usize) -> usize {
        let (binding, output) = &self.work[index];
        let input = &self.source.input;
        let mut world = crate::World::new(input.declarations.clone(), worker.clone());
        world.build_declarations = Some(RefCell::default());
        let instances = match *binding {
            crate::check::ModuleBinding::Declaration { index, plan } => {
                match unsafe { world.run(crate::check::module_instance_arguments(&world, index)) } {
                    Ok(arguments) if arguments.len() > 1 => {
                        let count = arguments.len();
                        output.get_or_init(|| BindingOutput::Expanded(InstanceBindings {
                            declaration: index, plan,
                            work: arguments.into_iter()
                                .map(|input| UnsafeCell::new(Some(InstanceWork::Arguments(input)))).collect(),
                        }, world.build_declarations.unwrap().into_inner()));
                        return count;
                    }
                    Ok(mut arguments) => arguments.pop().map(|argument|
                        unsafe { world.run(crate::check::bind_module_instance(&world, index, argument)) }
                    ).transpose().map(|instance| crate::check::BoundModuleInstances::new(instance.into_iter().collect(), plan)),
                    Err(error) => Err(error),
                }
            }
            crate::check::ModuleBinding::Requested(_) => {
                let imported = (!input.imports.modules.is_empty()).then_some(&input.imports);
                unsafe { world.run(crate::check::bind_module_instances(
                    &world, &input.module, imported, &input.requested, *binding,
                )) }
            }
        };
        output.get_or_init(|| BindingOutput::Bound(BindingReceipt {
            instances, declarations: world.build_declarations.unwrap().into_inner(),
        }));
        0
    }

    /// The graph hands each concrete instance input to one job.
    pub(super) unsafe fn bind_instance(&self, worker: &crate::compiler::Worker, declaration: usize, index: usize) {
        let BindingOutput::Expanded(instances, _) = self.work[declaration].1.get().unwrap() else { unreachable!() };
        let slot = unsafe { &mut *instances.work[index].get() };
        let Some(InstanceWork::Arguments(arguments)) = slot.take() else { unreachable!() };
        let mut world = crate::World::new(self.source.input.declarations.clone(), worker.clone());
        world.build_declarations = Some(RefCell::default());
        let instance = unsafe { world.run(crate::check::bind_module_instance(&world, instances.declaration, arguments)) };
        *slot = Some(InstanceWork::Bound(instance, world.build_declarations.unwrap().into_inner()));
    }

    pub(super) fn prepare(self, worker: &crate::compiler::Worker) -> Result<ModuleViews> {
        let Self { mut source, work } = self;
        let mut bindings = work.into_iter().map(|(_, output)| output.into_inner().unwrap().finish());
        let mut world = crate::World::new(source.input.declarations.clone(), worker.clone());
        world.build_declarations = Some(std::mem::take(&mut source.input.used));
        let views = unsafe { world.run(crate::check::prepare_module_views(&world, async || {
            let receipt = bindings.next()?;
            world.build_declarations.as_ref().unwrap().borrow_mut().merge(receipt.declarations);
            Some(receipt.instances)
        })) }?;
        source.input.used = world.build_declarations.take().unwrap();
        Ok(ModuleViews { source, views })
    }
}

pub(super) struct ModuleViews {
    source: Box<ModuleSource>,
    views: crate::check::ModuleViews,
}

impl ModuleViews {
    pub(super) fn len(&self) -> usize { self.views.len() }

    pub(super) fn dependencies(&self) -> &[crate::check::ViewDependency] { self.views.dependencies() }

    pub(super) fn solve(&self, worker: &crate::compiler::Worker, index: usize) {
        self.views.solve(worker, index);
    }

    pub(super) fn finish(self, worker: &crate::compiler::Worker) -> Result<ModuleEmission> {
        let Self { source, views } = self;
        source.complete(worker, |world, module, _, _, interface| {
            unsafe { world.run(crate::check::finish_module_views(world, module, interface, views)) }
        })
    }
}

pub(super) fn build_declared(
    worker: &crate::compiler::Worker, kind: ObjectKind<'_>, source: DeclaredObject,
) -> Result<PreparedObject> {
    let selection = match kind {
        ObjectKind::Module(instances) => {
            return match prepare_module(worker, source, instances, None)? {
                ModulePreparation::Reused(object) => Ok(PreparedObject::Built(object)),
                ModulePreparation::Source(input) => {
                    let path = input.input.path.clone();
                    let emission = input.complete(worker, |world, module, requests, imported, interface| {
                        unsafe { world.run(crate::check::compile_native_module(world, module, requests, imported, interface)) }
                    })?;
                    emission.contracts.finish(worker)?;
                    emission.code.prepare(worker, &path)?;
                    Ok(PreparedObject::Module(Box::new(emission)))
                }
            };
        }
        ObjectKind::Application(entry) => identity::Selection::Application(entry.into()),
        ObjectKind::Library { entry, prefix } => identity::Selection::Library {
            entry: entry.into(), prefix: prefix.into(),
        },
    };
    let DeclaredObject { module, declarations, imports, used, path, root, artifact, replace_existing, .. } = source;
    let imported = (!imports.modules.is_empty()).then_some(&imports);
    let mut world = crate::World::new(declarations, worker.clone());
    world.build_declarations = Some(used);
    let definitions = &world.declarations;
    let source = identity::sources(&path, &root, selection,
        worker.compiler().max_parameter_bytes(), &world, &module, false)?;
    let (object, _) = produce(
        &artifact, replace_existing, None,
        |libraries| Ok(reuse_object(worker, &artifact, &source, definitions, imported, libraries)?
            .map(|value| ArtifactProduct { value, publication: None })),
        |libraries| {
            let (object, native) = match kind {
                ObjectKind::Application(entry) => {
                    crate::compile_world(&world, module, false, Some((crate::EntryKind::Application, entry)), None)?
                        .applications.remove(0).compile_in(worker, libraries.take()).map_err(error)?
                }
                ObjectKind::Library { entry, prefix } => {
                    let compilation = crate::compile_world(&world, module, true, Some((crate::EntryKind::Domain, entry)), None)?;
                    let program = compilation.programs.first()
                        .ok_or_else(|| Error::other("DLL 编译需要无前置条件的具体 program"))?;
                    crate::dll::compile_in(worker, program, prefix, libraries.take()).map_err(error)?
                }
                ObjectKind::Module(_) => unreachable!(),
            };
            let direct = world.build_declarations.as_ref().unwrap().borrow();
            let declarations = super::used_declarations(&world, &direct);
            let imports = identity::references(definitions, imported, object.imports.keys().map(String::as_str), declarations.iter());
            let stored = identity::encode(&source, &imports, native.as_ref(), &declarations);
            let bytes = object.build_bytes(&stored).map_err(error)?;
            Ok(ArtifactProduct {
                value: ObjectCompilation { object, artifact: artifact.clone(), reused: false },
                publication: Some(Publication { bytes, identity: None }),
            })
        },
    )?;
    Ok(PreparedObject::Built(object))
}
