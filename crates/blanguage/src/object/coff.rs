//! COFF 节、符号与 AMD64 重定位；Blink 元数据不替代标准重定位表。
use super::*;
use std::{borrow::Cow, collections::{BTreeMap, BTreeSet}, ffi::c_void, sync::Arc};
const META: &str = ".blmeta";
const ARCHIVE: &str = ".blrt";
const BUILD: &str = ".blbuild";
const FORMAT: u32 = 94;

#[repr(u64)]
#[derive(Clone, Copy)]
enum CoffBody { Bytes, Metadata }

#[repr(C)]
// B holds this physical row through binding, layout and final write.
struct CoffSectionView {
    name: *const u8, name_length: usize,
    byte_length: usize, flags: u64,
    relocation_count: usize, uninitialized: u64,
    offset: usize, relocation_offset: usize,
    relocations: *const c_void, associated: *const usize, associated_count: usize,
    owner: u64, symbol: u64,
    body: *const c_void, body_kind: CoffBody,
}
#[repr(C)]
struct CoffSymbolView {
    name: *const u8, name_length: usize, section: u64, value: u64,
    function: u64, external: u64, auxiliary: u64, owner: u64, generated: u64, source: u64,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CoffInput {
    sections: *mut CoffSectionView, section_count: usize,
    symbols: *const CoffSymbolView, symbol_count: usize,
}
#[repr(u32)]
#[derive(Clone, Copy)]
pub(crate) enum CoffError {
    None, SectionCount, SectionSize, Offset, RelocationCount, SymbolCount, Strings,
    BindingSectionCount, BindingRelocationOffset, Allocation,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CoffLayout { length: usize, symbols: usize, strings: usize, symbol_count: usize, error: CoffError }
type ReadRelocationView = unsafe extern "C" fn(*const c_void, usize) -> BindingRelocation;
#[repr(C)]
#[derive(Clone, Copy)]
struct CoffBindingSource {
    module: BindingBytes, sections: *const CoffSectionView, nodes: *const [u64; 9],
    names_root: u64, imports_root: u64, read_relocation: Option<ReadRelocationView>,
}
#[repr(C)]
struct CoffSource {
    name: BindingBytes,
    sections: *mut CoffSectionView,
    section_count: usize,
    bound_count: usize,
    definition_count: usize,
    next_section: Option<unsafe extern "C" fn(*mut c_void) -> CoffSectionView>,
    next_definition: unsafe extern "C" fn(*mut c_void) -> BindingDefinition,
    read_relocation: Option<ReadRelocationView>,
}
#[repr(C)]
struct CoffWork {
    context: *mut c_void,
    consume: unsafe extern "C" fn(*mut c_void, CoffOutput<'_>),
    imports: *mut c_void,
}

unsafe extern "C" {
    #[link_name = "bootstrap.coff::with_output"]
    fn coff_with_output(source: CoffSource, work: CoffWork) -> CoffError;
    #[link_name = "bootstrap.coff_write::write"]
    fn coff_write(plan: &CoffOutput<'_>, output: *mut u8, stack: MetadataObjectHost);
}

// Synchronous borrowed fields; Object and caller-owned storage outlive both B phases.
#[repr(C)]
#[derive(Clone, Copy)]
struct BindingBytes { bytes: *const u8, length: usize }
impl BindingBytes {
    fn new(bytes: &[u8]) -> Self { Self { bytes: bytes.as_ptr(), length: bytes.len() } }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct BindingDefinition { name: BindingBytes, section: u64, value: u64, function: u64 }

impl From<&Definition> for BindingDefinition {
    fn from(value: &Definition) -> Self {
        Self {
            name: BindingBytes::new(value.name.as_bytes()), section: value.section as u64,
            value: u64::from(value.value), function: u64::from(value.function),
        }
    }
}

#[repr(u16)]
enum BindingTarget { Section, Symbol, Import }

#[repr(C)]
struct BindingRelocation {
    offset: u64, kind: u16, target: BindingTarget,
    value: u32, section: u64, name: BindingBytes, dll: BindingBytes,
}

unsafe extern "C" fn borrow_relocation(records: *const c_void, index: usize) -> BindingRelocation {
    let relocation = unsafe { &*records.cast::<Relocation>().add(index) };
    let empty = BindingBytes::new(&[]);
    let (target, section, value, name, dll) = match &relocation.target {
        // The binding tree borrows the original numeric key until the synchronous write ends.
        Target::Section(section, value) => (
            BindingTarget::Section, *section as u64, *value,
            BindingBytes { bytes: std::ptr::from_ref(section).cast(), length: size_of::<usize>() },
            BindingBytes { bytes: std::ptr::from_ref(value).cast(), length: size_of::<u32>() },
        ),
        Target::Symbol(name) => (BindingTarget::Symbol, 0, 0, BindingBytes::new(name.as_bytes()), empty),
        Target::Import(import) => (
            BindingTarget::Import, 0, 0,
            BindingBytes::new(import.name.as_bytes()), BindingBytes::new(import.dll.as_bytes()),
        ),
    };
    BindingRelocation { offset: relocation.offset as u64, kind: relocation.kind, target, value, section, name, dll }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(super) struct ReadBytes { bytes: *const u8, length: usize }
impl ReadBytes {
    pub(super) fn new(bytes: &[u8]) -> Self { Self { bytes: bytes.as_ptr(), length: bytes.len() } }
    unsafe fn borrowed<'a>(self) -> &'a [u8] { unsafe { std::slice::from_raw_parts(self.bytes, self.length) } }
    fn as_binding(self) -> BindingBytes { BindingBytes { bytes: self.bytes, length: self.length } }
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
// One slot per physical symbol record. Auxiliary slots have no primary name.
#[repr(C)]
#[derive(Clone, Copy)]
struct ObjectSymbol<'a> {
    name: ReadBytes,
    // Section value, or the DLL split/error for an undefined import.
    value: u32,
    section: i16,
    external: u8,
    role: ObjectSymbolRole,
    source: std::marker::PhantomData<&'a [u8]>,
}

#[repr(u8)]
#[derive(Clone, Copy)]
enum ObjectSymbolRole { Data, Function, Import, InvalidImport }

impl<'a> ObjectSymbol<'a> {
    fn is_function(&self) -> bool { matches!(self.role, ObjectSymbolRole::Function) }

    // Primary names were checked by the original symbol reader and borrow
    // its input. Auxiliary rows have no name.
    unsafe fn validated_name(&self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(self.name.borrowed()) }
    }
}

#[repr(u64)]
enum ObjectTargetKind { Section, Import, Symbol }
#[repr(C)]
struct ObjectTarget<'a> {
    kind: ObjectTargetKind, section: usize, value: u64, dll: ReadBytes, name: ReadBytes, error: ObjectReadError,
    source: std::marker::PhantomData<&'a [u8]>,
}

impl<'a> ObjectTarget<'a> {
    // Only import targets have both ranges. B splits the already validated
    // primary name at a UTF-8 boundary, and both ranges borrow the reader input.
    unsafe fn import_names(&self) -> (&'a str, &'a str) {
        unsafe { (validated_text(self.dll), validated_text(self.name)) }
    }
}
#[repr(C)]
struct ObjectScanStatus { error: ReadError, complete: u32 }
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
    metadata_error: MetadataReadError,
    object_error: ReadError,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_read::object_metadata_sections"]
    fn object_metadata_sections(input: ReadBytes, headers: ReadBytes, include_runtime: u32,
        parts: &mut ObjectParts, table: &mut ReadSymbols, context: *mut c_void, validate: ValidateObjectName) -> ObjectScanStatus;
    #[link_name = "bootstrap.object_read::object_definitions"]
    fn object_definitions(input: ReadBytes, table: ReadSymbols, context: *mut c_void,
        consume: ValidateObjectName) -> ObjectScanStatus;
    #[link_name = "bootstrap.object_read::reuse_import_names"]
    fn reuse_import_names(input: ReadBytes, table: ReadSymbols, bindings: MetadataReadCursor,
        binding_count: u64, context: *mut c_void, validate: ValidateObjectName) -> ReuseRead;
    #[link_name = "bootstrap.object_read::release_reuse_names"]
    fn release_reuse_names(rows: *const ReuseName);
}

type ValidateObjectName = unsafe extern "C" fn(*mut c_void, ReadBytes) -> u32;
type ValidateSymbolName = unsafe extern "C" fn(*mut c_void, ReadBytes, usize) -> u32;

unsafe extern "C" fn validate_object_name(context: *mut c_void, bytes: ReadBytes) -> u32 {
    match std::str::from_utf8(unsafe { bytes.borrowed() }) {
        Ok(_) => 1,
        Err(error) => {
            unsafe { *context.cast::<Option<std::str::Utf8Error>>() = Some(error) };
            0
        }
    }
}

unsafe extern "C" fn validate_symbol_name(context: *mut c_void, bytes: ReadBytes, _: usize) -> u32 {
    unsafe { validate_object_name(context, bytes) }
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

#[repr(C)]
struct ArchiveExportSink {
    names: *mut c_void,
    validate: ValidateObjectName,
    context: *mut c_void,
    emit: unsafe extern "C" fn(*mut c_void, ReadBytes),
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_read::archive_exports"]
    fn archive_exports(input: ReadBytes, headers: ReadBytes, format: u64, sink: ArchiveExportSink) -> ArchiveExportScan;
}

unsafe extern "C" fn emit_archive_export<'a, F: FnMut(&'a str)>(context: *mut c_void, bytes: ReadBytes) {
    // The native scan validates every symbol name before selecting the export.
    unsafe { (*context.cast::<F>())(validated_text(bytes)); }
}

fn read_object_names(read: impl FnOnce(*mut c_void) -> ObjectScanStatus) -> Result<()> {
    let mut invalid = None::<std::str::Utf8Error>;
    read(std::ptr::from_mut(&mut invalid).cast()).error.check()?;
    invalid.map_or(Ok(()), |error| Err(error.into()))
}

fn read_text(bytes: ReadBytes) -> Result<String> {
    Ok(std::str::from_utf8(unsafe { bytes.borrowed() })?.to_owned())
}

// One metadata cursor; B owns byte interpretation, Rust owns the recovered values.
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
#[repr(u64)]
#[derive(Clone, Copy)]
enum ReadCallKind { Reference, Tail, Indirect, Unreported }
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
#[repr(C)]
struct MetadataReadBinding { name: ReadBytes, value: ReadBytes, error: MetadataReadError }
#[repr(C)]
struct MetadataReadFrame { name: ReadBytes, has_coff: u64, section: u64, start: u64, local: u64, calls: u64, error: MetadataReadError }
#[repr(C)]
struct MetadataReadCall { kind: ReadCallKind, offset: u64, reason: ReadBytes, error: MetadataReadError }
#[repr(C)]
struct MetadataReadResourceBody {
    types: u64,
    programs: u64,
    abi: ReadBytes,
    code_count: usize,
    error: MetadataReadError,
}
unsafe extern "C" {
    #[link_name = "bootstrap.metadata_read::prefix"]
    fn metadata_read_prefix(
        cursor: *mut MetadataReadCursor, format: u64, sink: MetadataNameSink,
    ) -> MetadataReadPrefix;
    #[link_name = "bootstrap.metadata_read::project_names"]
    fn metadata_project_names(prefix: MetadataReadPrefix, sink: MetadataNameSink) -> MetadataReadError;
    #[link_name = "bootstrap.metadata_read::restore_kind"]
    fn metadata_restore_kind(header: MetadataReadHeader, output: MetadataReceiver) -> u32;
    #[link_name = "bootstrap.metadata_read::restore_bindings"]
    fn metadata_restore_bindings(cursor: &mut MetadataReadCursor, count: u64, same_producer: u32,
        context: *mut c_void, consume: unsafe extern "C" fn(*mut c_void, MetadataReadBinding, u32) -> u32,
    ) -> MetadataRecovery;
}

impl MetadataReadCursor {
    fn new(input: &[u8]) -> Self { Self { input: ReadBytes::new(input), position: 0 } }
}

#[repr(u32)]
enum MetadataNameGroup { Requirement = 1, Library = 2, Export = 4, RequirementText = 8 }

#[repr(C)]
struct MetadataNameSink {
    context: *mut c_void,
    emit: unsafe extern "C" fn(*mut c_void, MetadataNameGroup, ReadBytes, ReadRequirementKind),
    groups: u32,
}

#[derive(Default)]
struct MetadataNames {
    requirements: BTreeMap<String, Requirement>,
    libraries: Vec<String>,
    exports: Vec<String>,
    archive: bool,
    error: Option<std::str::Utf8Error>,
}

impl MetadataNames {
    fn sink(&mut self, groups: u32) -> MetadataNameSink {
        MetadataNameSink { context: std::ptr::from_mut(self).cast(), emit: consume_metadata_name, groups }
    }

    fn check(&mut self) -> Result<()> {
        match self.error.take() {
            Some(error) => Err(error.into()),
            None => Ok(()),
        }
    }
}

const REQUIREMENTS: u32 = MetadataNameGroup::Requirement as u32;
const LIBRARIES: u32 = MetadataNameGroup::Library as u32;

unsafe extern "C" fn consume_metadata_name(
    context: *mut c_void, group: MetadataNameGroup, name: ReadBytes, requirement: ReadRequirementKind,
) {
    let names = unsafe { &mut *context.cast::<MetadataNames>() };
    if names.error.is_some() { return; }
    // Check borrowed text once, while its original COFF snapshot is live.
    let name = match std::str::from_utf8(unsafe { name.borrowed() }) {
        Ok(name) => name,
        Err(error) => { names.error = Some(error); return; }
    };
    match group {
        MetadataNameGroup::Requirement => {
            let requirement = match requirement {
                ReadRequirementKind::Invocation => Requirement::Invocation,
                ReadRequirementKind::Domain => Requirement::Domain,
                ReadRequirementKind::Host => Requirement::Host,
            };
            names.requirements.insert(name.to_owned(), requirement);
        }
        MetadataNameGroup::Library if names.archive => names.libraries.push(name.to_owned()),
        MetadataNameGroup::Export if names.archive => names.exports.push(name.to_owned()),
        _ => {}
    }
}

// Synchronous borrowed metadata views; the original Object owns every field.
#[repr(C)]
#[derive(Clone, Copy)]
struct MetadataBytes { bytes: *const u8, length: usize }
impl MetadataBytes {
    fn new(bytes: &[u8]) -> Self { Self { bytes: bytes.as_ptr(), length: bytes.len() } }
}
#[repr(C)]
struct MetadataRequirement { name: MetadataBytes, kind: u64 }
#[repr(C)]
struct MetadataBinding { name: MetadataBytes, value: MetadataBytes }
#[repr(C)]
struct MetadataCall { kind: u64, offset: u64, reason: MetadataBytes }
#[repr(C)]
struct MetadataFrame {
    name: MetadataBytes, has_coff: u64, section: u64, start: u64, local: u64,
    call_count: usize,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct MetadataResource {
    present: u64,
    prefix: MetadataBytes,
    types: u64,
    programs: u64,
    abi: MetadataBytes,
    code_count: usize,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct MetadataObject {
    format_version: u64, name: MetadataBytes, kind: u64,
    interface: MetadataBytes, stack_bytes: u64,
    prefix: MetadataBytes, header: MetadataBytes, binding: MetadataBytes,
    resource: MetadataResource,
    requirement_count: usize, library_count: usize, export_count: usize,
    definition_count: usize, import_count: usize, frame_count: usize,
}

#[repr(C)]
struct MetadataPlan { _private: [u8; 0] }

#[repr(u32)]
enum MetadataError { None, Count, Field, SectionSize, Conflict, Allocation }

#[repr(C)]
struct MetadataPreparation { error: MetadataError, conflict: MetadataBytes }

#[repr(u32)]
enum MetadataStringGroup { Library, Export, Code }

#[repr(C)]
struct MetadataObjectHost {
    frame: unsafe extern "C" fn(*const c_void, usize) -> MetadataFrame,
    call: unsafe extern "C" fn(*const c_void, usize, usize) -> MetadataCall,
    name: unsafe extern "C" fn(*const c_void, MetadataStringGroup, usize) -> MetadataBytes,
}

#[repr(C)]
struct MetadataRowsHost {
    requirement: unsafe extern "C" fn(*mut c_void) -> MetadataRequirement,
    binding: unsafe extern "C" fn(*mut c_void, usize) -> MetadataBinding,
    consume: unsafe extern "C" fn(*mut c_void, &MetadataPlan, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.metadata::with_object"]
    fn metadata_object(
        object: MetadataObject, source: *const c_void, context: *mut c_void,
        host: MetadataObjectHost, rows: MetadataRowsHost,
    ) -> MetadataPreparation;
}

const METADATA_OBJECT: MetadataObjectHost = MetadataObjectHost {
    frame: metadata_frame,
    call: metadata_call,
    name: metadata_name,
};

unsafe extern "C" fn metadata_name(source: *const c_void, group: MetadataStringGroup, index: usize) -> MetadataBytes {
    let object = unsafe { &*source.cast::<Object>() };
    let archive = object.archive.as_ref().unwrap();
    let names = match group {
        MetadataStringGroup::Library => &archive.libraries,
        MetadataStringGroup::Export => &archive.exports,
        MetadataStringGroup::Code => &archive.resources.as_ref().unwrap().code,
    };
    MetadataBytes::new(names[index].as_bytes())
}

unsafe extern "C" fn metadata_frame(source: *const c_void, index: usize) -> MetadataFrame {
    let object = unsafe { &*source.cast::<Object>() };
    let frame = &object.stack[index];
    let (has_coff, section, start) = match frame.coff {
        Some((section, start)) => (1, section as u64, u64::from(start)),
        None => (0, 0, 0),
    };
    MetadataFrame {
        name: MetadataBytes::new(frame.name.as_bytes()), has_coff, section, start,
        local: u64::from(frame.local), call_count: frame.calls.len(),
    }
}

unsafe extern "C" fn metadata_call(source: *const c_void, frame: usize, index: usize) -> MetadataCall {
    let object = unsafe { &*source.cast::<Object>() };
    let frame = &object.stack[frame];
    let empty = MetadataBytes::new(&[]);
    let (kind, offset, reason) = match &frame.calls[index] {
        stack::Call::Reference { relocation, tail } => {
            let (section, _) = frame.coff.unwrap();
            let offset = object.sections[section].relocations[*relocation].offset;
            (u64::from(*tail), offset as u64, empty)
        }
        stack::Call::Indirect => (2, 0, empty),
        stack::Call::Unreported(reason) => (3, 0, MetadataBytes::new(reason.as_bytes())),
    };
    MetadataCall { kind, offset, reason }
}

struct MetadataRows<'a> {
    object: &'a Object,
    build: Option<&'a [u8]>,
    requirements: Option<std::collections::btree_map::Iter<'a, String, Requirement>>,
    imports: std::collections::btree_map::Iter<'a, String, Vec<u8>>,
    result: Option<Result<Vec<u8>>>,
}

impl MetadataRows<'_> {
    unsafe extern "C" fn requirement(context: *mut c_void) -> MetadataRequirement {
        let rows = unsafe { &mut *context.cast::<Self>() };
        let (name, requirement) = rows.requirements.as_mut().unwrap().next().unwrap();
        MetadataRequirement {
            name: MetadataBytes::new(name.as_bytes()),
            kind: *requirement as u64,
        }
    }

    unsafe extern "C" fn binding(context: *mut c_void, index: usize) -> MetadataBinding {
        let rows = unsafe { &mut *context.cast::<Self>() };
        let (name, value) = if let Some(symbol) = rows.object.symbols.get(index) {
            (&symbol.definition.name, &symbol.contract)
        } else {
            rows.imports.next().unwrap()
        };
        MetadataBinding {
            name: MetadataBytes::new(name.as_bytes()), value: MetadataBytes::new(value),
        }
    }

    unsafe extern "C" fn consume(context: *mut c_void, input: &MetadataPlan, length: usize) {
        let rows = unsafe { &mut *context.cast::<Self>() };
        let object = rows.object;
        let extra = std::iter::once(CoffSectionView::extra(META, CoffPayload::Metadata(input, length), 0x840))
            .chain(rows.build.map(|bytes| CoffSectionView::extra(BUILD, CoffPayload::Borrowed(bytes), 0x840)))
            .chain(object.archive.as_ref().map(|archive|
                CoffSectionView::extra(ARCHIVE, CoffPayload::Borrowed(archive.bytes.as_ref()), 0x840)));
        let extra_count = 1 + usize::from(rows.build.is_some()) + usize::from(object.archive.is_some());
        rows.result = Some(with_object_sections(object, extra, extra_count, owned_output));
    }
}

pub(super) fn encode(o: &Object) -> Result<Vec<u8>> {
    encode_build(o, None)
}
pub(super) fn encode_build(o: &Object, build: Option<&[u8]>) -> Result<Vec<u8>> {
    let archive = o.archive.as_ref();
    let resource = archive.and_then(|archive| archive.resources.as_ref());
    let empty = MetadataBytes::new(&[]);
    let mut object = MetadataObject {
        format_version: u64::from(FORMAT), name: MetadataBytes::new(o.name.as_bytes()), kind: 0,
        interface: empty, stack_bytes: 0, prefix: empty, header: empty, binding: empty,
        resource: MetadataResource {
            present: u64::from(resource.is_some()),
            prefix: resource.map_or(empty, |value| MetadataBytes::new(value.prefix.as_bytes())),
            types: resource.map_or(0, |value| u64::from(value.types)),
            programs: resource.map_or(0, |value| u64::from(value.programs)),
            abi: resource.map_or(empty, |value| MetadataBytes::new(&value.abi)),
            code_count: resource.map_or(0, |value| value.code.len()),
        },
        requirement_count: 0,
        library_count: archive.map_or(0, |value| value.libraries.len()),
        export_count: archive.map_or(0, |value| value.exports.len()),
        definition_count: o.symbols.len(), import_count: o.imports.len(), frame_count: o.stack.len(),
    };
    let mut rows = MetadataRows { object: o, build, requirements: None, imports: o.imports.iter(), result: None };
    match &o.kind {
        Kind::Application { stack_bytes } => object.stack_bytes = u64::from(*stack_bytes),
        Kind::Library { prefix, header, binding } => {
            object.kind = 1;
            object.prefix = MetadataBytes::new(prefix.as_bytes());
            object.header = MetadataBytes::new(header.as_bytes());
            object.binding = MetadataBytes::new(binding.as_bytes());
        }
        Kind::Module { interface, requirements, stack_bytes } => {
            object.kind = 2;
            object.interface = MetadataBytes::new(interface.as_bytes());
            object.stack_bytes = u64::from(*stack_bytes);
            object.requirement_count = requirements.len();
            rows.requirements = Some(requirements.iter());
        }
    }
    let host = MetadataRowsHost {
        requirement: MetadataRows::requirement,
        binding: MetadataRows::binding,
        consume: MetadataRows::consume,
    };
    let prepared = unsafe {
        metadata_object(object, std::ptr::from_ref(o).cast(), std::ptr::from_mut(&mut rows).cast(), METADATA_OBJECT, host)
    };
    match prepared.error {
        MetadataError::None => rows.result.unwrap(),
        MetadataError::Count => Err("对象元数据条目数量超过32位字段".into()),
        MetadataError::Field => Err("对象元数据字段超过32位编码".into()),
        MetadataError::SectionSize => Err("COFF元数据节超过32位长度字段".into()),
        MetadataError::Conflict => {
            let name = prepared.conflict;
            // B reports a range in the original definition or import.
            let name = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(name.bytes, name.length)) };
            Err(format!("对象内模块接口冲突 {name}").into())
        }
        MetadataError::Allocation => Err("COFF对象元数据工作区内存分配失败".into()),
    }
}

fn with_object_sections<'a>(
    object: &'a Object,
    extra: impl Iterator<Item = CoffSectionView>,
    extra_count: usize,
    finish: impl FnOnce(CoffOutput<'_>) -> Result<Vec<u8>>,
) -> Result<Vec<u8>> {
    with_sections(
        &object.name, object.sections.len(), extra_count,
        object.sections.iter().map(|section| CoffSectionView::from_section(section, coff_payload(&section.bytes)))
            .chain(extra),
        object.symbols.len(), object.symbols.iter().map(|symbol| BindingDefinition::from(&symbol.definition)),
        Some(borrow_relocation), None, finish,
    )
}

pub(crate) fn encode_native(name: &str, source: &[Section], declared: &[Definition]) -> Result<Vec<u8>> {
    with_sections(
        name, source.len(), 0,
        source.iter().map(|section| CoffSectionView::from_section(section, CoffPayload::Borrowed(&section.bytes))),
        declared.len(), declared.iter().map(BindingDefinition::from),
        Some(borrow_relocation), None, owned_output,
    )
}

pub(crate) fn encode_native_with_imports<'a>(
    name: &str, source: &'a [Section<SectionData<LinkSectionBytes<'_>>>], declared: &'a [Definition],
    imports: &mut NativeImports<'a>,
) -> Result<Vec<u8>> {
    with_sections(
        name, source.len(), 0,
        source.iter().map(|section| CoffSectionView::from_section(section, coff_payload(&section.bytes))),
        declared.len(), declared.iter().map(BindingDefinition::from),
        Some(borrow_relocation), Some(imports), owned_output,
    )
}

enum CoffPayload<'a> {
    Borrowed(&'a [u8]),
    ZeroFill(usize),
    Metadata(&'a MetadataPlan, usize),
}
fn coff_payload<Bytes: AsRef<[u8]>>(data: &SectionData<Bytes>) -> CoffPayload<'_> {
    match data {
        SectionData::Initialized(bytes) => CoffPayload::Borrowed(bytes.as_ref()),
        SectionData::ZeroFill(length) => CoffPayload::ZeroFill(*length),
    }
}

impl CoffSectionView {
    fn extra(name: &str, payload: CoffPayload<'_>, flags: u32) -> Self {
        let (body, byte_length, uninitialized, body_kind) = match payload {
            CoffPayload::Borrowed(bytes) => (bytes.as_ptr().cast(), bytes.len(), 0, CoffBody::Bytes),
            CoffPayload::ZeroFill(length) => (std::ptr::null(), length, 1, CoffBody::Bytes),
            CoffPayload::Metadata(input, length) => (std::ptr::from_ref(input).cast(), length, 0, CoffBody::Metadata),
        };
        Self {
            name: name.as_ptr(), name_length: name.len(), byte_length, flags: u64::from(flags),
            relocation_count: 0, uninitialized, offset: 0, relocation_offset: 0,
            relocations: std::ptr::null(), associated: std::ptr::null(), associated_count: 0,
            owner: 0, symbol: 0, body, body_kind,
        }
    }

    fn with_relocations<R>(mut self, relocations: &[R], associated: &[usize]) -> Self {
        self.relocations = relocations.as_ptr().cast();
        self.relocation_count = relocations.len();
        self.associated = associated.as_ptr();
        self.associated_count = associated.len();
        self
    }

    fn from_section<Bytes>(section: &Section<Bytes>, payload: CoffPayload<'_>) -> Self {
        Self::extra(&section.name, payload, section.flags)
            .with_relocations(&section.relocations, &section.associated)
    }
}

fn with_sections<'a>(
    name: &str, bound_count: usize, extra_count: usize, sections: impl Iterator<Item = CoffSectionView>,
    definition_count: usize, definitions: impl Iterator<Item = BindingDefinition>,
    read_relocation: Option<ReadRelocationView>, imports: Option<&mut NativeImports<'a>>,
    finish: impl FnOnce(CoffOutput<'_>) -> Result<Vec<u8>>,
) -> Result<Vec<u8>> {
    let section_count = bound_count + extra_count;
    encode_coff(
        name, std::ptr::null_mut(), section_count, bound_count, Some(sections),
        definition_count, definitions, read_relocation, imports, finish,
    )
}

struct CoffContext<S, D, F> {
    sections: Option<S>,
    definitions: D,
    finish: Option<F>,
    result: Option<Result<Vec<u8>>>,
}

impl<S, D, F> CoffContext<S, D, F>
where
    S: Iterator<Item = CoffSectionView>,
    D: Iterator<Item = BindingDefinition>,
    F: FnOnce(CoffOutput<'_>) -> Result<Vec<u8>>,
{
    unsafe extern "C" fn section(context: *mut c_void) -> CoffSectionView {
        unsafe { &mut *context.cast::<Self>() }.sections.as_mut().unwrap().next().unwrap()
    }

    unsafe extern "C" fn definition(context: *mut c_void) -> BindingDefinition {
        unsafe { &mut *context.cast::<Self>() }.definitions.next().unwrap()
    }

    unsafe extern "C" fn consume(context: *mut c_void, plan: CoffOutput<'_>) {
        // The destination and observers borrow the B plan during this call.
        let finish = unsafe { &mut *context.cast::<Self>() }.finish.take().unwrap();
        let result = finish(plan);
        unsafe { &mut *context.cast::<Self>() }.result = Some(result);
    }
}

fn encode_coff<'a, S, D, F>(
    name: &str, physical: *mut CoffSectionView, section_count: usize, bound_count: usize, sections: Option<S>,
    definition_count: usize, definitions: D, read_relocation: Option<ReadRelocationView>,
    imports: Option<&mut NativeImports<'a>>, finish: F,
) -> Result<Vec<u8>>
where
    S: Iterator<Item = CoffSectionView>,
    D: Iterator<Item = BindingDefinition>,
    F: FnOnce(CoffOutput<'_>) -> Result<Vec<u8>>,
{
    let next_section = sections.as_ref()
        .map(|_| CoffContext::<S, D, F>::section as unsafe extern "C" fn(*mut c_void) -> CoffSectionView);
    let mut context = CoffContext { sections, definitions, finish: Some(finish), result: None };
    let source = CoffSource {
        name: BindingBytes::new(name.as_bytes()), sections: physical, section_count, bound_count, definition_count,
        next_section, next_definition: CoffContext::<S, D, F>::definition, read_relocation,
    };
    let work = CoffWork {
        context: std::ptr::from_mut(&mut context).cast(),
        consume: CoffContext::<S, D, F>::consume,
        imports: imports.map_or(std::ptr::null_mut(), NativeImports::slot),
    };
    unsafe { coff_with_output(source, work) }.check()?;
    context.result.unwrap()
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

#[repr(C)]
struct CoffOutput<'a> {
    input: CoffInput,
    layout: CoffLayout,
    binding: CoffBindingSource,
    storage: std::marker::PhantomData<&'a [u8]>,
}

impl CoffOutput<'_> {
    fn len(&self) -> usize { self.layout.length }

    /// The caller owns this exclusive, non-overlapping range of len() bytes.
    unsafe fn write(&self, output: *mut u8) {
        unsafe { coff_write(self, output, METADATA_OBJECT); }
    }
}

fn owned_output(plan: CoffOutput<'_>) -> Result<Vec<u8>> {
    let mut output = Vec::with_capacity(plan.len());
    unsafe {
        plan.write(output.as_mut_ptr());
        output.set_len(plan.len());
    }
    Ok(output)
}

pub(super) fn decode<Bytes: super::ReadSection>(b: &super::ObjectBytes, mode: ReadMode) -> Result<Object<Bytes>> {
    let reader = Reader::new(b)?;
    reader.restore(None, None, reader.symbol_table(ReadSymbols::default())?, mode)
}
struct Metadata<'a> {
    input: &'a [u8],
    prefix: MetadataReadPrefix,
    binding_start: usize,
}

impl<'a> Metadata<'a> {
    fn read(input: &'a [u8], sink: MetadataNameSink) -> Result<Self> {
        let mut cursor = MetadataReadCursor::new(input);
        let prefix = unsafe { metadata_read_prefix(&mut cursor, u64::from(FORMAT), sink) };
        prefix.header.error.check()?;
        Ok(Self { input, prefix, binding_start: cursor.position })
    }

    fn project_names(&self, sink: MetadataNameSink) -> Result<()> {
        unsafe { metadata_project_names(self.prefix, sink) }.check()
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
        let mut names = MetadataNames { archive: self.has_archive, ..Default::default() };
        self.metadata.project_names(names.sink(LIBRARIES))?;
        names.check()?;
        for library in &names.libraries {
            let path = Path::new(library);
            if path.is_absolute() && !path.try_exists()? {
                return Ok(None);
            }
        }
        self.reader.restore(None, Some((self.metadata, names.libraries)), self.table, ReadMode::Full).map(Some)
    }
}

#[repr(u32)]
enum HostBuildError { None, Truncated, Placement }

#[repr(C)]
pub(super) struct HostBuildSection {
    index: usize,
    sections: usize,
    start: usize,
    end: usize,
    symbols: usize,
    pub(super) length: usize,
    error: HostBuildError,
}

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
        read_object_names(|context| unsafe {
            object_metadata_sections(
                ReadBytes::new(self.bytes.as_ref()), ReadBytes::new(self.headers), u32::from(include_runtime),
                &mut parts, &mut table, context, validate_object_name,
            )
        })?;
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
    /// The native scanner passes names that belong to loadable sections.
    pub(crate) fn archive_symbols<F: FnMut(&'a str)>(&self, mut emit: F) -> Result<bool> {
        let mut invalid = None::<std::str::Utf8Error>;
        let scan = unsafe {
            archive_exports(
                ReadBytes::new(self.bytes.as_ref()), ReadBytes::new(self.headers), u64::from(FORMAT),
                ArchiveExportSink {
                    names: std::ptr::from_mut(&mut invalid).cast(),
                    validate: validate_object_name,
                    context: std::ptr::from_mut(&mut emit).cast(),
                    emit: emit_archive_export::<F>,
                },
            )
        };
        scan.format_error.check()?;
        if let Some(error) = invalid { return Err(error.into()); }
        scan.module()
    }
    /// 从库成员借用公开接口与合同。完整对象负责代码、重定位和诊断材料。
    pub(crate) fn interface(&self) -> Result<(String, Kind, BTreeMap<String, Vec<u8>>)> {
        let (parts, table) = self.metadata_sections(false)?;
        let mut names = MetadataNames::default();
        let metadata = Metadata::read(self.metadata(parts.metadata)?, names.sink(REQUIREMENTS))?;
        let mut output = MetadataOutput { names, ..Default::default() };
        let context = std::ptr::from_mut(&mut output).cast();
        unsafe { metadata_restore_kind(metadata.prefix.header, MetadataOutput::receiver(context)) };
        output.check()?;
        let (name, kind) = output.identity.take().unwrap();
        let recovery = unsafe {
            metadata_restore_bindings(
                &mut metadata.bindings_cursor(), metadata.prefix.binding_count, 0, context, MetadataOutput::binding,
            )
        };
        recovery.error.check()?;
        output.check()?;
        let bindings = output.bindings;
        let mut exports = BTreeSet::new();
        self.for_each_definition(self.symbol_table(table)?, |symbol| {
            if !bindings.contains_key(symbol) || !exports.insert(symbol) {
                return Err("导出符号缺少模块接口合同".into());
            }
            Ok(())
        })?;
        Ok((name, kind, bindings))
    }

    fn for_each_definition<F: FnMut(&'a str) -> Result<()>>(&self, table: ReadSymbols, mut consume: F) -> Result<()> {
        unsafe extern "C" fn visit<'a, F: FnMut(&'a str) -> Result<()>>(context: *mut c_void, name: ReadBytes) -> u32 {
            let (consume, result) = unsafe { &mut *context.cast::<(&mut F, &mut Result<()>)>() };
            **result = std::str::from_utf8(unsafe { name.borrowed() })
                .map_err(Into::into)
                .and_then(consume);
            u32::from(result.is_ok())
        }

        let mut result = Ok(());
        let mut context = (&mut consume, &mut result);
        let status = unsafe {
            object_definitions(ReadBytes::new(self.bytes.as_ref()), table, std::ptr::from_mut(&mut context).cast(), visit::<F>)
        };
        status.error.check()?;
        result
    }
}
impl<'a> Reader<'a, super::ObjectBytes> {
    /// 借用判等所需的名称，等采用后再恢复完整对象。
    pub(crate) fn reuse_inputs(self) -> Result<ReuseInputs<'a>> {
        let (parts, table) = self.metadata_sections(true)?;
        let metadata = Metadata::read(self.metadata(parts.metadata)?, MetadataNames::default().sink(0))?;
        let mut invalid = None::<std::str::Utf8Error>;
        let read = unsafe {
            reuse_import_names(
                ReadBytes::new(self.bytes.as_ref()),
                table,
                metadata.bindings_cursor(),
                metadata.prefix.binding_count,
                std::ptr::from_mut(&mut invalid).cast(),
                validate_object_name,
            )
        };
        read.metadata_error.check()?;
        read.object_error.check()?;
        if let Some(error) = invalid { return Err(error.into()); }
        Ok(ReuseInputs {
            imports: read.names,
            reader: self,
            metadata,
            table: read.table,
            has_archive: !parts.runtime.bytes.is_null(),
        })
    }
    /// 非根资源侧库来自原编译产物；其C符号沿真实ABI恢复，不消费B公开合同。
    pub(crate) fn native<Bytes: super::ReadSection>(&self, name: &str) -> Result<Object<Bytes>> {
        self.restore(Some(name), None, self.symbol_table(ReadSymbols::default())?, ReadMode::Link { stack: false })
    }
}
#[repr(C)]
struct MetadataRecovery { error: MetadataReadError, complete: u32 }

#[repr(C)]
struct MetadataReceiver {
    context: *mut c_void,
    kind: unsafe extern "C" fn(*mut c_void, MetadataReadHeader) -> u32,
    valid_text: ValidateObjectName,
    binding: unsafe extern "C" fn(*mut c_void, MetadataReadBinding, u32) -> u32,
    resource: unsafe extern "C" fn(*mut c_void, ReadBytes, MetadataReadResourceBody),
    code: unsafe extern "C" fn(*mut c_void, ReadBytes),
}

#[derive(Default)]
struct MetadataOutput {
    names: MetadataNames,
    identity: Option<(String, Kind)>,
    bindings: BTreeMap<String, Vec<u8>>,
    resources: Option<ResourceBinding>,
    error: Option<Box<dyn std::error::Error>>,
}

impl MetadataOutput {
    fn receiver(context: *mut c_void) -> MetadataReceiver {
        MetadataReceiver {
            context, kind: Self::kind, valid_text: Self::validate_text, binding: Self::binding,
            resource: Self::resource, code: Self::code,
        }
    }

    fn name_sink(context: *mut c_void, group: MetadataNameGroup) -> MetadataNameSink {
        MetadataNameSink { context, emit: Self::name, groups: group as u32 }
    }

    unsafe extern "C" fn name(
        context: *mut c_void, group: MetadataNameGroup, text: ReadBytes, requirement: ReadRequirementKind,
    ) {
        let output = unsafe { &mut *context.cast::<Self>() };
        unsafe { consume_metadata_name(std::ptr::from_mut(&mut output.names).cast(), group, text, requirement) };
    }

    fn check(&mut self) -> Result<()> {
        self.error.take().map_or(Ok(()), Err)
    }

    unsafe extern "C" fn kind(context: *mut c_void, header: MetadataReadHeader) -> u32 {
        let output = unsafe { &mut *context.cast::<Self>() };
        let text = |value| unsafe { validated_text(value) };
        let kind = match header.kind {
            ReadObjectKind::Application => Kind::Application { stack_bytes: header.stack as u32 },
            ReadObjectKind::Library => Kind::Library {
                prefix: text(header.prefix).to_owned(),
                header: text(header.header).to_owned(),
                binding: text(header.binding).to_owned(),
            },
            ReadObjectKind::Module => Kind::Module {
                interface: text(header.interface).into(),
                requirements: Arc::new(std::mem::take(&mut output.names.requirements)),
                stack_bytes: header.stack as u32,
            },
        };
        match output.names.check() {
            Ok(()) => {
                output.identity = Some((text(header.name).to_owned(), kind));
                1
            }
            Err(error) => { output.error = Some(error); 0 }
        }
    }

    unsafe extern "C" fn validate_text(context: *mut c_void, text: ReadBytes) -> u32 {
        let output = unsafe { &mut *context.cast::<Self>() };
        match std::str::from_utf8(unsafe { text.borrowed() }) {
            Ok(_) => 1,
            Err(error) => { output.error = Some(error.into()); 0 }
        }
    }

    unsafe extern "C" fn binding(context: *mut c_void, item: MetadataReadBinding, same_producer: u32) -> u32 {
        let output = unsafe { &mut *context.cast::<Self>() };
        match read_text(item.name).and_then(|name| {
            let input = unsafe { item.value.borrowed() };
            let bytes = crate::codec::contracts::compiled_function::read_function_contract(input, same_producer != 0)?;
            Ok((name, bytes))
        }) {
            Ok((name, bytes)) => { output.bindings.insert(name, bytes); 1 }
            Err(error) => { output.error = Some(error); 0 }
        }
    }

    unsafe extern "C" fn resource(context: *mut c_void, prefix: ReadBytes, body: MetadataReadResourceBody) {
        let output = unsafe { &mut *context.cast::<Self>() };
        output.resources = Some(ResourceBinding {
            prefix: unsafe { validated_text(prefix) }.to_owned(),
            types: body.types as u32,
            programs: body.programs as u32,
            abi: unsafe { body.abi.borrowed() }.to_vec(),
            code: Vec::new(),
        });
    }

    unsafe extern "C" fn code(context: *mut c_void, text: ReadBytes) {
        let output = unsafe { &mut *context.cast::<Self>() };
        output.resources.as_mut().unwrap().code.push(unsafe { validated_text(text) }.to_owned());
    }

}

// All callers borrow the reader input for the synchronous restore and only
// use this after the same name passed its UTF-8 consumer.
unsafe fn validated_text<'a>(bytes: ReadBytes) -> &'a str {
    unsafe { std::str::from_utf8_unchecked(bytes.borrowed()) }
}

#[repr(C)]
struct RestoreRelocations { values: *const Relocation, count: usize }
#[repr(C)]
struct RestoreSource {
    input: ReadBytes,
    headers: ReadBytes,
    table: ReadSymbols,
    native_name: ReadBytes,
    reused_prefix: *const MetadataReadPrefix,
    reused_cursor: MetadataReadCursor,
    format: u64,
    relocation_stride: usize,
    stack_output: u32,
}
#[repr(C)]
struct RestoreObjectSink<'a> {
    context: *mut c_void,
    name_context: *mut c_void,
    symbol_name: ValidateSymbolName,
    section_name: ValidateObjectName,
    archive: unsafe extern "C" fn(*mut c_void, ReadBytes),
    section: unsafe extern "C" fn(*mut c_void, ReadBytes, ReadBytes, u64, usize),
    associate: unsafe extern "C" fn(*mut c_void, usize, usize),
    relocation: unsafe extern "C" fn(*mut c_void, usize, usize, u32, ObjectTarget<'a>),
    relocated: unsafe extern "C" fn(*mut c_void, usize) -> RestoreRelocations,
    bind_import: unsafe extern "C" fn(*mut c_void, ReadBytes, u32) -> u32,
    take_contract: unsafe extern "C" fn(*mut c_void, ReadBytes) -> u32,
    definition: unsafe extern "C" fn(*mut c_void, ObjectSymbol<'a>, usize, u32),
    frame: unsafe extern "C" fn(*mut c_void, MetadataReadFrame),
    call: unsafe extern "C" fn(*mut c_void, MetadataReadCall),
}
#[repr(C)]
struct RestoreObjectStatus { format: ReadError, object: ObjectReadError, metadata: MetadataReadError }
unsafe extern "C" {
    #[link_name = "bootstrap.object_read::restore_object"]
    fn restore_object(source: RestoreSource, sink: RestoreObjectSink<'_>,
        names: MetadataNameSink, metadata: MetadataReceiver,
    ) -> RestoreObjectStatus;
}

struct ObjectOwner<'reader, 'input, Bytes> {
    reader: &'reader Reader<'input, super::ObjectBytes>,
    metadata: *mut MetadataOutput,
    sections: Vec<Section<SectionData<Bytes>>>,
    symbols: Vec<Symbol>,
    archive: Option<super::ObjectBytes>,
    contract: Option<(String, Vec<u8>)>,
    stack: Vec<stack::Frame>,
}

impl<'input, Bytes: super::ReadSection> ObjectOwner<'_, 'input, Bytes> {
    fn sink(&mut self, invalid: &mut Option<std::str::Utf8Error>) -> RestoreObjectSink<'input> {
        RestoreObjectSink {
            context: std::ptr::from_mut(self).cast(),
            name_context: std::ptr::from_mut(invalid).cast(),
            symbol_name: validate_symbol_name, section_name: validate_object_name,
            archive: Self::archive, section: Self::section, associate: Self::associate,
            relocation: Self::relocation, relocated: Self::relocated,
            bind_import: Self::bind_import, take_contract: Self::take_contract,
            definition: Self::definition, frame: Self::frame, call: Self::call,
        }
    }

    unsafe extern "C" fn archive(context: *mut c_void, range: ReadBytes) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        let bytes = owner.reader.bytes;
        let start = range.bytes.addr() - bytes.as_ptr().addr();
        owner.archive = Some(bytes.slice(start..start + range.length));
        unsafe { &mut *owner.metadata }.names.archive = true;
    }

    unsafe extern "C" fn section(context: *mut c_void, name: ReadBytes, body: ReadBytes, flags: u64, zero_fill: usize) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        let bytes = if zero_fill == 0 {
            SectionData::Initialized(Bytes::from_coff(owner.reader.bytes, unsafe { body.borrowed() }))
        } else {
            SectionData::ZeroFill(zero_fill)
        };
        owner.sections.push(Section {
            associated: Vec::new(), name: unsafe { validated_text(name) }.to_owned(),
            #[cfg(feature = "compiler")]
            layout: None,
            bytes, flags: flags as u32, relocations: Vec::new(),
        });
    }

    unsafe extern "C" fn associate(context: *mut c_void, parent: usize, child: usize) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        owner.sections[parent].associated.push(child);
    }

    unsafe extern "C" fn relocation(
        context: *mut c_void, section: usize, offset: usize, kind: u32, value: ObjectTarget<'input>,
    ) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        let target = match value.kind {
            ObjectTargetKind::Section => Target::Section(value.section, value.value as u32),
            ObjectTargetKind::Import => {
                let (dll, name) = unsafe { value.import_names() };
                Target::Import(Import { dll: dll.to_owned(), name: name.to_owned() })
            }
            ObjectTargetKind::Symbol => Target::Symbol(unsafe { validated_text(value.name) }.to_owned()),
        };
        owner.sections[section].relocations.push(Relocation { offset, kind: kind as u16, target });
    }

    unsafe extern "C" fn relocated(context: *mut c_void, section: usize) -> RestoreRelocations {
        let owner = unsafe { &*context.cast::<Self>() };
        let records = &owner.sections[section].relocations;
        RestoreRelocations { values: records.as_ptr(), count: records.len() }
    }

    unsafe extern "C" fn bind_import(context: *mut c_void, name: ReadBytes, native: u32) -> u32 {
        let owner = unsafe { &*context.cast::<Self>() };
        let bindings = &mut unsafe { &mut *owner.metadata }.bindings;
        let name = unsafe { validated_text(name) };
        if native != 0 {
            bindings.entry(name.to_owned()).or_default();
            1
        } else {
            u32::from(bindings.contains_key(name))
        }
    }

    unsafe extern "C" fn take_contract(context: *mut c_void, name: ReadBytes) -> u32 {
        let owner = unsafe { &mut *context.cast::<Self>() };
        let metadata = unsafe { &mut *owner.metadata };
        owner.contract = metadata.bindings.remove_entry(unsafe { validated_text(name) });
        u32::from(owner.contract.is_some())
    }

    unsafe extern "C" fn definition(context: *mut c_void, symbol: ObjectSymbol<'input>, section: usize, native: u32) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        let (name, contract) = if native != 0 {
            (unsafe { symbol.validated_name() }.to_owned(), Vec::new())
        } else {
            owner.contract.take().unwrap()
        };
        owner.symbols.push(Symbol {
            definition: Definition { name, section, value: symbol.value, function: symbol.is_function() },
            contract,
        });
    }

    unsafe extern "C" fn frame(context: *mut c_void, frame: MetadataReadFrame) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        owner.stack.push(stack::Frame {
            name: unsafe { validated_text(frame.name) }.to_owned(),
            coff: (frame.has_coff != 0).then_some((frame.section as usize, frame.start as u32)),
            local: frame.local as u32,
            calls: Vec::with_capacity(frame.calls as usize),
        });
    }

    unsafe extern "C" fn call(context: *mut c_void, call: MetadataReadCall) {
        let owner = unsafe { &mut *context.cast::<Self>() };
        let call = match call.kind {
            ReadCallKind::Reference => stack::Call::Reference { relocation: call.offset as usize, tail: false },
            ReadCallKind::Tail => stack::Call::Reference { relocation: call.offset as usize, tail: true },
            ReadCallKind::Indirect => stack::Call::Indirect,
            ReadCallKind::Unreported => stack::Call::Unreported(unsafe { validated_text(call.reason) }.to_owned()),
        };
        owner.stack.last_mut().unwrap().calls.push(call);
    }
}

impl Reader<'_, super::ObjectBytes> {
    fn restore<Bytes: super::ReadSection>(&self, native: Option<&str>,
        reuse: Option<(Metadata<'_>, Vec<String>)>, table: ReadSymbols, mode: ReadMode,
    ) -> Result<Object<Bytes>> {
        let (name_group, stack_output) = match mode {
            ReadMode::Full => (MetadataNameGroup::Requirement, true),
            ReadMode::Link { stack } => (MetadataNameGroup::RequirementText, stack),
        };
        let (reused, libraries) = match reuse {
            Some((reused, libraries)) => (Some(reused), libraries),
            None => (None, Vec::new()),
        };
        let mut output = MetadataOutput { names: MetadataNames { libraries, ..Default::default() }, ..Default::default() };
        let metadata: *mut c_void = std::ptr::from_mut(&mut output).cast();
        let mut owner = ObjectOwner {
            reader: self, metadata: metadata.cast(), sections: Vec::new(), symbols: Vec::new(),
            archive: None, contract: None, stack: Vec::new(),
        };
        let source = RestoreSource {
            input: ReadBytes::new(self.bytes.as_ref()),
            headers: ReadBytes::new(self.headers),
            table,
            native_name: native.map_or_else(ReadBytes::default, |name| ReadBytes::new(name.as_bytes())),
            reused_prefix: reused.as_ref().map_or(std::ptr::null(), |meta| &raw const meta.prefix),
            reused_cursor: reused.as_ref().map_or_else(|| MetadataReadCursor::new(&[]), Metadata::bindings_cursor),
            format: u64::from(FORMAT), relocation_stride: size_of::<Relocation>(), stack_output: u32::from(stack_output),
        };
        let mut invalid = None;
        let status = unsafe {
            restore_object(source, owner.sink(&mut invalid),
                MetadataOutput::name_sink(metadata, name_group), MetadataOutput::receiver(metadata))
        };
        status.format.check()?;
        status.object.check()?;
        status.metadata.check()?;
        if let Some(error) = invalid { return Err(error.into()); }
        output.check()?;

        let (name, kind) = output.identity.unwrap();
        let archive = owner.archive.map(|bytes| Archive {
            bytes, libraries: output.names.libraries, exports: output.names.exports, resources: output.resources,
        });
        Ok(Object {
            name, kind, archive, symbols: owner.symbols, imports: output.bindings,
            sections: owner.sections, stack: owner.stack,
        })
    }
}

#[cfg(feature = "compiler")]
pub(super) mod facts;

pub(super) mod stack_report {
    use super::{BindingBytes, BindingDefinition, BindingRelocation, Definition, Section, SectionData, borrow_relocation};
    use crate::{ir::dataflow::Span, json::ArtifactSink, linker::{CombineIssue, CombineSource}, object::stack::{Call, Frame}};
    use std::ffi::c_void;

    #[repr(C)]
    struct Position { section: u64, start: u32, present: u32 }

    #[repr(C)]
    struct FrameInfo { name: BindingBytes, position: Position, calls: u64, local: u32 }

    #[repr(C)]
    struct CallInfo {
        name: BindingBytes, dll: BindingBytes, section: u64, start: u32,
        kind: u32, target: u32, relocation: usize,
    }

    #[repr(C)]
    struct StackSource { frames: Span, symbols: Span, sections: Span }

    #[repr(C)]
    struct Report {
        name: BindingBytes, budget: u64, reserve: u64, has_budget: u32, has_reserve: u32,
        runtime: u32, runtime_library: BindingBytes,
    }

    #[repr(C)]
    struct Host {
        frame: unsafe extern "C" fn(*const Frame) -> FrameInfo,
        call: unsafe extern "C" fn(*const Frame, usize) -> CallInfo,
        symbol: unsafe extern "C" fn(*const Definition) -> BindingDefinition,
        section: unsafe extern "C" fn(*const c_void) -> Span,
        relocation: unsafe extern "C" fn(*const c_void, usize) -> BindingRelocation,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.stack_report::report"]
        fn write_report(source: StackSource, report: Report, sink: ArtifactSink, host: Host);
        #[link_name = "bootstrap.stack_report::combined_report"]
        fn write_combined_report(source: CombineSource, report: Report, sink: ArtifactSink, host: Host) -> CombineIssue;
    }

    unsafe extern "C" fn frame(value: *const Frame) -> FrameInfo {
        let frame = unsafe { &*value };
        let position = frame.coff.map_or(Position { section: 0, start: 0, present: 0 },
            |(section, start)| Position { section: section as u64, start, present: 1 });
        FrameInfo { name: BindingBytes::new(frame.name.as_bytes()), position, calls: frame.calls.len() as u64, local: frame.local }
    }

    unsafe extern "C" fn call(frame: *const Frame, index: usize) -> CallInfo {
        let (kind, relocation, name) = match &unsafe { &*frame }.calls[index] {
            Call::Reference { relocation, tail } => (u32::from(*tail), *relocation, ""),
            Call::Indirect => (2, 0, ""),
            Call::Unreported(reason) => (3, 0, reason.as_str()),
        };
        CallInfo { name: BindingBytes::new(name.as_bytes()), dll: BindingBytes::new(&[]),
            section: 0, start: 0, kind, target: 0, relocation }
    }

    unsafe extern "C" fn symbol(value: *const Definition) -> BindingDefinition {
        unsafe { &*value }.into()
    }

    unsafe extern "C" fn section<Bytes>(value: *const c_void) -> Span {
        Span::slice(&unsafe { &*value.cast::<Section<SectionData<Bytes>>>() }.relocations)
    }

    fn host<Bytes>() -> Host {
        Host { frame, call, symbol, section: section::<Bytes>, relocation: borrow_relocation }
    }

    fn request(name: &str, budget: Option<u64>, reserve: Option<u64>, runtime: bool, runtime_library: &str) -> Report {
        Report { name: BindingBytes::new(name.as_bytes()), budget: budget.unwrap_or(0), reserve: reserve.unwrap_or(0),
            has_budget: budget.is_some().into(), has_reserve: reserve.is_some().into(),
            runtime: runtime.into(), runtime_library: BindingBytes::new(runtime_library.as_bytes()) }
    }

    pub(crate) fn report<Bytes>(
        name: &str, frames: &[Frame], symbols: Span, sections: &[Section<SectionData<Bytes>>],
        budget: Option<u64>, reserve: Option<u64>, runtime: bool, runtime_library: &str,
    ) -> String {
        let source = StackSource { frames: Span::slice(frames), symbols, sections: Span::slice(sections) };
        let mut output = String::new();
        unsafe { write_report(source, request(name, budget, reserve, runtime, runtime_library), ArtifactSink::string(&mut output), host::<Bytes>()); }
        output
    }

    pub(crate) fn report_combined(source: CombineSource, name: &str, budget: Option<u64>, reserve: Option<u64>,
        runtime: bool) -> crate::linker::Result<String> {
        let mut output = String::new();
        unsafe { write_combined_report(source, request(name, budget, reserve, runtime, ""),
            ArtifactSink::string(&mut output), host::<usize>()) }.result()?;
        Ok(output)
    }
}
#[repr(C)]
struct NativeArchiveWrite {
    bytes: crate::file_bytes::FileBytes,
    archive: super::static_library::ArchiveError,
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
    #[link_name = "bootstrap.native_import::collect_host_archive"]
    fn collect_host_archive(members: *const super::static_library::MemberRow, count: usize,
        format: u64, runtime: BindingBytes) -> HostArchiveProduct;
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

    fn slot(&mut self) -> *mut c_void {
        std::ptr::from_mut(&mut self.rows).cast()
    }

    pub(crate) fn archive(self) -> Result<crate::file_bytes::FileBytes> {
        let runtime = BindingBytes::new(crate::resource::RUNTIME_LIBRARY.as_bytes());
        unsafe { write_native_archive(self.rows, runtime) }.finish()
    }
}

impl Drop for NativeImports<'_> {
    fn drop(&mut self) {
        unsafe { release_imports(self.rows); }
    }
}

pub(super) fn host_archive_bytes(members: &[super::static_library::MemberRow]) -> Result<crate::file_bytes::FileBytes> {
    let product = unsafe {
        collect_host_archive(members.as_ptr(), members.len(), u64::from(FORMAT),
            BindingBytes::new(crate::resource::RUNTIME_LIBRARY.as_bytes()))
    };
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
