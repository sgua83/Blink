//! 编译完成的 Windows x64 COFF 目标文件与纯 B 对象存储薄句柄；机器码、重定位及运行库依赖在编译阶段确定。
use crate::file_bytes::FileBytes;
use std::{collections::BTreeMap, ffi::c_void, ops::{Deref, Range}, path::Path, ptr::{self, NonNull}, slice, sync::Arc};

const FORMAT: u32 = 95;
pub(crate) type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Clone, Copy)]
pub(crate) enum ReadMode {
    Full,
    Link { stack: bool },
}

impl ReadMode {
    fn restore_code(self) -> u32 {
        match self {
            Self::Full => 0,
            Self::Link { stack: false } => 1,
            Self::Link { stack: true } => 2,
        }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct BindingBytes {
    pub(crate) bytes: *const u8,
    pub(crate) length: usize,
}

impl BindingBytes {
    pub(crate) const EMPTY: Self = Self { bytes: ptr::null(), length: 0 };
    pub(crate) fn from_slice(bytes: &[u8]) -> Self { Self { bytes: bytes.as_ptr(), length: bytes.len() } }
    pub(crate) fn from_str(text: &str) -> Self { Self::from_slice(text.as_bytes()) }
    pub(crate) unsafe fn as_bytes<'a>(self) -> &'a [u8] {
        if self.length == 0 { &[] } else { unsafe { slice::from_raw_parts(self.bytes, self.length) } }
    }
    pub(crate) unsafe fn as_str<'a>(self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(self.as_bytes()) }
    }
}

#[repr(transparent)]
#[derive(Clone, Copy)]
pub(crate) struct CoffError(u32);

impl CoffError {
    pub(crate) fn check(self) -> Result<()> { check_object_error(0, self.0) }
}

#[repr(C)]
pub(crate) struct NativeArchiveStatus {
    archive: u32,
    imports: u32,
    coff: CoffError,
}

impl NativeArchiveStatus {
    pub(crate) fn check(self) -> Result<()> {
        self.coff.check()?;
        check_object_error(6, self.imports)?;
        check_object_error(5, self.archive)
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct CoffBuildInputs {
    bytes: BindingBytes,
    present: u64,
    error: u32,
}

impl CoffBuildInputs {
    /// The record must come from this same unchanged artifact.
    pub(crate) unsafe fn input(self, _artifact: &[u8]) -> Result<Option<&[u8]>> {
        check_object_error(1, self.error)?;
        Ok((self.present != 0).then(|| unsafe { self.bytes.as_bytes() }))
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct RestoreError {
    group: u32,
    code: u32,
    invalid_utf8: BindingBytes,
}

impl RestoreError {
    fn check(self, contract_error: Option<Box<dyn std::error::Error>>, member: BindingBytes) -> Result<bool> {
        let result = match self.group {
            0 => return Ok(true),
            8 => Err(std::str::from_utf8(unsafe { self.invalid_utf8.as_bytes() }).unwrap_err().into()),
            9 => Err(contract_error.unwrap()),
            10 => Err(std::io::Error::from_raw_os_error(self.code as i32).into()),
            11 => return Ok(false),
            12 => return Err("静态库目录未指向对象成员".into()),
            13 => return Err(format!("静态库成员 {} 不是独立模块", unsafe { member.as_str() }).into()),
            group => check_object_error(group, self.code),
        };
        if let Err(error) = result {
            if member.length != 0 {
                return Err(format!("静态库成员 {}：{error}", unsafe { member.as_str() }).into());
            }
            return Err(error);
        }
        Ok(true)
    }
}

fn check_object_error(group: u32, code: u32) -> Result<()> {
    if code == 0 {
        return Ok(());
    }
    if group == 3 && code == 1 {
        return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "failed to fill whole buffer").into());
    }
    let mut buf = [0u8; 256];
    let len = unsafe { format_object_error(group, code, buf.as_mut_ptr(), buf.len()) };
    Err(unsafe { std::str::from_utf8_unchecked(&buf[..len]) }.to_owned().into())
}

fn check_archive_read(bytes: &[u8], result: ArchiveReadResult) -> Result<()> {
    if result.error == 0 {
        return Ok(());
    }
    if result.error == 11 && result.invalid_name.length > 0 {
        let range = result.invalid_name.start..result.invalid_name.start + result.invalid_name.length;
        return Err(std::str::from_utf8(&bytes[range]).unwrap_err().into());
    }
    let mut buf = [0u8; 256];
    let len = unsafe { format_archive_read_error(result, buf.as_mut_ptr(), buf.len()) };
    Err(unsafe { std::str::from_utf8_unchecked(&buf[..len]) }.to_owned().into())
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjSymbol {
    pub(crate) name: BindingBytes,
    pub(crate) contract: BindingBytes,
    pub(crate) section: u64,
    pub(crate) value: u32,
    pub(crate) function: u32,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjImport {
    pub(crate) name: BindingBytes,
    pub(crate) contract: BindingBytes,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjRequirement {
    pub(crate) name: BindingBytes,
    pub(crate) kind: u64,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjHeaderView {
    pub(crate) kind: u32, // 0 = Application, 1 = Library, 2 = Module
    pub(crate) has_archive: u32,
    pub(crate) name: BindingBytes,
    pub(crate) interface: BindingBytes,
    pub(crate) requirements: *const ObjRequirement,
    pub(crate) requirement_count: u64,
    pub(crate) symbols: *const ObjSymbol,
    pub(crate) symbol_count: u64,
    pub(crate) imports: *const ObjImport,
    pub(crate) import_count: u64,
    pub(crate) section_count: u64,
    pub(crate) archive_bytes: BindingBytes,
    pub(crate) layouts: *const c_void,
    pub(crate) layout_count: u64,
}

#[repr(C)]
struct ObjectCoffEncoded {
    bytes: FileBytes,
    metadata_error: u32,
    coff_error: CoffError,
    conflict: BindingBytes,
}

#[repr(C)]
struct ReadRange { bytes: BindingBytes, error: u32 }

#[repr(C)]
struct ReuseName { name: BindingBytes, defined: u64 }

#[repr(C)]
struct ReusePrepared {
    state: *mut c_void,
    import_rows: *const ReuseName,
    import_count: usize,
    error: RestoreError,
}

#[repr(C)]
struct DecodedContract { ok: u32, reserved: u32, bytes: *const u8, length: u64 }

#[repr(C)]
struct RestoredObjectHandle { object: *mut c_void, error: RestoreError, failed_member: BindingBytes }

#[repr(C)]
struct RestoredObjectBatch {
    handles: *mut *mut c_void,
    count: usize,
    error: RestoreError,
    archive_read: ArchiveReadResult,
    failed_member: BindingBytes,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveRange { start: usize, length: usize }

#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadResult { error: u32, at: usize, invalid_name: ArchiveRange }

#[repr(C)]
struct ArchiveLoad { library: *mut c_void, read: ArchiveReadResult }

type DecodeContractFn = unsafe extern "C" fn(*mut c_void, BindingBytes, u32) -> DecodedContract;
type ReleaseContractFn = unsafe extern "C" fn(*mut c_void, *const u8, u64);

unsafe extern "C" {
    #[link_name = "bootstrap.object_store::object_store_destroy"]
    fn object_store_destroy(obj: *mut c_void);
    #[link_name = "bootstrap.object_store::object_store_header"]
    fn object_store_header(obj: *mut c_void) -> ObjHeaderView;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.object_store::object_store_attach_entry_archive"]
    fn object_store_attach_entry_archive(
        obj: *mut c_void, bytes: BindingBytes, runtime: u32,
        packed_exports: *mut c_void, packed_length: u64, export_count: u64,
    );
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.object_store::release_entry_archive_exports"]
    fn release_entry_archive_exports(packed_exports: *mut c_void);
    #[link_name = "bootstrap.object_encode::object_store_encode_coff"]
    fn object_store_encode_coff(
        obj: *mut c_void, format: u64, build_bytes: BindingBytes, has_build: u32,
    ) -> ObjectCoffEncoded;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.object_encode::object_store_with_coff_plan"]
    fn object_store_with_coff_plan(
        obj: *mut c_void, context: *mut c_void, consume: unsafe extern "C" fn(*mut c_void, *const c_void),
    ) -> CoffError;
    #[link_name = "bootstrap.native_import::format_object_error"]
    fn format_object_error(group: u32, code: u32, out: *mut u8, cap: usize) -> usize;
    #[link_name = "bootstrap.native_import::format_archive_read_error"]
    fn format_archive_read_error(result: ArchiveReadResult, out: *mut u8, cap: usize) -> usize;
    #[link_name = "blink.windows.coff::headers"]
    fn read_headers(input: BindingBytes) -> ReadRange;
    #[link_name = "blink.windows.coff::build_inputs"]
    fn read_build_inputs(input: BindingBytes, headers: BindingBytes) -> CoffBuildInputs;
    #[link_name = "bootstrap.object_read::begin_reuse_inputs"]
    fn begin_reuse_inputs(input: BindingBytes, headers: BindingBytes, format: u64) -> ReusePrepared;
    #[link_name = "bootstrap.object_read::release_reuse_inputs"]
    fn release_reuse_inputs(state: *mut c_void);
    #[link_name = "bootstrap.object_restore::object_store_restore"]
    fn object_store_restore(
        input: BindingBytes, headers: BindingBytes, native_name: BindingBytes, reuse_state: *mut c_void,
        format: u64, mode: u32, is_native: u32, contract_ctx: *mut c_void,
        decode_contract: Option<DecodeContractFn>, release_contract: Option<ReleaseContractFn>,
    ) -> RestoredObjectHandle;
    #[link_name = "bootstrap.object_restore::object_store_restore_interfaces"]
    fn object_store_restore_interfaces(
        input: BindingBytes, format: u64, contract_ctx: *mut c_void,
        decode_contract: Option<DecodeContractFn>, release_contract: Option<ReleaseContractFn>,
    ) -> RestoredObjectBatch;
    #[link_name = "bootstrap.object_restore::object_store_restore_library"]
    fn object_store_restore_library(
        library: *mut c_void, input: BindingBytes, format: u64, is_native: u32, mode: u32,
        contract_ctx: *mut c_void, decode_contract: Option<DecodeContractFn>, release_contract: Option<ReleaseContractFn>,
    ) -> RestoredObjectBatch;
    #[link_name = "bootstrap.object_restore::object_store_extract_library_member"]
    fn object_store_extract_library_member(
        library: *mut c_void, input: BindingBytes, symbol: BindingBytes, format: u64, is_native: u32, mode: u32,
        contract_ctx: *mut c_void, decode_contract: Option<DecodeContractFn>, release_contract: Option<ReleaseContractFn>,
    ) -> RestoredObjectHandle;
    #[link_name = "bootstrap.object_restore::release_restored_batch"]
    fn release_restored_batch(handles: *mut *mut c_void);
    #[link_name = "bootstrap.archive::has_signature"]
    fn archive_has_signature(bytes: *const u8, length: usize) -> bool;
    #[link_name = "bootstrap.archive::load"]
    fn archive_load(bytes: *const u8, length: usize, recognized: bool) -> ArchiveLoad;
    #[link_name = "bootstrap.archive::library_destroy"]
    fn library_destroy(library: *mut c_void);
}

unsafe extern "C" fn decode_contract_cb(
    ctx: *mut c_void, raw: BindingBytes, same_producer: u32,
) -> DecodedContract {
    let error_slot = unsafe { &mut *ctx.cast::<Option<Box<dyn std::error::Error>>>() };
    match crate::codec::contracts::compiled_function::read_function_contract(
        unsafe { raw.as_bytes() }, same_producer != 0,
    ) {
        Ok(bytes) if bytes.is_empty() => DecodedContract { ok: 1, reserved: 0, bytes: ptr::null(), length: 0 },
        Ok(bytes) => {
            let boxed = bytes.into_boxed_slice();
            let len = boxed.len();
            DecodedContract { ok: 1, reserved: 0, bytes: Box::into_raw(boxed) as *const u8, length: len as u64 }
        }
        Err(error) => {
            *error_slot = Some(error);
            DecodedContract { ok: 0, reserved: 0, bytes: ptr::null(), length: 0 }
        }
    }
}

unsafe extern "C" fn release_contract_cb(_ctx: *mut c_void, raw_ptr: *const u8, len: u64) {
    if !raw_ptr.is_null() {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(raw_ptr.cast_mut(), len as usize)) });
    }
}

fn finish_restored(
    out: RestoredObjectHandle, contract_error: Option<Box<dyn std::error::Error>>, backing: Option<ObjectBytes>,
) -> Result<Option<Object>> {
    if !out.error.check(contract_error, out.failed_member)? {
        return Ok(None);
    }
    let handle = NonNull::new(out.object).expect("B object_store_restore returned null");
    Ok(Some(unsafe { Object::from_handle(handle, backing) }))
}

fn finish_batch(
    bytes: &[u8], batch: RestoredObjectBatch, contract_error: Option<Box<dyn std::error::Error>>, backing: Option<&ObjectBytes>,
) -> Result<Vec<Object>> {
    check_archive_read(bytes, batch.archive_read)?;
    batch.error.check(contract_error, batch.failed_member)?;
    let handles = if batch.count == 0 { &[] } else { unsafe { slice::from_raw_parts(batch.handles, batch.count) } };
    let objects = handles.iter().map(|&raw| {
        let handle = NonNull::new(raw).expect("B batch restore returned null");
        unsafe { Object::from_handle(handle, backing.cloned()) }
    }).collect();
    unsafe { release_restored_batch(batch.handles); }
    Ok(objects)
}

fn restore_object(
    bytes: &[u8], headers: Option<&[u8]>, reuse_state: *mut c_void, mode: u32, backing: Option<ObjectBytes>,
) -> Result<Option<Object>> {
    let mut contract_error: Option<Box<dyn std::error::Error>> = None;
    let out = unsafe {
        object_store_restore(
            BindingBytes::from_slice(bytes),
            headers.map_or(BindingBytes::EMPTY, BindingBytes::from_slice),
            BindingBytes::EMPTY, reuse_state, u64::from(FORMAT), mode, 0,
            ptr::from_mut(&mut contract_error).cast(),
            Some(decode_contract_cb), Some(release_contract_cb),
        )
    };
    finish_restored(out, contract_error, backing)
}

struct OwnedReuse(ReusePrepared);
impl Drop for OwnedReuse {
    fn drop(&mut self) { unsafe { release_reuse_inputs(self.0.state); } }
}

pub(crate) struct ReuseInputs<'a> {
    reuse: OwnedReuse,
    reader: ObjectReader<'a, ObjectBytes>,
}

impl<'a> ReuseInputs<'a> {
    pub(crate) fn imports(&self) -> impl Iterator<Item = &'a str> + '_ {
        (0..self.reuse.0.import_count).map(|index| unsafe { (*self.reuse.0.import_rows.add(index)).name.as_str() })
    }

    pub(crate) fn restore(self) -> Result<Option<Object>> {
        restore_object(
            self.reader.bytes.as_ref(), Some(self.reader.headers),
            self.reuse.0.state, 0, Some(self.reader.bytes.clone()),
        )
    }
}

/// 同一COFF包络的借用视图；构建调用先消费输入记录，命中后才消费代码ABI。
pub(crate) struct ObjectReader<'a, Input: ?Sized = [u8]> {
    bytes: &'a Input,
    headers: &'a [u8],
}

impl<'a, Input: AsRef<[u8]> + ?Sized> ObjectReader<'a, Input> {
    pub(crate) fn new(bytes: &'a Input) -> Result<Self> {
        let headers = unsafe { read_headers(BindingBytes::from_slice(bytes.as_ref())) };
        check_object_error(1, headers.error)?;
        Ok(Self { bytes, headers: unsafe { headers.bytes.as_bytes() } })
    }

    pub(crate) fn build_inputs(&self) -> Result<Option<&'a [u8]>> {
        let bytes = self.bytes.as_ref();
        let input = unsafe { read_build_inputs(BindingBytes::from_slice(bytes), BindingBytes::from_slice(self.headers)) };
        unsafe { input.input(bytes) }
    }
}

impl<'a> ObjectReader<'a, ObjectBytes> {
    /// 借用判等所需的名称，等采用后再恢复完整对象。
    pub(crate) fn reuse_inputs(self) -> Result<ReuseInputs<'a>> {
        let reuse = OwnedReuse(unsafe {
            begin_reuse_inputs(
                BindingBytes::from_slice(self.bytes.as_ref()),
                BindingBytes::from_slice(self.headers),
                u64::from(FORMAT),
            )
        });
        reuse.0.error.check(None, BindingBytes::EMPTY)?;
        Ok(ReuseInputs { reuse, reader: self })
    }
}

#[cfg(feature = "compiler")]
#[repr(C)]
pub(crate) struct EntryArchive {
    bytes: *mut u8,
    length: usize,
    error: u32,
    exports: *mut u8,
    exports_length: u64,
    export_count: u64,
}

#[cfg(feature = "compiler")]
impl Drop for EntryArchive {
    fn drop(&mut self) {
        if !self.bytes.is_null() {
            drop(unsafe { FileBytes::from_heap(self.bytes, self.length) });
        }
        unsafe { release_entry_archive_exports(self.exports.cast()); }
    }
}

/// Execution participation carried by a compiled module's public interface.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub(crate) enum Requirement {
    #[default]
    Invocation,
    Domain,
    Host,
}

/// B-owned compiled object container. All sections, relocations, symbols, imports,
/// stack frames, section code layouts, and archive/resource metadata live inside `bootstrap.object_store::ObjectStore`.
pub struct Object {
    handle: NonNull<c_void>,
    backing: Option<ObjectBytes>,
}

// B stores only owned heap/arena memory and immutable slices backed by `backing`.
// Exclusive mutation requires `&mut Self`.
unsafe impl Send for Object {}
unsafe impl Sync for Object {}

impl Drop for Object {
    fn drop(&mut self) {
        unsafe { object_store_destroy(self.handle.as_ptr()); }
    }
}

impl Object {
    pub(crate) unsafe fn from_handle(handle: NonNull<c_void>, backing: Option<ObjectBytes>) -> Self {
        Self { handle, backing }
    }

    pub(crate) fn handle(&self) -> *mut c_void { self.handle.as_ptr() }

    pub(crate) fn header(&self) -> ObjHeaderView {
        unsafe { object_store_header(self.handle.as_ptr()) }
    }

    pub fn name(&self) -> &str {
        unsafe { self.header().name.as_str() }
    }

    pub(crate) fn is_module(&self) -> bool { self.header().kind == 2 }

    pub(crate) fn module_interface(&self) -> Option<&str> {
        let hdr = self.header();
        (hdr.kind == 2).then(|| unsafe { hdr.interface.as_str() })
    }

    pub(crate) fn module_requirements(&self) -> BTreeMap<String, Requirement> {
        let hdr = self.header();
        let mut out = BTreeMap::new();
        if hdr.requirement_count == 0 { return out; }
        let rows = unsafe { slice::from_raw_parts(hdr.requirements, hdr.requirement_count as usize) };
        for row in rows {
            let kind = match row.kind {
                0 => Requirement::Invocation,
                1 => Requirement::Domain,
                _ => Requirement::Host,
            };
            out.insert(unsafe { row.name.as_str() }.to_owned(), kind);
        }
        out
    }

    pub(crate) fn symbols(&self) -> &[ObjSymbol] {
        let hdr = self.header();
        if hdr.symbol_count == 0 { &[] } else { unsafe { slice::from_raw_parts(hdr.symbols, hdr.symbol_count as usize) } }
    }

    pub(crate) fn imports(&self) -> &[ObjImport] {
        let hdr = self.header();
        if hdr.import_count == 0 { &[] } else { unsafe { slice::from_raw_parts(hdr.imports, hdr.import_count as usize) } }
    }

    pub(crate) fn import_names(&self) -> impl Iterator<Item = &str> + '_ {
        self.imports().iter().map(|imp| unsafe { imp.name.as_str() })
    }

    pub(crate) fn archive_bytes(&self) -> Option<ObjectBytes> {
        let hdr = self.header();
        if hdr.has_archive == 0 { return None; }
        let backing = self.backing.as_ref()?;
        if hdr.archive_bytes.length == 0 {
            return Some(backing.slice(0..0));
        }
        let start = hdr.archive_bytes.bytes.addr() - backing.as_ptr().addr();
        Some(backing.slice(start..start + hdr.archive_bytes.length))
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn attach_archive(&mut self, mut archive: EntryArchive, runtime: bool) -> Result<()> {
        let bytes = unsafe { FileBytes::from_heap(std::mem::replace(&mut archive.bytes, ptr::null_mut()), archive.length) };
        check_object_error(5, archive.error)?;
        let exports = std::mem::replace(&mut archive.exports, ptr::null_mut());
        unsafe {
            object_store_attach_entry_archive(
                self.handle.as_ptr(), BindingBytes::from_slice(&bytes), u32::from(runtime),
                exports.cast(), archive.exports_length, archive.export_count,
            );
        }
        self.backing = Some(ObjectBytes::captured(bytes));
        Ok(())
    }

    pub fn stack_report(&self, budget: Option<u64>) -> String {
        stack::report(self, budget, crate::resource::RUNTIME_LIBRARY)
    }

    pub fn write(&self, path: &Path) -> Result<()> {
        if let Some(parent) = path.parent() {
            crate::file_bytes::create_dir_all(parent)?;
        }
        crate::file_bytes::write(path, &self.coff_bytes()?)?;
        Ok(())
    }

    fn encode_coff(&self, build: Option<&[u8]>) -> Result<Vec<u8>> {
        let build_bytes = build.map_or(BindingBytes::EMPTY, BindingBytes::from_slice);
        let encoded = unsafe {
            object_store_encode_coff(self.handle(), u64::from(FORMAT), build_bytes, u32::from(build.is_some()))
        };
        if encoded.metadata_error == 4 {
            let name = unsafe { encoded.conflict.as_str() };
            return Err(format!("对象内模块接口冲突 {name}").into());
        }
        check_object_error(4, encoded.metadata_error)?;
        encoded.coff_error.check()?;
        Ok(encoded.bytes.to_vec())
    }

    pub(crate) fn coff_bytes(&self) -> Result<Vec<u8>> { self.encode_coff(None) }

    pub fn read(path: &Path) -> Result<Self> {
        let bytes = ObjectBytes::read(path)?;
        Ok(restore_object(&bytes, None, ptr::null_mut(), 0, Some(bytes.clone()))?.unwrap())
    }

    pub(crate) fn build_bytes(&self, inputs: &[u8]) -> Result<Vec<u8>> { self.encode_coff(Some(inputs)) }
}

#[cfg(feature = "compiler")]
pub use facts::{CodeSelection, code_facts, code_facts_with_observations, source_facts};

#[cfg(feature = "compiler")]
impl Object {
    /// Captures original generated code ranges as independent material, without compiling code.
    pub fn code_observations(&self) -> Result<Vec<u8>> {
        facts::capture(self)
    }
}

#[cfg(feature = "compiler")]
mod facts {
    use super::*;
    use crate::native::ArtifactSink;

    #[derive(Clone, Copy, Debug)]
    pub enum CodeSelection<'a> {
        CodeSections,
        /// The original COFF section number, starting at one.
        Section(usize),
        /// An exact, defined function symbol; aliases do not determine a new function end.
        Function(&'a str),
    }

    #[repr(u32)]
    enum QueryTargetKind { CodeSections, Section, Function }

    #[repr(C)]
    struct QueryTarget { name: BindingBytes, number: usize, kind: QueryTargetKind }

    #[repr(C)]
    struct QueryRange { start: usize, end: usize, source: u32 }

    #[repr(C)]
    struct QueryInput {
        artifact: BindingBytes,
        material: BindingBytes,
        context: *mut c_void,
        decode: unsafe extern "C" fn(*mut c_void, usize, usize, BindingBytes, ArtifactSink) -> bool,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Issue { Ready, Message, Physical, Instruction, Source, Utf8 }

    #[repr(C)]
    struct QueryResult {
        source: crate::native::material::SavedSourceError,
        format: u32,
        status: Issue,
    }

    #[repr(C)]
    struct ObservationOutput {
        bytes: FileBytes,
        diagnostic: FileBytes,
        error: QueryResult,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.coff_observation::write_coff_report"]
        fn write_report(input: QueryInput, range: QueryRange, target: QueryTarget) -> ObservationOutput;
        #[link_name = "bootstrap.coff_observation::write_coff_observations"]
        fn write_coff_observations(plan: *const c_void, layouts: *const c_void, layout_count: u64) -> ObservationOutput;
    }

    impl QueryResult {
        fn result(self, diagnostic: FileBytes, error: Option<Box<dyn std::error::Error>>) -> Result<()> {
            match self.status {
                Issue::Ready => Ok(()),
                Issue::Message => Err(std::str::from_utf8(&diagnostic)?.to_owned().into()),
                Issue::Physical => check_object_error(1, self.format),
                Issue::Instruction => Err(error.unwrap()),
                Issue::Source => unsafe { self.source.check("COFF observation working memory allocation failed") },
                Issue::Utf8 => Err(unsafe { self.source.utf8_error() }),
            }
        }
    }

    unsafe extern "C" fn decode_instructions(
        context: *mut c_void, section: usize, start: usize, raw: BindingBytes, output: ArtifactSink,
    ) -> bool {
        let error = unsafe { &mut *context.cast::<Option<Box<dyn std::error::Error>>>() };
        match crate::native::append_instructions(unsafe { raw.as_bytes() }, start as u64, output) {
            Ok(()) => true,
            Err(decoded) => {
                *error = Some(format!("COFF section {}: {}", section + 1, crate::native::DecodeError {
                    offset: start + decoded.offset, ip: decoded.ip, reason: decoded.reason,
                }).into());
                false
            }
        }
    }

    /// Inspects original physical COFF records without source, compilation, loading, or execution.
    pub fn code_facts(bytes: &[u8], selection: CodeSelection<'_>) -> Result<String> {
        query(bytes, selection, None, None)
    }

    /// Reads explicitly supplied producer material and verifies it against the physical object.
    pub fn code_facts_with_observations(bytes: &[u8], selection: CodeSelection<'_>, material: &[u8]) -> Result<String> {
        query(bytes, selection, Some(material), None)
    }

    /// Queries all original source records intersecting a section-relative byte range.
    pub fn source_facts(bytes: &[u8], selection: CodeSelection<'_>, range: Range<usize>, material: Option<&[u8]>) -> Result<String> {
        query(bytes, selection, material, Some(range))
    }

    fn query(bytes: &[u8], selection: CodeSelection<'_>, material: Option<&[u8]>, range: Option<Range<usize>>) -> Result<String> {
        let target = match selection {
            CodeSelection::CodeSections => QueryTarget { name: BindingBytes::EMPTY, number: 0, kind: QueryTargetKind::CodeSections },
            CodeSelection::Section(number) => QueryTarget { name: BindingBytes::EMPTY, number, kind: QueryTargetKind::Section },
            CodeSelection::Function(name) => QueryTarget { name: BindingBytes::from_str(name), number: 0, kind: QueryTargetKind::Function },
        };
        let mut decode_error: Option<Box<dyn std::error::Error>> = None;
        let input = QueryInput {
            artifact: BindingBytes::from_slice(bytes),
            material: material.map_or(BindingBytes::EMPTY, BindingBytes::from_slice),
            context: ptr::from_mut(&mut decode_error).cast(),
            decode: decode_instructions,
        };
        let range = range.map_or(QueryRange { start: 0, end: 0, source: 0 },
            |range| QueryRange { start: range.start, end: range.end, source: 1 });
        let output = unsafe { write_report(input, range, target) };
        output.error.result(output.diagnostic, decode_error)?;
        Ok(std::str::from_utf8(&output.bytes)?.to_owned())
    }

    struct CaptureCtx {
        layouts: *const c_void,
        layout_count: u64,
        result: Option<Result<Vec<u8>>>,
    }

    unsafe extern "C" fn capture_plan_cb(ctx: *mut c_void, plan: *const c_void) {
        let state = unsafe { &mut *ctx.cast::<CaptureCtx>() };
        let output = unsafe { write_coff_observations(plan, state.layouts, state.layout_count) };
        state.result = Some(output.error.result(output.diagnostic, None).map(|()| output.bytes.to_vec()));
    }

    pub(super) fn capture(object: &Object) -> Result<Vec<u8>> {
        let hdr = object.header();
        let mut ctx = CaptureCtx { layouts: hdr.layouts, layout_count: hdr.layout_count, result: None };
        unsafe { object_store_with_coff_plan(object.handle(), ptr::from_mut(&mut ctx).cast(), capture_plan_cb) }.check()?;
        ctx.result.unwrap()
    }
}

pub(crate) mod stack {
    use super::{BindingBytes, Object};
    use crate::{file_bytes::FileBytes, linker::CombineIssue};
    use std::ffi::c_void;

    #[repr(C)]
    struct Report {
        name: BindingBytes, budget: u64, reserve: u64, has_budget: u32, has_reserve: u32,
        runtime: u32, runtime_library: BindingBytes,
    }

    #[repr(C)]
    struct StackReportOutput { bytes: FileBytes, issue: CombineIssue }

    unsafe extern "C" {
        #[link_name = "bootstrap.object_link::object_store_stack_report"]
        fn object_store_stack_report(
            obj: *mut c_void, budget: u64, has_budget: u32, runtime_library: BindingBytes,
        ) -> StackReportOutput;
        #[link_name = "bootstrap.object_link::object_store_selected_stack_report"]
        fn object_store_selected_stack_report(product: *mut c_void, report: Report) -> StackReportOutput;
    }

    pub(crate) fn report(object: &Object, budget: Option<u64>, runtime_library: &str) -> String {
        let output = unsafe {
            object_store_stack_report(
                object.handle(), budget.unwrap_or(0), u32::from(budget.is_some()),
                BindingBytes::from_str(runtime_library),
            )
        };
        unsafe { std::str::from_utf8_unchecked(&output.bytes) }.to_owned()
    }

    pub(crate) fn report_selected(
        product: *mut c_void, name: &str, budget: Option<u64>, reserve: Option<u64>, runtime: bool,
    ) -> crate::linker::Result<String> {
        let req = Report {
            name: BindingBytes::from_str(name),
            budget: budget.unwrap_or(0),
            reserve: reserve.unwrap_or(0),
            has_budget: budget.is_some().into(),
            has_reserve: reserve.is_some().into(),
            runtime: runtime.into(),
            runtime_library: BindingBytes::EMPTY,
        };
        let output = unsafe { object_store_selected_stack_report(product, req) };
        output.issue.result()?;
        Ok(unsafe { std::str::from_utf8_unchecked(&output.bytes) }.to_owned())
    }
}

#[cfg(feature = "compiler")]
pub(crate) use emission::{BuildIdentity, build_emitted};

#[cfg(feature = "compiler")]
mod emission {
    use super::*;
    use crate::native::NativeCode;

    pub(crate) enum BuildIdentity<'a> {
        Application,
        Module {
            interface: &'a str,
            requirements: &'a BTreeMap<String, Requirement>,
            exports: &'a crate::module::ContractTable,
        },
        Library {
            prefix: &'a str,
            header: &'a str,
            binding: &'a str,
        },
    }

    pub(crate) struct BuiltObject {
        pub(crate) object: Object,
        pub(crate) factory_entries: *const c_void,
        pub(crate) factory_entry_count: u64,
    }

    #[repr(C)]
    struct NativeCodeEntry {
        name: BindingBytes,
        code: *mut c_void,
    }

    #[repr(C)]
    struct NativeBuildRequest {
        entries: *const NativeCodeEntry,
        entry_count: u64,
        factory_count: u64,
        application: u32,
        add_defined_symbols: u32,
        import_names: *const BindingBytes,
        import_contracts: *const BindingBytes,
        import_count: u64,
        export_names: *const BindingBytes,
        export_contracts: *const BindingBytes,
        export_count: u64,
        prefix: BindingBytes,
        runtime: BindingBytes,
    }

    #[repr(u32)]
    #[expect(dead_code, reason = "B emitter produces these statuses")]
    enum EmitObjectStatus { Ready = 0, FunctionEndOverflow = 1, MissingFunction = 2 }

    #[repr(C)]
    struct ObjectBuildIdentity {
        kind: u32,
        reserved: u32,
        name: BindingBytes,
        interface: BindingBytes,
        prefix: BindingBytes,
        header: BindingBytes,
        binding: BindingBytes,
        requirements: *const ObjRequirement,
        requirement_count: u64,
    }

    #[repr(C)]
    struct EmittedObjectBuild {
        object: *mut c_void,
        status: EmitObjectStatus,
        stack_bytes: u32,
        missing_function: BindingBytes,
        factory_entries: *const c_void,
        factory_entry_count: u64,
        _section_layouts: *const c_void,
        _section_count: u64,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.native_code_bridge::object_build_from_native_codes"]
        fn object_build_from_native_codes(
            req: NativeBuildRequest,
            identity: ObjectBuildIdentity,
        ) -> EmittedObjectBuild;
    }

    pub(crate) fn build_emitted(
        name: &str,
        identity: BuildIdentity<'_>,
        native: Option<(String, NativeCode)>,
        defined: Vec<(String, NativeCode)>,
        factory_entry_count: usize,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
    ) -> Result<BuiltObject> {
        let application = u32::from(native.is_some());
        let mut all = Vec::with_capacity(usize::from(native.is_some()) + defined.len());
        if let Some(entry) = native { all.push(entry); }
        all.extend(defined);

        let entries: Vec<NativeCodeEntry> = all.iter()
            .map(|(fname, code)| NativeCodeEntry { name: BindingBytes::from_str(fname), code: code.handle() })
            .collect();
        let import_names: Vec<BindingBytes> = imports.keys().map(|s| BindingBytes::from_str(s)).collect();
        let import_contracts: Vec<BindingBytes> = imports.values().map(|v| BindingBytes::from_slice(v)).collect();

        let mut req_rows = Vec::new();
        let mut export_names = Vec::new();
        let mut export_contracts = Vec::new();
        let (kind_code, interface, lib_prefix, lib_header, lib_binding, add_defined_symbols) = match identity {
            BuildIdentity::Application => (0, "", "", "", "", 0),
            BuildIdentity::Library { prefix, header, binding } => (1, "", prefix, header, binding, 1),
            BuildIdentity::Module { interface, requirements, exports } => {
                for (rname, rkind) in requirements {
                    req_rows.push(ObjRequirement { name: BindingBytes::from_str(rname), kind: *rkind as u64 });
                }
                for (ename, contract) in exports.iter() {
                    export_names.push(BindingBytes::from_str(ename));
                    export_contracts.push(BindingBytes::from_slice(contract.get().unwrap()));
                }
                (2, interface, "", "", "", 0)
            }
        };

        let req = NativeBuildRequest {
            entries: entries.as_ptr(),
            entry_count: entries.len() as u64,
            factory_count: factory_entry_count as u64,
            application,
            add_defined_symbols,
            import_names: import_names.as_ptr(),
            import_contracts: import_contracts.as_ptr(),
            import_count: import_names.len() as u64,
            export_names: export_names.as_ptr(),
            export_contracts: export_contracts.as_ptr(),
            export_count: export_names.len() as u64,
            prefix: BindingBytes::from_str(prefix),
            runtime: BindingBytes::from_str(crate::resource::RUNTIME_LIBRARY),
        };
        let build_id = ObjectBuildIdentity {
            kind: kind_code,
            reserved: 0,
            name: BindingBytes::from_str(name),
            interface: BindingBytes::from_str(interface),
            prefix: BindingBytes::from_str(lib_prefix),
            header: BindingBytes::from_str(lib_header),
            binding: BindingBytes::from_str(lib_binding),
            requirements: req_rows.as_ptr(),
            requirement_count: req_rows.len() as u64,
        };

        let built = unsafe { object_build_from_native_codes(req, build_id) };
        match built.status {
            EmitObjectStatus::Ready => {}
            EmitObjectStatus::FunctionEndOverflow => return Err(u32::try_from(u64::MAX).unwrap_err().into()),
            EmitObjectStatus::MissingFunction => {
                let text = unsafe { built.missing_function.as_str() };
                return Err(format!("缺少模块函数接口 {text}").into());
            }
        }
        let handle = NonNull::new(built.object).expect("B object_build_emitted returned null");
        Ok(BuiltObject {
            object: unsafe { Object::from_handle(handle, None) },
            factory_entries: built.factory_entries,
            factory_entry_count: built.factory_entry_count,
        })
    }
}

pub enum Input {
    Object(Object),
    Library(Library),
}

impl Input {
    pub fn read(path: &Path) -> Result<Self> {
        ObjectBytes::read(path)?.decode_input(ReadMode::Full, Self::Object, Self::Library)
    }

    /// 编译导入已有模块接口；不重编库成员。
    pub fn objects(self) -> Result<Vec<Object>> {
        match self {
            Self::Object(object) => Ok(vec![object]),
            Self::Library(library) => library.restore_all(0, true),
        }
    }
}

/// The compiled declarations and contracts consumed by source compilation.
pub struct CompiledInterface(pub(crate) Object);

impl CompiledInterface {
    /// Reads source-facing interfaces in the original COFF input order.
    pub fn read(path: &Path) -> Result<Vec<Self>> {
        let bytes = FileBytes::read_path(path)?;
        let mut contract_error: Option<Box<dyn std::error::Error>> = None;
        let batch = unsafe {
            object_store_restore_interfaces(
                BindingBytes::from_slice(&bytes), u64::from(FORMAT),
                ptr::from_mut(&mut contract_error).cast(),
                Some(decode_contract_cb), Some(release_contract_cb),
            )
        };
        Ok(finish_batch(&bytes, batch, contract_error, None)?.into_iter().map(Self).collect())
    }
}

// The original snapshot owns storage. Each consumer holds the range it reads.
#[derive(Clone)]
pub(crate) struct ObjectBytes {
    storage: Arc<FileBytes>,
    range: Range<usize>,
}

impl ObjectBytes {
    pub(crate) fn read(path: &Path) -> Result<Self> {
        Ok(Self::captured(FileBytes::read_path(path)?))
    }

    pub(crate) fn read_optional(path: &Path) -> std::io::Result<Option<Self>> {
        FileBytes::read_optional_path(path).map(|bytes| bytes.map(Self::captured))
    }

    pub(crate) fn captured(bytes: FileBytes) -> Self {
        let range = 0..bytes.len();
        Self { storage: Arc::new(bytes), range }
    }

    pub(crate) fn decode_input<Output>(
        self,
        mode: ReadMode,
        object: impl FnOnce(Object) -> Output,
        library: impl FnOnce(Library) -> Output,
    ) -> Result<Output> {
        if unsafe { archive_has_signature(self.as_ptr(), self.len()) } {
            Ok(library(Library::decode(self, false)?))
        } else {
            let restored = restore_object(&self, None, ptr::null_mut(), mode.restore_code(), Some(self.clone()))?.unwrap();
            Ok(object(restored))
        }
    }

    fn slice(&self, range: Range<usize>) -> Self {
        let start = self.range.start;
        Self { storage: self.storage.clone(), range: start + range.start..start + range.end }
    }
}

impl Deref for ObjectBytes {
    type Target = [u8];
    fn deref(&self) -> &[u8] { &self.storage[self.range.clone()] }
}

impl AsRef<[u8]> for ObjectBytes {
    fn as_ref(&self) -> &[u8] { self }
}

pub struct Library {
    directory: NonNull<c_void>,
    bytes: ObjectBytes,
    native: bool,
}

// The compiler moves this unique directory into its native worker. B keeps
// only CRT allocations and immutable input ranges; mutation requires &mut Self.
unsafe impl Send for Library {}
impl Drop for Library {
    fn drop(&mut self) { unsafe { library_destroy(self.directory.as_ptr()); } }
}

impl Library {
    pub(crate) fn native(bytes: ObjectBytes) -> Result<Self> {
        Self::decode(bytes, true)
    }

    fn decode(bytes: ObjectBytes, native: bool) -> Result<Self> {
        let result = unsafe { archive_load(bytes.as_ptr(), bytes.len(), !native) };
        check_archive_read(&bytes, result.read)?;
        let directory = unsafe { NonNull::new_unchecked(result.library) };
        Ok(Self { directory, bytes, native })
    }

    fn restore_all(&self, mode: u32, keep_backing: bool) -> Result<Vec<Object>> {
        let mut contract_error: Option<Box<dyn std::error::Error>> = None;
        let batch = unsafe {
            object_store_restore_library(
                self.directory.as_ptr(), BindingBytes::from_slice(&self.bytes),
                u64::from(FORMAT), u32::from(self.native), mode,
                ptr::from_mut(&mut contract_error).cast(),
                Some(decode_contract_cb), Some(release_contract_cb),
            )
        };
        finish_batch(&self.bytes, batch, contract_error, keep_backing.then_some(&self.bytes))
    }

    pub(crate) fn interfaces(&self) -> impl Iterator<Item = Result<CompiledInterface>> + '_ {
        match self.restore_all(3, false) {
            Ok(objects) => objects.into_iter().map(|obj| Ok(CompiledInterface(obj))).collect::<Vec<_>>().into_iter(),
            Err(error) => vec![Err(error)].into_iter(),
        }
    }

    pub(crate) fn extract(&mut self, symbol: &str, stack_output: bool) -> Result<Option<Object>> {
        let mode = ReadMode::Link { stack: stack_output }.restore_code();
        let mut contract_error: Option<Box<dyn std::error::Error>> = None;
        let out = unsafe {
            object_store_extract_library_member(
                self.directory.as_ptr(), BindingBytes::from_slice(&self.bytes), BindingBytes::from_str(symbol),
                u64::from(FORMAT), u32::from(self.native), mode,
                ptr::from_mut(&mut contract_error).cast(),
                Some(decode_contract_cb), Some(release_contract_cb),
            )
        };
        finish_restored(out, contract_error, Some(self.bytes.clone()))
    }
}

#[repr(u32)]
#[expect(dead_code, reason = "B archive writer produces these outcomes")]
enum ArchivePathKind {
    Output = 0,
    Message = 1,
    ReadIo = 2,
    InvalidUtf8 = 3,
}

#[repr(C)]
struct ArchivePathOutcome {
    kind: ArchivePathKind,
    open_status: u32,
    write: crate::file_bytes::HostWriteResult,
    read_kind: u32,
    read_code: u32,
    message: FileBytes,
    member_name: FileBytes,
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_import::write_archive_paths"]
    fn write_archive_paths(
        input: *const crate::file_bytes::UnitSpan,
        count: usize,
        output: crate::file_bytes::UnitSpan,
        format: u64,
        runtime: BindingBytes,
        native: u32,
    ) -> ArchivePathOutcome;
}

fn file_archive(inputs: &[impl AsRef<Path>], output: &Path, native: bool) -> Result<()> {
    use crate::file_bytes::{UnitSpan, host_path};

    let inputs = inputs.iter().map(|path| host_path(path.as_ref())).collect::<std::io::Result<Vec<_>>>()?;
    let paths = inputs.iter().map(|units| UnitSpan::terminated(units)).collect::<Vec<_>>();
    let output = host_path(output)?;
    let runtime = BindingBytes::from_str(crate::resource::RUNTIME_LIBRARY);
    let outcome = unsafe {
        write_archive_paths(
            paths.as_ptr(), paths.len(), UnitSpan::terminated(&output),
            u64::from(FORMAT), runtime, u32::from(native),
        )
    };
    match outcome.kind {
        ArchivePathKind::Output => Ok(outcome.write.into_result()?),
        ArchivePathKind::Message => Err(unsafe { std::str::from_utf8_unchecked(&outcome.message) }.to_owned().into()),
        ArchivePathKind::ReadIo => Err(crate::file_bytes::artifact_read_error(
            outcome.open_status, outcome.read_kind, outcome.read_code,
        ).into()),
        ArchivePathKind::InvalidUtf8 => {
            let err = std::str::from_utf8(&outcome.message).unwrap_err();
            if outcome.member_name.is_empty() {
                Err(err.into())
            } else {
                let member = unsafe { std::str::from_utf8_unchecked(&outcome.member_name) };
                Err(format!("静态库成员 {member}：{err}").into())
            }
        }
    }
}

/// 将已编译模块保存为标准 COFF 静态库；原对象字节保持。
pub fn archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    file_archive(inputs, path, false)
}

/// Publish the compiled modules and native import members for static host linking.
pub fn host_archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    file_archive(inputs, path, true)
}
