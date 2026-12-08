module installer_install;
import blink.windows.error;
import blink.windows.file_native;
import blink.windows.process;
import blink.windows.system;
import bootstrap.host_file;
import bootstrap.host_sdk;
import installer_files;
import installer_windows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 GetFileSizeEx(handle file,write i64 size) on cpu
    ensures initialized(size,returned!=0) from "KERNEL32.dll";
extern "C" i32 GetFileInformationByHandleEx(handle file,u32 kind,write FileStandard info,u32 size) on cpu
    ensures initialized(info,returned!=0) from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address input,i32 bytes,address output,i32 capacity) on cpu
    from "KERNEL32.dll";

struct FileStandard { i64 allocation; i64 size; u32 links; u8 deleted; u8 directory; u16 padding; };
struct FileProbe { u32 status; bool exists; bool file; };
struct JoinedName { UnitSpan path; u32 status; };
struct ReleaseFiles { PayloadBytes content; u32 count; };

InstallResult success(bool already) on cpu { return InstallResult(InstallError::None,0,0,already); }
InstallResult failure(InstallError error,u32 code) on cpu { return InstallResult(error,code,0,false); }
InstallResult system_failure(u32 code) on cpu { return failure(InstallError::System,code); }

address offset(address data,u64 bytes) on cpu { return unsafe_address(address_bits(data)+bytes); }
u8 byte_at(PayloadBytes value,u64 index) on cpu { return unsafe_position<u8>(offset(value.data,index)); }
u16 unit_at(UnitSpan value,u64 index) on cpu { return unsafe_position<u16>(offset(value.data,index*2u64)); }

bool equal_bytes(PayloadBytes left,PayloadBytes right) on cpu {
    if (left.length!=right.length) { return false; }
    u64 index=0u64;
    while (index<left.length) {
        if (byte_at(left,index)!=byte_at(right,index)) { return false; }
        index+=1u64;
    }
    return true;
}

PayloadBytes release_member(ReleaseFiles release,PayloadBytes name) on cpu {
    PayloadCursor cursor=PayloadCursor(4u64,release.count);
    while (cursor.remaining!=0) {
        PayloadEntry entry=next_payload_entry(release.content,cursor);
        if (equal_bytes(entry.name,name)) { return entry.contents; }
    }
    return PayloadBytes(address(),0u64);
}

JoinedName installed_name(UnitSpan root,PayloadBytes name) on cpu {
    u64 index=0u64;
    while (index<name.length) {
        if (byte_at(name,index)==u8(0)) { return JoinedName(UnitSpan(address(),0u64),123); }
        index+=1u64;
    }
    if (name.length>2147483647u64) { return JoinedName(UnitSpan(address(),0u64),206); }
    i32 size=MultiByteToWideChar(65001,8,name.data,i32(name.length),address(),i32(0));
    if (size==i32(0)) { return JoinedName(UnitSpan(address(),0u64),GetLastError()); }
    address directory_entry=HeapAlloc(GetProcessHeap(),0,u64(size)*2u64);
    if (directory_entry==address()) { return JoinedName(UnitSpan(address(),0u64),8); }
    i32 written=MultiByteToWideChar(65001,8,name.data,i32(name.length),directory_entry,size);
    if (written==i32(0)) {
        u32 code=GetLastError();
        release_host_wide(directory_entry);
        return JoinedName(UnitSpan(address(),0u64),code);
    }
    UnitSpan joined=join_tool_path(root,UnitSpan(directory_entry,u64(written)));
    release_host_wide(directory_entry);
    return JoinedName(joined,joined.data==address() ? 8 : 0);
}

FileProbe probe_file(UnitSpan path,bool query_kind) on cpu {
    HostFileOpen opened=open_host_file(path.data,path.length,0,7,3,33554432);
    if (opened.file==INVALID_HANDLE_VALUE) {
        u32 code=opened.status;
        return FileProbe(code==2 || code==3 ? 0 : code,false,false);
    }
    bool file=false;
    u32 status=0;
    if (query_kind) {
        FileStandard info;
        if (GetFileInformationByHandleEx(opened.file,1,info,u32(size_of<FileStandard>()))!=i32(0)) { file=info.directory==u8(0); }
        else { status=GetLastError(); }
    }
    CloseHandle(opened.file);
    return FileProbe(status,true,file);
}

InstallResult io_result(HostWriteResult written) on cpu {
    if (written.kind==HostWriteKind::Written) { return success(false); }
    return written.status!=0 ? system_failure(written.status) : failure(InstallError::Output,0);
}

InstallResult write_install_file(UnitSpan path,PayloadBytes contents) on cpu {
    HostFileOpen opened=open_host_file(path.data,path.length,0x40000000,7,2,0x80);
    if (opened.file==INVALID_HANDLE_VALUE) { return system_failure(opened.status); }
    HostWriteResult written=write_host_bytes(opened.file,contents.data,contents.length);
    CloseHandle(opened.file);
    return io_result(written);
}

InstallResult file_read_failure(PayloadBuffer value) on cpu {
    return value.os_error!=0 ? system_failure(value.os_error) : failure(InstallError::Output,0);
}

InstallResult same_installed_release(UnitSpan version_path,UnitSpan record_path,PayloadBytes version,PayloadBytes record) on cpu {
    FileProbe installed_version=probe_file(version_path,false);
    if (installed_version.status!=0) { return system_failure(installed_version.status); }
    if (!installed_version.exists) { return success(false); }
    FileProbe installed_record=probe_file(record_path,false);
    if (installed_record.status!=0) { return system_failure(installed_record.status); }
    if (!installed_record.exists) { return success(false); }

    PayloadBuffer current=read_installer_file(version_path.data,version_path.length);
    if (current.error!=PayloadError::None) { return file_read_failure(current); }
    VersionText actual=read_version_text(current.bytes);
    bool matches=actual.valid && equal_bytes(actual.bytes,version);
    release_payload(current.bytes);
    if (!actual.valid) { return failure(InstallError::VersionText,0); }
    if (!matches) { return success(false); }
    current=read_installer_file(record_path.data,record_path.length);
    if (current.error!=PayloadError::None) { return file_read_failure(current); }
    bool identical=equal_bytes(current.bytes,record);
    release_payload(current.bytes);
    return success(identical);
}

InstallResult remove_obsolete(UnitSpan root,UnitSpan path,ReleaseFiles release,inout bool changed) on cpu {
    FileProbe current=probe_file(path,false);
    if (current.status!=0) { return system_failure(current.status); }
    if (!current.exists) { return success(false); }
    PayloadBuffer read=read_installer_file(path.data,path.length);
    if (read.error!=PayloadError::None) { return file_read_failure(read); }
    RecordFiles installed=read_release_files(read.bytes);
    release_payload(read.bytes);
    if (installed.error!=RecordError::None) { return failure(InstallError::Record,u32(installed.error)); }

    let version_tag=array<u8,7>(u8(86),u8(69),u8(82),u8(83),u8(73),u8(79),u8(78));
    PayloadBytes version_name=PayloadBytes(address_of(version_tag[0]),7u64);
    InstallResult result=success(false);
    u64 cursor=0u64;
    u64 index=0u64;
    while (index<installed.count) {
        PayloadBytes name=next_release_file(installed.names,cursor);
        index+=1u64;
        if (equal_bytes(name,version_name) || release_member(release,name).data!=address()) { continue; }
        JoinedName old=installed_name(root,name);
        if (old.status==123 || old.status==206) { continue; }
        if (old.status!=0) { result=system_failure(old.status); break; }
        FileProbe candidate=probe_file(old.path,true);
        u32 removed=0;
        if (candidate.file) {
            changed=true;
            removed=remove_host_input(old.path.data,old.path.length);
        }
        release_host_wide(old.path.data);
        if (removed!=0) { result=system_failure(removed); break; }
    }
    release_payload(installed.names);
    return result;
}

u32 create_install_parent(UnitSpan path,u64 floor) on cpu {
    u64 last=path.length;
    while (last>floor && (unit_at(path,last-1u64)==u16(92) || unit_at(path,last-1u64)==u16(47))) { last-=1u64; }
    while (last>floor && unit_at(path,last-1u64)!=u16(92) && unit_at(path,last-1u64)!=u16(47)) { last-=1u64; }
    if (last<=floor+1u64) { return 0; }
    address end=offset(path.data,(last-1u64)*2u64);
    u16 token=unsafe_position<u16>(end);
    unsafe_position<u16>(end)=u16(0);
    u32 status=create_output_directories(path.data,last-1u64);
    unsafe_position<u16>(end)=token;
    return status;
}

InstallResult write_members(UnitSpan root,ReleaseFiles release,inout bool changed) on cpu {
    let version_tag=array<u8,7>(u8(86),u8(69),u8(82),u8(83),u8(73),u8(79),u8(78));
    PayloadBytes version_name=PayloadBytes(address_of(version_tag[0]),7u64);
    PayloadCursor cursor=PayloadCursor(4u64,release.count);
    while (cursor.remaining!=0) {
        PayloadEntry entry=next_payload_entry(release.content,cursor);
        if (equal_bytes(entry.name,version_name)) { continue; }
        JoinedName target=installed_name(root,entry.name);
        if (target.status!=0) { return system_failure(target.status); }
        u32 status=create_install_parent(target.path,root.length);
        InstallResult result=system_failure(status);
        if (status==0) {
            changed=true;
            result=write_install_file(target.path,entry.contents);
        }
        release_host_wide(target.path.data);
        if (result.error!=InstallError::None) { return result; }
    }
    return success(false);
}

void print_bytes(PayloadBytes bytes) on cpu {
    installer_write_text(GetStdHandle(STD_OUTPUT_HANDLE),bytes);
}

InstallResult check_tool<const N:u32>(UnitSpan binary,array<u16,N> name,PayloadBytes version,u32 tool) on cpu {
    UnitSpan executable=join_tool_path(binary,UnitSpan(address_of(name[0]),u64(N)));
    if (executable.data==address()) { return system_failure(8); }
    VersionOutput report=installer_check_version(executable.data,executable.length,version);
    release_host_wide(executable.data);
    if (report.error==VersionError::None) {
        print_bytes(report.output);
        release_version_output(report.output);
        return success(false);
    }
    if (report.code!=0) { return system_failure(report.code); }
    if (report.error==VersionError::Version) { return InstallResult(InstallError::ToolVersion,0,tool,false); }
    return failure(report.error==VersionError::Text ? InstallError::ToolText : InstallError::Output,0);
}

InstallResult platform_error(InstallerStatus status) on cpu {
    if (status.error==InstallerError::None) { return success(false); }
    if (status.error==InstallerError::System) { return system_failure(status.code); }
    return failure(InstallError::Path,u32(status.error));
}

InstallResult configure_path(UnitSpan binary) on cpu {
    InstallerStatus status=installer_configure_path(binary.data,binary.length);
    if (status.error!=InstallerError::None) { return platform_error(status); }
    let prefix=array<u8,16>(u8(80),u8(65),u8(84),u8(72),u8(95),u8(67),u8(79),u8(78),u8(70),u8(73),u8(71),u8(85),u8(82),u8(69),u8(68),u8(32));
    let newline=array<u8,1>(u8(10));
    PayloadBytes path=package_path_text(binary);
    print_bytes(PayloadBytes(address_of(prefix[0]),16u64));
    print_bytes(path);
    print_bytes(PayloadBytes(address_of(newline[0]),1u64));
    release_payload(path);
    return success(false);
}

InstallResult apply_files(UnitSpan root,UnitSpan binary,UnitSpan version_path,UnitSpan record_path,
    ReleaseFiles release,PayloadBytes raw_version,PayloadBytes version,inout bool changed) on cpu {
    InstallResult result=remove_obsolete(root,record_path,release,changed);
    if (result.error!=InstallError::None) { return result; }
    result=write_members(root,release,changed);
    if (result.error!=InstallError::None) { return result; }
    result=check_tool(binary,array<u16,6>(u16(98),u16(99),u16(46),u16(101),u16(120),u16(101)),version,0);
    if (result.error!=InstallError::None) { return result; }
    result=check_tool(binary,array<u16,9>(u16(98),u16(108),u16(105),u16(110),u16(107),u16(46),u16(101),u16(120),u16(101)),version,1);
    if (result.error!=InstallError::None) { return result; }
    result=check_tool(binary,array<u16,8>(u16(98),u16(114),u16(117),u16(110),u16(46),u16(101),u16(120),u16(101)),version,2);
    if (result.error!=InstallError::None) { return result; }
    result=configure_path(binary);
    if (result.error!=InstallError::None) { return result; }
    let candidate_name=array<u16,18>(u16(86),u16(69),u16(82),u16(83),u16(73),u16(79),u16(78),u16(46),u16(105),u16(110),u16(115),u16(116),u16(97),u16(108),u16(108),u16(105),u16(110),u16(103));
    UnitSpan candidate=join_tool_path(root,UnitSpan(address_of(candidate_name[0]),18u64));
    if (candidate.data==address()) { return system_failure(8); }
    result=write_install_file(candidate,raw_version);
    if (result.error==InstallError::None) { result=platform_error(installer_replace(candidate.data,version_path.data)); }
    release_host_wide(candidate.data);
    return result;
}

InstallResult change_installation(UnitSpan root,UnitSpan binary,UnitSpan version_path,UnitSpan record_path,
    ReleaseFiles release,PayloadBytes raw_version,PayloadBytes version,PayloadBytes record,bool published) on cpu {
    if (published) {
        InstallResult same=same_installed_release(version_path,record_path,version,record);
        if (same.error!=InstallError::None) { return same; }
        if (same.already) {
            InstallResult configured=configure_path(binary);
            return configured.error==InstallError::None ? same : configured;
        }
    }
    u32 status=create_output_directories(root.data,root.length);
    if (status!=0) { return system_failure(status); }
    HostFileOpen lease=open_host_file(version_path.data,version_path.length,0xc0000000,4,4,0x80);
    if (lease.file==INVALID_HANDLE_VALUE) { return system_failure(lease.status); }
    i64 initial_size;
    if (GetFileSizeEx(lease.file,initial_size)==i32(0)) {
        u32 code=GetLastError();
        CloseHandle(lease.file);
        return system_failure(code);
    }
    bool changed=false;
    InstallResult result=apply_files(root,binary,version_path,record_path,release,raw_version,version,changed);
    if (result.error!=InstallError::None && (changed || initial_size==i64(0))) {
        if (probe_file(version_path,false).exists) {
            status=remove_host_input(version_path.data,version_path.length);
            if (status!=0) { result=system_failure(status); }
        }
    }
    CloseHandle(lease.file);
    return result;
}

extern "C" InstallResult install_release(PayloadBytes content,u32 count,UnitSpan root,PayloadBytes expected) on cpu {
    ReleaseFiles release=ReleaseFiles(content,count);
    let version_tag=array<u8,7>(u8(86),u8(69),u8(82),u8(83),u8(73),u8(79),u8(78));
    PayloadBytes raw_version=release_member(release,PayloadBytes(address_of(version_tag[0]),7u64));
    if (raw_version.data==address()) { return failure(InstallError::VersionMissing,0); }
    VersionText version=read_version_text(raw_version);
    if (!version.valid) { return failure(InstallError::VersionText,0); }
    if (!equal_bytes(version.bytes,expected)) { return failure(InstallError::VersionMismatch,0); }
    if (root.data==address()) { return failure(InstallError::RootMissing,0); }
    let record_tag=array<u8,12>(u8(114),u8(101),u8(108),u8(101),u8(97),u8(115),u8(101),u8(46),u8(106),u8(115),u8(111),u8(110));
    PayloadBytes record=release_member(release,PayloadBytes(address_of(record_tag[0]),12u64));
    if (record.data==address()) { return failure(InstallError::RecordMissing,0); }
    RecordIdentity identity=read_release_identity(record);
    if (identity.error!=RecordError::None) { return failure(InstallError::Record,u32(identity.error)); }

    let version_name=array<u16,7>(u16(86),u16(69),u16(82),u16(83),u16(73),u16(79),u16(78));
    let record_name=array<u16,12>(u16(114),u16(101),u16(108),u16(101),u16(97),u16(115),u16(101),u16(46),u16(106),u16(115),u16(111),u16(110));
    let bin_name=array<u16,3>(u16(98),u16(105),u16(110));
    UnitSpan version_path=join_tool_path(root,UnitSpan(address_of(version_name[0]),7u64));
    UnitSpan record_path=join_tool_path(root,UnitSpan(address_of(record_name[0]),12u64));
    UnitSpan binary=join_tool_path(root,UnitSpan(address_of(bin_name[0]),3u64));
    InstallResult result=system_failure(8);
    if (version_path.data!=address() && record_path.data!=address() && binary.data!=address()) {
        result=change_installation(root,binary,version_path,record_path,release,raw_version,version.bytes,record,identity.has_commit!=0);
    }
    if (version_path.data!=address()) { release_host_wide(version_path.data); }
    if (record_path.data!=address()) { release_host_wide(record_path.data); }
    if (binary.data!=address()) { release_host_wide(binary.data); }
    return result;
}
