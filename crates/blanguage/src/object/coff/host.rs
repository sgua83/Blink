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
    #[link_name = "bootstrap.object_read::host_symbol_view"]
    fn host_symbol_view(symbols: *const c_void) -> HostSymbolView;
    #[link_name = "bootstrap.object_read::host_release_symbols"]
    fn host_release_symbols(symbols: *mut c_void);
    #[link_name = "bootstrap.object_read::read_host_archive"]
    fn read_host_archive(input: ReadBytes, headers: ReadBytes, format: u64, runtime: BindingBytes,
        sink: HostArchiveSink<'_>) -> HostArchiveStatus;
}

#[repr(C)]
struct HostArchiveSink<'a> {
    names: *mut c_void,
    section_name: ValidateObjectName,
    symbol_name: ValidateSymbolName,
    context: *mut c_void,
    import_context: *mut c_void,
    emit_import: EmitImport<'a>,
    whole: unsafe extern "C" fn(*mut c_void, *mut c_void, HostBuildSection, bool),
    group: unsafe extern "C" fn(*mut c_void, HostCoffMember) -> bool,
}

#[repr(C)]
struct HostArchiveStatus { scan: ArchiveExportScan, object: ObjectReadError, build: HostBuildError }

struct HostMemberSink<'a, 'output> {
    input: &'a [u8],
    name: &'a str,
    output: &'output mut Vec<HostMember<'a>>,
    error: Result<()>,
}

unsafe extern "C" fn emit_whole(
    context: *mut c_void, symbols: *mut c_void, build: HostBuildSection, has_build: bool,
) {
    let sink = unsafe { &mut *context.cast::<HostMemberSink<'_, '_>>() };
    sink.output.push(HostMember {
        name: Cow::Borrowed(sink.name),
        bytes: Cow::Borrowed(sink.input),
        build: has_build.then_some(build),
        symbols: unsafe { HostSymbols::from_native(symbols) },
    });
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

pub(super) fn append<'a>(
    bytes: &'a [u8], headers: &[u8], name: &'a str,
    imports: &mut Vec<ImportKey<'a>>, members: &mut Vec<HostMember<'a>>,
) -> Result<bool> {
    let mut invalid = None::<std::str::Utf8Error>;
    let mut sink = HostMemberSink { input: bytes, name, output: members, error: Ok(()) };
    let status = unsafe {
        read_host_archive(
            ReadBytes::new(bytes), ReadBytes::new(headers), u64::from(FORMAT),
            BindingBytes::new(crate::resource::RUNTIME_LIBRARY.as_bytes()),
            HostArchiveSink {
                names: std::ptr::from_mut(&mut invalid).cast(),
                section_name: validate_object_name, symbol_name: validate_symbol_name,
                context: std::ptr::from_mut(&mut sink).cast(),
                import_context: std::ptr::from_mut(imports).cast(), emit_import: collect_import,
                whole: emit_whole, group: emit_member,
            },
        )
    };
    status.scan.format_error.check()?;
    if let Some(error) = invalid { return Err(error.into()); }
    status.object.check()?;
    let module = status.scan.module()?;
    match status.build {
        HostBuildError::None => (),
        HostBuildError::Truncated => ReadError::Truncated.check()?,
        HostBuildError::Placement => return Err("宿主模块的构建记录不在原COFF元数据区".into()),
    }
    sink.error?;
    Ok(module)
}
