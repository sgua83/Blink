//! COFF 节、符号与 AMD64 重定位；Blink 元数据不替代标准重定位表。
use super::*;
use std::{collections::BTreeMap, ffi::c_void, ptr, slice, sync::Arc};
const FORMAT: u32 = 95;

#[repr(u32)]
#[derive(Clone, Copy)]
pub(crate) enum CoffError {
    None, SectionCount, SectionSize, Offset, RelocationCount, SymbolCount, Strings,
    BindingSectionCount, BindingRelocationOffset, Allocation,
}

#[repr(C)]
pub(crate) struct CoffEncoded {
    pub(crate) bytes: crate::file_bytes::FileBytes,
    pub(crate) error: CoffError,
}

#[repr(u32)]
#[expect(dead_code, reason = "B metadata encoder produces these errors")]
enum MetadataError { None, Count, Field, SectionSize, Conflict, Allocation }

#[repr(C)]
struct ObjectCoffEncoded {
    bytes: crate::file_bytes::FileBytes,
    metadata_error: MetadataError,
    coff_error: CoffError,
    conflict: BindingBytes,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_encode::object_store_encode_coff"]
    fn object_store_encode_coff(
        obj: *mut c_void, format: u64, build_bytes: BindingBytes, has_build: u32,
    ) -> ObjectCoffEncoded;
    #[link_name = "bootstrap.object_encode::object_store_with_coff_plan"]
    fn object_store_with_coff_plan(
        obj: *mut c_void, context: *mut c_void, consume: unsafe extern "C" fn(*mut c_void, *const c_void),
    ) -> CoffError;
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(super) struct ReadBytes { bytes: *const u8, length: usize }
impl ReadBytes {
    pub(super) fn new(bytes: &[u8]) -> Self { Self { bytes: bytes.as_ptr(), length: bytes.len() } }
    unsafe fn borrowed<'a>(self) -> &'a [u8] { unsafe { std::slice::from_raw_parts(self.bytes, self.length) } }
}
#[repr(u32)]
#[derive(Clone, Copy, Debug)]
enum ReadError { None = 0, Machine = 1, Truncated = 2, StringOffset = 4, Unterminated = 5, RelocationCount = 6, AuxiliaryCount = 7 }
impl ReadError {
    fn check(self) -> Result<()> {
        match self {
            Self::None => Ok(()),
            Self::Machine => Err("需要 Windows x64 COFF 目标文件".into()),
            Self::Truncated => Err("目标文件被截断".into()),
            Self::StringOffset => Err("COFF 字符串偏移错误".into()),
            Self::Unterminated => Err("COFF 符号缺少结尾".into()),
            Self::RelocationCount => Err("COFF 重定位数量错误".into()),
            Self::AuxiliaryCount => Err("COFF auxiliary records exceed the symbol table".into()),
        }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ReadRange { bytes: ReadBytes, error: ReadError }
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct ReadBuild { bytes: ReadBytes, present: u64, error: ReadError }
impl ReadBuild {
    /// The record must come from this same unchanged artifact.
    pub(crate) unsafe fn input(self, _artifact: &[u8]) -> Result<Option<&[u8]>> {
        self.error.check()?;
        Ok(if self.present == 0 { None } else { Some(unsafe { self.bytes.borrowed() }) })
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ReadSymbols { strings: ReadBytes, offset: usize, count: usize, error: ReadError }
impl Default for ReadSymbols {
    fn default() -> Self {
        Self { strings: ReadBytes::default(), offset: 0, count: 0, error: ReadError::None }
    }
}
unsafe extern "C" {
    #[link_name = "blink.windows.coff::headers"]
    fn read_headers(input: ReadBytes) -> ReadRange;
    #[link_name = "blink.windows.coff::build_inputs"]
    fn read_build_inputs(input: ReadBytes, headers: ReadBytes) -> ReadBuild;
    #[link_name = "blink.windows.coff::symbols"]
    fn read_symbols(input: ReadBytes) -> ReadSymbols;
}
#[repr(C)]
#[derive(Default)]
struct ObjectParts {
    metadata: ReadBytes,
    runtime: ReadBytes,
    build_section: usize,
}
#[repr(u32)]
#[derive(Clone, Copy, Debug)]
enum ObjectReadError {
    None, OwnerNumber, OwnerUnavailable, OwnerNotComdat, Selection, SectionUnavailable,
    DllLengthMissing, DllLengthEmpty, DllLengthDigit, DllLengthOverflow, DllLength,
    StackSection, StackPosition, StackNoLocation, StackRelocation, RelocationSymbol,
    MissingSectionDefinition, RelocationBounds, MetadataMissing, ExportContract, ExportSection, ImportContract,
    AssociationCycle, HostGroupAllocation, RestoreAllocation,
}
impl ObjectReadError {
    fn check(self) -> Result<()> {
        match self {
            Self::None => Ok(()),
            Self::OwnerNumber => Err("COFF关联节编号错误".into()),
            Self::OwnerUnavailable => Err("COFF关联节不可装载".into()),
            Self::OwnerNotComdat => Err("COFF关联所有者不是COMDAT节".into()),
            Self::Selection => Err("不支持的Blink COFF COMDAT选择".into()),
            Self::SectionUnavailable => Err("COFF 引用了不可装载的节".into()),
            Self::DllLengthMissing => Err("DLL 符号缺少长度".into()),
            Self::DllLengthEmpty => Err("cannot parse integer from empty string".into()),
            Self::DllLengthDigit => Err("invalid digit found in string".into()),
            Self::DllLengthOverflow => Err("number too large to fit in target type".into()),
            Self::DllLength => Err("DLL 符号长度错误".into()),
            Self::StackSection => Err("栈信息引用不可装载的节".into()),
            Self::StackPosition => Err("栈信息的函数位置无效或重复".into()),
            Self::StackNoLocation => Err("没有COFF位置的入口不能引用COFF调用".into()),
            Self::StackRelocation => Err("栈调用信息缺少对应的原生重定位".into()),
            Self::RelocationSymbol => Err("COFF 重定位符号越界".into()),
            Self::MissingSectionDefinition => Err("COFF COMDAT节缺少定义辅助记录".into()),
            Self::RelocationBounds => Err("COFF 重定位位置越界".into()),
            Self::MetadataMissing => Err("缺少 Blink 目标文件元数据".into()),
            Self::ExportContract => Err("导出符号缺少模块接口合同".into()),
            Self::ExportSection => Err("导出符号引用不可装载的节".into()),
            Self::ImportContract => Err("未定义符号缺少模块接口合同".into()),
            Self::AssociationCycle => Err("COFF关联节形成循环".into()),
            Self::HostGroupAllocation => Err("宿主分组工作区内存分配失败".into()),
            Self::RestoreAllocation => Err("COFF读回工作区内存分配失败".into()),
        }
    }
}

#[repr(C)]
struct ObjectScanStatus { invalid_utf8: ReadBytes, error: ReadError, complete: u32 }
#[repr(C)]
struct ReuseName { name: ReadBytes, defined: u64 }

#[repr(C)]
struct ReuseNames {
    rows: *const ReuseName,
    count: usize,
}

impl Drop for ReuseNames {
    fn drop(&mut self) {
        unsafe { release_reuse_names(self.rows) }
    }
}

#[repr(C)]
struct ReuseRead {
    names: ReuseNames,
    table: ReadSymbols,
    invalid_utf8: ReadBytes,
    metadata_error: MetadataReadError,
    object_error: ReadError,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_read::object_metadata_sections"]
    fn object_metadata_sections(input: ReadBytes, headers: ReadBytes, include_runtime: u32,
        parts: &mut ObjectParts, table: &mut ReadSymbols) -> ObjectScanStatus;
    #[link_name = "bootstrap.object_read::reuse_import_names"]
    fn reuse_import_names(input: ReadBytes, table: ReadSymbols, bindings: MetadataReadCursor,
        binding_count: u64) -> ReuseRead;
    #[link_name = "bootstrap.object_read::release_reuse_names"]
    fn release_reuse_names(rows: *const ReuseName);
}

fn check_invalid_utf8(bytes: ReadBytes) -> Result<()> {
    if !bytes.bytes.is_null() {
        return Err(std::str::from_utf8(unsafe { bytes.borrowed() }).unwrap_err().into());
    }
    Ok(())
}

#[repr(u32)]
enum ArchiveExportState { Other, Module, MissingMetadata, InvalidSection, Allocation }

#[repr(C)]
struct ArchiveExportScan {
    format_error: ReadError,
    metadata_error: MetadataReadError,
    state: ArchiveExportState,
}

impl ArchiveExportScan {
    fn module(self) -> Result<bool> {
        self.metadata_error.check()?;
        match self.state {
            ArchiveExportState::Module => Ok(true),
            ArchiveExportState::Other => Ok(false),
            ArchiveExportState::MissingMetadata => Err("缺少 Blink 目标文件元数据".into()),
            ArchiveExportState::InvalidSection => Err("导出符号引用不可装载的节".into()),
            ArchiveExportState::Allocation => Err("归档导出暂存内存分配失败".into()),
        }
    }
}

// One metadata cursor; B owns byte interpretation and decoded object rows.
#[repr(C)]
struct MetadataReadCursor { input: ReadBytes, position: usize }
#[repr(u32)]
#[derive(Clone, Copy)]
enum MetadataReadError { None, Word, Field, Version, Kind, Requirement, Coff, Call, ModuleTruncated, ModuleLength, ResourceFlag, StackAllocation }
impl MetadataReadError {
    fn check(self) -> Result<()> {
        match self {
            Self::None => Ok(()),
            Self::Word => Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "failed to fill whole buffer").into()),
            Self::Field => Err("目标文件被截断".into()),
            Self::Version => Err("不支持的 Blink 目标文件版本".into()),
            Self::Kind => Err("未知目标文件种类".into()),
            Self::Requirement => Err("未知的模块参与要求".into()),
            Self::Coff => Err("未知的栈代码位置种类".into()),
            Self::Call => Err("未知的栈调用引用种类".into()),
            Self::ModuleTruncated => Err("模块接口被截断".into()),
            Self::ModuleLength => Err("模块接口长度溢出".into()),
            Self::ResourceFlag => Err("模块布尔值编码错误".into()),
            Self::StackAllocation => Err("目标文件栈元数据内存分配失败".into()),
        }
    }
}
#[repr(u64)]
#[derive(Clone, Copy)]
enum ReadObjectKind { Application, Library, Module }
#[repr(u64)]
#[derive(Clone, Copy)]
enum ReadRequirementKind { Invocation, Domain, Host }
#[repr(C)]
#[derive(Clone, Copy)]
struct MetadataReadHeader {
    name: ReadBytes, kind: ReadObjectKind, interface: ReadBytes, prefix: ReadBytes, header: ReadBytes, binding: ReadBytes,
    requirements: u64, stack: u64, error: MetadataReadError,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct MetadataReadPrefix {
    header: MetadataReadHeader, requirements: ReadBytes, libraries: ReadBytes, exports: ReadBytes,
    resource: ReadBytes, binding_count: u64,
}
unsafe extern "C" {
    #[link_name = "bootstrap.object_read::read_metadata_prefix"]
    fn metadata_read_prefix(cursor: *mut MetadataReadCursor, format: u64) -> MetadataReadPrefix;
}

impl MetadataReadCursor {
    fn new(input: &[u8]) -> Self { Self { input: ReadBytes::new(input), position: 0 } }
}

pub(super) fn encode(o: &Object) -> Result<Vec<u8>> {
    encode_build(o, None)
}
pub(super) fn encode_build(o: &Object, build: Option<&[u8]>) -> Result<Vec<u8>> {
    let build_bytes = build.map_or(BindingBytes::EMPTY, BindingBytes::from_slice);
    let encoded = unsafe {
        object_store_encode_coff(o.handle(), u64::from(FORMAT), build_bytes, u32::from(build.is_some()))
    };
    match encoded.metadata_error {
        MetadataError::None => {}
        MetadataError::Count => return Err("对象元数据条目数量超过32位字段".into()),
        MetadataError::Field => return Err("对象元数据字段超过32位编码".into()),
        MetadataError::SectionSize => return Err("COFF元数据节超过32位长度字段".into()),
        MetadataError::Conflict => {
            let name = unsafe { encoded.conflict.as_str() };
            return Err(format!("对象内模块接口冲突 {name}").into());
        }
        MetadataError::Allocation => return Err("COFF对象元数据工作区内存分配失败".into()),
    }
    encoded.coff_error.check()?;
    Ok(encoded.bytes.to_vec())
}

#[cfg(feature = "compiler")]
fn with_object_plan<F: FnOnce(*const c_void) -> Result<Vec<u8>>>(object: &Object, finish: F) -> Result<Vec<u8>> {
    struct State<F> { finish: Option<F>, result: Option<Result<Vec<u8>>> }
    unsafe extern "C" fn consume<F: FnOnce(*const c_void) -> Result<Vec<u8>>>(ctx: *mut c_void, plan: *const c_void) {
        let state = unsafe { &mut *ctx.cast::<State<F>>() };
        state.result = Some((state.finish.take().unwrap())(plan));
    }
    let mut state = State { finish: Some(finish), result: None };
    unsafe {
        object_store_with_coff_plan(object.handle(), ptr::from_mut(&mut state).cast(), consume::<F>)
    }.check()?;
    state.result.unwrap()
}

impl CoffError {
    pub(crate) fn check(self) -> Result<()> {
        match self {
            CoffError::None => Ok(()),
            CoffError::SectionCount => Err("COFF节数量超过16位字段".into()),
            CoffError::SectionSize => Err("COFF节长度超过32位字段".into()),
            CoffError::Offset => Err("COFF文件偏移超过32位字段".into()),
            CoffError::RelocationCount => Err("COFF重定位数量超过32位字段".into()),
            CoffError::SymbolCount => Err("COFF符号数量超过32位字段".into()),
            CoffError::Strings => Err("COFF字符串表超过32位字段".into()),
            CoffError::BindingSectionCount => Err("COFF符号节号超过有符号16位字段".into()),
            CoffError::BindingRelocationOffset => Err("COFF重定位偏移超过32位字段".into()),
            CoffError::Allocation => Err("COFF写出工作区内存分配失败".into()),
        }
    }
}

pub(super) fn decode(b: &super::ObjectBytes, mode: ReadMode) -> Result<Object> {
    let reader = Reader::new(b)?;
    reader.restore(None, None, reader.symbol_table(ReadSymbols::default())?, mode)
}
struct Metadata<'a> {
    input: &'a [u8],
    prefix: MetadataReadPrefix,
    binding_start: usize,
}

impl<'a> Metadata<'a> {
    fn read(input: &'a [u8]) -> Result<Self> {
        let mut cursor = MetadataReadCursor::new(input);
        let prefix = unsafe { metadata_read_prefix(&mut cursor, u64::from(FORMAT)) };
        prefix.header.error.check()?;
        Ok(Self { input, prefix, binding_start: cursor.position })
    }

    fn bindings_cursor(&self) -> MetadataReadCursor {
        MetadataReadCursor { input: ReadBytes::new(self.input), position: self.binding_start }
    }
}

pub(crate) struct ReuseInputs<'a> {
    imports: ReuseNames,
    reader: Reader<'a, super::ObjectBytes>,
    metadata: Metadata<'a>,
    table: ReadSymbols,
    has_archive: bool,
}

impl<'a> ReuseInputs<'a> {
    pub(crate) fn imports(&self) -> impl Iterator<Item = &'a str> + '_ {
        // The validated names borrow the same COFF input as the reader.
        (0..self.imports.count).map(|index| unsafe { validated_text((*self.imports.rows.add(index)).name) })
    }

    pub(crate) fn restore(self) -> Result<Option<Object>> {
        drop(self.imports);
        let source = RestoreSource {
            input: ReadBytes::default(), headers: ReadBytes::default(), table: ReadSymbols::default(),
            native_name: ReadBytes::default(), reused_prefix: &raw const self.metadata.prefix,
            reused_cursor: MetadataReadCursor::new(&[]), format: u64::from(FORMAT),
            mode: RestoreMode::LibrariesOnly, has_archive: u32::from(self.has_archive),
        };
        let owned = OwnedRestoredObject(unsafe { restore_object(source) });
        owned.check()?;
        let libraries: Vec<String> = owned.libraries().iter().map(|name| unsafe { validated_text(*name) }.to_owned()).collect();
        for library in &libraries {
            let path = Path::new(library);
            if path.is_absolute() && !path.try_exists()? {
                return Ok(None);
            }
        }
        self.reader.restore(None, Some((self.metadata, libraries)), self.table, ReadMode::Full).map(Some)
    }
}

#[repr(u32)]
enum HostBuildError { None, Truncated, Placement }

/// 同一COFF包络的借用视图；构建调用先消费输入记录，命中后才消费代码ABI。
pub(crate) struct Reader<'a, Input: ?Sized = [u8]> {
    bytes: &'a Input,
    headers: &'a [u8],
}
impl<'a, Input: AsRef<[u8]> + ?Sized> Reader<'a, Input> {
    pub(crate) fn new(bytes: &'a Input) -> Result<Self> {
        let headers = unsafe { read_headers(ReadBytes::new(bytes.as_ref())) };
        headers.error.check()?;
        Ok(Self { bytes, headers: unsafe { headers.bytes.borrowed() } })
    }
    pub(crate) fn build_inputs(&self) -> Result<Option<&'a [u8]>> {
        let bytes = self.bytes.as_ref();
        let input = unsafe { read_build_inputs(ReadBytes::new(bytes), ReadBytes::new(self.headers)) };
        unsafe { input.input(bytes) }
    }
    fn metadata_sections(&self, include_runtime: bool) -> Result<(ObjectParts, ReadSymbols)> {
        let mut parts = ObjectParts::default();
        let mut table = ReadSymbols::default();
        let status = unsafe {
            object_metadata_sections(
                ReadBytes::new(self.bytes.as_ref()), ReadBytes::new(self.headers), u32::from(include_runtime),
                &mut parts, &mut table,
            )
        };
        status.error.check()?;
        check_invalid_utf8(status.invalid_utf8)?;
        Ok((parts, table))
    }
    fn metadata(&self, bytes: ReadBytes) -> Result<&'a [u8]> {
        // B borrows this range from the same validated section rows.
        if bytes.bytes.is_null() { return Err("缺少 Blink 目标文件元数据".into()); }
        Ok(unsafe { bytes.borrowed() })
    }
    fn symbol_table(&self, table: ReadSymbols) -> Result<ReadSymbols> {
        let table = if table.strings.bytes.is_null() {
            unsafe { read_symbols(ReadBytes::new(self.bytes.as_ref())) }
        } else {
            table
        };
        table.error.check()?;
        Ok(table)
    }
    /// 从库成员借用公开接口与合同。完整对象负责代码、重定位和诊断材料。
    pub(crate) fn interface(&self) -> Result<(String, Kind, BTreeMap<String, Vec<u8>>)> {
        let source = RestoreSource {
            input: ReadBytes::new(self.bytes.as_ref()), headers: ReadBytes::new(self.headers),
            table: ReadSymbols::default(), native_name: ReadBytes::default(),
            reused_prefix: std::ptr::null(), reused_cursor: MetadataReadCursor::new(&[]),
            format: u64::from(FORMAT), mode: RestoreMode::InterfaceOnly, has_archive: 0,
        };
        let owned = OwnedRestoredObject(unsafe { restore_object(source) });
        owned.check()?;
        let (name, kind) = owned.identity();
        let mut bindings = BTreeMap::new();
        for row in owned.bindings() {
            let key = unsafe { validated_text(row.name) }.to_owned();
            let contract = crate::codec::contracts::compiled_function::read_function_contract(
                unsafe { row.value.borrowed() }, false,
            )?;
            bindings.insert(key, contract);
        }
        Ok((name, kind, bindings))
    }
}
impl<'a> Reader<'a, super::ObjectBytes> {
    /// 借用判等所需的名称，等采用后再恢复完整对象。
    pub(crate) fn reuse_inputs(self) -> Result<ReuseInputs<'a>> {
        let (parts, table) = self.metadata_sections(true)?;
        let metadata = Metadata::read(self.metadata(parts.metadata)?)?;
        let read = unsafe {
            reuse_import_names(
                ReadBytes::new(self.bytes.as_ref()),
                table,
                metadata.bindings_cursor(),
                metadata.prefix.binding_count,
            )
        };
        read.metadata_error.check()?;
        read.object_error.check()?;
        check_invalid_utf8(read.invalid_utf8)?;
        Ok(ReuseInputs {
            imports: read.names,
            reader: self,
            metadata,
            table: read.table,
            has_archive: !parts.runtime.bytes.is_null(),
        })
    }
    /// 非根资源侧库来自原编译产物；其C符号沿真实ABI恢复，不消费B公开合同。
    pub(crate) fn native(&self, name: &str) -> Result<Object> {
        self.restore(Some(name), None, self.symbol_table(ReadSymbols::default())?, ReadMode::Link { stack: false })
    }
}

// All callers borrow the reader input for the synchronous restore and only
// use this after the same name passed B's UTF-8 validation.
unsafe fn validated_text<'a>(bytes: ReadBytes) -> &'a str {
    if bytes.length == 0 { return ""; }
    unsafe { std::str::from_utf8_unchecked(bytes.borrowed()) }
}

#[repr(u32)]
enum RestoreMode { Full = 0, LinkNoStack = 1, LinkWithStack = 2, InterfaceOnly = 3, LibrariesOnly = 4 }

#[repr(C)]
struct RestoreSource {
    input: ReadBytes,
    headers: ReadBytes,
    table: ReadSymbols,
    native_name: ReadBytes,
    reused_prefix: *const MetadataReadPrefix,
    reused_cursor: MetadataReadCursor,
    format: u64,
    mode: RestoreMode,
    has_archive: u32,
}

#[repr(C)]
struct RestoreObjectStatus { format: ReadError, object: ObjectReadError, metadata: MetadataReadError }

#[repr(C)]
struct RestoredRequirement { name: ReadBytes, kind: ReadRequirementKind }

#[repr(C)]
struct RestoredBinding { name: ReadBytes, value: ReadBytes, consumed: u32, reserved: u32 }

#[repr(C)]
struct RestoredResource {
    prefix: ReadBytes,
    types: u64,
    programs: u64,
    abi: ReadBytes,
    present: u32,
    reserved: u32,
}

#[repr(C)]
struct RestoredObject {
    status: RestoreObjectStatus,
    has_invalid_utf8: u32,
    invalid_utf8: ReadBytes,
    header: MetadataReadHeader,
    archive: ReadBytes,
    resource: RestoredResource,
    requirements: *const RestoredRequirement,
    requirement_count: usize,
    libraries: *const ReadBytes,
    library_count: usize,
    exports: *const ReadBytes,
    export_count: usize,
    resource_codes: *const ReadBytes,
    resource_code_count: usize,
    bindings: *const RestoredBinding,
    binding_count: usize,
    sections: *const c_void,
    section_count: usize,
    associations: *const c_void,
    association_count: usize,
    relocations: *const c_void,
    relocation_count: usize,
    definitions: *const c_void,
    definition_count: usize,
    frames: *const c_void,
    frame_count: usize,
    calls: *const c_void,
    call_count: usize,
    owner: *mut c_void,
}

struct OwnedRestoredObject(RestoredObject);
impl Drop for OwnedRestoredObject {
    fn drop(&mut self) {
        unsafe { release_restored_object(self.0.owner); }
    }
}

impl OwnedRestoredObject {
    fn check(&self) -> Result<()> {
        self.0.status.format.check()?;
        self.0.status.object.check()?;
        self.0.status.metadata.check()?;
        if self.0.has_invalid_utf8 != 0 {
            return Err(std::str::from_utf8(unsafe { self.0.invalid_utf8.borrowed() }).unwrap_err().into());
        }
        Ok(())
    }

    fn slice<'a, T>(ptr: *const T, count: usize) -> &'a [T] {
        if count == 0 { &[] } else { unsafe { slice::from_raw_parts(ptr, count) } }
    }

    fn libraries(&self) -> &[ReadBytes] { Self::slice(self.0.libraries, self.0.library_count) }
    fn bindings(&self) -> &[RestoredBinding] { Self::slice(self.0.bindings, self.0.binding_count) }

    fn identity(&self) -> (String, Kind) {
        let header = self.0.header;
        let text = |value| unsafe { validated_text(value) };
        let kind = match header.kind {
            ReadObjectKind::Application => Kind::Application { stack_bytes: header.stack as u32 },
            ReadObjectKind::Library => Kind::Library {
                prefix: text(header.prefix).to_owned(),
                header: text(header.header).to_owned(),
                binding: text(header.binding).to_owned(),
            },
            ReadObjectKind::Module => {
                let mut requirements = BTreeMap::new();
                for row in Self::slice(self.0.requirements, self.0.requirement_count) {
                    let kind = match row.kind {
                        ReadRequirementKind::Invocation => Requirement::Invocation,
                        ReadRequirementKind::Domain => Requirement::Domain,
                        ReadRequirementKind::Host => Requirement::Host,
                    };
                    requirements.insert(text(row.name).to_owned(), kind);
                }
                Kind::Module {
                    interface: text(header.interface).into(),
                    requirements: Arc::new(requirements),
                    stack_bytes: header.stack as u32,
                }
            }
        };
        (text(header.name).to_owned(), kind)
    }
}

#[repr(C)]
struct DecodedContract {
    ok: u32,
    reserved: u32,
    bytes: *const u8,
    length: u64,
}

#[repr(C)]
struct RestoredObjectHandle {
    object: *mut c_void,
    status: RestoreObjectStatus,
    has_invalid_utf8: u32,
    invalid_contract: u32,
    invalid_utf8: ReadBytes,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_read::restore_object"]
    fn restore_object(source: RestoreSource) -> RestoredObject;
    #[link_name = "bootstrap.object_read::release_restored_object"]
    fn release_restored_object(owner: *mut c_void);
    #[link_name = "bootstrap.object_restore::object_store_restore"]
    fn object_store_restore(
        source: RestoreSource,
        is_native: u32,
        same_producer: u32,
        reused_libs: *const BindingBytes,
        reused_lib_count: u64,
        contract_ctx: *mut c_void,
        decode_contract: Option<unsafe extern "C" fn(*mut c_void, ReadBytes, u32) -> DecodedContract>,
        release_contract: Option<unsafe extern "C" fn(*mut c_void, *const u8, u64)>,
    ) -> RestoredObjectHandle;
}

unsafe extern "C" fn decode_contract_cb(
    ctx: *mut c_void, raw: ReadBytes, same_producer: u32,
) -> DecodedContract {
    let error_slot = unsafe { &mut *ctx.cast::<Option<Box<dyn std::error::Error>>>() };
    match crate::codec::contracts::compiled_function::read_function_contract(
        unsafe { raw.borrowed() }, same_producer != 0,
    ) {
        Ok(bytes) if bytes.is_empty() => DecodedContract { ok: 1, reserved: 0, bytes: ptr::null(), length: 0 },
        Ok(bytes) => {
            let boxed = bytes.into_boxed_slice();
            let len = boxed.len();
            let raw_ptr = Box::into_raw(boxed) as *const u8;
            DecodedContract { ok: 1, reserved: 0, bytes: raw_ptr, length: len as u64 }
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

impl Reader<'_, super::ObjectBytes> {
    fn restore(
        &self, native: Option<&str>, reuse: Option<(Metadata<'_>, Vec<String>)>,
        table: ReadSymbols, mode: ReadMode,
    ) -> Result<Object> {
        let restore_mode = match mode {
            ReadMode::Full => RestoreMode::Full,
            ReadMode::Link { stack: false } => RestoreMode::LinkNoStack,
            ReadMode::Link { stack: true } => RestoreMode::LinkWithStack,
        };
        let same_producer = reuse.is_some();
        let (reused, reused_libraries) = match reuse {
            Some((reused, libraries)) => (Some(reused), Some(libraries)),
            None => (None, None),
        };
        let reused_rows: Option<Vec<BindingBytes>> = reused_libraries
            .as_ref()
            .map(|libs| libs.iter().map(|s| BindingBytes::from_str(s)).collect());
        let (reused_ptr, reused_cnt) = match &reused_rows {
            Some(rows) => (rows.as_ptr(), rows.len() as u64),
            None => (ptr::null(), 0),
        };
        let source = RestoreSource {
            input: ReadBytes::new(self.bytes.as_ref()),
            headers: ReadBytes::new(self.headers),
            table,
            native_name: native.map_or_else(ReadBytes::default, |name| ReadBytes::new(name.as_bytes())),
            reused_prefix: reused.as_ref().map_or(std::ptr::null(), |meta| &raw const meta.prefix),
            reused_cursor: reused.as_ref().map_or_else(|| MetadataReadCursor::new(&[]), Metadata::bindings_cursor),
            format: u64::from(FORMAT), mode: restore_mode, has_archive: 0,
        };
        let mut contract_error: Option<Box<dyn std::error::Error>> = None;
        let out = unsafe {
            object_store_restore(
                source, u32::from(native.is_some()), u32::from(same_producer),
                reused_ptr, reused_cnt, ptr::from_mut(&mut contract_error).cast(),
                Some(decode_contract_cb), Some(release_contract_cb),
            )
        };
        out.status.format.check()?;
        out.status.object.check()?;
        out.status.metadata.check()?;
        if out.has_invalid_utf8 != 0 {
            return Err(std::str::from_utf8(unsafe { out.invalid_utf8.borrowed() }).unwrap_err().into());
        }
        if out.invalid_contract != 0 {
            return Err(contract_error.unwrap());
        }
        let handle = NonNull::new(out.object).expect("B object_store_restore returned null");
        Ok(unsafe { Object::from_handle(handle, Some(self.bytes.clone())) })
    }
}

#[cfg(feature = "compiler")]
pub(super) mod facts {
    use super::*;
    use crate::{codec::{Encode, Writer}, native::{Region, TailReference}};
    use std::{ffi::c_void, ptr};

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
    struct QueryTarget { name: ReadBytes, number: usize, kind: QueryTargetKind }

    #[repr(C)]
    struct QueryRange { start: usize, end: usize, source: u32 }

    #[repr(C)]
    struct QueryInput {
        artifact: ReadBytes,
        material: ReadBytes,
        context: *mut c_void,
        decode: unsafe extern "C" fn(*mut c_void, usize, usize, ReadBytes, MaterialSink) -> bool,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Issue { Ready, Message, Physical, Instruction, Source, Utf8 }

    #[repr(C)]
    struct QueryResult {
        source: crate::native::material::SavedSourceError,
        format: ReadError,
        status: Issue,
    }

    #[repr(C)]
    struct ObservationOutput {
        bytes: crate::file_bytes::FileBytes,
        diagnostic: crate::file_bytes::FileBytes,
        error: QueryResult,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.coff_observation::write_coff_report"]
        fn write_report(input: QueryInput, range: QueryRange, target: QueryTarget) -> ObservationOutput;
    }

    impl QueryResult {
        fn result(self, diagnostic: crate::file_bytes::FileBytes, error: Option<Box<dyn std::error::Error>>) -> Result<()> {
            match self.status {
                Issue::Ready => Ok(()),
                Issue::Message => Err(std::str::from_utf8(&diagnostic)?.to_owned().into()),
                Issue::Physical => self.format.check(),
                Issue::Instruction => Err(error.unwrap()),
                Issue::Source => unsafe { self.source.check("COFF observation working memory allocation failed") },
                Issue::Utf8 => Err(unsafe { self.source.utf8_error() }),
            }
        }
    }

    unsafe extern "C" fn decode_instructions(
        context: *mut c_void, section: usize, start: usize, raw: ReadBytes, sink: MaterialSink,
    ) -> bool {
        let error = unsafe { &mut *context.cast::<Option<Box<dyn std::error::Error>>>() };
        let output = crate::native::ArtifactSink::borrowed(sink.context, sink.append);
        match crate::native::append_instructions(unsafe { raw.borrowed() }, start as u64, output) {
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
    /// A selected symbol identifies its containing section. Only resolved x64 ranges are decoded.
    pub fn code_facts(bytes: &[u8], selection: CodeSelection<'_>) -> Result<String> {
        query(bytes, selection, None, None)
    }

    /// Reads explicitly supplied producer material and verifies it against the physical object.
    pub fn code_facts_with_observations(bytes: &[u8], selection: CodeSelection<'_>, material: &[u8]) -> Result<String> {
        query(bytes, selection, Some(material), None)
    }

    /// Queries all original source records intersecting a section-relative byte range.
    pub fn source_facts(bytes: &[u8], selection: CodeSelection<'_>, range: std::ops::Range<usize>, material: Option<&[u8]>) -> Result<String> {
        query(bytes, selection, material, Some(range))
    }

    fn query(bytes: &[u8], selection: CodeSelection<'_>, material: Option<&[u8]>, range: Option<std::ops::Range<usize>>) -> Result<String> {
        let empty = ReadBytes::new(&[]);
        let target = match selection {
            CodeSelection::CodeSections => QueryTarget { name: empty, number: 0, kind: QueryTargetKind::CodeSections },
            CodeSelection::Section(number) => QueryTarget { name: empty, number, kind: QueryTargetKind::Section },
            CodeSelection::Function(name) => QueryTarget { name: ReadBytes::new(name.as_bytes()), number: 0, kind: QueryTargetKind::Function },
        };
        let mut decode_error: Option<Box<dyn std::error::Error>> = None;
        let input = QueryInput {
            artifact: ReadBytes::new(bytes),
            material: material.map_or(ReadBytes { bytes: ptr::null(), length: 0 }, ReadBytes::new),
            context: ptr::from_mut(&mut decode_error).cast(),
            decode: decode_instructions,
        };
        let range = range.map_or(QueryRange { start: 0, end: 0, source: 0 },
            |range| QueryRange { start: range.start, end: range.end, source: 1 });
        let output = unsafe { write_report(input, range, target) };
        output.error.result(output.diagnostic, decode_error)?;
        Ok(std::str::from_utf8(&output.bytes)?.to_owned())
    }

    pub(crate) enum Layout {
        /// The original .pdata owns the main end; ABI facts and tails belong to this section.
        Function { tails: Vec<Region>, references: Option<Vec<TailReference>>, sources: crate::native::CodeSources },
        /// Each original handwritten producer owns this entire code section.
        Startup,
        Print(crate::ir::Scalar),
        ImportThunk,
        ResourceFactory,
    }
    fn rows<T>(rows: &[T]) -> ReadBytes {
        ReadBytes { bytes: rows.as_ptr().cast(), length: rows.len() }
    }

    #[repr(u32)]
    enum LayoutKind { Function, Startup, Print, ImportThunk, ResourceFactory, Missing }

    #[repr(C)]
    struct LayoutView { tails: ReadBytes, kind: LayoutKind }

    #[repr(C)]
    struct MaterialSink {
        context: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    }

    #[repr(C)]
    struct MaterialWriter {
        context: *mut c_void,
        layout: unsafe extern "C" fn(*mut c_void, usize, *mut ReadBytes,
            *mut *const crate::native::CodeSources, *mut u32) -> LayoutView,
        encode_sources: unsafe extern "C" fn(*mut c_void, *const crate::native::CodeSources, MaterialSink),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.coff_observation::write_coff_observations"]
        fn write_coff_observations(plan: *const c_void, writer: MaterialWriter,
            reference: unsafe extern "C" fn(*const TailReference, usize, *mut usize) -> ReadBytes) -> ObservationOutput;
    }

    unsafe extern "C" fn layout_view(context: *mut c_void, index: usize, references: *mut ReadBytes,
        sources: *mut *const crate::native::CodeSources, scalar: *mut u32) -> LayoutView {
        let object = unsafe { &*context.cast::<Object>() };
        let empty = ReadBytes::new(&[]);
        match object.layout(index) {
            Some(Layout::Function { tails, references: captured, sources: captured_sources }) => {
                unsafe {
                    *references = captured.as_deref().map_or(ReadBytes { bytes: ptr::null(), length: 0 }, rows);
                    *sources = captured_sources;
                }
                LayoutView { tails: rows(tails), kind: LayoutKind::Function }
            }
            Some(Layout::Startup) => LayoutView { tails: empty, kind: LayoutKind::Startup },
            Some(Layout::Print(value)) => {
                unsafe { *scalar = *value as u32; }
                LayoutView { tails: empty, kind: LayoutKind::Print }
            }
            Some(Layout::ImportThunk) => LayoutView { tails: empty, kind: LayoutKind::ImportThunk },
            Some(Layout::ResourceFactory) => LayoutView { tails: empty, kind: LayoutKind::ResourceFactory },
            None => LayoutView { tails: empty, kind: LayoutKind::Missing },
        }
    }

    unsafe extern "C" fn tail_reference(input: *const TailReference, index: usize, target: *mut usize) -> ReadBytes {
        let reference = unsafe { &*input.add(index) };
        unsafe { *target = reference.target; }
        rows(&reference.rel32_fields)
    }

    unsafe extern "C" fn encode_sources(_context: *mut c_void, sources: *const crate::native::CodeSources, sink: MaterialSink) {
        let mut writer = Writer::default();
        unsafe { &*sources }.encode(&mut writer);
        unsafe { (sink.append)(sink.context, writer.0.as_ptr(), writer.0.len()) };
    }

    fn write_observations(object: &Object, plan: *const c_void) -> Result<Vec<u8>> {
        let output = unsafe { write_coff_observations(plan, MaterialWriter {
            context: ptr::from_ref(object).cast_mut().cast(),
            layout: layout_view,
            encode_sources,
        }, tail_reference) };
        output.error.result(output.diagnostic, None)?;
        Ok(output.bytes.to_vec())
    }

    pub(crate) fn capture(object: &Object) -> Result<Vec<u8>> {
        if !object.has_code_section() {
            return write_observations(object, ptr::null());
        }
        with_object_plan(object, |plan| write_observations(object, plan))
    }
}

pub(super) mod stack_report {
    use super::{BindingBytes, Object};
    use crate::{file_bytes::FileBytes, linker::{CombineIssue, CombineSource}};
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
        fn object_store_selected_stack_report(source: CombineSource, report: Report) -> StackReportOutput;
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
        source: CombineSource, name: &str, budget: Option<u64>, reserve: Option<u64>, runtime: bool,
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
        let output = unsafe { object_store_selected_stack_report(source, req) };
        output.issue.result()?;
        Ok(unsafe { std::str::from_utf8_unchecked(&output.bytes) }.to_owned())
    }
}

#[repr(C)]
struct NativeArchiveWrite {
    bytes: crate::file_bytes::FileBytes,
    archive: super::ArchiveError,
    imports: u32,
    coff: CoffError,
}

impl NativeArchiveWrite {
    fn finish(self) -> Result<crate::file_bytes::FileBytes> {
        self.coff.check()?;
        match self.imports {
            0 => {}
            1 => return Err("原生导入材料超出COFF格式范围".into()),
            2 => return Err("无法为原生导入成员分配内存".into()),
            code => return Err(format!("原生导入布局失败 {code}").into()),
        }
        self.archive.check()?;
        Ok(self.bytes)
    }
}

#[repr(C)]
struct HostArchiveStatus {
    scan: ArchiveExportScan,
    object: ObjectReadError,
    build: HostBuildError,
    coff: CoffError,
}

impl HostArchiveStatus {
    fn check(self, invalid: Option<std::str::Utf8Error>) -> Result<()> {
        self.scan.format_error.check()?;
        if let Some(error) = invalid {
            return Err(error.into());
        }
        self.object.check()?;
        self.scan.module()?;
        match self.build {
            HostBuildError::None => {}
            HostBuildError::Truncated => ReadError::Truncated.check()?,
            HostBuildError::Placement => return Err("宿主模块的构建记录不在原COFF元数据区".into()),
        }
        self.coff.check()
    }
}

#[repr(C)]
struct HostArchiveProduct {
    failed_member: ReadBytes,
    invalid_name: ReadBytes,
    headers_error: ReadError,
    content: HostArchiveStatus,
    written: NativeArchiveWrite,
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_import::write_native_archive"]
    fn write_native_archive(rows: *mut c_void, runtime: BindingBytes) -> NativeArchiveWrite;
    #[link_name = "bootstrap.bindings::release_imports"]
    fn release_imports(rows: *mut c_void);
}

/// The original relocation names outlive the native key rows.
#[derive(Default)]
pub(crate) struct NativeImports<'a> {
    rows: *mut c_void,
    source: std::marker::PhantomData<&'a [u8]>,
}

impl<'a> NativeImports<'a> {
    pub(crate) fn is_empty(&self) -> bool { self.rows.is_null() }

    pub(crate) fn slot(&mut self) -> *mut c_void {
        std::ptr::from_mut(&mut self.rows).cast()
    }

    pub(crate) fn archive(self) -> Result<crate::file_bytes::FileBytes> {
        let runtime = BindingBytes::from_str(crate::resource::RUNTIME_LIBRARY);
        unsafe { write_native_archive(self.rows, runtime) }.finish()
    }
}

impl Drop for NativeImports<'_> {
    fn drop(&mut self) {
        unsafe { release_imports(self.rows); }
    }
}

fn finish_archive_product(product: HostArchiveProduct) -> Result<crate::file_bytes::FileBytes> {
    if product.failed_member.bytes.is_null() {
        return product.written.finish();
    }
    let name = unsafe { validated_text(product.failed_member) };
    let invalid = if product.invalid_name.bytes.is_null() {
        None
    } else {
        // B hands back the original invalid bytes for the SDK's precise UTF-8 error.
        std::str::from_utf8(unsafe { product.invalid_name.borrowed() }).err()
    };
    product.headers_error.check().and_then(|()| product.content.check(invalid))
        .map_err(|error| format!("静态库成员 {name}：{error}"))?;
    Err(format!("{name} 不是独立模块产物").into())
}

#[repr(u32)]
enum ArchiveInputProblem { Read, Directory, Name, Allocation }

#[repr(C)]
struct ArchiveInputIssue {
    problem: ArchiveInputProblem,
    open_status: u32,
    kind: u32,
    native_code: u32,
    directory: super::ArchiveReadResult,
    bytes: ReadBytes,
}

#[repr(C)]
struct ArchivePathReport {
    context: *mut c_void,
    input: unsafe extern "C" fn(*mut c_void, ArchiveInputIssue),
    member: unsafe extern "C" fn(*mut c_void, HostArchiveProduct),
}

#[repr(C, u32)]
enum ArchivePathWrite { Rejected, Output(crate::file_bytes::HostWriteResult) }

unsafe extern "C" {
    #[link_name = "bootstrap.native_import::write_archive_paths"]
    fn write_archive_paths(input: *const crate::file_bytes::UnitSpan, count: usize,
        output: crate::file_bytes::UnitSpan, format: u64, runtime: BindingBytes,
        native: bool, report: ArchivePathReport) -> ArchivePathWrite;
}

unsafe extern "C" fn archive_input_issue(context: *mut c_void, issue: ArchiveInputIssue) {
    let output = unsafe { &mut *context.cast::<Result<()>>() };
    *output = match issue.problem {
        ArchiveInputProblem::Read => Err(crate::file_bytes::artifact_read_error(
            issue.open_status, issue.kind, issue.native_code).into()),
        ArchiveInputProblem::Directory => super::archive_read_result(unsafe { issue.bytes.borrowed() }, issue.directory),
        ArchiveInputProblem::Name => Err("静态库输入名不是 UTF-8".into()),
        ArchiveInputProblem::Allocation => Err("静态库输入内存分配失败".into()),
    };
}

unsafe extern "C" fn archive_member_issue(context: *mut c_void, product: HostArchiveProduct) {
    let output = unsafe { &mut *context.cast::<Result<()>>() };
    *output = finish_archive_product(product).map(drop);
}

pub(super) fn file_archive(inputs: &[impl AsRef<std::path::Path>], output: &std::path::Path, native: bool) -> Result<()> {
    use crate::file_bytes::{UnitSpan, host_path};

    let inputs = inputs.iter().map(|path| host_path(path.as_ref())).collect::<std::io::Result<Vec<_>>>()?;
    let paths = inputs.iter().map(|units| UnitSpan::terminated(units)).collect::<Vec<_>>();
    let output = host_path(output)?;
    let runtime = BindingBytes::from_str(crate::resource::RUNTIME_LIBRARY);
    let mut issue = Ok(());
    let report = ArchivePathReport {
        context: std::ptr::from_mut(&mut issue).cast(),
        input: archive_input_issue,
        member: archive_member_issue,
    };
    let result = unsafe {
        write_archive_paths(paths.as_ptr(), paths.len(), UnitSpan::terminated(&output),
            u64::from(FORMAT), runtime, native, report)
    };
    match result {
        ArchivePathWrite::Rejected => issue,
        ArchivePathWrite::Output(output) => Ok(output.into_result()?),
    }
}
