//! 正式入口构建：复用实际源码与公开合同编译，原链接器消费当前模块代码。
pub(crate) mod hash;
mod object;
mod identity;
mod inputs;
pub use code_observation::{code_facts, image_code_facts, source_facts, image_source_facts};
pub(crate) use inputs::Inputs;
pub use identity::{Declaration, Inputs as InputFacts, Selection, SourceInput, SourceInputs};
pub use object::{ObjectCompilation, ObjectKind, compile_object};
use crate::{file_bytes::FileBytes, native::program::ModuleLink};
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
    sync::{Arc, atomic::{AtomicU64, Ordering}},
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
enum ArtifactReuse { Missing, Retain, Refresh, Failed }

#[repr(u32)]
#[allow(dead_code)] // The native producer sets the outcome after publication.
enum BuiltArtifact { Fresh, Reused, Failed }

#[repr(u32)]
enum ArtifactGeneration { Prepared, Ready, Failed }

#[repr(C)]
struct ArtifactProduction {
    inspect: unsafe extern "C" fn(*mut c_void) -> ArtifactReuse,
    compile: unsafe extern "C" fn(*mut c_void) -> ArtifactGeneration,
    publish: unsafe extern "C" fn(*mut c_void, bool) -> bool,
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_graph::build_artifact"]
    fn build_artifact(context: *mut c_void, replace_existing: bool, host: ArtifactProduction) -> BuiltArtifact;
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

struct Publication<B> {
    bytes: B,
    identity: Option<ArtifactIdentity>,
}

struct ArtifactProduct<T, B> {
    value: T,
    publication: Option<Publication<B>>,
}

struct Production<'a, C, T, B, R, G> {
    path: &'a Path,
    replace_existing: bool,
    context: C,
    reuse: Option<R>,
    generate: Option<G>,
    result: std::mem::MaybeUninit<Result<ArtifactProduct<T, B>>>,
}

impl<C, T, B, R, G> Production<'_, C, T, B, R, G>
where
    B: AsRef<[u8]>,
    R: FnOnce(&mut C) -> Result<Option<ArtifactProduct<T, B>>>,
    G: FnOnce(&mut C) -> Result<ArtifactProduct<T, B>>,
{
    unsafe extern "C" fn inspect(context: *mut c_void) -> ArtifactReuse {
        let state = unsafe { &mut *context.cast::<Self>() };
        match state.reuse.take().unwrap()(&mut state.context) {
            Ok(None) => ArtifactReuse::Missing,
            Ok(Some(product)) => {
                let reuse = if product.publication.is_some() { ArtifactReuse::Refresh } else { ArtifactReuse::Retain };
                state.result.write(Ok(product));
                reuse
            }
            Err(error) => {
                state.result.write(Err(error));
                ArtifactReuse::Failed
            }
        }
    }

    unsafe extern "C" fn compile(context: *mut c_void) -> ArtifactGeneration {
        let state = unsafe { &mut *context.cast::<Self>() };
        match state.result.write(state.generate.take().unwrap()(&mut state.context)) {
            Ok(value) if value.publication.is_some() => ArtifactGeneration::Ready,
            Ok(_) => ArtifactGeneration::Prepared,
            Err(_) => ArtifactGeneration::Failed,
        }
    }

    unsafe extern "C" fn publish(context: *mut c_void, generated: bool) -> bool {
        let state = unsafe { &mut *context.cast::<Self>() };
        // B calls publish only for a successful generation or a changed relink.
        let result = unsafe { state.result.assume_init_read() }.and_then(|mut product| {
            let publication = product.publication.take().unwrap();
            let data = publication.bytes.as_ref();
            let identity = publication.identity.as_ref().map(ArtifactIdentity::bytes);
            if generated {
                publish_generation(state.path, state.replace_existing, data, identity)?;
            } else {
                publish(state.path, state.replace_existing, data, identity)?;
            }
            Ok(product)
        });
        state.result.write(result).is_ok()
    }

    const HOST: ArtifactProduction = ArtifactProduction {
        inspect: Self::inspect, compile: Self::compile, publish: Self::publish,
    };

    fn run(mut self) -> Result<(T, bool)> {
        let context = ptr::from_mut(&mut self).cast();
        let outcome = unsafe { build_artifact(context, self.replace_existing, Self::HOST) };
        let reused = matches!(outcome, BuiltArtifact::Reused);
        // Every terminal path has handed back the original value or error.
        unsafe { self.result.assume_init() }.map(|product| (product.value, reused))
    }
}

fn produce<C, T, B: AsRef<[u8]>>(
    path: &Path, replace_existing: bool, context: C,
    reuse: impl FnOnce(&mut C) -> Result<Option<ArtifactProduct<T, B>>>,
    generate: impl FnOnce(&mut C) -> Result<ArtifactProduct<T, B>>,
) -> Result<(T, bool)> {
    Production {
        path, replace_existing, context, reuse: Some(reuse), generate: Some(generate),
        result: std::mem::MaybeUninit::uninit(),
    }.run()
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
    fn complete<'object>(self, inputs: Vec<crate::object::Input>,
        borrowed: impl ExactSizeIterator<Item = &'object crate::object::Object>) -> Result<Compilation> {
        let Self { code: EntryCode { mut image, identity }, declarations, artifact, replace_existing, reused } = self;
        let changed = if (!inputs.is_empty() || borrowed.len() != 0) && let Some(link) = entry_link(&mut image) {
            link_entry(link, inputs, borrowed, &declarations)?
        } else {
            false
        };
        if !reused {
            publish_generation(&artifact, replace_existing, &resource::compiler_output(&image), Some(identity.bytes()))?;
        } else if changed {
            publish(&artifact, replace_existing, &resource::compiler_output(&image), Some(identity.bytes()))?;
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
    let (code, reused) = produce::<_, _, Vec<u8>>(
        &artifact, replace_existing, (),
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
            Ok(Some(ArtifactProduct {
                value: EntryCode { image, identity: ArtifactIdentity::Existing { file, range } },
                publication: None,
            }))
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
            Ok(ArtifactProduct {
                value: EntryCode { image, identity: ArtifactIdentity::Captured(identity) },
                publication: None,
            })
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

impl BuildImageStatus {
    fn is_build_image(self) -> Result<bool> {
        match self {
            Self::Read => Ok(true),
            Self::Unsupported => Ok(false),
            Self::Truncated => Err(io::Error::other("模块接口被截断").into()),
            Self::Trailing => Err(io::Error::other("模块接口有未消费内容").into()),
        }
    }
}

#[repr(C)]
struct BuildImage {
    identity: ByteField,
    image: ByteField,
    status: BuildImageStatus,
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
    #[link_name = "bootstrap.metadata_read::read_build_image"]
    fn read_build_image(input: ByteField) -> BuildImage;
    #[link_name = "bootstrap.metadata_read::read_artifact_input"]
    fn read_artifact_input(input: ByteField) -> ArtifactInput;
    #[link_name = "bootstrap.export_output::write_execution_image"]
    fn write_image_file(input: ByteField, target: ImageDestination) -> ImageExportResult;
}

fn decode(bytes: &[u8]) -> Result<(&[u8], &[u8])> {
    let fields = unsafe { read_build_image(bytes.into()) };
    if !fields.status.is_build_image()? {
        return Err("不支持的入口构建映像".into());
    }
    // Both views borrow this unchanged input snapshot.
    let slice = |field: ByteField| unsafe { std::slice::from_raw_parts(field.bytes, field.length) };
    Ok((slice(fields.identity), slice(fields.image)))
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
    input_report(input_manifest(&bytes)?, &hash::digest(&bytes))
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
fn publish_generation(path: &Path, replace_existing: bool, data: &[u8], identity: Option<&[u8]>) -> Result<()> {
    crate::file_bytes::create_dir_all(path.parent().unwrap())?;
    publish(path, replace_existing, data, identity)
}

fn publish(path: &Path, replace_existing: bool, data: &[u8], identity: Option<&[u8]>) -> Result<()> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let name = format!(".blink-{}-{}.tmp", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed));
    let temporary = path.with_file_name(name);
    Ok(crate::file_bytes::publish(path, &temporary, data, identity, replace_existing)?)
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
    source: Option<PreparedSource<'a>>,
    artifact: PathBuf,
    replace_existing: bool,
}

#[derive(Clone, Copy)]
struct GraphRequests<'a, 'source> {
    units: &'a [Unit<'source>],
    archives: &'a [(&'source Path, &'source [usize])],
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
enum GraphUnitKind { Entry, Object, Module, Archive, LinkedEntry }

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
    sources: usize,
    row: unsafe extern "C" fn(*const c_void, usize) -> GraphRow,
    edge: unsafe extern "C" fn(*const c_void, usize) -> GraphEdge,
    objects: PhantomData<&'object Object>,
}

unsafe extern "C" fn graph_row(units: *const c_void, index: usize) -> GraphRow {
    let requests = unsafe { &*units.cast::<GraphRequests<'_, '_>>() };
    let Some(unit) = requests.units.get(index) else {
        let (_, members) = requests.archives[index - requests.units.len()];
        return GraphRow { dependencies: members.as_ptr().cast(), count: members.len(), kind: GraphUnitKind::Archive };
    };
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
    Archive,
    SourceCheck,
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
    archives: &'graph [(&'source Path, &'source [usize])],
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
    Archive,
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
        let UnitKind::Object(ObjectKind::Module(instances)) = unit.source.as_ref().unwrap().kind else { unreachable!() };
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
        let Some(source) = &unit.source else {
            let (_, members) = self.archives[index - (self.prepared.len() - self.archives.len())];
            let files: Vec<_> = members.iter().map(|&member| &published.object(member).artifact).collect();
            crate::linker::host_archive(&files, &unit.artifact).map_err(|error| io::Error::other(error.to_string()))?;
            return Ok(GraphValue::Archive);
        };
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
        let (source, artifact) = match self.requests.units.get(index) {
            Some(unit) => {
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
                (Some(PreparedSource { path, root, kind: unit.kind }), artifact)
            }
            None => (None, source_path::absolute(self.requests.archives[index - self.requests.units.len()].0)?),
        };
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
    let unit = capture.prepared[index].source.as_ref().unwrap();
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
            GraphProvider::Unit(index) => ProviderInterface::Unit(&self.prepared[index].source.as_ref().unwrap().path),
            GraphProvider::Object(object) => ProviderInterface::Object(object),
            GraphProvider::Interface(_, provider) => ProviderInterface::Interface(&provider.interface.header),
        }
    }
}

unsafe extern "C" fn capture_key(context: *mut c_void, index: usize, key: *mut CapturePath) -> bool {
    let state = unsafe { &*context.cast::<GraphCapture<'_, '_>>() };
    let Some(unit) = &state.prepared[index].source else { return false; };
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
    let unit = state.prepared[index].source.as_ref().unwrap();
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
        let outputs = self.build_graph_requests(GraphRequests { units, archives: &[], library: None, interfaces: &[] })?;
        Ok(outputs.into_iter().map(GraphValue::into_output).collect())
    }

    #[doc(hidden)]
    pub fn build_bootstrap(&self, units: &[Unit<'_>], archives: &[(&Path, &[usize])], library: &Path) -> Result<()> {
        self.build_graph_requests(GraphRequests { units, archives, library: Some(library), interfaces: &[] }).map(drop)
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
            units: std::slice::from_ref(&unit), archives: &[], library: None, interfaces: &interfaces,
        })?;
        let GraphValue::Output(Output::Object(built)) = outputs.swap_remove(0) else { unreachable!() };
        Ok(Arc::into_inner(built).expect("the graph released all internal object references"))
    }

    fn build_graph_requests(&self, requests: GraphRequests<'_, '_>) -> Result<Vec<GraphValue>> {
        let sources = requests.units.len();
        let count = sources + requests.archives.len();
        if count == 0 { return Ok(Vec::new()); }
        let (prepared, inputs, plan) = self.execute(|_| {
            let mut capture = GraphCapture {
                requests, prepared: Vec::with_capacity(count), artifact_units: Vec::new(),
                headers: Vec::with_capacity(sources), capture: Capture::new(requests.library),
                captured: Vec::new(), error: Ok(()),
            };
            let plan = unsafe { prepare_graph(GraphSource {
                units: ptr::from_ref(&requests).cast(), count, sources, row: graph_row,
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
            archives: requests.archives, interfaces: requests.interfaces, plan, semaphore, device_views: Default::default() };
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
    use super::{Compilation, Result, hash};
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
        let digest = hash::hex(&hash::digest(execution));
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
