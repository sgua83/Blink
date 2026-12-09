//! 标准 COFF 静态库保存原对象；目录归库所有，实际符号绑定仍归链接器。
use super::{Kind, Object, ReadMode, ReadSection, Result, coff};
use crate::file_bytes::FileBytes;
use std::{collections::BTreeMap, ops::{Deref, Range}, path::Path, ptr::NonNull, sync::Arc};
fn has_signature(bytes: &[u8]) -> bool {
    unsafe { archive_has_signature(bytes.as_ptr(), bytes.len()) }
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
            Self::Library(library) => (0..library.member_count())
                .filter_map(|index| {
                    let member=library.member(index);
                    (member.available!=0).then(|| {
                        let (name,bytes)=library.member_bytes(member.member);
                        member_object(name, &bytes, library.native, ReadMode::Full)
                    })
                }).collect(),
        }
    }
}
/// The compiled declarations and contracts consumed by source compilation.
pub struct CompiledInterface {
    pub(crate) name: String,
    pub(crate) kind: Kind,
    pub(crate) definitions: BTreeMap<String, Vec<u8>>,
}

impl CompiledInterface {
    /// Reads source-facing interfaces in the original COFF input order.
    pub fn read(path: &Path) -> Result<Vec<Self>> {
        let bytes = FileBytes::read_path(path)?;
        if !has_signature(&bytes) {
            return Ok(vec![read_interface(&bytes)?]);
        }
        let members = list_archive_members(&bytes)?;
        let mut interfaces = Vec::with_capacity(members.as_slice().len());
        for member in members.as_slice() {
            interfaces.push(read_member_interface(
                member.name.validated_name(&bytes), member.body.bytes(&bytes),
            )?);
        }
        Ok(interfaces)
    }
}

fn read_interface(bytes: &[u8]) -> Result<CompiledInterface> {
    let (name, kind, definitions) = coff::Reader::new(bytes)?.interface()?;
    Ok(CompiledInterface { name, kind, definitions })
}

fn read_member_interface(name: &str, bytes: &[u8]) -> Result<CompiledInterface> {
    read_interface(bytes).map_err(|error| format!("静态库成员 {name}：{error}").into())
}

#[derive(Clone)]
enum Storage {
    Captured(Arc<FileBytes>),
    Generated(Arc<Vec<u8>>),
}

// The original snapshot owns storage. Each consumer holds the range it reads.
#[derive(Clone)]
pub(crate) struct ObjectBytes {
    storage: Storage,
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
        Self { storage: Storage::Captured(Arc::new(bytes)), range }
    }

    pub(crate) fn decode_input<Bytes: ReadSection, Output>(
        self,
        mode: ReadMode,
        object: impl FnOnce(Object<Bytes>) -> Output,
        library: impl FnOnce(Library) -> Output,
    ) -> Result<Output> {
        if has_signature(&self) {
            Ok(library(Library::decode(self, false)?))
        } else {
            Ok(object(coff::decode(&self, mode)?))
        }
    }

    pub(super) fn generated(bytes: Vec<u8>) -> Self {
        let range = 0..bytes.len();
        Self { storage: Storage::Generated(Arc::new(bytes)), range }
    }

    pub(super) fn slice(&self, range: Range<usize>) -> Self {
        let start = self.range.start;
        Self { storage: self.storage.clone(), range: start + range.start..start + range.end }
    }
}

impl Deref for ObjectBytes {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        let bytes: &[u8] = match &self.storage {
            Storage::Captured(bytes) => bytes,
            Storage::Generated(bytes) => bytes,
        };
        &bytes[self.range.clone()]
    }
}

impl AsRef<[u8]> for ObjectBytes {
    fn as_ref(&self) -> &[u8] { self }
}

#[derive(Clone, Copy)]
pub(crate) struct Member<'a> {
    name: &'a str,
    bytes: &'a [u8],
}

fn member_object<Bytes: ReadSection>(name: &str, bytes: &ObjectBytes, native: bool, mode: ReadMode) -> Result<Object<Bytes>> {
    (if native {coff::Reader::new(bytes)?.native(name)} else {coff::decode(bytes, mode)})
        .map_err(|error|format!("静态库成员 {name}：{error}").into())
}
pub struct Library {
    directory: NonNull<std::ffi::c_void>,
    bytes: ObjectBytes,
    native: bool,
}
impl Library {
    pub(crate) fn interfaces(&self) -> impl Iterator<Item = Result<CompiledInterface>> + '_ {
        (0..self.member_count()).filter_map(move |index| {
            let member = self.member(index);
            (member.available != 0).then(|| {
                let member = member.member;
                read_member_interface(member.name.validated_name(&self.bytes), member.body.bytes(&self.bytes))
            })
        })
    }
}

// The compiler moves this unique directory into its native worker. B keeps
// only CRT allocations and immutable input ranges; mutation requires &mut Self.
unsafe impl Send for Library {}
impl Drop for Library {
    fn drop(&mut self) { unsafe {library_destroy(self.directory.as_ptr());} }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveRange { start: usize, length: usize }
impl ArchiveRange {
    fn range(self) -> Range<usize> { self.start..self.start + self.length }
    fn bytes<'a>(&self, bytes: &'a [u8]) -> &'a [u8] { &bytes[self.range()] }
    fn validated_name<'a>(&self, bytes: &'a [u8]) -> &'a str {
        // B hands off this name only after the UTF-8 receiver accepts it.
        unsafe { std::str::from_utf8_unchecked(self.bytes(bytes)) }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadMember { name: ArchiveRange, body: ArchiveRange }
#[repr(u32)]
#[derive(Clone, Copy)]
enum ArchiveReadError {
    None, Truncated, Header, Decimal, MissingDirectory, ZeroIndex,
    IndexRange, StringOffset, UnterminatedString, UnterminatedName, MemberOffset, Receiver, Allocation, Signature,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadResult { error: ArchiveReadError, at: usize, invalid_name: ArchiveRange }
#[repr(C)]
struct ArchiveMemberList { members: *mut ArchiveReadMember, count: usize, read: ArchiveReadResult }
impl ArchiveMemberList {
    fn as_slice(&self) -> &[ArchiveReadMember] {
        if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.members, self.count) } }
    }
}
impl Drop for ArchiveMemberList {
    fn drop(&mut self) { unsafe { release_member_list(self.members); } }
}
#[repr(C)]
struct ArchiveLoad {
    library: *mut std::ffi::c_void,
    read: ArchiveReadResult,
}
unsafe extern "C" {
    #[link_name = "bootstrap.archive::has_signature"]
    fn archive_has_signature(bytes: *const u8, length: usize) -> bool;
    #[link_name = "bootstrap.archive::load"]
    fn archive_load(bytes: *const u8, length: usize, recognized: bool) -> ArchiveLoad;
    #[link_name = "bootstrap.archive::list_members"]
    fn archive_list_members(bytes: *const u8, length: usize) -> ArchiveMemberList;
    #[link_name = "bootstrap.archive::release_member_list"]
    fn release_member_list(members: *mut ArchiveReadMember);
    #[link_name="bootstrap.archive::library_member_count"]
    fn library_member_count(library:*mut std::ffi::c_void)->usize;
    #[link_name="bootstrap.archive::library_member"]
    fn library_member(library:*mut std::ffi::c_void,index:usize)->ArchiveMemberState;
    #[link_name="bootstrap.archive::library_take"]
    fn library_take(library:*mut std::ffi::c_void,name:*const u8,length:usize)->ArchiveSelection;
    #[link_name="bootstrap.archive::library_destroy"]
    fn library_destroy(library:*mut std::ffi::c_void);
}
#[repr(C)]
struct ArchiveMemberState {member:ArchiveReadMember,available:u32}
#[repr(C)]
struct ArchiveSelection {member:ArchiveReadMember,result:u32}

fn archive_read_result(bytes: &[u8], result: ArchiveReadResult) -> Result<()> {
    if matches!(result.error, ArchiveReadError::Receiver) && result.invalid_name.length > 0 {
        return Err(std::str::from_utf8(result.invalid_name.bytes(bytes)).unwrap_err().into());
    }
    let message=match result.error {
        ArchiveReadError::None => return Ok(()),
        ArchiveReadError::Truncated => "静态库被截断",
        ArchiveReadError::Header => "静态库成员头错误",
        ArchiveReadError::Decimal => "静态库十进制成员大小或名称偏移错误",
        ArchiveReadError::MissingDirectory => "COFF 静态库缺少第二链接成员",
        ArchiveReadError::ZeroIndex => "静态库成员索引为零",
        ArchiveReadError::IndexRange => "静态库成员索引越界",
        ArchiveReadError::StringOffset => "静态库字符串偏移错误",
        ArchiveReadError::UnterminatedString => "静态库字符串未终止",
        ArchiveReadError::UnterminatedName => "静态库成员名未终止",
        ArchiveReadError::MemberOffset => "静态库成员偏移超出 COFF 格式",
        ArchiveReadError::Receiver => "静态库输出接收失败",
        ArchiveReadError::Signature => "COFF 静态库签名错误",
        ArchiveReadError::Allocation => return Err("静态库目录内存分配失败".into()),
    };
    Err(format!("{message}（归档字节偏移 {}）",result.at).into())
}
impl Library {
    pub(crate) fn native(bytes:ObjectBytes)->Result<Self> {
        Self::decode(bytes, true)
    }
    fn decode(bytes: ObjectBytes, native: bool) -> Result<Self> {
        // File input passed archive classification. The embedded range arrives from its COFF section.
        let recognized = !native;
        let result = unsafe { archive_load(bytes.as_ptr(), bytes.len(), recognized) };
        archive_read_result(&bytes, result.read)?;
        // Successful load transfers the directory while the original bytes stay owned here.
        let directory = unsafe { NonNull::new_unchecked(result.library) };
        Ok(Self { directory, bytes, native })
    }
    fn member_count(&self)->usize {unsafe{library_member_count(self.directory.as_ptr())}}
    fn member(&self,index:usize)->ArchiveMemberState {unsafe{library_member(self.directory.as_ptr(),index)}}
    fn member_bytes(&self,member:ArchiveReadMember)->(&str,ObjectBytes) {
        (member.name.validated_name(&self.bytes),self.bytes.slice(member.body.range()))
    }
    pub(crate) fn extract<Bytes: ReadSection>(&mut self, symbol: &str, stack_output: bool) -> Result<Option<Object<Bytes>>> {
        let selected=unsafe{library_take(self.directory.as_ptr(),symbol.as_ptr(),symbol.len())};
        match selected.result {
            0=>return Ok(None),
            1=>{},
            _=>return Err("静态库目录未指向对象成员".into()),
        }
        let (name,bytes)=self.member_bytes(selected.member);
        let object=member_object(name, &bytes, self.native, ReadMode::Link { stack: stack_output })?;
        if !matches!(object.kind,Kind::Module{..}) {
            return Err(format!("静态库成员 {name} 不是独立模块").into());
        }
        Ok(Some(object))
    }
}
#[repr(u32)]
pub(super) enum ArchiveError {
    None, MemberField, MemberOffset, SymbolCount, MemberCount, MemberIndex, Allocation, Source,
}
impl ArchiveError {
    pub(super) fn check(self) -> Result<()> {
        match self {
            ArchiveError::None => Ok(()),
            ArchiveError::MemberField => Err("静态库成员头字段超出 COFF 格式".into()),
            ArchiveError::MemberOffset => Err("静态库成员偏移超出 COFF u32 范围".into()),
            ArchiveError::SymbolCount => Err("静态库符号数量超出 COFF u32 范围".into()),
            ArchiveError::MemberCount => Err("静态库成员数量超出 COFF u32 范围".into()),
            ArchiveError::MemberIndex => Err("静态库符号的成员编号超出 COFF u16 范围".into()),
            ArchiveError::Allocation => Err("静态库写出内存分配失败".into()),
            ArchiveError::Source => Err("静态库成员生成失败".into()),
        }
    }
}

fn list_archive_members(source: &[u8]) -> Result<ArchiveMemberList> {
    let list = unsafe { archive_list_members(source.as_ptr(), source.len()) };
    archive_read_result(source, list.read)?;
    Ok(list)
}

fn member_rows(sources: &[MemberSource<'_>]) -> Vec<MemberRow> {
    sources.iter().flat_map(MemberSource::members)
        .map(|member| MemberRow {
            name: coff::ReadBytes::new(member.name.as_bytes()),
            input: coff::ReadBytes::new(member.bytes),
        }).collect()
}

/// 将已编译模块保存为标准 COFF 静态库；原对象字节保持，不调用编译器。
pub fn archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    let sources = member_sources(inputs)?;
    write_archive_file(path, &coff::module_archive_bytes(&member_rows(&sources))?)
}

/// Publish the compiled modules and their native import members for static host linking.
pub fn host_archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    let sources = member_sources(inputs)?;
    write_archive_file(path, &coff::host_archive_bytes(&member_rows(&sources))?)
}

fn write_archive_file(path: &Path, output: &[u8]) -> Result<()> {
    if let Some(parent) = path.parent() {
        crate::file_bytes::create_dir_all(parent)?;
    }
    crate::file_bytes::write(path, output)?;
    Ok(())
}

#[repr(C)]
pub(super) struct MemberRow {
    name: coff::ReadBytes,
    input: coff::ReadBytes,
}

pub(crate) struct MemberSource<'a> {
    bytes: FileBytes,
    members: MemberRanges<'a>,
}

enum MemberRanges<'a> {
    Object(&'a str),
    Archive(Vec<ArchiveReadMember>),
}

impl MemberSource<'_> {
    pub(crate) fn members(&self) -> impl Iterator<Item = Member<'_>> + Clone {
        let bytes = &*self.bytes;
        let (object, archive) = match &self.members {
            MemberRanges::Object(name) => (Some(Member { name, bytes }), &[][..]),
            MemberRanges::Archive(members) => (None, members.as_slice()),
        };
        object.into_iter().chain(archive.iter().map(move |member| Member {
            name: member.name.validated_name(bytes),
            bytes: member.body.bytes(bytes),
        }))
    }
}

pub(crate) fn member_sources(inputs: &[impl AsRef<Path>]) -> Result<Vec<MemberSource<'_>>> {
    let mut sources = Vec::new();
    for input in inputs {
        let input = input.as_ref();
        let bytes = FileBytes::read_path(input)?;
        let members = if has_signature(&bytes) {
            let list = list_archive_members(&bytes)?;
            let ranges = list.as_slice().to_vec();
            if ranges.is_empty() { continue; }
            MemberRanges::Archive(ranges)
        } else {
            let name = input.file_name()
                .and_then(|name| name.to_str())
                .ok_or("静态库输入名不是 UTF-8")?;
            MemberRanges::Object(name)
        };
        sources.push(MemberSource { bytes, members });
    }
    Ok(sources)
}
