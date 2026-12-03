//! Shared name spans and the original ordered name and dependency operations.
use std::{cell::UnsafeCell, ffi::c_void, marker::PhantomData};
#[derive(Clone,Copy)]
#[repr(C)]
pub(crate) struct Bytes { bytes:*const u8, length:u64 }
impl Bytes {
    pub(crate) fn new(value:&str)->Self {Self{bytes:value.as_ptr(),length:value.len()as u64}}
    pub(crate) fn absent()->Self {Self{bytes:std::ptr::null(),length:0}}
    pub(crate) unsafe fn text<'a>(self)->&'a str {
        unsafe{std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes,self.length as usize))}
    }
}

#[derive(Clone, Copy)]
#[repr(transparent)]
pub(crate) struct ModuleName<'a>(Bytes, PhantomData<&'a str>);

impl<'a> ModuleName<'a> {
    fn new(value: &'a str) -> Self {
        Self(Bytes::new(value), PhantomData)
    }

    pub(crate) fn as_str(&self) -> &'a str {
        // The original image owns the UTF-8, and B only reorders these views.
        unsafe { self.0.text() }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.names::collect_external_module_names"]
    fn collect_external_module_names(
        local: *const ModuleName<'_>, local_count: usize,
        references: *mut c_void, next: unsafe extern "C" fn(*mut c_void) -> Bytes,
        external: *mut c_void, push: unsafe extern "C" fn(*mut c_void, Bytes),
    );
    #[link_name = "bootstrap.names::enter_dependency"]
    fn enter_dependency(path: *mut DependencyPath, key: Bytes) -> DependencyEntry;
    #[link_name = "bootstrap.names::leave_dependency"]
    fn leave_dependency(path: *mut DependencyPath);
    #[link_name = "bootstrap.names::release_dependencies"]
    fn release_dependencies(path: *mut DependencyPath);
    #[link_name = "bootstrap.names::order_imports"]
    fn order_imports(names: *mut Bytes, count: u64) -> u64;
}

#[repr(C)]
struct DependencyPath {
    rows: *mut Bytes,
    count: u64,
    capacity: u64,
}

#[allow(dead_code)] // Produced by the B stack.
#[repr(u32)]
enum DependencyStatus { Entered, Recursive, Allocation, Overflow }

#[repr(C)]
struct DependencyEntry { status: DependencyStatus, bytes: u64 }

pub(crate) struct ActiveDependencies {
    path: UnsafeCell<DependencyPath>,
}

impl Default for ActiveDependencies {
    fn default() -> Self {
        Self { path: UnsafeCell::new(DependencyPath { rows: std::ptr::null_mut(), count: 0, capacity: 0 }) }
    }
}

impl Drop for ActiveDependencies {
    fn drop(&mut self) {
        unsafe { release_dependencies(self.path.get_mut()); }
    }
}

struct DependencyScope<'a>(&'a ActiveDependencies);

impl Drop for DependencyScope<'_> {
    fn drop(&mut self) {
        unsafe { leave_dependency(self.0.path.get()); }
    }
}

impl ActiveDependencies {
    pub(crate) async fn evaluate<T>(&self, key: &str, evaluate: impl std::ops::AsyncFnOnce() -> T) -> Option<T> {
        let entered = unsafe { enter_dependency(self.path.get(), Bytes::new(key)) };
        match entered.status {
            DependencyStatus::Entered => {}
            DependencyStatus::Recursive => return None,
            DependencyStatus::Allocation => std::alloc::handle_alloc_error(
                std::alloc::Layout::from_size_align(entered.bytes as usize, std::mem::align_of::<Bytes>()).unwrap(),
            ),
            DependencyStatus::Overflow => panic!("capacity overflow"),
        }
        // The original key remains borrowed until this evaluation leaves the B stack.
        let _scope = DependencyScope(self);
        Some(evaluate().await)
    }
}
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct NameRows {
    data: *const Bytes,
    count: u64,
}

impl NameRows {
    pub(crate) const EMPTY: Self = Self { data: std::ptr::null(), count: 0 };
}

#[repr(C)]
struct ImportSources {
    interface: crate::syntax::wire::SignatureNode,
    implementation: crate::syntax::wire::SignatureNode,
    has_implementation: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.module_load::collect_module_imports"]
    fn collect_module_imports(source: &ImportSources, ordered: u32) -> NameRows;
    #[link_name = "bootstrap.names::copy_name_rows"]
    fn copy_name_rows(source: *const Bytes, count: u64) -> NameRows;
    #[link_name = "bootstrap.names::release_name_rows"]
    fn release_name_rows(rows: NameRows);
}

struct ImportStorage {
    rows: NameRows,
    // The B rows borrow the exact immutable syntax stores. Explicit names own
    // their bytes in the same native allocation as the rows.
    _interface: Option<crate::syntax::Node<crate::syntax::wire::ModuleNode>>,
    _implementation: Option<crate::syntax::Node<crate::syntax::wire::ModuleNode>>,
}
unsafe impl Send for ImportStorage {}
unsafe impl Sync for ImportStorage {}
impl Drop for ImportStorage {
    fn drop(&mut self) { unsafe { release_name_rows(self.rows); } }
}

#[derive(Clone, Default)]
pub(crate) struct Imports(Option<std::sync::Arc<ImportStorage>>);

impl Imports {
    pub(crate) const EMPTY: Self = Self(None);

    pub(crate) fn syntax(interface: &crate::syntax::Module, implementation: Option<&crate::syntax::Module>, ordered: bool) -> Self {
        let root = interface.root.signature_node();
        let source = ImportSources {
            interface: root,
            implementation: implementation.map_or(root, |body| body.root.signature_node()),
            has_implementation: u32::from(implementation.is_some()),
        };
        let rows = unsafe { collect_module_imports(&source, u32::from(ordered)) };
        if rows.count == 0 { return Self::EMPTY; }
        Self(Some(std::sync::Arc::new(ImportStorage {
            rows, _interface: Some(interface.root.clone()),
            _implementation: implementation.map(|body| body.root.clone()),
        })))
    }

    pub(crate) fn owned<'a>(names: impl IntoIterator<Item = &'a str>) -> Self {
        let source: Vec<_> = names.into_iter().map(Bytes::new).collect();
        if source.is_empty() { return Self::EMPTY; }
        let rows = unsafe { copy_name_rows(source.as_ptr(), source.len() as u64) };
        Self(Some(std::sync::Arc::new(ImportStorage { rows, _interface: None, _implementation: None })))
    }

    pub(crate) fn view(&self) -> NameRows {
        self.0.as_ref().map_or(NameRows::EMPTY, |owner| owner.rows)
    }

    pub(crate) fn iter(&self) -> impl ExactSizeIterator<Item = &str> + '_ {
        let names = self.view();
        let rows = if names.count == 0 { &[] } else {
            unsafe { std::slice::from_raw_parts(names.data, names.count as usize) }
        };
        rows.iter().map(|name| unsafe { name.text() })
    }

    pub(crate) fn lease(&self) -> ImportLease {
        self.0.as_ref().map_or(ImportLease::EMPTY, |owner| ImportLease {
            names: owner.rows, owner: std::sync::Arc::into_raw(owner.clone()).cast(),
        })
    }
}

#[repr(C)]
pub(crate) struct ImportLease { names: NameRows, owner: *const c_void }
impl ImportLease {
    pub(crate) const EMPTY: Self = Self { names: NameRows::EMPTY, owner: std::ptr::null() };

    pub(crate) unsafe fn release(self) {
        drop(unsafe { std::sync::Arc::from_raw(self.owner.cast::<ImportStorage>()) });
    }
}

unsafe extern "C" fn next_module_reference<'a, I: Iterator<Item = &'a str>>(source: *mut c_void) -> Bytes {
    let references = unsafe { &mut *source.cast::<I>() };
    references.next().map_or(Bytes { bytes: std::ptr::null(), length: 0 }, Bytes::new)
}

unsafe extern "C" fn push_module_reference(output: *mut c_void, name: Bytes) {
    let external = unsafe { &mut *output.cast::<Vec<ModuleName<'_>>>() };
    external.push(ModuleName(name, PhantomData));
}

pub(crate) fn module_names<'a, R: IntoIterator<Item = &'a str>>(
    local: impl IntoIterator<Item = &'a str>, references: R,
) -> (Vec<ModuleName<'a>>, Vec<ModuleName<'a>>) {
    let mut local: Vec<_> = local.into_iter().map(ModuleName::new).collect();
    let defined = unsafe { order_imports(local.as_mut_ptr().cast(), local.len() as u64) };
    local.truncate(defined as usize);

    let mut references = references.into_iter();
    let mut external: Vec<ModuleName<'a>> = Vec::new();
    // B borrows source names for this call; the original image outlives both outputs.
    unsafe {
        collect_external_module_names(local.as_ptr(), local.len(),
            std::ptr::from_mut(&mut references).cast(), next_module_reference::<R::IntoIter>,
            std::ptr::from_mut(&mut external).cast(), push_module_reference);
    }
    let used = unsafe { order_imports(external.as_mut_ptr().cast(), external.len() as u64) };
    external.truncate(used as usize);
    (local, external)
}
