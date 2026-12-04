//! The B catalog holds the keys, ordering, and owning locations of native values.
use crate::{frontend::{Definition, NameResolution}, names::{Bytes, Imports, NameRows}};
use std::{ffi::c_void, marker::PhantomData, ops::{Deref, Index}, sync::Arc};

#[repr(C)]
struct InterfaceTypeCursor {
    next: u64,
    matches: u32,
}

#[repr(u32)]
#[expect(dead_code, reason = "returned by the Blink signature producer")]
enum InterfaceTypeNeed { Result, Parameter, Match, Mismatch }

#[repr(C)]
struct InterfaceTypeStep {
    cursor: InterfaceTypeCursor,
    need: InterfaceTypeNeed,
}

unsafe extern "C" {
    #[link_name = "bootstrap.signatures::interface_type_step"]
    fn interface_type_step(cursor: InterfaceTypeCursor, declared: u64, implemented: u64,
        matches: u32) -> InterfaceTypeStep;
}

impl crate::World {
    pub(crate) async fn check_interface_types(&self, definition: &Definition,
        bindings: &Arc<crate::generics::Bindings>,
    ) -> crate::Result<()> {
        let Some(declaration) = &definition.interface_declaration else { return Ok(()); };
        let implementation = &definition.function;
        let interface = &self.modules[&definition.module].interface;
        let declared = declaration.params();
        let implemented = implementation.params();
        let bind = async |ty: &crate::syntax::Type, source: &crate::Source,
                          span: crate::ast::Span| -> crate::Result<crate::ast::TypeName> {
            let context = (source, definition.module.as_str(), &definition.imports);
            let name = unsafe { self.call(bindings.type_name(self, ty, context, span)).await }?;
            unsafe { self.call(self.type_reference(&name, source, span, context.1, context.2)).await }
        };
        let mut cursor = InterfaceTypeCursor { next: 0, matches: 0 };
        let mut matches = 0;
        loop {
            let position = cursor.next;
            let step = unsafe { interface_type_step(cursor, declared.len() as u64, implemented.len() as u64, matches) };
            cursor = step.cursor;
            let (left, left_span, right, right_span) = match step.need {
                InterfaceTypeNeed::Result => (
                    declaration.result(), declaration.span(), implementation.result(), implementation.span(),
                ),
                InterfaceTypeNeed::Parameter => {
                    let left = declared.at((position - 1) as usize);
                    let right = implemented.at((position - 1) as usize);
                    (left.ty(), left.span(), right.ty(), right.span())
                }
                InterfaceTypeNeed::Match => return Ok(()),
                InterfaceTypeNeed::Mismatch => return definition.source.fail(
                    implementation.span(), "B028",
                    format!("{} 的实际类型或函数值合同与 .h 不一致", implementation.name()),
                ),
            };
            let left = unsafe { self.call(bind(&left, &interface.source, left_span)).await }?;
            let right = unsafe { self.call(bind(&right, &definition.source, right_span)).await }?;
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

#[repr(C)]
struct Resolution {
    name: Bytes,
    count: u64,
}

unsafe extern "C" {
    #[link_name = "bootstrap.declarations::insert"]
    fn insert(catalog: &mut Catalog, name: Bytes, value: Address) -> Insertion;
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

    pub(super) unsafe fn catalog_address(directory: *mut Self) -> *mut Catalog {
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

    pub(crate) fn resolve(&self, name: &str, module: &str, imports: &Imports) -> NameResolution {
        let directory = self.resolution_catalog();
        let result = unsafe {
            resolve(directory.catalog, Bytes::new(name), Bytes::new(module), imports.view(), directory.visible)
        };
        match result.count {
            0 => NameResolution::Missing,
            1 => NameResolution::Unique(unsafe { result.name.text() }.to_owned()),
            _ => NameResolution::Ambiguous,
        }
    }
}
