//! 正式入口构建：复用实际源码与公开合同编译，原链接器消费当前模块代码。
mod object {
    //! 正式COFF对象的构建输入与最终产物复用；链接端不参与。
    use std::sync::Arc;
    use super::{ArtifactPublication, Result, identity, produce, publish};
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
            self.build_object_graph(path, root, kind, output, Imports::new(dependencies))
        }

        /// Builds an object using the declared interfaces of compiled providers.
        pub fn build_object_with_interfaces(
            &self, path: &Path, root: &Path, interfaces: Vec<CompiledInterface>, kind: ObjectKind<'_>, output: &Path,
        ) -> Result<ObjectCompilation> {
            self.build_object_graph(path, root, kind, output, Imports::interfaces(interfaces))
        }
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
            publish(&artifact, replace_existing, &bytes, None, ArtifactPublication::Generation)?;
            Ok(ObjectCompilation { object, artifact, reused: false })
        }
    }

    pub(super) fn prepare_importing(
        worker: &crate::compiler::Worker, path: &Path, root: &Path,
        kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: &super::Inputs,
        load: impl FnOnce() -> crate::codec::Result<Imports>,
    ) -> Result<ObjectCompilation> {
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
        kind: ObjectKind<'_>, output: super::Artifact<'_>, inputs: &super::Inputs,
        load: impl FnOnce() -> crate::codec::Result<Imports>, jobs: Option<&mut Vec<crate::frontend::WorldJob>>,
    ) -> Result<DeclaredObject> {
        // .h是模块来源；纯类型模块不依赖伪造的.b。
        let header = source_path::with_extension(path, u16::from(b'h'));
        let artifact = output.path.to_path_buf();
        let imports = load().map_err(|value| crate::ast::Diagnostic {
                source: crate::ast::Source { path: path.to_path_buf(), text: "".into() },
                span: crate::ast::Span::default(), code: "B270", message: value.to_string(),
            })?;
        let imported = (!imports.modules.is_empty()).then_some(&imports);
        let requests = match kind { ObjectKind::Module(requests) => requests, _ => &[] };
        let used = std::cell::RefCell::default();
        let (declarations, module, requests) = crate::frontend::read_declarations(
            path, root, imported, requests, worker, Some(inputs), Some(&used),
        )?;
        let requested = requests.map(|request| request.map(std::borrow::Cow::into_owned)).collect();
        let world = crate::frontend::prepare_declared_world(declarations, worker, path, Some(used), jobs)?;
        Ok(DeclaredObject {
            module, declarations: world.declarations, requested, imports,
            used: world.build_declarations.unwrap(), path: header, root: root.to_path_buf(), artifact,
            replace_existing: output.replace_existing,
        })
    }

    fn reuse_object(
        artifact: &Path,
        source: &identity::SourceInputs,
        declarations: &crate::Declarations,
        imported: Option<&Imports>,
    ) -> Result<Option<ObjectCompilation>> {
        let Some(bytes) = crate::object::ObjectBytes::read_optional(artifact)? else { return Ok(None); };
        let reader = crate::object::ObjectReader::new(&bytes).map_err(error)?;
        let Some(bytes) = reader.build_inputs().map_err(error)? else { return Ok(None); };
        let Some(stored) = identity::match_source(bytes, source)? else { return Ok(None); };
        let inputs = reader.reuse_inputs().map_err(error)?;
        if !stored.matches_object(declarations, imported, inputs.imports()) {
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
        let (reused, _) = produce(
            input.replace_existing, (),
            |_| reuse_object(&input.artifact, &source.identity, &input.declarations, imported)
                .map(|value| value.map(Some)),
            |_| Ok(None),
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
            Ok(ModuleViews { source, views: Arc::new(views) })
        }
    }

    pub(super) struct ModuleViews {
        source: Box<ModuleSource>,
        views: Arc<crate::check::ModuleViews>,
    }

    impl ModuleViews {
        pub(super) fn len(&self) -> usize { self.views.len() }

        pub(super) fn dependencies(&self) -> &[crate::check::ViewDependency] { self.views.dependencies() }

        pub(super) fn solve(&self, worker: &crate::compiler::Worker, index: usize) {
            self.views.solve(worker, index);
        }

        pub(super) fn view_jobs(&self) -> Arc<crate::check::ModuleViews> { self.views.clone() }

        pub(super) fn finish(self, worker: &crate::compiler::Worker) -> Result<ModuleEmission> {
            let Self { source, views } = self;
            let views = Arc::into_inner(views).expect("all view jobs have finished");
            source.complete(worker, |world, module, _, _, interface| {
                unsafe { world.run(crate::check::finish_module_views(world, module, interface, views)) }
            })
        }
    }

    fn build_declared(
        worker: &crate::compiler::Worker, kind: ObjectKind<'_>, source: DeclaredObject,
    ) -> Result<ObjectCompilation> {
        let selection = match kind {
            ObjectKind::Module(_) => unreachable!("B plans module objects through their published contracts"),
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
            replace_existing, (),
            |_| reuse_object(&artifact, &source, definitions, imported),
            |_| {
                let object = match kind {
                    ObjectKind::Application(entry) => {
                        crate::compile_world(&world, module, false, Some((crate::EntryKind::Application, entry)), None)?
                            .applications.remove(0).compile_in(worker).map_err(error)?
                    }
                    ObjectKind::Library { entry, prefix } => {
                        let compilation = crate::compile_world(&world, module, true, Some((crate::EntryKind::Domain, entry)), None)?;
                        let program = compilation.programs.first()
                            .ok_or_else(|| Error::other("DLL 编译需要无前置条件的具体 program"))?;
                        crate::dll::compile_in(worker, program, prefix).map_err(error)?
                    }
                    ObjectKind::Module(_) => unreachable!(),
                };
                let direct = world.build_declarations.as_ref().unwrap().borrow();
                let declarations = super::used_declarations(&world, &direct);
                let imports = identity::references(definitions, imported, object.imports.keys().map(String::as_str), declarations.iter());
                let stored = identity::encode(&source, &imports, None, &declarations);
                let bytes = object.build_bytes(&stored).map_err(error)?;
                publish(&artifact, replace_existing, &bytes, None, ArtifactPublication::Generation)?;
                Ok(ObjectCompilation { object, artifact: artifact.clone(), reused: false })
            },
        )?;
        Ok(object)
    }
}
mod identity {
    //! 构建输入只交接已消费的声明与实际实现；COFF和入口映像共用同一编码。
    use super::{ByteField, UsedDeclarations, UsedDeclarationIter, Result};
    use crate::{frontend::declarations::{ResolutionCatalog, import_name}, names::Bytes};
    use std::{ffi::c_void, io::Error, ptr};
    #[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub enum Declaration {
        Constant(String),
        Record(String),
        TypeSet(String),
        External(String),
        Implementation(String),
        ValueName { name: String, module: String, imports: Vec<String> },
        RecordName { name: String, module: String, imports: Vec<String> },
        TypeSetName { name: String, module: String, imports: Vec<String> },
        CompiledContract { name: String, provider: String },
    }
    impl Declaration {
        fn fields(&self) -> (u32, &str, Option<(&str, &[String])>) {
            match self {
                Self::Constant(name) => (0, name, None),
                Self::Record(name) => (1, name, None),
                Self::TypeSet(name) => (2, name, None),
                Self::External(name) => (3, name, None),
                Self::ValueName { name, module, imports } => (4, name, Some((module, imports))),
                Self::RecordName { name, module, imports } => (5, name, Some((module, imports))),
                Self::TypeSetName { name, module, imports } => (6, name, Some((module, imports))),
                Self::Implementation(name) => (7, name, None),
                Self::CompiledContract { name, provider } => (8, name, Some((provider, &[]))),
            }
        }
    }

    /// The original build request, not a target inferred from a file extension.
    #[derive(Clone, Debug, PartialEq, Eq)]
    pub enum Selection {
        Application(String),
        Module(Vec<String>),
        Library { entry: String, prefix: String },
        Entry { entry: String, target: String },
    }
    #[derive(Clone, Debug, PartialEq, Eq)]
    pub struct SourceInput {
        pub module: String,
        /// Native OsStr encoding, preserved without lossy Unicode replacement.
        pub path: Vec<u8>,
        pub scope: String,
        /// Hash of the source portion named by scope, not necessarily the full file.
        pub fingerprint: [u8; 32],
    }
    #[derive(Clone, Debug, PartialEq, Eq)]
    pub struct SourceInputs {
        pub path: Vec<u8>,
        pub root: Vec<u8>,
        pub working_directory: Vec<u8>,
        pub module: String,
        pub compiler: String,
        pub max_parameter_bytes: u32,
        pub selection: Selection,
        pub sources: Vec<SourceInput>,
        pub requirements: Vec<(String, String)>,
    }
    pub struct Inputs {
        pub source: SourceInputs,
        pub imports: [u8; 32],
        pub native: Option<[u8; 32]>,
        pub declarations: Vec<Declaration>,
    }
    #[repr(C)]
    struct CompiledSymbol {
        name: ByteField,
        provider: ByteField,
        contract: ByteField,
        declaration: ByteField,
    }

    #[repr(C)]
    struct ReferenceKey {
        name: ByteField,
        module_name: ByteField,
        imports: *const c_void,
        import_count: usize,
        tag: u32,
    }

    #[repr(C)]
    struct FunctionReference {
        declaration: ByteField,
        constant: u32,
        external: u32,
        implementation: u32,
        execution: u32,
    }

    #[repr(C)]
    struct ReferenceHost<'a> {
        symbol_stream: *mut c_void,
        context: *const c_void,
        next_symbol: unsafe extern "C" fn(*mut c_void) -> ByteField,
        symbol: unsafe extern "C" fn(*const c_void, ByteField) -> CompiledSymbol,
        requirement: unsafe extern "C" fn(*const c_void, ByteField, ByteField) -> u32,
        function: unsafe extern "C" fn(*const c_void, ByteField) -> FunctionReference,
        record: unsafe extern "C" fn(*const c_void, ByteField) -> ByteField,
        type_set: unsafe extern "C" fn(*const c_void, ByteField) -> ByteField,
        contract: unsafe extern "C" fn(*const c_void, ByteField, ByteField) -> ByteField,
        value_names: ResolutionCatalog<'a>,
        record_names: ResolutionCatalog<'a>,
        type_set_names: ResolutionCatalog<'a>,
    }

    #[repr(C)]
    struct ReferenceEntries {
        stream: *mut c_void,
        next: unsafe extern "C" fn(*mut c_void) -> ReferenceKey,
        name: unsafe extern "C" fn(*const c_void, u64) -> Bytes,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.build_dependencies::dependency_digest"]
        fn dependency_digest(declaration_count: usize, imported: u32, host: ReferenceHost<'_>,
            entries: ReferenceEntries, output: &mut [u8; 32]);
    }

    type NameField = unsafe extern "C" fn(*const c_void, usize) -> ByteField;

    unsafe extern "C" fn name_field(names: *const c_void, index: usize) -> ByteField {
        let name = unsafe { &*names.cast::<String>().add(index) };
        name.as_bytes().into()
    }

    struct ReferenceSources<'a> {
        declarations: &'a crate::Declarations,
        imported: Option<&'a crate::module::Imports>,
    }

    pub(super) const ABSENT: ByteField = ByteField { bytes: ptr::null(), length: 0 };

    pub(super) unsafe fn reference_text(field: &ByteField) -> &str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(field.bytes, field.length)) }
    }

    unsafe extern "C" fn next_symbol<'a, I: Iterator<Item = &'a str>>(stream: *mut c_void) -> ByteField {
        unsafe { &mut *stream.cast::<I>() }.next().map_or(ABSENT, |name| name.as_bytes().into())
    }

    unsafe extern "C" fn next_declaration<'a, I: Iterator<Item = &'a Declaration>>(stream: *mut c_void) -> ReferenceKey {
        match unsafe { &mut *stream.cast::<I>() }.next() {
            Some(entry) => {
                let (tag, name, scope) = entry.fields();
                let (module_name, imports, import_count) = scope.map_or((ABSENT, ptr::null(), 0), |(module, imports)| {
                    (module.as_bytes().into(), imports.as_ptr().cast(), imports.len())
                });
                ReferenceKey { name: name.as_bytes().into(), module_name, imports, import_count, tag }
            }
            None => ReferenceKey { name: ABSENT, module_name: ABSENT, imports: ptr::null(), import_count: 0, tag: 0 },
        }
    }

    unsafe extern "C" fn reference_symbol(context: *const c_void, symbol: ByteField) -> CompiledSymbol {
        let source = unsafe { &*context.cast::<ReferenceSources<'_>>() };
        let symbol = unsafe { reference_text(&symbol) };
        match source.declarations.compiled_function(symbol) {
            Some((name, definition, contract)) => {
                let span = definition.function.span();
                CompiledSymbol {
                    name: name.as_bytes().into(),
                    provider: definition.module.as_bytes().into(),
                    contract: contract.into(),
                    declaration: definition.source.text[span.start..span.end].as_bytes().into(),
                }
            }
            None => CompiledSymbol { name: ABSENT, provider: ABSENT, contract: ABSENT, declaration: ABSENT },
        }
    }

    unsafe extern "C" fn reference_requirement(context: *const c_void, provider: ByteField, name: ByteField) -> u32 {
        let source = unsafe { &*context.cast::<ReferenceSources<'_>>() };
        let (provider, name) = unsafe { (reference_text(&provider), reference_text(&name)) };
        source.imported.and_then(|imports| imports.modules.get(provider))
            .and_then(|module| module.interface.requirements.get(name))
            .map_or(0, |requirement| *requirement as u32 + 1)
    }

    unsafe extern "C" fn reference_function(context: *const c_void, name: ByteField) -> FunctionReference {
        let source = unsafe { &*context.cast::<ReferenceSources<'_>>() };
        let name = unsafe { reference_text(&name) };
        match source.declarations.functions.get(name) {
            Some(definition) => {
                let function = &definition.function;
                let span = function.span();
                FunctionReference {
                    declaration: definition.source.text[span.start..span.end].as_bytes().into(),
                    constant: u32::from(function.kind() == crate::ast::FunctionKind::Constant),
                    external: u32::from(function.external().is_some()),
                    implementation: u32::from(function.body().is_some()),
                    execution: definition.execution as u32,
                }
            }
            None => FunctionReference { declaration: ABSENT, constant: 0, external: 0, implementation: 0, execution: 0 },
        }
    }

    unsafe extern "C" fn reference_record(context: *const c_void, name: ByteField) -> ByteField {
        let source = unsafe { &*context.cast::<ReferenceSources<'_>>() };
        let name = unsafe { reference_text(&name) };
        source.declarations.records.get(name).map_or(ABSENT, |(record, source, ..)| {
            let span = record.span();
            source.text[span.start..span.end].as_bytes().into()
        })
    }

    unsafe extern "C" fn reference_type_set(context: *const c_void, name: ByteField) -> ByteField {
        let source = unsafe { &*context.cast::<ReferenceSources<'_>>() };
        let name = unsafe { reference_text(&name) };
        source.declarations.type_sets.get(name).map_or(ABSENT, |(set, source, ..)| {
            let span = set.span();
            source.text[span.start..span.end].as_bytes().into()
        })
    }

    unsafe extern "C" fn reference_contract(context: *const c_void, provider: ByteField, name: ByteField) -> ByteField {
        let source = unsafe { &*context.cast::<ReferenceSources<'_>>() };
        let (provider, name) = unsafe { (reference_text(&provider), reference_text(&name)) };
        source.imported.and_then(|imports| imports.modules.get(provider))
            .and_then(|module| module.definitions.get(name))
            .map_or(ABSENT, |bytes| bytes.as_slice().into())
    }

    fn reference_host<'a, 'symbol, S>(
        sources: &'a ReferenceSources<'_>, symbols: &mut S,
    ) -> ReferenceHost<'a>
    where
        S: Iterator<Item = &'symbol str>,
    {
        ReferenceHost {
            symbol_stream: ptr::from_mut(symbols).cast(),
            context: ptr::from_ref(sources).cast(),
            next_symbol: next_symbol::<S>,
            symbol: reference_symbol,
            requirement: reference_requirement,
            function: reference_function,
            record: reference_record,
            type_set: reference_type_set,
            contract: reference_contract,
            value_names: sources.declarations.functions.resolution_catalog(),
            record_names: sources.declarations.records.resolution_catalog(),
            type_set_names: sources.declarations.type_sets.resolution_catalog(),
        }
    }

    pub(super) fn references<'symbol, 'declaration, S, D>(
        declarations: &crate::Declarations, imported: Option<&crate::module::Imports>, symbols: S, mut used: D,
    ) -> [u8; 32]
    where
        S: IntoIterator<Item = &'symbol str>,
        D: ExactSizeIterator<Item = &'declaration Declaration>,
    {
        let sources = ReferenceSources { declarations, imported };
        let mut symbols = symbols.into_iter();
        let host = reference_host(&sources, &mut symbols);
        let entries = ReferenceEntries {
            stream: ptr::from_mut(&mut used).cast(), next: next_declaration::<D>, name: import_name,
        };
        let mut digest = [0; 32];
        unsafe { dependency_digest(used.len(), u32::from(imported.is_some()), host, entries, &mut digest) };
        digest
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.build_dependencies::matches_dependency_reuse"]
        fn matches_dependency_reuse(declarations: ByteField, count: usize, imported: u32, host: ReferenceHost<'_>, expected: *const [u8; 32]) -> bool;
    }

    impl ReuseInputs<'_> {
        pub(super) fn matches_object<'symbol>(
            &self, declarations: &crate::Declarations, imported: Option<&crate::module::Imports>,
            symbols: impl Iterator<Item = &'symbol str>,
        ) -> bool {
            self.manifest.native_digest.is_null() && self.matches_entry(declarations, imported, symbols)
        }

        pub(super) fn matches_entry<'symbol>(
            &self, declarations: &crate::Declarations, imported: Option<&crate::module::Imports>,
            symbols: impl Iterator<Item = &'symbol str>,
        ) -> bool {
            let sources = ReferenceSources { declarations, imported };
            let mut symbols = symbols;
            let host = reference_host(&sources, &mut symbols);
            let declarations = &self.manifest.declarations;
            unsafe { matches_dependency_reuse(ByteField { bytes: declarations.bytes.bytes, length: declarations.bytes.length }, declarations.count,
                u32::from(imported.is_some()), host, self.manifest.imports_digest.cast()) }
        }
    }

    #[repr(C)]
    struct SourceFile {
        source: *const c_void,
        name: ByteField,
    }

    #[repr(C)]
    struct SourceContent {
        source: *const c_void,
        text: ByteField,
    }

    #[repr(C)]
    struct ModuleSources {
        interface: SourceContent,
        implementation: SourceContent,
    }

    #[repr(C)]
    struct SourceDefinition {
        source: *const c_void,
        name: ByteField,
        start: usize,
        signature_end: usize,
        constant: u32,
        external: u32,
    }

    impl SourceDefinition {
        fn declaration(source: &crate::ast::Source, start: usize) -> Self {
            Self { source: ptr::from_ref(source).cast(), name: ABSENT,
                start, signature_end: usize::MAX, constant: 0, external: 0 }
        }
    }

    #[repr(C)]
    struct SourceRequirement {
        name: ByteField,
        public: u32,
        root: u32,
        execution: u32,
    }

    #[repr(u32)]
    #[allow(dead_code)] // The B source capture selects the projected range.
    enum SourceScope { Full, Preamble, Signatures }

    #[repr(C)]
    struct SourceHost {
        output: *mut c_void,
        declarations: *mut c_void,
        requirements: *mut c_void,
        module_sources: unsafe extern "C" fn(*const c_void) -> ModuleSources,
        next_definition: unsafe extern "C" fn(*mut c_void) -> SourceDefinition,
        next_requirement: unsafe extern "C" fn(*mut c_void) -> SourceRequirement,
        path_order: unsafe extern "C" fn(*const *const crate::ast::Source, *const *const crate::ast::Source) -> i32,
        text_range: unsafe extern "C" fn(*const c_void, usize, usize) -> ByteField,
        emit_source: unsafe extern "C" fn(*mut c_void, SourceFile, SourceScope, *const [u8; 32]),
        emit_requirement: unsafe extern "C" fn(*mut c_void, ByteField, u32),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.build_dependencies::capture_sources"]
        fn capture_sources(
            modules: &crate::frontend::declarations::Catalog, root: ByteField, host: SourceHost, exports: u32,
        );
    }

    unsafe extern "C" fn module_sources(module: *const c_void) -> ModuleSources {
        let module = unsafe { &*module.cast::<crate::ModuleDeclaration>() };
        let content = |source: &crate::ast::Source| SourceContent {
            source: ptr::from_ref(source).cast(),
            text: source.text.as_bytes().into(),
        };
        ModuleSources { interface: content(&module.interface.source), implementation: content(module.source()) }
    }

    unsafe extern "C" fn next_source_definition<I: Iterator<Item = SourceDefinition>>(context: *mut c_void) -> SourceDefinition {
        unsafe { &mut *context.cast::<I>() }.next().unwrap_or(SourceDefinition {
            source: ptr::null(), name: ABSENT, start: 0, signature_end: usize::MAX, constant: 0, external: 0,
        })
    }

    unsafe extern "C" fn next_source_requirement<I: Iterator<Item = SourceRequirement>>(context: *mut c_void) -> SourceRequirement {
        unsafe { &mut *context.cast::<I>() }.next().unwrap_or(SourceRequirement { name: ABSENT, public: 0, root: 0, execution: 0 })
    }

    #[derive(Default)]
    struct CapturedSources {
        sources: Vec<SourceInput>,
        requirements: Vec<(String, String)>,
    }

    unsafe extern "C" fn source_path_order(left: *const *const crate::ast::Source, right: *const *const crate::ast::Source) -> i32 {
        let (left, right) = unsafe { (&**left, &**right) };
        left.path.cmp(&right.path) as i32
    }

    unsafe extern "C" fn source_text_range(source: *const c_void, start: usize, end: usize) -> ByteField {
        let source = unsafe { &*source.cast::<crate::ast::Source>() };
        source.text[start..end].trim_end().as_bytes().into()
    }

    unsafe extern "C" fn emit_source(context: *mut c_void, file: SourceFile, scope: SourceScope, fingerprint: *const [u8; 32]) {
        let out = unsafe { &mut *context.cast::<CapturedSources>() };
        let source = unsafe { &*file.source.cast::<crate::ast::Source>() };
        let scope = match scope {
            SourceScope::Full => "full_source",
            SourceScope::Preamble => "preamble",
            SourceScope::Signatures => "preamble_and_function_signatures",
        };
        out.sources.push(SourceInput {
            module: unsafe { reference_text(&file.name) }.into(),
            path: source.path.as_os_str().as_encoded_bytes().to_vec(),
            scope: scope.into(),
            fingerprint: unsafe { *fingerprint },
        });
    }

    unsafe extern "C" fn emit_source_requirement(context: *mut c_void, name: ByteField, execution: u32) {
        let out = unsafe { &mut *context.cast::<CapturedSources>() };
        let name = unsafe { reference_text(&name) };
        let label = ["invocation", "domain", "host"][execution as usize];
        out.requirements.push((name.into(), label.into()));
    }

    fn capture<I, R>(world: &crate::World, module: &str, mut declarations: I, mut requirements: R, exports: bool) -> CapturedSources
    where
        I: Iterator<Item = SourceDefinition>,
        R: Iterator<Item = SourceRequirement>,
    {
        let mut output = CapturedSources::default();
        let host = SourceHost {
            output: ptr::from_mut(&mut output).cast(),
            declarations: ptr::from_mut(&mut declarations).cast(),
            requirements: ptr::from_mut(&mut requirements).cast(),
            module_sources,
            next_definition: next_source_definition::<I>,
            next_requirement: next_source_requirement::<R>,
            path_order: source_path_order,
            text_range: source_text_range,
            emit_source,
            emit_requirement: emit_source_requirement,
        };
        unsafe { capture_sources(world.modules.catalog(), module.as_bytes().into(), host, u32::from(exports)) };
        output
    }

    pub(super) fn sources(path: &std::path::Path, root: &std::path::Path,
        selection: Selection, max_parameter_bytes: u32, world: &crate::World,
        module: &str, exports: bool,
    ) -> Result<SourceInputs> {
        let declarations = world.declarations.functions.iter().map(|(name, definition)| {
            let function = &definition.function;
            SourceDefinition {
                source: ptr::from_ref(&definition.source).cast(),
                name: name.as_bytes().into(),
                start: function.span().start,
                signature_end: function.signature_end(),
                constant: u32::from(function.kind() == crate::ast::FunctionKind::Constant),
                external: u32::from(function.external().is_some()),
            }
        }).chain(world.declarations.records.values().map(|(record, source, ..)| {
            SourceDefinition::declaration(source, record.span().start)
        })).chain(world.declarations.type_sets.values().map(|(set, source, ..)| {
            SourceDefinition::declaration(source, set.span().start)
        }));
        let requirements = world.functions.iter().map(|(name, definition)| SourceRequirement {
            name: name.as_bytes().into(),
            public: u32::from(definition.public), root: u32::from(definition.module == module),
            execution: definition.execution as u32,
        });
        let CapturedSources { sources, requirements } = capture(world, module, declarations, requirements, exports);
        Ok(SourceInputs {
            path: path.as_os_str().as_encoded_bytes().to_vec(),
            root: root.as_os_str().as_encoded_bytes().to_vec(),
            working_directory: std::env::current_dir()?.as_os_str().as_encoded_bytes().to_vec(),
            module: module.into(),
            compiler: env!("BLINK_COMPILER_ID").into(), max_parameter_bytes,
            selection, sources, requirements,
        })
    }
    #[repr(C)]
    struct ManifestIdentity {
        path: ByteField,
        root: ByteField,
        working_directory: ByteField,
        module_name: ByteField,
        compiler: ByteField,
        max_parameter_bytes: u32,
    }

    #[repr(C)]
    struct ManifestVariant {
        first: ByteField,
        second: ByteField,
        tag: u32,
    }

    #[repr(C)]
    struct ManifestReferences {
        bytes: ByteField,
        count: usize,
    }

    #[repr(C)]
    struct ManifestReadResult {
        identity: ManifestIdentity,
        imports_digest: *const u8,
        native_digest: *const u8,
        declarations: ManifestReferences,
        same_source: u32,
        status: u32,
    }

    #[repr(C)]
    struct ManifestExpected {
        identity: ManifestIdentity,
        selection: ManifestSelection,
        context: *const c_void,
        source_count: usize,
        requirement_count: usize,
    }

    #[repr(C)]
    struct ManifestWriter {
        output: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, ByteField),
    }

    #[repr(C)]
    struct ManifestReceiver {
        context: *mut c_void,
        valid_text: unsafe extern "C" fn(*mut c_void, ByteField, u32) -> u32,
        name: unsafe extern "C" fn(*mut c_void, ByteField),
        selection: unsafe extern "C" fn(*mut c_void, ManifestVariant),
        source: unsafe extern "C" fn(*mut c_void, ManifestSource),
        requirement: unsafe extern "C" fn(*mut c_void, ManifestRequirement),
        declaration: unsafe extern "C" fn(*mut c_void, ManifestVariant),
        current_name: NameField,
        current_source: unsafe extern "C" fn(*const c_void, usize) -> ManifestSource,
        current_requirement: unsafe extern "C" fn(*const c_void, usize) -> ManifestRequirement,
        json: ManifestWriter,
        artifact_digest: ByteField,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.metadata_read::read_manifest"]
        fn read_manifest(
            input: ByteField, receiver: ManifestReceiver, expected: *const ManifestExpected,
        ) -> ManifestReadResult;
    }

    #[derive(Default)]
    struct ManifestProjection {
        selection: Option<Selection>,
        sources: Vec<SourceInput>,
        requirements: Vec<(String, String)>,
        declarations: Vec<Declaration>,
        names: Vec<String>,
        invalid_text: Option<std::str::Utf8Error>,
    }

    unsafe fn own_manifest_bytes(field: ByteField) -> Vec<u8> {
        unsafe { std::slice::from_raw_parts(field.bytes, field.length) }.to_vec()
    }

    unsafe fn own_manifest_text(field: ByteField) -> String {
        // B passes these exact immutable ranges through validate_manifest_text before projection.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(field.bytes, field.length)) }.into()
    }

    unsafe extern "C" fn validate_manifest_text(context: *mut c_void, field: ByteField, required: u32) -> u32 {
        let bytes = unsafe { std::slice::from_raw_parts(field.bytes, field.length) };
        match std::str::from_utf8(bytes) {
            Ok(_) => 1,
            Err(error) => {
                if required != 0 {
                    unsafe { &mut *context.cast::<ManifestProjection>() }.invalid_text = Some(error);
                }
                0
            }
        }
    }

    unsafe extern "C" fn append_manifest(output: *mut c_void, field: ByteField) {
        let output = unsafe { &mut *output.cast::<Vec<u8>>() };
        output.extend_from_slice(unsafe { std::slice::from_raw_parts(field.bytes, field.length) });
    }

    unsafe extern "C" fn collect_manifest_name(context: *mut c_void, field: ByteField) {
        unsafe { &mut *context.cast::<ManifestProjection>() }.names.push(unsafe { own_manifest_text(field) });
    }

    unsafe extern "C" fn collect_manifest_selection(context: *mut c_void, variant: ManifestVariant) {
        let output = unsafe { &mut *context.cast::<ManifestProjection>() };
        output.selection = Some(match variant.tag {
            0 => Selection::Application(unsafe { own_manifest_text(variant.first) }),
            1 => Selection::Module(std::mem::take(&mut output.names)),
            2 => Selection::Library {
                entry: unsafe { own_manifest_text(variant.first) },
                prefix: unsafe { own_manifest_text(variant.second) },
            },
            _ => Selection::Entry {
                entry: unsafe { own_manifest_text(variant.first) },
                target: unsafe { own_manifest_text(variant.second) },
            },
        });
    }

    unsafe extern "C" fn collect_manifest_source(context: *mut c_void, row: ManifestSource) {
        unsafe { &mut *context.cast::<ManifestProjection>() }.sources.push(SourceInput {
            module: unsafe { own_manifest_text(row.module_name) },
            path: unsafe { own_manifest_bytes(row.path) },
            scope: unsafe { own_manifest_text(row.scope) },
            fingerprint: unsafe { *row.fingerprint.cast::<[u8; 32]>() },
        });
    }

    unsafe extern "C" fn collect_manifest_requirement(context: *mut c_void, row: ManifestRequirement) {
        unsafe { &mut *context.cast::<ManifestProjection>() }.requirements.push((
            unsafe { own_manifest_text(row.name) },
            unsafe { own_manifest_text(row.kind) },
        ));
    }

    unsafe extern "C" fn collect_manifest_declaration(context: *mut c_void, variant: ManifestVariant) {
        let output = unsafe { &mut *context.cast::<ManifestProjection>() };
        let name = unsafe { own_manifest_text(variant.first) };
        let declaration = match variant.tag {
            0 => Declaration::Constant(name),
            1 => Declaration::Record(name),
            2 => Declaration::TypeSet(name),
            3 => Declaration::External(name),
            7 => Declaration::Implementation(name),
            8 => Declaration::CompiledContract { name, provider: unsafe { own_manifest_text(variant.second) } },
            tag => {
                let module = unsafe { own_manifest_text(variant.second) };
                let imports = std::mem::take(&mut output.names);
                match tag {
                    4 => Declaration::ValueName { name, module, imports },
                    5 => Declaration::RecordName { name, module, imports },
                    _ => Declaration::TypeSetName { name, module, imports },
                }
            }
        };
        output.declarations.push(declaration);
    }

    fn read_manifest_fields(
        bytes: &[u8], projection: &mut ManifestProjection, expected: Option<&ManifestExpected>,
        json: Option<(&mut Vec<u8>, &[u8; 32])>,
    ) -> Result<Option<ManifestReadResult>> {
        let (json, digest) = json.map_or((ptr::null_mut(), &[][..]), |(out, digest)| {
            (ptr::from_mut(out).cast(), &digest[..])
        });
        let receiver = ManifestReceiver {
            context: ptr::from_mut(projection).cast(),
            valid_text: validate_manifest_text,
            name: collect_manifest_name,
            selection: collect_manifest_selection,
            source: collect_manifest_source,
            requirement: collect_manifest_requirement,
            declaration: collect_manifest_declaration,
            current_name: name_field,
            current_source: manifest_source,
            current_requirement: manifest_requirement,
            json: ManifestWriter { output: json, append: append_manifest },
            artifact_digest: digest.into(),
        };
        // All incoming fields borrow the original bytes and live through this B call.
        let expected = expected.map_or(ptr::null(), ptr::from_ref);
        let manifest = unsafe { read_manifest(bytes.into(), receiver, expected) };
        match manifest.status {
            0 => {}
            1 => return Ok(None),
            8 => return Err(Error::other("模块接口被截断").into()),
            9 => return Err(Error::other("模块接口长度溢出").into()),
            10 => return Err(Error::other("模块布尔值编码错误").into()),
            11 => return Err(Error::other(projection.invalid_text.unwrap()).into()),
            12 => return Err(Error::other("模块枚举编码错误：Selection").into()),
            13 => return Err(Error::other("模块枚举编码错误：Declaration").into()),
            _ => return Err(Error::other("模块接口有未消费内容").into()),
        }
        Ok(Some(manifest))
    }

    pub(super) fn decode(bytes: &[u8]) -> Result<Option<Inputs>> {
        let mut projection = ManifestProjection::default();
        let Some(manifest) = read_manifest_fields(bytes, &mut projection, None, None)? else { return Ok(None); };
        let identity = manifest.identity;
        Ok(Some(Inputs {
            source: SourceInputs {
                path: unsafe { own_manifest_bytes(identity.path) },
                root: unsafe { own_manifest_bytes(identity.root) },
                working_directory: unsafe { own_manifest_bytes(identity.working_directory) },
                module: unsafe { own_manifest_text(identity.module_name) },
                compiler: unsafe { own_manifest_text(identity.compiler) },
                max_parameter_bytes: identity.max_parameter_bytes,
                selection: projection.selection.unwrap(),
                sources: projection.sources,
                requirements: projection.requirements,
            },
            imports: unsafe { *manifest.imports_digest.cast::<[u8; 32]>() },
            native: unsafe { manifest.native_digest.cast::<[u8; 32]>().as_ref() }.copied(),
            declarations: projection.declarations,
        }))
    }

    pub(super) fn decode_json(bytes: &[u8], digest: &[u8; 32]) -> Result<Option<String>> {
        let mut output = Vec::new();
        if read_manifest_fields(bytes, &mut ManifestProjection::default(), None, Some((&mut output, digest)))?.is_none() {
            return Ok(None);
        }
        // B emits ASCII syntax and only borrows text after UTF-8 validation.
        Ok(Some(unsafe { String::from_utf8_unchecked(output) }))
    }

    pub(super) struct ReuseInputs<'a> {
        manifest: ManifestReadResult,
        bytes: std::marker::PhantomData<&'a [u8]>,
    }

    pub(super) fn match_source<'a>(bytes: &'a [u8], source: &SourceInputs) -> Result<Option<ReuseInputs<'a>>> {
        let expected = ManifestExpected {
            identity: ManifestIdentity::borrow(source),
            selection: ManifestSelection::borrow(&source.selection),
            context: ptr::from_ref(source).cast(),
            source_count: source.sources.len(),
            requirement_count: source.requirements.len(),
        };
        let mut projection = ManifestProjection::default();
        Ok(read_manifest_fields(bytes, &mut projection, Some(&expected), None)?
            .map(|manifest| ReuseInputs { manifest, bytes: std::marker::PhantomData }))
    }

    #[repr(C)]
    struct ManifestSelection {
        first: ByteField,
        second: ByteField,
        instances: *const c_void,
        instance_count: usize,
        tag: u32,
    }

    #[repr(C)]
    struct ManifestSource {
        module_name: ByteField,
        path: ByteField,
        scope: ByteField,
        fingerprint: *const u8,
    }

    #[repr(C)]
    struct ManifestRequirement {
        name: ByteField,
        kind: ByteField,
    }

    #[repr(C)]
    struct ManifestDeclaration {
        name: ByteField,
        module_name: ByteField,
        imports: *const c_void,
        import_count: usize,
        tag: u32,
    }

    #[repr(C)]
    struct BuildManifest {
        path: ByteField,
        root: ByteField,
        working_directory: ByteField,
        module_name: ByteField,
        compiler: ByteField,
        max_parameter_bytes: u32,
        selection: ManifestSelection,
        context: *const c_void,
        source_count: usize,
        requirement_count: usize,
        imports_digest: *const u8,
        native_digest: *const u8,
        declarations: *mut c_void,
        declaration_count: usize,
    }

    #[repr(C)]
    struct ManifestHost {
        name: NameField,
        source: unsafe extern "C" fn(*const c_void, usize) -> ManifestSource,
        requirement: unsafe extern "C" fn(*const c_void, usize) -> ManifestRequirement,
        declaration: unsafe extern "C" fn(*mut c_void) -> ManifestDeclaration,
    }

    unsafe extern "C" fn manifest_source(context: *const c_void, index: usize) -> ManifestSource {
        let input = unsafe { &*context.cast::<SourceInputs>() };
        let source = &input.sources[index];
        ManifestSource {
            module_name: source.module.as_bytes().into(),
            path: source.path.as_slice().into(),
            scope: source.scope.as_bytes().into(),
            fingerprint: source.fingerprint.as_ptr(),
        }
    }

    unsafe extern "C" fn manifest_requirement(context: *const c_void, index: usize) -> ManifestRequirement {
        let input = unsafe { &*context.cast::<SourceInputs>() };
        let (name, kind) = &input.requirements[index];
        ManifestRequirement { name: name.as_bytes().into(), kind: kind.as_bytes().into() }
    }

    unsafe extern "C" fn manifest_declaration(context: *mut c_void) -> ManifestDeclaration {
        let declarations = unsafe { &mut *context.cast::<UsedDeclarationIter<'_>>() };
        // The B writer calls this once per entry in the original set for each pass.
        let (tag, name, query) = unsafe { declarations.next().unwrap_unchecked() }.fields();
        let (module, names) = query.unwrap_or(("", &[]));
        ManifestDeclaration {
            name: name.as_bytes().into(), module_name: module.as_bytes().into(),
            imports: names.as_ptr().cast(), import_count: names.len(), tag,
        }
    }

    const MANIFEST_HOST: ManifestHost = ManifestHost {
        name: name_field, source: manifest_source,
        requirement: manifest_requirement, declaration: manifest_declaration,
    };

    unsafe extern "C" {
        #[link_name = "bootstrap.metadata::encode_build_manifest"]
        fn encode_build_manifest(input: &BuildManifest, host: ManifestHost, output: ManifestWriter);
    }

    impl ManifestIdentity {
        fn borrow(source: &SourceInputs) -> Self {
            Self {
                path: source.path.as_slice().into(), root: source.root.as_slice().into(),
                working_directory: source.working_directory.as_slice().into(),
                module_name: source.module.as_bytes().into(), compiler: source.compiler.as_bytes().into(),
                max_parameter_bytes: source.max_parameter_bytes,
            }
        }
    }

    impl ManifestSelection {
        fn borrow(selection: &Selection) -> Self {
            let (tag, first, second, instances) = match selection {
                Selection::Application(entry) => (0, entry.as_str(), "", &[][..]),
                Selection::Module(instances) => (1, "", "", instances.as_slice()),
                Selection::Library { entry, prefix } => (2, entry.as_str(), prefix.as_str(), &[][..]),
                Selection::Entry { entry, target } => (3, entry.as_str(), target.as_str(), &[][..]),
            };
            Self {
                first: first.as_bytes().into(), second: second.as_bytes().into(),
                instances: instances.as_ptr().cast(), instance_count: instances.len(), tag,
            }
        }
    }

    pub(super) fn encode(
        source: &SourceInputs, imports: &[u8; 32], native: Option<&[u8; 32]>, declarations: &UsedDeclarations<'_>,
    ) -> Vec<u8> {
        let identity = ManifestIdentity::borrow(source);
        let mut rows = declarations.iter();
        let input = BuildManifest {
            path: identity.path, root: identity.root, working_directory: identity.working_directory,
            module_name: identity.module_name, compiler: identity.compiler,
            max_parameter_bytes: identity.max_parameter_bytes,
            selection: ManifestSelection::borrow(&source.selection),
            context: ptr::from_ref(source).cast(),
            source_count: source.sources.len(), requirement_count: source.requirements.len(),
            imports_digest: imports.as_ptr(),
            native_digest: native.map_or(ptr::null(), |digest| digest.as_ptr()),
            declarations: ptr::from_mut(&mut rows).cast(),
            declaration_count: declarations.len(),
        };
        let mut output = Vec::new();
        let writer = ManifestWriter { output: ptr::from_mut(&mut output).cast(), append: append_manifest };
        unsafe { encode_build_manifest(&input, MANIFEST_HOST, writer); }
        output
    }
}
mod inputs;
pub use code_observation::{code_facts, image_code_facts, source_facts, image_source_facts};
pub(crate) use inputs::Inputs;
pub use identity::{Declaration, Inputs as InputFacts, Selection, SourceInput, SourceInputs};
pub use object::{ObjectCompilation, ObjectKind, compile_object};
use crate::{file_bytes::{ArtifactPublication, FileBytes}, native::program::ModuleLink};
use crate::resource::{BuildImageStatus, ByteField, decode_build_image as decode};
use crate::{Compiler, ExecutableProgram, TemplateProgram, ast::Target, object::Object, resource, source_path};
use inputs::{Capture, CapturedUnit, ProviderInterface};
use std::{
    ffi::{OsStr, c_void},
    io::{self, ErrorKind},
    marker::PhantomData,
    mem::{MaybeUninit, size_of},
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    ptr,
    sync::Arc,
    thread,
};

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
pub type Program = resource::Image<ExecutableProgram>;
pub type Template = resource::Image<TemplateProgram>;
pub struct Compilation {
    pub programs: Vec<Program>,
    pub templates: Vec<Template>,
    pub artifact: PathBuf,
    /// 根代码是否复用；当前模块代码仍由原链接器消费。
    pub reused: bool,
}

/// output 是调用方拥有的生成目录；按本次实际装入的源码和编译器实现复用入口。
pub fn compile_entry(
    path: &Path,
    root: &Path,
    entry: &str,
    target: Target,
    output: &Path,
) -> Result<Compilation> {
    crate::Compiler::available()?.build_entry(path, root, entry, target, output)
}
/// 编译后模块由本次调用拥有；借用公开接口后将原代码交给链接器。
pub fn compile_entry_with_inputs(
    path: &Path, root: &Path, entry: &str, target: Target, output: &Path,
    inputs: Vec<crate::object::Input>,
) -> Result<Compilation> {
    crate::Compiler::available()?.build_entry_with_inputs(path, root, entry, target, output, inputs)
}
impl crate::Compiler {
    pub fn build_entry(
        &self, path: &Path, root: &Path, entry: &str, target: Target, output: &Path,
    ) -> Result<Compilation> {
        self.build_entry_with_inputs(path, root, entry, target, output, Vec::new())
    }
    #[doc(hidden)]
    pub fn build_gpu_object(
        &self, path: &Path, root: &Path, entry: &str, interfaces: Vec<crate::module::CompiledInterface>,
        output: &Path,
    ) -> Result<()> {
        if output.extension() != Some(OsStr::new("blbi")) {
            return Err("GPU object output requires a .blbi path".into());
        }
        let output = source_path::absolute(output)?;
        self.execute(|worker| {
            let prepared = prepare_entry(worker, path, root, entry, Target::Gpu,
                EntryOutput::Artifact(Artifact { path: &output, replace_existing: true }),
                || crate::module::Imports::interfaces(interfaces).map(Some), None, None)?;
            prepared.publish(false).map(drop)
        }).map_err(|error| match error {
            crate::parallel::Error::Work(error) => error,
            crate::parallel::Error::Resource(error) => Box::new(error) as Box<dyn std::error::Error + Send + Sync>,
        })
    }

    pub fn build_entry_with_inputs(
        &self, path: &Path, root: &Path, entry: &str, target: Target, output: &Path,
        dependencies: Vec<crate::object::Input>,
    ) -> Result<Compilation> {
        self.execute(|worker| {
            let prepared = prepare_entry(worker, path, root, entry, target,
                EntryOutput::Directory(output), || {
                    if dependencies.is_empty() { return Ok(None); }
                    crate::module::Imports::inputs(&dependencies).map(Some)
                }, None, None)?;
            prepared.complete(dependencies, std::iter::empty())
        })
            .map_err(|error| match error {
                crate::parallel::Error::Work(error) => error,
                crate::parallel::Error::Resource(error) => Box::new(error) as Box<dyn std::error::Error + Send + Sync>,
            })
    }
}
struct Artifact<'a> {
    path: &'a Path,
    replace_existing: bool,
}

#[repr(u32)]
enum ArtifactReuse { Missing, Retain, Failed }

#[repr(u32)]
#[allow(dead_code)] // The native producer reports the completed command.
enum BuiltArtifact { Fresh, Reused, Failed }

#[repr(C)]
struct ArtifactProduction {
    inspect: unsafe extern "C" fn(*mut c_void) -> ArtifactReuse,
    compile: unsafe extern "C" fn(*mut c_void) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_graph::build_artifact"]
    fn build_artifact(context: *mut c_void, replace_existing: u32, host: ArtifactProduction) -> BuiltArtifact;
}

enum ArtifactIdentity {
    Captured(Vec<u8>),
    Existing { file: FileBytes, range: std::ops::Range<usize> },
}

impl ArtifactIdentity {
    fn bytes(&self) -> &[u8] {
        match self {
            Self::Captured(bytes) => bytes,
            Self::Existing { file, range } => &file[range.clone()],
        }
    }
}

struct Production<C, T, R, G> {
    context: C,
    reuse: Option<R>,
    generate: Option<G>,
    result: MaybeUninit<Result<T>>,
}

impl<C, T, R, G> Production<C, T, R, G>
where
    R: FnOnce(&mut C) -> Result<Option<T>>,
    G: FnOnce(&mut C) -> Result<T>,
{
    unsafe extern "C" fn inspect(context: *mut c_void) -> ArtifactReuse {
        let state = unsafe { &mut *context.cast::<Self>() };
        match state.reuse.take().unwrap()(&mut state.context) {
            Ok(None) => ArtifactReuse::Missing,
            Ok(Some(product)) => {
                state.result.write(Ok(product));
                ArtifactReuse::Retain
            }
            Err(error) => {
                state.result.write(Err(error));
                ArtifactReuse::Failed
            }
        }
    }

    unsafe extern "C" fn compile(context: *mut c_void) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        u32::from(state.result.write(state.generate.take().unwrap()(&mut state.context)).is_ok())
    }

    const HOST: ArtifactProduction = ArtifactProduction { inspect: Self::inspect, compile: Self::compile };

    fn run(mut self, replace_existing: bool) -> Result<(T, bool)> {
        let context = ptr::from_mut(&mut self).cast();
        let outcome = unsafe { build_artifact(context, u32::from(replace_existing), Self::HOST) };
        let reused = matches!(outcome, BuiltArtifact::Reused);
        unsafe { self.result.assume_init() }.map(|value| (value, reused))
    }
}

fn produce<C, T>(
    replace_existing: bool, context: C,
    reuse: impl FnOnce(&mut C) -> Result<Option<T>>,
    generate: impl FnOnce(&mut C) -> Result<T>,
) -> Result<(T, bool)> {
    Production { context, reuse: Some(reuse), generate: Some(generate), result: MaybeUninit::uninit() }
        .run(replace_existing)
}

enum EntryOutput<'a> {
    Directory(&'a Path),
    Artifact(Artifact<'a>),
}

fn entry_backend(target: Target) -> Result<&'static str> {
    match target {
        Target::Cpu => Ok("cpu"),
        Target::Gpu => Ok("gpu"),
        Target::Compute => Err("构建映像必须选择实际CPU或GPU后端".into()),
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_digest::entry_image_name"]
    fn entry_image_name(source: ByteField, root: ByteField, entry: ByteField, target: ByteField,
        output: *mut u8);
}

fn entry_artifact(path: &Path, root: &Path, entry: &str, target: &str, output: &Path) -> PathBuf {
    let mut name = std::mem::MaybeUninit::<[u8; 69]>::uninit();
    let name = unsafe {
        entry_image_name(
            path.as_os_str().as_encoded_bytes().into(),
            root.as_os_str().as_encoded_bytes().into(),
            entry.as_bytes().into(),
            target.as_bytes().into(),
            name.as_mut_ptr().cast(),
        );
        // B writes the fixed-width ASCII digest and suffix.
        name.assume_init()
    };
    output.join(unsafe { std::str::from_utf8_unchecked(&name) })
}

struct EntryCode {
    image: resource::Module,
    identity: ArtifactIdentity,
}

struct PreparedEntry {
    code: EntryCode,
    declarations: Arc<crate::Declarations>,
    artifact: PathBuf,
    replace_existing: bool,
    reused: bool,
}

impl PreparedEntry {
    fn complete<'object>(mut self, inputs: Vec<crate::object::Input>,
        borrowed: impl ExactSizeIterator<Item = &'object crate::object::Object>) -> Result<Compilation> {
        let changed = if (!inputs.is_empty() || borrowed.len() != 0) && let Some(link) = entry_link(&mut self.code.image) {
            link_entry(link, inputs, borrowed, &self.declarations)?
        } else {
            false
        };
        self.publish(changed)
    }

    fn publish(self, changed: bool) -> Result<Compilation> {
        let Self { code: EntryCode { image, identity }, artifact, replace_existing, reused, .. } = self;
        let publication = ArtifactPublication::entry(reused, changed);
        if !matches!(publication, ArtifactPublication::None) {
            publish(&artifact, replace_existing, &resource::compiler_output(&image), Some(identity.bytes()), publication)?;
        }
        Ok(images(image, artifact, reused))
    }
}

fn prepare_entry(
    worker: &crate::compiler::Worker, path: &Path, root: &Path, entry: &str,
    target: Target, output: EntryOutput<'_>,
    imports: impl FnOnce() -> crate::codec::Result<Option<crate::module::Imports>>,
    inputs: Option<&Inputs>, entry_checks: Option<&crate::frontend::EntryChecks>,
) -> Result<PreparedEntry> {
    let target_name = entry_backend(target)?;
    let path = if inputs.is_some() { path.into() } else { crate::source_path::canonicalize(path)? };
    let root = if inputs.is_some() { root.into() } else { crate::source_path::canonicalize(root)? };
    let imports = imports().map_err(|error| io::Error::other(error.to_string()))?;
    let imported = imports.as_ref();
    let (world, module, _) = crate::read_world(&path, &root, imported, &[], worker, inputs,
        Some(std::cell::RefCell::default()))?;
    let (artifact, replace_existing) = match output {
        EntryOutput::Directory(output) => (entry_artifact(&path, &root, entry, target_name, output), true),
        EntryOutput::Artifact(output) => (output.path.to_owned(), output.replace_existing),
    };
    let source = identity::sources(&path, &root,
        Selection::Entry { entry: entry.into(), target: target_name.into() },
        worker.compiler().max_parameter_bytes(), &world, &module, false)?;
    let (code, reused) = produce(
        replace_existing, (),
        |_| {
            let file = match FileBytes::read_path(&artifact) {
                Ok(bytes) => bytes,
                Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
                Err(error) => return Err(error.into()),
            };
            let (identity, stored_image) = decode(&file)?;
            let Some(inputs) = identity::match_source(identity, &source)? else { return Ok(None); };
            let mut image = unsafe { resource::from_compiler_output(stored_image) }
                .map_err(|error| io::Error::other(error.to_string()))?;
            let link = entry_link(&mut image);
            if !inputs.matches_entry(&world.declarations, imported, referenced_symbols(link.as_ref())) {
                return Ok(None);
            }
            let start = identity.as_ptr().addr() - file.as_ptr().addr();
            let range = start..start + identity.len();
            Ok(Some(EntryCode { image, identity: ArtifactIdentity::Existing { file, range } }))
        },
        |_| {
            let compilation =
                crate::compile_world(&world, module, true, Some((crate::EntryKind::Domain, entry)), entry_checks)?;
            let compiled_images = compilation.programs.into_iter().map(|p| TemplateProgram(p.0))
                .chain(compilation.templates)
                .map(|p| {
                    if target == Target::Cpu {
                        crate::native::program::compile_in(worker, p).map(resource::Image::Cpu)
                    } else {
                        crate::spirv::program::compile_in(worker, &p).map(resource::Image::Gpu)
                    }
                    .map_err(io::Error::other)
                })
                .collect::<io::Result<Vec<_>>>()?;
            let mut image = resource::Module { types: Vec::new(), images: compiled_images };
            let direct = world.build_declarations.as_ref().unwrap().borrow();
            let declarations = used_declarations(&world, &direct);
            let link = entry_link(&mut image);
            let imports_identity = identity::references(
                &world.declarations, imported, referenced_symbols(link.as_ref()), declarations.iter(),
            );
            let identity = identity::encode(&source, &imports_identity, None, &declarations);
            Ok(EntryCode { image, identity: ArtifactIdentity::Captured(identity) })
        },
    )?;
    Ok(PreparedEntry { code, declarations: world.declarations.clone(), artifact, replace_existing, reused })
}
#[repr(C)]
#[derive(Default)]
pub(crate) struct InputDeclarations {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

// The Blink tree holds owned Declarations. Shared references only read its payloads.
unsafe impl Send for InputDeclarations {}
unsafe impl Sync for InputDeclarations {}

type InputDeclarationOrder = unsafe extern "C" fn(*const c_void, *const c_void) -> i32;
type StoreInputDeclaration = unsafe extern "C" fn(*mut c_void, *mut c_void);
const DECLARATION_BYTES: u32 = std::mem::size_of::<Declaration>() as u32;

unsafe extern "C" {
    #[link_name = "bootstrap.build_dependencies::insert_input_declaration"]
    fn insert_input_declaration(owner: &mut InputDeclarations, bytes: u32, row: *mut c_void,
        order: InputDeclarationOrder, store: StoreInputDeclaration);
    #[link_name = "bootstrap.build_dependencies::merge_input_declarations"]
    fn merge_input_declarations(owner: &mut InputDeclarations, source: *const InputDeclarations,
        bytes: u32, consume: u32, order: InputDeclarationOrder, store: StoreInputDeclaration);
    #[link_name = "bootstrap.build_dependencies::next_input_declaration"]
    fn next_input_declaration(owner: &InputDeclarations, cursor: &mut usize, bytes: u32) -> *const c_void;
    #[link_name = "bootstrap.build_dependencies::release_input_declarations"]
    fn release_input_declarations(owner: &mut InputDeclarations, bytes: u32,
        release: unsafe extern "C" fn(*mut c_void));
}

unsafe extern "C" fn input_declaration_order(left: *const c_void, right: *const c_void) -> i32 {
    unsafe { (&*left.cast::<Declaration>()).cmp(&*right.cast::<Declaration>()) as i32 }
}

unsafe extern "C" fn move_input_declaration(slot: *mut c_void, row: *mut c_void) {
    if slot.is_null() {
        unsafe { drop_input_declaration(row) };
    } else {
        unsafe { slot.cast::<Declaration>().write(row.cast::<Declaration>().read()) };
    }
}

unsafe extern "C" fn clone_input_declaration(slot: *mut c_void, row: *mut c_void) {
    if !slot.is_null() {
        unsafe { slot.cast::<Declaration>().write((&*row.cast::<Declaration>()).clone()) };
    }
}

unsafe extern "C" fn drop_input_declaration(row: *mut c_void) {
    unsafe { ptr::drop_in_place(row.cast::<Declaration>()) };
}

impl InputDeclarations {
    pub(crate) fn insert(&mut self, declaration: Declaration) {
        let mut declaration = std::mem::ManuallyDrop::new(declaration);
        unsafe {
            insert_input_declaration(self, DECLARATION_BYTES, ptr::from_mut(&mut *declaration).cast(),
                input_declaration_order, move_input_declaration)
        };
    }

    pub(crate) fn merge(&mut self, mut source: Self) {
        unsafe {
            merge_input_declarations(self, ptr::from_mut(&mut source), DECLARATION_BYTES, 1,
                input_declaration_order, move_input_declaration)
        };
    }

    pub(crate) fn merge_shared(&mut self, source: &Self) {
        unsafe {
            merge_input_declarations(self, ptr::from_ref(source), DECLARATION_BYTES, 0,
                input_declaration_order, clone_input_declaration)
        };
    }

    fn iter(&self) -> impl ExactSizeIterator<Item = &Declaration> {
        let mut cursor = 0;
        (0..self.count).map(move |_| unsafe {
            &*next_input_declaration(self, &mut cursor, DECLARATION_BYTES).cast::<Declaration>()
        })
    }
}

impl Drop for InputDeclarations {
    fn drop(&mut self) {
        unsafe { release_input_declarations(self, DECLARATION_BYTES, drop_input_declaration) };
    }
}

#[repr(C)]
#[derive(Default)]
struct UsedDeclarations<'a> {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
    sources: std::marker::PhantomData<&'a Declaration>,
}

#[repr(C)]
struct UsedDeclaration<'a> {
    declaration: &'a Declaration,
    constant: ByteField,
}

type DeclarationOrder = unsafe extern "C" fn(*const UsedDeclaration<'_>, *const UsedDeclaration<'_>) -> i32;

unsafe extern "C" {
    #[link_name = "bootstrap.build_dependencies::insert_used_declaration"]
    fn insert_used_declaration(owner: &mut UsedDeclarations<'_>, row: UsedDeclaration<'_>, compare: DeclarationOrder);
    #[link_name = "bootstrap.build_dependencies::complete_declarations"]
    fn complete_declarations(owner: &mut UsedDeclarations<'_>, world: *const c_void,
        inputs: unsafe extern "C" fn(*const c_void, *mut c_void, ByteField));
    #[link_name = "bootstrap.build_dependencies::next_used_declaration"]
    fn next_used_declaration(owner: &UsedDeclarations<'_>, cursor: &mut usize) -> *const Declaration;
}

unsafe extern "C" fn declaration_order(left: *const UsedDeclaration<'_>, right: *const UsedDeclaration<'_>) -> i32 {
    unsafe { (*left).declaration.cmp((*right).declaration) as i32 }
}

impl<'a> UsedDeclarations<'a> {
    fn extend(&mut self, declarations: &'a InputDeclarations) {
        for declaration in declarations.iter() {
            let constant = match declaration {
                Declaration::Constant(name) => name.as_bytes().into(),
                _ => identity::ABSENT,
            };
            unsafe { insert_used_declaration(self, UsedDeclaration { declaration, constant }, declaration_order) };
        }
    }

    fn iter(&self) -> UsedDeclarationIter<'_> {
        UsedDeclarationIter { owner: self, index: 0, remaining: self.count }
    }

    fn len(&self) -> usize { self.count }
}

impl Drop for UsedDeclarations<'_> {
    fn drop(&mut self) { unsafe { crate::check::clear_ordered_tree(std::ptr::from_mut(self).cast()) } }
}

struct UsedDeclarationIter<'a> {
    owner: &'a UsedDeclarations<'a>,
    index: usize,
    remaining: usize,
}

impl<'a> Iterator for UsedDeclarationIter<'a> {
    type Item = &'a Declaration;

    fn next(&mut self) -> Option<Self::Item> {
        if self.remaining == 0 { return None; }
        let declaration = unsafe { &*next_used_declaration(self.owner, &mut self.index) };
        self.remaining -= 1;
        Some(declaration)
    }

    fn size_hint(&self) -> (usize, Option<usize>) { (self.remaining, Some(self.remaining)) }
}
impl ExactSizeIterator for UsedDeclarationIter<'_> {}

unsafe extern "C" fn add_constant_inputs(world: *const c_void, owner: *mut c_void, name: ByteField) {
    let world = unsafe { &*world.cast::<crate::frontend::World>() };
    let owner = unsafe { &mut *owner.cast::<UsedDeclarations<'_>>() };
    let name = unsafe { identity::reference_text(&name) };
    if let Some(value) = world.functions[name].constant.get() {
        owner.extend(&value.inputs);
    }
}

fn used_declarations<'a>(world: &'a crate::frontend::World, direct: &'a InputDeclarations) -> UsedDeclarations<'a> {
    let mut used = UsedDeclarations::default();
    used.extend(direct);
    unsafe { complete_declarations(&mut used, ptr::from_ref(world).cast(), add_constant_inputs) };
    used
}

fn entry_link(image: &mut resource::Module) -> Option<ModuleLink<'_>> {
    // The selected entry produces one root; module_link visits its nested CPU resources.
    image.images.iter_mut().find_map(|image| match image {
        resource::Image::Cpu(image) => Some(image.module_link()),
        resource::Image::Gpu(_) => None,
    })
}

fn referenced_symbols<'a>(link: Option<&ModuleLink<'a>>) -> impl Iterator<Item = &'a str> {
    link.into_iter().flat_map(|link| link.external.iter().map(crate::names::ModuleName::as_str))
}

fn link_entry<'object>(
    link: ModuleLink<'_>, inputs: Vec<crate::object::Input>,
    borrowed: impl IntoIterator<Item = &'object crate::object::Object>, declarations: &crate::Declarations,
) -> std::io::Result<bool> {
    crate::native::program::link_inputs(link, inputs, borrowed, |names| {
        crate::linker::bind_root_contracts(names, |name| {
            declarations.compiled_function(name).map(|(_, _, contract)| contract)
        })
    }).map_err(std::io::Error::other)
}

#[doc(hidden)]
#[repr(C)]
pub struct ArtifactInput {
    record: crate::object::CoffBuildInputs,
    envelope_status: BuildImageStatus,
}

impl ArtifactInput {
    unsafe fn manifest(self, bytes: &[u8]) -> Result<&[u8]> {
        self.envelope_status.is_build_image()?;
        unsafe { self.record.input(bytes) }
            .map_err(|error| io::Error::other(error.to_string()))?
            .ok_or_else(|| "该对象未保存构建输入".into())
    }

    /// The input record and digest must come from these same artifact bytes.
    pub unsafe fn report(self, bytes: &[u8], digest: &[u8; 32]) -> Result<String> {
        input_report(unsafe { self.manifest(bytes)? }, digest)
    }
}

#[doc(hidden)]
#[repr(C)]
pub struct ImageExportResult {
    envelope_status: BuildImageStatus,
    write: crate::file_bytes::HostWriteResult,
    length: usize,
}

impl ImageExportResult {
    pub fn into_result(self) -> Result<usize> {
        if !self.envelope_status.is_build_image()? {
            return Err("不支持的入口构建映像".into());
        }
        self.write.into_result()?;
        Ok(self.length)
    }
}

#[repr(C)]
struct ImageDestination {
    data: *const u16,
    units: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.metadata_read::read_artifact_input"]
    fn read_artifact_input(input: ByteField) -> ArtifactInput;
    #[link_name = "bootstrap.export_output::write_execution_image"]
    fn write_image_file(input: ByteField, target: ImageDestination) -> ImageExportResult;
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_digest::sha256"]
    fn digest(input: *const u8, length: usize, output: *mut u8);
    #[link_name = "bootstrap.build_digest::sha256_hex"]
    fn digest_text(input: *const u8, length: usize, output: *mut u8);
}

pub(crate) fn artifact_digest(bytes: &[u8]) -> [u8; 32] {
    let mut output = MaybeUninit::<[u8; 32]>::uninit();
    unsafe {
        digest(bytes.as_ptr(), bytes.len(), output.as_mut_ptr().cast());
        output.assume_init()
    }
}

fn sha256_text(bytes: &[u8]) -> String {
    let mut output = Vec::with_capacity(64);
    unsafe {
        digest_text(bytes.as_ptr(), bytes.len(), output.as_mut_ptr());
        output.set_len(64);
        String::from_utf8_unchecked(output)
    }
}

/// Reads the request and consumed source identities stored in an actual artifact.
/// No source files, compiler workers, native code or device are opened.
pub fn input_facts(path: &Path) -> Result<InputFacts> {
    decode_input_facts(&FileBytes::read_path(path)?)
}

/// Returns the original build facts and SHA-256 of the same artifact bytes.
pub fn input_facts_with_sha256(path: &Path) -> Result<(InputFacts, String)> {
    let bytes = FileBytes::read_path(path)?;
    let facts = decode_input_facts(&bytes)?;
    Ok((facts, sha256_text(&bytes)))
}

/// Writes the original input report from the same byte snapshot used for its digest.
#[doc(hidden)]
pub fn input_facts_json(path: &Path) -> Result<String> {
    let bytes = FileBytes::read_path(path)?;
    input_report(input_manifest(&bytes)?, &artifact_digest(&bytes))
}

fn input_report(manifest: &[u8], digest: &[u8; 32]) -> Result<String> {
    identity::decode_json(manifest, digest)?
        .ok_or_else(|| MISSING_INPUT_FACTS.into())
}

const MISSING_INPUT_FACTS: &str = "产物未保存当前结构化构建输入；不能从旧摘要还原";

fn input_manifest(bytes: &[u8]) -> Result<&[u8]> {
    unsafe { read_artifact_input(bytes.into()).manifest(bytes) }
}

#[doc(hidden)]
pub fn artifact_read_error(open: u32, kind: u32, code: u32) -> io::Error {
    if open != 0 {
        return io::Error::from_raw_os_error(open as i32);
    }
    crate::file_bytes::source_read_error(crate::syntax::wire::StorageError { kind, native_code: code })
}

fn decode_input_facts(bytes: &[u8]) -> Result<InputFacts> {
    identity::decode(input_manifest(bytes)?)?.ok_or_else(|| MISSING_INPUT_FACTS.into())
}
/// Extracts the original resource-ABI image from a build artifact.
/// Does not interpret build inputs, recompile, load code, or change the source artifact.
/// Code trust and execution contracts remain with the resource decoder and runtime.
pub fn execution_image(path: &Path) -> Result<Vec<u8>> {
    let bytes = FileBytes::read_path(path)?;
    Ok(decode(&bytes)?.1.to_vec())
}

/// Delivers the compiler tool's decoded image to its new output file.
#[doc(hidden)]
pub fn write_execution_image(path: &Path, output: &Path) -> Result<usize> {
    let bytes = FileBytes::read_path(path)?;
    let output = crate::file_bytes::host_path(output)?;
    let target = ImageDestination { data: output.as_ptr(), units: output.len() - 1 };
    unsafe { write_image_file((&*bytes).into(), target) }.into_result()
}
/// 独立执行可只装入产物，不读取B源码或调用编译器后端。
///
/// # Safety
/// 文件必须是可信编译器产生且未修改的完整原生映像，保持资源ABI及真实前缀合同。
pub unsafe fn load(path: &Path) -> Result<Compilation> {
    unsafe { load_bytes(path, &FileBytes::read_path(path)?) }
}

/// Loads an execution artifact and returns the SHA-256 of the exact BLBI bytes
/// used to decode it. The digest identifies that read, even if the path is reused.
///
/// # Safety
/// The file must satisfy the same trust and execution contracts as [load].
pub unsafe fn load_with_sha256(path: &Path) -> Result<(Compilation, String)> {
    let bytes = FileBytes::read_path(path)?;
    let compilation = unsafe { load_bytes(path, &bytes) }?;
    Ok((compilation, sha256_text(&bytes)))
}

unsafe fn load_bytes(path: &Path, bytes: &[u8]) -> Result<Compilation> {
    let (_, image) = decode(bytes)?;
    let module = unsafe { resource::from_compiler_output(image) }
        .map_err(|e| std::io::Error::other(e.to_string()))?;
    Ok(images(module, path.into(), true))
}
fn images(module: resource::Module, artifact: PathBuf, reused: bool) -> Compilation {
    let mut programs = Vec::new();
    let mut templates = Vec::new();
    for image in module.images {
        if crate::ir::ProgramInterface::requires_bindings(&image) {
            templates.push(image);
        } else {
            // These images have no binding requirements.
            programs.push(unsafe { match image {
                resource::Image::Cpu(image) => resource::Image::Cpu(image.with_entry_type()),
                resource::Image::Gpu(image) => resource::Image::Gpu(image.with_entry_type()),
            } });
        }
    }
    Compilation {
        programs,
        templates,
        artifact,
        reused,
    }
}
fn publish(
    path: &Path, replace_existing: bool, data: &[u8], identity: Option<&[u8]>, mode: ArtifactPublication,
) -> Result<()> {
    Ok(crate::file_bytes::publish(path, data, identity, replace_existing, mode)?)
}

#[derive(Clone, Copy)]
pub enum Dependency<'a> {
    Unit(usize),
    Object(&'a Object),
}
#[derive(Clone, Copy)]
pub enum UnitKind<'a> {
    Object(ObjectKind<'a>),
    Entry { entry: &'a str, target: Target },
}
pub struct Unit<'a> {
    pub path: &'a Path,
    pub root: &'a Path,
    pub kind: UnitKind<'a>,
    pub dependencies: &'a [Dependency<'a>],
    /// 对象为文件路径；入口映像为原build_entry输出目录。图内每个正式文件只属于一个单元。
    pub output: &'a Path,
}
pub enum Output {
    Object(Arc<ObjectCompilation>),
    Entry(Compilation),
}
impl Output {
    /// 交接入口映像；COFF对象不能按CPU／GPU程序装入。
    pub fn into_entry(self) -> Result<Compilation> {
        match self {
            Self::Entry(compilation) => Ok(compilation),
            Self::Object(object) => Err(format!("COFF对象{}不是入口映像", object.object.name()).into()),
        }
    }
}
struct PreparedSource<'a> {
    path: PathBuf,
    root: PathBuf,
    kind: UnitKind<'a>,
}

struct Prepared<'a> {
    source: PreparedSource<'a>,
    artifact: PathBuf,
    replace_existing: bool,
}

#[derive(Clone, Copy)]
struct GraphRequests<'a, 'source> {
    units: &'a [Unit<'source>],
    library: Option<&'source Path>,
    interfaces: &'source [(&'source str, &'source crate::module::Imported)],
}

enum GraphProvider<'source> {
    Unit(usize),
    Object(&'source Object),
    Interface(&'source str, &'source crate::module::Imported),
}

#[repr(C)]
#[derive(Clone, Copy)]
struct GraphRange {
    start: usize,
    count: usize,
}

impl GraphRange {
    fn slice<T>(self, values: &[T]) -> &[T] {
        &values[self.start..self.start + self.count]
    }
}

#[repr(C)]
struct CapturePath { path: ByteField, root: ByteField }
#[repr(C)]
#[derive(Clone, Copy)]
struct ProviderNames {
    rows: *const c_void,
    count: usize,
    ids: *const usize,
}

#[repr(C)]
struct CaptureSource {
    context: *mut c_void,
    key: unsafe extern "C" fn(*mut c_void, usize, *mut CapturePath) -> bool,
    provider: unsafe extern "C" fn(*const c_void, *const GraphPlan<'_>, usize) -> ByteField,
    capture: unsafe extern "C" fn(*mut c_void, *const GraphPlan<'_>, usize, bool, ProviderNames) -> i32,
}

#[repr(u64)]
enum GraphUnitKind { Entry, Object, Module, LinkedEntry = 4 }

#[repr(C)]
struct GraphRow {
    dependencies: *const c_void,
    count: usize,
    kind: GraphUnitKind,
}

#[repr(C)]
struct GraphEdge {
    index: usize,
    external: usize,
}

#[repr(C)]
struct GraphSource<'object> {
    units: *const c_void,
    count: usize,
    row: unsafe extern "C" fn(*const c_void, usize) -> GraphRow,
    edge: unsafe extern "C" fn(*const c_void, usize) -> GraphEdge,
    objects: PhantomData<&'object Object>,
}

unsafe extern "C" fn graph_row(units: *const c_void, index: usize) -> GraphRow {
    let requests = unsafe { &*units.cast::<GraphRequests<'_, '_>>() };
    let unit = &requests.units[index];
    let (dependencies, count) = if requests.interfaces.is_empty() {
        (unit.dependencies.as_ptr().cast(), unit.dependencies.len())
    } else {
        (requests.interfaces.as_ptr().cast(), requests.interfaces.len())
    };
    GraphRow {
        dependencies,
        count,
        kind: match unit.kind {
            UnitKind::Entry { target: Target::Cpu, .. }
                if unit.dependencies.iter().any(|input| matches!(input, Dependency::Unit(_))) =>
                    GraphUnitKind::LinkedEntry,
            UnitKind::Entry { .. } => GraphUnitKind::Entry,
            UnitKind::Object(ObjectKind::Module(_)) => GraphUnitKind::Module,
            UnitKind::Object(_) => GraphUnitKind::Object,
        },
    }
}

unsafe extern "C" fn graph_edge(dependencies: *const c_void, index: usize) -> GraphEdge {
    match unsafe { *dependencies.cast::<Dependency<'_>>().add(index) } {
        Dependency::Unit(index) => GraphEdge { index, external: 0 },
        Dependency::Object(object) => GraphEdge { index: ptr::from_ref(object).expose_provenance(), external: 1 },
    }
}

unsafe extern "C" fn interface_edge(_: *const c_void, index: usize) -> GraphEdge {
    GraphEdge { index, external: 1 }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct GraphStorage {
    providers: *const GraphRange,
    captures: *const usize,
    contracts: *const usize,
    interfaces: *const usize,
    queue: *mut c_void,
}

const OUT_OF_RANGE: u64 = 1;
const DEPENDENCY_CYCLE: u64 = 2;
const ENTRY_PROVIDER: u64 = 3;

#[repr(C)]
struct GraphPlan<'object> {
    ids: *const usize,
    count: usize,
    storage: GraphStorage,
    units: usize,
    jobs: usize,
    entries: usize,
    status: u64,
    unit: usize,
    detail: usize,
    objects: PhantomData<&'object Object>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_graph::prepare_graph"]
    fn prepare_graph<'object>(source: GraphSource<'object>, host: GraphPreparation) -> GraphPlan<'object>;
    #[link_name = "bootstrap.build_graph::release_plan"]
    fn release_dependency_plan(ids: *const usize, storage: GraphStorage);
    #[link_name = "bootstrap.build_graph::lookup_capture_provider"]
    fn lookup_capture_provider(providers: ProviderNames, name: ByteField) -> usize;
    #[link_name = "bootstrap.build_schedule::run_worker"]
    fn run_worker(owner: *mut c_void, context: *const c_void, error: *mut c_void,
        semaphore: *mut c_void, host: WorkHost);
    #[link_name = "bootstrap.build_schedule::publish_work"]
    fn publish_work(owner: *mut c_void, index: usize, result: WorkResult, error: *mut c_void, host: WorkHost);
    #[link_name = "bootstrap.build_schedule::fail_worker_start"]
    fn fail_worker_start(owner: *mut c_void, error: *mut c_void, host: WorkHost);
    #[link_name = "bootstrap.build_graph::run_graph"]
    fn run_graph(owner: &GraphPlan<'_>, context: *const c_void, capacity: usize, done: *mut c_void,
        output: GraphOutput, host: GraphJoin) -> u32;
}

// The allocation moves into the graph state. Workers access its mutable
// scheduling rows under the state lock, and only the original Object
// references remain borrowed from the input.
unsafe impl Send for GraphPlan<'_> {}

impl<'object> GraphPlan<'object> {
    fn ids(&self) -> &[usize] {
        if self.count == 0 {
            &[]
        } else {
            // The B planner returned count initialized indices in this allocation.
            unsafe { std::slice::from_raw_parts(self.ids, self.count) }
        }
    }

    fn provider(&self, id: usize, interfaces: &[(&'object str, &'object crate::module::Imported)]) -> GraphProvider<'object> {
        if id < self.units {
            return GraphProvider::Unit(id);
        }
        let external = self.ids()[id - self.units];
        if interfaces.is_empty() {
            let object = ptr::with_exposed_provenance::<Object>(external);
            // The plan retains only the borrowed identities supplied by graph_edge.
            GraphProvider::Object(unsafe { &*object })
        } else {
            let (name, provider) = interfaces[external];
            GraphProvider::Interface(name, provider)
        }
    }

    fn dependency_ids(&self, unit: usize) -> &[usize] {
        // A successful B plan initializes one provider row per input unit.
        let rows = unsafe { std::slice::from_raw_parts(self.storage.providers, self.units) };
        rows[unit].slice(self.ids())
    }

    fn contract(&self, unit: usize) -> usize {
        // The B planner initialized one contract position for every original unit.
        unsafe { *self.storage.contracts.add(unit) }
    }

    fn interface(&self, unit: usize) -> usize {
        // Modules publish a source interface before their instance contracts.
        unsafe { *self.storage.interfaces.add(unit) }
    }

    fn capture_index(&self, unit: usize) -> usize {
        // Workers start after B has assigned the final indices for all units.
        let indices = unsafe { std::slice::from_raw_parts(self.storage.captures, self.units) };
        indices[unit]
    }
}

impl Drop for GraphPlan<'_> {
    fn drop(&mut self) {
        unsafe { release_dependency_plan(self.ids, self.storage); }
    }
}


const DESTINATION_NAME: u64 = 4;
const DESTINATION_CONFLICT: u64 = 5;
const GRAPH_SYSTEM_ERROR: u64 = 6;
const GRAPH_HOST_ERROR: u64 = 7;

fn check_graph(plan: &GraphPlan<'_>, capture: &GraphCapture<'_, '_>) -> Result<()> {
    let index = plan.unit;
    match plan.status {
        0 | GRAPH_HOST_ERROR => {}
        OUT_OF_RANGE => {
            return Err(std::io::Error::other(format!("构建单元引用越界：{index}")).into());
        }
        DEPENDENCY_CYCLE => {
            return Err(format!("构建依赖形成循环：单元{index} {}", capture.requests.units[index].path.display()).into());
        }
        ENTRY_PROVIDER => {
            return Err(format!("单元{index}不提供COFF对象").into());
        }
        DESTINATION_NAME => return Err(io::Error::new(ErrorKind::InvalidInput, "产物路径缺少文件名").into()),
        DESTINATION_CONFLICT => return Err(format!("构建图单元 {} 与 {index} 使用同一产物路径：{}",
            plan.detail, capture.prepared[index].artifact.display()).into()),
        GRAPH_SYSTEM_ERROR => return Err(io::Error::from_raw_os_error(plan.detail as i32).into()),
        status => return Err(io::Error::from_raw_os_error(status as i32).into()),
    }
    Ok(())
}

type GraphError = Box<dyn std::error::Error + Send + Sync>;

#[repr(C)]
struct GraphOutput { slots: *mut c_void, stride: usize, error: *mut c_void }

#[repr(C)]
struct GraphJoin {
    join: unsafe extern "C" fn(*const c_void, *mut c_void, usize),
    drop_output: unsafe extern "C" fn(*mut c_void),
}

#[derive(Clone, Copy)]
#[repr(u64)]
enum BuildWork {
    SourceDeclarations,
    ModuleContract,
    ModuleObject,
    EntryCode,
    EntryLink,
    Object,
    SourceCheck = 7,
    ModuleBinding,
    ModuleInstance,
    ModuleContractRecord,
    ModuleCode,
    ModuleView,
    ModuleViewFunction,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct BuildNode {
    source: usize,
    work: BuildWork,
    detail: usize,
    binding: usize,
}

#[repr(u64)]
enum WorkCompletion { Failed, Complete, BindModule, PublishDeclarations, PublishInstanceInputs, PrepareEmission, PrepareViews, Resume, PrepareViewFunctions }

#[repr(C)]
struct WorkResult {
    completion: WorkCompletion,
    checks: usize,
    children: usize,
    dependencies: *const crate::check::ViewDependency,
    dependency_count: usize,
}

#[repr(C)]
struct WorkHost {
    execute: unsafe extern "C" fn(*mut c_void, *const c_void, usize, BuildNode, *const c_void,
        *mut c_void, *mut c_void, *mut c_void),
    move_error: unsafe extern "C" fn(*mut c_void, *mut c_void),
    drop_error: unsafe extern "C" fn(*mut c_void),
    system_error: unsafe extern "C" fn(*mut c_void, u32),
}

const WORK_HOST: WorkHost = WorkHost {
    execute: execute_unit, move_error, drop_error, system_error,
};

type ViewFuture = std::pin::Pin<Box<dyn std::future::Future<Output = crate::check::PreparedViewEffects> + Send>>;

struct DeviceViewJob {
    future: ViewFuture,
    cache: crate::check::RequiredCache,
}

impl DeviceViewJob {
    fn new(
        views: std::sync::Arc<crate::check::ModuleViews>,
        device: std::sync::Arc<crate::compiler::GraphDevice>, group: usize, index: usize,
    ) -> Self {
        let future = Box::pin(async move { views.prepare_device_function(&device, group, index).await });
        Self { future, cache: crate::check::RequiredCache::new() }
    }

    fn poll(
        &mut self, wake: &std::task::Waker, complete: impl FnOnce(crate::check::PreparedViewEffects),
    ) -> std::task::Poll<()> {
        let Self { future, cache } = self;
        cache.with(|| future.as_mut().poll(&mut std::task::Context::from_waker(wake)).map(complete))
    }
}

struct DeviceViewWake { graph: usize, node: usize }

impl std::task::Wake for DeviceViewWake {
    fn wake(self: std::sync::Arc<Self>) {
        let result = WorkResult {
            completion: WorkCompletion::Resume, checks: 0, children: 0,
            dependencies: ptr::null(), dependency_count: 0,
        };
        // An accepted device reply holds this row in flight until it wakes it.
        unsafe { publish_work(self.graph as *mut c_void, self.node, result, ptr::null_mut(), WORK_HOST) };
    }
}

struct GraphExecution<'graph, 'source> {
    compiler: &'graph Compiler,
    prepared: &'graph [Prepared<'source>],
    inputs: &'graph [Inputs],
    interfaces: &'source [(&'source str, &'source crate::module::Imported)],
    plan: GraphPlan<'source>,
    semaphore: *mut c_void,
    device_views: std::sync::Mutex<std::collections::BTreeMap<
        usize, std::sync::Arc<std::sync::Mutex<DeviceViewJob>>,
    >>,
}

// Blink synchronizes the scheduling rows and result publication. Rust only
// reads the plan's frozen provider and capture indices during execution.
unsafe impl Sync for GraphExecution<'_, '_> {}

enum GraphValue {
    Output(Output),
    ModuleContracts,
    Declared(Box<DeclaredModule>),
    Entry(std::cell::UnsafeCell<Option<Box<PreparedEntry>>>),
}

struct DeclaredModule {
    name: String,
    provider: crate::module::Imported,
    checks: Vec<crate::frontend::WorldJob>,
    source: std::cell::UnsafeCell<Option<ModuleInput>>,
    emission: std::cell::UnsafeCell<Option<Box<object::ModuleEmission>>>,
}

enum ModuleInput {
    Declared(Box<object::DeclaredObject>),
    Bindings(object::ModuleBindings),
    Views(Box<object::ModuleViews>),
}

enum WorkProduct {
    Published(GraphValue),
    Completed,
    Pending,
    Bindings(usize),
    InstanceInputs(usize),
    Views(Box<object::ModuleViews>),
    ViewFunctions(usize),
    EmissionInputs { contracts: usize, code: usize },
}

impl GraphValue {
    fn into_output(self) -> Output {
        match self { Self::Output(value) => value, _ => unreachable!() }
    }
}

struct Published(*const GraphValue);

// B publishes a slot before any dependent work starts and keeps it until join.
unsafe impl Sync for Published {}

impl Published {
    fn get(&self, index: usize) -> &GraphValue {
        unsafe { &*self.0.add(index) }
    }

    fn object(&self, index: usize) -> &Arc<ObjectCompilation> {
        match self.get(index) {
            GraphValue::Output(Output::Object(value)) => value,
            _ => unreachable!(),
        }
    }

    fn import_into(&self, index: usize, imports: &mut crate::module::Imports) -> crate::codec::Result<()> {
        match self.get(index) {
            GraphValue::Declared(value) => imports.insert_provider(value.name.clone(), value.provider.clone()),
            GraphValue::Output(Output::Object(value)) => imports.object(&value.object),
            _ => unreachable!(),
        }
    }

    fn imports(&self, graph: &GraphExecution<'_, '_>, unit: usize) -> crate::codec::Result<crate::module::Imports> {
        let mut imports = crate::module::Imports::default();
        for provider in graph.dependencies(unit) {
            match provider {
                GraphProvider::Unit(id) => self.import_into(graph.plan.interface(id), &mut imports)?,
                GraphProvider::Object(value) => imports.object(value)?,
                GraphProvider::Interface(name, value) => imports.insert_provider(name.to_owned(), value.clone())?,
            }
        }
        Ok(imports)
    }

    fn module(&self, slot: usize) -> &DeclaredModule {
        let GraphValue::Declared(module) = self.get(slot) else { unreachable!() };
        module
    }

    fn take_entry(&self, slot: usize) -> Box<PreparedEntry> {
        let GraphValue::Entry(entry) = self.get(slot) else { unreachable!() };
        // B only gives this prepared entry to its own publication job.
        unsafe { (&mut *entry.get()).take().unwrap() }
    }
}

impl<'source> GraphExecution<'_, 'source> {
    fn dependencies(&self, unit: usize) -> impl ExactSizeIterator<Item = GraphProvider<'source>> + Clone + '_ {
        self.plan.dependency_ids(unit).iter().map(move |&id| self.plan.provider(id, self.interfaces))
    }

    fn execute<T: Send>(&self, semaphore: *mut c_void,
        run: impl FnOnce(&crate::compiler::Worker) -> Result<T> + Send,
    ) -> Result<T> {
        if semaphore.is_null() {
            self.compiler.execute(run).map_err(|error| match error {
                crate::parallel::Error::Work(error) => error,
                crate::parallel::Error::Resource(error) => Box::new(error) as GraphError,
            })
        } else {
            let worker = unsafe { self.compiler.inherited_worker(semaphore) };
            run(&worker)
        }
    }

    fn module_contract(&self, worker: &crate::compiler::Worker, index: usize, published: &Published) -> Result<WorkProduct> {
        let unit = &self.prepared[index];
        let UnitKind::Object(ObjectKind::Module(instances)) = unit.source.kind else { unreachable!() };
        let declared = published.module(self.plan.interface(index));
        // The B contract job owns preparation. The object job takes the finished emission after all its dependencies.
        // The scheduler only resumes this job after all borrowings of its input have ended.
        let slot = unsafe { &mut *declared.source.get() };
        let (views, published_inputs) = match slot.take().unwrap() {
            ModuleInput::Declared(source) => match object::prepare_module(
                worker, *source, instances, Some(declared.provider.interface.clone()),
            )? {
                object::ModulePreparation::Reused(value) => {
                    declared.provider.definitions.publish(Arc::new(crate::module::ContractDefinitions::from_object(&value.object)));
                    return Ok(WorkProduct::Published(GraphValue::Output(Output::Object(Arc::new(value)))));
                }
                object::ModulePreparation::Source(input) => {
                    let bindings = input.bind();
                    let count = bindings.len();
                    if count != 0 {
                        *slot = Some(ModuleInput::Bindings(bindings));
                        return Ok(WorkProduct::Bindings(count));
                    }
                    (bindings.prepare(worker)?, false)
                }
            },
            ModuleInput::Bindings(bindings) => (bindings.prepare(worker)?, false),
            ModuleInput::Views(views) => (*views, true),
        };
        if !published_inputs && views.len() != 0 {
            return Ok(WorkProduct::Views(Box::new(views)));
        }
        let emission = Box::new(views.finish(worker)?);
        declared.provider.definitions.publish(emission.contracts.contract.definitions.clone());
        let contracts = emission.contracts.len();
        let code = emission.code.len();
        unsafe { *declared.emission.get() = Some(emission) };
        Ok(WorkProduct::EmissionInputs { contracts, code })
    }

    fn compile(&self, worker: &crate::compiler::Worker, job: usize, node: BuildNode, published: &Published) -> Result<GraphValue> {
        let index = node.source;
        let unit = &self.prepared[index];
        let source = &unit.source;
        let inputs = &self.inputs[self.plan.capture_index(index)];
        let artifact = Artifact { path: &unit.artifact, replace_existing: unit.replace_existing };
        let import = || published.imports(self, index);
        match (node.work, source.kind) {
            (BuildWork::SourceDeclarations, UnitKind::Object(kind @ ObjectKind::Module(instances))) => {
                let mut checks = Vec::new();
                let declared = object::declare_importing(worker, &source.path, &source.root, kind,
                    artifact, inputs, import, Some(&mut checks))?;
                let name = declared.module.clone();
                let interface = declared.interface();
                let module = if unit.replace_existing {
                    ModuleInput::Declared(Box::new(declared))
                } else {
                    // Destination registration found no object to restore.
                    ModuleInput::Bindings(object::module_source(worker, declared, instances, Some(interface.clone()))?.bind())
                };
                Ok(GraphValue::Declared(Box::new(DeclaredModule {
                    name,
                    provider: crate::module::Imported {
                        interface,
                        definitions: Arc::new(crate::module::PublishedContracts::from_source(index)),
                    },
                    checks,
                    source: std::cell::UnsafeCell::new(Some(module)),
                    emission: std::cell::UnsafeCell::new(None),
                })))
            }
            (BuildWork::ModuleObject, UnitKind::Object(_)) => {
                let object = match published.get(self.plan.contract(index)) {
                    GraphValue::ModuleContracts => {
                        let module = published.module(self.plan.interface(index));
                        let emission = unsafe { (&mut *module.emission.get()).take().unwrap() };
                        Arc::new(emission.emit(worker)?)
                    }
                    GraphValue::Output(Output::Object(value)) => value.clone(),
                    _ => unreachable!(),
                };
                Ok(GraphValue::Output(Output::Object(object)))
            }
            (BuildWork::Object, UnitKind::Object(kind)) => {
                let value = object::prepare_importing(worker, &source.path, &source.root, kind, artifact,
                    inputs, import)?;
                Ok(GraphValue::Output(Output::Object(Arc::new(value))))
            }
            (work @ (BuildWork::EntryCode | BuildWork::EntryLink), UnitKind::Entry { entry, target }) => {
                let providers = || self.dependencies(index).map(|dependency| match dependency {
                    GraphProvider::Unit(id) => &published.object(id).object,
                    GraphProvider::Object(object) => object,
                    GraphProvider::Interface(..) => unreachable!("linked build entries consume objects"),
                });
                if let BuildWork::EntryLink = work {
                    return published.take_entry(self.plan.contract(index)).complete(Vec::new(), providers())
                        .map(|value| GraphValue::Output(Output::Entry(value)));
                }
                let imports = || {
                    if self.plan.dependency_ids(index).is_empty() { return Ok(None); }
                    import().map(Some)
                };
                let prepared = prepare_entry(worker, &source.path, &source.root, entry, target,
                    EntryOutput::Artifact(artifact), imports, Some(inputs), inputs.entry_checks())?;
                if job != index {
                    return Ok(GraphValue::Entry(std::cell::UnsafeCell::new(Some(Box::new(prepared)))));
                }
                let result = if target == Target::Cpu {
                    prepared.complete(Vec::new(), providers())
                } else {
                    prepared.complete(Vec::new(), std::iter::empty())
                };
                result.map(|value| GraphValue::Output(Output::Entry(value)))
            }
            _ => unreachable!(),
        }
    }
}

unsafe extern "C" fn execute_unit(owner: *mut c_void, context: *const c_void, index: usize, node: BuildNode,
    outputs: *const c_void, output: *mut c_void, error: *mut c_void, semaphore: *mut c_void) {
    let graph = unsafe { &*context.cast::<GraphExecution<'_, '_>>() };
    let published = Published(outputs.cast());
    let graph_address = owner as usize;
    let result = graph.execute(semaphore, |worker| match node.work {
        BuildWork::SourceCheck => {
            let module = published.module(graph.plan.interface(node.source));
            let input = unsafe { &*module.source.get() }.as_ref().unwrap();
            let declarations = match input {
                ModuleInput::Declared(input) => &input.declarations,
                ModuleInput::Bindings(bindings) => bindings.declarations(),
                ModuleInput::Views(_) => unreachable!(),

            };
            crate::frontend::check_prepared_declaration(declarations, worker, module.checks[node.detail])?;
            Ok(WorkProduct::Completed)
        }
        BuildWork::ModuleBinding => {
            let module = published.module(graph.plan.interface(node.source));
            let Some(ModuleInput::Bindings(bindings)) = (unsafe { &*module.source.get() }) else { unreachable!() };
            let instances = bindings.bind(worker, node.detail);
            Ok(if instances == 0 { WorkProduct::Completed } else { WorkProduct::InstanceInputs(instances) })
        }
        BuildWork::ModuleInstance => {
            let module = published.module(graph.plan.interface(node.source));
            let Some(ModuleInput::Bindings(bindings)) = (unsafe { &*module.source.get() }) else { unreachable!() };
            unsafe { bindings.bind_instance(worker, node.binding, node.detail) };
            Ok(WorkProduct::Completed)
        }
        BuildWork::ModuleView => {
            let module = published.module(graph.plan.interface(node.source));
            let Some(ModuleInput::Views(views)) = (unsafe { &*module.source.get() }) else { unreachable!() };
            let functions = views.view_jobs().view_functions(worker, node.detail);
            Ok(if functions == 0 { WorkProduct::Completed } else { WorkProduct::ViewFunctions(functions) })
        }
        BuildWork::ModuleViewFunction => {
            let module = published.module(graph.plan.interface(node.source));
            let Some(ModuleInput::Views(views)) = (unsafe { &*module.source.get() }) else { unreachable!() };
            if let Some(device) = graph.compiler.graph_device() {
                let job = {
                    let mut active = graph.device_views.lock().unwrap();
                    active.entry(index).or_insert_with(|| {
                        std::sync::Arc::new(std::sync::Mutex::new(
                            DeviceViewJob::new(views.view_jobs(), device, node.binding, node.detail),
                        ))
                    }).clone()
                };
                let wake = std::task::Waker::from(std::sync::Arc::new(DeviceViewWake {
                    graph: graph_address, node: index,
                }));
                let status = job.lock().unwrap().poll(&wake, |effects| {
                    views.view_jobs().finish_device_function(worker, node.binding, node.detail, effects);
                });
                if status.is_pending() {
                    return Ok(WorkProduct::Pending);
                }
                graph.device_views.lock().unwrap().remove(&index);
            } else {
                views.view_jobs().solve_function(worker, node.binding, node.detail);
            }
            Ok(WorkProduct::Completed)
        }
        BuildWork::ModuleContractRecord => {
            let module = published.module(graph.plan.interface(node.source));
            unsafe { (&*module.emission.get()).as_ref().unwrap().contracts.encode(node.detail) };
            Ok(WorkProduct::Completed)
        }
        BuildWork::ModuleCode => {
            let module = published.module(graph.plan.interface(node.source));
            unsafe { (&*module.emission.get()).as_ref().unwrap().code.lower(worker, node.detail) }?;
            Ok(WorkProduct::Completed)
        }
        BuildWork::ModuleContract => graph.module_contract(worker, node.source, &published),
        _ => graph.compile(worker, index, node, &published).map(WorkProduct::Published),
    });
    let complete = WorkResult {
        completion: WorkCompletion::Complete, checks: 0, children: 0,
        dependencies: ptr::null(), dependency_count: 0,
    };
    let publication = match result {
        Ok(WorkProduct::Published(mut value)) => {
            let result = match &mut value {
                GraphValue::Declared(module) => {
                    let bindings = match module.source.get_mut().as_ref().unwrap() {
                        ModuleInput::Bindings(bindings) => bindings.len(),
                        ModuleInput::Declared(_) => 0,
                        ModuleInput::Views(_) => unreachable!(),

                    };
                    WorkResult {
                        completion: WorkCompletion::PublishDeclarations, checks: module.checks.len(), children: bindings,
                        ..complete
                    }
                }
                _ => complete,
            };
            unsafe { output.cast::<GraphValue>().write(value) };
            result
        }
        Ok(WorkProduct::Completed) => complete,
        Ok(WorkProduct::Pending) => return,
        Ok(WorkProduct::ViewFunctions(count)) => WorkResult {
            completion: WorkCompletion::PrepareViewFunctions, children: count, ..complete
        },
        Ok(WorkProduct::Bindings(count)) => WorkResult {
            completion: WorkCompletion::BindModule, children: count, ..complete
        },
        Ok(WorkProduct::InstanceInputs(count)) => WorkResult {
            completion: WorkCompletion::PublishInstanceInputs, children: count, ..complete
        },
        Ok(WorkProduct::Views(views)) => {
            let module = published.module(graph.plan.interface(node.source));
            let dependencies = views.dependencies();
            let result = WorkResult {
                completion: WorkCompletion::PrepareViews, checks: 0, children: views.len(),
                dependencies: dependencies.as_ptr(), dependency_count: dependencies.len(),
            };
            unsafe { *module.source.get() = Some(ModuleInput::Views(views)) };
            result
        }
        Ok(WorkProduct::EmissionInputs { contracts, code }) => {
            unsafe { output.cast::<GraphValue>().write(GraphValue::ModuleContracts) };
            WorkResult {
                completion: WorkCompletion::PrepareEmission, checks: contracts, children: code, ..complete
            }
        }
        Err(value) => {
            unsafe { error.cast::<GraphError>().write(value) };
            WorkResult { completion: WorkCompletion::Failed, ..complete }
        }
    };
    unsafe { publish_work(owner, index, publication, error, WORK_HOST) };
}

unsafe extern "C" fn move_error(target: *mut c_void, source: *mut c_void) {
    unsafe { target.cast::<GraphError>().write(source.cast::<GraphError>().read()) };
}

unsafe extern "C" fn drop_error(error: *mut c_void) {
    unsafe { ptr::drop_in_place(error.cast::<GraphError>()) };
}

unsafe extern "C" fn system_error(error: *mut c_void, status: u32) {
    unsafe { error.cast::<GraphError>().write(Box::new(io::Error::from_raw_os_error(status as i32))) };
}

unsafe extern "C" fn drop_output(output: *mut c_void) {
    unsafe { ptr::drop_in_place(output.cast::<GraphValue>()) };
}

#[repr(C)]
struct PreparedPath {
    data: *const u16,
    units: usize,
    replace: *mut bool,
}

#[repr(C)]
struct GraphPreparation {
    capture: CaptureSource,
    prepare: unsafe extern "C" fn(*mut c_void, usize, bool) -> PreparedPath,
    header: unsafe extern "C" fn(*mut c_void, usize) -> bool,
    device: u32,
}

struct GraphCapture<'graph, 'source> {
    requests: GraphRequests<'graph, 'source>,
    prepared: Vec<Prepared<'source>>,
    artifact_units: Vec<u16>,
    headers: Vec<Arc<crate::syntax::Module>>,
    capture: Capture,
    captured: Vec<CapturedUnit>,
    error: Result<()>,
}

impl<'source> GraphCapture<'_, 'source> {
    fn prepare(&mut self, index: usize, multiple: bool) -> Result<PreparedPath> {
        let unit = &self.requests.units[index];
        let header = source_path::canonicalize(&source_path::with_extension(unit.path, u16::from(b'h')))?;
        let extension: Vec<_> = unit.path.extension().unwrap_or_else(|| OsStr::new("b")).encode_wide().collect();
        let path = source_path::with_extension_units(&header, &extension);
        let root = source_path::canonicalize(unit.root)?;
        let output = source_path::absolute(unit.output)?;
        let artifact = match unit.kind {
            UnitKind::Object(_) => output,
            UnitKind::Entry { entry, target } =>
                entry_artifact(&path, &root, entry, entry_backend(target)?, &output),
        };
        let source = PreparedSource { path, root, kind: unit.kind };
        let (data, units) = if multiple {
            self.artifact_units = source_path::path_units(artifact.as_os_str())?;
            (self.artifact_units.as_ptr(), self.artifact_units.len() - 1)
        } else {
            (ptr::null(), 0)
        };
        self.prepared.push(Prepared { source, artifact, replace_existing: false });
        Ok(PreparedPath { data, units, replace: &mut self.prepared[index].replace_existing })
    }
}

unsafe extern "C" fn prepare_graph_unit(context: *mut c_void, index: usize, multiple: bool) -> PreparedPath {
    let capture = unsafe { &mut *context.cast::<GraphCapture<'_, '_>>() };
    match capture.prepare(index, multiple) {
        Ok(path) => path,
        Err(error) => {
            capture.error = Err(error);
            PreparedPath { data: ptr::null(), units: 0, replace: ptr::null_mut() }
        }
    }
}

unsafe extern "C" fn prepare_graph_header(context: *mut c_void, index: usize) -> bool {
    let capture = unsafe { &mut *context.cast::<GraphCapture<'_, '_>>() };
    let unit = &capture.prepared[index].source;
    match capture.capture.header(&unit.path, capture.requests.library.is_some()) {
        Ok(header) => { capture.headers.push(header); true }
        Err(error) => { capture.error = Err(error.into()); false }
    }
}

pub(super) struct ProviderBindings<'graph, 'source> {
    names: ProviderNames,
    plan: &'graph GraphPlan<'source>,
    prepared: &'graph [Prepared<'source>],
    interfaces: &'source [(&'source str, &'source crate::module::Imported)],
}

impl ProviderBindings<'_, '_> {
    pub(super) fn is_empty(&self) -> bool { self.names.count == 0 }

    pub(super) fn lookup(&self, name: &str) -> usize {
        // The B rows and their borrowed names stay live through this capture.
        unsafe { lookup_capture_provider(self.names, name.as_bytes().into()) }
    }

    pub(super) fn interface(&self, id: usize) -> ProviderInterface<'_> {
        match self.plan.provider(id, self.interfaces) {
            GraphProvider::Unit(index) => ProviderInterface::Unit(&self.prepared[index].source.path),
            GraphProvider::Object(object) => ProviderInterface::Object(object),
            GraphProvider::Interface(_, provider) => ProviderInterface::Interface(&provider.interface.header),
        }
    }
}

unsafe extern "C" fn capture_key(context: *mut c_void, index: usize, key: *mut CapturePath) -> bool {
    let state = unsafe { &*context.cast::<GraphCapture<'_, '_>>() };
    let unit = &state.prepared[index].source;
    if !matches!(unit.kind, UnitKind::Entry { .. }) { return false; }
    unsafe { key.write(CapturePath {
        path: unit.path.as_os_str().as_encoded_bytes().into(),
        root: unit.root.as_os_str().as_encoded_bytes().into(),
    }); }
    true
}

unsafe extern "C" fn capture_provider_name(context: *const c_void, plan: *const GraphPlan<'_>, id: usize) -> ByteField {
    let state = unsafe { &*context.cast::<GraphCapture<'_, '_>>() };
    let name = match unsafe { &*plan }.provider(id, state.requests.interfaces) {
        GraphProvider::Unit(index) => state.headers[index].name(),
        GraphProvider::Object(object) => object.name(),
        GraphProvider::Interface(name, _) => name,
    };
    name.as_bytes().into()
}

unsafe extern "C" fn capture_unit(context: *mut c_void, plan: *const GraphPlan<'_>, index: usize,
    shared: bool, names: ProviderNames) -> i32 {
    let state = unsafe { &mut *context.cast::<GraphCapture<'_, '_>>() };
    let unit = &state.prepared[index].source;
    let providers = ProviderBindings {
        names, plan: unsafe { &*plan }, prepared: &state.prepared, interfaces: state.requests.interfaces,
    };
    let requests = match unit.kind {
        UnitKind::Object(ObjectKind::Module(requests)) => requests,
        _ => &[],
    };
    match state.capture.capture(&unit.path, &unit.root, providers, requests, shared) {
        Ok(unit) => { state.captured.push(unit); 0 }
        Err(status) => status,
    }
}


// The Blink schedule keeps its state and output slots alive until this join returns.
struct GraphWorkers<'a, 'graph, 'source> {
    graph: &'a GraphExecution<'graph, 'source>,
    state: *mut c_void,
}

unsafe impl Sync for GraphWorkers<'_, '_, '_> {}

impl GraphWorkers<'_, '_, '_> {
    fn run(&self, semaphore: *mut c_void) {
        let mut error = MaybeUninit::<GraphError>::uninit();
        unsafe { run_worker(self.state, ptr::from_ref(self.graph).cast(), error.as_mut_ptr().cast(), semaphore, WORK_HOST) };
    }
}

unsafe extern "C" fn join_graph(context: *const c_void, state: *mut c_void, workers: usize) {
    let graph = unsafe { &*context.cast::<GraphExecution<'_, '_>>() };
    let workers_state = GraphWorkers { graph, state };
    let helper = || workers_state.run(workers_state.graph.semaphore);
    thread::scope(|scope| {
        for _ in 1..workers {
            if let Err(error) = thread::Builder::new().spawn_scoped(scope, &helper) {
                let mut error = MaybeUninit::new(Box::new(error) as GraphError);
                unsafe { fail_worker_start(state, error.as_mut_ptr().cast(), WORK_HOST) };
                break;
            }
        }
        workers_state.run(ptr::null_mut());
    });
    graph.device_views.lock().unwrap().clear();
}

pub fn compile_graph(units: &[Unit<'_>]) -> Result<Vec<Output>> {
    Compiler::available()?.build_graph(units)
}

impl Compiler {
    pub fn build_graph(&self, units: &[Unit<'_>]) -> Result<Vec<Output>> {
        let outputs = self.build_graph_requests(GraphRequests { units, library: None, interfaces: &[] })?;
        Ok(outputs.into_iter().map(GraphValue::into_output).collect())
    }

    #[doc(hidden)]
    pub fn build_bootstrap(&self, units: &[Unit<'_>], library: &Path) -> Result<()> {
        self.build_graph_requests(GraphRequests { units, library: Some(library), interfaces: &[] }).map(drop)
    }

    fn build_object_graph(
        &self, path: &Path, root: &Path, kind: ObjectKind<'_>, output: &Path,
        imports: crate::codec::Result<crate::module::Imports>,
    ) -> Result<ObjectCompilation> {
        let imports = imports.map_err(|error| crate::ast::Diagnostic {
            source: crate::ast::Source { path: path.to_path_buf(), text: "".into() },
            span: crate::ast::Span::default(), code: "B270", message: error.to_string(),
        })?;
        let interfaces: Vec<_> = imports.modules.iter().map(|(name, provider)| (name.as_str(), provider)).collect();
        let unit = Unit { path, root, kind: UnitKind::Object(kind), dependencies: &[], output };
        let mut outputs = self.build_graph_requests(GraphRequests {
            units: std::slice::from_ref(&unit), library: None, interfaces: &interfaces,
        })?;
        let GraphValue::Output(Output::Object(built)) = outputs.swap_remove(0) else { unreachable!() };
        Ok(Arc::into_inner(built).expect("the graph released all internal object references"))
    }

    fn build_graph_requests(&self, requests: GraphRequests<'_, '_>) -> Result<Vec<GraphValue>> {
        let count = requests.units.len();
        if count == 0 { return Ok(Vec::new()); }
        let (prepared, inputs, plan) = self.execute(|_| {
            let mut capture = GraphCapture {
                requests, prepared: Vec::with_capacity(count), artifact_units: Vec::new(),
                headers: Vec::with_capacity(count), capture: Capture::new(requests.library),
                captured: Vec::new(), error: Ok(()),
            };
            let plan = unsafe { prepare_graph(GraphSource {
                units: ptr::from_ref(&requests).cast(), count, row: graph_row,
                edge: if requests.interfaces.is_empty() { graph_edge } else { interface_edge }, objects: PhantomData,
            }, GraphPreparation {
                capture: CaptureSource {
                    context: ptr::from_mut(&mut capture).cast(),
                    key: capture_key, provider: capture_provider_name, capture: capture_unit,
                },
                prepare: prepare_graph_unit, header: prepare_graph_header,
                device: u32::from(self.graph_device().is_some()),
            }) };
            check_graph(&plan, &capture)?;
            capture.error?;
            let inputs = capture.capture.finish(capture.captured);
            Ok::<_, GraphError>((capture.prepared, inputs, plan))
        }).map_err(|error| match error {
            crate::parallel::Error::Work(error) => error,
            crate::parallel::Error::Resource(error) => Box::new(error) as GraphError,
        })?;
        let mut outputs = Vec::<GraphValue>::with_capacity(plan.jobs);
        let mut error = MaybeUninit::<GraphError>::uninit();
        let shared = self.shared_batch()?;
        let (capacity, done, semaphore) = match shared.as_ref() {
            Some(batch) => {
                let (done, semaphore) = batch.handles();
                (thread::available_parallelism()?.get(), done, semaphore)
            }
            None => (self.workers(), ptr::null_mut(), ptr::null_mut()),
        };
        let graph = GraphExecution { compiler: self, prepared: &prepared, inputs: &inputs,
            interfaces: requests.interfaces, plan, semaphore, device_views: Default::default() };
        let output = GraphOutput {
            slots: outputs.as_mut_ptr().cast(), stride: size_of::<GraphValue>(), error: error.as_mut_ptr().cast(),
        };
        let failed = unsafe { run_graph(&graph.plan, ptr::from_ref(&graph).cast(), capacity, done,
            output, GraphJoin { join: join_graph, drop_output },
        ) };
        if failed != 0 { return Err(unsafe { error.assume_init() }); }
        // The successful schedule published each final slot exactly once.
        unsafe { outputs.set_len(count) };
        Ok(outputs)
    }
}

mod code_observation {
    use super::{Compilation, Result, sha256_text};
    use crate::{native::{NativeCode, material::cpu_ranges::{capture, restore}}, resource};
    use std::{ffi::c_void, ops::Range, path::Path, ptr};

    #[repr(C)]
    struct Bytes { data: *const u8, length: usize }

    impl Bytes {
        fn from_slice<T>(values: &[T]) -> Self {
            Self { data: values.as_ptr().cast(), length: values.len() }
        }
    }

    #[repr(C)]
    struct Sink {
        context: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    }

    #[repr(C)]
    struct QueryInput {
        digest: Bytes,
        programs: usize,
        templates: usize,
        start: usize,
        end: usize,
        execution_image: u32,
        selected: u32,
    }

    #[repr(u32)]
    enum ImageKind { Cpu, Gpu, Failed }

    #[repr(C)]
    struct ImageOutput { code: Bytes, kind: ImageKind }

    #[repr(u32)]
    #[allow(dead_code)]
    enum QueryStatus { Ready, Reversed, Failed }

    #[repr(C)]
    struct QueryHost {
        context: *mut c_void,
        image: unsafe extern "C" fn(*mut c_void, usize, u32) -> ImageOutput,
        sink: Sink,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.artifact_encoding::write_observation_query"]
        fn b_query(input: QueryInput, output: QueryHost) -> QueryStatus;
    }

    fn image_codes<P>(image: &resource::Image<P>) -> impl Iterator<Item = &NativeCode> {
        let cpu = match image { resource::Image::Cpu(image) => Some(image), resource::Image::Gpu(_) => None };
        cpu.into_iter().flat_map(crate::native::ProgramImage::code)
    }

    fn image_codes_mut<P>(image: &mut resource::Image<P>) -> impl Iterator<Item = &mut NativeCode> {
        let cpu = match image { resource::Image::Cpu(image) => Some(image), resource::Image::Gpu(_) => None };
        cpu.into_iter().flat_map(crate::native::ProgramImage::code_mut)
    }

    impl Compilation {
        /// Captures original CPU range facts. A cache-only result without facts returns an error.
        /// The caller owns persistence; these bytes contain no execution code or execution plan.
        pub fn code_observations(&self) -> Result<Vec<u8>> {
            capture(self.programs.iter().flat_map(image_codes).chain(self.templates.iter().flat_map(image_codes)))
        }
        /// Attaches matching facts to the original code images without changing execution bytes.
        /// All entries are checked before any observation field is changed.
        pub fn restore_code_observations(&mut self, material: &[u8]) -> Result<()> {
            restore(self.programs.iter_mut().flat_map(image_codes_mut).chain(self.templates.iter_mut().flat_map(image_codes_mut)), material)
        }
    }

    impl resource::Module {
        /// Captures original CPU facts; deserialized execution-only images have none to export.
        pub fn code_observations(&self) -> Result<Vec<u8>> {
            let images = self.images.iter().filter(|i| !crate::ir::ProgramInterface::requires_bindings(*i))
                .chain(self.images.iter().filter(|i| crate::ir::ProgramInterface::requires_bindings(*i)));
            capture(images.flat_map(image_codes))
        }
        /// Restores only matching observation fields.
        pub fn restore_code_observations(&mut self, material: &[u8]) -> Result<()> {
            let (programs, templates): (Vec<_>, Vec<_>) = self.images.iter_mut()
                .partition(|i| !crate::ir::ProgramInterface::requires_bindings(*i));
            restore(programs.into_iter().chain(templates).flat_map(image_codes_mut), material)
        }
    }

    enum Images<'a> {
        Build(&'a Compilation),
        Execution(&'a resource::Module),
    }

    struct Query<'a> {
        images: Images<'a>,
        selected: Option<Range<usize>>,
        current: String,
        error: Option<Box<dyn std::error::Error + Send + Sync>>,
    }

    fn source_image<P>(image: &resource::Image<P>, selected: Option<&Range<usize>>) -> Result<(ImageKind, String)> {
        match image {
            resource::Image::Cpu(image) => Ok((ImageKind::Cpu,
                image.facts_json(selected).map_err(|error| std::io::Error::other(error.to_string()))?)),
            resource::Image::Gpu(_) if selected.is_some() => Ok((ImageKind::Gpu, String::new())),
            resource::Image::Gpu(image) => Ok((ImageKind::Gpu, image.code_json()?)),
        }
    }

    impl Query<'_> {
        unsafe extern "C" fn image(context: *mut c_void, index: usize, template: u32) -> ImageOutput {
            let state = unsafe { &mut *context.cast::<Self>() };
            let range = state.selected.as_ref();
            let image = match state.images {
                Images::Build(build) if template != 0 => source_image(&build.templates[index], range),
                Images::Build(build) => source_image(&build.programs[index], range),
                Images::Execution(module) => source_image(&module.images[index], range),
            };
            match image {
                Ok((kind, value)) => {
                    state.current = value;
                    ImageOutput { code: Bytes::from_slice(state.current.as_bytes()), kind }
                }
                Err(error) => {
                    state.error = Some(error);
                    ImageOutput { code: Bytes::from_slice(&[] as &[u8]), kind: ImageKind::Failed }
                }
            }
        }

        unsafe extern "C" fn append(context: *mut c_void, bytes: *const u8, length: usize) {
            let output = unsafe { &mut *context.cast::<Vec<u8>>() };
            output.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
        }

        fn write(mut self, digest: &str) -> Result<String> {
            let (programs, templates, execution_image) = match self.images {
                Images::Build(build) => (build.programs.len(), build.templates.len(), false),
                Images::Execution(module) => (module.images.len(), 0, true),
            };
            let (start, end) = self.selected.as_ref().map_or((0, 0), |range| (range.start, range.end));
            let input = QueryInput {
                digest: Bytes::from_slice(digest.as_bytes()), programs, templates, start, end,
                execution_image: u32::from(execution_image), selected: u32::from(self.selected.is_some()),
            };
            let mut output = Vec::new();
            let status = unsafe { b_query(input, QueryHost {
                context: ptr::from_mut(&mut self).cast(), image: Self::image,
                sink: Sink { context: ptr::from_mut(&mut output).cast(), append: Self::append },
            }) };
            match status {
                QueryStatus::Ready => Ok(unsafe { String::from_utf8_unchecked(output) }),
                QueryStatus::Reversed => Err("CPU source query range is reversed".into()),
                QueryStatus::Failed => Err(self.error.unwrap()),
            }
        }
    }

    fn build_query(path: &Path, material: Option<&[u8]>, selected: Option<Range<usize>>) -> Result<String> {
        let (mut compilation, digest) = unsafe { super::load_with_sha256(path) }?;
        if let Some(material) = material { compilation.restore_code_observations(material)?; }
        Query { images: Images::Build(&compilation), selected, current: String::new(), error: None }.write(&digest)
    }

    fn execution_query(execution: &[u8], material: Option<&[u8]>, selected: Option<Range<usize>>) -> Result<String> {
        let mut module = unsafe { resource::from_compiler_output(execution) }
            .map_err(|error| std::io::Error::other(error.to_string()))?;
        if let Some(material) = material { module.restore_code_observations(material)?; }
        let digest = sha256_text(execution);
        Query { images: Images::Execution(&module), selected, current: String::new(), error: None }.write(&digest)
    }

    /// Reads saved CPU ranges and original GPU modules without sources, workers or execution.
    pub fn code_facts(path: &Path, material: Option<&[u8]>) -> Result<String> {
        build_query(path, material, None)
    }

    /// Reads an explicitly selected BLRI without creating executable memory or runtime resources.
    pub fn image_code_facts(execution: &[u8], material: Option<&[u8]>) -> Result<String> {
        execution_query(execution, material, None)
    }

    /// Queries original CPU sources from a BLBI.
    pub fn source_facts(path: &Path, range: Range<usize>, material: Option<&[u8]>) -> Result<String> {
        build_query(path, material, Some(range))
    }

    /// Queries original CPU sources from a BLRI.
    pub fn image_source_facts(execution: &[u8], range: Range<usize>, material: Option<&[u8]>) -> Result<String> {
        execution_query(execution, material, Some(range))
    }
}
