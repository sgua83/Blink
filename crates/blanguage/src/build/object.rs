//! 正式COFF对象的构建输入与最终产物复用；链接端不参与。
use super::{ArtifactProduct, Publication, Result, identity, produce};
use crate::{file_bytes::{host_path, HostFilePart, HostWriteResult}, module::{CompiledInterface, Imports},
    object::Object, source_path::{self, UnitSpan}};
use std::{cell::Cell, io::Error, path::{Path, PathBuf}};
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
    pub(super) contract: crate::module::ModuleContract,
    emission: Cell<Option<(crate::module::ModuleBody, Vec<u8>)>>,
    artifact: PathBuf,
    replace_existing: bool,
}
impl ModuleEmission {
    // The direct caller and the graph's emission job each take this payload once.
    pub(super) unsafe fn emit(&self, worker: &crate::compiler::Worker) -> Result<ObjectCompilation> {
        let (body, manifest) = unsafe { self.emission.take().unwrap_unchecked() };
        let code = body.prepare(worker)?;
        let object = self.contract.emit(&code, worker).map_err(error)?;
        drop(code);
        let bytes = object.build_bytes(&manifest).map_err(error)?;
        super::publish_generation(&self.artifact, self.replace_existing, &bytes, None)?;
        Ok(ObjectCompilation { object, artifact: self.artifact.clone(), reused: false })
    }
}

fn compile_importing(
    worker: &crate::compiler::Worker, path: &Path, root: &Path,
    kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: Option<&super::Inputs>,
    load: impl FnOnce() -> crate::codec::Result<Imports>,
) -> Result<ObjectCompilation> {
    match prepare_importing(worker, path, root, kind, output, inputs, load)? {
        PreparedObject::Built(value) => Ok(value),
        PreparedObject::Module(module) => unsafe { module.emit(worker) },
    }
}

pub(super) fn prepare_importing(
    worker: &crate::compiler::Worker, path: &Path, root: &Path,
    kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: Option<&super::Inputs>,
    load: impl FnOnce() -> crate::codec::Result<Imports>,
) -> Result<PreparedObject> {
    let source = declare_importing(worker, path, root, kind, output, inputs, load)?;
    build_declared(worker, kind, source, None)
}

pub(super) struct DeclaredObject {
    pub(super) module: String,
    declarations: crate::Declarations,
    requested: Vec<crate::ast::Result<crate::frontend::ExportRequest>>,
    imports: Imports,
    used: std::cell::RefCell<super::InputDeclarations>,
    source_path: PathBuf,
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
    load: impl FnOnce() -> crate::codec::Result<Imports>,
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
    Ok(DeclaredObject {
        module, declarations, requested, imports, used, source_path, path, root, artifact,
        replace_existing: output.replace_existing,
    })
}

pub(super) fn build_declared(
    worker: &crate::compiler::Worker, kind: ObjectKind<'_>, source: DeclaredObject,
    interface: Option<crate::module::ModuleInterface>,
) -> Result<PreparedObject> {
    let DeclaredObject {
        module, declarations, requested, imports, used, source_path, path, root, artifact, replace_existing,
    } = source;
    let imported = (!imports.modules.is_empty()).then_some(&imports);
    let world = crate::frontend::prepare_declared_world(declarations, worker, &source_path, Some(used))?;
    let requests = crate::frontend::ExportRequests::Owned(requested.into_iter());
    let definitions = &world.declarations;
    let selection = match kind {
        ObjectKind::Module(instances) => identity::Selection::Module(instances.to_vec()),
        ObjectKind::Application(entry) => identity::Selection::Application(entry.into()),
        ObjectKind::Library { entry, prefix } => identity::Selection::Library {
            entry: entry.into(), prefix: prefix.into(),
        },
    };
    let source = identity::sources(&path, &root, selection,
        worker.compiler().max_parameter_bytes(), &world, &module, matches!(kind, ObjectKind::Module(_)))?;
    let (prepared, _) = produce(
        &artifact, replace_existing, None,
        |libraries| {
            let Some(bytes) = crate::object::ObjectBytes::read_optional(&artifact)? else { return Ok(None); };
            let reader = crate::object::ObjectReader::new(&bytes).map_err(error)?;
            let Some(bytes) = reader.build_inputs().map_err(error)? else { return Ok(None); };
            let Some(stored) = identity::match_source(bytes, &source)? else { return Ok(None); };
            let inputs = reader.reuse_inputs().map_err(error)?;
            if !stored.matches_object(definitions, imported, inputs.imports(), || {
                let actual = crate::object::runtime_libraries(worker).map_err(error)?;
                let digest = actual.identity;
                *libraries = Some(actual);
                Ok(digest)
            })? {
                return Ok(None);
            }
            Ok(inputs.restore().map_err(error)?.map(|object| ArtifactProduct {
                value: PreparedObject::Built(ObjectCompilation { object, artifact: artifact.clone(), reused: true }),
                publication: None,
            }))
        },
        |libraries| {
            let (object, native) = match kind {
                ObjectKind::Module(_) => {
                    let interface = interface.unwrap_or_else(|| crate::module::ModuleInterface::declared(definitions, &module));
                    let (contract, body) = unsafe {
                        world.run(crate::check::compile_native_module(&world, &module, requests, imported, interface))
                    }?;
                    let direct = world.build_declarations.as_ref().unwrap().borrow();
                    let declarations = super::used_declarations(&world, &direct);
                    let imports = identity::references(definitions, imported,
                        contract.definitions.imports.keys(), declarations.iter());
                    let manifest = identity::encode(&source, &imports, None, &declarations);
                    return Ok(ArtifactProduct {
                        value: PreparedObject::Module(Box::new(ModuleEmission {
                            contract,
                            emission: Cell::new(Some((body, manifest))),
                            artifact: artifact.clone(),
                            replace_existing,
                        })),
                        publication: None,
                    });
                }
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
            };
            let direct = world.build_declarations.as_ref().unwrap().borrow();
            let declarations = super::used_declarations(&world, &direct);
            let imports = identity::references(definitions, imported, object.imports.keys().map(String::as_str), declarations.iter());
            let stored = identity::encode(&source, &imports, native.as_ref(), &declarations);
            let bytes = object.build_bytes(&stored).map_err(error)?;
            Ok(ArtifactProduct {
                value: PreparedObject::Built(ObjectCompilation { object, artifact: artifact.clone(), reused: false }),
                publication: Some(Publication { bytes, identity: None }),
            })
        },
    )?;
    Ok(prepared)
}
