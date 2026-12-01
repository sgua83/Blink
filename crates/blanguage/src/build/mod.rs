//! 正式入口构建：复用实际源码与公开合同编译，原链接器消费当前模块代码。
pub(crate) mod hash;
mod object;
mod identity;
mod inputs;
mod graph;
mod observations;
pub use observations::{code_facts, image_code_facts, source_facts, image_source_facts};
pub use graph::{Dependency, Output, Unit, UnitKind, compile_graph};
pub(crate) use inputs::Inputs;
pub use identity::{Declaration, Inputs as InputFacts, Selection, SourceInput, SourceInputs};
pub use object::{ObjectCompilation, ObjectKind, compile_object};
use crate::{file_bytes::FileBytes, native::program::ModuleLink};
use crate::{ExecutableProgram, TemplateProgram, ast::Target, resource};
use std::{
    ffi::c_void,
    io::ErrorKind,
    path::{Path, PathBuf},
    ptr,
    sync::atomic::{AtomicU64, Ordering},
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
    pub fn build_entry_with_inputs(
        &self, path: &Path, root: &Path, entry: &str, target: Target, output: &Path,
        dependencies: Vec<crate::object::Input>,
    ) -> Result<Compilation> {
        self.execute(|worker| compile_in(worker, path, root, entry, target, EntryOutput::Directory(output), dependencies, std::iter::empty(), None, None))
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

fn compile_in<'object>(
    worker: &crate::compiler::Worker, path: &Path, root: &Path, entry: &str,
    target: Target, output: EntryOutput<'_>, dependencies: Vec<crate::object::Input>,
    borrowed: impl ExactSizeIterator<Item = &'object crate::object::Object> + Clone, inputs: Option<&Inputs>,
    entry_checks: Option<&crate::frontend::EntryChecks>,
) -> Result<Compilation> {
    let target_name = entry_backend(target)?;
    let path = if inputs.is_some() { path.into() } else { crate::source_path::canonicalize(path)? };
    let root = if inputs.is_some() { root.into() } else { crate::source_path::canonicalize(root)? };
    let mut imports = crate::module::Imports::inputs(&dependencies).map_err(|e| std::io::Error::other(e.to_string()))?;
    for object in borrowed.clone() { imports.object(object).map_err(|e| std::io::Error::other(e.to_string()))?; }
    let imported = if dependencies.is_empty() && borrowed.len() == 0 { None } else { Some(&imports) };
    let (world, module, _) = crate::read_world(&path, &root, imported, &[], worker, inputs,
        Some(std::cell::RefCell::default()))?;
    let (artifact, replace_existing) = match output {
        EntryOutput::Directory(output) => (entry_artifact(&path, &root, entry, target_name, output), true),
        EntryOutput::Artifact(output) => (output.path.to_owned(), output.replace_existing),
    };
    let source = identity::sources(&path, &root,
        Selection::Entry { entry: entry.into(), target: target_name.into() },
        worker.compiler().max_parameter_bytes(), &world, &module, false)?;
    EntryBuild {
        worker, world: &world, module, entry, target, entry_checks, imported, dependencies, borrowed,
        artifact, replace_existing, source, prepared: None, error: None,
    }.build()
}

#[repr(u32)]
enum CachedEntry {
    Missing = 0,
    Matched = 1,
    Relinked = 2,
    Failed = 3,
}

#[repr(u32)]
#[allow(dead_code)] // Produced by the Blink build entry.
enum BuiltEntry {
    Fresh = 0,
    Reused = 1,
    Failed = 2,
}

#[repr(C)]
struct EntryBuildHost {
    cached: unsafe extern "C" fn(*mut c_void) -> CachedEntry,
    generate: unsafe extern "C" fn(*mut c_void) -> bool,
    publish: unsafe extern "C" fn(*mut c_void, bool) -> bool,
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_graph::build_entry_image"]
    fn build_entry_image(context: *mut c_void, replace: bool, host: EntryBuildHost) -> BuiltEntry;
}

enum EntryManifest {
    Cached { bytes: FileBytes, identity: std::ops::Range<usize> },
    Generated(Vec<u8>),
}

struct PreparedEntry {
    image: resource::Module,
    manifest: Option<EntryManifest>,
}

struct EntryBuild<'request, I> {
    worker: &'request crate::compiler::Worker,
    world: &'request crate::frontend::World,
    module: String,
    entry: &'request str,
    target: Target,
    entry_checks: Option<&'request crate::frontend::EntryChecks>,
    imported: Option<&'request crate::module::Imports>,
    dependencies: Vec<crate::object::Input>,
    borrowed: I,
    artifact: PathBuf,
    replace_existing: bool,
    source: SourceInputs,
    prepared: Option<PreparedEntry>,
    error: Option<Box<dyn std::error::Error + Send + Sync>>,
}

impl<'object, I: Iterator<Item = &'object crate::object::Object> + Clone> EntryBuild<'_, I> {
    fn build(mut self) -> Result<Compilation> {
        let result = unsafe {
            build_entry_image(ptr::from_mut(&mut self).cast(), self.replace_existing, EntryBuildHost {
                cached: Self::cached, generate: Self::generate, publish: Self::publish,
            })
        };
        match result {
            BuiltEntry::Failed => Err(self.error.unwrap()),
            BuiltEntry::Fresh | BuiltEntry::Reused => {
                Ok(images(self.prepared.unwrap().image, self.artifact, matches!(result, BuiltEntry::Reused)))
            }
        }
    }

    fn read_cached(&mut self) -> Result<Option<PreparedEntry>> {
        let bytes = match FileBytes::read_path(&self.artifact) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error.into()),
        };
        let (identity, stored_image) = decode(&bytes)?;
        let Some(inputs) = identity::match_source(identity, &self.source)? else { return Ok(None); };
        let mut image = unsafe { resource::from_compiler_output(stored_image) }
            .map_err(|error| std::io::Error::other(error.to_string()))?;
        let link = entry_link(&mut image);
        if !inputs.matches_entry(&self.world.declarations, self.imported, referenced_symbols(link.as_ref())) {
            return Ok(None);
        }
        let manifest = if self.imported.is_some() && let Some(link) = link
            && link_entry(link, std::mem::take(&mut self.dependencies), self.borrowed.clone(), &self.world.declarations)?
        {
            let start = identity.as_ptr().addr() - bytes.as_ptr().addr();
            let identity = start..start + identity.len();
            Some(EntryManifest::Cached { bytes, identity })
        } else {
            None
        };
        Ok(Some(PreparedEntry { image, manifest }))
    }

    fn compile(&mut self) -> Result<PreparedEntry> {
        let module = std::mem::take(&mut self.module);
        let compilation = crate::compile_world(self.world, module, true,
            Some((crate::EntryKind::Domain, self.entry)), self.entry_checks)?;
        let compiled_images = compilation.programs.into_iter()
            .map(|program| TemplateProgram(program.0))
            .chain(compilation.templates)
            .map(|program| {
                if self.target == Target::Cpu {
                    crate::native::program::compile_in(self.worker, program).map(resource::Image::Cpu)
                } else {
                    crate::spirv::program::compile_in(self.worker, &program).map(resource::Image::Gpu)
                }
                .map_err(std::io::Error::other)
            })
            .collect::<std::io::Result<Vec<_>>>()?;
        let mut image = resource::Module { types: Vec::new(), images: compiled_images };
        let direct = self.world.build_declarations.as_ref().unwrap().borrow();
        let declarations = used_declarations(self.world, &direct);
        let link = entry_link(&mut image);
        let imports_identity = identity::references(&self.world.declarations, self.imported,
            referenced_symbols(link.as_ref()), declarations.iter());
        if self.imported.is_some() && let Some(link) = link {
            link_entry(link, std::mem::take(&mut self.dependencies), self.borrowed.clone(), &self.world.declarations)?;
        }
        let identity = identity::encode(&self.source, &imports_identity, None, &declarations);
        Ok(PreparedEntry { image, manifest: Some(EntryManifest::Generated(identity)) })
    }

    unsafe extern "C" fn cached(context: *mut c_void) -> CachedEntry {
        let build = unsafe { &mut *context.cast::<Self>() };
        match build.read_cached() {
            Ok(None) => CachedEntry::Missing,
            Ok(Some(prepared)) => {
                let status = if prepared.manifest.is_some() { CachedEntry::Relinked } else { CachedEntry::Matched };
                build.prepared = Some(prepared);
                status
            }
            Err(error) => {
                build.error = Some(error);
                CachedEntry::Failed
            }
        }
    }

    unsafe extern "C" fn generate(context: *mut c_void) -> bool {
        let build = unsafe { &mut *context.cast::<Self>() };
        match build.compile() {
            Ok(prepared) => {
                build.prepared = Some(prepared);
                true
            }
            Err(error) => {
                build.error = Some(error);
                false
            }
        }
    }

    unsafe extern "C" fn publish(context: *mut c_void, fresh: bool) -> bool {
        let build = unsafe { &mut *context.cast::<Self>() };
        if let Err(error) = build.write(fresh) {
            build.error = Some(error);
            return false;
        }
        true
    }

    fn write(&mut self, fresh: bool) -> Result<()> {
        let prepared = self.prepared.as_mut().unwrap();
        let manifest = prepared.manifest.take().unwrap();
        let identity = match &manifest {
            EntryManifest::Cached { bytes, identity } => &bytes[identity.clone()],
            EntryManifest::Generated(identity) => identity,
        };
        let encoded = resource::compiler_output(&prepared.image);
        if fresh {
            crate::file_bytes::create_dir_all(self.artifact.parent().unwrap())?;
        }
        publish(&self.artifact, self.replace_existing, &encoded, Some(identity))
    }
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
    #[link_name = "bootstrap.build_digest::insert_input_declaration"]
    fn insert_input_declaration(owner: &mut InputDeclarations, bytes: u32, row: *mut c_void,
        order: InputDeclarationOrder, store: StoreInputDeclaration);
    #[link_name = "bootstrap.build_digest::merge_input_declarations"]
    fn merge_input_declarations(owner: &mut InputDeclarations, source: *const InputDeclarations,
        bytes: u32, consume: u32, order: InputDeclarationOrder, store: StoreInputDeclaration);
    #[link_name = "bootstrap.build_digest::next_input_declaration"]
    fn next_input_declaration(owner: &InputDeclarations, cursor: &mut usize, bytes: u32) -> *const c_void;
    #[link_name = "bootstrap.build_digest::release_input_declarations"]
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
    #[link_name = "bootstrap.build_digest::insert_used_declaration"]
    fn insert_used_declaration(owner: &mut UsedDeclarations<'_>, row: UsedDeclaration<'_>, compare: DeclarationOrder);
    #[link_name = "bootstrap.build_digest::complete_declarations"]
    fn complete_declarations(owner: &mut UsedDeclarations<'_>, world: *const c_void,
        inputs: unsafe extern "C" fn(*const c_void, *mut c_void, ByteField));
    #[link_name = "bootstrap.build_digest::next_used_declaration"]
    fn next_used_declaration(owner: &UsedDeclarations<'_>, cursor: &mut usize) -> *const Declaration;
    #[link_name = "bootstrap.proof_facts::fact_tree_clear"]
    fn release_used_declarations(owner: &mut UsedDeclarations<'_>);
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
    fn drop(&mut self) { unsafe { release_used_declarations(self) } }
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

#[repr(C)]
struct ByteField {
    bytes: *const u8,
    length: usize,
}

impl From<&[u8]> for ByteField {
    fn from(bytes: &[u8]) -> Self {
        Self { bytes: bytes.as_ptr(), length: bytes.len() }
    }
}

#[repr(u32)]
#[expect(dead_code, reason = "the B decoder produces every status")]
enum BuildImageStatus {
    Read = 0,
    Unsupported = 1,
    Truncated = 2,
    Trailing = 3,
}

#[repr(C)]
struct BuildImage {
    identity: ByteField,
    image: ByteField,
    status: BuildImageStatus,
}

unsafe extern "C" {
    #[link_name = "bootstrap.metadata_read::read_build_image"]
    fn read_build_image(input: ByteField) -> BuildImage;
}

fn read_envelope(bytes: &[u8]) -> Result<Option<(&[u8], &[u8])>> {
    let fields = unsafe { read_build_image(bytes.into()) };
    match fields.status {
        BuildImageStatus::Read => {
            // B returns two ranges borrowed from this same input snapshot.
            let slice = |field: ByteField| unsafe {
                std::slice::from_raw_parts(field.bytes, field.length)
            };
            Ok(Some((slice(fields.identity), slice(fields.image))))
        }
        BuildImageStatus::Unsupported => Ok(None),
        BuildImageStatus::Truncated => Err(std::io::Error::other("模块接口被截断").into()),
        BuildImageStatus::Trailing => Err(std::io::Error::other("模块接口有未消费内容").into()),
    }
}

fn decode(bytes: &[u8]) -> Result<(&[u8], &[u8])> {
    read_envelope(bytes)?.ok_or_else(|| "不支持的入口构建映像".into())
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
    Ok((facts, hash::hex(&hash::digest(&bytes))))
}

/// Writes the original input report from the same byte snapshot used for its digest.
#[doc(hidden)]
pub fn input_facts_json(path: &Path) -> Result<String> {
    let bytes = FileBytes::read_path(path)?;
    identity::decode_json(input_manifest(&bytes)?, &hash::digest(&bytes))?
        .ok_or_else(|| MISSING_INPUT_FACTS.into())
}

const MISSING_INPUT_FACTS: &str = "产物未保存当前结构化构建输入；不能从旧摘要还原";

fn input_manifest(bytes: &[u8]) -> Result<&[u8]> {
    match read_envelope(bytes)? {
        Some((identity, _)) => Ok(identity),
        None => crate::object::ObjectReader::new(bytes)
            .and_then(|reader| reader.build_inputs())
            .map_err(|error| std::io::Error::other(error.to_string()))?
            .ok_or_else(|| "该对象未保存构建输入".into()),
    }
}

fn decode_input_facts(bytes: &[u8]) -> Result<InputFacts> {
    identity::decode(input_manifest(bytes)?)?.ok_or_else(|| MISSING_INPUT_FACTS.into())
}
/// Extracts the original resource-ABI image from a build artifact.
/// Does not interpret build inputs, recompile, load code, or change the source artifact.
/// Code trust and execution contracts remain with the resource decoder and runtime.
pub fn execution_image(path: &Path) -> Result<Vec<u8>> {
    with_execution_image(path, |image| Ok(image.to_vec()))
}

/// Delivers the compiler tool's decoded image to its new output file.
#[doc(hidden)]
pub fn write_execution_image(path: &Path, output: &Path) -> Result<usize> {
    with_execution_image(path, |image| {
        crate::file_bytes::create_new(output, image)?;
        Ok(image.len())
    })
}

fn with_execution_image<T>(path: &Path, consume: impl FnOnce(&[u8]) -> Result<T>) -> Result<T> {
    let bytes = FileBytes::read_path(path)?;
    consume(decode(&bytes)?.1)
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
    Ok((compilation, hash::hex(&hash::digest(&bytes))))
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
fn publish(path: &Path, replace_existing: bool, data: &[u8], identity: Option<&[u8]>) -> Result<()> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let name = format!(".blink-{}-{}.tmp", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed));
    let temporary = path.with_file_name(name);
    Ok(crate::file_bytes::publish(path, &temporary, data, identity, replace_existing)?)
}
