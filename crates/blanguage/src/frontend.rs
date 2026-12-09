mod type_value;
pub(crate) mod declarations;
use declarations::{Directory, OrderedDirectory};
use crate::names::{Bytes, Imports, NameRows};
use crate::syntax::wire;
use std::ffi::c_void;
use crate::{file_bytes::FileBytes, *};
use std::{
    cell::{RefCell, UnsafeCell},
    fmt::Write,
    future::Future,
    io,
    marker::{PhantomData, PhantomPinned},
    mem::{self, MaybeUninit, offset_of},
    pin::Pin,
    ptr,
    task::{Context, Poll, Waker},
    collections::{BTreeMap, BTreeSet},
    path::{Path, PathBuf},
    sync::{Arc, OnceLock},
};

unsafe extern "C" {
    #[link_name = "bootstrap.signatures::function_has_requires"]
    fn function_has_requires(declaration: wire::SignatureNode) -> u32;
}

#[derive(Clone)]
pub(crate) enum DefinitionSyntax { Source, CompiledInterface }

pub(crate) struct EvaluatedConstant {
    pub(crate) value: (ir::Ty, Vec<ir::Bits>, Option<Arc<ir::GeneratedOrigin>>),
    pub(crate) inputs: build::InputDeclarations,
}

pub(crate) use crate::module::Requirement;

#[derive(Clone)]
pub(crate) struct Definition {
    pub(crate) function: crate::syntax::Function,
    pub(crate) interface_declaration: Option<crate::syntax::Function>,
    pub(crate) syntax_origin: DefinitionSyntax,
    pub(crate) execution: Requirement,
    pub(crate) source: Source,
    pub(crate) module: String,
    pub(crate) imports: Imports,
    pub(crate) public: bool,
    pub(crate) compiled: Option<Arc<module::PublishedContracts>>,
    pub(crate) constant: OnceLock<Arc<EvaluatedConstant>>,
}
impl Definition {
    pub(crate) fn source_origin(&self) -> Option<ir::SourceOrigin> {
        match (&self.syntax_origin, &self.function.body()) {
            (DefinitionSyntax::Source, Some(_)) => Some(ir::SourceOrigin {
                source: self.source.clone(), span: self.function.span(),
                module: self.module.clone(), definition: self.function.name().to_owned(),
            }),
            _ => None,
        }
    }
    pub(crate) fn declaration_origin(&self) -> Option<ir::SourceDeclaration> {
        if self.function.body().is_some() { return None; }
        let representation = match &self.syntax_origin {
            DefinitionSyntax::Source => ir::DeclarationRepresentation::Source,
            DefinitionSyntax::CompiledInterface => ir::DeclarationRepresentation::CompiledInterface,
        };
        Some(ir::SourceDeclaration { source: self.source.clone(), span: self.function.span(),
            module: self.module.clone(), declaration: self.function.name().to_owned(), representation })
    }
    pub(crate) fn syntax_context(&self, instance: Option<&str>) -> (Option<Arc<ir::SourceOrigin>>, Arc<ir::SourceContext>) {
        (
            self.source_origin().map(Arc::new),
            Arc::new(ir::SourceContext{instance:instance.map(Arc::from),inlined_at:Box::default(),domain_path:Arc::from([])}),
        )
    }
}
/// 仅由已完成模块／阶段证明的无前置条件程序构造；执行器不接受条件模板。
pub struct Compilation {
    pub programs: Vec<ExecutableProgram>,
    pub templates: Vec<TemplateProgram>,
    pub open_generics: Vec<String>,
    pub applications: Vec<application::Application>,
}
type RecordDeclaration = (crate::syntax::Record, Source, String, Imports);

pub(crate) struct ModuleDeclaration {
    pub(crate) interface: Arc<crate::syntax::Module>,
    implementation: Option<Source>,
    validation_owner: Option<usize>,
}
impl ModuleDeclaration {
    pub(crate) fn source(&self) -> &Source {
        self.implementation.as_ref().unwrap_or(&self.interface.source)
    }
}
#[derive(Default)]
struct DeclarationInput {
    modules: Directory<ModuleDeclaration>,
    records: Directory<RecordDeclaration>,
    functions: Directory<Arc<Definition>>,
    type_sets: Directory<(crate::syntax::TypeSet, Source, String, Imports)>,
}
impl DeclarationInput {
    fn publish(self) -> Declarations {
        Declarations {
            modules: self.modules.publish(),
            records: self.records.publish(),
            functions: self.functions.publish(),
            type_sets: self.type_sets.publish(),
        }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ModuleView { owner: *const c_void, source: wire::SignatureNode }
impl ModuleView {
    fn new(module: &syntax::Module) -> Self {
        Self { owner: (module as *const syntax::Module).cast(), source: module.root.signature_node() }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct LoadInput {
    interface: ModuleView, implementation: ModuleView,
    has_implementation: u32, compiled: u32,
    functions: *const FunctionDeclarations,
}

#[repr(C)]
struct FunctionDeclarations {
    pairs: *mut c_void,
    interface_index: u64,
    implementation_index: u64,
    issue: u32,
}

// B owns the pair storage and freezes it before source consumers can borrow it.
unsafe impl Send for FunctionDeclarations {}
unsafe impl Sync for FunctionDeclarations {}

impl Drop for FunctionDeclarations {
    fn drop(&mut self) {
        unsafe { release_function_declarations(self.pairs) };
    }
}
#[repr(u32)]
#[derive(Clone, Copy)]
enum LoadFailure {
    ModuleName = 22, ImportName = 24, DuplicateRecord = 25, InterfaceBody = 26,
    MissingBody = 27, Signature = 28, ImplementationBody = 29, DuplicateValue = 30,
    ReservedRecord = 184, DuplicateSet = 233, MissingRequirement = 270,
}


#[repr(u32)]
enum ModuleRequestKind { Entry = 0, Import = 1, Export = 2 }

#[repr(C)]
struct ModuleFrame {
    owner: *mut c_void,
    input: std::mem::MaybeUninit<LoadInput>,
    imports: NameRows,
}

#[repr(C)]
struct ModuleResult {
    success: u32,
    name: Bytes,
}

#[repr(C)]
struct ModuleCatalogs {
    modules: *mut declarations::Catalog,
    records: *mut declarations::Catalog,
    functions: *mut declarations::Catalog,
    type_sets: *mut declarations::Catalog,
}

#[repr(C)]
struct ModuleLoadHost {
    context: *mut c_void,
    catalogs: ModuleCatalogs,
    compiled: unsafe extern "C" fn(*mut c_void, Bytes) -> *const module::Imported,
    open: unsafe extern "C" fn(*mut c_void, Bytes, ModuleRequestKind, *const module::Imported) -> ModuleFrame,
    close: unsafe extern "C" fn(*mut c_void),
    enter: unsafe extern "C" fn(*mut c_void, *const c_void),
    insert_type: unsafe extern "C" fn(*mut c_void, *const c_void, *const c_void, u64, Bytes, u32),
    insert_function: unsafe extern "C" fn(
        *mut c_void, *const c_void, *const c_void, u64, Bytes,
        wire::Optional<wire::FunctionRef>, u32, u32,
    ) -> u32,
    report: unsafe extern "C" fn(*mut c_void, *const c_void, LoadFailure, *const c_void, wire::Span, Bytes, Bytes),
}

unsafe extern "C" {
    #[link_name = "bootstrap.module_load::prepare_function_declarations"]
    fn prepare_function_declarations(interface: ModuleView, implementation: ModuleView,
        has_implementation: u32, compiled: u32) -> FunctionDeclarations;
    #[link_name = "bootstrap.module_load::release_function_declarations"]
    fn release_function_declarations(pairs: *mut c_void);
    #[link_name = "bootstrap.module_load::load"]
    fn load_module(host: ModuleLoadHost, request: ModuleRequestKind, name: Bytes) -> ModuleResult;
    #[link_name = "bootstrap.module_load::load_export_modules"]
    fn load_export_modules(storage: wire::StorageView, arguments: wire::Slice, host: ModuleLoadHost) -> u32;
    #[link_name = "bootstrap.module_load::load_captured_modules"]
    fn load_captured_modules(owners: *const c_void, count: u64,
        name: unsafe extern "C" fn(*const c_void, u64) -> Bytes, host: ModuleLoadHost) -> u32;
}

pub(crate) struct ModuleSource {
    pub(crate) interface: Arc<syntax::Module>,
    implementation: Option<Arc<syntax::Module>>,
    pub(crate) imports: Imports,
    functions: FunctionDeclarations,
}

impl ModuleSource {
    pub(crate) fn new(interface: Arc<syntax::Module>, implementation: Option<Arc<syntax::Module>>,
        compiled: bool) -> Self {
        let input = ModuleView::new(&interface);
        let body = implementation.as_deref().map_or(input, ModuleView::new);
        let functions = unsafe { prepare_function_declarations(
            input, body, u32::from(implementation.is_some()), u32::from(compiled),
        ) };
        let imports = Imports::syntax(&interface, implementation.as_deref(), true);
        Self { interface, implementation, imports, functions }
    }
}

struct OpenModule<'a> {
    source: Arc<ModuleSource>,
    compiled: Option<&'a module::Imported>,
}

struct ModuleLoad<'a> {
    entry: &'a Path,
    root: &'a Path,
    world: *mut DeclarationInput,
    lifetime: std::marker::PhantomData<&'a mut DeclarationInput>,
    imported: Option<&'a module::Imports>,
    inputs: Option<&'a build::Inputs>,
    error: Option<Diagnostic>,
}

impl<'a> ModuleLoad<'a> {
    fn new(entry: &'a Path, root: &'a Path, world: &'a mut DeclarationInput,
        imported: Option<&'a module::Imports>, inputs: Option<&'a build::Inputs>) -> Self {
        Self { entry, root, world, lifetime: std::marker::PhantomData, imported, inputs, error: None }
    }

    fn host(&mut self) -> ModuleLoadHost {
        let world = self.world;
        let catalogs = unsafe {
            ModuleCatalogs {
                modules: Directory::catalog_address(&raw mut (*world).modules),
                records: Directory::catalog_address(&raw mut (*world).records),
                functions: Directory::catalog_address(&raw mut (*world).functions),
                type_sets: Directory::catalog_address(&raw mut (*world).type_sets),
            }
        };
        ModuleLoadHost {
            context: std::ptr::from_mut(self).cast(),
            catalogs,
            compiled: compiled_module,
            open: open_module,
            close: close_module,
            enter: enter_module,
            insert_type: insert_loaded_type,
            insert_function: insert_loaded_function,
            report: report_module_load,
        }
    }

    fn source(&self, name: &str, request: ModuleRequestKind, compiled: Option<&'a module::Imported>)
        -> Result<OpenModule<'a>> {
        let source = if let Some(provider) = compiled {
            match self.inputs {
                Some(inputs) => inputs.interface(name, &provider.interface.header)?,
                None => {
                    let interface = Arc::new(parser::parse(Source {
                        path: PathBuf::from(format!("<{name}>.h")), text: provider.interface.header.clone(),
                    })?);
                    Arc::new(ModuleSource::new(interface, None, true))
                }
            }
        } else {
            let import_path;
            let path = match request {
                ModuleRequestKind::Entry => self.entry,
                ModuleRequestKind::Import | ModuleRequestKind::Export => {
                    import_path = match self.inputs {
                        Some(inputs) => inputs.import_path(self.root, name),
                        None => crate::source_path::module(self.root, name, u16::from(b'b')),
                    };
                    import_path.as_path()
                }
            };
            if let Some(inputs) = self.inputs {
                inputs.source(path)?
            } else {
                let header = crate::source_path::with_extension(path, u16::from(b'h'));
                let body = crate::source_path::with_extension(path, u16::from(b'b'));
                Arc::new(ModuleSource::new(
                    Arc::new(parser::parse(read(&header)?)?), read_implementation(&body)?, false,
                ))
            }
        };
        Ok(OpenModule { source, compiled })
    }

    fn checked(&mut self, success: u32) -> Result<()> {
        if success == 0 { return Err(self.error.take().unwrap()); }
        Ok(())
    }
}

unsafe extern "C" fn compiled_module(raw: *mut c_void, name: Bytes) -> *const module::Imported {
    let state = unsafe { &*raw.cast::<ModuleLoad<'_>>() };
    state.imported.and_then(|imports| imports.modules.get(unsafe { name.text() }))
        .map_or(std::ptr::null(), std::ptr::from_ref)
}

unsafe extern "C" fn open_module(raw: *mut c_void, name: Bytes, mode: ModuleRequestKind,
    compiled: *const module::Imported) -> ModuleFrame {
    let state = unsafe { &mut *raw.cast::<ModuleLoad<'_>>() };
    let name = match mode { ModuleRequestKind::Entry => "", _ => unsafe { name.text() } };
    match state.source(name, mode, unsafe { compiled.as_ref() }) {
        Ok(module) => {
            let module = Box::new(module);
            let source = &module.source;
            let interface = ModuleView::new(&source.interface);
            let input = LoadInput {
                interface,
                implementation: source.implementation.as_deref().map_or(interface, ModuleView::new),
                has_implementation: u32::from(source.implementation.is_some()),
                compiled: u32::from(module.compiled.is_some()),
                functions: &source.functions,
            };
            let imports = source.imports.view();
            ModuleFrame { owner: Box::into_raw(module).cast(), input: std::mem::MaybeUninit::new(input), imports }
        }
        Err(error) => {
            state.error = Some(error);
            ModuleFrame { owner: std::ptr::null_mut(), input: std::mem::MaybeUninit::zeroed(), imports: NameRows::EMPTY }
        }
    }
}

unsafe extern "C" fn close_module(raw: *mut c_void) {
    drop(unsafe { Box::from_raw(raw.cast::<OpenModule<'_>>()) });
}

unsafe extern "C" fn enter_module(raw: *mut c_void, owner: *const c_void) {
    let state = unsafe { &mut *raw.cast::<ModuleLoad<'_>>() };
    let data = unsafe { &*owner.cast::<OpenModule<'_>>() };
    unsafe { &mut (*state.world).modules }.insert(data.source.interface.name(), ModuleDeclaration {
        interface: data.source.interface.clone(),
        implementation: data.source.implementation.as_ref().map(|module| module.source.clone()),
        validation_owner: data.compiled.and_then(|module| module.definitions.source_unit),
    });
}

unsafe extern "C" fn insert_loaded_type(raw: *mut c_void, owner: *const c_void,
    source: *const c_void, offset: u64, name: Bytes, namespace: u32) {
    let state = unsafe { &mut *raw.cast::<ModuleLoad<'_>>() };
    let data = unsafe { &*owner.cast::<OpenModule<'_>>() };
    let module = unsafe { &*source.cast::<syntax::Module>() };
    let prefix = data.source.interface.name();
    let key = format!("{prefix}::{}", unsafe { name.text() });
    if namespace == 0 {
        unsafe { &mut (*state.world).records }.insert(&key, (module.root.child::<wire::RecordNode>(offset),
            module.source.clone(), prefix.to_owned(), data.source.imports.clone()));
    } else {
        unsafe { &mut (*state.world).type_sets }.insert(&key, (module.root.child::<wire::TypeSetNode>(offset),
            module.source.clone(), prefix.to_owned(), data.source.imports.clone()));
    }
}

unsafe extern "C" fn insert_loaded_function(raw: *mut c_void, owner: *const c_void,
    source: *const c_void, offset: u64, name: Bytes,
    interface: wire::Optional<wire::FunctionRef>, public: u32, link_body: u32) -> u32 {
    let state = unsafe { &mut *raw.cast::<ModuleLoad<'_>>() };
    let data = unsafe { &*owner.cast::<OpenModule<'_>>() };
    let module = unsafe { &*source.cast::<syntax::Module>() };
    let prefix = data.source.interface.name();
    let key = format!("{prefix}::{}", unsafe { name.text() });
    let execution = match data.compiled {
        Some(compiled) => {
            let Some(requirement) = compiled.interface.requirements.get(&key) else { return 0; };
            *requirement
        }
        None => Requirement::Invocation,
    };
    unsafe { &mut (*state.world).functions }.insert(&key, Arc::new(Definition {
        constant: OnceLock::new(),
        function: module.root.child::<wire::FunctionNode>(offset),
        interface_declaration: (interface.present != 0).then(|| data.source.interface.root.child::<wire::FunctionNode>(interface.value.offset)),
        syntax_origin: if data.compiled.is_some() { DefinitionSyntax::CompiledInterface } else { DefinitionSyntax::Source },
        execution,
        source: module.source.clone(), module: prefix.to_owned(), imports: data.source.imports.clone(),
        public: public != 0,
        compiled: if link_body != 0 { data.compiled.map(|module| module.definitions.clone()) } else { None },
    }));
    1
}

unsafe extern "C" fn report_module_load(raw: *mut c_void, frame: *const c_void, failure: LoadFailure,
    source: *const c_void, span: wire::Span, subject: Bytes, actual: Bytes) {
    let state = unsafe { &mut *raw.cast::<ModuleLoad<'_>>() };
    let data = unsafe { &*frame.cast::<OpenModule<'_>>() };
    let module = unsafe { &*source.cast::<syntax::Module>() };
    let subject = || unsafe { subject.text() };
    let qualified = || format!("{}::{}", data.source.interface.name(), subject());
    let (code, message) = match failure {
        LoadFailure::ModuleName => ("B022", ".h 与 .b 的模块名不一致".to_owned()),
        LoadFailure::ImportName => ("B024", format!("导入 {}，文件却声明 {}", subject(), unsafe { actual.text() })),
        LoadFailure::DuplicateRecord => ("B025", format!("重复类型 {}", qualified())),
        LoadFailure::InterfaceBody => ("B026", ".h 只声明接口，函数体放在 .b".to_owned()),
        LoadFailure::MissingBody => ("B027", format!("接口 {} 缺少 .b 实现", subject())),
        LoadFailure::Signature => ("B028", format!("{} 的函数效果、类型参数、访问权限、类型、参数名、执行目标或前缀域约束与 .h 不一致", subject())),
        LoadFailure::ImplementationBody => ("B029", ".b 中的函数必须有实现".to_owned()),
        LoadFailure::DuplicateValue => ("B030", format!("值名称重复 {}", qualified())),
        LoadFailure::ReservedRecord => ("B184", "记录名称不能覆盖内置类型".to_owned()),
        LoadFailure::DuplicateSet => ("B233", format!("类型集合名称重复或覆盖已有类型 {}", qualified())),
        LoadFailure::MissingRequirement => ("B270", format!("已编译模块没有接口 {} 的参与要求", subject())),
    };
    state.error = Some(Diagnostic { source: module.source.clone(),
        span: Span { start: span.start as usize, end: span.end as usize }, code, message });
}

fn load_source_module(path: &Path, root: &Path, world: &mut DeclarationInput,
    imported: Option<&module::Imports>, inputs: Option<&build::Inputs>) -> Result<String> {
    let mut state = ModuleLoad::new(path, root, world, imported, inputs);
    let result = unsafe { load_module(state.host(), ModuleRequestKind::Entry, Bytes::absent()) };
    state.checked(result.success)?;
    Ok(unsafe { result.name.text() }.to_owned())
}

fn prepare_exports(
    requests: &[String], root: &Path, world: &mut DeclarationInput,
    imported: &module::Imports, inputs: Option<&build::Inputs>,
) -> Result<Vec<ExportRequest>> {
    let mut state = ModuleLoad::new(root, root, world, Some(imported), inputs);
    requests.iter().map(|text| {
        let request = ExportRequest::parse(text)?;
        if let Some(arguments) = request.arguments.as_ref() {
            let result = unsafe { load_export_modules(arguments.source_view().storage(), arguments.source_slice(), state.host()) };
            state.checked(result)?;
        }
        Ok(request)
    }).collect()
}

fn load_captured_exports(
    requests: &[Result<CapturedExport>], root: &Path, world: &mut DeclarationInput,
    imported: &module::Imports, inputs: Option<&build::Inputs>,
) -> Result<()> {
    let mut state = ModuleLoad::new(root, root, world, Some(imported), inputs);
    for request in requests {
        let request = request.as_ref().map_err(Clone::clone)?;
        let result = unsafe { load_captured_modules(request.owners.as_ptr().cast(), request.owners.len() as u64,
            declarations::import_name, state.host()) };
        state.checked(result)?;
    }
    Ok(())
}

#[repr(C)]
struct WorldSignature {
    source: wire::SignatureNode,
    paired: u32,
    valid: u32,
    owns_checks: u32,
}

#[allow(dead_code)] // The check kind is selected by B.
#[repr(u32)]
#[derive(Clone, Copy)]
enum WorldCheck { Interface, TypeSet, Record, External }

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct WorldJob {
    index: u64,
    check: WorldCheck,
}

#[repr(C)]
struct WorldPreparation {
    context: *mut c_void,
    functions: *const declarations::Catalog,
    type_sets: *const declarations::Catalog,
    records: *const declarations::Catalog,
    signature: unsafe extern "C" fn(*mut c_void, declarations::Entry) -> WorldSignature,
    owns_type: unsafe extern "C" fn(*const c_void, declarations::Entry, WorldCheck) -> u32,
    track: unsafe extern "C" fn(*mut c_void, u32),
    constant: unsafe extern "C" fn(*mut c_void, declarations::Entry) -> u32,
    ready: unsafe extern "C" fn(*mut c_void, *const WorldJob, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.module_load::prepare_world"]
    fn prepare_world_b(host: WorldPreparation) -> u64;
}

struct WorldChecks<'w> {
    world: &'w mut World,
    path: &'w Path,
    track_constants: bool,
    jobs: Option<&'w mut Vec<WorldJob>>,
    error: Option<Diagnostic>,
}

unsafe extern "C" fn check_signature(raw: *mut c_void, item: declarations::Entry) -> WorldSignature {
    let checks = unsafe { &mut *raw.cast::<WorldChecks<'_>>() };
    let definition = unsafe { &*item.value.cast::<Arc<Definition>>() };
    let owns_checks = checks.world.modules[&definition.module].validation_owner.is_none();
    checks.error = if owns_checks { generics::validate_declaration(definition).err() } else { None };
    WorldSignature {
        source: definition.function.signature_node(),
        paired: u32::from(definition.interface_declaration.is_some()),
        valid: u32::from(checks.error.is_none()),
        owns_checks: u32::from(owns_checks),
    }
}

unsafe extern "C" fn owns_type_checks(raw: *const c_void, item: declarations::Entry, kind: WorldCheck) -> u32 {
    let checks = unsafe { &*raw.cast::<WorldChecks<'_>>() };
    let module = match kind {
        WorldCheck::TypeSet => &unsafe { &*item.value.cast::<(crate::syntax::TypeSet, Source, String, Imports)>() }.2,
        WorldCheck::Record => &unsafe { &*item.value.cast::<RecordDeclaration>() }.2,
        _ => unreachable!(),
    };
    u32::from(checks.world.modules[module].validation_owner.is_none())
}

unsafe extern "C" fn track_constants(raw: *mut c_void, active: u32) {
    let checks = unsafe { &mut *raw.cast::<WorldChecks<'_>>() };
    if active == 0 {
        checks.world.build_declarations = None;
    } else if checks.track_constants {
        checks.world.build_declarations = Some(RefCell::default());
    }
}

unsafe extern "C" fn prepare_world_constant(raw: *mut c_void, item: declarations::Entry) -> u32 {
    let checks = unsafe { &mut *raw.cast::<WorldChecks<'_>>() };
    let key = unsafe { item.name.text() };
    checks.error = unsafe { checks.world.run(checks.world.prepare_constant(key)) }.err();
    u32::from(checks.error.is_none())
}

fn check_world_job(world: &World, bindings: &Arc<generics::Bindings>, job: WorldJob) -> Result<()> {
    // The B cursor supplies indices into these same sealed declaration catalogs.
    match job.check {
        WorldCheck::Interface => {
            let (_, definition) = unsafe { world.functions.ordered(job.index) };
            unsafe { world.run(world.check_interface_types(definition, bindings)) }
        }
        WorldCheck::TypeSet => {
            let (name, _) = unsafe { world.type_sets.ordered(job.index) };
            unsafe { world.run(world.validate_type_set(name)) }
        }
        WorldCheck::Record => {
            let (name, record) = unsafe { world.records.ordered(job.index) };
            unsafe { world.run(validate_record(world, name, record)) }
        }
        WorldCheck::External => {
            let (name, definition) = unsafe { world.functions.ordered(job.index) };
            let instance = unsafe { world.run(generics::instantiate(world, name, definition, Vec::new(), &[])) }?;
            unsafe { world.run(check::external::check_declaration(world, &instance)) }
        }
    }
}

unsafe extern "C" fn run_world_ready(raw: *mut c_void, jobs: *const WorldJob, count: usize) {
    let checks = unsafe { &mut *raw.cast::<WorldChecks<'_>>() };
    let jobs = unsafe { std::slice::from_raw_parts(jobs, count) };
    let declarations = &checks.world.declarations;
    checks.error = parallel::try_map(
        &checks.world.worker, jobs.iter().copied(),
        |worker| (World::new(Arc::clone(declarations), worker.clone()), Arc::new(generics::Bindings::default())),
        |(world, bindings), job| check_world_job(world, bindings, job),
    ).err().map(|error| match error {
        parallel::Error::Work(diagnostic) => diagnostic,
        parallel::Error::Resource(error) => compiler::diagnostic(checks.path, error),
    });
}

unsafe extern "C" fn collect_world_ready(raw: *mut c_void, jobs: *const WorldJob, count: usize) {
    let checks = unsafe { &mut *raw.cast::<WorldChecks<'_>>() };
    checks.jobs.as_mut().unwrap().extend_from_slice(unsafe { std::slice::from_raw_parts(jobs, count) });
}

pub(crate) fn check_prepared_declaration(
    declarations: &Arc<Declarations>, worker: &compiler::Worker, job: WorldJob,
) -> Result<()> {
    let world = World::new(Arc::clone(declarations), worker.clone());
    check_world_job(&world, &Arc::new(generics::Bindings::default()), job)
}

fn prepare_world(
    world: &mut World, path: &Path, track_dependencies: bool, jobs: Option<&mut Vec<WorldJob>>,
) -> Result<()> {
    let declarations = Arc::clone(&world.declarations);
    let ready = if jobs.is_some() { collect_world_ready } else { run_world_ready };
    let mut checks = WorldChecks { world, path, track_constants: track_dependencies, jobs, error: None };
    let failed_allocation = unsafe {
        prepare_world_b(WorldPreparation {
            context: std::ptr::from_mut(&mut checks).cast(),
            functions: declarations.functions.catalog(),
            type_sets: declarations.type_sets.catalog(),
            records: declarations.records.catalog(),
            signature: check_signature,
            owns_type: owns_type_checks,
            track: track_constants,
            constant: prepare_world_constant,
            ready,
        })
    };
    if failed_allocation != 0 {
        std::alloc::handle_alloc_error(
            std::alloc::Layout::from_size_align(failed_allocation as usize, std::mem::align_of::<declarations::Entry>()).unwrap(),
        );
    }
    checks.error.map_or(Ok(()), Err)
}

pub(crate) struct Declarations {
    pub(crate) modules: OrderedDirectory<ModuleDeclaration>,
    pub(crate) records: OrderedDirectory<RecordDeclaration>,
    pub(crate) functions: OrderedDirectory<Arc<Definition>>,
    pub(crate) type_sets: OrderedDirectory<(crate::syntax::TypeSet, Source, String, Imports)>,
}
#[repr(C)]
struct EvaluationLink {
    parent: *mut c_void,
    output: *mut c_void,
}

#[repr(C)]
struct EvaluationFrame {
    link: MaybeUninit<EvaluationLink>,
    poll: unsafe fn(*mut EvaluationFrame, *mut c_void, &mut Context<'_>) -> u32,
    release: unsafe fn(*mut EvaluationFrame),
}

#[repr(C)]
struct Evaluation<F> {
    frame: EvaluationFrame,
    future: F,
}

fn evaluation_frame<F: Future>(future: F) -> *mut c_void {
    Box::into_raw(Box::new(Evaluation {
        frame: EvaluationFrame { link: MaybeUninit::uninit(), poll: poll_typed::<F>, release: release_typed::<F> },
        future,
    })).cast()
}

unsafe fn poll_typed<F: Future>(frame: *mut EvaluationFrame, output: *mut c_void, context: &mut Context<'_>) -> u32 {
    let invocation = unsafe { &mut *frame.cast::<Evaluation<F>>() };
    match unsafe { Pin::new_unchecked(&mut invocation.future) }.poll(context) {
        Poll::Ready(value) => {
            unsafe { output.cast::<Option<F::Output>>().write(Some(value)); }
            1
        }
        Poll::Pending => 0,
    }
}

unsafe fn release_typed<F>(frame: *mut EvaluationFrame) {
    drop(unsafe { Box::from_raw(frame.cast::<Evaluation<F>>()) });
}

unsafe extern "C-unwind" fn poll_evaluation(frame: *mut c_void, output: *mut c_void, context: *mut c_void) -> u32 {
    let frame = frame.cast::<EvaluationFrame>();
    unsafe { ((*frame).poll)(frame, output, &mut *context.cast::<Context<'_>>()) }
}

unsafe extern "C-unwind" fn release_evaluation(frame: *mut c_void) {
    let frame = frame.cast::<EvaluationFrame>();
    unsafe { ((*frame).release)(frame); }
}

unsafe extern "C" {
    #[link_name = "bootstrap.world_evaluation::enter_pending"]
    fn enter_pending(top: *mut *mut c_void, child: &mut *mut c_void, output: *mut c_void);
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.world_evaluation::run"]
    fn run_evaluation(top: *mut *mut c_void, root: *mut c_void, output: *mut c_void, context: *mut c_void,
        poll: unsafe extern "C-unwind" fn(*mut c_void, *mut c_void, *mut c_void) -> u32,
        release: unsafe extern "C-unwind" fn(*mut c_void));
    #[link_name = "bootstrap.world_evaluation::discard_pending"]
    fn discard_pending(child: *mut c_void, release: unsafe extern "C-unwind" fn(*mut c_void));
    #[link_name = "bootstrap.world_evaluation::drain"]
    fn drain_evaluation(top: *mut *mut c_void, release: unsafe extern "C-unwind" fn(*mut c_void));
}

#[derive(Default)]
pub(crate) struct EvaluationCalls {
    top: UnsafeCell<*mut c_void>,
}

pub(crate) struct Call<'a, T> {
    calls: &'a EvaluationCalls,
    child: *mut c_void,
    output: Option<T>,
    _borrow: PhantomData<&'a mut T>,
    _pinned: PhantomPinned,
}

impl<T> Future for Call<'_, T> {
    type Output = T;

    fn poll(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<T> {
        let this = unsafe { self.get_unchecked_mut() };
        if let Some(result) = this.output.take() { return Poll::Ready(result); }
        unsafe { enter_pending(this.calls.top.get(), &mut this.child, ptr::from_mut(&mut this.output).cast()); }
        Poll::Pending
    }
}

impl<T> Drop for Call<'_, T> {
    fn drop(&mut self) {
        unsafe { discard_pending(self.child, release_evaluation); }
    }
}

impl EvaluationCalls {
    /// Await the child in the current invocation on this evaluation stack.
    pub(crate) unsafe fn call<'a, F: Future + 'a>(&'a self, future: F) -> Call<'a, F::Output> {
        Call { calls: self, child: evaluation_frame(future), output: None, _borrow: PhantomData, _pinned: PhantomPinned }
    }

    /// Run an original invocation whose children are awaited on this stack.
    pub(crate) unsafe fn run<F: Future>(&self, future: F) -> F::Output {
        let mut output = None;
        let mut context = Context::from_waker(Waker::noop());
        let cleanup = EvaluationScope(self);
        unsafe {
            run_evaluation(self.top.get(), evaluation_frame(future), ptr::from_mut(&mut output).cast(),
                ptr::from_mut(&mut context).cast(), poll_evaluation, release_evaluation);
        }
        mem::forget(cleanup);
        output.unwrap()
    }
}

struct EvaluationScope<'a>(&'a EvaluationCalls);

impl Drop for EvaluationScope<'_> {
    fn drop(&mut self) {
        unsafe { drain_evaluation(self.0.top.get(), release_evaluation); }
    }
}

pub(crate) struct World {
    calls: EvaluationCalls,
    pub(crate) declarations: Arc<Declarations>,
    pub(crate) worker: compiler::Worker,
    pub(crate) evaluating_constants: crate::check::ActiveDependencies,
    pub(crate) build_declarations: Option<RefCell<build::InputDeclarations>>,
}
impl std::ops::Deref for World {
    type Target = Declarations;
    fn deref(&self) -> &Declarations { &self.declarations }
}
impl World {
    pub(crate) fn new(declarations: Arc<Declarations>, worker: compiler::Worker) -> Self {
        Self { declarations, worker, calls: EvaluationCalls::default(), evaluating_constants: crate::check::ActiveDependencies::default(), build_declarations: None }
    }
    /// The child is awaited by this World's current original invocation.
    /// The caller preserves that invocation protocol through completion.
    pub(crate) unsafe fn call<'f, F: std::future::Future + 'f>(&'f self, future: F) -> Call<'f, F::Output> {
        unsafe { self.calls.call(future) }
    }
    /// Only original World functions using the same awaited call protocol run
    /// here. Internal calls do not recursively enter another run.
    pub(crate) unsafe fn run<F: std::future::Future>(&self, future: F) -> F::Output {
        unsafe { self.calls.run(future) }
    }
    pub(crate) fn resolve(&self, name: &str, module: &str, imports: &crate::names::Imports, functions: bool) -> NameResolution {
        self.observe_name(name, module, imports, functions);
        self.declarations.resolve(name, module, imports, functions)
    }

    fn observe_name(&self, name: &str, module: &str, imports: &crate::names::Imports, functions: bool) {
        if let Some(inputs) = &self.build_declarations {
            let query = if functions {
                build::Declaration::ValueName { name: name.into(), module: module.into(), imports: imports.iter().map(str::to_owned).collect() }
            } else {
                build::Declaration::RecordName { name: name.into(), module: module.into(), imports: imports.iter().map(str::to_owned).collect() }
            };
            inputs.borrow_mut().insert(query);
        }
    }

    fn observe_record(&self, key: &str) {
        if let Some(inputs) = &self.build_declarations {
            inputs.borrow_mut().insert(build::Declaration::Record(key.into()));
        }
    }

    pub(crate) fn record(&self, key: &str) -> &RecordDeclaration {
        self.observe_record(key);
        &self.records[key]
    }

    fn resolved_function(&self, name: &TypeName, module: &str, imports: &Imports)
        -> Option<(&str, &Arc<Definition>)>
    {
        if name.canonical && let Some(found) = self.functions.get_key_value(&name.name) {
            return Some(found);
        }
        self.observe_name(&name.name, module, imports, true);
        self.functions.resolve_entry(&name.name, module, imports)
    }

    fn resolved_record(&self, name: &str, module: &str, imports: &crate::names::Imports, canonical: bool)
        -> Option<(&str, &RecordDeclaration)>
    {
        let (key, declaration) = if canonical {
            self.records.get_key_value(name)
        } else {
            self.observe_name(name, module, imports, false);
            self.records.resolve_entry(name, module, imports)
        }?;
        self.observe_record(key);
        Some((key, declaration))
    }
}
fn source_error(path: &Path, error: impl std::fmt::Display) -> Diagnostic {
    Diagnostic {
        source: Source { path: path.into(), text: "".into() },
        span: Span::default(),
        code: "B020",
        message: format!("无法读取模块：{error}"),
    }
}

fn decode_source(path: &Path, bytes: FileBytes) -> Result<Source> {
    let text = std::str::from_utf8(&bytes).map_err(|_| source_error(path, "stream did not contain valid UTF-8"))?;
    Ok(Source { path: path.into(), text: text.into() })
}

pub(crate) fn read(path: &Path) -> Result<Source> {
    let bytes = FileBytes::read_path(path).map_err(|error| source_error(path, error))?;
    decode_source(path, bytes)
}

pub(crate) fn read_implementation(path: &Path) -> Result<Option<Arc<syntax::Module>>> {
    let Some(bytes) = FileBytes::read_optional_path(path).map_err(|error| source_error(path, error))? else {
        return Ok(None);
    };
    parser::parse(decode_source(path, bytes)?).map(|module| Some(Arc::new(module)))
}

pub fn compile(path: &Path, module_root: &Path) -> Result<Compilation> {
    compile_module(path, module_root, true, None, &[])
}
/// 选择公开 program 的具体静态入口，例如 shade<13> 或 run<float3,17>。
pub fn compile_entry(path: &Path, module_root: &Path, entry: &str) -> Result<Compilation> {
    compile_module(
        path,
        module_root,
        true,
        Some((EntryKind::Domain, entry)),
        &[],
    )
}
/// 使用实际已编译模块的公开接口和合同编译；代码绑定仍由对应链接／装入消费者完成。
pub fn compile_with_modules(
    path: &Path, module_root: &Path, dependencies: &[object::Object],
) -> Result<Compilation> {
    compile_module(path, module_root, true, None, dependencies)
}
/// 指定域入口消费已编译模块接口，不读取提供者的实现源码。
pub fn compile_entry_with_modules(
    path: &Path, module_root: &Path, entry: &str, dependencies: &[object::Object],
) -> Result<Compilation> {
    compile_module(path, module_root, true, Some((EntryKind::Domain, entry)), dependencies)
}
/// 编译独立 CPU 应用的普通值入口；启动与平台链接由 application 模块拥有。
pub fn compile_application(
    path: &Path,
    module_root: &Path,
    entry: &str,
) -> Result<application::Application> {
    Ok(compile_module(
        path,
        module_root,
        false,
        Some((EntryKind::Application, entry)),
        &[],
    )?
    .applications
    .remove(0))
}
/// 使用真实已编译模块接口编译应用，不读取这些模块的实现源码。
pub fn compile_application_with_modules(
    path: &Path,
    module_root: &Path,
    entry: &str,
    dependencies: &[object::Object],
) -> Result<application::Application> {
    let compiler = Compiler::available().map_err(|error| compiler::diagnostic(path, error))?;
    compiler.compile_application_with_modules(path, module_root, entry, dependencies)
}
/// 库接口与完整导入闭包同样检查；无需为函数库伪造可执行 program。
pub fn check(path: &Path, module_root: &Path) -> Result<Compilation> {
    compile_module(path, module_root, false, None, &[])
}
#[derive(Clone, Copy)]
pub(crate) enum EntryKind {
    Domain,
    Application,
}
pub(crate) fn compile_module(
    path: &Path,
    module_root: &Path,
    require_program: bool,
    requested: Option<(EntryKind, &str)>,
    dependencies: &[object::Object],
) -> Result<Compilation> {
    let compiler = Compiler::available().map_err(|error| compiler::diagnostic(path, error))?;
    compile_module_on(&compiler, path, module_root, require_program, requested, dependencies)
}
pub(crate) fn compile_module_on(
    compiler: &Compiler, path: &Path, module_root: &Path, require_program: bool,
    requested: Option<(EntryKind, &str)>, dependencies: &[object::Object],
) -> Result<Compilation> {
    compile_module_importing(compiler, path, module_root, require_program, requested,
        || module::Imports::new(dependencies))
}

fn compile_module_importing(
    compiler: &Compiler, path: &Path, module_root: &Path, require_program: bool,
    requested: Option<(EntryKind, &str)>,
    load: impl FnOnce() -> crate::codec::Result<module::Imports> + Send,
) -> Result<Compilation> {
    compiler.ast(path, |worker| {
        let imports = load().map_err(|error| Diagnostic {
            source: Source { path: path.into(), text: "".into() },
            span: Span::default(), code: "B270", message: error.to_string(),
        })?;
        let imported = (!imports.modules.is_empty()).then_some(&imports);
        let (world, entry, _) = read_world(path, module_root, imported, &[], worker, None, None)?;
        compile_world(&world, entry, require_program, requested, None)
    })
}
impl Compiler {
    /// Resolves a concrete value type using the original module/type checker, without codegen.
    pub fn type_layout(&self, path: &Path, root: &Path, request: &str) -> Result<ir::Ty> {
        self.ast(path, |worker| {
            let source = Source { path: "<layout>".into(), text: request.into() };
            let span = Span { start: 0, end: request.len() };
            let name = parser::type_query(source.clone())?;
            let (world, module, _) = read_world(path, root, None, &[], worker, None, None)?;
            let imports = &Imports::syntax(&world.modules[&module].interface, None, false);
            let bindings=Arc::new(generics::Bindings::default());
            let name=unsafe { world.run(bindings.type_name(&world,&name,(&source,&module,imports),span)) }?;
            unsafe { world.run(world.declared_value(&name, (&source, &module, imports), span)) }
        })
    }
    /// Returns the root name, selected byte offset and layout JSON while the source World is alive.
    pub fn type_layout_json(&self, path: &Path, root: &Path, request: &str, field: Option<&str>) -> Result<(String, u32, String)> {
        self.ast(path, |worker| {
            let source = Source { path: "<layout>".into(), text: request.into() };
            let span = Span { start: 0, end: request.len() };
            let name = parser::type_query(source.clone())?;
            let (world, module, _) = read_world(path, root, None, &[], worker, None, None)?;
            let imports = &Imports::syntax(&world.modules[&module].interface, None, false);
            let bindings=Arc::new(generics::Bindings::default());
            let name=unsafe { world.run(bindings.type_name(&world,&name,(&source,&module,imports),span)) }?;
            let value = unsafe { world.run(world.declared_value(&name, (&source, &module, imports), span)) }?;
            let (offset, selected) = if let Some(field) = field {
                value.field(field).ok_or_else(|| Diagnostic { source: source.clone(), span, code: "B141",
                    message: format!("类型 {} 没有可定位的静态字段路径 {field}", value.name) })?
            } else { (0, &value) };
            let json = unsafe {
                world.run(world.type_layout_text(selected, &source, span, &module, imports))
            }?;
            Ok((value.name, offset, json))
        })
    }
    pub fn compile(&self, path: &Path, root: &Path) -> Result<Compilation> {
        compile_module_on(self, path, root, true, None, &[])
    }
    pub fn check(&self, path: &Path, root: &Path) -> Result<Compilation> {
        compile_module_on(self, path, root, false, None, &[])
    }
    pub fn compile_entry(&self, path: &Path, root: &Path, entry: &str) -> Result<Compilation> {
        compile_module_on(self, path, root, true, Some((EntryKind::Domain, entry)), &[])
    }
    pub fn compile_with_modules(
        &self, path: &Path, root: &Path, dependencies: &[object::Object],
    ) -> Result<Compilation> {
        compile_module_on(self, path, root, true, None, dependencies)
    }
    pub fn compile_entry_with_modules(
        &self, path: &Path, root: &Path, entry: &str, dependencies: &[object::Object],
    ) -> Result<Compilation> {
        compile_module_on(self, path, root, true, Some((EntryKind::Domain, entry)), dependencies)
    }
    #[doc(hidden)]
    pub fn compile_entry_with_interfaces(
        &self, path: &Path, root: &Path, entry: &str, interfaces: Vec<module::CompiledInterface>,
    ) -> Result<Compilation> {
        compile_module_importing(self, path, root, true, Some((EntryKind::Domain, entry)),
            || module::Imports::interfaces(interfaces))
    }
    pub fn compile_application(&self, path: &Path, root: &Path, entry: &str) -> Result<application::Application> {
        Ok(compile_module_on(self, path, root, false, Some((EntryKind::Application, entry)), &[])?.applications.remove(0))
    }
    pub fn compile_application_with_modules(
        &self, path: &Path, root: &Path, entry: &str, dependencies: &[object::Object],
    ) -> Result<application::Application> {
        Ok(compile_module_on(self, path, root, false,
            Some((EntryKind::Application, entry)), dependencies)?.applications.remove(0))
    }
    /// Compiles an application against the declared interfaces of compiled providers.
    pub fn compile_application_with_interfaces(
        &self, path: &Path, root: &Path, entry: &str, interfaces: Vec<module::CompiledInterface>,
    ) -> Result<application::Application> {
        Ok(compile_module_importing(self, path, root, false, Some((EntryKind::Application, entry)),
            || module::Imports::interfaces(interfaces))?.applications.remove(0))
    }
}
#[repr(u32)]
#[derive(Clone, Copy)]
enum SourceMode {
    Automatic,
    SelectedProgram,
    Application,
}

#[allow(dead_code)]
#[repr(u32)]
#[derive(Clone, Copy)]
enum SourceRoute {
    Function,
    CheckDomain,
    ValidateProgram,
    Program,
    Application,
}

type SourceArguments = Option<crate::syntax::List<crate::syntax::wire::ArgumentNode>>;
type SelectedSource = (String, SourceArguments, Source);

enum Job<'a> {
    Instance(generics::Instance, SourceRoute, bool),
    Selected(&'a str, &'a SourceArguments, SourceRoute, &'a Source),
    Failed(Diagnostic),
}

enum Output {
    Checked,
    Program(ir::Program),
    Application(application::Application),
}

#[repr(C)]
struct SourceCandidate {
    key: Bytes,
    definition: *const Arc<Definition>,
    source: crate::syntax::wire::SignatureNode,
    compiled: u32,
    local: u32,
    exported: u32,
    domain: u32,
    selected: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum SourceExpansion { Closed, Open, Failed }

struct SourcePlanner<'a> {
    world: &'a World,
    entry: &'a str,
    selected: Option<&'a SelectedSource>,
    definitions: declarations::Iter<'a, Arc<Definition>>,
    jobs: Vec<Job<'a>>,
    open_generics: Vec<String>,
}

#[repr(C)]
struct SourcePlanningHost<'a> {
    context: *mut SourcePlanner<'a>,
    next: unsafe extern "C" fn(*mut SourcePlanner<'a>) -> SourceCandidate,
    is_open: unsafe extern "C" fn(*mut SourcePlanner<'a>, *const Arc<Definition>) -> u32,
    schedule: unsafe extern "C" fn(
        *mut SourcePlanner<'a>, Bytes, *const Arc<Definition>, SourceRoute, u32,
    ) -> SourceExpansion,
    record_open: unsafe extern "C" fn(*mut SourcePlanner<'a>, Bytes),
    selected: unsafe extern "C" fn(*mut SourcePlanner<'a>, SourceRoute),
}

unsafe extern "C" fn next_source_candidate(context: *mut SourcePlanner<'_>) -> SourceCandidate {
    let planner = unsafe { &mut *context };
    let Some((key, definition)) = planner.definitions.next() else {
        return SourceCandidate {
            key: Bytes::absent(), definition: std::ptr::null(),
            source: crate::syntax::wire::SignatureNode {
                storage: crate::syntax::wire::StorageView {
                    nodes: std::ptr::null_mut(), node_bytes: 0, text: std::ptr::null_mut(), text_bytes: 0,
                    source: std::ptr::null_mut(), source_bytes: 0,
                },
                offset: 0,
            },
            compiled: 0, local: 0, exported: 0, domain: 0, selected: 0,
        };
    };
    SourceCandidate {
        key: Bytes::new(key), definition, source: definition.function.signature_node(),
        compiled: u32::from(definition.compiled.is_some()),
        local: u32::from(definition.module == planner.entry),
        exported: u32::from(definition.public),
        domain: u32::from(definition.execution == Requirement::Domain),
        selected: u32::from(planner.selected.is_some_and(|(selected, ..)| selected == key)),
    }
}

unsafe extern "C" fn source_is_open(_: *mut SourcePlanner<'_>, definition: *const Arc<Definition>) -> u32 {
    let function = &unsafe { &*definition }.function;
    u32::from(generics::is_open(&function.types(), &function.values()))
}

unsafe extern "C" fn schedule_source_instances(
    context: *mut SourcePlanner<'_>, key: Bytes, definition: *const Arc<Definition>,
    route: SourceRoute, cpu_signature: u32,
) -> SourceExpansion {
    let planner = unsafe { &mut *context };
    let start = planner.jobs.len();
    // B enumerates at the synchronous SDK entry. Each expansion owns its World invocation.
    let expanded = unsafe {
        planner.world.run(generics::for_each_instance(planner.world, key.text(), &*definition, |instance| {
            planner.jobs.push(Job::Instance(instance, route, cpu_signature != 0));
        }))
    };
    match expanded {
        Ok(false) => SourceExpansion::Closed,
        Ok(true) => SourceExpansion::Open,
        Err(error) => {
            planner.jobs.truncate(start);
            planner.jobs.push(Job::Failed(error));
            SourceExpansion::Failed
        }
    }
}

unsafe extern "C" fn record_open_source(context: *mut SourcePlanner<'_>, key: Bytes) {
    unsafe { &mut *context }.open_generics.push(unsafe { key.text() }.to_owned());
}

unsafe extern "C" fn schedule_selected_source<'a>(context: *mut SourcePlanner<'a>, route: SourceRoute) {
    let planner = unsafe { &mut *context };
    planner.jobs.extend(planner.selected.map(|(key, arguments, source)| {
        Job::Selected(key, arguments, route, source)
    }));
}

#[repr(u32)]
enum SourceSignature { Absent, Present, Failed }

struct SourceInstance<'a> {
    world: &'a World,
    instance: &'a generics::Instance,
    signature: Option<check::KernelSignature>,
    output: std::mem::MaybeUninit<Result<Output>>,
}

#[repr(C)]
struct SourceInstanceHost<'a> {
    context: *mut SourceInstance<'a>,
    signature: unsafe extern "C" fn(*mut SourceInstance<'a>) -> SourceSignature,
    function: unsafe extern "C" fn(*mut SourceInstance<'a>),
    domain: unsafe extern "C" fn(*mut SourceInstance<'a>),
    program: unsafe extern "C" fn(*mut SourceInstance<'a>, u32),
    application: unsafe extern "C" fn(*mut SourceInstance<'a>),
}

unsafe extern "C" {
    #[link_name = "bootstrap.module_load::source_module_entry"]
    fn source_module_entry(source: crate::syntax::wire::SignatureNode, local: u32, public: u32) -> u32;
    #[link_name = "bootstrap.module_load::plan_source_module"]
    fn plan_source_module(mode: SourceMode, host: SourcePlanningHost<'_>) -> u32;
    #[link_name = "bootstrap.module_load::compile_source_instance"]
    fn compile_source_instance(route: SourceRoute, cpu_signature: u32, host: SourceInstanceHost<'_>);
}

unsafe extern "C" fn source_signature(context: *mut SourceInstance<'_>) -> SourceSignature {
    let work = unsafe { &mut *context };
    match unsafe { work.world.run(check::kernel_signature(work.world, work.instance)) } {
        Ok(Some(signature)) => {
            work.signature = Some(signature);
            SourceSignature::Present
        }
        Ok(None) => SourceSignature::Absent,
        Err(error) => {
            work.output.write(Err(error));
            SourceSignature::Failed
        }
    }
}

unsafe extern "C" fn check_source_function(context: *mut SourceInstance<'_>) {
    let work = unsafe { &mut *context };
    let result = unsafe { work.world.run(check::check_function(work.world, work.instance)) };
    work.output.write(result.map(|_| Output::Checked).map_err(|error| instance_error(error, &work.instance.name)));
}

unsafe extern "C" fn check_source_domain(context: *mut SourceInstance<'_>) {
    let work = unsafe { &mut *context };
    let result = unsafe { work.world.run(check::check_domain(work.world, work.instance, work.signature.as_ref())) };
    work.output.write(result.map(|_| Output::Checked).map_err(|error| instance_error(error, &work.instance.name)));
}

unsafe extern "C" fn build_source_program(context: *mut SourceInstance<'_>, publish: u32) {
    let work = unsafe { &mut *context };
    let signature = work.signature.take();
    let result = unsafe { work.world.run(check::compile_program(work.world, work.instance, signature)) }
        .map_err(|error| instance_error(error, &work.instance.name))
        .and_then(|mut program| {
            if publish == 0 { return Ok(Output::Checked); }
            optimize::optimize(&mut program, &work.world.worker)
                .map_err(|error| crate::compiler::diagnostic(&work.instance.definition.source.path, error))?;
            Ok(Output::Program(program))
        });
    work.output.write(result);
}

unsafe extern "C" fn build_source_application(context: *mut SourceInstance<'_>) {
    let work = unsafe { &mut *context };
    let result = unsafe { work.world.run(check::compile_application(work.world, work.instance)) };
    work.output.write(result.map(Output::Application));
}

type EntryCheckOutcome = Result<Arc<build::InputDeclarations>>;

#[derive(Default)]
#[repr(C)]
struct EntryCheckTable {
    lock: usize,
    rows: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[derive(Default)]
pub(crate) struct EntryChecks {
    table: UnsafeCell<EntryCheckTable>,
}

// Blink serializes the table and publishes each typed value through its own lock.
unsafe impl Send for EntryChecks {}
unsafe impl Sync for EntryChecks {}

#[repr(C)]
struct EntryCheckKey {
    name: Bytes,
    route: u32,
    cpu_signature: u32,
}

#[repr(C)]
struct EntryResult {
    lock: usize,
    value: EntryCheckOutcome,
}

const VALUE_OFFSET: u32 = offset_of!(EntryResult, value) as u32;

#[repr(C)]
struct EntryCheckHost {
    context: *mut c_void,
    produce: unsafe extern "C" fn(*mut c_void, *mut c_void),
    wait: unsafe extern "C" fn(*mut c_void, *mut c_void),
}

unsafe extern "C" {
    #[link_name = "bootstrap.capture_inputs::check_entry"]
    fn check_entry(owner: *mut EntryCheckTable, key: EntryCheckKey, job_bytes: u32, value_offset: u32, host: EntryCheckHost) -> *const c_void;
    #[link_name = "bootstrap.capture_inputs::wait_entry_check"]
    fn wait_entry_check(job: *mut c_void);
    #[link_name = "bootstrap.capture_inputs::release_entry_checks"]
    fn release_entry_checks(owner: *mut EntryCheckTable, value_offset: u32, destroy: unsafe extern "C" fn(*mut c_void));
}

struct EntryCheckWork<'a, F> {
    worker: &'a compiler::Worker,
    check: Option<F>,
    waited: io::Result<()>,
}

unsafe extern "C" fn write_entry_check<F: FnOnce() -> Result<build::InputDeclarations>>(context: *mut c_void, value: *mut c_void) {
    let work = unsafe { &mut *context.cast::<EntryCheckWork<'_, F>>() };
    // Blink invokes the producer only after it has inserted and locked the new result.
    let check = unsafe { work.check.take().unwrap_unchecked() };
    unsafe { value.cast::<EntryCheckOutcome>().write(check().map(Arc::new)) };
}

unsafe extern "C" fn wait_for_entry_check<F>(context: *mut c_void, job: *mut c_void) {
    let work = unsafe { &mut *context.cast::<EntryCheckWork<'_, F>>() };
    work.waited = work.worker.wait_for_work(|| unsafe { wait_entry_check(job) });
}

unsafe extern "C" fn drop_entry_check(value: *mut c_void) {
    unsafe { ptr::drop_in_place(value.cast::<EntryCheckOutcome>()) };
}

impl Drop for EntryChecks {
    fn drop(&mut self) {
        unsafe { release_entry_checks(self.table.get(), VALUE_OFFSET, drop_entry_check) };
    }
}

impl EntryChecks {
    fn run<F: FnOnce() -> Result<build::InputDeclarations>>(&self, key: EntryCheckKey, worker: &compiler::Worker, source: &Path, check: F) -> EntryCheckOutcome {
        let mut work = EntryCheckWork { worker, check: Some(check), waited: Ok(()) };
        let value = unsafe {
            check_entry(self.table.get(), key, size_of::<EntryResult>() as u32, VALUE_OFFSET, EntryCheckHost {
                context: ptr::from_mut(&mut work).cast(), produce: write_entry_check::<F>, wait: wait_for_entry_check::<F>,
            })
        };
        work.waited.map_err(|error| compiler::diagnostic(source, error))?;
        unsafe { (&*value.cast::<EntryCheckOutcome>()).clone() }
    }
}

pub(crate) fn compile_world(
    world: &World,
    entry: String,
    require_program: bool,
    requested: Option<(EntryKind, &str)>,
    entry_checks: Option<&EntryChecks>,
) -> Result<Compilation> {
    let mode = match requested {
        None => SourceMode::Automatic,
        Some((EntryKind::Domain, _)) => SourceMode::SelectedProgram,
        Some((EntryKind::Application, _)) => SourceMode::Application,
    };
    let selected = if let Some((_, request)) = requested {
        let source = Source {
            path: PathBuf::from("<entry>"),
            text: request.into(),
        };
        let (name, arguments) = parser::entry(source.clone())?;
        let key = world
            .resolve(&name, &entry, &Imports::EMPTY, true).unique()
            .ok_or_else(|| Diagnostic {
                source: source.clone(),
                span: Span::default(),
                code: "B240",
                message: format!("没有公开入口 {name}"),
            })?;
        let definition = &world.functions[&key];
        let eligible = unsafe { source_module_entry(
            definition.function.signature_node(), u32::from(definition.module == entry), u32::from(definition.public),
        ) };
        if eligible == 0 {
            return source.fail(
                Span::default(),
                "B240",
                "入口选择需要本模块对应种类的公开函数",
            );
        }
        Some((key, arguments, source))
    } else {
        None
    };
    let mut planner = SourcePlanner {
        world, entry: &entry, selected: selected.as_ref(), definitions: world.functions.iter(), jobs: Vec::new(),
        open_generics: world.records.iter()
            .filter(|(_, (record, ..))| generics::is_open(&record.types(), &record.values()))
            .map(|(name, _)| name.to_owned()).collect(),
    };
    let open_public_domain = unsafe {
        plan_source_module(mode, SourcePlanningHost {
            context: &mut planner,
            next: next_source_candidate,
            is_open: source_is_open,
            schedule: schedule_source_instances,
            record_open: record_open_source,
            selected: schedule_selected_source,
        }) != 0
    };
    let SourcePlanner { jobs, open_generics, .. } = planner;
    let declarations = &world.declarations;
    let collect_declarations = world.build_declarations.is_some();
    let compile = |world: &mut World, job: Job<'_>| -> Result<_> {
        let (instance, route, cpu_signature) = match job {
            Job::Failed(error) => return Err(error),
            Job::Instance(instance, route, cpu_signature) => (instance, route, cpu_signature),
            Job::Selected(key, arguments, route, source) => {
                let instance = unsafe { world.run(async {
                    let definition = &world.functions[key];
                    let span = Span { start: 0, end: source.text.len() };
                    let bindings = Arc::new(generics::Bindings::default());
                    let arguments = match arguments.as_ref() {
                        Some(arguments) => Some(unsafe { world.call(bindings.arguments(world, arguments,
                            (source, &definition.module, &definition.imports), span)).await }?),
                        None => None,
                    };
                    unsafe { world.call(crate::generics::specialize(world, key, &[], arguments.as_deref(),
                        (source, &definition.module, &definition.imports), span)).await }
                }) }?;
                (instance, route, false)
            }
        };
        let mut work = SourceInstance {
            world, instance: &instance, signature: None, output: std::mem::MaybeUninit::uninit(),
        };
        let output = unsafe {
            compile_source_instance(route, u32::from(cpu_signature), SourceInstanceHost {
                context: &mut work,
                signature: source_signature,
                function: check_source_function,
                domain: check_source_domain,
                program: build_source_program,
                application: build_source_application,
            });
            // B either receives a signature failure or calls exactly one terminal action.
            work.output.assume_init()
        }?;
        let used = world.build_declarations.as_ref()
            .map(|inputs| std::mem::take(&mut *inputs.borrow_mut())).unwrap_or_default();
        Ok((output, used))
    };

    enum JobInputs {
        Owned(build::InputDeclarations),
        Shared(Arc<build::InputDeclarations>),
    }
    let output = parallel::try_map(&world.worker, jobs, |worker| {
        let mut world = World::new(Arc::clone(declarations), worker.clone());
        if collect_declarations { world.build_declarations = Some(RefCell::default()); }
        world
    }, |world, job| {
        if let Some(checks) = entry_checks
            && let Job::Instance(instance, route @ (SourceRoute::Function | SourceRoute::ValidateProgram), cpu_signature) = &job
        {
            let worker = world.worker.clone();
            let source = instance.definition.source.path.clone();
            let key = EntryCheckKey { name: Bytes::new(&instance.name), route: *route as u32,
                cpu_signature: u32::from(*cpu_signature) };
            let inputs = checks.run(key, &worker, &source,
                || compile(world, job).map(|(_, used)| used))?;
            return Ok((Output::Checked, JobInputs::Shared(inputs)));
        }
        compile(world, job).map(|(output, used)| (output, JobInputs::Owned(used)))
    }).map_err(|error| match error {
        parallel::Error::Work(error) => error,
        parallel::Error::Resource(error) => Diagnostic {
            source: world.modules[&entry].source().clone(), span: Span::default(), code: "B020",
            message: format!("无法创建本机编译工作：{error}"),
        },
    })?;
    let mut programs = Vec::new();
    let mut templates = Vec::new();
    let mut applications = Vec::new();
    for (output, used) in output {
        if let Some(inputs) = &world.build_declarations {
            let mut inputs = inputs.borrow_mut();
            match used {
                JobInputs::Owned(used) => inputs.merge(used),
                JobInputs::Shared(used) => inputs.merge_shared(&used),
            }
        }
        match output {
            Output::Application(application) => applications.push(application),
            Output::Checked => {}
            Output::Program(program) => {
                if !crate::ir::ProgramInterface::requires_bindings(&program) { programs.push(ExecutableProgram(program)); }
                else { templates.push(TemplateProgram(program)); }
            }
        }
    }
    if require_program && programs.is_empty() && templates.is_empty() {
        if open_public_domain {
            return world.modules[&entry].source().fail(
                Span::default(),
                "B240",
                "开放泛型 program 需要选择具体入口，例如 compile_entry(..., \"run<13>\")",
            );
        }
        return world.modules[&entry].source().fail(
            Span::default(),
            "B021",
            "入口模块没有公开的 program；函数库使用 check，并在 program 中实例化原生代码",
        );
    }
    Ok(Compilation {
        programs,
        templates,
        open_generics,
        applications,
    })
}

#[derive(Clone)]
pub(crate) struct ExportRequest {
    pub(crate) source: Source,
    pub(crate) name: String,
    pub(crate) arguments: Option<crate::syntax::List<crate::syntax::wire::ArgumentNode>>,
}

impl ExportRequest {
    pub(crate) fn parse(text: &str) -> Result<Self> {
        let source = Source { path: "<module-export>".into(), text: text.into() };
        let (name, arguments) = parser::entry(source.clone())?;
        Ok(Self { source, name, arguments })
    }

}

pub(crate) struct CapturedExport {
    pub(crate) request: ExportRequest,
    pub(crate) owners: Vec<String>,
}

pub(crate) enum ExportRequests<'a> {
    Text(std::slice::Iter<'a, String>),
    Parsed(std::vec::IntoIter<ExportRequest>),
    Captured(std::slice::Iter<'a, Result<CapturedExport>>),
    Owned(std::vec::IntoIter<Result<ExportRequest>>),
}

impl<'a> Iterator for ExportRequests<'a> {
    type Item = Result<std::borrow::Cow<'a, ExportRequest>>;

    fn next(&mut self) -> Option<Self::Item> {
        use std::borrow::Cow;
        match self {
            Self::Text(requests) => requests.next().map(|text| ExportRequest::parse(text).map(Cow::Owned)),
            Self::Parsed(requests) => requests.next().map(|request| Ok(Cow::Owned(request))),
            Self::Owned(requests) => requests.next().map(|request| request.map(Cow::Owned)),
            Self::Captured(requests) => requests.next().map(|request| {
                request.as_ref().map(|capture| Cow::Borrowed(&capture.request)).map_err(Clone::clone)
            }),
        }
    }
}

pub(crate) fn read_declarations<'a>(
    path: &Path,
    module_root: &Path,
    imported: Option<&module::Imports>,
    requests: &'a [String],
    worker: &compiler::Worker,
    inputs: Option<&'a build::Inputs>,
    build_declarations: Option<&RefCell<build::InputDeclarations>>,
) -> Result<(Declarations, String, ExportRequests<'a>)> {
    let mut world = DeclarationInput::default();
    let entry = load_source_module(
        path,
        module_root,
        &mut world,
        imported,
        inputs,
    )?;
    let requests = if let Some(imported) = imported {
        if let Some(captured) = inputs.and_then(build::Inputs::exports) {
            load_captured_exports(captured, module_root, &mut world, imported, inputs)?;
            ExportRequests::Captured(captured.iter())
        } else {
            ExportRequests::Parsed(prepare_exports(requests, module_root, &mut world, imported, inputs)?.into_iter())
        }
    } else {
        ExportRequests::Text(requests.iter())
    };
    let mut world = world.publish();
    infer_participation(&mut world, build_declarations, worker, path)?;
    Ok((world, entry, requests))
}

struct ParticipationRows(std::ptr::NonNull<c_void>);

// The scheduler assigns one function to each job. Each scan mutates only that native row.
unsafe impl Sync for ParticipationRows {}

impl ParticipationRows {
    fn scan(&self, ordinal: usize, source: wire::SignatureNode, inputs: ParticipationInputs<'_>) {
        unsafe { scan_participation_body(self.0, ordinal, source, inputs) };
    }
}

impl Drop for ParticipationRows {
    fn drop(&mut self) {
        unsafe { release_participation_rows(self.0) };
    }
}

#[repr(C)]
struct ParticipationScope {
    module_name: Bytes,
    imports: NameRows,
}

#[repr(C)]
struct ParticipationInputs<'a> {
    scope: ParticipationScope,
    records: declarations::ResolutionCatalog<'a>,
    functions: declarations::ResolutionCatalog<'a>,
    observed: *mut c_void,
    record: unsafe extern "C" fn(*mut c_void, Bytes, u32),
}

struct ParticipationObservation<'a> {
    definition: &'a Definition,
    inputs: build::InputDeclarations,
}

unsafe extern "C" {
    #[link_name = "bootstrap.participation::create_rows"]
    fn create_participation_rows(count: usize) -> Option<std::ptr::NonNull<c_void>>;
    #[link_name = "bootstrap.participation::plan_body"]
    fn plan_participation_body(rows: std::ptr::NonNull<c_void>, ordinal: usize,
        source: wire::SignatureNode, compiled: u32, requirement: Requirement) -> u32;
    #[link_name = "bootstrap.participation::scan_body"]
    fn scan_participation_body(rows: std::ptr::NonNull<c_void>, ordinal: usize,
        source: wire::SignatureNode, inputs: ParticipationInputs<'_>);
    #[link_name = "bootstrap.participation::solve"]
    fn solve_participation(rows: std::ptr::NonNull<c_void>) -> bool;
    #[link_name = "bootstrap.participation::read_requirement"]
    fn read_participation(rows: std::ptr::NonNull<c_void>, ordinal: usize) -> Requirement;
    #[link_name = "bootstrap.participation::release_rows"]
    fn release_participation_rows(rows: std::ptr::NonNull<c_void>);
}

unsafe extern "C" fn observe_participation_call(context: *mut c_void, name: Bytes, include_value: u32) {
    let observed = unsafe { &mut *context.cast::<ParticipationObservation<'_>>() };
    let definition = observed.definition;
    let name = unsafe { name.text() };
    let imports: Vec<String> = definition.imports.iter().map(str::to_owned).collect();
    let value = (include_value != 0).then(|| build::Declaration::ValueName {
        name: name.into(), module: definition.module.clone(), imports: imports.clone(),
    });
    observed.inputs.insert(build::Declaration::RecordName {
        name: name.into(), module: definition.module.clone(), imports,
    });
    if let Some(value) = value {
        observed.inputs.insert(value);
    }
}

fn infer_participation(world: &mut Declarations, observed: Option<&RefCell<build::InputDeclarations>>,
    worker: &compiler::Worker, path: &Path) -> crate::Result<()> {
    let out_of_memory = || crate::compiler::diagnostic(path, std::io::Error::from(std::io::ErrorKind::OutOfMemory));
    let rows = ParticipationRows(unsafe { create_participation_rows(world.functions.len()) }.ok_or_else(out_of_memory)?);
    let mut jobs = Vec::new();
    for (ordinal, (_, definition)) in world.functions.iter().enumerate() {
        let has_body = unsafe { plan_participation_body(rows.0, ordinal, definition.function.signature_node(),
            u32::from(definition.compiled.is_some()), definition.execution) } != 0;
        if has_body {
            jobs.push((ordinal, definition.as_ref()));
        }
    }
    let world_view = &*world;
    let track = observed.is_some();
    let results = crate::parallel::try_map(worker, jobs, |_| (), |_, (ordinal, definition)| {
        let mut observed = track.then(|| ParticipationObservation { definition, inputs: build::InputDeclarations::default() });
        let inputs = ParticipationInputs {
            scope: ParticipationScope { module_name: Bytes::new(&definition.module), imports: definition.imports.view() },
            records: world_view.records.resolution_catalog(),
            functions: world_view.functions.resolution_catalog(),
            observed: observed.as_mut().map_or(std::ptr::null_mut(), |value| std::ptr::from_mut(value).cast()),
            record: observe_participation_call,
        };
        rows.scan(ordinal, definition.function.signature_node(), inputs);
        Ok::<_, crate::ast::Diagnostic>(observed.map(|result| result.inputs))
    }).map_err(|error| match error {
        crate::parallel::Error::Work(error) => error,
        crate::parallel::Error::Resource(error) => crate::compiler::diagnostic(path, error),
    })?;
    if let Some(observed) = observed {
        let mut observed = observed.borrow_mut();
        for dependencies in results.into_iter().flatten() {
            observed.merge(dependencies);
        }
    }
    if !unsafe { solve_participation(rows.0) } {
        return Err(out_of_memory());
    }
    for (ordinal, definition) in world.functions.values_mut().enumerate() {
        Arc::make_mut(definition).execution = unsafe { read_participation(rows.0, ordinal) };
    }
    Ok(())
}

pub(crate) fn prepare_declared_world(
    declarations: Declarations, worker: &compiler::Worker, path: &Path,
    build_declarations: Option<RefCell<build::InputDeclarations>>, jobs: Option<&mut Vec<WorldJob>>,
) -> Result<World> {
    let mut world = World::new(Arc::new(declarations), worker.clone());
    prepare_world(&mut world, path, build_declarations.is_some(), jobs)?;
    world.build_declarations = build_declarations;
    Ok(world)
}

pub(crate) fn read_world<'a>(
    path: &Path,
    module_root: &Path,
    imported: Option<&module::Imports>,
    requests: &'a [String],
    worker: &compiler::Worker,
    inputs: Option<&'a build::Inputs>,
    build_declarations: Option<RefCell<build::InputDeclarations>>,
) -> Result<(World, String, ExportRequests<'a>)> {
    let (declarations, entry, requests) = read_declarations(
        path, module_root, imported, requests, worker, inputs, build_declarations.as_ref(),
    )?;
    let world = prepare_declared_world(declarations, worker, path, build_declarations, None)?;
    Ok((world, entry, requests))
}
async fn validate_record(world: &World, name: &str, (record, source, module, imports): &RecordDeclaration) -> Result<()> {
    generics::validate_record_parameters(record, source)?;
    unsafe { world.call(generics::for_each_combination(
        world,
        &record.types(),
        &record.values(),
        (source, record.span(), module, imports),
        async |arguments, row| {
            let mut ty = TypeName::named(name);
            ty.arguments = arguments.into_iter().map(|argument| GenericArgument::Type(argument.syntax))
                .chain(row.iter().map(|&value| GenericArgument::Value(Shape::Literal(value))))
                .collect();
            unsafe { world.call(world.ty(&ty, source, record.span(), module, imports)).await }?;
            Ok(())
        },
    )).await }.map(|_| ())
}
pub(crate) fn instance_error(mut error: Diagnostic, name: &str) -> Diagnostic {
    if name.contains('<') {
        error.message += &format!("（检查泛型实例 {name}）");
    }
    error
}

impl Declarations {
    pub(crate) fn compiled_function<'a, 'name>(
        &'a self, symbol: &'name str,
    ) -> Option<(&'name str, &'a Definition, &'a [u8])> {
        // Instances and domain entry points keep their full symbol within the declaring module.
        let end = symbol.find(['<', '#']).unwrap_or(symbol.len());
        let name = &symbol[..end];
        let declaration = self.functions.get(name)?;
        let contract = declaration.compiled.as_ref()?.get(symbol)?;
        Some((name, declaration, contract))
    }


    pub(crate) fn resolve(
        &self,
        name: &str,
        module: &str,
        imports: &crate::names::Imports,
        functions: bool,
    ) -> NameResolution {
        if functions { self.functions.resolve(name, module, imports) }
        else { self.records.resolve(name, module, imports) }
    }
}
#[repr(C)]
#[derive(Default)]
struct OrderedStorage {
    records: *mut std::ffi::c_void,
    root: u64,
    count: u64,
    capacity: u64,
}

/// Storage for the B-owned set of active type evaluation identities.
#[repr(transparent)]
#[derive(Default)]
pub(crate) struct ActiveTypes(OrderedStorage);

unsafe extern "C" {
    #[link_name = "bootstrap.active_types::release_types"]
    fn release_types(active: &mut ActiveTypes);
}

impl Drop for ActiveTypes {
    fn drop(&mut self) {
        unsafe { release_types(self) };
    }
}

impl World {
    pub(crate) async fn type_reference(&self, name: &TypeName, source: &Source, span: Span, module: &str, imports: &crate::names::Imports) -> crate::Result<TypeName> {
        let builtin=crate::ir::layout::Builtin::recognize(&name.name);
        unsafe{self.call(type_value::reference::bind(self,name,source,span,module,imports,builtin)).await}.map(|bound|bound.name)
    }
    async fn type_layout_text(&self, value: &ir::Ty, source: &Source, span: Span,
        module: &str, imports: &crate::names::Imports) -> Result<String> {
        let mut layout = ir::ExpandedLayout::new(value);
        while let Some(reference) = layout.next() {
            let element = unsafe {
                self.call(self.ty_inner(reference, source, span, module, imports, &mut ActiveTypes::default())).await
            }?;
            layout.expand(element);
        }
        Ok(layout.finish())
    }

    pub(crate) async fn stored_borrows(
        &self, ty: &ir::Ty, source: &Source, span: Span, module: &str, imports: &crate::names::Imports,
        cleanup: bool,
    ) -> crate::Result<bool> {
        let mode = if cleanup { ir::StorageMode::CleanupBorrow } else { ir::StorageMode::Borrow };
        self.storage_query(ty, (source, span, module, imports),
            &mut ActiveTypes::default(), mode).await
    }

    pub(crate) async fn cleanup_requirements(
        &self, ty: &ir::Ty, source: &Source, span: Span, module: &str, imports: &crate::names::Imports,
    ) -> crate::Result<bool> {
        self.storage_query(ty, (source, span, module, imports),
            &mut ActiveTypes::default(), ir::StorageMode::CleanupRequirement).await
    }

    async fn storage_query(
        &self, ty: &ir::Ty, origin: (&Source, Span, &str, &crate::names::Imports),
        visited: &mut ActiveTypes, mode: ir::StorageMode,
    ) -> crate::Result<bool> {
        use ir::StorageNeed;

        let mut walk = ir::StorageWalk::new(ty, mode);
        let mut found = false;
        loop {
            let step = walk.step(found, visited);
            let child = match step.need {
                StorageNeed::Absent => return Ok(false),
                StorageNeed::Present => return Ok(true),
                StorageNeed::Contract => {
                    let cleanup = &self.functions[ty.cleanup.as_ref().unwrap()];
                    return Ok(unsafe { function_has_requires(cleanup.function.signature_node()) } != 0);
                }
                StorageNeed::Field => ty.fields[step.index].2.as_ref(),
                StorageNeed::Variant => ty.variants[step.index].ty.as_ref(),
                StorageNeed::Array => ty.array.as_deref().unwrap(),
                StorageNeed::Dataset => {
                    let (source, span, module, imports) = origin;
                    let reference = ty.dataset.as_deref().unwrap();
                    let element = unsafe { self.call(self.ty_inner(reference, source, span, module, imports,
                        &mut ActiveTypes::default())).await }?;
                    found = unsafe { self.call(self.storage_query(&element, origin, visited, walk.mode())).await }?;
                    continue;
                }
            };
            found = unsafe { self.call(self.storage_query(child, origin, visited, walk.mode())).await }?;
        }
    }

    pub(crate) async fn validate_type_references(
        &self, ty: &ir::Ty, source: &Source, span: Span, module: &str, imports: &crate::names::Imports,
        visited: &mut ActiveTypes,
    ) -> crate::Result<()> {
        use ir::ReferenceNeed;

        let mut walk = ir::ReferenceWalk::new(ty);
        let mut parameters = Vec::new();
        let mut result = None;
        loop {
            let step = walk.step(visited);
            let nested = match step.need {
                ReferenceNeed::Done => return Ok(()),
                ReferenceNeed::Signature => {
                    let function = ty.function.as_deref().unwrap();
                    (parameters, result, _) = unsafe {
                        self.call(crate::c_function::signature(self, function, source, span, module, imports)).await
                    }?;
                    unsafe {
                        self.call(crate::check::outputs::validate_function_contracts(
                            self, &parameters, result.as_ref(), &function.contracts, source, span,
                        )).await
                    }?;
                    walk.signature(parameters.len(), result.is_some());
                    continue;
                }
                ReferenceNeed::Parameter => match &parameters[step.index].kind {
                    ir::CallParameterKind::Value(ty) | ir::CallParameterKind::Reference { ty, .. } => ty,
                },
                ReferenceNeed::Result => result.as_ref().unwrap(),
                ReferenceNeed::Argument => &ty.arguments[step.index],
                ReferenceNeed::Field => &ty.fields[step.index].2,
                ReferenceNeed::Variant => &ty.variants[step.index].ty,
                ReferenceNeed::Array => ty.array.as_deref().unwrap(),
                ReferenceNeed::View => ty.view.as_deref().unwrap(),
                ReferenceNeed::Dataset => {
                    let reference = ty.dataset.as_deref().unwrap();
                    let element = unsafe {
                        self.call(self.ty_inner(reference, source, span, module, imports, &mut ActiveTypes::default())).await
                    }?;
                    return unsafe {
                        self.call(self.validate_type_references(&element, source, span, module, imports, visited)).await
                    };
                }
            };
            unsafe {
                self.call(self.validate_type_references(nested, source, span, module, imports, visited)).await
            }?;
        }
    }
    pub(crate) async fn ty(
        &self,
        name: &TypeName,
        source: &Source,
        span: Span,
        module: &str,
        imports: &crate::names::Imports,
    ) -> Result<ir::Ty> {
        let ty = unsafe { self.call(self.ty_inner(name, source, span, module, imports, &mut ActiveTypes::default())) .await }?;
        unsafe { self.call(self.validate_type_references(&ty, source, span, module, imports, &mut ActiveTypes::default())).await }?;
        Ok(ty)
    }
    pub(crate) async fn declared_value(
        &self, name: &TypeName, (source, module, imports): (&Source, &str, &Imports), span: Span,
    ) -> Result<ir::Ty> {
        let value = unsafe { self.call(self.ty(name, source, span, module, imports)).await }?;
        if name.dataset {
            let count = unsafe { self.call(self.shape(&name.count, source, span, module, imports)).await }?;
            Ok(ir::Ty::owned_dataset(value.syntax(), count))
        } else {
            Ok(value)
        }
    }
    pub(crate) async fn ty_inner(
        &self,
        name: &TypeName,
        source: &Source,
        span: Span,
        module: &str,
        imports: &crate::names::Imports,
        stack: &mut ActiveTypes,
    ) -> Result<ir::Ty> {
        unsafe { self.call(type_value::resolve(self, name, source, span, module, imports, stack)) .await }
    }
}

/// 可见声明查询的事实；局部绑定及实际调用诊断仍由原消费者负责。
pub(crate) enum NameResolution {
    Missing,
    Unique(String),
    Ambiguous,
}
impl NameResolution {
    pub(crate) fn unique(self) -> Option<String> {
        match self {
            Self::Unique(name) => Some(name),
            Self::Missing | Self::Ambiguous => None,
        }
    }
    pub(crate) fn is_missing(&self) -> bool { matches!(self, Self::Missing) }
}
