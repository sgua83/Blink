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

HostFileOpen open_host_file(address path, usize units, u32 access, u32 share, u32 creation, u32 flags) on cpu {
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

extern "C" HostFileRead read_host_file(address path, usize units) on cpu {
    HostFileOpen opened = open_host_file(path, units, GENERIC_READ, SHARE_ALL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL);
    if (opened.status != 0) {
        return HostFileRead(SourceBytes(address(), 0u64, StorageError(0, 0)), opened.status);
    }
    SourceBytes bytes = read_source(opened.file);
    CloseHandle(opened.file);
    return HostFileRead(bytes, 0);
}

HostWriteResult write_host_bytes(handle file, address data, usize bytes) on cpu {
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

extern "C" HostWriteResult write_host_output(address path, usize units, address data, usize bytes) on cpu {
    HostFileOpen opened = open_host_file(path, units, GENERIC_WRITE, SHARE_ALL, OPEN_ALWAYS, 0);
    if (opened.file == INVALID_HANDLE_VALUE) {
        return HostWriteResult(HostWriteKind::OpenError, opened.status);
    }

    if (opened.status == ERROR_ALREADY_EXISTS) {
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

extern "C" HostWriteResult write_object_stack_report(UnitSpan input, UnitSpan output, UnitSpan parent,
    address context, cfn<HostFilePart,address> render) on cpu requires nonzero(render) {
    u32 status = create_output_directories(parent.data, parent.length);
    if (status != 0) { return HostWriteResult(HostWriteKind::OpenError, status); }

    HostFileOpen source = open_shared_read(input.data, input.length);
    if (source.status != 0) { return HostWriteResult(HostWriteKind::OpenError, source.status); }

    HostFilePart report = render(context);
    HostWriteResult written = write_host_output(output.data, output.length, report.data, report.bytes);
    CloseHandle(source.file);
    return written;
}

address report_file_at(address files, usize index) on cpu {
    return unsafe_address(address_bits(files) + index * size_of<ReportFile>());
}

extern "C" bool write_disk_stack_report(address files, usize count, UnitSpan output, UnitSpan parent,
    address context, cfn<bool,address,SourceBytes> accept, cfn<HostFilePart,address> render,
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
            SourceBytes data = read_source(unsafe_position<ReportFile>(report_file_at(files, input)).file);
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
