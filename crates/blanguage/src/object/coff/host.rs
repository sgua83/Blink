//! Native host archive members borrow the original COFF inputs.
use super::*;
use crate::object::static_library::MemberView;
use std::marker::PhantomData;

#[repr(u32)]
enum HostMemberKind { Borrowed, Trimmed, Generated }

#[repr(C)]
pub(in crate::object) struct HostArchiveMember {
    name: ReadBytes,
    bytes: ReadBytes,
    symbols: *mut c_void,
    build: HostBuildSection,
    kind: HostMemberKind,
}

impl HostArchiveMember {
    pub(in crate::object) fn name(&self) -> &str {
        // The original name was valid UTF-8. Generated names append ASCII.
        unsafe { validated_text(self.name) }
    }

    pub(in crate::object) fn output_length(&self) -> usize {
        match self.kind {
            HostMemberKind::Trimmed => self.build.length,
            HostMemberKind::Borrowed | HostMemberKind::Generated => self.bytes.length,
        }
    }

    pub(in crate::object) fn declare(&self, writer: *mut c_void) {
        unsafe { declare_host_member(self, writer); }
    }

    pub(in crate::object) unsafe fn write(&self, output: *mut u8) {
        unsafe { write_host_archive_member(self, output); }
    }
}

/// The member table holds borrowed names and bytes until the final archive finishes.
#[repr(C)]
#[derive(Default)]
pub(crate) struct HostMembers<'a> {
    rows: *const HostArchiveMember,
    count: usize,
    capacity: usize,
    source: PhantomData<&'a [u8]>,
}

impl HostMembers<'_> {
    pub(crate) fn views(&self) -> impl Iterator<Item = MemberView<'_>> + Clone {
        let rows = if self.count == 0 { &[] } else {
            unsafe { std::slice::from_raw_parts(self.rows, self.count) }
        };
        rows.iter().map(MemberView::host)
    }
}

impl Drop for HostMembers<'_> {
    fn drop(&mut self) {
        unsafe { release_host_members(self.rows, self.count); }
    }
}

#[repr(C)]
struct HostArchiveSink {
    names: *mut c_void,
    section_name: ValidateObjectName,
    symbol_name: ValidateSymbolName,
    source: ReadBytes,
    imports: *mut c_void,
    members: *mut c_void,
}

#[repr(C)]
struct HostArchiveStatus {
    scan: ArchiveExportScan,
    object: ObjectReadError,
    build: HostBuildError,
    coff: CoffError,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_read::declare_host_member"]
    fn declare_host_member(member: &HostArchiveMember, writer: *mut c_void);
    #[link_name = "bootstrap.object_read::write_host_archive_member"]
    fn write_host_archive_member(member: &HostArchiveMember, output: *mut u8);
    #[link_name = "bootstrap.object_read::release_host_members"]
    fn release_host_members(rows: *const HostArchiveMember, count: usize);
    #[link_name = "bootstrap.object_read::read_host_archive"]
    fn read_host_archive(input: ReadBytes, headers: ReadBytes, format: u64, runtime: BindingBytes,
        sink: HostArchiveSink) -> HostArchiveStatus;
}

pub(super) fn append<'a>(
    bytes: &'a [u8], headers: &[u8], name: &'a str,
    imports: &mut NativeImports<'a>, members: &mut HostMembers<'a>,
) -> Result<bool> {
    let mut invalid = None::<std::str::Utf8Error>;
    let status = unsafe {
        read_host_archive(
            ReadBytes::new(bytes), ReadBytes::new(headers), u64::from(FORMAT),
            BindingBytes::new(crate::resource::RUNTIME_LIBRARY.as_bytes()),
            HostArchiveSink {
                names: std::ptr::from_mut(&mut invalid).cast(),
                section_name: validate_object_name, symbol_name: validate_symbol_name,
                source: ReadBytes::new(name.as_bytes()), imports: imports.slot(),
                members: std::ptr::from_mut(members).cast(),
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
    status.coff.check()?;
    Ok(module)
}
