module bootstrap.host_file;
import blink.windows.error;
import blink.windows.file;
import blink.windows.path_core;
import blink.windows.system;

const u32 FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
const u32 GENERIC_READ_WRITE = 0xc0000000;
const u32 GENERIC_WRITE = 0x40000000;
const u32 CREATE_NEW = 1;
const u32 DELETE_ACCESS = 65536;
const u32 OPEN_EXISTING = 3;
const u32 GENERIC_READ = 0x80000000;
const u32 OPEN_ALWAYS = 4;
const u32 ERROR_ALREADY_EXISTS = 183;
const i32 FILE_ALLOCATION_INFO = i32(5);

const u32 SHARE_READ = 1;
const u32 SHARE_ALL = 7;
const u32 FILE_ATTRIBUTE_NORMAL = 128;

extern "C" u32 UuidCreate(address identity) on cpu from "RPCRT4.dll";

TemporaryIdentity temporary_identity() on cpu {
    array<u32,4> token=array<u32,4>(0);
    let status=UuidCreate(address_of(token[0]));
    array<u16,32> units=array<u16,32>(u16(0));
    if (status!=0 && status!=1824) { return TemporaryIdentity(units,status); }
    let digits="0123456789abcdef";
    for (index in 0..16) {
        let byte=(token[index/4]>>((index%4)*8))&255;
        units[index*2]=u16(digits[byte>>4]);
        units[index*2+1]=u16(digits[byte&15]);
    }
    return TemporaryIdentity(units,0);
}

extern "C" HostFileOpen open_host_file(address path, usize units, u32 access, u32 share, u32 creation, u32 flags) on cpu {
    NativePath name = native_path(path, units, true);
    if (name.status != 0) { return HostFileOpen(INVALID_HANDLE_VALUE, name.status); }

    handle file = CreateFileW(name.name, access, share, address(), creation, flags, handle());
    u32 status = file == INVALID_HANDLE_VALUE || creation == OPEN_ALWAYS ? GetLastError() : 0;
    release_native_path(name);
    return HostFileOpen(file, status);
}

extern "C" HostFileOpen open_shared_read(address path, usize units) on cpu {
    return open_host_file(path, units, GENERIC_READ, SHARE_READ, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL);
}

const u32 READ_LENGTH_OVERFLOW = 1;
const u32 READ_ALLOCATION_FAILURE = 2;
const u32 READ_SYSTEM_FAILURE = 4;
const u32 ERROR_HANDLE_EOF = 38;
const u32 ERROR_BROKEN_PIPE = 109;

extern "C" HostBytes read_host_bytes(handle file) on cpu {
    handle heap = GetProcessHeap();
    u64 capacity = 4095u64;
    address data = HeapAlloc(heap, 0, capacity);
    u64 length = 0u64;
    if (data == address()) {
        return HostBytes(data, length, HostReadError(READ_ALLOCATION_FAILURE, 0));
    }
    while (true) {
        if (length == capacity) {
            if (capacity == 0xffffffffffffffffu64) {
                return HostBytes(data, length, HostReadError(READ_LENGTH_OVERFLOW, 0));
            }
            u64 next_capacity = capacity * 2u64 + 1u64;
            address next = HeapReAlloc(heap, 0, data, next_capacity);
            if (next == address()) {
                return HostBytes(data, length, HostReadError(READ_ALLOCATION_FAILURE, 0));
            }
            data = next;
            capacity = next_capacity;
        }
        u64 available = capacity - length;
        u32 request = available > 0xffffffffu64 ? 0xffffffff : u32(available);
        address buffer = unsafe_address(address_bits(data) + length);
        u32 received = 0;
        if (ReadFile(file, buffer, request, received, address()) == 0) {
            u32 code = GetLastError();
            if (code == ERROR_HANDLE_EOF || code == ERROR_BROKEN_PIPE) { break; }
            return HostBytes(data, length, HostReadError(READ_SYSTEM_FAILURE, code));
        }
        length += u64(received);
        if (received == 0) { break; }
    }
    return HostBytes(data, length, HostReadError(0, 0));
}

extern "C" i32 release_host_bytes(address data) on cpu {
    return HeapFree(GetProcessHeap(), 0, data);
}

extern "C" HostFileRead read_host_file(address path, usize units) on cpu {
    HostFileOpen opened = open_host_file(path, units, GENERIC_READ, SHARE_ALL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL);
    if (opened.status != 0) {
        return HostFileRead(HostBytes(address(), 0u64, HostReadError(0, 0)), opened.status);
    }
    HostBytes bytes = read_host_bytes(opened.file);
    CloseHandle(opened.file);
    return HostFileRead(bytes, 0);
}

extern "C" HostWriteResult write_host_bytes(handle file, address data, usize bytes) on cpu {
    HostWriteResult result = HostWriteResult(HostWriteKind::Written, 0);
    usize completed = 0u64;
    while (completed < bytes) {
        usize remaining = bytes - completed;
        u32 request = remaining > 0xffffffffu64 ? 0xffffffff : u32(remaining);
        address buffer = unsafe_address(address_bits(data) + completed);
        u32 written = 0;
        if (WriteFile(file, buffer, request, written, address()) == i32(0)) {
            result = HostWriteResult(HostWriteKind::WriteError, GetLastError());
            break;
        }
        if (written == 0) {
            result = HostWriteResult(HostWriteKind::NoProgress, 0);
            break;
        }
        completed += usize(written);
    }
    return result;
}

extern "C" HostWriteResult write_host_input(address path, usize units, address data, usize bytes) on cpu {
    HostFileOpen opened = open_host_file(path, units, GENERIC_READ_WRITE, SHARE_ALL, CREATE_NEW, FILE_FLAG_OPEN_REPARSE_POINT);
    if (opened.file == INVALID_HANDLE_VALUE) {
        return HostWriteResult(HostWriteKind::OpenError, opened.status);
    }
    HostWriteResult written = write_host_bytes(opened.file, data, bytes);
    CloseHandle(opened.file);
    return written;
}

struct FileStandardInfo {
    i64 allocation_size;
    i64 end_of_file;
    u32 number_of_links;
    u8 delete_pending;
    u8 directory;
    u16 padding;
};

const u32 FILE_TYPE_DISK = 1;
const u32 FILE_STANDARD_INFO = 1;
const u32 FILE_BEGIN = 0;

bool existing_file_matches(handle file, address data, usize bytes) on cpu {
    if (GetFileType(file) != FILE_TYPE_DISK) { return false; }
    FileStandardInfo info = FileStandardInfo(i64(0), i64(0), 0, u8(0), u8(0), u16(0));
    if (GetFileInformationByHandleEx(file, FILE_STANDARD_INFO, address_of(info),
            u32(size_of<FileStandardInfo>())) == i32(0)) {
        return false;
    }
    if (info.directory != u8(0) || info.delete_pending != u8(0)) { return false; }
    if (info.end_of_file < i64(0) || usize(info.end_of_file) != bytes) { return false; }

    array<u8, 4096> buffer = array<u8, 4096>(u8(0));
    usize compared = 0u64;
    while (compared < bytes) {
        usize remaining = bytes - compared;
        u32 request = remaining > 4096u64 ? 4096 : u32(remaining);
        u32 received = 0;
        if (ReadFile(file, address_of(buffer[0]), request, received, address()) == i32(0)) {
            return false;
        }
        if (received == 0 || received > request) { return false; }
        for (index in 0..received) {
            u8 expected = unsafe_position<u8>(unsafe_address(address_bits(data) + compared + usize(index)));
            if (buffer[index] != expected) { return false; }
        }
        compared += usize(received);
    }
    u8 extra = u8(0);
    u32 trailing = 0;
    if (ReadFile(file, address_of(extra), 1, trailing, address()) == i32(0)) {
        return GetLastError() == ERROR_HANDLE_EOF;
    }
    return trailing == 0;
}

extern "C" HostWriteResult write_host_output(address path, usize units, address data, usize bytes) on cpu {
    HostFileOpen opened = open_host_file(path, units, GENERIC_READ_WRITE, SHARE_ALL, OPEN_ALWAYS, 0);
    bool readable = true;
    if (opened.file == INVALID_HANDLE_VALUE && opened.status == ERROR_ACCESS_DENIED) {
        opened = open_host_file(path, units, GENERIC_WRITE, SHARE_ALL, OPEN_ALWAYS, 0);
        readable = false;
    }
    if (opened.file == INVALID_HANDLE_VALUE) {
        return HostWriteResult(HostWriteKind::OpenError, opened.status);
    }

    if (opened.status == ERROR_ALREADY_EXISTS) {
        if (readable && existing_file_matches(opened.file, data, bytes)) {
            CloseHandle(opened.file);
            return HostWriteResult(HostWriteKind::Written, 0);
        }
        if (readable && SetFilePointerEx(opened.file, i64(0), address(), FILE_BEGIN) == i32(0)) {
            u32 status = GetLastError();
            CloseHandle(opened.file);
            return HostWriteResult(HostWriteKind::WriteError, status);
        }
        // Truncate the existing file through its opened handle, preserving its identity.
        i64 length = i64(0);
        if (SetFileInformationByHandle(opened.file, FILE_ALLOCATION_INFO, address_of(length),
                u32(size_of<i64>())) == i32(0)) {
            u32 status = GetLastError();
            CloseHandle(opened.file);
            return HostWriteResult(HostWriteKind::WriteError, status);
        }
    }
    HostWriteResult written = write_host_bytes(opened.file, data, bytes);
    CloseHandle(opened.file);
    return written;
}

extern "C" HostWriteResult create_host_output(address path, usize units, address data, usize bytes) on cpu {
    HostFileOpen opened = open_host_file(path, units, GENERIC_WRITE, SHARE_ALL, CREATE_NEW, FILE_FLAG_OPEN_REPARSE_POINT);
    if (opened.file == INVALID_HANDLE_VALUE) {
        return HostWriteResult(HostWriteKind::OpenError, opened.status);
    }
    HostWriteResult written = write_host_bytes(opened.file, data, bytes);
    if (CloseHandle(opened.file) == i32(0) && written.kind == HostWriteKind::Written) {
        return HostWriteResult(HostWriteKind::CloseError, GetLastError());
    }
    return written;
}

address report_file_at(address files, usize index) on cpu {
    return unsafe_address(address_bits(files) + index * size_of<ReportFile>());
}

extern "C" bool write_disk_stack_report(address files, usize count, UnitSpan output, UnitSpan parent,
    address context, cfn<bool,address,HostBytes> accept, cfn<HostFilePart,address> render,
    write HostWriteResult written) on cpu
    requires nonzero(accept) requires nonzero(render)
    ensures initialized(written, returned) {
    usize opened = 0u64;
    HostWriteResult result = HostWriteResult(HostWriteKind::Written, 0);
    while (opened < count) {
        address slot = report_file_at(files, opened);
        UnitSpan path = unsafe_position<ReportFile>(slot).path;
        HostFileOpen source = open_shared_read(path.data, path.length);
        if (source.status != 0) {
            result = HostWriteResult(HostWriteKind::OpenError, source.status);
            break;
        }
        unsafe_position<ReportFile>(slot).file = source.file;
        opened += 1u64;
    }

    bool completed = true;
    if (opened == count) {
        usize input = 0u64;
        while (input < count) {
            HostBytes data = read_host_bytes(unsafe_position<ReportFile>(report_file_at(files, input)).file);
            if (!accept(context, data)) {
                completed = false;
                break;
            }
            input += 1u64;
        }
        if (completed) {
            HostFilePart report = render(context);
            completed = report.data != address();
            if (completed) {
                u32 status = create_output_directories(parent.data, parent.length);
                result = status == 0
                    ? write_host_output(output.data, output.length, report.data, report.bytes)
                    : HostWriteResult(HostWriteKind::OpenError, status);
            }
        }
    }

    while (opened != 0u64) {
        opened -= 1u64;
        CloseHandle(unsafe_position<ReportFile>(report_file_at(files, opened)).file);
    }
    if (completed) { written = result; }
    return completed;
}

u32 remove_open_file(handle file) on cpu {
    // FILE_DISPOSITION_INFO_EX: delete the file, using POSIX semantics and ignoring its read-only attribute.
    u32 disposition = 19;
    i32 removed = SetFileInformationByHandle(file, i32(21), address_of(disposition), u32(size_of<u32>()));
    return removed == i32(0) ? GetLastError() : 0;
}

extern "C" u32 remove_host_input(address path, usize units) on cpu {
    HostFileOpen opened = open_host_file(path, units, DELETE_ACCESS, SHARE_ALL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT);
    if (opened.file == INVALID_HANDLE_VALUE) { return opened.status; }
    u32 status = remove_open_file(opened.file);
    CloseHandle(opened.file);
    return status;
}

const u32 ERROR_ACCESS_DENIED = 5;
const u32 ERROR_SHARING_VIOLATION = 32;

const u32 WORKSPACE_DIRECTORY = 16;
const u32 WORKSPACE_REPARSE_POINT = 1024;
const u32 WORKSPACE_LIST_DIRECTORY = 1;
const u32 WORKSPACE_READ_ATTRIBUTES = 128;
const u32 WORKSPACE_SYNCHRONIZE = 0x00100000;
const u32 WORKSPACE_DIRECTORY_ACCESS = DELETE_ACCESS | WORKSPACE_LIST_DIRECTORY | WORKSPACE_READ_ATTRIBUTES | WORKSPACE_SYNCHRONIZE;
const u32 WORKSPACE_DELETE_RETRIES = 50;
const u32 WORKSPACE_DIRECTORY_BUFFER = 16384;

struct WorkspaceName { u16 bytes; u16 capacity; address text; };
struct WorkspaceObject { u32 bytes; handle parent; address name; u32 flags; address security; address quality; };
struct WorkspaceIoStatus { usize status; usize information; };
struct WorkspaceDirectoryEntry {
    u32 next;
    u32 index;
    i64 created;
    i64 accessed;
    i64 written;
    i64 changed;
    i64 size;
    i64 allocation;
    u32 attributes;
    u32 name_bytes;
    u32 extended;
    u16 first;
};
struct WorkspaceHandles { address data; usize length; usize capacity; };

extern "C" i32 NtOpenFile(inout handle file,u32 access,address object,address status,u32 share,u32 options)
    on cpu from "NTDLL.dll";
extern "C" u32 RtlNtStatusToDosError(i32 status) on cpu from "NTDLL.dll";
extern "C" i32 GetFileInformationByHandleEx(handle file,u32 kind,address buffer,u32 bytes) on cpu from "KERNEL32.dll";
extern "C" u32 GetFileType(handle file) on cpu from "KERNEL32.dll";
extern "C" i32 SetFilePointerEx(handle file,i64 distance,address new_pointer,u32 method) on cpu from "KERNEL32.dll";
extern "C" i32 SwitchToThread() on cpu from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";

address workspace_handle_slot(WorkspaceHandles entries,usize index) on cpu {
    return unsafe_address(address_bits(entries.data)+index*size_of<handle>());
}

u32 push_workspace_handle(inout WorkspaceHandles entries,handle file) on cpu {
    if (entries.length==entries.capacity) {
        let capacity=entries.capacity==0u64 ? 16u64 : entries.capacity*2u64;
        let heap=GetProcessHeap();
        let bytes=capacity*size_of<handle>();
        let data=entries.data==address() ? HeapAlloc(heap,0,bytes) : HeapReAlloc(heap,0,entries.data,bytes);
        if (data==address()) { return 8; }
        entries.data=data;
        entries.capacity=capacity;
    }
    unsafe_position<handle>(workspace_handle_slot(entries,entries.length))=file;
    entries.length+=1u64;
    return 0;
}

HostFileOpen open_workspace_entry(handle parent,WorkspaceName name,u32 access) on cpu {
    let object=WorkspaceObject(u32(size_of<WorkspaceObject>()),parent,address_of(name),0x1000,address(),address());
    let io=WorkspaceIoStatus(0u64,0u64);
    handle file=INVALID_HANDLE_VALUE;
    u32 attempt=0;
    while (true) {
        let status=NtOpenFile(file,access,address_of(object),address_of(io),SHARE_ALL,FILE_FLAG_OPEN_REPARSE_POINT | 32);
        if (status>=i32(0)) { return HostFileOpen(file,0); }
        let code=RtlNtStatusToDosError(status);
        if (u32(status)==0xc0000056 || code==2 || code==3 || code==53 || code==67) {
            return HostFileOpen(INVALID_HANDLE_VALUE,0);
        }
        attempt+=1;
        if (code!=ERROR_SHARING_VIOLATION || attempt==WORKSPACE_DELETE_RETRIES) {
            return HostFileOpen(INVALID_HANDLE_VALUE,code);
        }
        SwitchToThread();
    }
}

u32 workspace_entry_attributes(handle file,address attributes) on cpu {
    array<u32,2> metadata=array<u32,2>(0);
    if (GetFileInformationByHandleEx(file,9,address_of(metadata[0]),8)==0) { return GetLastError(); }
    unsafe_position<u32>(attributes)=metadata[0];
    return 0;
}

bool workspace_is_directory(u32 attributes) on cpu {
    return (attributes & (WORKSPACE_DIRECTORY|WORKSPACE_REPARSE_POINT))==WORKSPACE_DIRECTORY;
}

u32 remove_workspace_entry(handle file,u32 wait_status) on cpu {
    u32 result=0;
    for (attempt in 0..WORKSPACE_DELETE_RETRIES) {
        result=remove_open_file(file);
        if (result!=wait_status) { break; }
        SwitchToThread();
    }
    CloseHandle(file);
    return result;
}

u32 collect_workspace_directory(handle directory,address buffer,inout WorkspaceHandles entries) on cpu {
    address current=buffer;
    while (true) {
        let entry=unsafe_position<WorkspaceDirectoryEntry>(current);
        let name=address_of(unsafe_position<WorkspaceDirectoryEntry>(current).first);
        let dot=entry.first==u16(46) && (entry.name_bytes==2 ||
            (entry.name_bytes==4 && unsafe_position<u16>(unsafe_address(address_bits(name)+2u64))==u16(46)));
        if (!dot) {
            let access=DELETE_ACCESS|WORKSPACE_SYNCHRONIZE|WORKSPACE_READ_ATTRIBUTES|
                (workspace_is_directory(entry.attributes) ? WORKSPACE_LIST_DIRECTORY : 0);
            let opened=open_workspace_entry(directory,WorkspaceName(u16(entry.name_bytes),u16(entry.name_bytes),name),access);
            if (opened.status!=0) { return opened.status; }
            if (opened.file!=INVALID_HANDLE_VALUE) {
                u32 attributes=0;
                u32 status=workspace_entry_attributes(opened.file,address_of(attributes));
                if (status==0 && workspace_is_directory(attributes)) {
                    status=push_workspace_handle(entries,opened.file);
                    if (status!=0) { CloseHandle(opened.file); }
                } else if (status==0) {
                    status=remove_workspace_entry(opened.file,ERROR_SHARING_VIOLATION);
                } else {
                    CloseHandle(opened.file);
                }
                if (status!=0) { return status; }
            }
        }
        if (entry.next==0) { return 0; }
        current=unsafe_address(address_bits(current)+u64(entry.next));
    }
}

extern "C" u32 remove_runtime_workspace(address path,usize units) on cpu {
    let opened=open_host_file(path,units,WORKSPACE_DIRECTORY_ACCESS,SHARE_ALL,OPEN_EXISTING,
        FILE_FLAG_OPEN_REPARSE_POINT|0x02000000);
    if (opened.status!=0) { return opened.status; }
    u32 attributes=0;
    u32 status=workspace_entry_attributes(opened.file,address_of(attributes));
    if (status!=0 || (attributes&WORKSPACE_DIRECTORY)==0) {
        CloseHandle(opened.file);
        return status==0 ? 267 : status;
    }
    if (!workspace_is_directory(attributes)) { return remove_workspace_entry(opened.file,ERROR_SHARING_VIOLATION); }

    let buffer=HeapAlloc(GetProcessHeap(),0,u64(WORKSPACE_DIRECTORY_BUFFER));
    if (buffer==address()) {
        CloseHandle(opened.file);
        return 8;
    }
    WorkspaceHandles entries=WorkspaceHandles(address(),0u64,0u64);
    status=push_workspace_handle(entries,opened.file);
    if (status!=0) {
        CloseHandle(opened.file);
        release_host_bytes(buffer);
        return status;
    }
    while (entries.length!=0u64 && status==0) {
        let directory=unsafe_position<handle>(workspace_handle_slot(entries,entries.length-1u64));
        if (GetFileInformationByHandleEx(directory,14,buffer,WORKSPACE_DIRECTORY_BUFFER)!=0) {
            status=collect_workspace_directory(directory,buffer,entries);
        } else {
            status=GetLastError();
            if (status==18) {
                entries.length-=1u64;
                status=remove_workspace_entry(directory,145);
            }
        }
    }
    while (entries.length!=0u64) {
        entries.length-=1u64;
        CloseHandle(unsafe_position<handle>(workspace_handle_slot(entries,entries.length)));
    }
    release_host_bytes(entries.data);
    release_host_bytes(buffer);
    return status;
}

u32 rename_host_file(handle file,address target,usize target_units,bool replace_existing) on cpu {
    NativePath to = native_path(target,target_units,true);
    if (to.status!=0) { return to.status; }
    result<void,RenameError> outcome = rename_open_file(file,UnitSpan(to.name,to.units),replace_existing);
    release_native_path(to);
    match (outcome) {
        Ok() { return 0; }
        Err(error) {
            match (error) {
                LengthOverflow() { return 206; }
                Nul(index) { return 123; }
                Change(change) {
                    u32 status = 0;
                    match (change) {
                        Open(code) { return code; }
                        Apply(code) { status=code; }
                        Close(cause) { return cause.code; }
                        ApplyAndClose(cause) { status=cause.code; }
                    }
                    // The build interface reports a denied destination replacement as access denied.
                    return status==ERROR_SHARING_VIOLATION ? ERROR_ACCESS_DENIED : status;
                }
            }
        }
    }
}

extern "C" HostPublishResult publish_file_parts(address target,usize target_units,
    address temporary,usize temporary_units,address parts,usize count,u32 replace_existing) on cpu {
    HostFileOpen opened = open_host_file(temporary, temporary_units, GENERIC_WRITE | DELETE_ACCESS,
        SHARE_ALL, CREATE_NEW, FILE_FLAG_OPEN_REPARSE_POINT);
    if (opened.file==INVALID_HANDLE_VALUE) {
        return HostPublishResult(HostWriteResult(HostWriteKind::OpenError,opened.status),0,0);
    }
    HostWriteResult written = HostWriteResult(HostWriteKind::Written,0);
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(parts) + index * size_of<HostFilePart>());
        HostFilePart part = unsafe_position<HostFilePart>(item);
        written = write_host_bytes(opened.file,part.data,part.bytes);
        if (written.kind != HostWriteKind::Written) { break; }
        index += 1u64;
    }

    u32 replacement = 0;
    if (written.kind==HostWriteKind::Written) {
        replacement = rename_host_file(opened.file,target,target_units,replace_existing!=0);
    }
    bool published = written.kind==HostWriteKind::Written && replacement==0;
    u32 cleanup = published ? 0 : remove_open_file(opened.file);
    if (CloseHandle(opened.file)==i32(0)) {
        u32 status=GetLastError();
        if (published) { written=HostWriteResult(HostWriteKind::CloseError,status); }
        else if (cleanup==0) { cleanup=status; }
    }
    return HostPublishResult(written,replacement,cleanup);
}
