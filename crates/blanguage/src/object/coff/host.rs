//! Host-member object buffers and the native symbol storage they retain.
use super::*;
use std::marker::PhantomData;
use std::ptr::NonNull;

#[repr(C)]
struct HostGroupSpan { rows: *const c_void, count: usize }
impl HostGroupSpan {
    unsafe fn borrowed<'a, T>(self) -> &'a [T] {
        if self.count == 0 { &[] }
        else { unsafe { std::slice::from_raw_parts(self.rows.cast(), self.count) } }
    }
}

#[repr(C)]
struct HostSymbolView {
    external: HostGroupSpan,
    anchors: HostGroupSpan,
}
impl HostSymbolView {
    unsafe fn definitions<'a>(self) -> (&'a [BindingDefinition], &'a [BindingDefinition]) {
        unsafe { (self.external.borrowed(), self.anchors.borrowed()) }
    }
}

#[repr(C)]
struct HostPlainExports { symbols: *mut c_void, error: ObjectReadError }

#[repr(C)]
struct HostGroupCreate { groups: *mut c_void, error: ObjectReadError }

#[repr(C)]
struct HostCoffMember {
    sections: *mut CoffSectionView,
    section_count: usize,
    bound_count: usize,
    symbols: *mut c_void,
    namespace: BindingBytes,
    ordinal: usize,
}

pub(in crate::object) struct HostSymbols<'a>(NonNull<c_void>, PhantomData<&'a [u8]>);

impl<'a> HostSymbols<'a> {
    pub(super) fn read(rows: &[ObjectSection], symbols: &[ObjectSymbol<'a>]) -> Result<Option<Self>> {
        let exports = unsafe {
            host_plain_exports(
                ObjectRows::new(rows), ObjectSymbols { values: symbols.as_ptr(), count: symbols.len() },
            )
        };
        exports.error.check()?;
        Ok(unsafe { Self::from_native(exports.symbols) })
    }

    /// The owner is transferred from B and its external names borrow the input for 'a.
    unsafe fn from_native(symbols: *mut c_void) -> Option<Self> {
        NonNull::new(symbols).map(|owner| Self(owner, PhantomData))
    }

    pub(in crate::object) fn names(&self) -> impl Iterator<Item = &str> {
        let (external, anchors) = unsafe { host_symbol_view(self.0.as_ptr()).definitions() };
        external.iter().chain(anchors).map(|definition| unsafe {
            validated_text(ReadBytes { bytes: definition.name.bytes, length: definition.name.length })
        })
    }
}

impl Drop for HostSymbols<'_> {
    fn drop(&mut self) {
        unsafe { host_release_symbols(self.0.as_ptr()); }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_read::host_plain_exports"]
    fn host_plain_exports(rows: ObjectRows, symbols: ObjectSymbols<'_>) -> HostPlainExports;
    #[link_name = "bootstrap.object_read::host_symbol_view"]
    fn host_symbol_view(symbols: *const c_void) -> HostSymbolView;
    #[link_name = "bootstrap.object_read::host_release_symbols"]
    fn host_release_symbols(symbols: *mut c_void);
    #[link_name = "bootstrap.object_read::host_group_create"]
    fn host_group_create(rows: ObjectRows, definitions: *const SectionDefinition, needs_body: bool) -> HostGroupCreate;
    #[link_name = "bootstrap.object_read::host_group_destroy"]
    fn host_group_destroy(groups: *mut c_void);
    #[link_name = "bootstrap.object_read::host_group_append"]
    fn host_group_append(groups: *mut c_void, section: usize, offset: usize, kind: u32, target: ObjectTarget<'_>);
    #[link_name = "bootstrap.object_read::host_group_emit"]
    fn host_group_emit(
        groups: *mut c_void, input: ReadBytes, headers: ReadBytes, symbols: ObjectSymbols<'_>,
        build: *const HostBuildSection, runtime: BindingBytes, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, HostCoffMember) -> bool,
    ) -> ObjectReadError;
}

struct HostMemberSink<'a, 'output> {
    name: &'output str,
    output: &'output mut Vec<HostMember<'a>>,
    error: Result<()>,
}

unsafe extern "C" fn emit_member(context: *mut c_void, member: HostCoffMember) -> bool {
    let sink = unsafe { &mut *context.cast::<HostMemberSink<'_, '_>>() };
    let name = unsafe { validated_text(ReadBytes { bytes: member.namespace.bytes, length: member.namespace.length }) };
    let (external, anchors) = unsafe { host_symbol_view(member.symbols).definitions() };
    let code = encode_coff(
        name, member.sections, member.section_count, member.bound_count, None::<std::iter::Empty<CoffSectionView>>,
        external.len() + anchors.len(), external.iter().chain(anchors).copied(), None, None, owned_output,
    );
    match code {
        Ok(code) => {
            sink.output.push(HostMember {
                name: Cow::Owned(format!("{}.{}.obj", sink.name, member.ordinal)),
                bytes: Cow::Owned(code),
                build: None,
                symbols: unsafe { HostSymbols::from_native(member.symbols) },
            });
            true
        }
        Err(error) => {
            sink.error = Err(error);
            false
        }
    }
}

pub(super) struct Groups<'rows> {
    storage: NonNull<c_void>,
    _raw: &'rows [ObjectSection],
}

impl Drop for Groups<'_> {
    fn drop(&mut self) {
        unsafe { host_group_destroy(self.storage.as_ptr()); }
    }
}

impl<'rows> Groups<'rows> {
    pub(super) fn new(
        raw: &'rows [ObjectSection], definitions: &[SectionDefinition], needs_body: bool,
    ) -> Result<Option<Self>> {
        let plan = unsafe { host_group_create(ObjectRows::new(raw), definitions.as_ptr(), needs_body) };
        plan.error.check()?;
        Ok(NonNull::new(plan.groups).map(|storage| Self { storage, _raw: raw }))
    }

    pub(super) fn relocation(&mut self, section: usize, offset: usize, kind: u16, target: ObjectTarget<'_>) {
        unsafe { host_group_append(self.storage.as_ptr(), section, offset, u32::from(kind), target); }
    }

    pub(super) fn encode_into<'a>(
        self, bytes: &[u8], headers: &[u8], symbols: &[ObjectSymbol<'a>],
        build: Option<&HostBuildSection>, name: &str, output: &mut Vec<HostMember<'a>>,
    ) -> Result<()> {
        let mut sink = HostMemberSink { name, output, error: Ok(()) };
        unsafe {
            host_group_emit(
                self.storage.as_ptr(), ReadBytes::new(bytes), ReadBytes::new(headers),
                ObjectSymbols { values: symbols.as_ptr(), count: symbols.len() },
                build.map_or(std::ptr::null(), std::ptr::from_ref),
                BindingBytes::new(crate::resource::RUNTIME_LIBRARY.as_bytes()),
                std::ptr::from_mut(&mut sink).cast(), emit_member,
            )
        }.check()?;
        sink.error
    }
}
