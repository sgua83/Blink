module bootstrap.host_sdk;
import blink.windows.memory;
import blink.windows.error;
import blink.windows.file_native;
import blink.windows.system;
import blink.windows.path_core;
import blink.windows.process;
import blink.windows.process_extended;
import blink.windows.thread;
import bootstrap.host_file;

BSdkOpen blink_sdk_failure(u32 status,u32 missing_root) on cpu {
    return BSdkOpen(BSdkInput(UnitSpan(address(),0u64),handle()),status,missing_root);
}

extern "C" BSdkOpen open_installed_blink_sdk() on cpu {
    let executable=executable_path();
    if (executable.status!=0) { return blink_sdk_failure(executable.status,0); }
    let canonical=canonicalize_path(executable.name,executable.units,address(),0);
    release_native_path(executable);
    if (canonical.status!=0) { return blink_sdk_failure(canonical.status,0); }

    let directory=canonical_parent_length(UnitSpan(canonical.name,canonical.units));
    let units=canonical_parent_length(UnitSpan(canonical.name,directory));
    if (units==0u64) {
        release_native_path(canonical);
        return blink_sdk_failure(0,1);
    }

    unsafe_position<u16>(unsafe_address(address_bits(canonical.name)+units*2u64))=u16(0);
    let root=UnitSpan(canonical.name,units);
    let filename=array<u16,7>(u16(86),u16(69),u16(82),u16(83),u16(73),u16(79),u16(78));
    let path=join_owned_path(root,UnitSpan(address_of(filename[0]),7u64));
    if (path.status!=0) {
        release_native_path(canonical);
        return blink_sdk_failure(path.status,0);
    }
    let version=open_shared_read(path.name,path.units);
    release_native_path(path);
    if (version.status!=0) {
        release_native_path(canonical);
        return blink_sdk_failure(version.status,0);
    }
    return BSdkOpen(BSdkInput(root,version.file),0,0);
}

extern "C" void release_installed_blink_sdk(BSdkInput sdk) on cpu {
    CloseHandle(sdk.version);
    release_host_wide(sdk.root.data);
}

const i32 ERROR_NOT_ENOUGH_MEMORY = i32(8);

extern "C" i32 release_host_wide(address data) on cpu {
    return HeapFree(GetProcessHeap(), 0, data);
}

u32 wide_unit(address data, usize index) on cpu {
    return u32(unsafe_position<u16>(unsafe_address(address_bits(data) + index * 2u64)));
}

extern "C" i32 CreatePipe(inout handle read_end, inout handle write_end,
    address attributes, u32 bytes) on cpu
    from "KERNEL32.dll";

const u32 DETACHED_PROCESS = 0x00000008;
const u32 GENERIC_READ = 0x80000000;
const u32 OPEN_EXISTING = 3;

extern "C" HostPipe create_uninherited_host_pipe() on cpu {
    handle read_end = handle();
    handle write_end = handle();
    if (CreatePipe(read_end, write_end, address(), 0) == i32(0)) {
        return HostPipe(handle(), handle(), GetLastError());
    }
    return HostPipe(read_end, write_end, 0);
}

HostPipe host_pipe() on cpu {
    let pipe = create_uninherited_host_pipe();
    if (pipe.status != 0) { return pipe; }
    if (SetHandleInformation(pipe.write_end, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) == i32(0)) {
        u32 status = GetLastError();
        CloseHandle(pipe.read_end);
        CloseHandle(pipe.write_end);
        return HostPipe(handle(), handle(), status);
    }
    return pipe;
}

HostChild create_host_child(address executable,address command_line,address directory,u32 flags,
    read array<handle,3> stdio) on cpu {
    usize size = 0u64;
    InitializeProcThreadAttributeList(address(), 1, 0, size);
    if (size == 0u64) { return HostChild(handle(), GetLastError()); }

    handle heap = GetProcessHeap();
    address attributes = HeapAlloc(heap, 0, size);
    if (address_bits(attributes) == 0u64) {
        return HostChild(handle(), u32(ERROR_NOT_ENOUGH_MEMORY));
    }
    if (InitializeProcThreadAttributeList(attributes, 1, 0, size) == i32(0)) {
        u32 status = GetLastError();
        HeapFree(heap, 0, attributes);
        return HostChild(handle(), status);
    }

    HostChild child = HostChild(handle(), 0);
    if (UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
            address_of(stdio[0]), size_of<array<handle,3>>(), address(), address()) == i32(0)) {
        child.status = GetLastError();
    }
    if(child.status==0){
        StartupInfo startup = StartupInfo(u32(size_of<StartupInfoEx>()), address(), address(), address(),
            0, 0, 0, 0, 0, 0, 0, STARTF_USESTDHANDLES, u16(0), u16(0), address(),
            stdio[0], stdio[1], stdio[2]);
        StartupInfoEx extended = StartupInfoEx(startup, attributes);
        ProcessInformation info;
        if (blink.windows.process_extended::CreateProcessW(executable, command_line, address(), address(),
                i32(1), EXTENDED_STARTUPINFO_PRESENT | flags, address(), directory,
                extended, info) == i32(0)) {
            child.status = GetLastError();
        } else {
            child.process = info.process;
            CloseHandle(info.thread);
        }
    }
    DeleteProcThreadAttributeList(attributes);
    HeapFree(heap, 0, attributes);
    return child;
}


struct HostCommandLine { address data; usize units; };

void append_host_unit(inout HostCommandLine line, u32 unit) on cpu {
    address destination = unsafe_address(address_bits(line.data) + line.units * 2u64);
    unsafe_position<u16>(destination) = u16(unit);
    line.units += 1u64;
}

void append_host_slashes(inout HostCommandLine line, usize count) on cpu {
    usize remaining = count;
    while (remaining != 0u64) {
        append_host_unit(line, 92);
        remaining -= 1u64;
    }
}

void append_host_argument(inout HostCommandLine line, address arguments, usize first,
    usize end, bool quoted) on cpu {
    append_host_unit(line, 32);
    if (quoted) { append_host_unit(line, 34); }

    usize backslashes = 0u64;
    usize index = first;
    while (index < end) {
        u32 unit = wide_unit(arguments, index);
        if (unit == 34) {
            // The child parses an odd backslash count before a literal quote.
            append_host_slashes(line, backslashes + 1u64);
        }
        append_host_unit(line, unit);
        backslashes = unit == 92 ? backslashes + 1u64 : 0u64;
        index += 1u64;
    }
    if (quoted) {
        append_host_slashes(line, backslashes);
        append_host_unit(line, 34);
    }
}

address host_command_line(address executable, usize units, address arguments, usize argument_units) on cpu {
    // Each argument may double its units and use three units for space and quotes.
    // The input already reserves one terminator per argument.
    usize capacity = units + 3u64 + argument_units * 3u64;
    address data = HeapAlloc(GetProcessHeap(), 0, capacity * 2u64);
    if (address_bits(data) == 0u64) { return data; }

    HostCommandLine line = HostCommandLine(data, 0u64);
    append_host_unit(line, 34);
    usize index = 0u64;
    while (index < units) {
        append_host_unit(line, wide_unit(executable, index));
        index += 1u64;
    }
    append_host_unit(line, 34);

    usize first = 0u64;
    while (first < argument_units) {
        usize end = first;
        bool quoted = false;
        u32 unit = wide_unit(arguments, end);
        while (unit != 0) {
            quoted = quoted || unit == 32 || unit == 9;
            end += 1u64;
            unit = wide_unit(arguments, end);
        }
        append_host_argument(line, arguments, first, end, quoted || end == first);
        first = end + 1u64;
    }
    append_host_unit(line, 0);
    return data;
}

HostChild start_host_streams(UnitSpan executable, UnitSpan arguments, address directory,u32 flags,
    read array<handle,3> stdio) on cpu {
    let path = native_path(executable.data, executable.length, true);
    if (path.status != 0) { return HostChild(handle(), path.status); }

    address command_line = host_command_line(executable.data, executable.length, arguments.data, arguments.length);
    HostChild child=HostChild(handle(),u32(ERROR_NOT_ENOUGH_MEMORY));
    if (command_line != address()) {
        child=create_host_child(path.name,command_line,directory,flags,stdio);
        release_host_wide(command_line);
    }
    release_native_path(path);
    return child;
}

HostChild start_host_child(UnitSpan executable, UnitSpan arguments, u32 flags,
    handle stdout, handle stderr) on cpu {
    let name = array<u16,4>(u16(78), u16(85), u16(76), u16(0)); // NUL
    handle stdin = CreateFileW(address_of(name[0]), GENERIC_READ, 7, address(), OPEN_EXISTING, 0, handle());
    if (stdin == INVALID_HANDLE_VALUE) { return HostChild(handle(),GetLastError()); }

    HostChild child = HostChild(handle(), 0);
    if (SetHandleInformation(stdin, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) == i32(0)) {
        child.status = GetLastError();
    } else {
        let stdio = array<handle,3>(stdin, stdout, stderr);
        child=start_host_streams(executable,arguments,address(),flags,stdio);
    }
    CloseHandle(stdin);
    return child;
}

extern "C" i32 DuplicateHandle(handle source_process, handle source, handle target_process,
    write handle duplicate, u32 access, i32 inheritable, u32 options) on cpu
    ensures initialized(duplicate,returned!=0) from "KERNEL32.dll";

extern "C" HostChild start_attached_host_process(UnitSpan executable, UnitSpan arguments,
    UnitSpan directory, handle input) on cpu {
    let process=GetCurrentProcess();
    let streams=array<handle,3>(input,GetStdHandle(STD_OUTPUT_HANDLE),GetStdHandle(STD_ERROR_HANDLE));
    array<handle,3> duplicates=array<handle,3>(handle());
    u32 count=0;
    HostChild child=HostChild(handle(),0);
    for(index in 0..3){
        handle duplicate;
        if(DuplicateHandle(process,streams[index],process,duplicate,0,i32(1),2)==0){
            child.status=GetLastError();
            break;
        }
        duplicates[index]=duplicate;
        count+=1;
    }
    if(child.status==0){
        child=start_host_streams(executable,arguments,directory.data,0,duplicates);
    }
    for(index in 0..3){ if(index<count){CloseHandle(duplicates[index]);} }
    return child;
}

struct HostReadWork { handle pipe; HostBytes bytes; };

extern "C" u32 read_host_stderr(address parameter) on cpu {
    handle pipe = unsafe_position<HostReadWork>(parameter).pipe;
    HostBytes bytes = read_host_bytes(pipe);
    CloseHandle(pipe);
    unsafe_position<HostReadWork>(parameter).bytes = bytes;
    return 0;
}

extern "C" HostProcessOutput run_host_process(address executable, usize units,
    address arguments, usize argument_units) on cpu {
    return capture_host_process(executable,units,arguments,argument_units,DETACHED_PROCESS);
}

extern "C" HostProcessOutput capture_host_process(address executable, usize units,
    address arguments, usize argument_units, u32 flags) on cpu {
    HostBytes empty = HostBytes(address(), 0u64, HostReadError(0, 0));
    HostPipe stdout = host_pipe();
    if (stdout.status != 0) { return HostProcessOutput(empty, empty, 0, stdout.status); }
    HostPipe stderr = host_pipe();
    if (stderr.status != 0) {
        CloseHandle(stdout.read_end);
        CloseHandle(stdout.write_end);
        return HostProcessOutput(empty, empty, 0, stderr.status);
    }

    HostChild child = start_host_child(UnitSpan(executable, units),
        UnitSpan(arguments, argument_units), flags, stdout.write_end, stderr.write_end);
    CloseHandle(stdout.write_end);
    CloseHandle(stderr.write_end);
    if (child.status != 0) {
        CloseHandle(stdout.read_end);
        CloseHandle(stderr.read_end);
        return HostProcessOutput(empty, empty, 0, child.status);
    }

    // Each blocking reader owns its pipe end. Join before the worker's context leaves scope.
    HostReadWork work = HostReadWork(stderr.read_end, empty);
    handle reader = CreateThread(address(), 0u64, c_function(read_host_stderr), address_of(work), 0, address());
    if (reader == handle()) {
        u32 status = GetLastError();
        CloseHandle(stdout.read_end);
        CloseHandle(stderr.read_end);
        WaitForSingleObject(child.process, INFINITE);
        CloseHandle(child.process);
        return HostProcessOutput(empty, empty, 0, status);
    }
    HostBytes output = read_host_bytes(stdout.read_end);
    CloseHandle(stdout.read_end);
    WaitForSingleObject(reader, INFINITE);
    CloseHandle(reader);

    HostProcessExit result=finish_host_child(child.process);
    return HostProcessOutput(output,work.bytes,result.exit_code,result.status);
}

extern "C" HostProcessExit finish_host_child(handle process) on cpu {
    u32 exit_code=0;u32 status=0;
    if(WaitForSingleObject(process,INFINITE)!=0){status=GetLastError();}
    else {u32 code;if(GetExitCodeProcess(process,code)!=i32(0)){exit_code=code;}else{status=GetLastError();}}
    CloseHandle(process);return HostProcessExit(exit_code,status);
}

extern "C" UnitSpan join_tool_path(UnitSpan base,UnitSpan tail) on cpu {
    let path=join_owned_path(base,tail);
    return UnitSpan(path.name,path.units);
}
