module bootstrap.host_sdk;
import blink.windows.directory;
import blink.windows.error;
import blink.windows.file;
import blink.windows.system;
import blink.windows.path_core;
import blink.windows.process;
import blink.windows.process_extended;
import blink.windows.thread;
import bootstrap.host_file;
import bootstrap.names;

const handle INVALID_SEARCH = unsafe_handle(0xffffffffffffffffu64);
const u32 ERROR_FILE_NOT_FOUND = 2;
const u32 ERROR_NO_MORE_FILES = 18;
const u32 FILE_ATTRIBUTE_DIRECTORY = 0x10;

extern "C" handle FindFirstFileExW(address pattern, i32 information, write FindData data,
    i32 search, address filter, u32 flags) on cpu
    ensures initialized(data, returned != INVALID_SEARCH) from "KERNEL32.dll";

extern "C" i32 RegGetValueW(handle key, address subkey, address value, u32 flags,
    address type_output, address data, inout u32 size) on cpu from "ADVAPI32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" u32 GetModuleFileNameW(handle image,address output,u32 capacity) on cpu from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page, u32 flags, address input, i32 bytes,
    address output, i32 capacity) on cpu from "KERNEL32.dll";

extern "C" i32 WideCharToMultiByte(u32 page, u32 flags, address input, i32 units,
    address output, i32 capacity, address default_character, address used_default) on cpu from "KERNEL32.dll";

NativePath blink_executable_path() on cpu {
    let heap=GetProcessHeap();
    u32 capacity=260;
    while (true) {
        let allocation=HeapAlloc(heap,0,u64(capacity)*2u64);
        if (allocation==address()) { return NativePath(address(),address(),0u64,8); }
        let units=GetModuleFileNameW(handle(),allocation,capacity);
        if (units!=0 && units<capacity) { return NativePath(allocation,allocation,u64(units),0); }
        let status=units==0 ? GetLastError() : 0;
        HeapFree(heap,0,allocation);
        if (units==0) { return NativePath(address(),address(),0u64,status); }
        if (capacity>0x7fffffff) { return NativePath(address(),address(),0u64,206); }
        capacity*=2;
    }
}

BlinkSdkOpen blink_sdk_failure(u32 status,u32 missing_root) on cpu {
    return BlinkSdkOpen(BlinkSdkInput(UnitSpan(address(),0u64),handle()),status,missing_root);
}

extern "C" BlinkSdkOpen open_installed_blink_sdk() on cpu {
    let executable=blink_executable_path();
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
    return BlinkSdkOpen(BlinkSdkInput(root,version.file),0,0);
}

extern "C" void release_installed_blink_sdk(BlinkSdkInput sdk) on cpu {
    CloseHandle(sdk.version);
    release_host_wide(sdk.root.data);
}

struct CompilerSlots { SRWLock lock; ConditionVariable ready; usize count; address processors; };
const usize NO_COMPILER_SLOT = 0xffffffffffffffffu64;

address compiler_slot_at(address pool,usize index) on cpu {
    return unsafe_address(address_bits(pool)+size_of<CompilerSlots>()+index*size_of<usize>());
}

address reserve_compiler_slots(usize workers,usize stride) on cpu requires nonzero(stride) {
    if(workers>(NO_COMPILER_SLOT-size_of<CompilerSlots>())/stride){return address();}
    address pool=HeapAlloc(GetProcessHeap(),0,size_of<CompilerSlots>()+workers*stride);
    if(pool==address()){return pool;}
    InitializeSRWLock(unsafe_position<CompilerSlots>(pool).lock);
    InitializeConditionVariable(unsafe_position<CompilerSlots>(pool).ready);
    unsafe_position<CompilerSlots>(pool).count=workers;
    unsafe_position<CompilerSlots>(pool).processors=address();
    usize count=workers;
    while(count!=0u64){
        count-=1u64;
        unsafe_position<usize>(compiler_slot_at(pool,count))=workers-1u64-count;
    }
    return pool;
}

extern "C" address create_compiler_slots(usize workers) on cpu {
    return reserve_compiler_slots(workers,size_of<usize>());
}

CompilerProcessor requested_processor(address processors,usize index) on cpu {
    return unsafe_position<CompilerProcessor>(unsafe_address(address_bits(processors)+index*size_of<CompilerProcessor>()));
}

address processor_at(address processors,usize slot) on cpu {
    return unsafe_address(address_bits(processors)+slot*size_of<AssignedProcessor>());
}

address processor_key_at(address processors,usize slot) on cpu {
    return unsafe_address(address_bits(processors)+slot*size_of<u32>());
}

extern "C" bool processor_key_before(address left,address right,address context) on cpu {
    return unsafe_position<u32>(left)<unsafe_position<u32>(right);
}

ProcessorSelectionError assign_compiler_processors(address output,address input,usize workers) on cpu {
    // Use the unpublished destination for sort keys. The assigned rows keep request order.
    usize index=0u64;
    while(index<workers){
        CompilerProcessor processor=requested_processor(input,index);
        unsafe_position<u32>(processor_key_at(output,index))=(u32(processor.group)<<8)|u32(processor.number);
        index+=1u64;
    }
    sort_rows<u32>(output,workers,address(),c_function(processor_key_before));
    index=1u64;
    while(index<workers){
        if(unsafe_position<u32>(processor_key_at(output,index-1u64))==
            unsafe_position<u32>(processor_key_at(output,index))){
            return ProcessorSelectionError::Duplicate;
        }
        index+=1u64;
    }
    index=0u64;
    while(index<workers){
        CompilerProcessor processor=requested_processor(input,index);
        if(processor.number>=u8(64)){return ProcessorSelectionError::OutsideMask;}
        unsafe_position<AssignedProcessor>(processor_at(output,index))=
            AssignedProcessor(1u64<<u64(processor.number),processor.group);
        index+=1u64;
    }
    return ProcessorSelectionError::None;
}

extern "C" CompilerSlotSelection create_bound_compiler_slots(usize workers,address processors) on cpu {
    if(workers==0u64){return CompilerSlotSelection(address(),ProcessorSelectionError::Empty);}
    address pool=reserve_compiler_slots(workers,size_of<usize>()+size_of<AssignedProcessor>());
    if(pool==address()){return CompilerSlotSelection(pool,ProcessorSelectionError::None);}
    address selected=compiler_slot_at(pool,workers);
    ProcessorSelectionError error=assign_compiler_processors(selected,processors,workers);
    if(error!=ProcessorSelectionError::None){
        drop_compiler_slots(pool);
        return CompilerSlotSelection(address(),error);
    }
    unsafe_position<CompilerSlots>(pool).processors=selected;
    return CompilerSlotSelection(pool,error);
}

extern "C" CompilerSlot take_compiler_slot(address pool,u32 wait) on cpu {
    address lock=address_of(unsafe_position<CompilerSlots>(pool).lock);
    address ready=address_of(unsafe_position<CompilerSlots>(pool).ready);
    AcquireSRWLockExclusive(lock);
    while(wait!=0&&unsafe_position<CompilerSlots>(pool).count==0u64){
        if(SleepConditionVariableSRW(ready,lock,INFINITE,0)==0){
            u32 status=GetLastError();
            ReleaseSRWLockExclusive(lock);
            return CompilerSlot(NO_COMPILER_SLOT,status);
        }
    }
    usize count=unsafe_position<CompilerSlots>(pool).count;
    usize slot=NO_COMPILER_SLOT;
    if(count!=0u64){
        count-=1u64;
        slot=unsafe_position<usize>(compiler_slot_at(pool,count));
        unsafe_position<CompilerSlots>(pool).count=count;
    }
    ReleaseSRWLockExclusive(lock);
    return CompilerSlot(slot,0);
}

extern "C" void release_compiler_slot(address pool,usize slot) on cpu {
    address lock=address_of(unsafe_position<CompilerSlots>(pool).lock);
    AcquireSRWLockExclusive(lock);
    usize count=unsafe_position<CompilerSlots>(pool).count;
    unsafe_position<usize>(compiler_slot_at(pool,count))=slot;
    unsafe_position<CompilerSlots>(pool).count=count+1u64;
    ReleaseSRWLockExclusive(lock);
    WakeConditionVariable(address_of(unsafe_position<CompilerSlots>(pool).ready));
}

extern "C" void drop_compiler_slots(address pool) on cpu {
    HeapFree(GetProcessHeap(),0,pool);
}

extern "C" AssignedProcessor compiler_slot_processor(address pool,usize slot) on cpu {
    address processors=unsafe_position<CompilerSlots>(pool).processors;
    if(processors==address()){return AssignedProcessor(0u64,u16(0));}
    return unsafe_position<AssignedProcessor>(processor_at(processors,slot));
}

extern "C" CompilerLease start_compiler_lease(address pool,handle semaphore,usize slot) on cpu {
    return CompilerLease(0u64,pool,semaphore,slot,1);
}

extern "C" AssignedProcessor compiler_lease_processor(address lease) on cpu {
    address lock=address_of(unsafe_position<CompilerLease>(lease).lock);
    AcquireSRWLockExclusive(lock);
    AssignedProcessor processor=AssignedProcessor(0u64,u16(0));
    if(unsafe_position<CompilerLease>(lease).active!=0 && unsafe_position<CompilerLease>(lease).semaphore==handle()) {
        processor=compiler_slot_processor(unsafe_position<CompilerLease>(lease).pool,
            unsafe_position<CompilerLease>(lease).slot);
    }
    ReleaseSRWLockExclusive(lock);
    return processor;
}

extern "C" u32 return_compiler_lease(address lease,cfn<void,handle> release_shared) on cpu
    requires nonzero(release_shared)
{
    address lock=address_of(unsafe_position<CompilerLease>(lease).lock);
    AcquireSRWLockExclusive(lock);
    let active=unsafe_position<CompilerLease>(lease).active;
    let slot=unsafe_position<CompilerLease>(lease).slot;
    unsafe_position<CompilerLease>(lease).active=0;
    ReleaseSRWLockExclusive(lock);
    if(active!=0) {
        let semaphore=unsafe_position<CompilerLease>(lease).semaphore;
        if(semaphore==handle()){release_compiler_slot(unsafe_position<CompilerLease>(lease).pool,slot);}
        else{release_shared(semaphore);}
    }
    return active;
}

extern "C" u32 resume_compiler_lease(address lease,cfn<u32,handle> acquire_shared) on cpu
    requires nonzero(acquire_shared)
{
    let semaphore=unsafe_position<CompilerLease>(lease).semaphore;
    usize slot=NO_COMPILER_SLOT;
    if(semaphore==handle()) {
        let acquired=take_compiler_slot(unsafe_position<CompilerLease>(lease).pool,1);
        if(acquired.status!=0){return acquired.status;}
        slot=acquired.index;
    } else {
        let status=acquire_shared(semaphore);
        if(status!=0){return status;}
    }
    address lock=address_of(unsafe_position<CompilerLease>(lease).lock);
    AcquireSRWLockExclusive(lock);
    unsafe_position<CompilerLease>(lease).slot=slot;
    unsafe_position<CompilerLease>(lease).active=1;
    ReleaseSRWLockExclusive(lock);
    return 0;
}

extern "C" u32 bind_compiler_thread(u16 group,usize mask) on cpu {
    GroupAffinity affinity=GroupAffinity(mask,group,array<u16,3>(u16(0),u16(0),u16(0)));
    return SetThreadGroupAffinity(GetCurrentThread(),affinity,address())==0 ? GetLastError() : 0;
}

const u32 UTF8 = 65001;
const u32 REJECT_INVALID_UTF16 = 128;

const handle HKEY_LOCAL_MACHINE = unsafe_handle(0xffffffff80000002u64);
const u32 READ_64BIT_STRING = 0x10010002;
const i32 ERROR_NOT_ENOUGH_MEMORY = i32(8);

extern "C" HostWide read_sdk_root() on cpu {
    let subkey = array<u16,48>(
        u16(83), u16(79), u16(70), u16(84), u16(87), u16(65), u16(82), u16(69), u16(92), u16(77), u16(105), u16(99),
        u16(114), u16(111), u16(115), u16(111), u16(102), u16(116), u16(92), u16(87), u16(105), u16(110), u16(100), u16(111),
        u16(119), u16(115), u16(32), u16(75), u16(105), u16(116), u16(115), u16(92), u16(73), u16(110), u16(115), u16(116),
        u16(97), u16(108), u16(108), u16(101), u16(100), u16(32), u16(82), u16(111), u16(111), u16(116), u16(115), u16(0)
    );
    let name = array<u16,11>(
        u16(75), u16(105), u16(116), u16(115), u16(82), u16(111), u16(111), u16(116), u16(49), u16(48), u16(0)
    );
    address key_address = address_of(subkey[0]);
    address name_address = address_of(name[0]);
    u32 size = 0;
    i32 status = RegGetValueW(HKEY_LOCAL_MACHINE, key_address, name_address, READ_64BIT_STRING,
        address(), address(), size);
    if (status != i32(0)) { return HostWide(address(), 0, 0, status); }

    // RegGetValueW includes the terminator on success. Reserve its WCHAR
    // even when the stored REG_SZ value omitted it.
    size += 2;
    handle heap = GetProcessHeap();
    address path = HeapAlloc(heap, 0, usize(size));
    if (address_bits(path) == 0) { return HostWide(address(), 0, 0, ERROR_NOT_ENOUGH_MEMORY); }

    status = RegGetValueW(HKEY_LOCAL_MACHINE, key_address, name_address, READ_64BIT_STRING,
        address(), path, size);
    if (status != i32(0)) {
        HeapFree(heap, 0, path);
        return HostWide(address(), 0, 0, status);
    }
    return HostWide(path, 0, size / 2 - 1, i32(0));
}

extern "C" i32 release_host_wide(address data) on cpu {
    return HeapFree(GetProcessHeap(), 0, data);
}

u32 wide_unit(address data, usize index) on cpu {
    return u32(unsafe_position<u16>(unsafe_address(address_bits(data) + index * 2u64)));
}

bool version_space(u32 unit) on cpu {
    return (unit >= 0x9 && unit <= 0xd) || unit == 0x20 || unit == 0x85 || unit == 0xa0
        || unit == 0x1680 || (unit >= 0x2000 && unit <= 0x200a) || unit == 0x2028
        || unit == 0x2029 || unit == 0x202f || unit == 0x205f || unit == 0x3000;
}

extern "C" HostWide decode_host_text(address input, i32 bytes, HostText kind) on cpu {
    u32 page = kind == HostText::LinkOutput ? 0 : 65001;
    i32 capacity = MultiByteToWideChar(page, 8, input, bytes, address(), i32(0));
    if (capacity == i32(0)) { return HostWide(address(), 0, 0, i32(GetLastError())); }

    handle heap = GetProcessHeap();
    address data = HeapAlloc(heap, 0, usize(capacity) * 2u64);
    if (address_bits(data) == 0) { return HostWide(address(), 0, 0, ERROR_NOT_ENOUGH_MEMORY); }
    i32 count = MultiByteToWideChar(page, 8, input, bytes, data, capacity);
    if (count == i32(0)) {
        i32 status = i32(GetLastError());
        HeapFree(heap, 0, data);
        return HostWide(address(), 0, 0, status);
    }

    u32 first = 0;
    u32 end = u32(count);
    if (kind == HostText::ToolVersion) {
        while (first < end && version_space(wide_unit(data, usize(first)))) { first += 1; }
        while (first < end && version_space(wide_unit(data, usize(end - 1)))) { end -= 1; }
    } else if (kind == HostText::InstallationPath) {
        while (end > 0) {
            u32 unit = wide_unit(data, usize(end - 1));
            if (unit != 13 && unit != 10) { break; }
            end -= 1;
        }
    }
    return HostWide(data, first, end - first, i32(0));
}

struct SdkVersionName {
    address data;
    usize units;
};

struct VersionPart {
    u32 value;
    usize next;
    bool valid;
};

u32 version_unit(SdkVersionName name, usize index) on cpu {
    return wide_unit(name.data, index);
}

VersionPart version_part(SdkVersionName name, usize start) on cpu {
    usize index = start;
    if (index < name.units && version_unit(name, index) == 43) { index += 1u64; }
    usize first_digit = index;
    u32 number = 0;
    while (index < name.units) {
        u32 unit = version_unit(name, index);
        if (unit == 46) { break; }
        if (unit < 48 || unit > 57) { return VersionPart(0, index, false); }
        u32 digit = unit - 48;
        if (number > (0xffffffff - digit) / 10) { return VersionPart(0, index, false); }
        number = number * 10 + digit;
        index += 1u64;
    }
    return VersionPart(number, index + 1u64, index != first_digit);
}

bool select_sdk_version(SdkVersionName name, SdkVersionName selected) on cpu {
    usize index = 0u64;
    usize selected_index = 0u64;
    bool equal_prefix = selected.units != 0u64;
    while (index <= name.units) {
        VersionPart part = version_part(name, index);
        if (!part.valid) { return false; }
        if (equal_prefix && selected_index <= selected.units) {
            VersionPart previous = version_part(selected, selected_index);
            if (part.value < previous.value) { return false; }
            equal_prefix = part.value == previous.value;
            selected_index = previous.next;
        } else {
            equal_prefix = false;
        }
        index = part.next;
    }
    // For equal versions, the current directory entry replaces the previous one.
    return !equal_prefix || selected_index > selected.units;
}

extern "C" SdkVersionResult find_sdk_version(address pattern, usize units, address selected) on cpu {
    NativePath path = native_path(pattern, units, true);
    if (path.status != 0) { return SdkVersionResult(0, path.status); }
    FindData data;
    // FindExInfoBasic omits the unused alternate filename.
    handle search = FindFirstFileExW(path.name, i32(1), data, i32(0), address(), 0);
    u32 open_status = search == INVALID_SEARCH ? GetLastError() : 0;
    release_native_path(path);
    if (search == INVALID_SEARCH) {
        if (open_status == ERROR_FILE_NOT_FOUND) { return SdkVersionResult(0, 0); }
        return SdkVersionResult(0, open_status);
    }

    usize selected_units = 0u64;
    i32 more = i32(1);
    while (more != i32(0)) {
        if ((data.attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
            address name = address_of(data.name[0]);
            SdkVersionName entry = SdkVersionName(name, 0u64);
            while (version_unit(entry, entry.units) != 0) { entry.units += 1u64; }
            if (select_sdk_version(entry, SdkVersionName(selected, selected_units))) {
                usize index = 0u64;
                while (index < entry.units) {
                    address unit = unsafe_address(address_bits(selected) + index * 2u64);
                    unsafe_position<u16>(unit) = u16(version_unit(entry, index));
                    index += 1u64;
                }
                selected_units = entry.units;
            }
        }
        more = FindNextFileW(search, data);
    }
    u32 status = GetLastError();
    if (FindClose(search) == i32(0) && status == ERROR_NO_MORE_FILES) {
        return SdkVersionResult(0, GetLastError());
    }
    if (status != ERROR_NO_MORE_FILES) { return SdkVersionResult(0, status); }
    return SdkVersionResult(u32(selected_units), 0);
}

extern "C" i32 CreatePipe(inout handle read_end, inout handle write_end,
    address attributes, u32 bytes) on cpu
    from "KERNEL32.dll";

const u32 DETACHED_PROCESS = 0x00000008;
const u32 GENERIC_READ = 0x80000000;
const u32 OPEN_EXISTING = 3;

struct HostPipe { handle read_end; handle write_end; u32 status; };

HostPipe host_pipe() on cpu {
    handle read_end = handle();
    handle write_end = handle();
    if (CreatePipe(read_end, write_end, address(), 0) == i32(0)) {
        return HostPipe(handle(), handle(), GetLastError());
    }
    if (SetHandleInformation(write_end, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) == i32(0)) {
        u32 status = GetLastError();
        CloseHandle(read_end);
        CloseHandle(write_end);
        return HostPipe(handle(), handle(), status);
    }
    return HostPipe(read_end, write_end, 0);
}

struct HostChild { handle process; u32 status; };

HostChild create_host_child(address executable,address command_line,address directory,u32 flags,
    read array<handle,3> stdio,handle job) on cpu {
    usize size = 0u64;
    u32 count=job==handle() ? 1 : 2;
    InitializeProcThreadAttributeList(address(), count, 0, size);
    if (size == 0u64) { return HostChild(handle(), GetLastError()); }

    handle heap = GetProcessHeap();
    address attributes = HeapAlloc(heap, 0, size);
    if (address_bits(attributes) == 0u64) {
        return HostChild(handle(), u32(ERROR_NOT_ENOUGH_MEMORY));
    }
    if (InitializeProcThreadAttributeList(attributes, count, 0, size) == i32(0)) {
        u32 status = GetLastError();
        HeapFree(heap, 0, attributes);
        return HostChild(handle(), status);
    }

    HostChild child = HostChild(handle(), 0);
    if (UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
            address_of(stdio[0]), size_of<array<handle,3>>(), address(), address()) == i32(0)) {
        child.status = GetLastError();
    }
    if(child.status==0 && job!=handle()){
        if(UpdateProcThreadAttribute(attributes,0,PROC_THREAD_ATTRIBUTE_JOB_LIST,address_of(job),
                size_of<handle>(),address(),address())==i32(0)){child.status=GetLastError();}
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

struct HostLaunch {
    UnitSpan executable;
    UnitSpan arguments;
    address directory;
    u32 flags;
    handle job;
    bool explicit_application;
};

HostChild start_host_child(read HostLaunch launch, handle stdout, handle stderr) on cpu {
    NativePath path = NativePath(address(), address(), 0u64, 0);
    if (launch.explicit_application) {
        path = native_path(launch.executable.data, launch.executable.length, true);
        if (path.status != 0) { return HostChild(handle(), path.status); }
    }

    let name = array<u16,4>(u16(78), u16(85), u16(76), u16(0)); // NUL
    handle stdin = CreateFileW(address_of(name[0]), GENERIC_READ, 7, address(), OPEN_EXISTING, 0, handle());
    HostChild child = HostChild(handle(), 0);
    if (stdin == INVALID_HANDLE_VALUE) {
        child.status = GetLastError();
    } else {
        if (SetHandleInformation(stdin, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) == i32(0)) {
            child.status = GetLastError();
        } else {
            let stdio = array<handle,3>(stdin, stdout, stderr);
            address command_line = host_command_line(launch.executable.data, launch.executable.length,
                launch.arguments.data, launch.arguments.length);
            if (command_line == address()) {
                child.status = u32(ERROR_NOT_ENOUGH_MEMORY);
            } else {
                child = create_host_child(path.name, command_line, launch.directory, launch.flags, stdio, launch.job);
                release_host_wide(command_line);
            }
        }
        CloseHandle(stdin);
    }
    release_native_path(path);
    return child;
}

struct HostProcessExit { u32 exit_code; u32 status; };

struct HostReadWork { handle pipe; SourceBytes bytes; };

extern "C" u32 read_host_stderr(address parameter) on cpu {
    handle pipe = unsafe_position<HostReadWork>(parameter).pipe;
    SourceBytes bytes = read_source(pipe);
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
    let launch = HostLaunch(UnitSpan(executable, units), UnitSpan(arguments, argument_units),
        address(), flags, handle(), true);
    return capture_host_output(launch);
}

HostProcessOutput capture_host_output(read HostLaunch launch) on cpu {
    SourceBytes empty = SourceBytes(address(), 0u64, StorageError(0, 0));
    HostPipe stdout = host_pipe();
    if (stdout.status != 0) { return HostProcessOutput(empty, empty, 0, stdout.status); }
    HostPipe stderr = host_pipe();
    if (stderr.status != 0) {
        CloseHandle(stdout.read_end);
        CloseHandle(stdout.write_end);
        return HostProcessOutput(empty, empty, 0, stderr.status);
    }

    HostChild child = start_host_child(launch, stdout.write_end, stderr.write_end);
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
    SourceBytes output = read_source(stdout.read_end);
    CloseHandle(stdout.read_end);
    WaitForSingleObject(reader, INFINITE);
    CloseHandle(reader);

    HostProcessExit result=finish_host_child(child.process);
    return HostProcessOutput(output,work.bytes,result.exit_code,result.status);
}

HostProcessExit finish_host_child(handle process) on cpu {
    u32 exit_code=0;u32 status=0;
    if(WaitForSingleObject(process,INFINITE)!=0){status=GetLastError();}
    else {u32 code;if(GetExitCodeProcess(process,code)!=i32(0)){exit_code=code;}else{status=GetLastError();}}
    CloseHandle(process);return HostProcessExit(exit_code,status);
}

extern "C" HostProcessOutput run_compiler_process(address directory, address arguments,
    usize argument_units, usize mask, u16 group) on cpu {
    SourceBytes empty = SourceBytes(address(), 0u64, StorageError(0, 0));
    handle job = handle();
    if (mask != 0u64) {
        job = CreateJobObjectW(address(), address());
        if (job == handle()) { return HostProcessOutput(empty, empty, 0, GetLastError()); }
        GroupAffinity affinity = GroupAffinity(mask, group, array<u16,3>(u16(0), u16(0), u16(0)));
        if (SetInformationJobObject(job, i32(14), address_of(affinity), u32(size_of<GroupAffinity>())) == i32(0)) {
            u32 status = GetLastError();
            CloseHandle(job);
            return HostProcessOutput(empty, empty, 0, status);
        }
    }
    let cargo = array<u16,10>(u16(99), u16(97), u16(114), u16(103), u16(111),
        u16(46), u16(101), u16(120), u16(101), u16(0));
    let launch = HostLaunch(UnitSpan(address_of(cargo[0]), 9u64), UnitSpan(arguments, argument_units),
        directory, CREATE_NO_WINDOW, job, false);
    let result = capture_host_output(launch);
    if (job != handle()) { CloseHandle(job); }
    return result;
}

UnitSpan empty_tool_path() on cpu { return UnitSpan(address(),0u64); }

void release_tool_path(UnitSpan path) on cpu {
    if(address_bits(path.data)!=0u64){release_host_wide(path.data);}
}

extern "C" UnitSpan join_tool_path(UnitSpan base,UnitSpan tail) on cpu {
    let path=join_owned_path(base,tail);
    return UnitSpan(path.name,path.units);
}

UnitSpan join_tool_literal<const N:u32>(UnitSpan base,read array<u8,N> tail) on cpu {
    array<u16,N> units=array<u16,N>(u16(0));
    for(index in 0..N){units[index]=u16(tail[index]);}
    return join_tool_path(base,UnitSpan(address_of(units[0]),u64(N)));
}

UnitSpan decoded_units(HostWide text) on cpu {
    return UnitSpan(unsafe_address(address_bits(text.data)+u64(text.first)*2u64),u64(text.units));
}

void release_tool_bytes(SourceBytes bytes) on cpu {
    if(address_bits(bytes.data)!=0u64){release_source(bytes.data);}
}

bool tool_path_has_nul(UnitSpan path) on cpu {
    usize index=0u64;
    while(index<path.length){
        if(wide_unit(path.data,index)==0){return true;}
        index+=1u64;
    }
    return false;
}

HostProcessOutput run_vswhere<const N:u32>(UnitSpan installer,read array<u8,N> arguments) on cpu {
    array<u16,N> units=array<u16,N>(u16(0));
    for(index in 0..N){
        u8 byte=arguments[index];
        units[index]=byte==u8(124) ? u16(0) : u16(byte);
    }
    return run_host_process(installer.data,installer.length,address_of(units[0]),u64(N));
}

void fail_tool_allocation(inout MsvcTools tools) on cpu {
    tools.failure=MsvcDiscovery::System;
    tools.status=u32(ERROR_NOT_ENOUGH_MEMORY);
}

void locate_vc_tools(UnitSpan installation,inout MsvcTools tools) on cpu {
    UnitSpan file=join_tool_literal(installation,"VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt");
    if(address_bits(file.data)==0u64){fail_tool_allocation(tools);return;}
    if(tool_path_has_nul(file)){
        release_tool_path(file);tools.failure=MsvcDiscovery::InvalidPath;return;
    }
    HostFileRead input=read_host_file(file.data,file.length);
    release_tool_path(file);
    if(input.open_status!=0){tools.failure=MsvcDiscovery::System;tools.status=input.open_status;return;}
    SourceBytes bytes=input.bytes;
    if(bytes.error.kind!=0){
        tools.output.stdout=bytes;tools.failure=MsvcDiscovery::FileRead;return;
    }
    if(bytes.length>2147483647u64){
        release_tool_bytes(bytes);tools.failure=MsvcDiscovery::TextLength;return;
    }
    HostWide version=HostWide(address(),0,0,i32(0));
    if(bytes.length!=0u64){version=decode_host_text(bytes.data,i32(bytes.length),HostText::ToolVersion);}
    release_tool_bytes(bytes);
    if(version.status!=i32(0)){
        tools.failure=MsvcDiscovery::VersionText;tools.status=u32(version.status);return;
    }
    UnitSpan root=join_tool_literal(installation,"VC/Tools/MSVC");
    UnitSpan vc=empty_tool_path();
    if(address_bits(root.data)!=0u64){vc=join_tool_path(root,decoded_units(version));release_tool_path(root);}
    if(address_bits(version.data)!=0u64){release_host_wide(version.data);}
    if(address_bits(vc.data)==0u64){fail_tool_allocation(tools);return;}
    tools.paths[0]=join_tool_literal(vc,"bin/Hostx64/x64/link.exe");
    tools.paths[1]=join_tool_literal(vc,"lib/x64");
    release_tool_path(vc);
    if(address_bits(tools.paths[0].data)==0u64 || address_bits(tools.paths[1].data)==0u64){
        fail_tool_allocation(tools);
    }
}

void locate_sdk_libraries(inout MsvcTools tools) on cpu {
    HostWide installed=read_sdk_root();
    if(installed.status!=i32(0)){
        tools.failure=MsvcDiscovery::SdkRoot;tools.status=u32(installed.status);return;
    }
    UnitSpan lib=join_tool_literal(decoded_units(installed),"Lib");
    release_host_wide(installed.data);
    if(address_bits(lib.data)==0u64){fail_tool_allocation(tools);return;}
    UnitSpan pattern=join_tool_literal(lib,"*");
    if(address_bits(pattern.data)==0u64){release_tool_path(lib);fail_tool_allocation(tools);return;}
    if(tool_path_has_nul(pattern)){
        release_tool_path(pattern);release_tool_path(lib);tools.failure=MsvcDiscovery::InvalidPath;return;
    }
    array<u16,260> version=array<u16,260>(u16(0));
    SdkVersionResult selected=find_sdk_version(pattern.data,pattern.length,address_of(version[0]));
    release_tool_path(pattern);
    if(selected.status!=0 || selected.units==0){
        release_tool_path(lib);
        tools.failure=selected.status!=0 ? MsvcDiscovery::System : MsvcDiscovery::MissingSdk;
        tools.status=selected.status;
        return;
    }
    UnitSpan sdk=join_tool_path(lib,UnitSpan(address_of(version[0]),u64(selected.units)));
    release_tool_path(lib);
    if(address_bits(sdk.data)==0u64){fail_tool_allocation(tools);return;}
    tools.paths[2]=join_tool_literal(sdk,"um/x64");
    tools.paths[3]=join_tool_literal(sdk,"ucrt/x64");
    release_tool_path(sdk);
    if(address_bits(tools.paths[2].data)==0u64 || address_bits(tools.paths[3].data)==0u64){
        fail_tool_allocation(tools);
    }
}

extern "C" MsvcTools discover_msvc_tools(UnitSpan program_files) on cpu {
    SourceBytes empty=SourceBytes(address(),0u64,StorageError(0,0));
    MsvcTools tools=MsvcTools(array<UnitSpan,4>(empty_tool_path()),HostProcessOutput(empty,empty,0,0),MsvcDiscovery::Found,0);
    UnitSpan installer=join_tool_literal(program_files,"Microsoft Visual Studio/Installer/vswhere.exe");
    if(address_bits(installer.data)==0u64){fail_tool_allocation(tools);return tools;}
    HostProcessOutput process=run_vswhere(installer,
        "-utf8|-latest|-products|*|-requires|Microsoft.VisualStudio.Component.VC.Tools.x86.x64|-property|installationPath|");
    release_tool_path(installer);
    if(process.status!=0 || process.exit_code!=0 || process.stdout.error.kind!=0 || process.stderr.error.kind!=0){
        tools.failure=MsvcDiscovery::Locator;tools.output=process;return tools;
    }
    if(process.stdout.length>2147483647u64){
        release_tool_bytes(process.stdout);release_tool_bytes(process.stderr);
        tools.failure=MsvcDiscovery::TextLength;return tools;
    }
    if(process.stdout.length==0u64){
        release_tool_bytes(process.stdout);release_tool_bytes(process.stderr);
        tools.failure=MsvcDiscovery::MissingTools;return tools;
    }
    HostWide installation=decode_host_text(process.stdout.data,i32(process.stdout.length),HostText::InstallationPath);
    release_tool_bytes(process.stdout);release_tool_bytes(process.stderr);
    if(installation.status!=i32(0)){
        tools.failure=MsvcDiscovery::System;tools.status=u32(installation.status);return tools;
    }
    if(installation.units==0){
        release_host_wide(installation.data);tools.failure=MsvcDiscovery::MissingTools;return tools;
    }
    locate_vc_tools(decoded_units(installation),tools);
    release_host_wide(installation.data);
    if(tools.failure==MsvcDiscovery::Found){locate_sdk_libraries(tools);}
    return tools;
}
