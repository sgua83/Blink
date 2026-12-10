//! The B catalog holds the keys, ordering, and owning locations of native values.
use crate::{
    codec,
    frontend::{Definition, NameResolution},
    object::{self, CompiledInterface, Kind, Object, Requirement},
    syntax::wire,
};
use std::{collections::BTreeMap, ffi::c_void, marker::PhantomData, ops::{Deref, Index}, sync::{Arc, OnceLock}};

#[derive(Clone,Copy)]
#[repr(C)]
pub(crate) struct Bytes { bytes:*const u8, length:u64 }
impl Bytes {
    pub(crate) fn new(value:&str)->Self {Self::slice(value.as_bytes())}
    pub(crate) fn slice(value:&[u8])->Self {Self{bytes:value.as_ptr(),length:value.len()as u64}}
    pub(crate) fn absent()->Self {Self{bytes:std::ptr::null(),length:0}}
    pub(crate) unsafe fn text<'a>(self)->&'a str {
        unsafe{std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes,self.length as usize))}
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
    #[link_name = "bootstrap.names::retain_name_rows"]
    fn retain_name_rows(rows: NameRows) -> NameRows;
    #[link_name = "bootstrap.names::release_name_rows"]
    fn release_name_rows(rows: NameRows);
}

struct ImportNames(NameRows);

// The native rows and text are immutable after publication.
unsafe impl Send for ImportNames {}
unsafe impl Sync for ImportNames {}
impl Clone for ImportNames {
    fn clone(&self) -> Self { Self(unsafe { retain_name_rows(self.0) }) }
}
impl Drop for ImportNames {
    fn drop(&mut self) { unsafe { release_name_rows(self.0) } }
}

#[derive(Clone, Default)]
pub(crate) struct Imports(Option<ImportNames>);

impl Imports {
    pub(crate) const EMPTY: Self = Self(None);

    fn from_rows(rows: NameRows) -> Self {
        Self((rows.count != 0).then(|| ImportNames(rows)))
    }

    pub(crate) fn syntax(interface: &crate::syntax::Module, implementation: Option<&crate::syntax::Module>, ordered: bool) -> Self {
        let root = interface.root.signature_node();
        let source = ImportSources {
            interface: root,
            implementation: implementation.map_or(root, |body| body.root.signature_node()),
            has_implementation: u32::from(implementation.is_some()),
        };
        Self::from_rows(unsafe { collect_module_imports(&source, u32::from(ordered)) })
    }

    pub(crate) fn owned<'a>(names: impl IntoIterator<Item = &'a str>) -> Self {
        let source: Vec<_> = names.into_iter().map(Bytes::new).collect();
        Self::from_rows(unsafe { copy_name_rows(source.as_ptr(), source.len() as u64) })
    }

    pub(crate) fn view(&self) -> NameRows {
        self.0.as_ref().map_or(NameRows::EMPTY, |owner| owner.0)
    }

    pub(crate) fn iter(&self) -> impl ExactSizeIterator<Item = &str> + '_ {
        let names = self.view();
        let rows = if names.count == 0 { &[] } else {
            unsafe { std::slice::from_raw_parts(names.data, names.count as usize) }
        };
        rows.iter().map(|name| unsafe { name.text() })
    }
}

#[repr(C)]
struct InterfaceTypeCursor {
    next: u64,
    matches: u32,
}

#[repr(u32)]
#[expect(dead_code, reason = "returned by the Blink signature producer")]
enum InterfaceTypeNeed { Bind, Match, Mismatch }

#[repr(C)]
struct InterfaceTypeNode { value: wire::TypeRef, span: wire::Span }

#[repr(C)]
struct InterfaceTypeStep {
    cursor: InterfaceTypeCursor,
    need: InterfaceTypeNeed,
    left: InterfaceTypeNode,
    right: InterfaceTypeNode,
}

unsafe extern "C" {
    #[link_name = "bootstrap.signatures::interface_type_step"]
    fn interface_type_step(cursor: InterfaceTypeCursor, declared: wire::SignatureNode, implemented: wire::SignatureNode,
        matches: u32) -> InterfaceTypeStep;
}

impl crate::World {
    pub(crate) async fn check_interface_types(&self, definition: &Definition,
        bindings: &Arc<crate::generics::Bindings>,
    ) -> crate::Result<()> {
        let Some(declaration) = &definition.interface_declaration else { return Ok(()); };
        let implementation = &definition.function;
        let interface = &self.modules[&definition.module].interface;
        let declared = declaration.signature_node();
        let implemented = implementation.signature_node();
        let bind = async |function: &crate::syntax::Function, source: &crate::Source,
                          node: InterfaceTypeNode| -> crate::Result<crate::ast::TypeName> {
            let context = (source, definition.module.as_str(), &definition.imports);
            let span = crate::ast::Span { start: node.span.start as usize, end: node.span.end as usize };
            let ty = function.child(node.value.offset);
            let name = unsafe { self.call(bindings.type_name(self, &ty, context, span)).await }?;
            unsafe { self.call(self.type_reference(&name, source, span, context.1, context.2)).await }
        };
        let mut cursor = InterfaceTypeCursor { next: 0, matches: 0 };
        let mut matches = 0;
        loop {
            let step = unsafe { interface_type_step(cursor, declared, implemented, matches) };
            cursor = step.cursor;
            match step.need {
                InterfaceTypeNeed::Bind => (),
                InterfaceTypeNeed::Match => return Ok(()),
                InterfaceTypeNeed::Mismatch => return definition.source.fail(
                    implementation.span(), "B028",
                    format!("{} 的实际类型或函数值合同与 .h 不一致", implementation.name()),
                ),
            };
            let left = unsafe { self.call(bind(declaration, &interface.source, step.left)).await }?;
            let right = unsafe { self.call(bind(implementation, &definition.source, step.right)).await }?;
            matches = u32::from(left == right);
        }
    }
}

type Address = *mut c_void;

#[repr(C)]
#[derive(Default)]
pub(crate) struct Catalog {
    slots: Address,
    capacity: u64,
    count: u64,
    ordered: Address,
}

#[repr(C)]
pub(super) struct Entry {
    pub(super) name: Bytes,
    pub(super) value: Address,
}

#[repr(C)]
struct Insertion {
    replaced: Address,
    success: u32,
}

#[repr(u32)]
#[expect(dead_code, reason = "returned by the Blink catalog")]
enum UniqueInsertion { AllocationFailed, Added, Duplicate }

#[repr(C)]
struct Resolution {
    name: Bytes,
    count: u64,
    declaration: Address,
}

unsafe extern "C" {
    #[link_name = "bootstrap.declarations::insert"]
    fn insert(catalog: &mut Catalog, name: Bytes, value: Address) -> Insertion;
    #[link_name = "bootstrap.declarations::insert_unique"]
    fn insert_unique(catalog: &mut Catalog, name: Bytes, value: Address) -> UniqueInsertion;
    #[link_name = "bootstrap.declarations::find"]
    fn find(catalog: &Catalog, name: Bytes) -> Address;
    #[link_name = "bootstrap.declarations::entry"]
    fn entry(node: Address) -> Entry;
    #[link_name = "bootstrap.declarations::seal"]
    fn seal(catalog: &mut Catalog) -> bool;
    #[link_name = "bootstrap.declarations::ordered_entry"]
    fn ordered_entry(ordered: Address, index: u64) -> Entry;
    #[link_name = "bootstrap.declarations::release"]
    fn release(catalog: &Catalog, drop_value: unsafe extern "C" fn(Address));
    #[link_name = "bootstrap.declarations::find_compiled"]
    fn find_compiled(imports: &Catalog, exports: &Catalog, name: Bytes) -> Address;
    #[link_name = "bootstrap.declarations::resolve_imports"]
    fn resolve(catalog: &Catalog, name: Bytes, module: Bytes, imports: NameRows,
        visible: unsafe extern "C" fn(Address) -> u32) -> Resolution;
}

pub(crate) struct Directory<T> {
    catalog: Catalog,
    values: PhantomData<Box<T>>,
}

// The borrowed rows and values follow the same shared/exclusive ownership as T.
unsafe impl<T: Send> Send for Directory<T> {}
unsafe impl<T: Sync> Sync for Directory<T> {}

impl<T> Default for Directory<T> {
    fn default() -> Self {
        Self { catalog: Catalog::default(), values: PhantomData }
    }
}

unsafe extern "C" fn drop_value<T>(value: Address) {
    drop(unsafe { Box::from_raw(value.cast::<T>()) });
}

impl<T> Drop for Directory<T> {
    fn drop(&mut self) {
        unsafe { release(&self.catalog, drop_value::<T>) };
    }
}

impl<T> Directory<T> {
    pub(crate) fn catalog(&self) -> &Catalog { &self.catalog }

    pub(crate) unsafe fn catalog_address(directory: *mut Self) -> *mut Catalog {
        unsafe { &raw mut (*directory).catalog }
    }

    pub(crate) fn insert(&mut self, name: &str, value: T) {
        let value = Box::into_raw(Box::new(value)).cast();
        let inserted = unsafe { insert(&mut self.catalog, Bytes::new(name), value) };
        if inserted.success == 0 { std::process::abort(); }
        if !inserted.replaced.is_null() {
            unsafe { drop_value::<T>(inserted.replaced) };
        }
    }

    pub(crate) fn contains_key(&self, name: &str) -> bool {
        !unsafe { find(&self.catalog, Bytes::new(name)) }.is_null()
    }

    pub(crate) fn get(&self, name: &str) -> Option<&T> {
        self.get_key_value(name).map(|(_, value)| value)
    }

    pub(crate) fn get_key_value(&self, name: &str) -> Option<(&str, &T)> {
        let node = unsafe { find(&self.catalog, Bytes::new(name)) };
        if node.is_null() { return None; }
        let row = unsafe { entry(node) };
        Some(unsafe { (row.name.text(), &*row.value.cast::<T>()) })
    }

    pub(crate) fn compiled<'a>(&'a self, exports: &'a Self, name: &str) -> Option<&'a T> {
        let value = unsafe { find_compiled(&self.catalog, &exports.catalog, Bytes::new(name)) };
        unsafe { value.cast::<T>().as_ref() }
    }

    pub(crate) fn publish(mut self) -> OrderedDirectory<T> {
        if !unsafe { seal(&mut self.catalog) } { std::process::abort(); }
        OrderedDirectory(self)
    }
}

pub(crate) struct OrderedDirectory<T>(Directory<T>);

impl<T> Deref for OrderedDirectory<T> {
    type Target = Directory<T>;

    fn deref(&self) -> &Directory<T> { &self.0 }
}

impl<T> OrderedDirectory<T> {
    pub(crate) fn catalog(&self) -> &Catalog { &self.0.catalog }

    pub(crate) fn len(&self) -> usize { self.catalog.count as usize }

    pub(crate) fn is_empty(&self) -> bool { self.catalog.count == 0 }

    pub(crate) fn iter(&self) -> Iter<'_, T> {
        Iter { ordered: self.catalog.ordered, indices: 0..self.catalog.count, values: PhantomData }
    }

    pub(crate) unsafe fn ordered(&self, index: u64) -> (&str, &T) {
        let row = unsafe { ordered_entry(self.catalog.ordered, index) };
        unsafe { (row.name.text(), &*row.value.cast::<T>()) }
    }

    pub(crate) fn keys(&self) -> impl Iterator<Item = &str> {
        self.iter().map(|(name, _)| name)
    }

    pub(crate) fn values(&self) -> impl Iterator<Item = &T> {
        self.iter().map(|(_, value)| value)
    }

    pub(crate) fn values_mut(&mut self) -> impl Iterator<Item = &mut T> {
        let ordered = self.catalog.ordered;
        (0..self.catalog.count).map(move |index| {
            let row = unsafe { ordered_entry(ordered, index) };
            unsafe { &mut *row.value.cast::<T>() }
        })
    }
}

impl<T, K: AsRef<str> + ?Sized> Index<&K> for Directory<T> {
    type Output = T;

    fn index(&self, name: &K) -> &T {
        self.get(name.as_ref()).expect("no entry found for key")
    }
}

pub(crate) struct Iter<'a, T> {
    ordered: Address,
    indices: std::ops::Range<u64>,
    values: PhantomData<&'a T>,
}

impl<'a, T> Iterator for Iter<'a, T> {
    type Item = (&'a str, &'a T);

    fn next(&mut self) -> Option<Self::Item> {
        let row = unsafe { ordered_entry(self.ordered, self.indices.next()?) };
        Some(unsafe { (row.name.text(), &*row.value.cast::<T>()) })
    }
}

impl<'a, T> IntoIterator for &'a OrderedDirectory<T> {
    type Item = (&'a str, &'a T);
    type IntoIter = Iter<'a, T>;

    fn into_iter(self) -> Self::IntoIter { self.iter() }
}

pub(crate) trait Visibility {
    fn is_public(&self) -> bool;
}

impl Visibility for Arc<Definition> {
    fn is_public(&self) -> bool { self.public }
}

impl<T> Visibility for (T, crate::ast::Source, String, Imports) {
    fn is_public(&self) -> bool { self.1.path.extension().is_some_and(|extension| extension == "h") }
}

pub(crate) unsafe extern "C" fn import_name(imports: *const c_void, index: u64) -> Bytes {
    Bytes::new(unsafe { &*imports.cast::<String>().add(index as usize) })
}

unsafe extern "C" fn visible<T: Visibility>(value: Address) -> u32 {
    u32::from(unsafe { &*value.cast::<T>() }.is_public())
}

#[repr(C)]
pub(crate) struct ResolutionCatalog<'a> {
    catalog: &'a Catalog,
    visible: unsafe extern "C" fn(Address) -> u32,
}

impl<T: Visibility> Directory<T> {
    pub(crate) fn resolution_catalog(&self) -> ResolutionCatalog<'_> {
        ResolutionCatalog { catalog: &self.catalog, visible: visible::<T> }
    }

    fn resolve_name(&self, name: &str, module: &str, imports: &Imports) -> Resolution {
        let directory = self.resolution_catalog();
        unsafe { resolve(directory.catalog, Bytes::new(name), Bytes::new(module), imports.view(), directory.visible) }
    }

    pub(super) fn resolve_entry(&self, name: &str, module: &str, imports: &Imports) -> Option<(&str, &T)> {
        let found = self.resolve_name(name, module, imports);
        (found.count == 1).then(|| unsafe { (found.name.text(), &*found.declaration.cast::<T>()) })
    }

    pub(crate) fn resolve(&self, name: &str, module: &str, imports: &Imports) -> NameResolution {
        let result = self.resolve_name(name, module, imports);
        match result.count {
            0 => NameResolution::Missing,
            1 => NameResolution::Unique(unsafe { result.name.text() }.to_owned()),
            _ => NameResolution::Ambiguous,
        }
    }
}

pub(crate) fn domain_symbol(name: &str, target: crate::ast::Target) -> String {
    unsafe extern "C" {
        #[link_name = "bootstrap.names::write_domain_symbol"]
        fn write(name: Bytes, cpu: u32, output: *mut u8);
    }
    let length = name.len() + "#domaingpu".len();
    let mut symbol = Vec::with_capacity(length);
    unsafe {
        write(Bytes::new(name), u32::from(target == crate::ast::Target::Cpu), symbol.as_mut_ptr());
        symbol.set_len(length);
        String::from_utf8_unchecked(symbol)
    }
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
            imports: contract_table(object.imports().iter().map(|imp| unsafe {
                (imp.name.as_str(), imp.contract.as_bytes().to_vec())
            })),
            exports: contract_table(object.symbols().iter().map(|sym| unsafe {
                (sym.name.as_str(), sym.contract.as_bytes().to_vec())
            })),
        }
    }
}

pub(crate) type CompiledProviders = OrderedDirectory<Imported>;

impl OrderedDirectory<Imported> {
    pub(crate) fn new<'a>(objects: impl IntoIterator<Item = &'a Object>) -> codec::Result<Self> {
        let mut imports = Directory::default();
        for object in objects { imports.object(object)?; }
        Ok(imports.publish())
    }

    pub(crate) fn inputs(inputs: &[object::Input]) -> codec::Result<Self> {
        let mut imports = Directory::default();
        for input in inputs {
            match input {
                object::Input::Object(object) => imports.object(object)?,
                object::Input::Library(library) => {
                    for interface in library.interfaces() { imports.interface(interface?)?; }
                }
            }
        }
        Ok(imports.publish())
    }

    pub(crate) fn interfaces(interfaces: Vec<CompiledInterface>) -> codec::Result<Self> {
        let mut imports = Directory::default();
        for interface in interfaces { imports.interface(interface)?; }
        Ok(imports.publish())
    }
}

impl Directory<Imported> {
    fn interface(&mut self, CompiledInterface { name, kind, definitions }: CompiledInterface) -> codec::Result<()> {
        let Kind::Module { interface: header, requirements, .. } = kind else {
            return Err(format!("{name} 不是独立模块产物").into());
        };
        self.insert_provider(&name, Imported {
            interface: ModuleInterface { header, requirements },
            definitions: Arc::new(PublishedContracts::ready(ContractDefinitions::new(BTreeMap::new(), definitions))),
        })
    }

    pub(crate) fn object(&mut self, object: &Object) -> codec::Result<()> {
        let Some(interface) = object.module_interface() else {
            return Err(format!("{} 不是独立模块产物", object.name()).into());
        };
        self.insert_provider(object.name(), Imported {
            interface: ModuleInterface {
                header: Arc::from(interface),
                requirements: Arc::new(object.module_requirements()),
            },
            definitions: Arc::new(PublishedContracts::ready(ContractDefinitions::from_object(object))),
        })
    }

    pub(crate) fn insert_provider(&mut self, name: &str, provider: Imported) -> codec::Result<()> {
        let pointer = Box::into_raw(Box::new(provider)).cast();
        match unsafe { insert_unique(&mut self.catalog, Bytes::new(name), pointer) } {
            UniqueInsertion::Added => Ok(()),
            UniqueInsertion::Duplicate => {
                unsafe { drop_value::<Imported>(pointer); }
                Err(format!("模块有多个提供者 {name}").into())
            }
            UniqueInsertion::AllocationFailed => std::process::abort(),
        }
    }
}
