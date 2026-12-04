//! 一次构建持有的解析输入；跨次复用仍由正式对象／映像拥有。
use super::ProviderBindings;
use crate::{CapturedExport, ExportRequest, ast::{self, Diagnostic, Source, Span}, frontend::{ModuleSource, declarations::{Catalog, Directory}}, object::{Kind, Object}, names::ImportLease as CaptureImports, parser, source_path, syntax};
use std::{
    ffi::c_void, marker::PhantomData, mem::{self, ManuallyDrop}, path::{Path, PathBuf}, ptr, sync::Arc,
};
pub(super) enum ProviderInterface<'a> {
    Unit(&'a Path),
    Object(&'a Object),
    Interface(&'a Arc<str>),
}

struct SourceInput {
    interface: Arc<syntax::Module>,
    body: Option<ast::Result<Arc<ModuleSource>>>,
    provider: Option<Arc<ModuleSource>>,
}
struct SourceFile {
    path: PathBuf,
    input: ast::Result<SourceInput>,
}

type RowOrder = unsafe extern "C" fn(*const c_void, *const c_void) -> i32;

#[repr(C)]
struct CaptureRows<T> {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
    rows: PhantomData<T>,
}

// Records move only while Capture has exclusive access. Workers borrow
// the frozen table, so its thread traits are exactly those of its records.
unsafe impl<T: Send> Send for CaptureRows<T> {}
unsafe impl<T: Sync> Sync for CaptureRows<T> {}

impl<T> Default for CaptureRows<T> {
    fn default() -> Self {
        Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0, rows: PhantomData }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.capture_inputs::capture_row"]
    fn capture_row(owner: *mut c_void, key: *const c_void, data: *mut c_void, bytes: u32, compare: RowOrder,
        construct: unsafe extern "C" fn(*mut c_void, *mut c_void)) -> *mut c_void;
    #[link_name = "bootstrap.capture_inputs::store_capture_row"]
    fn store_capture_row(owner: *mut c_void, key: *const c_void, data: *mut c_void, bytes: u32, compare: RowOrder,
        store: unsafe extern "C" fn(*mut c_void, *mut c_void, u32));
    #[link_name = "bootstrap.capture_inputs::find_capture_row"]
    fn find_capture_row(owner: *const c_void, key: *const c_void, bytes: u32, compare: RowOrder) -> *const c_void;
    #[link_name = "bootstrap.capture_inputs::release_capture_rows"]
    fn release_capture_rows(owner: *mut c_void, bytes: u32, destroy: unsafe extern "C" fn(*mut c_void));
}

unsafe extern "C" fn drop_row<T>(record: *mut c_void) {
    unsafe { ptr::drop_in_place(record.cast::<T>()); }
}

impl<T> Drop for CaptureRows<T> {
    fn drop(&mut self) {
        unsafe { release_capture_rows(ptr::from_mut(self).cast(), size_of::<T>() as u32, drop_row::<T>); }
    }
}

impl<T> CaptureRows<T> {
    unsafe fn capture(&mut self, key: *const c_void, data: *mut c_void, compare: RowOrder,
        construct: unsafe extern "C" fn(*mut c_void, *mut c_void)) -> &mut T
    {
        let record = unsafe { capture_row(ptr::from_mut(self).cast(), key, data, size_of::<T>() as u32, compare, construct) };
        unsafe { &mut *record.cast::<T>() }
    }

    unsafe fn get(&self, key: *const c_void, compare: RowOrder) -> Option<&T> {
        let record = unsafe { find_capture_row(ptr::from_ref(self).cast(), key, size_of::<T>() as u32, compare) };
        unsafe { record.cast::<T>().as_ref() }
    }
}

#[derive(Default)]
struct Sources {
    files: CaptureRows<SourceFile>,
    selected: Directory<PathBuf>,
    library: Option<PathBuf>,
}

unsafe extern "C" fn compare_source_path(key: *const c_void, record: *const c_void) -> i32 {
    unsafe { (*key.cast::<PathBuf>()).cmp(&(*record.cast::<SourceFile>()).path) as i32 }
}

unsafe extern "C" fn load_source(record: *mut c_void, data: *mut c_void) {
    let path = unsafe { mem::take(&mut *data.cast::<PathBuf>()) };
    let input = crate::read(&path).and_then(parser::parse)
        .map(|interface| SourceInput { interface: Arc::new(interface), body: None, provider: None });
    unsafe { record.cast::<SourceFile>().write(SourceFile { path, input }); }
}

impl CaptureRows<SourceFile> {
    fn open_source(&mut self, path: &Path) -> &mut ast::Result<SourceInput> {
        let mut header = source_path::with_extension(path, u16::from(b'h'));
        let key = ptr::from_mut(&mut header).cast();
        let record = unsafe { self.capture(key, key, compare_source_path, load_source) };
        &mut record.input
    }

    fn file(&self, header: &PathBuf) -> Option<&ast::Result<SourceInput>> {
        unsafe { self.get(ptr::from_ref(header).cast(), compare_source_path) }.map(|record| &record.input)
    }
}

fn source_module_path(root: &Path, library: Option<&Path>, name: &str) -> PathBuf {
    let selected = library.filter(|_| unsafe {
        capture_library_namespace(CaptureName::from_str(name)) != 0
    }).unwrap_or(root);
    source_path::module(selected, name, u16::from(b'b'))
}

impl Sources {
    fn import_path(&self, root: &Path, name: &str) -> PathBuf {
        let selected = unsafe { capture_source_path(self.selected.catalog(), CaptureName::from_str(name)).as_ref() };
        selected.cloned()
            .unwrap_or_else(|| source_module_path(root, self.library.as_deref(), name))
    }
}

struct InterfaceKey {
    name: CaptureName,
    text: CaptureName,
}

impl InterfaceKey {
    fn new(name: &str, text: &str) -> Self {
        Self { name: CaptureName::from_str(name), text: CaptureName::from_str(text) }
    }
}

struct InterfaceRow<T> {
    name: String,
    text: Arc<str>,
    value: T,
}

type Interfaces<T> = CaptureRows<InterfaceRow<T>>;

unsafe extern "C" fn compare_interface<T>(key: *const c_void, record: *const c_void) -> i32 {
    let key = unsafe { &*key.cast::<InterfaceKey>() };
    let row = unsafe { &*record.cast::<InterfaceRow<T>>() };
    let name = unsafe { key.name.text() };
    let text = unsafe { key.text.text() };
    name.cmp(&row.name).then_with(|| text.cmp(&row.text)) as i32
}

unsafe extern "C" fn store_interface<T>(record: *mut c_void, data: *mut c_void, occupied: u32) {
    let record = record.cast::<InterfaceRow<T>>();
    let update = unsafe { data.cast::<InterfaceRow<T>>().read() };
    if occupied != 0 {
        unsafe { (*record).value = update.value; }
    } else {
        unsafe { record.write(update); }
    }
}

impl<T> CaptureRows<InterfaceRow<T>> {
    fn put(&mut self, name: &str, text: Arc<str>, value: T) {
        let key = InterfaceKey::new(name, &text);
        let mut row = ManuallyDrop::new(InterfaceRow { name: name.into(), text, value });
        unsafe { store_capture_row(ptr::from_mut(self).cast(), ptr::from_ref(&key).cast(),
            ptr::from_mut(&mut row).cast(), size_of::<InterfaceRow<T>>() as u32, compare_interface::<T>, store_interface::<T>); }
    }

    fn interface(&self, name: &str, text: &str) -> Option<&T> {
        let key = InterfaceKey::new(name, text);
        unsafe { self.get(ptr::from_ref(&key).cast(), compare_interface::<T>) }.map(|row| &row.value)
    }
}

type CapturedProvider = ast::Result<Arc<ModuleSource>>;

struct ProviderInterfaceInput<'a> {
    name: &'a str,
    text: &'a Arc<str>,
}

unsafe extern "C" fn parse_provider_interface(record: *mut c_void, data: *mut c_void) {
    let input = unsafe { &*data.cast::<ProviderInterfaceInput<'_>>() };
    let text = input.text.clone();
    let value = parser::parse(Source {
        path: format!("<{}>.h", input.name).into(), text: text.clone(),
    }).map(|interface| Arc::new(ModuleSource::new(Arc::new(interface), None, true)));
    unsafe { record.cast::<InterfaceRow<CapturedProvider>>().write(InterfaceRow { name: input.name.into(), text, value }); }
}

pub(super) struct CapturedUnit {
    interfaces: Interfaces<CapturedProvider>,
    exports: Option<Vec<ast::Result<CapturedExport>>>,
    checks: Option<crate::frontend::EntryChecks>,
}
pub(crate) struct Inputs {
    sources: Arc<Sources>,
    unit: CapturedUnit,
}
#[derive(Default)]
pub(super) struct Capture {
    sources: Sources,
    interfaces: Interfaces<CapturedProvider>,
}
impl Capture {
    pub(super) fn new(library: Option<&Path>) -> Self {
        Self {
            sources: Sources { library: library.map(Path::to_owned), ..Sources::default() },
            interfaces: Interfaces::default(),
        }
    }

    pub(super) fn finish(self, units: Vec<CapturedUnit>) -> Vec<Inputs> {
        let sources = Arc::new(self.sources);
        units.into_iter().map(|unit| Inputs { sources: sources.clone(), unit }).collect()
    }
    pub(super) fn header(&mut self, path: &Path, selected: bool) -> ast::Result<Arc<syntax::Module>> {
        let header = self.sources.files.open_source(path).as_ref().map(|input| input.interface.clone()).map_err(Clone::clone)?;
        if selected {
            let name = header.name();
            match self.sources.selected.get(name) {
                None => self.sources.selected.insert(name, path.to_owned()),
                Some(previous) if previous == path => (),
                Some(previous) => return header.source.fail(Span::default(), "B020",
                    format!("引导构建为模块 {name} 选择了两个源码：{}、{}", previous.display(), path.display())),
            }
        }
        Ok(header)
    }

    pub(super) fn capture(
        &mut self, path: &PathBuf, root: &Path, providers: ProviderBindings<'_, '_>,
        requests: &[String], share_checks: bool,
    ) -> Result<CapturedUnit, i32> {
        let exports = (!providers.is_empty() && !requests.is_empty()).then(Vec::new);
        let count = if exports.is_some() { requests.len() } else { 0 };
        let mut state = CaptureState {
            files: &mut self.sources.files, selected: &self.sources.selected, parsed: &mut self.interfaces,
            path, root, library: self.sources.library.as_deref(), providers, requests,
            interfaces: Interfaces::default(), exports,
        };
        let context = std::ptr::from_mut(&mut state).cast();
        // Capture can stop at a failed read. The original loader consumes that
        // result from the snapshot when it reaches this path or provider.
        let status = unsafe { capture_build_inputs(capture_host(context), count) };
        if status != 0 { return Err(status); }
        Ok(CapturedUnit {
            interfaces: state.interfaces, exports: state.exports,
            checks: share_checks.then(crate::frontend::EntryChecks::default),
        })
    }

}

impl CaptureRows<InterfaceRow<CapturedProvider>> {
    fn parse_interface(
        &mut self, name: &str, text: &Arc<str>,
    ) -> ast::Result<&Arc<ModuleSource>> {
        let key = InterfaceKey::new(name, text);
        let mut input = ProviderInterfaceInput { name, text };
        let row = unsafe { self.capture(ptr::from_ref(&key).cast(), ptr::from_mut(&mut input).cast(),
            compare_interface::<CapturedProvider>, parse_provider_interface) };
        row.value.as_ref().map_err(Clone::clone)
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CaptureName { bytes: *const u8, length: usize }

impl CaptureName {
    fn from_str(name: &str) -> Self { Self { bytes: name.as_ptr(), length: name.len() } }
    // The loader only forwards Rust string spans held by the current open module or import list.
    unsafe fn text<'a>(self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length)) }
    }
}

#[repr(u32)]
enum CaptureStatus { Failed, Ignored, Source, Provider }

#[repr(C)]
struct CaptureOpened {
    name: CaptureName,
    // The row can move on the next open. The traversal consumes this borrow before then.
    value: *const c_void,
    status: CaptureStatus,
}

#[repr(C)]
struct CaptureHost {
    context: *mut std::ffi::c_void,
    entry: *const PathBuf,
    sources: *const Catalog,
    source: unsafe extern "C" fn(*mut c_void, CaptureName, *const PathBuf) -> CaptureOpened,
    open_provider: unsafe extern "C" fn(*mut c_void, CaptureName, usize) -> CaptureOpened,
    module_imports: unsafe extern "C" fn(*const c_void) -> CaptureImports,
    bind_provider: unsafe extern "C" fn(*mut c_void, CaptureName, *const c_void),
    close: unsafe extern "C" fn(CaptureImports),
    provider: unsafe extern "C" fn(*const c_void, CaptureName) -> usize,
    export: unsafe extern "C" fn(*mut std::ffi::c_void, *mut std::ffi::c_void, usize) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.capture_inputs::capture_library_namespace"]
    fn capture_library_namespace(name: CaptureName) -> u32;
    #[link_name = "bootstrap.capture_inputs::capture_source_path"]
    fn capture_source_path(sources: &Catalog, name: CaptureName) -> *const PathBuf;
    #[link_name = "bootstrap.capture_inputs::capture_build_inputs"]
    fn capture_build_inputs(host: CaptureHost, requests: usize) -> i32;
    #[link_name = "bootstrap.capture_inputs::capture_export_owner"]
    fn capture_export_owner(host: CaptureHost, visited: *mut std::ffi::c_void, name: CaptureName) -> u32;
}

struct CaptureState<'a, 'provider> {
    files: &'a mut CaptureRows<SourceFile>,
    selected: &'a Directory<PathBuf>,
    parsed: &'a mut Interfaces<CapturedProvider>,
    path: &'a PathBuf,
    root: &'a Path,
    library: Option<&'a Path>,
    providers: ProviderBindings<'a, 'provider>,
    requests: &'a [String],
    interfaces: Interfaces<CapturedProvider>,
    exports: Option<Vec<ast::Result<CapturedExport>>>,
}

impl CaptureState<'_, '_> {
    fn source(&mut self, path: &Path) -> Option<CaptureOpened> {
        let SourceInput { interface, body, .. } = self.files.open_source(path).as_mut().ok()?;
        let current = body.get_or_insert_with(|| {
            let implementation_path = crate::source_path::with_extension(path, u16::from(b'b'));
            let implementation = crate::read_implementation(&implementation_path)?;
            Ok(Arc::new(ModuleSource::new(interface.clone(), implementation, false)))
        }).as_ref().ok()?;
        Some(CaptureOpened {
            name: CaptureName::from_str(interface.name()),
            value: ptr::from_ref(current).cast(),
            status: CaptureStatus::Source,
        })
    }

    fn open_provider(&mut self, name: CaptureName, provider: usize) -> CaptureOpened {
        let failure = CaptureOpened { name, value: ptr::null(), status: CaptureStatus::Failed };
        let requested = unsafe { name.text() };
        let header = match self.providers.interface(provider) {
            ProviderInterface::Unit(path) => {
                let Ok(input) = self.files.open_source(path) else { return failure; };
                let module = input.provider.get_or_insert_with(|| {
                    Arc::new(ModuleSource::new(input.interface.clone(), None, true))
                });
                return CaptureOpened {
                    name: CaptureName::from_str(module.interface.name()),
                    value: ptr::from_ref(module).cast(),
                    status: CaptureStatus::Provider,
                };
            }
            ProviderInterface::Object(object) => {
                let Kind::Module { interface, .. } = &object.kind else {
                    // The module's import builder reports invalid explicit providers.
                    return CaptureOpened { name, value: ptr::null(), status: CaptureStatus::Ignored };
                };
                interface
            }
            ProviderInterface::Interface(header) => header,
        };
        let module = match self.parsed.parse_interface(requested, header) {
            Ok(module) => module,
            Err(error) => {
                self.interfaces.put(requested, header.clone(), Err(error));
                return failure;
            }
        };
        CaptureOpened {
            name: CaptureName::from_str(module.interface.name()),
            value: ptr::from_ref(module).cast(),
            status: CaptureStatus::Provider,
        }
    }
}

fn capture_host(context: *mut std::ffi::c_void) -> CaptureHost {
    let state = unsafe { &*context.cast::<CaptureState<'_, '_>>() };
    CaptureHost { context, entry: state.path, sources: state.selected.catalog(),
        source: capture_open_source, open_provider: capture_open_provider, module_imports: capture_module_imports,
        bind_provider: capture_bind_provider, close: capture_close, provider: capture_provider,
        export: capture_export }
}

unsafe extern "C" fn capture_open_source(context: *mut c_void, name: CaptureName, path: *const PathBuf) -> CaptureOpened {
    let state = unsafe { &mut *context.cast::<CaptureState<'_, '_>>() };
    let conventional;
    let path = match unsafe { path.as_ref() } {
        Some(path) => path,
        None => {
            conventional = source_module_path(state.root, state.library, unsafe { name.text() });
            &conventional
        }
    };
    state.source(path).unwrap_or(CaptureOpened { name, value: ptr::null(), status: CaptureStatus::Failed })
}
unsafe extern "C" fn capture_open_provider(context: *mut c_void, name: CaptureName, provider: usize) -> CaptureOpened {
    let state = unsafe { &mut *context.cast::<CaptureState<'_, '_>>() };
    state.open_provider(name, provider)
}
unsafe extern "C" fn capture_module_imports(value: *const c_void) -> CaptureImports {
    unsafe { &*value.cast::<Arc<ModuleSource>>() }.imports.lease()
}
unsafe extern "C" fn capture_bind_provider(
    context: *mut c_void, name: CaptureName, value: *const c_void,
) {
    let source = unsafe { &*value.cast::<Arc<ModuleSource>>() }.clone();
    let state = unsafe { &mut *context.cast::<CaptureState<'_, '_>>() };
    state.interfaces.put(unsafe { name.text() }, source.interface.source.text.clone(), Ok(source));
}
unsafe extern "C" fn capture_close(imports: CaptureImports) {
    unsafe { imports.release() };
}
unsafe extern "C" fn capture_provider(context: *const c_void, name: CaptureName) -> usize {
    let state = unsafe { &*context.cast::<CaptureState<'_, '_>>() };
    state.providers.lookup(unsafe { name.text() })
}
unsafe extern "C" fn capture_export(context: *mut std::ffi::c_void, visited: *mut std::ffi::c_void, index: usize) -> u32 {
    const OUT_OF_MEMORY: u32 = 8;
    let state = context.cast::<CaptureState<'_, '_>>();
    let requests = unsafe { (*state).requests };
    let request = match ExportRequest::parse(&requests[index]) {
        Ok(request) => request,
        Err(error) => {
            unsafe { (*state).exports.as_mut().unwrap().push(Err(error)); }
            return 0;
        }
    };
    let mut owners = Vec::new();
    let mut allocation_failed = false;
    // The type-owner walk borrows the same B catalog. Do not borrow Rust state across that call.
    let complete = request.visit_type_owners(|name| {
        match unsafe { capture_export_owner(capture_host(context), visited, CaptureName::from_str(name)) } {
            0 => {
                owners.push(name.to_owned());
                false
            }
            1 => true,
            OUT_OF_MEMORY => { allocation_failed = true; false }
            _ => {
                owners.push(name.to_owned());
                true
            }
        }
    });
    if allocation_failed { return OUT_OF_MEMORY; }
    unsafe { (*state).exports.as_mut().unwrap().push(Ok(CapturedExport { request, owners })); }
    u32::from(complete)
}

impl Inputs {
    pub(crate) fn import_path(&self, root: &Path, name: &str) -> PathBuf {
        self.sources.import_path(root, name)
    }

    pub(super) fn entry_checks(&self) -> Option<&crate::frontend::EntryChecks> {
        self.unit.checks.as_ref()
    }

    pub(crate) fn exports(&self) -> Option<&[ast::Result<CapturedExport>]> {
        self.unit.exports.as_deref()
    }

    pub(crate) fn interface(&self, name: &str, text: &str) -> ast::Result<Arc<ModuleSource>> {
        self.unit.interfaces.interface(name, text).cloned()
            .unwrap_or_else(|| Err(Diagnostic {
                source: Source { path: format!("<{name}>.h").into(), text: "".into() },
                span: Span::default(), code: "B020",
                message: "接口不在本次已捕获的构建输入中".into(),
            }))
    }
    pub(crate) fn source(
        &self, path: &Path,
    ) -> ast::Result<Arc<ModuleSource>> {
        let missing = |path| Diagnostic {
            source: Source { path, text: "".into() },
            span: Span::default(), code: "B020",
            message: "模块不在本次已捕获的构建输入中".into(),
        };
        let header = crate::source_path::with_extension(path, u16::from(b'h'));
        let input = self.sources.files.file(&header).ok_or_else(|| missing(header))?
            .as_ref().map_err(Clone::clone)?;
        let body = input.body.as_ref().ok_or_else(|| missing(crate::source_path::with_extension(path, u16::from(b'b'))))?
            .as_ref().map_err(Clone::clone)?;
        Ok(body.clone())
    }
}
